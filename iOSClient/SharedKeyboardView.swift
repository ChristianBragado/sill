import SwiftUI
import StreamProtocol

struct SharedKeyboardView: UIViewRepresentable {
    @ObservedObject var client: StreamClient
    @Environment(\.scenePhase) private var scenePhase

    func makeUIView(context: Context) -> SharedKeyboardSurface { SharedKeyboardSurface() }

    func updateUIView(_ view: SharedKeyboardSurface, context: Context) {
        view.bind(client, active: scenePhase == .active && client.connected && !client.lockView)
    }

    static func dismantleUIView(_ view: SharedKeyboardSurface, coordinator: ()) { view.cancelInput() }
}

/// The entire keyboard is one multitouch surface. The visible caps are also individually
/// activatable accessibility elements, so VoiceOver does not need to simulate raw touches.
final class SharedKeyboardSurface: UIView {
    private typealias Target = SharedKeyboardGestures.Target
    private typealias Output = SharedKeyboardGestures.Output

    private struct Cap {
        let target: Target
        let title: String
        let label: String
        let weight: CGFloat
        let symbol: String?
        init(_ target: Target, _ title: String, label: String? = nil, weight: CGFloat = 1, symbol: String? = nil) {
            self.target = target
            self.title = title
            self.label = label ?? title
            self.weight = weight
            self.symbol = symbol
        }
    }

    private var model = SharedKeyboardGestures()
    private weak var client: StreamClient?
    private var session: Date?
    private var active = false
    private var ids: [ObjectIdentifier: Int] = [:]
    private var nextID = 0
    private var cursor = PadCursor()
    private var scrollFactor: CGFloat = 1
    private var held: KeyModifiers = []
    private var accessibleModifiers: KeyModifiers = []
    private var accessibleDrag = false
    private var numbers = false
    private var rows: [[Cap]] = []
    private var buttons: [Target: UIButton] = [:]
    private var hitZones: [(CGRect, Target)] = []
    private let hint = UILabel()
    private let extraPad = UIView()
    private var previousSize = CGSize.zero
    private static let page = "symbols"
    private static let shiftedPunctuation = Dictionary(uniqueKeysWithValues: zip(
        Array("1234567890-=[]\\;',./`"), Array("!@#$%^&*()_+{}|:\"<>?~")))

    override init(frame: CGRect) {
        super.init(frame: frame)
        isMultipleTouchEnabled = true
        isAccessibilityElement = false
        extraPad.backgroundColor = UIColor(Palette.trackpad)
        extraPad.layer.cornerRadius = 12
        extraPad.layer.cornerCurve = .continuous
        addSubview(extraPad)
        hint.text = "Tap to type · Slide to point · Two fingers to scroll"
        hint.font = .preferredFont(forTextStyle: .footnote)
        hint.adjustsFontForContentSizeCategory = true
        hint.adjustsFontSizeToFitWidth = true
        hint.minimumScaleFactor = 0.7
        hint.textAlignment = .center
        hint.textColor = UIColor(Palette.muted)
        addSubview(hint)
        buildKeys()
        NotificationCenter.default.addObserver(self, selector: #selector(cancelInput),
                                               name: UIApplication.willResignActiveNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    func bind(_ client: StreamClient, active: Bool) {
        if self.client !== client || session != client.connectedAt {
            cancelInput()
            self.client = client
            session = client.connectedAt
            cursor = PadCursor()
        }
        if !active && self.active { cancelInput() }
        self.active = active
        isUserInteractionEnabled = active
        accessibilityElementsHidden = !active
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { cancelInput() }
    }

    @objc func cancelInput() {
        apply(model.cancelAll())
        if accessibleDrag { pointer(.leftUp) }
        accessibleDrag = false
        releaseAccessibleModifiers()
        ids.removeAll()
        client?.trackpadFingers(0)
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
        rows = [
            characters(numbers ? "1234567890" : "qwertyuiop"),
            characters(numbers ? "-=[]\\;'`/" : "asdfghjkl"),
            [Cap(.modifier(0xE1), "⇧", label: "Shift", weight: 1.45, symbol: "shift")] +
                characters(numbers ? ".,?!" : "zxcvbnm") +
                [Cap(.key("\u{8}"), "⌫", label: "Delete", weight: 1.45, symbol: "delete.left")],
            [Cap(.key(Self.page), numbers ? "ABC" : "123", label: numbers ? "Letters" : "Numbers and punctuation", weight: 1.25),
             modifier(0xE0, "⌃", "Control"), modifier(0xE2, "⌥", "Option"), modifier(0xE3, "⌘", "Command"),
             Cap(.key(" "), "space", label: "Space", weight: 3.5),
             Cap(.key("\n"), "↵", label: "Return", weight: 1.6, symbol: "return")],
            [Cap(.primary, "Click", label: "Primary click"), Cap(.secondary, "Right click", label: "Secondary click")]
        ]
        for button in buttons.values { button.removeFromSuperview() }
        buttons.removeAll()
        for cap in rows.joined() {
            let button = UIButton(type: .custom)
            button.layer.cornerCurve = .continuous
            button.layer.cornerRadius = 7
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.65
            button.isAccessibilityElement = true
            button.accessibilityIdentifier = "shared-key-" + cap.label
            button.accessibilityLabel = cap.label
            button.accessibilityTraits = .keyboardKey
            button.addAction(UIAction { [weak self] _ in self?.activate(cap.target) }, for: .primaryActionTriggered)
            if let symbol = cap.symbol {
                button.setImage(UIImage(systemName: symbol), for: .normal)
            }
            switch cap.target {
            case .modifier:
                button.accessibilityHint = "Activate to apply to the next key or click."
            case .primary:
                button.accessibilityTraits = .button
                button.accessibilityHint = "Hold while sliding another finger to drag."
                button.accessibilityCustomActions = pointerActions()
            case .secondary:
                button.accessibilityTraits = .button
                button.accessibilityCustomActions = [.init(name: "Scroll up") { [weak self] _ in self?.accessScroll(-1) ?? false },
                                                     .init(name: "Scroll down") { [weak self] _ in self?.accessScroll(1) ?? false }]
            default: break
            }
            addSubview(button)
            buttons[cap.target] = button
        }
        refreshCaps()
        let ordered = rows.joined().compactMap { buttons[$0.target] }
        accessibilityElements = (ordered as [UIView]) + [hint]
        setNeedsLayout()
    }

    private func refreshCaps() {
        let shift = held.contains(.shift)
        for cap in rows.joined() {
            guard let button = buttons[cap.target] else { continue }
            var title = cap.title
            var selected = model.highlighted.contains(cap.target)
            var special = true
            switch cap.target {
            case .key(let key) where key.count == 1 && key != " " && key != "\n" && key != "\u{8}":
                special = false
                title = shifted(key, shift)
                button.accessibilityLabel = title
            case .modifier(let usage):
                selected = KeyModifiers.flag(forKey: usage).map { held.contains($0) } ?? false
                button.accessibilityValue = selected ? "On" : "Off"
            case .primary: selected = selected || accessibleDrag
            default: break
            }
            if cap.symbol == nil { button.setTitle(title, for: .normal) }
            let ink = selected ? UIColor.black : UIColor(Palette.text)
            button.setTitleColor(ink, for: .normal)
            button.tintColor = ink
            button.backgroundColor = selected ? UIColor(Palette.accent) : UIColor(special ? Palette.control : Palette.thumbTitleBar)
        }
    }

    private func shifted(_ key: String, _ shift: Bool) -> String {
        guard shift else { return key }
        if let c = key.first, let shifted = Self.shiftedPunctuation[c] { return String(shifted) }
        return key.uppercased()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if previousSize != bounds.size {
            if previousSize != .zero { cancelInput() }
            previousSize = bounds.size
        }
        hitZones.removeAll(keepingCapacity: true)
        let hintHeight = min(22, bounds.height * 0.085)
        // The right page of a half-open book can be taller than a keyboard.
        // Use that spare area for pointing instead of stretching the caps vertically.
        let rowHeight = min(64, max(0, bounds.height - hintHeight) / CGFloat(rows.count))
        let spare = bounds.height - rowHeight * CGFloat(rows.count)
        let hasWell = spare > 54
        let keyTop = hasWell ? spare : max(0, spare - hintHeight) / 2
        extraPad.isHidden = !hasWell
        extraPad.frame = CGRect(x: 2, y: 2, width: max(0, bounds.width - 4), height: max(0, spare - 6))
        hint.frame = CGRect(x: 0, y: hasWell ? (spare - hintHeight) / 2 : bounds.height - hintHeight,
                            width: bounds.width, height: hintHeight)
        for (i, row) in rows.enumerated() {
            let inset: CGFloat = i == 1 ? bounds.width * 0.042 : 0
            let unit = (bounds.width - 2 * inset) / row.reduce(0) { $0 + $1.weight }
            var x = inset
            for cap in row {
                let box = CGRect(x: x, y: keyTop + CGFloat(i) * rowHeight, width: unit * cap.weight, height: rowHeight)
                let button = buttons[cap.target]!
                button.frame = box.insetBy(dx: min(2, box.width / 10), dy: min(2.5, rowHeight / 10))
                let size = min(25, max(14, rowHeight * 0.46))
                button.titleLabel?.font = .systemFont(ofSize: cap.title.count > 2 ? min(size, 17) : size)
                hitZones.append((box, cap.target))
                x = box.maxX
            }
        }
    }

    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        guard active, !isHidden, alpha > 0, self.point(inside: point, with: event) else { return nil }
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
        if ids.isEmpty { adoptAnchor() }
        let landings = touches.map { touch in
            let point = touch.location(in: self)
            let target = hitZones.first { $0.0.contains(point) }?.1 ?? .surface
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
            apply(model.began(nextID, at: point, target: target))
        }
        client?.trackpadFingers(ids.count)
        refreshCaps()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        let highlights = model.highlighted
        apply(model.moved(locations(touches)))
        if highlights != model.highlighted { refreshCaps() }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) {
        apply(model.ended(locations(touches)))
        for touch in touches { ids.removeValue(forKey: ObjectIdentifier(touch)) }
        client?.trackpadFingers(ids.count)
        refreshCaps()
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { cancelInput() }

    private func apply(_ events: [Output]) {
        for event in events {
            switch event {
            case .key(let key): keyReleased(key)
            case .modifier(let usage, let down): modifier(usage, down: down)
            case .primary(let down): pointer(down ? .leftDown : .leftUp)
            case .secondaryClick: pointer(.rightDown); pointer(.rightUp)
            case .pointer(let delta):
                guard bounds.width > 0, bounds.height > 0 else { continue }
                catchUp()
                cursor.move(dx: delta.x / bounds.width * TrackpadSurface.travel,
                            dy: delta.y / bounds.height * TrackpadSurface.travel)
                pointer(.move)
            case .scrollBegan:
                catchUp()
                scrollFactor = CGFloat(ScrollDirection.factor(.pad, reversed: StreamClient.reverseScrollOn))
                client?.setOwnPointer(cursor.cursor, from: .trackpad)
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
        // Committed text releases host-held modifiers. While Shift is down, send
        // the physical key so a subsequent Shift-click remains a modified click.
        if held.isEmpty, key != "\u{8}", key != "\n" {
            send(.text(key))
        } else if let character = key.first {
            // A shifted symbol has the physical usage of its unshifted US key.
            let unshifted = Self.shiftedPunctuation.first { $0.value == character }?.key ?? character
            if let usage = HIDKey.usage(for: unshifted) {
                let flags = held.union(unshifted == character ? [] : .shift).rawValue
                send(.key(hidUsage: usage, down: true, modifiers: flags))
                send(.key(hidUsage: usage, down: false, modifiers: flags))
            }
        }
    }

    private func modifier(_ usage: UInt16, down: Bool) {
        guard let flag = KeyModifiers.flag(forKey: usage) else { return }
        if down { held.insert(flag) } else { held.remove(flag) }
        send(.key(hidUsage: usage, down: down, modifiers: held.rawValue))
    }

    private func adoptAnchor() {
        if let f = client?.pointerFeedState { cursor.adopt(anchor: f.anchor, reseeds: f.reseeds) }
    }

    private func catchUp() {
        if let f = client?.pointerFeedState { cursor.catchUp(anchor: f.anchor, reseeds: f.reseeds) }
    }

    private func pointer(_ action: PointerAction) {
        catchUp()
        client?.setOwnPointer(cursor.cursor, from: .trackpad)
        send(.pointer(action, x: cursor.cursor.x, y: cursor.cursor.y))
    }

    private func send(_ event: InputEvent) {
        // On a lost connection the host releases every key and button for that peer.
        // A view leaving late must never apply its final ups to a replacement connection.
        guard let client, client.connected, client.connectedAt == session else { return }
        client.sendInput(event)
    }

    // MARK: Assistive activation

    private func activate(_ target: Target) {
        guard active else { return }
        adoptAnchor()
        switch target {
        case .modifier(let usage):
            guard let flag = KeyModifiers.flag(forKey: usage) else { return }
            let down = !accessibleModifiers.contains(flag)
            if down { accessibleModifiers.insert(flag) } else { accessibleModifiers.remove(flag) }
            modifier(usage, down: down)
        case .key(let key):
            keyReleased(key)
            releaseAccessibleModifiers()
        case .primary:
            if accessibleDrag { pointer(.leftUp); accessibleDrag = false }
            else { pointer(.leftDown); pointer(.leftUp) }
            releaseAccessibleModifiers()
        case .secondary: pointer(.rightDown); pointer(.rightUp); releaseAccessibleModifiers()
        case .surface: break
        }
        refreshCaps()
    }

    private func releaseAccessibleModifiers() {
        for key in accessibleModifiers.keys.reversed() { modifier(key.usage, down: false) }
        accessibleModifiers = []
    }

    private func pointerActions() -> [UIAccessibilityCustomAction] {
        var actions = [UIAccessibilityCustomAction(name: "Start or end drag") { [weak self] _ in
            guard let self, self.active else { return false }
            self.adoptAnchor()
            self.accessibleDrag.toggle()
            self.pointer(self.accessibleDrag ? .leftDown : .leftUp)
            if !self.accessibleDrag { self.releaseAccessibleModifiers() }
            self.refreshCaps()
            return true
        }]
        for (label, dx, dy) in [("Move pointer left", -1, 0), ("Move pointer right", 1, 0),
                                 ("Move pointer up", 0, -1), ("Move pointer down", 0, 1)] {
            actions.append(.init(name: label) { [weak self] _ in
                guard let self, self.active else { return false }
                self.adoptAnchor()
                self.cursor.move(dx: Double(dx) * 0.03, dy: Double(dy) * 0.03)
                self.pointer(.move)
                return true
            })
        }
        return actions
    }

    private func accessScroll(_ direction: CGFloat) -> Bool {
        guard active else { return false }
        adoptAnchor()
        apply([.scrollBegan, .scroll(CGPoint(x: 0, y: direction * bounds.height * 0.35)), .scrollEnded])
        return true
    }
}
