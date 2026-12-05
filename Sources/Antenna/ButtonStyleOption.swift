import SwiftUI

/// Chrome for Antenna's small text buttons: the guide's filter bar and header buttons, the hover bar's
/// channel pills and Guide button, and the country picker rows. `--button-style <name>` previews an
/// alternative for design review; the shipped look is `current`'s initial value, so adopting a style
/// is a one-line change here.
enum ButtonStyleOption: String, CaseIterable {
    case capsule, native, flat, segmented, outline, apple

    /// Set once at launch (main.swift), before any window is built.
    nonisolated(unsafe) static var current: ButtonStyleOption = .capsule

    static func apply(_ name: String?) {
        if let name, let style = ButtonStyleOption(rawValue: name.lowercased()) { current = style }
    }
}

enum ChromeRole { case filter, header, hoverPill, hoverGuide, row, icon }

enum ButtonChrome {
    static let teal = Color(red: 0x2E / 255.0, green: 0xB8 / 255.0, blue: 0xB0 / 255.0)
    /// Segment dividers and the segmented control's outer border.
    static let divider = Color.white.opacity(0.22)
}

/// Font, padding, text color and background of one button label.
struct ChromeLabel: ViewModifier {
    let role: ChromeRole
    var active = false
    var scale: CGFloat = 1
    private var style: ButtonStyleOption { ButtonStyleOption.current }
    private var teal: Color { ButtonChrome.teal }
    private var isHover: Bool { role == .hoverPill || role == .hoverGuide }

    private var font: Font {
        switch role {
        case .filter: .system(size: 12.5, weight: .medium)
        case .header: .system(size: 13, weight: .medium)
        case .hoverPill: .system(size: 10.5 * scale, weight: .medium)
        case .hoverGuide: .system(size: 10.5 * scale, weight: .semibold)
        case .row, .icon: .system(size: 13)
        }
    }

    private var padding: (h: CGFloat, v: CGFloat) {
        switch (style, role) {
        case (_, .row): (8, style == .apple ? 4 : 5)
        case (_, .icon), (.apple, _): (0, 0)
        case (.capsule, .hoverPill), (.segmented, .hoverPill): (7 * scale, 2 * scale)
        case (.capsule, .hoverGuide), (.segmented, .hoverGuide): (8 * scale, 2 * scale)
        case (.capsule, _), (.segmented, _): (12, 6)
        case (.native, .hoverPill), (.outline, .hoverPill): (6 * scale, 2 * scale)
        case (.native, .hoverGuide), (.outline, .hoverGuide): (7 * scale, 2 * scale)
        case (.native, _): (10, 5)
        case (.outline, _): (11, 5)
        case (.flat, .hoverPill), (.flat, .hoverGuide): (4 * scale, 2 * scale)
        case (.flat, _): (8, 6)
        }
    }

    /// nil keeps the inherited color (the capsule look never set one there).
    private var foreground: Color? {
        switch style {
        case .capsule:
            switch role {
            case .filter: active ? .black : .white
            case .header: active ? teal : .white
            default: nil
            }
        case .native: role == .row ? (active ? .white : nil) : .white
        case .flat: active ? teal : (role == .row ? nil : .white.opacity(0.85))
        case .segmented: role == .row ? nil : (active ? .black : .white)
        case .outline: active ? teal : (role == .row ? nil : .white)
        case .apple: role == .row && active ? .white : nil
        }
    }

    @ViewBuilder func body(content: Content) -> some View {
        if style == .apple && role != .row {
            // System button styles draw the bezel, padding and font (see chromeButton).
            content
        } else if style == .flat {
            content.font(font)
                .chromeForeground(foreground)
                .padding(.vertical, padding.v)
                .overlay(alignment: .bottom) {
                    if active && role != .row { Rectangle().fill(teal).frame(height: 2) }
                }
                .padding(.horizontal, padding.h)
                .contentShape(Rectangle())
        } else {
            content.font(font)
                .chromeForeground(foreground)
                .padding(.horizontal, padding.h).padding(.vertical, padding.v)
                .chromeWhen(role == .row || style != .capsule) { $0.contentShape(Rectangle()) }
                .background(ChromeBackground(role: role, active: active, scale: scale))
        }
    }
}

/// The shape behind a label; also used alone behind the guide header's Cast button.
struct ChromeBackground: View {
    let role: ChromeRole
    var active = false
    var scale: CGFloat = 1
    private var teal: Color { ButtonChrome.teal }

    var body: some View {
        let hover = role == .hoverPill || role == .hoverGuide
        switch ButtonStyleOption.current {
        case .capsule:
            switch role {
            case .filter: Capsule().fill(active ? teal : .white.opacity(0.1))
            case .header: Capsule().fill(.white.opacity(0.1))
            case .hoverPill: Capsule().fill(.white.opacity(0.14))
            case .hoverGuide: Capsule().strokeBorder(.white.opacity(0.5), lineWidth: 1)
            case .row: RoundedRectangle(cornerRadius: 5).fill(active ? teal.opacity(0.25) : .clear)
            case .icon: Color.clear
            }
        case .native:
            if role == .row {
                RoundedRectangle(cornerRadius: 5).fill(active ? teal : .clear)
            } else {
                RoundedRectangle(cornerRadius: 5 * (hover ? scale : 1))
                    .fill(active ? teal : .white.opacity(hover ? 0.16 : 0.12))
                    .overlay(RoundedRectangle(cornerRadius: 5 * (hover ? scale : 1))
                        .strokeBorder(.white.opacity(active ? 0 : 0.22), lineWidth: 0.5))
            }
        case .flat:
            Color.clear
        case .segmented:
            switch role {
            case .row: RoundedRectangle(cornerRadius: 6).fill(active ? teal.opacity(0.25) : .clear)
            case .hoverGuide:
                RoundedRectangle(cornerRadius: 6 * scale).fill(.white.opacity(0.1))
                    .overlay(RoundedRectangle(cornerRadius: 6 * scale).strokeBorder(ButtonChrome.divider, lineWidth: 1))
            default:
                // Square segment with a 1 pt leading divider; ChromeGroup rounds the outer ends.
                Rectangle().fill(active ? teal : .white.opacity(role == .hoverPill ? 0.14 : 0.1))
                    .overlay(alignment: .leading) { Rectangle().fill(ButtonChrome.divider).frame(width: 1) }
            }
        case .outline:
            RoundedRectangle(cornerRadius: role == .row ? 3 : 3 * (hover ? scale : 1))
                .strokeBorder(active ? teal : (role == .row ? .clear : .white.opacity(0.25)), lineWidth: 1)
        case .apple:
            RoundedRectangle(cornerRadius: 6).fill(role == .row && active ? teal : .clear)
        }
    }
}

/// A dropdown's label: "Title ▾", a thin chevron (flat), or just the title when the system draws the indicator (apple).
struct ChromeMenuLabel: View {
    let title: String
    /// False for a plain button that opens a popover (the country picker): apple draws its own chevron then.
    var isMenu = true

    var body: some View {
        switch ButtonStyleOption.current {
        case .flat:
            HStack(spacing: 4) {
                Text(title)
                Image(systemName: "chevron.down").font(.system(size: 9, weight: .light))
            }
        case .apple:
            if isMenu {
                Text(title)
            } else {
                HStack(spacing: 5) {
                    Text(title)
                    Image(systemName: "chevron.down").font(.system(size: 9, weight: .semibold))
                }
            }
        default:
            Text(title + " ▾")
        }
    }
}

/// Lays out a run of chrome buttons. Segmented joins them into one control; otherwise the children stay
/// as they were (in the parent stack when `spacing` is nil, in their own HStack otherwise).
struct ChromeGroup<Content: View>: View {
    var spacing: CGFloat?
    var scale: CGFloat = 1
    @ViewBuilder var content: Content

    var body: some View {
        if ButtonStyleOption.current == .segmented {
            HStack(spacing: 0) { content }
                .fixedSize()
                .clipShape(RoundedRectangle(cornerRadius: 6 * scale))
                .overlay(RoundedRectangle(cornerRadius: 6 * scale).strokeBorder(ButtonChrome.divider, lineWidth: 1))
        } else if let spacing {
            HStack(spacing: spacing) { content }
        } else {
            content
        }
    }
}

extension View {
    func chrome(_ role: ChromeRole, active: Bool = false, scale: CGFloat = 1) -> some View {
        modifier(ChromeLabel(role: role, active: active, scale: scale))
    }

    /// Replaces `.buttonStyle(.plain)` at chrome call sites; apple uses system bordered and Liquid Glass styles.
    @ViewBuilder func chromeButton(_ role: ChromeRole, active: Bool = false, scale: CGFloat = 1) -> some View {
        if ButtonStyleOption.current == .apple {
            // Rendered as in a key window so the preview shows the accent (inactive windows gray it out).
            appleButton(role, active: active, scale: scale).environment(\.controlActiveState, .key)
        } else {
            buttonStyle(.plain)
        }
    }

    @ViewBuilder private func appleButton(_ role: ChromeRole, active: Bool, scale: CGFloat) -> some View {
        // Header: large (28 pt, the macOS default control size). Filter bar: regular, so the row fits at 980 pt.
        let size: ControlSize = role == .header ? .large : .regular
        switch role {
        case .filter, .header:
            if active {
                buttonStyle(.borderedProminent).tint(ButtonChrome.teal).controlSize(size)
            } else {
                buttonStyle(.bordered).controlSize(size)
            }
        case .hoverPill:
            buttonStyle(.glass).controlSize(scale > 1 ? .large : .regular)
        case .hoverGuide:
            buttonStyle(.glassProminent).tint(ButtonChrome.teal).controlSize(scale > 1 ? .large : .regular)
        case .row, .icon:
            buttonStyle(.plain)
        }
    }

    /// Replaces `.menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)` on the filter dropdowns.
    @ViewBuilder func chromeMenu(active: Bool) -> some View {
        if ButtonStyleOption.current == .apple {
            menuStyle(.button).chromeButton(.filter, active: active).menuIndicator(.visible)
        } else {
            menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        }
    }

    /// The guide header's Cast slot: a fixed 64×28 frame on the chrome background, or the native push button (apple).
    @ViewBuilder func chromeCastSlot() -> some View {
        if ButtonStyleOption.current == .apple {
            fixedSize()
        } else {
            frame(width: 64, height: 28).background(ChromeBackground(role: .header))
        }
    }

    @ViewBuilder fileprivate func chromeForeground(_ color: Color?) -> some View {
        if let color { foregroundStyle(color) } else { self }
    }

    @ViewBuilder fileprivate func chromeWhen(_ condition: Bool, _ transform: (Self) -> some View) -> some View {
        if condition { transform(self) } else { self }
    }
}
