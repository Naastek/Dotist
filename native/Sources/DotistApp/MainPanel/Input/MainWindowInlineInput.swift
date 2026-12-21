import AppKit
import DotistCore
import QuartzCore

extension MainPanelView {
// MARK: - Composer Submission & Drafts

    var resolvedComposer: TaskEntryDate.Submission {
        let fallback = ["today", "tomorrow", "week", "nextweek", "next7"].contains(state.scope) ? rangeBounds.0 : nil
        return composerDate.resolve(composerText, fallback: fallback, composing: composerComposing)
    }

    func setComposerDate(_ selection: TaskEntryDate.Selection) {
        composerDate.selection = selection
        composerFocused = true
        window?.makeFirstResponder(composerField)
        updateComposerBar()
    }

    func addTaskFromComposer() {
        guard !composerComposing, !composerSubmitting else { return }
        let entry = resolvedComposer
        guard !entry.title.isEmpty else { return }
        let submittedText = composerText
        let submittedDate = composerDate
        let submittedReminderAt = composerReminderAt
        let submittedRepeatRule = composerRepeatRule
        let submittedFocus = composerWillFocus
        let shouldAutoEnableNotifications = submittedReminderAt != nil && !model.settings.notificationsEnabled
        let selectedCategory = dropGroupIDs.contains(category) ? category : DotistGroup.inboxID
        composerSubmitting = true
        var created: DotistTask?
        model.change(completed: { [weak self] in
            guard let self else { return }
            self.composerSubmitting = false
            if self.composerText == submittedText {
                self.composerText = ""
                self.composerField.stringValue = ""
            }
            if self.composerDate == submittedDate {
                self.composerDate = TaskEntryDate()
            }
            if self.composerReminderAt == submittedReminderAt {
                self.composerReminderAt = nil
            }
            if self.composerRepeatRule == submittedRepeatRule {
                self.composerRepeatRule = nil
            }
            if self.composerWillFocus == submittedFocus {
                self.composerWillFocus = false
            }
            if submittedFocus, let created {
                self.model.setFocusedTask(created.id)
            }
            if shouldAutoEnableNotifications {
                self.model.enableNotificationsForReminderIfNeeded()
            }
            self.updateComposerBar()
        }, failed: { [weak self] in self?.composerSubmitting = false }) {
            created = try $0.addTask(
                title: entry.title,
                category: selectedCategory,
                dueDate: entry.day,
                reminderAt: submittedReminderAt,
                repeatRule: submittedRepeatRule
            )
        }
    }

    func beginGroupDraft(_ group: DotistGroup, after task: DotistTask?) {
        state.setGroupCollapsed(false, id: group.id)
        if let task {
            startDraft(after: task)
        } else {
            clearInputs()
            draftSessionToken &+= 1
            addingToGroup = group.id
            groupTitles[group.id] = ""
            reloadListEntries()
        }
    }

    func saveGroupDraft(_ group: DotistGroup, continuing: Bool, asChildAfterSave: Bool = false) {
        guard addingToGroup == group.id, !groupSubmitting else { return }
        let rawTitle = groupTitles[group.id] ?? ""
        guard let title = TaskDraftFlow.newTaskTitleToSave(rawTitle) else { clearInputs(); reloadListEntries(); return }
        let sessionToken = draftSessionToken
        savingGroupDraftSessionToken = sessionToken
        let submittedDueDate = draftDueDate
        let submittedReminderAt = draftReminderAt
        let submittedRepeatRule = draftRepeatRule
        let submittedFocused = draftFocused
        let shouldAutoEnableNotifications = submittedReminderAt != nil && !model.settings.notificationsEnabled
        let snapshot = FailedDraftSnapshot(
            sessionToken: sessionToken,
            anchorID: nil,
            groupID: group.id,
            title: rawTitle,
            parentID: nil,
            height: 32,
            dueDate: submittedDueDate,
            reminderAt: submittedReminderAt,
            repeatRule: submittedRepeatRule,
            focused: submittedFocused
        )
        var created: DotistTask?
        model.change(completed: { [weak self] in
            guard let self else { return }
            if self.savingGroupDraftSessionToken == sessionToken {
                self.savingGroupDraftSessionToken = nil
            }
            self.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
            if submittedFocused, let created {
                self.model.setFocusedTask(created.id)
            }
            if shouldAutoEnableNotifications {
                self.model.enableNotificationsForReminderIfNeeded()
            }
            guard self.addingToGroup == group.id,
                  self.editingTaskID == nil,
                  self.draftAfterTaskID == nil,
                  self.draftSessionToken == sessionToken else { return }
            self.clearInputs()
            if continuing, let created { self.startDraft(after: created, asChild: asChildAfterSave) }
            else { self.reloadListEntries() }
        }, failed: { [weak self] in
            guard let self else { return }
            if self.savingGroupDraftSessionToken == sessionToken {
                self.savingGroupDraftSessionToken = nil
            }
            self.preserveFailedDraft(snapshot)
            self.showNotice(self.model.error ?? self.model.text("无法保存任务"))
            self.model.error = nil
        }) {
            created = try $0.addTask(
                title: title,
                category: group.id,
                dueDate: submittedDueDate,
                reminderAt: submittedReminderAt,
                repeatRule: submittedRepeatRule
            )
        }
    }

    func leaveInputs() {
        settleDraft(sealHistory: true)
    }

    func checkpointEditingForCaretMove(for taskID: String) {
        guard editingTaskID == taskID, !editSaving else { return }
        if let task = model.tasks.first(where: { $0.id == taskID }),
           let titleToSave = TaskDraftFlow.titleToSave(editedTitle),
           titleToSave != task.title {
            model.patchTaskTitleOptimistically(id: task.id, title: titleToSave, sealHistory: true)
        } else {
            model.sealUndoHistory()
        }
    }

    @discardableResult
    func settleEditing(for taskID: String, sealHistory: Bool = true, restorePendingDraft: Bool = true) -> Bool {
        guard editingTaskID == taskID else { return false }
        let alreadySaving = editSaving
        let titleToSave = TaskDraftFlow.titleToSave(editedTitle)
        let task = model.tasks.first(where: { $0.id == taskID })
        clearEditing()
        reloadListEntries()
        let dispatched: Bool
        if !alreadySaving, let task, let titleToSave, titleToSave != task.title {
            model.patchTaskTitleOptimistically(id: task.id, title: titleToSave, sealHistory: sealHistory)
            dispatched = true
        } else {
            if sealHistory { model.sealUndoHistory() }
            dispatched = false
        }
        if restorePendingDraft {
            restorePendingFailedDraftIfIdle()
        }
        return dispatched
    }

    func cancelEditing() {
        clearEditing()
        reloadListEntries()
        restorePendingFailedDraftIfIdle()
    }

    private func preserveFailedDraft(_ snapshot: FailedDraftSnapshot) {
        // If this exact draft session is still open on screen, the user's text is already live in place;
        // do not enqueue a duplicate recovery copy that could resurrect after the user fixes & saves it.
        if snapshot.sessionToken == draftSessionToken {
            if let anchorID = snapshot.anchorID, draftAfterTaskID == anchorID { return }
            if let groupID = snapshot.groupID, addingToGroup == groupID { return }
        }
        if draftAfterTaskID == nil && editingTaskID == nil && addingToGroup == nil {
            restoreDraftSnapshot(snapshot)
            return
        }
        failedDraftRecoveryQueue.removeAll { $0.sessionToken == snapshot.sessionToken }
        failedDraftRecoveryQueue.append(snapshot)
    }

    func restorePendingFailedDraftIfIdle() {
        guard draftAfterTaskID == nil && editingTaskID == nil && addingToGroup == nil,
              !failedDraftRecoveryQueue.isEmpty else { return }
        let snapshot = failedDraftRecoveryQueue.removeFirst()
        restoreDraftSnapshot(snapshot)
    }

    private func restoreDraftSnapshot(_ snapshot: FailedDraftSnapshot) {
        draftSessionToken &+= 1
        draftDueDate = snapshot.dueDate
        draftReminderAt = snapshot.reminderAt
        draftRepeatRule = snapshot.repeatRule
        draftFocused = snapshot.focused
        if let anchorID = snapshot.anchorID, model.tasks.contains(where: { $0.id == anchorID }) {
            draftAfterTaskID = anchorID
            draftTitle = snapshot.title
            draftParentID = snapshot.parentID
            draftHeight = snapshot.height
            reloadListEntries()
        } else if let groupID = snapshot.groupID, model.groups.contains(where: { $0.id == groupID }) {
            state.setGroupCollapsed(false, id: groupID)
            addingToGroup = groupID
            groupTitles[groupID] = snapshot.title
            reloadListEntries()
        } else {
            addingToGroup = DotistGroup.inboxID
            groupTitles[DotistGroup.inboxID] = snapshot.title
            reloadListEntries()
        }
    }

    @discardableResult
    func settleDraftRow(after anchorID: String, sealHistory: Bool = true) -> Bool {
        guard draftAfterTaskID == anchorID else { return false }
        if draftSaving {
            // Keep draft recovery path alive while in-flight Return save finishes; do not discard input.
            return false
        }
        let rawDraft = draftTitle
        let titleToSave = TaskDraftFlow.newTaskTitleToSave(rawDraft)
        let parent = draftParentID
        let savedHeight = draftHeight
        let submittedDueDate = draftDueDate
        let submittedReminderAt = draftReminderAt
        let submittedRepeatRule = draftRepeatRule
        let submittedFocused = draftFocused
        let shouldAutoEnableNotifications = submittedReminderAt != nil && !model.settings.notificationsEnabled
        let task = model.tasks.first(where: { $0.id == anchorID })
        let sessionToken = draftSessionToken
        let snapshot = FailedDraftSnapshot(
            sessionToken: sessionToken,
            anchorID: anchorID,
            groupID: nil,
            title: rawDraft,
            parentID: parent,
            height: savedHeight,
            dueDate: submittedDueDate,
            reminderAt: submittedReminderAt,
            repeatRule: submittedRepeatRule,
            focused: submittedFocused
        )
        clearDraft()
        reloadListEntries()
        if let task, let titleToSave {
            var created: DotistTask?
            model.change(sealHistory: sealHistory, completed: { [weak self] in
                guard let self else { return }
                self.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
                if submittedFocused, let created {
                    self.model.setFocusedTask(created.id)
                }
                if shouldAutoEnableNotifications {
                    self.model.enableNotificationsForReminderIfNeeded()
                }
            }, failed: { [weak self] in
                self?.preserveFailedDraft(snapshot)
            }) { store in
                let newTask = try store.addTask(
                    title: titleToSave,
                    category: task.category,
                    parentId: parent,
                    dueDate: submittedDueDate,
                    reminderAt: submittedReminderAt,
                    repeatRule: submittedRepeatRule
                )
                let hierarchy = TaskHierarchy(try store.listTasks())
                let anchor = ([task] + hierarchy.ancestors(of: task.id)).first { $0.parentId == parent }
                if let anchor { try store.reorder(newTask.id, relativeTo: anchor.id, after: true, allTasks: false) }
                created = newTask
            }
            return true
        }
        if sealHistory { model.sealUndoHistory() }
        return false
    }

    @discardableResult
    func settleGroupDraft(for groupID: String, sealHistory: Bool = true) -> Bool {
        guard addingToGroup == groupID else { return false }
        if groupSubmitting {
            // Keep group draft intact while in-flight Return save completes.
            return false
        }
        let rawTitle = groupTitles[groupID] ?? ""
        let titleToSave = TaskDraftFlow.newTaskTitleToSave(rawTitle)
        let submittedDueDate = draftDueDate
        let submittedReminderAt = draftReminderAt
        let submittedRepeatRule = draftRepeatRule
        let submittedFocused = draftFocused
        let shouldAutoEnableNotifications = submittedReminderAt != nil && !model.settings.notificationsEnabled
        let sessionToken = draftSessionToken
        let snapshot = FailedDraftSnapshot(
            sessionToken: sessionToken,
            anchorID: nil,
            groupID: groupID,
            title: rawTitle,
            parentID: nil,
            height: 32,
            dueDate: submittedDueDate,
            reminderAt: submittedReminderAt,
            repeatRule: submittedRepeatRule,
            focused: submittedFocused
        )
        addingToGroup = nil
        groupTitles.removeValue(forKey: groupID)
        clearDraft()
        reloadListEntries()
        if let titleToSave, model.groups.contains(where: { $0.id == groupID }) {
            var created: DotistTask?
            model.change(sealHistory: sealHistory, completed: { [weak self] in
                guard let self else { return }
                self.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
                if submittedFocused, let created {
                    self.model.setFocusedTask(created.id)
                }
                if shouldAutoEnableNotifications {
                    self.model.enableNotificationsForReminderIfNeeded()
                }
            }, failed: { [weak self] in
                self?.preserveFailedDraft(snapshot)
            }) {
                created = try $0.addTask(
                    title: titleToSave,
                    category: groupID,
                    dueDate: submittedDueDate,
                    reminderAt: submittedReminderAt,
                    repeatRule: submittedRepeatRule
                )
            }
            return true
        }
        if sealHistory { model.sealUndoHistory() }
        return false
    }

    func settleDraft(sealHistory: Bool = true, restorePendingDraft: Bool = true) {
        var dispatchedPersistence = false
        if let id = editingTaskID {
            dispatchedPersistence = settleEditing(for: id, sealHistory: sealHistory, restorePendingDraft: restorePendingDraft) || dispatchedPersistence
        }
        if let id = draftAfterTaskID {
            dispatchedPersistence = settleDraftRow(after: id, sealHistory: sealHistory) || dispatchedPersistence
        }
        if let id = addingToGroup {
            dispatchedPersistence = settleGroupDraft(for: id, sealHistory: sealHistory) || dispatchedPersistence
        }
        if sealHistory && !dispatchedPersistence {
            model.sealUndoHistory()
        }
    }

    func flushInputsOptimistically() {
        settleDraft(sealHistory: true)
    }

    func dismissEditorFromOutsideClick() {
        guard editingTaskID != nil || draftAfterTaskID != nil || addingToGroup != nil else { return }
        if let id = editingTaskID {
            hold.dismissedEditingTaskID = id
            if state.activeTag != nil { pinnedFilteredTaskID = id }
        }
        flushInputsOptimistically()
    }

    func dismissEditorAfterControlClick() {
        let initialEditing = editingTaskID
        let initialDraft = draftAfterTaskID
        let initialGroup = addingToGroup
        guard initialEditing != nil || initialDraft != nil || initialGroup != nil else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            guard self.editingTaskID == initialEditing,
                  self.draftAfterTaskID == initialDraft,
                  self.addingToGroup == initialGroup else { return }
            self.dismissEditorFromOutsideClick()
            if self.window?.firstResponder is TaskTextView {
                self.window?.makeFirstResponder(nil)
            }
        }
    }

    func dismissActiveFocus() {
        flushInputsOptimistically()
        NSApp.keyWindow?.makeFirstResponder(nil)
    }

    func pruneStaleInputState() {
        let entries = buildListEntries()
        let editableIDs = Set(entries.compactMap { $0.expanded ? $0.row?.task.id : nil })
        if let id = editingTaskID, !editableIDs.contains(id) {
            if model.tasks.contains(where: { $0.id == id }) {
                _ = settleEditing(for: id, sealHistory: true, restorePendingDraft: false)
            } else {
                clearEditing()
            }
        }
        if let id = draftAfterTaskID, !editableIDs.contains(id) {
            if model.tasks.contains(where: { $0.id == id }) {
                _ = settleDraftRow(after: id, sealHistory: true)
            } else {
                clearDraft()
            }
        }
        if let id = addingToGroup {
            let visible = id != DotistGroup.inboxID
            if !model.groups.contains(where: { $0.id == id }) {
                addingToGroup = nil
                groupTitles.removeValue(forKey: id)
            } else if !state.showsGroupContents(id, hasHeader: visible) {
                _ = settleGroupDraft(for: id, sealHistory: true)
            }
        }
    }

    func clearEditing() { editingTaskID = nil; editedTitle = ""; editHeight = 32; editClickWindowPoint = nil; pendingEdit = nil }
    func clearDraft() {
        draftAfterTaskID = nil
        draftTitle = ""
        draftParentID = nil
        draftHeight = 32
        draftDueDate = nil
        draftReminderAt = nil
        draftRepeatRule = nil
        draftFocused = false
        if activePopoverKind == .draftDue {
            activePopover?.close()
            clearPopoverState(closedKind: .draftDue, recordRecentClose: false)
        }
    }
    func clearInputs() {
        clearDraft(); clearEditing(); addingToGroup = nil; groupTitles.removeAll()
    }

    func openDraftDuePopover(anchor: NSView) {
        togglePopover(.draftDue, anchor: anchor) { [weak self] pop in
            guard let self else { return nil }
            let config = TaskScheduleConfig(
                reminderAt: self.draftReminderAt,
                repeatRule: self.draftRepeatRule,
                allowsRepeat: true,
                onScheduleChange: { [weak self] dueDate, reminderAt, repeatRule in
                    guard let self else { return }
                    self.draftDueDate = dueDate
                    self.draftReminderAt = reminderAt
                    self.draftRepeatRule = repeatRule
                    self.reloadListEntries()
                }
            )
            return RangeCalendarViewController(
                model: self.model,
                start: self.draftDueDate ?? "",
                end: self.draftDueDate ?? "",
                single: true,
                choose: { _, _ in },
                close: { [weak pop] in pop?.close() },
                clear: { [weak self] in
                    guard let self else { return }
                    self.draftDueDate = nil
                    self.reloadListEntries()
                },
                scheduleConfig: config
            )
        }
    }

    func focusActiveInlineEditor() {
        let visible = taskTableView.rows(in: taskTableView.visibleRect)
        let rowIndices = visible.length > 0
            ? Array(visible.location..<(visible.location + visible.length))
            : Array(0..<taskTableView.numberOfRows)
        for rowIdx in rowIndices {
            let cell = taskTableView.view(atColumn: 0, row: rowIdx, makeIfNecessary: false)
            if let taskCell = cell as? TaskRowCellView, taskCell.hasActiveInlineEditor {
                taskCell.focusInlineEditor()
                return
            }
            if let draftCell = cell as? DraftRowCellView, draftCell.hasActiveEditor {
                draftCell.focusEditor()
                return
            }
        }
    }

    func startDraft(after task: DotistTask, asChild: Bool = false) {
        clearInputs()
        draftSessionToken &+= 1
        draftAfterTaskID = task.id
        draftParentID = asChild && model.depth(of: task) < 4 ? task.id : task.parentId
        draftDueDate = task.dueDate
        let depth = draftParentID.flatMap { id in model.tasks.first { $0.id == id } }.map { model.depth(of: $0) + 1 } ?? 0
        draftHeight = TaskRowMetrics.height(depth, titleHeight: 20)
        reloadListEntries()
    }

    func saveDraft(after task: DotistTask, continueEditing: Bool, asChildAfterSave: Bool = false) {
        guard draftAfterTaskID == task.id, !draftSaving else { return }
        let rawDraft = draftTitle
        guard let title = TaskDraftFlow.newTaskTitleToSave(rawDraft) else { clearDraft(); reloadListEntries(); return }
        let sessionToken = draftSessionToken
        savingDraftSessionToken = sessionToken
        let parent = draftParentID
        let savedHeight = draftHeight
        let submittedDueDate = draftDueDate
        let submittedReminderAt = draftReminderAt
        let submittedRepeatRule = draftRepeatRule
        let submittedFocused = draftFocused
        let shouldAutoEnableNotifications = submittedReminderAt != nil && !model.settings.notificationsEnabled
        let snapshot = FailedDraftSnapshot(
            sessionToken: sessionToken,
            anchorID: task.id,
            groupID: nil,
            title: rawDraft,
            parentID: parent,
            height: savedHeight,
            dueDate: submittedDueDate,
            reminderAt: submittedReminderAt,
            repeatRule: submittedRepeatRule,
            focused: submittedFocused
        )
        var created: DotistTask?
        model.change(completed: { [weak self] in
            guard let self else { return }
            if self.savingDraftSessionToken == sessionToken {
                self.savingDraftSessionToken = nil
            }
            self.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
            if submittedFocused, let created {
                self.model.setFocusedTask(created.id)
            }
            if shouldAutoEnableNotifications {
                self.model.enableNotificationsForReminderIfNeeded()
            }
            guard self.draftAfterTaskID == task.id,
                  self.editingTaskID == nil,
                  self.addingToGroup == nil,
                  self.draftSessionToken == sessionToken else { return }
            self.clearDraft()
            if continueEditing, let created { self.startDraft(after: created, asChild: asChildAfterSave) }
            else { self.reloadListEntries() }
        }, failed: { [weak self] in
            guard let self else { return }
            if self.savingDraftSessionToken == sessionToken {
                self.savingDraftSessionToken = nil
            }
            self.preserveFailedDraft(snapshot)
            self.showNotice(self.model.error ?? self.model.text("无法保存任务"))
            self.model.error = nil
        }) { store in
            let newTask = try store.addTask(
                title: title,
                category: task.category,
                parentId: parent,
                dueDate: submittedDueDate,
                reminderAt: submittedReminderAt,
                repeatRule: submittedRepeatRule
            )
            let hierarchy = TaskHierarchy(try store.listTasks())
            let anchor = ([task] + hierarchy.ancestors(of: task.id)).first { $0.parentId == parent }
            if let anchor { try store.reorder(newTask.id, relativeTo: anchor.id, after: true, allTasks: false) }
            created = newTask
        }
    }

    func beginEditing(_ task: DotistTask, at clickPoint: CGPoint? = nil) {
        guard editingTaskID != task.id else { return }
        if editSaving { pendingEdit = task; return }
        if editingTaskID != nil || draftAfterTaskID != nil || addingToGroup != nil {
            settleDraft(sealHistory: true, restorePendingDraft: false)
        } else {
            model.sealUndoHistory()
        }
        // Detach any in-flight draft UI so it does not linger beside the new editor,
        // and advance draftSessionToken so its async completion cannot clobber this session.
        if draftSaving { clearDraft() }
        if groupSubmitting { addingToGroup = nil; groupTitles.removeAll() }
        draftSessionToken &+= 1
        editingTaskID = task.id
        editedTitle = task.title
        editHeight = TaskRowMetrics.height(model.depth(of: task), titleHeight: 20)
        editClickWindowPoint = clickPoint
        reloadListEntries()
    }

    func focusEmptyStateComposer(_ context: TaskEmptyState) {
        clearInputs()
        selection.update { $0.clear() }
        category = context.groupID
        composerDate.contextDay = context.dueDate
        composerFocused = true
        updateComposerBar()
        if composerField.currentEditor() == nil {
            window?.makeFirstResponder(composerField)
        }

        let generation = UUID()
        composerCueGeneration = generation
        composerCueVisible = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) { [weak self] in
            guard let self, self.composerCueGeneration == generation else { return }
            if DotistMotion.shouldReduceMotion {
                self.composerCueVisible = false
            } else {
                DotistMotion.animate(duration: 0.2, timing: .easeOut) {
                    self.composerCueVisible = false
                }
            }
        }
    }

    func dismissComposerCue() {
        composerCueGeneration = UUID()
        composerCueVisible = false
    }
}
