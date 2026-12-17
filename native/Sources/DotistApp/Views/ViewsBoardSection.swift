import AppKit
import DotistCore

extension ViewsWindowView {
    func buildBoardView(width: CGFloat, narrow: Bool) -> NSView {
        let root = FlippedView()
        var y: CGFloat = 0

        let hint = makeLabel(model.text("拖动任务更改状态；也可在「调整任务」中更改状态或上下排序。"), size: 12, color: DotistDesign.muted)
        hint.frame = CGRect(x: 0, y: y, width: width, height: ceil(hint.intrinsicContentSize.height))
        root.addSubview(hint)
        y += hint.frame.height + 20

        let spacing: CGFloat = narrow ? 12 : 20
        let colW = (width - spacing * 2) / 3
        let specs: [(TaskStatus, String, String)] = [
            (.todo, "待办", "square"),
            (.doing, "进行中", "rectangle.fill"),
            (.done, "完成", "checkmark"),
        ]

        var maxH: CGFloat = 400
        var columns: [BoardDropColumnView] = []
        for (i, spec) in specs.enumerated() {
            let col = buildBoardColumn(status: spec.0, label: spec.1, symbol: spec.2, width: colW)
            col.frame.origin = CGPoint(x: CGFloat(i) * (colW + spacing), y: y)
            root.addSubview(col)
            columns.append(col)
            maxH = max(maxH, col.frame.height)
        }
        for col in columns {
            col.frame.size.height = maxH
        }

        root.frame = CGRect(x: 0, y: 0, width: width, height: y + maxH)
        return root
    }

    private func buildBoardColumn(status: TaskStatus, label: String, symbol: String, width: CGFloat) -> BoardDropColumnView {
        let values = model.ordered(model.tasks.filter { $0.parentId == nil && $0.status == status })
        let col = BoardDropColumnView(model: model, status: status)
        let pad: CGFloat = 12
        let innerW = max(120, width - pad * 2)

        let laneGlass = TransientGlassView()
        laneGlass.cornerRadius = 12
        laneGlass.autoresizingMask = [.width, .height]
        col.addSubview(laneGlass)

        let sym = OpticalSymbolView()
        sym.configure(name: symbol, size: 11, weight: .regular, color: status == .doing ? DotistDesign.accent : DotistDesign.muted)
        sym.frame = CGRect(x: pad, y: pad + 5, width: 14, height: 16)
        col.addSubview(sym)

        let title = OpticalTextView()
        title.configure(title: model.text(label), size: 15, weight: .semibold, serif: false, language: model.language, color: DotistDesign.ink)
        let titleSize = title.intrinsicContentSize
        title.frame = CGRect(x: pad + 20, y: pad, width: ceil(titleSize.width), height: ceil(titleSize.height))
        col.addSubview(title)

        let count = OpticalTextView()
        count.configure(title: "\(values.count)", size: 12, weight: .medium, serif: false, language: model.language, color: DotistDesign.muted)
        let countSize = count.intrinsicContentSize
        count.frame = CGRect(x: width - pad - ceil(countSize.width), y: pad + 4, width: ceil(countSize.width), height: ceil(countSize.height))
        col.addSubview(count)

        let headerH = pad + max(24, ceil(titleSize.height)) + 10
        let rule = RuleLineView(alpha: 0.65)
        rule.frame = CGRect(x: pad, y: headerH - 0.5, width: innerW, height: 0.5)
        col.addSubview(rule)

        var y = headerH + 10
        if values.isEmpty {
            let empty = makeLabel(model.text("暂无任务"), size: 12, color: DotistDesign.muted)
            empty.alignment = .center
            let bandH: CGFloat = 64
            empty.frame = CGRect(x: pad, y: y + (bandH - 18) / 2, width: innerW, height: 18)
            col.addSubview(empty)
            y += bandH
        }
        for (idx, task) in values.enumerated() {
            let card = makeTaskCard(
                task: task,
                previous: idx > 0 ? values[idx - 1].id : nil,
                next: idx + 1 < values.count ? values[idx + 1].id : nil,
                scope: "board",
                width: innerW
            )
            card.frame.origin = CGPoint(x: pad, y: y)
            col.addSubview(card)
            y += card.frame.height + 8
        }

        col.frame = CGRect(x: 0, y: 0, width: width, height: max(400, y + pad))
        laneGlass.frame = col.bounds
        laneGlass.updateAppearance()
        return col
    }
}

@MainActor
private final class BoardDropColumnView: FlippedView {
    private let model: AppModel
    private let status: TaskStatus

    init(model: AppModel, status: TaskStatus) {
        self.model = model
        self.status = status
        super.init(frame: .zero)
        registerForDraggedTypes([.string])
    }

    required init?(coder: NSCoder) { nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        model.dragId != nil ? .move : []
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let id = model.dragId, let task = model.tasks.first(where: { $0.id == id }) else { return false }
        let targetStatus = status
        model.endDrag()
        if task.status == targetStatus { return true }
        model.change { _ = try $0.patchTask(id: id, status: targetStatus) }
        return true
    }
}
