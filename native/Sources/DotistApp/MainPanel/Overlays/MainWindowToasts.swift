import AppKit
import DotistCore
import QuartzCore

extension MainPanelView {
func showReminderToast(for task: DotistTask) {
        activeReminderToastTask = task
        reminderToastLifetime.restart(at: ProcessInfo.processInfo.systemUptime)
        updateToastVisibility()
    }

    func dismissActiveToast() {
        if let reminderTask = activeReminderToastTask {
            activeReminderToastTask = nil
            model.notifications.acknowledgeReminder(taskID: reminderTask.id)
        } else if repeatNoticeVisible && model.repeatNotice != nil {
            repeatNoticeVisible = false
            model.clearRepeatNotice()
        } else if undoToastVisible && model.undo != nil {
            undoToastVisible = false
        } else {
            completedUndoEntry = nil
        }
        updateToastVisibility()
    }

    func updateToastVisibility() {
        let hasRepeatNotice = repeatNoticeVisible && model.repeatNotice != nil
        let hasReminderToast = activeReminderToastTask != nil
        let hasDeleteUndo = undoToastVisible && model.undo != nil
        let hasCompletedUndo = completedUndoEntry != nil
        let active = notice != nil || hasReminderToast || hasRepeatNotice || hasDeleteUndo || hasCompletedUndo
        toastTimer.setActive(active, every: 0.1)
        if !active {
            if !toastContainer.isHidden {
                toastVisibilityToken += 1
                let token = toastVisibilityToken
                if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                    DotistMotion.animate(duration: 0.15, timing: .easeOut, changes: {
                        self.toastContainer.animator().alphaValue = 0
                        self.toastContainer.layer?.transform = CATransform3DMakeTranslation(0, 4, 0)
                    }, completion: { [weak self] in
                        guard let self, self.toastVisibilityToken == token else { return }
                        self.toastContainer.isHidden = true
                        DotistMotion.disableActions {
                            self.toastContainer.layer?.transform = CATransform3DIdentity
                        }
                        self.updateUpdatePill(animated: true)
                    })
                } else {
                    toastContainer.alphaValue = 0
                    toastContainer.isHidden = true
                    DotistMotion.disableActions {
                        toastContainer.layer?.transform = CATransform3DIdentity
                    }
                    updateUpdatePill(animated: false)
                }
            }
            return
        }
        toastVisibilityToken += 1
        let wasFullyHidden = toastContainer.isHidden
        let wasHidden = wasFullyHidden || toastContainer.alphaValue < 0.99
        if wasFullyHidden && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            DotistMotion.disableActions {
                toastContainer.alphaValue = 0
                toastContainer.layer?.transform = CATransform3DMakeTranslation(0, 6, 0)
            }
        }
        toastContainer.isHidden = false
        if wasHidden {
            if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.16, timingFunction: DotistMotion.snappyEaseOut) {
                    self.toastContainer.animator().alphaValue = 1
                    self.toastContainer.layer?.transform = CATransform3DIdentity
                }
            } else {
                toastContainer.alphaValue = 1
                DotistMotion.disableActions {
                    toastContainer.layer?.transform = CATransform3DIdentity
                }
            }
        }

        if let notice {
            toastLabel.title = model.text(notice)
            toastLabel.language = model.language
            toastUndoButton.isHidden = true
            toastSecondaryButton.isHidden = true
            toastCloseButton.isHidden = true
        } else if let reminderTask = activeReminderToastTask {
            let title = BubbleContent.clean(reminderTask.title) ?? model.text("未命名任务")
            let prefix = reminderTask.parsedReminder.map { "\($0.timeString) · " } ?? ""
            toastLabel.title = prefix + title
            toastLabel.language = model.language
            toastUndoLabel.title = model.text("完成")
            toastUndoLabel.language = model.language
            toastUndoButton.setAccessibilityLabel(model.text("完成提醒任务"))
            toastUndoButton.onAction = { [weak self] in
                guard let self else { return }
                self.activeReminderToastTask = nil
                self.model.notifications.acknowledgeReminder(taskID: reminderTask.id)
                if let latest = self.model.tasks.first(where: { $0.id == reminderTask.id }) {
                    self.model.complete(latest)
                }
                self.updateToastVisibility()
            }
            toastSecondaryLabel.title = model.text("推迟")
            toastSecondaryLabel.language = model.language
            toastSecondaryButton.setAccessibilityLabel(model.text("推迟 15 分钟"))
            toastSecondaryButton.onAction = { [weak self] in
                guard let self else { return }
                self.activeReminderToastTask = nil
                if let latest = self.model.tasks.first(where: { $0.id == reminderTask.id }) {
                    self.model.snoozeReminder(latest, minutes: 15)
                } else {
                    self.model.notifications.acknowledgeReminder(taskID: reminderTask.id)
                }
                self.updateToastVisibility()
            }
            toastCloseButton.setAccessibilityLabel(model.text("关闭"))
            toastUndoButton.isHidden = false
            toastSecondaryButton.isHidden = false
            toastCloseButton.isHidden = false
        } else if let repeatEntry = model.repeatNotice, repeatNoticeVisible {
            let formattedDue = model.dueLabel(repeatEntry.nextDueDate)
            toastLabel.title = model.text("已完成，下次安排在 {date}").replacingOccurrences(of: "{date}", with: formattedDue)
            toastLabel.language = model.language
            toastUndoLabel.title = model.text("撤销")
            toastUndoLabel.language = model.language
            toastUndoButton.setAccessibilityLabel(model.text("撤销"))
            toastUndoButton.onAction = { [weak self] in
                guard let self else { return }
                self.repeatNoticeVisible = false
                self.model.clearRepeatNotice(repeatEntry.id)
                self.model.undoLast()
                self.updateToastVisibility()
            }
            toastCloseButton.setAccessibilityLabel(model.text("关闭"))
            toastUndoButton.isHidden = false
            toastSecondaryButton.isHidden = true
            toastCloseButton.isHidden = false
        } else if let undo = model.undo, undoToastVisible {
            let fmt = undo.group ? "已删除分组「{title}」，任务已移至无分组" : "已删除「{title}」"
            toastLabel.title = model.text(fmt).replacingOccurrences(of: "{title}", with: undo.title)
            toastLabel.language = model.language
            toastUndoLabel.title = model.text("撤销")
            toastUndoLabel.language = model.language
            toastUndoButton.setAccessibilityLabel(model.text("撤销"))
            toastUndoButton.onAction = { [weak self] in self?.model.restore() }
            toastCloseButton.setAccessibilityLabel(model.text("关闭"))
            toastUndoButton.isHidden = false
            toastSecondaryButton.isHidden = true
            toastCloseButton.isHidden = false
        } else if let completedUndo = completedUndoEntry {
            if completedUndo.rootCount > 1 {
                toastLabel.title = model.text("已完成 {n} 项任务").replacingOccurrences(of: "{n}", with: "\(completedUndo.rootCount)")
            } else {
                toastLabel.title = model.text("已完成「{title}」").replacingOccurrences(of: "{title}", with: completedUndo.title)
            }
            toastLabel.language = model.language
            toastUndoLabel.title = model.text("撤销")
            toastUndoLabel.language = model.language
            toastUndoButton.setAccessibilityLabel(model.text("撤销"))
            toastUndoButton.onAction = { [weak self] in
                guard let self else { return }
                let ids = completedUndo.taskIDs
                self.completedUndoEntry = nil
                self.updateToastVisibility()
                self.pendingExpandTaskIDs.formUnion(ids)
                self.model.undoCompletion(taskIDs: ids)
            }
            toastCloseButton.setAccessibilityLabel(model.text("关闭"))
            toastUndoButton.isHidden = false
            toastSecondaryButton.isHidden = true
            toastCloseButton.isHidden = false
        }
        layoutToastAndSuggestions()
    }

    func layoutToastAndSuggestions() {
        updateUpdatePill(animated: false)
        if !toastContainer.isHidden {
            let pillH: CGFloat = 38
            let innerPad: CGFloat = 5
            let btnH: CGFloat = pillH - innerPad * 2 // 28pt, R_inner = 14 = R_outer(19) - 5
            let btnPadX: CGFloat = 12
            let maxW = max(140, bounds.width - 32)
            let undoTextW: CGFloat = toastUndoButton.isHidden ? 0 : ceil(toastUndoLabel.intrinsicContentSize.width)
            let undoBtnW: CGFloat = toastUndoButton.isHidden ? 0 : (undoTextW + btnPadX * 2)
            let secTextW: CGFloat = toastSecondaryButton.isHidden ? 0 : ceil(toastSecondaryLabel.intrinsicContentSize.width)
            let secBtnW: CGFloat = toastSecondaryButton.isHidden ? 0 : (secTextW + btnPadX * 2)
            var trailingW: CGFloat = 0
            if !toastUndoButton.isHidden { trailingW += 10 + undoBtnW }
            if !toastSecondaryButton.isHidden { trailingW += 4 + secBtnW }
            if !toastCloseButton.isHidden {
                let closeGap: CGFloat = (!toastUndoButton.isHidden || !toastSecondaryButton.isHidden) ? 4 : 8
                trailingW += closeGap + btnH + innerPad
            } else if !toastUndoButton.isHidden || !toastSecondaryButton.isHidden {
                trailingW += innerPad
            } else {
                trailingW += 16
            }
            let labelW = max(40, min(maxW - 16 - trailingW, ceil(toastLabel.intrinsicContentSize.width)))
            var x: CGFloat = 16
            toastLabel.frame = CGRect(x: x, y: 0, width: labelW, height: pillH)
            x += labelW
            if !toastUndoButton.isHidden {
                x += 10
                toastUndoButton.frame = CGRect(x: x, y: innerPad, width: undoBtnW, height: btnH)
                toastUndoLabel.frame = CGRect(x: btnPadX, y: 0, width: undoTextW, height: btnH)
                x += undoBtnW
            }
            if !toastSecondaryButton.isHidden {
                x += 4
                toastSecondaryButton.frame = CGRect(x: x, y: innerPad, width: secBtnW, height: btnH)
                toastSecondaryLabel.frame = CGRect(x: btnPadX, y: 0, width: secTextW, height: btnH)
                x += secBtnW
            }
            if !toastCloseButton.isHidden {
                x += (!toastUndoButton.isHidden || !toastSecondaryButton.isHidden) ? 4 : 8
                toastCloseButton.frame = CGRect(x: x, y: innerPad, width: btnH, height: btnH)
                x += btnH + innerPad
            } else if !toastUndoButton.isHidden || !toastSecondaryButton.isHidden {
                x += innerPad
            } else {
                x += 16
            }
            let totalW = x
            toastContainer.frame = CGRect(x: (bounds.width - totalW) / 2, y: composerAreaView.frame.minY - 48, width: totalW, height: pillH)
            toastGlass.frame = toastContainer.bounds
            toastGlass.updateAppearance()
            toastContentHost.frame = toastGlass.bounds
        }
        if !tagSuggestionsPopup.isHidden {
            positionTagSuggestionsPopup()
        }
    }

    func tickToasts() {
        let now = ProcessInfo.processInfo.systemUptime
        var changed = false
        if undoToastVisible && !undoToastLifetime.isVisible(at: now) {
            undoToastVisible = false
            changed = true
        }
        if completedUndoEntry != nil && !completedUndoToastLifetime.isVisible(at: now) {
            completedUndoEntry = nil
            changed = true
        }
        if repeatNoticeVisible && !repeatNoticeLifetime.isVisible(at: now) {
            repeatNoticeVisible = false
            model.clearRepeatNotice()
            changed = true
        }
        if activeReminderToastTask != nil && !reminderToastLifetime.isVisible(at: now) {
            activeReminderToastTask = nil
            changed = true
        }
        if notice != nil && !noticeLifetime.isVisible(at: now) {
            notice = nil
            changed = true
        }
        if changed { updateToastVisibility() }
    }

    func showNotice(_ message: String) {
        noticeLifetime.restart(at: ProcessInfo.processInfo.systemUptime)
        notice = message
        updateToastVisibility()
    }
}
