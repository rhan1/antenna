import AntennaCore
import AppKit
import Combine
import SwiftUI

/// All entry points build the same native menu, including the Channel submenu.
@MainActor
final class CastMenuController: NSObject, NSMenuDelegate {
    private unowned let session: CastSession
    private weak var anchor: NSView?
    private weak var activeMenu: NSMenu?
    private var updates: AnyCancellable?
    init(session: CastSession, anchor: NSView? = nil) {
        self.session = session; self.anchor = anchor
        super.init()
        updates = session.$devices.dropFirst().map { _ in () }
            .merge(with: session.$tvSearch.dropFirst().map { _ in () }).sink { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, let menu = self.activeMenu else { return }
                self.rebuild(menu)
            }
        }
    }

    func menu() -> NSMenu {
        let menu = NSMenu(title: "Cast To")
        menu.autoenablesItems = false
        menu.delegate = self
        activeMenu = menu
        rebuild(menu)
        return menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) { session.discover(); rebuild(menu) }

    private func rebuild(_ menu: NSMenu) {
        menu.removeAllItems()
        func heading(_ title: String) {
            let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
            item.isEnabled = false
            menu.addItem(item)
        }
        let airPlay = NSMenuItem(title: "AirPlay…", action: #selector(selectAirPlay(_:)), keyEquivalent: "")
        airPlay.target = self
        airPlay.isEnabled = !sessionIsSelfTest
        menu.addItem(airPlay)
        menu.addItem(.separator())
        heading("Chromecast")
        if session.devices.isEmpty { heading(session.tvSearch.rawValue) }
        for device in session.devices {
            let item = NSMenuItem(title: device.name, action: #selector(selectCast(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device.id
            item.state = session.deviceName == device.name ? .on : .off
            menu.addItem(item)
        }
        if session.isActive {
            menu.addItem(.separator())
            let stop = NSMenuItem(title: "Stop Casting", action: #selector(stopCasting(_:)), keyEquivalent: "")
            stop.target = self
            menu.addItem(stop)
        }
    }
    // The AirPlay picker is interactive and is deliberately excluded from proof launches.
    var sessionIsSelfTest = false

    @objc private func selectCast(_ sender: NSMenuItem) {
        guard let id = sender.representedObject as? String,
              let device = session.devices.first(where: { $0.id == id }) else { return }
        session.cast(to: device)
    }
    @objc private func selectAirPlay(_ sender: NSMenuItem) {
        guard let view = anchor ?? NSApp.keyWindow?.contentView else { return }
        session.chooseAirPlay(relativeTo: view)
    }
    @objc func stopCasting(_ sender: Any?) { session.stop() }
}

struct CastButton: NSViewRepresentable {
    @ObservedObject var session: CastSession
    var showsTitle = false
    var isSelfTest = false
    var scale: CGFloat = 1
    var drawsIcon = true
    func makeCoordinator() -> Coordinator { Coordinator(session: session) }
    func makeNSView(context: Context) -> NSButton {
        let button = NSButton(title: "", target: context.coordinator, action: #selector(Coordinator.show(_:)))
        button.isBordered = false
        button.bezelStyle = .inline
        button.image = drawsIcon ? NSImage(systemSymbolName: "airplay.video", accessibilityDescription: "Cast to a TV") : nil
        button.imagePosition = showsTitle ? .imageLeading : .imageOnly
        button.font = .systemFont(ofSize: 12, weight: .semibold)
        button.contentTintColor = .white
        button.toolTip = "Cast to a TV"
        button.setAccessibilityLabel("Cast to a TV")
        return button
    }
    func updateNSView(_ button: NSButton, context: Context) {
        button.title = showsTitle ? "Cast" : ""
        button.font = .systemFont(ofSize: 12 * scale, weight: .semibold)
        button.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12 * scale, weight: .semibold)
        context.coordinator.isSelfTest = isSelfTest
    }
    @MainActor final class Coordinator: NSObject {
        let session: CastSession
        var controller: CastMenuController?
        var isSelfTest = false
        init(session: CastSession) { self.session = session }
        @objc func show(_ button: NSButton) {
            guard !Offscreen.isOn else { return }
            session.discover()
            let controller = CastMenuController(session: session, anchor: button)
            controller.sessionIsSelfTest = isSelfTest
            self.controller = controller
            controller.menu().popUp(positioning: nil, at: NSPoint(x: 0, y: button.bounds.maxY), in: button)
        }
    }
}

struct CastStatusView: View {
    @ObservedObject var session: CastSession
    private func caption(_ text: String) -> some View {
        Text(text).font(.system(size: 12, weight: .medium)).multilineTextAlignment(.center)
    }
    var body: some View {
        VStack(spacing: 8) {
            if session.hasNoVersion {
                caption("This channel has no version a TV can play")
            } else if let name = session.deviceName {
                if session.playsOnTV { caption("Playing on \(name)").lineLimit(1) }
                else { caption("Connecting to \(name)…") }
                Button("Stop") { session.stop() }.controlSize(.small)
            } else if let notice = session.notice {
                caption(notice)
                if session.stoppedOnTV { Button("Play Here") { session.playHere() }.controlSize(.small) }
            }
        }
        .foregroundStyle(.white.opacity(0.9))
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
