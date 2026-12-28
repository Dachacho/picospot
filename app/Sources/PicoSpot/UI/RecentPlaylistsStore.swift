import Foundation

/// A recently played playlist persisted locally so playlists played in PicoSpot
/// (including unfollowed playlists found via Search) survive app restarts.
struct RecentPlaylistEntry: Codable, Sendable, Equatable {
    let playlist: SpotifyPlaylist
    let lastUsedAt: Date
}

/// Lightweight, disk-backed store for recently played playlists (capped at 10 items).
@MainActor
final class RecentPlaylistsStore {
    static let defaultLimit = 10

    private let fileURL: URL?
    private let maxItems: Int
    private(set) var entries: [RecentPlaylistEntry] = []

    init(fileURL: URL? = RecentPlaylistsStore.defaultFileURL(), maxItems: Int = defaultLimit) {
        self.fileURL = fileURL
        self.maxItems = max(1, maxItems)
        self.entries = Self.load(from: fileURL)
    }

    static func defaultFileURL() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupport
            .appendingPathComponent("PicoSpot", isDirectory: true)
            .appendingPathComponent("recent_playlists.json")
    }

    var playlists: [SpotifyPlaylist] {
        entries.map(\.playlist)
    }

    func record(_ playlist: SpotifyPlaylist, at date: Date = Date()) {
        entries.removeAll { Self.matches($0.playlist, playlist) }
        entries.insert(RecentPlaylistEntry(playlist: playlist, lastUsedAt: date), at: 0)
        if entries.count > maxItems {
            entries.removeLast(entries.count - maxItems)
        }
        save()
    }

    func removeAll() {
        guard !entries.isEmpty else { return }
        entries.removeAll()
        save()
    }

    private static func matches(_ lhs: SpotifyPlaylist, _ rhs: SpotifyPlaylist) -> Bool {
        lhs.id == rhs.id || lhs.spotifyURI == rhs.spotifyURI
    }

    private static func load(from url: URL?) -> [RecentPlaylistEntry] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([RecentPlaylistEntry].self, from: data)) ?? []
    }

    private func save() {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(entries) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
