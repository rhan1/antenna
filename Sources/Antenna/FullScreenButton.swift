import SwiftUI

struct FullScreenButton: View {
    let isFullScreen: Bool
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: isFullScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 22)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .fixedSize()
        .help(isFullScreen ? "Exit Full Screen (⌃⌘F)" : "Enter Full Screen (⌃⌘F)")
        .accessibilityLabel(isFullScreen ? "Exit Full Screen" : "Enter Full Screen")
    }
}
