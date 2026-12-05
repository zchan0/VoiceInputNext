import Foundation

/// A single recognized text run with optional audio timestamps (in seconds).
/// Used by pause-aware post-processing without coupling post-processors to Speech.framework.
public struct TimedToken: Sendable, Equatable {
    public let text: String
    public let startSeconds: Double?
    public let endSeconds: Double?

    public init(text: String, startSeconds: Double? = nil, endSeconds: Double? = nil) {
        self.text = text
        self.startSeconds = startSeconds
        self.endSeconds = endSeconds
    }
}

/// Raw recognition output emitted when a session finishes.
public struct RecognitionResult: Sendable, Equatable {
    public let text: String
    public let tokens: [TimedToken]

    public init(text: String, tokens: [TimedToken] = []) {
        self.text = text
        self.tokens = tokens
    }
}

/// Streaming UI update emitted while the user is speaking.
public enum RecognitionUpdate: Sendable, Equatable {
    case preparing
    case downloadingAsset(progress: Double)
    case listening
    case partial(finalized: String, volatile: String)

    public var displayText: String {
        switch self {
        case .preparing:
            return "准备中…"
        case .downloadingAsset(let progress):
            return "下载语音模型 \(Int(progress * 100))%…"
        case .listening:
            return ""
        case .partial(let finalized, let volatile):
            return finalized + volatile
        }
    }
}

/// Native macOS 26+ SpeechAnalyzer backend choice.
public enum AppleEngineVariant: String, Sendable, CaseIterable, Codable {
    /// High-throughput general transcriber (ultra-fast; Notes/Voice Memos engine).
    case speech
    /// Short-form dictation engine with natural Chinese punctuation.
    case dictation

    public var displayName: String {
        switch self {
        case .speech: return "Apple Speech（极速转写·推荐）"
        case .dictation: return "Apple Dictation（短句听写）"
        }
    }
}

/// Configuration passed into a speech recognition session.
public struct RecognitionOptions: Sendable, Equatable {
    public var localeIdentifier: String
    public var variant: AppleEngineVariant
    public var contextualStrings: [String]

    public init(
        localeIdentifier: String = "zh-CN",
        variant: AppleEngineVariant = .speech,
        contextualStrings: [String] = []
    ) {
        self.localeIdentifier = localeIdentifier
        self.variant = variant
        self.contextualStrings = contextualStrings
    }
}

/// Minimal session handle for an active live recognition run.
public protocol SpeechRecognitionSession: Sendable {
    /// Stop audio capture, finalize remaining speech, and return the final result.
    func finish() async throws -> RecognitionResult
    /// Immediately abort audio capture and recognition without producing output.
    func cancel() async
}

/// Pluggable speech recognition engine seam.
/// Today implemented by `AppleSpeechAnalyzerEngine`; future local engines
/// (e.g. Qwen3-ASR CoreML) can conform to the exact same protocol.
public protocol SpeechEngine: Sendable {
    var identifier: String { get }

    func startLiveSession(
        options: RecognitionOptions,
        onRMS: @escaping @Sendable (Float) -> Void,
        onUpdate: @escaping @Sendable (RecognitionUpdate) -> Void
    ) async throws -> any SpeechRecognitionSession
}
