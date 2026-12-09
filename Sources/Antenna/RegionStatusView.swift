import SwiftUI

/// The one picture overlay that is not the hover bar: "Connecting via <country>…" while a route is prepared, and the
/// dead-feed overlay (a caption and a centered Reload button) while the feed is stopped. Neither shows during normal playback.
struct RegionStatusView: View {
    @ObservedObject var controller: PlayerController
    var scale: CGFloat = 1
    var reload: () -> Void
    var body: some View {
        VStack(spacing: 6 * scale) {
            if let country = controller.connectingCountry {
                Text("Connecting via \(country)…")
                    .font(.system(size: 12 * scale, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                Text(controller.isUnavailable ? "Channel unavailable" : "Stream stopped")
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
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
