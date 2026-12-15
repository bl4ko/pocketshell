import BackgroundTasks
import SwiftUI
import UIKit

private struct TransferredBackgroundRefresh: @unchecked Sendable {
    let task: BGAppRefreshTask
}

@MainActor
final class BackgroundKeepAlive {
    private var taskID: UIBackgroundTaskIdentifier = .invalid

    func begin() {
        end()
        taskID = UIApplication.shared.beginBackgroundTask(withName: "pocketshell-connections") { [weak self] in
            self?.end()
        }
    }

    func end() {
        guard taskID != .invalid else { return }
        UIApplication.shared.endBackgroundTask(taskID)
        taskID = .invalid
    }
}

@main
struct PocketshellApp: App {
    @UIApplicationDelegateAdaptor(PushAppDelegate.self) private var pushAppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(AppSettings.uiScaleKey) private var uiScale = 1.0
    @StateObject private var store: AppStore
    @StateObject private var lock = AppLockController()
    @StateObject private var monitor: SessionMonitor
    @ObservedObject private var hostKeyApproval = HostKeyApprovalCoordinator.shared
    @ObservedObject private var pushRelay = PushRelayClient.shared
    private let keepAlive = BackgroundKeepAlive()

    init() {
        if ProcessInfo.processInfo.environment["PS_UI_TEST"] == "1" {
            UIView.setAnimationsEnabled(false)
        }
        let store = AppStore()
        let monitor = SessionMonitor(store: store)
        _store = StateObject(wrappedValue: store)
        _monitor = StateObject(wrappedValue: monitor)
        WatchRelay.shared.activate(store: store, monitor: monitor)
        UNUserNotificationCenter.current().delegate = ForegroundNotificationDelegate.shared
        ApprovalService.registerCategory()
        #if !targetEnvironment(macCatalyst)
            VoiceActivityController.endLeftovers()
        #endif
        MainActor.assumeIsolated {
            ApprovalService.shared.store = store
            ApprovalService.shared.monitor = monitor
        }
        let backgroundRefreshHandler: @Sendable (BGTask) -> Void = { task in
            guard let refresh = task as? BGAppRefreshTask else {
                task.setTaskCompleted(success: false)
                return
            }
            let transferred = TransferredBackgroundRefresh(task: refresh)
            Task { @MainActor in
                monitor.handleBackgroundRefresh(transferred.task)
            }
        }
        BGTaskScheduler.shared.register(
            forTaskWithIdentifier: SessionMonitor.refreshTaskID,
            using: nil,
            launchHandler: backgroundRefreshHandler
        )
    }

    var body: some Scene {
        WindowGroup {
            HostsListView()
                .environmentObject(store)
                .environmentObject(monitor)
                .environment(\.dynamicTypeSize, dynamicTypeSize)
                .overlay { AppLockOverlay(lock: lock) }
                .alert(
                    "Trust SSH host key?",
                    isPresented: Binding(
                        get: { hostKeyApproval.pending != nil },
                        set: { if !$0 { hostKeyApproval.respond(trust: false) } }
                    ),
                    presenting: hostKeyApproval.pending
                ) { _ in
                    Button("Trust") { hostKeyApproval.respond(trust: true) }
                    Button("Cancel", role: .cancel) { hostKeyApproval.respond(trust: false) }
                } message: { challenge in
                    Text(
                        "\(challenge.hostName) (\(challenge.hostname):\(challenge.port))\n\(challenge.keyType)\n\(challenge.fingerprint)\n\nVerify this fingerprint before trusting."
                    )
                }
                .alert(
                    "Use push relay?",
                    isPresented: Binding(
                        get: { hostKeyApproval.pending == nil && pushRelay.pendingPairing != nil },
                        set: { if !$0 { pushRelay.dismissPendingPairing() } }
                    ),
                    presenting: pushRelay.pendingPairing
                ) { _ in
                    Button("Use Push Relay") {
                        Task { await pushRelay.confirmPendingPairing() }
                    }
                    Button("Ignore", role: .cancel) { pushRelay.dismissPendingPairing() }
                } message: { pending in
                    Text(
                        "\(pending.hostName) advertised push relay:\n\(pending.provision.url)\n\nOnly confirm if you control this relay."
                    )
                }
                .onAppear {
                    if lock.isLocked {
                        lock.authenticate()
                    }
                }
                .task {
                    MainThreadWatchdog.shared.start()
                    store.refreshCloudConfig()
                    try? await Task.sleep(for: .seconds(1))
                    store.refreshCloudConfig()
                }
        }
        .onChange(of: scenePhase) { _, phase in
            lock.scenePhaseChanged(phase)
            switch phase {
            case .active:
                keepAlive.end()
                store.refreshCloudConfig()
                monitor.startPolling()
            case .background:
                keepAlive.begin()
                store.saveConfigToCloud()
                store.saveCredentialsToCloud()
                #if targetEnvironment(macCatalyst)
                    monitor.startPolling()
                #else
                    monitor.stopPolling()
                    if monitor.enabled {
                        SessionMonitor.scheduleBackgroundRefresh()
                    }
                #endif
            default:
                break
            }
        }
        #if targetEnvironment(macCatalyst)
            .commands {
                CommandGroup(after: .toolbar) {
                    Button("Zoom In") { uiScale = min(1.6, uiScale + 0.1) }
                    .keyboardShortcut("+", modifiers: .command)
                    Button("Zoom Out") { uiScale = max(0.8, uiScale - 0.1) }
                    .keyboardShortcut("-", modifiers: .command)
                    Button("Actual Size") { uiScale = 1 }
                    .keyboardShortcut("0", modifiers: .command)
                }
            }
        #endif
    }

    private var dynamicTypeSize: DynamicTypeSize {
        switch uiScale {
        case ..<0.9: .medium
        case 1.2...: .xxLarge
        case 1.1...: .xLarge
        default: .large
        }
    }
}
