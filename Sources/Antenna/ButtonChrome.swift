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
    static let nsTeal = NSColor(srgbRed: 0x2E / 255.0, green: 0xB8 / 255.0, blue: 0xB0 / 255.0, alpha: 1)
    static let teal = Color(nsColor: nsTeal)
    static let cornerRadius: CGFloat = 5
    static let fill = Color.white.opacity(0.12)
    /// Over video the bar's glass is darker than a window background, so its buttons get a little more fill.
    static let hoverFill = Color.white.opacity(0.16)
    static let hairline = Color.white.opacity(0.22)
    static let hairlineWidth: CGFloat = 0.5
}

/// Font, padding, text color and background of one button label.
struct ChromeLabel: ViewModifier {
    let role: ChromeRole
    var active = false
    var scale: CGFloat = 1

    private var font: Font {
        switch role {
        case .filter, .header, .row: .system(size: 13, weight: role == .row ? .regular : .medium)
        case .hoverPill: .system(size: 11 * scale, weight: .medium)
        case .hoverGuide: .system(size: 11 * scale, weight: .semibold)
        }
    }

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
            text.foregroundStyle(.white)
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
