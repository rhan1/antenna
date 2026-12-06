import AntennaCore
import AppKit
import ScreenCaptureKit
import SwiftUI

extension Notification.Name {
    static let qualityMenuProof = Notification.Name("AntennaQualityMenuProof")
}

/// Anchors the self-test's native menu to the same pill used in the guide.
struct QualityMenuProofAnchor: NSViewRepresentable {
    @ObservedObject var guide: GuideModel

    func makeNSView(context: Context) -> QualityMenuProofView {
        let view = QualityMenuProofView()
        view.guide = guide
        return view
    }

    func updateNSView(_ view: QualityMenuProofView, context: Context) { view.guide = guide }
}

final class QualityMenuProofView: NSView {
    weak var guide: GuideModel?
    private var observer: NSObjectProtocol?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        observer = NotificationCenter.default.addObserver(forName: .qualityMenuProof, object: nil, queue: .main) { [weak self] notification in
            guard let path = notification.object as? String else { return }
            MainActor.assumeIsolated { self?.captureMenu(path: path) }
        }
    }
    required init?(coder: NSCoder) { nil }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    private func captureMenu(path: String) {
        guard !isHiddenOrHasHiddenAncestor, !bounds.isEmpty, let window, window.isVisible, let guide else { return }
        if Offscreen.isOn {
            // DECISION v8 offscreen: draw native-font menu choices into the guide capture without opening an AppKit menu.
            let titles = QualityTier.allCases.map { (QualityTier(lines: guide.filter.minQualityLines) == $0 ? "✓  " : "    ") + $0.menuTitle }
            _ = WindowShot.writeMenu(window, titles: titles, to: path)
            return
        }
        guard let screen = window.screen else { return }
        let menu = NSMenu()
        for tier in QualityTier.allCases {
            if tier == .uhd { menu.addItem(.separator()) }
            let item = NSMenuItem(title: tier.menuTitle, action: nil, keyEquivalent: "")
            item.state = QualityTier(lines: guide.filter.minQualityLines) == tier ? .on : .off
            menu.addItem(item)
        }
        menu.autoenablesItems = false
        // Menu tracking runs a nested event loop; use a common-mode timer to capture it.
        let timer = Timer(timeInterval: 0.4, repeats: false) { _ in
            Task { @MainActor in
                defer { menu.cancelTracking() }
                do {
                    let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
                    guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber,
                          let display = content.displays.first(where: { $0.displayID == number.uint32Value }) else { return }
                    let frame = window.frame.insetBy(dx: -400, dy: -250).intersection(screen.frame)
                    let config = SCStreamConfiguration()
                    config.sourceRect = CGRect(x: frame.minX - screen.frame.minX, y: screen.frame.maxY - frame.maxY,
                                               width: frame.width, height: frame.height)
                    config.width = Int(frame.width * screen.backingScaleFactor)
                    config.height = Int(frame.height * screen.backingScaleFactor)
                    let filter = SCContentFilter(display: display, excludingWindows: [])
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    if let data = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) {
                        try data.write(to: URL(fileURLWithPath: path), options: .atomic)
                    }
                } catch { }
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: bounds.minY), in: self)
    }
}
