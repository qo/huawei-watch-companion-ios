// Tests for the TruSleep binary decoders (Huawei/Sleep/HuaweiTruSleepParser.swift).
// Vectors are ported verbatim from Gadgetbridge's TestHuaweiTruSleepParser.java (Copyright (C) 2024 Martin.JM, AGPL-3.0):
// the hex inputs and the expected PPG samples are generated from that file, not retyped.
import XCTest
@testable import WatchCore

final class TruSleepParserTests: XCTestCase {
    private func bytes(_ hex: String) -> [UInt8] {
        guard let b = Bytes.fromHex(hex) else {
            XCTFail("invalid hex in test vector")
            return []
        }
        return b
    }

    private func ppg(_ time: Int64, _ flags: UInt16) -> HuaweiTruSleepParser.TruSleepDataPpg {
        HuaweiTruSleepParser.TruSleepDataPpg(startTime: time, flags: Int16(bitPattern: flags))
    }

    private func acc(_ time: Int32, _ flags: Int16) -> HuaweiTruSleepParser.TruSleepDataAcc {
        HuaweiTruSleepParser.TruSleepDataAcc(startTime: time, flags: flags)
    }

    // MARK: Gadgetbridge vectors

    func testParseState() {
        let input = bytes("0100000002000000000000000000000003000000050000000000000000000000")
        XCTAssertEqual(HuaweiTruSleepParser.parseState(input), [
            HuaweiTruSleepParser.TruSleepStatus(startTime: 1, endTime: 2),
            HuaweiTruSleepParser.TruSleepStatus(startTime: 3, endTime: 5),
        ])
    }

    func testParseDataPpgVectors() {
        let expected1: [HuaweiTruSleepParser.TruSleepDataPpg] = [
            ppg(1728789362820, 0xfde8),
            ppg(1728789336970, 0xfde8),
            ppg(1728789367450, 0xdabd),
            ppg(1728789332230, 0xb792),
            ppg(1728789362540, 0x9467),
            ppg(1728789327480, 0x713b),
            ppg(1728789357790, 0x4e10),
            ppg(1728789322570, 0x2ae5),
            ppg(1728789352880, 0x07b9),
            ppg(1728789374760, 0x06ee),
            ppg(1728789332950, 0x08ac),
            ppg(1728789354320, 0x06bd),
            ppg(1728789313530, 0x06be),
            ppg(1728789333050, 0x077c),
            ppg(1728789358130, 0x06db),
            ppg(1728789322400, 0x05cc),
            ppg(1728789349170, 0x07e2),
            ppg(1728789371550, 0x069b),
            ppg(1728789332280, 0x06c2),
            ppg(1728789357530, 0x06e9),
            ppg(1728789321800, 0x0692),
            ppg(1728789354140, 0x0639),
            ppg(1728789316550, 0x0738),
            ppg(1728789348720, 0x05e0),
            ppg(1728789317540, 0x0664),
            ppg(1728789350890, 0x05d9),
            ppg(1728789318190, 0x06e2),
            ppg(1728789353390, 0x0778),
            ppg(1728789322380, 0x0687),
            ppg(1728789356240, 0x0760),
            ppg(1728789331470, 0x034d),
            ppg(1728789366670, 0x0a72),
            ppg(1728789335830, 0x0684),
            ppg(1728789369850, 0x06aa),
            ppg(1728789338170, 0x0624),
            ppg(1728789376070, 0x0540),
            ppg(1728789348100, 0x07ca),
            ppg(1728789313550, 0x06df),
            ppg(1728789349930, 0x082d),
            ppg(1728789317570, 0x0687),
            ppg(1728789354630, 0x08d2),
            ppg(1728789325640, 0x0a4b),
        ]
        let expected2: [HuaweiTruSleepParser.TruSleepDataPpg] = [
            ppg(1728782072680, 0x40dd),
            ppg(1728782073730, 0x3811),
            ppg(1728782074770, 0x2f45),
            ppg(1728782075810, 0x2678),
            ppg(1728782076680, 0x1dfc),
            ppg(1728782077540, 0x2261),
            ppg(1728782078420, 0x271f),
            ppg(1728782079290, 0x2bdd),
            ppg(1728782080120, 0x1afc),
            ppg(1728782080960, 0x247b),
            ppg(1728782081760, 0x118b),
            ppg(1728782082560, 0x0a26),
            ppg(1728782083390, 0x227a),
            ppg(1728782084220, 0x1c1e),
            ppg(1728782085060, 0x2891),
            ppg(1728782085920, 0x18fe),
            ppg(1728782086830, 0x2550),
            ppg(1728782087720, 0x27c8),
            ppg(1728782088630, 0x1cd4),
            ppg(1728782089540, 0x201b),
            ppg(1728782090450, 0x2362),
            ppg(1728782091400, 0x1be3),
            ppg(1728782092320, 0x1273),
            ppg(1728782093220, 0x1062),
            ppg(1728782094160, 0x22ec),
            ppg(1728782095070, 0x20b6),
            ppg(1728782096040, 0x12d2),
            ppg(1728782097030, 0x32b2),
            ppg(1728782097960, 0x0adc),
            ppg(1728782098900, 0x1193),
            ppg(1728782099810, 0x325a),
            ppg(1728782100680, 0x272e),
            ppg(1728782101540, 0x119b),
            ppg(1728782102420, 0x1767),
            ppg(1728782103280, 0x0ef3),
            ppg(1728782104140, 0x152e),
        ]
        let expected3: [HuaweiTruSleepParser.TruSleepDataPpg] = [
            ppg(1728780469210, 0x3d54),
            ppg(1728780470370, 0x520e),
            ppg(1728780471490, 0x6927),
            ppg(1728780472550, 0x4056),
            ppg(1728780473690, 0x3768),
            ppg(1728780474800, 0x3cb6),
            ppg(1728780475890, 0x3e10),
            ppg(1728780476980, 0x2cb2),
            ppg(1728780478140, 0x2969),
            ppg(1728780479370, 0x26c7),
            ppg(1728780480540, 0x2653),
            ppg(1728780481770, 0x2fea),
            ppg(1728780482960, 0x2fcc),
            ppg(1728780484060, 0x3c74),
            ppg(1728780485160, 0x38c9),
            ppg(1728780486250, 0x3902),
            ppg(1728780487350, 0x3b67),
            ppg(1728780488460, 0x3997),
            ppg(1728780489650, 0x2fea),
            ppg(1728780490900, 0x2cc9),
            ppg(1728780492090, 0x26c5),
            ppg(1728780493280, 0x2ebb),
            ppg(1728780494460, 0x2d65),
            ppg(1728780495580, 0x3364),
            ppg(1728780496750, 0x35dd),
            ppg(1728780497920, 0x3906),
            ppg(1728780499040, 0x2f7e),
        ]
        XCTAssertEqual(HuaweiTruSleepParser.parseData(bytes("02B000403B0B672AAADA13C109A915E707BE130C06E3112104F80F84182F0888109900390805121004850E4317EC07C911D4037610C701580E2A02310F6B022B100E0448119B075B154F099916390A07191A0E9B00D10E2D02A7105405AAE8FDE8FDBDDA92B767943B71104EE52AB907EE06AC08BD06BE067C07DB06CC05E2079B06C206E906920639063807E0056406D905E2067807870660074D03720A8406AA0624064005CA07DF062D088706D2084B0A00")).dataPPGs, expected1)
        XCTAssertEqual(HuaweiTruSleepParser.parseData(bytes("027500F61E0B6724BB0C016968685756585753545050535354565B595B5B5B5F5C5A5E5B61635D5E5B5756585656AADD401138452F7826FC1D61221F27DD2BFC1A7B248B11260A7A221E1C9128FE185025C827D41C1B206223E31B73126210EC22B620D212B232DC0A93115A322E279B116717F30E2E1500")).dataPPGs, expected2)
        XCTAssertEqual(HuaweiTruSleepParser.parseData(bytes("025A00B2180B671BBB410174706A726F6D6D747B757B776E6E6D6E6F777D77777670757570AA543D0E52276956406837B63C103EB22C6929C7265326EA2FCC2F743CC9380239673B9739EA2FC92CC526BB2E652D6433DD3506397E2F00")).dataPPGs, expected3)
    }

    func testParseDataAccVector() {
        let result = HuaweiTruSleepParser.parseData(bytes("0107F02A0B670000B6"))
        XCTAssertEqual(result.dataPPGs.count, 0)
        XCTAssertEqual(result.dataACCs, [acc(0x670b2af0, 0x0000)])
    }

    func testParsePadding() {
        let expected = [acc(0x670b2af0, 0x0000)]
        let withOnePad = HuaweiTruSleepParser.parseData(bytes("000107F02A0B670000B6"))
        XCTAssertEqual(withOnePad.dataPPGs.count, 0)
        XCTAssertEqual(withOnePad.dataACCs, expected)

        let withManyPad = HuaweiTruSleepParser.parseData(bytes("00000000000107F02A0B670000B6"))
        XCTAssertEqual(withManyPad.dataPPGs.count, 0)
        XCTAssertEqual(withManyPad.dataACCs, expected)
    }

    func testParseFailureVectorsYieldNothing() {
        let inputs = [
            "0105F02A0B670000B6",
            "0100F02A0B670000B6",
            "0108F02A0B670000B6",
            "027600F61E0B6724BB0C016968685756585753545050535354565B595B5B5B5F5C5A5E5B61635D5E5B5756585656AADD401138452F7826FC1D61221F27DD2BFC1A7B248B11260A7A221E1C9128FE185025C827D41C1B206223E31B73126210EC22B620D212B232DC0A93115A322E279B116717F30E2E1500",
            "027500F61E0B6723BB0C016968685756585753545050535354565B595B5B5B5F5C5A5E5B61635D5E5B5756585656AADD401138452F7826FC1D61221F27DD2BFC1A7B248B11260A7A221E1C9128FE185025C827D41C1B206223E31B73126210EC22B620D212B232DC0A93115A322E279B116717F30E2E1500",
            "025A00B2180B671BCC410174706A726F6D6D747B757B776E6E6D6E6F777D77777670757570AA543D0E52276956406837B63C103EB22C6929C7265326EA2FCC2F743CC9380239673B9739EA2FC92CC526BB2E652D6433DD3506397E2F00",
            "025A00B2180B671BBB410174706A726F6D6D747B757B776E6E6D6E6F777D77777670757570DD543D0E52276956406837B63C103EB22C6929C7265326EA2FCC2F743CC9380239673B9739EA2FC92CC526BB2E652D6433DD3506397E2F00",
            "025A00B2180B671BBB410FFFFFFA726F6D6D747B757B776E6E6D6E6F777D77777670757570AA543D0E52276956406837B63C103EB22C6929C7265326EA2FCC2F743CC9380239673B9739EA2FC92CC526BB2E652D6433DD3506397E2F00",
        ]
        XCTAssertEqual(inputs.count, 8)
        for hex in inputs {
            let result = HuaweiTruSleepParser.parseData(bytes(hex))
            XCTAssertEqual(result.dataPPGs.count, 0, "input \(hex)")
            XCTAssertEqual(result.dataACCs.count, 0, "input \(hex)")
        }
    }

    // MARK: hand-built packets (Java layout, little-endian)

    func testRawCompressedPpgPacket() {
        // ts 1000 s; count 2; peaks raw [1, 2]; amplitudes raw [0x1234, -1]
        let packet: [UInt8] = [0xE8, 0x03, 0x00, 0x00, 2,
                               0xAA, 0x01, 0x00, 0x02, 0x00,
                               0xAA, 0x34, 0x12, 0xFF, 0xFF]
        let stream: [UInt8] = [0x02, UInt8(packet.count), 0x00] + packet
        let result = HuaweiTruSleepParser.parseData(stream)
        XCTAssertEqual(result.dataPPGs, [
            HuaweiTruSleepParser.TruSleepDataPpg(startTime: 1_000_010, flags: 0x1234),
            HuaweiTruSleepParser.TruSleepDataPpg(startTime: 1_000_020, flags: -1),
        ])
    }

    func testCompressedPpgPacketWithRestarts() {
        // ts 1000 s; count 3
        // peaks: first 100, delta 5 -> 105, restart to absolute 500
        // amplitudes: offset 1000, deltas +10 -> 1010, restart with -20 -> 980, delta -5 -> 995
        let packet: [UInt8] = [0xE8, 0x03, 0x00, 0x00, 3,
                               0xBB, 0x64, 0x00, 0x05, 0xFF, 0xF4, 0x01,
                               0xBB, 0xE8, 0x03, 0x0A, 0xFF, 0xEC, 0xFF, 0xFB]
        let stream: [UInt8] = [0x02, UInt8(packet.count), 0x00] + packet
        let result = HuaweiTruSleepParser.parseData(stream)
        XCTAssertEqual(result.dataPPGs, [
            HuaweiTruSleepParser.TruSleepDataPpg(startTime: 1_001_000, flags: 1010),
            HuaweiTruSleepParser.TruSleepDataPpg(startTime: 1_001_050, flags: 980),
            HuaweiTruSleepParser.TruSleepDataPpg(startTime: 1_005_000, flags: 995),
        ])
    }

    func testPpgPacketWithBadCountIsDroppedAndStreamContinues() {
        // count 0 is invalid: the PPG packet is dropped, the following ACC packet still decodes
        let badPpg: [UInt8] = [0xE8, 0x03, 0x00, 0x00, 0]
        let accPacket: [UInt8] = [0x01, 0x07, 0xF0, 0x2A, 0x0B, 0x67, 0x00, 0x00, 0xB6]
        let stream: [UInt8] = [0x02, UInt8(badPpg.count), 0x00] + badPpg + accPacket
        let result = HuaweiTruSleepParser.parseData(stream)
        XCTAssertEqual(result.dataPPGs, [])
        XCTAssertEqual(result.dataACCs, [self.acc(0x670b2af0, 0)])
    }

    func testStreamStopsAtTruncatedPacket() {
        // The PPG length runs past the end: nothing after it is read
        let stream: [UInt8] = [0x02, 0x40, 0x00, 0xE8, 0x03, 0x00, 0x00, 1]
        let result = HuaweiTruSleepParser.parseData(stream)
        XCTAssertEqual(result.dataPPGs, [])
        XCTAssertEqual(result.dataACCs, [])
    }

    func testStateIgnoresTrailingPartialRecord() {
        let input = bytes("0100000002000000000000000000000003000000050000000000000000000000" + "0100")
        XCTAssertEqual(HuaweiTruSleepParser.parseState(input).count, 2)
        XCTAssertEqual(HuaweiTruSleepParser.parseState(bytes("01000000")).count, 0)
    }
}
