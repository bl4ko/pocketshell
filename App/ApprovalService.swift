import Foundation
import LocalAuthentication
import Models
import MonitorKit
import SSHKit
import TmuxKit
import UserNotifications

@MainActor
final class ApprovalService {
    static let shared = ApprovalService()
    static let category = "agent.needsInput"

    weak var store: AppStore?
    weak var monitor: SessionMonitor?
    weak var lock: AppLockController?

    static func registerCategory() {
        let approve = UNNotificationAction(
            identifier: AgentApproval.Choice.approve.rawValue,
            title: "Approve",
            options: [.authenticationRequired]
        )
        let deny = UNNotificationAction(
            identifier: AgentApproval.Choice.deny.rawValue,
            title: "Deny",
            options: [.destructive, .authenticationRequired]
        )
        UNUserNotificationCenter.current().setNotificationCategories([
            UNNotificationCategory(
                identifier: category,
                actions: [approve, deny],
                intentIdentifiers: [],
                options: []
            )
        ])
    }

    func respond(to target: SessionTarget, choice: AgentApproval.Choice) async {
        guard let store, let host = store.hosts.first(where: { $0.id == target.hostID }),
            let paneTarget = paneTarget(for: target)
        else {
            report("Host is gone", body: "PocketShell could not find that session.")
            return
        }
        if UserDefaults.standard.bool(forKey: AppSettings.appLockKey), lock?.isLocked != false {
            guard await authenticateOwner(reason: "Approve agent action on \(host.name)") else {
                report("Locked", body: "Authenticate to approve actions on \(host.name).")
                return
            }
        }
        guard let key = try? store.key(for: host), let hops = try? store.hops(for: host) else {
            report("Locked", body: "Open PocketShell to unlock the key for \(host.name).")
            return
        }
        do {
            if let existing = await monitor?.existingConnection(for: host.id) {
                let capture: String?
                do {
                    capture = try await withDeadline(seconds: 12) {
                        try await existing.exec(Tmux.capturePaneSnapshotCommand(target: paneTarget))
                    }
                } catch {
                    capture = nil
                }
                if let capture {
                    try await sendApproval(
                        capture: capture, using: existing, host: host, paneTarget: paneTarget, choice: choice)
                    return
                }
            }
            let connection = SSHConnection(
                host: host,
                key: key,
                knownHosts: store.knownHosts,
                hops: hops
            )
            try await connection.runBounded(timeout: 15) { conn in
                let capture = try await withDeadline(seconds: 12) {
                    try await conn.exec(Tmux.capturePaneSnapshotCommand(target: paneTarget))
                }
                try await self.sendApproval(
                    capture: capture, using: conn, host: host, paneTarget: paneTarget, choice: choice)
            }
        } catch {
            report("Failed", body: "\(host.name): \(error.localizedDescription)")
        }
    }

    private func authenticateOwner(reason: String) async -> Bool {
        let context = LAContext()
        var error: NSError?
        guard context.canEvaluatePolicy(.deviceOwnerAuthentication, error: &error) else { return false }
        return (try? await context.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true
    }

    private func sendApproval(
        capture: String, using connection: any MonitorConnection, host: HostConfig, paneTarget: String,
        choice: AgentApproval.Choice
    ) async throws {
        let screen = Tmux.parsePaneSnapshot(capture)?.text ?? capture
        guard let keys = AgentApproval.keys(for: choice, screen: screen) else {
            report("Nothing sent", body: "The agent is no longer waiting for that answer.")
            return
        }
        _ = try await withDeadline(seconds: 12) {
            try await connection.exec(
                Tmux.sendKeysCommand(target: paneTarget, text: keys.text, pressEnter: keys.pressEnter))
        }
        report(choice == .approve ? "Approved" : "Denied", body: "\(host.name) · \(paneTarget)")
    }

    private func paneTarget(for target: SessionTarget) -> String? {
        if target.backend == "herdr" {
            return target.paneID
        }
        guard let session = target.session, let index = target.windowIndex else { return nil }
        return "\(session):\(index)"
    }

    private func report(_ title: String, body: String) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(identifier: "approval-\(UUID().uuidString)", content: content, trigger: nil))
    }
}
