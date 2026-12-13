import AppKit
import Combine

/// These transitions belong to their local feedback surfaces, never the form root.
struct SettingsMotion {
    let reduceMotion: Bool
    var hoverDuration: TimeInterval? { reduceMotion ? nil : 0.1 }
    var selectionDuration: TimeInterval? { reduceMotion ? nil : 0.12 }
    var searchDuration: TimeInterval? { reduceMotion ? nil : 0.2 }
    var toolbarDuration: TimeInterval? { reduceMotion ? nil : 0.18 }
    static let searchHold: Duration = .milliseconds(1200)
}

@MainActor
final class SettingsSearchFeedback: ObservableObject {
    struct Request: Equatable {
        let id = UUID()
        let target: String
    }

    @Published private(set) var request: Request?
    @Published private(set) var emphasized: String?
    var motion = SettingsMotion(reduceMotion: false)
    private var expiry: Task<Void, Never>?
    private var located: UUID?
    private let sleep: (Duration) async throws -> Void

    init(sleep: @escaping (Duration) async throws -> Void = { try await Task.sleep(for: $0) }) {
        self.sleep = sleep
    }

    func select(_ target: String) {
        cancel()
        request = Request(target: target)
    }

    func layoutReady(_ anchors: Set<String>, locate: (String, TimeInterval?) -> Void) {
        guard let request, anchors.contains(request.target), located != request.id else { return }
        located = request.id
        locate(request.target, motion.searchDuration)
        // The result remains explicit even when movement is disabled.
        emphasized = request.target
        let sleep = sleep
        expiry = Task { [weak self] in
            do { try await sleep(SettingsMotion.searchHold) } catch { return }
            guard !Task.isCancelled, let self, self.request?.id == request.id else { return }
            self.emphasized = nil
            self.expiry = nil
        }
    }

    func cancel() {
        expiry?.cancel()
        expiry = nil
        request = nil
        located = nil
        emphasized = nil
    }

    deinit {
        expiry?.cancel()
    }
}

/// Observes only this host's window so closing a retained settings window cancels transient state.
final class SettingsWindowLifetimeView: NSView {
    var close: () -> Void
    private var observer: NSObjectProtocol?

    init(close: @escaping () -> Void) {
        self.close = close
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        guard let window else {
            close()
            return
        }
        observer = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }
}
