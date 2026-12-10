import XCTest
@testable import WatchStore
final class WatchStoreTests: XCTestCase { func testSchemaVersion() { XCTAssertEqual(WatchStoreVersion.schema, 1) } }
