import Darwin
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
        try save([key: value])
    }

    /// Persists multiple keys in a single atomic write.
    func save(_ updates: [Key: String]) throws {
        var dict = loadAll()
        for (key, value) in updates {
            dict[key.rawValue] = value
        }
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
        let fm = FileManager.default
        let dir = fileURL.deletingLastPathComponent()
        try fm.createDirectory(
            at: dir,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        // Tighten permissions even when the directory already existed with a
        // wider mode before creating any credential file inside it.
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)

        let data = try JSONEncoder().encode(dict)
        let tmpPath = dir
            .appendingPathComponent(".\(fileURL.lastPathComponent).\(UUID().uuidString).tmp")
            .path
        let fd = open(tmpPath, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard fd >= 0 else {
            throw KeychainError.storageError("open failed: errno \(errno)")
        }

        var fdClosed = false
        var renamed = false
        defer {
            if !fdClosed {
                _ = Darwin.close(fd)
            }
            if !renamed {
                _ = unlink(tmpPath)
            }
        }

        try data.withUnsafeBytes { rawBuffer in
            guard rawBuffer.count > 0, let base = rawBuffer.baseAddress else { return }
            var offset = 0
            while offset < rawBuffer.count {
                let written = Darwin.write(fd, base.advanced(by: offset), rawBuffer.count - offset)
                if written < 0 {
                    if errno == EINTR { continue }
                    throw KeychainError.storageError("write failed: errno \(errno)")
                }
                offset += written
            }
        }

        if fsync(fd) != 0 {
            throw KeychainError.storageError("fsync failed: errno \(errno)")
        }
        if Darwin.close(fd) != 0 {
            throw KeychainError.storageError("close failed: errno \(errno)")
        }
        fdClosed = true
        if rename(tmpPath, fileURL.path) != 0 {
            throw KeychainError.storageError("rename failed: errno \(errno)")
        }
        renamed = true
    }
}
