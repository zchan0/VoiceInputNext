import Cocoa

/// Ultra-lightweight preloaded system sound cues for eyes-free dictation confirmation.
@MainActor
final class SoundFeedback {
    private let startSound: NSSound?
    private let stopSound: NSSound?
    private let cancelSound: NSSound?

    init() {
        startSound = Self.loadSound(named: "Tink", volume: 0.22)
        stopSound = Self.loadSound(named: "Pop", volume: 0.20)
        cancelSound = Self.loadSound(named: "Bottle", volume: 0.16)
    }

    func playStart() {
        replay(startSound)
    }

    func playStop() {
        replay(stopSound)
    }

    func playCancel() {
        replay(cancelSound)
    }

    private func replay(_ sound: NSSound?) {
        guard let sound else { return }
        if sound.isPlaying {
            sound.stop()
        }
        sound.play()
    }

    private static func loadSound(named name: String, volume: Float) -> NSSound? {
        let path = "/System/Library/Sounds/\(name).aiff"
        guard let sound = NSSound(contentsOfFile: path, byReference: true) else {
            return nil
        }
        sound.volume = volume
        return sound
    }
}
