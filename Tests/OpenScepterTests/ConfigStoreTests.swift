import Foundation
import Testing
@testable import OpenScepterCore

@Suite("ConfigStore")
struct ConfigStoreTests {
    @Test("credentials.json enforces 0600 permissions and round-trips")
    func credentialsFileHasStrict0600PermissionsAndRoundTrips() throws {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = ConfigStore(baseDirectory: tempDir)
        store.config.triggerKeyCode = 79 // F18
        store.config.holdThresholdMs = 300
        store.config.touchpadEnabled = false
        store.credentials.volcengineAppKey = "mock-app-key"
        store.credentials.volcengineAccessKey = "mock-access-token"
        store.credentials.llmAPIKey = "sk-mock-key"

        try store.save()

        let attrs = try FileManager.default.attributesOfItem(atPath: store.credentialsFileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        let reloaded = ConfigStore(baseDirectory: tempDir)
        #expect(reloaded.config.triggerKeyCode == 79)
        #expect(reloaded.config.holdThresholdMs == 300)
        #expect(reloaded.config.touchpadEnabled == false)
        #expect(reloaded.credentials.volcengineAppKey == "mock-app-key")
        #expect(reloaded.credentials.volcengineAccessKey == "mock-access-token")
        #expect(reloaded.credentials.llmAPIKey == "sk-mock-key")
    }

    @Test("HistoryStore persists dictation and mouthpiece records and computes daily stats")
    func historyStorePersistsAndComputesStats() {
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("OpenScepterHistoryTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }

        let store = HistoryStore(baseDirectory: tempDir)
        store.append(HistoryRecord(kind: .dictation, appName: "Notes", resultText: "你好世界测试"))
        store.append(HistoryRecord(
            kind: .mouthpiece,
            appName: "Antigravity",
            sourceText: "old text",
            voiceInstruction: "make it concise",
            resultText: "new text"
        ))

        #expect(store.todayDictationCharacters() == 6)
        #expect(store.todayMouthpieceCount() == 1)
        #expect(store.totalSavedMinutes > 0.4)

        let reloaded = HistoryStore(baseDirectory: tempDir)
        #expect(reloaded.records.count == 2)
        #expect(reloaded.records.first?.kind == .mouthpiece)
        #expect(reloaded.records.first?.sourceText == "old text")
    }
}
