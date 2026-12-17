import AppKit
import CoreText
import DotistCore
import QuartzCore

/// Refresh AppKit's alpha-derived shadow throughout surface/frame animations.
/// This view draws no pixels and owns no window.

final class ShadowInvalidationView: NSView {
    private var timer: Timer?
    private var refreshDisplayLink: CADisplayLink?
    private var deadline = Date.distantPast
    private var closed = false
    private var observations: [NSObjectProtocol] = []
    #if DEBUG
    var testNow: (() -> Date)?
    var installTestTimer: ((Timer) -> Void)?
    #endif

    private var now: Date {
        #if DEBUG
        if let testNow { return testNow() }
        #endif
        return Date()
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        stop()
        closed = false
        guard let window else { return }
        for name in [NSWindow.didResizeNotification] {
            observations.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.refresh() }
            })
        }
        observations.append(NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.closed = true; self?.stopFrames() }
        })
        observations.append(NotificationCenter.default.addObserver(forName: NSWindow.didBecomeKeyNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                // Settings/search windows are retained and may reopen after close.
                self?.closed = false
                self?.refresh()
            }
        })
        refresh()
    }

    func refresh() {
        guard !closed, let window, window.hasShadow else { return }
        window.invalidateShadow()
        deadline = now.addingTimeInterval(0.45)
        guard timer == nil, refreshDisplayLink == nil else { return }
        if window.isVisible, window.screen != nil {
            // Follow the display cadence (including ProMotion), rather than
            // sampling a 120 Hz glass animation with a fixed 60 Hz timer.
            let target = WeakDisplayLinkTarget { [weak self] _ in
                guard let self else { return false }
                self.refreshFrame()
                return true
            }
            let link = displayLink(target: target, selector: #selector(WeakDisplayLinkTarget.tick(_:)))
            refreshDisplayLink = link
            link.add(to: .main, forMode: .common)
            return
        }
        // Offscreen test hosts have no display ticks; still refresh their commits.
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else { timer.invalidate(); return }
                self.refreshFrame()
            }
        }
        self.timer = timer
        #if DEBUG
        if let installTestTimer { installTestTimer(timer); return }
        #endif
        RunLoop.main.add(timer, forMode: .common)
    }

    fileprivate func refreshFrame() {
        window?.invalidateShadow()
        if window == nil || now >= deadline {
            timer?.invalidate(); timer = nil
            refreshDisplayLink?.invalidate(); refreshDisplayLink = nil
        }
    }

    private func stopFrames() {
        timer?.invalidate(); timer = nil
        refreshDisplayLink?.invalidate(); refreshDisplayLink = nil
    }

    func stop() {
        stopFrames()
        observations.forEach { NotificationCenter.default.removeObserver($0) }
        observations.removeAll()
    }
    isolated deinit { stop() }
}

