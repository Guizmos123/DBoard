import Foundation

@MainActor
final class HAConfigurationStore {
    private let defaults: UserDefaults
    private let configurationKey = "homeAssistant.connectionConfiguration.v2"
    private let legacyURLKey = "homeAssistant.serverURL"

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    var configuration: HAConnectionConfiguration? {
        if let data = defaults.data(forKey: configurationKey),
           let value = try? JSONDecoder().decode(HAConnectionConfiguration.self, from: data) { return value }
        guard let address = defaults.string(forKey: legacyURLKey),
              let migrated = try? HAConnectionConfiguration(serverAddress: address) else { return nil }
        save(migrated)
        defaults.removeObject(forKey: legacyURLKey)
        return migrated
    }

    func save(_ configuration: HAConnectionConfiguration) {
        guard let data = try? JSONEncoder().encode(configuration) else { return }
        defaults.set(data, forKey: configurationKey)
        defaults.removeObject(forKey: legacyURLKey)
    }

    func delete() {
        defaults.removeObject(forKey: configurationKey)
        defaults.removeObject(forKey: legacyURLKey)
    }
}
