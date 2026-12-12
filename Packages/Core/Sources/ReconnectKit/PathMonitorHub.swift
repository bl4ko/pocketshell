import Foundation
import Network

@MainActor
public final class PathMonitorHub {
    public static let shared = PathMonitorHub()

    private let startBackend: (@escaping @Sendable (Bool) -> Void) -> @MainActor () -> Void
    private var stopBackend: (@MainActor () -> Void)?
    private var handlers: [UUID: () -> Void] = [:]

    public init() {
        self.startBackend = { onPath in
            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { path in
                onPath(path.status == .satisfied)
            }
            monitor.start(queue: .main)
            return { monitor.cancel() }
        }
    }

    init(startBackend: @escaping (@escaping @Sendable (Bool) -> Void) -> @MainActor () -> Void) {
        self.startBackend = startBackend
    }

    public func register(_ handler: @escaping () -> Void) -> UUID {
        let id = UUID()
        handlers[id] = handler
        if stopBackend == nil {
            stopBackend = startBackend { [weak self] satisfied in
                guard satisfied else { return }
                Task { @MainActor [weak self] in
                    self?.notifyHandlers()
                }
            }
        }
        return id
    }

    public func unregister(_ id: UUID) {
        handlers.removeValue(forKey: id)
        if handlers.isEmpty {
            stopBackend?()
            stopBackend = nil
        }
    }

    private func notifyHandlers() {
        for callback in handlers.values {
            callback()
        }
    }
}
