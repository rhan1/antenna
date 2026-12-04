import AntennaCore
import Foundation

enum CastAirPlayStream {
    /// Keep native external playback on the catalog's compatible HLS candidates.
    static func preferred(for channel: Channel) -> StreamSource? {
        CastStreamPolicy.preferred(for: channel)
    }
}
