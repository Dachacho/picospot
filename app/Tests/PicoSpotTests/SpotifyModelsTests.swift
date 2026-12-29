import Foundation
import Testing
@testable import PicoSpot

@Suite struct SpotifyModelsTests {
    @Test func spotifyWebURLsUseIDsOrMatchingURIs() throws {
        let decoder = JSONDecoder()
        let track = try decoder.decode(SpotifyTrack.self, from: Data(
            #"{"name":"Song","uri":"spotify:track:t"}"#.utf8
        ))
        let album = SpotifyAlbum(id: "a", uri: nil, name: "Album", artists: nil, images: nil)
        let artist = SpotifyArtist(id: nil, uri: "spotify:artist:b", name: "Artist", images: nil)
        let playlist = try decoder.decode(SpotifyPlaylist.self, from: Data(
            #"{"name":"Mix","uri":"spotify:playlist:p"}"#.utf8
        ))
        #expect(track.spotifyWebURL?.absoluteString == "https://open.spotify.com/track/t")
        #expect(album.spotifyWebURL?.absoluteString == "https://open.spotify.com/album/a")
        #expect(artist.spotifyWebURL?.absoluteString == "https://open.spotify.com/artist/b")
        #expect(playlist.spotifyWebURL?.absoluteString == "https://open.spotify.com/playlist/p")
        #expect(SpotifyArtist(id: nil, uri: "spotify:album:a", name: "Unknown", images: nil).spotifyWebURL == nil)
    }

    // MARK: Decoding

    @Test func recentHistoryKeepsUnavailableTracksAndSkipsNullItems() throws {
        let data = Data("""
        {"items":[null,{"track":null,"played_at":"2026-01-01T00:00:00Z"},
          {"track":{"uri":"spotify:track:t","name":"Title"}}]}
        """.utf8)
        let page = try JSONDecoder().decode(SpotifyRecentlyPlayedResponse.self, from: data)
        #expect(page.itemList.count == 2)
        #expect(page.itemList.first?.track == nil)
        #expect(page.itemList.first?.playedAt == "2026-01-01T00:00:00Z")
        #expect(page.itemList.last?.track?.name == "Title")
        #expect(page.itemList.last?.playedAt == nil)
        let empty = try JSONDecoder().decode(SpotifyRecentlyPlayedResponse.self, from: Data("{}".utf8))
        #expect(empty.itemList.isEmpty)
    }

    @Test func queueDecodesSimplifiedCurrentTrackWithoutUpcomingTracks() throws {
        let data = Data(#"{"currently_playing":{"name":"Song","uri":"spotify:track:t","duration_ms":123}}"#.utf8)
        let result = try JSONDecoder().decode(SpotifyQueueResponse.self, from: data)
        let current = try #require(result.currentlyPlaying)
        #expect(current.durationMs == 123)
        #expect(current.album == nil)
        #expect(result.queue.isEmpty)
    }

    @Test func historyCompactsNullItemsAndPreservesCursors() throws {
        let data = Data("""
        {"items":[null,{"track":{"uri":"spotify:track:t","name":"Title"},
          "played_at":"2026-01-01T00:00:00Z","context":{"type":"album","uri":"spotify:album:a"}},
          {"track":{"uri":"spotify:track:t","name":"Title"},"context":null}],
          "next":"https://example.org/next","cursors":{"before":"100","after":"200"},"limit":20}
        """.utf8)
        typealias History = CursorPaging<SpotifyPlayHistoryItem>
        let page = try JSONDecoder().decode(History.self, from: data)
        #expect(page.itemList.map(\.track?.name) == ["Title", "Title"])
        #expect(page.itemList.first?.playedAt == "2026-01-01T00:00:00Z")
        #expect(page.itemList.first?.context == SpotifyContext(type: "album", uri: "spotify:album:a"))
        #expect(page.itemList.last?.context == nil)
        #expect(page.itemList.last?.playedAt == nil)
        #expect(page.next == "https://example.org/next")
        #expect(page.cursors == SpotifyCursors(before: "100", after: "200"))
        #expect(page.limit == 20)
        let empty = try JSONDecoder().decode(History.self, from: Data(#"{"items":null}"#.utf8))
        #expect(empty.items == nil)
        #expect(empty.itemList.isEmpty)
    }

    @Test func historyToleratesNullTrackWithoutFailingPage() throws {
        let data = Data("""
        {"items":[
          {"track":null,"played_at":"2026-01-01T00:00:00Z"},
          {"track":{"uri":"spotify:track:t","name":"Title"}}
        ]}
        """.utf8)
        let page = try JSONDecoder().decode(CursorPaging<SpotifyPlayHistoryItem>.self, from: data)
        #expect(page.itemList.count == 2)
        #expect(page.itemList.first?.track == nil)
        #expect(page.itemList.first?.playedAt == "2026-01-01T00:00:00Z")
        #expect(page.itemList.last?.track?.name == "Title")
    }

    @Test func nullImageElementsAreToleratedInArtistAlbumAndPlaylist() throws {
        let decoder = JSONDecoder()
        let artist = try decoder.decode(SpotifyArtist.self, from: Data("""
        {"id":"ar","name":"Artist","images":[null,{"url":"https://img/artist","width":64},null]}
        """.utf8))
        #expect(artist.images?.count == 1)
        #expect(artist.displayImageURL?.absoluteString == "https://img/artist")

        let album = try decoder.decode(SpotifyAlbum.self, from: Data("""
        {"id":"al","name":"Album","images":[null,{"url":"https://img/album","width":300}]}
        """.utf8))
        #expect(album.images?.count == 1)
        #expect(album.displayImageURL?.absoluteString == "https://img/album")

        let playlist = try decoder.decode(SpotifyPlaylist.self, from: Data("""
        {"id":"pl","name":"Mix","images":[null,{"url":"https://img/playlist","width":300},null]}
        """.utf8))
        #expect(playlist.images?.count == 1)
        #expect(playlist.displayImageURL?.absoluteString == "https://img/playlist")

        let allNullArtist = try decoder.decode(SpotifyArtist.self, from: Data(
            #"{"id":"ar","name":"Artist","images":[null]}"#.utf8
        ))
        #expect(allNullArtist.images == [])
        #expect(allNullArtist.displayImageURL == nil)
    }

    @Test func playlistTracksTotalFallsBackToLegacyField() throws {
        let decoder = JSONDecoder()
        let itemsNull = try decoder.decode(SpotifyPlaylist.self, from: Data("""
        {"id":"p1","name":"Items Null","items":null,"tracks":{"total":17}}
        """.utf8))
        #expect(itemsNull.tracks?.total == 17)

        let itemsMissing = try decoder.decode(SpotifyPlaylist.self, from: Data("""
        {"id":"p2","name":"Items Missing","tracks":{"total":23}}
        """.utf8))
        #expect(itemsMissing.tracks?.total == 23)

        let itemsTotalNull = try decoder.decode(SpotifyPlaylist.self, from: Data("""
        {"id":"p3","name":"Items Total Null","items":{"total":null},"tracks":{"total":31}}
        """.utf8))
        #expect(itemsTotalNull.tracks?.total == 31)

        let itemsWins = try decoder.decode(SpotifyPlaylist.self, from: Data("""
        {"id":"p4","name":"Items Wins","items":{"total":42},"tracks":{"total":7}}
        """.utf8))
        #expect(itemsWins.tracks?.total == 42)
    }

    @Test func simplifiedTrackCanInheritAlbumArtwork() throws {
        let data = Data("""
        {"tracks":[{"id":"t","name":"Title","uri":"spotify:track:t","duration_ms":456,
                    "artists":[{"name":"Artist"}]}]}
        """.utf8)
        let response = try JSONDecoder().decode(SpotifyArtistTopTracksResponse.self, from: data)
        let track = try #require(response.tracks.first)
        let image = SpotifyImage(url: "https://example.org/art", width: 80, height: 80)
        let album = SpotifyAlbum(id: "a", uri: nil, name: "Album", artists: nil, images: [image])
        let enriched = track.withAlbum(album)
        #expect(track.album == nil)
        #expect(enriched.album == album)
        #expect(enriched.displayImageURL?.absoluteString == image.url)
        #expect(enriched.id == "t")
        #expect(enriched.uri == track.uri)
        #expect(enriched.name == track.name)
        #expect(enriched.durationMs == 456)
        #expect(enriched.artistNames == "Artist")
    }

    @Test func queueSkipsEpisodesAndMalformedEntriesInOrder() throws {
        let data = Data("""
        {"currently_playing":{"name":"Podcast","uri":"spotify:episode:e","type":"episode"},
         "queue":[null,{"type":"track","name":"A","uri":"spotify:track:a"},
          {"name":"Podcast","uri":"spotify:episode:e"},{"type":"episode","name":"E","uri":"spotify:track:e"},
          {},42,{"name":"B","uri":"spotify:track:b"},null]}
        """.utf8)
        let result = try JSONDecoder().decode(SpotifyQueueResponse.self, from: data)
        #expect(result.currentlyPlaying == nil)
        #expect(result.queue.map(\.name) == ["A", "B"])
        let empty = try JSONDecoder().decode(SpotifyQueueResponse.self, from: Data(
            #"{"currently_playing":null,"queue":null}"#.utf8
        ))
        #expect(empty.currentlyPlaying == nil)
        #expect(empty.queue.isEmpty)
    }

    @Test func connectDevicesAndTransferCodingKeys() throws {
        let data = Data("""
        {"devices":[{"id":"d","is_active":true,"is_private_session":false,"is_restricted":true,
                     "name":"Desk","type":"Computer","volume_percent":34},
                    {"id":null,"is_active":false,"name":"Phone","type":"Smartphone"}]}
        """.utf8)
        let response = try JSONDecoder().decode(SpotifyDevicesResponse.self, from: data)
        #expect(response.devices == [
            SpotifyDevice(id: "d", isActive: true, isPrivateSession: false, isRestricted: true,
                          name: "Desk", type: "Computer", volumePercent: 34),
            SpotifyDevice(id: nil, isActive: false, isPrivateSession: nil, isRestricted: nil,
                          name: "Phone", type: "Smartphone", volumePercent: nil),
        ])
        let transfer = try JSONDecoder().decode(SpotifyTransferPlaybackRequest.self, from: Data(
            #"{"device_ids":["d"],"play":false}"#.utf8
        ))
        #expect(transfer == SpotifyTransferPlaybackRequest(deviceIDs: ["d"], play: false))
    }

    @Test func searchResponseDecoding() throws {
        let json = """
        {
          "tracks": {
            "items": [
              {
                "id": "t1",
                "uri": "spotify:track:t1",
                "name": "Song One",
                "duration_ms": 210000,
                "artists": [{"id": "a1", "name": "Artist A"}],
                "album": {
                  "id": "al1",
                  "name": "Album X",
                  "images": [
                    {"url": "https://img.example/640", "width": 640, "height": 640},
                    {"url": "https://img.example/300", "width": 300, "height": 300}
                  ]
                }
              }
            ],
            "next": "https://api.spotify.com/v1/search?offset=10",
            "total": 42
          },
          "albums": {
            "items": [
              {
                "id": "al1",
                "name": "Album X",
                "artists": [{"name": "Artist A"}],
                "images": [{"url": "https://img.example/64", "width": 64, "height": 64}]
              }
            ],
            "next": null,
            "total": 1
          },
          "artists": {
            "items": [
              {
                "id": "ar1",
                "name": "Artist A",
                "images": [{"url": "https://img.example/160", "width": 160, "height": 160}]
              }
            ],
            "total": 1
          }
        }
        """

        let response = try SpotifyWebAPIClient.decode(SpotifySearchResponse.self, from: Data(json.utf8))

        #expect(response.trackItems.count == 1)
        let track = try #require(response.trackItems.first)
        #expect(track.id == "t1")
        #expect(track.uri == "spotify:track:t1")
        #expect(track.name == "Song One")
        #expect(track.durationMs == 210000)
        #expect(track.artistNames == "Artist A")
        #expect(track.trackIDFromURI == "t1")
        #expect(track.displayImageURL?.absoluteString == "https://img.example/300")
        #expect(response.tracks?.next == "https://api.spotify.com/v1/search?offset=10")
        #expect(response.tracks?.total == 42)

        #expect(response.albumItems.count == 1)
        let album = try #require(response.albumItems.first)
        #expect(album.id == "al1")
        #expect(album.name == "Album X")
        #expect(album.artistNames == "Artist A")
        #expect(album.spotifyURI == "spotify:album:al1")
        #expect(album.displayImageURL?.absoluteString == "https://img.example/64")

        #expect(response.artistItems.count == 1)
        let artist = try #require(response.artistItems.first)
        #expect(artist.id == "ar1")
        #expect(artist.name == "Artist A")
        #expect(artist.spotifyURI == "spotify:artist:ar1")
        #expect(artist.displayImageURL?.absoluteString == "https://img.example/160")
        #expect(response.playlistItems.isEmpty)
    }

    @Test func searchResponseDecodesPlaylistSectionAndAlbumMetadata() throws {
        let json = """
        {
          "playlists": {
            "items": [
              null,
              {
                "id": "pl1",
                "name": "Road Mix",
                "uri": "spotify:playlist:pl1",
                "items": {"total": 42}
              }
            ],
            "next": null,
            "total": 2
          },
          "albums": {
            "items": [
              {
                "id": "al1",
                "name": "Discovery",
                "release_date": "2001-03-12",
                "album_type": "album",
                "artists": [{"name": "Daft Punk"}]
              }
            ]
          }
        }
        """

        let response = try SpotifyWebAPIClient.decode(SpotifySearchResponse.self, from: Data(json.utf8))
        #expect(response.playlistItems.count == 1)
        let playlist = try #require(response.playlistItems.first)
        #expect(playlist.id == "pl1")
        #expect(playlist.name == "Road Mix")
        #expect(playlist.tracks?.total == 42)
        #expect(response.playlists?.total == 2)

        let album = try #require(response.albumItems.first)
        #expect(album.releaseDate == "2001-03-12")
        #expect(album.albumType == "album")
        #expect(album.releaseYearAndType == "2001 · Album")
    }

    @Test func albumReleaseYearAndTypeFormatsAndDefaults() throws {
        let twentyTwentyFour = try SpotifyWebAPIClient.decode(
            SpotifyAlbum.self,
            from: Data(#"{"id":"a","name":"Album","release_date":"2024-06-01","album_type":"album"}"#.utf8)
        )
        #expect(twentyTwentyFour.releaseYearAndType == "2024 · Album")

        let single = try SpotifyWebAPIClient.decode(
            SpotifyAlbum.self,
            from: Data(#"{"id":"a","name":"Single","release_date":"2022-01-14","album_type":"single"}"#.utf8)
        )
        #expect(single.releaseYearAndType == "2022 · Single")

        let typeWithoutDate = try SpotifyWebAPIClient.decode(
            SpotifyAlbum.self,
            from: Data(#"{"id":"a","name":"EP","album_type":"single"}"#.utf8)
        )
        #expect(typeWithoutDate.releaseYearAndType == "Single")

        let dateWithoutType = try SpotifyWebAPIClient.decode(
            SpotifyAlbum.self,
            from: Data(#"{"id":"a","name":"Comp","release_date":"2020"}"#.utf8)
        )
        #expect(dateWithoutType.releaseYearAndType == "2020 · Album")

        let missingBoth = try SpotifyWebAPIClient.decode(
            SpotifyAlbum.self,
            from: Data(#"{"id":"a","name":"Mystery"}"#.utf8)
        )
        #expect(missingBoth.releaseDate == nil)
        #expect(missingBoth.albumType == nil)
        #expect(missingBoth.releaseYearAndType == "Album")

        let fiveArg = SpotifyAlbum(id: "a", uri: nil, name: "Legacy", artists: nil, images: nil)
        #expect(fiveArg.releaseDate == nil)
        #expect(fiveArg.albumType == nil)
        #expect(fiveArg.releaseYearAndType == "Album")
    }

    @Test func playlistsPagingDecoding() throws {
        let json = """
        {
          "items": [
            {
              "id": "p1",
              "name": "Road Trip",
              "uri": "spotify:playlist:p1",
              "images": [{"url": "https://img.example/p1", "width": 300}],
              "tracks": {"total": 12}
            },
            {
              "id": "p2",
              "name": "2026 Items Playlist",
              "items": {"total": 278}
            }
          ],
          "next": "https://api.spotify.com/v1/me/playlists?offset=50",
          "total": 51
        }
        """

        let page = try SpotifyWebAPIClient.decode(Paging<SpotifyPlaylist>.self, from: Data(json.utf8))
        #expect(page.itemList.count == 2)
        #expect(page.total == 51)
        #expect(page.next == "https://api.spotify.com/v1/me/playlists?offset=50")

        let first = page.itemList[0]
        #expect(first.id == "p1")
        #expect(first.name == "Road Trip")
        #expect(first.spotifyURI == "spotify:playlist:p1")
        #expect(first.tracks?.total == 12)
        #expect(first.displayImageURL?.absoluteString == "https://img.example/p1")

        let second = page.itemList[1]
        #expect(second.spotifyURI == "spotify:playlist:p2")
        #expect(second.images == nil)
        #expect(second.tracks?.total == 278)
    }

    @Test func emptyPagingDecodesToEmptyList() throws {
        let page = try SpotifyWebAPIClient.decode(
            Paging<SpotifyPlaylist>.self,
            from: Data("{\"next\":null}".utf8)
        )
        #expect(page.itemList.isEmpty)
        #expect(page.total == nil)
        #expect(page.next == nil)
    }

    @Test func pagingCompactsNullEntriesAndDecodesPlaylistItemKey() throws {
        let playlistsJSON = """
        {"items":[null,{"id":"p1","name":"Keep"},null],"next":null,"total":3}
        """
        let playlists = try SpotifyWebAPIClient.decode(
            Paging<SpotifyPlaylist>.self,
            from: Data(playlistsJSON.utf8)
        )
        #expect(playlists.itemList.count == 1)
        #expect(playlists.itemList.first?.id == "p1")
        #expect(playlists.rawItemCount == 3)

        let itemsJSON = """
        {
          "items": [
            {
              "item": {
                "id": "t9",
                "uri": "spotify:track:t9",
                "name": "Via Items Endpoint",
                "duration_ms": 180000
              }
            }
          ],
          "next": null
        }
        """
        let trackPage = try SpotifyWebAPIClient.decode(
            Paging<SpotifyPlaylistTrackItem>.self,
            from: Data(itemsJSON.utf8)
        )
        #expect(trackPage.itemList.first?.track?.name == "Via Items Endpoint")
        #expect(trackPage.rawItemCount == 1)
    }

    @Test func pagingRawItemCountAndMemberwiseInitializer() throws {
        let decoded = try SpotifyWebAPIClient.decode(
            Paging<SpotifyPlaylist>.self,
            from: Data(#"{"items":[null,{"id":"p1","name":"A"},null,{"id":"p2","name":"B"}]}"#.utf8)
        )
        #expect(decoded.itemList.count == 2)
        #expect(decoded.rawItemCount == 4)

        let missing = try SpotifyWebAPIClient.decode(
            Paging<SpotifyPlaylist>.self,
            from: Data("{}".utf8)
        )
        #expect(missing.rawItemCount == 0)

        let explicit = Paging<SpotifyPlaylist>(
            items: [SpotifyPlaylist(id: "p", name: "P", uri: nil, images: nil, tracks: nil)],
            next: nil,
            total: 1
        )
        #expect(explicit.rawItemCount == 1)

        let overridden = Paging<SpotifyPlaylist>(
            items: [SpotifyPlaylist(id: "p", name: "P", uri: nil, images: nil, tracks: nil)],
            next: nil,
            total: 4,
            rawItemCount: 4
        )
        #expect(overridden.rawItemCount == 4)
    }

    @Test func playlistTracksMinimalFieldsPayloadWithNullTrack() throws {
        let json = """
        {
          "items": [
            {
              "track": {
                "id": "t2",
                "uri": "spotify:track:t2",
                "name": "Minimal Track",
                "duration_ms": 12345,
                "artists": [{"name": "Artist B"}],
                "album": {
                  "name": "Album Y",
                  "images": [{"url": "https://img.example/y", "width": 300}]
                }
              }
            },
            {"track": null},
            {}
          ],
          "next": "https://api.spotify.com/v1/playlists/p1/tracks?offset=50",
          "total": 2
        }
        """

        let page = try SpotifyWebAPIClient.decode(
            Paging<SpotifyPlaylistTrackItem>.self,
            from: Data(json.utf8)
        )
        #expect(page.itemList.count == 3)
        #expect(page.next == "https://api.spotify.com/v1/playlists/p1/tracks?offset=50")
        #expect(page.total == 2)

        let track = try #require(page.itemList[0].track)
        #expect(track.id == "t2")
        #expect(track.name == "Minimal Track")
        #expect(track.durationMs == 12345)
        #expect(track.artistNames == "Artist B")
        #expect(track.album?.name == "Album Y")
        #expect(track.displayImageURL?.absoluteString == "https://img.example/y")
        #expect(page.itemList[1].track == nil)
        #expect(page.itemList[2].track == nil)
    }

    @Test func likedSongsDecoding() throws {
        let json = """
        {
          "items": [
            {
              "added_at": "2026-01-02T03:04:05Z",
              "track": {
                "id": "t3",
                "uri": "spotify:track:t3",
                "name": "Liked Song",
                "duration_ms": 99999,
                "artists": [{"name": "Artist C"}],
                "album": {"name": "Album Z"}
              }
            },
            {
              "added_at": null,
              "track": null
            }
          ],
          "next": null,
          "total": 2
        }
        """

        let page = try SpotifyWebAPIClient.decode(Paging<SpotifySavedTrack>.self, from: Data(json.utf8))
        #expect(page.itemList.count == 2)
        #expect(page.total == 2)
        #expect(page.next == nil)

        let saved = page.itemList[0]
        #expect(saved.addedAt == "2026-01-02T03:04:05Z")
        #expect(saved.track?.name == "Liked Song")
        #expect(saved.track?.artistNames == "Artist C")
        #expect(page.itemList[1].track == nil)
        #expect(page.itemList[1].addedAt == nil)
    }

    @Test func likedAlbumsDecoding() throws {
        let json = """
        {
          "items": [
            {
              "added_at": "2026-02-03T04:05:06Z",
              "album": {
                "id": "alb1",
                "uri": "spotify:album:alb1",
                "name": "Saved Album",
                "artists": [{"name": "Artist D"}],
                "images": [{"url": "https://img.example/alb1", "width": 64, "height": 64}],
                "release_date": "2025-11-01",
                "album_type": "album"
              }
            },
            {
              "added_at": null,
              "album": null
            }
          ],
          "next": null,
          "total": 2
        }
        """

        let page = try SpotifyWebAPIClient.decode(Paging<SpotifySavedAlbum>.self, from: Data(json.utf8))
        #expect(page.itemList.count == 2)
        #expect(page.total == 2)
        #expect(page.next == nil)

        let saved = page.itemList[0]
        #expect(saved.addedAt == "2026-02-03T04:05:06Z")
        #expect(saved.album?.id == "alb1")
        #expect(saved.album?.albumIDFromURI == "alb1")
        #expect(saved.album?.name == "Saved Album")
        #expect(saved.album?.artistNames == "Artist D")
        #expect(saved.album?.displayImageURL?.absoluteString == "https://img.example/alb1")
        #expect(page.itemList[1].album == nil)
        #expect(page.itemList[1].addedAt == nil)
    }

    @Test func trackDecodingDefaultsMissingDurationAndHandlesNullID() throws {
        let json = """
        {"id": null, "uri": "spotify:local:foo", "name": "Local File"}
        """
        let track = try SpotifyWebAPIClient.decode(SpotifyTrack.self, from: Data(json.utf8))
        #expect(track.id == nil)
        #expect(track.durationMs == 0)
        #expect(track.trackIDFromURI == nil)
        #expect(track.artistNames == "")
        #expect(track.displayImageURL == nil)
    }

    @Test func smallestAdequateImageSelection() {
        let images: [SpotifyImage?] = [
            nil,
            SpotifyImage(url: "https://img/640", width: 640, height: 640),
            SpotifyImage(url: "https://img/300", width: 300, height: 300),
            SpotifyImage(url: "https://img/64", width: 64, height: 64),
        ]
        #expect(
            SpotifyArtist.smallestAdequateImageURL(from: images, preferredWidth: 64)?.absoluteString
                == "https://img/64"
        )
        #expect(
            SpotifyArtist.smallestAdequateImageURL(from: images, preferredWidth: 100)?.absoluteString
                == "https://img/300"
        )
        #expect(SpotifyArtist.smallestAdequateImageURL(from: nil, preferredWidth: 64) == nil)
    }

    // MARK: URL builders

    @Test func searchURLBuilder() throws {
        let url = try #require(SpotifyWebAPIClient.searchURL(query: "daft punk"))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

        #expect(components.host == "api.spotify.com")
        #expect(components.path == "/v1/search")
        #expect(items["q"] == "daft punk")
        #expect(items["best_match"] == "true")
        #expect(items["type"] == "track,album,artist,playlist")
        #expect(items["limit"] == "10")
    }

    @Test func searchBestMatchDecodesAllFourTypes() throws {
        let trackResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"type":"track","item":{"id":"bt","uri":"spotify:track:bt","name":"Best Track","duration_ms":1234}}}"#.utf8)
        )
        switch trackResponse.bestMatch {
        case .track(let track):
            #expect(track.id == "bt")
            #expect(track.name == "Best Track")
            #expect(track.durationMs == 1234)
        default:
            Issue.record("Expected track best_match")
        }

        let artistResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"type":"artist","item":{"id":"ba","name":"Best Artist"}}}"#.utf8)
        )
        switch artistResponse.bestMatch {
        case .artist(let artist):
            #expect(artist.id == "ba")
            #expect(artist.name == "Best Artist")
        default:
            Issue.record("Expected artist best_match")
        }

        let albumResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"type":"album","item":{"id":"bal","name":"Best Album","artists":[{"name":"Best Artist"}]}}}"#.utf8)
        )
        switch albumResponse.bestMatch {
        case .album(let album):
            #expect(album.id == "bal")
            #expect(album.name == "Best Album")
            #expect(album.artistNames == "Best Artist")
        default:
            Issue.record("Expected album best_match")
        }

        let playlistResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"type":"playlist","item":{"id":"bp","name":"Best Playlist","items":{"total":12}}}}"#.utf8)
        )
        switch playlistResponse.bestMatch {
        case .playlist(let playlist):
            #expect(playlist.id == "bp")
            #expect(playlist.name == "Best Playlist")
            #expect(playlist.tracks?.total == 12)
        default:
            Issue.record("Expected playlist best_match")
        }
    }

    @Test func malformedOrUnknownBestMatchDecodesToNilWithoutFailingSearch() throws {
        let unknownType = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data("""
            {"tracks":{"items":[{"uri":"spotify:track:t1","name":"Still Decoded"}]},
             "best_match":{"type":"episode","item":{"id":"e1","name":"Podcast"}}}
            """.utf8)
        )
        #expect(unknownType.bestMatch == nil)
        #expect(unknownType.trackItems.map(\.name) == ["Still Decoded"])

        let malformedItem = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data("""
            {"albums":{"items":[{"id":"al1","name":"Album Still Decoded"}]},
             "best_match":{"type":"track","item":{"name":"Missing URI"}}}
            """.utf8)
        )
        #expect(malformedItem.bestMatch == nil)
        #expect(malformedItem.albumItems.map(\.name) == ["Album Still Decoded"])

        let missingItem = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"type":"artist"}}"#.utf8)
        )
        #expect(missingItem.bestMatch == nil)

        let nullBestMatch = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":null}"#.utf8)
        )
        #expect(nullBestMatch.bestMatch == nil)

        let missingField = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data("{}".utf8)
        )
        #expect(missingField.bestMatch == nil)

        let defaultInit = SpotifySearchResponse()
        #expect(defaultInit.bestMatch == nil)
        #expect(defaultInit.trackItems.isEmpty)
    }

    @Test func searchBestMatchDecodesDocumentedItemsArrayFormatForAllFourTypes() throws {
        let trackResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"items":[{"type":"track","id":"bt","uri":"spotify:track:bt","name":"Best Track","duration_ms":2345}],"total":1}}"#.utf8)
        )
        switch trackResponse.bestMatch {
        case .track(let track):
            #expect(track.id == "bt")
            #expect(track.uri == "spotify:track:bt")
            #expect(track.name == "Best Track")
            #expect(track.durationMs == 2345)
        default:
            Issue.record("Expected track best_match from items array")
        }

        let artistResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"items":[{"type":"artist","id":"ba","name":"Best Artist"}],"total":1}}"#.utf8)
        )
        switch artistResponse.bestMatch {
        case .artist(let artist):
            #expect(artist.id == "ba")
            #expect(artist.name == "Best Artist")
        default:
            Issue.record("Expected artist best_match from items array")
        }

        let albumResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"items":[{"type":"album","id":"bal","name":"Best Album","artists":[{"name":"Best Artist"}]}],"total":1}}"#.utf8)
        )
        switch albumResponse.bestMatch {
        case .album(let album):
            #expect(album.id == "bal")
            #expect(album.name == "Best Album")
            #expect(album.artistNames == "Best Artist")
        default:
            Issue.record("Expected album best_match from items array")
        }

        let playlistResponse = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"best_match":{"items":[{"type":"playlist","id":"bp","name":"Best Playlist","items":{"total":7}}],"total":1}}"#.utf8)
        )
        switch playlistResponse.bestMatch {
        case .playlist(let playlist):
            #expect(playlist.id == "bp")
            #expect(playlist.name == "Best Playlist")
            #expect(playlist.tracks?.total == 7)
        default:
            Issue.record("Expected playlist best_match from items array")
        }

        let emptyItems = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"tracks":{"items":[{"uri":"spotify:track:t1","name":"Fallback"}]},"best_match":{"items":[],"total":0}}"#.utf8)
        )
        #expect(emptyItems.bestMatch == nil)
        #expect(emptyItems.trackItems.map(\.name) == ["Fallback"])

        let unknownArrayItem = try SpotifyWebAPIClient.decode(
            SpotifySearchResponse.self,
            from: Data(#"{"tracks":{"items":[{"uri":"spotify:track:t1","name":"Still Ok"}]},"best_match":{"items":[{"type":"episode","id":"e1","name":"Ep"}]}}"#.utf8)
        )
        #expect(unknownArrayItem.bestMatch == nil)
        #expect(unknownArrayItem.trackItems.map(\.name) == ["Still Ok"])
    }

    @Test func searchURLBuilderEncodesLiteralPlusInQuery() throws {
        let url = try #require(SpotifyWebAPIClient.searchURL(query: "C++ AC+DC"))
        #expect(url.absoluteString.contains("q=C%2B%2B%20AC%2BDC"))

        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["q"] == "C++ AC+DC")
        #expect(items["limit"] == "10")
    }

    @Test func playlistsAndLikedSongsURLBuilders() throws {
        let playlistsURL = try #require(SpotifyWebAPIClient.playlistsURL(offset: 50))
        let playlistsComponents = try #require(URLComponents(url: playlistsURL, resolvingAgainstBaseURL: false))
        let playlistsItems = Dictionary(uniqueKeysWithValues: (playlistsComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(playlistsComponents.path == "/v1/me/playlists")
        #expect(playlistsItems["limit"] == "50")
        #expect(playlistsItems["offset"] == "50")

        let likedURL = try #require(SpotifyWebAPIClient.likedSongsURL(offset: 100))
        let likedComponents = try #require(URLComponents(url: likedURL, resolvingAgainstBaseURL: false))
        let likedItems = Dictionary(uniqueKeysWithValues: (likedComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(likedComponents.path == "/v1/me/tracks")
        #expect(likedItems["limit"] == "50")
        #expect(likedItems["offset"] == "100")

        let likedAlbumsURL = try #require(SpotifyWebAPIClient.likedAlbumsURL(offset: 50))
        let likedAlbumsComponents = try #require(URLComponents(url: likedAlbumsURL, resolvingAgainstBaseURL: false))
        let likedAlbumsItems = Dictionary(uniqueKeysWithValues: (likedAlbumsComponents.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(likedAlbumsComponents.path == "/v1/me/albums")
        #expect(likedAlbumsItems["limit"] == "50")
        #expect(likedAlbumsItems["offset"] == "50")
    }

    @Test func playlistTracksURLFieldsProjection() throws {
        let url = try #require(SpotifyWebAPIClient.playlistTracksURL(playlistID: "pl123", offset: 50))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })

        #expect(components.path == "/v1/playlists/pl123/tracks")
        #expect(items["limit"] == "50")
        #expect(items["offset"] == "50")
        #expect(
            items["fields"]
                == "items(track(id,uri,name,duration_ms,artists(name),album(name,images))),next"
        )
    }

    @Test func libraryAndPlaybackURLBuilders() throws {
        let containsURL = try #require(SpotifyWebAPIClient.containsURL(trackID: "abc"))
        let containsComponents = try #require(URLComponents(url: containsURL, resolvingAgainstBaseURL: false))
        #expect(containsComponents.path == "/v1/me/library/contains")
        #expect(containsComponents.queryItems?.first(where: { $0.name == "uris" })?.value == "spotify:track:abc")

        let mutationURL = try #require(SpotifyWebAPIClient.tracksMutationURL(trackID: "xyz"))
        let mutationComponents = try #require(URLComponents(url: mutationURL, resolvingAgainstBaseURL: false))
        #expect(mutationComponents.path == "/v1/me/library")
        #expect(mutationComponents.queryItems?.first(where: { $0.name == "uris" })?.value == "spotify:track:xyz")

        let albumContainsURL = try #require(SpotifyWebAPIClient.albumContainsURL(albumID: "alb9"))
        let albumContainsComponents = try #require(URLComponents(url: albumContainsURL, resolvingAgainstBaseURL: false))
        #expect(albumContainsComponents.path == "/v1/me/library/contains")
        #expect(albumContainsComponents.queryItems?.first(where: { $0.name == "uris" })?.value == "spotify:album:alb9")

        let albumMutationURL = try #require(SpotifyWebAPIClient.albumsMutationURL(albumID: "alb9"))
        let albumMutationComponents = try #require(URLComponents(url: albumMutationURL, resolvingAgainstBaseURL: false))
        #expect(albumMutationComponents.path == "/v1/me/library")
        #expect(albumMutationComponents.queryItems?.first(where: { $0.name == "uris" })?.value == "spotify:album:alb9")

        let playURL = try #require(SpotifyWebAPIClient.playURL(deviceID: "device-42"))
        let playComponents = try #require(URLComponents(url: playURL, resolvingAgainstBaseURL: false))
        #expect(playComponents.path == "/v1/me/player/play")
        #expect(playComponents.queryItems?.first(where: { $0.name == "device_id" })?.value == "device-42")

        let shuffleURL = try #require(SpotifyWebAPIClient.shuffleURL(state: true, deviceID: "device-42"))
        let shuffleComponents = try #require(URLComponents(url: shuffleURL, resolvingAgainstBaseURL: false))
        #expect(shuffleComponents.path == "/v1/me/player/shuffle")
        #expect(shuffleComponents.queryItems?.first(where: { $0.name == "state" })?.value == "true")
        #expect(shuffleComponents.queryItems?.first(where: { $0.name == "device_id" })?.value == "device-42")

        let profile = SpotifyUserProfile(id: "alice", uri: "spotify:user:alice")
        #expect(profile.likedSongsCollectionURI == "spotify:user:alice:collection")
        #expect(SpotifyUserProfile(id: "  ", uri: nil).likedSongsCollectionURI == nil)
    }

    @Test func retryDelayParsing() throws {
        func response(headers: [String: String]) -> HTTPURLResponse {
            HTTPURLResponse(
                url: URL(string: "https://api.spotify.com/v1/me/tracks")!,
                statusCode: 429,
                httpVersion: nil,
                headerFields: headers
            )!
        }

        #expect(SpotifyWebAPIClient.retryDelay(from: response(headers: ["Retry-After": "0"])) == 0)
        #expect(SpotifyWebAPIClient.retryDelay(from: response(headers: ["Retry-After": " 2.5 "])) == 2.5)
        #expect(SpotifyWebAPIClient.retryDelay(from: response(headers: ["Retry-After": "-3"])) == 0)
        #expect(SpotifyWebAPIClient.retryDelay(from: response(headers: ["Retry-After": "9999"])) == 60)
        var components = DateComponents()
        components.year = 2026
        components.month = 10
        components.day = 21
        components.hour = 7
        components.minute = 27
        components.second = 50
        components.timeZone = TimeZone(secondsFromGMT: 0)
        let reference = Calendar(identifier: .gregorian).date(from: components)!
        #expect(
            SpotifyWebAPIClient.retryDelay(
                from: response(headers: ["Retry-After": "Wed, 21 Oct 2026 07:28:00 GMT"]),
                now: reference
            ) == 10
        )
        #expect(SpotifyWebAPIClient.retryDelay(from: response(headers: [:])) == nil)
    }
}
