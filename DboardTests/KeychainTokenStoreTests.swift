import Foundation
import Testing
@testable import Dboard

struct KeychainTokenStoreTests {
    @Test func insertsReadsUpdatesAndDeletesToken() async throws {
        let store = KeychainTokenStore(service: "com.app.dboard.tests.\(UUID().uuidString)", account: "test")
        try await store.saveToken("first-token")
        #expect(try await store.readToken() == "first-token")
        try await store.saveToken("replacement-token")
        #expect(try await store.readToken() == "replacement-token")
        try await store.deleteToken()
        #expect(try await store.readToken() == nil)
    }

    @Test @MainActor func tokenIsNeverStoredInPreferences() throws {
        let suite = "DboardTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = HAConfigurationStore(defaults: defaults)
        store.save(try HAConnectionConfiguration(serverAddress: "https://ha.example.com"))
        #expect(defaults.data(forKey: "homeAssistant.connectionConfiguration.v2") != nil)
        #expect(!defaults.dictionaryRepresentation().values.contains { String(describing: $0).contains("token-value") })
    }

    @Test @MainActor func migratesA02AConfigurationWithoutTouchingTokenStorage() async throws {
        let suite = "DboardTests.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let tokenStore = KeychainTokenStore(service: "com.app.dboard.tests.\(UUID().uuidString)", account: "migration")
        try await tokenStore.saveToken("preserved-token")
        defer { Task { try? await tokenStore.deleteToken() } }
        defaults.set("https://ha.example.com", forKey: "homeAssistant.serverURL")
        let store = HAConfigurationStore(defaults: defaults)

        let migrated = try #require(store.configuration)

        #expect(migrated.localURL == nil)
        #expect(migrated.remoteURL?.absoluteString == "https://ha.example.com")
        #expect(migrated.automaticFallback)
        #expect(defaults.object(forKey: "homeAssistant.serverURL") == nil)
        #expect(defaults.data(forKey: "homeAssistant.connectionConfiguration.v2") != nil)
        #expect(try await tokenStore.readToken() == "preserved-token")
    }
}
