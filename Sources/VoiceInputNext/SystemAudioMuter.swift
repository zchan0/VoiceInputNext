import AudioToolbox
import CoreAudio
import Foundation

/// Mutes the default system audio output while recording and restores its exact
/// prior mute state when finished (never unmuting if it was already muted).
@MainActor
final class SystemAudioMuter {
    private var pendingMuteWorkItem: DispatchWorkItem?
    private var mutedDeviceID: AudioDeviceID?
    private var mutedElements: [AudioObjectPropertyElement] = []

    /// Schedules muting after a brief optional delay (e.g. 110ms so a start chime
    /// finishes playing before output mutes).
    func muteForRecording(delay: TimeInterval = 0) {
        cancelPending()
        if delay <= 0 {
            applyMuteNow()
            return
        }
        let item = DispatchWorkItem { [weak self] in
            self?.applyMuteNow()
        }
        pendingMuteWorkItem = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    /// Cancels any pending mute and immediately restores audio output if we muted it.
    func restoreImmediately() {
        cancelPending()
        guard let deviceID = mutedDeviceID, !mutedElements.isEmpty else { return }
        for element in mutedElements {
            setMute(false, on: deviceID, element: element)
        }
        mutedDeviceID = nil
        mutedElements.removeAll()
    }

    private func cancelPending() {
        pendingMuteWorkItem?.cancel()
        pendingMuteWorkItem = nil
    }

    private func applyMuteNow() {
        guard mutedDeviceID == nil else { return }
        guard let deviceID = defaultOutputDeviceID() else { return }

        // Prefer master channel (0); fall back to stereo L/R (1, 2) for USB DACs / headsets.
        let candidates: [AudioObjectPropertyElement]
        if isMuteSettable(on: deviceID, element: kAudioObjectPropertyElementMain) {
            candidates = [kAudioObjectPropertyElementMain]
        } else {
            candidates = [1, 2].filter { isMuteSettable(on: deviceID, element: $0) }
        }
        guard !candidates.isEmpty else { return }

        var newlyMuted: [AudioObjectPropertyElement] = []
        for element in candidates {
            if getMute(on: deviceID, element: element) == false {
                if setMute(true, on: deviceID, element: element) {
                    newlyMuted.append(element)
                }
            }
        }
        if !newlyMuted.isEmpty {
            mutedDeviceID = deviceID
            mutedElements = newlyMuted
        }
    }

    private func defaultOutputDeviceID() -> AudioDeviceID? {
        var deviceID = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioHardwarePropertyDefaultOutputDevice,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject),
            &address,
            0,
            nil,
            &size,
            &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    private func isMuteSettable(on deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        guard AudioObjectHasProperty(deviceID, &address) else { return false }
        var settable: DarwinBoolean = false
        let status = AudioObjectIsPropertySettable(deviceID, &address, &settable)
        return status == noErr && settable.boolValue
    }

    private func getMute(on deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool? {
        var muted: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        let status = AudioObjectGetPropertyData(deviceID, &address, 0, nil, &size, &muted)
        guard status == noErr else { return nil }
        return muted != 0
    }

    @discardableResult
    private func setMute(_ mute: Bool, on deviceID: AudioDeviceID, element: AudioObjectPropertyElement) -> Bool {
        var value: UInt32 = mute ? 1 : 0
        let size = UInt32(MemoryLayout<UInt32>.size)
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyMute,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: element
        )
        return AudioObjectSetPropertyData(deviceID, &address, 0, nil, size, &value) == noErr
    }
}
