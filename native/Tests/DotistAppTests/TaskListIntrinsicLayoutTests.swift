import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class TaskListIntrinsicLayoutTests: XCTestCase {
    private final class WhiteCanvas: FlippedView {
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) {
            NSColor.white.setFill()
            bounds.fill()
        }
    }

    override func setUp() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
    }

    private func wrapWhite(_ view: NSView, width: CGFloat, height: CGFloat) -> WhiteCanvas {
        let canvas = WhiteCanvas(frame: CGRect(x: 0, y: 0, width: width, height: height))
        canvas.appearance = NSAppearance(named: .aqua)
        view.frame = canvas.bounds
        view.autoresizingMask = [.width, .height]
        canvas.addSubview(view)
        return canvas
    }

    func testMainWindowRowsStayIntrinsicAtEveryPanelHeight() async throws {
        _ = NSApplication.shared
        print("wQ1 WindowServer displays: \(NSScreen.screens.count); all offscreen layout assertions still execute")
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wQ1-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let work = try store.updateGroup("work", name: "work")
        _ = try store.updateGroup("life", name: "life")
        try store.deleteGroup("study")
        _ = try store.addGroup(name: "side project")
        let first = try store.addTask(title: "验收测试", category: work.id)
        for title in ["子任务一", "子任务二", "子任务三"] {
            _ = try store.addTask(title: title, category: work.id, parentId: first.id)
        }
        _ = try store.addTask(title: "的", category: work.id)
        let done = try store.addTask(title: "完成记录", category: work.id)
        _ = try store.patchTask(id: done.id, completed: true)
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "intrinsic")
        let state = TaskPanelState(scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))
        state.folded.insert(work.id)

        var baseline: [String: CGRect] = [:]
        var baselineGroups: [String: CGRect] = [:]
        for height: CGFloat in [620, 900, 1400] {
            let panel = MainPanelView(
                model: model,
                state: state,
                showViews: {},
                showSearch: {},
                showSettings: {},
                showGroupPanel: { _ in },
                collapse: {}
            )
            let canvas = wrapWhite(panel, width: 364, height: height)
            let window = offscreenWindow(canvas)
            defer { window.close() }
            canvas.layoutSubtreeIfNeeded()
            canvas.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            canvas.layoutSubtreeIfNeeded()
            panel.refreshCachedFramesFromTable()

            let rows = panel.rowFrames
            let groups = panel.groupFrames
            XCTAssertEqual(rows.count, 6)
            let ordered = rows.sorted { $0.frame.minY < $1.frame.minY }
            for row in ordered {
                XCTAssertEqual(row.frame.height, row.sub ? 28 : 32, accuracy: 0.5, row.task.title)
                if let original = baseline[row.task.id] {
                    XCTAssertEqual(row.frame.minY, original.minY, accuracy: 0.5, row.task.title)
                }
            }
            for (a, b) in zip(ordered.prefix(4), ordered.dropFirst()) {
                XCTAssertEqual(b.frame.minY - a.frame.maxY, 0, accuracy: 0.5, "Adjacent task rows")
            }
            let sections = groups.filter { $0.id != DotistGroup.inboxID }.sorted { $0.frame.minY < $1.frame.minY }
            XCTAssertEqual(sections.count, 3)
            for group in sections {
                if let original = baselineGroups[group.id] { XCTAssertEqual(group.frame, original) }
            }
            for (a, b) in zip(sections, sections.dropFirst()) {
                let lastMember = rows.filter { $0.task.category == a.id }.map(\.frame.maxY).max() ?? a.frame.maxY
                XCTAssertEqual(b.frame.minY, max(a.frame.maxY, lastMember), accuracy: 0.5,
                               "The next section follows the last row without surplus space")
                if b.id != work.id {
                    XCTAssertEqual(b.frame.height, 8 + 32, accuracy: 0.5, "Empty section = 8 pt gap + one 32 pt header row")
                }
            }
            if baseline.isEmpty { baseline = Dictionary(uniqueKeysWithValues: rows.map { ($0.task.id, $0.frame) }) }
            if baselineGroups.isEmpty { baselineGroups = Dictionary(uniqueKeysWithValues: sections.map { ($0.id, $0.frame) }) }

            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            rep.size = canvas.bounds.size
            for section in sections {
                let top = section.frame.minY + (section.id == work.id ? 6 : 8) + 1
                let mask = CGRect(x: 16, y: top, width: 200, height: 30)
                let center = try inkCenter(rep, in: mask)
                XCTAssertEqual(center, top + 15, accuracy: 0.5, "Group-header ink stays on its intrinsic axis")
            }
            for row in ordered {
                let depth = model.depth(of: row.task)
                let circle = CGRect(x: TaskRowMetrics.circleX(depth), y: row.frame.minY, width: TaskRowMetrics.diameter(depth), height: row.frame.height)
                let text = CGRect(x: TaskRowMetrics.textX(depth), y: row.frame.minY, width: 70, height: row.frame.height)
                XCTAssertEqual(try inkCenter(rep, in: circle), try inkCenter(rep, in: text), accuracy: 0.5, "Circle/title ink: \(row.task.title)")
            }
            if let dir = TestArtifacts.optionalDirectory(subdir: "intrinsic-layout") {
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("panel-\(Int(height)).png"))
            }
        }
    }

    private func inkCenter(_ image: NSBitmapImageRep, in rect: CGRect) throws -> CGFloat {
        let scale = CGFloat(image.pixelsWide) / image.size.width
        var first = image.pixelsHigh, last = -1
        for y in Int(rect.minY * scale)..<Int(rect.maxY * scale) {
            for x in Int(rect.minX * scale)..<Int(rect.maxX * scale) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB), color.alphaComponent > 0.1,
                      max(color.redComponent, color.greenComponent, color.blueComponent) < 0.8 else { continue }
                first = min(first, y); last = max(last, y)
            }
        }
        XCTAssertGreaterThanOrEqual(last, first, "No ink in \(rect)")
        return CGFloat(first + last + 1) / (2 * scale)
    }

    func testTallTextUsesItsIntrinsicHeightWithoutAddingSingleLinePadding() throws {
        for depth in 0...4 {
            for titleHeight: CGFloat in [20, 40, 60] {
                let expected = max(depth == 0 ? 32 : 28, titleHeight)
                let rowHeight = TaskRowLayout.rowHeight(depth: depth, titleHeight: titleHeight)
                XCTAssertEqual(rowHeight, expected, accuracy: 0.5)
                let bounds = CGRect(x: 0, y: 0, width: 332, height: rowHeight)
                let titleFrame = TaskRowLayout.titleFrame(in: bounds, depth: depth, titleWidth: 200, titleHeight: titleHeight)
                XCTAssertEqual(titleFrame.height, titleHeight, accuracy: 0.5)
            }
        }
    }

    func testEmptyStateNeverAdoptsAnIncidentalParentHeightProposal() throws {
        var baselineContentHeight: CGFloat?
        for height: CGFloat in [620, 900, 1400] {
            let emptyView = TaskEmptyStateView(frame: CGRect(x: 0, y: 0, width: 332, height: height))
            emptyView.configure(
                title: "这里什么都没有",
                hint: "写下一件小事，或在下方输入栏添加。",
                allowsAdding: true,
                addAccessibilityLabel: TaskEmptyState.addAccessibilityLabel,
                language: "zh-CN"
            )
            emptyView.layoutSubtreeIfNeeded()
            if let baselineContentHeight {
                XCTAssertEqual(emptyView.contentHeight, baselineContentHeight, accuracy: 0.5)
            } else {
                baselineContentHeight = emptyView.contentHeight
            }
            XCTAssertEqual(emptyView.contentHeight, 52, accuracy: 0.5)
            XCTAssertEqual(emptyView.addButton.frame.height, 24, accuracy: 0.5)
        }
    }

    func testEmptyOverlayRemainsScrollableBelowAuxiliarySectionsInShortWindows() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wQ1-empty-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay
        _ = try store.addTask(title: "明天的辅助任务", dueDate: tomorrow)
        let done = try store.addTask(title: "今天的完成记录")
        _ = try store.patchTask(id: done.id, completed: true)
        let model = try AppModel(store: store)

        for height: CGFloat in [260, 620] {
            let state = TaskPanelState(scope: "today")
            let panel = MainPanelView(
                model: model,
                state: state,
                showViews: {},
                showSearch: {},
                showSettings: {},
                showGroupPanel: { _ in },
                collapse: {}
            )
            let canvas = wrapWhite(panel, width: 364, height: height)
            let window = offscreenWindow(canvas)
            defer { window.close() }
            canvas.layoutSubtreeIfNeeded()
            canvas.displayIfNeeded()
            try await Task.sleep(for: .milliseconds(100))
            canvas.layoutSubtreeIfNeeded()
            panel.refreshCachedFramesFromTable()

            XCTAssertTrue(panel.rowFrames.isEmpty, "Only folded auxiliary sections should be present")
            XCTAssertFalse(panel.emptyStateView.isHidden)
            XCTAssertGreaterThanOrEqual(panel.emptyStateView.minimumTop, 44,
                                        "Completed toggle (28 pt) + 16 pt safe area must stay unobstructed")
            let disclosures = descendants(panel).compactMap { $0 as? TodayCompletedToggleCellView }
            XCTAssertEqual(disclosures.count, 1)
            let maxDisclosureY = disclosures.map { panel.listHostView.convert($0.bounds, from: $0).maxY }.max() ?? 0
            let emptyTopY = panel.emptyStateView.subviews.filter { !$0.isHidden }.map(\.frame.minY).min() ?? 0
            XCTAssertGreaterThanOrEqual(emptyTopY, maxDisclosureY,
                                        "Empty-state content must sit below folded auxiliary toggle")

            // Restore real scrollability + non-blocking hitTest verification.
            let scroll = panel.taskScrollView
            let docH = scroll.documentView?.bounds.height ?? 0
            XCTAssertGreaterThanOrEqual(docH, 44 + 80, "Scroll content must include completed toggle plus empty state height")
            if height == 260 {
                XCTAssertGreaterThan(docH, scroll.contentView.bounds.height,
                                     "Short 260pt window must remain scrollable below auxiliary sections")
            }
            let firstDisclosurePt = panel.contentBelowFilterView.convert(
                CGPoint(x: disclosures[0].bounds.midX, y: disclosures[0].bounds.midY),
                from: disclosures[0]
            )
            let hitOnDisclosure = panel.listHostView.hitTest(firstDisclosurePt)
            XCTAssertFalse(hitOnDisclosure === panel.emptyStateView,
                           "Empty-state overlay must not intercept clicks intended for auxiliary toggle")
            XCTAssertTrue(hitOnDisclosure === disclosures[0] || hitOnDisclosure?.isDescendant(of: disclosures[0]) == true,
                          "Click on auxiliary toggle must reach TodayCompletedToggleCellView")
            if height == 260 {
                let maxScrollY = max(0, docH - scroll.contentView.bounds.height)
                scroll.contentView.scroll(to: NSPoint(x: 0, y: maxScrollY))
                scroll.reflectScrolledClipView(scroll.contentView)
                panel.syncEmptyStateFrame()
            }
            let addBtnCenter = panel.contentBelowFilterView.convert(
                CGPoint(x: panel.emptyStateView.addButton.bounds.midX, y: panel.emptyStateView.addButton.bounds.midY),
                from: panel.emptyStateView.addButton
            )
            let hitOnAdd = panel.listHostView.hitTest(addBtnCenter)
            XCTAssertTrue(hitOnAdd === panel.emptyStateView.addButton || hitOnAdd?.isDescendant(of: panel.emptyStateView.addButton) == true,
                          "Empty-state add button must remain directly clickable")

            let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
            canvas.cacheDisplay(in: canvas.bounds, to: rep)
            if let dir = TestArtifacts.optionalDirectory(subdir: "intrinsic-layout") {
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: dir.appendingPathComponent("empty-\(Int(height)).png"))
            }
        }
    }

    func testManagerAndCommandRowsDoNotMoveWhenTheirWindowsGrow() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wQ1-secondary-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addTask(title: "甲任务 #alpha")
        _ = try store.addTask(title: "乙任务 #beta")
        let model = try AppModel(store: store)
        let views: [(String, () -> NSView, [CGRect])] = [
            ("groups", { GroupManagerView(model: model, close: {}, tags: {}) },
             [CGRect(x: 42, y: 44, width: 120, height: 40), CGRect(x: 42, y: 84, width: 120, height: 40)]),
            ("tags", { TagManagerView(model: model, close: {}, groups: {}, select: { _ in }) },
             [CGRect(x: 42, y: 44, width: 120, height: 40), CGRect(x: 42, y: 84, width: 120, height: 40)]),
            ("command", { CommandPaletteView(model: model, close: {}, reveal: { _ in }, revealGroup: { _ in }, showViews: {}) },
             [CGRect(x: 18, y: 88, width: 220, height: 38), CGRect(x: 18, y: 126, width: 220, height: 38)]),
        ]
        for (name, makeView, masks) in views {
            var baseline: [CGFloat] = []
            for height: CGFloat in [620, 900, 1400] {
                let canvas = wrapWhite(makeView(), width: 364, height: height)
                let window = offscreenWindow(canvas)
                defer { window.close() }
                canvas.layoutSubtreeIfNeeded()
                canvas.displayIfNeeded()
                try await Task.sleep(for: .milliseconds(80))
                canvas.layoutSubtreeIfNeeded()
                let rep = try XCTUnwrap(canvas.bitmapImageRepForCachingDisplay(in: canvas.bounds))
                canvas.cacheDisplay(in: canvas.bounds, to: rep)
                rep.size = canvas.bounds.size
                let centers = try masks.map { try inkCenter(rep, in: $0) }
                if baseline.isEmpty { baseline = centers }
                for (a, b) in zip(centers, baseline) { XCTAssertEqual(a, b, accuracy: 0.5, name) }
                if let dir = TestArtifacts.optionalDirectory(subdir: "intrinsic-layout") {
                    try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                        .write(to: dir.appendingPathComponent("\(name)-\(Int(height)).png"))
                }
            }
        }
    }

    private func descendants(_ view: NSView) -> [NSView] {
        view.subviews.flatMap { [$0] + descendants($0) }
    }

    private func offscreenWindow(_ host: NSView) -> NSWindow {
        let window = NSWindow(contentRect: CGRect(x: -10_000, y: -10_000, width: host.frame.width, height: host.frame.height),
                              styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: .aqua)
        window.contentView = host
        window.orderBack(nil)
        return window
    }

    func testSettingsControlsAndGanttRowsKeepTheirIntrinsicHeight() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wQ1-settings-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        _ = try store.addTask(title: "视图窗口任务", dueDate: Date().dotistDay)
        let model = try AppModel(store: store)
        let updater = NativeUpdater(model: model)

        var baseline: [CGRect] = []
        for height: CGFloat in [620, 900, 1400] {
            let settingsView = SettingsWindowView(
                model: model,
                updater: updater,
                beginShortcutCapture: {},
                endShortcutCapture: { _, _ in },
                resetWindowSize: {}
            )
            settingsView.frame = CGRect(x: 0, y: 0, width: 800, height: height)
            let window = offscreenWindow(settingsView)
            defer { window.close() }
            settingsView.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))
            settingsView.layoutSubtreeIfNeeded()
            let frames = descendants(settingsView)
                .compactMap { $0 as? NSSegmentedControl }
                .map { settingsView.convert($0.bounds, from: $0) }
                .sorted { $0.minY < $1.minY }
            XCTAssertFalse(frames.isEmpty, "Inspect real settings controls")
            if baseline.isEmpty { baseline = frames }
            XCTAssertEqual(frames.count, baseline.count)
            for (frame, original) in zip(frames, baseline) {
                XCTAssertEqual(frame.minY, original.minY, accuracy: 0.5)
                XCTAssertEqual(frame.height, original.height, accuracy: 0.5)
            }

            let viewsWindow = ViewsWindowView(model: model)
            viewsWindow.frame = CGRect(x: 0, y: 0, width: 720, height: height)
            let viewsHost = offscreenWindow(viewsWindow)
            defer { viewsHost.close() }
            viewsWindow.selectViewMode("gantt")
            viewsWindow.layoutSubtreeIfNeeded()
            let ganttTitle = try XCTUnwrap(descendants(viewsWindow).compactMap { $0 as? NSTextField }.first {
                $0.stringValue == "视图窗口任务"
            })
            let ganttRow = try XCTUnwrap(ganttTitle.superview?.superview)
            XCTAssertEqual(ganttRow.frame.height, 56, accuracy: 0.5,
                           "The view-window label sizes the Gantt row cleanly across panel heights")

            let header = GroupCollapseHeaderView(title: "work", language: "en", collapsed: false, hovered: false, empty: false, toggle: {})
            header.frame = CGRect(x: 0, y: 4, width: 332, height: 32)
            header.layoutSubtreeIfNeeded()
            XCTAssertEqual(header.frame.height, 32, accuracy: 0.5)
            XCTAssertEqual(header.inkView.frame.height, 30, accuracy: 0.5)
        }
    }
}
