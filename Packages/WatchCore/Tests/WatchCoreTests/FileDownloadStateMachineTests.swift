import XCTest
@testable import WatchCore

/// The state machine driven end to end with synthetic decrypted packets (no I/O, no crypto).
final class FileDownloadStateMachineTests: XCTestCase {

    private func ascii(_ s: String) -> [UInt8] { Array(s.utf8) }

    private func packet(_ service: UInt8, _ command: UInt8, _ body: [UInt8]) -> IncomingPacket {
        IncomingPacket(service: service, command: command, body: body)
    }

    /// Asserts the error case and returns its payload-free check through the closure.
    private func assertThrows(_ expression: @autoclosure () throws -> FileDownloadStateMachine.Step,
                              _ check: (FileDownloadError) -> Bool,
                              file: StaticString = #filePath, line: UInt = #line) {
        do {
            _ = try expression()
            XCTFail("expected an error", file: file, line: line)
        } catch let error as FileDownloadError {
            XCTAssertTrue(check(error), "unexpected error \(error)", file: file, line: line)
        } catch {
            XCTFail("non-FileDownloadError \(error)", file: file, line: line)
        }
    }

    // MARK: legacy 0A, sleep_state, four blocks of 4 bytes split across packets

    func testLegacySleepStateMultiBlockAssembly() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: false, startTime: 1000, endTime: 2000))
        XCTAssertEqual(try machine.start(), .send([HuaweiFileDownloadRequests.legacySleepInit(startTime: 1000, endTime: 2000)]))
        XCTAssertEqual(machine.expectedResponse, FileDownloadStateMachine.ExpectedResponse(service: 0x0A, command: 0x01))

        let name = "sleep_state.bin"
        // Init reply lists the file (tag 01).
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: name).serialize())),
                       .send([HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: 0x01)]))

        // Parameters: maxBlockSize 4, timeout 9 seconds.
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x02, WireTLV().with(0x04, u16: 4).with(0x05, u16: 9).serialize())),
                       .send([HuaweiFileDownloadRequests.legacyFileInfo(fileName: name)]))
        XCTAssertEqual(machine.timeoutSeconds, 9)

        // Info: length 10.
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x03, WireTLV().with(0x02, u32: 10).serialize())),
                       .send([HuaweiFileDownloadRequests.legacyBlock(fileName: name, offset: 0, size: 4)]))

        // Block 0, packets 0 and 1 (2 bytes each).
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x05, [0x00, 0x41, 0x42])), .send([]))
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x05, [0x01, 0x43, 0x44])),
                       .send([HuaweiFileDownloadRequests.legacyBlock(fileName: name, offset: 4, size: 4)]))

        // Block 1 at offset 4: one 4-byte packet, then the next block at offset 8 is only 2 bytes.
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x05, [0x00, 0x45, 0x46, 0x47, 0x48])),
                       .send([HuaweiFileDownloadRequests.legacyBlock(fileName: name, offset: 8, size: 2)]))

        // Block 2: the last 2 bytes complete the file. Completion sends 0A/06 with 06:true.
        let step = try machine.receive(packet(0x0A, 0x05, [0x00, 0x49, 0x4A]))
        let expected = DownloadedFile(fileName: name, fileType: .sleepState, newSync: false, fileId: nil,
                                      data: ascii("ABCDEFGHIJ"))
        XCTAssertEqual(step, .completed(expected, send: [HuaweiFileDownloadRequests.legacyComplete()]))

        // Further packets after completion are an error.
        assertThrows(try machine.receive(packet(0x0A, 0x05, [0x00, 0x00])), { if case .unexpectedPacket = $0 { return true }; return false })
    }

    /// Packet numbers wrap at 256 within a block. Gadgetbridge's signed-byte compare fails at packet 129 of a block;
    /// this port wraps correctly. 300 one-byte packets in one 300-byte block.
    func testLegacyPacketNumbersWrapWithinBlock() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: false, startTime: 0, endTime: 0))
        _ = try machine.start()
        _ = try machine.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").serialize()))
        _ = try machine.receive(packet(0x0A, 0x02, WireTLV().with(0x04, u16: 300).with(0x05, u16: 5).serialize()))
        _ = try machine.receive(packet(0x0A, 0x03, WireTLV().with(0x02, u32: 300).serialize()))

        var last: FileDownloadStateMachine.Step = .send([])
        for i in 0..<300 {
            let byte = UInt8(i & 0xFF)
            last = try machine.receive(packet(0x0A, 0x05, [byte, byte]))
        }
        guard case .completed(let file, _) = last else { return XCTFail("file not completed") }
        XCTAssertEqual(file.data.count, 300)
        XCTAssertEqual(file.data, (0..<300).map { UInt8($0 & 0xFF) })
    }

    func testLegacyOutOfSequencePacketIsError() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: false, startTime: 0, endTime: 0))
        _ = try machine.start()
        _ = try machine.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").serialize()))
        _ = try machine.receive(packet(0x0A, 0x02, WireTLV().with(0x04, u16: 8).with(0x05, u16: 5).serialize()))
        _ = try machine.receive(packet(0x0A, 0x03, WireTLV().with(0x02, u32: 8).serialize()))
        assertThrows(try machine.receive(packet(0x0A, 0x05, [0x01, 0x00])),
                     { if case .blockNumberMismatch(let e, let a) = $0 { return e == 0 && a == 1 }; return false })
        XCTAssertNil(machine.expectedResponse, "a failed machine waits for nothing")
    }

    func testLegacyZeroLengthFileCompletesAfterInfo() throws {
        var machine = FileDownloadStateMachine(request: .debug(fileName: "debug.bin"))
        _ = try machine.start()
        _ = try machine.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: "debug.bin").serialize()))
        _ = try machine.receive(packet(0x0A, 0x02, WireTLV().with(0x04, u16: 64).with(0x05, u16: 5).serialize()))
        let step = try machine.receive(packet(0x0A, 0x03, WireTLV().with(0x02, u32: 0).serialize()))
        XCTAssertEqual(step, .completed(DownloadedFile(fileName: "debug.bin", fileType: .debug, newSync: false, fileId: nil, data: []),
                                        send: [HuaweiFileDownloadRequests.legacyComplete()]))
    }

    /// Legacy GPS: the listing is searched for "_gps.bin" entries; the first is downloaded, the rest are reported.
    func testLegacyGpsPicksFirstGpsEntry() throws {
        var machine = FileDownloadStateMachine(request: .gps(newSync: false, workoutId: 258))
        XCTAssertEqual(try machine.start(), .send([HuaweiFileDownloadRequests.legacyGpsInit(workoutId: 258)]))
        let listing = WireTLV().with(0x01, string: "notes.txt;5_gps.bin;258_gps.bin").serialize()
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x01, listing)),
                       .send([HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: 0x02)]))
        XCTAssertEqual(machine.fileName, "5_gps.bin")
        XCTAssertEqual(machine.remainingGpsFileNames, ["258_gps.bin"])
    }

    func testLegacyGpsWithoutGpsEntryReportsNothing() throws {
        var machine = FileDownloadStateMachine(request: .gps(newSync: false, workoutId: 1))
        _ = try machine.start()
        let step = try machine.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: "other.txt").serialize()))
        XCTAssertEqual(step, .nothingToDownload)
    }

    func testLegacyFileNotListedIsError() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: false, startTime: 0, endTime: 0))
        _ = try machine.start()
        assertThrows(try machine.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: "other.bin").serialize())),
                     { $0 == .fileNotListed })
    }

    /// Block acks: 0A/04 OK (100000) keeps waiting; a non-OK ack is an error.
    func testLegacyBlockAcks() throws {
        var machine = FileDownloadStateMachine(request: .rri(newSync: false, startTime: 0, endTime: 0))
        _ = try machine.start()
        _ = try machine.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: "rrisqi_data.bin").serialize()))
        _ = try machine.receive(packet(0x0A, 0x02, WireTLV().with(0x04, u16: 8).with(0x05, u16: 5).serialize()))
        _ = try machine.receive(packet(0x0A, 0x03, WireTLV().with(0x02, u32: 8).serialize()))
        XCTAssertEqual(try machine.receive(packet(0x0A, 0x04, [0x7F, 0x04, 0x00, 0x01, 0x86, 0xA0])), .send([]))

        var refused = FileDownloadStateMachine(request: .rri(newSync: false, startTime: 0, endTime: 0))
        _ = try refused.start()
        _ = try refused.receive(packet(0x0A, 0x01, WireTLV().with(0x01, string: "rrisqi_data.bin").serialize()))
        _ = try refused.receive(packet(0x0A, 0x02, WireTLV().with(0x04, u16: 8).with(0x05, u16: 5).serialize()))
        _ = try refused.receive(packet(0x0A, 0x03, WireTLV().with(0x02, u32: 8).serialize()))
        assertThrows(try refused.receive(packet(0x0A, 0x04, [0x7F, 0x04, 0x00, 0x00, 0x00, 0x01])), { $0 == .deviceRefusedBlock })
    }

    func testLegacySleepDataHasNoInitPath() {
        var machine = FileDownloadStateMachine(request: .sleepData(newSync: false, startTime: 0, endTime: 0))
        assertThrows(try machine.start(), { if case .unsupported = $0 { return true }; return false })
    }

    // MARK: new sync 2C, sleep_state, four blocks

    func testNewSyncSleepStateMultiBlockAssembly() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 1000, endTime: 2000))
        XCTAssertEqual(try machine.start(), .send([try HuaweiFileDownloadRequests.newSyncInit(
            fileName: "sleep_state.bin", fileType: .sleepState, startTime: 1000, endTime: 2000, dictId: 0)]))
        XCTAssertEqual(machine.expectedResponse, FileDownloadStateMachine.ExpectedResponse(service: 0x2C, command: 0x01))

        // Init: name, type 0x0E, file id 7, size 10.
        let initBody = WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0E).with(0x03, byte: 0x07).with(0x04, u32: 10).serialize()
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x01, initBody)), .send([HuaweiFileDownloadRequests.newSyncInfo(fileId: 7)]))

        // Info: timeout 10 s, maxBlockSize 4, encryption on.
        let infoBody = WireTLV().with(0x01, byte: 7).with(0x02, byte: 10).with(0x03, u16: 5).with(0x04, u32: 4).with(0x05, byte: 0).serialize()
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x03, infoBody)),
                       .send([HuaweiFileDownloadRequests.newSyncBlock(fileId: 7, offset: 0, size: 4, dictId: 0, noEncrypt: false)]))
        XCTAssertEqual(machine.timeoutSeconds, 10)

        // Data packets: [fileId, offset int, unknown, data].
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 0, 0x00, 0x41, 0x42])), .send([]))
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 2, 0x00, 0x43, 0x44])),
                       .send([HuaweiFileDownloadRequests.newSyncBlock(fileId: 7, offset: 4, size: 4, dictId: 0, noEncrypt: false)]))
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 4, 0x00, 0x45, 0x46, 0x47, 0x48])),
                       .send([HuaweiFileDownloadRequests.newSyncBlock(fileId: 7, offset: 8, size: 2, dictId: 0, noEncrypt: false)]))
        let step = try machine.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 8, 0x00, 0x49, 0x4A]))
        let expected = DownloadedFile(fileName: "sleep_state.bin", fileType: .sleepState, newSync: true, fileId: 7,
                                      data: ascii("ABCDEFGHIJ"))
        XCTAssertEqual(step, .completed(expected, send: [HuaweiFileDownloadRequests.newSyncComplete(fileId: 7, status: 1)]))
    }

    func testNewSyncNoEncryptFlagFromInfoIsCarriedToBlocks() throws {
        var machine = FileDownloadStateMachine(request: .sleepData(newSync: true, startTime: 0, endTime: 0))
        _ = try machine.start()
        _ = try machine.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "sleep_data.bin").with(0x02, byte: 0x0F).with(0x03, byte: 3).with(0x04, u32: 2).serialize()))
        let step = try machine.receive(packet(0x2C, 0x03, WireTLV().with(0x01, byte: 3).with(0x02, byte: 5).with(0x03, u16: 1).with(0x04, u32: 2).with(0x05, byte: 1).serialize()))
        XCTAssertEqual(step, .send([HuaweiFileDownloadRequests.newSyncBlock(fileId: 3, offset: 0, size: 2, dictId: 0, noEncrypt: true)]))
        guard case .send(let requests) = step else { return XCTFail() }
        XCTAssertFalse(requests[0].encrypt)
    }

    /// verifySHA256 on: the hash (2C/02) is fetched after init and checked on completion. Status 1 when it matches.
    func testNewSyncHashVerificationSucceeds() throws {
        let request = FileDownloadRequest(fileName: "sleep_state.bin", fileType: .sleepState, newSync: true, verifySHA256: true)
        var machine = FileDownloadStateMachine(request: request)
        _ = try machine.start()
        let initBody = WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0E).with(0x03, byte: 7).with(0x04, u32: 4).serialize()
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x01, initBody)), .send([HuaweiFileDownloadRequests.newSyncHash(fileId: 7)]))
        XCTAssertEqual(machine.expectedResponse, FileDownloadStateMachine.ExpectedResponse(service: 0x2C, command: 0x02))

        let data = ascii("ABCD")
        let hashBody = WireTLV().with(0x01, byte: 7).with(0x03, SHA256Digest.hash(data)).serialize()
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x02, hashBody)), .send([HuaweiFileDownloadRequests.newSyncInfo(fileId: 7)]))
        let infoBody = WireTLV().with(0x01, byte: 7).with(0x02, byte: 5).with(0x03, u16: 1).with(0x04, u32: 16).serialize()
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x03, infoBody)),
                       .send([HuaweiFileDownloadRequests.newSyncBlock(fileId: 7, offset: 0, size: 4, dictId: 0, noEncrypt: false)]))
        let step = try machine.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 0, 0x00] + data))
        let expected = DownloadedFile(fileName: "sleep_state.bin", fileType: .sleepState, newSync: true, fileId: 7, data: data)
        XCTAssertEqual(step, .completed(expected, send: [HuaweiFileDownloadRequests.newSyncComplete(fileId: 7, status: 1)]))
    }

    /// Hash mismatch: the machine fails and returns the status-2 completion request inside the error, as Gadgetbridge sends it.
    func testNewSyncHashMismatchIsError() throws {
        let request = FileDownloadRequest(fileName: "sleep_state.bin", fileType: .sleepState, newSync: true, verifySHA256: true)
        var machine = FileDownloadStateMachine(request: request)
        _ = try machine.start()
        _ = try machine.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0E).with(0x03, byte: 7).with(0x04, u32: 4).serialize()))
        _ = try machine.receive(packet(0x2C, 0x02, WireTLV().with(0x01, byte: 7).with(0x03, SHA256Digest.hash(ascii("WRONG"))).serialize()))
        _ = try machine.receive(packet(0x2C, 0x03, WireTLV().with(0x01, byte: 7).with(0x02, byte: 5).with(0x03, u16: 1).with(0x04, u32: 4).serialize()))

        do {
            _ = try machine.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 0, 0x00, 0x41, 0x42, 0x43, 0x44]))
            XCTFail("hash mismatch must fail")
        } catch FileDownloadError.verificationFailed(let reply) {
            XCTAssertEqual(reply, HuaweiFileDownloadRequests.newSyncComplete(fileId: 7, status: 2))
        } catch {
            XCTFail("wrong error \(error)")
        }
        XCTAssertNil(machine.expectedResponse)
    }

    func testNewSyncZeroLengthCompletesAfterInit() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try machine.start()
        let step = try machine.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0E).with(0x03, byte: 9).with(0x04, u32: 0).serialize()))
        XCTAssertEqual(step, .completed(DownloadedFile(fileName: "sleep_state.bin", fileType: .sleepState, newSync: true, fileId: 9, data: []),
                                        send: [HuaweiFileDownloadRequests.newSyncComplete(fileId: 9, status: 1)]))
    }

    func testNewSyncUnexpectedPacketIsError() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try machine.start()
        // Waiting for 2C/01 but a 2C/03 arrives.
        assertThrows(try machine.receive(packet(0x2C, 0x03, [])), { $0 == .unexpectedPacket(service: 0x2C, command: 0x03) })
    }

    func testNewSyncWrongServiceIsError() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try machine.start()
        assertThrows(try machine.receive(packet(0x0A, 0x01, [])), { $0 == .unexpectedPacket(service: 0x0A, command: 0x01) })
    }

    func testNewSyncNameAndTypeMismatchAreErrors() throws {
        var wrongName = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try wrongName.start()
        assertThrows(try wrongName.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "other.bin").with(0x02, byte: 0x0E).with(0x03, byte: 1).with(0x04, u32: 1).serialize())),
                     { $0 == .fileNameMismatch })

        var wrongType = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try wrongType.start()
        assertThrows(try wrongType.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0F).with(0x03, byte: 1).with(0x04, u32: 1).serialize())),
                     { $0 == .fileTypeMismatch })
    }

    func testNewSyncFileIdAndOffsetMismatchAreErrors() throws {
        func inBlock() throws -> FileDownloadStateMachine {
            var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
            _ = try machine.start()
            _ = try machine.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0E).with(0x03, byte: 7).with(0x04, u32: 4).serialize()))
            _ = try machine.receive(packet(0x2C, 0x03, WireTLV().with(0x01, byte: 7).with(0x02, byte: 5).with(0x03, u16: 1).with(0x04, u32: 4).serialize()))
            return machine
        }

        var badId = try inBlock()
        assertThrows(try badId.receive(packet(0x2C, 0x05, [0x08, 0, 0, 0, 0, 0x00, 0x41])),
                     { $0 == .fileIdMismatch(expected: 7, actual: 8) })

        var badOffset = try inBlock()
        assertThrows(try badOffset.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 2, 0x00, 0x41])),
                     { $0 == .offsetMismatch(expected: 0, actual: 2) })
    }

    func testNewSyncDataOverflowIsError() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try machine.start()
        _ = try machine.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0E).with(0x03, byte: 7).with(0x04, u32: 4).serialize()))
        _ = try machine.receive(packet(0x2C, 0x03, WireTLV().with(0x01, byte: 7).with(0x02, byte: 5).with(0x03, u16: 1).with(0x04, u32: 4).serialize()))
        assertThrows(try machine.receive(packet(0x2C, 0x05, [0x07, 0, 0, 0, 0, 0x00, 1, 2, 3, 4, 5])),
                     { $0 == .dataOverflow(expectedSize: 4) })
    }

    /// 2C/04 acks are ignored while the block is in flight; the machine keeps waiting.
    func testNewSyncBlockAckIsIgnored() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try machine.start()
        _ = try machine.receive(packet(0x2C, 0x01, WireTLV().with(0x01, string: "sleep_state.bin").with(0x02, byte: 0x0E).with(0x03, byte: 7).with(0x04, u32: 2).serialize()))
        _ = try machine.receive(packet(0x2C, 0x03, WireTLV().with(0x01, byte: 7).with(0x02, byte: 5).with(0x03, u16: 1).with(0x04, u32: 2).serialize()))
        XCTAssertEqual(try machine.receive(packet(0x2C, 0x04, [])), .send([]))
        XCTAssertEqual(machine.expectedResponse, FileDownloadStateMachine.ExpectedResponse(service: 0x2C, command: 0x05))
    }

    func testStartTwiceIsWrongState() throws {
        var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: 0, endTime: 0))
        _ = try machine.start()
        assertThrows(try machine.start(), { $0 == .wrongState })
    }

    /// The returned file type and name are what the caller routes on, and the description never includes the bytes.
    func testDownloadedFileDescriptionHidesBytes() {
        let file = DownloadedFile(fileName: "sleep_state.bin", fileType: .sleepState, newSync: true, fileId: 7, data: ascii("SECRETBYTES"))
        XCTAssertFalse(file.description.contains("SECRET"))
        XCTAssertTrue(file.description.contains("sleep_state.bin"))
    }
}
