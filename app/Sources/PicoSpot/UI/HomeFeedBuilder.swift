import Foundation

/// Pure, Foundation-only builder for the Home feed ("Jump Back In" and "Recent Albums").
enum HomeFeedBuilder {
    private static let iso8601WithFractional = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let iso8601Basic = Date.ISO8601FormatStyle(includingFractionalSeconds: false)

    static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let parsed = try? iso8601WithFractional.parse(raw) {
            return parsed
        }
        return try? iso8601Basic.parse(raw)
    }

    static func playlistID(fromURI uri: String) -> String? {
        let prefix = "spotify:playlist:"
        guard uri.hasPrefix(prefix) else { return nil }
        let suffix = uri.dropFirst(prefix.count)
        return suffix.isEmpty ? nil : String(suffix)
    }

    static func buildHomeFeed(
        from history: [SpotifyPlayHistoryItem],
        playlists: [SpotifyPlaylist],
        recentPlaylists: [RecentPlaylistEntry],
        maxRecentPlaylists: Int = 6,
        maxRecentAlbums: Int = 6
    ) -> [PopoverRow] {
        let libraryByURI = Dictionary(
            playlists.map { ($0.spotifyURI, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let libraryByID = Dictionary(
            playlists.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        struct PlaylistCandidate {
            var playlist: SpotifyPlaylist
            var timestamp: Date?
            let order: Int
        }

        var candidates: [PlaylistCandidate] = []
        var indexByURI: [String: Int] = [:]
        var indexByID: [String: Int] = [:]

        for entry in recentPlaylists {
            let resolved = libraryByURI[entry.playlist.spotifyURI]
                ?? libraryByID[entry.playlist.id]
                ?? entry.playlist
            if let idx = indexByURI[resolved.spotifyURI] ?? indexByID[resolved.id] {
                if let existing = candidates[idx].timestamp {
                    candidates[idx].timestamp = max(existing, entry.lastUsedAt)
                } else {
                    candidates[idx].timestamp = entry.lastUsedAt
                }
            } else {
                let idx = candidates.count
                candidates.append(PlaylistCandidate(playlist: resolved, timestamp: entry.lastUsedAt, order: idx))
                indexByURI[resolved.spotifyURI] = idx
                indexByID[resolved.id] = idx
            }
        }

        for item in history {
            guard item.context?.type == "playlist",
                  let uri = item.context?.uri,
                  !uri.isEmpty else { continue }
            let extractedID = playlistID(fromURI: uri)
            let playedAt = parseISO8601Date(item.playedAt)
            if let idx = indexByURI[uri] ?? extractedID.flatMap({ indexByID[$0] }) {
                if let playedAt {
                    if let existing = candidates[idx].timestamp {
                        candidates[idx].timestamp = max(existing, playedAt)
                    } else {
                        candidates[idx].timestamp = playedAt
                    }
                }
            } else if let resolved = libraryByURI[uri] ?? extractedID.flatMap({ libraryByID[$0] }) {
                let idx = candidates.count
                candidates.append(PlaylistCandidate(playlist: resolved, timestamp: playedAt, order: idx))
                indexByURI[resolved.spotifyURI] = idx
                indexByID[resolved.id] = idx
            }
        }

        candidates.sort { lhs, rhs in
            switch (lhs.timestamp, rhs.timestamp) {
            case let (l?, r?):
                if l != r { return l > r }
                return lhs.order < rhs.order
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.order < rhs.order
            }
        }

        let mergedPlaylists = candidates.prefix(maxRecentPlaylists).map(\.playlist)

        var seenAlbums = Set<String>()
        var recentAlbums: [SpotifyAlbum] = []
        for item in history {
            guard recentAlbums.count < maxRecentAlbums else { break }
            if item.context?.type == "playlist" { continue }
            guard let album = item.track?.album,
                  PopoverIdentity.hasIdentity(id: album.id, uri: album.spotifyURI),
                  !album.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let key = album.spotifyURI ?? album.id ?? album.name
            if seenAlbums.insert(key).inserted {
                recentAlbums.append(album)
            }
        }

        var built: [PopoverRow] = [.header("Jump Back In"), .likedSongs]
        built.append(contentsOf: mergedPlaylists.map { .playlist($0) })
        if !recentAlbums.isEmpty {
            built.append(.header("Recent Albums"))
            built.append(contentsOf: recentAlbums.map { .album($0) })
        }
        return built
    }
}
