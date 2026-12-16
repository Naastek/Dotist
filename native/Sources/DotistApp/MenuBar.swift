import AppKit
import Combine
import DotistCore
import Foundation

@MainActor
final class MenuBarController: NSObject {
    private let model: AppModel
    private let updater: NativeUpdater?
    private let perform: (String) -> Void
    private let now: () -> Date
    private(set) var item: NSStatusItem?
    private var subscriptions = Set<AnyCancellable>()
    private var rotateTimer: Timer?
    private var rotateInterval: UInt16?
    private var rotation = 0
    #if DEBUG
    var rotateIntervalOverride: TimeInterval?
    #endif

    init(model: AppModel, updater: NativeUpdater? = nil, now: @escaping () -> Date = Date.init, perform: @escaping (String) -> Void) {
        self.model = model
        self.updater = updater
        self.perform = perform
        self.now = now
        super.init()
        // Published properties emit in willSet; defer until the whole snapshot is applied.
        model.$tasks.combineLatest(model.$groups, model.$settings)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _, _, _ in self?.refresh() }
            .store(in: &subscriptions)
        AppModel.civilDateChanges().receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }.store(in: &subscriptions)
    }
    deinit { rotateTimer?.invalidate() }

    private func refresh() {
        guard model.settings.showMenubar else {
            if let item { NSStatusBar.system.removeStatusItem(item); self.item = nil }
            rotateTimer?.invalidate(); rotateTimer = nil
            return
        }
        if item == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.button?.target = self
            item.button?.action = #selector(clicked(_:))
            item.button?.sendAction(on: [.leftMouseUp, .rightMouseUp])
            self.item = item
        }
        let countMode = model.settings.trayMode == "count"
        let group = selectedGroup()
        let groupID = group == "all" ? nil : group
        let filter = model.settings.trayFilter
        let count = countMode ? MenuBarImage.count(tasks: model.tasks, filter: filter, groupID: groupID, now: now()) : nil
        let description = count.map { countDescription($0, filter: filter) } ?? "Dotist"
        item?.button?.image = MenuBarImage.make(count: count, accessibilityDescription: description)
        item?.button?.imagePosition = .imageLeading
        item?.button?.toolTip = description
        item?.button?.setAccessibilityLabel(description)
        let titles = statusTitles()
        item?.button?.title = titles.isEmpty ? "" : " " + titles[rotation % titles.count]
        if model.settings.trayMode == "rotate" && (rotateTimer == nil || rotateInterval != model.settings.trayRotateSecs) {
            rotateTimer?.invalidate()
            rotateInterval = model.settings.trayRotateSecs
            let interval: TimeInterval
            #if DEBUG
            interval = rotateIntervalOverride ?? Double(model.settings.trayRotateSecs)
            #else
            interval = Double(model.settings.trayRotateSecs)
            #endif
            rotateTimer = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.rotate() }
            }
        } else if model.settings.trayMode != "rotate" {
            rotateTimer?.invalidate(); rotateTimer = nil; rotateInterval = nil
        }
    }

    private func rotate() { rotation += 1; refresh() }

    @objc private func clicked(_ sender: NSStatusBarButton) {
        let action = NSApp.currentEvent?.type == .rightMouseUp ? model.settings.trayRightClick : model.settings.trayLeftClick
        if action != "menu" { perform(action); return }
        guard let item else { return }
        item.menu = buildMenu()
        sender.performClick(nil)
        item.menu = nil
    }

    private func buildMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: String, translate: Bool = true, key: String = "", modifiers: NSEvent.ModifierFlags = .command, indented: Bool = false) {
            let entry = NSMenuItem(title: translate ? model.text(title) : title, action: #selector(menuAction(_:)), keyEquivalent: key)
            entry.target = self; entry.representedObject = action
            entry.keyEquivalentModifierMask = modifiers
            if indented { entry.indentationLevel = 2 }
            menu.addItem(entry)
        }
        if let updater, updater.state == .available || updater.state == .downloaded {
            let title = updater.version.isEmpty
                ? model.text("立即更新")
                : model.text("更新到 {version}").replacingOccurrences(of: "{version}", with: updater.version)
            add(title, "update", translate: false)
            menu.addItem(.separator())
        }
        add("显示窗口", "show")
        add("收起为悬浮球", "collapse")
        add("任务视图", "views")
        add("快速添加", "quick")
        menu.addItem(.separator())
        let groupHeader = NSMenuItem(title: model.text("分组"), action: nil, keyEquivalent: ""); groupHeader.isEnabled = false; menu.addItem(groupHeader)
        add("全部分组", "group:all", key: "0", indented: true)
        for (index, group) in model.visibleGroups.enumerated() {
            add(group.name, "group:" + group.id, translate: false, key: index < 9 ? "\(index + 1)" : "", indented: true)
        }
        menu.addItem(.separator())
        let filterHeader = NSMenuItem(title: model.text("日期透视"), action: nil, keyEquivalent: ""); filterHeader.isEnabled = false; menu.addItem(filterHeader)
        for (index, filter) in model.settings.filters.enumerated() {
            add(filterLabel(filter), "filter:" + filter, key: index < 9 ? "\(index + 1)" : "", modifiers: [.command, .option], indented: true)
        }
        menu.addItem(.separator())
        add("设置…", "settings")
        add("退出 Dotist", "quit")
        return menu
    }
    @objc private func menuAction(_ sender: NSMenuItem) { if let action = sender.representedObject as? String { perform(action) } }

    private func filterLabel(_ id: String) -> String {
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
    private func selectedGroup() -> String {
        let group = model.settings.trayGroup
        return group == "all" || model.visibleGroups.contains(where: { $0.id == group }) ? group : "all"
    }

    private func countDescription(_ count: Int, filter: String) -> String {
        switch filter {
        case "today":
            return model.todayCountLabel(count)
        case "all":
            return model.text("共有 {n} 件未完成任务").replacingOccurrences(of: "{n}", with: "\(count)")
        case "tomorrow":
            return model.text("明天有 {n} 件未完成任务").replacingOccurrences(of: "{n}", with: "\(count)")
        case "week":
            return model.text("本周有 {n} 件未完成任务").replacingOccurrences(of: "{n}", with: "\(count)")
        case "nextweek":
            return model.text("下周有 {n} 件未完成任务").replacingOccurrences(of: "{n}", with: "\(count)")
        case "next7":
            return model.text("未来 7 天有 {n} 件未完成任务").replacingOccurrences(of: "{n}", with: "\(count)")
        case "overdue":
            return model.text("有 {n} 件已逾期任务").replacingOccurrences(of: "{n}", with: "\(count)")
        case "undated":
            return model.text("有 {n} 件无日期任务").replacingOccurrences(of: "{n}", with: "\(count)")
        case "done":
            return model.text("有 {n} 件已完成任务").replacingOccurrences(of: "{n}", with: "\(count)")
        default:
            return model.todayCountLabel(count)
        }
    }

    private func statusTitles() -> [String] {
        let prefs = model.settings
        guard ["next", "next_date", "rotate"].contains(prefs.trayMode) else { return [] }
        let selectedGroup = selectedGroup()
        let date = now()
        let values = MenuBarImage.matchingTasks(
            tasks: model.tasks,
            filter: prefs.trayFilter,
            groupID: selectedGroup == "all" ? nil : selectedGroup,
            now: date
        )
        let list = values.sorted { a, b in
            if prefs.trayFilter == "done" { return a.updatedAt > b.updatedAt }
            if a.dueDate != b.dueDate { return (a.dueDate ?? "9999-99-99") < (b.dueDate ?? "9999-99-99") }
            let ai = model.groups.firstIndex { $0.id == a.category } ?? 0
            let bi = model.groups.firstIndex { $0.id == b.category } ?? 0
            return ai == bi ? a.position < b.position : ai < bi
        }
        let focused = model.focusedTask
        let prioritizedList: [DotistTask]
        if let focused {
            prioritizedList = [focused] + list.filter { $0.id != focused.id }
        } else {
            prioritizedList = list
        }
        func title(_ task: DotistTask, includeDate: Bool) -> String {
            let value = includeDate && task.dueDate != nil ? "\(model.dueLabel(task.dueDate!)) \(task.title)" : task.title
            return value.count > 24 ? String(value.prefix(23)) + "…" : value
        }
        switch prefs.trayMode {
        case "next": return [prioritizedList.first.map { title($0, includeDate: false) } ?? model.text("没有待办")]
        case "next_date": return [prioritizedList.first.map { title($0, includeDate: true) } ?? model.text("没有待办")]
        case "rotate": return [model.text("还有 {n} 件").replacingOccurrences(of: "{n}", with: "\(values.count)")] + prioritizedList.prefix(4).map { title($0, includeDate: true) }
        default: return []
        }
    }
}

/// A single template image lets the system supply the correct menu-bar tint.
enum MenuBarImage {
    static let iconSize = NSSize(width: 16, height: 18)
    private static let countFont = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .medium)

    static func countLabel(_ count: Int) -> String { count > 99 ? "99+" : "\(count)" }

    static func size(count: Int?) -> NSSize {
        guard let count, count > 0 else { return iconSize }
        let width = (countLabel(count) as NSString).size(withAttributes: [.font: countFont]).width
        return NSSize(width: 19 + ceil(width) + 1, height: iconSize.height)
    }

    static func matchingTasks(
        tasks: [DotistTask],
        filter: String,
        groupID: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> [DotistTask] {
        let filtering = TaskFiltering(tasks, now: now, calendar: calendar)
        switch filter {
        case "today":
            return filtering.todaySections(groupID: groupID).openMatches
        case "all":
            return filtering.filter(scope: "all", groupID: groupID).matches.filter { $0.parentId == nil }
        case "tomorrow", "week", "nextweek", "next7", "overdue", "undated", "done":
            return filtering.filter(scope: filter, groupID: groupID).matches
        default:
            return filtering.todaySections(groupID: groupID).openMatches
        }
    }

    static func count(
        tasks: [DotistTask],
        filter: String,
        groupID: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Int {
        matchingTasks(tasks: tasks, filter: filter, groupID: groupID, now: now, calendar: calendar).count
    }

    static func todayCount(tasks: [DotistTask], groupID: String?, now: Date = Date(), calendar: Calendar = .current) -> Int {
        count(tasks: tasks, filter: "today", groupID: groupID, now: now, calendar: calendar)
    }

    static func make(count: Int?, accessibilityDescription: String) -> NSImage {
        let image = NSImage(size: size(count: count), flipped: false) { _ in
            NSColor.black.set()
            // Approved 16 pt SVG, vertically centered in 18 pt. AppKit is nonflipped:
            // SVG hole (9.25, 10.25) becomes (9.25, 6.75), visually lower right.
            let mark = NSBezierPath(ovalIn: NSRect(x: 1.5, y: 2.5, width: 13, height: 13))
            mark.appendOval(in: NSRect(x: 6.75, y: 4.25, width: 5, height: 5))
            mark.windingRule = .evenOdd
            mark.fill()
            if let count, count > 0 {
                let text = NSAttributedString(string: countLabel(count), attributes: [.font: countFont, .foregroundColor: NSColor.black])
                text.draw(at: NSPoint(x: 19, y: (iconSize.height - text.size().height) / 2))
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = accessibilityDescription
        return image
    }
}
