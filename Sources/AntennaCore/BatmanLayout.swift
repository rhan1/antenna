import CoreGraphics
import Foundation

public struct BatmanGrid: Equatable, Sendable {
    public let columns: Int
    public let rows: Int
    /// Row-major from the top left, with coordinates local to the screen and y growing down.
    public let tiles: [CGRect]
    public let tileAspect: Double
}

public enum BatmanLayout {
    public static let maxTiles = 25
    public static let minTileWidth: CGFloat = 400
    public static let targetAspect = 16.0 / 9.0

    public static func grid(for size: CGSize) -> BatmanGrid {
        guard size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 else {
            return BatmanGrid(columns: 2, rows: 1, tiles: [], tileAspect: 0)
        }
        let columns = max(2, Int(min(size.width / minTileWidth, CGFloat(Int.max / 2)).rounded(.down)))
        let idealRows = Double(size.height) * Double(columns) * targetAspect / Double(size.width)
        let maxRows = max(1, Int(min(size.height, CGFloat(Int.max / 2))))
        let lower = max(1, min(maxRows, Int(min(idealRows.rounded(.down), Double(Int.max / 2)))))
        let upper = min(maxRows, lower + 1)
        func error(_ c: Int, _ r: Int) -> Double {
            abs((Double(size.width) / Double(c)) / (Double(size.height) / Double(r)) / targetAspect - 1)
        }
        var c = columns
        var r = error(c, lower) <= error(c, upper) ? lower : upper
        if c > maxTiles / r {
            var bestCount = 0
            var bestError = Double.infinity
            for candidateC in 2...maxTiles {
                for candidateR in 1...(maxTiles / candidateC) {
                    let count = candidateC * candidateR
                    let candidateError = error(candidateC, candidateR)
                    if count > bestCount || (count == bestCount && (candidateError < bestError || (candidateError == bestError && candidateC > c))) {
                        c = candidateC
                        r = candidateR
                        bestCount = count
                        bestError = candidateError
                    }
                }
            }
        }
        return BatmanGrid(columns: c, rows: r, tiles: tileRects(columns: c, rows: r, in: size),
                          tileAspect: (Double(size.width) / Double(c)) / (Double(size.height) / Double(r)))
    }

    public static func tileRects(columns: Int, rows: Int, in size: CGSize) -> [CGRect] {
        guard columns > 0, rows > 0, size.width.isFinite, size.height.isFinite, size.width >= 0, size.height >= 0 else { return [] }
        func edge(_ i: Int, _ count: Int, _ length: CGFloat) -> CGFloat {
            i == count ? length : (CGFloat(i) * length / CGFloat(count)).rounded()
        }
        return (0..<rows).flatMap { row in
            (0..<columns).map { col in
                let x = edge(col, columns, size.width), y = edge(row, rows, size.height)
                return CGRect(x: x, y: y, width: edge(col + 1, columns, size.width) - x,
                              height: edge(row + 1, rows, size.height) - y)
            }
        }
    }

    public static func coversExactly(_ tiles: [CGRect], size: CGSize) -> Bool {
        guard size.width.isFinite, size.height.isFinite, size.width >= 0, size.height >= 0 else { return false }
        var area: CGFloat = 0
        for (index, tile) in tiles.enumerated() {
            guard tile.origin.x.isFinite, tile.origin.y.isFinite, tile.width.isFinite, tile.height.isFinite,
                  tile.width >= 0, tile.height >= 0, tile.minX >= 0, tile.minY >= 0,
                  tile.maxX <= size.width, tile.maxY <= size.height else { return false }
            for other in tiles[..<index] {
                let intersection = tile.intersection(other)
                if !intersection.isNull && intersection.width > 0 && intersection.height > 0 { return false }
            }
            area += tile.width * tile.height
        }
        return area == size.width * size.height
    }
}
