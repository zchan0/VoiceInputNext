import Cocoa
import OSLog

private let hotkeyLog = Logger(subsystem: "com.voiceinputnext.app", category: "HotkeyListener")

/// Global CGEventTap listener for:
/// - `Fn` / `🌐` key down / up (suppressed so macOS Emoji picker does not pop up)
/// - `Esc` key down (suppressed ONLY when recording is active)
/// - Any other key pressed while `Fn` is physically down (notifies caller to cancel
///   so `Fn+Delete`, `Fn+Arrow`, `Fn+F1..F12` work normally without triggering dictation)
final class HotkeyListener: @unchecked Sendable {
    var onFnDown: (@Sendable () -> Void)?
    var onFnUp: (@Sendable () -> Void)?
    var onEscape: (@Sendable () -> Void)?
    var onOtherKeyWhileFnHeld: (@Sendable () -> Void)?
    var shouldConsumeEscape: (@Sendable () -> Bool)?
    var onAvailabilityChanged: (@Sendable (Bool) -> Void)?

    fileprivate var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var fnIsDown = false

    var isActive: Bool { eventTap != nil }

    // 63 = standard macOS kVK_Function; 179 = Globe/Fn on some Apple Magic Keyboards.
    private static let fnKeyCodes: Set<Int64> = [63, 179]
    private static let escKeyCode: Int64 = 53

    @discardableResult
    func start() -> Bool {
        stop()

        let mask: CGEventMask =
            (1 << CGEventType.flagsChanged.rawValue) |
            (1 << CGEventType.keyDown.rawValue)

        guard let tap = CGEvent.tapCreate(
            tap: .cghidEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: mask,
            callback: hotkeyTapCallback,
            userInfo: Unmanaged.passUnretained(self).toOpaque()
        ) else {
            hotkeyLog.notice("event_tap_unavailable")
            onAvailabilityChanged?(false)
            return false
        }

        eventTap = tap
        runLoopSource = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        hotkeyLog.notice("event_tap_started")
        onAvailabilityChanged?(true)
        return true
    }

    func stop() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
        fnIsDown = false
    }

    fileprivate func handleEvent(type: CGEventType, event: CGEvent) -> CGEvent? {
        if type == .flagsChanged {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            let fnPressed = event.flags.contains(.maskSecondaryFn)

            // Match known Fn/Globe keycodes, or any flagsChanged where only the Fn
            // bit itself transitioned (covers external Apple Magic Keyboards).
            let isFnKey = Self.fnKeyCodes.contains(keyCode) || (fnPressed != fnIsDown && !hasOtherModifierChange(event))
            guard isFnKey else {
                return event
            }

            if fnPressed && !fnIsDown {
                fnIsDown = true
                hotkeyLog.debug("fn_down keyCode=\(keyCode, privacy: .public)")
                onFnDown?()
                return nil
            } else if !fnPressed && fnIsDown {
                fnIsDown = false
                hotkeyLog.debug("fn_up keyCode=\(keyCode, privacy: .public)")
                onFnUp?()
                return nil
            }
            return nil
        }

        if type == .keyDown {
            let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
            if keyCode == Self.escKeyCode {
                if shouldConsumeEscape?() == true {
                    onEscape?()
                    return nil
                }
                return event
            }

            if fnIsDown {
                hotkeyLog.debug("fn_chord_cancelled")
                onOtherKeyWhileFnHeld?()
            }
            return event
        }

        return event
    }

    private func hasOtherModifierChange(_ event: CGEvent) -> Bool {
        let keyCode = event.getIntegerValueField(.keyboardEventKeycode)
        // Standard Shift / Control / Option / Command / CapsLock keycodes.
        let standardModifierKeyCodes: Set<Int64> = [54, 55, 56, 57, 58, 59, 60, 61, 62]
        return standardModifierKeyCodes.contains(keyCode)
    }
}

private func hotkeyTapCallback(
    proxy: CGEventTapProxy,
    type: CGEventType,
    event: CGEvent,
    userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    guard let userInfo else {
        return Unmanaged.passUnretained(event)
    }
    let listener = Unmanaged<HotkeyListener>.fromOpaque(userInfo).takeUnretainedValue()

    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        if let tap = listener.eventTap {
            CGEvent.tapEnable(tap: tap, enable: true)
        }
        return Unmanaged.passUnretained(event)
    }

    if let result = listener.handleEvent(type: type, event: event) {
        return Unmanaged.passUnretained(result)
    }
    return nil
}
