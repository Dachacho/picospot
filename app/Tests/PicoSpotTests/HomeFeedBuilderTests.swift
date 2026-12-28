import Foundation
import Testing
@testable import PicoSpot

@Suite struct HomeFeedBuilderTests {
    private func makePlaylist(id: String, name: String) -> SpotifyPlaylist {
        SpotifyPlaylist(id: id, name: name, uri: "spotify:playlist:\(id)", images: nil, tracks: nil)
    }

    private func makeAlbum(id: String?, uri: String?, name: String) -> SpotifyAlbum {
        SpotifyAlbum(id: id, uri: uri, name: name, artists: nil, images: nil)
    }

    private func makeHistoryItem(
        playedAt: String?,
        contextType: String?,
        contextURI: String?,
        album: SpotifyAlbum? = nil
    ) -> SpotifyPlayHistoryItem {
        let track = album.map {
            SpotifyTrack(
                id: "track-\($0.id ?? $0.name)",
                uri: "spotify:track:\($0.id ?? $0.name)",
                name: "Track",
                durationMs: 180_000,
                artists: nil,
                album: $0
            )
        }
        let context = contextType.map { SpotifyContext(type: $0, uri: contextURI) }
        return SpotifyPlayHistoryItem(track: track, playedAt: playedAt, context: context)
    }

    @Test func parsesFractionalAndBasicISO8601AndPlaylistURIs() {
        let fractional = HomeFeedBuilder.parseISO8601Date("2026-12-28T17:04:59.123Z")
        let basic = HomeFeedBuilder.parseISO8601Date("2026-12-28T17:04:59Z")
        #expect(fractional != nil)
        #expect(basic != nil)
        if let fractional, let basic {
            #expect(fractional > basic)
            #expect(abs(fractional.timeIntervalSince(basic) - 0.123) < 0.001)
        }
        #expect(HomeFeedBuilder.parseISO8601Date("   ") == nil)
        #expect(HomeFeedBuilder.parseISO8601Date(nil) == nil)
        #expect(HomeFeedBuilder.parseISO8601Date("not-a-date") == nil)

        #expect(HomeFeedBuilder.playlistID(fromURI: "spotify:playlist:abc123") == "abc123")
        #expect(HomeFeedBuilder.playlistID(fromURI: "spotify:playlist:") == nil)
        #expect(HomeFeedBuilder.playlistID(fromURI: "spotify:album:abc123") == nil)
    }

    @Test func mergesLocalAndHistoryPlaylistsResolvesLibraryMetadataOrdersAndCaps() {
        let t0 = HomeFeedBuilder.parseISO8601Date("2026-01-01T10:00:00Z")!
        let t1 = HomeFeedBuilder.parseISO8601Date("2026-01-01T11:00:00Z")!

        let libP1 = makePlaylist(id: "p1", name: "Library P1")
        let libP2 = makePlaylist(id: "p2", name: "Library P2")
        let libP3 = makePlaylist(id: "p3", name: "Library P3")
        let libP4 = makePlaylist(id: "p4", name: "Library P4")
        let staleLocalP1 = makePlaylist(id: "p1", name: "Stale P1")
        let localUnfollowed = makePlaylist(id: "local-only", name: "Unfollowed Local")

        let recents = [
            RecentPlaylistEntry(playlist: staleLocalP1, lastUsedAt: t0),
            RecentPlaylistEntry(playlist: localUnfollowed, lastUsedAt: t1),
        ]
        let history = [
            // Updates stale local p1 to newest timestamp (t2) and resolves library metadata.
            makeHistoryItem(playedAt: "2026-01-01T12:00:00Z", contextType: "playlist", contextURI: "spotify:playlist:p1"),
            // Ties with localUnfollowed at t1; local entry appeared earlier so keeps precedence.
            makeHistoryItem(playedAt: "2026-01-01T11:00:00Z", contextType: "playlist", contextURI: "spotify:playlist:p2"),
            // Missing timestamp sorts after dated entries, preserving discovery order (p3 before p4).
            makeHistoryItem(playedAt: nil, contextType: "playlist", contextURI: "spotify:playlist:p3"),
            makeHistoryItem(playedAt: nil, contextType: "playlist", contextURI: "spotify:playlist:p4"),
            // Unknown playlist not in library or recents is skipped.
            makeHistoryItem(playedAt: "2026-01-01T13:00:00Z", contextType: "playlist", contextURI: "spotify:playlist:unknown"),
        ]

        let rows = HomeFeedBuilder.buildHomeFeed(
            from: history,
            playlists: [libP1, libP2, libP3, libP4],
            recentPlaylists: recents,
            maxRecentPlaylists: 4
        )

        guard case .header("Jump Back In", action: nil) = rows.first,
              case .likedSongs = rows.dropFirst().first else {
            Issue.record("Expected Jump Back In header followed by Liked Songs")
            return
        }

        let playlists: [SpotifyPlaylist] = rows.compactMap { row in
            if case .playlist(let playlist) = row { return playlist }
            return nil
        }
        #expect(playlists.map(\.id) == ["p1", "local-only", "p2", "p3"])
        #expect(playlists.first?.name == "Library P1")
    }

    @Test func recentAlbumsSkipsPlaylistContextsAndInvalidAlbumsDeduplicatesAndCaps() {
        let valid1 = makeAlbum(id: "a1", uri: "spotify:album:a1", name: "Album One")
        let valid1Dup = makeAlbum(id: "a1", uri: "spotify:album:a1", name: "Album One")
        let valid2 = makeAlbum(id: "a2", uri: "spotify:album:a2", name: "Album Two")
        let valid3 = makeAlbum(id: "a3", uri: "spotify:album:a3", name: "Album Three")
        let fromPlaylist = makeAlbum(id: "ap", uri: "spotify:album:ap", name: "Playlist Track Album")
        let noIdentity = makeAlbum(id: nil, uri: nil, name: "Orphan")
        let blankName = makeAlbum(id: "ab", uri: "spotify:album:ab", name: "   ")

        let history = [
            makeHistoryItem(playedAt: nil, contextType: "playlist", contextURI: "spotify:playlist:p1", album: fromPlaylist),
            makeHistoryItem(playedAt: nil, contextType: "album", contextURI: "spotify:album:none", album: noIdentity),
            makeHistoryItem(playedAt: nil, contextType: "album", contextURI: "spotify:album:ab", album: blankName),
            makeHistoryItem(playedAt: nil, contextType: "album", contextURI: "spotify:album:a1", album: valid1),
            makeHistoryItem(playedAt: nil, contextType: nil, contextURI: nil, album: valid1Dup),
            makeHistoryItem(playedAt: nil, contextType: nil, contextURI: nil, album: valid2),
            makeHistoryItem(playedAt: nil, contextType: "album", contextURI: "spotify:album:a3", album: valid3),
        ]

        let rows = HomeFeedBuilder.buildHomeFeed(
            from: history,
            playlists: [],
            recentPlaylists: [],
            maxRecentAlbums: 2
        )

        #expect(rows.contains { row in
            if case .header("Recent Albums", action: nil) = row { return true }
            return false
        })
        let albumIDs: [String] = rows.compactMap { row in
            if case .album(let album) = row { return album.id }
            return nil
        }
        #expect(albumIDs == ["a1", "a2"])
    }

    @Test func omitsRecentAlbumsHeaderWhenNoneQualify() {
        let fromPlaylist = makeAlbum(id: "ap", uri: "spotify:album:ap", name: "Playlist Album")
        let history = [
            makeHistoryItem(playedAt: nil, contextType: "playlist", contextURI: "spotify:playlist:p1", album: fromPlaylist),
        ]

        let rows = HomeFeedBuilder.buildHomeFeed(from: history, playlists: [], recentPlaylists: [])
        #expect(rows.count == 2)
    }
}
