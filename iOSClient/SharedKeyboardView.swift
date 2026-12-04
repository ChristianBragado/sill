import SwiftUI
import StreamProtocol

struct SharedKeyboardView: UIViewRepresentable {
    @ObservedObject var client: StreamClient
    var acceptsInput = true
    var cover: CoverKeyboard.Actions?
    var occlusions: [CGRect] = []
    @Environment(\.scenePhase) private var scenePhase

    func makeUIView(context: Context) -> SharedKeyboardSurface { SharedKeyboardSurface() }

    func updateUIView(_ view: SharedKeyboardSurface, context: Context) {
        view.configureCover(cover, occlusions: occlusions, client: client)
        view.bind(client, active: acceptsInput && scenePhase == .active && client.connected && !client.lockView)
    }

    static func dismantleUIView(_ view: SharedKeyboardSurface, coordinator: ()) { view.cancelInput() }
}

struct PracticeKeyboardView: UIViewRepresentable {
    let anchor: CGPoint
    let reseed: Int
    var confirmed = false
    let onInput: (InputEvent) -> Void
    @Environment(\.scenePhase) private var scenePhase

    func makeUIView(context: Context) -> SharedKeyboardSurface { SharedKeyboardSurface() }

    func updateUIView(_ view: SharedKeyboardSurface, context: Context) {
        view.bindPractice(anchor: anchor, reseed: reseed, active: scenePhase == .active, confirmed: confirmed, onInput: onInput)
    }

    static func dismantleUIView(_ view: SharedKeyboardSurface, coordinator: ()) { view.endPractice() }
}

/// The entire keyboard is one multitouch surface. The visible caps are also individually
/// activatable accessibility elements, so VoiceOver does not need to simulate raw touches.
final class SharedKeyboardSurface: UIView {
    private typealias Target = SharedKeyboardGestures.Target
    private typealias Output = SharedKeyboardGestures.Output

    private final class CapButton: UIButton {
        var touchFrame = CGRect.zero
        var face: CoverKeyFace?

        override var isHighlighted: Bool {
            didSet { if let face { face.transform = isHighlighted ? CGAffineTransform(scaleX: 0.96, y: 0.96) : .identity } }
        }

        override func layoutSubviews() {
            super.layoutSubviews()
            face?.frame = bounds
        }

        override var accessibilityFrame: CGRect {
            get {
                guard let superview, !touchFrame.isEmpty else { return super.accessibilityFrame }
                return UIAccessibility.convertToScreenCoordinates(touchFrame, in: superview)
            }
            set { super.accessibilityFrame = newValue }
        }
    }

    private typealias Cap = KeyboardCap
    private var cover: CoverKeyboard.Actions?
    private var coverOcclusions: [CGRect] = []
    private var functionLayer = false
    private var capsLock = false
    private var modifierUsages = Set<UInt16>()
    private var toolbarGroups: [UIView] = []
    private let menuTrigger = MacMenuTriggerButton(type: .custom)
    private var menuTop: MacMenuState.Top?
    private var availableTools = Set<CoverKeyboard.Tool>()

    private struct PracticeDestination {
        var anchor: CGPoint
        let reseed: Int
        let confirmed: Bool
        let send: (InputEvent) -> Void
    }

    private struct AccentTray {
        var touch: Int?
        let key: String
        let uppercase: Bool
        let source: CGRect
        var leftSource = false
        let backdrop: UIControl
        let view: UIStackView
        let options: [UIButton]
    }

    private final class AccentBackdrop: UIControl {
        var onDismiss: (() -> Void)?

        override func accessibilityPerformEscape() -> Bool {
            guard let onDismiss else { return false }
            onDismiss()
            return true
        }
    }

    private var model = SharedKeyboardGestures()
    private weak var client: StreamClient?
    private var session: Date?
    private var practice: PracticeDestination?
    private var active = false
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextID = 0
    private var cursor = PadCursor()
    private var scrollFactor: CGFloat = 1
    private var held: KeyModifiers = []
    private var numbers = false
    private var rows: [[Cap]] = []
    private var buttons: [Target: CapButton] = [:]
    private var hitZones: [(CGRect, Target)] = []
    private let hint = UILabel()
    private let extraPad = UIView()
    private let dragBadge = UIView()
    private let dragIcon = UIImageView(image: UIImage(systemName: "lock.fill"))
    private let dragLabel = UILabel()
    private var presentedPrimary: SharedKeyboardGestures.Primary?
    private var presentedConfirmation = false
    private var previousSize = CGSize.zero
    private var accentHold: DispatchWorkItem?
    private var accentTray: AccentTray?
    private var accentActionShift: Bool?
    private static let page = "symbols"
    private static let practiceHint = "Tap to type · Slide to point · Two fingers to scroll"


    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        extraPad.backgroundColor = UIColor(Palette.trackpad)
        extraPad.layer.cornerRadius = 12
        extraPad.layer.cornerCurve = .continuous
        addSubview(extraPad)
        hint.text = "Tap to type · Hold for accents · Slide to point · Two fingers scroll"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.adjustsFontForContentSizeCategory = true
        hint.adjustsFontSizeToFitWidth = true
        hint.minimumScaleFactor = 0.7
        hint.textAlignment = .center
        hint.textColor = UIColor(Palette.muted)
        addSubview(hint)
        dragBadge.accessibilityIdentifier = "shared-drag-status"
        dragBadge.isAccessibilityElement = true
        dragBadge.accessibilityTraits = .staticText
        dragBadge.layer.borderWidth = 1
        dragIcon.contentMode = .scaleAspectFit
        dragBadge.addSubview(dragIcon)
        dragLabel.font = UIFontMetrics(forTextStyle: .footnote).scaledFont(for: .systemFont(ofSize: 13, weight: .semibold))
        dragLabel.adjustsFontForContentSizeCategory = true
        dragLabel.textColor = UIColor(Palette.text)
        dragLabel.adjustsFontSizeToFitWidth = true
        dragLabel.minimumScaleFactor = 0.7
        dragBadge.addSubview(dragLabel)
        addSubview(dragBadge)
        buildKeys()
        NotificationCenter.default.addObserver(self, selector: #selector(cancelInput),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func configureCover(_ actions: CoverKeyboard.Actions?, occlusions: [CGRect], client: StreamClient) {
        if coverOcclusions != occlusions {
            coverOcclusions = occlusions
            setNeedsLayout()
        }
        let changed = (cover == nil) != (actions == nil)
        let restoreFocus = cover?.restoreAppsFocus == false && actions?.restoreAppsFocus == true
        cover = actions
        if changed {
            cancelInput()
            model.latchesModifierTaps = actions != nil
            capsLock = false
            functionLayer = false
            buildKeys()
        }
        guard let actions else { return }
        let available = Set(CoverKeyboard.Tool.allCases.filter(actions.isAvailable))
        if available != availableTools {
            availableTools = available
            refreshCaps()
        }
        menuTrigger.onOpenChange = { open in DispatchQueue.main.async { actions.menuChanged(open) } }
        menuTrigger.accessibilityLabel = "\(client.menus.app ?? "Mac") menus"
        if menuTop != client.menus.top {
            menuTop = client.menus.top
            menuTrigger.menu = UIMenu(children: MacMenuElements.topMenus(client, barIdentifiers: false))
        }
        if restoreFocus, UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .layoutChanged, argument: buttons[.key(CoverKeyboard.Tool.apps.rawValue)])
        }
    }

    func bind(_ client: StreamClient, active: Bool) {
        if self.client !== client || session != client.connectedAt {
            cancelInput()
            self.client = client
            session = client.connectedAt
            cursor = PadCursor()
            client.onSharedKeyboardInputInvalidated = { [weak self] in self?.cancelInput() }
            client.onSharedFinderDragConfirmed = { [weak self] in
                guard let self, self.active, self.model.primary.showsDrag else { return }
                self.refreshCaps()
            }
        }
        setActive(active)
        if presentedConfirmation != (model.primary.showsDrag && client.sharedFinderDragConfirmed) { refreshCaps() }
        #if DEBUG
        if active { client.keyboardCheck?.start(on: self, client: client) }
        #endif
    }

    func bindPractice(anchor: CGPoint, reseed: Int, active: Bool, confirmed: Bool = false, onInput: @escaping (InputEvent) -> Void) {
        let reset = practice?.reseed != reseed
        let pickedUp = practice?.confirmed == false && confirmed
        practice = PracticeDestination(anchor: anchor, reseed: reseed, confirmed: confirmed, send: onInput)
        if reset {
            // A reset has already discarded the preceding lesson's input.
            clearAccentSelection()
            hint.text = Self.practiceHint
            model = SharedKeyboardGestures()
            ids.removeAll()
            held = []
            modifierUsages.removeAll()
        }
        setActive(active)
        if reset || presentedConfirmation != (model.primary.showsDrag && dragConfirmed) { refreshCaps() }
        if pickedUp, model.primary.showsDrag, UIAccessibility.isVoiceOverRunning {
            UIAccessibility.post(notification: .announcement, argument: "File picked up")
        }
    }

    func endPractice() {
        setActive(false)
        practice = nil
    }

    private func setActive(_ active: Bool) {
        if !active && self.active { cancelInput() }
        self.active = active
        let reachable = (active || cover != nil) && cover?.obscured != true
        isUserInteractionEnabled = reachable
        accessibilityElementsHidden = !reachable
        if cover != nil { updateAccessibilityOrder() }
        refreshAccentActions()
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelInput() }
    }

    @objc func cancelInput() {
        clearAccentSelection()
        // Practice treats a normal button release as a click, so cancel even before a drag starts.
        if practice != nil && model.primary.isDown && !model.primary.showsDrag {
            apply([.escape])
        }
        apply(model.cancelAll())
        ids.removeAll()
        currentClient?.trackpadFingers(0)
        refreshCaps()
    }

    // MARK: Keys and hit areas

    private func buildKeys() {
        let modifier = { (usage: UInt16, title: String, label: String) in
            Cap(.modifier(usage), title, label: label, weight: 1.12)
        }
        func characters(_ line: String) -> [Cap] {
            line.map { Cap(.key(String($0)), String($0)) }
        }
        rows = cover == nil ? [
            characters(numbers ? "1234567890" : "qwertyuiop"),
            characters(numbers ? "-=[]\\;'`/" : "asdfghjkl"),
            [Cap(.modifier(0xE1), "⇧", label: "Shift", weight: 1.45, symbol: "shift")] +
                characters(numbers ? ".,?!" : "zxcvbnm") +
                [Cap(.key("\u{8}"), "⌫", label: "Delete", weight: 1.45, symbol: "delete.left")],
            [Cap(.key(Self.page), numbers ? "ABC" : "123", label: numbers ? "Letters" : "Numbers and punctuation", weight: 1.25),
             modifier(0xE0, "⌃", "Control"), modifier(0xE2, "⌥", "Option"), modifier(0xE3, "⌘", "Command"),
             Cap(.key(" "), "space", label: "Space", weight: 3.5),
             Cap(.key("\n"), "↵", label: "Return", weight: 1.6, symbol: "return")],
            [Cap(.primary, "Click", label: "Primary click"), Cap(.drag, "Drag"),
             Cap(.secondary, "Right click", label: "Secondary click")]
        ] : CoverKeyboard.rows(functions: functionLayer)
        menuTrigger.removeFromSuperview()
        toolbarGroups.forEach { $0.removeFromSuperview() }
        toolbarGroups = cover == nil ? [] : (0..<3).map { index in
            let group = UIView()
            group.isUserInteractionEnabled = false
            group.backgroundColor = index == 1 ? UIColor(red: 0.036, green: 0.051, blue: 0.083, alpha: 1) : CoverKeyboard.utility
            group.layer.cornerCurve = .continuous
            group.layer.cornerRadius = 12
            insertSubview(group, at: 0)
            return group
        }
        for button in buttons.values { button.removeFromSuperview() }
        buttons.removeAll()
        for cap in rows.joined() {
            let button = CapButton(type: .custom)
            button.layer.cornerCurve = .continuous
            button.layer.cornerRadius = 7
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.65
            button.isAccessibilityElement = true
            button.accessibilityIdentifier = "shared-key-" + cap.label
            button.accessibilityLabel = cap.label
            button.accessibilityTraits = .keyboardKey
            if let tool = tool(for: cap.target) {
                button.accessibilityTraits = .button
                button.addAction(UIAction { [weak self] _ in
                    guard let actions = self?.cover, actions.isAvailable(tool) else { return }
                    actions.perform(tool)
                }, for: .primaryActionTriggered)
                switch tool {
                case .apps: button.accessibilityIdentifier = "shared-input-apps"
                case .write: button.accessibilityIdentifier = "shared-input-compose"
                case .split: button.accessibilityHint = "See the Mac while typing, pointing, or dragging."
                case .system: button.accessibilityHint = "Use the dictation microphone on the iOS keyboard."
                default: break
                }
            } else {
                button.addAction(UIAction { [weak self] _ in self?.activate(cap.target) }, for: .primaryActionTriggered)
            }
            if let symbol = cap.symbol {
                button.setImage(UIImage(systemName: symbol), for: .normal)
            }
            switch cap.target {
            case .modifier:
                button.accessibilityHint = "Activate to apply to the next key or click."
            case .primary:
                button.accessibilityTraits = .button
            case .drag, .secondary:
                button.accessibilityTraits = .button
            default: break
            }
            addSubview(button)
            buttons[cap.target] = button
            if cover != nil {
                let face = CoverKeyFace()
                button.face = face
                button.addSubview(face)
                if tool(for: cap.target) == .menus {
                    menuTrigger.showsMenuAsPrimaryAction = true
                    menuTrigger.preferredMenuElementOrder = .fixed
                    addSubview(menuTrigger)
                    button.isAccessibilityElement = false
                }
            }
        }
        presentedPrimary = nil
        accentActionShift = nil
        refreshCaps()
        setNeedsLayout()
    }

    private func tool(for target: Target) -> CoverKeyboard.Tool? {
        guard cover != nil, case let .key(key) = target else { return nil }
        return CoverKeyboard.Tool(rawValue: key)
    }

    private func refreshCaps() {
        let shift = held.contains(.shift)
        let primary = model.primary
        let confirmed = primary.showsDrag && dragConfirmed
        let highlights = model.highlighted
        for cap in rows.joined() {
            guard let button = buttons[cap.target] else { continue }
            var title = cap.title
            var selected = highlights.contains(cap.target)
            var special = true
            switch cap.target {
            case .key(let key) where key.count == 1 && key != " " && key != "\n" && key != "\u{8}":
                special = false
                title = SharedKeyTyping.legend(key, shift: key.first?.isLetter == true ? shift != capsLock : shift)
                button.accessibilityLabel = title
            case .modifier(let usage):
                selected = KeyModifiers.flag(forKey: usage).map { held.contains($0) } ?? false
                button.accessibilityValue = selected ? "On" : "Off"
            case .primary:
                selected = primary == .pressed || primary == .dragging
            case .drag:
                if primary == .latched { title = confirmed ? "Drop" : "Release"; selected = confirmed }
            case .secondary where primary.showsDrag:
                title = "Cancel"
                selected = highlights.contains(.cancel)
            default: break
            }
            if cap.symbol == nil || button.face != nil { button.setTitle(title, for: .normal) }
            let ink = selected ? UIColor.black : UIColor(Palette.text)
            let inactive = (cap.target == .drag && (primary == .pressed || primary == .dragging))
                || (cap.target == .primary && primary == .latched) || (cap.target == .secondary && primary == .pressed)
            button.setTitleColor(inactive ? UIColor(Palette.muted) : ink, for: .normal)
            button.tintColor = ink
            if let face = button.face {
                let tool = tool(for: cap.target)
                let enabled = (tool.map { availableTools.contains($0) } ?? !inactive) && !(tool == .split && primary.isDown)
                let layerSelected = (cap.target == .key(CoverKeyboard.function) && functionLayer)
                    || (cap.target == .key(CoverKeyboard.caps) && capsLock)
                if cap.target == .key(CoverKeyboard.caps) || cap.target == .key(CoverKeyboard.function) {
                    button.accessibilityValue = layerSelected ? "On" : "Off"
                }
                if tool != nil { button.isEnabled = enabled }
                if tool == .menus { menuTrigger.isEnabled = enabled }
                button.backgroundColor = .clear
                button.setTitleColor(.clear, for: .normal)
                button.tintColor = .clear
                face.update(cap, title: title, shifted: shift, selected: selected || layerSelected, enabled: enabled,
                            toolbar: rows[0].contains(where: { $0.target == cap.target }), primary: primary, confirmed: confirmed)
            } else {
                button.backgroundColor = selected ? UIColor(Palette.accent) : UIColor(special ? Palette.control : Palette.thumbTitleBar)
            }
        }
        if (presentedPrimary?.showsDrag ?? false) != primary.showsDrag {
            currentClient?.setSharedDragHeld(primary.showsDrag)
        }
        if presentedPrimary != primary || presentedConfirmation != confirmed { presentDrag(primary, confirmed: confirmed) }
        refreshAccentActions()
    }

    private var dragConfirmed: Bool { practice?.confirmed ?? (currentClient?.sharedFinderDragConfirmed == true) }

    private func presentDrag(_ primary: SharedKeyboardGestures.Primary, confirmed: Bool) {
        presentedPrimary = primary
        presentedConfirmation = confirmed
        let dragging = primary.showsDrag
        let latched = primary == .latched
        let state = confirmed ? "File picked up" : "Mouse held"
        let release = confirmed ? "Drop" : "Release"
        hint.isHidden = dragging || cover != nil
        dragBadge.isHidden = !dragging
        let tint = UIColor(confirmed ? Palette.accent : Palette.muted)
        dragBadge.backgroundColor = UIColor(confirmed ? Palette.controlOpen : Palette.control)
        dragBadge.layer.borderColor = tint.withAlphaComponent(confirmed ? 0.65 : 0.35).cgColor
        dragIcon.image = UIImage(systemName: confirmed ? "doc.fill" : "lock.fill")
        dragIcon.tintColor = tint
        dragLabel.text = latched ? "\(state) · Slide on the keys" : "\(state) · Release Click to end"
        dragBadge.accessibilityLabel = latched ? "\(state). Slide on the keys. Use \(release) or Cancel." : "\(state). Release Click to end."

        buttons[.primary]?.accessibilityValue = dragging ? state : nil
        buttons[.primary]?.accessibilityHint = latched ? "Use the pointer actions to move while dragging." : "Hold while sliding another finger to drag."
        buttons[.primary]?.accessibilityCustomActions = pointerActions(release: release)
        buttons[.drag]?.accessibilityLabel = latched ? release : "Drag"
        buttons[.drag]?.accessibilityTraits = primary.isDown && !latched ? [.button, .notEnabled] : .button
        buttons[.drag]?.accessibilityHint = latched ? (confirmed ? "Drop at the pointer." : "Release the Mac mouse button.")
            : "Hold the Mac mouse button so you can drag with one finger."
        buttons[.secondary]?.accessibilityLabel = dragging ? "Cancel drag" : "Secondary click"
        buttons[.secondary]?.accessibilityCustomActions = primary.isDown ? [] : [
            .init(name: "Scroll up") { [weak self] _ in self?.accessScroll(-1) ?? false },
            .init(name: "Scroll down") { [weak self] _ in self?.accessScroll(1) ?? false }
        ]
        updateAccessibilityOrder()
        setNeedsLayout()
    }

    private func updateAccessibilityOrder() {
        let covered = cover?.obscured == true
        var ordered: [UIView] = []
        for cap in rows.joined() {
            guard let button = buttons[cap.target] else { continue }
            let tool = tool(for: cap.target)
            let visible = !covered && (cover == nil || active || tool != nil)
            button.isAccessibilityElement = visible && tool != .menus
            if tool == .menus { menuTrigger.isAccessibilityElement = visible }
            if visible { ordered.append(tool == .menus ? menuTrigger : button) }
        }
        dragBadge.isAccessibilityElement = !covered && model.primary.showsDrag
        if !covered && model.primary.showsDrag { ordered.append(dragBadge) }
        else if cover == nil { ordered.append(hint) }
        accessibilityElements = ordered
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if previousSize != bounds.size {
            if previousSize != .zero { cancelInput() }
            previousSize = bounds.size
        }
        hitZones.removeAll(keepingCapacity: true)
        if cover != nil {
            extraPad.isHidden = true
            hint.isHidden = true
            let boxes = CoverKeyboard.boxes(rows, in: bounds, avoiding: coverOcclusions)
            let spans = [0...1, 2...8, 9...10]
            for (index, group) in toolbarGroups.enumerated() {
                let span = spans[index]
                group.frame = boxes[0][span.lowerBound].union(boxes[0][span.upperBound]).insetBy(dx: 2, dy: 3)
            }
            for (rowIndex, row) in rows.enumerated() {
                for (keyIndex, cap) in row.enumerated() {
                    guard let button = buttons[cap.target] else { continue }
                    let box = boxes[rowIndex][keyIndex]
                    button.touchFrame = box
                    button.frame = box.insetBy(dx: min(2.4, box.width * 0.048), dy: min(3.5, box.height * 0.06))
                    if rowIndex == 0 {
                        let inset = min(7, box.width * 0.12)
                        button.frame = box.insetBy(dx: inset, dy: max(5, box.height * 0.17))
                    }
                    if tool(for: cap.target) == .menus { menuTrigger.frame = box }
                    hitZones.append((box, cap.target))
                }
            }
            // Held status takes the Drag cap's place. The same hit zone now releases the drag.
            if let drag = buttons[.drag] {
                dragBadge.frame = drag.frame
                dragBadge.layer.cornerRadius = min(12, drag.bounds.width * 0.23)
                let side = min(24, drag.bounds.width * 0.48, drag.bounds.height * 0.45)
                dragIcon.frame = CGRect(x: (drag.bounds.width - side) / 2, y: (drag.bounds.height - side) / 2,
                                        width: side, height: side)
                dragLabel.frame = .zero
                bringSubviewToFront(dragBadge)
            }
            return
        }
        let largeType = traitCollection.preferredContentSizeCategory.isAccessibilityCategory
        hint.numberOfLines = largeType ? 0 : 1
        dragLabel.numberOfLines = largeType ? 0 : 1
        let compactHintHeight = min(22, bounds.height * 0.085)
        let hintWidth = max(0, bounds.width - 12)
        let requestedHintHeight = hint.sizeThatFits(CGSize(width: hintWidth, height: .greatestFiniteMagnitude)).height + 4
        let minimumRowHeight: CGFloat = practice == nil ? 36 : 44
        let hintRoom = max(compactHintHeight, bounds.height - minimumRowHeight * CGFloat(rows.count))
        let hintHeight = largeType ? min(requestedHintHeight, hintRoom) : compactHintHeight
        // The right page of a half-open book can be taller than a keyboard.
        // Use that spare area for pointing instead of stretching the caps vertically.
        let rowHeight = min(64, max(0, bounds.height - hintHeight) / CGFloat(rows.count))
        let spare = bounds.height - rowHeight * CGFloat(rows.count)
        let hasWell = spare > 54
        let keyTop = hasWell ? spare : max(0, spare - hintHeight) / 2
        extraPad.isHidden = !hasWell
        extraPad.frame = CGRect(x: 2, y: 2, width: max(0, bounds.width - 4), height: max(0, spare - 6))
        hint.frame = CGRect(x: 6, y: hasWell ? (spare - hintHeight) / 2 : bounds.height - hintHeight,
                            width: hintWidth, height: hintHeight)
        let badgeWidth = largeType ? hintWidth : min(hintWidth, dragLabel.intrinsicContentSize.width + 46)
        dragBadge.frame = CGRect(x: hint.frame.midX - badgeWidth / 2, y: hint.frame.minY,
                                 width: badgeWidth, height: hintHeight)
        dragBadge.layer.cornerRadius = hintHeight / 2
        let iconSize = min(11, hintHeight * 0.64)
        dragIcon.frame = CGRect(x: 11, y: (hintHeight - iconSize) / 2, width: iconSize, height: iconSize)
        dragLabel.frame = CGRect(x: 27, y: 0, width: max(0, badgeWidth - 38), height: hintHeight)
        for (i, row) in rows.enumerated() {
            let inset: CGFloat = i == 1 ? bounds.width * 0.042 : 0
            let unit = (bounds.width - 2 * inset) / row.reduce(0) { $0 + $1.weight }
            var x = inset
            for cap in row {
                let box = CGRect(x: x, y: keyTop + CGFloat(i) * rowHeight, width: unit * cap.weight, height: rowHeight)
                let button = buttons[cap.target]!
                button.frame = box.insetBy(dx: min(2, box.width / 10), dy: min(2.5, rowHeight / 10))
                button.touchFrame = box
                let size = min(25, max(14, rowHeight * 0.46))
                button.titleLabel?.font = .systemFont(ofSize: cap.title.count > 2 ? min(size, 17) : size)
                hitZones.append((box, cap.target))
                x = box.maxX
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard isUserInteractionEnabled, !isHidden, alpha > 0, self.point(inside: point, with: event) else { return nil }
        if let (_, target) = hitZones.first(where: { $0.0.contains(point) }),
           let tool = tool(for: target) {
            guard availableTools.contains(tool) else { return nil }
            if tool == .menus { return menuTrigger }
            if let button = buttons[target] { return button.isEnabled && (tool != .split || ids.isEmpty) ? button : nil }
        }
        guard active else { return nil }
        return self
    }

    // MARK: Physical touches

    private func locations(_ touches: Set<UITouch>) -> [Int: CGPoint] {
        var positions: [Int: CGPoint] = [:]
        for touch in touches {
            if let id = ids[ObjectIdentifier(touch)] { positions[id] = touch.location(in: self) }
        }
        return positions
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        guard active else { return }
        let wasChoosingAccent = accentTray != nil
        clearAccentSelection()
        if wasChoosingAccent { return }
        if ids.isEmpty { adoptAnchor() }
        let landings = touches.map { touch in
            let point = touch.location(in: self)
            let cap = hitZones.first { $0.0.contains(point) }?.1 ?? .surface
            let target = cap == .secondary && model.primary.showsDrag ? .cancel : cap
            return (touch, point, target)
        }.sorted { a, b in
            // All modifiers in one UIKit delivery must precede a simultaneous mouse down.
            if case .modifier = a.2, case .modifier = b.2 { return a.0.timestamp < b.0.timestamp }
            if case .modifier = a.2 { return true }
            if case .modifier = b.2 { return false }
            return a.0.timestamp < b.0.timestamp
        }
        for (touch, point, target) in landings {
            nextID += 1
            ids[ObjectIdentifier(touch)] = nextID
            apply(model.began(nextID, at: point, target: target, time: event?.timestamp ?? touch.timestamp))
        }
        if case let (touch, _, .key(key))? = landings.last, let id = ids[ObjectIdentifier(touch)] {
            armAccentHold(key, touch: id)
        }
        currentClient?.trackpadFingers(ids.count)
        refreshCaps()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let highlights = model.highlighted
        let primary = model.primary
        let positions = locations(touches)
        if let tray = accentTray, let id = tray.touch, let point = positions[id] {
            if !tray.source.contains(point) { accentTray?.leftSource = true }
            let choice = accentOption(at: point, in: tray)
            for option in tray.options {
                let selected = choice != nil && option.currentTitle == choice
                option.backgroundColor = selected ? UIColor(Palette.accent) : UIColor(Palette.control)
                option.setTitleColor(selected ? .black : UIColor(Palette.text), for: .normal)
            }
        }
        apply(model.moved(positions))
        if highlights != model.highlighted || primary != model.primary { refreshCaps() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        let positions = locations(touches)
        if let tray = accentTray, let id = tray.touch, let point = positions[id] {
            let choice = accentOption(at: point, in: tray)
            if choice == nil, !tray.leftSource, tray.source.contains(point) {
                accentTray?.touch = nil
                tray.backdrop.isUserInteractionEnabled = true
                tray.backdrop.accessibilityElementsHidden = false
                tray.backdrop.accessibilityViewIsModal = true
            } else {
                clearAccentSelection()
            }
            apply(model.finishAccent(id, choosing: choice))
        }
        apply(model.ended(positions, time: event?.timestamp ?? touches.map(\.timestamp).max() ?? 0))
        for touch in touches { ids.removeValue(forKey: ObjectIdentifier(touch)) }
        if ids.isEmpty && accentTray == nil { clearAccentSelection() }
        currentClient?.trackpadFingers(ids.count)
        refreshCaps()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelInput() }

    // MARK: Accents

    private var allowsAccents: Bool { active && practice == nil && currentClient != nil }

    private func armAccentHold(_ key: String, touch: Int) {
        guard allowsAccents, !SharedKeyboardGestures.accents(for: key, uppercase: false).isEmpty else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.allowsAccents, let window = self.window,
                  let cap = self.buttons[.key(key)],
                  let choices = self.model.beginAccent(touch, capsLock: self.capsLock) else { return }
            self.presentAccentTray(choices, for: key, touch: touch, above: cap, in: window)
        }
        accentHold = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.45, execute: work)
    }

    private func presentAccentTray(_ choices: [String], for letter: String, touch: Int, above cap: CapButton, in window: UIWindow) {
        let options = choices.map { choice -> UIButton in
            let button = UIButton(type: .custom)
            button.setTitle(choice, for: .normal)
            button.setTitleColor(UIColor(Palette.text), for: .normal)
            button.backgroundColor = UIColor(Palette.control)
            button.titleLabel?.font = UIFontMetrics(forTextStyle: .title2)
                .scaledFont(for: .systemFont(ofSize: 24, weight: .medium), maximumPointSize: 32)
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.6
            button.layer.cornerRadius = 8
            button.accessibilityIdentifier = "shared-accent-" + choice
            button.accessibilityLabel = "Type \(choice)"
            button.addAction(UIAction { [weak self] _ in self?.tapAccent(choice) }, for: .primaryActionTriggered)
            return button
        }
        let tray = UIStackView(arrangedSubviews: options)
        tray.distribution = .fillEqually
        tray.spacing = 2
        tray.isLayoutMarginsRelativeArrangement = true
        tray.layoutMargins = UIEdgeInsets(top: 4, left: 4, bottom: 4, right: 4)
        tray.accessibilityIdentifier = "shared-keyboard-accents"
        tray.backgroundColor = UIColor(Palette.panel)
        tray.layer.cornerCurve = .continuous
        tray.layer.cornerRadius = 12
        tray.layer.borderColor = UIColor(Palette.barLabel).withAlphaComponent(0.35).cgColor
        tray.layer.borderWidth = 1
        tray.layer.shadowColor = UIColor.black.cgColor
        tray.layer.shadowOpacity = 0.26
        tray.layer.shadowRadius = 12
        tray.layer.shadowOffset = CGSize(width: 0, height: 4)

        let safe = window.bounds.inset(by: window.safeAreaInsets).insetBy(dx: 6, dy: 4)
        let key = convert(cap.touchFrame, to: window)
        let preferredWidth = CGFloat(choices.count) * 52 + 8
        let width = min(safe.width, preferredWidth)
        let height: CGFloat = 52
        let x = min(max(key.midX - min(width, 52) / 2, safe.minX), safe.maxX - width)
        let above = key.minY - height - 6
        let y = above >= safe.minY ? above : min(key.maxY + 6, safe.maxY - height)
        tray.frame = CGRect(x: x, y: y, width: width, height: height)
        let backdrop = AccentBackdrop(frame: window.bounds)
        backdrop.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        backdrop.accessibilityIdentifier = "shared-accent-backdrop"
        backdrop.isAccessibilityElement = false
        backdrop.accessibilityElementsHidden = true
        backdrop.isUserInteractionEnabled = false
        backdrop.addAction(UIAction { [weak self] _ in self?.clearAccentSelection() }, for: .touchUpInside)
        backdrop.onDismiss = { [weak self] in self?.clearAccentSelection() }
        backdrop.addSubview(tray)
        window.addSubview(backdrop)
        tray.layoutIfNeeded()
        let uppercase = choices == SharedKeyboardGestures.accents(for: letter, uppercase: true)
        accentTray = AccentTray(touch: touch, key: letter, uppercase: uppercase, source: cap.touchFrame,
                                backdrop: backdrop, view: tray, options: options)
        UISelectionFeedbackGenerator().selectionChanged()
    }

    private func accentOption(at point: CGPoint, in tray: AccentTray) -> String? {
        let local = convert(point, to: tray.view)
        return tray.options.first { $0.frame.contains(local) }?.currentTitle
    }

    private func tapAccent(_ choice: String) {
        guard allowsAccents, let tray = accentTray, tray.touch == nil else { return }
        clearAccentSelection()
        apply(model.activateAccent(choice, for: tray.key, uppercase: tray.uppercase))
        refreshCaps()
    }

    private func clearAccentSelection() {
        accentHold?.cancel()
        accentHold = nil
        accentTray?.backdrop.removeFromSuperview()
        accentTray = nil
    }

    private func refreshAccentActions() {
        let shift: Bool? = allowsAccents && !model.primary.isDown && held.subtracting(.shift).isEmpty
            ? (held.contains(.shift) != capsLock) : nil
        guard shift != accentActionShift else { return }
        accentActionShift = shift
        for (target, button) in buttons {
            guard case .key(let key) = target, !SharedKeyboardGestures.accents(for: key, uppercase: false).isEmpty else { continue }
            let choices = shift.map { SharedKeyboardGestures.accents(for: key, uppercase: $0) } ?? []
            button.accessibilityHint = choices.isEmpty ? nil : "Accent choices are available in Actions."
            button.accessibilityCustomActions = choices.map { choice in
                UIAccessibilityCustomAction(name: "Type \(choice)") { [weak self] _ in
                    guard let self, self.allowsAccents else { return false }
                    let events = self.model.activateAccent(choice, for: key, uppercase: shift)
                    if !events.isEmpty { self.clearAccentSelection() }
                    self.apply(events)
                    self.refreshCaps()
                    return !events.isEmpty
                }
            }
        }
    }

    private func apply(_ events: [Output]) {
        for event in events {
            switch event {
            case .key(let key): keyReleased(key)
            case .accent(let text): send(.text(text))
            case .modifier(let usage, let down): modifier(usage, down: down)
            case .primary(let down): pointer(down ? .leftDown : .leftUp)
            case .dragDown:
                let action = PointerAction.dragDown(supported: practice != nil || currentClient?.hostFreshDrag == true)
                pointer(action, startsDrag: true)
            case .secondaryClick: pointer(.rightDown); pointer(.rightUp)
            case .escape:
                send(.key(hidUsage: 0x29, down: true, modifiers: 0))
                send(.key(hidUsage: 0x29, down: false, modifiers: 0))
            case .pointer(let delta):
                guard bounds.width > 0, bounds.height > 0 else { continue }
                catchUp()
                cursor.move(dx: delta.x / bounds.width * TrackpadSurface.travel,
                            dy: delta.y / bounds.height * TrackpadSurface.travel)
                pointer(.move)
            case .scrollBegan:
                catchUp()
                let reversed = practice == nil && StreamClient.reverseScrollOn
                scrollFactor = CGFloat(ScrollDirection.factor(.pad, reversed: reversed))
                publishCursor()
                send(.scrollGesture(.began, x: cursor.cursor.x, y: cursor.cursor.y))
            case .scroll(let delta):
                guard bounds.width > 0, bounds.height > 0 else { continue }
                send(.scroll(x: cursor.cursor.x, y: cursor.cursor.y,
                             dx: delta.x / bounds.width * scrollFactor, dy: delta.y / bounds.height * scrollFactor))
            case .scrollEnded: send(.scrollGesture(.ended, x: cursor.cursor.x, y: cursor.cursor.y))
            }
        }
    }

    private func keyReleased(_ key: String) {
        if key == Self.page { numbers.toggle(); buildKeys(); return }
        if cover != nil {
            // Local controls only run through their native buttons. They never type their names.
            if CoverKeyboard.Tool(rawValue: key) != nil { return }
            if key == CoverKeyboard.function { functionLayer.toggle(); buildKeys(); return }
            if key == CoverKeyboard.caps { capsLock.toggle(); refreshCaps(); return }
            if let usage = CoverKeyboard.usages[key] {
                send(.key(hidUsage: usage, down: true, modifiers: held.rawValue))
                send(.key(hidUsage: usage, down: false, modifiers: held.rawValue))
                return
            }
            if capsLock, key.count == 1, key.first?.isLetter == true {
                if held.isEmpty { send(.text(key.uppercased())) }
                else {
                    for event in SharedKeyTyping.events(key, held: held.union(.capsLock), usage: HIDKey.usage(for:)) { send(event) }
                }
                return
            }
        }
        for event in SharedKeyTyping.events(key, held: held, usage: HIDKey.usage(for:)) { send(event) }
    }

    private func modifier(_ usage: UInt16, down: Bool) {
        guard let flag = KeyModifiers.flag(forKey: usage) else { return }
        if down { modifierUsages.insert(usage); held.insert(flag) }
        else {
            modifierUsages.remove(usage)
            if !modifierUsages.contains(where: { KeyModifiers.flag(forKey: $0) == flag }) { held.remove(flag) }
        }
        send(.key(hidUsage: usage, down: down, modifiers: held.rawValue))
    }

    private func adoptAnchor() {
        if let practice {
            cursor.adopt(anchor: practice.anchor, reseeds: practice.reseed)
        } else if let f = currentClient?.pointerFeedState {
            cursor.adopt(anchor: f.anchor, reseeds: f.reseeds)
        }
    }

    private func catchUp() {
        if let practice {
            cursor.catchUp(anchor: practice.anchor, reseeds: practice.reseed)
        } else if let f = currentClient?.pointerFeedState {
            cursor.catchUp(anchor: f.anchor, reseeds: f.reseeds)
        }
    }

    private func pointer(_ action: PointerAction, startsDrag: Bool = false) {
        guard hasDestination else { return }
        catchUp()
        publishCursor()
        let event = InputEvent.pointer(action, x: cursor.cursor.x, y: cursor.cursor.y)
        if startsDrag, let client = currentClient { client.startSharedDrag(event) }
        else { send(event) }
    }

    private func publishCursor() {
        if practice != nil {
            practice?.anchor = cursor.cursor
        } else {
            currentClient?.setOwnPointer(cursor.cursor, from: .trackpad)
        }
    }

    private var currentClient: StreamClient? {
        // On a lost connection the host releases every key and button for that peer.
        // A view leaving late must never apply its final ups to a replacement connection.
        guard practice == nil, let client, client.connected, client.connectedAt == session else { return nil }
        return client
    }

    private var hasDestination: Bool { practice != nil || currentClient != nil }

    private func send(_ event: InputEvent) {
        if let practice {
            practice.send(event)
        } else {
            currentClient?.sendSessionInput(event)
        }
    }

    // MARK: Assistive activation

    @discardableResult
    private func activate(_ target: Target) -> Bool {
        guard active, hasDestination else { return false }
        adoptAnchor()
        let previous = model.primary
        let wasConfirmed = dragConfirmed
        let action = target == .secondary && previous.showsDrag ? .cancel : target
        let events = model.activate(action)
        apply(events)
        refreshCaps()
        if UIAccessibility.isVoiceOverRunning && previous != model.primary {
            let message = switch (previous, model.primary) {
            case (_, .latched): "Mouse held"
            case (_, .idle) where action == .cancel: "Drag canceled"
            case (.latched, .idle): wasConfirmed ? "Dropped" : "Mouse released"
            default: ""
            }
            if !message.isEmpty { UIAccessibility.post(notification: .announcement, argument: message) }
        }
        return !events.isEmpty
    }

    private func pointerActions(release: String) -> [UIAccessibilityCustomAction] {
        var actions: [UIAccessibilityCustomAction] = []
        if model.primary == .idle || model.primary == .latched {
            actions.append(.init(name: model.primary == .latched ? release : "Start drag") { [weak self] _ in
                self?.activate(.drag) ?? false
            })
        }
        if model.primary.showsDrag {
            actions.append(.init(name: "Cancel drag") { [weak self] _ in self?.activate(.cancel) ?? false })
        }
        for (label, dx, dy) in [("Move pointer left", -1, 0), ("Move pointer right", 1, 0),
                                 ("Move pointer up", 0, -1), ("Move pointer down", 0, 1)] {
            actions.append(.init(name: label) { [weak self] _ in
                guard let self, self.active, self.hasDestination else { return false }
                self.adoptAnchor()
                let step = 0.03 / TrackpadSurface.travel
                let delta = CGPoint(x: CGFloat(dx) * self.bounds.width * step, y: CGFloat(dy) * self.bounds.height * step)
                self.apply(self.model.assistiveMove(delta))
                self.refreshCaps()
                return true
            })
        }
        return actions
    }

    private func accessScroll(_ direction: CGFloat) -> Bool {
        guard active, hasDestination, !model.primary.isDown else { return false }
        adoptAnchor()
        apply([.scrollBegan, .scroll(CGPoint(x: 0, y: direction * bounds.height * 0.35)), .scrollEnded])
        return true
    }
}
