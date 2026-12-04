import UIKit

/// The full cover keyboard uses the same targets as the compact and practice keyboards.
struct KeyboardCap {
    typealias Target = SharedKeyboardGestures.Target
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

enum CoverKeyboard {
    enum Tool: String, CaseIterable {
        case close, write, split, menus, apps, settings, system
    }

    struct Actions {
        let isAvailable: (Tool) -> Bool
        let perform: (Tool) -> Void
        let menuChanged: (Bool) -> Void
        let restoreAppsFocus: Bool
        let obscured: Bool
    }

    static let navy = UIColor(red: 0.060, green: 0.080, blue: 0.124, alpha: 1)
    static let key = UIColor(red: 0.148, green: 0.177, blue: 0.240, alpha: 1)
    static let utility = UIColor(red: 0.112, green: 0.137, blue: 0.195, alpha: 1)
    static let ink = UIColor(red: 0.91, green: 0.935, blue: 0.99, alpha: 1)
    static let secondaryInk = UIColor(red: 0.63, green: 0.69, blue: 0.80, alpha: 1)
    static let amber = UIColor(red: 1, green: 0.78, blue: 0.34, alpha: 1)
    static let green = UIColor(red: 0.56, green: 0.91, blue: 0.71, alpha: 1)
    static let blue = UIColor(red: 0.56, green: 0.79, blue: 1, alpha: 1)
    static let caps = "caps-lock"
    static let function = "function-layer"
    static let up = "Up arrow"
    static let down = "Down arrow"

    static let usages: [String: UInt16] = {
        var result: [String: UInt16] = ["Escape": 0x29, "Tab": 0x2B, "Left arrow": 0x50,
                                        "Right arrow": 0x4F, up: 0x52, down: 0x51]
        for index in 1...12 { result["F\(index)"] = UInt16(0x39 + index) }
        return result
    }()

    static func rows(functions: Bool) -> [[KeyboardCap]] {
        typealias Cap = KeyboardCap
        func chars(_ text: String) -> [Cap] {
            text.map { Cap(.key(String($0)), String($0)) }
        }
        func tool(_ tool: Tool, _ label: String, _ symbol: String, _ weight: CGFloat = 1) -> Cap {
            Cap(.key(tool.rawValue), "", label: label, weight: weight, symbol: symbol)
        }
        func special(_ label: String, _ symbol: String, _ width: CGFloat = 1) -> Cap {
            Cap(.key(label), "", label: label, weight: width, symbol: symbol)
        }
        func modifier(_ usage: UInt16, _ label: String, _ icon: String, _ weight: CGFloat = 1) -> Cap {
            Cap(.modifier(usage), "", label: label, weight: weight, symbol: icon)
        }
        let numberKeys = functions
            ? (1...12).map { Cap(.key("F\($0)"), "F\($0)") }
            : chars("1234567890-=")
        return [
            [tool(.close, "Close input controls", "keyboard.chevron.compact.down"),
             Cap(.key("Escape"), "esc", label: "Escape"),
             tool(.write, "Write", "square.and.pencil"),
             tool(.split, "Show Mac and keyboard", "rectangle.split.2x1"),
             Cap(.primary, "Click", label: "Primary click", symbol: "cursorarrow.click"),
             Cap(.drag, "Drag", label: "Drag", symbol: "hand.draw"),
             Cap(.secondary, "Right click", label: "Secondary click", symbol: "computermouse"),
             tool(.menus, "Mac menus", "menubar.rectangle"),
             tool(.apps, "Open the app list", "magnifyingglass"),
             Cap(.key(function), "fn", label: "Function keys"),
             tool(.settings, "Settings", "gearshape")],
            chars("`") + numberKeys + [Cap(.key("\u{8}"), "", label: "Delete", weight: 1.55, symbol: "delete.left")],
            [special("Tab", "arrow.right.to.line", 1.46)] + chars("qwertyuiop[]\\"),
            [Cap(.key(caps), "", label: "Caps Lock", weight: 1.76, symbol: "capslock")] + chars("asdfghjkl;'") +
                [Cap(.key("\n"), "", label: "Return", weight: 1.80, symbol: "return")],
            [modifier(0xE1, "Shift", "shift", 2.12)] + chars("zxcvbnm,./") + [modifier(0xE5, "Right Shift", "shift", 2.4)],
            [tool(.system, "System keyboard and dictation", "mic.fill", 1.30),
             modifier(0xE0, "Control", "control"), modifier(0xE2, "Option", "option"), modifier(0xE3, "Command", "command", 1.12),
             Cap(.key(" "), "", label: "Space", weight: 3.64),
             modifier(0xE7, "Right Command", "command", 1.12), modifier(0xE6, "Right Option", "option"),
             special("Left arrow", "arrowtriangle.left.fill"), special(up, "arrowtriangle.up.fill"),
             special(down, "arrowtriangle.down.fill"), special("Right arrow", "arrowtriangle.right.fill")]
        ]
    }

    /// Up and Down share one column. Each rectangular touch zone includes its visual gutter.
    static func boxes(_ rows: [[KeyboardCap]], in bounds: CGRect, avoiding occlusions: [CGRect]) -> [[CGRect]] {
        let toolbarHeight = min(70, max(44, bounds.height * 0.13), bounds.height / 5)
        let rowHeight = (bounds.height - toolbarHeight) / 5
        return rows.enumerated().map { rowIndex, row in
            let width = row.reduce(0) { $0 + ($1.label == down ? 0 : $1.weight) }
            let y = rowIndex == 0 ? 0 : toolbarHeight + CGFloat(rowIndex - 1) * rowHeight
            let height = rowIndex == 0 ? toolbarHeight : rowHeight
            let strip = CGRect(x: 0, y: y, width: bounds.width, height: height)
            var left: CGFloat = 0
            var right = bounds.width
            for hole in occlusions where hole.intersects(strip) {
                if hole.midX > strip.midX { right = min(right, hole.minX) }
                else { left = max(left, hole.maxX) }
            }
            let unit = max(0, right - left) / width
            var x = left
            return row.map { cap in
                let stacked = cap.label == up || cap.label == down
                let box = CGRect(x: x, y: y + (cap.label == down ? height / 2 : 0), width: unit * cap.weight,
                                 height: stacked ? height / 2 : height)
                if cap.label != up { x = box.maxX }
                return box
            }
        }
    }

    static func alternate(_ key: String) -> String? {
        guard key.count == 1, let character = key.first, character.isPunctuation || character.isNumber ||
                character.isSymbol else { return nil }
        return SharedKeyTyping.legend(key, shift: true)
    }
}

/// Artwork is a noninteractive child. The original UIButton owns its hit area and assistive action.
final class CoverKeyFace: UIView {
    private let main = UILabel()
    private let alternate = UILabel()
    private let icon = UIImageView()
    private var toolbar = false
    private var shortSymbol = false
    private struct Appearance: Equatable {
        let title: String
        let shifted: Bool
        let selected: Bool
        let enabled: Bool
        let dragging: Bool
        let cancel: Bool
        let confirmed: Bool
    }
    private var previous: Appearance?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        isAccessibilityElement = false
        for label in [main, alternate] {
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.7
            addSubview(label)
        }
        icon.contentMode = .scaleAspectFit
        addSubview(icon)
    }

    required init?(coder: NSCoder) { nil }

    func update(_ cap: KeyboardCap, title: String, shifted: Bool, selected: Bool, enabled: Bool,
                toolbar: Bool, primary: SharedKeyboardGestures.Primary, confirmed: Bool) {
        let dragging = cap.target == .drag && primary.showsDrag
        let cancel = cap.target == .secondary && primary.showsDrag
        let state = Appearance(title: title, shifted: shifted, selected: selected, enabled: enabled,
                               dragging: dragging, cancel: cancel, confirmed: dragging && confirmed)
        guard state != previous else { return }
        previous = state
        self.toolbar = toolbar
        let tool: CoverKeyboard.Tool?
        if case let .key(key) = cap.target { tool = .init(rawValue: key) } else { tool = nil }
        var ink = toolbar || cap.symbol != nil ? CoverKeyboard.secondaryInk : CoverKeyboard.ink
        var fill = toolbar || cap.symbol != nil ? CoverKeyboard.utility : CoverKeyboard.key
        switch tool {
        case .close, .settings: ink = CoverKeyboard.amber
        case .write:
            ink = .init(red: 1, green: 0.82, blue: 0.68, alpha: 1)
            fill = .init(red: 0.44, green: 0.23, blue: 0.18, alpha: 1)
        case .split:
            ink = CoverKeyboard.blue
            fill = .init(red: 0.13, green: 0.25, blue: 0.40, alpha: 1)
        case .system: ink = CoverKeyboard.green; fill = .init(red: 0.12, green: 0.24, blue: 0.21, alpha: 1)
        default: break
        }
        if toolbar && [.primary, .drag, .secondary].contains(cap.target) { fill = .clear }
        if dragging { ink = confirmed ? CoverKeyboard.green : CoverKeyboard.amber }
        if cancel { ink = CoverKeyboard.amber }
        if selected && !dragging {
            fill = CoverKeyboard.blue
            ink = CoverKeyboard.navy
        }
        alpha = enabled ? 1 : 0.38
        backgroundColor = fill
        main.textColor = ink
        alternate.textColor = selected ? ink : CoverKeyboard.secondaryInk
        icon.tintColor = ink
        var glyph = cap.symbol
        if cancel { glyph = "xmark" }
        if dragging { glyph = confirmed ? "doc.fill" : "lock.fill" }
        let secondary = CoverKeyboard.alternate(cap.title)
        alternate.text = secondary.map { shifted ? cap.title : $0 }
        main.text = glyph == nil ? title : nil
        shortSymbol = cap.label.hasSuffix("arrow")
        icon.image = glyph.flatMap { UIImage(systemName: $0) }
        layer.cornerCurve = .continuous
        layer.borderWidth = toolbar ? 0 : 0.5
        layer.borderColor = UIColor.white.withAlphaComponent(selected ? 0.32 : 0.08).cgColor
        layer.shadowColor = UIColor.black.cgColor
        layer.shadowOffset = .init(width: 0, height: 1.5)
        layer.shadowOpacity = toolbar ? 0 : 0.46
        layer.shadowRadius = 0.9
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        layer.cornerRadius = min(12, max(5, min(bounds.width, bounds.height) * 0.23))
        layer.shadowPath = UIBezierPath(roundedRect: bounds, cornerRadius: layer.cornerRadius).cgPath
        let size = min(30, max(14, bounds.width * 0.69), bounds.height * 0.44)
        let primarySize = toolbar ? min(19, size) : size
        main.font = .systemFont(ofSize: primarySize, weight: .regular)
        let offset = alternate.text == nil ? 0 : min(7, bounds.height * 0.11)
        main.frame = bounds.insetBy(dx: 1, dy: 0).offsetBy(dx: 0, dy: offset)
        let upperSize = min(15, max(10, size * 0.58))
        alternate.font = .systemFont(ofSize: upperSize, weight: .medium)
        alternate.frame = CGRect(x: 1, y: bounds.midY - offset - primarySize * 0.70,
                                 width: max(0, bounds.width - 2), height: upperSize * 1.3)
        let symbolSize = min(shortSymbol ? 12 : 25, bounds.width * (shortSymbol ? 0.34 : toolbar ? 0.72 : 0.60), bounds.height * 0.51)
        icon.frame = CGRect(x: (bounds.width - symbolSize) / 2, y: (bounds.height - symbolSize) / 2,
                            width: symbolSize, height: symbolSize)
    }
}
