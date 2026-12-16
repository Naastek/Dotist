import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class PanelFeedbackRevisionTests: XCTestCase {
    private final class SolidCanvasView: FlippedView {
        var fillColor: NSColor
        init(frame: CGRect, color: NSColor) {
            self.fillColor = color
            super.init(frame: frame)
            wantsLayer = true
        }
        required init?(coder: NSCoder) { nil }
        override var isOpaque: Bool { fillColor.alphaComponent >= 1 }
        override func draw(_ dirtyRect: NSRect) {
            fillColor.setFill()
            bounds.fill()
        }
    }

    private func defaults() throws -> UserDefaults {
        try makeTestDefaults(prefix: "panel-feedback")
    }

    private func store() throws -> TaskStore {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-wL1-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: directory) }
        return try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
    }

    private func settle(_ panelView: MainPanelView) async throws {
        panelView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(120))
        panelView.reloadAll()
        panelView.layoutSubtreeIfNeeded()
        panelView.refreshCachedFramesFromTable()
    }

    func testRenderedActionColumnStaysFixedAndMissingActionsShrinkLeft() throws {
        // Pixel bounds exercise the live AppKit row geometry (`TaskRowLayout` + `TaskRowActionMetrics`),
        // including the trailing metadata and action columns inside the 364pt row with 16pt horizontal inset.
        for metadataWidth: CGFloat in [0, 18, 24, 63, 88, 104, 132] {
            for count in 1...3 {
                let actionWidth = TaskRowActionMetrics.width(count: count)
                let outerSize = CGSize(width: 364, height: 32)
                let outer = SolidCanvasView(frame: CGRect(origin: .zero, size: outerSize), color: .white)
                let contentArea = FlippedView(frame: CGRect(x: 16, y: 0, width: 332, height: 32))
                let metadataView = SolidCanvasView(
                    frame: TaskRowLayout.metadataFrame(in: contentArea.bounds, metadataSize: CGSize(width: metadataWidth, height: 20)),
                    color: NSColor(srgbRed: 0, green: 1, blue: 0, alpha: 1)
                )
                let actionView = SolidCanvasView(
                    frame: TaskRowActionMetrics.frame(row: contentArea.bounds, metadataWidth: metadataWidth, actionWidth: actionWidth),
                    color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
                )
                contentArea.addSubview(metadataView)
                contentArea.addSubview(actionView)
                outer.addSubview(contentArea)

                let rep = try XCTUnwrap(renderAppKitView(outer, size: outerSize, scale: 2, appearance: .aqua))
                if metadataWidth == 18 && count == 3,
                   let dir = TestArtifacts.optionalDirectory(subdir: "panel-feedback") {
                    try rep.representation(using: .png, properties: [:])?.write(to: dir.appendingPathComponent("action-layout.png"))
                }
                var xs: [CGFloat] = []
                for y in 0..<rep.pixelsHigh {
                    for x in 0..<rep.pixelsWide {
                        guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                        if color.redComponent > 0.9 && color.greenComponent < 0.1 { xs.append(CGFloat(x) / 2) }
                    }
                }
                let expectedRight = 348 - (metadataWidth > 0 ? metadataWidth + 8 : 0)
                XCTAssertEqual(try XCTUnwrap(xs.max()) + 0.5, expectedRight, accuracy: 0.5)
                XCTAssertEqual(try XCTUnwrap(xs.min()), expectedRight - actionWidth, accuracy: 0.5)
                XCTAssertLessThanOrEqual(expectedRight, 348 - metadataWidth)
            }
        }
    }

    func testSelectedFilterFontAndReservedSlotsAreStableInEveryLanguage() async throws {
        _ = NSApplication.shared
        XCTAssertEqual(TaskDateFilterMetrics.size(selected: true), 17)
        XCTAssertEqual(TaskDateFilterMetrics.size(selected: false), 14)
        XCTAssertEqual(TaskDateFilterMetrics.weight(selected: true), .medium)
        XCTAssertEqual(TaskDateFilterMetrics.weight(selected: false), .regular)
        for (language, title) in [("zh-CN", "已逾期"), ("en", "Tomorrow"), ("fr", "Tout"), ("zh-Hant", "今天")] {
            let expected = ceil((title as NSString).size(withAttributes: [.font: DotistDesign.nativeFont(17, weight: .medium, language: language)]).width)
            XCTAssertEqual(TaskDateFilterMetrics.slotWidth(title: title, language: language), expected)
            var widths: [CGFloat] = []
            for selected in [false, true] {
                let button = DraggableFilterButtonView(id: "test", title: title, selected: selected, language: language, choose: {})
                widths.append(button.intrinsicContentSize.width)
            }
            XCTAssertEqual(widths[0], expected, accuracy: 0.5)
            XCTAssertEqual(widths[1], expected, accuracy: 0.5)
        }
    }

    func testHoverBackgroundPriorityAndDragSuppression() {
        func state(_ hovered: Bool = false, _ selected: Bool = false, _ editing: Bool = false, _ dragging: Bool = false) -> TaskRowBackgroundState {
            .init(hovered: hovered, selected: selected, editing: editing, dragging: dragging)
        }
        XCTAssertEqual(state().opacity, 0)
        XCTAssertEqual(state(true).opacity, 0.10)
        XCTAssertEqual(state(true, true).opacity, 0.16)
        XCTAssertEqual(state(true, true, true).opacity, 0.18)
        XCTAssertEqual(state(true, false, false, true).opacity, 0)
        XCTAssertEqual(state(false, true, false, true).opacity, 0.16)
        XCTAssertEqual(state(false, false, true, true).opacity, 0.18)
        // Leaving a row and ending a drag both return to the current state.
        XCTAssertEqual(TaskRowBackgroundState(hovered: true, selected: true, editing: false, dragging: true, carried: true), .idle)
        XCTAssertEqual(state(), .idle)
        XCTAssertEqual(state(true), .hovered)
    }

    func testCollapsePersistsAndSharesChangesWithoutHidingHeaderlessInbox() throws {
        let defaults = try defaults()
        let collapse = TaskGroupCollapseStore(defaults: defaults)
        let all = TaskPanelState(collapseStore: collapse)
        let panel = TaskPanelState(groupID: "work", scope: "today", collapseStore: collapse)
        all.setGroupCollapsed(true, id: "work")
        all.setGroupCollapsed(true, id: "life")
        XCTAssertEqual(panel.collapsedGroups, ["work", "life"])
        XCTAssertEqual(defaults.stringArray(forKey: "dotist.collapsedGroups"), ["life", "work"])
        XCTAssertEqual(TaskGroupCollapseStore(defaults: defaults).ids, ["work", "life"])
        XCTAssertFalse(panel.showsGroupContents("work"))
        XCTAssertTrue(panel.showsGroupContents("work", hasHeader: false))
        all.setGroupCollapsed(true, id: DotistGroup.inboxID)
        XCTAssertTrue(all.showsGroupContents(DotistGroup.inboxID))
        panel.setGroupCollapsed(false, id: "work")
        XCTAssertEqual(all.collapsedGroups, ["life"])
        XCTAssertEqual(TaskGroupCollapseStore(defaults: defaults).ids, ["life"])
    }

    func testTodayHasNoRepeatedHeadingAndRetainsOtherSections() async throws {
        _ = NSApplication.shared
        let store = try store()
        let today = Date().dotistDay
        let task = try store.addTask(title: "today", category: DotistGroup.inboxID, dueDate: today)
        _ = try store.addTask(title: "late", category: DotistGroup.inboxID, dueDate: "2000-01-01")
        let model = try AppModel(store: store)
        let state = TaskPanelState(scope: "today", collapseStore: TaskGroupCollapseStore(defaults: try defaults()))
        let panel = DotistPanel(contentRect: CGRect(x: 0, y: 0, width: 364, height: 620), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let main = MainPanelView(model: model, state: state, showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, collapse: {}, primary: false)
        main.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        panel.contentView = main
        try await settle(main)

        func sectionHeadings() -> [String] {
            main.presentedEntries.compactMap { entry in
                if case .sectionHeader(let title, _, _, _, _, _, _, _, _) = entry.kind { return title }
                return nil
            }
        }
        XCTAssertFalse(sectionHeadings().contains(model.text("今天")))
        XCTAssertEqual(sectionHeadings(), [model.text("已逾期")])
        XCTAssertTrue(main.rowFrames.contains { $0.task.id == task.id })
        state.scope = "overdue"
        try await settle(main)
        XCTAssertEqual(sectionHeadings(), [model.text("已逾期")])
    }

    func testCollapseFiltersWholeTreesCompletedSectionAndDateTagResults() async throws {
        _ = NSApplication.shared
        let store = try store()
        let group = try store.addGroup(name: "Collapsible")
        let root = try store.addTask(title: "root #focus", category: group.id, dueDate: Date().dotistDay)
        let child = try store.addTask(title: "child #focus", category: group.id, parentId: root.id, dueDate: Date().dotistDay)
        let completed = try store.addTask(title: "done", category: group.id)
        _ = try store.patchTask(id: completed.id, completed: true)
        let inbox = try store.addTask(title: "ungrouped #focus", category: DotistGroup.inboxID, dueDate: Date().dotistDay)
        let model = try AppModel(store: store)
        let collapse = TaskGroupCollapseStore(defaults: try defaults())
        let state = TaskPanelState(collapseStore: collapse)
        state.folded.insert(group.id)

        let panel = DotistPanel(contentRect: CGRect(x: 0, y: 0, width: 364, height: 620), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isReleasedWhenClosed = false
        defer { panel.close() }
        let main = MainPanelView(model: model, state: state, showViews: {}, showSearch: {}, showSettings: {}, showGroupPanel: { _ in }, collapse: {}, primary: false)
        main.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        panel.contentView = main

        func waitForPresentation(_ expected: Set<String>, phase: String) async throws {
            let deadline = ProcessInfo.processInfo.systemUptime + 2
            repeat {
                main.layoutSubtreeIfNeeded()
                await Task.yield()
                main.layoutSubtreeIfNeeded()
                main.refreshCachedFramesFromTable()
                if Set(main.rowFrames.map(\.task.id)) == expected {
                    return
                }
                try await Task.sleep(for: .milliseconds(5))
            } while ProcessInfo.processInfo.systemUptime < deadline
            XCTFail("Bounded presentation wait expired: \(phase), rows=\(main.rowFrames.map(\.task.title))")
        }

        try await waitForPresentation([root.id, child.id, completed.id, inbox.id], phase: "initial")
        XCTAssertEqual(Set(main.rowFrames.map(\.task.id)), [root.id, child.id, completed.id, inbox.id])
        let expandedHeader = try XCTUnwrap(main.groupFrames.first { $0.id == group.id }).frame
        let expandedHeight = (main.rowFrames.filter { $0.task.category == group.id }.map(\.frame.maxY).max() ?? expandedHeader.maxY) - expandedHeader.minY

        state.setGroupCollapsed(true, id: group.id)
        try await waitForPresentation([inbox.id], phase: "collapse")
        XCTAssertEqual(main.rowFrames.map(\.task.id), [inbox.id])
        let collapsedHeight = try XCTUnwrap(main.groupFrames.first { $0.id == group.id }).frame.height
        XCTAssertLessThan(collapsedHeight, expandedHeight)
        XCTAssertGreaterThanOrEqual(collapsedHeight, 30, "Header must remain available for expansion")

        state.scope = "today"; state.activeTag = "focus"
        try await waitForPresentation([inbox.id], phase: "date-tag")
        XCTAssertEqual(main.rowFrames.map(\.task.id), [inbox.id])
        XCTAssertEqual(Set(model.todayTaskSections(tag: "focus").today.matches.map(\.id)), [root.id, child.id, inbox.id], "Collapse changes presentation, never the query or business data")

        state.setGroupCollapsed(false, id: group.id)
        try await waitForPresentation([root.id, child.id, inbox.id], phase: "expand")
        XCTAssertEqual(Set(main.rowFrames.map(\.task.id)), [root.id, child.id, inbox.id])
        XCTAssertTrue(state.expanded.isEmpty, "Parent tasks continue to show their descendants")
    }

    func testCollapsedGroupAppendTargetMovesSubtreeAfterExistingRoots() throws {
        let store = try store()
        let group = try store.addGroup(name: "Destination")
        let existing = try store.addTask(title: "existing", category: group.id)
        let root = try store.addTask(title: "dragged", category: DotistGroup.inboxID)
        let child = try store.addTask(title: "child", category: root.category, parentId: root.id)
        let state = TaskPanelState(collapseStore: TaskGroupCollapseStore(defaults: try defaults()))
        state.setGroupCollapsed(true, id: group.id)
        state.setGroupCollapsed(false, id: group.id)
        let target = TaskCollapsedGroupDrop.target(groupID: group.id)
        XCTAssertNil(target.parentID)
        XCTAssertNil(target.beforeID)
        try TaskDragBatch.commit(ids: [root.id], target: target, store: store)
        let hierarchy = TaskHierarchy(try store.listTasks())
        XCTAssertEqual(hierarchy.outline().filter { $0.category == group.id && $0.parentId == nil }.map(\.id), [existing.id, root.id])
        XCTAssertEqual(hierarchy.children(of: root.id).map(\.id), [child.id])
        XCTAssertFalse(state.collapsedGroups.contains(group.id))
    }

    func testSelectedFilterAndGroupDisclosureKeepOpticalCenterWithinHalfPoint() async throws {
        _ = NSApplication.shared
        let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        DotistDesign.registerFonts(in: repo.appendingPathComponent(".cache/native-migration/fonts"))

        func renderOnWhite(_ view: NSView, width: CGFloat, height: CGFloat) throws -> NSBitmapImageRep {
            let size = CGSize(width: width, height: height)
            let canvas = SolidCanvasView(frame: CGRect(origin: .zero, size: size), color: .white)
            view.frame = canvas.bounds
            canvas.addSubview(view)
            return try XCTUnwrap(renderAppKitView(canvas, size: size, scale: 2, appearance: .aqua))
        }

        func center(_ rep: NSBitmapImageRep, xRange: Range<CGFloat>) throws -> CGFloat {
            var first = rep.pixelsHigh, last = -1
            for y in 0..<rep.pixelsHigh {
                for x in Int(xRange.lowerBound * 2)..<min(rep.pixelsWide, Int(xRange.upperBound * 2)) {
                    guard let color = rep.colorAt(x: x, y: y) else { continue }
                    if max(color.redComponent, color.greenComponent, color.blueComponent) < 0.8 {
                        first = min(first, y); last = max(last, y)
                    }
                }
            }
            XCTAssertGreaterThanOrEqual(last, first)
            return CGFloat(first + last + 1) / 4
        }

        for (language, title) in [("zh-CN", "工作"), ("en", "Work"), ("de", "Arbeit"), ("zh-Hant", "工作")] {
            for selected in [false, true] {
                let button = DraggableFilterButtonView(id: "optical", title: title, selected: selected, language: language, choose: {})
                let rep = try renderOnWhite(button, width: 100, height: 34)
                XCTAssertEqual(try center(rep, xRange: 0..<100), 17, accuracy: 0.5)
            }
            for collapsed in [true, false] {
                let size = CGSize(width: 200, height: 30)
                let canvas = SolidCanvasView(frame: CGRect(origin: .zero, size: size), color: .white)
                canvas.appearance = NSAppearance(named: .aqua)
                let header = GroupCollapseHeaderView(title: title, language: language, collapsed: collapsed, hovered: true, toggle: {})
                header.frame = canvas.bounds
                canvas.addSubview(header)

                let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
                window.isReleasedWhenClosed = false
                window.appearance = NSAppearance(named: .aqua)
                window.contentView = canvas
                defer { window.close() }
                canvas.layoutSubtreeIfNeeded()
                canvas.displayIfNeeded()

                let rep = try XCTUnwrap(NSBitmapImageRep(
                    bitmapDataPlanes: nil,
                    pixelsWide: Int(size.width * 2),
                    pixelsHigh: Int(size.height * 2),
                    bitsPerSample: 8,
                    samplesPerPixel: 4,
                    hasAlpha: true,
                    isPlanar: false,
                    colorSpaceName: .deviceRGB,
                    bytesPerRow: 0,
                    bitsPerPixel: 0
                ))
                rep.size = size
                canvas.cacheDisplay(in: canvas.bounds, to: rep)

                let label = header.inkView
                let frame = canvas.convert(label.bounds, from: label)
                let textCenter = try center(rep, xRange: (frame.minX + label.titleInkFrame.minX)..<(frame.minX + label.titleInkFrame.maxX))
                let arrowCenter = try center(rep, xRange: (frame.minX + label.symbolInkFrame.minX)..<(frame.minX + label.symbolInkFrame.maxX))
                XCTAssertEqual(textCenter, 15, accuracy: 0.5)
                XCTAssertEqual(arrowCenter, 15, accuracy: 0.5)
                XCTAssertEqual(textCenter, arrowCenter, accuracy: 0.5)
            }
        }
    }

    func testLiftedBlockFollowsBothPointerAxes() throws {
        let taskStore = try store()
        let task = try taskStore.addTask(title: "lifted", category: DotistGroup.inboxID)
        let model = try AppModel(store: taskStore)
        let frame = CGRect(x: 16, y: 100, width: 332, height: 32)
        let row = TaskListRowFrame(task: task, frame: frame)
        let drag = TaskListDrag(taskID: task.id, blockIDs: [task.id], visibleBlock: [row], startFrame: frame, startLocation: CGPoint(x: 80, y: 110))
        let canvasSize = CGSize(width: 364, height: 620)
        for point in [CGPoint(x: 80, y: 110), CGPoint(x: 240, y: 140)] {
            let canvas = SolidCanvasView(frame: CGRect(origin: .zero, size: canvasSize), color: .white)
            let lifted = TaskLiftedBlockView()
            lifted.configure(drag: drag, location: point, model: model, selected: false)
            let marker = SolidCanvasView(frame: lifted.bounds, color: NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
            lifted.addSubview(marker)
            canvas.addSubview(lifted)

            let rep = try XCTUnwrap(renderAppKitView(canvas, size: canvasSize, scale: 1, appearance: .aqua))
            var minX = rep.pixelsWide, minY = rep.pixelsHigh
            for y in 0..<rep.pixelsHigh {
                for x in 0..<rep.pixelsWide {
                    guard let color = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                    if color.redComponent > 0.9 && color.greenComponent < 0.1 { minX = min(minX, x); minY = min(minY, y) }
                }
            }
            // Both axes preserve the original grabbed point.
            XCTAssertEqual(lifted.frame.minX, 16 + point.x - 80, accuracy: 0.5)
            XCTAssertEqual(lifted.frame.minY, 100 + point.y - 110, accuracy: 0.5)
            XCTAssertEqual(CGFloat(minX), 16 + point.x - 80, accuracy: 0.5)
            XCTAssertEqual(CGFloat(minY), 100 + point.y - 110, accuracy: 0.5)
        }
    }
}
