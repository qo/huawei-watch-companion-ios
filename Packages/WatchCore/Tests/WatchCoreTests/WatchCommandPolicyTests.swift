import XCTest
@testable import WatchCore

final class WatchCommandPolicyTests: XCTestCase {
    func testFactoryResetIsAlwaysRefused() {
        XCTAssertTrue(WatchCommandPolicy.isForbidden(service: 0x01, command: 0x0D))
        XCTAssertThrowsError(try WatchCommandPolicy.check(service: 0x01, command: 0x0D)) { error in
            XCTAssertEqual((error as? WatchCommandPolicy.Refusal)?.command, 0x0D)
        }
    }

    func testFirmwareUpdateServiceIsRefused() {
        for command in UInt8(0)...0x20 {
            XCTAssertTrue(WatchCommandPolicy.isForbidden(service: 0x09, command: command))
        }
    }

    func testEverythingTheSyncAndPairingUseIsAllowed() {
        let used: [(UInt8, UInt8)] = [
            (0x01, 0x01), (0x01, 0x02), (0x01, 0x03), (0x01, 0x05), (0x01, 0x07), (0x01, 0x08), (0x01, 0x10),
            (0x01, 0x28), (0x01, 0x2C), (0x01, 0x30), (0x01, 0x31), (0x01, 0x33), (0x01, 0x37), (0x01, 0x3E),
            (0x07, 0x03), (0x07, 0x0A), (0x07, 0x0B), (0x07, 0x0C), (0x07, 0x0D), (0x17, 0x07), (0x17, 0x08),
            (0x17, 0x0A), (0x17, 0x15), (0x2C, 0x01), (0x2C, 0x04), (0x2C, 0x06), (0x34, 0x01), (0x1A, 0x05),
        ]
        for (s, c) in used { XCTAssertFalse(WatchCommandPolicy.isForbidden(service: s, command: c), String(format: "%02X/%02X", s, c)) }
    }
}
