#if os(macOS)
    import Crypto
    import Foundation
    import KeyKit
    import Models
    import NIOCore
    import NIOPosix
    import Testing
    @testable import SSHKit

    enum TestSSHDError: Error {
        case noFreePort
        case notListening
        case keygenFailed(Int32)
    }

    private final class ProcessCancelBox: @unchecked Sendable {
        private let lock = NSLock()
        private let process: Process
        private var cancelled = false

        init(_ process: Process) { self.process = process }

        func start() throws {
            try lock.withLock {
                if cancelled { throw CancellationError() }
                try process.run()
            }
        }

        func cancel() {
            lock.withLock {
                cancelled = true
                if process.isRunning { process.terminate() }
            }
        }
    }

    func runProcess(_ executable: URL, arguments: [String]) async throws -> Int32 {
        try Task.checkCancellation()
        let process = Process()
        process.executableURL = executable
        process.arguments = arguments
        let box = ProcessCancelBox(process)
        return try await withTaskCancellationHandler {
            let status: Int32 = try await withCheckedThrowingContinuation { continuation in
                process.terminationHandler = { finished in
                    continuation.resume(returning: finished.terminationStatus)
                }
                do {
                    try box.start()
                } catch {
                    process.terminationHandler = nil
                    continuation.resume(throwing: error)
                }
            }
            try Task.checkCancellation()
            return status
        } onCancel: {
            box.cancel()
        }
    }

    private final class PortAllocator: @unchecked Sendable {
        static let shared = PortAllocator()
        private let lock = NSLock()
        private var cursor: Int?
        private var lastRange: ClosedRange<Int>?

        func next(in range: ClosedRange<Int>) -> Int {
            lock.lock()
            defer { lock.unlock() }
            let count = range.upperBound - range.lowerBound + 1
            let current: Int
            if let cursor, lastRange == range {
                current = cursor
            } else {
                lastRange = range
                current = Int.random(in: range)
            }
            cursor = range.lowerBound + (current - range.lowerBound + 1) % count
            return current
        }
    }

    struct SharedSSHDTrait: SuiteTrait, TestScoping {
        func provideScope(
            for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void
        ) async throws {
            let sshd = try await TestSSHD()
            defer { sshd.stop() }
            try await TestSSHD.$current.withValue(sshd) {
                try await function()
            }
        }
    }

    final class TestSSHD: @unchecked Sendable {
        @TaskLocal static var current: TestSSHD?
        let port: Int
        let dir: URL
        let clientKeyMaterial: DeviceKeyMaterial
        private let process: Process

        var clientKey: P256.Signing.PrivateKey {
            guard case .software(let key) = clientKeyMaterial else { fatalError("not a software key") }
            return key
        }

        init(
            key: DeviceKeyMaterial = .software(P256.Signing.PrivateKey()),
            sftpServer: String = "/usr/libexec/sftp-server",
            kexAlgorithms: String? = nil,
            pickPort: () -> Int = TestSSHD.freePort
        ) async throws {
            let tempDir = FileManager.default.temporaryDirectory
                .appendingPathComponent("pocketshell-sshd-\(UUID().uuidString)")
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            var started = false
            defer {
                if !started { try? FileManager.default.removeItem(at: tempDir) }
            }
            dir = tempDir
            clientKeyMaterial = key

            let hostKey = tempDir.appendingPathComponent("host_ed25519")
            let status = try await runProcess(
                URL(fileURLWithPath: "/usr/bin/ssh-keygen"),
                arguments: ["-t", "ed25519", "-N", "", "-f", hostKey.path, "-q"]
            )
            guard status == 0 else { throw TestSSHDError.keygenFailed(status) }

            let authorizedKeys = tempDir.appendingPathComponent("authorized_keys")
            let pubLine = clientKeyMaterial.openSSHPublicKeyLine(comment: "test")
            try (pubLine + "\n").write(to: authorizedKeys, atomically: true, encoding: .utf8)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: authorizedKeys.path)

            let pidFile = tempDir.appendingPathComponent("sshd.pid")
            let configURL = tempDir.appendingPathComponent("sshd_config")
            for _ in 0..<20 {
                let candidate = pickPort()
                let config = """
                    Port \(candidate)
                    ListenAddress 127.0.0.1
                    HostKey "\(hostKey.path)"
                    PidFile "\(pidFile.path)"
                    AuthorizedKeysFile "\(authorizedKeys.path)"
                    StrictModes no
                    UsePAM no
                    PasswordAuthentication no
                    KbdInteractiveAuthentication no
                    LogLevel QUIET
                    AcceptEnv LANG LC_*
                    Subsystem sftp \(sftpServer)
                    \(kexAlgorithms.map { "KexAlgorithms \($0)" } ?? "")
                    """
                try config.write(to: configURL, atomically: true, encoding: .utf8)
                try? FileManager.default.removeItem(at: pidFile)

                let daemon = Process()
                daemon.executableURL = URL(fileURLWithPath: "/bin/sh")
                daemon.arguments = Self.daemonArguments(config: configURL.path, owner: getpid())
                try daemon.run()
                if try Self.listening(daemon, pidFile: pidFile) {
                    port = candidate
                    process = daemon
                    started = true
                    return
                }
            }
            throw TestSSHDError.noFreePort
        }

        static func listening(_ daemon: Process, pidFile: URL) throws -> Bool {
            let deadline = Date().addingTimeInterval(60)
            while daemon.isRunning {
                if let text = try? String(contentsOf: pidFile, encoding: .utf8),
                    let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)), kill(pid, 0) == 0
                {
                    return true
                }
                if Date() > deadline {
                    daemon.terminate()
                    throw TestSSHDError.notListening
                }
                usleep(20_000)
            }
            return false
        }

        static func accepts(port: Int) -> Bool {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            defer { close(fd) }
            var addr = sockaddr_in()
            addr.sin_family = sa_family_t(AF_INET)
            addr.sin_port = in_port_t(port).bigEndian
            addr.sin_addr.s_addr = inet_addr("127.0.0.1")
            return withUnsafePointer(to: &addr) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    Darwin.connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) == 0
                }
            }
        }

        static let daemonScript = """
            /usr/sbin/sshd -D -f "$1" &
            S=$!
            trap 'kill $S 2>/dev/null; exit 0' TERM INT
            while ps -o stat= -p "$2" 2>/dev/null | grep -qv '^Z' && kill -0 $S 2>/dev/null; do sleep 1 & wait $!; done
            kill $S 2>/dev/null
            """

        static func daemonArguments(config: String, owner: pid_t) -> [String] {
            ["-c", daemonScript, "sh", config, String(owner)]
        }

        static func freePort() -> Int {
            let range = portRange()
            let limit = min(200, range.upperBound - range.lowerBound + 1)
            for _ in 0..<limit {
                let candidate = PortAllocator.shared.next(in: range)
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                defer { close(fd) }
                var addr = sockaddr_in()
                addr.sin_family = sa_family_t(AF_INET)
                addr.sin_port = in_port_t(candidate).bigEndian
                addr.sin_addr.s_addr = inet_addr("127.0.0.1")
                let rc = withUnsafePointer(to: &addr) {
                    $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                        Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                    }
                }
                if rc == 0 { return candidate }
            }
            return PortAllocator.shared.next(in: range)
        }

        static func portRange(_ value: String? = ProcessInfo.processInfo.environment["PS_TEST_PORT_RANGE"])
            -> ClosedRange<Int>
        {
            let bounds = value?.split(separator: "-").compactMap { Int($0) } ?? []
            guard bounds.count == 2, bounds[0] <= bounds[1], bounds[0] > 0, bounds[1] < 65536 else {
                return 20000...29999
            }
            return bounds[0]...bounds[1]
        }

        var username: String { NSUserName() }

        func hostConfig(keyTag: String = "test") -> HostConfig {
            HostConfig(name: "test", hostname: "127.0.0.1", port: port, username: username, keyTag: keyTag)
        }

        func stop() {
            process.terminate()
            let deadline = Date().addingTimeInterval(10)
            while Self.accepts(port: port), Date() < deadline { usleep(20_000) }
            try? FileManager.default.removeItem(at: dir)
        }
    }

    private actor OutcomeBox {
        private var value: String?
        func set(_ v: String) { value = v }
        func get() -> String? { value }
    }

    private func makeConnection(
        _ sshd: TestSSHD,
        knownHostsFile: URL? = nil,
        onUnknownHostKey: HostKeyApprover? = { _ in true }
    ) -> SSHConnection {
        let file = knownHostsFile ?? sshd.dir.appendingPathComponent("kh-\(UUID().uuidString).json")
        return SSHConnection(
            host: sshd.hostConfig(),
            key: sshd.clientKeyMaterial,
            knownHosts: KnownHostsStore(fileURL: file),
            onUnknownHostKey: onUnknownHostKey
        )
    }

    @Suite(.serialized, SharedSSHDTrait()) struct SSHConnectionIntegrationTests {
        @MainActor
        @Test(.timeLimit(.minutes(1))) func monitorReusesOneLiveConnectionAndReplacesAClosedOne() async throws {
            let sshd = try #require(TestSSHD.current)
            let host = sshd.hostConfig()
            var attempts = 0
            let connections = MonitorConnections { _ in
                attempts += 1
                let connection = makeConnection(sshd)
                guard (try? await connection.connect()) != nil else { return nil }
                return connection
            }
            defer { connections.disconnect() }

            async let poll = connections.connection(for: host)
            async let sync = connections.connection(for: host)
            let (polled, synced) = await (poll, sync)
            let first = try #require(polled)
            #expect(first === synced)
            #expect(attempts == 1)
            #expect(try await first.exec("printf first") == "first")
            await first.disconnect()
            #expect(await connections.existing(for: host.id) == nil)

            let second = try #require(await connections.connection(for: host))
            #expect(attempts == 2)
            #expect(second !== first)
            #expect(try await second.exec("printf second") == "second")
        }

        @Test func connectsAndExecsCommand() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            let output = try await connection.exec("echo hello")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
            await connection.disconnect()
        }

        @Test func startsOnAnotherPortWhenThePickedOneIsTaken() async throws {
            let holder = try #require(TestSSHD.current)
            var picks = [holder.port]
            let sshd = try await TestSSHD(pickPort: { picks.popLast() ?? TestSSHD.freePort() })
            defer { sshd.stop() }
            #expect(sshd.port != holder.port)
            let connection = makeConnection(sshd)
            try await connection.connect()
            let output = try await connection.exec("echo hello")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "hello")
            await connection.disconnect()
        }

        @Test func fallsBackToAlternateHostname() async throws {
            let sshd = try #require(TestSSHD.current)
            var host = sshd.hostConfig()
            host.hostname = "127.0.0.2"
            host.alternateHostnames = ["127.0.0.1"]
            let file = sshd.dir.appendingPathComponent("kh-\(UUID().uuidString).json")
            let connection = SSHConnection(
                host: host,
                key: sshd.clientKeyMaterial,
                knownHosts: KnownHostsStore(fileURL: file),
                onUnknownHostKey: { _ in true }
            )

            try await connection.connect()
            let output = try await connection.exec("echo fallback")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "fallback")
            await connection.disconnect()
        }

        @Test func connectsThroughJumpHostAndRecordsBothHostKeys() async throws {
            let target = try #require(TestSSHD.current)
            let bastion = try await TestSSHD()
            defer { bastion.stop() }
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let store = KnownHostsStore(fileURL: file)
            let connection = SSHConnection(
                host: target.hostConfig(),
                key: target.clientKeyMaterial,
                knownHosts: store,
                hops: [SSHHop(host: bastion.hostConfig(), key: bastion.clientKeyMaterial)],
                onUnknownHostKey: { _ in true }
            )
            try await connection.connect()
            let output = try await connection.exec("echo jumped")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "jumped")
            await connection.disconnect()
            let keys = try store.entries()
            #expect(keys.keys.filter { $0.hasPrefix("host:") }.count == 2)
        }

        @Test(.timeLimit(.minutes(1))) func shellChannelEchoesInput() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            let shell = try await connection.openShell(cols: 80, rows: 24)

            try await shell.write(Data("echo pocketshell-$((20+3))\n".utf8))

            var collected = Data()
            for await chunk in shell.output {
                collected.append(chunk)
                if String(data: collected, encoding: .utf8)?.contains("pocketshell-23") == true { break }
            }
            #expect(String(data: collected, encoding: .utf8)?.contains("pocketshell-23") == true)
            await connection.disconnect()
        }

        @Test func recordsHostKeyOnFirstUseAndMatchesOnSecondConnect() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }

            let first = makeConnection(sshd, knownHostsFile: file)
            try await first.connect()
            await first.disconnect()

            let store = KnownHostsStore(fileURL: file)
            let entries = try JSONDecoder().decode([String: String].self, from: Data(contentsOf: file))
            #expect(entries.values.first?.hasPrefix("SHA256:") == true)

            let second = SSHConnection(host: sshd.hostConfig(), key: sshd.clientKeyMaterial, knownHosts: store)
            try await second.connect()
            let output = try await second.exec("true; echo ok")
            #expect(output.contains("ok"))
            await second.disconnect()
        }

        @Test func untrustedHostKeyFailsClosedWithoutApprover() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let store = KnownHostsStore(fileURL: file)
            let connection = SSHConnection(host: sshd.hostConfig(), key: sshd.clientKeyMaterial, knownHosts: store)
            do {
                try await connection.connect()
                Issue.record("expected hostKeyUntrusted")
            } catch SSHError.hostKeyUntrusted(let host, let port, let fp) {
                #expect(host == "127.0.0.1")
                #expect(port == sshd.port)
                #expect(fp.hasPrefix("SHA256:"))
            }
            #expect(try store.entries().isEmpty)
        }

        @Test func rejectedApproverFailsAndDoesNotPersistHostKey() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let store = KnownHostsStore(fileURL: file)
            let connection = SSHConnection(
                host: sshd.hostConfig(), key: sshd.clientKeyMaterial, knownHosts: store,
                onUnknownHostKey: { _ in false })
            do {
                try await connection.connect()
                Issue.record("expected hostKeyUntrusted")
            } catch SSHError.hostKeyUntrusted {}
            #expect(try store.entries().isEmpty)
        }

        @Test func alternateHostnameFallbackEnforcesPrimaryHostPin() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let store = KnownHostsStore(fileURL: file)
            var host = sshd.hostConfig()
            host.hostname = "127.0.0.2"
            host.alternateHostnames = ["127.0.0.1"]
            try store.trust(
                hostID: host.id, host: "127.0.0.2", port: sshd.port,
                publicKeyLine: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKq7fXeQdOTBjLKk9Yyoo3XU4dWnCT6r7cM+RJ9dLbAe")
            let connection = SSHConnection(
                host: host, key: sshd.clientKeyMaterial, knownHosts: store,
                onUnknownHostKey: { _ in true })
            do {
                try await connection.connect()
                Issue.record("expected hostKeyMismatch on alternate hostname")
            } catch SSHError.hostKeyMismatch {}
        }

        @Test func mismatchedHostKeyFailsConnection() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let store = KnownHostsStore(fileURL: file)
            try store.trust(
                host: "127.0.0.1",
                port: sshd.port,
                publicKeyLine: "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIKq7fXeQdOTBjLKk9Yyoo3XU4dWnCT6r7cM+RJ9dLbAe"
            )

            let connection = SSHConnection(host: sshd.hostConfig(), key: .software(sshd.clientKey), knownHosts: store)
            await #expect(throws: (any Error).self) {
                try await connection.connect()
            }
        }

        @Test func wrongKeyFailsAuthenticationQuickly() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = sshd.dir.appendingPathComponent("kh-\(UUID().uuidString).json")
            let connection = SSHConnection(
                host: sshd.hostConfig(),
                key: .software(P256.Signing.PrivateKey()),
                knownHosts: KnownHostsStore(fileURL: file),
                onUnknownHostKey: { _ in true }
            )
            let box = OutcomeBox()
            Task {
                do {
                    try await connection.connect()
                    await box.set("connected")
                } catch SSHError.authenticationFailed {
                    await box.set("authFailed")
                } catch {
                    await box.set("error: \(error)")
                }
            }
            var outcome = "hung"
            for _ in 0..<80 {
                if let value = await box.get() {
                    outcome = value
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(outcome == "authFailed")
        }

        @Test func failedChannelSetupClosesChildChannel() async throws {
            struct SetupFailure: Error {}
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            for _ in 0..<15 {
                let child = try await connection.createChildChannel { $0.eventLoop.makeSucceededFuture(()) }
                await #expect(throws: SetupFailure.self) {
                    try await connection.closingOnFailure(child) { throw SetupFailure() }
                }
                #expect(!child.isActive)
            }
            let output = try await connection.exec("echo still-works")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "still-works")
            await connection.disconnect()
        }

        @Test(.timeLimit(.minutes(1))) func probeAliveKeepAliveAndExecConcurrencyLimit() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = sshd.dir.appendingPathComponent("kh-\(UUID().uuidString).json")
            let connection = SSHConnection(
                host: sshd.hostConfig(),
                key: sshd.clientKeyMaterial,
                knownHosts: KnownHostsStore(fileURL: file),
                maxConcurrentExecs: 2,
                onUnknownHostKey: { _ in true }
            )
            try await connection.connect()
            let channel = try #require(await connection.activeChannel)
            let keepAlive = try await channel.getOption(ChannelOptions.socketOption(.so_keepalive)).get()
            #expect(keepAlive != 0)
            #expect(try await connection.probeAlive(timeout: 5))

            let results = try await withThrowingTaskGroup(of: String.self) { group in
                for index in 0..<6 {
                    group.addTask {
                        try await connection.exec("sleep 0.08; echo item-\(index)", timeout: 10)
                    }
                }
                var outputs: [String] = []
                for try await value in group {
                    outputs.append(value.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                return outputs.sorted()
            }
            #expect(results == (0..<6).map { "item-\($0)" })
            #expect(await connection.peakConcurrentExecs == 2)

            let blocker1 = Task { try await connection.exec("sleep 10", timeout: 15) }
            let blocker2 = Task { try await connection.exec("sleep 10", timeout: 15) }
            for _ in 0..<200 where await connection.activeExecCount < 2 {
                try await Task.sleep(for: .milliseconds(10))
            }
            #expect(await connection.activeExecCount == 2)
            #expect(try await connection.probeAlive(timeout: 5))
            blocker1.cancel()
            blocker2.cancel()
            _ = try? await blocker1.value
            _ = try? await blocker2.value

            let cancelledProbe = Task<Bool, Error> {
                try await connection.probeAlive(timeout: 10)
            }
            cancelledProbe.cancel()
            _ = try? await cancelledProbe.value
            #expect(await connection.isConnected)

            await connection.disconnect()
            #expect(!(try await connection.probeAlive(timeout: 2)))
        }

        @Test(.timeLimit(.minutes(1))) func handshakeTimeoutFailsOnSilentPeer() async throws {
            var boundServer: Channel?
            for _ in 0..<20 where boundServer == nil {
                do {
                    boundServer = try await ServerBootstrap(group: MultiThreadedEventLoopGroup.singleton)
                        .serverChannelOption(ChannelOptions.socketOption(.so_reuseaddr), value: 1)
                        .bind(host: "127.0.0.1", port: TestSSHD.freePort())
                        .get()
                } catch let error as IOError where error.errnoCode == EADDRINUSE {
                    continue
                }
            }
            let server = try #require(boundServer)
            defer { server.close(promise: nil) }
            let port = try #require(server.localAddress?.port)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let host = HostConfig(
                name: "silent", hostname: "127.0.0.1", port: port, username: "u", keyTag: "k")
            let connection = SSHConnection(
                host: host,
                key: .software(P256.Signing.PrivateKey()),
                knownHosts: KnownHostsStore(fileURL: file),
                handshakeTimeout: 0.3
            )
            await #expect(throws: DeadlineExceeded.self) {
                try await connection.connect()
            }
        }

        private final class ChannelLog: @unchecked Sendable {
            private let lock = NSLock()
            private var items: [Channel] = []
            func add(_ channel: Channel) {
                lock.lock()
                items.append(channel)
                lock.unlock()
            }
            var all: [Channel] {
                lock.lock()
                defer { lock.unlock() }
                return items
            }
        }

        private func expectCallSiteClosesChannel(
            _ call: @escaping @Sendable (SSHConnection) async throws -> Void
        ) async throws {
            struct SetupFailure: Error {}
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            let log = ChannelLog()
            await connection.setSetupFault { channel in
                log.add(channel)
                throw SetupFailure()
            }
            for _ in 0..<12 {
                await #expect(throws: SetupFailure.self) { try await call(connection) }
            }
            #expect(log.all.count == 12)
            for _ in 0..<30 where log.all.contains(where: \.isActive) {
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(log.all.allSatisfy { !$0.isActive })
            await connection.setSetupFault(nil)
            let output = try await connection.exec("echo still-works")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "still-works")
            await connection.disconnect()
        }

        @Test func execClosesChildChannelWhenSetupFails() async throws {
            try await expectCallSiteClosesChannel { _ = try await $0.exec("true") }
        }

        @Test func openShellClosesChildChannelWhenSetupFails() async throws {
            try await expectCallSiteClosesChannel { _ = try await $0.openShell(cols: 80, rows: 24) }
        }

        @Test func openSFTPClosesChildChannelWhenSetupFails() async throws {
            try await expectCallSiteClosesChannel { _ = try await $0.openSFTP() }
        }

        @Test func daemonDiesWhenOwnerIsKilled() async throws {
            let sshd = try #require(TestSSHD.current)
            let config = sshd.dir.appendingPathComponent("orphan_config-\(UUID().uuidString)")
            let pidFile = sshd.dir.appendingPathComponent("orphan-\(UUID().uuidString).pid")
            let envp = ["DAEMON_SCRIPT=\(TestSSHD.daemonScript)", "PATH=/usr/bin:/bin:/usr/sbin"]
            let argv = ["/bin/sh", "-c", "/bin/sh -c \"$DAEMON_SCRIPT\" sh '\(config.path)' $$ & wait"]
            let cArgv = argv.map { strdup($0) } + [nil]
            let cEnvp = envp.map { strdup($0) } + [nil]
            defer { (cArgv + cEnvp).forEach { free($0) } }

            var owner: pid_t = 0
            var daemon: pid_t = 0
            let deadline = Date().addingTimeInterval(60)
            while daemon == 0, Date() < deadline {
                let body = """
                    Port \(TestSSHD.freePort())
                    ListenAddress 127.0.0.1
                    HostKey \(sshd.dir.appendingPathComponent("host_ed25519").path)
                    PidFile \(pidFile.path)
                    UsePAM no
                    LogLevel QUIET
                    """
                try body.write(to: config, atomically: true, encoding: .utf8)
                #expect(posix_spawn(&owner, "/bin/sh", nil, nil, cArgv, cEnvp) == 0)
                while waitpid(owner, nil, WNOHANG) == 0, Date() < deadline {
                    if let text = try? String(contentsOf: pidFile, encoding: .utf8),
                        let pid = pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
                    {
                        daemon = pid
                        break
                    }
                    try await Task.sleep(for: .milliseconds(100))
                }
            }
            #expect(daemon > 0)
            #expect(kill(daemon, 0) == 0)

            kill(owner, SIGKILL)
            defer { waitpid(owner, nil, 0) }

            var gone = false
            for _ in 0..<300 {
                if kill(daemon, 0) != 0 {
                    gone = true
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            if !gone { kill(daemon, SIGKILL) }
            #expect(gone)
        }

        @Test func execWorksWhileShellChannelOpen() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            let shell = try await connection.openShell(cols: 80, rows: 24)
            let pump = Task {
                for await _ in shell.output {}
            }

            let box = OutcomeBox()
            Task {
                do {
                    let output = try await connection.exec("echo side-channel-ok")
                    await box.set(output.trimmingCharacters(in: .whitespacesAndNewlines))
                } catch {
                    await box.set("error: \(error)")
                }
            }
            var outcome = "hung"
            for _ in 0..<50 {
                if let value = await box.get() {
                    outcome = value
                    break
                }
                try await Task.sleep(for: .milliseconds(100))
            }
            #expect(outcome == "side-channel-ok")
            await shell.close()
            pump.cancel()
            await connection.disconnect()
        }

        @Test func importedEd25519KeyAuthenticates() async throws {
            let sshd = try await TestSSHD(key: .ed25519(Curve25519.Signing.PrivateKey()))
            defer { sshd.stop() }
            let connection = makeConnection(sshd)
            try await connection.connect()
            let output = try await connection.exec("echo ed-ok")
            #expect(output.contains("ed-ok"))
            await connection.disconnect()
        }

        @Test func execChannelGetsUTF8Locale() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            let output = try await connection.exec("printenv LANG")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "en_US.UTF-8")
            await connection.disconnect()
        }

        @Test(.timeLimit(.minutes(1))) func shellChannelGetsUTF8Locale() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            let shell = try await connection.openShell(cols: 80, rows: 24)
            try await shell.write(Data("printenv LANG\n".utf8))
            var collected = Data()
            for await chunk in shell.output {
                collected.append(chunk)
                if String(data: collected, encoding: .utf8)?.contains("en_US.UTF-8") == true { break }
            }
            #expect(String(data: collected, encoding: .utf8)?.contains("en_US.UTF-8") == true)
            await connection.disconnect()
        }

        @Test(.enabled(if: ProcessInfo.processInfo.environment["PS_REAL_HOST"] != nil))
        func wrongKeyAgainstRealHostFailsQuickly() async throws {
            let env = ProcessInfo.processInfo.environment
            let host = HostConfig(
                name: "real",
                hostname: env["PS_REAL_HOST"]!,
                port: Int(env["PS_REAL_PORT"] ?? "22")!,
                username: env["PS_REAL_USER"] ?? "nobody",
                keyTag: "test"
            )
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let connection = SSHConnection(
                host: host,
                key: .software(P256.Signing.PrivateKey()),
                knownHosts: KnownHostsStore(fileURL: file),
                onUnknownHostKey: { _ in true }
            )
            let outcome = await withTaskGroup(of: String.self) { group in
                group.addTask {
                    do {
                        try await connection.connect()
                        return "connected"
                    } catch SSHError.authenticationFailed {
                        return "authFailed"
                    } catch {
                        return "error: \(error)"
                    }
                }
                group.addTask {
                    try? await Task.sleep(for: .seconds(15))
                    return "hung"
                }
                let first = await group.next()!
                group.cancelAll()
                return first
            }
            #expect(outcome == "authFailed")
        }

        @Test func runBoundedReturnsValueAndDisconnects() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            let value = try await connection.runBounded(timeout: 10) { conn in
                let connected = await conn.isConnected
                let out = try await conn.exec("echo bounded")
                return "\(connected):\(out.trimmingCharacters(in: .whitespacesAndNewlines))"
            }
            #expect(value == "true:bounded")
            #expect(await !connection.isConnected)
        }

        @Test func runBoundedRethrowsBodyErrorAndDisconnects() async throws {
            struct Boom: Error {}
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            await #expect(throws: Boom.self) {
                try await connection.runBounded(timeout: 10) { _ -> Int in throw Boom() }
            }
            #expect(await !connection.isConnected)
        }

        @Test(.timeLimit(.minutes(1)))
        func runBoundedTimesOutHangingBodyAndDisconnects() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            let release = Gate()
            await #expect(throws: DeadlineExceeded.self) {
                try await connection.runBounded(timeout: 0.5) { _ -> Int in
                    await Task.detached { await release.wait() }.value
                    return 1
                }
            }
            #expect(await !connection.isConnected)
            release.open()
        }

        @Test func runBoundedPropagatesConnectFailure() async throws {
            let port = TestSSHD.freePort()
            #expect(!TestSSHD.accepts(port: port))
            let host = HostConfig(
                name: "test", hostname: "127.0.0.1", port: port, username: NSUserName(), keyTag: "test")
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let connection = SSHConnection(
                host: host,
                key: .software(P256.Signing.PrivateKey()),
                knownHosts: KnownHostsStore(fileURL: file),
                onUnknownHostKey: { _ in true }
            )
            let ran = OutcomeBox()
            let clock = ContinuousClock()
            let start = clock.now
            await #expect(throws: (any Error).self) {
                try await connection.runBounded(timeout: 8) { _ -> Int in
                    await ran.set("ran")
                    return 1
                }
            }
            #expect(await ran.get() == nil)
            #expect(clock.now - start < .seconds(6))
            #expect(await !connection.isConnected)
        }

        @Test func corruptKnownHostsFailsHandshakeAndLeavesFileUntouched() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let garbage = Data("{ not json".utf8)
            try garbage.write(to: file)
            let connection = makeConnection(sshd, knownHostsFile: file)
            await #expect(throws: (any Error).self) {
                try await connection.connect()
            }
            #expect(await !connection.isConnected)
            #expect(try Data(contentsOf: file) == garbage)
        }

        @Test func openSFTPThrowsWhenSubsystemExitsAndConnectionStaysUsable() async throws {
            let sshd = try await TestSSHD(sftpServer: "/usr/bin/false")
            defer { sshd.stop() }
            let connection = makeConnection(sshd)
            try await connection.connect()
            for _ in 0..<15 {
                await #expect(throws: (any Error).self) {
                    _ = try await connection.openSFTP()
                }
            }
            let output = try await connection.exec("echo still-works")
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == "still-works")
            await connection.disconnect()
        }

        @Test func execReturnsExitStatusFailure() async throws {
            let sshd = try #require(TestSSHD.current)
            let connection = makeConnection(sshd)
            try await connection.connect()
            await #expect(throws: (any Error).self) {
                _ = try await connection.exec("exit 3")
            }
            await connection.disconnect()
        }
    }
#endif
