import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class TaskEmptyStateTests: XCTestCase {
    private var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        calendar.firstWeekday = 2
        return calendar
    }
    private var now: Date { calendar.date(from: DateComponents(year: 2026, month: 11, day: 4, hour: 12))! }

    private final class BackingCanvas: FlippedView {
        let fill: NSColor
        init(frame: NSRect, fill: NSColor) {
            self.fill = fill
            super.init(frame: frame)
        }
        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { true }
        override func draw(_ dirtyRect: NSRect) { fill.setFill(); bounds.fill() }
    }

    private func allSubviews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allSubviews(in:))
    }

    private func hostInWindow(_ view: NSView, size: CGSize, background: NSColor? = nil, appearance: NSAppearance.Name = .aqua) -> NSWindow {
        _ = NSApplication.shared
        let root: NSView
        if let background {
            let canvas = BackingCanvas(frame: NSRect(origin: .zero, size: size), fill: background)
            view.frame = canvas.bounds
            view.autoresizingMask = [.width, .height]
            canvas.addSubview(view)
            root = canvas
        } else {
            view.frame = NSRect(origin: .zero, size: size)
            root = view
        }
        root.appearance = NSAppearance(named: appearance)
        let window = NSWindow(contentRect: root.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.appearance = NSAppearance(named: appearance)
        window.contentView = root
        root.layoutSubtreeIfNeeded()
        root.displayIfNeeded()
        return window
    }

    func testEveryPresetCopyAndCreationDefault() {
        let cases: [(String, String, String?, Bool)] = [
            ("all", "这里什么都没有", nil, true),
            ("today", "今天没有安排", "2026-11-04", true),
            ("tomorrow", "明天没有任务", "2026-11-05", true),
            ("week", "本周没有任务", "2026-11-02", true),
            ("nextweek", "下周没有任务", "2026-11-09", true),
            ("next7", "未来 7 天没有任务", "2026-11-04", true),
            ("overdue", "没有已逾期的任务", nil, false),
            ("undated", "没有无日期的任务", nil, true),
            ("done", "还没有已完成的任务", nil, false),
        ]
        for (scope, title, due, adding) in cases {
            for groupID in [nil, "project"] as [String?] {
                let state = TaskEmptyState(scope: scope, groupID: groupID, now: now, calendar: calendar)
                XCTAssertEqual(state.title, scope == "all" && groupID != nil ? "这个分组还没有任务" : title, scope)
                XCTAssertEqual(state.dueDate, due, scope)
                XCTAssertEqual(state.groupID, groupID ?? DotistGroup.inboxID)
                XCTAssertEqual(state.allowsAdding, adding)
                XCTAssertEqual(state.hint, adding ? "点击底部输入框直接添加。" : nil)
            }
        }
        XCTAssertEqual(TaskEmptyState.addTitle, "添加任务")
        XCTAssertEqual(TaskEmptyState.addAccessibilityLabel, "在这里添加任务")
    }

    func testCustomRangeOverridesPresetAndKeepsGroup() {
        for scope in ["all", "today", "done", "overdue"] {
            let state = TaskEmptyState(scope: scope, groupID: "project", customRange: TaskDateRange("2026-12-12", "2026-12-03"), now: now, calendar: calendar)
            XCTAssertEqual(state.title, "这个日期范围内没有任务")
            XCTAssertEqual(state.dueDate, "2026-12-03")
            XCTAssertEqual(state.groupID, "project")
            XCTAssertTrue(state.allowsAdding)
            XCTAssertNotNil(state.hint)
        }
        var sunday = calendar
        sunday.firstWeekday = 1
        XCTAssertEqual(TaskEmptyState(scope: "week", groupID: nil, now: now, calendar: sunday).dueDate, "2026-11-01")
    }

    func testCreationDefaultsProduceTasksThatMatchTheirFilter() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wN2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let group = try store.addGroup(name: "Project")
        for scope in ["today", "tomorrow", "week", "nextweek", "next7", "undated", "all"] {
            for groupID in [nil, group.id] as [String?] {
                let state = TaskEmptyState(scope: scope, groupID: groupID, now: now, calendar: calendar)
                let task = try store.addTask(title: TaskDraftFlow.titleToSave("  A small task  ")!, category: state.groupID, dueDate: state.dueDate)
                XCTAssertNil(task.parentId)
                XCTAssertFalse(task.completed)
                XCTAssertEqual(task.title, "A small task")
                let result = TaskFiltering([task], now: now, calendar: calendar).filter(scope: scope, groupID: groupID)
                XCTAssertEqual(result.matches.map(\.id), [task.id], scope)
            }
        }
        XCTAssertNil(TaskDraftFlow.titleToSave("  \n  "))
    }

    func testOnlyComposerRenamesImplicitInboxInEveryLanguage() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wN2-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let group = try store.addGroup(name: "Project")
        for language in ["zh-CN", "en", "fr", "de", "zh-TW"] {
            var patch = DotistSettingsPatch()
            patch.language = language
            _ = try store.updateSettings(patch)
            let model = try AppModel(store: store)
            XCTAssertEqual(model.composerGroupDisplayName(nil), model.text("全部"))
            XCTAssertEqual(model.composerGroupDisplayName(DotistGroup.inboxID), model.text("全部"))
            XCTAssertEqual(model.groupDisplayName(DotistGroup.inboxID), model.text("无分组"))
            XCTAssertEqual(model.composerGroupDisplayName(group.id), "Project")
        }
    }

    func testDistanceFadingHoverFocusAndAccessibility() {
        XCTAssertEqual(TaskDateFilterMetrics.rowHeight, 34)
        let expected = [1.0, 0.78, 0.58, 0.42, 0.32, 0.32]
        for distance in expected.indices {
            XCTAssertEqual(TaskDateFilterMetrics.opacity(distance: distance), expected[distance])
            XCTAssertGreaterThanOrEqual(TaskDateFilterMetrics.opacity(distance: distance, hovered: true), 0.9)
            XCTAssertEqual(TaskDateFilterMetrics.opacity(distance: distance, focused: true), 1)
            XCTAssertEqual(TaskDateFilterMetrics.opacity(distance: distance, increasedContrast: true), 1)
            XCTAssertEqual(TaskDateFilterMetrics.opacity(distance: distance, voiceOver: true), 1)
        }
        let filters = ["done", "all", "today", "week", "undated"]
        XCTAssertEqual(filters.map { TaskDateFilterMetrics.distance(of: $0, selected: "today", in: filters) }, [2, 1, 0, 1, 2])
        XCTAssertEqual(TaskDateFilterMetrics.distance(of: "week", selected: nil, in: filters), 0)
        XCTAssertEqual(TaskDateFilterMetrics.distance(of: "week", selected: "hidden", in: filters), 0)
    }

    func testEmptyStateCopyUsesFullwidthPunctuation() throws {
        let scopes = ["all", "today", "tomorrow", "week", "nextweek", "next7", "overdue", "undated", "done"]
        var copy = scopes.map { TaskEmptyState(scope: $0, groupID: nil, now: now, calendar: calendar).title }
        copy += [TaskEmptyState(scope: "all", groupID: "project").title,
                 TaskEmptyState(scope: "today", groupID: nil, customRange: TaskDateRange("2026-11-01", "2026-11-02")).title,
                 TaskEmptyState.addTitle, TaskEmptyState.addAccessibilityLabel]
        let hint = try XCTUnwrap(TaskEmptyState(scope: "today", groupID: nil).hint)
        copy.append(hint)
        XCTAssertTrue(hint.hasSuffix("。"))
        let halfwidth = try NSRegularExpression(pattern: #"[,.:;!?()]|\.\.\.|--|[0-9][\p{Han}]|[\p{Han}][A-Za-z]"#)
        for value in copy {
            XCTAssertNil(halfwidth.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)), value)
        }
    }

    func testEmptyStateShowsClickableHintAndDashedTrailWithoutPlusButton() throws {
        _ = NSApplication.shared
        let canvas = BackingCanvas(frame: CGRect(x: 0, y: 0, width: 364, height: 420), fill: .white)
        let emptyView = TaskEmptyStateView(frame: canvas.bounds)
        emptyView.configure(
            title: "这里什么都没有",
            hint: "点击底部输入框直接添加。",
            allowsAdding: true,
            addAccessibilityLabel: TaskEmptyState.addAccessibilityLabel,
            language: "zh-CN"
        )
        canvas.addSubview(emptyView)
        emptyView.layoutSubtreeIfNeeded()
        XCTAssertTrue(emptyView.trailVisible, "Tall empty viewport must display the dashed curly guide toward the bottom composer")
        XCTAssertEqual(emptyView.addButton.frame.midX, emptyView.bounds.midX, accuracy: 0.5)

        let bitmap = try XCTUnwrap(renderAppKitView(canvas, size: canvas.bounds.size, scale: 2, appearance: .aqua))
        let yStart = max(0, Int(ceil((emptyView.addButton.frame.maxY + 12) * 2)))
        let yEnd = min(bitmap.pixelsHigh, Int(floor((emptyView.bounds.height - 10) * 2)))
        var trailPixels = 0
        for y in yStart..<yEnd {
            for x in 0..<bitmap.pixelsWide {
                if let c = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.deviceRGB),
                   max(c.redComponent, c.greenComponent, c.blueComponent) < 0.92 {
                    trailPixels += 1
                }
            }
        }
        XCTAssertGreaterThan(trailPixels, 40, "Dashed loopy trail and downward arrow must render visibly below the hint copy")

        // Very short viewport hides the trail cleanly instead of colliding with text.
        emptyView.frame = CGRect(x: 0, y: 0, width: 364, height: 80)
        emptyView.layoutSubtreeIfNeeded()
        XCTAssertFalse(emptyView.trailVisible)
    }

    func testTodayPanelRendersCountForOneOverdueTask() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-today-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date())!.dotistDay
        let overdue = try store.addTask(title: "Overdue task", dueDate: yesterday)
        let model = try AppModel(store: store)
        let panel = MainPanelView(
            model: model,
            state: TaskPanelState(scope: "today"),
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {},
            primary: false
        )
        let window = hostInWindow(panel, size: CGSize(width: 364, height: 620))
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(100))
        panel.layoutSubtreeIfNeeded()
        panel.displayIfNeeded()
        _ = renderAppKitView(panel, size: panel.bounds.size, scale: 1)

        let count = try XCTUnwrap(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "today-agenda-count" })
        XCTAssertEqual(count.accessibilityLabel(), model.todayCountLabel(1))
        XCTAssertNotNil(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "task-row:\(overdue.id)" })
    }

    func testEmptyGroupPlusHandsOffToBottomFieldEditorAndPreservesDraftAndFilter() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-empty-handoff-\(UUID().uuidString)")
        let defaults = try makeTestDefaults(prefix: "empty-handoff")
        let savedFonts = DotistDesign.fontPreferences
        defer {
            DotistDesign.fontPreferences = savedFonts
            try? FileManager.default.removeItem(at: directory)
        }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let model = try AppModel(store: store)
        let expectedHintKey = try XCTUnwrap(TaskEmptyState(scope: "all", groupID: "work").hint)

        for scope in ["all", "tomorrow", "week", "undated", TaskPlanScope.today.rawValue, TaskPlanScope.week.rawValue] {
            let state = TaskPanelState(groupID: "work", scope: scope, collapseStore: TaskGroupCollapseStore(defaults: defaults))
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
            let window = hostInWindow(panel, size: CGSize(width: 364, height: 620), background: .white, appearance: .aqua)
            defer { window.makeFirstResponder(nil); window.close() }
            panel.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(80))

            let field = panel.composerField
            if scope == "all", let dir = TestArtifacts.optionalDirectory(subdir: "empty-state"),
               let root = window.contentView,
               let bitmap = renderAppKitView(root, size: root.bounds.size, scale: window.backingScaleFactor, appearance: .aqua) {
                let file = dir.appendingPathComponent("feedback-empty-group.png")
                try XCTUnwrap(bitmap.representation(using: .png, properties: [:])).write(to: file)
            }

            let button = try XCTUnwrap(allSubviews(in: panel).first { $0.accessibilityIdentifier() == "empty-state-add" } as? NSButton,
                                       "Missing empty-state clickable hint")
            XCTAssertFalse(window.isVisible)
            XCTAssertEqual(button.accessibilityLabel(), model.text(TaskEmptyState.addAccessibilityLabel))
            let buttonFrame = panel.convert(button.bounds, from: button)
            XCTAssertEqual(buttonFrame.midX, panel.bounds.midX, accuracy: 0.5)
            XCTAssertGreaterThanOrEqual(buttonFrame.width, 120)
            XCTAssertGreaterThanOrEqual(buttonFrame.height, 24)

            let hintView = try XCTUnwrap(button.subviews.compactMap { $0 as? OpticalTextView }.first {
                $0.title == model.text(expectedHintKey)
            })
            XCTAssertFalse(hintView.isHidden)

            XCTAssertTrue(button.accessibilityPerformPress())
            try await Task.sleep(for: .milliseconds(80))
            let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor,
                                       "Empty hint must focus the bottom composer input directly")
            XCTAssertTrue(window.firstResponder === editor)
            XCTAssertTrue(editor.composer === field)
            XCTAssertTrue(try store.listTasks().isEmpty, "Focusing must never create an empty task")

            editor.insertText("Keep this draft", replacementRange: NSRange(location: 0, length: 0))
            editor.setSelectedRange(NSRange(location: 5, length: 4))
            let selected = editor.selectedRanges
            panel.focusEmptyStateComposer(panel.emptyStateContext)
            try await Task.sleep(for: .milliseconds(80))
            XCTAssertTrue(field.currentEditor() === editor)
            XCTAssertEqual(editor.string, "Keep this draft")
            XCTAssertEqual(editor.selectedRanges, selected, "A reentrant focus request must not reselect or erase the draft")
            XCTAssertTrue(try store.listTasks().isEmpty)

            editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
            for _ in 0..<100 {
                if !model.busy && !model.tasks.isEmpty { break }
                try await Task.sleep(for: .milliseconds(10))
            }
            XCTAssertEqual(try store.listTasks().count, 1)
            let created = try XCTUnwrap(try store.listTasks().first)
            XCTAssertEqual(created.title, "Keep this draft")
            XCTAssertEqual(created.category, "work")
            XCTAssertEqual(created.dueDate, TaskEmptyState(scope: scope, groupID: "work").dueDate)
            if let plan = TaskPlanScope(rawValue: scope) {
                XCTAssertNil(created.dueDate)
                XCTAssertEqual(created.plannedDay != nil, plan == .today)
                XCTAssertNotNil(created.plannedWeekStart)
                XCTAssertEqual(model.filteredTasks(scope: scope, groupID: "work").matches.map(\.id), [created.id])
            }
            try store.deleteTask(created.id)
            try await Task.sleep(for: .milliseconds(80))
        }
    }

    func testFocusedBindingAcquiresEditorAfterMountAndCanReenterAfterBlur() async throws {
        _ = NSApplication.shared
        var wantsFocus = true
        let field = ComposerTextField()
        field.stringValue = "existing draft"
        field.configure(font: .systemFont(ofSize: 13), reference: "existing draft")
        field.setAccessibilityLabel("New task")
        field.frame = NSRect(x: 0, y: 0, width: 280, height: 24)

        let container = FlippedView(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        let window = NSWindow(contentRect: container.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = container
        defer { window.makeFirstResponder(nil); window.close() }

        field.editorFocusChanged = {
            let active = field.currentEditor().map { field.window?.firstResponder === $0 } ?? false
            wantsFocus = active
        }
        field.requestFocusWhenAttached = {
            DispatchQueue.main.async {
                guard wantsFocus, field.window != nil, field.currentEditor() == nil else { return }
                field.window?.makeFirstResponder(field)
            }
        }

        container.addSubview(field)
        try await Task.sleep(for: .milliseconds(80))
        let editor = try XCTUnwrap(field.currentEditor() as? ComposerFieldEditor)
        XCTAssertTrue(window.firstResponder === editor)
        XCTAssertTrue(editor.composer === field)
        XCTAssertEqual(editor.string, "existing draft")
        editor.setSelectedRange(NSRange(location: 2, length: 3))
        try await Task.sleep(for: .milliseconds(40))
        XCTAssertEqual(editor.selectedRange(), NSRange(location: 2, length: 3))

        XCTAssertTrue(window.makeFirstResponder(nil))
        XCTAssertFalse(wantsFocus)

        // Request while detached, then reattach to acquire focus cleanly.
        field.removeFromSuperview()
        wantsFocus = true
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(field.window)
        container.addSubview(field)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertTrue(window.firstResponder === field.currentEditor())
        XCTAssertNotNil(field.currentEditor())
        XCTAssertEqual(field.stringValue, "existing draft")

        // A pending request must not revive focus once withdrawn before attach finishes.
        XCTAssertTrue(window.makeFirstResponder(nil))
        field.removeFromSuperview()
        wantsFocus = true
        container.addSubview(field)
        wantsFocus = false
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertNil(field.currentEditor())
    }

    func testEmptyStatePlacementAndTranslationsFitLightDarkAndShortWindows() throws {
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))
        let samples = [
            ("zh-CN", "这个日期范围内没有任务", "点击底部输入框直接添加。"),
            ("en", "No tasks in this date range", "Click the input below to add a task."),
            ("fr", "Aucune tâche dans cette période", "Cliquez sur le champ en bas pour ajouter une tâche."),
            ("zh-Hant", "這個日期範圍內沒有任務", "點擊底部輸入框直接添加。"),
        ]
        _ = NSApplication.shared
        for (language, title, hint) in samples {
            for (schemeName, appearance, fill) in [("light", NSAppearance.Name.aqua, NSColor.white), ("dark", NSAppearance.Name.darkAqua, NSColor.black)] {
                for height: CGFloat in [160, 480] {
                    let size = CGSize(width: 364, height: height)
                    let canvas = BackingCanvas(frame: NSRect(origin: .zero, size: size), fill: fill)
                    let emptyView = TaskEmptyStateView(frame: CGRect(x: 16, y: 0, width: 332, height: height))
                    emptyView.configure(
                        title: title,
                        hint: hint,
                        allowsAdding: true,
                        addAccessibilityLabel: TaskEmptyState.addAccessibilityLabel,
                        language: language
                    )
                    canvas.addSubview(emptyView)
                    let rep = try XCTUnwrap(renderAppKitView(canvas, size: size, scale: 2, appearance: appearance))
                    XCTAssertEqual(rep.pixelsWide, 728)
                    XCTAssertEqual(rep.pixelsHigh, Int(height * 2))
                    if height == 480, let dir = TestArtifacts.optionalDirectory(subdir: "empty-state") {
                        let file = dir.appendingPathComponent("wN2-empty-\(language)-\(schemeName).png")
                        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: file)
                    }
                }
            }
        }
        XCTAssertEqual(TaskEmptyStateLayout.top(height: 480, contentHeight: 80) + 40, 480 * 0.38, accuracy: 0.01)
        XCTAssertEqual(TaskEmptyStateLayout.top(height: 60, contentHeight: 80), 0)
        XCTAssertGreaterThanOrEqual(TaskEmptyStateLayout.top(height: 160, contentHeight: 92, minimumTop: 92), 92,
                                    "Folded auxiliary section hit boxes must remain unobstructed")
    }

    func testPanelResizeGeometryCoversAllEdgesRoundedCornersAndClampsFrames() {
        let bounds = CGRect(x: 0, y: 0, width: 364, height: 620)
        // 4 straight edges
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 182, y: 3), in: bounds), .top)
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 182, y: 617), in: bounds), .bottom)
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 3, y: 310), in: bounds), .left)
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 361, y: 310), in: bounds), .right)

        // 4 rounded corner curved bezels (visible R=20 glass rim sits around ~6..10pt diagonally inward)
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 8, y: 8), in: bounds), .topLeft)
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 356, y: 8), in: bounds), .topRight)
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 8, y: 612), in: bounds), .bottomLeft)
        XCTAssertEqual(PanelResizeGeometry.edge(at: CGPoint(x: 356, y: 612), in: bounds), .bottomRight)

        // Interior controls (top-right collapse circle & bottom composer pill) must never be intercepted
        XCTAssertNil(PanelResizeGeometry.edge(at: CGPoint(x: 340, y: 22), in: bounds))
        XCTAssertNil(PanelResizeGeometry.edge(at: CGPoint(x: 20, y: 600), in: bounds))
        XCTAssertNil(PanelResizeGeometry.edge(at: CGPoint(x: 344, y: 600), in: bounds))
        XCTAssertNil(PanelResizeGeometry.edge(at: CGPoint(x: 182, y: 310), in: bounds))

        // Drag frame clamping preserves opposite edge and respects minSize + screen visibleFrame top
        let start = NSRect(x: 500, y: 200, width: 364, height: 620)
        let minSize = NSSize(width: 320, height: 440)
        let visible = NSRect(x: 0, y: 0, width: 1440, height: 900)

        let shrunkLeft = PanelResizeGeometry.resizedFrame(from: start, edge: .left, delta: CGPoint(x: 100, y: 0), minSize: minSize, visibleFrame: visible)
        XCTAssertEqual(shrunkLeft.width, 320)
        XCTAssertEqual(shrunkLeft.maxX, start.maxX)

        let grownTopRight = PanelResizeGeometry.resizedFrame(from: start, edge: .topRight, delta: CGPoint(x: 40, y: 200), minSize: minSize, visibleFrame: visible)
        XCTAssertEqual(grownTopRight.width, 404)
        XCTAssertEqual(grownTopRight.maxY, visible.maxY)
        XCTAssertEqual(grownTopRight.minX, start.minX)
        XCTAssertEqual(grownTopRight.minY, start.minY)

        let shrunkBottom = PanelResizeGeometry.resizedFrame(from: start, edge: .bottom, delta: CGPoint(x: 0, y: 300), minSize: minSize, visibleFrame: visible)
        XCTAssertEqual(shrunkBottom.height, 440)
        XCTAssertEqual(shrunkBottom.maxY, start.maxY)
    }
}
