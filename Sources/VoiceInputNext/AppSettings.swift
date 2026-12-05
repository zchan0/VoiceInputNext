import Foundation
import VoiceInputNextCore

@MainActor
final class AppSettings {
    static let supportedLanguages: [(code: String, name: String)] = [
        ("zh-CN", "简体中文"),
        ("zh-TW", "繁體中文"),
        ("en-US", "English"),
        ("ja-JP", "日本語"),
        ("ko-KR", "한국어"),
    ]

    static let pauseThresholdPresets: [(seconds: Double, label: String)] = [
        (0.65, "灵敏（停顿 ≥ 0.65 秒）"),
        (0.90, "标准（停顿 ≥ 0.90 秒，推荐）"),
        (1.20, "宽松（停顿 ≥ 1.20 秒）"),
    ]

    private enum Keys {
        static let language = "selectedLanguage"
        static let engineVariant = "appleEngineVariant"
        static let pausePunctuation = "pausePunctuationEnabled"
        static let pauseThresholdSeconds = "pauseThresholdSeconds"
        static let panguSpacing = "panguSpacingEnabled"
        static let soundFeedback = "soundFeedbackEnabled"
        static let muteMedia = "muteMediaWhileRecording"
        static let saveHistory = "saveHistoryEnabled"
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [
            Keys.language: "zh-CN",
            Keys.engineVariant: AppleEngineVariant.speech.rawValue,
            Keys.pausePunctuation: true,
            Keys.pauseThresholdSeconds: PostProcessContext.defaultPauseThresholdSeconds,
            Keys.panguSpacing: true,
            Keys.soundFeedback: true,
            Keys.muteMedia: true,
            Keys.saveHistory: true,
        ])
    }

    var language: String {
        get { defaults.string(forKey: Keys.language) ?? "zh-CN" }
        set { defaults.set(newValue, forKey: Keys.language) }
    }

    var engineVariant: AppleEngineVariant {
        get {
            let raw = defaults.string(forKey: Keys.engineVariant) ?? AppleEngineVariant.speech.rawValue
            return AppleEngineVariant(rawValue: raw) ?? .speech
        }
        set { defaults.set(newValue.rawValue, forKey: Keys.engineVariant) }
    }

    var pausePunctuationEnabled: Bool {
        get { defaults.bool(forKey: Keys.pausePunctuation) }
        set { defaults.set(newValue, forKey: Keys.pausePunctuation) }
    }

    var pauseThresholdSeconds: Double {
        get {
            let value = defaults.double(forKey: Keys.pauseThresholdSeconds)
            return value > 0 ? value : PostProcessContext.defaultPauseThresholdSeconds
        }
        set { defaults.set(newValue, forKey: Keys.pauseThresholdSeconds) }
    }

    var panguSpacingEnabled: Bool {
        get { defaults.bool(forKey: Keys.panguSpacing) }
        set { defaults.set(newValue, forKey: Keys.panguSpacing) }
    }

    var soundFeedbackEnabled: Bool {
        get { defaults.bool(forKey: Keys.soundFeedback) }
        set { defaults.set(newValue, forKey: Keys.soundFeedback) }
    }

    var muteMediaWhileRecording: Bool {
        get { defaults.bool(forKey: Keys.muteMedia) }
        set { defaults.set(newValue, forKey: Keys.muteMedia) }
    }

    var saveHistoryEnabled: Bool {
        get { defaults.bool(forKey: Keys.saveHistory) }
        set { defaults.set(newValue, forKey: Keys.saveHistory) }
    }
}
