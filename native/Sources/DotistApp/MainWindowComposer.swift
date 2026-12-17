import AppKit
import DotistCore
import QuartzCore

extension MainPanelView: NSTextFieldDelegate {
    func setupComposerArea() {
        composerBarView.wantsLayer = true
        composerTopRule.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.25, in: effectiveAppearance)
        composerBarView.layer?.addSublayer(composerTopRule)

        composerFocusGlass.cornerRadius = 12
        composerFocusGlass.interactive = true
        composerFocusGlass.showsSpecularRim = false
        composerFocusGlass.nestedInGlass = true
        composerFocusGlass.alphaValue = 1
        composerFocusGlass.embeddedContentView = composerGlassHost
        composerBarView.addSubview(composerFocusGlass)
        composerGlassHost.wantsLayer = true
        composerGlassHost.layer?.addSublayer(composerGroupDivider)

        composerGroupButton.title = ""
        composerGroupButton.pressedCornerRadius = 9
        composerGroupButton.pressScale = DotistButtonFeedback.defaultPressScale
        composerGroupButton.feedbackStyle = .subtle
        composerGroupButton.onHoverChange = { [weak self] hovering in
            self?.composerGroupLabel.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
            self?.composerGroupChevron.tintColor = hovering ? DotistDesign.ink : DotistDesign.faint
        }
        composerGroupButton.addSubview(composerGroupLabel)
        composerGroupButton.addSubview(composerGroupChevron)
        composerGroupButton.onAction = { [weak self] in self?.showComposerGroupMenu() }
        composerGroupButton.setAccessibilityIdentifier("composer-group")
        composerGlassHost.addSubview(composerGroupButton)

        composerField.delegate = self
        composerField.setAccessibilityIdentifier("composer-input")
        composerField.editorFocusChanged = { [weak self] in self?.syncComposerFieldFocus() }
        composerField.compositionChanged = { [weak self] composing in
            self?.composerComposing = composing
            self?.updateComposerBar()
        }
        composerGlassHost.addSubview(composerField)

        composerCueLayer.fillColor = NSColor.clear.cgColor
        composerCueLayer.lineWidth = 1
        composerCueLayer.strokeColor = NSColor.clear.cgColor
        composerBarView.layer?.addSublayer(composerCueLayer)

        composerDueButton.title = ""
        composerDueButton.pressedCornerRadius = 9
        composerDueButton.pressScale = DotistButtonFeedback.defaultPressScale
        composerDueButton.feedbackStyle = .subtle
        composerDueButton.addSubview(composerDueLabel)
        composerDueButton.addSubview(composerCalendarIcon)
        composerDueButton.onAction = { [weak self] in self?.toggleComposerDuePopover() }
        composerDueButton.setAccessibilityIdentifier("composer-due")
        composerGlassHost.addSubview(composerDueButton)

        #if DEBUG
        composerBarView.addSubview(composerLayoutAnchor)
        #endif

        composerAreaView.addSubview(composerBarView)

        groupShelfScroll.drawsBackground = false
        groupShelfScroll.borderType = .noBorder
        groupShelfScroll.hasHorizontalScroller = false
        groupShelfScroll.hasVerticalScroller = false
        groupShelfScroll.documentView = groupShelfDoc
        groupShelfScroll.isHidden = true
        composerAreaView.addSubview(groupShelfScroll)

        // Tag suggestions popup
        tagSuggestionsPopup.wantsLayer = true
        tagSuggestionsPopup.isHidden = true
        tagSuggestionsGlass.cornerRadius = 12
        tagSuggestionsPopup.addSubview(tagSuggestionsGlass)

        // Toast pill (38pt tall, R_outer = 19, concentric inner inset P = 5 -> 28pt inner pills R_inner = 14)
        toastContainer.wantsLayer = true
        toastContainer.isHidden = true
        toastGlass.cornerRadius = 19
        toastGlass.interactive = true
        toastGlass.embeddedContentView = toastContentHost
        toastContainer.addSubview(toastGlass)
        toastContentHost.addSubview(toastLabel)

        toastUndoButton.title = ""
        toastUndoButton.pressedCornerRadius = 14
        toastUndoButton.pressScale = DotistButtonFeedback.defaultPressScale
        toastUndoButton.feedbackStyle = .subtle
        toastUndoButton.addSubview(toastUndoLabel)
        toastUndoButton.onAction = { [weak self] in self?.model.restore() }
        toastContentHost.addSubview(toastUndoButton)

        toastSecondaryButton.title = ""
        toastSecondaryButton.pressedCornerRadius = 14
        toastSecondaryButton.pressScale = DotistButtonFeedback.defaultPressScale
        toastSecondaryButton.feedbackStyle = .subtle
        toastSecondaryButton.addSubview(toastSecondaryLabel)
        toastSecondaryButton.isHidden = true
        toastContentHost.addSubview(toastSecondaryButton)

        toastCloseButton.title = ""
        toastCloseButton.pressedCornerRadius = 14
        toastCloseButton.pressScale = DotistButtonFeedback.defaultPressScale
        toastCloseButton.feedbackStyle = .subtle
        let xIcon = OpticalSymbolView(name: "xmark", size: 11, color: DotistDesign.muted)
        xIcon.autoresizingMask = [.width, .height]
        toastCloseButton.addSubview(xIcon)
        toastCloseButton.onAction = { [weak self] in
            self?.dismissActiveToast()
        }
        toastContentHost.addSubview(toastCloseButton)
        toastContainer.setAccessibilityIdentifier("undo-toast")

        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        composerBarView.addTrackingArea(area)
        composerTrackingArea = area

        let toastArea = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        toastContainer.addTrackingArea(toastArea)
        toastTrackingArea = toastArea
    }

    func handleComposerFocusChanged() {
        if !composerFocused {
            tagSuggestionsDismissed = false
            dismissComposerCue()
        }
        updateComposerBar()
        updateComposerGlassState(animated: true)
        updateTagSuggestionsPopup()
    }

    func updateComposerGlassState(animated: Bool) {
        composerFocusGlass.alphaValue = 1
        composerFocusGlass.activeGlow = composerFocused
        updateComposerCue()
    }

    func syncComposerFieldFocus() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let focused = self.composerField.currentEditor().map { self.composerField.window?.firstResponder === $0 } ?? false
            if self.composerFocused != focused { self.composerFocused = focused }
        }
    }

    func updateComposerBar() {
        let selectedID = dropGroupIDs.contains(category) ? category : DotistGroup.inboxID
        let selectedName = model.composerGroupDisplayName(selectedID)
        let entry = resolvedComposer
        let shownDue = composerText.isEmpty && composerDate.selection == .automatic ? composerDate.contextDay : entry.day
        let baseDateLabel = shownDue.map(model.dueLabel) ?? (composerDate.selection == .cleared ? model.text("无日期") : nil)
        let parsedComposerReminder = composerReminderAt.flatMap(TaskReminder.init(rawValue:))
        var dueParts: [String] = []
        if let baseDateLabel { dueParts.append(baseDateLabel) }
        if let parsedComposerReminder { dueParts.append(parsedComposerReminder.timeString) }
        else if let composerRepeatRule { dueParts.append(model.repeatSummary(for: composerRepeatRule)) }
        let dateLabel: String? = dueParts.isEmpty ? nil : dueParts.joined(separator: " · ")

        var helpParts: [String] = []
        if let shownDue {
            helpParts.append(model.text("到期日：{date}").replacingOccurrences(of: "{date}", with: shownDue))
        }
        if let composerRepeatRule {
            helpParts.append(model.repeatSummary(for: composerRepeatRule))
        }
        if let parsedComposerReminder {
            helpParts.append(model.reminderLabel(parsedComposerReminder.rawValue))
        }
        let dateHelp = helpParts.isEmpty ? model.text("设置到期日") : helpParts.joined(separator: " · ")

        composerGroupLabel.title = selectedName
        composerGroupLabel.language = model.language
        composerGroupButton.toolTip = model.text("分组")
        composerGroupButton.setAccessibilityLabel(model.text("分组"))
        composerGroupButton.setAccessibilityValue(selectedName)

        let font = DotistDesign.nativeFont(ComposerMetrics.fontSize, language: model.language)
        let placeholder = model.text("写下一件小事")
        composerField.configure(font: font, reference: composerText.isEmpty ? placeholder : composerText)
        composerField.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [.font: font, .foregroundColor: DotistDesign.faint])
        composerField.setAccessibilityLabel(model.text("新任务"))
        if composerField.stringValue != composerText && (composerField.currentEditor() as? NSTextView)?.hasMarkedText() != true {
            composerField.stringValue = composerText
        }

        let hasSchedule = shownDue != nil || composerReminderAt != nil || composerRepeatRule != nil
        let dueColor = hasSchedule ? DotistDesign.accent : DotistDesign.muted
        composerDueLabel.title = dateLabel ?? ""
        composerDueLabel.language = model.language
        composerDueLabel.textColor = dueColor
        composerDueLabel.isHidden = dateLabel == nil
        composerCalendarIcon.tintColor = dueColor
        let iconVisible = dateLabel != nil || composerHovered || composerFocused
        let targetIconAlpha: CGFloat = iconVisible ? 1 : 0
        if abs(composerCalendarIcon.alphaValue - targetIconAlpha) > 0.01 {
            if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.15, timing: .easeOut) {
                    self.composerCalendarIcon.animator().alphaValue = targetIconAlpha
                }
            } else {
                composerCalendarIcon.alphaValue = targetIconAlpha
            }
        }
        composerDueButton.toolTip = dateHelp
        composerDueButton.setAccessibilityLabel(model.text("设置到期日"))
        composerDueButton.setAccessibilityValue(dateLabel ?? "")
        composerDueButton.isEnabled = !composerComposing

        composerFocusGlass.groupColor = model.themeColor(forGroup: state.groupID)
        composerFocusGlass.updateAppearance()

        let showShelf = drag != nil && state.groupID != nil
        composerBarView.isHidden = showShelf
        groupShelfScroll.isHidden = !showShelf
        if showShelf { rebuildGroupShelf() }
        layoutComposerArea()
    }

    func layoutComposerArea() {
        let w = composerAreaView.bounds.width
        let h = ComposerMetrics.barHeight
        composerBarView.frame = CGRect(x: 0, y: 0, width: w, height: h)
        groupShelfScroll.frame = CGRect(x: 0, y: 0, width: w, height: h)
        #if DEBUG
        composerLayoutAnchor.frame = composerBarView.bounds
        #endif

        DotistMotion.disableActions {
            composerTopRule.frame = CGRect(x: 16, y: 0, width: max(0, w - 32), height: 0.5)
            composerTopRule.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.25, in: effectiveAppearance)
        }

        let dockInset: CGFloat = 8
        let dockH: CGFloat = max(32, h - dockInset * 2)
        let dockRect = CGRect(x: dockInset, y: dockInset, width: max(0, w - dockInset * 2), height: dockH)
        composerFocusGlass.frame = dockRect
        composerFocusGlass.updateAppearance()
        composerGlassHost.frame = composerFocusGlass.bounds

        let innerMinX: CGFloat = 10
        let innerMaxX = max(innerMinX, dockRect.width - 4)
        let innerW = innerMaxX - innerMinX
        let rowY = (dockH - ComposerMetrics.rowHeight) / 2

        let dueLabelW: CGFloat = composerDueLabel.isHidden ? 0 : ceil(composerDueLabel.intrinsicContentSize.width) + 4
        let dateW = dueLabelW + ComposerMetrics.rowHeight
        let chevronW: CGFloat = 11
        let chevronGap: CGFloat = 3
        let rawGroupW = ceil(composerGroupLabel.intrinsicContentSize.width)
        let groupW = min(rawGroupW, max(0, innerW - dateW - chevronW - chevronGap - 76))

        composerGroupButton.frame = CGRect(x: innerMinX - 2, y: rowY, width: groupW + chevronGap + chevronW + 4, height: ComposerMetrics.rowHeight)
        composerGroupLabel.frame = CGRect(x: 2, y: 0, width: groupW, height: ComposerMetrics.rowHeight)
        composerGroupChevron.frame = CGRect(x: 2 + groupW + chevronGap, y: 0, width: chevronW, height: ComposerMetrics.rowHeight)

        let dividerX = composerGroupButton.frame.maxX + 6
        DotistMotion.disableActions {
            composerGroupDivider.frame = CGRect(x: dividerX, y: (dockH - 14) / 2, width: 0.5, height: 14)
            composerGroupDivider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.75, in: effectiveAppearance)
        }

        let inputX = dividerX + 9
        let inputW = max(0, innerMaxX - dateW - inputX - 4)
        let inputAlignRect = CGRect(x: inputX, y: rowY, width: inputW, height: ComposerMetrics.rowHeight)
        composerField.frame = composerField.frame(forAlignmentRect: inputAlignRect)

        composerDueButton.frame = CGRect(x: innerMaxX - dateW, y: rowY, width: dateW, height: ComposerMetrics.rowHeight)
        if !composerDueLabel.isHidden {
            composerDueLabel.frame = CGRect(x: 0, y: 0, width: dueLabelW - 4, height: ComposerMetrics.rowHeight)
        }
        composerCalendarIcon.frame = CGRect(x: dateW - ComposerMetrics.rowHeight, y: 0, width: ComposerMetrics.rowHeight, height: ComposerMetrics.rowHeight)

        DotistMotion.disableActions {
            composerCueLayer.frame = composerFocusGlass.frame
            composerCueLayer.path = DotistContinuousPath.roundedRect(in: CGRect(origin: .zero, size: composerFocusGlass.frame.size).insetBy(dx: 0.5, dy: 0.5), cornerRadius: 11.5)
        }
        updateComposerCue()
        if !groupShelfScroll.isHidden { layoutGroupShelf() }
    }

    func updateComposerCue() {
        let key = "\(composerCueVisible)|\(composerFocused)|\(effectiveAppearance.name.rawValue)"
        guard key != lastComposerCueKey else { return }
        lastComposerCueKey = key
        let color: NSColor
        if composerCueVisible {
            color = DotistDesign.accent.withAlphaComponent(0.55)
        } else if composerFocused {
            color = DotistDesign.accent.withAlphaComponent(0.28)
        } else {
            color = NSColor.clear
        }
        let target = DotistDesign.resolve(color, in: effectiveAppearance)
        if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.15)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            composerCueLayer.strokeColor = target
            CATransaction.commit()
        } else {
            DotistMotion.disableActions {
                composerCueLayer.strokeColor = target
            }
        }
    }

    func rebuildGroupShelf() {
        groupShelfDoc.subviews.forEach { $0.removeFromSuperview() }
        groupShelfLabels.removeAll()
        for id in dropGroupIDs {
            let lbl = OpticalTextView(
                title: model.groupDisplayName(id),
                size: 14,
                weight: shelfTarget == id ? .semibold : .regular,
                serif: false,
                language: model.language,
                color: shelfTarget == id ? DotistDesign.ink : DotistDesign.faint
            )
            groupShelfDoc.addSubview(lbl)
            groupShelfLabels.append((id, lbl))
        }
        layoutGroupShelf()
    }

    func layoutGroupShelf() {
        shelfFrames.removeAll()
        var x: CGFloat = 16
        for (id, lbl) in groupShelfLabels {
            let w = ceil(lbl.intrinsicContentSize.width)
            lbl.frame = CGRect(x: x, y: 2, width: w, height: 48)
            shelfFrames[id] = convert(lbl.bounds, from: lbl)
            x += w + 18
        }
        groupShelfDoc.frame = CGRect(x: 0, y: 0, width: max(groupShelfScroll.bounds.width, x), height: ComposerMetrics.barHeight)
    }

    private func showComposerGroupMenu() {
        let selectedID = dropGroupIDs.contains(category) ? category : DotistGroup.inboxID
        let menu = NSMenu()
        menu.appearance = effectiveAppearance

        for id in dropGroupIDs {
            let title = model.composerGroupDisplayName(id)
            let isSelected = (id == selectedID)
            let item = ContextMenuActionItem(title: title) { [weak self] in
                guard let self else { return }
                self.category = id
                self.updateComposerBar()
            }
            let font = DotistDesign.nameFont(13, weight: isSelected ? .medium : .regular, language: model.language)
            item.attributedTitle = NSAttributedString(string: title, attributes: [.font: font])
            item.state = isSelected ? .on : .off
            menu.addItem(item)
        }

        menu.addItem(.separator())
        let manageTitle = model.text("管理分组…")
        let manageItem = ContextMenuActionItem(title: manageTitle, symbol: "slider.horizontal.3") { [weak self] in
            self?.manageGroups = true
        }
        let manageFont = DotistDesign.textFont(13, weight: .regular, language: model.language)
        manageItem.attributedTitle = NSAttributedString(string: manageTitle, attributes: [.font: manageFont])
        menu.addItem(manageItem)

        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: composerGroupButton.bounds.maxY + 6), in: composerGroupButton)
    }

    private func toggleComposerDuePopover() {
        let entry = resolvedComposer
        togglePopover(.composerDue, anchor: composerDueButton) { [weak self] pop in
            guard let self else { return nil }
            let config = TaskScheduleConfig(
                reminderAt: self.composerReminderAt,
                repeatRule: self.composerRepeatRule,
                allowsRepeat: true,
                onScheduleChange: { [weak self] dueDate, reminderAt, repeatRule in
                    guard let self else { return }
                    if let dueDate {
                        self.composerDate.selection = .selected(dueDate)
                    } else {
                        self.composerDate.selection = .cleared
                    }
                    self.composerReminderAt = reminderAt
                    self.composerRepeatRule = repeatRule
                    self.updateComposerBar()
                }
            )
            return RangeCalendarViewController(
                model: self.model,
                start: entry.day ?? "",
                end: entry.day ?? "",
                single: true,
                choose: { _, _ in },
                close: { [weak pop] in pop?.close() },
                clear: { [weak self] in
                    self?.composerDate.selection = .cleared
                    self?.updateComposerBar()
                },
                scheduleConfig: config
            )
        }
    }

    // MARK: - Tag Suggestions & Toast

    var tagSuggestions: [String] {
        guard !composerComposing,
              let range = composerText.range(of: "(^|\\s)#([^\\s#]*)$", options: .regularExpression),
              let hash = composerText[range].lastIndex(of: "#") else { return [] }
        let prefix = String(composerText[composerText.index(after: hash)...])
        return Array(model.tagCounts.filter { $0.open > 0 && $0.tag.lowercased().hasPrefix(prefix.lowercased()) && $0.tag != prefix }.prefix(6).map(\.tag))
    }

    func updateTagSuggestionsPopup() {
        let suggestions = tagSuggestions
        guard !suggestions.isEmpty && !tagSuggestionsDismissed && composerFocused else {
            if !tagSuggestionsPopup.isHidden {
                tagPopupVisibilityToken += 1
                let token = tagPopupVisibilityToken
                if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                    DotistMotion.animate(duration: 0.14, timing: .easeOut, changes: {
                        self.tagSuggestionsPopup.animator().alphaValue = 0
                    }, completion: { [weak self] in
                        guard let self, self.tagPopupVisibilityToken == token else { return }
                        self.tagSuggestionsPopup.isHidden = true
                    })
                } else {
                    tagSuggestionsPopup.alphaValue = 0
                    tagSuggestionsPopup.isHidden = true
                }
            }
            return
        }
        tagPopupVisibilityToken += 1
        let wasFullyHidden = tagSuggestionsPopup.isHidden
        let wasHidden = wasFullyHidden || tagSuggestionsPopup.alphaValue < 0.99
        if wasFullyHidden && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            tagSuggestionsPopup.alphaValue = 0
        }
        tagSuggestionsPopup.isHidden = false
        if wasHidden {
            if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.14, timing: .easeOut) {
                    self.tagSuggestionsPopup.animator().alphaValue = 1
                }
            } else {
                tagSuggestionsPopup.alphaValue = 1
            }
        }
        for sub in tagSuggestionsPopup.subviews where sub !== tagSuggestionsGlass {
            sub.removeFromSuperview()
        }
        positionTagSuggestionsPopup(rowCount: suggestions.count)
        let popupWidth = tagSuggestionsPopup.bounds.width

        for (index, tag) in suggestions.enumerated() {
            let btn = DotistPlainButton()
            btn.title = ""
            let lbl = OpticalTextView(
                title: "#" + tag,
                size: 12,
                weight: index == selectedSuggestion ? .medium : .regular,
                language: model.language,
                color: index == selectedSuggestion ? DotistDesign.ink : DotistDesign.muted
            )
            lbl.frame = CGRect(x: 8, y: 0, width: max(0, popupWidth - 16), height: 28)
            btn.addSubview(lbl)
            btn.frame = CGRect(x: 0, y: CGFloat(index * 28), width: popupWidth, height: 28)
            btn.onAction = { [weak self] in
                guard let self else { return }
                self.selectedSuggestion = index
                _ = self.chooseSuggestion(force: true)
            }
            tagSuggestionsPopup.addSubview(btn)
        }
    }

    func positionTagSuggestionsPopup(rowCount: Int? = nil) {
        let count = rowCount ?? tagSuggestionsPopup.subviews.filter({ $0 !== tagSuggestionsGlass }).count
        guard count > 0 else { return }
        let h = CGFloat(count * 28)
        let inputOrigin = convert(composerField.alignmentRect(forFrame: composerField.frame), from: composerGlassHost)
        let popupFrame = CGRect(x: inputOrigin.minX, y: composerAreaView.frame.minY - h - 6, width: max(140, inputOrigin.width), height: h)
        tagSuggestionsPopup.frame = popupFrame
        tagSuggestionsGlass.frame = tagSuggestionsPopup.bounds
        tagSuggestionsGlass.updateAppearance()
        for sub in tagSuggestionsPopup.subviews where sub !== tagSuggestionsGlass {
            sub.frame.size.width = popupFrame.width
            if let lbl = sub.subviews.first {
                lbl.frame.size.width = max(0, popupFrame.width - 16)
            }
        }
    }

    func chooseSuggestion(force: Bool) -> Bool {
        let values = tagSuggestions
        guard !values.isEmpty, force || selectedSuggestion >= 0,
              let range = composerText.range(of: "#([^\\s#]*)$", options: .regularExpression) else { return false }
        composerText.replaceSubrange(range, with: "#\(values[max(0, min(selectedSuggestion, values.count - 1))]) ")
        selectedSuggestion = -1
        composerField.stringValue = composerText
        if let editor = composerField.currentEditor() {
            editor.selectedRange = NSRange(location: (composerText as NSString).length, length: 0)
        }
        updateTagSuggestionsPopup()
        return true
    }

    func showReminderToast(for task: DotistTask) {
        activeReminderToastTask = task
        reminderToastLifetime.restart(at: ProcessInfo.processInfo.systemUptime)
        updateToastVisibility()
    }

    private func dismissActiveToast() {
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
        let shouldAutoEnableNotifications = submittedReminderAt != nil && !model.settings.notificationsEnabled
        let selectedCategory = dropGroupIDs.contains(category) ? category : DotistGroup.inboxID
        composerSubmitting = true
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
            if shouldAutoEnableNotifications {
                self.model.enableNotificationsForReminderIfNeeded()
            }
            self.updateComposerBar()
        }, failed: { [weak self] in self?.composerSubmitting = false }) {
            _ = try $0.addTask(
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

    func saveGroupDraft(_ group: DotistGroup, continuing: Bool) {
        guard addingToGroup == group.id, !groupSubmitting else { return }
        let rawTitle = groupTitles[group.id] ?? ""
        guard let title = TaskDraftFlow.newTaskTitleToSave(rawTitle) else { clearInputs(); reloadListEntries(); return }
        let sessionToken = draftSessionToken
        savingGroupDraftSessionToken = sessionToken
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: nil, groupID: group.id, title: rawTitle, parentID: nil, height: 32)
        var created: DotistTask?
        model.change(completed: { [weak self] in
            guard let self else { return }
            if self.savingGroupDraftSessionToken == sessionToken {
                self.savingGroupDraftSessionToken = nil
            }
            self.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
            guard self.addingToGroup == group.id,
                  self.editingTaskID == nil,
                  self.draftAfterTaskID == nil,
                  self.draftSessionToken == sessionToken else { return }
            self.clearInputs()
            if continuing, let created { self.startDraft(after: created) }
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
            created = try $0.addTask(title: title, category: group.id)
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
        let task = model.tasks.first(where: { $0.id == anchorID })
        let sessionToken = draftSessionToken
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: anchorID, groupID: nil, title: rawDraft, parentID: parent, height: savedHeight)
        clearDraft()
        reloadListEntries()
        if let task, let titleToSave {
            model.change(sealHistory: sealHistory, completed: { [weak self] in
                self?.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
            }, failed: { [weak self] in
                self?.preserveFailedDraft(snapshot)
            }) { store in
                let newTask = try store.addTask(title: titleToSave, category: task.category, parentId: parent,
                                                dueDate: task.dueDate)
                let hierarchy = TaskHierarchy(try store.listTasks())
                let anchor = ([task] + hierarchy.ancestors(of: task.id)).first { $0.parentId == parent }
                if let anchor { try store.reorder(newTask.id, relativeTo: anchor.id, after: true, allTasks: false) }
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
        let sessionToken = draftSessionToken
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: nil, groupID: groupID, title: rawTitle, parentID: nil, height: 32)
        addingToGroup = nil
        groupTitles.removeValue(forKey: groupID)
        reloadListEntries()
        if let titleToSave, model.groups.contains(where: { $0.id == groupID }) {
            model.change(sealHistory: sealHistory, completed: { [weak self] in
                self?.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
            }, failed: { [weak self] in
                self?.preserveFailedDraft(snapshot)
            }) { _ = try $0.addTask(title: titleToSave, category: groupID) }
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
    func clearDraft() { draftAfterTaskID = nil; draftTitle = ""; draftParentID = nil; draftHeight = 32 }
    func clearInputs() {
        clearDraft(); clearEditing(); addingToGroup = nil; groupTitles.removeAll()
    }

    func startDraft(after task: DotistTask, asChild: Bool = false) {
        clearInputs()
        draftSessionToken &+= 1
        draftAfterTaskID = task.id
        draftParentID = asChild && model.depth(of: task) < 4 ? task.id : task.parentId
        let depth = draftParentID.flatMap { id in model.tasks.first { $0.id == id } }.map { model.depth(of: $0) + 1 } ?? 0
        draftHeight = TaskRowMetrics.height(depth, titleHeight: 20)
        reloadListEntries()
    }

    func saveDraft(after task: DotistTask, continueEditing: Bool) {
        guard draftAfterTaskID == task.id, !draftSaving else { return }
        let rawDraft = draftTitle
        guard let title = TaskDraftFlow.newTaskTitleToSave(rawDraft) else { clearDraft(); reloadListEntries(); return }
        let sessionToken = draftSessionToken
        savingDraftSessionToken = sessionToken
        let parent = draftParentID
        let savedHeight = draftHeight
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: task.id, groupID: nil, title: rawDraft, parentID: parent, height: savedHeight)
        var created: DotistTask?
        model.change(completed: { [weak self] in
            guard let self else { return }
            if self.savingDraftSessionToken == sessionToken {
                self.savingDraftSessionToken = nil
            }
            self.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
            guard self.draftAfterTaskID == task.id,
                  self.editingTaskID == nil,
                  self.addingToGroup == nil,
                  self.draftSessionToken == sessionToken else { return }
            self.clearDraft()
            if continueEditing, let created { self.startDraft(after: created) }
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
            let newTask = try store.addTask(title: title, category: task.category, parentId: parent,
                                            dueDate: task.dueDate)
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

    // MARK: - NSTextFieldDelegate (Bottom Composer)

    func controlTextDidBeginEditing(_ notification: Notification) {
        composerFocused = true
        if let editor = notification.userInfo?["NSFieldEditor"] as? NSTextView {
            editor.insertionPointColor = DotistDesign.accent
            editor.allowsUndo = true
        }
    }

    func controlTextDidEndEditing(_ notification: Notification) {
        composerComposing = false
        composerFocused = false
    }

    func controlTextDidChange(_ notification: Notification) {
        guard let field = notification.object as? NSTextField, field === composerField else { return }
        composerText = field.stringValue
        selectedSuggestion = -1
        tagSuggestionsDismissed = false
        dismissComposerCue()
        updateComposerBar()
        updateTagSuggestionsPopup()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        guard control === composerField, !textView.hasMarkedText() else { return false }
        if selector == #selector(NSResponder.moveDown(_:)) {
            let values = tagSuggestions
            guard !values.isEmpty else { return false }
            selectedSuggestion = (selectedSuggestion + 1 + values.count) % values.count
            updateTagSuggestionsPopup()
            return true
        }
        if selector == #selector(NSResponder.moveUp(_:)) {
            let values = tagSuggestions
            guard !values.isEmpty else { return false }
            selectedSuggestion = (selectedSuggestion - 1 + values.count) % values.count
            updateTagSuggestionsPopup()
            return true
        }
        if selector == #selector(NSResponder.insertTab(_:)) {
            return chooseSuggestion(force: true)
        }
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            if !tagSuggestions.isEmpty && !tagSuggestionsDismissed {
                tagSuggestionsDismissed = true
                selectedSuggestion = -1
                updateTagSuggestionsPopup()
            } else {
                window?.makeFirstResponder(nil)
                composerFocused = false
            }
            return true
        }
        if selector == #selector(NSResponder.insertNewline(_:)) {
            if !chooseSuggestion(force: false) {
                addTaskFromComposer()
            }
            return true
        }
        return false
    }
}

