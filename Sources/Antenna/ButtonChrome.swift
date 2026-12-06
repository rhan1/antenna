import AppKit
import SwiftUI

/// Chrome for Antenna's small text buttons: the guide's filter bar and header buttons, the hover bar's
/// channel pills and Guide button, and the country picker rows.
///
/// One look, from Apple's macOS controls: a rounded rectangle with a 5 pt corner radius, a light gray fill and a
/// 0.5 pt hairline; an "on" button is filled teal with black text (black keeps about 8:1 contrast on teal; white
/// would be about 2.5:1). Dropdowns end in the up-down chevron of a macOS pop-up button. Type follows the macOS
/// text styles (Body 13 pt; the hover bar's Subheadline 11 pt, × 1.5 in full screen).
enum ChromeRole { case filter, header, hoverPill, hoverGuide, row }

enum ButtonChrome {
    static var teal: Color { TerminalTheme.on ? TerminalTheme.amber : Color(red: 0x2E / 255.0, green: 0xB8 / 255.0, blue: 0xB0 / 255.0) }
    static var cornerRadius: CGFloat { TerminalTheme.on ? 0 : 5 }
    static var fill: Color { TerminalTheme.on ? .clear : Color.white.opacity(0.12) }
    /// Over video the bar's glass is darker than a window background, so its buttons get a little more fill.
    static var hoverFill: Color { TerminalTheme.on ? .clear : Color.white.opacity(0.16) }
    static var hairline: Color { TerminalTheme.on ? TerminalTheme.green : Color.white.opacity(0.22) }
    static var hairlineWidth: CGFloat { TerminalTheme.on ? 1 : 0.5 }
}

/// Review option (`--theme terminal`): a phosphor-terminal look for an exploration render; off = today's look.
enum TerminalTheme {
    static var on = false
    static let green = Color(red: 0x33 / 255.0, green: 0xFF / 255.0, blue: 0x66 / 255.0)
    static let dimGreen = Color(red: 0x1E / 255.0, green: 0x8F / 255.0, blue: 0x3A / 255.0)
    static let amber = Color(red: 0xFF / 255.0, green: 0xB0 / 255.0, blue: 0)
    static let nsGreen = NSColor(srgbRed: 0x33 / 255.0, green: 0xFF / 255.0, blue: 0x66 / 255.0, alpha: 1)
    static let nsDimGreen = NSColor(srgbRed: 0x1E / 255.0, green: 0x8F / 255.0, blue: 0x3A / 255.0, alpha: 1)
    static let nsAmber = NSColor(srgbRed: 1, green: 0xB0 / 255.0, blue: 0, alpha: 1)
    /// A button's words: as written, or `[ WORDS ]` in the terminal look.
    static func label(_ text: String) -> String { on ? "[ \(text.uppercased()) ]" : text }
}

extension ShapeStyle where Self == Color {
    /// Text and glyph color: white, or phosphor green in the terminal look.
    static var ink: Color { TerminalTheme.on ? TerminalTheme.green : .white }
}

/// Font, padding, text color and background of one button label.
struct ChromeLabel: ViewModifier {
    let role: ChromeRole
    var active = false
    var scale: CGFloat = 1

    private var font: Font {
        switch role {
        case .filter, .header, .row: .system(size: 13, weight: role == .row ? .regular : .medium, design: design)
        case .hoverPill: .system(size: 11 * scale, weight: .medium, design: design)
        case .hoverGuide: .system(size: 11 * scale, weight: .semibold, design: design)
        }
    }

    private var design: Font.Design { TerminalTheme.on ? .monospaced : .default }

    private var padding: (h: CGFloat, v: CGFloat) {
        switch role {
        case .filter, .header: (10, 5)
        case .hoverPill: (6 * scale, 2 * scale)
        case .hoverGuide: (7 * scale, 2 * scale)
        case .row: (8, 5)
        }
    }

    @ViewBuilder func body(content: Content) -> some View {
        // Chrome labels never wrap: a narrow window shortens the row around them, not the words inside.
        // Picker rows keep their full width (their highlight spans the list).
        let text = content.font(font)
            .lineLimit(1)
            .fixedSize(horizontal: role != .row, vertical: false)
            .padding(.horizontal, padding.h).padding(.vertical, padding.v)
            .contentShape(Rectangle())
            .background(ChromeBackground(role: role, active: active, scale: scale))
        if active {
            text.foregroundStyle(.black)
        } else if role == .row {
            text // inherits the popover's label color
        } else {
            text.foregroundStyle(.ink)
        }
    }
}

/// The shape behind a label; also used alone behind the guide header's Cast button.
struct ChromeBackground: View {
    let role: ChromeRole
    var active = false
    var scale: CGFloat = 1

    var body: some View {
        let hover = role == .hoverPill || role == .hoverGuide
        let shape = RoundedRectangle(cornerRadius: ButtonChrome.cornerRadius * (hover ? scale : 1), style: .continuous)
        if role == .row {
            shape.fill(active ? ButtonChrome.teal : .clear)
        } else {
            shape.fill(active ? ButtonChrome.teal : (hover ? ButtonChrome.hoverFill : ButtonChrome.fill))
                .overlay(shape.strokeBorder(active ? .clear : ButtonChrome.hairline, lineWidth: ButtonChrome.hairlineWidth))
        }
    }
}

/// A dropdown's label: the title and the up-down chevron of a macOS pop-up button.
struct ChromeMenuLabel: View {
    let title: String

    var body: some View {
        HStack(spacing: 5) {
            Text(title)
            Image(systemName: "chevron.up.chevron.down")
                .font(.system(size: 9, weight: .semibold))
                .accessibilityHidden(true)
        }
    }
}

extension View {
    func chrome(_ role: ChromeRole, active: Bool = false, scale: CGFloat = 1) -> some View {
        modifier(ChromeLabel(role: role, active: active, scale: scale))
    }

    /// The button style for chrome labels: the label draws its own shape.
    func chromeButton() -> some View {
        buttonStyle(.plain)
    }

    /// The filter dropdowns: a system menu that shows the chrome label (which draws its own chevron).
    func chromeMenu() -> some View {
        menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
    }
}
