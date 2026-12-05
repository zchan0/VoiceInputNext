import AVFoundation
import CoreMedia
import Foundation
import OSLog
import Speech

private let speechLog = Logger(subsystem: "com.voiceinputnext.app", category: "AppleSpeechAnalyzer")

public enum AppleSpeechAnalyzerError: LocalizedError, Sendable {
    case unsupportedLocale(String)
    case incompatibleAudioFormat
    case audioStartFailed(String)

    public var errorDescription: String? {
        switch self {
        case .unsupportedLocale(let id):
            return "当前系统语音引擎不支持语言：\(id)"
        case .incompatibleAudioFormat:
            return "无法协商兼容的音频采样格式。"
        case .audioStartFailed(let reason):
            return "无法启动麦克风录音：\(reason)"
        }
    }
}

/// Fully on-device macOS 26+ speech recognition engine powered by Apple's
/// `SpeechAnalyzer` (`DictationTranscriber` & `SpeechTranscriber`).
/// Runs on the Apple Neural Engine via shared system assets with ~8 MB app footprint.
public final class AppleSpeechAnalyzerEngine: SpeechEngine, @unchecked Sendable {
    public let identifier = "apple-speech-analyzer"

    public init() {}

    public func startLiveSession(
        options: RecognitionOptions,
        onRMS: @escaping @Sendable (Float) -> Void,
        onUpdate: @escaping @Sendable (RecognitionUpdate) -> Void
    ) async throws -> any SpeechRecognitionSession {
        onUpdate(.preparing)

        let built = try await buildModule(options: options, onUpdate: onUpdate)
        guard let targetFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [built.module]) else {
            throw AppleSpeechAnalyzerError.incompatibleAudioFormat
        }

        let context = AnalysisContext()
        if !options.contextualStrings.isEmpty {
            context.contextualStrings[.general] = options.contextualStrings
        }

        let analyzerOptions = SpeechAnalyzer.Options(
            priority: .userInitiated,
            modelRetention: .lingering
        )
        let analyzer = SpeechAnalyzer(modules: [built.module], options: analyzerOptions)
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: targetFormat)

        let (inputStream, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream(
            bufferingPolicy: .bufferingNewest(128)
        )

        let resultTask = Task<RecognitionResult, Error> {
            try await Self.consumeResults(from: built, onUpdate: onUpdate)
        }

        let analyzeTask = Task<Void, Error> {
            _ = try await analyzer.analyzeSequence(inputStream)
        }

        let audioEngine = AVAudioEngine()
        let inputNode = audioEngine.inputNode
        let converterBox = StreamingAudioConverter(targetFormat: targetFormat)

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
            let rms = Self.normalizedRMS(of: buffer)
            onRMS(rms)

            if let converted = converterBox.convert(buffer) {
                inputContinuation.yield(AnalyzerInput(buffer: converted))
            }
        }

        do {
            try audioEngine.start()
        } catch {
            inputNode.removeTap(onBus: 0)
            inputContinuation.finish()
            analyzeTask.cancel()
            resultTask.cancel()
            await analyzer.cancelAndFinishNow()
            throw AppleSpeechAnalyzerError.audioStartFailed(error.localizedDescription)
        }

        speechLog.notice("live_session_started variant=\(options.variant.rawValue, privacy: .public) locale=\(options.localeIdentifier, privacy: .public) targetFormat=\(targetFormat.description, privacy: .public)")
        onUpdate(.listening)

        return LiveAnalyzerSession(
            audioEngine: audioEngine,
            inputContinuation: inputContinuation,
            analyzer: analyzer,
            analyzeTask: analyzeTask,
            resultTask: resultTask
        )
    }

    /// Transcribe an audio file on disk through the same `SpeechAnalyzer` pipeline.
    /// Useful for offline testing and regression checks.
    public func transcribeFile(
        url: URL,
        options: RecognitionOptions = RecognitionOptions()
    ) async throws -> RecognitionResult {
        let audioFile = try AVAudioFile(forReading: url)
        let built = try await buildModule(options: options, onUpdate: { _ in })

        let context = AnalysisContext()
        if !options.contextualStrings.isEmpty {
            context.contextualStrings[.general] = options.contextualStrings
        }

        let analyzer = SpeechAnalyzer(
            modules: [built.module],
            options: SpeechAnalyzer.Options(priority: .userInitiated, modelRetention: .whileInUse)
        )
        try await analyzer.setContext(context)
        try await analyzer.prepareToAnalyze(in: audioFile.processingFormat)

        let resultTask = Task<RecognitionResult, Error> {
            try await Self.consumeResults(from: built, onUpdate: { _ in })
        }

        _ = try await analyzer.analyzeSequence(from: audioFile)
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await resultTask.value
    }

    // MARK: - Module construction & asset management

    private enum BuiltModule: @unchecked Sendable {
        case dictation(DictationTranscriber)
        case speech(SpeechTranscriber)

        var module: any SpeechModule {
            switch self {
            case .dictation(let m): return m
            case .speech(let m): return m
            }
        }
    }

    private func buildModule(
        options: RecognitionOptions,
        onUpdate: @escaping @Sendable (RecognitionUpdate) -> Void
    ) async throws -> BuiltModule {
        let requested = Locale(identifier: options.localeIdentifier)
        let built: BuiltModule
        let resolvedLocale: Locale

        switch options.variant {
        case .dictation:
            guard let eq = await DictationTranscriber.supportedLocale(equivalentTo: requested) else {
                throw AppleSpeechAnalyzerError.unsupportedLocale(options.localeIdentifier)
            }
            resolvedLocale = eq
            let module = DictationTranscriber(
                locale: eq,
                contentHints: [.shortForm],
                transcriptionOptions: [.punctuation],
                reportingOptions: [.volatileResults],
                attributeOptions: [.audioTimeRange]
            )
            built = .dictation(module)

        case .speech:
            guard let eq = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
                throw AppleSpeechAnalyzerError.unsupportedLocale(options.localeIdentifier)
            }
            resolvedLocale = eq
            let module = SpeechTranscriber(
                locale: eq,
                transcriptionOptions: [],
                reportingOptions: [.volatileResults, .fastResults],
                attributeOptions: [.audioTimeRange]
            )
            built = .speech(module)
        }

        try await ensureAssetsInstalled(for: built.module, locale: resolvedLocale, onUpdate: onUpdate)
        return built
    }

    private func ensureAssetsInstalled(
        for module: any SpeechModule,
        locale: Locale,
        onUpdate: @escaping @Sendable (RecognitionUpdate) -> Void
    ) async throws {
        let currentStatus = await AssetInventory.status(forModules: [module])
        if currentStatus == .installed { return }
        if currentStatus == .unsupported {
            throw AppleSpeechAnalyzerError.unsupportedLocale(locale.identifier)
        }

        let reserved = await AssetInventory.reservedLocales
        if !reserved.contains(where: { $0.identifier == locale.identifier }) {
            // Respect Apple's reserved-locale cap cleanly if already full.
            if reserved.count >= AssetInventory.maximumReservedLocales, let oldest = reserved.first {
                _ = await AssetInventory.release(reservedLocale: oldest)
            }
            _ = try? await AssetInventory.reserve(locale: locale)
        }

        if await AssetInventory.status(forModules: [module]) == .installed {
            return
        }

        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            let observation = request.progress.observe(\.fractionCompleted, options: [.new]) { progress, _ in
                onUpdate(.downloadingAsset(progress: progress.fractionCompleted))
            }
            defer { observation.invalidate() }
            try await request.downloadAndInstall()
        }
    }

    // MARK: - Stream result aggregation

    private static func consumeResults(
        from built: BuiltModule,
        onUpdate: @escaping @Sendable (RecognitionUpdate) -> Void
    ) async throws -> RecognitionResult {
        var finalizedTokens: [TimedToken] = []
        var volatileTokens: [TimedToken] = []

        func handle(text: AttributedString, isFinal: Bool) {
            let runs = extractTimedTokens(from: text)
            if isFinal {
                finalizedTokens.append(contentsOf: runs)
                volatileTokens.removeAll(keepingCapacity: true)
            } else {
                volatileTokens = runs
            }
            let finalizedStr = finalizedTokens.map(\.text).joined()
            let volatileStr = volatileTokens.map(\.text).joined()
            onUpdate(.partial(finalized: finalizedStr, volatile: volatileStr))
        }

        switch built {
        case .dictation(let transcriber):
            for try await res in transcriber.results {
                handle(text: res.text, isFinal: res.isFinal)
            }
        case .speech(let transcriber):
            for try await res in transcriber.results {
                handle(text: res.text, isFinal: res.isFinal)
            }
        }

        // DictationTranscriber on short utterances often finishes its async sequence
        // while the final utterance snapshot is still flagged volatile (`isFinal == false`).
        // Keeping `finalizedTokens + volatileTokens` guarantees zero lost text.
        let allTokens = finalizedTokens + volatileTokens
        let combined = allTokens.map(\.text).joined()
        return RecognitionResult(text: combined, tokens: allTokens)
    }

    private static func extractTimedTokens(from attributed: AttributedString) -> [TimedToken] {
        var tokens: [TimedToken] = []
        for run in attributed.runs {
            let piece = String(attributed[run.range].characters)
            guard !piece.isEmpty else { continue }
            var startSec: Double?
            var endSec: Double?
            if let timeRange = run.audioTimeRange {
                let s = timeRange.start.seconds
                let e = timeRange.end.seconds
                if s.isFinite && e.isFinite {
                    startSec = s
                    endSec = e
                }
            }
            tokens.append(TimedToken(text: piece, startSeconds: startSec, endSeconds: endSec))
        }
        return tokens
    }

    // MARK: - Live RMS metering

    private static func normalizedRMS(of buffer: AVAudioPCMBuffer) -> Float {
        let frames = Int(buffer.frameLength)
        guard frames > 0 else { return 0 }

        var sumSq: Float = 0
        if let floatChannels = buffer.floatChannelData {
            let ptr = floatChannels[0]
            for i in 0..<frames {
                let s = ptr[i]
                sumSq += s * s
            }
        } else if let int16Channels = buffer.int16ChannelData {
            let ptr = int16Channels[0]
            let scale: Float = 1.0 / Float(Int16.max)
            for i in 0..<frames {
                let s = Float(ptr[i]) * scale
                sumSq += s * s
            }
        } else {
            return 0
        }

        let rms = (sumSq / Float(frames)).squareRoot()
        // Map typical mic speech RMS (~0.005 .. 0.15) onto a lively 0..1 curve.
        let boosted = min(1.0, max(0.0, (rms - 0.003) * 10.0))
        return powf(boosted, 0.7)
    }
}

// MARK: - Active session actor

private actor LiveAnalyzerSession: SpeechRecognitionSession {
    private let audioEngine: AVAudioEngine
    private let inputContinuation: AsyncStream<AnalyzerInput>.Continuation
    private let analyzer: SpeechAnalyzer
    private let analyzeTask: Task<Void, Error>
    private let resultTask: Task<RecognitionResult, Error>
    private var ended = false

    init(
        audioEngine: AVAudioEngine,
        inputContinuation: AsyncStream<AnalyzerInput>.Continuation,
        analyzer: SpeechAnalyzer,
        analyzeTask: Task<Void, Error>,
        resultTask: Task<RecognitionResult, Error>
    ) {
        self.audioEngine = audioEngine
        self.inputContinuation = inputContinuation
        self.analyzer = analyzer
        self.analyzeTask = analyzeTask
        self.resultTask = resultTask
    }

    func finish() async throws -> RecognitionResult {
        guard !ended else { return RecognitionResult(text: "") }
        ended = true

        stopAudio()
        try await analyzeTask.value
        try await analyzer.finalizeAndFinishThroughEndOfInput()
        return try await resultTask.value
    }

    func cancel() async {
        guard !ended else { return }
        ended = true

        stopAudio()
        analyzeTask.cancel()
        resultTask.cancel()
        await analyzer.cancelAndFinishNow()
    }

    private func stopAudio() {
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.stop()
        inputContinuation.finish()
    }
}

// MARK: - Lazy AVAudioConverter wrapper (safe for macOS 26/27 deinterleaved taps)

private final class StreamingAudioConverter: @unchecked Sendable {
    private let targetFormat: AVAudioFormat
    private var converter: AVAudioConverter?
    private var sourceFormat: AVAudioFormat?

    init(targetFormat: AVAudioFormat) {
        self.targetFormat = targetFormat
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }
        if buffer.format.isEqual(targetFormat) {
            return copyBuffer(buffer)
        }

        if converter == nil || sourceFormat?.isEqual(buffer.format) != true {
            converter = AVAudioConverter(from: buffer.format, to: targetFormat)
            sourceFormat = buffer.format
        }
        guard let converter else { return nil }

        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 32
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else {
            return nil
        }

        var error: NSError?
        var provided = false
        let status = converter.convert(to: outBuffer, error: &error) { _, outStatus in
            if provided {
                outStatus.pointee = .noDataNow
                return nil
            }
            provided = true
            outStatus.pointee = .haveData
            return buffer
        }

        if status == .endOfStream {
            converter.reset()
        }
        guard status != .error, error == nil, outBuffer.frameLength > 0 else {
            return nil
        }
        return outBuffer
    }

    private func copyBuffer(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let copy = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: buffer.frameLength) else {
            return nil
        }
        copy.frameLength = buffer.frameLength
        let frames = Int(buffer.frameLength)
        let channels = Int(buffer.format.channelCount)
        if let src = buffer.floatChannelData, let dst = copy.floatChannelData {
            for ch in 0..<channels {
                dst[ch].update(from: src[ch], count: frames)
            }
            return copy
        }
        if let src = buffer.int16ChannelData, let dst = copy.int16ChannelData {
            for ch in 0..<channels {
                dst[ch].update(from: src[ch], count: frames)
            }
            return copy
        }
        return nil
    }
}
