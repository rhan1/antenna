import AntennaCore
import SwiftUI

/// Apply to the intrinsic status stack, before expanding it to the overlay bounds.
struct PictureStatusPanel: ViewModifier {
    let overPicture: Bool

    @ViewBuilder func body(content: Content) -> some View {
        if overPicture {
            content.padding(12)
                .background(.black.opacity(MuteButtonGeometry.backgroundOpacity),
                            in: RoundedRectangle(cornerRadius: 10))
        } else {
            content
        }
    }
}

/// The one picture overlay that is not the hover bar: "Connecting via <country>…" while a route is prepared, "Loading…"
/// once that or the start takes 3 s, and the dead-feed overlay while the feed is stopped (both a caption and a centered
/// Reload button). None shows during normal playback.
struct RegionStatusView: View {
    @ObservedObject var controller: PlayerController
    var scale: CGFloat = 1
    var overPicture = false
    var reload: () -> Void
    var body: some View {
        VStack(spacing: 6 * scale) {
            if !controller.showsLoading, let country = controller.connectingCountry {
                Text("Connecting via \(country)…")
                    .font(.system(size: 12 * scale, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                Text(controller.showsLoading ? "Loading…" : (controller.isUnavailable ? "Channel unavailable" : "Stream stopped"))
                    .font(.system(size: 12 * scale, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                if controller.isUnavailable, let reason = controller.unavailableReason {
                    Text(reason == "Region server refused the saved login" ? reason : "Not available in your region")
                        .font(.system(size: 11 * scale)).foregroundStyle(.white.opacity(0.75))
                    if reason.hasPrefix("No server for ") {
                        Text(reason).font(.system(size: 11 * scale)).foregroundStyle(.white.opacity(0.75))
                    }
                }
                Button(action: reload) {
                    HStack(spacing: 4 * scale) {
                        Image(systemName: "arrow.clockwise").accessibilityHidden(true)
                        Text("Reload")
                    }
                    .chrome(.hoverPill, scale: scale * 1.25)
                }
                .chromeButton()
                .accessibilityLabel("Reload channel")
            }
        }
        .modifier(PictureStatusPanel(overPicture: overPicture))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
