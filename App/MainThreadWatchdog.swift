import Foundation
import TerminalUI
import UIKit
import os

@MainActor
final class MainThreadWatchdog {
    static let shared = MainThreadWatchdog()

    private init() {}

    private static let log = Logger(subsystem: "com.bl4ko.pocketshell", category: "stall")
    private var timer: Timer?
    private var lastUptime = ProcessInfo.processInfo.systemUptime
    private var lastBytes = 0
    private var active = true

    func start() {
        guard timer == nil else { return }
        lastUptime = ProcessInfo.processInfo.systemUptime
        lastBytes = TerminalBridge.bytesFed
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated { Self.shared.active = false }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main
        ) { _ in
            MainActor.assumeIsolated {
                Self.shared.active = true
                Self.shared.lastUptime = ProcessInfo.processInfo.systemUptime
                Self.shared.lastBytes = TerminalBridge.bytesFed
            }
        }
        let timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { _ in
            MainActor.assumeIsolated { Self.shared.tick() }
        }
        timer.tolerance = 0.1
        self.timer = timer
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let gap = now - lastUptime
        lastUptime = now
        let bytes = TerminalBridge.bytesFed
        let fed = bytes - lastBytes
        lastBytes = bytes
        guard active, gap > 1.5 else { return }
        Self.log.error("main thread blocked \(Int(gap * 1000))ms, fed \(fed) bytes")
    }
}
