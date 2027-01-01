import Testing
@testable import FrostCore

@Suite struct SectionStateTests {
    @Test func statesAreOrderedByHowMuchIsShown() {
        #expect(SectionState.collapsed < .expanded)
        #expect(SectionState.expanded < .expandedAll)
    }

    @Test func withoutRequestsTheRestoreGoesBackToThePriorState() {
        let expansion = TemporaryExpansion(prior: .collapsed)
        #expect(expansion.userState == .collapsed)
        #expect(expansion.finalState == .collapsed)
    }

    @Test func otherStateRequestsAreRecordedToo() {
        var expansion = TemporaryExpansion(prior: .expanded)
        expansion.request(.collapsed)
        #expect(expansion.userState == .collapsed)
        #expect(expansion.finalState == .collapsed)
    }
}
