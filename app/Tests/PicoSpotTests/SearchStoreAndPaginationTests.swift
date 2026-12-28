import Foundation
import Testing
@testable import PicoSpot

@Suite struct SearchStoreAndPaginationTests {
    // MARK: Fixtures

    private func makeArtist(id: String, name: String) -> SpotifyArtist {
        SpotifyArtist(id: id, uri: "spotify:artist:\(id)", name: name, images: nil)
    }

    private func makeAlbum(id: String, name: String, artists: [SpotifyArtist] = []) -> SpotifyAlbum {
        SpotifyAlbum(id: id, uri: "spotify:album:\(id)", name: name, artists: artists, images: nil)
    }

    private func makeTrack(id: String, name: String, artistName: String = "Artist") -> SpotifyTrack {
        let artist = makeArtist(id: "art-\(id)", name: artistName)
        return SpotifyTrack(
            id: id,
            uri: "spotify:track:\(id)",
            name: name,
            durationMs: 180_000,
            artists: [artist],
            album: makeAlbum(id: "alb-\(id)", name: "Album", artists: [artist])
        )
    }

    private func makePlaylist(id: String, name: String) -> SpotifyPlaylist {
        SpotifyPlaylist(id: id, name: name, uri: "spotify:playlist:\(id)", images: nil, tracks: nil)
    }

    // MARK: PaginatedList

    @Test func paginatedListInitialStateAndReset() {
        var list = PaginatedList<String>()
        #expect(list.items.isEmpty)
        #expect(list.nextOffset == 0)
        #expect(!list.loaded)
        #expect(!list.loading)
        #expect(list.hasMore)

        // Cannot load next page before initial load completes.
        #expect(list.beginLoad(reset: false) == nil)
        #expect(!list.loading)

        let firstOffset = list.beginLoad(reset: true)
        #expect(firstOffset == 0)
        #expect(list.loading)
        // Guard while already loading.
        #expect(list.beginLoad(reset: true) == nil)
        #expect(list.beginLoad(reset: false) == nil)

        list.finishPage(items: ["a", "b"], rawItemCount: 2, hasNext: true, offset: 0, reset: true)
        #expect(list.items == ["a", "b"])
        #expect(list.loaded)
        #expect(!list.loading)
        #expect(list.nextOffset == 2)
        #expect(list.hasMore)

        list.reset()
        #expect(list.items.isEmpty)
        #expect(list.nextOffset == 0)
        #expect(!list.loaded)
        #expect(!list.loading)
        #expect(list.hasMore)
    }

    @Test func paginatedListAdvancesByRawItemCountAndTerminates() {
        var list = PaginatedList<Int>()
        #expect(list.beginLoad(reset: true) == 0)
        // Simulate 10 raw entries with 2 null entries compacted out.
        list.finishPage(items: Array(0..<8), rawItemCount: 10, hasNext: true, offset: 0, reset: true)
        #expect(list.items.count == 8)
        #expect(list.nextOffset == 10)

        let next = list.beginLoad(reset: false)
        #expect(next == 10)
        // Simulate final page with hasNext == false.
        list.finishPage(items: [10, 11], rawItemCount: 2, hasNext: false, offset: 10, reset: false)
        #expect(list.items.count == 10)
        #expect(list.nextOffset == nil)
        #expect(!list.hasMore)
        #expect(list.beginLoad(reset: false) == nil)

        // Resetting reloads from 0 and rawItemCount == 0 terminates pagination even when hasNext == true.
        #expect(list.beginLoad(reset: true) == 0)
        #expect(list.items.isEmpty)
        list.finishPage(items: [], rawItemCount: 0, hasNext: true, offset: 0, reset: true)
        #expect(list.nextOffset == nil)
        #expect(!list.hasMore)
    }

    @Test func paginatedListResetClearsPreviousItemsWhileLoading() {
        var list = PaginatedList<String>()
        #expect(list.beginLoad(reset: true) == 0)
        list.finishPage(items: ["old"], rawItemCount: 1, hasNext: true, offset: 0, reset: true)

        #expect(list.beginLoad(reset: true) == 0)
        #expect(list.items.isEmpty)
        #expect(list.nextOffset == 0)
        #expect(!list.loaded)
        #expect(list.loading)
    }

    // MARK: SearchStore Normalization & LRU Cache

    @Test func normalizedKeyFoldsCaseAndCollapsesWhitespace() {
        #expect(SearchStore.normalizedKey("  Daft   PUNK\t\nDiscovery ") == "daft punk discovery")
        #expect(SearchStore.normalizedKey("   ") == "")
    }

    @Test func lruCacheRecencyBumpAndEviction() {
        var store = SearchStore(cacheLimit: 2)
        let r1 = SearchStore.makeSessionResult(from: SpotifySearchResponse(), query: "one")
        let r2 = SearchStore.makeSessionResult(from: SpotifySearchResponse(), query: "two")
        let r3 = SearchStore.makeSessionResult(from: SpotifySearchResponse(), query: "three")

        store.store(r1, for: "  One ")
        store.store(r2, for: "TWO")
        #expect(store.cacheCount == 2)

        // Access "one" using different casing/whitespace -> bumps recency so "two" becomes oldest.
        #expect(store.cachedResult(for: "ONE")?.query == "one")

        store.store(r3, for: "three")
        #expect(store.cacheCount == 2)
        #expect(store.cachedResult(for: "one")?.query == "one")
        #expect(store.cachedResult(for: "two") == nil)
        #expect(store.cachedResult(for: "three")?.query == "three")

        store.clearCache()
        #expect(store.cacheCount == 0)
        #expect(store.cachedResult(for: "one") == nil)
    }

    // MARK: Ranking & pickTopResult

    @Test func matchScoreAndPickTopResultPriorities() {
        #expect(SearchStore.matchScore(name: "Radiohead", normalizedQuery: "radiohead") == 3)
        #expect(SearchStore.matchScore(name: "Radiohead Live", normalizedQuery: "radiohead") == 2)
        #expect(SearchStore.matchScore(name: "The Radiohead Show", normalizedQuery: "radiohead") == 1)
        #expect(SearchStore.matchScore(name: "Muse", normalizedQuery: "radiohead") == 0)
        #expect(SearchStore.matchScore(name: "Muse", normalizedQuery: "") == 0)

        // Exact tie-break on match: Artist > Album > Track.
        let track = makeTrack(id: "t1", name: "Echo", artistName: "Other")
        let artist = makeArtist(id: "a1", name: "Echo")
        let album = makeAlbum(id: "al1", name: "Echo")
        if case .artist(let picked) = SearchStore.pickTopResult(
            tracks: [track], artists: [artist], albums: [album], normalizedQuery: "echo"
        ) {
            #expect(picked.id == "a1")
        } else {
            Issue.record("Expected artist to win match tie-break")
        }

        if case .album(let picked) = SearchStore.pickTopResult(
            tracks: [track], artists: [], albums: [album], normalizedQuery: "echo"
        ) {
            #expect(picked.id == "al1")
        } else {
            Issue.record("Expected album to beat track on match tie-break")
        }

        // Exact > prefix > contains beats category tie-break.
        let exactTrack = makeTrack(id: "t-exact", name: "Echo", artistName: "Other")
        let prefixArtist = makeArtist(id: "a-prefix", name: "Echoes")
        let containsAlbum = makeAlbum(id: "al-contains", name: "The Echoes")
        if case .track(let picked) = SearchStore.pickTopResult(
            tracks: [exactTrack], artists: [prefixArtist], albums: [containsAlbum], normalizedQuery: "echo"
        ) {
            #expect(picked.id == "t-exact")
        } else {
            Issue.record("Expected exact track to beat prefix artist")
        }

        // All-zero miss tie-break: Track > Artist > Album.
        if case .track(let picked) = SearchStore.pickTopResult(
            tracks: [makeTrack(id: "t-miss", name: "Alpha")],
            artists: [makeArtist(id: "a-miss", name: "Beta")],
            albums: [makeAlbum(id: "al-miss", name: "Gamma")],
            normalizedQuery: "zzz"
        ) {
            #expect(picked.id == "t-miss")
        } else {
            Issue.record("Expected track to win miss fallback")
        }

        // Combined "artist + song" query gets score 4 boost so track wins over exact artist match.
        let comboTrack = makeTrack(id: "t-combo", name: "Around the World", artistName: "Daft Punk")
        let exactArtist = makeArtist(id: "a-combo", name: "Daft Punk Around")
        #expect(SearchStore.trackMatchScore(track: comboTrack, normalizedQuery: "daft punk around") == 4)
        if case .track(let picked) = SearchStore.pickTopResult(
            tracks: [comboTrack], artists: [exactArtist], albums: [], normalizedQuery: "daft punk around"
        ) {
            #expect(picked.id == "t-combo")
        } else {
            Issue.record("Expected combined artist+song track to win with score 4")
        }

        #expect(SearchStore.pickTopResult(tracks: [], artists: [], albums: [], normalizedQuery: "x") == nil)
    }

    // MARK: Pagination Merging

    @Test func makeSessionResultAndMergePageDeduplicatesAllFourCategories() {
        let t1 = makeTrack(id: "t1", name: "One")
        let t2 = makeTrack(id: "t2", name: "Two")
        let a1 = makeArtist(id: "a1", name: "Art 1")
        let a2 = makeArtist(id: "a2", name: "Art 2")
        let al1 = makeAlbum(id: "al1", name: "Alb 1")
        let al2 = makeAlbum(id: "al2", name: "Alb 2")
        let p1 = makePlaylist(id: "p1", name: "PL 1")
        let p2 = makePlaylist(id: "p2", name: "PL 2")

        let initial = SpotifySearchResponse(
            tracks: Paging(items: [t1], next: "next-t", total: 10, rawItemCount: 2),
            albums: Paging(items: [al1], next: "next-al", total: 10, rawItemCount: 1),
            artists: Paging(items: [a1], next: "next-a", total: 10, rawItemCount: 1),
            playlists: Paging(items: [p1], next: "next-p", total: 10, rawItemCount: 1)
        )
        var session = SearchStore.makeSessionResult(from: initial, query: "mix")
        #expect(SearchStore.nextOffset(in: session, for: .all) == nil)
        #expect(SearchStore.nextOffset(in: session, for: .songs) == 2)
        #expect(SearchStore.nextOffset(in: session, for: .artists) == 1)
        #expect(SearchStore.nextOffset(in: session, for: .albums) == 1)
        #expect(SearchStore.nextOffset(in: session, for: .playlists) == 1)

        // Merge songs with duplicate t1 and null-adjusted rawItemCount.
        SearchStore.mergePage(
            SpotifySearchResponse(tracks: Paging(items: [t1, t2], next: "next-t2", total: 10, rawItemCount: 3)),
            into: &session,
            filter: .songs,
            offset: 2
        )
        #expect(session.tracks.map(\.id) == ["t1", "t2"])
        #expect(session.tracksNextOffset == 5)

        // Merge artists (final page terminates offset).
        SearchStore.mergePage(
            SpotifySearchResponse(artists: Paging(items: [a1, a2], next: nil, total: 2)),
            into: &session,
            filter: .artists,
            offset: 1
        )
        #expect(session.artists.map(\.id) == ["a1", "a2"])
        #expect(session.artistsNextOffset == nil)

        // Merge albums (rawItemCount == 0 terminates offset even if next != nil).
        SearchStore.mergePage(
            SpotifySearchResponse(albums: Paging(items: [al1, al2], next: "ignored", total: 2, rawItemCount: 0)),
            into: &session,
            filter: .albums,
            offset: 1
        )
        #expect(session.albums.map(\.id) == ["al1", "al2"])
        #expect(session.albumsNextOffset == nil)

        // Merge playlists.
        SearchStore.mergePage(
            SpotifySearchResponse(playlists: Paging(items: [p1, p2], next: "next-p2", total: 5)),
            into: &session,
            filter: .playlists,
            offset: 1
        )
        #expect(session.playlists.map(\.id) == ["p1", "p2"])
        #expect(session.playlistsNextOffset == 3)

        // .all is a no-op.
        SearchStore.mergePage(initial, into: &session, filter: .all, offset: 0)
        #expect(session.tracks.count == 2)
    }

    // MARK: Row Building & Announcements

    @Test func buildSearchRowsDeduplicatesTopResultAndAppliesSeeAllThresholds() {
        let tracks = (1...7).map { makeTrack(id: "t\($0)", name: "Song \($0)") }
        let artists = (1...4).map { makeArtist(id: "a\($0)", name: "Artist \($0)") }
        let albums = (1...5).map { makeAlbum(id: "al\($0)", name: "Album \($0)") }
        let playlists = (1...5).map { makePlaylist(id: "p\($0)", name: "Playlist \($0)") }

        // With bestMatch pointing to playlist p3, p3 is promoted and removed from Playlists section.
        let sessionWithBestMatch = SearchSessionResult(
            query: "query",
            bestMatch: .playlist(playlists[2]),
            tracks: tracks,
            tracksNextOffset: nil,
            artists: artists,
            artistsNextOffset: nil,
            albums: albums,
            albumsNextOffset: nil,
            playlists: playlists,
            playlistsNextOffset: nil
        )
        let allRows = SearchStore.buildSearchRows(sessionWithBestMatch, filter: .all)

        let playlistIDsInRows: [String] = allRows.compactMap { row in
            if case .playlist(let p) = row { return p.id }
            return nil
        }
        #expect(playlistIDsInRows == ["p1", "p2", "p4", "p5"])

        // Thresholds: tracks (7 > 5 -> seeAll), artists (4 > 3 -> seeAll),
        // albums (5 > 4 -> seeAll), playlists remaining after bestMatch removal (4 <= 4 -> nil).
        func headerAction(titled title: String, in rows: [PopoverRow]) -> PopoverHeaderAction? {
            for row in rows {
                if case .header(let rowTitle, let action) = row, rowTitle == title {
                    return action
                }
            }
            return nil
        }
        if case .seeAll(.songs) = headerAction(titled: "Songs", in: allRows) {} else {
            Issue.record("Expected Songs header to have seeAll(.songs)")
        }
        if case .seeAll(.artists) = headerAction(titled: "Artists", in: allRows) {} else {
            Issue.record("Expected Artists header to have seeAll(.artists)")
        }
        if case .seeAll(.albums) = headerAction(titled: "Albums", in: allRows) {} else {
            Issue.record("Expected Albums header to have seeAll(.albums)")
        }
        #expect(headerAction(titled: "Playlists", in: allRows) == nil)

        // Category filters return flat lists without headers.
        #expect(SearchStore.buildSearchRows(sessionWithBestMatch, filter: .songs).count == 7)
        #expect(SearchStore.buildSearchRows(sessionWithBestMatch, filter: .artists).count == 4)
        #expect(SearchStore.buildSearchRows(sessionWithBestMatch, filter: .albums).count == 5)
        #expect(SearchStore.buildSearchRows(sessionWithBestMatch, filter: .playlists).count == 5)

        // Even with <= threshold items, nextOffset != nil triggers seeAll.
        let pagedSmall = SearchSessionResult(
            query: "small",
            bestMatch: nil,
            tracks: [tracks[0], tracks[1]],
            tracksNextOffset: 2,
            artists: [],
            artistsNextOffset: nil,
            albums: [],
            albumsNextOffset: nil,
            playlists: [],
            playlistsNextOffset: nil
        )
        let smallRows = SearchStore.buildSearchRows(pagedSmall, filter: .all)
        if case .seeAll(.songs) = headerAction(titled: "Songs", in: smallRows) {} else {
            Issue.record("Expected nextOffset != nil to trigger seeAll(.songs)")
        }
    }

    @Test func recentSearchRowsAndAnnouncements() {
        #expect(SearchStore.buildRecentSearchRows(from: []).isEmpty)

        let recent = SearchStore.buildRecentSearchRows(from: [.artist(makeArtist(id: "a1", name: "Art"))])
        #expect(recent.count == 2)
        if case .header("Recent searches", action: .some(.clearRecents)) = recent[0] {} else {
            Issue.record("Expected Recent searches header with clearRecents action")
        }

        let headersOnly: [PopoverRow] = [.header("Top Result")]
        #expect(SearchStore.searchResultAnnouncement(rows: headersOnly, query: "  echo  ") == "No results for echo")

        let oneResult: [PopoverRow] = [.header("Songs"), .track(makeTrack(id: "t1", name: "One"), contextURI: nil)]
        #expect(SearchStore.searchResultAnnouncement(rows: oneResult, query: "echo") == "1 result for echo")

        let twoResults: [PopoverRow] = [
            .header("Songs"),
            .track(makeTrack(id: "t1", name: "One"), contextURI: nil),
            .track(makeTrack(id: "t2", name: "Two"), contextURI: nil),
        ]
        #expect(SearchStore.searchResultAnnouncement(rows: twoResults, query: "echo") == "2 results for echo")
    }
}
