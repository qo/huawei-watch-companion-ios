import XCTest
@testable import WatchCore

/// Known-answer tests for the integrity check the file-download path uses (Gadgetbridge fileComplete: SHA-256 of the
/// assembled file against the band's 2C/02 hash). The protocol uses no CRC, so no CRC is implemented here.
/// Vectors are FIPS 180-4 / NIST examples.
final class FileDownloadHashTests: XCTestCase {

    func testSHA256EmptyMessage() {
        XCTAssertEqual(Bytes.hex(SHA256Digest.hash([])),
                       "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
    }

    func testSHA256Abc() {
        XCTAssertEqual(Bytes.hex(SHA256Digest.hash(Array("abc".utf8))),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    /// 448-bit message: the padding spills into a second 64-byte block.
    func testSHA256TwoBlockMessage() {
        let message = Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)
        XCTAssertEqual(Bytes.hex(SHA256Digest.hash(message)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
    }
}
