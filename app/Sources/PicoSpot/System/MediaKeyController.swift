import AppKit
import MediaPlayer

/// Integrates with F7/F8/F9 media keys, AirPods, Lock Screen and Control Center.
@MainActor
final class MediaKeyController: NSObject {
    var onPlay: (() -> Bool)?
    var onPause: (() -> Bool)?
    var onPlayPause: (() -> Bool)?
    var onNext: (() -> Bool)?
    var onPrevious: (() -> Bool)?
    var onSeek: ((UInt32) -> Bool)?

    private var title: String?
    private var artist: String?
    private var album: String?
    private var durationMs: UInt32 = 0
    private var elapsedMs: UInt32 = 0
    private var playbackState: PlaybackState = .stopped
    private var artwork: NSImage?
    private var cachedMediaArtwork: MPMediaItemArtwork?
    private var lastPushedPositionDate: Date?
    private var lastPushedPositionMs: UInt32 = 0
    private var commandsRegistered = false

    override init() {
        super.init()
        registerCommands()
    }

    func registerCommands() {
        guard !commandsRegistered else { return }
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.isEnabled = true
        center.playCommand.addTarget(self, action: #selector(handlePlay(_:)))

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget(self, action: #selector(handlePause(_:)))

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget(self, action: #selector(handleTogglePlayPause(_:)))

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget(self, action: #selector(handleNext(_:)))

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget(self, action: #selector(handlePrevious(_:)))

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget(self, action: #selector(handleChangePosition(_:)))

        commandsRegistered = true
    }

    func unregisterCommands() {
        guard commandsRegistered else { return }
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.removeTarget(self)
        center.pauseCommand.removeTarget(self)
        center.togglePlayPauseCommand.removeTarget(self)
        center.nextTrackCommand.removeTarget(self)
        center.previousTrackCommand.removeTarget(self)
        center.changePlaybackPositionCommand.removeTarget(self)
        commandsRegistered = false
    }

    // MARK: Now Playing Info

    func updateTrack(_ track: EngineTrack?) {
        title = track?.title
        artist = track?.artist
        album = track?.album
        durationMs = track?.durationMs ?? 0
        elapsedMs = 0
        artwork = nil
        cachedMediaArtwork = nil
        pushNowPlayingInfo()
    }

    func setArtwork(_ image: NSImage?) {
        artwork = image
        cachedMediaArtwork = image.map { Self.makeMediaArtwork(for: $0) }
        pushNowPlayingInfo()
    }

    func setPlaybackState(_ state: PlaybackState) {
        let changed = playbackState != state
        playbackState = state
        guard changed else { return }
        MPNowPlayingInfoCenter.default().playbackState = Self.nowPlayingState(for: state)
        pushNowPlayingInfo()
    }

    func setPosition(_ positionMs: UInt32, durationMs: UInt32) {
        let durationChanged = durationMs > 0 && durationMs != self.durationMs
        if durationMs > 0 {
            self.durationMs = durationMs
        }
        elapsedMs = positionMs
        if !durationChanged, let lastDate = lastPushedPositionDate {
            let expectedMs: Double
            if playbackState == .playing {
                expectedMs = Double(lastPushedPositionMs) + Date().timeIntervalSince(lastDate) * 1000.0
            } else {
                expectedMs = Double(lastPushedPositionMs)
            }
            if abs(Double(positionMs) - expectedMs) < 1500.0 {
                return
            }
        }
        pushNowPlayingInfo()
    }

    func clear() {
        title = nil
        artist = nil
        album = nil
        durationMs = 0
        elapsedMs = 0
        artwork = nil
        cachedMediaArtwork = nil
        lastPushedPositionDate = nil
        lastPushedPositionMs = 0
        playbackState = .stopped
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    private func pushNowPlayingInfo() {
        guard let title, !title.isEmpty else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            lastPushedPositionDate = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyArtist: artist ?? "",
            MPMediaItemPropertyAlbumTitle: album ?? "",
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(elapsedMs) / 1000.0,
            MPNowPlayingInfoPropertyPlaybackRate: playbackState == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
        ]
        if let cachedMediaArtwork {
            info[MPMediaItemPropertyArtwork] = cachedMediaArtwork
        }
        lastPushedPositionDate = Date()
        lastPushedPositionMs = elapsedMs
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = Self.nowPlayingState(for: playbackState)
    }

    private final class SendableImageBox: @unchecked Sendable {
        let image: NSImage
        init(_ image: NSImage) { self.image = image }
    }

    /// Creates `MPMediaItemArtwork` outside `@MainActor` so `MPNowPlayingInfoCenter`
    /// can safely invoke the request handler on its internal background queue.
    nonisolated private static func makeMediaArtwork(for image: NSImage) -> MPMediaItemArtwork {
        let box = SendableImageBox(image)
        return MPMediaItemArtwork(boundsSize: image.size) { _ in
            box.image
        }
    }

    private static func nowPlayingState(for state: PlaybackState) -> MPNowPlayingPlaybackState {
        switch state {
        case .playing:
            return .playing
        case .paused, .loading:
            return .paused
        case .stopped:
            return .stopped
        }
    }

    // MARK: Remote Command Handlers

    @objc private func handlePlay(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        (onPlay?() ?? false) ? .success : .commandFailed
    }

    @objc private func handlePause(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        (onPause?() ?? false) ? .success : .commandFailed
    }

    @objc private func handleTogglePlayPause(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        (onPlayPause?() ?? false) ? .success : .commandFailed
    }

    @objc private func handleNext(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        (onNext?() ?? false) ? .success : .commandFailed
    }

    @objc private func handlePrevious(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        (onPrevious?() ?? false) ? .success : .commandFailed
    }

    @objc private func handleChangePosition(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
            return .commandFailed
        }
        let positionTime = positionEvent.positionTime
        guard positionTime.isFinite, positionTime >= 0 else {
            return .commandFailed
        }
        let ms = UInt32(min(Double(UInt32.max), positionTime * 1000.0))
        elapsedMs = ms
        return (onSeek?(ms) ?? false) ? .success : .commandFailed
    }
}
