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

    @Test func positionSyncRequiresValidPositionAndUpdatesDuration() {
        var lastURI: String?
        var lastDuration: UInt32 = 180_000
        var lastShuffle = false
        var lastRepeat: RepeatMode = .off

        func parse(_ text: String) -> [EngineEvent] {
            SoloistProtocol.parseEvents(
                from: text,
                lastTrackURI: &lastURI,
                lastDurationMs: &lastDuration,
                lastShuffle: &lastShuffle,
                lastRepeatMode: &lastRepeat
            )
        }

        // Missing or non-numeric position_ms must not be coerced to 0.
        #expect(parse(#"{"type":"position_sync","position":{"duration_ms":210000}}"#).isEmpty)
        #expect(parse(#"{"type":"position_sync","position":{"position_ms":"12"}}"#).isEmpty)
        #expect(parse(#"{"type":"position_sync","position":{"position_ms":true,"duration_ms":123}}"#).isEmpty)
        #expect(lastDuration == 180_000)

        // Nested position wins and updates the running duration.
        #expect(parse(#"{"type":"position_sync","position":{"position_ms":1234,"duration_ms":240000},"duration_ms":999}"#)
            == [.positionSync(positionMs: 1234, durationMs: 240_000)])
        #expect(lastDuration == 240_000)

        // Top-level duration_ms is used when the nested object omits it.
        #expect(parse(#"{"type":"position_sync","position":{"position_ms":1500},"duration_ms":250000}"#)
            == [.positionSync(positionMs: 1500, durationMs: 250_000)])
        #expect(lastDuration == 250_000)

        // Without any duration, the last known track duration is preserved.
        #expect(parse(#"{"type":"position_sync","position":{"position_ms":1600}}"#)
            == [.positionSync(positionMs: 1600, durationMs: 250_000)])
    }

    @Test func parserClampsOversizedNumbersAndRejectsBooleans() {
        var lastURI: String?
        var lastDuration: UInt32 = 0
        var lastShuffle = false
        var lastRepeat: RepeatMode = .off

        let oversized = SoloistProtocol.parseEvents(
            from: #"{"type":"position_sync","position":{"position_ms":5000000000,"duration_ms":9000000000}}"#,
            lastTrackURI: &lastURI,
            lastDurationMs: &lastDuration,
            lastShuffle: &lastShuffle,
            lastRepeatMode: &lastRepeat
        )
        #expect(oversized == [.positionSync(positionMs: UInt32.max, durationMs: UInt32.max)])
        #expect(lastDuration == UInt32.max)

        let booleans = SoloistProtocol.parseEvents(
            from: #"{"type":"position_sync","position":{"position_ms":true,"duration_ms":true}}"#,
            lastTrackURI: &lastURI,
            lastDurationMs: &lastDuration,
            lastShuffle: &lastShuffle,
            lastRepeatMode: &lastRepeat
        )
        #expect(booleans.isEmpty)

        let boolDurationTrack = SoloistProtocol.parseEvents(
            from: #"{"type":"playback_state","status":"playing","item":{"uri":"spotify:track:booldur","duration_ms":true}}"#,
            lastTrackURI: &lastURI,
            lastDurationMs: &lastDuration,
            lastShuffle: &lastShuffle,
            lastRepeatMode: &lastRepeat
        )
        #expect(boolDurationTrack.contains(.trackChanged(EngineTrack(
            uri: "spotify:track:booldur",
            title: "",
            artist: "",
            album: "",
            artworkURL: "",
            durationMs: 0
        ))))
    }

    @Test func partialOptionsPreserveOmittedShuffleAndRepeat() {
        var lastURI: String?
        var lastDuration: UInt32 = 0
        var lastShuffle = false
        var lastRepeat: RepeatMode = .off

        func parse(_ text: String) -> [EngineEvent] {
            SoloistProtocol.parseEvents(
                from: text,
                lastTrackURI: &lastURI,
                lastDurationMs: &lastDuration,
                lastShuffle: &lastShuffle,
                lastRepeatMode: &lastRepeat
            )
        }

        #expect(parse(#"{"type":"options_changed","options":{"shuffle":true,"repeat":"track"}}"#)
            == [.modesChanged(shuffle: true, repeatMode: .track)])

        // A partial shuffle update keeps the previous repeat mode.
        #expect(parse(#"{"type":"options_changed","options":{"shuffle":false}}"#)
            == [.modesChanged(shuffle: false, repeatMode: .track)])

        // A partial repeat update keeps the previous shuffle flag.
        #expect(parse(#"{"type":"options_changed","options":{"repeat":"context"}}"#)
            == [.modesChanged(shuffle: false, repeatMode: .context)])

        // Legacy boolean flags still update repeat state.
        #expect(parse(#"{"type":"options_changed","options":{"repeating_track":false,"repeating_context":false}}"#)
            == [.modesChanged(shuffle: false, repeatMode: .off)])

        #expect(parse(#"{"type":"options_changed","options":{"shuffle":true,"repeat":"context"}}"#)
            == [.modesChanged(shuffle: true, repeatMode: .context)])

        // Partial options inside playback snapshots preserve omitted fields too.
        #expect(parse(#"{"type":"playback_state","status":"playing","options":{"shuffle":false}}"#)
            == [.playbackState(.playing, positionMs: nil, durationMs: 0),
                .modesChanged(shuffle: false, repeatMode: .context)])

        #expect(parse(#"{"type":"playback_state","status":"playing","options":{"repeat":"track"}}"#)
            == [.playbackState(.playing, positionMs: nil, durationMs: 0),
                .modesChanged(shuffle: false, repeatMode: .track)])
    }

    @Test func trackChangeDoesNotCarryOverPreviousTrackDuration() {
        var lastURI: String?
        var lastDuration: UInt32 = 0
        var lastShuffle = false
        var lastRepeat: RepeatMode = .off

        func parse(_ text: String) -> [EngineEvent] {
            SoloistProtocol.parseEvents(
                from: text,
                lastTrackURI: &lastURI,
                lastDurationMs: &lastDuration,
                lastShuffle: &lastShuffle,
                lastRepeatMode: &lastRepeat
            )
        }

        let first = parse(#"{"type":"playback_state","status":"playing","item":{"uri":"spotify:track:first","duration_ms":200000}}"#)
        #expect(first.contains(.playbackState(.playing, positionMs: nil, durationMs: 200_000)))
        #expect(lastDuration == 200_000)

        // New track without a duration must clear the previous track's duration.
        let second = parse(#"{"type":"playback_state","status":"playing","item":{"uri":"spotify:track:second"}}"#)
        #expect(second.contains(.trackChanged(EngineTrack(
            uri: "spotify:track:second",
            title: "",
            artist: "",
            album: "",
            artworkURL: "",
            durationMs: 0
        ))))
        #expect(second.contains(.playbackState(.playing, positionMs: nil, durationMs: 0)))
        #expect(lastDuration == 0)

        // A later same-track snapshot still fills in the duration once known.
        let third = parse(#"{"type":"playback_changed","status":"paused","item":{"uri":"spotify:track:second","duration_ms":123000}}"#)
        #expect(third == [.playbackState(.paused, positionMs: nil, durationMs: 123_000)])
        #expect(lastDuration == 123_000)
    }

    @Test func repeatCommandsEnableTargetBeforeDisablingOtherMode() {
        let trackToContext = SoloistProtocol.repeatCommands(from: .track, to: .context)
        #expect(trackToContext.map(\.command) == ["set_repeat_context", "set_repeat_track"])
        #expect(trackToContext.map(\.enabled) == [true, false])

        let contextToTrack = SoloistProtocol.repeatCommands(from: .context, to: .track)
        #expect(contextToTrack.map(\.command) == ["set_repeat_track", "set_repeat_context"])
        #expect(contextToTrack.map(\.enabled) == [true, false])

        let offToContext = SoloistProtocol.repeatCommands(from: .off, to: .context)
        #expect(offToContext.map(\.command) == ["set_repeat_context"])
        #expect(offToContext.map(\.enabled) == [true])

        let contextToOff = SoloistProtocol.repeatCommands(from: .context, to: .off)
        #expect(contextToOff.map(\.command) == ["set_repeat_context"])
        #expect(contextToOff.map(\.enabled) == [false])

        #expect(SoloistProtocol.repeatCommands(from: .off, to: .off).isEmpty)
    }

    @Test func logLineBufferHandlesSplitChunksAndDeviceIDParsing() {
        let buffer = LogLineBuffer()
        #expect(buffer.append(Data("starting device_i".utf8)).isEmpty)
        #expect(buffer.append(Data("d=fake-123 more\nnext line".utf8))
            == ["starting device_id=fake-123 more"])
        #expect(EngineBridge.parseDeviceID(from: "starting device_id=fake-123 more") == "fake-123")
        #expect(EngineBridge.parseDeviceID(from: "device_id=fake-123, extra") == "fake-123")
        #expect(EngineBridge.parseDeviceID(from: "no id here") == nil)

        #expect(buffer.append(Data("\r\n".utf8)) == ["next line"])
        #expect(buffer.append(Data("tail".utf8)).isEmpty)
        #expect(buffer.takeRemainder() == "tail")
        #expect(buffer.takeRemainder() == nil)
    }

    @Test func deviceChangedEventParsesActiveStateAndDeviceNames() {
        var lastURI: String?
        var lastDuration: UInt32 = 0
        var lastShuffle = false
        var lastRepeat: RepeatMode = .off

        func parse(_ text: String) -> [EngineEvent] {
            SoloistProtocol.parseEvents(
                from: text,
                lastTrackURI: &lastURI,
                lastDurationMs: &lastDuration,
                lastShuffle: &lastShuffle,
                lastRepeatMode: &lastRepeat
            )
        }

        #expect(parse(#"{"type":"device_changed","is_active":true,"device_name":"Kitchen Speaker"}"#)
            == [.deviceChanged(deviceName: "Kitchen Speaker", isActive: true)])
        #expect(parse(#"{"type":"device_changed","is_active":false,"active_device_name":"Phone"}"#)
            == [.deviceChanged(deviceName: "Phone", isActive: false)])
        #expect(parse(#"{"type":"device_changed","is_active":true,"device":{"name":"PicoSpot"}}"#)
            == [.deviceChanged(deviceName: "PicoSpot", isActive: true)])
        #expect(parse(#"{"type":"device_changed","device_name":"No Flag"}"#)
            == [.deviceChanged(deviceName: "No Flag", isActive: false)])
        #expect(parse(#"{"type":"device_changed","is_active":"yes"}"#)
            == [.deviceChanged(deviceName: nil, isActive: false)])

        // `is_active` on playback snapshots also surfaces a deviceChanged event.
        let stateEvents = parse(#"{"type":"playback_state","status":"playing","is_active":true,"device_name":"MacBook"}"#)
        #expect(stateEvents.contains(.playbackState(.playing, positionMs: nil, durationMs: 0)))
        #expect(stateEvents.contains(.deviceChanged(deviceName: "MacBook", isActive: true)))

        let changedEvents = parse(#"{"type":"playback_changed","status":"paused","is_active":false,"active_device_name":"iPhone"}"#)
        #expect(changedEvents.contains(.playbackState(.paused, positionMs: nil, durationMs: 0)))
        #expect(changedEvents.contains(.deviceChanged(deviceName: "iPhone", isActive: false)))

        // Without a Bool `is_active`, snapshots do not emit deviceChanged.
        let plainSnapshot = parse(#"{"type":"playback_state","status":"playing","is_active":"yes"}"#)
        #expect(plainSnapshot == [.playbackState(.playing, positionMs: nil, durationMs: 0)])
    }
}
