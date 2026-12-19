#if os(macOS)
    import Foundation
    import Testing
    @testable import SSHKit

    @Suite(.serialized) struct KeyExchangeIntegrationTests {
        static let postQuantumOS = ProcessInfo.processInfo.isOperatingSystemAtLeast(
            OperatingSystemVersion(majorVersion: 26, minorVersion: 0, patchVersion: 0))

        private func connectAndExec(_ sshd: TestSSHD, marker: String) async throws {
            let connection = SSHConnection(
                host: sshd.hostConfig(),
                key: sshd.clientKeyMaterial,
                knownHosts: KnownHostsStore(fileURL: sshd.dir.appendingPathComponent("kh-\(UUID().uuidString).json")),
                onUnknownHostKey: { _ in true }
            )
            try await connection.connect()
            let output = try await connection.exec("echo \(marker)")
            await connection.disconnect()
            #expect(output.trimmingCharacters(in: .whitespacesAndNewlines) == marker)
        }

        @Test(
            .enabled(if: postQuantumOS, "mlkem768x25519-sha256 needs macOS 26 or later (CryptoKit MLKEM768)"),
            .timeLimit(.minutes(3))
        )
        func negotiatesPostQuantumHybridKeyExchange() async throws {
            let sshd = try await TestSSHD(kexAlgorithms: "mlkem768x25519-sha256")
            defer { sshd.stop() }
            for attempt in 0..<24 {
                try await connectAndExec(sshd, marker: "pq-\(attempt)")
            }
        }

        @Test(.timeLimit(.minutes(1))) func fallsBackToCurve25519WhenServerOffersOnlyIt() async throws {
            let sshd = try await TestSSHD(kexAlgorithms: "curve25519-sha256")
            defer { sshd.stop() }
            for attempt in 0..<3 {
                try await connectAndExec(sshd, marker: "classic-\(attempt)")
            }
        }
    }
#endif
