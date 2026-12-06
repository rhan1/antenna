import AppKit
import AntennaCore

@MainActor
enum Offscreen {
    static var isOn = false
    static var size = CGSize(width: 1800, height: 1169)
    static var virtualScreen: NSRect { OffscreenGeometry.virtualScreen(size: size) }
}
