import Foundation

private func spotifyID(kind: String, id: String?, uri: String?) -> String? {
    if let id, !id.isEmpty { return id }
    let prefix = "spotify:\(kind):"
    guard let uri, uri.hasPrefix(prefix) else { return nil }
    let suffix = uri.dropFirst(prefix.count)
    return suffix.isEmpty ? nil : String(suffix)
}

private func openSpotifyURL(kind: String, id: String?, uri: String?) -> URL? {
    guard let value = spotifyID(kind: kind, id: id, uri: uri),
          value.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") })
    else { return nil }
    return URL(string: "https://open.spotify.com/\(kind)/\(value)")
}

struct SpotifyImage: Codable, Sendable, Equatable {
    let url: String
    let width: Int?
    let height: Int?
}

struct SpotifyArtist: Codable, Sendable, Equatable {
    let id: String?
    let uri: String?
    let name: String
    let images: [SpotifyImage]?

    init(id: String?, uri: String?, name: String, images: [SpotifyImage]?) {
        self.id = id
        self.uri = uri
        self.name = name
        self.images = images
    }

    enum CodingKeys: String, CodingKey {
        case id
        case uri
        case name
        case images
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id)
        self.uri = try container.decodeIfPresent(String.self, forKey: .uri)
        self.name = try container.decode(String.self, forKey: .name)
        self.images = try container.decodeIfPresent([SpotifyImage?].self, forKey: .images)?.compactMap { $0 }
    }

    var spotifyURI: String? {
        if let uri { return uri }
        if let id { return "spotify:artist:\(id)" }
        return nil
    }

    var spotifyWebURL: URL? {
        openSpotifyURL(kind: "artist", id: id, uri: spotifyURI)
    }

    var displayImageURL: URL? {
        Self.smallestAdequateImageURL(from: images, preferredWidth: 64)
    }

    static func smallestAdequateImageURL(from images: [SpotifyImage?]?, preferredWidth: Int) -> URL? {
        let available = (images ?? []).compactMap { $0 }
        guard !available.isEmpty else { return nil }
        // Choose the smallest image whose width is at least preferredWidth;
        // otherwise use the smallest available image. Never fetch 640px assets
        // just to draw a 36pt row.
        let adequate = available
            .filter { ($0.width ?? preferredWidth) >= preferredWidth }
            .min { lhs, rhs in
                (lhs.width ?? Int.max) < (rhs.width ?? Int.max)
            }
        let chosen = adequate ?? available.min { lhs, rhs in
            (lhs.width ?? Int.max) < (rhs.width ?? Int.max)
        }
        return chosen.flatMap { URL(string: $0.url) }
    }
}

struct SpotifyAlbum: Codable, Sendable, Equatable {
    let id: String?
    let uri: String?
    let name: String
    let artists: [SpotifyArtist]?
    let images: [SpotifyImage]?
    let releaseDate: String?
    let albumType: String?

    enum CodingKeys: String, CodingKey {
        case id
        case uri
        case name
        case artists
        case images
        case releaseDate = "release_date"
        case albumType = "album_type"
    }

    init(id: String?,
         uri: String?,
         name: String,
         artists: [SpotifyArtist]?,
         images: [SpotifyImage]?,
         releaseDate: String? = nil,
         albumType: String? = nil) {
        self.id = id
        self.uri = uri
        self.name = name
        self.artists = artists
        self.images = images
        self.releaseDate = releaseDate
        self.albumType = albumType
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id)
        self.uri = try container.decodeIfPresent(String.self, forKey: .uri)
        self.name = try container.decode(String.self, forKey: .name)
        self.artists = try container.decodeIfPresent([SpotifyArtist].self, forKey: .artists)
        self.images = try container.decodeIfPresent([SpotifyImage?].self, forKey: .images)?.compactMap { $0 }
        self.releaseDate = try container.decodeIfPresent(String.self, forKey: .releaseDate)
        self.albumType = try container.decodeIfPresent(String.self, forKey: .albumType)
    }

    var releaseYearAndType: String {
        let year = releaseDate?.prefix(4).description ?? ""
        let trimmedType = albumType?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let type = trimmedType.isEmpty ? "Album" : trimmedType.capitalized
        if year.isEmpty { return type }
        return "\(year) · \(type)"
    }

    var spotifyURI: String? {
        if let uri { return uri }
        if let id { return "spotify:album:\(id)" }
        return nil
    }

    var albumIDFromURI: String? {
        let prefix = "spotify:album:"
        guard let uri, uri.hasPrefix(prefix) else { return nil }
        let suffix = uri.dropFirst(prefix.count)
        return suffix.isEmpty ? nil : String(suffix)
    }

    var artistNames: String {
        (artists ?? []).map(\.name).joined(separator: ", ")
    }

    var spotifyWebURL: URL? {
        openSpotifyURL(kind: "album", id: id, uri: spotifyURI)
    }

    var displayImageURL: URL? {
        SpotifyArtist.smallestAdequateImageURL(from: images, preferredWidth: 64)
    }
}

struct SpotifyTrack: Codable, Sendable, Equatable {
    let id: String?
    let uri: String
    let name: String
    let durationMs: Int
    let artists: [SpotifyArtist]?
    let album: SpotifyAlbum?

    enum CodingKeys: String, CodingKey {
        case id
        case uri
        case name
        case durationMs = "duration_ms"
        case artists
        case album
    }

    init(id: String?, uri: String, name: String, durationMs: Int,
         artists: [SpotifyArtist]?, album: SpotifyAlbum?) {
        self.id = id
        self.uri = uri
        self.name = name
        self.durationMs = durationMs
        self.artists = artists
        self.album = album
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decodeIfPresent(String.self, forKey: .id)
        self.uri = try container.decode(String.self, forKey: .uri)
        self.name = try container.decode(String.self, forKey: .name)
        self.durationMs = try container.decodeIfPresent(Int.self, forKey: .durationMs) ?? 0
        self.artists = try container.decodeIfPresent([SpotifyArtist].self, forKey: .artists)
        self.album = try container.decodeIfPresent(SpotifyAlbum.self, forKey: .album)
    }

    var artistNames: String {
        (artists ?? []).map(\.name).joined(separator: ", ")
    }

    var spotifyWebURL: URL? {
        openSpotifyURL(kind: "track", id: id, uri: uri)
    }

    var displayImageURL: URL? {
        album?.displayImageURL
    }

    var trackIDFromURI: String? {
        let prefix = "spotify:track:"
        guard uri.hasPrefix(prefix) else { return nil }
        return String(uri.dropFirst(prefix.count))
    }

    func withAlbum(_ album: SpotifyAlbum) -> SpotifyTrack {
        SpotifyTrack(id: id, uri: uri, name: name, durationMs: durationMs, artists: artists, album: album)
    }
}

struct SpotifyRecentlyPlayedItem: Codable, Sendable, Equatable {
    let track: SpotifyTrack?
    let playedAt: String?

    enum CodingKeys: String, CodingKey {
        case track
        case playedAt = "played_at"
    }
}

typealias SpotifyRecentlyPlayedResponse = CursorPaging<SpotifyRecentlyPlayedItem>

struct SpotifyContext: Codable, Sendable, Equatable {
    let type: String?
    let uri: String?
}

struct SpotifyPlayHistoryItem: Codable, Sendable, Equatable {
    let track: SpotifyTrack?
    let playedAt: String?
    let context: SpotifyContext?

    enum CodingKeys: String, CodingKey {
        case track, context
        case playedAt = "played_at"
    }
}

struct SpotifyCursors: Codable, Sendable, Equatable {
    let before: String?
    let after: String?
}

struct CursorPaging<T: Codable & Sendable>: Codable, Sendable {
    let items: [T]?
    let next: String?
    let cursors: SpotifyCursors?
    let limit: Int?

    var itemList: [T] { items ?? [] }
}

extension CursorPaging: Equatable where T: Equatable {}

extension CursorPaging {
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        items = try container.decodeIfPresent([T?].self, forKey: .items)?.compactMap { $0 }
        next = try container.decodeIfPresent(String.self, forKey: .next)
        cursors = try container.decodeIfPresent(SpotifyCursors.self, forKey: .cursors)
        limit = try container.decodeIfPresent(Int.self, forKey: .limit)
    }
}

struct SpotifyArtistTopTracksResponse: Codable, Sendable, Equatable {
    let tracks: [SpotifyTrack]
}

struct SpotifyQueueResponse: Codable, Sendable, Equatable {
    let currentlyPlaying: SpotifyTrack?
    let queue: [SpotifyTrack]

    enum CodingKeys: String, CodingKey {
        case currentlyPlaying = "currently_playing"
        case queue
    }
}

extension SpotifyQueueResponse {
    // Episodes can have all required SpotifyTrack fields, including name and URI.
    private struct QueueItem: Decodable {
        let track: SpotifyTrack?

        private enum CodingKeys: CodingKey { case type }

        init(from decoder: Decoder) {
            let fields = try? decoder.container(keyedBy: CodingKeys.self)
            let type = try? fields?.decode(String.self, forKey: .type)
            guard type == nil || type == "track",
                  let item = try? SpotifyTrack(from: decoder),
                  item.trackIDFromURI != nil || item.uri.hasPrefix("spotify:local:") else {
                track = nil
                return
            }
            track = item
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        currentlyPlaying = try container.decodeIfPresent(QueueItem.self, forKey: .currentlyPlaying)?.track
        queue = try container.decodeIfPresent([QueueItem].self, forKey: .queue)?.compactMap(\.track) ?? []
    }
}

struct SpotifyDevice: Codable, Sendable, Equatable {
    let id: String?
    let isActive: Bool
    let isPrivateSession: Bool?
    let isRestricted: Bool?
    let name: String
    let type: String
    let volumePercent: Int?

    enum CodingKeys: String, CodingKey {
        case id, name, type
        case isActive = "is_active"
        case isPrivateSession = "is_private_session"
        case isRestricted = "is_restricted"
        case volumePercent = "volume_percent"
    }
}

struct SpotifyDevicesResponse: Codable, Sendable, Equatable {
    let devices: [SpotifyDevice]
}

struct SpotifyTransferPlaybackRequest: Codable, Sendable, Equatable {
    let deviceIDs: [String]
    let play: Bool

    enum CodingKeys: String, CodingKey {
        case deviceIDs = "device_ids"
        case play
    }
}

struct SpotifyPlaylistTracksRef: Codable, Sendable, Equatable {
    let total: Int?
}

struct SpotifyPlaylist: Codable, Sendable, Equatable {
    let id: String
    let name: String
    let uri: String?
    let images: [SpotifyImage]?
    let tracks: SpotifyPlaylistTracksRef?

    enum CodingKeys: String, CodingKey {
        case id
        case name
        case uri
        case images
        case tracks
        case items
    }

    init(id: String, name: String, uri: String?, images: [SpotifyImage]?, tracks: SpotifyPlaylistTracksRef?) {
        self.id = id
        self.name = name
        self.uri = uri
        self.images = images
        self.tracks = tracks
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let id = try container.decodeIfPresent(String.self, forKey: .id)
        self.uri = try container.decodeIfPresent(String.self, forKey: .uri)
        guard let playlistID = spotifyID(kind: "playlist", id: id, uri: uri) else {
            throw DecodingError.dataCorruptedError(forKey: .id, in: container, debugDescription: "Missing playlist ID")
        }
        self.id = playlistID
        self.name = try container.decode(String.self, forKey: .name)
        self.images = try container.decodeIfPresent([SpotifyImage?].self, forKey: .images)?.compactMap { $0 }
        // 2026 Spotify Web API renamed `tracks` -> `items` on playlist objects.
        // Fall back to legacy `tracks` when `items` is absent/null or lacks `total`.
        let items = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .items)
        let legacyTracks = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .tracks)
        if let items, items.total != nil {
            self.tracks = items
        } else {
            self.tracks = legacyTracks ?? items
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encodeIfPresent(uri, forKey: .uri)
        try container.encodeIfPresent(images, forKey: .images)
        try container.encodeIfPresent(tracks, forKey: .tracks)
    }

    var spotifyWebURL: URL? {
        openSpotifyURL(kind: "playlist", id: id, uri: spotifyURI)
    }

    var displayImageURL: URL? {
        SpotifyArtist.smallestAdequateImageURL(from: images, preferredWidth: 64)
    }

    var spotifyURI: String {
        uri ?? "spotify:playlist:\(id)"
    }
}

struct Paging<T: Codable & Sendable>: Codable, Sendable {
    let items: [T]?
    let next: String?
    let total: Int?
    /// Number of entries in the raw `items` array before null entries were compacted.
    let rawItemCount: Int

    var itemList: [T] { items ?? [] }

    enum CodingKeys: String, CodingKey {
        case items
        case next
        case total
    }

    init(items: [T]?, next: String?, total: Int?, rawItemCount: Int? = nil) {
        self.items = items
        self.next = next
        self.total = total
        self.rawItemCount = rawItemCount ?? items?.count ?? 0
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Spotify occasionally returns `null` entries inside `items` (e.g.
        // unavailable playlists or tracks). Decode as `[T?]` and compact so
        // one null entry never breaks the whole page.
        if let rawItems = try container.decodeIfPresent([T?].self, forKey: .items) {
            self.items = rawItems.compactMap { $0 }
            self.rawItemCount = rawItems.count
        } else {
            self.items = nil
            self.rawItemCount = 0
        }
        self.next = try container.decodeIfPresent(String.self, forKey: .next)
        self.total = try container.decodeIfPresent(Int.self, forKey: .total)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(items, forKey: .items)
        try container.encodeIfPresent(next, forKey: .next)
        try container.encodeIfPresent(total, forKey: .total)
    }
}

/// The `best_match` object returned by Spotify search (`best_match=true`).
///
/// Decodes Spotify's documented `best_match.items[0]` array payload first and
/// retains compatibility with the `{ "type": ..., "item": ... }` wrapper format.
enum SpotifyBestMatch: Codable, Sendable, Equatable {
    case track(SpotifyTrack)
    case artist(SpotifyArtist)
    case album(SpotifyAlbum)
    case playlist(SpotifyPlaylist)

    private enum CodingKeys: String, CodingKey {
        case items
        case type
        case item
    }

    private struct TypeProbe: Decodable {
        let type: String
    }

    private struct TypedItem: Decodable {
        let value: SpotifyBestMatch?

        init(from decoder: Decoder) throws {
            let single = try decoder.singleValueContainer()
            if single.decodeNil() {
                value = nil
                return
            }
            let probe = try single.decode(TypeProbe.self)
            switch probe.type {
            case "track":
                value = .track(try single.decode(SpotifyTrack.self))
            case "artist":
                value = .artist(try single.decode(SpotifyArtist.self))
            case "album":
                value = .album(try single.decode(SpotifyAlbum.self))
            case "playlist":
                value = .playlist(try single.decode(SpotifyPlaylist.self))
            default:
                throw DecodingError.dataCorruptedError(
                    in: single,
                    debugDescription: "Unknown best_match type: \(probe.type)"
                )
            }
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if container.contains(.items) {
            let entries = try container.decode([TypedItem].self, forKey: .items)
            guard let first = entries.compactMap(\.value).first else {
                throw DecodingError.dataCorruptedError(
                    forKey: .items,
                    in: container,
                    debugDescription: "Empty best_match.items array"
                )
            }
            self = first
            return
        }

        let type = try container.decode(String.self, forKey: .type)
        switch type {
        case "track":
            self = .track(try container.decode(SpotifyTrack.self, forKey: .item))
        case "artist":
            self = .artist(try container.decode(SpotifyArtist.self, forKey: .item))
        case "album":
            self = .album(try container.decode(SpotifyAlbum.self, forKey: .item))
        case "playlist":
            self = .playlist(try container.decode(SpotifyPlaylist.self, forKey: .item))
        default:
            throw DecodingError.dataCorruptedError(
                forKey: .type,
                in: container,
                debugDescription: "Unknown best_match type: \(type)"
            )
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .track(let item):
            try container.encode("track", forKey: .type)
            try container.encode(item, forKey: .item)
        case .artist(let item):
            try container.encode("artist", forKey: .type)
            try container.encode(item, forKey: .item)
        case .album(let item):
            try container.encode("album", forKey: .type)
            try container.encode(item, forKey: .item)
        case .playlist(let item):
            try container.encode("playlist", forKey: .type)
            try container.encode(item, forKey: .item)
        }
    }
}

struct SpotifySearchResponse: Codable, Sendable {
    let tracks: Paging<SpotifyTrack>?
    let albums: Paging<SpotifyAlbum>?
    let artists: Paging<SpotifyArtist>?
    let playlists: Paging<SpotifyPlaylist>?
    let bestMatch: SpotifyBestMatch?

    enum CodingKeys: String, CodingKey {
        case tracks
        case albums
        case artists
        case playlists
        case bestMatch = "best_match"
    }

    init(tracks: Paging<SpotifyTrack>? = nil,
         albums: Paging<SpotifyAlbum>? = nil,
         artists: Paging<SpotifyArtist>? = nil,
         playlists: Paging<SpotifyPlaylist>? = nil,
         bestMatch: SpotifyBestMatch? = nil) {
        self.tracks = tracks
        self.albums = albums
        self.artists = artists
        self.playlists = playlists
        self.bestMatch = bestMatch
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        tracks = try container.decodeIfPresent(Paging<SpotifyTrack>.self, forKey: .tracks)
        albums = try container.decodeIfPresent(Paging<SpotifyAlbum>.self, forKey: .albums)
        artists = try container.decodeIfPresent(Paging<SpotifyArtist>.self, forKey: .artists)
        playlists = try container.decodeIfPresent(Paging<SpotifyPlaylist>.self, forKey: .playlists)
        // Unrecognized or malformed `best_match` payloads must never fail the
        // whole search response; degrade gracefully to nil.
        if let decoded = try? container.decodeIfPresent(SpotifyBestMatch.self, forKey: .bestMatch) {
            bestMatch = decoded
        } else {
            bestMatch = nil
        }
    }

    var trackItems: [SpotifyTrack] { tracks?.itemList ?? [] }
    var albumItems: [SpotifyAlbum] { albums?.itemList ?? [] }
    var artistItems: [SpotifyArtist] { artists?.itemList ?? [] }
    var playlistItems: [SpotifyPlaylist] { playlists?.itemList ?? [] }
}

struct SpotifyPlaylistTrackItem: Codable, Sendable {
    let track: SpotifyTrack?

    enum CodingKeys: String, CodingKey {
        case track
        case item
    }

    init(track: SpotifyTrack?) {
        self.track = track
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let t = try container.decodeIfPresent(SpotifyTrack.self, forKey: .track) {
            self.track = t
        } else {
            self.track = try container.decodeIfPresent(SpotifyTrack.self, forKey: .item)
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(track, forKey: .track)
    }
}

struct SpotifySavedTrack: Codable, Sendable {
    let addedAt: String?
    let track: SpotifyTrack?

    enum CodingKeys: String, CodingKey {
        case addedAt = "added_at"
        case track
    }
}

struct SpotifySavedAlbum: Codable, Sendable {
    let addedAt: String?
    let album: SpotifyAlbum?

    enum CodingKeys: String, CodingKey {
        case addedAt = "added_at"
        case album
    }
}

struct SpotifyUserProfile: Codable, Sendable, Equatable {
    let id: String
    let uri: String?

    /// Native Spotify Connect context URI for the user's full Liked Songs collection.
    var likedSongsCollectionURI: String? {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        return "spotify:user:\(trimmed):collection"
    }
}

struct SpotifyPlaybackOffset: Codable, Sendable, Equatable {
    let uri: String?
    let position: Int?

    init(uri: String? = nil, position: Int? = nil) {
        self.uri = uri
        self.position = position
    }
}

struct SpotifyPlaybackRequest: Codable, Sendable {
    let contextURI: String?
    let uris: [String]?
    let offset: SpotifyPlaybackOffset?

    enum CodingKeys: String, CodingKey {
        case contextURI = "context_uri"
        case uris
        case offset
    }
}
