import AppKit

enum BarStyle: String, CaseIterable {
    case text, bars
    var title: String { self == .text ? "Percent Left" : "Fill Bars" }
    // Fill bars unless the user picked a style in the menu.
    static func stored(in defaults: UserDefaults) -> BarStyle {
        BarStyle(rawValue: defaults.string(forKey: "barStyle") ?? "") ?? .bars
    }
    static var saved: BarStyle {
        get { stored(in: .standard) }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: "barStyle") }
    }
}

// Green normally, yellow below 25% left, red below 10% left.
func levelColor(_ left: Double) -> NSColor {
    left < 10 ? .systemRed : left < 25 ? .systemYellow : .systemGreen
}

// The status item shows exactly two numbers as % left.
@MainActor
func renderStatus(_ button: NSStatusBarButton, usage: Usage?, style: BarStyle, stale: Bool) {
    let pair = usage?.headline ?? [("W", nil), ("F", nil)]
    button.toolTip = pair.map { "\($0.window?.title ?? $0.label): \($0.window?.leftText ?? "–") left" }.joined(separator: "\n")
    button.appearsDisabled = stale
    if style == .bars {
        button.title = ""
        button.attributedTitle = NSAttributedString()
        button.image = barsImage(pair.map { $0.window?.left })
        return
    }
    button.image = nil
    button.attributedTitle = statusText(pair)
}

func statusText(_ pair: [(label: String, window: Limit?)]) -> NSAttributedString {
    let label: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9, weight: .semibold),
                                                 .foregroundColor: NSColor.secondaryLabelColor, .baselineOffset: 1]
    let value: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)]
    let text = NSMutableAttributedString()
    for (index, item) in pair.enumerated() {
        if index > 0 { text.append(NSAttributedString(string: "  ", attributes: value)) }
        text.append(NSAttributedString(string: item.label + " ", attributes: label))
        text.append(NSAttributedString(string: item.window?.leftText ?? "–", attributes: value))
    }
    return text
}

// Two stacked tiny bars, filled by % left. A template image, so it follows
// the menu bar's light/dark tint like the system icons.
func barsImage(_ values: [Double?]) -> NSImage {
    let image = NSImage(size: NSSize(width: 26, height: 16), flipped: true) { rect in
        for (index, value) in values.prefix(2).enumerated() {
            let bar = NSRect(x: 1, y: 3 + CGFloat(index) * 6.5, width: rect.width - 2, height: 4)
            NSColor.black.withAlphaComponent(0.3).setFill()
            NSBezierPath(roundedRect: bar, xRadius: 2, yRadius: 2).fill()
            guard let value, value > 0 else { continue }
            var fill = bar
            fill.size.width = max(bar.height, bar.width * CGFloat(value / 100))
            NSColor.black.setFill()
            NSBezierPath(roundedRect: fill, xRadius: 2, yRadius: 2).fill()
        }
        return true
    }
    image.isTemplate = true
    return image
}

// Dropdown row: window name and % left, a coloured bar, reset countdown and clock.
final class LimitRowView: NSView {
    static let height: CGFloat = 54
    private let limit: Limit

    init(limit: Limit, width: CGFloat = 280) {
        self.limit = limit
        super.init(frame: NSRect(x: 0, y: 0, width: width, height: LimitRowView.height))
        autoresizingMask = [.width]
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityLabel("\(limit.title), \(limit.leftText) left, \(resetText)")
    }
    required init?(coder: NSCoder) { fatalError("unused") }
    override var isFlipped: Bool { true }
    override var allowsVibrancy: Bool { false }

    private var resetText: String {
        guard let reset = limit.resetsAt else { return "Reset unknown" }
        let seconds = reset.timeIntervalSinceNow
        return seconds <= 0 ? "Resetting" : "Resets in \(countdown(seconds)) · \(clock(reset))"
    }

    override func draw(_ dirtyRect: NSRect) {
        let left: CGFloat = 20, right = bounds.width - 16, width = right - left
        let bold = NSFont.systemFont(ofSize: 13, weight: .semibold)
        draw(limit.title, font: bold, color: .labelColor, x: left, y: 6)
        draw(limit.leftText + " left", font: .monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
             color: .labelColor, right: right, y: 6)
        let bar = NSRect(x: left, y: 26, width: width, height: 6)
        NSColor.quaternaryLabelColor.setFill()
        NSBezierPath(roundedRect: bar, xRadius: 3, yRadius: 3).fill()
        if let value = limit.left, value > 0 {
            var fill = bar
            fill.size.width = max(bar.height, bar.width * CGFloat(value / 100))
            levelColor(value).setFill()
            NSBezierPath(roundedRect: fill, xRadius: 3, yRadius: 3).fill()
        }
        draw(resetText, font: .monospacedDigitSystemFont(ofSize: 11, weight: .regular), color: .secondaryLabelColor, x: left, y: 36)
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, x: CGFloat, y: CGFloat) {
        (text as NSString).draw(at: NSPoint(x: x, y: y), withAttributes: [.font: font, .foregroundColor: color])
    }

    private func draw(_ text: String, font: NSFont, color: NSColor, right: CGFloat, y: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: color]
        let size = (text as NSString).size(withAttributes: attributes)
        (text as NSString).draw(at: NSPoint(x: right - size.width, y: y), withAttributes: attributes)
    }
}
