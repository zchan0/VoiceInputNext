import Foundation

/// Pluggable post-processing seam.
/// Today implemented by `DefaultTextPostProcessor` (<1 ms deterministic rules +
/// pause timestamps + dictionary). Future local LLM refiners (MLX / Ollama)
/// can conform to this exact protocol without touching recording or injection.
public protocol TextPostProcessor: Sendable {
    func process(_ result: RecognitionResult, context: PostProcessContext) async throws -> String
}

public struct PostProcessContext: Sendable, Equatable {
    public static let defaultPauseThresholdSeconds: Double = 0.90
    public static let defaultMinClauseCharactersBeforePause: Int = 3

    public var localeIdentifier: String
    public var enablePausePunctuation: Bool
    public var pauseThresholdSeconds: Double
    public var minClauseCharactersBeforePause: Int
    public var enablePanguSpacing: Bool
    public var dictionary: PersonalDictionary

    public init(
        localeIdentifier: String = "zh-CN",
        enablePausePunctuation: Bool = true,
        pauseThresholdSeconds: Double = PostProcessContext.defaultPauseThresholdSeconds,
        minClauseCharactersBeforePause: Int = PostProcessContext.defaultMinClauseCharactersBeforePause,
        enablePanguSpacing: Bool = true,
        dictionary: PersonalDictionary = .empty
    ) {
        self.localeIdentifier = localeIdentifier
        self.enablePausePunctuation = enablePausePunctuation
        self.pauseThresholdSeconds = pauseThresholdSeconds
        self.minClauseCharactersBeforePause = minClauseCharactersBeforePause
        self.enablePanguSpacing = enablePanguSpacing
        self.dictionary = dictionary
    }
}

/// Layer-1 zero-overhead post-processor (< 1 ms, 0 MB model RAM):
/// 1. Pause-aware punctuation using SpeechAnalyzer's word/run audioTimeRange
/// 2. CJK punctuation spacing cleanup (fixes `SpeechTranscriber`'s ` ，` / ` ？`)
/// 3. Personal dictionary replacements
/// 4. CJK–Latin boundary spacing ("Pangu spacing", e.g. `测试一下test` → `测试一下 test`)
public struct DefaultTextPostProcessor: TextPostProcessor, Sendable {
    public init() {}

    public func process(_ result: RecognitionResult, context: PostProcessContext) async throws -> String {
        processSync(result, context: context)
    }

    public func processSync(_ result: RecognitionResult, context: PostProcessContext) -> String {
        var text: String
        if context.enablePausePunctuation && !result.tokens.isEmpty {
            text = Self.assembleWithPausePunctuation(
                tokens: result.tokens,
                pauseThreshold: context.pauseThresholdSeconds,
                minClauseCharacters: context.minClauseCharactersBeforePause
            )
        } else {
            text = result.text
        }

        text = Self.cleanPunctuationSpacing(text)
        text = Self.applyReplacements(text, replacements: context.dictionary.replacements)
        if context.enablePanguSpacing {
            text = Self.applyPanguSpacing(text)
        }
        text = Self.cleanPunctuationSpacing(text)
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 1. Pause-aware punctuation

    static func assembleWithPausePunctuation(
        tokens: [TimedToken],
        pauseThreshold: Double,
        minClauseCharacters: Int = PostProcessContext.defaultMinClauseCharactersBeforePause
    ) -> String {
        guard !tokens.isEmpty else { return "" }

        var output = ""
        var prevEnd: Double? = nil

        for token in tokens {
            let piece = token.text
            guard !piece.isEmpty else { continue }

            if !output.isEmpty,
               let prev = prevEnd,
               let start = token.startSeconds,
               (start - prev) >= pauseThreshold,
               !endsWithPunctuation(output),
               !startsWithPunctuation(piece),
               clauseLengthSinceLastPunctuation(in: output) >= minClauseCharacters {
                let leftCJK = lastNonWhitespaceScalar(in: output).map(isCJK) ?? false
                let rightCJK = firstNonWhitespaceScalar(in: piece).map(isCJK) ?? false
                if leftCJK || rightCJK {
                    output = output.trimmingTrailingSpaces()
                    output += "，"
                } else {
                    output = output.trimmingTrailingSpaces()
                    output += ", "
                }
            }

            output += piece
            if let end = token.endSeconds {
                prevEnd = end
            }
        }
        return output
    }

    // MARK: - 2. Punctuation spacing cleanup

    private static let spaceBeforeClosingCJKPunct = try! NSRegularExpression(
        pattern: #"[ \t]+([，。？！：；、）》】」』])"#
    )
    private static let spaceAfterOpeningCJKPunct = try! NSRegularExpression(
        pattern: #"([（《【「『])[ \t]+"#
    )
    private static let spaceBeforeASCIIPunct = try! NSRegularExpression(
        pattern: #"[ \t]+([,?!;:])"#
    )
    private static let multiSpace = try! NSRegularExpression(
        pattern: #"[ \t]{2,}"#
    )

    static func cleanPunctuationSpacing(_ input: String) -> String {
        var s = input
        s = replaceRegex(spaceBeforeClosingCJKPunct, in: s, with: "$1")
        s = replaceRegex(spaceAfterOpeningCJKPunct, in: s, with: "$1")
        s = replaceRegex(spaceBeforeASCIIPunct, in: s, with: "$1")
        s = replaceRegex(multiSpace, in: s, with: " ")
        return s.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - 3. Personal dictionary replacement

    static func applyReplacements(_ input: String, replacements: [String: String]) -> String {
        guard !replacements.isEmpty, !input.isEmpty else { return input }
        // Longest keys first so multi-word phrases win over substrings.
        let sorted = replacements
            .filter { !$0.key.isEmpty }
            .sorted { $0.key.count > $1.key.count }

        var result = input
        for (source, target) in sorted {
            let escaped = NSRegularExpression.escapedPattern(for: source)
            let isPureASCIIWordish = source.unicodeScalars.allSatisfy { $0.isASCII }
            let pattern: String
            let options: NSRegularExpression.Options
            if isPureASCIIWordish {
                // Boundary guards avoid mutating inside longer English identifiers,
                // while still matching adjacent to CJK characters.
                pattern = "(?<![A-Za-z0-9_])\(escaped)(?![A-Za-z0-9_])"
                options = [.caseInsensitive]
            } else {
                pattern = escaped
                options = []
            }
            if let regex = try? NSRegularExpression(pattern: pattern, options: options) {
                let range = NSRange(result.startIndex..., in: result)
                let escapedTarget = NSRegularExpression.escapedTemplate(for: target)
                result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: escapedTarget)
            }
        }
        return result
    }

    // MARK: - 4. Pangu spacing (CJK <-> ASCII alphanumeric)

    private static let cjkThenLatin = try! NSRegularExpression(
        pattern: #"([\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}])([A-Za-z0-9])"#
    )
    private static let latinThenCJK = try! NSRegularExpression(
        pattern: #"([A-Za-z0-9])([\p{Han}\p{Hiragana}\p{Katakana}\p{Hangul}])"#
    )

    static func applyPanguSpacing(_ input: String) -> String {
        var s = input
        s = replaceRegex(cjkThenLatin, in: s, with: "$1 $2")
        s = replaceRegex(latinThenCJK, in: s, with: "$1 $2")
        return s
    }

    // MARK: - Helpers

    private static let punctuationSet: Set<Unicode.Scalar> = Set(
        "，。？！：；、,.?!:;…—–-()（）[]【】《》「」『』\"'“”‘’".unicodeScalars
    )

    private static func endsWithPunctuation(_ s: String) -> Bool {
        guard let scalar = lastNonWhitespaceScalar(in: s) else { return false }
        return punctuationSet.contains(scalar)
    }

    private static func startsWithPunctuation(_ s: String) -> Bool {
        guard let scalar = firstNonWhitespaceScalar(in: s) else { return false }
        return punctuationSet.contains(scalar)
    }

    private static func clauseLengthSinceLastPunctuation(in s: String) -> Int {
        var count = 0
        for scalar in s.unicodeScalars.reversed() {
            if punctuationSet.contains(scalar) || scalar == "\n" {
                break
            }
            if !CharacterSet.whitespacesAndNewlines.contains(scalar) {
                count += 1
            }
        }
        return count
    }

    private static func firstNonWhitespaceScalar(in s: String) -> Unicode.Scalar? {
        s.unicodeScalars.first { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    private static func lastNonWhitespaceScalar(in s: String) -> Unicode.Scalar? {
        s.unicodeScalars.last { !CharacterSet.whitespacesAndNewlines.contains($0) }
    }

    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.value {
        case 0x3040...0x30FF,
             0x3400...0x4DBF,
             0x4E00...0x9FFF,
             0xAC00...0xD7AF,
             0xF900...0xFAFF,
             0x20000...0x2A6DF:
            return true
        default:
            return false
        }
    }

    private static func replaceRegex(
        _ regex: NSRegularExpression,
        in string: String,
        with template: String
    ) -> String {
        let range = NSRange(string.startIndex..., in: string)
        return regex.stringByReplacingMatches(in: string, range: range, withTemplate: template)
    }
}

private extension String {
    func trimmingTrailingSpaces() -> String {
        var end = endIndex
        while end > startIndex {
            let prev = index(before: end)
            if self[prev] == " " || self[prev] == "\t" {
                end = prev
            } else {
                break
            }
        }
        return String(self[..<end])
    }
}
