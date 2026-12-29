import AppKit

/// HOME's press area, the whole corner. The plate under it is the scene's own picture; this
/// only tells it about the pointer and the keyboard.
final class MacPracticeHome: NSButton {
    var onPress: (() -> Void)?
    var onLook: ((_ hover: Bool, _ focus: Bool) -> Void)?
    private var hover = false { didSet { look() } }

    init() {
        super.init(frame: .zero)
        isBordered = false
        title = ""
        focusRingType = .none
        target = self
        action = #selector(press)
        setAccessibilityIdentifier("practice_home")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    @objc private func press() { onPress?() }

    func look() { onLook?(hover && isEnabled, KeyNavigation.shared.on && window?.firstResponder === self) }

    override var isEnabled: Bool { didSet { look() } }

    override func becomeFirstResponder() -> Bool {
        // The window takes it as its first responder only after this returns.
        defer { DispatchQueue.main.async { [weak self] in self?.look() } }
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        defer { DispatchQueue.main.async { [weak self] in self?.look() } }
        return super.resignFirstResponder()
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect], owner: self))
    }

    override func mouseEntered(with event: NSEvent) { hover = true }
    override func mouseExited(with event: NSEvent) { hover = false }
    override func draw(_ dirtyRect: NSRect) {}
}

/// The five transparent controls sit over the animated hand. The label
/// and press action always refer to the slot, even as its card changes.
final class MacPracticeCard: NSButton {
    override var isFlipped: Bool { true }
    let slot: Int
    private weak var stage: PracticeStage?

    init(slot: Int, stage: PracticeStage) {
        self.slot = slot
        self.stage = stage
        super.init(frame: .zero)
        isBordered = false
        title = ""
        target = self
        action = #selector(activate)
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityIdentifier("practice_card_\(slot + 1)")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func accessibilityLabel() -> String? { stage?.cardDescription(slot) }

    @objc private func activate() { _ = stage?.activateCard(slot) }

    override func accessibilityPerformPress() -> Bool { stage?.activateCard(slot) ?? false }

    override func mouseDown(with event: NSEvent) {
        guard let stage, stage.inputEnabled else { return }
        guard stage.geo.slotAt(stage.convert(event.locationInWindow, from: nil)) == slot else { return }
        stage.onCardDown?(slot, event.timestamp)
    }

    override func draw(_ dirtyRect: NSRect) {}
}

extension PracticeStage {
    func announce(_ text: String) {
        guard let window, window.isKeyWindow else { return }
        NSAccessibility.post(element: window, notification: .announcementRequested, userInfo: [
            .announcement: text, .priority: NSAccessibilityPriorityLevel.high.rawValue,
        ])
    }
}
