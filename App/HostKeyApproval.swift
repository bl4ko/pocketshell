import Foundation
import SSHKit

@MainActor
final class HostKeyApprovalCoordinator: ObservableObject {
    static let shared = HostKeyApprovalCoordinator()

    @Published private(set) var pending: HostKeyChallenge?

    private var activeContinuation: CheckedContinuation<Bool, Never>?
    private var queue: [(HostKeyChallenge, CheckedContinuation<Bool, Never>)] = []

    func requestApproval(_ challenge: HostKeyChallenge) async -> Bool {
        if ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1",
            ProcessInfo.processInfo.environment["PS_UI_TEST_PROMPT_HOST_KEY"] != "1"
        {
            return true
        }
        return await withCheckedContinuation { continuation in
            if pending == nil {
                pending = challenge
                activeContinuation = continuation
            } else {
                queue.append((challenge, continuation))
            }
        }
    }

    func respond(trust: Bool) {
        let continuation = activeContinuation
        activeContinuation = nil
        if queue.isEmpty {
            pending = nil
        } else {
            let next = queue.removeFirst()
            pending = next.0
            activeContinuation = next.1
        }
        continuation?.resume(returning: trust)
    }
}
