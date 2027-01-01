import Testing
@testable import FrostCore

@Suite struct SettleDetectorTests {
    /// Feeds snapshots in order and returns the result of each.
    func feed(_ values: [Int], baseline: Int = 0, required: Int = 2) -> [Bool] {
        var detector = SettleDetector(baseline: baseline, requiredStablePolls: required)
        return values.map { detector.observe($0) }
    }

    @Test func settlesOnceChangedAndStableForTwoPolls() {
        // Not applied yet → applied (first seen) → identical twice in a row.
        #expect(feed([0, 5, 5]) == [false, false, true])
    }

    @Test func movingFramesResetTheCount() {
        #expect(feed([3, 4, 5, 5]) == [false, false, false, true])
    }

    @Test func returningToTheBaselineIsNotSettled() {
        #expect(feed([5, 0, 0, 0]) == [false, false, false, false])
    }

    @Test func requiredPollsAreConfigurable() {
        #expect(feed([1, 1, 1], required: 3) == [false, false, true])
    }
}
