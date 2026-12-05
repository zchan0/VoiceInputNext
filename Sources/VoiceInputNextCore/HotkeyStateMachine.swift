import Foundation

/// Pure state machine for single-key hybrid voice dictation:
///
/// - Press and **hold** `Fn` (>= `holdThreshold`) → Push-to-Talk: release `Fn` to stop & inject.
/// - Quick **tap** `Fn` (< `holdThreshold`) → Hands-Free mode: keeps recording until `Fn` is pressed again.
/// - Press `Esc` anytime while recording → Cancel immediately without injecting text.
/// - Press any other key while holding `Fn` (e.g. `Fn+Delete`, `Fn+Arrow`, `Fn+F1`) →
///   silently cancel & suppress until `Fn` is released so macOS modifier chords never trigger dictation.
public struct HotkeyStateMachine: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        case idle
        case pressingFromIdle(downAt: TimeInterval)
        case handsFreeLocked
        case finishing(awaitingFnUp: Bool)
        case suppressedUntilFnUp
    }

    public enum Action: Sendable, Equatable {
        case none
        case startRecording
        case lockHandsFree
        case finishRecording
        case cancelRecording(silent: Bool)
    }

    public let holdThreshold: TimeInterval
    public private(set) var state: State = .idle

    public var isActive: Bool {
        switch state {
        case .pressingFromIdle, .handsFreeLocked:
            return true
        case .idle, .finishing, .suppressedUntilFnUp:
            return false
        }
    }

    public var isHandsFree: Bool {
        state == .handsFreeLocked
    }

    public init(holdThreshold: TimeInterval = 0.35) {
        self.holdThreshold = holdThreshold
    }

    public mutating func handleFnDown(at now: TimeInterval) -> Action {
        switch state {
        case .idle:
            state = .pressingFromIdle(downAt: now)
            return .startRecording

        case .handsFreeLocked:
            state = .finishing(awaitingFnUp: true)
            return .finishRecording

        case .pressingFromIdle, .finishing, .suppressedUntilFnUp:
            return .none
        }
    }

    public mutating func handleFnUp(at now: TimeInterval) -> Action {
        switch state {
        case .pressingFromIdle(let downAt):
            let heldDuration = now - downAt
            if heldDuration >= holdThreshold {
                state = .finishing(awaitingFnUp: false)
                return .finishRecording
            } else {
                state = .handsFreeLocked
                return .lockHandsFree
            }

        case .finishing(awaitingFnUp: true):
            state = .finishing(awaitingFnUp: false)
            return .none

        case .suppressedUntilFnUp:
            state = .idle
            return .none

        case .idle, .handsFreeLocked, .finishing(awaitingFnUp: false):
            return .none
        }
    }

    public mutating func handleEscape() -> Action {
        switch state {
        case .pressingFromIdle:
            state = .suppressedUntilFnUp
            return .cancelRecording(silent: false)

        case .handsFreeLocked:
            state = .idle
            return .cancelRecording(silent: false)

        case .idle, .finishing, .suppressedUntilFnUp:
            return .none
        }
    }

    /// Called when any non-Fn, non-Esc key is pressed while Fn might be held
    /// (e.g. `Fn+Delete`, `Fn+Arrow`, `Fn+F2`).
    public mutating func handleOtherKeyDown() -> Action {
        switch state {
        case .pressingFromIdle:
            state = .suppressedUntilFnUp
            return .cancelRecording(silent: true)

        case .idle, .handsFreeLocked, .finishing, .suppressedUntilFnUp:
            return .none
        }
    }

    /// Must be called once recording finalization or start failure completes.
    public mutating func handleSessionEnded() {
        switch state {
        case .finishing(awaitingFnUp: true):
            state = .suppressedUntilFnUp
        case .finishing(awaitingFnUp: false):
            state = .idle
        case .pressingFromIdle:
            // E.g. startup failed while user is still holding Fn.
            state = .suppressedUntilFnUp
        case .handsFreeLocked:
            state = .idle
        case .idle, .suppressedUntilFnUp:
            break
        }
    }
}
