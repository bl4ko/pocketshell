public struct RetryCountdown: Equatable, Sendable {
    public static let widestText = "retrying in 00s"

    public let deadline: ContinuousClock.Instant

    public init(deadline: ContinuousClock.Instant) {
        self.deadline = deadline
    }

    public func remainingSeconds(at now: ContinuousClock.Instant) -> Int {
        let left = (deadline - now).components
        guard left.seconds >= 0, left.attoseconds >= 0 else { return 0 }
        return Int(left.seconds) + (left.attoseconds > 0 ? 1 : 0)
    }

    public func text(at now: ContinuousClock.Instant) -> String {
        "retrying in \(remainingSeconds(at: now))s"
    }

    public func nextChange(after now: ContinuousClock.Instant) -> ContinuousClock.Instant? {
        let remaining = remainingSeconds(at: now)
        guard remaining > 0 else { return nil }
        return deadline - .seconds(remaining - 1)
    }
}
