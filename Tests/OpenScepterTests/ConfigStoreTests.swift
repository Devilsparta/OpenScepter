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
        #expect(reloaded.credentials.volcengineAppKey == "mock-app-key")
        #expect(reloaded.credentials.volcengineAccessKey == "mock-access-token")
        #expect(reloaded.credentials.llmAPIKey == "sk-mock-key")
    }
}
