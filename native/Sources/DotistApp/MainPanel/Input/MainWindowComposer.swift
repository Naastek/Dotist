import AppKit
import DotistCore
import QuartzCore

extension MainPanelView: NSTextFieldDelegate {
func setupComposerArea() {
        composerBarView.wantsLayer = true
        composerTopRule.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.25, in: effectiveAppearance)
        composerBarView.layer?.addSublayer(composerTopRule)

        // Concentric corner radius: expanded glass R_outer = 18pt, adjacent margin P = 8pt -> R_inner = 10pt
        // (and in solid fallback R_outer = 20pt, P = 10pt -> R_inner = 10pt).
        composerFocusGlass.cornerRadius = 10
        composerFocusGlass.interactive = true
        composerFocusGlass.showsSpecularRim = false
        composerFocusGlass.nestedInGlass = true
        composerFocusGlass.recessedWell = true
        composerFocusGlass.alphaValue = 1
        composerFocusGlass.embeddedContentView = composerGlassHost
        composerBarView.addSubview(composerFocusGlass)
        composerGlassHost.wantsLayer = true
        composerGlassHost.layer?.addSublayer(composerGroupDivider)

        composerGroupButton.title = ""
        composerGroupButton.pressedCornerRadius = 7
        composerGroupButton.pressScale = DotistButtonFeedback.defaultPressScale
        composerGroupButton.feedbackStyle = .none
        composerGroupButton.onHoverChange = { [weak self] hovering in
            self?.composerGroupLabel.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
        }
        composerGroupButton.addSubview(composerGroupLabel)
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

        composerFocusButton.title = ""
        composerFocusButton.pressedCornerRadius = 9
        composerFocusButton.pressScale = DotistButtonFeedback.defaultPressScale
        composerFocusButton.feedbackStyle = .none
        composerFocusButton.addSubview(composerFocusIcon)
        composerFocusButton.onHoverChange = { [weak self] hovering in
            guard let self else { return }
            self.composerFocusIcon.tintColor = (self.composerWillFocus || hovering) ? DotistDesign.accent : DotistDesign.muted
        }
        composerFocusButton.onAction = { [weak self] in
            guard let self else { return }
            self.composerWillFocus.toggle()
            self.composerFocused = true
            self.window?.makeFirstResponder(self.composerField)
            self.updateComposerBar()
        }
        composerFocusButton.setAccessibilityIdentifier("composer-focus")
        composerGlassHost.addSubview(composerFocusButton)

        composerDueButton.title = ""
        composerDueButton.pressedCornerRadius = 9
        composerDueButton.pressScale = DotistButtonFeedback.defaultPressScale
        composerDueButton.feedbackStyle = .none
        composerDueButton.addSubview(composerDueLabel)
        composerDueButton.addSubview(composerCalendarIcon)
        composerDueButton.onAction = { [weak self] in self?.toggleComposerDuePopover() }
        composerDueButton.setAccessibilityIdentifier("composer-due")
        composerGlassHost.addSubview(composerDueButton)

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
        let focusVisible = composerWillFocus || composerHovered || composerFocused
        let targetFocusAlpha: CGFloat = focusVisible ? 1 : 0
        composerFocusIcon.tintColor = (composerWillFocus || composerFocusButton.isHovered) ? DotistDesign.accent : DotistDesign.muted
        if abs(composerFocusIcon.alphaValue - targetFocusAlpha) > 0.01 {
            if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.15, timing: .easeOut) {
                    self.composerFocusIcon.animator().alphaValue = targetFocusAlpha
                }
            } else {
                composerFocusIcon.alphaValue = targetFocusAlpha
            }
        }
        let focusTip = model.text(composerWillFocus ? "取消当前聚焦" : "设为当前聚焦")
        composerFocusButton.toolTip = focusTip
        composerFocusButton.setAccessibilityLabel(focusTip)
        composerFocusButton.isEnabled = !composerComposing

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

        DotistMotion.disableActions {
            composerTopRule.frame = CGRect(x: 16, y: 0, width: max(0, w - 32), height: 0.5)
            composerTopRule.backgroundColor = NSColor.clear.cgColor
        }

        // Strict concentric geometry: window edge to visible glass is 2pt (`expandedOpticalClearance`),
        // so `x = 10` and `bottom = 10` yield an exact 8pt margin on left, right, and bottom (`18 - 8 = 10pt`).
        let dockInsetX: CGFloat = 10
        let dockBottom: CGFloat = 10
        let dockTop: CGFloat = 8
        let dockH: CGFloat = max(32, h - dockTop - dockBottom)
        let dockRect = CGRect(x: dockInsetX, y: dockTop, width: max(0, w - dockInsetX * 2), height: dockH)
        composerFocusGlass.frame = dockRect
        composerFocusGlass.updateAppearance()
        composerGlassHost.frame = composerFocusGlass.bounds

        let innerMinX: CGFloat = 11
        let innerMaxX = max(innerMinX, dockRect.width - 5)
        let innerW = innerMaxX - innerMinX
        let rowY = (dockH - ComposerMetrics.rowHeight) / 2

        let dueLabelW: CGFloat = composerDueLabel.isHidden ? 0 : ceil(composerDueLabel.intrinsicContentSize.width) + 4
        let dateW = dueLabelW + ComposerMetrics.rowHeight
        let focusW = ComposerMetrics.rowHeight
        let trailingW = focusW + dateW
        let rawGroupW = ceil(composerGroupLabel.intrinsicContentSize.width)
        let groupW = min(rawGroupW, max(0, innerW - trailingW - 76))

        composerGroupButton.frame = CGRect(x: innerMinX - 2, y: rowY, width: groupW + 4, height: ComposerMetrics.rowHeight)
        composerGroupLabel.frame = CGRect(x: 2, y: 0, width: groupW, height: ComposerMetrics.rowHeight)

        let dividerX = composerGroupButton.frame.maxX + 7
        DotistMotion.disableActions {
            composerGroupDivider.frame = CGRect(x: dividerX, y: (dockH - 14) / 2, width: 0.5, height: 14)
            composerGroupDivider.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.75, in: effectiveAppearance)
        }

        let inputX = dividerX + 9
        let inputW = max(0, innerMaxX - trailingW - inputX - 4)
        let inputAlignRect = CGRect(x: inputX, y: rowY, width: inputW, height: ComposerMetrics.rowHeight)
        composerField.frame = composerField.frame(forAlignmentRect: inputAlignRect)

        composerFocusButton.frame = CGRect(x: innerMaxX - trailingW, y: rowY, width: focusW, height: ComposerMetrics.rowHeight)
        composerFocusIcon.frame = composerFocusButton.bounds

        composerDueButton.frame = CGRect(x: innerMaxX - dateW, y: rowY, width: dateW, height: ComposerMetrics.rowHeight)
        if !composerDueLabel.isHidden {
            composerDueLabel.frame = CGRect(x: 0, y: 0, width: dueLabelW - 4, height: ComposerMetrics.rowHeight)
        }
        composerCalendarIcon.frame = CGRect(x: dateW - ComposerMetrics.rowHeight, y: 0, width: ComposerMetrics.rowHeight, height: ComposerMetrics.rowHeight)

        DotistMotion.disableActions {
            composerCueLayer.frame = composerFocusGlass.frame
            composerCueLayer.path = DotistContinuousPath.roundedRect(in: CGRect(origin: .zero, size: composerFocusGlass.frame.size).insetBy(dx: 0.5, dy: 0.5), cornerRadius: 9.5)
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
            color = DotistDesign.accent.withAlphaComponent(0.58)
        } else if composerFocused {
            color = DotistDesign.accent.withAlphaComponent(0.45)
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
        composerGroupButton.syncHoverFromPointer()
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
