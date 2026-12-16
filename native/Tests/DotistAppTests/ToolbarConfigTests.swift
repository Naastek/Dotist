import AppKit
import DotistCore
import Foundation
import XCTest
@testable import DotistApp

@MainActor
final class ToolbarConfigTests: XCTestCase {
    func testLegacySearchIsIgnoredWithoutLosingOrderOrVisibility() throws {
        let defaults = try makeTestDefaults(prefix: "toolbar")
        // This is the exact enum-keyed dictionary representation produced by v1.
        let legacy = #"{"order":["collapse","search","lock","views","pin"],"visibility":["search","always","lock","hidden","views","always","pin","hidden","collapse","hover"]}"#
        defaults.set(Data(legacy.utf8), forKey: "dotist.toolbar.v1")
        let config = ToolbarConfig(defaults: defaults)
        XCTAssertEqual(config.order, [.lock, .views, .pin, .filter, .completion, .calendar, .color, .collapse])
        XCTAssertEqual(config.visibility(of: .lock), .hidden)
        XCTAssertEqual(config.visibility(of: .views), .always)
        XCTAssertEqual(config.visibility(of: .collapse), .always)
        XCTAssertEqual(config.visibility(of: .color), .hover)
        config.move(.color, onto: .collapse)
        config.setVisibility(.always, for: .color)
        let reloaded = ToolbarConfig(defaults: defaults)
        XCTAssertEqual(reloaded.order, config.order)
        XCTAssertEqual(reloaded.visibility, config.visibility)
    }

    func testStringKeyedLegacyStorageAlsoDropsRetiredItemsAndDuplicates() throws {
        let defaults = try makeTestDefaults(prefix: "toolbar")
        defaults.set(Data(#"{"order":["lock","search","lock","views"],"visibility":{"search":"always","views":"hidden"}}"#.utf8), forKey: "dotist.toolbar.v1")
        let config = ToolbarConfig(defaults: defaults)
        XCTAssertEqual(config.order, [.lock, .views, .filter, .completion, .calendar, .pin, .color, .collapse])
        XCTAssertEqual(config.visibility(of: .views), .hidden)
    }

    func testDefaultsMoveVisibilityAndReset() throws {
        let defaults = try makeTestDefaults(prefix: "toolbar")
        let config = ToolbarConfig(defaults: defaults)
        config.reset()
        XCTAssertEqual(config.order, [.filter, .completion, .calendar, .views, .pin, .lock, .color, .collapse])
        XCTAssertEqual(config.visibility(of: .views), .hover)
        XCTAssertEqual(config.visibility(of: .color), .hover)
        XCTAssertEqual(config.visibility(of: .collapse), .always)
        config.move(.views, onto: .lock)
        XCTAssertEqual(config.order, [.filter, .completion, .calendar, .pin, .lock, .views, .color, .collapse])
        config.move(.collapse, onto: .pin)
        XCTAssertEqual(config.order, [.filter, .completion, .calendar, .pin, .lock, .views, .color, .collapse])
        config.move(.color, onto: .collapse)
        XCTAssertEqual(config.order.last, .collapse)
        config.setVisibility(.hidden, for: .collapse)
        XCTAssertEqual(config.visibility(of: .collapse), .always)
        config.setVisibility(.always, for: .color)
        XCTAssertTrue(config.items(.always).contains(.color))
        config.reset()
        XCTAssertEqual(config.order, ToolbarConfig.defaultOrder)
        XCTAssertEqual(config.visibility, ToolbarConfig.defaultVisibility)
    }

    func testToolbarCollapseClearanceActiveVisibilityAndPopoverSecondClickGuard() throws {
        _ = NSApplication.shared
        let tempDir = FileManager.default.temporaryDirectory.appendingPathComponent("dotist-toolbar-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        let store = try TaskStore(databasePath: tempDir.appendingPathComponent("tasks.sqlite").path)
        var patch = DotistSettingsPatch()
        patch.alwaysOnTop = true
        patch.locked = true
        _ = try store.updateSettings(patch)
        let model = try AppModel(store: store)
        let state = TaskPanelState()

        let savedOrder = ToolbarConfig.shared.order
        let savedVisibility = ToolbarConfig.shared.visibility
        ToolbarConfig.shared.reset()
        defer {
            for item in ToolbarItem.allCases where item != .collapse {
                ToolbarConfig.shared.setVisibility(savedVisibility[item] ?? .hover, for: item)
            }
            for item in savedOrder where item != .collapse {
                if let first = ToolbarConfig.shared.order.first {
                    _ = first
                }
            }
        }

        let panel = MainPanelView(
            model: model,
            state: state,
            showViews: {},
            showSearch: {},
            showSettings: {},
            showGroupPanel: { _ in },
            collapse: {},
            close: nil,
            primary: true,
            isCompactOrAnimating: { false },
            sideTabDropTarget: nil,
            endSideTabDrop: nil
        )
        panel.frame = CGRect(x: 0, y: 0, width: 364, height: 620)
        panel.layoutSubtreeIfNeeded()

        // 1. Collapse button must be 100% clear of the top-right curved resize bezel.
        let collapseFrame = try XCTUnwrap(panel.toolbarFrames[.collapse])
        for pt in [
            CGPoint(x: collapseFrame.minX, y: collapseFrame.minY),
            CGPoint(x: collapseFrame.maxX, y: collapseFrame.minY),
            CGPoint(x: collapseFrame.minX, y: collapseFrame.maxY),
            CGPoint(x: collapseFrame.maxX, y: collapseFrame.maxY),
        ] {
            XCTAssertNil(
                PanelResizeGeometry.edge(at: pt, in: panel.bounds),
                "Collapse button corner \(pt) must not be stolen by PanelResizeBorderView"
            )
        }

        // 2. Persistent active states stay visible & accessible even when mouse leaves panel.
        panel.panelHovered = false
        panel.customStart = "2026-12-01"
        panel.customEnd = "2026-12-18"
        state.scope = "today"
        panel.updateToolbarButtonStates()
        panel.updateToolbarVisibility(animated: false)

        for activeItem in [ToolbarItem.filter, .calendar, .pin, .lock] {
            let btn = try XCTUnwrap(panel.toolbarItemViews[activeItem] as? ToolbarIconButton)
            XCTAssertEqual(btn.alphaValue, 1.0, accuracy: 0.01, "Active item \(activeItem) must stay visible when mouse leaves")
            XCTAssertTrue(btn.isInteractable)
            XCTAssertFalse(btn.isAccessibilityHidden(), "Visible active item \(activeItem) must not be accessibility-hidden")
        }
        let inactiveViewsBtn = try XCTUnwrap(panel.toolbarItemViews[.views] as? ToolbarIconButton)
        XCTAssertEqual(inactiveViewsBtn.alphaValue, 0.0, accuracy: 0.01, "Inactive hover item must hide when mouse leaves")
        XCTAssertFalse(inactiveViewsBtn.isInteractable)
        XCTAssertTrue(inactiveViewsBtn.isAccessibilityHidden())

        // Toggling the completion archive button enters Completed view and keeps .completion active & visible.
        panel.toggleCompletedArchive()
        panel.updateToolbarVisibility(animated: false)
        XCTAssertEqual(state.scope, "done")
        XCTAssertNil(panel.customStart)
        let completionBtn = try XCTUnwrap(panel.toolbarItemViews[.completion] as? ToolbarIconButton)
        XCTAssertEqual(completionBtn.alphaValue, 1.0, accuracy: 0.01, "Active completion archive button must stay visible")
        XCTAssertTrue(completionBtn.isInteractable)
        panel.toggleCompletedArchive()
        XCTAssertEqual(state.scope, "today", "Toggling completion archive off must restore previous scope")
        XCTAssertEqual(panel.customStart, "2026-12-01", "Toggling completion archive off must restore previous custom range")

        // Header title sits in the top-left of headerContainer, never collides with toolbar buttons,
        // and enjoys generous width when toolbar buttons compact at rest.
        panel.customStart = nil
        panel.customEnd = nil
        state.scope = "tomorrow"
        panel.panelHovered = false
        panel.updateActiveFilterLine()
        panel.updateToolbarVisibility(animated: false)
        panel.layoutSubtreeIfNeeded()
        XCTAssertTrue(panel.activeFilterLineView.superview === panel.headerContainer)
        XCTAssertEqual(panel.activeFilterLineView.alphaValue, 1.0, accuracy: 0.01)
        XCTAssertGreaterThan(panel.activeFilterLineView.frame.width, 180, "Compacted toolbar at rest must leave generous room for top-left title")
        let filterBtnAtRest = try XCTUnwrap(panel.toolbarItemViews[.filter])
        XCTAssertLessThanOrEqual(panel.activeFilterLineView.frame.maxX, filterBtnAtRest.frame.minX)

        // Hover-expanding all 8 buttons must keep title strictly left of the leftmost button (no overlap).
        panel.panelHovered = true
        panel.updateToolbarVisibility(animated: false)
        panel.layoutSubtreeIfNeeded()
        let leftmostHoveredX = panel.toolbarItemViews.values.map(\.frame.minX).min() ?? 0
        XCTAssertLessThanOrEqual(panel.activeFilterLineView.frame.maxX, leftmostHoveredX)

        // Filter strip excludes removed plan scopes and duplicate done scope.
        let stripIDs = panel.filterButtons.map(\.filterID)
        XCTAssertFalse(stripIDs.contains("plan-today"))
        XCTAssertFalse(stripIDs.contains("plan-week"))
        XCTAssertFalse(stripIDs.contains("done"))

        // 3. Transient popover auto-close on mouseDown must prevent mouseUp from immediately reopening it.
        let anchor = try XCTUnwrap(panel.toolbarItemViews[.color])
        panel.clearPopoverState(closedKind: .color, recordRecentClose: true)
        var reopened = false
        panel.togglePopover(.color, anchor: anchor) { _ in
            reopened = true
            return NSViewController()
        }
        XCTAssertFalse(reopened, "Second click on transient popover anchor must close cleanly instead of reopening")

        // 4. currentScopeLabel uses native range formatting without mixed weekday names.
        XCTAssertFalse(panel.currentScopeLabel.contains("周"))
    }
}
