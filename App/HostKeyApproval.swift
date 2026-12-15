import Foundation
import SSHKit
import SwiftUI

struct PendingHostKeyChallenge: Equatable, Identifiable {
    let id: UUID
    let challenge: HostKeyChallenge

    init(id: UUID = UUID(), challenge: HostKeyChallenge) {
        self.id = id
        self.challenge = challenge
    }
}

@MainActor
final class HostKeyApprovalCoordinator: ObservableObject {
    static let shared = HostKeyApprovalCoordinator()

    @Published private(set) var pending: PendingHostKeyChallenge?
    @Published private(set) var topPresenterID: UUID?

    private var presenterStack: [UUID] = []
    private var activeContinuation: (UUID, CheckedContinuation<Bool, Never>)?
    private var queue: [(PendingHostKeyChallenge, CheckedContinuation<Bool, Never>)] = []

    var queuedCount: Int { queue.count }

    func registerPresenter(_ id: UUID) {
        presenterStack.removeAll { $0 == id }
        presenterStack.append(id)
        topPresenterID = presenterStack.last
    }

    func unregisterPresenter(_ id: UUID) {
        presenterStack.removeAll { $0 == id }
        topPresenterID = presenterStack.last
    }

    func requestApproval(_ challenge: HostKeyChallenge) async -> Bool {
        if ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1",
            ProcessInfo.processInfo.environment["PS_UI_TEST_PROMPT_HOST_KEY"] != "1"
        {
            return true
        }
        let item = PendingHostKeyChallenge(challenge: challenge)
        return await withCheckedContinuation { continuation in
            if pending == nil {
                pending = item
                activeContinuation = (item.id, continuation)
            } else {
                queue.append((item, continuation))
            }
        }
    }

    func respond(to id: UUID, trust: Bool) {
        guard let active = activeContinuation, active.0 == id else { return }
        activeContinuation = nil
        if queue.isEmpty {
            pending = nil
        } else {
            let next = queue.removeFirst()
            pending = next.0
            activeContinuation = (next.0.id, next.1)
        }
        active.1.resume(returning: trust)
    }
}

struct HostKeyApprovalAlertModifier: ViewModifier {
    @ObservedObject var coordinator: HostKeyApprovalCoordinator
    @State private var presenterID = UUID()

    func body(content: Content) -> some View {
        let current = coordinator.topPresenterID == presenterID ? coordinator.pending : nil
        content
            .onAppear { coordinator.registerPresenter(presenterID) }
            .onDisappear { coordinator.unregisterPresenter(presenterID) }
            .alert(
                "Trust SSH host key?",
                isPresented: Binding(
                    get: { current != nil },
                    set: { isPresented in
                        if !isPresented, let id = current?.id {
                            coordinator.respond(to: id, trust: false)
                        }
                    }
                ),
                presenting: current
            ) { item in
                Button("Trust") {
                    coordinator.respond(to: item.id, trust: true)
                }
                Button("Cancel", role: .cancel) {
                    coordinator.respond(to: item.id, trust: false)
                }
            } message: { item in
                let challenge = item.challenge
                Text(
                    "\(challenge.hostName) (\(challenge.hostname):\(challenge.port))\n\(challenge.keyType)\n\(challenge.fingerprint)\n\nVerify this fingerprint before trusting."
                )
            }
    }
}

extension View {
    func hostKeyApprovalAlert(_ coordinator: HostKeyApprovalCoordinator = .shared) -> some View {
        modifier(HostKeyApprovalAlertModifier(coordinator: coordinator))
    }
}
