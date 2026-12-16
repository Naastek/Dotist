import AppKit
import DotistCore
import XCTest
@testable import DotistApp

@MainActor
final class CompletedSubtaskVisibilityTests: XCTestCase {
    private func allSubviews(in root: NSView) -> [NSView] {
        [root] + root.subviews.flatMap(allSubviews(in:))
    }

    private func render(_ view: NSView, scale: CGFloat) throws -> NSBitmapImageRep {
        view.layoutSubtreeIfNeeded()
        view.displayIfNeeded()
        let rep = try XCTUnwrap(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: max(1, Int(ceil(view.bounds.width * scale))),
            pixelsHigh: max(1, Int(ceil(view.bounds.height * scale))),
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        rep.size = view.bounds.size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep
    }

    func testHidingCompletedChildrenPreservesParentProgressAndRestoresRows() async throws {
        _ = NSApplication.shared
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-completed-child-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try TaskStore(databasePath: directory.appendingPathComponent("tasks.sqlite").path)
        let parent = try store.addTask(title: "Open parent")
        let done = try store.addTask(title: "Completed child", parentId: parent.id)
        let open = try store.addTask(title: "Open child", parentId: parent.id)
        _ = try store.patchTask(id: done.id, completed: true)
        var settings = DotistSettingsPatch(); settings.language = "en"
        _ = try store.updateSettings(settings)
        let model = try AppModel(store: store)
        let defaults = try makeTestDefaults(prefix: "completed-subtask")
        let state = TaskPanelState(scope: "all", collapseStore: TaskGroupCollapseStore(defaults: defaults))

        let savedCompletionVisibility = ToolbarConfig.shared.visibility(of: .completion)
        if savedCompletionVisibility == .hidden {
            ToolbarConfig.shared.setVisibility(.always, for: .completion)
        }
        defer {
            if savedCompletionVisibility == .hidden {
                ToolbarConfig.shared.setVisibility(.hidden, for: .completion)
            }
        }

        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {}
        )
        panel.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        panel.panelHovered = true
        let window = NSWindow(
            contentRect: panel.frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.contentView = panel
        defer { window.close() }

        for (index, viewingArchive) in [false, true, false].enumerated() {
            if index > 0 {
                let toggle = try XCTUnwrap(allSubviews(in: panel).first {
                    $0.accessibilityIdentifier() == "completion-filter"
                } as? NSButton)
                XCTAssertTrue(toggle.accessibilityPerformPress())
            }
            try await Task.sleep(for: .milliseconds(80))
            _ = try render(panel, scale: 2)
            panel.refreshCachedFramesFromTable()
            let orderedIDs = panel.rowFrames.map(\.task.id)
            let expectedIDs = viewingArchive ? [parent.id, done.id] : [parent.id, open.id]
            XCTAssertEqual(orderedIDs.count, expectedIDs.count, "Task tree must not render duplicate rows: \(orderedIDs)")
            XCTAssertEqual(Set(orderedIDs), Set(expectedIDs))
            let progress = try XCTUnwrap(allSubviews(in: panel).first {
                $0.accessibilityIdentifier() == "task-progress:\(parent.id)"
            })
            let expected = model.text("子任务 {done}/{total}")
                .replacingOccurrences(of: "{done}", with: "1")
                .replacingOccurrences(of: "{total}", with: "2")
            XCTAssertEqual(progress.accessibilityLabel(), expected,
                           "The real parent badge must stay 1/2, including while its completed child is archived")
            XCTAssertEqual(progress.accessibilityValue() as? String, "1/2")
            XCTAssertFalse(window.isVisible)
        }
    }
}
