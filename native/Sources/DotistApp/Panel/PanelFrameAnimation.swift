import AppKit
import CoreText
import DotistCore
import QuartzCore

/// The observed whole-rect animator produced integer frames with reversing
/// edges. Align edges at one shared progress before deriving the rect, keeping
/// those geometric invariants without assuming AppKit's internal rounding rule.
@MainActor
final class PanelFrameAnimation {
    private weak var window: NSWindow?
    private let start: NSRect
    private let target: NSRect
    private let applyFrame: ((NSRect) -> Void)?
    private let settleBeforeResize: Bool
    private var waitingToResize = false
    private var previous: NSRect
    private var completion: (() -> Void)?
    let duration: TimeInterval
    private var task: Task<Void, Never>?
    private(set) var displayLink: CADisplayLink?
    private var began: TimeInterval = 0
    var isAnimating: Bool { task != nil || displayLink != nil }

    init(window: NSWindow, target: NSRect, duration: TimeInterval,
         from initialFrame: NSRect? = nil, settleBeforeResize: Bool = false,
         applyFrame: ((NSRect) -> Void)? = nil, completion: @escaping () -> Void) {
        self.window = window
        start = initialFrame ?? window.frame
        previous = start
        self.applyFrame = applyFrame
        self.settleBeforeResize = settleBeforeResize
        self.target = target
        self.completion = completion
        self.duration = duration
    }
    isolated deinit { stopDrivers() }

    func startMotion(beganAt: CFTimeInterval? = nil, initialLead: TimeInterval = 0) {
        guard completion != nil, !isAnimating else { return }
        if duration <= 0 { currentProgress = 1; return }
        guard let window else { cancel(); return }
        began = beganAt ?? CACurrentMediaTime()
        if beganAt != nil {
            advanceFrame(at: max(CACurrentMediaTime(), began + initialLead))
            guard completion != nil else { return }
        }
        if window.isVisible, window.screen != nil {
            guard let view = window.contentView else { currentProgress = 1; return }
            let target = WeakDisplayLinkTarget { [weak self] link in
                guard let self else { return false }
                self.advanceFrame(at: max(CACurrentMediaTime(), link.targetTimestamp),
                                  displayPeriod: link.targetTimestamp - link.timestamp)
                return true
            }
            let link = view.displayLink(target: target, selector: #selector(WeakDisplayLinkTarget.tick(_:)))
            displayLink = link
            link.add(to: .main, forMode: .common)
            // The view's clock can pause if its window is ordered out mid-morph.
            if applyFrame != nil {
                task = Task { [weak self, duration] in
                    do { try await Task.sleep(for: .seconds(duration + 0.05)) }
                    catch { return }
                    guard let self else { return }
                    self.waitingToResize = false
                    self.currentProgress = 1
                }
            }
            return
        }
        // Unordered/no-screen fixtures have no display callbacks. This bounded
        // fallback is never started alongside a visible window's display link.
        let began = self.began
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let duration = self?.duration else { return }
                let elapsed = CACurrentMediaTime() - began
                self?.advanceFrame()
                if elapsed >= duration { self?.task = nil; return }
                do { try await Task.sleep(for: .seconds(min(1.0 / 60, duration - elapsed))) }
                catch { return }
            }
        }
    }
    func cancel() {
        completion = nil
        stopDrivers()
    }
    private func stopDrivers() {
        task?.cancel(); task = nil
        displayLink?.invalidate(); displayLink = nil
    }
    fileprivate func advanceFrame(at time: CFTimeInterval = CACurrentMediaTime(), displayPeriod: CFTimeInterval = 0) {
        guard completion != nil, duration > 0 else { return }
        if waitingToResize {
            finish()
            return
        }
        if settleBeforeResize, displayPeriod > 0, time + displayPeriod >= began + duration {
            // Give AppKit a display interval with the final silhouette in the
            // existing backing surface before resizing the native window.
            waitingToResize = true
            currentProgress = 1
            return
        }
        let progress = Float(min(1, max(0, (time - began) / duration)))
        if progress > currentProgress { currentProgress = progress }
    }

    private func finish() {
        let done = completion
        completion = nil
        stopDrivers()
        done?()
    }
    var currentProgress: Float = 0 {
        didSet {
            guard completion != nil else { return }
            guard let window else { cancel(); return }
            let progress = CGFloat(currentProgress)
            if let applyFrame {
                let frame = surfaceFrame(progress: progress)
                if frame != previous { applyFrame(frame) }
                previous = frame
            } else {
                applyWindowFrame(window, progress: progress)
            }
            if progress >= 1 && !waitingToResize { finish() }
        }
    }

    private func surfaceFrame(progress: CGFloat) -> NSRect {
        if progress <= 0 { return start }
        if progress >= 1 { return target }
        // The local surface can move by subpixels. Only AppKit's window
        // frame needs integer edge quantization.
        let eased = Self.easedProgress(progress)
        // A slight head start makes the small opening steps visible. Blend it
        // away before the midpoint so the established settling curve holds.
        let lead = target.height > start.height ? 0.25 * max(0, 1 - 2 * progress) : 0
        let amount = eased + lead * (progress - eased)
        return NSRect(x: start.minX + (target.minX - start.minX) * amount,
                      y: start.minY + (target.minY - start.minY) * amount,
                      width: start.width + (target.width - start.width) * amount,
                      height: start.height + (target.height - start.height) * amount)
    }

    private func applyWindowFrame(_ window: NSWindow, progress: CGFloat) {
        let frame = Self.frame(from: start, to: target, progress: progress, previous: previous)
        if window.frame != frame {
            window.setFrame(frame, display: progress >= 1 || displayLink == nil)
        }
        previous = window.frame
    }

    /// Invert the x coordinate of CA's easeInEaseOut cubic.
    static func easedProgress(_ time: CGFloat) -> CGFloat {
        CGFloat(DotistUnitCurve.easeInOut(Double(time)))
    }

    static func frame(from start: NSRect, to target: NSRect, progress: CGFloat, previous: NSRect) -> NSRect {
        if progress <= 0 { return start }; if progress >= 1 { return target }
        let p = easedProgress(progress)
        func axis(_ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat,
                  _ previousSize: CGFloat) -> (CGFloat, CGFloat) {
            var low = (a + (c - a) * p).rounded(), high = (b + (d - b) * p).rounded()
            // Edge rounding can otherwise reverse size when parallel edges move
            // by different amounts. Advance the dominant edge to preserve size.
            let size = min(max(high - low, min(previousSize, d - c)), max(previousSize, d - c))
            if abs(c - a) >= abs(d - b) { low = high - size } else { high = low + size }
            return (low, high - low)
        }
        let x = axis(start.minX, start.maxX, target.minX, target.maxX, previous.width)
        let y = axis(start.minY, start.maxY, target.minY, target.maxY, previous.height)
        return NSRect(x: x.0, y: y.0, width: x.1, height: y.1)
    }
}

