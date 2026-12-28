import AppKit
import MediaPlayer
import Testing
@testable import PicoSpot

@Suite(.serialized)
@MainActor
struct MediaKeyControllerTests {
    private func makeTrack(
        uri: String = "spotify:track:abc123",
        title: String = "Song",
        artist: String = "Artist",
        album: String = "Album",
        durationMs: UInt32 = 180_000
    ) -> EngineTrack {
        EngineTrack(
            uri: uri,
            title: title,
            artist: artist,
            album: album,
            artworkURL: "https://example.com/cover.jpg",
            durationMs: durationMs
        )
    }

    private func makeImage() -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16))
    }

    @Test("Unsupported remote commands are explicitly disabled")
    func unsupportedCommandsDisabled() {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }
        let center = MPRemoteCommandCenter.shared()

        #expect(center.skipForwardCommand.isEnabled == false)
        #expect(center.skipBackwardCommand.isEnabled == false)
        #expect(center.seekForwardCommand.isEnabled == false)
        #expect(center.seekBackwardCommand.isEnabled == false)
        #expect(center.changePlaybackRateCommand.isEnabled == false)
        #expect(center.ratingCommand.isEnabled == false)
        #expect(center.dislikeCommand.isEnabled == false)
        #expect(center.bookmarkCommand.isEnabled == false)

        #expect(center.playCommand.isEnabled)
        #expect(center.pauseCommand.isEnabled)
        #expect(center.togglePlayPauseCommand.isEnabled)
        #expect(center.nextTrackCommand.isEnabled)
        #expect(center.previousTrackCommand.isEnabled)
        #expect(center.changePlaybackPositionCommand.isEnabled)
        #expect(center.likeCommand.isEnabled)
        #expect(center.changeShuffleModeCommand.isEnabled)
        #expect(center.changeRepeatModeCommand.isEnabled)
    }

    @Test("Atomic updateTrack builds complete Now Playing snapshot in one push")
    func atomicNowPlayingSnapshot() {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }

        var track = makeTrack(artist: "", album: "")
        track = EngineTrack(
            uri: track.uri,
            title: track.title,
            artist: track.artist,
            album: track.album,
            artworkURL: track.artworkURL,
            durationMs: track.durationMs
        )
        let image = makeImage()
        controller.updateTrack(track, artwork: image, isLiked: true)

        #expect(controller.pushCount == 1)
        #expect(controller.snapshotGeneration == 1)

        let info = controller.buildNowPlayingInfo()
        #expect(info != nil)
        #expect(info?[MPMediaItemPropertyTitle] as? String == "Song")
        #expect(info?[MPMediaItemPropertyArtist] == nil)
        #expect(info?[MPMediaItemPropertyAlbumTitle] == nil)
        #expect(info?[MPMediaItemPropertyPlaybackDuration] as? Double == 180.0)
        #expect(info?[MPNowPlayingInfoPropertyMediaType] as? UInt == MPNowPlayingInfoMediaType.audio.rawValue)
        #expect(info?[MPNowPlayingInfoPropertyIsLiveStream] as? Bool == false)
        #expect(info?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String == "spotify:track:abc123")
        #expect(info?[MPMediaItemPropertyArtwork] is MPMediaItemArtwork)
        #expect(MPRemoteCommandCenter.shared().likeCommand.isActive)
    }

    @Test("Non-empty artist, album and URI are included in snapshot")
    func fullMetadataSnapshot() {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }

        controller.updateTrack(makeTrack())
        let info = controller.buildNowPlayingInfo()
        #expect(info?[MPMediaItemPropertyArtist] as? String == "Artist")
        #expect(info?[MPMediaItemPropertyAlbumTitle] as? String == "Album")
        #expect(info?[MPNowPlayingInfoPropertyExternalContentIdentifier] as? String == "spotify:track:abc123")
        #expect(info?[MPMediaItemPropertyArtwork] == nil)
    }

    @Test("Shuffle, repeat and like state update remote commands")
    func remoteCommandStateUpdates() {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }
        let center = MPRemoteCommandCenter.shared()

        controller.setShuffle(true)
        #expect(center.changeShuffleModeCommand.currentShuffleType == .items)
        controller.setShuffle(false)
        #expect(center.changeShuffleModeCommand.currentShuffleType == .off)

        controller.setRepeatMode(.off)
        #expect(center.changeRepeatModeCommand.currentRepeatType == .off)
        controller.setRepeatMode(.context)
        #expect(center.changeRepeatModeCommand.currentRepeatType == .all)
        controller.setRepeatMode(.track)
        #expect(center.changeRepeatModeCommand.currentRepeatType == .one)

        controller.setLiked(true)
        #expect(center.likeCommand.isActive)
        controller.setLiked(false)
        #expect(center.likeCommand.isActive == false)
    }

    @Test("Forced position publish bypasses drift suppression while minor drift stays suppressed")
    func forcedPositionPublishesImmediately() {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }

        controller.updateTrack(makeTrack(durationMs: 120_000))
        controller.setPlaybackState(.playing)
        let baseline = controller.pushCount

        controller.setPosition(10_000, durationMs: 120_000)
        #expect(controller.pushCount == baseline + 1)
        #expect(controller.buildNowPlayingInfo()?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 10.0)

        // 500ms drift while playing is within the 1500ms suppression window.
        controller.setPosition(10_500, durationMs: 120_000)
        #expect(controller.pushCount == baseline + 1)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 10.0)

        // Forced publish (seek/transition) pushes immediately with clamped elapsed time.
        controller.setPosition(10_500, durationMs: 120_000, force: true)
        #expect(controller.pushCount == baseline + 2)
        #expect(controller.buildNowPlayingInfo()?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 10.5)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double == 10.5)

        // Position beyond duration is clamped to [0, durationMs].
        controller.setPosition(999_000, durationMs: 120_000, force: true)
        let clamped = controller.buildNowPlayingInfo()?[MPNowPlayingInfoPropertyElapsedPlaybackTime] as? Double
        #expect(clamped == 120.0)
    }

    @Test("Position seek command is disabled when duration is unknown or no track")
    func positionCommandRequiresDurationAndTrack() {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }
        let center = MPRemoteCommandCenter.shared()

        controller.updateTrack(makeTrack(durationMs: 0))
        #expect(center.changePlaybackPositionCommand.isEnabled == false)

        controller.setPosition(5_000, durationMs: 0, force: true)
        #expect(center.changePlaybackPositionCommand.isEnabled == false)

        controller.updateTrack(makeTrack(durationMs: 60_000))
        #expect(center.changePlaybackPositionCommand.isEnabled)
    }

    @Test("clear clears Now Playing info and disables transport commands; updates re-enable")
    func clearDisablesTransport() {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }
        let center = MPRemoteCommandCenter.shared()

        controller.updateTrack(makeTrack(), artwork: makeImage(), isLiked: true)
        controller.setPlaybackState(.playing)
        #expect(controller.buildNowPlayingInfo() != nil)

        controller.clear()
        #expect(controller.buildNowPlayingInfo() == nil)
        #expect(MPNowPlayingInfoCenter.default().nowPlayingInfo == nil)
        #expect(center.playCommand.isEnabled == false)
        #expect(center.pauseCommand.isEnabled == false)
        #expect(center.togglePlayPauseCommand.isEnabled == false)
        #expect(center.nextTrackCommand.isEnabled == false)
        #expect(center.previousTrackCommand.isEnabled == false)
        #expect(center.changePlaybackPositionCommand.isEnabled == false)
        #expect(center.likeCommand.isEnabled == false)
        #expect(center.changeShuffleModeCommand.isEnabled == false)
        #expect(center.changeRepeatModeCommand.isEnabled == false)
        #expect(center.likeCommand.isActive == false)

        controller.setPlaybackState(.paused)
        #expect(center.playCommand.isEnabled)
        #expect(center.pauseCommand.isEnabled)
        #expect(center.togglePlayPauseCommand.isEnabled)
        #expect(center.nextTrackCommand.isEnabled)
        #expect(center.previousTrackCommand.isEnabled)
        #expect(center.likeCommand.isEnabled)
        #expect(center.changeShuffleModeCommand.isEnabled)
        #expect(center.changeRepeatModeCommand.isEnabled)
        // No track yet, so seek remains disabled.
        #expect(center.changePlaybackPositionCommand.isEnabled == false)

        controller.updateTrack(makeTrack(durationMs: 90_000))
        #expect(center.changePlaybackPositionCommand.isEnabled)
        #expect(center.playCommand.isEnabled)
        #expect(controller.buildNowPlayingInfo() != nil)
    }

    @Test("MPMediaItemArtwork request handler returns an isolated NSImage backed by the same CGImage")
    func mediaArtworkHandlerIsolatesNSImageFromMainThreadCache() throws {
        let controller = MediaKeyController()
        defer { controller.unregisterCommands() }

        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let ctx = try #require(CGContext(
            data: nil,
            width: 128,
            height: 128,
            bitsPerComponent: 8,
            bytesPerRow: 128 * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        ctx.setFillColor(red: 1, green: 0, blue: 0, alpha: 1)
        ctx.fill(CGRect(x: 0, y: 0, width: 128, height: 128))
        let cg = try #require(ctx.makeImage())
        let original = NSImage(cgImage: cg, size: NSSize(width: 128, height: 128))

        controller.updateTrack(makeTrack(), artwork: original, isLiked: false)
        let info = try #require(controller.buildNowPlayingInfo())
        let mediaArtwork = try #require(info[MPMediaItemPropertyArtwork] as? MPMediaItemArtwork)
        let rendered = try #require(mediaArtwork.image(at: CGSize(width: 128, height: 128)))

        #expect(rendered !== original)
        #expect(rendered.size == NSSize(width: 128, height: 128))
    }
}
