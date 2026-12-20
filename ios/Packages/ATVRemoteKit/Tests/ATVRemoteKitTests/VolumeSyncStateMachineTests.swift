import Testing
@testable import ATVRemoteKit

@Suite("VolumeSyncStateMachine")
struct VolumeSyncStateMachineTests {
    @Test("Rapid hardware steps stay single-flight, cap lead, and converge on TV confirmations")
    func rapidStepsSingleFlightAndLeadCap() {
        var sm = VolumeSyncStateMachine(maxHardwareLead: 3)
        sm.syncBaseline(level: 10, max: 25, muted: false)

        // First press dispatches immediately.
        #expect(sm.applyHardwareStep(.up) == .volumeUp)
        #expect(sm.displayedLevel == 11)
        #expect(sm.isCommandInFlight)

        // Subsequent rapid presses before ACK overwrite target without dispatching extra frames.
        #expect(sm.applyHardwareStep(.up) == nil)
        #expect(sm.displayedLevel == 12)
        #expect(sm.applyHardwareStep(.up) == nil)
        #expect(sm.displayedLevel == 13)
        // Capped at confirmed(10) + maxHardwareLead(3) = 13.
        #expect(sm.applyHardwareStep(.up) == nil)
        #expect(sm.displayedLevel == 13)

        // TV confirms 11 -> immediately dispatches next step toward 13.
        #expect(sm.receiveConfirmation(level: 11, max: 25, muted: false) == .volumeUp)
        #expect(sm.displayedLevel == 13)
        // TV confirms 12 -> dispatches final step toward 13.
        #expect(sm.receiveConfirmation(level: 12, max: 25, muted: false) == .volumeUp)
        // TV confirms 13 -> converged, stops dispatching and clears target.
        #expect(sm.receiveConfirmation(level: 13, max: 25, muted: false) == nil)
        #expect(sm.targetLevel == nil)
        #expect(!sm.isCommandInFlight)
        #expect(sm.displayedLevel == 13)
    }

    @Test("Direction reversal immediately discards unexecuted overshoot")
    func directionReversalInterruptsImmediately() {
        var sm = VolumeSyncStateMachine(maxHardwareLead: 3)
        sm.syncBaseline(level: 10, max: 25, muted: false)

        #expect(sm.applyHardwareStep(.up) == .volumeUp)
        #expect(sm.applyHardwareStep(.up) == nil)
        #expect(sm.applyHardwareStep(.up) == nil)
        #expect(sm.displayedLevel == 13)

        // User reverses direction before TV confirms 11 -> target snaps from 13 to confirmed(10) - 1 = 9.
        #expect(sm.applyHardwareStep(.down) == nil)
        #expect(sm.displayedLevel == 9)

        // Single in-flight .volumeUp confirms at 11 -> immediately reverses to .volumeDown toward 9.
        #expect(sm.receiveConfirmation(level: 11, max: 25, muted: false) == .volumeDown)
        #expect(sm.receiveConfirmation(level: 10, max: 25, muted: false) == .volumeDown)
        #expect(sm.receiveConfirmation(level: 9, max: 25, muted: false) == nil)
        #expect(sm.displayedLevel == 9)
        #expect(sm.targetLevel == nil)
    }

    @Test("HUD drag overwrites target mid-flight and reverses cleanly")
    func hudDragOverwriteAndReversal() {
        var sm = VolumeSyncStateMachine(maxHardwareLead: 3)
        sm.syncBaseline(level: 10, max: 25, muted: false)

        // Drag up to 16 -> only one step in flight.
        #expect(sm.applyAbsoluteTarget(16, isDragging: true) == .volumeUp)
        #expect(sm.displayedLevel == 16)

        // User changes mind mid-drag and slides down to 8 before ACK arrives.
        #expect(sm.applyAbsoluteTarget(8, isDragging: true) == nil)
        #expect(sm.displayedLevel == 8)

        // First ACK confirms 11 -> immediately steps down toward 8.
        #expect(sm.receiveConfirmation(level: 11, max: 25, muted: false) == .volumeDown)
        #expect(sm.receiveConfirmation(level: 10, max: 25, muted: false) == .volumeDown)
        #expect(sm.receiveConfirmation(level: 9, max: 25, muted: false) == .volumeDown)
        #expect(sm.receiveConfirmation(level: 8, max: 25, muted: false) == nil)
        #expect(sm.displayedLevel == 8)

        // Releasing drag at converged level clears target cleanly.
        #expect(sm.endDragging() == nil)
        #expect(sm.targetLevel == nil)
    }

    @Test("Stall guard stops cleanly when TV does not confirm or refuses volume change")
    func stallGuardAndTimeoutStop() {
        var sm = VolumeSyncStateMachine(maxHardwareLead: 3, maxConsecutiveStalls: 2)
        sm.syncBaseline(level: 10, max: 25, muted: false)

        #expect(sm.applyAbsoluteTarget(15, isDragging: false) == .volumeUp)
        // First timeout retries once.
        #expect(sm.handleInFlightTimeout() == .volumeUp)
        // Second consecutive timeout gives up cleanly instead of looping forever.
        #expect(sm.handleInFlightTimeout() == nil)
        #expect(!sm.isCommandInFlight)
        #expect(sm.targetLevel == nil)
    }

    @Test("Unmutes cleanly when pressing volume up from muted state")
    func unmuteAtBoundary() {
        var sm = VolumeSyncStateMachine()
        sm.syncBaseline(level: 25, max: 25, muted: true)

        #expect(sm.applyHardwareStep(.up) == .volumeUp)
        #expect(!sm.displayedMuted)
        #expect(sm.receiveConfirmation(level: 25, max: 25, muted: false) == nil)
        #expect(!sm.isMuted)
    }

    @Test("Fallback mode before TV sends volumeMax still enforces single-flight latest-wins")
    func unconfirmedFallbackMode() {
        var sm = VolumeSyncStateMachine()
        // maxLevel is still 0 (TV hasn't reported volume range yet).
        #expect(sm.applyHardwareStep(.up) == .volumeUp)
        #expect(sm.applyHardwareStep(.up) == nil)
        #expect(sm.applyHardwareStep(.down) == nil) // Overwrites pending with latest direction (.down).

        // Confirmation arrives -> dispatches latest pending (.volumeDown).
        #expect(sm.receiveConfirmation(level: 0, max: 0, muted: false) == .volumeDown)
        #expect(sm.handleInFlightTimeout() == nil)
        #expect(!sm.isCommandInFlight)
    }
}
