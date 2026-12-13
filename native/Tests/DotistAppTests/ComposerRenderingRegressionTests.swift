import AppKit
import DotistCore
import XCTest
@testable import DotistApp

/// Window-hosted AppKit captures only. Never order/activate a window or send
/// desktop events. Missing glyph pixels are failures, not a passing skip.
@MainActor
final class NativeRenderingFixture<Content: NSView> {
    let host: Content
    let window: NSWindow
    private let captureView = CaptureBackdropView()
    private let scaleProbe = DrawingScaleProbe()
    // Capture-context scale; private AppKit glyph layers may retain a raster
    // made at window.backingScaleFactor. These are separate measurements.
    var lastDrawingScale: CGFloat? { scaleProbe.scale }

    private final class CaptureBackdropView: NSView {
        var backgroundColor: NSColor?
        override var isOpaque: Bool { backgroundColor != nil }
        override func draw(_ dirtyRect: NSRect) {
            if let backgroundColor {
                backgroundColor.setFill()
                bounds.fill()
            }
        }
    }

    private final class DrawingScaleProbe: NSView {
        var scale: CGFloat?
        override func hitTest(_ point: NSPoint) -> NSView? { nil }
        override func draw(_ dirtyRect: NSRect) {
            if let transform = NSGraphicsContext.current?.cgContext.ctm { scale = hypot(transform.a, transform.b) }
        }
    }

    private final class FixtureWindow: NSWindow {
        var simulatedBackingScale: CGFloat?
        override var backingScaleFactor: CGFloat { simulatedBackingScale ?? super.backingScaleFactor }
    }

    init(
        _ content: Content,
        size: CGSize,
        colorSpace: NSColorSpace? = nil,
        simulatedBackingScale: CGFloat? = nil,
        appearance: NSAppearance.Name? = nil,
        backgroundColor: NSColor? = nil
    ) {
        _ = NSApplication.shared
        host = content
        host.frame = CGRect(origin: .zero, size: size)
        let fixtureWindow = FixtureWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false, screen: NSScreen.main)
        fixtureWindow.simulatedBackingScale = simulatedBackingScale
        window = fixtureWindow
        window.isReleasedWhenClosed = false
        if let colorSpace { window.colorSpace = colorSpace }
        if let appearance {
            let resolved = NSAppearance(named: appearance)
            window.appearance = resolved
            captureView.appearance = resolved
        }
        captureView.backgroundColor = backgroundColor
        captureView.frame = host.frame
        window.contentView = captureView
        captureView.addSubview(host)
        host.layoutSubtreeIfNeeded()
        scaleProbe.frame = captureView.bounds
        scaleProbe.autoresizingMask = [.width, .height]
        captureView.addSubview(scaleProbe)
    }

    func close() { window.makeFirstResponder(nil); window.close() }

    func descendants<T: NSView>(_ type: T.Type) -> [T] {
        func visit(_ view: NSView) -> [T] {
            (view as? T).map { [$0] } ?? view.subviews.flatMap(visit)
        }
        return visit(host)
    }

    func capture(scale: CGFloat) async throws -> NSBitmapImageRep {
        await Task.yield()
        host.layoutSubtreeIfNeeded()
        host.displayIfNeeded()
        let raw = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int((host.bounds.width * scale).rounded())),
            pixelsHigh: max(1, Int((host.bounds.height * scale).rounded())),
            bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ))
        let image = raw.retagging(with: window.colorSpace ?? .sRGB) ?? raw
        image.size = host.bounds.size
        // Transparent subtrees may paint nothing; do not expose allocator bytes.
        image.bitmapData?.initialize(repeating: 0, count: image.bytesPerRow * image.pixelsHigh)
        scaleProbe.scale = nil
        scaleProbe.needsDisplay = true
        captureView.effectiveAppearance.performAsCurrentDrawingAppearance {
            captureView.cacheDisplay(in: captureView.bounds, to: image)
        }
        return image
    }
}

/// Advances the real layout timers on explicit logical time. Slow AX queries
/// and bitmap captures cannot consume the transition before it is inspected.
@MainActor
final class LayoutMotionTestClock {
    private var time: TimeInterval = 1_000
    private let saved = LayoutMotionInputs.testOverride
    init(reduceMotion: Bool = false) {
        LayoutMotionInputs.testOverride = .init(now: { [unowned self] in self.time }, reduceMotion: reduceMotion)
    }
    func advance(by interval: TimeInterval) async throws {
        advanceTime(by: interval)
        // Let the unchanged production run-loop timers deliver this instant.
        // Logical time stays fixed even if this task resumes much later.
        try await Task.sleep(for: .milliseconds(25))
    }
    func advanceTime(by interval: TimeInterval) { time += interval }
    func restore() { LayoutMotionInputs.testOverride = saved }
}

@MainActor
final class ComposerRenderingRegressionTests: XCTestCase {
    override func setUp() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
    }

    private final class FieldContainerView: FlippedView {
        let field: NSTextField
        let rowHeight: CGFloat
        init(field: NSTextField, height: CGFloat) {
            self.field = field
            self.rowHeight = height
            super.init(frame: CGRect(x: 0, y: 0, width: 280, height: height))
            addSubview(field)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            let rect = CGRect(x: 0, y: (bounds.height - rowHeight) / 2, width: bounds.width, height: rowHeight)
            if field is ComposerTextField {
                field.frame = field.frame(forAlignmentRect: rect)
            } else {
                let lineH = ceil(NSLayoutManager().defaultLineHeight(for: field.font ?? .systemFont(ofSize: 13)))
                let refRect = CGRect(x: rect.minX, y: (bounds.height - max(rowHeight, lineH)) / 2, width: rect.width, height: max(rowHeight, lineH))
                field.frame = field.frame(forAlignmentRect: refRect)
            }
        }
    }

    private final class HostedSearchSceneView: FlippedView {
        let glass = NSGlassEffectView()
        let searchRow: SearchRowView?
        let refIcon: NativeSearchIconView?
        let refField: NSTextField?

        init(value: String, placeholder: String, referenceField: NSTextField?) {
            if let referenceField {
                self.searchRow = nil
                let icon = NativeSearchIconView()
                icon.pointSize = 12
                self.refIcon = icon
                self.refField = referenceField
            } else {
                let row = SearchRowView(placeholder: placeholder, language: "en", size: 13, iconSize: 12)
                row.text = value
                self.searchRow = row
                self.refIcon = nil
                self.refField = nil
            }
            super.init(frame: CGRect(x: 0, y: 0, width: 364, height: 52))
            glass.style = .regular
            glass.cornerRadius = 17
            addSubview(glass)
            if let searchRow {
                addSubview(searchRow)
            } else if let refIcon, let refField {
                addSubview(refIcon)
                addSubview(refField)
            }
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            glass.frame = CGRect(x: 0, y: 9, width: bounds.width, height: 34)
            if let searchRow {
                searchRow.frame = CGRect(x: 12, y: 9, width: bounds.width - 24, height: 34)
            } else if let refIcon, let refField {
                refIcon.frame = CGRect(x: 12, y: 14, width: 20, height: 24)
                refField.frame = refField.frame(forAlignmentRect: CGRect(x: 44, y: 14, width: bounds.width - 56, height: 24))
            }
        }
    }

    private final class HostedComposerSceneView: FlippedView {
        let groupLabel = ComposerGroupLabelView()
        let field: NSTextField
        let calendarIcon = OpticalSymbolView(name: "calendar", size: ComposerMetrics.calendarSize, color: DotistDesign.muted)

        init(value: String, placeholder: String, field: NSTextField) {
            self.field = field
            super.init(frame: CGRect(x: 0, y: 0, width: 364, height: 52))
            groupLabel.title = "All"
            groupLabel.language = "en"
            addSubview(groupLabel)
            addSubview(field)
            addSubview(calendarIcon)
        }
        required init?(coder: NSCoder) { nil }
        override func layout() {
            super.layout()
            let innerMinX: CGFloat = 16
            let innerMaxX = max(innerMinX, bounds.width - 11)
            let innerW = innerMaxX - innerMinX
            let rowY = (bounds.height - ComposerMetrics.rowHeight) / 2
            let dateW = ComposerMetrics.rowHeight
            let groupW = min(ceil(groupLabel.intrinsicContentSize.width), max(0, innerW - dateW - 70))
            groupLabel.frame = CGRect(x: innerMinX - 3, y: rowY, width: groupW, height: ComposerMetrics.rowHeight)
            let inputX = innerMinX + groupW + 8
            let inputW = max(0, innerW - groupW - dateW - 16)
            let alignRect = CGRect(x: inputX, y: rowY, width: inputW, height: ComposerMetrics.rowHeight)
            field.frame = field.frame(forAlignmentRect: alignRect)
            calendarIcon.frame = CGRect(x: innerMaxX - dateW, y: rowY, width: dateW, height: ComposerMetrics.rowHeight)
        }
    }

    private final class ReferenceCanvas: NSView {
        override var isFlipped: Bool { true }
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) { NSColor.white.setFill(); bounds.fill() }
    }

    /// Calibrate the fixed Hx baseline using only an ordinary AppKit field.
    /// Never read the production field's drawing rect to position this oracle:
    /// a production translation must fail the absolute-position comparison.
    private func referenceBaseline(for reference: NSTextField, rowHeight: CGFloat, backing: CGFloat) throws -> CGFloat {
        let font = try XCTUnwrap(reference.font)
        let lineHeight = NSLayoutManager().defaultLineHeight(for: font)
        let label = NSTextField(frame: CGRect(x: 0, y: 0, width: 280, height: lineHeight))
        label.isBordered = false; label.isBezeled = false; label.drawsBackground = false
        label.usesSingleLineMode = false; label.cell?.wraps = false; label.cell?.isScrollable = true
        label.maximumNumberOfLines = 1; label.lineBreakMode = .byClipping; label.font = font
        if reference.stringValue.isEmpty {
            label.placeholderAttributedString = NSAttributedString(string: "Hx", attributes: [
                .font: font, .foregroundColor: NSColor.gray])
        } else { label.stringValue = "Hx"; label.textColor = reference.textColor }
        let canvas = ReferenceCanvas(frame: CGRect(x: 0, y: 0, width: 280, height: lineHeight + 16))
        canvas.appearance = reference.effectiveAppearance
        canvas.addSubview(label)
        func center(scale: CGFloat) throws -> CGFloat {
            let raw = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(ceil(canvas.bounds.width * scale)), pixelsHigh: Int(ceil(canvas.bounds.height * scale)),
                bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            let image = raw.retagging(with: reference.window?.colorSpace ?? .sRGB) ?? raw
            image.size = canvas.bounds.size
            image.bitmapData?.initialize(repeating: 0, count: image.bytesPerRow * image.pixelsHigh)
            canvas.cacheDisplay(in: canvas.bounds, to: image)
            return try XCTUnwrap(glyphMask(image)).visibleBounds.midY / scale
        }
        let nativeBaseline = NSLayoutManager().defaultBaselineOffset(for: font)
        let center = try (center(scale: 1) + center(scale: max(2, backing))) / 2
        return ((rowHeight / 2 + nativeBaseline - center) * backing).rounded() / backing
    }

    private func alignReference<V: NSView>(_ reference: NSTextField, in fixture: NativeRenderingFixture<V>,
                                           rowHeight: CGFloat, rowOriginY: CGFloat = 0) throws -> CGFloat {
        let baseline = try referenceBaseline(for: reference, rowHeight: rowHeight, backing: fixture.window.backingScaleFactor)
        let nativeBaseline = NSLayoutManager().defaultBaselineOffset(for: try XCTUnwrap(reference.font))
        let line = fixture.host.convert(try XCTUnwrap(reference.cell).drawingRect(forBounds: reference.bounds), from: reference)
        // The capture container is y-up; the host view's line coordinates are y-down.
        fixture.host.frame.origin.y += line.minY - (rowOriginY + baseline - nativeBaseline)
        return baseline
    }

    private func field(value: String, placeholder: String, reference: Bool, size: CGFloat = 13, language: String = "en") -> NSTextField {
        let field: NSTextField = reference ? NSTextField(frame: .zero) : ComposerTextField()
        let sample = value.isEmpty ? placeholder : value
        field.isEditable = true; field.isSelectable = true
        field.isBordered = false; field.isBezeled = false; field.drawsBackground = false
        field.maximumNumberOfLines = 1; field.usesSingleLineMode = false; field.cell?.wraps = false; field.cell?.isScrollable = true; field.lineBreakMode = .byClipping
        let font = DotistDesign.nativeFont(size, language: language)
        if let composer = field as? ComposerTextField {
            composer.rowHeight = size == 22 ? 30 : 24
            composer.configure(font: font, reference: sample)
        } else { field.font = font }
        field.focusRingType = .none
        field.textColor = .black
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: font, .foregroundColor: NSColor.gray])
        field.stringValue = value
        return field
    }

    private func ink(_ image: NSBitmapImageRep) -> [UInt8] {
        (0..<image.pixelsHigh).flatMap { y in
            (0..<image.pixelsWide).map { x in
                guard let c = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { return UInt8(0) }
                return UInt8((255 * c.alphaComponent * (1 - min(c.redComponent, c.greenComponent, c.blueComponent))).rounded())
            }
        }
    }

    private func hostedReference(value: String, placeholder: String) -> NSTextField {
        let field = field(value: value, placeholder: placeholder, reference: true)
        let font = DotistDesign.nativeFont(13, language: "en")
        field.textColor = DotistDesign.ink
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: font, .foregroundColor: DotistDesign.faint])
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.identifier = NSUserInterfaceItemIdentifier("composer-native-reference")
        return field
    }

    private func hostedScene(search: Bool, value: String, placeholder: String, reference: Bool) -> NSView {
        if search {
            return HostedSearchSceneView(
                value: value,
                placeholder: placeholder,
                referenceField: reference ? hostedReference(value: value, placeholder: placeholder) : nil
            )
        } else {
            let inputField: NSTextField
            if reference {
                inputField = hostedReference(value: value, placeholder: placeholder)
            } else {
                let composer = ComposerTextField()
                let font = DotistDesign.nativeFont(13, language: "en")
                composer.configure(font: font, reference: value.isEmpty ? placeholder : value)
                composer.textColor = DotistDesign.ink
                composer.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: font, .foregroundColor: DotistDesign.faint])
                composer.stringValue = value
                inputField = composer
            }
            return HostedComposerSceneView(value: value, placeholder: placeholder, field: inputField)
        }
    }

    private struct GlyphMask {
        let bounds: CGRect
        let visibleBounds: CGRect
        let pixels: [UInt8]
    }

    private func glyphMask(_ image: NSBitmapImageRep, xRange: Range<Int>? = nil, material: Bool = false) -> GlyphMask? {
        let pixels = ink(image)
        let columns = xRange ?? 0..<image.pixelsWide
        var left = image.pixelsWide, right = -1, top = image.pixelsHigh, bottom = -1
        var visibleTop = image.pixelsHigh, visibleBottom = -1
        for y in 0..<image.pixelsHigh {
            for x in columns {
                let value = pixels[y * image.pixelsWide + x]
                if value > (material ? 63 : 24) {
                    left = min(left, x); right = max(right, x); top = min(top, y); bottom = max(bottom, y)
                }
                if value > 51 { visibleTop = min(visibleTop, y); visibleBottom = max(visibleBottom, y) }
            }
        }
        guard right >= left else { return nil }
        let cropped = (top...bottom).flatMap { y in (left...right).map { x -> UInt8 in
            let value = pixels[y * image.pixelsWide + x]
            return material ? (value >= 64 ? 255 : 0) : value
        } }
        return GlyphMask(bounds: CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1),
                         visibleBounds: CGRect(x: left, y: visibleTop, width: right - left + 1, height: visibleBottom - visibleTop + 1), pixels: cropped)
    }

    private func differingPixels(_ actual: GlyphMask, _ expected: GlyphMask, allowContourCoverage: Bool = false) -> Int {
        guard actual.bounds.size == expected.bounds.size, actual.pixels.count == expected.pixels.count else {
            return max(actual.pixels.count, expected.pixels.count)
        }
        let width = Int(actual.bounds.width), height = Int(actual.bounds.height)
        func unoccupied(_ x: Int, _ y: Int) -> Bool {
            guard x >= 0, y >= 0, x < width, y < height else { return true }
            return min(actual.pixels[y * width + x], expected.pixels[y * width + x]) == 0
        }
        return actual.pixels.indices.filter { index in
            let a = actual.pixels[index], b = expected.pixels[index]
            guard abs(Int(a) - Int(b)) > 2 else { return false }
            // Two gray levels are the existing bitmap noise tolerance. Missing
            // or additional stroke samples remain failures at every scale.
            // Occupancy means nonzero coverage, including very faint contours;
            // the noise tolerance applies to differences, not to occupancy.
            guard allowContourCoverage, min(a, b) > 0 else { return true }
            let x = index % width, y = index / width
            let contour = unoccupied(x - 1, y) || unoccupied(x + 1, y)
                || unoccupied(x, y - 1) || unoccupied(x, y + 1)
            return !contour // Interior tones must still match exactly.
        }.count
    }

    private func assertSingleNativeRun(_ actual: NSBitmapImageRep, reference: NSBitmapImageRep,
                                       fieldFrame: CGRect, scale: CGFloat, material: Bool, backingScale: CGFloat? = nil, message: String,
                                       file: StaticString = #filePath, line: UInt = #line) throws {
        let columns = max(0, Int(fieldFrame.minX * scale))..<min(actual.pixelsWide, Int(fieldFrame.maxX * scale))
        let observed = glyphMask(actual, xRange: columns, material: material)
        let expected = try XCTUnwrap(glyphMask(reference, xRange: columns, material: material), "Independent native reference must render glyphs: " + message, file: file, line: line)
        let actualMask = try XCTUnwrap(observed, message, file: file, line: line)
        // The stock reference has no production geometry overrides. At the
        // physical window's backing scale every glyph tone and the absolute
        // optical axis must match. Alternate capture scales retain full support,
        // bounds and interior-tone checks; contour coverage is sample-phase
        // dependent, as the fractional-raster witness below demonstrates.
        XCTAssertGreaterThan(expected.pixels.filter { $0 > 24 }.count, 30, "Native reference must render glyphs", file: file, line: line)
        XCTAssertEqual(actualMask.bounds.size, expected.bounds.size, message, file: file, line: line)
        let nativeScale = backingScale == nil || backingScale == scale
        let differences = differingPixels(actualMask, expected, allowContourCoverage: !nativeScale)
        XCTAssertEqual(actualMask.pixels.count, expected.pixels.count, message, file: file, line: line)
        XCTAssertEqual(differences, 0, message, file: file, line: line)
        if nativeScale {
            XCTAssertEqual(actualMask.bounds.origin, expected.bounds.origin, "Absolute native glyph position: " + message, file: file, line: line)
        }
        if (differences != 0 || actualMask.bounds.size != expected.bounds.size),
           let dir = TestArtifacts.optionalDirectory(subdir: "composer-regression") {
            let path = dir.appendingPathComponent("dotist-composer-mismatch-" + UUID().uuidString)
            try XCTUnwrap(actual.representation(using: .png, properties: [:])).write(to: path.appendingPathExtension("actual.png"))
            try XCTUnwrap(reference.representation(using: .png, properties: [:])).write(to: path.appendingPathExtension("reference.png"))
            print("Composer mismatch \(message): actual=\(actualMask.bounds), reference=\(expected.bounds), artifacts=\(path.path)")
        }
    }

    func testComposerAndSettingsSearchTopologyMatchNativePainter() async throws {
        let directory = TestArtifacts.optionalDirectory(subdir: "composer-regression")
        for search in [false, true] {
            for value in ["", "Existing gyp"] {
                let a = NativeRenderingFixture(
                    hostedScene(search: search, value: value, placeholder: "Jot something down", reference: false),
                    size: CGSize(width: 364, height: 52),
                    appearance: .aqua,
                    backgroundColor: .white
                )
                let b = NativeRenderingFixture(
                    hostedScene(search: search, value: value, placeholder: "Jot something down", reference: true),
                    size: CGSize(width: 364, height: 52),
                    appearance: .aqua,
                    backgroundColor: .white
                )
                defer { a.close(); b.close() }
                let actual = try XCTUnwrap(a.descendants(ComposerTextField.self).first)
                let reference = try XCTUnwrap(b.descendants(NSTextField.self).first { $0.identifier?.rawValue == "composer-native-reference" })
                _ = try alignReference(reference, in: b, rowHeight: 24, rowOriginY: 14)
                for focused in [false, true, false] {
                    for (fixture, field) in [(a, actual as NSTextField), (b, reference)] {
                        XCTAssertTrue(fixture.window.makeFirstResponder(focused ? field : nil))
                        if focused {
                            let editor = try XCTUnwrap(field.currentEditor() as? NSTextView, "\(field === actual ? "production" : "reference") field must own its editor; first responder=\(String(describing: fixture.window.firstResponder))")
                            editor.insertionPointColor = .clear
                            editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
                        }
                    }
                    for scale: CGFloat in [1, 2] {
                        let expected = try await b.capture(scale: scale)
                        let observed = try await a.capture(scale: scale)
                        let frame = a.host.convert(actual.alignmentRect(forFrame: actual.bounds), from: actual)
                        if value.isEmpty && focused, let directory {
                            let name = "search\(search)-placeholder-focused-bitmap\(Int(scale))"
                            try XCTUnwrap(observed.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + "-actual.png"))
                            try XCTUnwrap(expected.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + "-reference.png"))
                        }
                        try assertSingleNativeRun(observed, reference: expected, fieldFrame: frame, scale: scale, material: true,
                            backingScale: a.window.backingScaleFactor,
                            message: "search=\(search), value=\(value), focused=\(focused), capture=\(scale)x, backing=\(a.window.backingScaleFactor)x")
                    }
                }
            }
        }
    }

    func testEmptyPlaceholderAndValueMatchSingleNativePainterAcrossFocusAndScales() async throws {
        let saved = DotistDesign.fontPreferences
        defer { DotistDesign.fontPreferences = saved }
        let directory = TestArtifacts.optionalDirectory(subdir: "composer-regression")
        var captures = ["family,size,case,focused,windowBacking,bitmapScale,drawScale,actualCenter,referenceCenter,pixelDifferences,nativeScale,comparisonDifferences"]
        for family in ["atkinson-next", "source-sans-3", "system"] {
            DotistDesign.fontPreferences = .init(sansLatin: family)
            for size: CGFloat in [13, 14, 22] {
                for (caseIndex, (value, placeholder, language)) in [("", "", "en"), ("", "Jot something down", "en"), ("", "写下一件小事", "zh-CN"),
                    ("", "Notez quelque chose", "fr"), ("Jot something down", "placeholder", "en"), ("Arbeit gyp", "placeholder", "de")].enumerated() {
                    let actual = field(value: value, placeholder: placeholder, reference: false, size: size, language: language)
                    let reference = field(value: value, placeholder: placeholder, reference: true, size: size, language: language)
                    let height: CGFloat = size == 22 ? 30 : 24
                    let a = NativeRenderingFixture(FieldContainerView(field: actual, height: height),
                        size: CGSize(width: 280, height: height), appearance: .aqua, backgroundColor: .white)
                    let b = NativeRenderingFixture(FieldContainerView(field: reference, height: height),
                        size: CGSize(width: 280, height: height), appearance: .aqua, backgroundColor: .white)
                    defer { a.close(); b.close() }
                    let baseline = try alignReference(reference, in: b, rowHeight: height)
                    let alignment = actual.alignmentRect(forFrame: actual.frame)
                    XCTAssertEqual(alignment.height, height, accuracy: 0.01, "Native line padding must preserve the row height")
                    XCTAssertNotNil(actual.hitTest(CGPoint(x: alignment.midX, y: alignment.midY)))
                    XCTAssertNil(actual.hitTest(CGPoint(x: alignment.midX, y: alignment.minY - 1)), "Line-box padding must not intercept adjacent rows")
                    for focused in [false, true, false] {
                        for (fixture, field) in [(a, actual as NSTextField), (b, reference)] {
                            XCTAssertTrue(fixture.window.makeFirstResponder(focused ? field : nil))
                            if focused {
                                let editor = try XCTUnwrap(field.currentEditor() as? NSTextView)
                                XCTAssertTrue(fixture.window.firstResponder === editor)
                                if field === actual {
                                    let composerEditor = try XCTUnwrap(editor as? ComposerFieldEditor)
                                    XCTAssertTrue(composerEditor.composer === actual)
                                }
                                editor.insertionPointColor = .clear
                                editor.setSelectedRange(NSRange(location: (value as NSString).length, length: 0))
                            } else { XCTAssertNil(field.currentEditor()) }
                        }
                        let line = a.host.convert(actual.cell!.drawingRect(forBounds: actual.bounds), from: actual)
                        XCTAssertEqual(line.minY + NSLayoutManager().defaultBaselineOffset(for: actual.font!), baseline,
                                       accuracy: 0.01, "Fixed Hx baseline, independent of string and focus")
                        let backingScale = a.window.backingScaleFactor
                        // Inspect the actual UI raster before requesting any
                        // alternative sampling of that same native hierarchy.
                        for scale in [backingScale] + [CGFloat(1), 2].filter({ $0 != backingScale }) {
                            let expected = try await b.capture(scale: scale)
                            let observed = try await a.capture(scale: scale)
                            let frame = a.host.convert(actual.alignmentRect(forFrame: actual.bounds), from: actual)
                            let am = glyphMask(observed), bm = glyphMask(expected)
                            let differences = zip(am?.pixels ?? [], bm?.pixels ?? []).filter { abs(Int($0.0) - Int($0.1)) > 2 }.count
                            let comparisonDifferences = am.flatMap { actualMask in bm.map { differingPixels(actualMask, $0, allowContourCoverage: scale != backingScale) } } ?? 0
                            captures.append("\(family),\(size),\(caseIndex),\(focused),\(a.window.backingScaleFactor),\(scale),\(a.lastDrawingScale.map { String(describing: $0) } ?? "cached"),\(am.map { $0.visibleBounds.midY / scale } ?? -1),\(bm.map { $0.visibleBounds.midY / scale } ?? -1),\(differences),\(scale == backingScale),\(comparisonDifferences)")
                            if family == "system" && size == 14, let directory {
                                let name = "system14-case\(caseIndex)-focus\(focused)-bitmap\(Int(scale))"
                                try XCTUnwrap(observed.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + "-actual.png"))
                                try XCTUnwrap(expected.representation(using: .png, properties: [:])).write(to: directory.appendingPathComponent(name + "-reference.png"))
                            }
                            if value.isEmpty && placeholder.isEmpty {
                                XCTAssertNil(glyphMask(expected), "Empty native field must have no glyphs")
                                XCTAssertNil(glyphMask(observed), "Empty production field must have no glyphs")
                            } else {
                                try assertSingleNativeRun(observed, reference: expected, fieldFrame: frame, scale: scale, material: false, backingScale: backingScale,
                                    message: "\(family), \(size)pt, value=\(value), placeholder=\(placeholder), focused=\(focused), capture=\(scale)x, backing=\(a.window.backingScaleFactor)x")
                            }
                        }
                    }
                }
            }
        }
        if let directory {
            try captures.joined(separator: "\n").write(to: directory.appendingPathComponent("capture-scales.csv"), atomically: true, encoding: .utf8)
        }
    }

    func testFrenchPlaceholderMatchesNativePainterAtBothBackingScales() async throws {
        let saved = DotistDesign.fontPreferences
        defer { DotistDesign.fontPreferences = saved }
        DotistDesign.fontPreferences = .init(sansLatin: "system")
        for backing: CGFloat in [1, 2] {
            let actual = field(value: "", placeholder: "Notez quelque chose", reference: false, size: 14, language: "fr")
            let reference = field(value: "", placeholder: "Notez quelque chose", reference: true, size: 14, language: "fr")
            let a = NativeRenderingFixture(FieldContainerView(field: actual, height: 24),
                size: CGSize(width: 280, height: 24), simulatedBackingScale: backing, appearance: .aqua, backgroundColor: .white)
            let b = NativeRenderingFixture(FieldContainerView(field: reference, height: 24),
                size: CGSize(width: 280, height: 24), simulatedBackingScale: backing, appearance: .aqua, backgroundColor: .white)
            defer { a.close(); b.close() }
            _ = try alignReference(reference, in: b, rowHeight: 24)
            for focused in [false, true, false] {
                for (fixture, field) in [(a, actual as NSTextField), (b, reference)] {
                    XCTAssertTrue(fixture.window.makeFirstResponder(focused ? field : nil))
                    if focused { try XCTUnwrap(field.currentEditor() as? NSTextView).insertionPointColor = .clear }
                }
                for scale: CGFloat in [1, 2] {
                    let expected = try await b.capture(scale: scale)
                    let observed = try await a.capture(scale: scale)
                    try assertSingleNativeRun(observed, reference: expected,
                        fieldFrame: a.host.convert(actual.alignmentRect(forFrame: actual.bounds), from: actual), scale: scale, material: false,
                        backingScale: backing, message: "French placeholder, backing=\(backing), capture=\(scale), focused=\(focused)")
                }
            }
        }
    }

    func testFractionalRasterPhaseChangesContourCoverageWithoutChangingShape() throws {
        let sourceScale: CGFloat = 2
        func raster(scale: CGFloat, phase: CGFloat, missingStroke: Bool = false, ghost: Bool = false) throws -> GlyphMask {
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(32 * scale), pixelsHigh: Int(32 * scale), bitsPerSample: 8,
                samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = CGSize(width: 32, height: 32)
            NSGraphicsContext.saveGraphicsState()
            defer { NSGraphicsContext.restoreGraphicsState() }
            let graphics = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: bitmap))
            NSGraphicsContext.current = graphics
            graphics.shouldAntialias = true
            NSColor.white.setFill(); CGRect(x: 0, y: 0, width: 32, height: 32).fill()
            let rect = CGRect(x: 4, y: 5 + phase, width: 10, height: 13 + 1 / sourceScale)
            NSColor.black.setFill(); NSBezierPath(rect: rect).fill()
            if missingStroke {
                NSColor.white.setFill(); NSBezierPath(rect: CGRect(x: 8, y: 10 + phase, width: 1, height: 1)).fill()
            }
            if ghost {
                NSColor.black.withAlphaComponent(0.5).setFill()
                NSBezierPath(rect: rect.offsetBy(dx: 1, dy: 0)).fill()
            }
            return try XCTUnwrap(glyphMask(bitmap))
        }
        // This is a controlled bitmap witness, not a claim of a Retina screen.
        // An integer native-pixel translation becomes fractional at 1x.
        let nativeA = try raster(scale: sourceScale, phase: 0)
        let nativeB = try raster(scale: sourceScale, phase: 1 / sourceScale)
        XCTAssertEqual(differingPixels(nativeA, nativeB), 0)
        let sampledA = try raster(scale: 1, phase: 0)
        let sampledB = try raster(scale: 1, phase: 1 / sourceScale)
        XCTAssertEqual(sampledA.bounds.size, sampledB.bounds.size)
        XCTAssertGreaterThan(differingPixels(sampledA, sampledB), 0, "Fractional sampling changes edge coverage")
        XCTAssertNotEqual(sampledA.visibleBounds.midY, nativeA.visibleBounds.midY / sourceScale,
                          "Thresholded ink bounds are not invariant under sampling")
        XCTAssertEqual(differingPixels(sampledA, sampledB, allowContourCoverage: true), 0)
        XCTAssertGreaterThan(differingPixels(try raster(scale: 1, phase: 0, missingStroke: true), sampledA, allowContourCoverage: true), 0)
        XCTAssertGreaterThan(differingPixels(try raster(scale: 1, phase: 0, ghost: true), sampledA, allowContourCoverage: true), 0)
    }

    func testBindingRefreshPreservesMarkedTextSelectionAndNativeCommands() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-composer-ime-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch(); patch.language = "fr"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "composer-ime")
        let state = TaskPanelState(scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {},
            primary: false
        )
        let fixture = NativeRenderingFixture(panel, size: CGSize(width: 364, height: 480), appearance: .aqua, backgroundColor: .white)
        defer { fixture.close() }
        let field = panel.composerField
        XCTAssertTrue(fixture.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertTrue(panel.composerFocused, "An empty composer needs its focus appearance before the first edit")
        editor.setMarkedText("にほん", selectedRange: NSRange(location: 3, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(panel.composerComposing)
        let marked = editor.markedRange()
        let selection = editor.selectedRanges
        panel.composerText = "stale binding" // Exercise a genuinely conflicting refresh during composition.
        panel.updateComposerBar()
        _ = try await fixture.capture(scale: 2)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.markedRange(), marked)
        XCTAssertEqual(editor.selectedRanges, selection)
        XCTAssertEqual(editor.string, "にほん")
        XCTAssertFalse(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        XCTAssertFalse(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertTrue(model.tasks.isEmpty)
        editor.unmarkText()
        XCTAssertFalse(panel.composerComposing)
        editor.setSelectedRange(NSRange(location: 1, length: 1))
        let selected = editor.selectedRanges
        panel.composerText = editor.string
        panel.updateComposerBar()
        _ = try await fixture.capture(scale: 2)
        XCTAssertEqual(editor.selectedRanges, selected)
        XCTAssertFalse(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertTab(_:))))
        XCTAssertTrue(panel.control(field, textView: editor, doCommandBy: #selector(NSResponder.insertNewline(_:))))
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertEqual(model.tasks.count, 1)
        XCTAssertEqual(model.tasks.first?.title, "にほん")
        XCTAssertTrue(editor.allowsUndo)
        let undo = try XCTUnwrap(editor.undoManager)
        undo.removeAllActions()
        let before = editor.string
        editor.insertText("undo", replacementRange: NSRange(location: 0, length: 0))
        editor.breakUndoCoalescing()
        XCTAssertTrue(undo.canUndo)
        undo.undo()
        XCTAssertEqual(editor.string, before)
        XCTAssertTrue(fixture.window.makeFirstResponder(nil))
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        XCTAssertFalse(panel.composerFocused)
    }

    func testQuickInputShowsOnlyCommittedDateAndKeepsNativeCommands() async throws {
        let savedQuickGroup = UserDefaults.standard.object(forKey: "dotist.quick.group")
        defer {
            if let savedQuickGroup {
                UserDefaults.standard.set(savedQuickGroup, forKey: "dotist.quick.group")
            } else {
                UserDefaults.standard.removeObject(forKey: "dotist.quick.group")
            }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-quick-ime-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addGroup(name: "Work")
        var patch = DotistSettingsPatch(); patch.language = "zh-CN"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        var closes = 0
        let quickAdd = QuickAddView(model: model, close: { closes += 1 })
        let fixture = NativeRenderingFixture(quickAdd, size: CGSize(width: 520, height: 108), appearance: .aqua, backgroundColor: .white)
        defer { fixture.close() }
        let field = try XCTUnwrap(fixture.descendants(ComposerTextField.self).first)
        let dueButton = try XCTUnwrap(fixture.descendants(DotistPlainButton.self).first { $0.accessibilityIdentifier() == "quick-add-due" })
        XCTAssertTrue(fixture.window.makeFirstResponder(field))
        let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor)
        let noReplacement = NSRange(location: NSNotFound, length: 0)
        editor.setMarkedText("明天核对样稿", selectedRange: NSRange(location: 6, length: 0), replacementRange: noReplacement)
        XCTAssertFalse(dueButton.isEnabled, "Due button must disable while IME composition is active")
        XCTAssertNil(TaskEntryDate().resolve(editor.string, composing: true).day)

        model.objectWillChange.send()
        _ = try await fixture.capture(scale: 2)
        XCTAssertTrue(editor.hasMarkedText())
        XCTAssertEqual(editor.string, "明天核对样稿")
        let returnKey = #selector(NSResponder.insertNewline(_:))
        let tabKey = #selector(NSResponder.insertTab(_:))
        let escapeKey = #selector(NSResponder.cancelOperation(_:))
        for command in [returnKey, tabKey, escapeKey] {
            XCTAssertFalse(quickAdd.control(field, textView: editor, doCommandBy: command))
        }
        XCTAssertEqual(closes, 0)
        XCTAssertTrue(model.tasks.isEmpty)

        editor.insertText("明天核对样稿 #客户", replacementRange: noReplacement)
        XCTAssertFalse(editor.hasMarkedText())
        XCTAssertTrue(dueButton.isEnabled)
        XCTAssertEqual(field.stringValue, "明天核对样稿 #客户")
        XCTAssertNotNil(TaskEntryDate().resolve(field.stringValue, composing: false).day)
        XCTAssertTrue(quickAdd.control(field, textView: editor, doCommandBy: tabKey))
        XCTAssertTrue(quickAdd.control(field, textView: editor, doCommandBy: returnKey))
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(closes, 1)
        XCTAssertEqual(model.tasks.count, 1)
        XCTAssertNotNil(model.tasks.first?.dueDate)
    }
}
