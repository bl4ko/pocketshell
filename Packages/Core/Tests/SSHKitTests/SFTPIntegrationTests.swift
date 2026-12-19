#if os(macOS)
    import Foundation
    import Models
    import SFTPKit
    import Testing
    @testable import SSHKit

    @Suite(.serialized, SharedSSHDTrait()) struct SFTPIntegrationTests {
        @Test func listsDirectoryAndDownloadsFile() async throws {
            let sshd = try #require(TestSSHD.current)

            let payload = Data((0..<70_000).map { UInt8($0 % 251) })
            let fileURL = sshd.dir.appendingPathComponent("blob.bin")
            try payload.write(to: fileURL)

            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let connection = SSHConnection(
                host: sshd.hostConfig(),
                key: sshd.clientKeyMaterial,
                knownHosts: KnownHostsStore(fileURL: file),
                onUnknownHostKey: { _ in true }
            )
            try await connection.connect()
            let sftp = try await connection.openSFTP()

            let home = try await sftp.realPath(".")
            #expect(home.hasPrefix("/"))

            let entries = try await sftp.listDirectory(sshd.dir.path)
            #expect(entries.contains { $0.filename == "blob.bin" && !$0.attributes.isDirectory })
            #expect(entries.first { $0.filename == "blob.bin" }?.attributes.size == UInt64(payload.count))

            let downloaded = try await sftp.download(fileURL.path)
            #expect(downloaded == payload)

            await sftp.close()
            await connection.disconnect()
        }

        @Test func pipelinedDownloadMatchesBytesForVariousSizes() async throws {
            let sshd = try #require(TestSSHD.current)
            let file = FileManager.default.temporaryDirectory
                .appendingPathComponent("kh-\(UUID().uuidString).json")
            defer { try? FileManager.default.removeItem(at: file) }
            let connection = SSHConnection(
                host: sshd.hostConfig(),
                key: sshd.clientKeyMaterial,
                knownHosts: KnownHostsStore(fileURL: file),
                onUnknownHostKey: { _ in true }
            )
            try await connection.connect()
            let sftp = try await connection.openSFTP()
            for size in [0, 1, 100, 32768, 32769, 32768 * 4, 262_145] {
                let payload = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 251) })
                let url = sshd.dir.appendingPathComponent("size-\(size).bin")
                try payload.write(to: url)
                let downloaded = try await sftp.download(url.path)
                #expect(downloaded == payload, "size \(size)")
            }
            await sftp.close()
            await connection.disconnect()
        }

        @Test func streamsDownloadDirectlyToDisk() async throws {
            let sshd = try await TestSSHD()
            defer { sshd.stop() }
            let temp = FileManager.default.temporaryDirectory
            let knownHosts = temp.appendingPathComponent("kh-\(UUID().uuidString).json")
            let source = temp.appendingPathComponent("src-\(UUID().uuidString).bin")
            let dest = temp.appendingPathComponent("dst-\(UUID().uuidString).bin")
            defer {
                try? FileManager.default.removeItem(at: knownHosts)
                try? FileManager.default.removeItem(at: source)
                try? FileManager.default.removeItem(at: dest)
            }
            let payload = Data((0..<(640 * 1024)).map { UInt8($0 & 0xFF) })
            try payload.write(to: source)

            let connection = SSHConnection(
                host: sshd.hostConfig(),
                key: sshd.clientKeyMaterial,
                knownHosts: KnownHostsStore(fileURL: knownHosts),
                onUnknownHostKey: { _ in true }
            )
            try await connection.connect()
            let sftp = try await connection.openSFTP()
            try await sftp.download(source.path, to: dest)
            #expect(try Data(contentsOf: dest) == payload)
            await sftp.close()
            await connection.disconnect()
        }
    }
#endif
