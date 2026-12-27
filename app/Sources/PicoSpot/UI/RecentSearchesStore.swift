import Foundation

/// A recently opened or played item from Search, matching Spotify's Recent Searches list.
enum RecentSearchItem: Codable, Sendable, Equatable {
    case track(SpotifyTrack)
    case artist(SpotifyArtist)
    case album(SpotifyAlbum)
    case playlist(SpotifyPlaylist)

    var deduplicationKey: String {
        switch self {
        case .track(let track):
            return "track:\(track.uri.isEmpty ? (track.id ?? track.name) : track.uri)"
        case .artist(let artist):
            return "artist:\(artist.spotifyURI ?? artist.id ?? artist.name)"
        case .album(let album):
            return "album:\(album.spotifyURI ?? album.id ?? album.name)"
        case .playlist(let playlist):
            return "playlist:\(playlist.spotifyURI)"
        }
    }
}

/// Lightweight, disk-backed store for recent search selections (capped at 10 items).
@MainActor
final class RecentSearchesStore {
    static let defaultLimit = 10

    private let fileURL: URL?
    private let maxItems: Int
    private(set) var items: [RecentSearchItem] = []

    init(fileURL: URL? = RecentSearchesStore.defaultFileURL(), maxItems: Int = defaultLimit) {
        self.fileURL = fileURL
        self.maxItems = max(1, maxItems)
        self.items = Self.load(from: fileURL)
    }

    static func defaultFileURL() -> URL? {
        guard let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            return nil
        }
        return appSupport
            .appendingPathComponent("PicoSpot", isDirectory: true)
            .appendingPathComponent("recent_searches.json")
    }

    func record(_ item: RecentSearchItem) {
        let key = item.deduplicationKey
        items.removeAll { $0.deduplicationKey == key }
        items.insert(item, at: 0)
        if items.count > maxItems {
            items.removeLast(items.count - maxItems)
        }
        save()
    }

    func remove(_ item: RecentSearchItem) {
        let key = item.deduplicationKey
        let before = items.count
        items.removeAll { $0.deduplicationKey == key }
        if items.count != before {
            save()
        }
    }

    func removeAll() {
        guard !items.isEmpty else { return }
        items.removeAll()
        save()
    }

    private static func load(from url: URL?) -> [RecentSearchItem] {
        guard let url, let data = try? Data(contentsOf: url) else { return [] }
        return (try? JSONDecoder().decode([RecentSearchItem].self, from: data)) ?? []
    }

    private func save() {
        guard let fileURL else { return }
        let directory = fileURL.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard let data = try? JSONEncoder().encode(items) else { return }
        try? data.write(to: fileURL, options: .atomic)
    }
}
