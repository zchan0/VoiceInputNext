import Foundation

public struct HistoryEntry: Codable, Sendable, Equatable, Identifiable {
    public let id: UUID
    public let text: String
    public let timestamp: Date
    public let locale: String

    public init(id: UUID = UUID(), text: String, timestamp: Date = Date(), locale: String) {
        self.id = id
        self.text = text
        self.timestamp = timestamp
        self.locale = locale
    }
}

/// Zero-dependency JSON ring buffer storing the most recent transcripts
/// so nothing is ever lost if the user spoke without a focused text field.
public final class HistoryStore: @unchecked Sendable {
    public let maxEntries: Int
    public let fileURL: URL
    public private(set) var entries: [HistoryEntry] = []

    public static func defaultURL() -> URL {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return appSupport
            .appendingPathComponent("VoiceInputNext", isDirectory: true)
            .appendingPathComponent("history.json")
    }

    public init(fileURL: URL = defaultURL(), maxEntries: Int = 10, loadExisting: Bool = true) {
        self.fileURL = fileURL
        self.maxEntries = max(1, maxEntries)
        self.entries = loadExisting ? Self.load(from: fileURL) : []
    }

    @discardableResult
    public func append(text: String, locale: String, timestamp: Date = Date()) -> HistoryEntry? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let entry = HistoryEntry(text: trimmed, timestamp: timestamp, locale: locale)
        entries.insert(entry, at: 0)
        if entries.count > maxEntries {
            entries = Array(entries.prefix(maxEntries))
        }
        persist()
        return entry
    }

    public var latest: HistoryEntry? {
        entries.first
    }

    public func clear() {
        entries.removeAll()
        persist()
    }

    /// Clears all in-memory history and deletes the persisted JSON file from disk.
    public func purgeFromDisk() {
        entries.removeAll()
        try? FileManager.default.removeItem(at: fileURL)
    }

    private func persist() {
        let dir = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    private static func load(from url: URL) -> [HistoryEntry] {
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return (try? decoder.decode([HistoryEntry].self, from: data)) ?? []
    }
}
