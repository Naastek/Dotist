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
        composerFocusGlass.alphaValue = 1
        composerBarView.addSubview(composerFocusGlass)
        composerBarView.layer?.addSublayer(composerGroupDivider)

        composerGroupButton.title = ""
        composerGroupButton.pressScale = 0.96
        composerGroupButton.hoverBackground = nil
        composerGroupButton.pressedBackground = nil
        composerGroupButton.onHoverChange = { [weak self] hovering in
            self?.composerGroupLabel.tintColor = hovering ? DotistDesign.ink : DotistDesign.muted
            self?.composerGroupChevron.tintColor = hovering ? DotistDesign.ink : DotistDesign.faint
        }
        composerGroupButton.addSubview(composerGroupLabel)
        composerGroupButton.addSubview(composerGroupChevron)
        composerGroupButton.onAction = { [weak self] in self?.showComposerGroupMenu() }
        composerGroupButton.setAccessibilityIdentifier("composer-group")
        composerBarView.addSubview(composerGroupButton)

        composerField.delegate = self
        composerField.setAccessibilityIdentifier("composer-input")
        composerField.editorFocusChanged = { [weak self] in self?.syncComposerFieldFocus() }
        composerField.compositionChanged = { [weak self] composing in
            self?.composerComposing = composing
            self?.updateComposerBar()
        }
        composerBarView.addSubview(composerField)

        composerCueLayer.fillColor = NSColor.clear.cgColor
        composerCueLayer.lineWidth = 1
        composerCueLayer.strokeColor = NSColor.clear.cgColor
        composerBarView.layer?.addSublayer(composerCueLayer)

        composerDueButton.title = ""
        composerDueButton.addSubview(composerDueLabel)
        composerDueButton.addSubview(composerCalendarIcon)
        composerDueButton.onAction = { [weak self] in self?.toggleComposerDuePopover() }
        composerDueButton.setAccessibilityIdentifier("composer-due")
        composerBarView.addSubview(composerDueButton)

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

        // Toast pill
        toastContainer.wantsLayer = true
        toastContainer.isHidden = true
        toastGlass.cornerRadius = 18
        toastContainer.addSubview(toastGlass)
        toastContainer.addSubview(toastLabel)

        toastUndoButton.title = ""
        toastUndoLabel.autoresizingMask = [.width, .height]
        toastUndoButton.addSubview(toastUndoLabel)
        toastUndoButton.onAction = { [weak self] in self?.model.restore() }
        toastContainer.addSubview(toastUndoButton)

        toastCloseButton.title = ""
        let xIcon = OpticalSymbolView(name: "xmark", size: 11, color: DotistDesign.muted)
        xIcon.autoresizingMask = [.width, .height]
        toastCloseButton.addSubview(xIcon)
        toastCloseButton.onAction = { [weak self] in
            self?.undoToastVisible = false
            self?.updateToastVisibility()
        }
        toastContainer.addSubview(toastCloseButton)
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
        let dateLabel = shownDue.map(model.dueLabel) ?? (composerDate.selection == .cleared ? model.text("无日期") : nil)
        let dateHelp = shownDue.map {
            model.text("到期日：{date}").replacingOccurrences(of: "{date}", with: $0)
        } ?? model.text("设置到期日")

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

        let dueColor = shownDue == nil ? DotistDesign.muted : DotistDesign.accent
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

        let innerMinX: CGFloat = dockInset + 10
        let innerMaxX = max(innerMinX, dockRect.maxX - 4)
        let innerW = innerMaxX - innerMinX
        let rowY = (h - ComposerMetrics.rowHeight) / 2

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
            composerGroupDivider.frame = CGRect(x: dividerX, y: (h - 14) / 2, width: 0.5, height: 14)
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
                serif: true,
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
        if let existing = composerGroupMenu {
            existing.dismiss(animated: true)
            composerGroupMenu = nil
            return
        }
        let selectedID = dropGroupIDs.contains(category) ? category : DotistGroup.inboxID
        let items = dropGroupIDs.map { id in
            ComposerGroupMenuController.Item(id: id, title: model.composerGroupDisplayName(id), selected: id == selectedID)
        }
        let controller = ComposerGroupMenuController(
            header: model.text("分组"),
            items: items,
            manageTitle: model.text("管理分组…"),
            language: model.language,
            groupColor: model.themeColor(forGroup: state.groupID),
            appearance: effectiveAppearance,
            onSelect: { [weak self] id in
                guard let self else { return }
                self.category = id
                self.composerGroupMenu = nil
                self.updateComposerBar()
            },
            onManage: { [weak self] in
                guard let self else { return }
                self.composerGroupMenu = nil
                self.manageGroups = true
            },
            onDismiss: { [weak self] in
                self?.composerGroupMenu = nil
            }
        )
        composerGroupMenu = controller
        controller.show(relativeTo: composerGroupButton)
    }

    private func toggleComposerDuePopover() {
        let entry = resolvedComposer
        togglePopover(.composerDue, anchor: composerDueButton) { [weak self] pop in
            guard let self else { return nil }
            return RangeCalendarViewController(
                model: self.model,
                start: entry.day ?? "",
                end: entry.day ?? "",
                single: true,
                choose: { [weak self, weak pop] date, _ in
                    self?.setComposerDate(.selected(date))
                    pop?.close()
                },
                close: { [weak pop] in pop?.close() },
                clear: { [weak self, weak pop] in
                    self?.setComposerDate(.cleared)
                    pop?.close()
                }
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
        let h = CGFloat(suggestions.count * 28)
        let inputOrigin = convert(composerField.alignmentRect(forFrame: composerField.frame), from: composerBarView)
        let popupFrame = CGRect(x: inputOrigin.minX, y: composerAreaView.frame.minY - h - 6, width: max(140, inputOrigin.width), height: h)
        tagSuggestionsPopup.frame = popupFrame
        tagSuggestionsGlass.frame = tagSuggestionsPopup.bounds
        tagSuggestionsGlass.updateAppearance()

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
            lbl.frame = CGRect(x: 8, y: 0, width: max(0, popupFrame.width - 16), height: 28)
            btn.addSubview(lbl)
            btn.frame = CGRect(x: 0, y: CGFloat(index * 28), width: popupFrame.width, height: 28)
            btn.onAction = { [weak self] in
                guard let self else { return }
                self.selectedSuggestion = index
                _ = self.chooseSuggestion(force: true)
            }
            tagSuggestionsPopup.addSubview(btn)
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

    func updateToastVisibility() {
        let active = notice != nil || (undoToastVisible && model.undo != nil)
        toastTimer.setActive(active, every: 0.1)
        if !active {
            if !toastContainer.isHidden {
                toastVisibilityToken += 1
                let token = toastVisibilityToken
                if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                    DotistMotion.animate(duration: 0.15, timing: .easeOut, changes: {
                        self.toastContainer.animator().alphaValue = 0
                    }, completion: { [weak self] in
                        guard let self, self.toastVisibilityToken == token else { return }
                        self.toastContainer.isHidden = true
                    })
                } else {
                    toastContainer.alphaValue = 0
                    toastContainer.isHidden = true
                }
            }
            return
        }
        toastVisibilityToken += 1
        let wasFullyHidden = toastContainer.isHidden
        let wasHidden = wasFullyHidden || toastContainer.alphaValue < 0.99
        if wasFullyHidden && !DotistMotion.shouldReduceMotion && window?.isVisible == true {
            toastContainer.alphaValue = 0
        }
        toastContainer.isHidden = false
        if wasHidden {
            if !DotistMotion.shouldReduceMotion && window?.isVisible == true {
                DotistMotion.animate(duration: 0.15, timing: .easeOut) {
                    self.toastContainer.animator().alphaValue = 1
                }
            } else {
                toastContainer.alphaValue = 1
            }
        }

        if let notice {
            toastLabel.title = model.text(notice)
            toastLabel.language = model.language
            toastUndoButton.isHidden = true
            toastCloseButton.isHidden = true
        } else if let undo = model.undo {
            let fmt = undo.group ? "已删除分组「{title}」，任务已移至无分组" : "已删除「{title}」"
            toastLabel.title = model.text(fmt).replacingOccurrences(of: "{title}", with: undo.title)
            toastLabel.language = model.language
            toastUndoLabel.title = model.text("撤销")
            toastUndoLabel.language = model.language
            toastUndoButton.setAccessibilityLabel(model.text("撤销"))
            toastCloseButton.setAccessibilityLabel(model.text("关闭"))
            toastUndoButton.isHidden = false
            toastCloseButton.isHidden = false
        }
        layoutToastAndSuggestions()
    }

    func layoutToastAndSuggestions() {
        if !toastContainer.isHidden {
            let maxW = max(120, bounds.width - 32)
            let labelW = min(maxW - (toastUndoButton.isHidden ? 32 : 96), ceil(toastLabel.intrinsicContentSize.width))
            var totalW: CGFloat = 16 + labelW
            if !toastUndoButton.isHidden {
                let undoW = ceil(toastUndoLabel.intrinsicContentSize.width)
                totalW += 8 + undoW + 8 + 22 + 6
                toastLabel.frame = CGRect(x: 16, y: 0, width: labelW, height: 36)
                toastUndoButton.frame = CGRect(x: 16 + labelW + 8, y: 0, width: undoW, height: 36)
                toastCloseButton.frame = CGRect(x: 16 + labelW + 8 + undoW + 8, y: 7, width: 22, height: 22)
            } else {
                totalW += 16
                toastLabel.frame = CGRect(x: 16, y: 0, width: labelW, height: 36)
            }
            toastContainer.frame = CGRect(x: (bounds.width - totalW) / 2, y: composerAreaView.frame.minY - 48, width: totalW, height: 36)
            toastGlass.frame = toastContainer.bounds
            toastGlass.updateAppearance()
        }
        if !tagSuggestionsPopup.isHidden {
            updateTagSuggestionsPopup()
        }
    }

    func tickToasts() {
        let now = ProcessInfo.processInfo.systemUptime
        var changed = false
        if undoToastVisible && !undoToastLifetime.isVisible(at: now) {
            undoToastVisible = false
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
        let plan = state.planScope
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
            self.updateComposerBar()
        }, failed: { [weak self] in self?.composerSubmitting = false }) {
            _ = try $0.addTask(title: entry.title, category: selectedCategory, dueDate: entry.day, plan: plan)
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
        guard let title = TaskDraftFlow.titleToSave(rawTitle) else { clearInputs(); reloadListEntries(); return }
        let sessionToken = draftSessionToken
        savingGroupDraftSessionToken = sessionToken
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: nil, groupID: group.id, title: rawTitle, parentID: nil, plan: nil, height: 32)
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
            draftPlan = snapshot.plan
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
        let titleToSave = TaskDraftFlow.titleToSave(rawDraft)
        let parent = draftParentID
        let plan = draftPlan
        let savedHeight = draftHeight
        let task = model.tasks.first(where: { $0.id == anchorID })
        let sessionToken = draftSessionToken
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: anchorID, groupID: nil, title: rawDraft, parentID: parent, plan: plan, height: savedHeight)
        clearDraft()
        reloadListEntries()
        if let task, let titleToSave {
            model.change(sealHistory: sealHistory, completed: { [weak self] in
                self?.failedDraftRecoveryQueue.removeAll { $0.sessionToken == sessionToken }
            }, failed: { [weak self] in
                self?.preserveFailedDraft(snapshot)
            }) { store in
                let newTask = try store.addTask(title: titleToSave, category: task.category, parentId: parent,
                                                dueDate: plan == nil ? task.dueDate : nil, plan: plan)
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
        let titleToSave = TaskDraftFlow.titleToSave(rawTitle)
        let sessionToken = draftSessionToken
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: nil, groupID: groupID, title: rawTitle, parentID: nil, plan: nil, height: 32)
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
    func clearDraft() { draftAfterTaskID = nil; draftTitle = ""; draftParentID = nil; draftHeight = 32; draftPlan = nil }
    func clearInputs() {
        clearDraft(); clearEditing(); addingToGroup = nil; groupTitles.removeAll()
    }

    func startDraft(after task: DotistTask, asChild: Bool = false) {
        clearInputs()
        draftSessionToken &+= 1
        draftAfterTaskID = task.id
        draftParentID = asChild && model.depth(of: task) < 4 ? task.id : task.parentId
        draftPlan = state.planScope
        let depth = draftParentID.flatMap { id in model.tasks.first { $0.id == id } }.map { model.depth(of: $0) + 1 } ?? 0
        draftHeight = TaskRowMetrics.height(depth, titleHeight: 20)
        reloadListEntries()
    }

    func saveDraft(after task: DotistTask, continueEditing: Bool) {
        guard draftAfterTaskID == task.id, !draftSaving else { return }
        let rawDraft = draftTitle
        guard let title = TaskDraftFlow.titleToSave(rawDraft) else { clearDraft(); reloadListEntries(); return }
        let sessionToken = draftSessionToken
        savingDraftSessionToken = sessionToken
        let parent = draftParentID
        let plan = draftPlan
        let savedHeight = draftHeight
        let snapshot = FailedDraftSnapshot(sessionToken: sessionToken, anchorID: task.id, groupID: nil, title: rawDraft, parentID: parent, plan: plan, height: savedHeight)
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
                                            dueDate: plan == nil ? task.dueDate : nil, plan: plan)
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

    func beginEmptyStateInlineAdd(_ context: TaskEmptyState) {
        clearInputs()
        selection.update { $0.clear() }
        category = context.groupID
        composerDate.contextDay = context.dueDate
        emptyStateView.beginInlineAdd(animated: true)
    }

    func commitEmptyStateInlineTask(_ rawText: String, context: TaskEmptyState) {
        guard !composerSubmitting else { return }
        var entryDate = TaskEntryDate()
        entryDate.contextDay = context.dueDate
        let entry = entryDate.resolve(rawText)
        guard !entry.title.isEmpty else {
            emptyStateView.cancelInlineAdd(clearText: true, animated: false)
            return
        }
        let plan = state.planScope
        let targetCategory = dropGroupIDs.contains(context.groupID) ? context.groupID : DotistGroup.inboxID
        let targetDue = plan == nil ? entry.day : nil
        composerSubmitting = true
        model.change(completed: { [weak self] in
            guard let self else { return }
            self.composerSubmitting = false
            self.emptyStateView.cancelInlineAdd(clearText: true, animated: false)
            self.updateComposerBar()
        }, failed: { [weak self] in
            self?.composerSubmitting = false
        }) {
            _ = try $0.addTask(title: entry.title, category: targetCategory, dueDate: targetDue, plan: plan)
        }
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

/// Animated interactive Liquid Glass dropdown menu for choosing the composer group.
@MainActor
final class ComposerGroupMenuController {
    struct Item {
        let id: String
        let title: String
        let selected: Bool
    }

    private let panel: NSPanel
    private let glassView = TransientGlassView()
    private let contentView = FlippedView()
    private let onDismiss: () -> Void
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var keyMonitor: Any?
    private var dismissed = false
    private var rowButtons: [MenuRowButton] = []
    private var highlightedIndex: Int = -1

    init(
        header: String,
        items: [Item],
        manageTitle: String,
        language: String,
        groupColor: DotistGroupColor,
        appearance: NSAppearance,
        onSelect: @escaping (String) -> Void,
        onManage: @escaping () -> Void,
        onDismiss: @escaping () -> Void
    ) {
        self.onDismiss = onDismiss

        // Compute clean menu width from measured text
        let headerFont = DotistDesign.textFont(11, weight: .semibold, language: language)
        let itemFont = DotistDesign.nameFont(13, weight: .regular, language: language)
        let manageFont = DotistDesign.textFont(13, weight: .regular, language: language)
        var maxTextW = ceil((header as NSString).size(withAttributes: [.font: headerFont]).width) + 24
        for item in items {
            maxTextW = max(maxTextW, ceil((item.title as NSString).size(withAttributes: [.font: itemFont]).width) + 46)
        }
        maxTextW = max(maxTextW, ceil((manageTitle as NSString).size(withAttributes: [.font: manageFont]).width) + 46)
        let menuW = min(240, max(164, maxTextW + 16))

        let padY: CGFloat = 8
        let headerH: CGFloat = 22
        let rowH: CGFloat = 28
        let sepH: CGFloat = 11
        let totalH = padY + headerH + CGFloat(items.count) * rowH + sepH + rowH + padY

        panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: menuW, height: totalH),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.appearance = appearance
        panel.collectionBehavior = [.transient, .ignoresCycle, .fullScreenDisallowsTiling]

        glassView.frame = NSRect(x: 0, y: 0, width: menuW, height: totalH)
        glassView.cornerRadius = 14
        glassView.groupColor = groupColor
        glassView.interactive = true
        glassView.showsSpecularRim = false
        glassView.embeddedContentView = contentView
        glassView.updateAppearance()
        panel.contentView = glassView

        contentView.frame = glassView.bounds

        var y: CGFloat = padY
        let headerLbl = OpticalTextView(title: header, size: 11, weight: .semibold, language: language, color: DotistDesign.faint)
        headerLbl.frame = CGRect(x: 27, y: y, width: menuW - 36, height: headerH)
        contentView.addSubview(headerLbl)
        y += headerH

        for (idx, item) in items.enumerated() {
            let row = MenuRowButton(
                title: item.title,
                serif: true,
                selected: item.selected,
                language: language
            )
            row.frame = CGRect(x: 5, y: y, width: menuW - 10, height: rowH)
            row.onHover = { [weak self] hovering in
                if hovering { self?.setHighlighted(idx) }
            }
            row.onTrigger = { [weak self] in
                self?.dismiss(animated: false, notify: false)
                onSelect(item.id)
            }
            contentView.addSubview(row)
            rowButtons.append(row)
            y += rowH
        }

        let sep = CALayer()
        sep.frame = CGRect(x: 13, y: y + 5, width: menuW - 26, height: 0.5)
        sep.backgroundColor = DotistDesign.resolve(DotistDesign.rule, opacity: 0.5, in: appearance)
        contentView.layer?.addSublayer(sep)
        y += sepH

        let manageRow = MenuRowButton(
            title: manageTitle,
            serif: false,
            selected: false,
            language: language
        )
        let manageIndex = rowButtons.count
        manageRow.frame = CGRect(x: 5, y: y, width: menuW - 10, height: rowH)
        manageRow.onHover = { [weak self] hovering in
            if hovering { self?.setHighlighted(manageIndex) }
        }
        manageRow.onTrigger = { [weak self] in
            self?.dismiss(animated: false, notify: false)
            onManage()
        }
        contentView.addSubview(manageRow)
        rowButtons.append(manageRow)
    }

    deinit {
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
    }

    func show(relativeTo anchor: NSView) {
        guard let parentWindow = anchor.window else { return }
        let rectInWindow = anchor.convert(anchor.bounds, to: nil)
        let rectOnScreen = parentWindow.convertToScreen(rectInWindow)
        let size = panel.frame.size
        let screenFrame = (parentWindow.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)

        let x = min(max(screenFrame.minX + 8, rectOnScreen.minX - 6), screenFrame.maxX - size.width - 8)
        // Prefer opening downwards like macOS Menu; flip upward if clipped by bottom of screen.
        let belowY = rectOnScreen.minY - size.height - 8
        let opensDown = belowY >= screenFrame.minY + 8
        let targetY = opensDown ? belowY : min(screenFrame.maxY - size.height - 8, rectOnScreen.maxY + 8)
        let targetFrame = NSRect(x: x, y: targetY, width: size.width, height: size.height)

        panel.level = NSWindow.Level(rawValue: parentWindow.level.rawValue + 1)
        installMonitors()

        if DotistMotion.shouldReduceMotion {
            panel.setFrame(targetFrame, display: true)
            panel.alphaValue = 1
            panel.orderFront(nil)
        } else {
            let startY = opensDown ? targetY + 6 : targetY - 6
            panel.setFrame(NSRect(x: x, y: startY, width: size.width, height: size.height), display: true)
            panel.alphaValue = 0
            // Origin-aware scale from trigger corner (emil-design-eng: never scale(0), anchor at trigger)
            let originX: CGFloat = 18
            let originY: CGFloat = opensDown ? size.height : 0
            let startScale: CGFloat = 0.95
            var startTransform = CATransform3DIdentity
            startTransform = CATransform3DTranslate(startTransform, originX, originY, 0)
            startTransform = CATransform3DScale(startTransform, startScale, startScale, 1)
            startTransform = CATransform3DTranslate(startTransform, -originX, -originY, 0)
            DotistMotion.disableActions {
                glassView.layer?.transform = startTransform
            }
            panel.orderFront(nil)
            NSAnimationContext.runAnimationGroup { ctx in
                ctx.duration = 0.165
                ctx.timingFunction = DotistMotion.snappyEaseOut
                panel.animator().alphaValue = 1
                panel.animator().setFrame(targetFrame, display: true)
                if let layer = glassView.layer {
                    let anim = CABasicAnimation(keyPath: "transform")
                    anim.fromValue = startTransform
                    anim.toValue = CATransform3DIdentity
                    anim.duration = 0.165
                    anim.timingFunction = DotistMotion.snappyEaseOut
                    layer.transform = CATransform3DIdentity
                    layer.add(anim, forKey: "menuOriginScale")
                }
            }
        }
    }

    func dismiss(animated: Bool, notify: Bool = true) {
        guard !dismissed else { return }
        dismissed = true
        removeMonitors()
        if notify { onDismiss() }
        if animated && !DotistMotion.shouldReduceMotion && panel.isVisible {
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.11
                ctx.timingFunction = DotistMotion.snappyEaseOut
                self.panel.animator().alphaValue = 0
            }, completionHandler: { [weak panel] in
                MainActor.assumeIsolated { panel?.orderOut(nil) }
            })
        } else {
            panel.orderOut(nil)
        }
    }

    private func setHighlighted(_ index: Int) {
        highlightedIndex = index
        for (idx, row) in rowButtons.enumerated() {
            row.setHighlighted(idx == index)
        }
    }

    private func installMonitors() {
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            guard let self else { return event }
            if event.window !== self.panel {
                self.dismiss(animated: true)
            }
            return event
        }
        globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
            Task { @MainActor in self?.dismiss(animated: true) }
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, !self.dismissed else { return event }
            switch event.keyCode {
            case 53: // Esc
                self.dismiss(animated: true)
                return nil
            case 125: // Down
                let next = self.highlightedIndex < 0 ? 0 : (self.highlightedIndex + 1) % self.rowButtons.count
                self.setHighlighted(next)
                return nil
            case 126: // Up
                let prev = self.highlightedIndex <= 0 ? self.rowButtons.count - 1 : self.highlightedIndex - 1
                self.setHighlighted(prev)
                return nil
            case 36, 76: // Return
                if self.rowButtons.indices.contains(self.highlightedIndex) {
                    self.rowButtons[self.highlightedIndex].trigger()
                    return nil
                }
                return event
            default:
                return event
            }
        }
    }

    private func removeMonitors() {
        if let localMonitor { NSEvent.removeMonitor(localMonitor); self.localMonitor = nil }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor); self.globalMonitor = nil }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor); self.keyMonitor = nil }
    }

    private final class MenuRowButton: FlippedView {
        var onHover: ((Bool) -> Void)?
        var onTrigger: (() -> Void)?
        private let bgLayer = CALayer()
        private let checkView: OpticalSymbolView?
        private let titleView: OpticalTextView
        private var trackingArea: NSTrackingArea?
        private var highlighted = false

        init(title: String, serif: Bool, selected: Bool, language: String) {
            self.titleView = OpticalTextView(title: title, size: 13, weight: selected ? .medium : .regular, serif: serif, language: language, color: DotistDesign.ink)
            self.checkView = selected ? OpticalSymbolView(name: "checkmark", size: 10.5, weight: .semibold, color: DotistDesign.accent) : nil
            super.init(frame: .zero)
            wantsLayer = true
            bgLayer.cornerRadius = 9
            bgLayer.cornerCurve = .continuous
            bgLayer.backgroundColor = NSColor.clear.cgColor
            layer?.addSublayer(bgLayer)

            if let checkView { addSubview(checkView) }
            addSubview(titleView)
        }

        required init?(coder: NSCoder) { nil }
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let trackingArea { removeTrackingArea(trackingArea) }
            let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
            addTrackingArea(area)
            trackingArea = area
        }

        override func mouseEntered(with event: NSEvent) { onHover?(true) }
        override func mouseExited(with event: NSEvent) {
            setHighlighted(false)
            onHover?(false)
        }
        override func mouseDown(with event: NSEvent) {
            alphaValue = 0.72
        }
        override func mouseUp(with event: NSEvent) {
            alphaValue = 1
            if bounds.contains(convert(event.locationInWindow, from: nil)) {
                trigger()
            }
        }

        func trigger() { onTrigger?() }

        func setHighlighted(_ on: Bool) {
            guard highlighted != on else { return }
            highlighted = on
            let color = on ? DotistDesign.resolve(DotistDesign.rule, opacity: 0.75, in: effectiveAppearance) : NSColor.clear.cgColor
            if DotistMotion.shouldReduceMotion {
                DotistMotion.disableActions { bgLayer.backgroundColor = color }
            } else {
                CATransaction.begin()
                CATransaction.setAnimationDuration(0.12)
                CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
                bgLayer.backgroundColor = color
                CATransaction.commit()
            }
        }

        override func layout() {
            super.layout()
            DotistMotion.disableActions { bgLayer.frame = bounds }
            checkView?.frame = CGRect(x: 6, y: 0, width: 16, height: bounds.height)
            titleView.frame = CGRect(x: 24, y: 0, width: max(0, bounds.width - 30), height: bounds.height)
        }
    }
}
