import AntennaCore
import AppKit
import Combine

private final class QuickSwitchPanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        Offscreen.isOn ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }

    var handleKey: ((NSEvent) -> Bool)?
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, handleKey?(event) == true { return }
        super.sendEvent(event)
    }
}

private final class QuickSwitchRow: NSView {
    var onWatch: (() -> Void)?
    var regionMenu: (() -> NSMenu)?
    override func menu(for event: NSEvent) -> NSMenu? { regionMenu?() }
    weak var star: NSButton?

    override func hitTest(_ point: NSPoint) -> NSView? {
        guard bounds.contains(convert(point, from: superview)) else { return nil }
        if let star, star.frame.contains(convert(point, from: superview)) { return star }
        return self
    }

    override func mouseDown(with event: NSEvent) { if event.clickCount == 1 { onWatch?() } }
}

@MainActor
final class QuickSwitchController: NSObject, NSWindowDelegate, NSTextFieldDelegate {
    var onPick: ((Channel) -> Void)?
    private let model: AppModel
    private let nowTitle: (Channel) -> String?
    private let flag: (String) -> String
    private let openGuide: () -> Void
    private let panel: QuickSwitchPanel
    private let field = NSTextField()
    private let scroll = NSScrollView()
    private let rowsView = NSView()
    private var results: [Channel] = []
    private var qualityMinimum: Int?
    private var selected = 0
    /// What the rows on screen were built from.
    private var rendered: [String] = []
    private var screen: NSScreen?
    private var cancellables: Set<AnyCancellable> = []
    /// Replaced by tests with a clock they move themselves.
    var uptime: () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    var runLater: (TimeInterval, DispatchWorkItem) -> Void = { DispatchQueue.main.asyncAfter(deadline: .now() + $0, execute: $1) }
    private var lastRefresh: TimeInterval?
    private var pendingRefresh: DispatchWorkItem?
    private let directoryStore: DirectoryStore?
    /// The guide's saved directory, read off the main thread while the guide has not loaded one yet.
    private var savedDirectory: DirectoryData?
    private var directoryLoad: Task<Void, Never>?
    private var searchWords: (directoryDate: Date?, words: [String: [String]])?
    private let width: CGFloat = 520
    private let headerHeight: CGFloat = 50
    private let rowHeight: CGFloat = 48
    private let footerHeight: CGFloat = 35
    private let accent = NSColor(srgbRed: 46/255, green: 184/255, blue: 176/255, alpha: 1)

    init(model: AppModel, nowTitle: @escaping (Channel) -> String?, flag: @escaping (String) -> String, openGuide: @escaping () -> Void, directoryStore: DirectoryStore? = nil) {
        self.model = model
        self.directoryStore = directoryStore
        self.nowTitle = nowTitle
        self.flag = flag
        self.openGuide = openGuide
        panel = QuickSwitchPanel(contentRect: NSRect(x: 0, y: 0, width: 520, height: 85), styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        panel.delegate = self
        panel.isReleasedWhenClosed = false
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .normal
        panel.handleKey = { [weak self] in self?.handleKey($0) ?? false }

        let background = NSVisualEffectView()
        background.material = .hudWindow
        background.blendingMode = .behindWindow
        background.state = .active
        background.appearance = NSAppearance(named: .darkAqua)
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true
        panel.contentView = background

        field.placeholderString = "Search channels"
        field.font = .systemFont(ofSize: 17, weight: .medium)
        field.textColor = .white
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.delegate = self
        background.addSubview(field)

        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.borderType = .noBorder
        scroll.documentView = rowsView
        background.addSubview(scroll)
        model.$catalog.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.searchWords = nil; self?.liveUpdate() }
        }.store(in: &cancellables)
        model.$availability.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.liveUpdate() }
        }.store(in: &cancellables)
        model.$popularityRevision.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.liveUpdate() }
        }.store(in: &cancellables)
        model.$favorites.dropFirst().sink { [weak self] _ in
            DispatchQueue.main.async { self?.liveUpdate() }
        }.store(in: &cancellables)
    }

    var isOpen: Bool { panel.isVisible }
    var panelWindow: NSWindow? { panel }
    var panelLevelRawValue: Int { isOpen ? panel.level.rawValue : 0 }
    var resultNames: [String] { results.map(\.name) }

    func show(on screen: NSScreen?, level: NSWindow.Level = .floating, qualityMinimum: Int? = nil) {
        self.qualityMinimum = qualityMinimum
        self.screen = screen ?? NSScreen.main ?? NSScreen.screens.first
        field.stringValue = ""
        results = []
        selected = 0
        loadSavedDirectory()
        refresh(reveal: true)
        panel.level = level
        if Offscreen.isOn { panel.orderFrontRegardless() } else { panel.makeKeyAndOrderFront(nil) }
        panel.makeFirstResponder(field)
    }

    func close() {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        onPick = nil
        panel.orderOut(nil)
        panel.level = .normal
    }

    func setQueryForTesting(_ text: String) {
        field.stringValue = text
        results = []
        selected = 0
        refresh(reveal: true)
    }

    func windowDidResignKey(_ notification: Notification) { close() }
    func controlTextDidChange(_ notification: Notification) { results = []; selected = 0; refresh(reveal: true) }

    /// Catalog, check, watch and favorite changes: an open panel takes them at most once a second, a closed one not at all.
    private func liveUpdate() {
        guard isOpen else { return }
        let wait = lastRefresh.map { $0 + 1 - uptime() } ?? 0
        if wait <= 0 { refresh(); return }
        guard pendingRefresh == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.refresh() }
        }
        pendingRefresh = work
        runLater(wait, work)
    }

    private func loadSavedDirectory() {
        guard let directoryStore, model.availabilityDetails == nil, savedDirectory == nil, directoryLoad == nil else { return }
        directoryLoad = Task { [weak self] in
            let saved = await Task.detached { directoryStore.loadCached() }.value
            guard let self else { return }
            self.directoryLoad = nil
            self.savedDirectory = saved
            if saved != nil { self.liveUpdate() }
        }
    }

    private func extraSearchWords() -> [String: [String]] {
        guard !field.stringValue.isEmpty else { return [:] }
        let directory = model.availabilityDetails ?? savedDirectory
        if let cached = searchWords, cached.directoryDate == directory?.fetchedAt { return cached.words }
        let countries = Dictionary(model.catalog.countries.map { ($0.code, $0.name) }, uniquingKeysWith: { a, _ in a })
        var words: [String: [String]] = [:]
        for channel in model.catalog.channels {
            let code = channel.country ?? ""
            words[channel.id] = GuideModel.searchWords(country: countries[code] ?? code, detail: directory?.details[channel.id])
        }
        searchWords = (directory?.fetchedAt, words)
        return words
    }

    /// `reveal`: after a key press or new text the list follows the highlighted row; a background update leaves it where it is.
    private func refresh(reveal: Bool = false) {
        pendingRefresh?.cancel()
        pendingRefresh = nil
        lastRefresh = uptime()
        let previousID = results.indices.contains(selected) ? results[selected].id : nil
        // DECISION v8: Quick Switch applies the guide's Quality filter only when opened from the guide.
        let candidates = model.catalog.channels.filter { channel in
            guard let minimum = qualityMinimum else { return true }
            return effectiveLines(channel, verified: model.availability.verifiedLines(for: channel)) >= minimum
        }
        results = PopularityRanking.rank(candidates, query: field.stringValue, context: model.popularityContext(),
                                         additionalSearchFields: extraSearchWords(), limit: 50)
        if let previousID, let index = results.firstIndex(where: { $0.id == previousID }) { selected = index }
        else { selected = min(selected, max(0, results.count - 1)) }
        render(reveal: reveal)
    }

    private func rowText(_ channel: Channel) -> (title: String, subtitle: String) {
        var details: [String] = []
        if let now = nowTitle(channel), !now.isEmpty { details.append("Now: \(now)") }
        if let category = channel.categories.first, !category.isEmpty { details.append(category.capitalized) }
        let lines = effectiveLines(channel, verified: model.availability.verifiedLines(for: channel))
        if lines > 0 { details.append("\(lines)p") }
        return (channel.name + (channel.country.map { "  " + flag($0) } ?? ""), details.joined(separator: " · "))
    }

    private func render(reveal: Bool) {
        guard let background = panel.contentView else { return }
        let content = [String(selected)] + results.flatMap { channel in
            let text = rowText(channel)
            return [channel.id, text.title, text.subtitle, String(model.isFavorite(channel.id)), channel.logoURL?.absoluteString ?? ""]
        }
        if !reveal && content == rendered { return }
        rendered = content
        let scrolled = max(0, rowsView.frame.height - scroll.contentView.bounds.maxY)
        let empty = results.isEmpty && !field.stringValue.isEmpty
        let rowCount = empty ? 1 : results.count
        let listHeight = CGFloat(min(rowCount, 8)) * rowHeight
        let height = headerHeight + listHeight + footerHeight
        let visible = (Offscreen.isOn ? Offscreen.virtualScreen : screen?.visibleFrame) ?? NSRect(x: 0, y: 0, width: width, height: height)
        panel.setFrame(NSRect(x: visible.midX - width / 2, y: visible.maxY - visible.height * 0.28 - height, width: width, height: height), display: true)
        field.frame = NSRect(x: 38, y: height - headerHeight + 13, width: width - 54, height: 24)
        background.subviews.filter { $0.identifier?.rawValue == "quick-switch-decoration" }.forEach { $0.removeFromSuperview() }
        let searchIcon = label("⌕", size: 22, color: .lightGray)
        searchIcon.identifier = NSUserInterfaceItemIdentifier("quick-switch-decoration")
        searchIcon.frame = NSRect(x: 14, y: height - headerHeight + 11, width: 24, height: 27)
        background.addSubview(searchIcon)
        let footer = label("↑↓ choose · ↩ watch · ⌘↩ favorite · ⌘G guide · esc close", size: 11, color: .lightGray)
        footer.identifier = NSUserInterfaceItemIdentifier("quick-switch-decoration")
        footer.frame = NSRect(x: 14, y: 10, width: width - 28, height: 16)
        background.addSubview(footer)
        if qualityMinimum == QualityTier.uhd.minLines {
            let limit = label("4K only", size: 11, color: .lightGray)
            limit.identifier = footer.identifier
            limit.sizeToFit()
            limit.frame = NSRect(x: width - 14 - limit.frame.width, y: 10, width: limit.frame.width, height: 16)
            background.addSubview(limit)
        }
        scroll.frame = NSRect(x: 0, y: footerHeight, width: width, height: listHeight)
        rowsView.frame = NSRect(x: 0, y: 0, width: width, height: CGFloat(rowCount) * rowHeight)
        rowsView.subviews.forEach { $0.removeFromSuperview() }
        if empty {
            let none = label("No channel matches \"\(field.stringValue)\"", size: 14, color: .secondaryLabelColor)
            none.frame = NSRect(x: 14, y: (rowHeight - 18) / 2, width: width - 28, height: 18)
            rowsView.addSubview(none)
        }
        for (index, channel) in results.enumerated() {
            let row = makeRow(channel, index: index)
            row.frame = NSRect(x: 0, y: CGFloat(results.count - index - 1) * rowHeight, width: width, height: rowHeight)
            rowsView.addSubview(row)
        }
        let top = rowsView.frame.height - scroll.contentView.bounds.height
        scroll.contentView.scroll(to: NSPoint(x: 0, y: max(0, top - scrolled)))
        scroll.reflectScrolledClipView(scroll.contentView)
        if reveal && results.indices.contains(selected) {
            rowsView.scrollToVisible(NSRect(x: 0, y: CGFloat(results.count - selected - 1) * rowHeight, width: width, height: rowHeight))
        }
    }

    private func label(_ text: String, size: CGFloat, color: NSColor = .white, weight: NSFont.Weight = .regular) -> NSTextField {
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color
        label.lineBreakMode = .byTruncatingTail
        return label
    }

    private func makeRow(_ channel: Channel, index: Int) -> NSView {
        let row = QuickSwitchRow()
        row.onWatch = { [weak self] in self?.watch(index) }
        row.wantsLayer = true
        row.layer?.backgroundColor = (index == selected ? accent.withAlphaComponent(0.25) : .clear).cgColor
        let logo = NSImageView(frame: NSRect(x: 14, y: 10, width: 28, height: 28))
        logo.imageScaling = .scaleProportionallyUpOrDown
        logo.wantsLayer = true
        logo.layer?.cornerRadius = 6
        logo.layer?.backgroundColor = NSColor.white.withAlphaComponent(0.12).cgColor
        let monogram = label(String(channel.name.prefix(1)).uppercased(), size: 15, weight: .bold)
        monogram.alignment = .center
        monogram.frame = NSRect(x: 0, y: 5, width: 28, height: 18)
        logo.addSubview(monogram)
        row.addSubview(logo)
        if let url = channel.logoURL {
            if let image = model.logos.cached(url) {
                logo.image = image
                logo.layer?.backgroundColor = model.logos.quickSwitchSquare(for: url).cgColor
                monogram.isHidden = true
            }
            else {
                Task { [weak logo, weak monogram, weak self] in
                    guard let self, let image = await self.model.logos.image(for: url), let logo else { return }
                    logo.image = image
                    logo.layer?.backgroundColor = self.model.logos.quickSwitchSquare(for: url).cgColor
                    monogram?.isHidden = true
                }
            }
        }
        let text = rowText(channel)
        let title = label(text.title, size: 14, weight: .semibold)
        title.frame = NSRect(x: 52, y: 25, width: width - 110, height: 18)
        row.regionMenu = { [model] in
            let menu = NSMenu()
            menu.addItem(RegionMenu.item(channel: channel, model: model))
            return menu
        }
        row.addSubview(title)
        if !text.subtitle.isEmpty {
            let subtitle = label(text.subtitle, size: 11, color: .lightGray)
            subtitle.frame = NSRect(x: 52, y: 7, width: width - 110, height: 16)
            row.addSubview(subtitle)
        }
        let star = NSButton(frame: NSRect(x: width - 42, y: 9, width: 30, height: 30))
        star.isBordered = false
        star.title = model.isFavorite(channel.id) ? "★" : "☆"
        star.font = .systemFont(ofSize: 20)
        star.contentTintColor = model.isFavorite(channel.id) ? accent : .lightGray
        star.tag = index
        star.target = self
        star.action = #selector(toggleRow(_:))
        row.addSubview(star)
        row.star = star
        return row
    }

    private func watch(_ index: Int) {
        guard results.indices.contains(index) else { return }
        let channel = results[index]
        if let onPick { onPick(channel) } else { model.play(channel) }
        close()
    }

    @objc private func toggleRow(_ sender: NSButton) {
        guard results.indices.contains(sender.tag) else { return }
        selected = sender.tag
        model.toggleFavorite(results[sender.tag].id)
        refresh()
    }

    private func handleKey(_ event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .control, .option, .shift])
        if modifiers == .command, event.charactersIgnoringModifiers?.lowercased() == "g" {
            close(); openGuide(); return true
        }
        if modifiers == .command, (event.keyCode == 36 || event.keyCode == 76) {
            if results.indices.contains(selected) { model.toggleFavorite(results[selected].id); refresh(reveal: true) }
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch event.keyCode {
        case 53: close(); return true
        case 126: selected = max(0, selected - 1); render(reveal: true); return true
        case 125: selected = min(max(0, results.count - 1), selected + 1); render(reveal: true); return true
        case 36, 76:
            if results.indices.contains(selected) { watch(selected) }
            return true
        default: return false
        }
    }
}
