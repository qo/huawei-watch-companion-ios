import Foundation
import XCTest
@testable import WatchCore

final class RedactorTests: XCTestCase {
    private func redact(_ line: String, secrets: [String] = []) -> String {
        Redactor(knownSecrets: secrets).redact(line)
    }

    // MARK: MAC addresses

    func testMACWithColonsKeepsFirstTwoOctets() {
        XCTAssertEqual(redact("connect 6C:1A:2B:3C:4D:5E ok"), "connect 6C:1A:…[MAC] ok")
        XCTAssertEqual(redact("6c:1a:2b:3c:4d:5e"), "6c:1a:…[MAC]")
    }

    func testMACWithDashes() {
        XCTAssertEqual(redact("bssid 6C-1A-2B-3C-4D-5E"), "bssid 6C-1A-…[MAC]")
    }

    func testMACWithoutSeparators() {
        XCTAssertEqual(redact("mac=6C1A2B3C4D5E"), "mac=6C1A…[MAC]")
        XCTAssertEqual(redact("mac:aabbccddeeff;"), "mac:aabb…[MAC];")
    }

    func testTwelveDigitNumberIsNotAMAC() {
        XCTAssertEqual(redact("order 123456789012"), "order 123456789012", "all-digit 12-char runs are numbers")
    }

    func testMACInsideAUUIDIsNotMasked() {
        XCTAssertEqual(redact("id 550e8400-e29b-41d4-a716-1b2c3d4e5f6a"), "id 550e8400-e29b-41d4-a716-1b2c3d4e5f6a")
    }

    // MARK: Hex keys, UDIDs, tokens

    func testSixtyFourHexUDID() {
        let udid = String(repeating: "0123456789abcdef", count: 4)
        XCTAssertEqual(redact("udid=\(udid)"), "udid=01…[HEX64]")
    }

    func testLongHexTokenOfThirtyTwoOrMoreCharacters() {
        XCTAssertEqual(redact("token ABCDEF0123456789ABCDEF0123456789"), "token AB…[HEX32]")
        XCTAssertEqual(redact("key=" + String(repeating: "f", count: 40)), "key=ff…[HEX40]")
    }

    func testThirtyOneHexIsKept() {
        let value = String(repeating: "a", count: 31)
        XCTAssertEqual(redact("x \(value) y"), "x \(value) y")
    }

    func testShortHexIsKept() {
        XCTAssertEqual(redact("color #FF8800 error 0x1F deadbeef"), "color #FF8800 error 0x1F deadbeef")
    }

    // MARK: Account-style digit runs

    func testSixteenDigitAccountIsMasked() {
        XCTAssertEqual(redact("account 1234567890123456"), "account 12…[DIGITS16]")
    }

    func testFifteenDigitRunIsMaskedAndFourteenIsNot() {
        XCTAssertEqual(redact("123456789012345"), "12…[DIGITS15]")
        XCTAssertEqual(redact("12345678901234"), "12345678901234")
    }

    // MARK: Emails and phone numbers

    func testEmail() {
        XCTAssertEqual(redact("login john.doe+x@example.co.uk failed"), "login jo…[EMAIL] failed")
    }

    func testInternationalPhone() {
        XCTAssertEqual(redact("call +49 151 2345 6789 now"), "call +4…[PHONE] now")
        XCTAssertEqual(redact("+1-202-555-0143"), "+1…[PHONE]")
    }

    func testNationalPhone() {
        XCTAssertEqual(redact("tel (555) 123-4567"), "tel (5…[PHONE]")
        XCTAssertEqual(redact("tel 555-123-4567"), "tel 55…[PHONE]")
    }

    // MARK: Known secrets

    func testRegisteredSecretIsMaskedCaseInsensitivelyEverywhere() {
        let line = "serial HW1234SN connected; hw1234sn disconnected; again HW1234SN"
        XCTAssertEqual(redact(line, secrets: ["HW1234SN"]),
                       "serial HW…[SECRET] connected; HW…[SECRET] disconnected; again HW…[SECRET]")
    }

    func testRegisteredSecretAtRuntimeAndUnregister() {
        let r = Redactor()
        XCTAssertEqual(r.redact("serial ABCD9876"), "serial ABCD9876")
        XCTAssertTrue(r.register("ABCD9876"))
        XCTAssertEqual(r.redact("serial ABCD9876"), "serial AB…[SECRET]")
        r.unregisterAll()
        XCTAssertEqual(r.redact("serial ABCD9876"), "serial ABCD9876")
    }

    func testSecretsShorterThanMinimumAreRejected() {
        let r = Redactor()
        XCTAssertFalse(r.register("abc"))
        XCTAssertEqual(r.registeredSecretCount, 0)
        XCTAssertEqual(r.redact("abc is common"), "abc is common")
    }

    func testSecretContainingRegexCharactersIsEscaped() {
        XCTAssertEqual(redact("key a.b*c[1] end", secrets: ["a.b*c[1]"]), "key a.…[SECRET] end")
    }

    func testLongerSecretWinsOverContainedSecret() {
        XCTAssertEqual(redact("ABCDEFGH", secrets: ["ABCD", "ABCDEFGH"]), "AB…[SECRET]")
    }

    func testSharedInstanceStaticHelpers() {
        Redactor.shared.unregisterAll()
        XCTAssertTrue(Redactor.registerSecret("SERIAL-XYZ-42"))
        XCTAssertEqual(Redactor.redact("sn SERIAL-XYZ-42"), "sn SE…[SECRET]")
        Redactor.shared.unregisterAll()
    }

    // MARK: False positives (must NOT be masked)

    func testTimestampsAreKept() {
        let line = "2026-12-10T15:13:58.123Z sync start=1796000000 end=1796000600123 date 2026-12-10"
        XCTAssertEqual(redact(line), line)
    }

    func testEpochMillisecondsAreKept() {
        XCTAssertEqual(redact("t=1796000000123"), "t=1796000000123", "13 digits is below the account threshold")
    }

    func testSmallNumbersAndVersionsAreKept() {
        let line = "steps=12345 hr=72 spo2=98 gt7 fw 6.1.0.125 retry 3 code 0042 pct 100%"
        XCTAssertEqual(redact(line), line)
    }

    func testDashedUUIDLogIDsAreKept() {
        let line = "req 550e8400-e29b-41d4-a716-446655440000 trace 6ba7b810-9dad-11d1-80b4-00c04fd430c8"
        XCTAssertEqual(redact(line), line)
    }

    func testPlainWordsAndPathsAreKept() {
        let line = "HiChain pairing ok /Library/Caches/huawei.log line 42: connected"
        XCTAssertEqual(redact(line), line)
    }

    func testMaskingIsIdempotent() {
        let r = Redactor(knownSecrets: ["SERIALNUMBER9"])
        let samples = [
            "6C:1A:2B:3C:4D:5E SERIALNUMBER9 john@example.com +49 151 2345 6789 1234567890123456 " + String(repeating: "f", count: 64),
            "2026-12-10T15:13:58.123Z steps=5",
        ]
        for line in samples {
            let once = r.redact(line)
            XCTAssertEqual(r.redact(once), once)
        }
    }

    func testUnicodeAroundSecretsIsPreserved() {
        XCTAssertEqual(redact("héllo 6C:1A:2B:3C:4D:5E — ✓"), "héllo 6C:1A:…[MAC] — ✓")
    }

    func testEmptyLine() {
        XCTAssertEqual(redact(""), "")
    }
}
