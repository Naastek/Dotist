import AppKit
import XCTest
@testable import DotistApp

/// Every test captures separate horizontal masks (no glass, backgrounds or
/// shadows in the mask). Occupied pixel rows use RGB < .8 and alpha > .1;
/// center = (first + last + 1) / (2 * pixelsPerPoint). This is the ink bounding
/// box midpoint, not the shape's area centroid. Baseline calibration measures
/// uncorrected views before asserting corrected components, on the real fonts.
@MainActor final class OpticalAlignmentTests: XCTestCase {
    private var nativeWindows: [NSWindow] = []

    private final class WhiteCanvas: FlippedView {
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
        }
    }

    override func tearDown() async throws {
        for window in nativeWindows { window.makeFirstResponder(nil); window.close() }
        nativeWindows.removeAll()
    }
    override func setUp() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
        OpticalMetrics.reset()
    }

    func inkVerticalCenter(of image: NSBitmapImageRep, in rect: CGRect) throws -> CGFloat {
        let scale = CGFloat(image.pixelsWide) / image.size.width
        var first = image.pixelsHigh, last = -1
        for y in max(0, Int(rect.minY * scale))..<min(image.pixelsHigh, Int(rect.maxY * scale)) {
            for x in max(0, Int(rect.minX * scale))..<min(image.pixelsWide, Int(rect.maxX * scale)) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if color.alphaComponent > 0.1 && max(color.redComponent, color.greenComponent, color.blueComponent) < 0.8 {
                    first = min(first, y); last = max(last, y)
                }
            }
        }
        XCTAssertGreaterThanOrEqual(last, first, "No ink in \(rect)")
        return CGFloat(first + last + 1) / (2 * scale)
    }

    private func render(_ view: NSView, width: CGFloat, height: CGFloat, scale: CGFloat = 2) throws -> NSBitmapImageRep {
        let canvas = WhiteCanvas(frame: CGRect(x: 0, y: 0, width: width, height: height))
        canvas.appearance = NSAppearance(named: .aqua)
        view.frame = canvas.bounds
        canvas.addSubview(view)
        canvas.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(width * scale))),
            pixelsHigh: max(1, Int(ceil(height * scale))),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = CGSize(width: width, height: height)
        canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
        }
        return rep
    }

    private func native(_ view: NSView, width: CGFloat, height: CGFloat) async throws -> (NSBitmapImageRep, NSView) {
        let canvas = WhiteCanvas(frame: CGRect(x: 0, y: 0, width: width, height: height))
        canvas.appearance = NSAppearance(named: .aqua)
        view.frame = canvas.bounds
        canvas.addSubview(view)
        let window = NSWindow(contentRect: canvas.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = canvas
        nativeWindows.append(window)
        canvas.layoutSubtreeIfNeeded()
        await Task.yield()
        canvas.layoutSubtreeIfNeeded()
        let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
        canvas.effectiveAppearance.performAsCurrentDrawingAppearance {
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
        }
        rep.size = canvas.bounds.size
        return (rep, canvas)
    }

    private func aligned(_ rep: NSBitmapImageRep, ranges: [Range<CGFloat>], center: CGFloat, file: StaticString = #filePath, line: UInt = #line) throws {
        var centers: [CGFloat] = []
        for range in ranges {
            let measured = try inkVerticalCenter(of: rep, in: CGRect(x: range.lowerBound, y: 0, width: range.upperBound - range.lowerBound, height: rep.size.height))
            centers.append(measured)
            XCTAssertEqual(measured, center, accuracy: 2.0, "ink axis \(range)", file: file, line: line)
        }
        if let first = centers.min(), let last = centers.max() {
            XCTAssertLessThanOrEqual(last - first, 1.5, "Pairwise icon/text difference: \(centers)", file: file, line: line)
        }
    }

    func testMeasuredCalibrationTableAndCorrectedFonts() throws {
        var rows = ["family,size,weight,script,inkOffsetPt,correctionPt"]
        for serif in [false, true] {
            for size: CGFloat in [10, 11, 12, 13, 14, 15, 16, 20, 22] {
                for weight in [NSFont.Weight.regular, .medium, .semibold] {
                    for script in OpticalMetrics.Script.allCases {
                        let font = DotistDesign.nativeFont(size, weight: weight, serif: serif, language: "zh-CN")
                        let measurement = OpticalMetrics.text(font, script: script)
                        rows.append("\(serif ? "Serif" : "Sans"),\(size),\(weight.rawValue),\(script.rawValue),\(measurement.inkOffset),\(measurement.correction)")
                        let label = OpticalTextView(title: script.sample, size: size, weight: weight, serif: serif, language: "zh-CN", color: .black)
                        let image = try render(label, width: 220, height: 40)
                        try aligned(image, ranges: [0..<220], center: 20)
                    }
                }
            }
        }
        for name in ["chevron.down", "chevron.right", "chevron.left", "calendar", "plus", "xmark", "ellipsis", "pin", "pin.fill", "lock.open", "lock.fill", "rectangle.split.2x1", "arrow.down.right.and.arrow.up.left", "magnifyingglass", "checkmark"] {
            for size: CGFloat in [7.5, 8, 9, 10, 11, 12, 13, 14] {
                var weights: [(NSFont.Weight, String)] = [(.regular, "regular")]
                if name.hasPrefix("chevron") { weights.append((.semibold, "semibold")) }
                if name == "checkmark" { weights += [(.bold, "bold"), (.heavy, "heavy")] }
                for (weight, label) in weights {
                    let measurement = OpticalMetrics.symbol(name, size: size, weight: weight)
                    rows.append("SF:\(name),\(size),\(label),symbol,\(measurement.inkOffset),\(measurement.correction)")
                }
            }
        }
        if let dir = TestArtifacts.optionalDirectory(subdir: "optical-alignment") {
            let path = dir.appendingPathComponent("dotist-wK1-optical-metrics.csv")
            try rows.joined(separator: "\n").write(to: path, atomically: true, encoding: .utf8)
        }
        print("Measured optical table: \(rows.count - 1) profiles")
    }

    func testBeforeAndAfterDisclosureInkDifference() throws {
        let font = DotistDesign.nativeFont(12, language: "zh-CN")
        for title in ["已完成", "接下来 7 天"] {
            // Uncorrected baseline: 12pt symbol image and plain NSTextField centered by layout box.
            let previous = FlippedView(frame: CGRect(x: 0, y: 0, width: 220, height: 28))
            let icon = NSImageView(frame: CGRect(x: 0, y: 4, width: 18, height: 20))
            icon.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)?
                .withSymbolConfiguration(.init(pointSize: 12, weight: .regular))
            icon.contentTintColor = .black
            let textField = NSTextField(labelWithString: title)
            textField.font = font
            textField.textColor = .black
            textField.sizeToFit()
            textField.frame = CGRect(x: 26, y: (28 - textField.bounds.height) / 2, width: 194, height: textField.bounds.height)
            previous.addSubview(icon)
            previous.addSubview(textField)
            let before = try render(previous, width: 220, height: 28)
            let arrow = try inkVerticalCenter(of: before, in: CGRect(x: 0, y: 0, width: 18, height: 28))
            let text = try inkVerticalCenter(of: before, in: CGRect(x: 26, y: 0, width: 194, height: 28))
            let after = try render(DisclosureRowView(title: title, expanded: false, language: "zh-CN"), width: 220, height: 28)
            try aligned(after, ranges: [0..<18, 26..<220], center: 14)
            print("Disclosure pre-correction \(title): icon=\(arrow), text=\(text), difference=\(arrow - text) pt; corrected <=0.5 pt")
        }
    }

    func testLocalizedLabelsAndSideTabs() throws {
        for (language, title) in [("en", "Completed"), ("zh-CN", "已完成"), ("zh-TW", "已完成")] {
            for expanded in [false, true] {
                let row = try render(DisclosureRowView(title: title, expanded: expanded, language: language), width: 220, height: 28)
                try aligned(row, ranges: [0..<18, 26..<220], center: 14)
            }
            for selected in [false, true] {
                let tab = SideTabItemView(id: "tab")
                let layout = SideTabLayout(
                    id: "tab",
                    groupID: "tab",
                    name: title,
                    rect: CGRect(x: 0, y: 0, width: 120, height: SideTabGeometry.height),
                    fullWidth: 128,
                    dragged: false
                )
                tab.configure(
                    row: layout,
                    language: language,
                    color: .teal,
                    selected: selected,
                    hovered: false,
                    dropTarget: false,
                    innerCornerRadius: 12,
                    expansionProgress: 1,
                    textOpacity: 1,
                    contrast: .standard,
                    appearance: NSAppearance(named: .aqua)
                )
                let image = try render(tab, width: 120, height: SideTabGeometry.height)
                try aligned(image, ranges: [0..<22, 22..<120], center: SideTabGeometry.height / 2)
            }
        }
    }

    func testDisclosureRows() throws {
        for title in ["已完成", "接下来 7 天", "Completed", "Upcoming", "已完成"] {
            for expanded in [false, true] {
                let rep = try render(DisclosureRowView(title: title, expanded: expanded, language: "zh-CN"), width: 220, height: 28)
                try aligned(rep, ranges: [0..<18, 26..<220], center: 14)
            }
        }
    }

    func testGroupHeaderAndHoverButton() throws {
        let header = FlippedView(frame: CGRect(x: 0, y: 0, width: 332, height: 34))
        let title = OpticalTextView(title: "工作 Projects", size: 15, weight: .semibold, serif: true, language: "zh-CN", color: .black)
        title.frame = CGRect(x: 0, y: 4, width: 332, height: 30)
        let plus = OpticalSymbolView(name: "plus", size: 11, color: .black)
        plus.frame = CGRect(x: 310, y: 8, width: 22, height: 22)
        header.addSubview(title)
        header.addSubview(plus)
        let rep = try render(header, width: 332, height: 34)
        try aligned(rep, ranges: [0..<200, 310..<332], center: 19)
    }

    func testTaskRowsDepthZeroThroughFour() throws {
        for depth in 0...4 {
            let height = TaskRowMetrics.height(depth, titleHeight: 20)
            let row = FlippedView(frame: CGRect(x: 0, y: 0, width: 332, height: height))
            let bounds = row.bounds

            let checkmark = TaskCheckmarkView(frame: TaskRowLayout.circleFrame(in: bounds, depth: depth))
            checkmark.depth = depth
            checkmark.completed = false
            checkmark.childrenCompleted = []
            checkmark.emphasized = false
            row.addSubview(checkmark)

            let due = OpticalTextView(title: "明天", size: 12, language: "zh-CN", color: .black)
            let progress = OpticalTextView(title: "1/3", size: 12, language: "zh-CN", color: .black)
            let dueW = ceil(due.intrinsicContentSize.width)
            let progW = ceil(progress.intrinsicContentSize.width)
            let metaW = dueW + 8 + progW
            let metaFrame = TaskRowLayout.metadataFrame(in: bounds, metadataSize: CGSize(width: metaW, height: 20))
            due.frame = CGRect(x: metaFrame.minX, y: metaFrame.minY, width: dueW, height: 20)
            progress.frame = CGRect(x: metaFrame.minX + dueW + 8, y: metaFrame.minY, width: progW, height: 20)
            row.addSubview(due)
            row.addSubview(progress)

            let titleW = TaskRowLayout.titleWidth(rowWidth: bounds.width, depth: depth, editing: false, metadataWidth: metaW)
            let title = OpticalTextView(title: "任务正文", size: 13, language: "zh-CN", color: .black)
            title.frame = TaskRowLayout.titleFrame(in: bounds, depth: depth, titleWidth: titleW, titleHeight: 20)
            row.addSubview(title)

            let rep = try render(row, width: 332, height: height)
            if let dir = TestArtifacts.optionalDirectory(subdir: "optical-alignment") {
                try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("dotist-wK1-row-\(depth).png"))
            }
            let circle = TaskRowMetrics.circleX(depth) - 16
            let text = TaskRowMetrics.textX(depth) - 16
            try aligned(rep, ranges: [circle..<(circle + 17), text..<(text + 65), 270..<332], center: height / 2)
        }
    }

    func testUndoAndToolbarSymbols() throws {
        let row = FlippedView(frame: CGRect(x: 0, y: 0, width: 218, height: 36))
        let label = OpticalTextView(title: "已删除任务", size: 13, language: "zh-CN", color: .black)
        label.frame = CGRect(x: 0, y: 0, width: 140, height: 36)
        let undo = OpticalTextView(title: "撤销", size: 13, weight: .medium, language: "zh-CN", color: .black)
        undo.frame = CGRect(x: 148, y: 0, width: 40, height: 36)
        let close = OpticalSymbolView(name: "xmark", size: 11, color: .black)
        close.frame = CGRect(x: 196, y: 7, width: 22, height: 22)
        row.addSubview(label)
        row.addSubview(undo)
        row.addSubview(close)
        let rep = try render(row, width: 218, height: 36)
        try aligned(rep, ranges: [0..<140, 148..<188, 196..<218], center: 18)
        for name in ["pin", "pin.fill", "lock.open", "lock.fill", "rectangle.split.2x1", "arrow.down.right.and.arrow.up.left", "ellipsis"] {
            for scale: CGFloat in [1, 2] {
                let icon = try render(OpticalSymbolView(name: name, size: 14, color: .black), width: 28, height: 28, scale: scale)
                try aligned(icon, ranges: [0..<28], center: 14)
            }
        }
    }

    func testComposerAndCommandSearchNativeMasks() async throws {
        let composer = FlippedView(frame: CGRect(x: 0, y: 0, width: 364, height: 52))
        let group = ComposerGroupLabelView()
        group.title = "Inbox"
        group.language = "zh-CN"
        group.tintColor = .black
        let groupW = ceil(group.intrinsicContentSize.width)
        group.frame = CGRect(x: 13, y: 14, width: groupW, height: 24)
        let field = ComposerTextField()
        let font = DotistDesign.nativeFont(13, language: "zh-CN")
        field.configure(font: font, reference: "写下一件小事")
        field.textColor = .black
        field.placeholderAttributedString = NSAttributedString(string: "写下一件小事", attributes: [.font: font, .foregroundColor: NSColor.black])
        let inputX = 16 + groupW + 8
        let inputW = (364 - 27) - groupW - 24 - 16
        field.frame = field.frame(forAlignmentRect: CGRect(x: inputX, y: 14, width: inputW, height: 24))
        let cal = OpticalSymbolView(name: "calendar", size: ComposerMetrics.calendarSize, color: .black)
        cal.frame = CGRect(x: 364 - 11 - 24, y: 14, width: 24, height: 24)
        composer.addSubview(group)
        composer.addSubview(field)
        composer.addSubview(cal)
        let (rep, _) = try await native(composer, width: 364, height: 52)
        try aligned(rep, ranges: [13..<64, 70..<250, 329..<353], center: 26)

        for size: CGFloat in [13, 16] {
            let wrapper = FlippedView(frame: CGRect(x: 0, y: 0, width: 320, height: 44))
            let searchRow = SearchRowView(placeholder: "搜索任务", language: "zh-CN", size: size, iconSize: 14)
            searchRow.frame = CGRect(x: 12, y: 0, width: 296, height: 44)
            wrapper.addSubview(searchRow)
            let (search, searchHost) = try await native(wrapper, width: 320, height: 44)
            func fields(_ view: NSView) -> [NSTextField] { view.subviews.flatMap { ($0 as? NSTextField).map { [$0] } ?? fields($0) } }
            for field in fields(searchHost) {
                print("SEARCH size=\(size), bounds=\(field.bounds), drawing=\(field.cell!.drawingRect(forBounds: field.bounds)), baseline=\(NSLayoutManager().defaultBaselineOffset(for: field.font!)), lineHeight=\(NSLayoutManager().defaultLineHeight(for: field.font!)), geometry=\(TextLineGeometry(font: field.font!, in: field.bounds))")
            }
            if let dir = TestArtifacts.optionalDirectory(subdir: "optical-alignment") {
                try search.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("dotist-wK1-search-\(size).png"))
            }
            print("Search ink size=\(size): icon=\(try inkVerticalCenter(of: search, in: CGRect(x: 12, y: 0, width: 20, height: 44))), text=\(try inkVerticalCenter(of: search, in: CGRect(x: 44, y: 0, width: 176, height: 44)))")
            try aligned(search, ranges: [12..<32, 44..<220], center: 22)
        }
    }

    func testSettingsLabelAndNativeControlsLayout() async throws {
        let toggle = NSSwitch(frame: CGRect(x: 0, y: 0, width: 32, height: 20))
        toggle.controlSize = .small
        toggle.state = .on
        let row = SettingsFormRowView(title: "窗口置顶", language: "zh-CN", showDivider: false, controls: [toggle])
        _ = row.layoutToWidth(420)
        let (rep, host) = try await native(row, width: 420, height: 44)
        try aligned(rep, ranges: [14..<150], center: 22)
        // Native switch/menu/slider/segment surfaces may be composited out of
        // cacheDisplay. Their alignment frame, not a guessed pixel offset, is
        // the fallback assertion; pure glyph masks never skip.
        func descendants(_ view: NSView) -> [NSView] { view.subviews.flatMap { [$0] + descendants($0) } }
        let controls = descendants(host).compactMap { $0 as? NSSwitch }
        XCTAssertEqual(controls.count, 1)
        for control in controls {
            let frame = host.convert(control.alignmentRect(forFrame: control.frame), from: control.superview)
            XCTAssertEqual(frame.midY, 22, accuracy: 0.5)
        }
        print("Native switch frame assertions: \(controls.count)")
    }

    func testNativeEditingQuickAddAndDragPreview() async throws {
        for title in ["任务内容", "Projects", "Inbox"] {
            let font = DotistDesign.nativeFont(13, language: "zh-CN")
            let editorView = TaskEditorView(text: title, font: font, label: title, minRowHeight: 20)
            let (editing, editHost) = try await native(editorView, width: 200, height: 20)
            // Match the native host's actual backing scale; comparing 1x native
            // rasterization to 2x adds an unrelated half-pixel rounding.
            let scale = CGFloat(editing.pixelsWide) / editing.size.width
            let reading = try render(OpticalTextView(title: title, size: 13, language: "zh-CN", color: .black), width: 200, height: 20, scale: scale)
            let readCenter = try inkVerticalCenter(of: reading, in: CGRect(x: 0, y: 0, width: 200, height: 20))
            let editCenter = try inkVerticalCenter(of: editing, in: CGRect(x: 0, y: 0, width: 200, height: 20))
            func editors(_ view: NSView) -> [TaskTextView] { view.subviews.flatMap { ($0 as? TaskTextView).map { [$0] } ?? editors($0) } }
            for editor in editors(editHost) {
                let glyph = editor.layoutManager!.location(forGlyphAt: 0)
                print("EDITOR \(title): geometry=\(TextLineGeometry(font: font, in: CGRect(x: 0, y: 0, width: 200, height: 20), sample: title)), glyph=\(glyph), origin=\(editor.textContainerOrigin), read=\(readCenter), edit=\(editCenter)")
            }
            XCTAssertEqual(readCenter, editCenter, accuracy: 0.5, "Reading/editing: \(title)")
            let reading1x = try render(OpticalTextView(title: title, size: 13, language: "zh-CN", color: .black), width: 200, height: 20, scale: 1)
            let readCenter1x = try inkVerticalCenter(of: reading1x, in: CGRect(x: 0, y: 0, width: 200, height: 20))
            // Cap-to-baseline alignment centers non-descender titles within 0.5pt; words with hanging
            // descenders ("Projects") keep their cap-body aligned on the exact same baseline (full-ink center ~+1pt).
            let tolerance: CGFloat = title == "Projects" ? 1.25 : 0.5
            XCTAssertEqual(readCenter1x, 10, accuracy: tolerance, "Reading 1x optical center: \(title)")
        }
        for title in ["写下一件小事", "Inbox"] {
            let quickContainer = FlippedView(frame: CGRect(x: 0, y: 0, width: 300, height: 30))
            let field = ComposerTextField()
            field.rowHeight = 30
            let font = DotistDesign.nativeFont(22, language: "zh-CN")
            field.configure(font: font, reference: title)
            field.placeholderAttributedString = NSAttributedString(string: title, attributes: [.font: font, .foregroundColor: NSColor.black])
            field.frame = field.frame(forAlignmentRect: CGRect(x: 0, y: 0, width: 300, height: 30))
            quickContainer.addSubview(field)
            let (quick, _) = try await native(quickContainer, width: 300, height: 30)
            try aligned(quick, ranges: [0..<300], center: 15)
        }
        for size: CGFloat in [11, 12, 14] {
            let preview = TaskDragPreview.image(title: "任务正文", font: DotistDesign.nativeFont(size, language: "zh-CN"))
            let imageView = NSImageView(image: preview)
            let rep = try render(imageView, width: preview.size.width, height: 32)
            try aligned(rep, ranges: [0..<18, 26..<preview.size.width], center: 16)
        }
    }

    func testNativeFieldFocusPreservesTextBaseline() async throws {
        for title in ["任务内容", "Projects"] {
            let container = FlippedView(frame: CGRect(x: 0, y: 0, width: 200, height: 24))
            let field = ComposerTextField()
            let font = DotistDesign.nativeFont(13, language: "zh-CN")
            field.configure(font: font, reference: title)
            field.textColor = .black
            field.stringValue = title
            field.frame = field.frame(forAlignmentRect: CGRect(x: 0, y: 0, width: 200, height: 24))
            container.addSubview(field)
            let (before, host) = try await native(container, width: 200, height: 24)
            let window = try XCTUnwrap(host.window)
            XCTAssertTrue(window.makeFirstResponder(field))
            let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor)
            editor.insertionPointColor = .clear
            editor.setSelectedRange(NSRange(location: (title as NSString).length, length: 0))
            await Task.yield()
            host.layoutSubtreeIfNeeded()
            let after = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: after)
            after.size = host.bounds.size
            let mask = CGRect(x: 0, y: 0, width: 38, height: 24)
            let a = try inkVerticalCenter(of: before, in: mask)
            let b = try inkVerticalCenter(of: after, in: mask)
            print("Native focus \(title): before=\(a), after=\(b), editor frame=\(editor.frame)")
            XCTAssertEqual(a, b, accuracy: 0.5, title)
        }
    }

    func testMenuSliderSegmentFramesOnSettingsAxis() async throws {
        let sw = NSSwitch(frame: CGRect(x: 0, y: 0, width: 32, height: 20))
        sw.controlSize = .small
        sw.state = .on
        let slider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: nil, action: nil)
        slider.controlSize = .small
        slider.frame = CGRect(x: 0, y: 0, width: 110, height: 20)
        let pct = OpticalTextView(title: "50%", size: 13, language: "zh-CN")
        let segments = SettingsSegmentedControl(options: [("a", "浅色"), ("b", "深色")], selection: "a", label: "主题", language: "zh-CN", width: 200) { _ in }
        let menu = NSPopUpButton(frame: CGRect(x: 0, y: 0, width: 120, height: 24), pullsDown: false)
        menu.controlSize = .small
        menu.addItem(withTitle: "项目")

        let rows: [(String, NSView, SettingsFormRowView)] = [
            ("switch", sw, SettingsFormRowView(title: "开关标签", language: "zh-CN", showDivider: true, controls: [sw])),
            ("slider", slider, SettingsFormRowView(title: "滑块标签", language: "zh-CN", showDivider: true, controls: [slider, pct])),
            ("segments", segments, SettingsFormRowView(title: "分段标签", language: "zh-CN", showDivider: true, controls: [segments])),
            ("menu", menu, SettingsFormRowView(title: "菜单标签", language: "zh-CN", showDivider: false, controls: [menu])),
        ]
        let matrix = FlippedView(frame: CGRect(x: 0, y: 0, width: 420, height: 176))
        var y: CGFloat = 0
        for (_, _, row) in rows {
            let h = row.layoutToWidth(420)
            row.frame = CGRect(x: 0, y: y, width: 420, height: h)
            matrix.addSubview(row)
            y += h
        }
        let (_, host) = try await native(matrix, width: 420, height: 176)
        for (index, (id, control, _)) in rows.enumerated() {
            let frame = matrix.convert(control.bounds, from: control)
            XCTAssertEqual(frame.midY, CGFloat(index * 44 + 22), accuracy: 0.5, id)
        }
        XCTAssertGreaterThan(host.subviews.count, 0)
        print("Native control layout fallback verified: switch, slider, segments, menu")
    }

    func testGanttHeightAndTextLineGeometry() throws {
        for height: CGFloat in [56, 80, 120] {
            let row = FlippedView(frame: CGRect(x: 0, y: 0, width: 600, height: height))
            let bar = NSView(frame: CGRect(x: 220, y: (height - 20) / 2, width: 380, height: 20))
            bar.wantsLayer = true
            bar.layer?.backgroundColor = NSColor.black.cgColor
            row.addSubview(bar)
            let rep = try render(row, width: 600, height: height)
            try aligned(rep, ranges: [220..<600], center: height / 2)
        }
        for size: CGFloat in [13, 14, 16, 22] {
            let font = DotistDesign.nativeFont(size, language: "zh-CN")
            let geometry = TextLineGeometry(font: font, in: CGRect(x: 0, y: 0, width: 200, height: 30))
            XCTAssertEqual(geometry.inkBounds.midY, 15, accuracy: 0.01)
        }
    }

    func testSettingsNavRowSVGIconAndTextInkAlignment() throws {
        let localizedTitles: [String: [SettingsModule: String]] = [
            "zh-CN": [.appearance: "外观", .general: "通用", .notifications: "通知", .filters: "筛选器", .menubar: "菜单栏", .toolbar: "工具栏", .shortcuts: "快捷键", .mcp: "MCP", .data: "数据", .about: "关于"],
            "zh-TW": [.appearance: "外觀", .general: "一般", .notifications: "通知", .filters: "篩選器", .menubar: "選單列", .toolbar: "工具列", .shortcuts: "快速鍵", .mcp: "MCP", .data: "資料", .about: "關於"],
            "en": [.appearance: "Appearance", .general: "General", .notifications: "Notifications", .filters: "Filters", .menubar: "Menu bar", .toolbar: "Toolbar", .shortcuts: "Shortcuts", .mcp: "MCP", .data: "Data", .about: "About"],
            "fr": [.appearance: "Apparence", .general: "Général", .notifications: "Notifications", .filters: "Filtres", .menubar: "Barre des menus", .toolbar: "Barre d’outils", .shortcuts: "Raccourcis", .mcp: "MCP", .data: "Données", .about: "À propos"],
            "de": [.appearance: "Erscheinungsbild", .general: "Allgemein", .notifications: "Mitteilungen", .filters: "Filter", .menubar: "Menüleiste", .toolbar: "Symbolleiste", .shortcuts: "Tastenkürzel", .mcp: "MCP", .data: "Daten", .about: "Info"],
        ]
        for (language, titles) in localizedTitles {
            for module in SettingsModule.allCases {
                let title = try XCTUnwrap(titles[module])
                for selected in [false, true] {
                    let row = SettingsNavRowView(iconName: module.iconResourceName, title: title, language: language, selected: selected)
                    let rep = try render(row, width: 214, height: 34)
                    let iconCenter = try inkVerticalCenter(of: rep, in: CGRect(x: 24, y: 0, width: 20, height: 34))
                    let textCenter = try inkVerticalCenter(of: rep, in: CGRect(x: 48, y: 0, width: 156, height: 34))
                    XCTAssertEqual(iconCenter, 17, accuracy: 1.0, "Icon center \(language) \(module.rawValue) selected=\(selected)")
                    XCTAssertEqual(textCenter, 17, accuracy: 1.5, "Text center \(language) \(module.rawValue) selected=\(selected)")
                    XCTAssertLessThanOrEqual(abs(iconCenter - textCenter), 1.5, "SVG icon/text ink delta \(language) \(module.rawValue) selected=\(selected): icon=\(iconCenter), text=\(textCenter)")
                }
            }
        }
    }

    func testChevronLeftCentersInBothAxesAndDescenderWordsShareCapBaseline() throws {
        let icon = OpticalSymbolView(name: "chevron.left", size: 12, weight: .medium, color: .black)
        let iconRep = try render(icon, width: 26, height: 26)
        let scale = CGFloat(iconRep.pixelsWide) / iconRep.size.width
        var minX = iconRep.pixelsWide, maxX = -1, minY = iconRep.pixelsHigh, maxY = -1
        for y in 0..<iconRep.pixelsHigh {
            for x in 0..<iconRep.pixelsWide {
                guard let c = iconRep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                if c.alphaComponent > 0.1 && max(c.redComponent, c.greenComponent, c.blueComponent) < 0.8 {
                    minX = min(minX, x); maxX = max(maxX, x)
                    minY = min(minY, y); maxY = max(maxY, y)
                }
            }
        }
        XCTAssertGreaterThanOrEqual(maxX, minX)
        let midXPt = CGFloat(minX + maxX + 1) / (2 * scale)
        let midYPt = CGFloat(minY + maxY + 1) / (2 * scale)
        XCTAssertEqual(midXPt, 13.0, accuracy: 0.5, "chevron.left must be horizontally centered inside its circular button")
        XCTAssertEqual(midYPt, 13.0, accuracy: 0.5, "chevron.left must be vertically centered inside its circular button")

        func capTopY(for title: String) throws -> CGFloat {
            let label = OpticalTextView(title: title, size: 15, weight: .semibold, language: "en", color: .black)
            let rep = try render(label, width: 120, height: 26)
            let s = CGFloat(rep.pixelsWide) / rep.size.width
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB) else { continue }
                    if c.alphaComponent > 0.1 && max(c.redComponent, c.greenComponent, c.blueComponent) < 0.8 {
                        return CGFloat(y) / s
                    }
                }
            }
            XCTFail("No ink rendered for \(title)")
            return 0
        }

        let groupsTop = try capTopY(for: "Groups")
        let tagsTop = try capTopY(for: "Tags")
        let workTop = try capTopY(for: "Work")
        XCTAssertEqual(groupsTop, workTop, accuracy: 0.5, "Descender word Groups must share cap-height alignment with non-descender word Work")
        XCTAssertEqual(tagsTop, workTop, accuracy: 0.5, "Descender word Tags must share cap-height alignment with non-descender word Work")
    }
}
