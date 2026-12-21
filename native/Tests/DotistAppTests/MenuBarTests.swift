import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class MenuBarTests: XCTestCase {
    func testTodayCountMatchesAgendaAcrossDaysAndGroups() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-test-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let overdue = try store.addTask(title: "overdue", dueDate: "2026-11-01")
        _ = try store.addTask(title: "child", parentId: overdue.id, dueDate: "2026-11-02")
        _ = try store.addTask(title: "future", dueDate: "2026-11-03")
        _ = try store.addTask(title: "undated")
        let done = try store.addTask(title: "done", dueDate: "2026-11-02")
        _ = try store.patchTask(id: done.id, completed: true)
        _ = try store.addTask(title: "work", category: "work", dueDate: "2026-11-02")
        let tasks = try store.snapshot().tasks
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 12))!
        XCTAssertEqual(MenuBarImage.todayCount(tasks: tasks, groupID: nil, now: date, calendar: calendar), 3)
        XCTAssertEqual(MenuBarImage.todayCount(tasks: tasks, groupID: DotistGroup.inboxID, now: date, calendar: calendar), 2)
        XCTAssertEqual(MenuBarImage.todayCount(tasks: tasks, groupID: nil, now: calendar.date(byAdding: .day, value: 1, to: date)!, calendar: calendar), 4)
    }

    func testCountFollowsSelectedFilterGroupAndFirstWeekday() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-filter-count-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let defaults = try store.settings()
        XCTAssertEqual(defaults.trayMode, "icon")
        XCTAssertEqual(defaults.trayFilter, "today")

        let overdue = try store.addTask(title: "overdue", dueDate: "2026-11-01")
        _ = try store.addTask(title: "child-today", parentId: overdue.id, dueDate: "2026-11-02")
        _ = try store.addTask(title: "tomorrow", dueDate: "2026-11-03")
        _ = try store.addTask(title: "next-week", dueDate: "2026-11-09")
        _ = try store.addTask(title: "undated")
        let work = try store.addGroup(name: "Work")
        let workParent = try store.addTask(title: "work-parent", category: work.id, dueDate: "2026-11-02")
        _ = try store.addTask(title: "work-child-undated", parentId: workParent.id)
        let done = try store.addTask(title: "done", dueDate: "2026-11-02")
        _ = try store.patchTask(id: done.id, completed: true)

        let tasks = try store.snapshot().tasks
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2 // Monday
        // 2026-11-02 is Monday
        let date = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 12))!

        // today: overdue + child-today + work-parent = 3
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "today", groupID: nil, now: date, calendar: calendar), 3)
        // all: top-level open tasks only (overdue, tomorrow, next-week, undated, workParent) = 5
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "all", groupID: nil, now: date, calendar: calendar), 5)
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "all", groupID: work.id, now: date, calendar: calendar), 1)
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "tomorrow", groupID: nil, now: date, calendar: calendar), 1)
        // week (Mon Nov 2..Sun Nov 8): child-today, tomorrow, work-parent = 3
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "week", groupID: nil, now: date, calendar: calendar), 3)
        // nextweek (Mon Nov 9..Sun Nov 15): next-week = 1
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "nextweek", groupID: nil, now: date, calendar: calendar), 1)
        // next7 (Nov 2..Nov 8): child-today, tomorrow, work-parent = 3
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "next7", groupID: nil, now: date, calendar: calendar), 3)
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "overdue", groupID: nil, now: date, calendar: calendar), 1)
        // undated: undated + work-child-undated = 2
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "undated", groupID: nil, now: date, calendar: calendar), 2)
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "done", groupID: nil, now: date, calendar: calendar), 1)

        // Verify system firstWeekday (Sunday = 1) includes Sunday 2026-11-01 in "week"
        calendar.firstWeekday = 1
        XCTAssertEqual(MenuBarImage.count(tasks: tasks, filter: "week", groupID: nil, now: date, calendar: calendar), 4)
    }

    private var artifacts: URL? {
        TestArtifacts.optionalDirectory(env: "DOTIST_MENUBAR_ARTIFACTS", subdir: "menubar")
    }

    private func render(_ count: Int?, scale: Int) throws -> NSBitmapImageRep {
        let image = MenuBarImage.make(count: count, accessibilityDescription: "test")
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(image.size.width) * scale, pixelsHigh: 18 * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = image.size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.clear.set(); NSRect(origin: .zero, size: image.size).fill(using: .copy)
        image.draw(in: NSRect(origin: .zero, size: image.size))
        NSGraphicsContext.restoreGraphicsState()
        if let artifacts {
            try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: artifacts.appendingPathComponent("template-\(count.map(String.init) ?? "icon")-\(scale)x.png"))
        }
        return rep
    }

    private func alpha(_ rep: NSBitmapImageRep, _ x: Int, _ y: Int) -> CGFloat {
        rep.colorAt(x: x, y: y)?.alphaComponent ?? 0
    }

    func testApprovedMarkMatchesSVGAndHasTransparentLowerRightHole() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for scale in [1, 2] {
            let rep = try render(nil, scale: scale)
            let source = root.appendingPathComponent("design-system/logo/menubar-template-16\(scale == 2 ? "@2x" : "").png")
            let svg = try XCTUnwrap(NSBitmapImageRep(data: Data(contentsOf: source)))
            XCTAssertEqual(rep.pixelsWide, 16 * scale)
            XCTAssertEqual(alpha(rep, Int(9.25 * Double(scale)), Int(11.25 * Double(scale))), 0, accuracy: 0.02, "Hole must be transparent at visual lower right")
            XCTAssertGreaterThan(alpha(rep, 6 * scale, 6 * scale), 0.95, "Upper left must remain solid")
            var error: CGFloat = 0
            // The one-point vertical inset keeps the approved 16 pt shape unchanged.
            for y in 0..<(16 * scale) {
                for x in 0..<(16 * scale) {
                    error += abs(alpha(rep, x, y + scale) - alpha(svg, x, y))
                }
            }
            XCTAssertLessThan(error / CGFloat(256 * scale * scale), 0.025, "Native path must match the approved SVG raster, including orientation")
            XCTAssertEqual(alpha(rep, 0, 0), 0)
        }
    }

    func testTemplateImagesRenderAtBothScales() throws {
        for scale in [1, 2] {
            let empty = try render(nil, scale: scale)
            var masks = Set<[Int]>()
            let zero = try render(0, scale: scale)
            XCTAssertEqual(zero.pixelsWide, empty.pixelsWide)
            for y in 0..<zero.pixelsHigh {
                for x in 0..<zero.pixelsWide {
                    XCTAssertEqual(alpha(zero, x, y), alpha(empty, x, y), accuracy: 0.01)
                }
            }
            for count in [1, 9, 10, 99, 100] {
                let image = MenuBarImage.make(count: count, accessibilityDescription: "\(count)")
                XCTAssertTrue(image.isTemplate)
                XCTAssertEqual(image.accessibilityDescription, "\(count)")
                let rep = try render(count, scale: scale)
                XCTAssertGreaterThan(rep.pixelsWide, 19 * scale)
                var digitPixels: [Int] = []
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<(16 * scale) {
                        XCTAssertEqual(alpha(rep, x, y), alpha(empty, x, y), accuracy: 0.01, "Count must not alter the mark or its hole")
                    }
                    for x in (16 * scale)..<(19 * scale) { XCTAssertEqual(alpha(rep, x, y), 0) }
                    for x in (19 * scale)..<rep.pixelsWide where alpha(rep, x, y) > 0.05 {
                        digitPixels.append(y * rep.pixelsWide + x)
                        XCTAssertLessThan(x, rep.pixelsWide - scale, "Count must have trailing clearance")
                        XCTAssertGreaterThan(y, 0, "No vertical clipping")
                        XCTAssertLessThan(y, rep.pixelsHigh - 1, "No vertical clipping")
                    }
                }
                XCTAssertGreaterThan(digitPixels.count, 8 * scale * scale, "Missing readable digits for \(count) at \(scale)x")
                masks.insert(digitPixels)
                print("Template count=\(count) scale=\(scale) size=\(image.size)")
            }
            XCTAssertEqual(masks.count, 5, "Each displayed value must have distinct digit ink")
        }
    }

    func testTemplateButtonsInLightAndDarkAppearances() throws {
        _ = NSApplication.shared
        let counts: [Int?] = TestMatrix.exhaustive ? [nil, 0, 1, 9, 10, 99, 100] : [nil, 9, 100]
        let scales = TestMatrix.exhaustive ? [1, 2] : [2]
        for (theme, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            for scale in scales {
                for count in counts {
                    let image = MenuBarImage.make(count: count, accessibilityDescription: "test")
                    let button = NSButton(image: image, target: nil, action: nil)
                    button.isBordered = false
                    button.imagePosition = .imageOnly
                    button.appearance = NSAppearance(named: name)
                    button.frame = NSRect(x: 0, y: 0, width: image.size.width + 8, height: 22)
                    let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(button.frame.width) * scale, pixelsHigh: 22 * scale, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
                    rep.size = button.frame.size
                    NSGraphicsContext.saveGraphicsState()
                    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                    button.effectiveAppearance.performAsCurrentDrawingAppearance {
                        (theme == "dark" ? NSColor(calibratedWhite: 0.12, alpha: 1) : .white).set()
                        button.bounds.fill()
                        button.displayIgnoringOpacity(button.bounds, in: NSGraphicsContext.current!)
                    }
                    NSGraphicsContext.restoreGraphicsState()
                    let buf = try XCTUnwrap(FastPixelBuffer(rep, colorSpace: .deviceRGB))
                    var contrastPixels = 0
                    for y in 0..<buf.height {
                        for x in 0..<buf.width {
                            let c = buf.rgba(x: x, y: y)
                            if theme == "dark" ? c.r > 0.5 : c.r < 0.5 { contrastPixels += 1 }
                        }
                    }
                    XCTAssertGreaterThan(contrastPixels, 40 * scale * scale, "Template must contrast with \(theme) background")
                    if let artifacts {
                        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: artifacts.appendingPathComponent("button-\(theme)-\(count.map(String.init) ?? "icon")-\(scale)x.png"))
                    }
                }
            }
        }
    }

    func testStatusItemCountUpdatesAndDayChange() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("Status item integration requires a WindowServer display") }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-integration-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.trayMode = "count"
        patch.showMenubar = true
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        var now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 12))!
        let controller = MenuBarController(model: model, now: { now }, perform: { _ in })
        defer { if let item = controller.item { NSStatusBar.system.removeStatusItem(item) } }
        func expected(_ count: Int) -> String {
            model.todayCountLabel(count)
        }
        func waitForCount(_ count: Int) async throws {
            try await waitUntil(timeout: 3) { controller.item?.button?.toolTip == expected(count) }
        }
        try await waitForCount(0)
        let item = try XCTUnwrap(controller.item)
        let button = try XCTUnwrap(item.button)
        XCTAssertEqual(button.title, "")
        XCTAssertEqual(button.image?.size.width, MenuBarImage.make(count: 0, accessibilityDescription: "").size.width)
        XCTAssertEqual(button.accessibilityLabel(), expected(0))

        button.layoutSubtreeIfNeeded()
        XCTAssertTrue(item.isVisible)
        XCTAssertEqual(item.length, NSStatusItem.variableLength)
        XCTAssertGreaterThan(button.frame.width, 0)

        _ = try store.addTask(title: "overdue", dueDate: "2026-11-01")
        try await waitForCount(1)
        XCTAssertEqual(button.title, "")
        XCTAssertEqual(button.image?.size, MenuBarImage.size(count: 1))
        XCTAssertEqual(button.accessibilityLabel(), expected(1))
        _ = try store.addTask(title: "tomorrow", dueDate: "2026-11-03")
        _ = try store.addTask(title: "undated")
        try await waitUntil(timeout: 3) { model.tasks.count == 3 }
        XCTAssertEqual(button.toolTip, expected(1))
        now = calendar.date(byAdding: .day, value: 1, to: now)!
        NotificationCenter.default.post(name: .NSCalendarDayChanged, object: nil)
        try await waitForCount(2)
        XCTAssertEqual(button.accessibilityLabel(), expected(2))
        XCTAssertEqual(button.title, "")

        var allPatch = DotistSettingsPatch()
        allPatch.trayFilter = "all"
        model.updateSettings(allPatch)
        let expectedAll = model.text("共有 {n} 件未完成任务").replacingOccurrences(of: "{n}", with: "3")
        try await waitUntil(timeout: 3) { controller.item?.button?.toolTip == expectedAll }
        XCTAssertEqual(button.accessibilityLabel(), expectedAll)
        XCTAssertEqual(button.image?.size, MenuBarImage.size(count: 3))
    }

    func testStatusItemLifecycleModesGroupsAndFullAccessibilityCount() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("No WindowServer display; cannot verify native status item") }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-lifecycle-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.showMenubar = true; patch.showDock = false; patch.trayMode = "count"
        patch.trayFilter = "all"; patch.trayGroup = "all"
        patch.trayLeftClick = "menu"; patch.trayRightClick = "quick"; patch.trayRotateSecs = 2
        _ = try store.updateSettings(patch)
        let today = Date().dotistDay
        for index in 0..<100 { _ = try store.addTask(title: "Task \(index)", dueDate: today) }
        let model = try AppModel(store: store)
        let controller = MenuBarController(model: model, perform: { _ in })
        #if DEBUG
        controller.rotateIntervalOverride = 0.05
        #endif
        defer { if let item = controller.item { NSStatusBar.system.removeStatusItem(item) } }
        func wait(_ description: String, _ condition: @MainActor @escaping () -> Bool) async throws {
            try await waitUntil(timeout: 4) { condition() }
        }
        func publish(_ patch: DotistSettingsPatch) async {
            let succeeded = await withCheckedContinuation { continuation in
                model.updateSettings(patch) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(succeeded, "Settings update must publish through AppModel")
            XCTAssertNil(model.error)
        }
        try await wait("Initial count", { controller.item?.button?.toolTip?.contains("100") == true })
        XCTAssertTrue(try XCTUnwrap(controller.item).isVisible)
        XCTAssertTrue(try XCTUnwrap(controller.item?.button?.accessibilityLabel()).contains("100"))
        for mode in ["icon", "next", "next_date", "rotate", "count"] {
            patch = DotistSettingsPatch(); patch.trayMode = mode
            await publish(patch)
            XCTAssertEqual(model.settings.trayMode, mode)
            try await wait("Mode \(mode)", { model.settings.trayMode == mode && (mode == "icon" || mode == "count" ? controller.item?.button?.title == "" : controller.item?.button?.title.isEmpty == false) })
            XCTAssertNotNil(controller.item?.button?.image?.tiffRepresentation)
            XCTAssertTrue(controller.item?.button?.image?.isTemplate == true)
            XCTAssertLessThan(try XCTUnwrap(controller.item?.button).frame.width, 600, "Text mode must remain bounded")
            if mode == "rotate" {
                let initial = controller.item?.button?.title
                try await wait("Rotation advances", { controller.item?.button?.title != initial })
            }
        }
        let work = try store.addGroup(name: "Work")
        patch = DotistSettingsPatch(); patch.trayGroup = work.id
        await publish(patch)
        XCTAssertEqual(model.settings.trayGroup, work.id)
        try await wait("Empty group count", { controller.item?.button?.toolTip?.contains("0") == true && controller.item?.button?.toolTip?.contains("100") == false })
        for enabled in [false, true, false, true] {
            patch = DotistSettingsPatch(); patch.showMenubar = enabled
            await publish(patch)
            XCTAssertEqual(model.settings.showMenubar, enabled)
            try await wait("showMenubar=\(enabled)", { enabled ? controller.item?.isVisible == true : controller.item == nil })
        }
        XCTAssertFalse(try store.settings().showDock, "Do not change user settings to recover the menu bar")
    }

    func testSettingsMenubarToggleInUnorderedNativeHost() async throws {
        _ = NSApplication.shared
        let enhanced = NSAccessibility.Attribute(rawValue: "AXEnhancedUserInterface")
        let previous = NSApp.accessibilityAttributeValue(enhanced)
        NSApp.accessibilitySetValue(true, forAttribute: enhanced)
        defer { NSApp.accessibilitySetValue(previous, forAttribute: enhanced) }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch(); patch.showMenubar = true; patch.showDock = false; patch.language = "zh-CN"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let host = SettingsWindowView(
            model: model,
            updater: NativeUpdater(model: model),
            beginShortcutCapture: {},
            endShortcutCapture: { _, _ in },
            resetWindowSize: {},
            initialModule: .general
        )
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 540)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false; window.contentView = host
        defer { window.close() }
        func elements(_ node: Any, depth: Int = 0) -> [(NSObject, any NSAccessibilityElementProtocol)] {
            guard depth < 30, let object = node as? NSObject else { return [] }
            var result: [(NSObject, any NSAccessibilityElementProtocol)] = []
            if let element = object as? any NSAccessibilityElementProtocol { result.append((object, element)) }
            if let view = object as? NSView {
                result += view.subviews.flatMap { elements($0, depth: depth + 1) }
            }
            return result
        }
        for enabled in [false, true] {
            try await Task.sleep(for: .milliseconds(150)); host.layoutSubtreeIfNeeded()
            let toggle = try XCTUnwrap(elements(host).first { object, _ in
                object is NSSwitch && (object as? NSView)?.accessibilityLabel() == model.text("显示在菜单栏")
            })
            let frame = host.convert(window.convertFromScreen(toggle.1.accessibilityFrame()), from: nil)
            XCTAssertGreaterThan(frame.width, 0)
            XCTAssertTrue(host.bounds.contains(frame), "Switch must remain within the minimum settings window")
            let selector = #selector(NSAccessibilityProtocol.accessibilityPerformPress)
            XCTAssertTrue(toggle.0.responds(to: selector))
            typealias Press = @convention(c) (AnyObject, Selector) -> Bool
            let press = unsafeBitCast(try XCTUnwrap(toggle.0.method(for: selector)), to: Press.self)
            XCTAssertTrue(press(toggle.0, selector), "Invoke only this fixture host's AX action")
            let changed = expectation(for: NSPredicate { _, _ in model.settings.showMenubar == enabled }, evaluatedWith: nil)
            await fulfillment(of: [changed], timeout: 3)
            XCTAssertEqual(try store.settings().showMenubar, enabled)
            XCTAssertFalse(try store.settings().showDock)
        }
        XCTAssertFalse(window.isVisible, "Never order the test window onto the desktop")
    }

    func testMenubarSettingsConditionallyShowScopeGroupAndRotateRows() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-settings-rows-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.language = "zh-CN"
        patch.trayMode = "icon"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let host = SettingsWindowView(
            model: model,
            updater: NativeUpdater(model: model),
            beginShortcutCapture: {},
            endShortcutCapture: { _, _ in },
            resetWindowSize: {},
            initialModule: .menubar
        )
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 540)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = host
        defer { window.close() }

        func rowIDs() -> Set<String> {
            func collect(_ view: NSView) -> [String] {
                let id = view.accessibilityIdentifier()
                let own = id.hasPrefix("settings-row-menubar.") ? [id] : []
                return own + view.subviews.flatMap(collect)
            }
            return Set(collect(host))
        }

        func setMode(_ mode: String) async {
            let ok = await withCheckedContinuation { continuation in
                var next = DotistSettingsPatch()
                next.trayMode = mode
                model.updateSettings(next) { continuation.resume(returning: $0) }
            }
            XCTAssertTrue(ok)
            try? await Task.sleep(for: .milliseconds(80))
            host.syncIfNeeded()
            host.layoutSubtreeIfNeeded()
        }

        host.layoutSubtreeIfNeeded()
        XCTAssertEqual(rowIDs(), [
            "settings-row-menubar.显示内容",
            "settings-row-menubar.左键点击",
            "settings-row-menubar.右键点击",
        ])

        for mode in ["count", "next", "next_date"] {
            await setMode(mode)
            XCTAssertEqual(rowIDs(), [
                "settings-row-menubar.显示内容",
                "settings-row-menubar.统计范围",
                "settings-row-menubar.分组",
                "settings-row-menubar.左键点击",
                "settings-row-menubar.右键点击",
            ], "Mode \(mode) should show scope and group, and hide rotate interval")
        }

        await setMode("rotate")
        XCTAssertEqual(rowIDs(), [
            "settings-row-menubar.显示内容",
            "settings-row-menubar.统计范围",
            "settings-row-menubar.分组",
            "settings-row-menubar.轮播间隔",
            "settings-row-menubar.左键点击",
            "settings-row-menubar.右键点击",
        ])
    }

    func testMenuBarTextModesPrioritizeFocusedTaskGlobally() async throws {
        guard NSScreen.main != nil else { throw XCTSkip("Status item integration requires a WindowServer display") }
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-focus-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.trayMode = "next"
        patch.trayFilter = "today"
        patch.showMenubar = true
        _ = try store.updateSettings(patch)

        _ = try store.addTask(title: "Today first", dueDate: "2026-11-02")
        let futureWork = try store.addTask(title: "Focused task", category: "work", dueDate: "2026-11-10")
        let model = try AppModel(store: store)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone.current
        let now = calendar.date(from: DateComponents(year: 2026, month: 11, day: 2, hour: 12))!
        let controller = MenuBarController(model: model, now: { now }, perform: { _ in })
        defer { if let item = controller.item { NSStatusBar.system.removeStatusItem(item) } }

        try await waitUntil(timeout: 3) { controller.item?.button?.title == " Today first" }
        model.setFocusedTask(futureWork.id)
        try await waitUntil(timeout: 3) { controller.item?.button?.title == " Focused task" }

        model.complete(try XCTUnwrap(model.tasks.first { $0.id == futureWork.id }))
        try await waitUntil(timeout: 3) { controller.item?.button?.title == " Today first" }
    }

    func testSettingsSwitchUsesIntrinsicSizeAndShowMenubarStartsDisabledCleanly() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("menubar-disabled-start-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.showMenubar = false
        patch.language = "zh-CN"
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let controller = MenuBarController(model: model, perform: { _ in })
        defer { if let item = controller.item { NSStatusBar.system.removeStatusItem(item) } }

        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(controller.item, "MenuBarController must not create a status item when showMenubar starts false")

        let host = SettingsWindowView(
            model: model,
            updater: NativeUpdater(model: model),
            beginShortcutCapture: {},
            endShortcutCapture: { _, _ in },
            resetWindowSize: {},
            initialModule: .general
        )
        host.frame = NSRect(x: 0, y: 0, width: 800, height: 540)
        host.layoutSubtreeIfNeeded()
        func allSwitches(_ view: NSView) -> [NSSwitch] {
            let own = (view as? NSSwitch).map { [$0] } ?? []
            return own + view.subviews.flatMap(allSwitches)
        }
        let menubarSwitch = try XCTUnwrap(allSwitches(host).first { $0.accessibilityLabel() == model.text("显示在菜单栏") })
        let expectedWidth = max(32, ceil(menubarSwitch.intrinsicContentSize.width))
        XCTAssertGreaterThanOrEqual(menubarSwitch.frame.width, expectedWidth - 0.5,
                                    "Settings NSSwitch must not clip its native intrinsic width on macOS 26/27")
    }
}
