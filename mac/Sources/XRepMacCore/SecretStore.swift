import Foundation

/// Where API keys live. The app uses the macOS Keychain; tests use the in-memory store so they never
/// touch the owner's real keys.
public protocol SecretStore: AnyObject {
    func value(_ name: String) -> String
    func set(_ name: String, _ value: String)
}

public final class KeychainSecretStore: SecretStore {
    public init() {}

    /// Each key is read from the Keychain once per launch: screens ask for keys on every redraw,
    /// and each Keychain read can show the macOS password prompt.
    private let lock = NSLock()
    private var cache: [String: String] = [:]

    /// Keychain account names. The Keys section and the bridge both read these same items.
    private static func account(_ name: String) -> String {
        switch name {
        case "anthropicApiKey": return "anthropic_api_key"
        case "typesafeApiKey": return "typesafe_api_key"
        default: return name
        }
    }

    public func value(_ name: String) -> String {
        if let hit = lock.withLock({ cache[name] }) { return hit }
        let loaded = KeychainStore.load(key: Self.account(name))
        lock.withLock { cache[name] = loaded }
        return loaded
    }

    public func set(_ name: String, _ value: String) {
        KeychainStore.save(key: Self.account(name), value: value)
        lock.withLock { cache[name] = value }
    }
}

public final class MemorySecretStore: SecretStore {
    private var values: [String: String] = [:]

    public init() {}

    public func value(_ name: String) -> String {
        values[name] ?? ""
    }

    public func set(_ name: String, _ value: String) {
        values[name] = value
    }
}
