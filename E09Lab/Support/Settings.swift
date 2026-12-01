import E09Core
import Foundation
import Observation

// MARK: - User settings

/// Settings of the app: scan filter, language and AI keys.
///
/// Non-secret values live in `UserDefaults`; the AI keys live in the Keychain (see ``Keychain``) and are never
/// written to the log or to a report.
@MainActor
@Observable
final class LabSettings {

    /// Prefix a device name must have to be listed by default (the tested unit is `E09-5DD9`).
    var namePrefix: String { didSet { UserDefaults.standard.set(namePrefix, forKey: "namePrefix") } }

    /// Show every Bluetooth device in the scan list instead of only those that look like an E09.
    var showAllDevices: Bool { didSet { UserDefaults.standard.set(showAllDevices, forKey: "showAllDevices") } }

    /// Send the clock (`TIME`, `0x59`) right after connecting, like the official app does.
    var syncClockOnConnect: Bool { didSet { UserDefaults.standard.set(syncClockOnConnect, forKey: "syncClock") } }

    /// Reconnect automatically after an unexpected disconnection (a pending connection survives in the background).
    var autoReconnect: Bool { didSet { UserDefaults.standard.set(autoReconnect, forKey: "autoReconnect") } }

    /// Language of the assistant's replies and of speech recognition (ISO code).
    var language: String { didSet { UserDefaults.standard.set(language, forKey: "language") } }

    /// Identifier (UUID string) of the last connected peripheral, used to reconnect without scanning.
    var lastPeripheralID: String? { didSet { UserDefaults.standard.set(lastPeripheralID, forKey: "lastPeripheral") } }

    init() {
        let d = UserDefaults.standard
        namePrefix = d.string(forKey: "namePrefix") ?? "E09"
        showAllDevices = d.bool(forKey: "showAllDevices")
        syncClockOnConnect = d.object(forKey: "syncClock") as? Bool ?? true
        autoReconnect = d.object(forKey: "autoReconnect") as? Bool ?? true
        language = d.string(forKey: "language") ?? "fr"
        lastPeripheralID = d.string(forKey: "lastPeripheral")
    }

    // MARK: AI keys

    /// The providers the assistant experiment can use.
    static let aiProviders: [AIProvider] = AIProvider.allCases

    private func keychainKey(_ provider: AIProvider) -> String { "ai.\(provider.rawValue).keys" }

    /// The comma-separated key list of `provider` (empty if none), as typed by the user.
    func keys(for provider: AIProvider) -> String { Keychain.get(keychainKey(provider)) ?? "" }

    /// Stores the comma-separated key list of `provider`; an empty string deletes it.
    func setKeys(_ value: String, for provider: AIProvider) {
        Keychain.set(value.trimmingCharacters(in: .whitespacesAndNewlines), forKey: keychainKey(provider))
    }

    /// Number of keys stored for `provider` (what the UI shows instead of the keys themselves).
    func keyCount(for provider: AIProvider) -> Int { APIKeyPool.parse(keys(for: provider)).count }

    /// Environment-style dictionary consumed by `AIServices`: `COHERE_API_KEYS`, `GEMINI_API_KEYS`, ... plus the language.
    func aiEnvironment() -> [String: String] {
        var environment: [String: String] = ["E09_LANGUAGE": language]
        for provider in Self.aiProviders {
            let value = keys(for: provider)
            if !value.isEmpty { environment[provider.pluralKeyVariable] = value }
        }
        return environment
    }
}
