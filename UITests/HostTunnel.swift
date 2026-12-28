import Foundation
import Network

/// Serves the Mac's loopback test servers on the phone's own loopback, over the USB cable only.
/// The phone cannot dial the Mac over USB, so `Scripts/uitest-tunnel.py` keeps spare connections to
/// the control port open; every app connection takes one and names the Mac port it wants.
final class HostTunnel: @unchecked Sendable {
    private static let shared: HostTunnel? = {
        let ports = (ProcessInfo.processInfo.environment["PS_TEST_TUNNEL"] ?? "").split(separator: ",")
            .compactMap { UInt16($0) }
        return ports.count > 1 ? HostTunnel(control: ports[0], ports: Array(ports.dropFirst())) : nil
    }()

    static func startIfNeeded() { _ = shared }

    private let queue = DispatchQueue(label: "host-tunnel")
    private var listeners: [NWListener] = []
    private var spares: [NWConnection] = []
    private var waiting: [(connection: NWConnection, port: UInt16)] = []

    private init(control: UInt16, ports: [UInt16]) {
        listeners.append(
            listen(on: control) { tunnel, connection in
                tunnel.spares.append(connection)
            })
        for port in ports {
            listeners.append(
                listen(on: port) { tunnel, connection in
                    tunnel.waiting.append((connection, port))
                })
        }
    }

    private func listen(on port: UInt16, accept: @escaping @Sendable (HostTunnel, NWConnection) -> Void) -> NWListener {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port)!)
        parameters.allowLocalEndpointReuse = true
        guard let listener = try? NWListener(using: parameters) else { fatalError("cannot listen on \(port)") }
        listener.newConnectionHandler = { [weak self] connection in
            guard let self else { return }
            connection.start(queue: queue)
            accept(self, connection)
            pair()
        }
        listener.start(queue: queue)
        return listener
    }

    private func pair() {
        while !spares.isEmpty, !waiting.isEmpty {
            let mac = spares.removeFirst()
            let app = waiting.removeFirst()
            let port = withUnsafeBytes(of: app.port.bigEndian) { Data($0) }
            mac.send(content: port, completion: .idempotent)
            pump(from: app.connection, to: mac)
            pump(from: mac, to: app.connection)
        }
    }

    private func pump(from source: NWConnection, to sink: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if isComplete || error != nil {
                sink.send(
                    content: data, contentContext: .finalMessage, isComplete: true,
                    completion: .contentProcessed { _ in })
                if error != nil { source.cancel() }
                return
            }
            sink.send(
                content: data,
                completion: .contentProcessed { failure in
                    if failure == nil { self.pump(from: source, to: sink) } else { source.cancel() }
                })
        }
    }
}
