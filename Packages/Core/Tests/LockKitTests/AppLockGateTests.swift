import Foundation
import LockKit
import Testing

@Suite struct AppLockGateTests {
    @Test func disabledNeverLocks() {
        var gate = AppLockGate(enabled: false)
        gate.appLaunched()
        #expect(!gate.isLocked)
        gate.appBackgrounded(at: Date(timeIntervalSince1970: 0))
        gate.appActivated(at: Date(timeIntervalSince1970: 10_000))
        #expect(!gate.isLocked)
    }

    @Test func enabledLocksOnLaunch() {
        var gate = AppLockGate(enabled: true)
        gate.appLaunched()
        #expect(gate.isLocked)
    }

    @Test func unlockClearsLock() {
        var gate = AppLockGate(enabled: true)
        gate.appLaunched()
        gate.unlock()
        #expect(!gate.isLocked)
    }

    @Test func activateWithinGraceStaysUnlocked() {
        var gate = AppLockGate(enabled: true, gracePeriod: 60)
        gate.appLaunched()
        gate.unlock()
        gate.appBackgrounded(at: Date(timeIntervalSince1970: 100))
        gate.appActivated(at: Date(timeIntervalSince1970: 130))
        #expect(!gate.isLocked)
    }

    @Test func activateAfterGraceLocks() {
        var gate = AppLockGate(enabled: true, gracePeriod: 60)
        gate.appLaunched()
        gate.unlock()
        gate.appBackgrounded(at: Date(timeIntervalSince1970: 100))
        gate.appActivated(at: Date(timeIntervalSince1970: 161))
        #expect(gate.isLocked)
    }

    @Test func zeroGraceLocksImmediately() {
        var gate = AppLockGate(enabled: true)
        gate.appLaunched()
        gate.unlock()
        gate.appBackgrounded(at: Date(timeIntervalSince1970: 100))
        gate.appActivated(at: Date(timeIntervalSince1970: 100.5))
        #expect(gate.isLocked)
    }

    @Test func activateWithoutBackgroundKeepsState() {
        var gate = AppLockGate(enabled: true)
        gate.appLaunched()
        gate.unlock()
        gate.appActivated(at: Date(timeIntervalSince1970: 500))
        #expect(!gate.isLocked)
    }
}
