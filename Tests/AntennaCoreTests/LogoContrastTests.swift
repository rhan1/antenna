import XCTest
@testable import AntennaCore

final class LogoContrastTests: XCTestCase {
    /// A logo: mostly transparent, with `painted` pixels of the given colors.
    private func logo(_ painted: [UInt32: Int]) -> [UInt32] {
        [UInt32](repeating: 0, count: 100) + painted.flatMap { [UInt32](repeating: $0.key, count: $0.value) }
    }

    private func lost(_ pixels: [UInt32]) -> [Bool] {
        [LogoContrast.lightSquare, LogoContrast.darkSquare].map { LogoContrast.isLost(pixels, on: $0) }
    }

    func testWhiteIsLostOnLightAndBlackOnDark() {
        XCTAssertEqual(lost(logo([0xFFFF_FFFF: 50])), [true, false])
        XCTAssertEqual(lost(logo([0xFF00_0000: 50])), [false, true])
        XCTAssertEqual(lost(logo([0xFF00_7AFF: 50])), [false, false])
    }

    func testASmallReadablePartKeepsTheSquare() {
        XCTAssertEqual(lost(logo([0xFFFF_FFFF: 90, 0xFF00_0000: 10])), [false, false])
        XCTAssertEqual(lost(logo([0xFFFF_FFFF: 99, 0xFF00_0000: 1])), [true, false])
    }

    func testTransparencyCounts() {
        XCTAssertEqual(lost(logo([0x1000_0000: 50])), [true, true], "a faint shadow shows on neither")
        XCTAssertEqual(lost(logo([:])), [false, false], "an empty picture changes nothing")
    }
}
