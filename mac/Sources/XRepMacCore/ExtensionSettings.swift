import Foundation

/// The extension's settings as a JSON object. The Mac UI edits the keys it shows and leaves every
/// other key exactly as it was, so saving from here never drops a setting it does not know about.
public struct ExtensionSettingsDocument {
    public private(set) var root: [String: Any]

    public init(data: Data?) {
        if let data, let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = object
        } else {
            root = [:]
        }
    }

    public func data() throws -> Data {
        try JSONSerialization.data(withJSONObject: root, options: [.sortedKeys])
    }

    /// The value at a dotted path such as "engagement.followBackEnabled", or nil.
    public func value(_ path: String) -> Any? {
        var current: Any? = root
        for part in path.split(separator: ".") {
            guard let dict = current as? [String: Any] else { return nil }
            current = dict[String(part)]
        }
        return current
    }

    /// Sets the value at a dotted path, creating the parent objects when they are missing.
    public mutating func set(_ path: String, _ newValue: Any) {
        let parts = path.split(separator: ".").map(String.init)
        guard !parts.isEmpty else { return }
        root = Self.setting(root, parts[...], newValue)
    }

    private static func setting(_ dict: [String: Any], _ parts: ArraySlice<String>, _ value: Any) -> [String: Any] {
        var out = dict
        guard let head = parts.first else { return out }
        if parts.count == 1 {
            out[head] = value
            return out
        }
        let child = (dict[head] as? [String: Any]) ?? [:]
        out[head] = setting(child, parts.dropFirst(), value)
        return out
    }

    /// The values in this document that differ from `original`, as dotted paths. Objects are compared
    /// key by key; any other value (text, number, list) counts as one value.
    public func changes(since original: ExtensionSettingsDocument) -> [(path: String, value: Any)] {
        var out: [(path: String, value: Any)] = []
        Self.diff(root, original.root, prefix: "", into: &out)
        return out
    }

    private static func diff(
        _ now: [String: Any], _ before: [String: Any], prefix: String, into out: inout [(path: String, value: Any)]
    ) {
        for (key, value) in now {
            let path = prefix.isEmpty ? key : "\(prefix).\(key)"
            if let child = value as? [String: Any] {
                diff(child, before[key] as? [String: Any] ?? [:], prefix: path, into: &out)
            } else if let old = before[key], (value as AnyObject).isEqual(old) {
                continue
            } else {
                out.append((path, value))
            }
        }
    }

    public func string(_ path: String, default fallback: String = "") -> String {
        value(path) as? String ?? fallback
    }

    public func bool(_ path: String, default fallback: Bool = false) -> Bool {
        value(path) as? Bool ?? fallback
    }

    public func int(_ path: String, default fallback: Int = 0) -> Int {
        (value(path) as? NSNumber)?.intValue ?? fallback
    }

    public func stringList(_ path: String) -> [String] {
        value(path) as? [String] ?? []
    }
}
