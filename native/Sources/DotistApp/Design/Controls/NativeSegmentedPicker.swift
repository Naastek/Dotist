import AppKit

/// Native AppKit segmented control supporting keyboard arrow navigation and first-mouse activation.
final class FocusSegmentedControl: NSSegmentedControl {
    var optionIDs: [String] = []
    var onSelectionChange: ((String) -> Void)?

    convenience init(options: [(String, String)], selection: String, label: String, controlSize: NSControl.ControlSize = .regular, font: NSFont? = nil, onChange: @escaping (String) -> Void) {
        self.init(labels: options.map(\.1), trackingMode: .selectOne, target: nil, action: nil)
        self.optionIDs = options.map(\.0)
        self.onSelectionChange = onChange
        self.segmentStyle = .rounded
        self.segmentDistribution = controlSize == .small ? .fillProportionally : .fillEqually
        self.controlSize = controlSize
        self.focusRingType = .none
        if let font { self.font = font }
        self.setAccessibilityLabel(label)
        self.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        self.setContentHuggingPriority(.defaultLow, for: .horizontal)
        self.target = self
        self.action = #selector(handleSegmentChanged)
        self.selectedSegment = optionIDs.firstIndex(of: selection) ?? -1
    }

    func update(options: [(String, String)], selection: String, label: String, font: NSFont? = nil) {
        optionIDs = options.map(\.0)
        if let font { self.font = font }
        setAccessibilityLabel(label)
        if segmentCount != options.count { segmentCount = options.count }
        for (index, option) in options.enumerated() where self.label(forSegment: index) != option.1 {
            setLabel(option.1, forSegment: index)
        }
        let targetIndex = optionIDs.firstIndex(of: selection) ?? -1
        if selectedSegment != targetIndex { selectedSegment = targetIndex }
    }

    @objc private func handleSegmentChanged() {
        guard optionIDs.indices.contains(selectedSegment) else { return }
        onSelectionChange?(optionIDs[selectedSegment])
    }

    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        super.mouseDown(with: event)
    }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 123, 124, 115, 119:
            let next = event.keyCode == 115 ? 0 : event.keyCode == 119 ? segmentCount - 1 : min(max(selectedSegment + (event.keyCode == 123 ? -1 : 1), 0), segmentCount - 1)
            guard next != selectedSegment else { return }
            selectedSegment = next
            sendAction(action, to: target)
        case 49, 36:
            sendAction(action, to: target)
        default:
            super.keyDown(with: event)
        }
    }
}
