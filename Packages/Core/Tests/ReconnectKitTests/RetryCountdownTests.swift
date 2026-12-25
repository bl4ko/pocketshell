import Testing

@testable import ReconnectKit

struct RetryCountdownTests {
    private let start = ContinuousClock.now

    @Test func textRoundsTheTimeLeftUp() {
        let countdown = RetryCountdown(deadline: start + .milliseconds(7400))
        #expect(countdown.text(at: start) == "retrying in 8s")
        #expect(countdown.text(at: start + .milliseconds(399)) == "retrying in 8s")
        #expect(countdown.text(at: start + .milliseconds(400)) == "retrying in 7s")
        #expect(countdown.text(at: start + .milliseconds(7399)) == "retrying in 1s")
    }

    @Test func textStaysAtZeroFromTheDeadlineOn() {
        let countdown = RetryCountdown(deadline: start + .seconds(3))
        #expect(countdown.text(at: start + .seconds(3)) == "retrying in 0s")
        #expect(countdown.text(at: start + .milliseconds(3001)) == "retrying in 0s")
        #expect(countdown.text(at: start + .seconds(600)) == "retrying in 0s")
    }

    @Test func changesStepDownOneSecondAtATimeAndEndAtTheDeadline() {
        let countdown = RetryCountdown(deadline: start + .milliseconds(3750))
        var now = start
        var shown = [countdown.remainingSeconds(at: now)]
        while let next = countdown.nextChange(after: now), shown.count < 10 {
            #expect(next > now)
            now = next
            shown.append(countdown.remainingSeconds(at: now))
        }
        #expect(shown == [4, 3, 2, 1, 0])
        #expect(now == countdown.deadline)
    }

    @Test func resumeRecomputesFromTheDeadline() {
        let countdown = RetryCountdown(deadline: start + .seconds(30))
        let resumed = start + .milliseconds(18_500)
        #expect(countdown.text(at: resumed) == "retrying in 12s")
        #expect(countdown.nextChange(after: resumed) == start + .seconds(19))
        #expect(countdown.nextChange(after: start + .seconds(31)) == nil)
    }
}
