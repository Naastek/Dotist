import AppKit
import DotistCore
import QuartzCore

// MARK: - Row Interactions, Keyboard & Context Menus

extension MainPanelView {
    var displayOrder: [String] {
        var seen: Set<String> = []
        return presentedEntries.compactMap { entry in
            guard entry.expanded, let id = entry.row?.task.id, seen.insert(id).inserted else { return nil }
            return id
        }
    }

    func clickRow(_ task: DotistTask, edit: Bool = true, clickWindowPoint: CGPoint? = nil) {
        if hold.dismissedEditingTaskID == task.id {
            hold.dismissedEditingTaskID = nil
            return
        }
        hold.dismissedEditingTaskID = nil
        traceReorder("row.click", taskID: task.id, fields: ["edit": "\(edit)"])
        let flags = NSEvent.modifierFlags
        selection.update { $0.click(task.id, order: displayOrder, shift: flags.contains(.shift), command: flags.contains(.command)) }
        if flags.intersection([.shift, .command]).isEmpty && edit {
            selection.setFocusTarget(task.id)
            beginEditing(task, at: clickWindowPoint)
        } else {
            focusTaskRow(task.id)
        }
    }

    func focusTaskRow(_ id: String) {
        guard let idx = presentedEntries.firstIndex(where: { $0.expanded && $0.row?.task.id == id }) else { return }
        selection.row(id).focusRequest.send()
        taskTableView.scrollRowToVisible(idx)
        taskScrollView.layoutSubtreeIfNeeded()
        taskTableView.layoutSubtreeIfNeeded()
        if let cell = taskTableView.view(atColumn: 0, row: idx, makeIfNecessary: true) {
            window?.makeFirstResponder(cell)
        }
    }

    func indentEditingTask(_ taskID: String, reverse: Bool) {
        guard editingTaskID == taskID, !editSaving else { return }
        guard let task = model.tasks.first(where: { $0.id == taskID }) else { return }
        if reverse && task.parentId == nil {
            showNotice("这已经是一级任务")
            return
        }
        let titleToSave = TaskDraftFlow.titleToSave(editedTitle)
        let shouldUpdateTitle = (titleToSave != nil && titleToSave != task.title)
        editClickWindowPoint = nil
        editSaving = true
        model.change(sealHistory: true, completed: { [weak self] in
            guard let self else { return }
            self.editSaving = false
            self.reloadListEntries()
            self.scrollToTaskID(taskID)
        }, failed: { [weak self] in
            guard let self else { return }
            self.editSaving = false
            self.showNotice(self.model.error ?? self.model.text("无法更改任务层级"))
            self.model.error = nil
        }) { store in
            if shouldUpdateTitle, let title = titleToSave {
                _ = try store.patchTask(id: taskID, title: title)
            }
            if reverse {
                _ = try store.outdent(ids: [taskID])
            } else {
                _ = try store.indent(ids: [taskID])
            }
        }
    }

    func changeIndent(ids: [String], reverse: Bool) {
        if reverse, ids.count == 1,
           let id = ids.first,
           let task = model.tasks.first(where: { $0.id == id }),
           task.parentId == nil {
            showNotice("这已经是一级任务")
            return
        }
        if let primaryID = ids.first {
            selection.keepFocus(on: primaryID, assertKeyboardFocus: true, scroll: true)
        }
        let completed = { [weak self] in
            guard let self, let primaryID = ids.first else { return }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.editingTaskID == nil else { return }
                self.focusTaskRow(primaryID)
            }
        }
        let failed = { [weak self] in
            guard let self else { return }
            self.showNotice(self.model.error ?? self.model.text("无法更改任务层级"))
            self.model.error = nil
        }
        if reverse { model.outdent(ids: ids, completed: completed, failed: failed) }
        else { model.indent(ids: ids, completed: completed, failed: failed) }
    }

    func handleUndoShortcut(redo: Bool) -> Bool {
        guard !isCompactOrAnimating(), !composerFocused, editingTaskID == nil, draftAfterTaskID == nil, addingToGroup == nil else { return false }
        if redo {
            guard model.canRedoAction else { return false }
            model.redoLast()
            showNotice("已重做")
        } else {
            guard model.canUndoAction else { return false }
            model.undoLast()
            showNotice("已撤销")
        }
        return true
    }

    func handleRowKeyDown(_ event: NSEvent, row: TaskListRowFrame) -> Bool {
        let task = row.task
        let order = displayOrder
        let mods = event.modifierFlags

        switch event.keyCode {
        case 53: // Escape
            return handleEscapeKey()
        case 126, 125: // Up / Down
            let direction = event.keyCode == 126 ? -1 : 1
            if mods.contains(.option) {
                let siblings = model.ordered(model.tasks.filter { $0.parentId == task.parentId && $0.category == task.category && $0.completed == task.completed })
                if let i = siblings.firstIndex(where: { $0.id == task.id }), siblings.indices.contains(i + direction) {
                    selection.keepFocus(on: task.id, assertKeyboardFocus: true, scroll: true)
                    model.reorder(task.id, relativeTo: siblings[i + direction].id, after: direction > 0, allTasks: false)
                }
            } else if let i = order.firstIndex(of: task.id), order.indices.contains(i + direction) {
                let id = order[i + direction]
                selection.update {
                    if mods.contains(.shift) {
                        if $0.anchor == nil { $0.anchor = task.id }
                        $0.click(id, order: order, shift: true, command: false)
                    } else { $0.clear() }
                }
                focusTaskRow(id)
                scrollToTaskID(id)
            }
            return true
        case 36, 76: // Return
            if mods.contains(.command) {
                model.complete(task)
            } else {
                let last = selection.value.last(in: order).flatMap { id in model.tasks.first { $0.id == id } } ?? task
                selection.update { $0.clear() }
                startDraft(after: last)
            }
            return true
        case 49: // Space
            model.complete(task)
            return true
        case 48: // Tab
            let ids = selection.value.ids.isEmpty ? [task.id] : order.filter { selection.value.ids.contains($0) }
            clearInputs()
            changeIndent(ids: ids, reverse: mods.contains(.shift))
            return true
        case 51, 117: // Delete / Backspace or Forward Delete
            let cleanDeleteMods = mods.intersection([.command, .option, .control, .shift])
            guard cleanDeleteMods.isEmpty || cleanDeleteMods == .command else { return false }
            let selectedIDs: [String]
            if selection.value.ids.contains(task.id) && !selection.value.ids.isEmpty {
                selectedIDs = order.filter { selection.value.ids.contains($0) }
            } else {
                selectedIDs = [task.id]
            }
            let selectedSet = Set(selectedIDs)
            let targets = selectedIDs.compactMap { id in model.tasks.first { $0.id == id } }
            guard !targets.isEmpty else { return false }
            let nextFocusID: String? = {
                if let lastIdx = selectedIDs.last.flatMap({ order.firstIndex(of: $0) }) {
                    for candidate in order[(lastIdx + 1)...] where !selectedSet.contains(candidate) {
                        return candidate
                    }
                }
                if let firstIdx = selectedIDs.first.flatMap({ order.firstIndex(of: $0) }), firstIdx > 0 {
                    for candidate in order[..<firstIdx].reversed() where !selectedSet.contains(candidate) {
                        return candidate
                    }
                }
                return nil
            }()
            selection.update { $0.clear() }
            if let nextFocusID {
                selection.keepFocus(on: nextFocusID, assertKeyboardFocus: true, scroll: false)
            }
            model.deleteMany(targets)
            return true
        default:
            let cleanMods = mods.intersection([.command, .option, .control, .shift])
            if cleanMods.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "f" {
                let isCurrentlyFocused = model.isFocusedTask(task.id)
                guard isCurrentlyFocused || !task.completed else { return false }
                let nowFocused = model.toggleFocusedTask(task)
                showNotice(nowFocused ? "已设为当前聚焦" : "已取消当前聚焦")
                return true
            }
            return false
        }
    }

    func openDuePopover(for task: DotistTask, anchor: NSView) {
        togglePopover(.taskDue(task.id), anchor: anchor) { [weak self] pop in
            guard let self else { return nil }
            let config = TaskScheduleConfig(
                reminderAt: task.reminderAt,
                repeatRule: task.parsedRepeat,
                allowsRepeat: true,
                onScheduleChange: { [weak self] dueDate, reminderAt, repeatRule in
                    guard let self else { return }
                    let latest = self.model.tasks.first(where: { $0.id == task.id }) ?? task
                    self.model.setSchedule(latest, dueDate: dueDate, reminderAt: reminderAt, repeatRule: repeatRule)
                }
            )
            return RangeCalendarViewController(
                model: self.model,
                start: task.dueDate ?? "",
                end: task.dueDate ?? "",
                single: true,
                choose: { _, _ in },
                close: { [weak pop] in pop?.close() },
                clear: { [weak self] in
                    guard let self else { return }
                    let latest = self.model.tasks.first(where: { $0.id == task.id }) ?? task
                    self.model.setSchedule(latest, dueDate: nil, reminderAt: latest.reminderAt, repeatRule: latest.parsedRepeat)
                },
                scheduleConfig: config
            )
        }
    }

    func showGroupHeaderContextMenu(group: DotistGroup, after task: DotistTask?, event: NSEvent, in view: NSView) {
        let menu = NSMenu()
        let addItem = ContextMenuActionItem(title: model.text("添加任务"), symbol: "plus") { [weak self] in
            self?.beginGroupDraft(group, after: task)
        }
        menu.addItem(addItem)
        let openPanel = ContextMenuActionItem(title: model.text("在独立面板中打开"), symbol: "macwindow.badge.plus") { [weak self] in
            self?.showGroupPanel(group.id)
        }
        menu.addItem(openPanel)
        menu.addItem(.separator())
        let colorItem = NSMenuItem(title: model.text("颜色"), action: nil, keyEquivalent: "")
        colorItem.image = ContextMenuActionItem.menuSymbol("paintpalette")
        colorItem.submenu = buildGroupColorSubmenu(groupID: group.id)
        menu.addItem(colorItem)
        isContextMenuOpen = true
        defer { isContextMenuOpen = false }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }

    func showTaskContextMenu(rowInfo: TaskListRowFrame, event: NSEvent, in view: NSView) {
        let task = rowInfo.task
        let menu = NSMenu()

        // Section 1: Edit & hierarchy
        menu.addItem(ContextMenuActionItem(
            title: model.text("编辑 {title}").replacingOccurrences(of: "{title}", with: task.title),
            symbol: "pencil"
        ) { [weak self] in
            self?.beginEditing(task)
        })

        let isFocused = model.isFocusedTask(task.id)
        if isFocused || !task.completed {
            menu.addItem(ContextMenuActionItem(
                title: model.text(isFocused ? "取消当前聚焦" : "设为当前聚焦"),
                symbol: isFocused ? "xmark.circle" : "scope"
            ) { [weak self] in
                guard let self else { return }
                let nowFocused = self.model.toggleFocusedTask(task)
                self.showNotice(nowFocused ? "已设为当前聚焦" : "已取消当前聚焦")
            })
        }

        let isTodayFocus = model.isTodayFocusTask(task.id)
        if isTodayFocus || !task.completed {
            menu.addItem(ContextMenuActionItem(
                title: model.text(isTodayFocus ? "移出今日重点" : "加入今日重点"),
                symbol: isTodayFocus ? "star.slash" : "star"
            ) { [weak self] in
                guard let self else { return }
                switch self.model.toggleTodayFocus(task) {
                case .added:
                    self.showNotice("已加入今日重点")
                case .removed:
                    self.showNotice("已移出今日重点")
                case .full:
                    self.showNotice("今日重点最多 3 条，请先移出一条")
                case .ineligible:
                    break
                }
            })
        }

        if model.depth(of: task) < 4 {
            menu.addItem(ContextMenuActionItem(title: model.text("添加子任务"), symbol: "plus.circle") { [weak self] in
                self?.startDraft(after: task, asChild: true)
            })
        }
        if task.parentId != nil {
            menu.addItem(ContextMenuActionItem(title: model.text("取消缩进"), symbol: "arrow.left.to.line") { [weak self] in
                self?.changeIndent(ids: [task.id], reverse: true)
            })
        }
        if rowInfo.previous != nil {
            menu.addItem(ContextMenuActionItem(title: model.text("缩进为上一条的子任务"), symbol: "arrow.right.to.line") { [weak self] in
                self?.changeIndent(ids: [task.id], reverse: false)
            })
        }
        if let prev = rowInfo.previous {
            menu.addItem(ContextMenuActionItem(title: model.text("上移"), symbol: "arrow.up") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.reorder(task.id, relativeTo: prev, after: false, allTasks: rowInfo.allTasks)
            })
        }
        if let next = rowInfo.next {
            menu.addItem(ContextMenuActionItem(title: model.text("下移"), symbol: "arrow.down") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.reorder(task.id, relativeTo: next, after: true, allTasks: rowInfo.allTasks)
            })
        }

        // Section 2: Due Date & Group
        menu.addItem(.separator())

        if !task.completed, let due = task.dueDate, due < Date().dotistDay {
            menu.addItem(ContextMenuActionItem(title: model.text("顺延到今天"), symbol: "sun.max") { [weak self] in
                self?.model.deferTaskToToday(task)
                self?.showNotice("已顺延到今天")
            })
        }

        let dueItem = NSMenuItem(title: model.text("到期日"), action: nil, keyEquivalent: "")
        dueItem.image = ContextMenuActionItem.menuSymbol("calendar")
        let dueMenu = NSMenu()
        dueMenu.addItem(ContextMenuActionItem(title: model.text("今天"), symbol: "sun.max") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let day = Date().dotistDay
            self?.model.change { _ = try $0.setDueDate(task.id, date: day) }
        })
        dueMenu.addItem(ContextMenuActionItem(title: model.text("明天"), symbol: "sunrise") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let day = Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay
            self?.model.change { _ = try $0.setDueDate(task.id, date: day) }
        })
        dueMenu.addItem(ContextMenuActionItem(
            title: model.text(task.dueDate == nil ? "设置到期日…" : "修改到期日…"),
            symbol: "calendar.badge.plus"
        ) { [weak self, weak view] in
            guard let self, let view else { return }
            self.openDuePopover(for: task, anchor: view)
        })
        if task.dueDate != nil {
            dueMenu.addItem(.separator())
            dueMenu.addItem(ContextMenuActionItem(title: model.text("清除到期日"), symbol: "xmark.circle") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.change { _ = try $0.setDueDate(task.id, date: nil) }
            })
        }
        dueItem.submenu = dueMenu
        menu.addItem(dueItem)

        let reminderItem = NSMenuItem(title: model.text("提醒"), action: nil, keyEquivalent: "")
        reminderItem.image = ContextMenuActionItem.menuSymbol("bell")
        let reminderMenu = NSMenu()
        reminderMenu.addItem(ContextMenuActionItem(title: model.text("15 分钟后"), symbol: "clock") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let reminder = TaskReminder.snoozed(minutes: 15)
            self?.model.setReminder(task, at: reminder.rawValue)
        })
        reminderMenu.addItem(ContextMenuActionItem(title: model.text("1 小时后"), symbol: "clock.badge.checkmark") { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let reminder = TaskReminder.snoozed(minutes: 60)
            self?.model.setReminder(task, at: reminder.rawValue)
        })
        reminderMenu.addItem(ContextMenuActionItem(
            title: model.text("明天 {time}").replacingOccurrences(of: "{time}", with: "09:00"),
            symbol: "sunrise"
        ) { [weak self] in
            self?.selection.keepFocus(on: task.id, scroll: true)
            let tomorrow = Calendar.current.date(byAdding: .day, value: 1, to: Date())!.dotistDay
            self?.model.setReminder(task, at: "\(tomorrow)T09:00")
        })
        reminderMenu.addItem(ContextMenuActionItem(title: model.text("设置提醒…"), symbol: "bell.badge") { [weak self, weak view] in
            guard let self, let view else { return }
            self.openDuePopover(for: task, anchor: view)
        })
        if task.reminderAt != nil {
            reminderMenu.addItem(.separator())
            reminderMenu.addItem(ContextMenuActionItem(title: model.text("清除提醒"), symbol: "bell.slash") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.setReminder(task, at: nil)
            })
        }
        reminderItem.submenu = reminderMenu
        menu.addItem(reminderItem)

        let repeatItem = NSMenuItem(title: model.text("重复"), action: nil, keyEquivalent: "")
        repeatItem.image = ContextMenuActionItem.menuSymbol("repeat")
        let repeatMenu = NSMenu()
        let currentRule = task.parsedRepeat
        for freq in TaskRecurrence.Frequency.allCases {
            let candidate = TaskRecurrence(frequency: freq)
            let item = ContextMenuActionItem(title: model.text(freq.presetLabelKey)) { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.setRepeat(task, rule: candidate)
            }
            item.state = currentRule == candidate ? .on : .off
            repeatMenu.addItem(item)
        }
        repeatMenu.addItem(ContextMenuActionItem(title: model.text("自定义…"), symbol: "slider.horizontal.3") { [weak self, weak view] in
            guard let self, let view else { return }
            self.openDuePopover(for: task, anchor: view)
        })
        if task.repeatRule != nil {
            repeatMenu.addItem(.separator())
            repeatMenu.addItem(ContextMenuActionItem(title: model.text("停止重复"), symbol: "xmark.circle") { [weak self] in
                self?.selection.keepFocus(on: task.id, scroll: true)
                self?.model.setRepeat(task, rule: nil)
            })
        }
        repeatItem.submenu = repeatMenu
        menu.addItem(repeatItem)

        if !rowInfo.sub {
            let groupItem = NSMenuItem(title: model.text("分组"), action: nil, keyEquivalent: "")
            groupItem.image = ContextMenuActionItem.menuSymbol("folder")
            let groupMenu = NSMenu()
            for id in dropGroupIDs {
                let item = ContextMenuActionItem(title: model.groupDisplayName(id)) { [weak self] in
                    self?.selection.keepFocus(on: task.id, scroll: true)
                    self?.model.change { _ = try $0.patchTask(id: task.id, category: id) }
                }
                item.state = (task.category == id) ? .on : .off
                groupMenu.addItem(item)
            }
            groupItem.submenu = groupMenu
            menu.addItem(groupItem)
        }

        // Section 3: Completion & Destructive
        menu.addItem(.separator())

        menu.addItem(ContextMenuActionItem(
            title: model.text(task.completed ? "恢复" : "完成"),
            symbol: task.completed ? "arrow.uturn.backward.circle" : "checkmark.circle"
        ) { [weak self] in
            guard let self else { return }
            if self.editingTaskID == task.id || self.draftAfterTaskID == task.id { self.flushInputsOptimistically() }
            self.model.complete(task)
        })
        menu.addItem(ContextMenuActionItem(title: model.text("删除"), symbol: "trash") { [weak self] in
            guard let self else { return }
            if self.editingTaskID == task.id { self.clearEditing() }
            if self.draftAfterTaskID == task.id { self.clearInputs() }
            self.model.delete(task)
        })

        isContextMenuOpen = true
        defer { isContextMenuOpen = false }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
    }
}
