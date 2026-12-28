import Foundation

struct PaginatedList<Item> {
    var items: [Item] = []
    var nextOffset: Int? = 0
    var loaded = false
    var loading = false

    var hasMore: Bool { nextOffset != nil }

    mutating func reset() {
        items = []
        nextOffset = 0
        loaded = false
        loading = false
    }

    mutating func beginLoad(reset: Bool) -> Int? {
        guard !loading else { return nil }
        if !reset {
            guard loaded, nextOffset != nil else { return nil }
        }
        let offset = reset ? 0 : (nextOffset ?? 0)
        if reset {
            items = []
            nextOffset = 0
            loaded = false
        }
        loading = true
        return offset
    }

    mutating func beginNextPage() -> Int? {
        guard !loading, let offset = nextOffset else { return nil }
        loading = true
        return offset
    }

    mutating func finishPage(items incoming: [Item], rawItemCount: Int, hasNext: Bool, offset: Int, reset: Bool) {
        if reset {
            items = incoming
        } else {
            items.append(contentsOf: incoming)
        }
        nextOffset = Self.nextOffset(offset: offset, rawItemCount: rawItemCount, hasNext: hasNext)
        loaded = true
        loading = false
    }

    static func nextOffset(offset: Int, rawItemCount: Int, hasNext: Bool) -> Int? {
        (!hasNext || rawItemCount == 0) ? nil : offset + rawItemCount
    }
}

extension PaginatedList: Sendable where Item: Sendable {}

enum PopoverBannerStyle { case info, error }

enum PopoverHeaderAction {
    case seeAll(SearchFilter)
    case clearRecents
}

enum PopoverRow {
    case header(String, action: PopoverHeaderAction? = nil)
    case back(String)
    case likedSongs
    case topResult(SearchTopResult)
    case track(SpotifyTrack, contextURI: String?)
    case album(SpotifyAlbum)
    case artist(SpotifyArtist)
    case playlist(SpotifyPlaylist)
    case recent(RecentSearchItem)
}

enum SearchTopResult {
    case track(SpotifyTrack)
    case artist(SpotifyArtist)
    case album(SpotifyAlbum)
    case playlist(SpotifyPlaylist)

    var recentItem: RecentSearchItem {
        switch self {
        case .track(let track): return .track(track)
        case .artist(let artist): return .artist(artist)
        case .album(let album): return .album(album)
        case .playlist(let playlist): return .playlist(playlist)
        }
    }
}

struct SearchSessionResult {
    let query: String
    let bestMatch: SpotifyBestMatch?
    var tracks: [SpotifyTrack]
    var tracksNextOffset: Int?
    var artists: [SpotifyArtist]
    var artistsNextOffset: Int?
    var albums: [SpotifyAlbum]
    var albumsNextOffset: Int?
    var playlists: [SpotifyPlaylist]
    var playlistsNextOffset: Int?
}

struct ReturnSearchState {
    let query: String
    let filter: SearchFilter
    let result: SearchSessionResult?
    let rows: [PopoverRow]
    let selection: Int
}

struct BannerNotice {
    let message: String
    let style: PopoverBannerStyle
    let actionTitle: String?
    let action: (() -> Void)?
}

struct AlbumDetail {
    let album: SpotifyAlbum
    let id: String
    var tracksPage = PaginatedList<SpotifyTrack>()
}

struct ArtistDetail {
    let instance = UUID()
    let artist: SpotifyArtist
    let id: String
    var tracks: [SpotifyTrack] = []
    var albumsPage = PaginatedList<SpotifyAlbum>()
    var loading = false
    var loaded = false
}

struct PlaylistDetail {
    let instance = UUID()
    let playlist: SpotifyPlaylist
    var tracksPage = PaginatedList<SpotifyTrack>()
}

enum PopoverIdentity {
    static func hasIdentity(id: String?, uri: String?) -> Bool {
        let hasID = !(id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasURI = !(uri?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasID || hasURI
    }

    static func matches(_ lhs: SpotifyTrack, _ rhs: SpotifyTrack) -> Bool {
        if !lhs.uri.isEmpty, lhs.uri == rhs.uri { return true }
        if let lhsID = lhs.id, let rhsID = rhs.id, !lhsID.isEmpty, lhsID == rhsID { return true }
        return false
    }

    static func matches(_ lhs: SpotifyArtist, _ rhs: SpotifyArtist) -> Bool {
        if let lhsURI = lhs.spotifyURI, let rhsURI = rhs.spotifyURI, !lhsURI.isEmpty, lhsURI == rhsURI { return true }
        if let lhsID = lhs.id, let rhsID = rhs.id, !lhsID.isEmpty, lhsID == rhsID { return true }
        return false
    }

    static func matches(_ lhs: SpotifyAlbum, _ rhs: SpotifyAlbum) -> Bool {
        if let lhsURI = lhs.spotifyURI, let rhsURI = rhs.spotifyURI, !lhsURI.isEmpty, lhsURI == rhsURI { return true }
        if let lhsID = lhs.id, let rhsID = rhs.id, !lhsID.isEmpty, lhsID == rhsID { return true }
        return false
    }

    static func matches(_ lhs: SpotifyPlaylist, _ rhs: SpotifyPlaylist) -> Bool {
        if !lhs.id.isEmpty, lhs.id == rhs.id { return true }
        if !lhs.spotifyURI.isEmpty, lhs.spotifyURI == rhs.spotifyURI { return true }
        return false
    }
}
