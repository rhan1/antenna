import SwiftUI

struct FullScreenButton: View {
    let isFullScreen: Bool
    var action: () -> Void
    var scale: CGFloat = 1

    var body: some View {
        Button(action: action) {
            Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12 * scale, weight: .semibold))
                .frame(width: 24 * scale, height: 22 * scale)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(isFullScreen ? "Exit Full Screen (⌃⌘F)" : "Enter Full Screen (⌃⌘F)")
        .accessibilityLabel(isFullScreen ? "Exit Full Screen" : "Enter Full Screen")
    }
}
