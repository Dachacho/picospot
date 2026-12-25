import Foundation
import Testing
@testable import PicoSpot

@Suite @MainActor struct EngineBridgeLifecycleTests {
    @Test func playbackCommandsBeforeConnectReturnFalse() {
        let bridge = EngineBridge(onEvent: { _ in })
        defer { bridge.shutdown() }

        #expect(!bridge.playPause())
        #expect(!bridge.play())
        #expect(!bridge.pause())
        #expect(!bridge.next())
        #expect(!bridge.previous())
        #expect(!bridge.seek(positionMs: 12_000))
        #expect(!bridge.setVolume(32_768))
        #expect(!bridge.setShuffle(true))
        #expect(!bridge.setRepeat(.context))
        #expect(!bridge.playURI("spotify:track:4cOdK2wGLETKBW3PvgPWqT"))
    }

    @Test func shutdownIsIdempotent() {
        let bridge = EngineBridge(onEvent: { _ in })
        bridge.shutdown()
        bridge.shutdown()
        #expect(!bridge.isConnected)
        #expect(!bridge.play())
    }

    @Test func soloistVolumeMappingRoundTrips() {
        #expect(SoloistProtocol.volumePercent(from: 0) == 0)
        #expect(SoloistProtocol.volumePercent(from: UInt16.max) == 100)
        #expect(SoloistProtocol.volumePercent(from: 52_428) == 80)
        #expect(SoloistProtocol.rawVolume(from: 0) == 0)
        #expect(SoloistProtocol.rawVolume(from: 100) == UInt16.max)
        #expect(SoloistProtocol.rawVolume(from: 150) == UInt16.max)
        #expect(SoloistProtocol.rawVolume(from: -10) == 0)
    }

    @Test func soloistCommandEncodingMatchesSpec() throws {
        let encoded = try #require(
            SoloistProtocol.encodeCommand("play", extra: ["uri": "spotify:track:abc"])
        )
        let dict = try #require(
            JSONSerialization.jsonObject(with: Data(encoded.utf8)) as? [String: Any]
        )
        #expect(dict["type"] as? String == "command")
        #expect(dict["command"] as? String == "play")
        #expect(dict["uri"] as? String == "spotify:track:abc")
    }

    @Test func soloistEventParserDecodesAuthAndPlaybackSnapshot() {
        var lastURI: String?
        var lastDuration: UInt32 = 0

        let authEvents = SoloistProtocol.parseEvents(
            from: #"{"type":"auth_state","logged_in":true}"#,
            lastTrackURI: &lastURI,
            lastDurationMs: &lastDuration
        )
        #expect(authEvents == [.authStateChanged(loggedIn: true)])

        let snapshot = """
        {
          "type": "playback_state",
          "status": "playing",
          "volume": 80,
          "position": { "position_ms": 45000, "timestamp_ms": 1717000000000, "speed": 1 },
          "options": { "shuffle": true, "repeat": "context" },
          "item": {
            "uri": "spotify:track:2JRo0gjbX4GrCqBYdRohoo",
            "entity_type": "track",
            "decorations": {
              "identity": { "name": "Never Gonna Give You Up" },
              "playback": { "duration_ms": 213000 },
              "visual_identity": {
                "cover": [{ "url": "https://i.scdn.co/image/test", "size": "default" }]
              },
              "creators": [
                { "entity": { "decorations": { "identity": { "name": "Rick Astley" } } } }
              ],
              "parent": {
                "entity": { "decorations": { "identity": { "name": "Whenever You Need Somebody" } } }
              }
            }
          }
        }
        """

        let events = SoloistProtocol.parseEvents(
            from: snapshot,
            lastTrackURI: &lastURI,
            lastDurationMs: &lastDuration
        )

        #expect(events.contains(.trackChanged(EngineTrack(
            uri: "spotify:track:2JRo0gjbX4GrCqBYdRohoo",
            title: "Never Gonna Give You Up",
            artist: "Rick Astley",
            album: "Whenever You Need Somebody",
            artworkURL: "https://i.scdn.co/image/test",
            durationMs: 213_000
        ))))
        #expect(events.contains(.playbackState(.playing, positionMs: 45_000, durationMs: 213_000)))
        #expect(events.contains(.volumeChanged(SoloistProtocol.rawVolume(from: 80))))
        #expect(events.contains(.modesChanged(shuffle: true, repeatMode: .context)))

        // `playback_changed` omits `position` and must emit `positionMs: nil` (never 0).
        let changedEvents = SoloistProtocol.parseEvents(
            from: #"{"type":"playback_changed","status":"paused"}"#,
            lastTrackURI: &lastURI,
            lastDurationMs: &lastDuration
        )
        #expect(changedEvents == [.playbackState(.paused, positionMs: nil, durationMs: 213_000)])

        // `options_changed` updates shuffle/repeat independently of `playback_state`.
        let optionsEvents = SoloistProtocol.parseEvents(
            from: #"{"type":"options_changed","options":{"shuffle":false,"repeat":"track"}}"#,
            lastTrackURI: &lastURI,
            lastDurationMs: &lastDuration
        )
        #expect(optionsEvents == [.modesChanged(shuffle: false, repeatMode: .track)])
    }
}
