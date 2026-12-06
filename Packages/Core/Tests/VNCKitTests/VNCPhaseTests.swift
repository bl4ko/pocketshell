import Testing
import VNCKit

@Test func busyPhasesDriveTheSpinner() {
    #expect(VNCSessionController.Phase.connecting.isBusy)
    #expect(VNCSessionController.Phase.authenticating.isBusy)
    #expect(VNCSessionController.Phase.reconnecting(attempt: 2).isBusy)
    #expect(!VNCSessionController.Phase.connected.isBusy)
    #expect(!VNCSessionController.Phase.failed("boom").isBusy)
}
