import Foundation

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

    var spotifyURI: String? {
        if let uri { return uri }
        if let id { return "spotify:artist:\(id)" }
        return nil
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

    var spotifyURI: String? {
        if let uri { return uri }
        if let id { return "spotify:album:\(id)" }
        return nil
    }

    var artistNames: String {
        (artists ?? []).map(\.name).joined(separator: ", ")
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

    var displayImageURL: URL? {
        album?.displayImageURL
    }

    var trackIDFromURI: String? {
        let prefix = "spotify:track:"
        guard uri.hasPrefix(prefix) else { return nil }
        return String(uri.dropFirst(prefix.count))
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
        self.id = try container.decode(String.self, forKey: .id)
        self.name = try container.decode(String.self, forKey: .name)
        self.uri = try container.decodeIfPresent(String.self, forKey: .uri)
        self.images = try container.decodeIfPresent([SpotifyImage].self, forKey: .images)
        // 2026 Spotify Web API renamed `tracks` -> `items` on playlist objects.
        if let items = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .items) {
            self.tracks = items
        } else {
            self.tracks = try container.decodeIfPresent(SpotifyPlaylistTracksRef.self, forKey: .tracks)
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

    var itemList: [T] { items ?? [] }

    enum CodingKeys: String, CodingKey {
        case items
        case next
        case total
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // Spotify occasionally returns `null` entries inside `items` (e.g.
        // unavailable playlists or tracks). Decode as `[T?]` and compact so
        // one null entry never breaks the whole page.
        if let rawItems = try container.decodeIfPresent([T?].self, forKey: .items) {
            self.items = rawItems.compactMap { $0 }
        } else {
            self.items = nil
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

struct SpotifySearchResponse: Codable, Sendable {
    let tracks: Paging<SpotifyTrack>?
    let albums: Paging<SpotifyAlbum>?
    let artists: Paging<SpotifyArtist>?

    var trackItems: [SpotifyTrack] { tracks?.itemList ?? [] }
    var albumItems: [SpotifyAlbum] { albums?.itemList ?? [] }
    var artistItems: [SpotifyArtist] { artists?.itemList ?? [] }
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

struct SpotifyPlaybackOffset: Codable, Sendable {
    let uri: String?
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
