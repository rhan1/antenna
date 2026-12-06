import AntennaCore
import AppKit
import Combine
import SwiftUI

/// The one "Antenna" guide window: the LIVE picture docked top-left, now-playing header and UP NEXT beside it,
/// the filter row, then the program grid. Opening it moves the player's view in here (same AVPlayer, same video output);
/// closing it or "Pop out player" hands the view back to the floating player window.
/// Escape follows the same close action even while a search field owns focus.
@MainActor
private final class GuideWindow: NSWindow {
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            performClose(nil)
            return
        }
        super.sendEvent(event)
    }
    override func cancelOperation(_ sender: Any?) { performClose(sender) }
    /// `--offscreen`: keep the window on the virtual display; AppKit would pull it back onto a real one.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect {
        ScreenGeometry.offscreenDisplay != nil ? frameRect : super.constrainFrameRect(frameRect, to: screen)
    }
}

@MainActor
final class GuideWindowController: NSObject, NSWindowDelegate {
    static let defaultSize = NSSize(width: 1260, height: 760)
    static let minSize = NSSize(width: 980, height: 620)
    static let pictureSize = NSSize(width: 480, height: 270)
    private static let frameKey = "guideFrame"

    let guide: GuideModel
    let window: NSWindow
    private let content: GuideContentView
    let grid: GuideGridView
    /// Called when the window closes or "Pop out player" is pressed; the app delegate re-hosts the picture.
    var onPopOut: () -> Void = {}
    var onToggleBatman: () -> Void = {}
    private(set) var dockedView: NSView?
    /// False until the window has a remembered frame; the first open then centers it on the player's display.
    private(set) var hasSavedFrame = false

    func center(on screen: NSScreen) { center(in: screen.visibleFrame) }

    func center(in v: NSRect) {
        let f = window.frame
        window.setFrameOrigin(NSPoint(x: (v.midX - f.width / 2).rounded(), y: (v.midY - f.height / 2).rounded()))
    }

    init(guide: GuideModel) {
        self.guide = guide
        grid = GuideGridView(guide: guide)
        window = GuideWindow(contentRect: NSRect(origin: .zero, size: Self.defaultSize),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        content = GuideContentView(guide: guide, grid: grid)
        super.init()
        window.title = "Antenna"
        window.appearance = NSAppearance(named: .darkAqua)
        window.backgroundColor = GuideGridView.background
        window.contentMinSize = Self.minSize
        window.isReleasedWhenClosed = false
        window.level = .normal
        window.tabbingMode = .disallowed
        window.collectionBehavior = [.managed, .participatesInCycle, .fullScreenPrimary]
        window.contentView = content
        window.delegate = self
        content.onPopOut = { [weak self] in self?.onPopOut() }
        content.onToggleBatman = { [weak self] in self?.onToggleBatman() }
        // Frame remembered in the app's own defaults suite (self-test uses a temporary one), never NSWindow autosave.
        if let s = guide.app.prefs.defaults.string(forKey: Self.frameKey) {
            window.setFrame(from: s)
            let f = window.frame
            if f.width < Self.minSize.width || f.height < Self.minSize.height || !NSScreen.screens.contains(where: { $0.visibleFrame.intersects(f) }) {
                window.setContentSize(Self.defaultSize)
                window.center()
            }
            hasSavedFrame = true
        } else {
            window.center()
        }
        grid.onPlay = { [weak guide] c in guide?.app.play(c) }
    }

    var isOpen: Bool { window.isVisible }

    func show(activate: Bool) {
        if activate { window.makeKeyAndOrderFront(nil) } else { window.orderFrontRegardless() }
        window.makeFirstResponder(grid)
    }

    /// Puts `view` (the player's root view) into the picture slot.
    func dock(_ view: NSView) {
        dockedView = view
        content.setPicture(view)
    }

    /// Removes and returns the docked view.
    func undock() -> NSView? {
        let v = dockedView
        v?.removeFromSuperview()
        dockedView = nil
        return v
    }

    /// Hides the window without triggering the pop-out callback.
    func hideSilently() {
        suppressPopOut = true
        window.orderOut(nil)
        suppressPopOut = false
    }

    private var suppressPopOut = false

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        onPopOut() // closing the guide puts the picture back in the floating window (and hides this one)
        return false
    }

    func windowDidMove(_ notification: Notification) { saveFrame() }
    func windowDidResize(_ notification: Notification) { saveFrame() }

    private func saveFrame() {
        guard window.isVisible else { return }
        guide.app.prefs.defaults.set(window.frameDescriptor, forKey: Self.frameKey)
        hasSavedFrame = true
    }

    // MARK: Test hooks

    var pictureSize: CGSize { content.pictureFrame.size }
    var debugLayout: [String: Any] { content.debugLayout }

    func setContentSize(_ size: CGSize) {
        window.setContentSize(size)
        content.layoutSubtreeIfNeeded()
    }
}

/// Flipped container that lays out the picture slot, header, filter row and grid.
final class GuideContentView: NSView {
    private let guide: GuideModel
    private let grid: GuideGridView
    private let pictureSlot = NSView()
    private let header: NSHostingView<GuideHeaderView>
    private let filterBar: NSHostingView<GuideFilterBar>
    private let filterStrip = NSView()
    var onPopOut: () -> Void = {}
    var onToggleBatman: () -> Void = {}

    static let margin: CGFloat = 20
    private var filterHeight: CGFloat = 76

    init(guide: GuideModel, grid: GuideGridView) {
        self.guide = guide
        self.grid = grid
        header = NSHostingView(rootView: GuideHeaderView(guide: guide, app: guide.app, popOut: {}))
        filterBar = NSHostingView(rootView: GuideFilterBar(guide: guide, onHeightChange: { _ in }))
        super.init(frame: NSRect(origin: .zero, size: GuideWindowController.defaultSize))
        filterBar.rootView = GuideFilterBar(guide: guide, onHeightChange: { [weak self] height in
            guard let self, self.filterHeight != height else { return }
            self.filterHeight = height
            self.needsLayout = true
        })
        header.rootView = GuideHeaderView(guide: guide, app: guide.app, popOut: { [weak self] in self?.onPopOut() },
                                          toggleBatman: { [weak self] in self?.onToggleBatman() })
        wantsLayer = true
        layer?.backgroundColor = GuideGridView.background.cgColor
        filterStrip.wantsLayer = true
        filterStrip.layer?.backgroundColor = GuideGridView.filterBackground.cgColor
        for v in [pictureSlot, header, filterStrip, filterBar, grid] as [NSView] { addSubview(v) }
        pictureSlot.wantsLayer = true
        pictureSlot.layer?.backgroundColor = NSColor.black.cgColor
        pictureSlot.layer?.cornerRadius = TerminalTheme.on ? 0 : 8
        pictureSlot.layer?.masksToBounds = true

    }

    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    var pictureFrame: NSRect { pictureSlot.frame }

    var debugLayout: [String: Any] {
        func d(_ v: NSView) -> [Any] { [v.frame.minX, v.frame.minY, v.frame.width, v.frame.height, v.isHidden] }
        return ["picture": d(pictureSlot), "header": d(header), "filter": d(filterBar), "grid": d(grid)]
    }

    func setPicture(_ v: NSView) {
        v.removeFromSuperview()
        v.frame = pictureSlot.bounds
        v.autoresizingMask = [.width, .height]
        pictureSlot.addSubview(v)
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        NSColor(white: 1, alpha: 0.15).setFill()
        for y in [filterStrip.frame.minY - 1, filterStrip.frame.maxY] {
            NSRect(x: 0, y: y, width: bounds.width, height: 1).fill()
        }
    }

    override func layout() {
        super.layout()
        let m = Self.margin
        let pic = GuideWindowController.pictureSize
        pictureSlot.frame = NSRect(x: m, y: 16, width: pic.width, height: pic.height)
        for v in pictureSlot.subviews { v.frame = pictureSlot.bounds }
        header.frame = NSRect(x: m + pic.width + 24, y: 16, width: max(0, bounds.width - (m + pic.width + 24) - m), height: pic.height)
        let fy = 16 + pic.height + 12
        filterStrip.frame = NSRect(x: 0, y: fy, width: bounds.width, height: filterHeight)
        filterBar.frame = NSRect(x: m, y: fy, width: bounds.width - 2 * m, height: filterHeight)
        needsDisplay = true
        let gy = fy + filterHeight + 8
        grid.frame = NSRect(x: 0, y: gy, width: bounds.width, height: max(0, bounds.height - gy))
    }
}

// MARK: - Header

private var teal: Color { ButtonChrome.teal }

private let guideTimeFormatter: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "h:mm a"; return f
}()

private func timeRange(_ p: GridProgram) -> String {
    "\(guideTimeFormatter.string(from: p.start)) – \(guideTimeFormatter.string(from: p.stop))"
}

struct GuideHeaderView: View {
    @ObservedObject var guide: GuideModel
    @ObservedObject var app: AppModel
    var popOut: () -> Void
    var toggleBatman: () -> Void = {}

    private var selectedChannel: Channel? {
        guard let id = guide.selectedRowID else { return nil }
        return guide.rows.first { $0.id == id } ?? app.channel(id: id)
    }

    var body: some View {
        GeometryReader { geo in
            let upNextWidth = min(250, max(170, geo.size.width * 0.34))
            HStack(alignment: .top, spacing: 20) {
                if let sel = selectedChannel {
                    detailsPane(sel)
                } else {
                    nowPlayingPane
                }
                upNext(for: app.current)
                    .padding(16)
                    .frame(width: upNextWidth, height: geo.size.height, alignment: .topLeading)
                    .background(RoundedRectangle(cornerRadius: TerminalTheme.on ? 0 : 10).fill(Color(nsColor: GuideGridView.filterBackground)))
                    .overlay(TerminalTheme.on ? Rectangle().strokeBorder(TerminalTheme.dimGreen, lineWidth: 1) : nil)
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
        }
        .foregroundStyle(.ink)
        .fontDesign(TerminalTheme.on ? .monospaced : nil)
    }

    @ViewBuilder private var nowPlayingPane: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let c = app.current {
                Text(c.name)
                    .font(.system(size: 24, weight: .bold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                if let p = guide.current(for: c) {
                    Text("\(p.title) · \(timeRange(p))")
                        .font(.system(size: 15, weight: .medium))
                        .foregroundStyle(teal)
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                    if let d = p.description, !d.isEmpty {
                        Text(d)
                            .font(.system(size: 13))
                            .foregroundStyle(.ink.opacity(0.7))
                            .lineLimit(2...3)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                let facts = guide.factsLine(c) + ((app.current?.id == c.id ? app.playerController.routeTag : nil).map { " · " + $0 } ?? "")
                if !facts.isEmpty {
                    Text(facts)
                        .font(.system(size: 13))
                        .foregroundStyle(.ink.opacity(0.85))
                        .lineLimit(2)
                        .fixedSize(horizontal: false, vertical: true)
                }
                buttons(for: c)
                    .padding(.top, 4)
            } else {
                Text("Nothing playing")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(.ink.opacity(0.6))
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// One row of header buttons, or two rows when the window is too narrow for one (labels never wrap).
    private func buttons(for c: Channel) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 10) { favoriteButton(c); popOutButton; castButton; batmanButton }
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 10) { favoriteButton(c); popOutButton }
                HStack(spacing: 10) { castButton; batmanButton }
            }
        }
    }

    private func favoriteButton(_ c: Channel) -> some View {
        let fav = app.isFavorite(c.id)
        return Button { app.toggleFavorite(c.id) } label: {
            Label(TerminalTheme.label(fav ? "Favorited" : "Favorite"), systemImage: fav ? "star.fill" : "star")
                .chrome(.header, active: fav)
        }
        .chromeButton()
    }

    private var popOutButton: some View {
        Button(action: popOut) {
            Text(TerminalTheme.label("Pop out player"))
                .chrome(.header)
        }
        .chromeButton()
    }

    private var castButton: some View {
        CastButton(session: app.casting, showsTitle: true, isSelfTest: app.isSelfTest)
            .frame(width: 64, height: 26)
            .background(ChromeBackground(role: .header))
    }

    private var batmanButton: some View {
        BatmanButton(action: toggleBatman, inHeader: true)
    }

    /// Selected program (if any) and every channel fact; replaces the now-playing text until deselected.
    private func detailsPane(_ c: Channel) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(c.name)
                    .font(.system(size: 20, weight: .bold))
                    .lineLimit(1)
                Spacer(minLength: 4)

            }
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 6) {
                    if let p = guide.selectedProgram {
                        Text(p.title)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(teal)
                            .fixedSize(horizontal: false, vertical: true)
                        let meta = [timeRange(p), p.episode, p.categories.isEmpty ? nil : p.categories.joined(separator: ", ")]
                            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
                        Text(meta)
                            .font(.system(size: 12))
                            .foregroundStyle(.ink.opacity(0.75))
                        if let d = p.description, !d.isEmpty {
                            Text(d)
                                .font(.system(size: 12.5))
                                .foregroundStyle(.ink.opacity(0.85))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Divider().overlay(.ink.opacity(0.15)).padding(.vertical, 2)
                    }
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                        ForEach(Array(guide.allFacts(c).enumerated()), id: \.offset) { _, f in
                            GridRow {
                                Text(f.0)
                                    .font(.system(size: 11.5, weight: .medium))
                                    .foregroundStyle(.ink.opacity(0.55))
                                    .gridColumnAlignment(.trailing)
                                Text(f.1)
                                    .font(.system(size: 11.5))
                                    .foregroundStyle(.ink.opacity(0.9))
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.automatic)
            // Fade the last lines instead of hard-cutting them where the facts list continues below.
            .mask(VStack(spacing: 0) {
                Color.black
                LinearGradient(colors: [.black, .black.opacity(0)], startPoint: .top, endPoint: .bottom).frame(height: 18)
            })
            buttons(for: c)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func upNext(for c: Channel?) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("UP NEXT")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.ink.opacity(0.55))
            if let c, guide.hasGuide(c) {
                let next = guide.upcoming(for: c, count: 3)
                if next.isEmpty {
                    Text("No more programs listed")
                        .font(.system(size: 13))
                        .foregroundStyle(.ink.opacity(0.5))
                }
                ForEach(next, id: \.self) { p in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(guideTimeFormatter.string(from: p.start))
                            .font(.system(size: 13, weight: .medium).monospacedDigit())
                            .foregroundStyle(.ink.opacity(0.85))
                            .fixedSize()
                        Text(p.title)
                            .font(.system(size: 13))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            } else {
                Text("No program guide for this channel")
                    .font(.system(size: 13))
                    .foregroundStyle(.ink.opacity(0.5))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
    }
}

// MARK: - Filter row

/// Review option (`--filterbar A|B|C`): where the channel count sits and how the filter row is laid out; nil = today's.
enum GuideFilterBarOption {
    static var style: Character?
    /// Options A–C: the search field draws the filter buttons' own shape at their height.
    static let controlHeight: CGFloat = 26
}

struct GuideFilterBar: View {
    @ObservedObject var guide: GuideModel

    var onHeightChange: (CGFloat) -> Void

    var body: some View {
        if let option = GuideFilterBarOption.style { optionBody(option) } else { todayBody }
    }

    @ViewBuilder private func optionBody(_ option: Character) -> some View {
        Group {
            if option == "C" {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        uniformSearch("Search channels", trailing: nil, wide: true)
                        count
                    }
                    HStack(spacing: 8) {
                        toggles; menus; hideUnavailable
                        Spacer(minLength: 0)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .background(heightReader)
            } else {
                // A: the count is the search field's placeholder (and a note inside it while typing). B: it is in the grid header.
                let search = uniformSearch(option == "A" ? "Search \(guide.countText)" : "Search channels",
                                           trailing: option == "A" ? guide.countText : nil, wide: false)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        search
                        toggles; menus; hideUnavailable
                        Spacer(minLength: 0)
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .background(heightReader)
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            search
                            toggles
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 8) {
                            menus; hideUnavailable
                            Spacer(minLength: 0)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .background(heightReader)
                }
            }
        }
        .foregroundStyle(.ink)
        .fontDesign(TerminalTheme.on ? .monospaced : nil)
        .frame(maxHeight: .infinity)
    }

    private func uniformSearch(_ placeholder: String, trailing: String?, wide: Bool) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.ink.opacity(0.5))
            TextField(placeholder, text: $guide.filter.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
            if let trailing, !guide.filter.searchText.isEmpty {
                Text(trailing).font(.system(size: 11).monospacedDigit()).foregroundStyle(.ink.opacity(0.45)).lineLimit(1).fixedSize()
            }
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 180, maxWidth: wide ? .infinity : 300)
        .frame(height: GuideFilterBarOption.controlHeight)
        .background(ChromeBackground(role: .filter))
        .layoutPriority(1)
    }

    private var todayBody: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                search
                toggles; menus; hideUnavailable
                Spacer(minLength: 6)
                count
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(heightReader)
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 8) {
                    search
                    toggles
                    Spacer(minLength: 6)
                    count
                }
                HStack(spacing: 8) {
                    menus; hideUnavailable
                    Spacer(minLength: 0)
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .background(heightReader)
        }
        .foregroundStyle(.ink)
        .fontDesign(TerminalTheme.on ? .monospaced : nil)
        .frame(maxHeight: .infinity)
    }

    private var heightReader: some View {
        GeometryReader { geometry in
            Color.clear
                .onAppear { onHeightChange(geometry.size.height + 16) }
                .onChange(of: geometry.size.height) { _, height in onHeightChange(height + 16) }
        }
    }

    private var search: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass").foregroundStyle(.ink.opacity(0.5))
            TextField("Search channels", text: $guide.filter.searchText)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
        }
        .padding(.horizontal, 10)
        .frame(minWidth: 180, maxWidth: 300, minHeight: 30)
        .background(RoundedRectangle(cornerRadius: 8).fill(.ink.opacity(0.08)))
        .layoutPriority(1)
    }

    @ViewBuilder private var toggles: some View {
        pill("Favorites", active: guide.filter.favoritesOnly) { guide.filter.favoritesOnly.toggle() }
        pill("Has guide", active: guide.filter.hasGuideOnly) { guide.filter.hasGuideOnly.toggle() }
    }

    private var hideUnavailable: some View {
        pill("Hide unavailable", active: guide.hideUnavailable) { guide.setHideUnavailable(!guide.hideUnavailable) }
    }

    private var count: some View {
        Text(guide.countText)
            .font(.system(size: 12.5).monospacedDigit())
            .foregroundStyle(.ink.opacity(0.6))
            .lineLimit(1)
            .fixedSize()
    }

    @ViewBuilder private var menus: some View {
        menuPill(title: guide.filter.region.map { "Region: \(guide.regionName($0))" } ?? "Region", active: guide.filter.region != nil) {
            Button("All Regions") { guide.filter.region = nil; guide.filter.country = nil }
            Divider()
            ForEach(guide.regionOptions, id: \.code) { r in
                Button("\(r.name) (\(r.count))") { guide.filter.region = r.code; guide.filter.country = nil; guide.filter.subdivision = nil }
            }
        }
        CountryPickerPill(guide: guide, teal: teal)
        menuPill(title: guide.filter.category.map { "Category: \(guide.categoryName($0))" } ?? "Category", active: guide.filter.category != nil) {
            Button("All Categories") { guide.filter.category = nil }
            Divider()
            ForEach(guide.categoryOptions, id: \.id) { c in
                Button(c.name) { guide.filter.category = c.id }
            }
        }
        menuPill(title: guide.filter.language.map { "Language: \(guide.languageName($0))" } ?? "Language", active: guide.filter.language != nil) {
            Button("All Languages") { guide.filter.language = nil }
            Divider()
            ForEach(guide.languageOptions, id: \.code) { l in
                Button(l.name) { guide.filter.language = l.code }
            }
        }
    }
    private func pill(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(TerminalTheme.label(title))
                .lineLimit(1)
                .fixedSize()
                .chrome(.filter, active: active)
        }
        .chromeButton()
    }

    private func menuPill<Content: View>(title: String, active: Bool, @ViewBuilder content: () -> Content) -> some View {
        Menu {
            content()
        } label: {
            // Pills size to their text; long selections are shortened so the row fits at the 980 pt minimum width.
            ChromeMenuLabel(title: TerminalTheme.label(title.count > 24 ? String(title.prefix(23)) + "…" : title))
                .lineLimit(1)
                .truncationMode(.tail)
                .chrome(.filter, active: active)
        }
        .chromeMenu()
        .fixedSize()
    }
}
