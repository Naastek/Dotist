import AppKit
import DotistCore

@MainActor
extension DotistDelegate {
    private static let windowXKey = "dotist.native.window.x"
    private static let windowYKey = "dotist.native.window.y"

    func restoreInitialWindowPlacement() {
        let defaults = DotistProcessDefaults.standard
        let savedX = defaults.object(forKey: Self.windowXKey) as? Double
        let savedY = defaults.object(forKey: Self.windowYKey) as? Double
        if let x = savedX, let y = savedY,
           let screen = NSScreen.screens.first(where: { $0.visibleFrame.contains(NSPoint(x: x, y: y)) }) {
            let area = screen.visibleFrame
            panel.setFrameOrigin(NSPoint(
                x: min(max(x, area.minX), max(area.minX, area.maxX - expandedSize.width)),
                y: min(max(y, area.minY), max(area.minY, area.maxY - expandedSize.height))
            ))
        } else if let area = NSScreen.main?.visibleFrame {
            panel.setFrameOrigin(NSPoint(
                x: max(area.minX, area.maxX - expandedSize.width - 16),
                y: max(area.minY, area.maxY - expandedSize.height - 16)
            ))
        } else {
            panel.center()
        }
        preferredWindowFrame = panel.frame
        if let x = savedX, let y = savedY {
            preferredWindowFrame.origin = NSPoint(x: x, y: y)
            displayOffset = NSPoint(x: panel.frame.minX - x, y: panel.frame.minY - y)
            screensChanged()
        }
    }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel,
              !bubble, !animationInProgress, panel.frame.width >= 320, panel.frame.height >= 440 else { return }
        expandedSize = panel.frame.size
        motion.expandedSize = expandedSize
    }

    func windowDidEndLiveResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel, !bubble, !animationInProgress else { return }
        var patch = DotistSettingsPatch()
        patch.windowWidth = UInt32(max(320, panel.frame.width.rounded()))
        patch.windowHeight = UInt32(max(440, panel.frame.height.rounded()))
        model.updateSettings(patch)
        rememberWindowFrame(panel.frame)
    }

    func windowDidMove(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === panel, !animationInProgress, motion?.preparingExpansion != true else { return }
        // Only a user's drag changes the preferred placement. Display rearrangement is temporary.
        guard NSEvent.pressedMouseButtons & 1 != 0 || userMoveInProgress else { return }
        userMoveInProgress = true
        // Follow the pointer's display so adjoining monitors remain reachable.
        let pointer = NSEvent.mouseLocation
        if let screen = NSScreen.screens.first(where: { $0.frame.contains(pointer) }) ?? window.screen {
            let area = screen.visibleFrame
            let frame = window.frame
            // Resting floating rail sits to the left of the card with a clean breathing gap.
            let tabInset = motion.bubble ? 0 : SideTabGeometry.selectedWidth + SideTabGeometry.panelGap
            let rightLimit = max(area.minX, area.maxX - frame.width)
            let leftLimit = min(rightLimit, area.minX + tabInset)
            let origin = NSPoint(
                x: min(max(frame.minX, leftLimit), rightLimit),
                y: min(max(frame.minY, area.minY), max(area.minY, area.maxY - frame.height))
            )
            if origin != frame.origin { window.setFrameOrigin(origin) }
        }
        moveCheck?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.finishMove() }
        moveCheck = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func finishMove() {
        guard !animationInProgress else { return }
        if NSEvent.pressedMouseButtons & 1 != 0 {
            let work = DispatchWorkItem { [weak self] in self?.finishMove() }
            moveCheck = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.2, execute: work)
            return
        }
        userMoveInProgress = false
        if motion.finishBubbleMove() != nil { return }
        rememberWindowFrame(panel.frame)
    }

    func rememberWindowFrame(_ frame: NSRect) {
        displayOffset = .zero
        let defaults = DotistProcessDefaults.standard
        defaults.set(frame.minX, forKey: Self.windowXKey)
        defaults.set(frame.minY, forKey: Self.windowYKey)
        preferredWindowFrame = frame
    }

    static func screenPlacement(for frame: NSRect, screens: [NSRect], main: NSRect) -> NSRect {
        if screens.contains(where: {
            let overlap = $0.intersection(frame)
            return overlap.width >= 80 && overlap.height >= 80
        }) { return frame }
        return NSRect(
            x: min(max(frame.minX, main.minX), max(main.minX, main.maxX - frame.width)),
            y: min(max(frame.minY, main.minY), max(main.minY, main.maxY - frame.height)),
            width: frame.width,
            height: frame.height
        )
    }

    @objc func screensChanged() {
        motion?.cancelExpansionOnPress()
        guard !userMoveInProgress, !animationInProgress, let main = NSScreen.main?.visibleFrame else { return }
        moveCheck?.cancel()
        let target = Self.screenPlacement(for: preferredWindowFrame, screens: NSScreen.screens.map(\.visibleFrame), main: main)
        let offset = NSPoint(x: target.minX - preferredWindowFrame.minX, y: target.minY - preferredWindowFrame.minY)
        panel.setFrameOrigin(NSPoint(x: panel.frame.minX + offset.x - displayOffset.x, y: panel.frame.minY + offset.y - displayOffset.y))
        displayOffset = offset
    }

    func resetWindowSize() {
        var patch = DotistSettingsPatch()
        patch.windowWidth = 0
        patch.windowHeight = 0
        model.updateSettings(patch) { [weak self] success in
            guard success, let self else { return }
            self.expandedSize = NSSize(width: 364, height: 620)
            self.motion.expandedSize = self.expandedSize
            guard !self.bubble else { return }
            let old = self.panel.frame
            self.panel.setFrame(
                NSRect(x: old.maxX - 364, y: old.maxY - 620, width: 364, height: 620),
                display: true,
                animate: !DotistMotion.shouldReduceMotion
            )
        }
    }
}
