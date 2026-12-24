import NIOCore

struct SSHAddressAttempts {
    struct Attempt: Equatable {
        let hostname: String
        let timeout: TimeAmount
    }

    private static let firstTry = TimeAmount.seconds(2)
    private static let fullTimeout = TimeAmount.seconds(10)
    private var remaining: ArraySlice<Attempt>

    init(_ hostnames: [String]) {
        remaining =
            hostnames.enumerated().map { index, hostname in
                Attempt(hostname: hostname, timeout: index + 1 < hostnames.count ? Self.firstTry : Self.fullTimeout)
            }[...]
    }

    mutating func next() -> Attempt? { remaining.popFirst() }

    // A LAN address may silently drop traffic on cellular. Let the VPN address go next,
    // then give a slow network the rest of its TCP budget if no alternate worked.
    mutating func retryIfTimedOut(_ attempt: Attempt, error: Error) {
        guard attempt.timeout == Self.firstTry, case ChannelError.connectTimeout = error else { return }
        remaining.append(Attempt(hostname: attempt.hostname, timeout: Self.fullTimeout - Self.firstTry))
    }
}
