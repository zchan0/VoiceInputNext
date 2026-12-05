import Testing
@testable import VoiceInputNextCore

@Suite("HotkeyStateMachine")
struct HotkeyStateMachineTests {
    @Test("Hold >= threshold uses push-to-talk and finishes on release")
    func holdToTalk() {
        var sm = HotkeyStateMachine(holdThreshold: 0.35)
        #expect(sm.handleFnDown(at: 10.0) == .startRecording)
        #expect(sm.isActive)
        #expect(!sm.isHandsFree)

        #expect(sm.handleFnUp(at: 10.40) == .finishRecording)
        #expect(!sm.isActive)

        sm.handleSessionEnded()
        #expect(sm.state == .idle)
    }

    @Test("Quick tap < threshold locks hands-free and second Fn finishes")
    func tapToToggleHandsFree() {
        var sm = HotkeyStateMachine(holdThreshold: 0.35)
        #expect(sm.handleFnDown(at: 10.0) == .startRecording)
        #expect(sm.handleFnUp(at: 10.12) == .lockHandsFree)
        #expect(sm.isActive)
        #expect(sm.isHandsFree)

        #expect(sm.handleFnDown(at: 15.0) == .finishRecording)
        #expect(sm.handleFnUp(at: 15.08) == .none)

        sm.handleSessionEnded()
        #expect(sm.state == .idle)
    }

    @Test("Fast finalization before stop-Fn release waits for FnUp without re-triggering")
    func fastFinishWhileFnHeld() {
        var sm = HotkeyStateMachine(holdThreshold: 0.35)
        _ = sm.handleFnDown(at: 1.0)
        _ = sm.handleFnUp(at: 1.1)
        #expect(sm.handleFnDown(at: 3.0) == .finishRecording)

        // Session ends before user lifts finger off Fn
        sm.handleSessionEnded()
        #expect(sm.state == .suppressedUntilFnUp)
        #expect(sm.handleFnDown(at: 3.05) == .none)

        // Releasing Fn returns cleanly to idle
        #expect(sm.handleFnUp(at: 3.12) == .none)
        #expect(sm.state == .idle)
    }

    @Test("Escape cancels both hold-to-talk and hands-free recordings")
    func escapeCancels() {
        var sm = HotkeyStateMachine(holdThreshold: 0.35)
        _ = sm.handleFnDown(at: 1.0)
        #expect(sm.handleEscape() == .cancelRecording(silent: false))
        #expect(sm.state == .suppressedUntilFnUp)
        #expect(sm.handleFnUp(at: 1.5) == .none)
        #expect(sm.state == .idle)

        // Hands-free cancel goes straight to idle
        _ = sm.handleFnDown(at: 2.0)
        _ = sm.handleFnUp(at: 2.1)
        #expect(sm.handleEscape() == .cancelRecording(silent: false))
        #expect(sm.state == .idle)
    }

    @Test("Other key while holding Fn (e.g. Fn+Delete) cancels silently")
    func chordCancelsSilently() {
        var sm = HotkeyStateMachine(holdThreshold: 0.35)
        _ = sm.handleFnDown(at: 1.0)
        #expect(sm.handleOtherKeyDown() == .cancelRecording(silent: true))
        #expect(sm.state == .suppressedUntilFnUp)
        #expect(sm.handleFnUp(at: 1.4) == .none)
        #expect(sm.state == .idle)
    }
}
