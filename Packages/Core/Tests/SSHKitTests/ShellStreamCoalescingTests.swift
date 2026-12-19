import Foundation
import NIOCore
import NIOEmbedded
import NIOSSH
import Testing

@testable import SSHKit

#if os(macOS)
    @Suite(.serialized) struct ShellStreamCoalescingTests {
        @Test func bulkShellOutputArrivesWhole() async throws {
            let sshd = try await TestSSHD()
            defer { sshd.stop() }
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

            let shell = try await connection.openShell(
                command: "dd if=/dev/zero bs=1048576 count=1 2>/dev/null | base64",
                cols: 80,
                rows: 24
            )
            var total = 0
            var chunks = 0
            for await chunk in shell.output {
                total += chunk.count
                chunks += 1
            }
            #expect(total > 1_000_000)
            #expect(chunks > 0)
            await connection.disconnect()
        }
    }
#endif

@Suite struct ShellDataHandlerTests {
    private func channel() throws -> (EmbeddedChannel, AsyncStream<Data>) {
        var continuation: AsyncStream<Data>.Continuation!
        let output = AsyncStream<Data> { continuation = $0 }
        let channel = EmbeddedChannel()
        try channel.pipeline.syncOperations.addHandler(ShellDataHandler(continuation: continuation))
        return (channel, output)
    }

    private func read(_ text: String, into channel: EmbeddedChannel) throws {
        let buffer = channel.allocator.buffer(string: text)
        channel.pipeline.fireChannelRead(SSHChannelData(type: .channel, data: .byteBuffer(buffer)))
    }

    @Test func readsUntilReadCompleteArriveAsOneChunk() async throws {
        let (channel, output) = try channel()
        for part in ["one ", "two ", "three"] { try read(part, into: channel) }
        channel.pipeline.fireChannelReadComplete()
        try read("four", into: channel)
        channel.pipeline.fireChannelReadComplete()
        channel.pipeline.fireChannelReadComplete()
        _ = try channel.finish()
        var chunks: [String] = []
        for await chunk in output { chunks.append(String(decoding: chunk, as: UTF8.self)) }
        #expect(chunks == ["one two three", "four"])
    }

    @Test func inactiveFlushesPendingBytesAndEndsTheStream() async throws {
        let (channel, output) = try channel()
        try read("tail", into: channel)
        channel.pipeline.fireChannelInactive()
        var chunks: [String] = []
        for await chunk in output { chunks.append(String(decoding: chunk, as: UTF8.self)) }
        #expect(chunks == ["tail"])
        _ = try? channel.finish()
    }
}
