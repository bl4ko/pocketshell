import Crypto
import Foundation
import KeyKit
import Models
import NIOCore
import NIOPosix
import NIOSSH

public enum SSHError: Error, Equatable, Sendable {
    case notConnected
    case connectionClosed
    case hostKeyMismatch(stored: String, presented: String)
    case hostKeyUntrusted(host: String, port: Int, fingerprint: String)
    case authenticationFailed
    case commandFailed(exitStatus: Int)
}

public struct HostKeyChallenge: Equatable, Sendable, Identifiable {
    public var id: String { "\(hostID.uuidString):\(hostname):\(port):\(fingerprint)" }
    public let hostID: UUID
    public let hostName: String
    public let hostname: String
    public let port: Int
    public let fingerprint: String
    public let keyType: String

    public init(
        hostID: UUID, hostName: String, hostname: String, port: Int, fingerprint: String, keyType: String
    ) {
        self.hostID = hostID
        self.hostName = hostName
        self.hostname = hostname
        self.port = port
        self.fingerprint = fingerprint
        self.keyType = keyType
    }
}

public typealias HostKeyApprover = @Sendable (HostKeyChallenge) async -> Bool

public struct ShellStream: Sendable {
    public let output: AsyncStream<Data>
    public let write: @Sendable (Data) async throws -> Void
    public let resize: @Sendable (_ cols: Int, _ rows: Int) async throws -> Void
    public let close: @Sendable () async -> Void
}

public struct SSHHop: Sendable {
    public let host: HostConfig
    public let key: DeviceKeyMaterial

    public init(host: HostConfig, key: DeviceKeyMaterial) {
        self.host = host
        self.key = key
    }
}

public actor SSHConnection {
    private let host: HostConfig
    private let key: DeviceKeyMaterial
    private let knownHosts: KnownHostsStore
    private let hops: [SSHHop]
    private let handshakeTimeout: Double
    private let onUnknownHostKey: HostKeyApprover?
    private let execLimiter: ExecLimiter
    private var channel: Channel?
    private var hopChannels: [Channel] = []
    var setupFault: (@Sendable (Channel) throws -> Void)?

    public init(
        host: HostConfig,
        key: DeviceKeyMaterial,
        knownHosts: KnownHostsStore,
        hops: [SSHHop] = [],
        handshakeTimeout: Double = 15,
        maxConcurrentExecs: Int = 4,
        onUnknownHostKey: HostKeyApprover? = nil
    ) {
        self.host = host
        self.key = key
        self.knownHosts = knownHosts
        self.hops = hops
        self.handshakeTimeout = handshakeTimeout
        self.onUnknownHostKey = onUnknownHostKey
        self.execLimiter = ExecLimiter(limit: max(1, maxConcurrentExecs))
    }

    public var isConnected: Bool {
        channel?.isActive ?? false
    }

    var activeChannel: Channel? {
        channel
    }

    var activeExecCount: Int {
        execLimiter.activeCount
    }

    var peakConcurrentExecs: Int {
        execLimiter.peakActive
    }

    public func connect() async throws {
        do {
            var parent: Channel?
            for hop in hops {
                let hopChannel: Channel
                if let parent {
                    hopChannel = try await jump(through: parent, to: hop.host, key: hop.key)
                } else {
                    hopChannel = try await dial(host: hop.host, key: hop.key)
                }
                hopChannels.append(hopChannel)
                parent = hopChannel
            }
            if let parent {
                channel = try await jump(through: parent, to: host, key: key)
            } else {
                channel = try await dial(host: host, key: key)
            }
        } catch {
            await closeHops()
            throw error
        }
    }

    private func orderedHostnames(for host: HostConfig) -> [String] {
        let names = host.hostnames
        guard names.count > 1, let preferred = PreferredHostnameCache.shared.hostname(for: host.id),
            names.contains(preferred)
        else { return names }
        return [preferred] + names.filter { $0 != preferred }
    }

    private func dial(host: HostConfig, key: DeviceKeyMaterial) async throws -> Channel {
        var lastError: Error = SSHError.notConnected
        var addresses = SSHAddressAttempts(orderedHostnames(for: host))
        while let attempt = addresses.next() {
            try Task.checkCancellation()
            var candidate = host
            candidate.hostname = attempt.hostname
            do {
                let channel = try await dialOnce(host: candidate, key: key, timeout: attempt.timeout)
                PreferredHostnameCache.shared.record(attempt.hostname, for: host.id)
                return channel
            } catch let error as SSHError {
                if error == .authenticationFailed || isHostKeyFailure(error) { throw error }
                lastError = error
            } catch {
                addresses.retryIfTimedOut(attempt, error: error)
                lastError = error
            }
        }
        throw lastError
    }

    private func dialOnce(host: HostConfig, key: DeviceKeyMaterial, timeout: TimeAmount) async throws -> Channel {
        let userAuth = KeyAuthDelegate(username: host.username, key: key)
        let approvalGate = ApprovalPause()
        let serverAuth = TOFUServerAuthDelegate(
            hostConfig: host,
            hostname: host.hostname,
            store: knownHosts,
            onUnknownHostKey: onUnknownHostKey,
            onApprovalStart: { approvalGate.markPaused() }
        )
        let handshake = HandshakeWaiter()

        let bootstrap = ClientBootstrap(group: MultiThreadedEventLoopGroup.singleton)
            .connectTimeout(timeout)
            .channelOption(ChannelOptions.socketOption(.so_keepalive), value: 1)
            .channelInitializer { channel in
                channel.eventLoop.makeCompletedFuture {
                    let config = SSHClientConfiguration(userAuthDelegate: userAuth, serverAuthDelegate: serverAuth)
                    let sshHandler = NIOSSHHandler(
                        role: .client(config),
                        allocator: channel.allocator,
                        inboundChildChannelInitializer: nil
                    )
                    try channel.pipeline.syncOperations.addHandler(sshHandler)
                    try channel.pipeline.syncOperations.addHandler(handshake)
                }
            }

        let channel = try await bootstrap.connect(host: host.hostname, port: host.port).get()
        do {
            try await waitForHandshake(handshake, approvalGate: approvalGate)
        } catch {
            try? await channel.close()
            throw error
        }
        return channel
    }

    private func jump(through parent: Channel, to host: HostConfig, key: DeviceKeyMaterial) async throws -> Channel {
        var lastError: Error = SSHError.notConnected
        for hostname in orderedHostnames(for: host) {
            try Task.checkCancellation()
            var candidate = host
            candidate.hostname = hostname
            do {
                let channel = try await jumpOnce(through: parent, to: candidate, key: key)
                PreferredHostnameCache.shared.record(hostname, for: host.id)
                return channel
            } catch let error as SSHError {
                if error == .authenticationFailed || isHostKeyFailure(error) { throw error }
                lastError = error
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    private func jumpOnce(through parent: Channel, to host: HostConfig, key: DeviceKeyMaterial) async throws -> Channel
    {
        let userAuth = KeyAuthDelegate(username: host.username, key: key)
        let approvalGate = ApprovalPause()
        let serverAuth = TOFUServerAuthDelegate(
            hostConfig: host,
            hostname: host.hostname,
            store: knownHosts,
            onUnknownHostKey: onUnknownHostKey,
            onApprovalStart: { approvalGate.markPaused() }
        )
        let handshake = HandshakeWaiter()
        let originator = try SocketAddress(ipAddress: "127.0.0.1", port: 0)
        let channelType = SSHChannelType.directTCPIP(
            .init(targetHost: host.hostname, targetPort: host.port, originatorAddress: originator)
        )

        let promise = parent.eventLoop.makePromise(of: Channel.self)
        parent.eventLoop.execute {
            parent.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
                switch result {
                case .success(let handler):
                    handler.createChannel(promise, channelType: channelType) { child, _ in
                        child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                            child.eventLoop.makeCompletedFuture {
                                let config = SSHClientConfiguration(
                                    userAuthDelegate: userAuth,
                                    serverAuthDelegate: serverAuth
                                )
                                try child.pipeline.syncOperations.addHandler(SSHChannelDataCodec())
                                try child.pipeline.syncOperations.addHandler(
                                    NIOSSHHandler(
                                        role: .client(config),
                                        allocator: child.allocator,
                                        inboundChildChannelInitializer: nil
                                    ))
                                try child.pipeline.syncOperations.addHandler(handshake)
                            }
                        }
                    }
                case .failure(let error):
                    promise.fail(error)
                }
            }
        }

        let child = try await promise.futureResult.get()
        do {
            try await waitForHandshake(handshake, approvalGate: approvalGate)
        } catch {
            try? await child.close()
            throw error
        }
        return child
    }

    private func waitForHandshake(_ handshake: HandshakeWaiter, approvalGate: ApprovalPause) async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask { try await handshake.waitForAuth() }
            group.addTask {
                try await Task.sleep(for: .seconds(self.handshakeTimeout))
                if approvalGate.isPaused {
                    try await Task.sleep(for: .seconds(300))
                }
                throw DeadlineExceeded(seconds: self.handshakeTimeout)
            }
            defer { group.cancelAll() }
            try await group.next()
        }
    }

    private func isHostKeyFailure(_ error: SSHError) -> Bool {
        switch error {
        case .hostKeyMismatch, .hostKeyUntrusted: true
        default: false
        }
    }

    private func closeHops() async {
        for hop in hopChannels.reversed() {
            try? await hop.close()
        }
        hopChannels = []
    }

    public func disconnect() async {
        let channel = self.channel
        self.channel = nil
        execLimiter.cancelAll(throwing: SSHError.connectionClosed)
        if let channel {
            try? await channel.close()
        }
        await closeHops()
    }

    public func waitUntilClosed() async {
        guard let channel else { return }
        try? await channel.closeFuture.get()
    }

    public func exec(_ command: String) async throws -> String {
        try await execLimiter.acquire()
        defer { execLimiter.release() }
        return try await runExecChannel(command)
    }

    private func runExecChannel(_ command: String) async throws -> String {
        try Task.checkCancellation()
        let collector = ExecCollector()
        let childChannel = try await createChildChannel { child in
            child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                child.pipeline.addHandler(collector)
            }
        }

        return try await closingOnFailure(childChannel) {
            try setupFault?(childChannel)
            try await sendUTF8Locale(childChannel)
            let exec = SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
            try await childChannel.triggerUserOutboundEvent(exec)
            return try await withTaskCancellationHandler {
                try await collector.result()
            } onCancel: {
                collector.cancel(channel: childChannel)
            }
        }
    }

    public func exec(_ command: String, timeout: Double) async throws -> String {
        try await withDeadline(seconds: timeout) {
            try await self.exec(command)
        }
    }

    public func probeAlive(timeout: Double = 5) async throws -> Bool {
        guard isConnected else { return false }
        do {
            _ = try await withDeadline(seconds: timeout) {
                try await self.runExecChannel("true")
            }
            return true
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return false
        }
    }

    public func openShell(command: String? = nil, cols: Int, rows: Int) async throws -> ShellStream {
        var continuation: AsyncStream<Data>.Continuation!
        let output = AsyncStream<Data> { continuation = $0 }
        let dataHandler = ShellDataHandler(continuation: continuation)

        let childChannel = try await createChildChannel { child in
            child.setOption(ChannelOptions.allowRemoteHalfClosure, value: true).flatMap {
                child.pipeline.addHandler(dataHandler)
            }
        }

        let pty = SSHChannelRequestEvent.PseudoTerminalRequest(
            wantReply: true,
            term: "xterm-256color",
            terminalCharacterWidth: cols,
            terminalRowHeight: rows,
            terminalPixelWidth: 0,
            terminalPixelHeight: 0,
            terminalModes: SSHTerminalModes([:])
        )
        try await closingOnFailure(childChannel) {
            try setupFault?(childChannel)
            try await sendUTF8Locale(childChannel)
            try await childChannel.triggerUserOutboundEvent(pty)
            if let command {
                try await childChannel.triggerUserOutboundEvent(
                    SSHChannelRequestEvent.ExecRequest(command: command, wantReply: true)
                )
            } else {
                try await childChannel.triggerUserOutboundEvent(SSHChannelRequestEvent.ShellRequest(wantReply: true))
            }
        }

        return ShellStream(
            output: output,
            write: { data in
                var buffer = childChannel.allocator.buffer(capacity: data.count)
                buffer.writeBytes(data)
                try await childChannel.writeAndFlush(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))
            },
            resize: { cols, rows in
                let change = SSHChannelRequestEvent.WindowChangeRequest(
                    terminalCharacterWidth: cols,
                    terminalRowHeight: rows,
                    terminalPixelWidth: 0,
                    terminalPixelHeight: 0
                )
                try await childChannel.triggerUserOutboundEvent(change)
            },
            close: {
                try? await childChannel.close()
            }
        )
    }

    func setSetupFault(_ fault: (@Sendable (Channel) throws -> Void)?) {
        setupFault = fault
    }

    func closingOnFailure<T>(_ channel: Channel, _ body: () async throws -> T) async throws -> T {
        do {
            return try await body()
        } catch {
            try? await channel.close()
            throw error
        }
    }

    private func sendUTF8Locale(_ childChannel: Channel) async throws {
        let env = SSHChannelRequestEvent.EnvironmentRequest(wantReply: false, name: "LANG", value: "en_US.UTF-8")
        try await childChannel.triggerUserOutboundEvent(env)
    }

    func createChildChannel(
        _ initializer: @escaping @Sendable (Channel) -> EventLoopFuture<Void>
    ) async throws -> Channel {
        guard let channel, channel.isActive else { throw SSHError.notConnected }
        let promise = channel.eventLoop.makePromise(of: Channel.self)
        channel.eventLoop.execute {
            channel.pipeline.handler(type: NIOSSHHandler.self).whenComplete { result in
                switch result {
                case .success(let handler):
                    handler.createChannel(promise) { child, _ in initializer(child) }
                case .failure(let error):
                    promise.fail(error)
                }
            }
        }
        return try await promise.futureResult.get()
    }
}

final class SSHChannelDataCodec: ChannelDuplexHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData
    typealias InboundOut = ByteBuffer
    typealias OutboundIn = ByteBuffer
    typealias OutboundOut = SSHChannelData

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard channelData.type == .channel, case .byteBuffer(let buffer) = channelData.data else { return }
        context.fireChannelRead(wrapInboundOut(buffer))
    }

    func write(context: ChannelHandlerContext, data: NIOAny, promise: EventLoopPromise<Void>?) {
        let buffer = unwrapOutboundIn(data)
        context.write(wrapOutboundOut(SSHChannelData(type: .channel, data: .byteBuffer(buffer))), promise: promise)
    }
}

private final class ApprovalPause: @unchecked Sendable {
    private let lock = NSLock()
    private var paused = false

    func markPaused() {
        lock.lock()
        paused = true
        lock.unlock()
    }

    var isPaused: Bool {
        lock.lock()
        defer { lock.unlock() }
        return paused
    }
}

final class TOFUServerAuthDelegate: NIOSSHClientServerAuthenticationDelegate, @unchecked Sendable {
    private let hostConfig: HostConfig
    private let hostname: String
    private let store: KnownHostsStore
    private let onUnknownHostKey: HostKeyApprover?
    private let onApprovalStart: @Sendable () -> Void

    init(
        hostConfig: HostConfig,
        hostname: String,
        store: KnownHostsStore,
        onUnknownHostKey: HostKeyApprover?,
        onApprovalStart: @escaping @Sendable () -> Void = {}
    ) {
        self.hostConfig = hostConfig
        self.hostname = hostname
        self.store = store
        self.onUnknownHostKey = onUnknownHostKey
        self.onApprovalStart = onApprovalStart
    }

    func validateHostKey(hostKey: NIOSSHPublicKey, validationCompletePromise: EventLoopPromise<Void>) {
        let line = String(openSSHPublicKey: hostKey)
        let verdict: KnownHostsStore.Verdict
        do {
            verdict = try store.check(
                hostID: hostConfig.id, hostnames: hostConfig.hostnames, port: hostConfig.port, publicKeyLine: line)
        } catch {
            validationCompletePromise.fail(error)
            return
        }
        switch verdict {
        case .match:
            validationCompletePromise.succeed(())
        case .firstUse:
            let fingerprint = KnownHostsStore.fingerprint(publicKeyLine: line)
            guard let approver = onUnknownHostKey else {
                validationCompletePromise.fail(
                    SSHError.hostKeyUntrusted(host: hostname, port: hostConfig.port, fingerprint: fingerprint))
                return
            }
            let keyType = String(line.split(separator: " ").first ?? "")
            let challenge = HostKeyChallenge(
                hostID: hostConfig.id,
                hostName: hostConfig.name,
                hostname: hostname,
                port: hostConfig.port,
                fingerprint: fingerprint,
                keyType: keyType
            )
            onApprovalStart()
            Task {
                let approved = await approver(challenge)
                guard approved else {
                    validationCompletePromise.fail(
                        SSHError.hostKeyUntrusted(host: hostname, port: hostConfig.port, fingerprint: fingerprint))
                    return
                }
                do {
                    try store.trust(hostID: hostConfig.id, host: hostname, port: hostConfig.port, publicKeyLine: line)
                    validationCompletePromise.succeed(())
                } catch {
                    validationCompletePromise.fail(error)
                }
            }
        case .mismatch(let stored, let presented):
            validationCompletePromise.fail(SSHError.hostKeyMismatch(stored: stored, presented: presented))
        }
    }
}

final class KeyAuthDelegate: NIOSSHClientUserAuthenticationDelegate, @unchecked Sendable {
    private let username: String
    private let key: DeviceKeyMaterial
    private var offered = false

    init(username: String, key: DeviceKeyMaterial) {
        self.username = username
        self.key = key
    }

    func nextAuthenticationType(
        availableMethods: NIOSSHAvailableUserAuthenticationMethods,
        nextChallengePromise: EventLoopPromise<NIOSSHUserAuthenticationOffer?>
    ) {
        guard !offered, availableMethods.contains(.publicKey) else {
            nextChallengePromise.fail(SSHError.authenticationFailed)
            return
        }
        offered = true
        let privateKey: NIOSSHPrivateKey =
            switch key {
            case .enclave(let key): NIOSSHPrivateKey(secureEnclaveP256Key: key)
            case .software(let key): NIOSSHPrivateKey(p256Key: key)
            case .ed25519(let key): NIOSSHPrivateKey(ed25519Key: key)
            }
        nextChallengePromise.succeed(
            NIOSSHUserAuthenticationOffer(
                username: username,
                serviceName: "",
                offer: .privateKey(.init(privateKey: privateKey))
            ))
    }
}

final class HandshakeWaiter: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = Any

    private var promise: EventLoopPromise<Void>?
    private var result: Result<Void, Error>?
    private let lock = NSLock()

    func waitForAuth() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if let result {
                    lock.unlock()
                    continuation.resume(with: result)
                    return
                }
                let promise = pendingLoop!.makePromise(of: Void.self)
                self.promise = promise
                lock.unlock()
                promise.futureResult.whenComplete { continuation.resume(with: $0) }
            }
        } onCancel: {
            complete(.failure(CancellationError()))
        }
    }

    private var pendingLoop: EventLoop?

    func handlerAdded(context: ChannelHandlerContext) {
        lock.lock()
        pendingLoop = context.eventLoop
        lock.unlock()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if event is UserAuthSuccessEvent {
            complete(.success(()))
        }
        context.fireUserInboundEventTriggered(event)
    }

    func errorCaught(context: ChannelHandlerContext, error: Error) {
        complete(.failure(error))
        context.fireErrorCaught(error)
    }

    func channelInactive(context: ChannelHandlerContext) {
        complete(.failure(SSHError.connectionClosed))
        context.fireChannelInactive()
    }

    private func complete(_ value: Result<Void, Error>) {
        lock.lock()
        guard result == nil else {
            lock.unlock()
            return
        }
        result = value
        let promise = self.promise
        lock.unlock()
        switch value {
        case .success: promise?.succeed(())
        case .failure(let error): promise?.fail(error)
        }
    }
}

final class ShellDataHandler: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let continuation: AsyncStream<Data>.Continuation
    private var pending = Data()

    init(continuation: AsyncStream<Data>.Continuation) {
        self.continuation = continuation
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = channelData.data else { return }
        pending.append(contentsOf: buffer.readableBytesView)
    }

    func channelReadComplete(context: ChannelHandlerContext) {
        flush()
        context.fireChannelReadComplete()
    }

    func channelInactive(context: ChannelHandlerContext) {
        flush()
        continuation.finish()
        context.fireChannelInactive()
    }

    private func flush() {
        guard !pending.isEmpty else { return }
        continuation.yield(pending)
        pending = Data()
    }
}

final class ExecCollector: ChannelInboundHandler, @unchecked Sendable {
    typealias InboundIn = SSHChannelData

    private let lock = NSLock()
    private var output = Data()
    private var exitStatus: Int?
    private var loop: EventLoop?
    private var promise: EventLoopPromise<String>?
    private var finished: Result<String, Error>?

    func result() async throws -> String {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<String, Error>) in
            lock.lock()
            if let finished {
                lock.unlock()
                continuation.resume(with: finished)
                return
            }
            let promise = loop!.makePromise(of: String.self)
            self.promise = promise
            lock.unlock()
            promise.futureResult.whenComplete { continuation.resume(with: $0) }
        }
    }

    func handlerAdded(context: ChannelHandlerContext) {
        lock.lock()
        loop = context.eventLoop
        lock.unlock()
    }

    func channelRead(context: ChannelHandlerContext, data: NIOAny) {
        let channelData = unwrapInboundIn(data)
        guard case .byteBuffer(let buffer) = channelData.data else { return }
        lock.lock()
        output.append(contentsOf: buffer.readableBytesView)
        lock.unlock()
    }

    func userInboundEventTriggered(context: ChannelHandlerContext, event: Any) {
        if let status = event as? SSHChannelRequestEvent.ExitStatus {
            lock.lock()
            exitStatus = status.exitStatus
            lock.unlock()
        }
        context.fireUserInboundEventTriggered(event)
    }

    func cancel(channel: Channel) {
        lock.lock()
        guard finished == nil else {
            lock.unlock()
            return
        }
        finished = .failure(CancellationError())
        let promise = self.promise
        lock.unlock()
        promise?.fail(CancellationError())
        channel.close(promise: nil)
    }

    func channelInactive(context: ChannelHandlerContext) {
        lock.lock()
        guard finished == nil else {
            lock.unlock()
            context.fireChannelInactive()
            return
        }
        let value: Result<String, Error>
        if let exitStatus, exitStatus != 0 {
            value = .failure(SSHError.commandFailed(exitStatus: exitStatus))
        } else {
            value = .success(String(data: output, encoding: .utf8) ?? "")
        }
        finished = value
        let promise = self.promise
        lock.unlock()
        switch value {
        case .success(let text): promise?.succeed(text)
        case .failure(let error): promise?.fail(error)
        }
        context.fireChannelInactive()
    }
}

final class PreferredHostnameCache: @unchecked Sendable {
    static let shared = PreferredHostnameCache()
    private let lock = NSLock()
    private var preferred: [UUID: String] = [:]

    func hostname(for hostID: UUID) -> String? {
        lock.withLock { preferred[hostID] }
    }

    func record(_ hostname: String, for hostID: UUID) {
        lock.withLock { preferred[hostID] = hostname }
    }
}

private final class ExecLimiter: @unchecked Sendable {
    private let lock = NSLock()
    private let limit: Int
    private var active = 0
    private var peak = 0
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, Error>)] = []

    init(limit: Int) {
        self.limit = limit
    }

    var activeCount: Int {
        lock.withLock { active }
    }

    var peakActive: Int {
        lock.withLock { peak }
    }

    func acquire() async throws {
        try Task.checkCancellation()
        let acquiredImmediately = lock.withLock { () -> Bool in
            guard active < limit else { return false }
            active += 1
            if active > peak { peak = active }
            return true
        }
        if acquiredImmediately { return }

        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                if Task.isCancelled {
                    lock.unlock()
                    continuation.resume(throwing: CancellationError())
                    return
                }
                if active < limit {
                    active += 1
                    if active > peak { peak = active }
                    lock.unlock()
                    continuation.resume()
                    return
                }
                waiters.append((id, continuation))
                lock.unlock()
            }
        } onCancel: {
            self.cancel(id: id)
        }
    }

    func release() {
        let next = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            if !waiters.isEmpty {
                return waiters.removeFirst().continuation
            }
            active = max(0, active - 1)
            return nil
        }
        next?.resume()
    }

    func cancelAll(throwing error: Error) {
        let pending = lock.withLock { () -> [CheckedContinuation<Void, Error>] in
            let all = waiters.map(\.continuation)
            waiters.removeAll()
            return all
        }
        for continuation in pending {
            continuation.resume(throwing: error)
        }
    }

    private func cancel(id: UUID) {
        let removed = lock.withLock { () -> CheckedContinuation<Void, Error>? in
            guard let index = waiters.firstIndex(where: { $0.id == id }) else { return nil }
            return waiters.remove(at: index).continuation
        }
        removed?.resume(throwing: CancellationError())
    }
}
