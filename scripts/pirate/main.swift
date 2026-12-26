// Draws the piraTza Systems pirate and writes Resources/pirate: a still picture for each place, plus the frames of the
// parts that move (flag, eyes, sea) as see-through layers. Both apps only show these files; nothing is drawn while they run.
// Usage: scripts/make-pirate.sh   (needs the Mac's own Phosphate and Menlo fonts)
import AppKit
import CoreImage
import CoreText

typealias Color = NSColor
func rgb(_ h: Int, _ a: Double = 1) -> Color { Color(srgbRed: Double(h >> 16 & 255) / 255, green: Double(h >> 8 & 255) / 255, blue: Double(h & 255) / 255, alpha: a) }
func mix(_ a: Color, _ b: Color, _ t: Double) -> Color { a.blended(withFraction: min(1, max(0, t)), of: b)! }
let CW = 6.0, CH = 12.0
let bg = rgb(0x0a0703), hi = rgb(0xffae48), lo = rgb(0xe07a14), sys = rgb(0xf79a2a), clothA = rgb(0x5a3a10), clothB = rgb(0x2a1a06), mark = rgb(0xffe0a3)
let rope = rgb(0x5a3b12), boneLo = rgb(0x8a5814), boneHi = rgb(0xffe2a8), hat = rgb(0x6b4512), crossLo = rgb(0x4a300c), crossHi = rgb(0xc98a30)
let trim = rgb(0xffb443), label = rgb(0x9a6a22), value = rgb(0xffc76b), rule = rgb(0x5a3b12)
let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!

func canvas(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> CGImage {
    let c = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(c); return c.makeImage()!
}

// MARK: Characters

struct Cell { var c: Character = " "; var f: Color = .white; var f2: Color? = nil }
final class Grid {
    let w: Int, h: Int, bg: Color; var a: [Cell]
    var words: [(Double, Double, String, Color, Double)] = [], glows: [(Double, Double, Double, Color)] = []
    init(_ w: Int, _ h: Int, _ bg: Color) { self.w = w; self.h = h; self.bg = bg; a = Array(repeating: Cell(), count: w * h) }
    func put(_ x: Int, _ y: Int, _ c: Character, _ f: Color) { if x >= 0, x < w, y >= 0, y < h { a[y * w + x] = Cell(c: c, f: f) } }
    func art(_ x: Int, _ y: Int, _ l: [String], _ f: (Int, Int, Character) -> Color) { for (j, r) in l.enumerated() { for (i, c) in r.enumerated() where c != " " { put(x + i, y + j, c, f(i, j, c)) } } }
    /// One half-cell pixel; a cell holds two colors.
    func half(_ x: Int, _ py: Int, _ col: Color) {
        let y = py / 2; guard x >= 0, x < w, y >= 0, y < h else { return }; var e = a[y * w + x]
        if py % 2 == 0 { if e.c == "▀" { e.f = col } else if e.c == "▄" { e = Cell(c: "▀", f: col, f2: e.f) } else { e = Cell(c: "▀", f: col) } } else { if e.c == "▀" { e.f2 = col } else { e = Cell(c: "▄", f: col) } }
        a[y * w + x] = e
    }
    /// Hand-drawn letters, seven by seven square dots, centered on `cx`; `y` in half rows.
    func dots(_ s: String, cx: Int, y: Int, gap: Int, _ col: Color) {
        let x0 = cx - (s.count * 7 + (s.count - 1) * gap) / 2
        for (i, ch) in s.enumerated() { for (j, r) in pix[ch]!.split(separator: " ").enumerated() { for (k, c) in r.enumerated() where c == "#" { half(x0 + i * (7 + gap) + k, y + j, col) } } }
    }
    func image() -> CGImage {
        let s = 2.0
        return canvas(Int(Double(w) * CW * s), Int(Double(h) * CH * s)) { c in
            c.scaleBy(x: s, y: s); c.setFillColor(bg.cgColor); c.fill(CGRect(x: 0, y: 0, width: Double(w) * CW, height: Double(h) * CH))
            func text(_ t: String, _ f: Color, _ z: Double) { CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: t, attributes: [.font: NSFont(name: "Menlo-Bold", size: z)!, .foregroundColor: f])), c) }
            for y in 0..<h { for x in 0..<w { let e = a[y * w + x]; if e.c == " " { continue }
                let r = CGRect(x: Double(x) * CW, y: Double(h - 1 - y) * CH, width: CW, height: CH); c.setFillColor(e.f.cgColor)
                switch e.c {
                case "█": c.fill(r)
                case "▀": c.fill(CGRect(x: r.minX, y: r.midY, width: CW, height: CH / 2)); if let l = e.f2 { c.setFillColor(l.cgColor); c.fill(CGRect(x: r.minX, y: r.minY, width: CW, height: CH / 2)) }
                case "▄": c.fill(CGRect(x: r.minX, y: r.minY, width: CW, height: CH / 2))
                default: c.textPosition = CGPoint(x: r.minX, y: r.minY + 3); text(String(e.c), e.f, 9.9)
                } } }
            for (x, y, t, f, z) in words { c.textPosition = CGPoint(x: x, y: Double(h) * CH - y); text(t, f, z) }
            c.setBlendMode(.plusLighter)
            for (x, y, q, f) in glows {
                let gr = CGGradient(colorsSpace: sRGB, colors: [f.cgColor, f.withAlphaComponent(f.alphaComponent * 0.35).cgColor, f.withAlphaComponent(0).cgColor] as CFArray, locations: [0, 0.35, 1])!, p = CGPoint(x: x, y: Double(h) * CH - y)
                c.drawRadialGradient(gr, startCenter: p, startRadius: 0, endCenter: p, endRadius: q, options: [])
            }
        }
    }
}
let pix: [Character: String] = [
    "S": ".#####. ##...## ##..... .#####. .....## ##...## .#####.", "Y": "##...## ##...## .##.##. ..###.. ..###.. ..###.. ..###..",
    "T": "####### ####### ..###.. ..###.. ..###.. ..###.. ..###..", "E": "####### ##..... ##..... #####.. ##..... ##..... #######",
    "M": "##...## ###.### ####### ##.#.## ##...## ##...## ##...##"]

// MARK: Shapes, turned into characters

func gray(_ v: Double) -> CGColor { CGColor(gray: v, alpha: 1) }
func grayCanvas(_ w: Int, _ h: Int, _ draw: (CGContext) -> Void) -> [UInt8] {
    var px = [UInt8](repeating: 0, count: w * h)
    px.withUnsafeMutableBytes { draw(CGContext(data: $0.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)!) }
    return px
}
func ascii(_ cols: Int, _ rows: Int, ramp: String, _ draw: (CGContext) -> Void) -> [String] {
    let sx = 6, sy = 12, w = cols * sx, h = rows * sy
    let px = grayCanvas(w, h) { c in c.scaleBy(x: Double(w) / 200, y: Double(w) / 200); draw(c) } // 200 units wide, origin bottom left
    let r = Array(ramp)
    return (0..<rows).map { y in String((0..<cols).map { x -> Character in
        var s = 0; for j in 0..<sy { for i in 0..<sx { s += Int(px[(y * sy + j) * w + x * sx + i]) } }
        return r[min(r.count - 1, s * r.count / (sx * sy * 256))]
    }) }
}
func ell(_ c: CGContext, _ x: Double, _ y: Double, _ rx: Double, _ ry: Double, _ v: Double) { c.setFillColor(gray(v)); c.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2)) }
func line(_ c: CGContext, _ a: (Double, Double), _ b: (Double, Double), _ w: Double, _ v: Double) { c.setStrokeColor(gray(v)); c.setLineWidth(w); c.setLineCap(.round); c.move(to: CGPoint(x: a.0, y: a.1)); c.addLine(to: CGPoint(x: b.0, y: b.1)); c.strokePath() }
func shade(_ c: CGContext, _ path: CGPath, _ from: (Double, Double), _ r: Double, _ a: Double, _ b: Double) {
    c.saveGState(); c.addPath(path); c.clip()
    let gr = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [gray(a), gray(b)] as CFArray, locations: [0, 1])!, p = CGPoint(x: from.0, y: from.1)
    c.drawRadialGradient(gr, startCenter: p, startRadius: 0, endCenter: p, endRadius: r, options: .drawsAfterEndLocation); c.restoreGState()
}
func placed(_ c: CGContext, _ cx: Double, _ cy: Double, _ s: Double, _ draw: () -> Void) { c.saveGState(); c.translateBy(x: cx, y: cy); c.scaleBy(x: s, y: s); draw(); c.restoreGState() }
func P(_ x: Double, _ y: Double) -> CGPoint { CGPoint(x: x, y: y) }
/// Two crossed bones behind the jaw.
func bones(_ c: CGContext, _ cx: Double, _ cy: Double, _ s: Double) {
    placed(c, cx, cy, s) { for m in [-1.0, 1.0] { let a = (m * -64.0, -72.0), b = (m * 64.0, -34.0)
        line(c, a, b, 11, 0.55); line(c, (a.0, a.1 + 1.5), (b.0, b.1 + 1.5), 5, 0.95)
        for (p, d) in [(a, -1.0), (b, 1.0)] { ell(c, p.0 + d * m * 3, p.1 + 6, 7.5, 7.5, 0.95); ell(c, p.0 + d * m * 6, p.1 - 5, 7.5, 7.5, 0.75) } } }
}
/// The skull without hat, about 100 units high, centered on cx, cy.
func skull(_ c: CGContext, _ cx: Double, _ cy: Double, _ s: Double) {
    placed(c, cx, cy, s) {
        let j = CGMutablePath(); j.move(to: P(-24, -24)); j.addLine(to: P(-19, -46)); j.addQuadCurve(to: P(19, -46), control: P(0, -56)); j.addLine(to: P(24, -24)); j.closeSubpath()
        c.setStrokeColor(gray(0)); c.setLineWidth(7); c.addPath(j); c.strokePath(); shade(c, j, (-8, -30), 40, 0.95, 0.45)
        let k = CGMutablePath(); k.move(to: P(-23, -28)); k.addLine(to: P(-26, -15)); k.addQuadCurve(to: P(-42, -3), control: P(-41, -14))
        k.addCurve(to: P(0, 50), control1: P(-54, 28), control2: P(-30, 50)); k.addCurve(to: P(42, -3), control1: P(30, 50), control2: P(54, 28))
        k.addQuadCurve(to: P(26, -15), control: P(41, -14)); k.addLine(to: P(23, -28)); k.closeSubpath()
        c.setStrokeColor(gray(0)); c.setLineWidth(5); c.addPath(k); c.strokePath(); shade(c, k, (-12, 14), 66, 1, 0.45)
        for m in [-1.0, 1.0] {
            let e = CGMutablePath(); e.move(to: P(m * 5, 1)); e.addQuadCurve(to: P(m * 33, 13), control: P(m * 20, 14)); e.addQuadCurve(to: P(m * 19, -14), control: P(m * 36, -12)); e.addQuadCurve(to: P(m * 5, 1), control: P(m * 5, -12)); e.closeSubpath()
            c.setFillColor(gray(0)); c.addPath(e); c.fillPath()
        }
        c.setFillColor(gray(0)); c.beginPath(); c.addLines(between: [P(0, -6), P(-7, -20), P(-1.4, -17), P(0, -19), P(1.4, -17), P(7, -20)]); c.closePath(); c.fillPath()
        c.fill(CGRect(x: -25, y: -32, width: 50, height: 3.6))
        for x in stride(from: -17.5, through: 17.5, by: 7) { line(c, (x, -24), (x, -41), 2, 0) }
    }
}
/// The three-cornered hat. `edge` draws its edge and emblem, otherwise its body.
func tricorn(_ c: CGContext, _ cx: Double, _ cy: Double, _ s: Double, edge: Bool) {
    placed(c, cx, cy, s) {
        let h = CGMutablePath(); h.move(to: P(-76, 44)); h.addQuadCurve(to: P(0, 17), control: P(-34, 13)); h.addQuadCurve(to: P(76, 44), control: P(34, 13))
        h.addQuadCurve(to: P(27, 70), control: P(46, 46)); h.addQuadCurve(to: P(-27, 70), control: P(0, 84)); h.addQuadCurve(to: P(-76, 44), control: P(-46, 46)); h.closeSubpath()
        if edge { c.setStrokeColor(gray(1)); c.setLineWidth(3.4); c.addPath(h); c.strokePath()
            ell(c, 0, 50, 8.5, 7.5, 1); ell(c, -3.4, 49.5, 2.2, 2.4, 0); ell(c, 3.4, 49.5, 2.2, 2.4, 0); ell(c, 0, 42.5, 4.6, 3.2, 1); line(c, (-13, 36), (13, 42), 2.6, 1); line(c, (13, 36), (-13, 42), 2.6, 1)
        } else { c.setFillColor(gray(1)); c.addPath(h); c.fillPath() }
    }
}
/// piraTza: a T as wide as the word; the other letters sit under its bar. Half blocks.
func word(_ cols: Int, _ rows: Int) -> (rows: [String], stem: Int) {
    let k = 4, W = cols * k, H = rows * 2 * k, lower = 0.6, bar = 0.13; var stemCol = 0
    let px = grayCanvas(W, H) { c in
        c.setFillColor(gray: 1, alpha: 1)
        func L(_ s: String) -> (CTLine, CGRect) { let l = CTLineCreateWithAttributedString(NSAttributedString(string: s, attributes: [.font: NSFont(name: "Phosphate-Solid", size: 100)!, .foregroundColor: Color.white])); return (l, CTLineGetBoundsWithOptions(l, .useGlyphPathBounds)) }
        let (a, ar) = L("PIRA"), (z, zr) = L("ZA"), w = Double(W), h = Double(H), stem = w * 0.085, gap = w * 0.018
        let sc = (w * 0.985 - stem - gap * 2) / (ar.width + zr.width), hh = h * lower
        func set(_ l: CTLine, _ r: CGRect, _ x: Double) { c.saveGState(); c.translateBy(x: x, y: 0); c.scaleBy(x: sc, y: hh / r.height); c.textPosition = P(-r.minX, -r.minY); CTLineDraw(l, c); c.restoreGState() }
        set(a, ar, 0)
        let sx = ar.width * sc + gap; c.setFillColor(gray: 1, alpha: 1)
        c.fill(CGRect(x: sx, y: 0, width: stem, height: h)); c.fill(CGRect(x: 0, y: h * (1 - bar), width: w, height: h * bar))
        // the bar's ends hook down, as on an old printed T
        for (x, d) in [(0.0, 1.0), (w, -1.0)] { c.beginPath(); c.addLines(between: [P(x, h * (1 - bar)), P(x + d * w * 0.035, h * (1 - bar)), P(x, h * (1 - bar * 1.9))]); c.closePath(); c.fillPath() }
        set(z, zr, sx + stem + gap); stemCol = Int((sx + stem / 2) / Double(k))
    }
    func on(_ x: Int, _ y: Int) -> Bool { var n = 0; for j in 0..<k { for i in 0..<k { n += Int(px[(y * k + j) * W + x * k + i]) } }; return n > k * k * 120 }
    return ((0..<rows).map { y in String((0..<cols).map { x -> Character in switch (on(x, y * 2), on(x, y * 2 + 1)) { case (true, true): "█"; case (true, false): "▀"; case (false, true): "▄"; default: " " } }) }, stemCol)
}

// MARK: The parts of the picture

let frames = 12 // one wave of the flag, one pulse of the eyes; shown at 8 a second
let flagSkull = ["..#########..", ".###########.", "#############", "##...###...##", "##...###...##", "#####.#.#####", ".###########.", "..#.#.#.#.#..", "..#########..", "...#.#.#.#..."]
/// Flag, mast and name. Without a frame there is no flag.
func ship(_ g: Grid, _ frame: Int?, x0: Int, y0: Int, W: Int, rows: Int, sysGap: Int, sysY: Int, flagW: Int) {
    let (l, stem) = word(W, rows), m = x0 + stem
    func stay(_ xa: Double, _ ya: Double, _ xb: Double, _ yb: Double) { let n = Int(max(abs(xb - xa), abs(yb - ya))); for i in 0...n { let u = Double(i) / Double(n); g.half(Int(xa + (xb - xa) * u), Int(ya + (yb - ya) * u), rope) } }
    let y1 = Double(y0 * 2) + 4, y2 = Double(y0 * 2) + Double(rows) * 0.78, w = Double(W)
    for k in 0..<4 { stay(Double(m - 3), y1, Double(x0) + w * (0.06 + 0.15 * Double(k)), y2) }; for k in 0..<2 { stay(Double(m + 3), y1, Double(x0) + w * (0.94 - 0.13 * Double(k)), y2) }
    g.art(x0, y0, l) { _, j, _ in mix(hi, lo, Double(j) / Double(rows)) }
    for y in 0..<y0 { g.put(m, y, "█", hi) }
    if let frame {
        let ft = Double(frame) / Double(frames)
        for i in 0..<flagW { let ph = 2 * .pi * (Double(i) / 26 - ft), dy = Int((sin(ph) * 1.4 * Double(i) / Double(flagW) + 1).rounded())
            for p in 0..<(y0 * 2 - 3) where p + dy >= 0 { g.half(m + 1 + i, p + dy, mix(clothA, clothB, 0.5 + 0.5 * cos(ph))) } }
        let bob = Int((sin(2 * .pi * (14.0 / 26 - ft)) * 0.7 + 1).rounded()), sx = m + 1 + (flagW - 13) / 2
        for (j, r) in flagSkull.enumerated() { for (i, ch) in r.enumerated() where ch == "#" { g.half(sx + i, j + (y0 * 2 - 13) / 2 + bob, mark) } }
    }
    g.dots("SYSTEMS", cx: x0 + W / 2, y: sysY, gap: sysGap, sys)
}
/// Skull, hat and bones in characters, each layer in its own colors. Without a frame the eyes are dark.
func captain(_ g: Grid, _ frame: Int?, x: Int, y: Int, cols: Int, rows: Int) {
    let S = 1.24, cy = 108.0, ramp = "  .:-=+*coxX#%@", R = Array(ramp), n = Double(R.count - 1)
    func layer(_ ramp: String, _ tint: (Double) -> Color, _ d: (CGContext) -> Void) { g.art(x, y, ascii(cols, rows, ramp: ramp, d)) { _, _, c in tint(Double(R.firstIndex(of: c) ?? R.count - 1) / n) } }
    func wipe(_ d: (CGContext) -> Void) { for (j, l) in ascii(cols, rows, ramp: "  ######", d).enumerated() { for (i, c) in l.enumerated() where c != " " { g.put(x + i, y + j, " ", .white) } } }
    layer(ramp, { mix(crossLo, crossHi, $0) }) { bones($0, 100, cy, S) }; wipe { skull($0, 100, cy, S) }
    layer(ramp, { mix(boneLo, boneHi, $0) }) { skull($0, 100, cy, S) }
    wipe { tricorn($0, 100, cy, S, edge: false) }
    layer("  ::::::", { _ in hat }) { tricorn($0, 100, cy, S, edge: false) }; layer("  :-=+*o##@", { _ in trim }) { tricorn($0, 100, cy, S, edge: true) }
    guard let frame else { return }
    let glow = 0.35 + 0.65 * pow(0.5 + 0.5 * sin(2 * .pi * (Double(frame) / Double(frames) - 0.25)), 1.5), U = Double(cols) * CW / 200, ox = Double(x) * CW, oy = Double(y) * CH, H = Double(rows) * CH
    for m in [-1.0, 1.0] { let ex = ox + (100 + m * 19 * 1.24) * U, ey = oy + H - (108 - 1) * U
        g.glows += [(ex, ey, 30 * U * (0.8 + 0.3 * glow), rgb(0xff2a14, 0.75 * glow)), (ex, ey, 7.5 * U, rgb(0xff5a2a, 0.55 + 0.45 * glow)), (ex, ey, 3.4 * U, rgb(0xffe6b0, 0.4 + 0.6 * glow))] }
}
/// The line above Save becomes the sea.
func sea(_ g: Grid, _ frame: Int, y: Int, rows: Int) {
    let wave = Array("~~-.._..-~~-..__..-~")
    for j in 0..<rows { for x in 0..<g.w { let k = x + j * 7 + frame * 40 / (2 * frames) * (j % 2 == 0 ? 1 : -1), c = wave[((k % 20) + 20) % 20]; if j == 0 && c != "~" { continue }; g.put(x, y + j, c, mix(rgb(0xf79a2a), rgb(0x5a3b12), Double(j) / Double(max(1, rows - 1)))) } }
}
let card = [("RELEASE", "Antenna"), ("CREW", "piraTza Systems"), ("CARGO", "the whole world's TV"), ("PRICE", "free as the sea"), ("SAILS ON", "Mac and Android")]

// MARK: Glass and light

let ci = CIContext()
/// Old glass: light bleeds, fine dark lines, darker corners.
func glass(_ i: CGImage) -> CGImage {
    let W = 1920, H = 1080, r = CGRect(x: 0, y: 0, width: W, height: H)
    return canvas(W, H) { c in
        c.interpolationQuality = .high; c.draw(i, in: r)
        let blur = CIImage(cgImage: c.makeImage()!).clampedToExtent().applyingGaussianBlur(sigma: 9).cropped(to: r)
        c.setBlendMode(.plusLighter); c.setAlpha(0.28); c.draw(ci.createCGImage(blur, from: r)!, in: r); c.setAlpha(1); c.setBlendMode(.normal)
        c.setFillColor(CGColor(gray: 0, alpha: 0.2)); for y in stride(from: 0, to: H, by: 4) { c.fill(CGRect(x: 0, y: y, width: W, height: 1)) }
        let v = CGGradient(colorsSpace: CGColorSpaceCreateDeviceGray(), colors: [CGColor(gray: 0, alpha: 0), CGColor(gray: 0, alpha: 0.42)] as CFArray, locations: [0.62, 1])!
        c.translateBy(x: Double(W) / 2, y: Double(H) / 2); c.scaleBy(x: Double(W) / 2 * 1.25, y: Double(H) / 2 * 1.25); c.drawRadialGradient(v, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: .drawsAfterEndLocation)
    }
}
func loading(flag: Int? = nil, eyes: Int? = nil, full: Bool = false) -> CGImage {
    let g = Grid(160, 45, bg), size = 14.5
    captain(g, eyes, x: 3, y: 4, cols: 72, rows: 36)
    ship(g, flag, x0: 80, y0: 9, W: 74, rows: 13, sysGap: 3, sysY: 46, flagW: 25)
    if full { for (i, r) in card.enumerated() { let y = 366 + Double(i) * 22
        g.words.append((486, y, r.0 + " " + String(repeating: ".", count: 11 - r.0.count), label, size)); g.words.append((486 + 13 * size * 0.602, y, r.1, value, size)) } }
    for i in 0..<74 { g.put(80 + i, 40, full ? "█" : "░", full ? lo : rule) }
    return glass(g.image())
}
/// The Settings window from 144 px above the drawing down to its lower edge, `cols` characters wide.
let page = Color(srgbRed: 30 / 255, green: 30 / 255, blue: 30 / 255, alpha: 1), above = 144, below = 102
func settings(flag: Int? = nil, eyes: Int? = nil, waves: Int? = nil, art: Bool = true) -> CGImage {
    let g = Grid(245, 26, .clear)
    if art { captain(g, eyes, x: 26, y: 0, cols: 48, rows: 24); ship(g, flag, x0: 96, y0: 7, W: 120, rows: 11, sysGap: 6, sysY: 38, flagW: 27) }
    if let waves { sea(g, waves, y: 23, rows: 3) }
    let i = g.image(), W = 1960, H = 416, r = CGRect(x: 0, y: below, width: W, height: H)
    // fine lines only on the drawing; its light falls on the window
    let a = canvas(W, H) { k in k.interpolationQuality = .high; let q = CGRect(x: 0, y: 0, width: W, height: H); k.draw(i, in: q); k.setBlendMode(.sourceAtop); k.setFillColor(CGColor(gray: 0, alpha: 0.2)); for y in stride(from: 0, to: H, by: 4) { k.fill(CGRect(x: 0, y: y, width: W, height: 1)) } }
    return canvas(W, below + H + above) { c in
        c.setFillColor(page.cgColor); c.fill(CGRect(x: 0, y: 0, width: W, height: below + H + above)); c.draw(a, in: r); c.setBlendMode(.plusLighter)
        for (s, v) in [(9.0, 0.3), (48.0, 0.33)] { let b = CIImage(cgImage: a).applyingGaussianBlur(sigma: s), e = b.extent.integral; c.setAlpha(v); c.draw(ci.createCGImage(b, from: e)!, in: e.offsetBy(dx: r.minX, dy: r.minY)) }
    }
}

// MARK: Files

func bytes(_ i: CGImage) -> [UInt8] {
    var b = [UInt8](repeating: 0, count: i.width * i.height * 4)
    b.withUnsafeMutableBytes { CGContext(data: $0.baseAddress, width: i.width, height: i.height, bitsPerComponent: 8, bytesPerRow: i.width * 4, space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!.draw(i, in: CGRect(x: 0, y: 0, width: i.width, height: i.height)) }
    return b
}
func image(_ b: [UInt8], _ w: Int, _ h: Int) -> CGImage {
    CGImage(width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: w * 4, space: sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: CGDataProvider(data: Data(b) as CFData)!, decode: nil, shouldInterpolate: false, intent: .defaultIntent)!
}
/// The most see-through picture that turns `under` into `target` when laid over it.
func overlay(_ target: [UInt8], _ under: [UInt8]) -> [UInt8] {
    var o = [UInt8](repeating: 0, count: target.count)
    for p in stride(from: 0, to: target.count, by: 4) {
        var a = 0.0; for q in 0..<3 { let r = Double(target[p + q]), u = Double(under[p + q]); a = max(a, r > u ? (r - u) / (255 - u) : r < u ? (u - r) / u : 0) }
        a = min(1, (a * 255).rounded(.up) / 255); if a == 0 { continue }
        for q in 0..<3 { o[p + q] = UInt8(min(a * 255, max(0, (Double(target[p + q]) - Double(under[p + q]) * (1 - a)).rounded()))) }; o[p + 3] = UInt8((a * 255).rounded())
    }
    return o
}
let out = URL(fileURLWithPath: CommandLine.arguments[1]); var places: [String: [Int]] = [:]
func write(_ i: CGImage, _ name: String) { try! NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])!.write(to: out.appendingPathComponent(name + ".png")) }
/// Frames below one another, cut to the part that is ever visible; its place goes into places.json as x, y, width, height.
func strip(_ name: String, _ list: [[UInt8]], _ w: Int, within: CGRect? = nil) {
    let h = list[0].count / 4 / w; var x0 = w, x1 = 0, y0 = h, y1 = 0
    for l in list { for y in 0..<h { for x in 0..<w where l[(y * w + x) * 4 + 3] > 2 { x0 = min(x0, x); x1 = max(x1, x); y0 = min(y0, y); y1 = max(y1, y) } } }
    if let q = within { x0 = Int(q.minX); x1 = Int(q.maxX) - 1 }
    let cw = x1 - x0 + 1, ch = y1 - y0 + 1; var b = [UInt8](); b.reserveCapacity(cw * ch * 4 * list.count)
    for l in list { for y in y0...y1 { b += l[((y * w + x0) * 4)..<((y * w + x1 + 1) * 4)] } }
    write(image(b, cw, ch * list.count), name); places[name] = [x0, y0, cw, ch]
}
let every = Array(0..<frames)
let plain = loading(), plainB = bytes(plain); write(plain, "loading")
strip("loading-flag", every.map { overlay(bytes(loading(flag: $0)), plainB) }, 1920)
strip("loading-eyes", every.map { overlay(bytes(loading(eyes: $0)), plainB) }, 1920)
strip("loading-card", [overlay(bytes(loading(full: true)), plainB)], 1920)
let flat = [UInt8](bytes(canvas(1960, below + 416 + above) { c in c.setFillColor(page.cgColor); c.fill(CGRect(x: 0, y: 0, width: 1960, height: 2000)) }))
let still = bytes(settings())
strip("settings", [overlay(still, flat)], 1960)
strip("settings-flag", every.map { overlay(bytes(settings(flag: $0)), still) }, 1960)
strip("settings-eyes", every.map { overlay(bytes(settings(eyes: $0)), still) }, 1960)
strip("settings-sea", every.map { overlay(bytes(settings(waves: $0)), still) }, 1960, within: CGRect(x: 0, y: 0, width: 1960, height: 0))
strip("settings-more-sea", every.map { overlay(bytes(settings(waves: $0, art: false)), flat) }, 1960, within: CGRect(x: 960, y: 0, width: 160, height: 0))
try! JSONSerialization.data(withJSONObject: places, options: [.sortedKeys, .prettyPrinted]).write(to: out.appendingPathComponent("places.json"))
if CommandLine.arguments.count > 2 { // the finished pictures, to compare
    let t = Int(CommandLine.arguments[2])!; write(loading(flag: t, eyes: t, full: true), "../check-loading"); write(settings(flag: t, eyes: t, waves: t), "../check-settings")
}
