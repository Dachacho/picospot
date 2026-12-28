import Foundation

/// Pure, Foundation-only search state helpers: LRU session cache, ranking,
/// pagination merging, row building, and VoiceOver announcement formatting.
struct SearchStore {
    static let defaultCacheLimit = 16

    let cacheLimit: Int
    private var cache: [String: SearchSessionResult] = [:]
    private var cacheOrder: [String] = []

    init(cacheLimit: Int = defaultCacheLimit) {
        self.cacheLimit = max(1, cacheLimit)
    }

    var cacheCount: Int { cache.count }

    mutating func cachedResult(for query: String) -> SearchSessionResult? {
        let key = Self.normalizedKey(query)
        guard let result = cache[key] else { return nil }
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        return result
    }

    mutating func store(_ result: SearchSessionResult, for query: String) {
        let key = Self.normalizedKey(query)
        cache[key] = result
        cacheOrder.removeAll { $0 == key }
        cacheOrder.append(key)
        while cacheOrder.count > cacheLimit {
            let evicted = cacheOrder.removeFirst()
            cache.removeValue(forKey: evicted)
        }
    }

    mutating func clearCache() {
        cache.removeAll()
        cacheOrder.removeAll()
    }

    // MARK: Normalization & Ranking

    static func normalizedKey(_ query: String) -> String {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    static func matchScore(name: String, normalizedQuery: String) -> Int {
        guard !normalizedQuery.isEmpty else { return 0 }
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedName == normalizedQuery { return 3 }
        if normalizedName.hasPrefix(normalizedQuery) { return 2 }
        if normalizedName.contains(normalizedQuery) { return 1 }
        return 0
    }

    static func trackMatchScore(track: SpotifyTrack, normalizedQuery: String) -> Int {
        let base = matchScore(name: track.name, normalizedQuery: normalizedQuery)
        let tokens = normalizedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 2 else { return base }
        let trackLower = track.name.lowercased()
        let artistLower = track.artistNames.lowercased()
        guard !artistLower.isEmpty else { return base }
        let combined = "\(artistLower) \(trackLower)"
        let hasTrackOnlyToken = tokens.contains { trackLower.contains($0) && !artistLower.contains($0) }
        let hasArtistOnlyToken = tokens.contains { artistLower.contains($0) && !trackLower.contains($0) }
        if hasTrackOnlyToken && hasArtistOnlyToken && tokens.allSatisfy({ combined.contains($0) }) {
            return max(base, 4)
        }
        return base
    }

    static func pickTopResult(
        tracks: [SpotifyTrack],
        artists: [SpotifyArtist],
        albums: [SpotifyAlbum],
        normalizedQuery: String
    ) -> SearchTopResult? {
        // Equal scores use Spotify-like priority: matching names prefer
        // Artist > Album > Track; all-zero fallback prefers Track > Artist > Album.
        // Combined "artist + song" queries score 4 so the matching track wins.
        var best: (score: Int, priority: Int, result: SearchTopResult)?
        func consider(score: Int, matchPriority: Int, missPriority: Int, result: SearchTopResult) {
            let priority = score >= 1 ? matchPriority : missPriority
            if let current = best {
                if score > current.score || (score == current.score && priority > current.priority) {
                    best = (score, priority, result)
                }
            } else {
                best = (score, priority, result)
            }
        }
        if let track = tracks.first {
            consider(
                score: trackMatchScore(track: track, normalizedQuery: normalizedQuery),
                matchPriority: 1,
                missPriority: 3,
                result: .track(track)
            )
        }
        if let artist = artists.first {
            consider(
                score: matchScore(name: artist.name, normalizedQuery: normalizedQuery),
                matchPriority: 3,
                missPriority: 2,
                result: .artist(artist)
            )
        }
        if let album = albums.first {
            consider(
                score: matchScore(name: album.name, normalizedQuery: normalizedQuery),
                matchPriority: 2,
                missPriority: 1,
                result: .album(album)
            )
        }
        return best?.result
    }

    // MARK: Session & Pagination

    static func makeSessionResult(from response: SpotifySearchResponse, query: String) -> SearchSessionResult {
        SearchSessionResult(
            query: query,
            bestMatch: response.bestMatch,
            tracks: response.trackItems,
            tracksNextOffset: pageNextOffset(response.tracks, offset: 0),
            artists: response.artistItems,
            artistsNextOffset: pageNextOffset(response.artists, offset: 0),
            albums: response.albumItems,
            albumsNextOffset: pageNextOffset(response.albums, offset: 0),
            playlists: response.playlistItems,
            playlistsNextOffset: pageNextOffset(response.playlists, offset: 0)
        )
    }

    static func nextOffset(in result: SearchSessionResult, for filter: SearchFilter) -> Int? {
        switch filter {
        case .all: return nil
        case .songs: return result.tracksNextOffset
        case .artists: return result.artistsNextOffset
        case .albums: return result.albumsNextOffset
        case .playlists: return result.playlistsNextOffset
        }
    }

    static func mergePage(
        _ page: SpotifySearchResponse,
        into current: inout SearchSessionResult,
        filter: SearchFilter,
        offset: Int
    ) {
        switch filter {
        case .songs:
            mergeCategory(
                page.tracks,
                into: &current.tracks,
                nextOffset: &current.tracksNextOffset,
                offset: offset,
                matches: PopoverIdentity.matches
            )
        case .artists:
            mergeCategory(
                page.artists,
                into: &current.artists,
                nextOffset: &current.artistsNextOffset,
                offset: offset,
                matches: PopoverIdentity.matches
            )
        case .albums:
            mergeCategory(
                page.albums,
                into: &current.albums,
                nextOffset: &current.albumsNextOffset,
                offset: offset,
                matches: PopoverIdentity.matches
            )
        case .playlists:
            mergeCategory(
                page.playlists,
                into: &current.playlists,
                nextOffset: &current.playlistsNextOffset,
                offset: offset,
                matches: PopoverIdentity.matches
            )
        case .all:
            break
        }
    }

    private static func pageNextOffset<T>(_ page: Paging<T>?, offset: Int) -> Int? {
        PaginatedList<T>.nextOffset(
            offset: offset,
            rawItemCount: page?.rawItemCount ?? 0,
            hasNext: page?.next != nil
        )
    }

    private static func appendUnique<T>(
        _ incoming: [T],
        into target: inout [T],
        matches: (T, T) -> Bool
    ) {
        for item in incoming where !target.contains(where: { matches($0, item) }) {
            target.append(item)
        }
    }

    private static func mergeCategory<T>(
        _ page: Paging<T>?,
        into target: inout [T],
        nextOffset: inout Int?,
        offset: Int,
        matches: (T, T) -> Bool
    ) {
        appendUnique(page?.itemList ?? [], into: &target, matches: matches)
        nextOffset = pageNextOffset(page, offset: offset)
    }

    // MARK: Row Building & Announcements

    static func buildSearchRows(_ result: SearchSessionResult, filter: SearchFilter) -> [PopoverRow] {
        switch filter {
        case .songs:
            return result.tracks.map { .track($0, contextURI: nil) }
        case .artists:
            return result.artists.map { .artist($0) }
        case .albums:
            return result.albums.map { .album($0) }
        case .playlists:
            return result.playlists.map { .playlist($0) }
        case .all:
            break
        }

        let normalizedQuery = normalizedKey(result.query)
        let tracks = result.tracks
        let artists = result.artists
        let albums = result.albums
        let playlists = result.playlists

        let usedBestMatch = result.bestMatch != nil
        let top: SearchTopResult?
        if let bestMatch = result.bestMatch {
            switch bestMatch {
            case .track(let track):
                top = .track(track)
            case .artist(let artist):
                top = .artist(artist)
            case .album(let album):
                top = .album(album)
            case .playlist(let playlist):
                top = .playlist(playlist)
            }
        } else {
            top = pickTopResult(
                tracks: tracks,
                artists: artists,
                albums: albums,
                normalizedQuery: normalizedQuery
            )
        }

        var remainingTracks = tracks
        var remainingArtists = artists
        var remainingAlbums = albums
        var remainingPlaylists = playlists
        if let top {
            switch top {
            case .track(let topTrack):
                if usedBestMatch {
                    remainingTracks.removeAll { PopoverIdentity.matches($0, topTrack) }
                } else if !remainingTracks.isEmpty {
                    remainingTracks.removeFirst()
                }
            case .artist(let topArtist):
                if usedBestMatch {
                    remainingArtists.removeAll { PopoverIdentity.matches($0, topArtist) }
                } else if !remainingArtists.isEmpty {
                    remainingArtists.removeFirst()
                }
            case .album(let topAlbum):
                if usedBestMatch {
                    remainingAlbums.removeAll { PopoverIdentity.matches($0, topAlbum) }
                } else if !remainingAlbums.isEmpty {
                    remainingAlbums.removeFirst()
                }
            case .playlist(let topPlaylist):
                remainingPlaylists.removeAll { PopoverIdentity.matches($0, topPlaylist) }
            }
        }

        var newRows: [PopoverRow] = []
        if let top {
            newRows.append(.header("Top Result"))
            newRows.append(.topResult(top))
        }
        let songRows = remainingTracks.prefix(5)
        if !songRows.isEmpty {
            let hasMore = remainingTracks.count > 5 || result.tracksNextOffset != nil
            newRows.append(.header("Songs", action: hasMore ? .seeAll(.songs) : nil))
            newRows.append(contentsOf: songRows.map { .track($0, contextURI: nil) })
        }
        let artistRows = remainingArtists.prefix(3)
        if !artistRows.isEmpty {
            let hasMore = remainingArtists.count > 3 || result.artistsNextOffset != nil
            newRows.append(.header("Artists", action: hasMore ? .seeAll(.artists) : nil))
            newRows.append(contentsOf: artistRows.map { .artist($0) })
        }
        let albumRows = remainingAlbums.prefix(4)
        if !albumRows.isEmpty {
            let hasMore = remainingAlbums.count > 4 || result.albumsNextOffset != nil
            newRows.append(.header("Albums", action: hasMore ? .seeAll(.albums) : nil))
            newRows.append(contentsOf: albumRows.map { .album($0) })
        }
        let playlistRows = remainingPlaylists.prefix(4)
        if !playlistRows.isEmpty {
            let hasMore = remainingPlaylists.count > 4 || result.playlistsNextOffset != nil
            newRows.append(.header("Playlists", action: hasMore ? .seeAll(.playlists) : nil))
            newRows.append(contentsOf: playlistRows.map { .playlist($0) })
        }
        return newRows
    }

    static func buildRecentSearchRows(from items: [RecentSearchItem]) -> [PopoverRow] {
        guard !items.isEmpty else { return [] }
        return [.header("Recent searches", action: .clearRecents)] + items.map { .recent($0) }
    }

    static func searchResultAnnouncement(rows: [PopoverRow], query: String) -> String {
        let resultCount = rows.reduce(into: 0) { count, row in
            if case .header = row { return }
            count += 1
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if resultCount == 0 {
            return "No results for \(trimmedQuery)"
        } else if resultCount == 1 {
            return "1 result for \(trimmedQuery)"
        } else {
            return "\(resultCount) results for \(trimmedQuery)"
        }
    }
}
