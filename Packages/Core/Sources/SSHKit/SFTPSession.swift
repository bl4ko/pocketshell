import Foundation
import NIOCore
import NIOSSH
import SFTPKit

public enum SFTPError: Error, Equatable, Sendable {
    case protocolError(String)
    case status(code: UInt32, message: String)
    case closed
}

public actor SFTPSession {
    private let channel: Channel
    private var framing = SFTPFraming()
    private var pending: [UInt32: CheckedContinuation<SFTPResponse, Error>] = [:]
    private var versionContinuation: CheckedContinuation<Void, Error>?
    private var nextID: UInt32 = 0
    private var readerTask: Task<Void, Never>?

    init(channel: Channel) {
        self.channel = channel
    }

    func start(chunks: AsyncStream<Data>) async throws {
        readerTask = Task { [weak self] in
            for await chunk in chunks {
                await self?.consume(chunk)
            }
            await self?.streamEnded()
        }
        try await handshake()
    }

    private func handshake() async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            versionContinuation = continuation
            send(SFTPPacket.initPacket())
        }
    }

    public func realPath(_ path: String) async throws -> String {
        let response = try await request { SFTPPacket.realPath(id: $0, path: path) }
        guard case .name(_, let entries) = response, let first = entries.first else {
            throw try Self.unexpected(response)
        }
        return first.filename
    }

    public static func isSafeEntryName(_ name: String) -> Bool {
        !name.isEmpty && name != "." && name != ".." && !name.contains("/") && !name.contains("\\")
            && !name.unicodeScalars.contains { $0.value == 0 }
    }

    public func listDirectory(_ path: String) async throws -> [SFTPName] {
        let handle = try await openDirHandle(path)
        defer { Task { try? await self.closeHandle(handle) } }
        var entries: [SFTPName] = []
        while true {
            let response = try await request { SFTPPacket.readDir(id: $0, handle: handle) }
            switch response {
            case .name(_, let batch):
                entries.append(contentsOf: batch)
            case .status(_, SFTPStatusCode.eof, _):
                return entries.filter { Self.isSafeEntryName($0.filename) }
            default:
                throw try Self.unexpected(response)
            }
        }
    }

    public func download(_ path: String) async throws -> Data {
        var data = Data()
        try await streamDownload(path) { chunk in
            data.append(chunk)
        }
        return data
    }

    public func download(_ path: String, to destination: URL) async throws {
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }
        do {
            try await streamDownload(path) { chunk in
                try handle.write(contentsOf: chunk)
            }
        } catch {
            try? handle.close()
            try? FileManager.default.removeItem(at: destination)
            throw error
        }
    }

    private func streamDownload(_ path: String, write: (Data) throws -> Void) async throws {
        let response = try await request { SFTPPacket.openRead(id: $0, path: path) }
        guard case .handle(_, let handle) = response else {
            throw try Self.unexpected(response)
        }
        defer { Task { try? await self.closeHandle(handle) } }
        let chunkSize: UInt32 = 32768
        let window = 8
        var received: [UInt64: Data] = [:]
        var writeCursor: UInt64 = 0
        var eofOffset: UInt64?
        var nextOffset: UInt64 = 0
        try await withThrowingTaskGroup(of: (UInt64, UInt32, Data?).self) { group in
            var inFlight = 0
            func issue(_ offset: UInt64, _ length: UInt32) {
                inFlight += 1
                group.addTask {
                    let response = try await self.request {
                        SFTPPacket.read(id: $0, handle: handle, offset: offset, length: length)
                    }
                    switch response {
                    case .data(_, let payload): return (offset, length, payload)
                    case .status(_, SFTPStatusCode.eof, _): return (offset, length, nil)
                    default: throw try Self.unexpected(response)
                    }
                }
            }
            while true {
                while eofOffset == nil, inFlight < window {
                    issue(nextOffset, chunkSize)
                    nextOffset += UInt64(chunkSize)
                }
                guard inFlight > 0, let (offset, length, payload) = try await group.next() else { break }
                inFlight -= 1
                guard let payload, !payload.isEmpty else {
                    eofOffset = min(eofOffset ?? offset, offset)
                    continue
                }
                received[offset] = payload
                let end = offset + UInt64(payload.count)
                if payload.count < Int(length), end < (eofOffset ?? .max) {
                    issue(end, length - UInt32(payload.count))
                }
                while let next = received.removeValue(forKey: writeCursor) {
                    try write(next)
                    writeCursor += UInt64(next.count)
                }
            }
        }
        while let next = received.removeValue(forKey: writeCursor) {
            try write(next)
            writeCursor += UInt64(next.count)
        }
        if !received.isEmpty {
            throw SFTPError.protocolError("gap in download at offset \(writeCursor)")
        }
    }

    public func close() async {
        readerTask?.cancel()
        try? await channel.close()
        for continuation in pending.values {
            continuation.resume(throwing: SFTPError.closed)
        }
        pending = [:]
    }

    private func openDirHandle(_ path: String) async throws -> Data {
        let response = try await request { SFTPPacket.openDir(id: $0, path: path) }
        guard case .handle(_, let handle) = response else {
            throw try Self.unexpected(response)
        }
        return handle
    }

    private func closeHandle(_ handle: Data) async throws {
        _ = try await request { SFTPPacket.close(id: $0, handle: handle) }
    }

    private func request(_ build: (UInt32) -> Data) async throws -> SFTPResponse {
        nextID &+= 1
        let id = nextID
        let packet = build(id)
        return try await withCheckedThrowingContinuation { continuation in
            pending[id] = continuation
            send(packet)
        }
    }

    private func send(_ data: Data) {
        var buffer = channel.allocator.buffer(capacity: data.count)
        buffer.writeBytes(data)
        channel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))
            .whenFailure { [weak self] error in
                Task { await self?.failAll(error) }
            }
    }

    private func consume(_ chunk: Data) {
        for response in framing.append(chunk) {
            dispatch(response)
        }
    }

    private func dispatch(_ response: SFTPResponse) {
        switch response {
        case .version:
            versionContinuation?.resume()
            versionContinuation = nil
        case .status(let id, let code, let message):
            if code != SFTPStatusCode.ok, code != SFTPStatusCode.eof {
                pending.removeValue(forKey: id)?
                    .resume(throwing: SFTPError.status(code: code, message: message))
            } else {
                pending.removeValue(forKey: id)?.resume(returning: response)
            }
        case .handle(let id, _), .data(let id, _), .name(let id, _):
            pending.removeValue(forKey: id)?.resume(returning: response)
        }
    }

    private func streamEnded() {
        failAll(SFTPError.closed)
    }

    private func failAll(_ error: Error) {
        versionContinuation?.resume(throwing: error)
        versionContinuation = nil
        for continuation in pending.values {
            continuation.resume(throwing: error)
        }
        pending = [:]
    }

    private static func unexpected(_ response: SFTPResponse) throws -> SFTPError {
        if case .status(_, let code, let message) = response {
            return SFTPError.status(code: code, message: message)
        }
        return SFTPError.protocolError("\(response)")
    }
}

extension SSHConnection {
    public func openSFTP() async throws -> SFTPSession {
        var continuation: AsyncStream<Data>.Continuation!
        let chunks = AsyncStream<Data> { continuation = $0 }
        let dataHandler = ShellDataHandler(continuation: continuation)

        let childChannel = try await createChildChannel { child in
            child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                child.pipeline.addHandler(dataHandler)
            }
        }
        return try await closingOnFailure(childChannel) {
            try setupFault?(childChannel)
            try await childChannel.triggerUserOutboundEvent(
                SSHChannelRequestEvent.SubsystemRequest(subsystem: "sftp", wantReply: true)
            )
            let session = SFTPSession(channel: childChannel)
            try await session.start(chunks: chunks)
            return session
        }
    }
}
