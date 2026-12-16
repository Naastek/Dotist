import AppKit
import Combine
import DotistCore

/// Ephemeral in-memory UserDefaults used under XCTest so parallel xctest
/// worker processes never race via cfprefsd or pollute ~/Library/Preferences.
final class EphemeralTestDefaults: UserDefaults {
    private let lock = NSLock()
    private var storage: [String: Any] = [:]

    override func object(forKey defaultName: String) -> Any? {
        lock.withLock { storage[defaultName] }
    }
    override func set(_ value: Any?, forKey defaultName: String) {
        lock.lock()
        defer { lock.unlock() }
        if let value { storage[defaultName] = value } else { storage.removeValue(forKey: defaultName) }
    }
    override func removeObject(forKey defaultName: String) {
        lock.withLock { _ = storage.removeValue(forKey: defaultName) }
    }
    override func string(forKey defaultName: String) -> String? { object(forKey: defaultName) as? String }
    override func stringArray(forKey defaultName: String) -> [String]? { object(forKey: defaultName) as? [String] }
    override func array(forKey defaultName: String) -> [Any]? { object(forKey: defaultName) as? [Any] }
    override func dictionary(forKey defaultName: String) -> [String: Any]? { object(forKey: defaultName) as? [String: Any] }
    override func data(forKey defaultName: String) -> Data? { object(forKey: defaultName) as? Data }
    override func bool(forKey defaultName: String) -> Bool {
        if let b = object(forKey: defaultName) as? Bool { return b }
        if let n = object(forKey: defaultName) as? NSNumber { return n.boolValue }
        return false
    }
    override func integer(forKey defaultName: String) -> Int {
        if let i = object(forKey: defaultName) as? Int { return i }
        if let n = object(forKey: defaultName) as? NSNumber { return n.intValue }
        return 0
    }
    override func double(forKey defaultName: String) -> Double {
        if let d = object(forKey: defaultName) as? Double { return d }
        if let n = object(forKey: defaultName) as? NSNumber { return n.doubleValue }
        return 0
    }
    override func float(forKey defaultName: String) -> Float {
        if let f = object(forKey: defaultName) as? Float { return f }
        if let n = object(forKey: defaultName) as? NSNumber { return n.floatValue }
        return 0
    }
}

enum DotistProcessDefaults {
    static let standard: UserDefaults = NSClassFromString("XCTestCase") != nil
        ? EphemeralTestDefaults()
        : .standard
}

/// One shared store keeps independent panels in sync without touching task data.
@MainActor
final class TaskGroupCollapseStore: ObservableObject {
    static let shared = TaskGroupCollapseStore(defaults: DotistProcessDefaults.standard)
    static let key = "dotist.collapsedGroups"
    @Published private(set) var ids: Set<String>
    private let defaults: UserDefaults

    init(defaults: UserDefaults = DotistProcessDefaults.standard) {
        self.defaults = defaults
        ids = Set(defaults.stringArray(forKey: Self.key) ?? []).subtracting([DotistGroup.inboxID])
    }

    func setCollapsed(_ collapsed: Bool, groupID: String) {
        guard groupID != DotistGroup.inboxID else { return }
        var next = ids
        if collapsed { next.insert(groupID) } else { next.remove(groupID) }
        guard next != ids else { return }
        defaults.set(next.sorted(), forKey: Self.key)
        ids = next
    }

    static func showsContents(groupID: String, hasHeader: Bool, collapsed: Set<String>) -> Bool {
        !hasHeader || groupID == DotistGroup.inboxID || !collapsed.contains(groupID)
    }
}

@MainActor
final class TaskPanelState: ObservableObject {
    @Published var groupID: String?
    @Published var scope: String
    @Published var activeTag: String?
    @Published var customStart: String?
    @Published var customEnd: String?
    @Published private(set) var collapsedGroups: Set<String> = []
    private let collapseStore: TaskGroupCollapseStore
    private var collapseObservation: AnyCancellable?

    func setGroupCollapsed(_ collapsed: Bool, id: String) { collapseStore.setCollapsed(collapsed, groupID: id) }
    func showsGroupContents(_ id: String, hasHeader: Bool = true) -> Bool {
        TaskGroupCollapseStore.showsContents(groupID: id, hasHeader: hasHeader, collapsed: collapsedGroups)
    }
    @Published var expanded: Set<String> = []
    @Published var folded: Set<String> = []

    static func scopeLabel(_ id: String) -> String {
        if let plan = TaskPlanScope(rawValue: id) { return plan.title }
        switch id {
        case "today": return "今天"
        case "tomorrow": return "明天"
        case "week": return "本周"
        case "nextweek": return "下周"
        case "next7": return "未来 7 天"
        case "overdue": return "已逾期"
        case "undated": return "无日期"
        case "done": return "已完成"
        default: return "全部"
        }
    }

    var dateFilterActive: Bool { customStart != nil || scope != "all" }
    var isTodayAgenda: Bool { customStart == nil && scope == "today" }
    var planScope: TaskPlanScope? { customStart == nil ? TaskPlanScope(rawValue: scope) : nil }

    func todayAgenda(in model: AppModel, now: Date = Date(), calendar: Calendar = .current) -> TaskTodaySections? {
        guard isTodayAgenda else { return nil }
        return model.todayTaskSections(groupID: groupID, tag: activeTag, now: now, calendar: calendar)
    }

    func filterSummary(in model: AppModel, includeGroup: Bool = true) -> String? {
        let parts = filterParts(in: model, includeGroup: includeGroup)
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    func filterParts(in model: AppModel, includeGroup: Bool = true) -> [String] {
        var parts: [String] = []
        if includeGroup, let groupID { parts.append(model.groupDisplayName(groupID)) }
        if let start = customStart {
            let end = customEnd ?? start
            parts.append(model.dateRangeLabel(start: start, end: end))
        } else if scope != "all" { parts.append(model.text(Self.scopeLabel(scope))) }
        if let activeTag { parts.append("#" + activeTag) }
        return parts
    }

    func selectedColor(in model: AppModel) -> DotistGroupColor {
        guard let groupID, let group = model.groups.first(where: { $0.id == groupID }) else {
            return DotistGroupColor(rawValue: model.settings.allColor)
        }
        return DotistGroupColor(rawValue: group.color)
    }

    func selectColor(_ color: DotistGroupColor, in model: AppModel) {
        if let groupID {
            model.setGroupColor(groupID, color)
        } else {
            var patch = DotistSettingsPatch()
            patch.allColor = color.rawValue
            model.updateSettings(patch)
        }
    }

    init(groupID: String? = nil, scope: String = "all", collapseStore: TaskGroupCollapseStore? = nil) {
        self.groupID = groupID
        self.scope = scope
        let store = collapseStore ?? .shared
        self.collapseStore = store
        collapseObservation = store.$ids.sink { [weak self] in self?.collapsedGroups = $0 }
    }
}

extension TaskPlanScope {
    var title: String { self == .today ? "今日计划" : "本周计划" }
}

/// Pure AppKit independent group panel window controller.
@MainActor
final class GroupPanelController: NSWindowController, NSWindowDelegate, ObservableObject {
    let model: AppModel
    let state: TaskPanelState
    private(set) var motion: PanelMotion!
    private(set) var mainContent: MainPanelView?
    private(set) var hostView: FloatingPanelHostView?
    var compact: Bool { motion?.bubble ?? false }
    private let didClose: (GroupPanelController) -> Void
    private var subscriptions: Set<AnyCancellable> = []

    var groupName: String { state.groupID.map { model.groupDisplayName($0) } ?? model.text("全部") }
    var tasks: [DotistTask] { model.topLevelTasks.filter { state.groupID == nil || $0.category == state.groupID } }
    var bubbleContent: BubbleContent { BubbleContent(model: model, groupID: state.groupID, fallbackTitle: groupName, state: state) }
    var remaining: Int { bubbleContent.remaining }
    var bubbleTitle: String { bubbleContent.title }

    init(
        model: AppModel,
        groupID: String,
        near frame: NSRect,
        showViews: @escaping () -> Void,
        showSearch: @escaping () -> Void,
        showSettings: @escaping () -> Void,
        showGroupPanel: @escaping (String) -> Void,
        didClose: @escaping (GroupPanelController) -> Void
    ) {
        self.model = model
        state = TaskPanelState(groupID: groupID)
        self.didClose = didClose
        guard groupID != DotistGroup.inboxID else { super.init(window: nil); return }
        let size = NSSize(width: 364, height: 620)
        let panel = DotistPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.borderless, .resizable, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.minSize = NSSize(width: 320, height: 440)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isReleasedWhenClosed = false
        panel.isMovableByWindowBackground = false
        panel.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .fullScreenDisallowsTiling]
        super.init(window: panel)
        motion = PanelMotion(
            model: model,
            panel: panel,
            size: size,
            title: { [weak self] in self?.bubbleTitle ?? "" },
            bubbleContent: { [weak self, model] in self?.bubbleContent ?? BubbleContent(model: model) }
        )
        panel.delegate = self
        applyAppearance()
        updateTitle()

        let mainContent = MainPanelView(
            model: model,
            state: state,
            showViews: showViews,
            showSearch: showSearch,
            showSettings: showSettings,
            showGroupPanel: showGroupPanel,
            collapse: { [weak self] in self?.toggleCompact() },
            close: { [weak self] in self?.closePanel() },
            primary: false,
            isCompactOrAnimating: { [weak self] in
                guard let self else { return false }
                return self.compact || self.motion.animationInProgress
            }
        )
        motion.preventsAutoCollapse = { [weak mainContent] in
            mainContent?.hasActiveInteractionPreventingAutoCollapse == true
        }
        panel.onEscapeKey = { [weak mainContent] in
            mainContent?.handleEscapeKey() ?? false
        }
        let host = FloatingPanelHostView(
            model: model,
            motion: motion,
            colorState: state,
            title: { [weak self] in self?.bubbleTitle ?? "" },
            groupName: groupName,
            contextMenu: { [weak self] event, view in self?.showBubbleMenu(event, in: view) },
            content: mainContent
        )
        self.mainContent = mainContent
        self.hostView = host
        host.onOpenReminder = { [weak self] task in
            self?.revealRemindedTask(task)
        }
        motion.onReminderPeekDidTimeout = { [weak model] taskID in
            model?.notifications.dismissPeek(taskID: taskID)
        }
        host.frame = NSRect(origin: .zero, size: size)
        host.autoresizingMask = [.width, .height]
        panel.contentView = host

        let area = (NSScreen.screens.first { $0.visibleFrame.intersects(frame) } ?? NSScreen.main)?.visibleFrame
        let origin = NSPoint(x: frame.minX - size.width - 18, y: frame.maxY - size.height - 24)
        panel.setFrameOrigin(area.map {
            NSPoint(
                x: min(max(origin.x, $0.minX + 12), $0.maxX - size.width),
                y: min(max(origin.y, $0.minY), $0.maxY - size.height)
            )
        } ?? origin)

        state.$groupID.dropFirst().sink { [weak self] id in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.contentView != nil else { return }
                guard let id, id != DotistGroup.inboxID else { self.closePanel(); return }
                self.updateTitle()
            }
        }.store(in: &subscriptions)

        model.$groups.dropFirst().sink { [weak self] groups in
            DispatchQueue.main.async { [weak self] in
                guard let self, self.window?.contentView != nil else { return }
                if let id = self.state.groupID, !groups.contains(where: { $0.id == id }) { self.closePanel(); return }
                self.updateTitle()
            }
        }.store(in: &subscriptions)
    }

    required init?(coder: NSCoder) { return nil }

    func applyAppearance() {
        window?.appearance = DotistDesign.appearance(for: model.settings.theme)
        window?.level = model.settings.alwaysOnTop ? .floating : .normal
        motion?.refreshShadow()
    }

    func updateTitle() { window?.title = "Dotist · " + groupName }
    func toggleCompact() { motion?.toggleBubble() }
    func showReminderToast(for task: DotistTask) { mainContent?.showReminderToast(for: task) }

    func revealRemindedTask(_ task: DotistTask) {
        model.notifications.acknowledgeReminder(taskID: task.id)
        if compact { toggleCompact() }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        state.scope = "all"
        state.activeTag = nil
        state.customStart = nil
        state.customEnd = nil
        if let mainContent {
            mainContent.reloadListEntries()
            mainContent.selection.setFocusTarget(task.id)
            mainContent.scrollToTaskID(task.id)
        }
    }

    func showBubbleMenu(_ event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        let expand = NSMenuItem(title: groupName, action: #selector(expandPanel), keyEquivalent: "")
        expand.target = self
        menu.addItem(expand)
        let close = NSMenuItem(title: model.text("关闭面板"), action: #selector(closePanel), keyEquivalent: "")
        close.target = self
        menu.addItem(close)
        motion?.showMenu(menu, event: event, in: view)
    }

    @objc private func expandPanel() { if compact { toggleCompact() }; window?.makeKeyAndOrderFront(nil) }
    @objc func closePanel() { close() }

    func windowDidResize(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window === self.window,
              !compact, motion?.animationInProgress != true,
              window.frame.width >= 320, window.frame.height >= 440 else { return }
        motion?.expandedSize = window.frame.size
    }

    func windowWillClose(_ notification: Notification) {
        subscriptions.removeAll()
        motion?.stop()
        window?.contentView = nil
        didClose(self)
    }
}
