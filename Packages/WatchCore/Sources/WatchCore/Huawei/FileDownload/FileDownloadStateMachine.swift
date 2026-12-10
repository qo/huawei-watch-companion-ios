// Ported from Gadgetbridge (AGPL-3.0, Copyright (C) 2024 Martin.JM and Gadgetbridge contributors):
// service/devices/huawei/HuaweiFileDownloadManager.java (startDownload, sendFileDownloadInit, getDownloadParameters,
// getFileHash, getFileInfo, downloadNextFileBlock, handleFileData, fileComplete). Re-implemented as a pure,
// I/O-free state machine: no timers, no sockets, no crypto. Timeouts and encryption are the caller's job.
import Foundation

/// Drives one file download. The caller feeds decrypted incoming packets and sends what the machine returns.
///
/// Usage:
///     var machine = FileDownloadStateMachine(request: .sleepState(newSync: true, startTime: s, endTime: e))
///     var step = try machine.start()                       // send the returned requests (encrypt if `encrypt`)
///     while true {
///         // wait for a packet matching machine.expectedResponse (or a block ack), with the timeout in
///         // machine.timeoutSeconds, decrypt it, then:
///         switch try machine.receive(IncomingPacket(service: s, command: c, body: b)) {
///         case .send(let requests): /* send them, keep waiting */ continue
///         case .completed(let file, let send): /* send, then route file.data by file.fileType */ break
///         case .nothingToDownload: break
///         }
///         break
///     }
///
/// Flow (legacy 0A): init (names) -> parameters (maxBlockSize, timeout) -> info (length) -> blocks
/// 0A/04 request then 0A/05 packets numbered from 0 per block, until the file size is reached, then 0A/06.
/// Length 0 completes straight after info. Legacy GPS picks the first "*_gps.bin" in the listing; the others are in
/// `remainingGpsFileNames`.
///
/// Flow (new sync 2C): init (name, type, fileId, size) -> [hash 2C/02, only if `verifySHA256`] -> info (fileId,
/// timeout, maxBlockSize, noEncrypt) -> blocks: 2C/04 request, then 2C/05 packets, each carrying fileId and offset.
/// When the next block is needed, the machine returns a new 2C/04. Completion sends 2C/06 with status 1, or status 2
/// when a verification fails. The size-0 case completes after init.
///
/// Errors leave the machine in a failed state. Discard it and start a new one. This port follows the Java
/// behaviour, with these deliberate differences:
/// - Legacy packet numbers wrap at 256. Java's signed byte compare fails at packet 129 of a block.
/// - A 2C data packet's offset must equal the bytes received so far. Java ignores the offset.
/// - A non-OK 0A/04 ack is an error. Java ignores it, and the download then times out.
/// - A 2C/04 ack is ignored (its body format is unknown). A 0A/04 ack is parsed.
/// - Oversized data is an error. Java throws a BufferOverflowException there.
/// - Not ported: the old-sync "shortcut" to the next queued file, and the device-initiated P2P path (addToQueue with
///   initFormDevice). Each file gets its own machine, so the caller re-inits per file.
public struct FileDownloadStateMachine: Sendable {

    /// The packet the machine waits for next. Block acks (0A/04, 2C/04) are accepted in addition while receiving data.
    public struct ExpectedResponse: Equatable, Sendable {
        public let service: UInt8
        public let command: UInt8

        public init(service: UInt8, command: UInt8) {
            self.service = service
            self.command = command
        }
    }

    public enum Step: Equatable, Sendable {
        /// Send these requests, then wait for the next packet.
        case send([OutgoingRequest])
        /// The file is assembled and verified. Send these completion requests, then stop.
        case completed(DownloadedFile, send: [OutgoingRequest])
        /// Legacy GPS only: the band listed no "*_gps.bin" for this workout. Nothing to download.
        case nothingToDownload
    }

    private enum Phase: Equatable, Sendable {
        case ready
        case awaitingInit
        case awaitingParameters
        case awaitingHash
        case awaitingInfo
        case awaitingBlock
        case finished
        case failed
    }

    public let request: FileDownloadRequest
    /// The name the transfer runs on. Equals `request.fileName`, except for legacy GPS, where it is picked from the listing.
    public private(set) var fileName: String
    /// Legacy GPS only: the other "*_gps.bin" names from the listing, which the caller may download with new machines.
    public private(set) var remainingGpsFileNames: [String] = []
    /// Seconds to wait for each reply, from the band's parameters (legacy) or info (new sync). Nil before that reply.
    public private(set) var timeoutSeconds: Int?

    private var phase: Phase = .ready
    private var fileId: UInt8 = 0
    private var fileSize = 0
    private var maxBlockSize = 0
    private var noEncrypt = false
    private var expectedHash: [UInt8]?
    private var buffer: [UInt8] = []
    private var blockStart = 0
    private var nextPacketNumber: UInt8 = 0

    public init(request: FileDownloadRequest) {
        self.request = request
        self.fileName = request.fileName
    }

    /// The packet the machine is waiting for, or nil when it is not waiting.
    public var expectedResponse: ExpectedResponse? {
        let service = request.newSync ? HuaweiFileService.newSync : HuaweiFileService.legacy
        switch phase {
        case .awaitingInit:
            return ExpectedResponse(service: service, command: request.newSync ? NewSyncFileCommand.initRequest : LegacyFileCommand.initRequest)
        case .awaitingParameters:
            return ExpectedResponse(service: service, command: LegacyFileCommand.parameters)
        case .awaitingHash:
            return ExpectedResponse(service: service, command: NewSyncFileCommand.hash)
        case .awaitingInfo:
            return ExpectedResponse(service: service, command: request.newSync ? NewSyncFileCommand.info : LegacyFileCommand.fileInfo)
        case .awaitingBlock:
            return ExpectedResponse(service: service, command: request.newSync ? NewSyncFileCommand.blockData : LegacyFileCommand.blockData)
        case .ready, .finished, .failed:
            return nil
        }
    }

    /// Sends the first request (FileDownloadInit). Call once.
    public mutating func start() throws -> Step {
        guard phase == .ready else { throw FileDownloadError.wrongState }
        do {
            let first: OutgoingRequest
            if request.newSync {
                first = try HuaweiFileDownloadRequests.newSyncInit(
                    fileName: request.fileName,
                    fileType: request.fileType,
                    startTime: request.startTime,
                    endTime: request.endTime,
                    dictId: request.dictId
                )
            } else {
                first = try legacyInitRequest()
            }
            phase = .awaitingInit
            return .send([first])
        } catch {
            phase = .failed
            throw error
        }
    }

    /// Feeds one decrypted packet. Throws on any mismatch or malformed body. The machine is then failed.
    public mutating func receive(_ packet: IncomingPacket) throws -> Step {
        do {
            return try handle(packet)
        } catch {
            phase = .failed
            throw error
        }
    }

    // MARK: dispatch

    private mutating func handle(_ packet: IncomingPacket) throws -> Step {
        let service = request.newSync ? HuaweiFileService.newSync : HuaweiFileService.legacy

        // Block acks are not part of the data flow. Gadgetbridge ignores them, so they do not advance the state.
        if phase == .awaitingBlock, packet.service == service, packet.command == LegacyFileCommand.block {
            if !request.newSync, try wire({ try HuaweiFileDownloadResponses.legacyBlockAck(packet.body) }) == false {
                throw FileDownloadError.deviceRefusedBlock
            }
            return .send([])
        }

        guard let expected = expectedResponse, packet.service == expected.service, packet.command == expected.command else {
            throw FileDownloadError.unexpectedPacket(service: packet.service, command: packet.command)
        }

        switch phase {
        case .awaitingInit:
            if request.newSync { return try onNewSyncInit(packet.body) }
            return try onLegacyInit(packet.body)
        case .awaitingParameters:
            return try onLegacyParameters(packet.body)
        case .awaitingHash:
            return try onNewSyncHash(packet.body)
        case .awaitingInfo:
            if request.newSync { return try onNewSyncInfo(packet.body) }
            return try onLegacyInfo(packet.body)
        case .awaitingBlock:
            return try onBlockData(packet.body)
        case .ready, .finished, .failed:
            throw FileDownloadError.unexpectedPacket(service: packet.service, command: packet.command)
        }
    }

    // MARK: legacy 0A steps

    private func legacyInitRequest() throws -> OutgoingRequest {
        switch request.fileType {
        case .debug:
            return HuaweiFileDownloadRequests.legacyDebugInit()
        case .sleepState:
            return HuaweiFileDownloadRequests.legacySleepInit(startTime: request.startTime, endTime: request.endTime)
        case .gps:
            guard let workoutId = request.workoutId else { throw FileDownloadError.unsupported("legacy GPS without a workout id") }
            return HuaweiFileDownloadRequests.legacyGpsInit(workoutId: workoutId)
        case .rri:
            return HuaweiFileDownloadRequests.legacyRriInit(startTime: request.startTime, endTime: request.endTime)
        case .sleepData, .pdr, .sequenceData, .ecgAnalysis, .unknown:
            // Gadgetbridge's legacy init has no branch for these and throws "Unknown file type".
            throw FileDownloadError.unsupported("no legacy init for \(request.fileType)")
        }
    }

    private mutating func onLegacyInit(_ body: [UInt8]) throws -> Step {
        let names = try wire { try HuaweiFileDownloadResponses.legacyFileNames(body) }
        if request.fileType == .gps {
            let gpsNames = names.filter { $0.contains("_gps.bin") }
            guard let first = gpsNames.first else {
                phase = .finished
                return .nothingToDownload
            }
            fileName = first
            remainingGpsFileNames = Array(gpsNames.dropFirst())
        } else {
            guard names.contains(request.fileName) else { throw FileDownloadError.fileNotListed }
        }
        guard let typeByte = request.fileType.legacyParameterByte else {
            throw FileDownloadError.unsupported("no legacy parameter type for \(request.fileType)")
        }
        phase = .awaitingParameters
        return .send([HuaweiFileDownloadRequests.legacyParameters(fileTypeByte: typeByte)])
    }

    private mutating func onLegacyParameters(_ body: [UInt8]) throws -> Step {
        let parameters = try wire { try HuaweiFileDownloadResponses.legacyParameters(body) }
        guard parameters.maxBlockSize > 0 else { throw FileDownloadError.invalidBlockSize(Int(parameters.maxBlockSize)) }
        maxBlockSize = Int(parameters.maxBlockSize)
        timeoutSeconds = Int(parameters.timeoutSeconds)
        phase = .awaitingInfo
        return .send([HuaweiFileDownloadRequests.legacyFileInfo(fileName: fileName)])
    }

    private mutating func onLegacyInfo(_ body: [UInt8]) throws -> Step {
        let length = try wire { try HuaweiFileDownloadResponses.legacyFileLength(body) }
        guard length >= 0 else { throw FileDownloadError.invalidFileSize(Int(length)) }
        fileSize = Int(length)
        if fileSize == 0 {
            return try finish()
        }
        return requestNextBlock()
    }

    // MARK: new sync 2C steps

    private mutating func onNewSyncInit(_ body: [UInt8]) throws -> Step {
        let reply = try wire { try HuaweiFileDownloadResponses.newSyncInit(body) }
        guard reply.fileName == request.fileName else { throw FileDownloadError.fileNameMismatch }
        guard HuaweiDownloadFileType.fromNewSyncTypeByte(reply.fileTypeByte) == request.fileType else {
            throw FileDownloadError.fileTypeMismatch
        }
        guard reply.fileSize >= 0 else { throw FileDownloadError.invalidFileSize(Int(reply.fileSize)) }
        fileId = reply.fileId
        fileSize = Int(reply.fileSize)

        if request.verifySHA256 {
            phase = .awaitingHash
            return .send([HuaweiFileDownloadRequests.newSyncHash(fileId: fileId)])
        }
        if fileSize == 0 {
            return try finish()
        }
        return sendNewSyncInfo()
    }

    private mutating func onNewSyncHash(_ body: [UInt8]) throws -> Step {
        let reply = try wire { try HuaweiFileDownloadResponses.newSyncHash(body) }
        guard reply.fileId == fileId else { throw FileDownloadError.fileIdMismatch(expected: fileId, actual: reply.fileId) }
        expectedHash = reply.hash
        if fileSize == 0 {
            return try finish()
        }
        return sendNewSyncInfo()
    }

    private mutating func onNewSyncInfo(_ body: [UInt8]) throws -> Step {
        let info = try wire { try HuaweiFileDownloadResponses.newSyncInfo(body) }
        guard info.fileId == fileId else { throw FileDownloadError.fileIdMismatch(expected: fileId, actual: info.fileId) }
        guard info.maxBlockSize > 0 else { throw FileDownloadError.invalidBlockSize(Int(info.maxBlockSize)) }
        maxBlockSize = Int(info.maxBlockSize)
        timeoutSeconds = Int(info.timeoutSeconds)
        noEncrypt = info.noEncrypt
        return requestNextBlock()
    }

    private mutating func sendNewSyncInfo() -> Step {
        phase = .awaitingInfo
        return .send([HuaweiFileDownloadRequests.newSyncInfo(fileId: fileId)])
    }

    // MARK: blocks

    /// Asks for the next block (Java downloadNextFileBlock). Offset is the bytes received so far.
    private mutating func requestNextBlock() -> Step {
        blockStart = buffer.count
        nextPacketNumber = 0
        let size = min(fileSize - buffer.count, maxBlockSize)
        phase = .awaitingBlock
        let offset = Int32(buffer.count)
        if request.newSync {
            return .send([HuaweiFileDownloadRequests.newSyncBlock(
                fileId: fileId,
                offset: offset,
                size: Int32(size),
                dictId: request.dictId,
                noEncrypt: noEncrypt
            )])
        }
        return .send([HuaweiFileDownloadRequests.legacyBlock(fileName: fileName, offset: offset, size: Int32(size))])
    }

    private mutating func onBlockData(_ body: [UInt8]) throws -> Step {
        if request.newSync {
            let block = try wire { try HuaweiFileDownloadResponses.newSyncBlockData(body) }
            guard block.fileId == fileId else { throw FileDownloadError.fileIdMismatch(expected: fileId, actual: block.fileId) }
            guard Int(block.offset) == buffer.count else {
                throw FileDownloadError.offsetMismatch(expected: buffer.count, actual: Int(block.offset))
            }
            return try append(block.data)
        }
        let block = try wire { try HuaweiFileDownloadResponses.legacyBlockData(body) }
        guard block.number == nextPacketNumber else {
            throw FileDownloadError.blockNumberMismatch(expected: nextPacketNumber, actual: block.number)
        }
        nextPacketNumber &+= 1
        return try append(block.data)
    }

    private mutating func append(_ data: [UInt8]) throws -> Step {
        guard buffer.count + data.count <= fileSize else { throw FileDownloadError.dataOverflow(expectedSize: fileSize) }
        buffer.append(contentsOf: data)
        if buffer.count >= fileSize {
            return try finish()
        }
        if buffer.count - blockStart >= maxBlockSize {
            return requestNextBlock()
        }
        return .send([])
    }

    // MARK: completion

    /// Java fileComplete. Legacy: complete with `06: true`. New sync: SHA-256 check when verifying, then complete with
    /// status 1, or status 2 and a verification error.
    private mutating func finish() throws -> Step {
        let file = DownloadedFile(
            fileName: fileName,
            fileType: request.fileType,
            newSync: request.newSync,
            fileId: request.newSync ? fileId : nil,
            data: buffer
        )
        if !request.newSync {
            phase = .finished
            return .completed(file, send: [HuaweiFileDownloadRequests.legacyComplete()])
        }
        var verified = true
        if request.verifySHA256 {
            verified = expectedHash.map { $0 == SHA256Digest.hash(buffer) } ?? false
        }
        let complete = HuaweiFileDownloadRequests.newSyncComplete(fileId: fileId, status: verified ? 1 : 2)
        guard verified else { throw FileDownloadError.verificationFailed(reply: complete) }
        phase = .finished
        return .completed(file, send: [complete])
    }

    // MARK: helpers

    /// Converts WireError from the parsers into the state machine's error type.
    private func wire<T>(_ body: () throws -> T) throws -> T {
        do {
            return try body()
        } catch let error as WireError {
            throw FileDownloadError.malformed(error)
        }
    }
}
