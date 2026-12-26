import AntennaCore
import AppKit
import Combine
import SwiftUI

struct EmptyGuideView: View {
    let favoritesOnly: Bool
    let hidden: Int
    let clear: () -> Void

    var headline: String { favoritesOnly ? "No favorites yet" : "No channels match" }
    var detail: String? { !favoritesOnly && hidden > 0 ? "\(hidden) hidden as unavailable" : nil }

    var body: some View {
        VStack(spacing: 8) {
            VStack(spacing: 3) {
                Text(headline)
                if let detail {
                    Text(detail)
                }
            }
            .font(.system(size: 13))
            .foregroundStyle(Color(nsColor: .secondaryLabelColor))
            Button(action: clear) { Text("Clear filters").chrome(.filter) }
                .chromeButton()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The program grid: one row per channel, a 30-minute time axis, a red "now" line.
/// Fully virtualized — it draws only the rows and programs inside the visible rect and scrolls by offset,
/// so 10,000+ rows cost the same as 10. No network call is made while scrolling (logos load once scrolling settles).
final class GuideGridView: NSView {
    static let rowHeight: CGFloat = 52
    static let channelColumnWidth: CGFloat = 250
    static let headerHeight: CGFloat = 30
    static let slotWidth: CGFloat = 165 // one 30-minute column
    static let slotSeconds: TimeInterval = 1800

    static let teal = NSColor(srgbRed: 0x2E / 255.0, green: 0xB8 / 255.0, blue: 0xB0 / 255.0, alpha: 1)
    /// Apple's dark-mode system red (#FF453A), shared with the Android app.
    static let red = NSColor(srgbRed: 1, green: 0x45 / 255.0, blue: 0x3A / 255.0, alpha: 1)

    private let guide: GuideModel
    private var app: AppModel { guide.app }
    private var cancellables: Set<AnyCancellable> = []

    private(set) var offset = CGPoint.zero
    private let vScroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 15, height: 100))
    private let hScroller = NSScroller(frame: NSRect(x: 0, y: 0, width: 100, height: 15))
    private var idleWork: DispatchWorkItem?
    private var dragState: (fromID: String, startY: CGFloat, currentY: CGFloat, active: Bool)?
    private var keyboardRow: Int?
    /// The list as last laid out, to keep the first visible row in place when rows vanish.
    private var shownRows: [Channel] = []
    private var shownOrder = 0
    private var shownFilter = 0
    private var shownFavorites: [String] = []

    /// Start of the time axis: the current half hour.
    private(set) var axisStart = GuideGridView.halfHour(Date())
    var axisEnd: Date {
        let minimum = axisStart.addingTimeInterval(12 * 3600)
        let cap = axisStart.addingTimeInterval(7 * 86400)
        guard let end = guide.dataEnd else { return minimum }
        return min(cap, max(minimum, end))
    }

    var onPlay: (Channel) -> Void = { _ in }

    init(guide: GuideModel) {
        self.guide = guide
        super.init(frame: .zero)
        noteShownList()
        wantsLayer = true
        layerContentsRedrawPolicy = .onSetNeedsDisplay
        for s in [vScroller, hScroller] {
            s.scrollerStyle = .overlay
            s.knobStyle = .light
            s.target = self
            s.action = #selector(scrollerMoved(_:))
            s.isEnabled = true
            addSubview(s)
        }
        guide.$revision.sink { [weak self] _ in
            DispatchQueue.main.async { self?.dataChanged() }
        }.store(in: &cancellables)
        guide.objectWillChange.sink { [weak self] _ in
            DispatchQueue.main.async { self?.needsDisplay = true }
        }.store(in: &cancellables)
        guide.app.$current.map { $0?.id }.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.needsDisplay = true }
        }.store(in: &cancellables)
        guide.app.$showsSavedList.removeDuplicates().sink { [weak self] _ in
            DispatchQueue.main.async { self?.dataChanged() }
        }.store(in: &cancellables)
        // Keep the axis anchored at the current half hour and the now line moving.
        Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.moveAxis(to: Date())
            }
        }
    }

    /// The axis starts at the current half hour; a scrolled view stays on the times it shows.
    func moveAxis(to now: Date) {
        let h = Self.halfHour(now)
        if h != axisStart {
            offset.x -= CGFloat(h.timeIntervalSince(axisStart) / Self.slotSeconds) * Self.slotWidth
            axisStart = h
            clampOffset()
        }
        needsDisplay = true
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }

    static func halfHour(_ d: Date) -> Date {
        Date(timeIntervalSinceReferenceDate: (d.timeIntervalSinceReferenceDate / slotSeconds).rounded(.down) * slotSeconds)
    }

    // MARK: Geometry

    private var rows: [Channel] { guide.rows }
    private var contentHeight: CGFloat { CGFloat(rows.count) * Self.rowHeight }
    private var contentWidth: CGFloat { CGFloat(axisEnd.timeIntervalSince(axisStart) / Self.slotSeconds) * Self.slotWidth }
    private var viewportHeight: CGFloat { max(0, bounds.height - Self.headerHeight) }
    private var viewportWidth: CGFloat { max(0, bounds.width - Self.channelColumnWidth) }
    private var maxOffset: CGPoint { CGPoint(x: max(0, contentWidth - viewportWidth), y: max(0, contentHeight - viewportHeight)) }

    private func x(for date: Date) -> CGFloat {
        Self.channelColumnWidth + CGFloat(date.timeIntervalSince(axisStart) / Self.slotSeconds) * Self.slotWidth - offset.x
    }

    private func date(atX x: CGFloat) -> Date {
        axisStart.addingTimeInterval(Double((x - Self.channelColumnWidth + offset.x) / Self.slotWidth) * Self.slotSeconds)
    }

    private func rowIndex(atY y: CGFloat) -> Int? {
        guard y >= Self.headerHeight else { return nil }
        let i = Int(((y - Self.headerHeight + offset.y) / Self.rowHeight).rounded(.down))
        return rows.indices.contains(i) ? i : nil
    }

    private func rowTop(_ i: Int) -> CGFloat { Self.headerHeight + CGFloat(i) * Self.rowHeight - offset.y }

    var visibleRowRange: Range<Int> {
        guard !rows.isEmpty else { return 0..<0 }
        let first = max(0, Int((offset.y / Self.rowHeight).rounded(.down)))
        let last = min(rows.count, Int(((offset.y + viewportHeight) / Self.rowHeight).rounded(.up)) + 1)
        return first..<max(first, last)
    }

    private var emptyHost: NSHostingView<EmptyGuideView>?
    private var emptyState: (favoritesOnly: Bool, hidden: Int)?

    private func updateEmptyState() {
        guard guide.isEmptyResult else {
            emptyHost?.removeFromSuperview()
            emptyHost = nil
            emptyState = nil
            return
        }
        let next = (favoritesOnly: guide.isEmptyFavorites, hidden: guide.hiddenCount)
        if emptyHost != nil, let current = emptyState, current == next { return }
        let view = EmptyGuideView(favoritesOnly: next.favoritesOnly, hidden: next.hidden) { [weak guide] in
            guide?.clearFilters()
        }
        if let emptyHost {
            emptyHost.rootView = view
        } else {
            let host = NSHostingView(rootView: view)
            host.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: viewportHeight)
            addSubview(host)
            emptyHost = host
        }
        emptyState = next
        needsLayout = true
    }

    override func layout() {
        super.layout()
        emptyHost?.frame = NSRect(x: 0, y: Self.headerHeight, width: bounds.width, height: viewportHeight)
        let w: CGFloat = 12
        vScroller.frame = NSRect(x: bounds.width - w, y: Self.headerHeight, width: w, height: viewportHeight)
        hScroller.frame = NSRect(x: Self.channelColumnWidth, y: bounds.height - w, width: viewportWidth - w, height: w)
        clampOffset()
    }

    private func noteShownList() {
        shownRows = rows
        shownOrder = guide.orderRevision
        shownFilter = guide.filterRevision
        shownFavorites = app.favorites
    }

    /// A new order or a star moves rows on purpose; anything else must not move what is being read.
    private func holdPosition() {
        defer { noteShownList() }
        if guide.filterRevision != shownFilter { offset.y = 0; return }
        guard offset.y > 0, guide.orderRevision == shownOrder, app.favorites == shownFavorites else { return }
        let first = Int(offset.y / Self.rowHeight)
        guard shownRows.indices.contains(first), !(rows.indices.contains(first) && rows[first].id == shownRows[first].id) else { return }
        let places = Dictionary(rows.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        for old in first..<shownRows.count {
            guard let new = places[shownRows[old].id] else { continue }
            offset.y += CGFloat(new - old) * Self.rowHeight
            return
        }
    }

    private func dataChanged() {
        // The arrows keep their place by channel, also after the header has let go of the clicked row.
        let held = guide.selectedRowID ?? keyboardRow.flatMap { shownRows.indices.contains($0) ? shownRows[$0].id : nil }
        holdPosition()
        let hidden = guide.hiddenCount
        headerTitle = Self.headerTitle(shown: guide.filteredRows.count - hidden, hidden: hidden, savedList: guide.app.showsSavedList)
        keyboardRow = held.flatMap { id in rows.firstIndex { $0.id == id } }
        updateEmptyState()
        clampOffset()
        needsDisplay = true
        scheduleIdleWork()
    }

    private func clampOffset() {
        let m = maxOffset
        offset = CGPoint(x: min(max(0, offset.x), m.x), y: min(max(0, offset.y), m.y))
        updateScrollers()
    }

    private func updateScrollers() {
        let m = maxOffset
        vScroller.isHidden = guide.isEmptyResult || m.y <= 0
        hScroller.isHidden = guide.isEmptyResult || m.x <= 0
        if contentHeight > 0 { vScroller.knobProportion = min(1, viewportHeight / contentHeight) }
        vScroller.doubleValue = m.y > 0 ? Double(offset.y / m.y) : 0
        if contentWidth > 0 { hScroller.knobProportion = min(1, viewportWidth / contentWidth) }
        hScroller.doubleValue = m.x > 0 ? Double(offset.x / m.x) : 0
    }

    @objc private func scrollerMoved(_ s: NSScroller) {
        let vertical = s === vScroller
        let m = maxOffset
        let page = vertical ? viewportHeight - Self.rowHeight : viewportWidth - Self.slotWidth
        var o = offset
        switch s.hitPart {
        case .decrementPage: if vertical { o.y -= page } else { o.x -= page }
        case .incrementPage: if vertical { o.y += page } else { o.x += page }
        default: if vertical { o.y = CGFloat(s.doubleValue) * m.y } else { o.x = CGFloat(s.doubleValue) * m.x }
        }
        setOffset(o)
    }

    func setOffset(_ o: CGPoint) {
        offset = o
        clampOffset()
        needsDisplay = true
        scheduleIdleWork()
    }

    override func scrollWheel(with event: NSEvent) {
        var dx = event.scrollingDeltaX, dy = event.scrollingDeltaY
        if !event.hasPreciseScrollingDeltas { dx *= Self.rowHeight; dy *= Self.rowHeight }
        if event.modifierFlags.contains(.shift), dx == 0 { dx = dy; dy = 0 }
        setOffset(CGPoint(x: offset.x - dx, y: offset.y - dy))
    }

    /// Scrolls so row `i` is the first visible row.
    func scrollToRow(_ i: Int) {
        setOffset(CGPoint(x: offset.x, y: CGFloat(i) * Self.rowHeight))
    }

    private func scrollRowVisible(_ i: Int) {
        let top = CGFloat(i) * Self.rowHeight
        if top < offset.y { setOffset(CGPoint(x: offset.x, y: top)) }
        else if top + Self.rowHeight > offset.y + viewportHeight { setOffset(CGPoint(x: offset.x, y: top + Self.rowHeight - viewportHeight)) }
    }

    /// Test hook: milliseconds from jumping to row `i` until that frame has been drawn.
    func measureJump(toRow i: Int) -> Double {
        let t0 = CACurrentMediaTime()
        scrollToRow(i)
        displayIfNeeded()
        let t1 = CACurrentMediaTime()
        CATransaction.flush()
        lastJumpSplit = (draw: (t1 - t0) * 1000, flush: (CACurrentMediaTime() - t1) * 1000)
        return (CACurrentMediaTime() - t0) * 1000
    }

    /// Test diagnostics: the last jump split into this view's drawing and the Core Animation commit.
    private(set) var lastJumpSplit: (draw: Double, flush: Double) = (0, 0)
    private(set) var drawCount = 0

    // MARK: Logos (loaded only after scrolling settles)

    private func scheduleIdleWork() {
        idleWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.loadVisibleLogos() }
        idleWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: work)
    }

    private func loadVisibleLogos() {
        let range = visibleRowRange
        guide.loadVisibleGuide(range.map { rows[$0] })
        let visibleIDs = range.map { rows[$0].id }
        app.updateAvailabilityPriorities(onScreen: visibleIDs)
        guide.prioritizeVisibleQuality(visibleIDs)
        for i in range {
            guard let url = rows[i].logoURL, app.logos.cached(url) == nil else { continue }
            Task { @MainActor [weak self] in
                if await self?.app.logos.image(for: url) != nil, let self, self.visibleRowRange.overlaps(range) { self.needsDisplay = true }
            }
        }
    }

    // MARK: Drawing

    private static let timeFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "h:mm a"; return f
    }()
    private static let shortTimeFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "h:mm"; return f
    }()
    private static let dayFormatter: DateFormatter = {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "EEE"; return f
    }()

    private static func attrs(_ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor, italic: Bool = false) -> [NSAttributedString.Key: Any] {
        let p = NSMutableParagraphStyle()
        p.lineBreakMode = .byTruncatingTail
        var font = NSFont.systemFont(ofSize: size, weight: weight)
        if italic { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
        return [.font: font, .foregroundColor: color, .paragraphStyle: p]
    }

    private static let titleAttrs = attrs(13, .semibold, .white)
    private static let subAttrs = attrs(11, .regular, NSColor(white: 1, alpha: 0.6))
    /// The grid header's left cell: "Today · 12,229 channels", plus "· 6 hidden" when Hide unavailable hides some.
    /// The count lives here (not in the filter row); it is refreshed when the rows change, never per frame.
    private var headerTitle = "Today"

    static func headerTitle(shown: Int, hidden: Int, savedList: Bool) -> String {
        var title = "\(savedList ? "Offline · saved list" : "Today") · \(shown.formatted()) channels"
        if hidden > 0 { title += " · \(hidden.formatted()) hidden" }
        return title
    }

    private static let headerAttrs = attrs(12, .medium, NSColor(white: 1, alpha: 0.7))
    private static let emptyAttrs = attrs(12, .regular, NSColor(white: 1, alpha: 0.46), italic: true)
    private static let monoAttrs = attrs(15, .bold, .white)
    private static let starOn = attrs(15, .regular, teal)
    private static let starOff = attrs(15, .regular, NSColor(white: 1, alpha: 0.6))

    // Neutral section shading, measured in percentage points of sRGB white.
    static let background = NSColor(white: 0.11, alpha: 1) // #1C1C1C: existing header
    static let filterBackground = NSColor(white: 0.16, alpha: 1) // #292929
    static let axisBackground = NSColor(white: 0.19, alpha: 1) // #303030
    static let gridBackground = NSColor(white: 0.08, alpha: 1) // #141414
    static let alternateBackground = NSColor(white: 0.095, alpha: 1) // #181818
    static let columnBackground = NSColor(white: 0.11, alpha: 1) // #1C1C1C
    static let cellFill = NSColor(white: 1, alpha: 0.07)
    static let separator = NSColor(white: 1, alpha: 0.07)

    override func draw(_ dirtyRect: NSRect) {
        drawCount += 1
        // AppKit can hand this view a dirty rect (and context) larger than its bounds; never paint outside them,
        // or the fill covers the sibling picture, header and filter row.
        NSBezierPath(rect: bounds).addClip()
        Self.gridBackground.setFill()
        dirtyRect.intersection(bounds).fill()
        let now = Date()
        let range = visibleRowRange
        let from = date(atX: Self.channelColumnWidth)
        let to = date(atX: bounds.width)

        // Program cells (clipped to the right of the channel column, below the header).
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: Self.channelColumnWidth, y: Self.headerHeight, width: viewportWidth, height: viewportHeight).clip()
        for i in range {
            let c = rows[i]
            let top = rowTop(i)
            if i % 2 == 1 {
                Self.alternateBackground.setFill()
                NSRect(x: Self.channelColumnWidth, y: top, width: viewportWidth, height: Self.rowHeight).fill()
            }
            if !guide.hasGuide(c) {
                ("No program guide for this channel" as NSString).draw(
                    in: NSRect(x: Self.channelColumnWidth + 16, y: top + 17, width: max(0, viewportWidth - 32), height: 18), withAttributes: Self.emptyAttrs)
            } else {
                let programs = guide.programs(for: c, from: from, to: to)
                if programs.isEmpty {
                    ("No programs listed for this time" as NSString).draw(
                        in: NSRect(x: Self.channelColumnWidth + 16, y: top + 17, width: max(0, viewportWidth - 32), height: 18), withAttributes: Self.emptyAttrs)
                }
                for p in programs { drawCell(p, row: i, channel: c, top: top, now: now) }
            }
            Self.separator.setFill()
            NSRect(x: Self.channelColumnWidth, y: top + Self.rowHeight - 1, width: viewportWidth, height: 1).fill()
        }
        // Now line.
        let nx = x(for: now)
        if nx >= Self.channelColumnWidth, nx <= bounds.width {
            Self.red.setFill()
            NSRect(x: nx - 1, y: Self.headerHeight, width: 2, height: min(viewportHeight, contentHeight - offset.y)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()

        drawChannelColumn(range: range)
        drawHeader(now: now)
        if let d = dragState, d.active { drawDropIndicator(y: d.currentY) }
    }

    private func drawCell(_ p: GridProgram, row: Int, channel c: Channel, top: CGFloat, now: Date) {
        var x0 = x(for: p.start), x1 = x(for: p.stop)
        x0 = max(x0, Self.channelColumnWidth - 8)
        x1 = min(x1, bounds.width + 8)
        guard x1 - x0 > 2 else { return }
        let r = NSRect(x: x0 + 2, y: top + 4, width: x1 - x0 - 4, height: Self.rowHeight - 8)
        let live = p.start <= now && now < p.stop
        let selected = guide.selectedRowID == c.id && guide.selectedProgram == p
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        (live ? Self.teal.withAlphaComponent(0.24) : Self.cellFill).setFill()
        path.fill()
        if selected {
            Self.teal.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
        // Keep the title readable when the program started left of the visible area.
        let textX = max(r.minX + 10, Self.channelColumnWidth + 10)
        let textW = r.maxX - 8 - textX
        guard textW > 12 else { return }
        (p.title as NSString).draw(in: NSRect(x: textX, y: r.minY + 5, width: textW, height: 17), withAttributes: Self.titleAttrs)
        let cal = Calendar.current
        let showAMPM = cal.component(.minute, from: p.start) == 0 && cal.component(.hour, from: p.start) % 12 == 0 || p.start < axisStart.addingTimeInterval(1)
        let t = (showAMPM ? Self.timeFormatter : Self.shortTimeFormatter).string(from: p.start)
        let label = live && p.start < axisStart ? "\(Self.shortTimeFormatter.string(from: p.start)) – \(Self.timeFormatter.string(from: p.stop))" : t
        (label as NSString).draw(in: NSRect(x: textX, y: r.minY + 23, width: textW, height: 15), withAttributes: Self.subAttrs)
    }

    private func drawChannelColumn(range: Range<Int>) {
        let col = NSRect(x: 0, y: Self.headerHeight, width: Self.channelColumnWidth, height: viewportHeight)
        Self.columnBackground.setFill()
        col.fill()
        NSGraphicsContext.saveGraphicsState()
        col.clip()
        for i in range {
            let c = rows[i]
            let top = rowTop(i)
            if guide.selectedRowID == c.id {
                NSColor(white: 1, alpha: 0.08).setFill()
                NSRect(x: 0, y: top, width: Self.channelColumnWidth, height: Self.rowHeight).fill()
                Self.teal.setFill()
                NSRect(x: 0, y: top, width: 3, height: Self.rowHeight).fill()
            }
            if app.current?.id == c.id {
                Self.teal.setFill()
                NSBezierPath(ovalIn: NSRect(x: Self.channelColumnWidth - 14, y: top + Self.rowHeight / 2 - 3, width: 6, height: 6)).fill()
            }
            let fav = app.isFavorite(c.id)
            ((fav ? "★" : "☆") as NSString).draw(at: NSPoint(x: 12, y: top + 16), withAttributes: fav ? Self.starOn : Self.starOff)
            let logoRect = NSRect(x: 38, y: top + 10, width: 32, height: 32)
            if let url = c.logoURL, let img = app.logos.cached(url) {
                app.logos.guideSquare(for: url).setFill()
                NSBezierPath(roundedRect: logoRect, xRadius: 6, yRadius: 6).fill()
                img.draw(in: Self.aspectFit(img.size, in: logoRect.insetBy(dx: 3, dy: 3)), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
            } else {
                NSColor(white: 1, alpha: 0.16).setFill()
                NSBezierPath(roundedRect: logoRect, xRadius: 6, yRadius: 6).fill()
                let m = Self.monogram(c.name) as NSString
                let s = m.size(withAttributes: Self.monoAttrs)
                m.draw(at: NSPoint(x: logoRect.midX - s.width / 2, y: logoRect.midY - s.height / 2), withAttributes: Self.monoAttrs)
            }
            let textX: CGFloat = 80, textW = Self.channelColumnWidth - textX - 18
            let nameAttrs = app.isChannelUnavailable(c) ? Self.subAttrs : Self.titleAttrs
            (c.name as NSString).draw(in: NSRect(x: textX, y: top + 9, width: textW, height: 17), withAttributes: nameAttrs)
            (guide.rowLine(c) as NSString).draw(in: NSRect(x: textX, y: top + 28, width: textW, height: 15), withAttributes: Self.subAttrs)
            Self.separator.setFill()
            NSRect(x: 0, y: top + Self.rowHeight - 1, width: Self.channelColumnWidth, height: 1).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.1).setFill()
        NSRect(x: Self.channelColumnWidth - 1, y: Self.headerHeight, width: 1, height: viewportHeight).fill()
    }

    private func drawHeader(now: Date) {
        let h = NSRect(x: 0, y: 0, width: bounds.width, height: Self.headerHeight)
        Self.axisBackground.setFill()
        h.fill()
        (headerTitle as NSString).draw(in: NSRect(x: 16, y: 8, width: Self.channelColumnWidth - 24, height: 20), withAttributes: Self.headerAttrs)
        NSGraphicsContext.saveGraphicsState()
        NSRect(x: Self.channelColumnWidth, y: 0, width: viewportWidth, height: Self.headerHeight).clip()
        let cal = Calendar.current
        let firstSlot = max(0, Int((offset.x / Self.slotWidth).rounded(.down)))
        let lastSlot = Int(((offset.x + viewportWidth) / Self.slotWidth).rounded(.up))
        for s in firstSlot...max(firstSlot, lastSlot) {
            let d = axisStart.addingTimeInterval(Double(s) * Self.slotSeconds)
            let x = x(for: d)
            let hour = cal.component(.hour, from: d), minute = cal.component(.minute, from: d)
            var label: String
            if s == 0 || (minute == 0 && hour % 12 == 0) { label = Self.timeFormatter.string(from: d) } else { label = Self.shortTimeFormatter.string(from: d) }
            if hour == 0 && minute == 0 { label += " · " + Self.dayFormatter.string(from: d) }
            (label as NSString).draw(at: NSPoint(x: x + 8, y: 8), withAttributes: Self.headerAttrs)
            NSColor(white: 1, alpha: 0.12).setFill()
            NSRect(x: x, y: Self.headerHeight - 8, width: 1, height: 8).fill()
        }
        let nx = x(for: now)
        if nx >= Self.channelColumnWidth {
            Self.red.setFill()
            NSBezierPath(ovalIn: NSRect(x: nx - 4, y: Self.headerHeight - 8, width: 8, height: 8)).fill()
        }
        NSGraphicsContext.restoreGraphicsState()
        NSColor(white: 1, alpha: 0.1).setFill()
        NSRect(x: 0, y: Self.headerHeight - 1, width: bounds.width, height: 1).fill()
    }

    private func drawDropIndicator(y: CGFloat) {
        guard let i = dropIndex(atY: y) else { return }
        Self.teal.setFill()
        NSRect(x: 0, y: rowTop(i) - 1, width: Self.channelColumnWidth, height: 2).fill()
    }

    static func monogram(_ name: String) -> String {
        name.first(where: { $0.isLetter || $0.isNumber }).map { String($0).uppercased() } ?? "•"
    }

    static func aspectFit(_ size: NSSize, in r: NSRect) -> NSRect {
        guard size.width > 0, size.height > 0 else { return r }
        let s = min(r.width / size.width, r.height / size.height)
        let w = size.width * s, h = size.height * s
        return NSRect(x: r.midX - w / 2, y: r.midY - h / 2, width: w, height: h)
    }

    // MARK: Mouse

    private func program(at p: NSPoint, row i: Int) -> GridProgram? {
        guard p.x >= Self.channelColumnWidth else { return nil }
        let t = date(atX: p.x)
        return guide.programs(for: rows[i], from: t, to: t.addingTimeInterval(1)).first { $0.start <= t && t < $0.stop }
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        let p = convert(event.locationInWindow, from: nil)
        guard let i = rowIndex(atY: p.y) else { return }
        let c = rows[i]
        guard event.clickCount == 1 else { return }
        if p.x < 32 { app.toggleFavorite(c.id); needsDisplay = true; return }
        // A favorite's name can be dragged, so it plays on release.
        if p.x < Self.channelColumnWidth, guide.filter.favoritesOnly, app.isFavorite(c.id) {
            dragState = (c.id, p.y, p.y, false)
        } else {
            activateRow(i, program: program(at: p, row: i))
        }
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        guard var d = dragState else { return }
        let p = convert(event.locationInWindow, from: nil)
        d.currentY = p.y
        if abs(p.y - d.startY) > 4 { d.active = true }
        dragState = d
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { dragState = nil; needsDisplay = true }
        guard let d = dragState else { return }
        guard d.active else {
            if let i = rows.firstIndex(where: { $0.id == d.fromID }) { activateRow(i) }
            return
        }
        guard let to = dropIndex(atY: d.currentY) else { return }
        let favs = app.favorites
        guard let src = favs.firstIndex(of: d.fromID) else { return }
        // Map the drop row back to a position in the full favorites list.
        let dest: Int = to < rows.count ? (favs.firstIndex(of: rows[to].id) ?? favs.count) : favs.count
        app.moveFavorites(from: IndexSet(integer: src), to: dest)
    }

    private func dropIndex(atY y: CGFloat) -> Int? {
        guard !rows.isEmpty else { return nil }
        let raw = ((y - Self.headerHeight + offset.y) / Self.rowHeight).rounded()
        return min(rows.count, max(0, Int(raw)))
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let p = convert(event.locationInWindow, from: nil)
        guard let i = rowIndex(atY: p.y) else { return nil }
        let c = rows[i]
        let menu = NSMenu()
        let fav = NSMenuItem(title: app.isFavorite(c.id) ? "Unfavorite" : "Favorite", action: #selector(menuToggleFavorite(_:)), keyEquivalent: "")
        fav.representedObject = c.id
        fav.target = self
        menu.addItem(fav)
        let pin = NSMenuItem(title: app.isPinned(c.id) ? "Unpin from Bar" : "Pin to Bar", action: #selector(menuTogglePinned(_:)), keyEquivalent: "")
        pin.representedObject = c.id
        pin.target = self
        menu.addItem(pin)
        menu.addItem(RegionMenu.item(channel: c, model: app))
        let copy = NSMenuItem(title: "Copy Stream URL", action: #selector(menuCopyURL(_:)), keyEquivalent: "")
        copy.representedObject = c.streams.first?.url.absoluteString
        copy.target = self
        copy.isEnabled = c.streams.first != nil
        menu.addItem(copy)
        let site = NSMenuItem(title: "Open Website", action: #selector(menuOpenWebsite(_:)), keyEquivalent: "")
        let website = guide.details(c)?.website
        site.representedObject = website
        site.target = website == nil ? nil : self
        site.isEnabled = website != nil
        menu.autoenablesItems = false
        menu.addItem(site)
        return menu
    }

    @objc private func menuToggleFavorite(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { app.toggleFavorite(id); needsDisplay = true }
    }

    @objc private func menuTogglePinned(_ item: NSMenuItem) {
        if let id = item.representedObject as? String { app.togglePinned(id) }
    }

    @objc private func menuCopyURL(_ item: NSMenuItem) {
        guard let s = item.representedObject as? String else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(s, forType: .string)
    }

    @objc private func menuOpenWebsite(_ item: NSMenuItem) {
        if let s = item.representedObject as? String, let url = URL(string: s) { NSWorkspace.shared.open(url) }
    }

    // MARK: Keys

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125, 126: // Down, Up
            guard !rows.isEmpty else { return }
            let cur = keyboardRow ?? (event.keyCode == 125 ? -1 : rows.count)
            let next = min(rows.count - 1, max(0, cur + (event.keyCode == 125 ? 1 : -1)))
            selectRow(next)
        case 36, 76: // Return, Enter
            if let i = keyboardRow, rows.indices.contains(i) { onPlay(rows[i]) }
        case 53: // Esc
            window?.performClose(nil)
        default:
            super.keyDown(with: event)
        }
    }

    /// Shared by a physical single click and the self-test, without event synthesis.
    func activateRow(_ i: Int, program: GridProgram? = nil) {
        guard rows.indices.contains(i) else { return }
        keyboardRow = i
        guide.selectedRowID = rows[i].id
        guide.selectedProgram = program
        scrollRowVisible(i)
        onPlay(rows[i])
        needsDisplay = true
    }

    /// Selects row `i` (no program), scrolling it into view.
    func selectRow(_ i: Int) {
        guard rows.indices.contains(i) else { return }
        keyboardRow = i
        guide.selectedRowID = rows[i].id
        guide.selectedProgram = guide.current(for: rows[i])
        scrollRowVisible(i)
        needsDisplay = true
    }
}
