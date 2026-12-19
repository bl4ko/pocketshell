#if os(macOS)
    import Foundation
    import Models
    import NIOCore
    import NIOEmbedded
    import NIOPosix
    import NIOSSH
    import Testing
    @testable import SSHKit

    private final class BannerCollector: ChannelInboundHandler, @unchecked Sendable {
        typealias InboundIn = ByteBuffer

        let promise: EventLoopPromise<String>

        init(promise: EventLoopPromise<String>) {
            self.promise = promise
        }

        func channelRead(context: ChannelHandlerContext, data: NIOAny) {
            var buffer = unwrapInboundIn(data)
            let text = buffer.readString(length: buffer.readableBytes) ?? ""
            promise.succeed(text)
            context.close(promise: nil)
        }
    }

    @Suite(.serialized) struct PortForwardIntegrationTests {
        @Test func forwardsLocalPortToRemoteService() async throws {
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

            var bound: PortForwardHandle?
            for _ in 0..<20 where bound == nil {
                do {
                    bound = try await connection.forwardPort(
                        localPort: TestSSHD.freePort(),
                        remoteHost: "127.0.0.1",
                        remotePort: sshd.port
                    )
                } catch let error as IOError where error.errnoCode == EADDRINUSE {
                    continue
                }
            }
            let forward = try #require(bound)
            #expect(forward.localPort > 0)

            let group = MultiThreadedEventLoopGroup.singleton
            let promise = group.next().makePromise(of: String.self)
            let client = try await ClientBootstrap(group: group)
                .channelInitializer { channel in
                    channel.pipeline.addHandler(BannerCollector(promise: promise))
                }
                .connect(host: "127.0.0.1", port: forward.localPort)
                .get()
            let banner = try await promise.futureResult.get()
            #expect(banner.hasPrefix("SSH-2.0"))
            try? await client.close()

            await forward.stop()
            await connection.disconnect()
        }

        @Test func portForwardGlueAppliesWritabilityBackpressure() throws {
            final class ReadCounter: ChannelOutboundHandler, @unchecked Sendable {
                typealias OutboundIn = Any
                typealias OutboundOut = Any
                var reads = 0
                func read(context: ChannelHandlerContext) {
                    reads += 1
                    context.read()
                }
            }

            let peer = EmbeddedChannel()
            try peer.setOption(
                ChannelOptions.writeBufferWaterMark,
                value: ChannelOptions.Types.WriteBufferWaterMark(low: 4, high: 8)
            ).wait()
            let local = EmbeddedChannel()
            let counter = ReadCounter()
            try local.pipeline.syncOperations.addHandler(counter)
            try local.pipeline.syncOperations.addHandler(LocalToSSHGlue(peer: peer))
            try peer.pipeline.syncOperations.addHandler(SSHToLocalGlue(peer: local))

            var small = local.allocator.buffer(string: "hi")
            try local.writeInbound(small)
            #expect(counter.reads == 1)

            peer.isWritable = false
            small = local.allocator.buffer(string: "0123456789")
            try local.writeInbound(small)
            #expect(counter.reads == 1)

            peer.isWritable = true
            peer.pipeline.fireChannelWritabilityChanged()
            #expect(counter.reads == 2)

            _ = try? local.finish()
            _ = try? peer.finish()
        }
    }
#endif
