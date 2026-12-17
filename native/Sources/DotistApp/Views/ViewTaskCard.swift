import AppKit
import DotistCore
import QuartzCore

@MainActor
class ViewReorderDropZoneView: FlippedView {
    let model: AppModel
    let task: DotistTask
    let scope: String
    let grouped: Bool

    private let indicatorLayer = CALayer()
    private var showingIndicator = false
    private var indicatorAfter = false

    init(model: AppModel, task: DotistTask, scope: String, grouped: Bool) {
        self.model = model
        self.task = task
        self.scope = scope
        self.grouped = grouped
        super.init(frame: .zero)
        wantsLayer = true
        indicatorLayer.isHidden = true
        layer?.addSublayer(indicatorLayer)
        registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) { nil }

    private var reorderAllowed: Bool {
        guard let source = model.tasks.first(where: { $0.id == model.dragId }), source.id != task.id else { return false }
        if scope == "board" { return source.status == task.status }
        if scope == "date" { return source.dueDate == task.dueDate }
        guard source.parentId == nil && task.parentId == nil else { return false }
        if grouped && source.category != task.category { return false }
        return scope == "scheduled"
            ? (source.startDate != nil || source.dueDate != nil)
            : (source.startDate == nil && source.dueDate == nil)
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard reorderAllowed else { return [] }
        updateIndicator(sender)
        return .move
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard reorderAllowed else { hideIndicator(); return [] }
        updateIndicator(sender)
        return .move
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        hideIndicator()
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard reorderAllowed, let id = model.dragId else { hideIndicator(); return false }
        let local = convert(sender.draggingLocation, from: nil)
        let after = local.y >= bounds.height / 2
        hideIndicator()
        model.endDrag()
        model.reorder(id, relativeTo: task.id, after: after, allTasks: true)
        return true
    }

    private func updateIndicator(_ sender: NSDraggingInfo) {
        let local = convert(sender.draggingLocation, from: nil)
        indicatorAfter = local.y >= bounds.height / 2
        showingIndicator = true
        layoutIndicator()
    }

    private func hideIndicator() {
        showingIndicator = false
        DotistMotion.disableActions { indicatorLayer.isHidden = true }
    }

    override func layout() {
        super.layout()
        layoutIndicator()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        layoutIndicator()
    }

    private func layoutIndicator() {
        DotistMotion.disableActions {
            indicatorLayer.isHidden = !showingIndicator
            indicatorLayer.backgroundColor = DotistDesign.resolve(DotistDesign.accent, in: effectiveAppearance)
            let y: CGFloat = indicatorAfter ? max(0, bounds.height - 2) : 0
            indicatorLayer.frame = CGRect(x: 4, y: y, width: max(0, bounds.width - 8), height: 2)
        }
    }
}

@MainActor
final class ViewTaskCardView: ViewReorderDropZoneView {
    private let previousID: String?
    private let nextID: String?
    private let compact: Bool
    private let calendarColumn: Bool
    private let adjustmentButton = DotistPlainButton()
    private let adjustmentSymbol = OpticalSymbolView()
    private var tracking: NSTrackingArea?
    private var hovered = false

    var onPresentAdjustments: ((NSView, DotistTask, String?, String?) -> Void)?

    init(
        model: AppModel,
        task: DotistTask,
        previous: String?,
        next: String?,
        scope: String,
        width: CGFloat,
        compact: Bool = false,
        calendarColumn: Bool = false,
        grouped: Bool = false
    ) {
        self.previousID = previous
        self.nextID = next
        self.compact = compact
        self.calendarColumn = calendarColumn
        super.init(model: model, task: task, scope: scope, grouped: grouped)

        buildLayout(width: width)
        updateSurface()
    }

    required init?(coder: NSCoder) { nil }
    override var acceptsFirstResponder: Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        updateSurface(animated: true)
        updateAdjustmentTint()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateSurface(animated: true)
        updateAdjustmentTint()
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.contains(.option) {
            if event.keyCode == 126, let previousID {
                model.reorder(task.id, relativeTo: previousID, after: false, allTasks: true)
                return
            }
            if event.keyCode == 125, let nextID {
                model.reorder(task.id, relativeTo: nextID, after: true, allTasks: true)
                return
            }
        }
        super.keyDown(with: event)
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let menu = NSMenu()
        let adjust = NSMenuItem(title: model.text("调整任务"), action: #selector(openAdjustments), keyEquivalent: "")
        adjust.target = self
        menu.addItem(adjust)

        let up = NSMenuItem(title: model.text("上移"), action: #selector(reorderMoveUp), keyEquivalent: "")
        up.target = self
        up.isEnabled = previousID != nil
        menu.addItem(up)

        let down = NSMenuItem(title: model.text("下移"), action: #selector(reorderMoveDown), keyEquivalent: "")
        down.target = self
        down.isEnabled = nextID != nil
        menu.addItem(down)
        return menu
    }

    @objc private func openAdjustments() {
        onPresentAdjustments?(adjustmentButton, task, previousID, nextID)
    }

    @objc private func reorderMoveUp() {
        if let previousID { model.reorder(task.id, relativeTo: previousID, after: false, allTasks: true) }
    }

    @objc private func reorderMoveDown() {
        if let nextID { model.reorder(task.id, relativeTo: nextID, after: true, allTasks: true) }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSurface()
        updateAdjustmentTint()
    }

    private func updateSurface(animated: Bool = false) {
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let bgColor: CGColor
        let borderColor: CGColor
        let borderWidth: CGFloat
        if compact {
            bgColor = NSColor.clear.cgColor
            borderColor = NSColor.clear.cgColor
            borderWidth = 0
        } else if calendarColumn {
            bgColor = DotistDesign.resolve(DotistDesign.muted, opacity: hovered ? 0.13 : 0.08, in: effectiveAppearance)
            borderColor = NSColor.white.withAlphaComponent(isDark ? (hovered ? 0.14 : 0.08) : (hovered ? 0.55 : 0.35)).cgColor
            borderWidth = 0.5
        } else {
            bgColor = DotistDesign.resolve(DotistDesign.surface, opacity: hovered ? 1.0 : 0.88, in: effectiveAppearance)
            borderColor = NSColor.white.withAlphaComponent(isDark ? (hovered ? 0.18 : 0.10) : (hovered ? 0.65 : 0.42)).cgColor
            borderWidth = 0.5
        }
        let apply = {
            self.layer?.cornerRadius = self.calendarColumn ? 6 : 8
            self.layer?.cornerCurve = .continuous
            self.layer?.backgroundColor = bgColor
            self.layer?.borderWidth = borderWidth
            self.layer?.borderColor = borderColor
        }
        if animated && !DotistMotion.shouldReduceMotion {
            CATransaction.begin()
            CATransaction.setAnimationDuration(0.14)
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeOut))
            apply()
            CATransaction.commit()
        } else {
            DotistMotion.disableActions(apply)
        }
    }

    private func updateAdjustmentTint() {
        adjustmentSymbol.configure(name: "ellipsis", size: 12, weight: .medium, color: hovered ? DotistDesign.ink : DotistDesign.faint)
    }

    private func buildLayout(width: CGFloat) {
        adjustmentButton.onAction = { [weak self] in self?.openAdjustments() }
        adjustmentButton.toolTip = model.text("调整任务")
        adjustmentButton.setAccessibilityLabel(model.text("调整任务") + " " + task.title)
        adjustmentSymbol.configure(name: "ellipsis", size: 12, weight: .medium, color: DotistDesign.faint)
        adjustmentSymbol.frame = CGRect(x: 3, y: 3, width: 12, height: 12)
        adjustmentButton.addSubview(adjustmentSymbol)

        if compact {
            adjustmentButton.frame = CGRect(x: max(0, width - 18), y: 2, width: 18, height: 18)
            addSubview(adjustmentButton)
            frame = CGRect(x: 0, y: 0, width: width, height: 22)
            return
        }

        let pad: CGFloat = calendarColumn ? 6 : 12
        let innerW = max(20, width - pad * 2)
        var y = pad

        if calendarColumn {
            let titleLbl = NSTextField(wrappingLabelWithString: task.title)
            titleLbl.font = DotistDesign.textFont(12, language: model.language)
            titleLbl.textColor = task.completed ? DotistDesign.faint : DotistDesign.ink
            titleLbl.maximumNumberOfLines = 4
            titleLbl.preferredMaxLayoutWidth = innerW
            let tSize = titleLbl.sizeThatFits(NSSize(width: innerW, height: .greatestFiniteMagnitude))
            titleLbl.frame = CGRect(x: pad, y: y, width: innerW, height: ceil(tSize.height))
            addSubview(titleLbl)

            let drag = TaskDragSourceView(id: task.id, title: task.title, font: DotistDesign.nativeFont(12, language: model.language))
            drag.frame = titleLbl.frame
            drag.click = { [weak self] in self?.openAdjustments() }
            let dragModel = model
            let dragTaskID = task.id
            let dragScope = scope
            drag.begin = { [weak dragModel] in dragModel?.beginDrag(dragTaskID, scope: dragScope) }
            drag.finish = { [weak dragModel] in dragModel?.endDrag() }
            drag.setAccessibilityElement(false)
            addSubview(drag)
            y += titleLbl.frame.height + 6

            let checkSize: CGFloat = 14
            let checkBtn = makeCheckButton(diameter: checkSize, glyphSize: 8)
            checkBtn.frame = CGRect(x: pad, y: y + 2, width: checkSize, height: checkSize)
            addSubview(checkBtn)

            let metaX = pad + checkSize + 4
            let metaW = max(10, innerW - checkSize - 26)
            var metaY = y
            let gName = OpticalTextView()
            gName.configure(title: model.group(for: task)?.name ?? "", size: 10, weight: .regular, serif: false, language: model.language, color: DotistDesign.muted)
            let gnSize = gName.intrinsicContentSize
            gName.frame = CGRect(x: metaX, y: metaY, width: min(metaW, ceil(gnSize.width)), height: ceil(gnSize.height))
            addSubview(gName)
            metaY += ceil(gnSize.height) + 2

            if task.parentId != nil {
                let subLbl = NSTextField(labelWithString: model.text("子任务"))
                subLbl.font = DotistDesign.textFont(10, language: model.language)
                subLbl.textColor = DotistDesign.muted
                subLbl.frame = CGRect(x: metaX, y: metaY, width: metaW, height: 13)
                addSubview(subLbl)
                metaY += 14
            }

            let rowH = max(18, metaY - y)
            adjustmentButton.frame = CGRect(x: width - pad - 18, y: y + (rowH - 18) / 2, width: 18, height: 18)
            addSubview(adjustmentButton)
            y += rowH

            if task.dueDate.map({ $0 < Date().dotistDay }) == true && !task.completed {
                y += 4
                let overdue = NSTextField(labelWithString: model.text("已逾期"))
                overdue.font = DotistDesign.textFont(10, language: model.language)
                overdue.textColor = DotistDesign.danger
                overdue.frame = CGRect(x: pad, y: y, width: innerW, height: 13)
                addSubview(overdue)
                y += 13
            }

            frame = CGRect(x: 0, y: 0, width: width, height: y + pad)
            return
        }

        // Standard card (Agenda / Board / Unscheduled)
        let checkSize: CGFloat = 18
        let checkBtn = makeCheckButton(diameter: checkSize, glyphSize: 10)
        checkBtn.frame = CGRect(x: pad, y: y + 1, width: checkSize, height: checkSize)
        addSubview(checkBtn)

        let titleX = pad + checkSize + 7
        let titleW = max(20, innerW - checkSize - 7 - 18 - 7)
        let titleLbl = NSTextField(labelWithString: task.title)
        titleLbl.font = DotistDesign.textFont(14, language: model.language)
        titleLbl.textColor = task.completed ? DotistDesign.faint : DotistDesign.ink
        titleLbl.lineBreakMode = .byTruncatingTail
        titleLbl.frame = CGRect(x: titleX, y: y, width: titleW, height: 20)
        addSubview(titleLbl)

        let drag = TaskDragSourceView(id: task.id, title: task.title, font: DotistDesign.nativeFont(14, language: model.language))
        drag.frame = titleLbl.frame
        let dragModel = model
        let dragTaskID = task.id
        let dragScope = scope
        drag.begin = { [weak dragModel] in dragModel?.beginDrag(dragTaskID, scope: dragScope) }
        drag.finish = { [weak dragModel] in dragModel?.endDrag() }
        drag.setAccessibilityElement(false)
        addSubview(drag)

        adjustmentButton.frame = CGRect(x: width - pad - 18, y: y + 1, width: 18, height: 18)
        addSubview(adjustmentButton)
        y += 28

        let gName = OpticalTextView()
        gName.configure(title: model.group(for: task)?.name ?? "", size: 11, weight: .regular, serif: false, language: model.language, color: DotistDesign.muted)
        let gnSize = gName.intrinsicContentSize
        gName.frame = CGRect(x: pad, y: y, width: min(innerW, ceil(gnSize.width)), height: ceil(gnSize.height))
        addSubview(gName)
        y += ceil(gnSize.height) + 3

        if task.parentId != nil {
            let sub = makeMetaLabel(model.text("子任务"), color: DotistDesign.muted)
            sub.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
            addSubview(sub)
            y += 19
        }
        if let due = task.dueDate {
            let dueLbl = makeMetaLabel(due, color: DotistDesign.muted)
            dueLbl.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
            addSubview(dueLbl)
            y += 19
        }
        if task.dueDate.map({ $0 < Date().dotistDay }) == true && !task.completed {
            let overdue = makeMetaLabel(model.text("已逾期"), color: DotistDesign.danger)
            overdue.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
            addSubview(overdue)
            y += 19
        }
        if scope == "board" {
            let children = model.children(of: task)
            if !children.isEmpty {
                let text = model.text("子任务 {done}/{total}")
                    .replacingOccurrences(of: "{done}", with: "\(children.filter(\.completed).count)")
                    .replacingOccurrences(of: "{total}", with: "\(children.count)")
                let childLbl = makeMetaLabel(text, color: DotistDesign.muted)
                childLbl.frame = CGRect(x: pad, y: y, width: innerW, height: 16)
                addSubview(childLbl)
                y += 19
            }
        }

        frame = CGRect(x: 0, y: 0, width: width, height: y + pad - 3)
    }

    private func makeMetaLabel(_ text: String, color: NSColor) -> NSTextField {
        let lbl = NSTextField(labelWithString: text)
        lbl.font = DotistDesign.textFont(12, language: model.language)
        lbl.textColor = color
        lbl.lineBreakMode = .byTruncatingTail
        return lbl
    }

    private func makeCheckButton(diameter: CGFloat, glyphSize: CGFloat) -> DotistPlainButton {
        let btn = DotistPlainButton()
        btn.onAction = { [weak self] in
            guard let self else { return }
            self.model.complete(self.task)
        }
        btn.setAccessibilityLabel(
            model.text(task.completed ? "恢复 {title}" : "完成 {title}")
                .replacingOccurrences(of: "{title}", with: task.title)
        )
        let circle = CheckCircleView(completed: task.completed, glyphSize: glyphSize)
        circle.frame = CGRect(x: 0, y: 0, width: diameter, height: diameter)
        btn.addSubview(circle)
        return btn
    }
}

private final class CheckCircleView: NSView {
    private let completed: Bool
    private let glyphSize: CGFloat

    init(completed: Bool, glyphSize: CGFloat) {
        self.completed = completed
        self.glyphSize = glyphSize
        super.init(frame: .zero)
    }

    required init?(coder: NSCoder) { nil }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let inset: CGFloat = 1
        let circleRect = bounds.insetBy(dx: inset, dy: inset)
        let path = NSBezierPath(ovalIn: circleRect)
        path.lineWidth = 1.5
        if completed {
            DotistDesign.accent.setFill()
            path.fill()
            DotistDesign.accent.setStroke()
            path.stroke()
            let cfg = NSImage.SymbolConfiguration(pointSize: glyphSize, weight: .bold)
                .applying(.init(paletteColors: [.white]))
            if let img = NSImage(systemSymbolName: "checkmark", accessibilityDescription: nil)?
                .withSymbolConfiguration(cfg) {
                let sz = img.size
                img.draw(in: NSRect(x: (bounds.width - sz.width) / 2, y: (bounds.height - sz.height) / 2, width: sz.width, height: sz.height))
            }
        } else {
            DotistDesign.faint.setStroke()
            path.stroke()
        }
    }
}
