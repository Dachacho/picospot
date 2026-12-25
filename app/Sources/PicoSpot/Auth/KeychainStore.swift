import Foundation

enum KeychainError: LocalizedError {
    case unexpectedStatus(OSStatus)
    case storageError(String)

    var errorDescription: String? {
        switch self {
        case .unexpectedStatus(let status):
            return "Credential storage error \(status)"
        case .storageError(let detail):
            return "Credential storage error: \(detail)"
        }
    }
}

/// User-private (`0600`) credential store in `~/Library/Application Support/PicoSpot/`.
///
/// Ad-hoc signed local builds get a new CDHash on every rebuild, which causes
/// macOS Keychain to prompt for a password on every launch. Storing credentials
/// in a `0600` user-only JSON file avoids Keychain prompts completely while
/// keeping tokens private to the current macOS user.
struct KeychainStore: Sendable {
    static let defaultService = "com.picospot.app"

    enum Key: String, Sendable, CaseIterable {
        case clientID = "client_id"
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case tokenExpiresAt = "token_expires_at"
        case soloistAPIKey = "soloist_api_key"
    }

    let service: String
    let fileURL: URL

    init(service: String = KeychainStore.defaultService, directoryURL: URL? = nil) {
        self.service = service
        let dir: URL
        if let directoryURL {
            dir = directoryURL
        } else {
            let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
            dir = appSupport.appendingPathComponent("PicoSpot", isDirectory: true)
        }
        let filename = service == Self.defaultService ? "credentials.json" : "\(service).json"
        self.fileURL = dir.appendingPathComponent(filename)
    }

    func save(_ value: String, for key: Key) throws {
        var dict = loadAll()
        dict[key.rawValue] = value
        try writeAll(dict)
    }

    func read(_ key: Key) -> String? {
        loadAll()[key.rawValue]
    }

    func delete(_ key: Key) {
        var dict = loadAll()
        dict.removeValue(forKey: key.rawValue)
        if dict.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
        } else {
            try? writeAll(dict)
        }
    }

    func deleteAll() {
        try? FileManager.default.removeItem(at: fileURL)
    }

    /// Removes credentials written by the retired dual-token streaming flow.
    func purgeLegacyStreamingKeys() {
        var dict = loadAll()
        let legacyKeys = [
            "streaming_access_token",
            "streaming_refresh_token",
            "streaming_token_expires_at",
        ]
        guard legacyKeys.contains(where: { dict[$0] != nil }) else { return }
        for key in legacyKeys {
            dict.removeValue(forKey: key)
        }
        if dict.isEmpty {
            try? FileManager.default.removeItem(at: fileURL)
        } else {
            try? writeAll(dict)
        }
    }

    private func loadAll() -> [String: String] {
        guard let data = try? Data(contentsOf: fileURL),
              let dict = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return dict
    }

    private func writeAll(_ dict: [String: String]) throws {
        let dir = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONEncoder().encode(dict)
        try data.write(to: fileURL, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
    }
}
