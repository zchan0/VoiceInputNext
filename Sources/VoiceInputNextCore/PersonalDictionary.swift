import Foundation

/// User-editable personal vocabulary & replacement table stored as plain JSON at
/// `~/Library/Application Support/VoiceInputNext/dictionary.json`.
///
/// - `hotwords`: fed into Apple's `AnalysisContext.contextualStrings` to bias recognition.
/// - `replacements`: applied deterministically after recognition (`"错误词": "正确词"`).
public struct PersonalDictionary: Codable, Sendable, Equatable {
    public var hotwords: [String]
    public var replacements: [String: String]

    public static let empty = PersonalDictionary(hotwords: [], replacements: [:])

    public static let starter = PersonalDictionary(
        hotwords: [
            "Swift",
            "SpeechAnalyzer",
            "CoreML",
            "Apple Silicon",
            "Pull Request",
            "git status",
            "Hello world",
        ],
        replacements: [
            "Hello word": "Hello world",
            "helloword": "Hello world",
        ]
    )

    public init(hotwords: [String] = [], replacements: [String: String] = [:]) {
        self.hotwords = hotwords
        self.replacements = replacements
    }

    /// All terms worth hinting to the recognizer (explicit hotwords + replacement targets).
    public var allContextualStrings: [String] {
        var seen = Set<String>()
        var result: [String] = []
        for term in hotwords + replacements.values {
            let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { continue }
            result.append(trimmed)
        }
        return result
    }

    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("VoiceInputNext", isDirectory: true)
            .appendingPathComponent("dictionary.json")
    }

    /// Loads dictionary from disk; creates a readable starter file if none exists yet.
    public static func loadOrCreate(at url: URL = defaultURL()) -> PersonalDictionary {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try? save(starter, to: url)
            return starter
        }
        guard let data = try? Data(contentsOf: url),
              let decoded = try? JSONDecoder().decode(PersonalDictionary.self, from: data) else {
            return .empty
        }
        return decoded
    }

    public static func save(_ dictionary: PersonalDictionary, to url: URL = defaultURL()) throws {
        let dir = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let data = try encoder.encode(dictionary)
        try data.write(to: url, options: .atomic)
    }
}
