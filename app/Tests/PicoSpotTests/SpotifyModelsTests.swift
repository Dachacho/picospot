import Foundation
import Testing
@testable import PicoSpot

@Suite struct SpotifyModelsTests {
    // MARK: Decoding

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
        #expect(items["type"] == "track,album,artist")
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

        let playURL = try #require(SpotifyWebAPIClient.playURL(deviceID: "device-42"))
        let playComponents = try #require(URLComponents(url: playURL, resolvingAgainstBaseURL: false))
        #expect(playComponents.path == "/v1/me/player/play")
        #expect(playComponents.queryItems?.first(where: { $0.name == "device_id" })?.value == "device-42")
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
