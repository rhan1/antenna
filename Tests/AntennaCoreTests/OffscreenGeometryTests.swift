import XCTest
import AntennaCore

final class OffscreenGeometryTests: XCTestCase {
    func testVirtualScreenAndBatmanGrid() {
        let screen = OffscreenGeometry.virtualScreen(size: CGSize(width: 1800, height: 1169))
        XCTAssertEqual(screen, CGRect(x: -30000, y: 0, width: 1800, height: 1169))
        let displays = [CGRect(x: 0, y: 0, width: 1800, height: 1169),
                        CGRect(x: 1800, y: 0, width: 2560, height: 1440),
                        CGRect(x: -1920, y: 0, width: 1920, height: 1080)]
        XCTAssertFalse(OffscreenGeometry.intersectsAny(screen, screens: displays))
        XCTAssertTrue(OffscreenGeometry.intersectsAny(displays[0], screens: displays))
        XCTAssertEqual(BatmanLayout.grid(for: screen.size).tiles.count, 20)
    }
}
