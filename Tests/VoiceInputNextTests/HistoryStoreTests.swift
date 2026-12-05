import Foundation
import Testing
@testable import VoiceInputNextCore

@Suite("HistoryStore")
struct HistoryStoreTests {
    @Test("Maintains ring buffer cap and persists to disk")
    func ringBufferAndPersistence() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("VoiceInputNextTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let fileURL = tempDir.appendingPathComponent("history.json")
        let store = HistoryStore(fileURL: fileURL, maxEntries: 3)

        #expect(store.append(text: "   ", locale: "zh-CN") == nil)
        store.append(text: "第一条", locale: "zh-CN")
        store.append(text: "第二条", locale: "zh-CN")
        store.append(text: "第三条", locale: "zh-CN")
        store.append(text: "第四条", locale: "en-US")

        #expect(store.entries.map(\.text) == ["第四条", "第三条", "第二条"])
        #expect(store.latest?.text == "第四条")

        let reloaded = HistoryStore(fileURL: fileURL, maxEntries: 3)
        #expect(reloaded.entries.map(\.text) == ["第四条", "第三条", "第二条"])

        reloaded.clear()
        #expect(reloaded.entries.isEmpty)
        let reloadedAfterClear = HistoryStore(fileURL: fileURL, maxEntries: 3)
        #expect(reloadedAfterClear.entries.isEmpty)

        reloaded.append(text: "隐私测试", locale: "zh-CN")
        #expect(FileManager.default.fileExists(atPath: fileURL.path))
        reloaded.purgeFromDisk()
        #expect(reloaded.entries.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fileURL.path))
    }
}
