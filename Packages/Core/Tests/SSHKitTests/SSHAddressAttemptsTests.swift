import NIOCore
import Testing

@testable import SSHKit

private func attempts(_ names: [String], failingWith error: Error? = nil) -> [SSHAddressAttempts.Attempt] {
    var addresses = SSHAddressAttempts(names)
    var result: [SSHAddressAttempts.Attempt] = []
    while result.count < names.count * 2, let attempt = addresses.next() {
        result.append(attempt)
        addresses.retryIfTimedOut(attempt, error: error ?? ChannelError.connectTimeout(attempt.timeout))
    }
    return result
}

@Test func silentLANTriesTheVPNBeforeUsingTheRemainingTCPBudget() {
    #expect(
        attempts(["lan", "vpn"]) == [
            .init(hostname: "lan", timeout: .seconds(2)),
            .init(hostname: "vpn", timeout: .seconds(10)),
            .init(hostname: "lan", timeout: .seconds(8)),
        ])
}

@Test func singleAddressKeepsTheFullConnectTimeout() {
    #expect(attempts(["only"]) == [.init(hostname: "only", timeout: .seconds(10))])
}

@Test func closedConnectionsDoNotRequeueAnAddress() {
    let names = ["vpn", "lan", "other"]
    #expect(attempts(names, failingWith: ChannelError.ioOnClosedChannel).map(\.hostname) == names)
}
