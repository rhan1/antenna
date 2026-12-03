import SwiftUI

/// The only additional picture overlay while a country route is being prepared.
struct RegionStatusView: View {
    @ObservedObject var controller: PlayerController
    var retry: () -> Void
    var body: some View {
        VStack(spacing: 6) {
            if let country = controller.connectingCountry {
                Text("Connecting via \(country)…")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            } else {
                Text("Channel unavailable")
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
                if let reason = controller.unavailableReason {
                    Text(reason == "Region server refused the saved login" ? reason : "Not available in your region")
                        .font(.system(size: 11)).foregroundStyle(.white.opacity(0.75))
                    if reason.hasPrefix("No server for ") {
                        Text(reason).font(.system(size: 11)).foregroundStyle(.white.opacity(0.75))
                    }
                }
                Button("Retry", action: retry).controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
