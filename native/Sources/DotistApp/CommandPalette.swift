import AppKit
import Combine
import DotistCore
import QuartzCore

enum CommandPaletteVisibility {
    enum Action { case show, hide }
    static func action(isVisible: Bool) -> Action { isVisible ? .hide : .show }
}

/// The palette is a resizable overlay, so its height is derived from the same
/// values that lay it out: a search field, section headers, single-line rows and
/// a footer. Few results produce a short panel instead of a mostly empty one.
enum PaletteMetrics {
    static let width: CGFloat = 640
    static let searchRow: CGFloat = 52
    static let footer: CGFloat = 0
    static let row: CGFloat = 38
    static let headerTop: CGFloat = 18
    static let headerLine: CGFloat = 14
    static let headerBottom: CGFloat = 4
    static let listBottom: CGFloat = 10
    static let emptyContent: CGFloat = 128
    static let maxHeight: CGFloat = 520

    static func height(sectionCounts: [Int]) -> CGFloat {
        guard !sectionCounts.isEmpty else { return searchRow + emptyContent + footer }
        let list = sectionCounts.reduce(CGFloat.zero) { total, count in
            total + headerTop + headerLine + headerBottom + CGFloat(count) * row
        }
        return min(maxHeight, searchRow + list + listBottom + footer)
    }
}

enum PaletteItem: Identifiable {
    case task(DotistTask), group(DotistGroup), views
    var id: String {
        switch self {
        case .task(let task): return "task:" + task.id
        case .group(let group): return "group:" + group.id
        case .views: return "views"
        }
    }
}

struct CommandPaletteSections: Identifiable {
    let title: String
    let items: [PaletteItem]
    var id: String { title }
    static func build(query raw: String, tasks: [DotistTask], groups: [DotistGroup], viewsTitle: String) -> [CommandPaletteSections] {
        let query = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let matchingTasks = tasks.filter { query.isEmpty ? !$0.completed : $0.title.localizedCaseInsensitiveContains(query) }
        let matchingGroups = groups.filter { query.isEmpty || $0.name.localizedCaseInsensitiveContains(query) }
        let sections = [
            CommandPaletteSections(title: "任务", items: Array(matchingTasks.prefix(query.isEmpty ? 6 : 30)).map(PaletteItem.task)),
            CommandPaletteSections(title: "分组", items: Array(matchingGroups.prefix(query.isEmpty ? 6 : 30)).map(PaletteItem.group)),
            CommandPaletteSections(title: "视图", items: query.isEmpty || viewsTitle.localizedCaseInsensitiveContains(query) ? [.views] : [])
        ]
        return sections.filter { !$0.items.isEmpty }
    }
}

/// Pure AppKit command palette with Liquid Glass backdrop, NSTableView cell reuse,
/// keyboard navigation, and hover selection without filled selection plates.
@MainActor
final class CommandPaletteView: FlippedView, NSTableViewDataSource, NSTableViewDelegate {
    private enum Entry {
        case header(String)
        case item(PaletteItem)
        case spacer
    }

    let model: AppModel
    private let close: () -> Void
    private let reveal: (DotistTask) -> Void
    private let revealGroup: (DotistGroup) -> Void
    private let showViews: () -> Void
    private let resize: (CGFloat) -> Void

    private let surfaceView = FloatingSurfaceView()
    private let dragHandle = WindowDragHandleView()
    private let searchRow: SearchRowView
    private let dividerLayer = CALayer()
    private let emptyLabel = NSTextField(labelWithString: "")
    private let scrollView = NSScrollView()
    private let tableView = CommandPaletteTableView()

    private var query = ""
    private var sections: [CommandPaletteSections] = []
    private var entries: [Entry] = []
    private var results: [PaletteItem] = []
    private var selectedID: String?
    private var pointerAtKeyMove: NSPoint?
    private var lastReportedHeight: CGFloat = 0
    private var cancellables: Set<AnyCancellable> = []

    init(
        model: AppModel,
        close: @escaping () -> Void,
        reveal: @escaping (DotistTask) -> Void,
        revealGroup: @escaping (DotistGroup) -> Void,
        showViews: @escaping () -> Void,
        resize: @escaping (CGFloat) -> Void = { _ in }
    ) {
        self.model = model
        self.close = close
        self.reveal = reveal
        self.revealGroup = revealGroup
        self.showViews = showViews
        self.resize = resize
        self.searchRow = SearchRowView(
            placeholder: model.text("搜索任务、分组或视图"),
            language: model.language,
            size: 16,
            iconSize: 14,
            identifier: "command-search"
        )
        super.init(frame: NSRect(x: 0, y: 0, width: PaletteMetrics.width, height: PaletteMetrics.height(sectionCounts: [])))

        wantsLayer = true
        setAccessibilityElement(false)
        setAccessibilityIdentifier("search-drag-handle")

        surfaceView.compact = false
        surfaceView.material = model.settings.resolvedPanelMaterial
        surfaceView.groupColor = .none
        addSubview(surfaceView)

        addSubview(dragHandle)

        searchRow.onTextChange = { [weak self] text in
            guard let self else { return }
            self.query = text
            self.rebuildSections(resetSelection: true)
        }
        searchRow.onCommit = { [weak self] in self?.openSelected() }
        searchRow.onNavigate = { [weak self] delta in
            self?.move(delta)
            return true
        }
        searchRow.onCancel = { [weak self] in self?.close() }
        addSubview(searchRow)

        layer?.addSublayer(dividerLayer)

        emptyLabel.alignment = .center
        emptyLabel.lineBreakMode = .byTruncatingTail
        emptyLabel.isHidden = true
        addSubview(emptyLabel)

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("palette"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .none
        tableView.style = .plain
        tableView.floatsGroupRows = false
        tableView.dataSource = self
        tableView.delegate = self
        tableView.onActivateRow = { [weak self] row in
            self?.activateEntry(at: row)
        }
        tableView.onHoverRow = { [weak self] row in
            self?.hoverEntry(at: row)
        }

        scrollView.documentView = tableView
        scrollView.drawsBackground = false
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        addSubview(scrollView)

        model.$tasks.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.window == nil || self.window?.isVisible == true else { return }
            self.syncFromModel()
        }.store(in: &cancellables)
        model.$groups.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.window == nil || self.window?.isVisible == true else { return }
            self.syncFromModel()
        }.store(in: &cancellables)
        model.$settings.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.window == nil || self.window?.isVisible == true else { return }
            self.syncFromModel()
        }.store(in: &cancellables)

        DotistTypography.shared.$preferences
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                guard let self, self.window == nil || self.window?.isVisible == true else { return }
                self.syncFromModel()
            }
            .store(in: &cancellables)

        syncFromModel(resetSelection: true)
    }

    required init?(coder: NSCoder) { nil }

    var currentQuery: String { query }
    var currentSelectedID: String? { selectedID }

    func focusSearch() {
        searchRow.focusField()
    }

    func setQuery(_ text: String) {
        query = text
        searchRow.text = text
        rebuildSections(resetSelection: true)
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil else { return }
        applyTheme()
        rebuildSections(resetSelection: selectedID == nil)
        focusSearch()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
        tableView.reloadData()
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: move(1)
        case 126: move(-1)
        case 36, 76: openSelected()
        case 53: close()
        default: super.keyDown(with: event)
        }
    }

    override func cancelOperation(_ sender: Any?) {
        close()
    }

    override func layout() {
        super.layout()
        surfaceView.frame = bounds
        dragHandle.frame = CGRect(x: 0, y: 0, width: bounds.width, height: PaletteMetrics.searchRow)
        searchRow.frame = CGRect(x: 20, y: 0, width: max(0, bounds.width - 40), height: PaletteMetrics.searchRow)

        DotistMotion.disableActions {
            dividerLayer.frame = CGRect(x: 20, y: PaletteMetrics.searchRow - 0.5, width: max(0, bounds.width - 40), height: 0.5)
        }

        let contentY = PaletteMetrics.searchRow
        let contentH = max(0, bounds.height - contentY)
        let contentRect = CGRect(x: 0, y: contentY, width: bounds.width, height: contentH)
        scrollView.frame = contentRect
        if let col = tableView.tableColumns.first {
            col.width = max(0, bounds.width)
        }
        emptyLabel.sizeToFit()
        emptyLabel.frame = CGRect(
            x: 20,
            y: contentY + max(0, (contentH - emptyLabel.bounds.height) / 2),
            width: max(0, bounds.width - 40),
            height: emptyLabel.bounds.height
        )
    }

    private func applyTheme() {
        appearance = DotistDesign.appearance(for: model.settings.theme)
        surfaceView.material = model.settings.resolvedPanelMaterial
        updateColors()
    }

    private func updateColors() {
        surfaceView.needsLayout = true
        DotistMotion.disableActions {
            dividerLayer.backgroundColor = DotistDesign.resolve(DotistDesign.rule, in: effectiveAppearance)
        }
        emptyLabel.font = DotistDesign.font(13, language: model.language)
        emptyLabel.textColor = DotistDesign.faint
    }

    private func syncFromModel(resetSelection: Bool = false) {
        applyTheme()
        searchRow.configure(placeholder: model.text("搜索任务、分组或视图"), language: model.language)
        emptyLabel.stringValue = model.text("没有找到匹配的内容")
        rebuildSections(resetSelection: resetSelection)
    }

    private func rebuildSections(resetSelection: Bool) {
        sections = CommandPaletteSections.build(
            query: query,
            tasks: model.ordered(model.tasks),
            groups: model.visibleGroups,
            viewsTitle: model.text("任务视图")
        )
        results = sections.flatMap(\.items)
        entries.removeAll(keepingCapacity: true)
        for section in sections {
            entries.append(.header(model.text(section.title)))
            for item in section.items {
                entries.append(.item(item))
            }
        }
        if !entries.isEmpty {
            entries.append(.spacer)
        }

        if resetSelection || !results.contains(where: { $0.id == selectedID }) {
            selectedID = results.first?.id
        }

        emptyLabel.isHidden = !results.isEmpty
        scrollView.isHidden = results.isEmpty
        tableView.reloadData()

        let height = PaletteMetrics.height(sectionCounts: sections.map(\.items.count))
        if abs(height - lastReportedHeight) > 0.5 {
            lastReportedHeight = height
            resize(height)
        }
        needsLayout = true
    }

    func move(_ delta: Int) {
        guard !results.isEmpty else { return }
        let current = results.firstIndex(where: { $0.id == selectedID }) ?? -1
        let nextIndex = min(max(current + delta, 0), results.count - 1)
        let nextID = results[nextIndex].id
        pointerAtKeyMove = NSEvent.mouseLocation
        selectItem(id: nextID, scrollToVisible: true)
    }

    func openSelected() {
        guard let selected = results.first(where: { $0.id == selectedID }) else { return }
        close()
        switch selected {
        case .task(let task): reveal(task)
        case .group(let group): revealGroup(group)
        case .views: showViews()
        }
    }

    private func selectItem(id: String, scrollToVisible: Bool) {
        let oldID = selectedID
        guard oldID != id else { return }
        selectedID = id
        var affected = IndexSet()
        for (row, entry) in entries.enumerated() {
            if case .item(let item) = entry, item.id == oldID || item.id == id {
                affected.insert(row)
            }
        }
        if !affected.isEmpty {
            tableView.reloadData(forRowIndexes: affected, columnIndexes: IndexSet(integer: 0))
        }
        if scrollToVisible, let row = entries.firstIndex(where: {
            if case .item(let item) = $0 { return item.id == id }
            return false
        }) {
            tableView.scrollRowToVisible(row)
        }
    }

    private func activateEntry(at row: Int) {
        guard entries.indices.contains(row), case .item(let item) = entries[row] else { return }
        selectedID = item.id
        openSelected()
    }

    private func hoverEntry(at row: Int) {
        guard entries.indices.contains(row), case .item(let item) = entries[row] else { return }
        if NSEvent.mouseLocation != pointerAtKeyMove {
            selectItem(id: item.id, scrollToVisible: false)
        }
    }

    // MARK: - NSTableViewDataSource / Delegate

    func numberOfRows(in tableView: NSTableView) -> Int { entries.count }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        switch entries[row] {
        case .header:
            return PaletteMetrics.headerTop + PaletteMetrics.headerLine + PaletteMetrics.headerBottom
        case .item:
            return PaletteMetrics.row
        case .spacer:
            return PaletteMetrics.listBottom
        }
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool { false }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        switch entries[row] {
        case .header(let title):
            let id = NSUserInterfaceItemIdentifier("PaletteHeaderCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? PaletteHeaderCellView) ?? {
                let v = PaletteHeaderCellView()
                v.identifier = id
                return v
            }()
            cell.configure(title: title, language: model.language)
            return cell

        case .item(let item):
            let id = NSUserInterfaceItemIdentifier("PaletteItemCell")
            let cell = (tableView.makeView(withIdentifier: id, owner: nil) as? PaletteItemCellView) ?? {
                let v = PaletteItemCellView()
                v.identifier = id
                return v
            }()
            let (title, metadata) = rowContent(for: item)
            cell.configure(
                title: title,
                metadata: metadata,
                selected: selectedID == item.id,
                language: model.language
            )
            return cell

        case .spacer:
            return NSView(frame: .zero)
        }
    }

    private func rowContent(for result: PaletteItem) -> (String, String) {
        switch result {
        case .task(let task):
            let metadata = [model.group(for: task)?.name, task.dueDate.map(model.dueLabel)]
                .compactMap { $0 }
                .joined(separator: " · ")
            return (task.title, metadata)
        case .group(let group):
            let open = model.tasks.filter { $0.category == group.id && !$0.completed }.count
            return (group.name, open == 0 ? "" : "\(open) \(model.text("项"))")
        case .views:
            let metadata = [model.text("日历"), model.text("看板"), model.text("甘特")].joined(separator: " · ")
            return (model.text("任务视图"), metadata)
        }
    }
}

private final class CommandPaletteTableView: NSTableView {
    var onActivateRow: ((Int) -> Void)?
    var onHoverRow: ((Int) -> Void)?
    private var tracking: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        tracking = area
    }

    override func mouseMoved(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 { onHoverRow?(row) }
    }

    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        let row = self.row(at: point)
        if row >= 0 { onActivateRow?(row) }
    }
}

private final class PaletteHeaderCellView: FlippedView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, language: String) {
        label.stringValue = title
        label.font = DotistDesign.font(12, weight: .medium, language: language)
        label.textColor = DotistDesign.muted
        needsLayout = true
    }

    override func layout() {
        super.layout()
        label.sizeToFit()
        let y = bounds.height - PaletteMetrics.headerBottom - label.bounds.height
        label.frame = CGRect(x: 20, y: max(0, y), width: max(0, bounds.width - 40), height: label.bounds.height)
    }
}

private final class PaletteItemCellView: FlippedView {
    private let titleLabel = NSTextField(labelWithString: "")
    private let metadataLabel = NSTextField(labelWithString: "")
    private let selectionBg = CALayer()
    private var isSelectedRow = false

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        selectionBg.cornerRadius = 9
        selectionBg.cornerCurve = .continuous
        selectionBg.isHidden = true
        layer?.addSublayer(selectionBg)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        metadataLabel.lineBreakMode = .byTruncatingTail
        metadataLabel.maximumNumberOfLines = 1
        metadataLabel.alignment = .right
        addSubview(titleLabel)
        addSubview(metadataLabel)
    }

    required init?(coder: NSCoder) { nil }

    func configure(title: String, metadata: String, selected: Bool, language: String) {
        isSelectedRow = selected
        titleLabel.stringValue = title
        titleLabel.font = DotistDesign.font(14, weight: selected ? .semibold : .regular, language: language)
        titleLabel.textColor = DotistDesign.ink

        metadataLabel.stringValue = metadata
        metadataLabel.font = DotistDesign.font(12, language: language)
        metadataLabel.textColor = DotistDesign.muted

        updateSelectionLayer()
        needsLayout = true
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateSelectionLayer()
    }

    private func updateSelectionLayer() {
        DotistMotion.disableActions {
            selectionBg.isHidden = !isSelectedRow
            selectionBg.backgroundColor = DotistDesign.resolve(DotistDesign.accent, opacity: 0.12, in: effectiveAppearance)
        }
    }

    override func layout() {
        super.layout()
        let padding: CGFloat = 20
        let contentW = max(0, bounds.width - padding * 2)
        titleLabel.sizeToFit()
        metadataLabel.sizeToFit()

        let metaW = metadataLabel.stringValue.isEmpty ? 0 : min(contentW * 0.45, ceil(metadataLabel.bounds.width))
        let spacing: CGFloat = metaW > 0 ? 12 : 0
        let titleW = max(0, contentW - metaW - spacing)

        let titleH = ceil(titleLabel.bounds.height)
        let metaH = ceil(metadataLabel.bounds.height)
        titleLabel.frame = CGRect(x: padding, y: (bounds.height - titleH) / 2, width: titleW, height: titleH)
        metadataLabel.frame = CGRect(x: bounds.width - padding - metaW, y: (bounds.height - metaH) / 2, width: metaW, height: metaH)

        DotistMotion.disableActions {
            selectionBg.frame = CGRect(x: 10, y: 2, width: max(0, bounds.width - 20), height: max(0, bounds.height - 4))
        }
    }
}
