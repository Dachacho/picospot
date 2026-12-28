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
    var onToggleLike: (() -> Bool)?
    var onSetShuffle: ((Bool) -> Bool)?
    var onSetRepeat: ((RepeatMode) -> Bool)?

    private var title: String?
    private var artist: String?
    private var album: String?
    private var uri: String?
    private var durationMs: UInt32 = 0
    private var elapsedMs: UInt32 = 0
    private var playbackState: PlaybackState = .stopped
    private var artwork: NSImage?
    private var cachedMediaArtwork: MPMediaItemArtwork?
    private var isLiked = false
    private var lastPushedPositionDate: Date?
    private var lastPushedPositionMs: UInt32 = 0
    private var commandsRegistered = false

    /// Monotonic counters for verifying snapshot pushes in unit tests.
    private(set) var snapshotGeneration: UInt64 = 0
    private(set) var pushCount: Int = 0

    private var hasTrack: Bool {
        guard let title else { return false }
        return !title.isEmpty
    }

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

        center.likeCommand.isEnabled = true
        center.likeCommand.isActive = isLiked
        center.likeCommand.addTarget(self, action: #selector(handleToggleLike(_:)))

        center.changeShuffleModeCommand.isEnabled = true
        center.changeShuffleModeCommand.currentShuffleType = .off
        center.changeShuffleModeCommand.addTarget(self, action: #selector(handleChangeShuffle(_:)))

        center.changeRepeatModeCommand.isEnabled = true
        center.changeRepeatModeCommand.currentRepeatType = .off
        center.changeRepeatModeCommand.addTarget(self, action: #selector(handleChangeRepeat(_:)))

        // Explicitly disable unsupported commands so Control Center, AirPods and
        // Lock Screen never display ghost or displacing controls.
        center.skipForwardCommand.isEnabled = false
        center.skipBackwardCommand.isEnabled = false
        center.seekForwardCommand.isEnabled = false
        center.seekBackwardCommand.isEnabled = false
        center.changePlaybackRateCommand.isEnabled = false
        center.ratingCommand.isEnabled = false
        center.dislikeCommand.isEnabled = false
        center.bookmarkCommand.isEnabled = false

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
        center.likeCommand.removeTarget(self)
        center.changeShuffleModeCommand.removeTarget(self)
        center.changeRepeatModeCommand.removeTarget(self)
        commandsRegistered = false
    }

    // MARK: Command State

    /// Enables or disables every transport, like, mode and seek command.
    func setTransportEnabled(_ enabled: Bool) {
        let center = MPRemoteCommandCenter.shared()
        center.playCommand.isEnabled = enabled
        center.pauseCommand.isEnabled = enabled
        center.togglePlayPauseCommand.isEnabled = enabled
        center.nextTrackCommand.isEnabled = enabled
        center.previousTrackCommand.isEnabled = enabled
        center.likeCommand.isEnabled = enabled
        center.changeShuffleModeCommand.isEnabled = enabled
        center.changeRepeatModeCommand.isEnabled = enabled
        center.changePlaybackPositionCommand.isEnabled = enabled && hasTrack && durationMs > 0
    }

    func setLiked(_ liked: Bool) {
        isLiked = liked
        MPRemoteCommandCenter.shared().likeCommand.isActive = liked
    }

    func setShuffle(_ enabled: Bool) {
        MPRemoteCommandCenter.shared().changeShuffleModeCommand.currentShuffleType = enabled ? .items : .off
    }

    func setRepeatMode(_ mode: RepeatMode) {
        let repeatType: MPRepeatType
        switch mode {
        case .off:
            repeatType = .off
        case .context:
            repeatType = .all
        case .track:
            repeatType = .one
        }
        MPRemoteCommandCenter.shared().changeRepeatModeCommand.currentRepeatType = repeatType
    }

    // MARK: Now Playing Info

    /// Atomic snapshot update: track metadata, artwork and liked state are applied
    /// together and published with a single Now Playing push.
    func updateTrack(_ track: EngineTrack?, artwork: NSImage? = nil, isLiked: Bool? = nil) {
        title = track?.title
        artist = track?.artist
        album = track?.album
        uri = track?.uri
        durationMs = track?.durationMs ?? 0
        elapsedMs = 0
        self.artwork = artwork
        cachedMediaArtwork = artwork.map { makeMediaArtwork(for: $0) }
        let liked = isLiked ?? false
        self.isLiked = liked
        MPRemoteCommandCenter.shared().likeCommand.isActive = liked
        lastPushedPositionDate = nil
        lastPushedPositionMs = 0
        if track != nil {
            setTransportEnabled(true)
        } else {
            setTransportEnabled(false)
        }
        pushNowPlayingInfo()
    }

    func setArtwork(_ image: NSImage?) {
        artwork = image
        cachedMediaArtwork = image.map { makeMediaArtwork(for: $0) }
        pushNowPlayingInfo()
    }

    func setPlaybackState(_ state: PlaybackState) {
        let changed = playbackState != state
        playbackState = state
        if state == .playing || state == .paused {
            setTransportEnabled(true)
        }
        guard changed else { return }
        MPNowPlayingInfoCenter.default().playbackState = Self.nowPlayingState(for: state)
        pushNowPlayingInfo()
    }

    func setPosition(_ positionMs: UInt32, durationMs: UInt32, force: Bool = false) {
        let durationChanged = durationMs > 0 && durationMs != self.durationMs
        if durationMs > 0 {
            self.durationMs = durationMs
        }
        let effectiveDuration = self.durationMs
        let clampedPosition = effectiveDuration > 0 ? min(positionMs, effectiveDuration) : positionMs
        elapsedMs = clampedPosition
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = hasTrack && effectiveDuration > 0

        if !force, !durationChanged, let lastDate = lastPushedPositionDate {
            let expectedMs: Double
            if playbackState == .playing {
                expectedMs = Double(lastPushedPositionMs) + Date().timeIntervalSince(lastDate) * 1000.0
            } else {
                expectedMs = Double(lastPushedPositionMs)
            }
            if abs(Double(clampedPosition) - expectedMs) < 1500.0 {
                return
            }
        }
        pushNowPlayingInfo()
    }

    func clear() {
        title = nil
        artist = nil
        album = nil
        uri = nil
        durationMs = 0
        elapsedMs = 0
        artwork = nil
        cachedMediaArtwork = nil
        isLiked = false
        lastPushedPositionDate = nil
        lastPushedPositionMs = 0
        playbackState = .stopped
        setTransportEnabled(false)
        MPRemoteCommandCenter.shared().likeCommand.isActive = false
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
        MPNowPlayingInfoCenter.default().playbackState = .stopped
    }

    /// Builds the exact Now Playing dictionary without touching the system daemon.
    func buildNowPlayingInfo() -> [String: Any]? {
        guard let title, !title.isEmpty else { return nil }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: title,
            MPMediaItemPropertyPlaybackDuration: Double(durationMs) / 1000.0,
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(elapsedMs) / 1000.0,
            MPNowPlayingInfoPropertyPlaybackRate: playbackState == .playing ? 1.0 : 0.0,
            MPNowPlayingInfoPropertyDefaultPlaybackRate: 1.0,
            MPNowPlayingInfoPropertyMediaType: MPNowPlayingInfoMediaType.audio.rawValue,
            MPNowPlayingInfoPropertyIsLiveStream: false,
        ]
        if let artist, !artist.isEmpty {
            info[MPMediaItemPropertyArtist] = artist
        }
        if let album, !album.isEmpty {
            info[MPMediaItemPropertyAlbumTitle] = album
        }
        if let uri, !uri.isEmpty {
            info[MPNowPlayingInfoPropertyExternalContentIdentifier] = uri
        }
        if let cachedMediaArtwork {
            info[MPMediaItemPropertyArtwork] = cachedMediaArtwork
        }
        return info
    }

    private func pushNowPlayingInfo() {
        snapshotGeneration &+= 1
        guard let info = buildNowPlayingInfo() else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            lastPushedPositionDate = nil
            return
        }
        lastPushedPositionDate = Date()
        lastPushedPositionMs = elapsedMs
        pushCount += 1
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = Self.nowPlayingState(for: playbackState)
    }

    private final class SendableImageBox: @unchecked Sendable {
        let image: NSImage
        init(_ image: NSImage) { self.image = image }
    }

    private final class SendableCGImageBox: @unchecked Sendable {
        let cgImage: CGImage
        let size: NSSize
        init(_ cgImage: CGImage, size: NSSize) {
            self.cgImage = cgImage
            self.size = size
        }
    }

    /// Snapshots the immutable `CGImage` on `@MainActor` so `MPNowPlayingInfoCenter`'s
    /// background request handler builds an isolated `NSImage` without ever touching
    /// the main-thread `NSImage` shared with `ArtworkCache` and `NowPlayingView`.
    private func makeMediaArtwork(for image: NSImage) -> MPMediaItemArtwork {
        let size = image.size
        if let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            return Self.makeMediaArtwork(from: SendableCGImageBox(cgImage, size: size))
        }
        return Self.makeMediaArtwork(fallback: SendableImageBox(image), boundsSize: size)
    }

    nonisolated private static func makeMediaArtwork(from box: SendableCGImageBox) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: box.size) { _ in
            NSImage(cgImage: box.cgImage, size: box.size)
        }
    }

    nonisolated private static func makeMediaArtwork(fallback box: SendableImageBox,
                                                     boundsSize: NSSize) -> MPMediaItemArtwork {
        MPMediaItemArtwork(boundsSize: boundsSize) { _ in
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

    @objc private func handleToggleLike(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        if let onToggleLike {
            let nowLiked = onToggleLike()
            setLiked(nowLiked)
            return .success
        }
        return .commandFailed
    }

    @objc private func handleChangeShuffle(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        guard let shuffleEvent = event as? MPChangeShuffleModeCommandEvent else {
            return .commandFailed
        }
        let enabled = shuffleEvent.shuffleType != .off
        guard onSetShuffle?(enabled) ?? false else { return .commandFailed }
        setShuffle(enabled)
        return .success
    }

    @objc private func handleChangeRepeat(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        guard let repeatEvent = event as? MPChangeRepeatModeCommandEvent else {
            return .commandFailed
        }
        let mode: RepeatMode
        switch repeatEvent.repeatType {
        case .off:
            mode = .off
        case .all:
            mode = .context
        case .one:
            mode = .track
        @unknown default:
            mode = .off
        }
        guard onSetRepeat?(mode) ?? false else { return .commandFailed }
        setRepeatMode(mode)
        return .success
    }

    @objc private func handleChangePosition(_ event: MPRemoteCommandEvent) -> MPRemoteCommandHandlerStatus {
        guard let positionEvent = event as? MPChangePlaybackPositionCommandEvent else {
            return .commandFailed
        }
        let positionTime = positionEvent.positionTime
        guard positionTime.isFinite, positionTime >= 0 else {
            return .commandFailed
        }
        let rawMs = UInt32(min(Double(UInt32.max), positionTime * 1000.0))
        let duration = durationMs
        let ms = duration > 0 ? min(rawMs, duration) : rawMs
        guard onSeek?(ms) ?? false else { return .commandFailed }
        setPosition(ms, durationMs: duration, force: true)
        return .success
    }
}
