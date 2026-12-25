import AppKit

/// Bottom Now Playing dock (~136 pt): artwork, metadata, scrub bar, transport,
/// volume, shuffle/repeat/like and settings.
@MainActor
final class NowPlayingView: NSView {
    var onPlayPause: (() -> Void)?
    var onPrevious: (() -> Void)?
    var onNext: (() -> Void)?
    var onSeek: ((UInt32) -> Void)?
    var onVolumeChange: ((UInt16) -> Void)?
    var onToggleShuffle: (() -> Void)?
    var onCycleRepeat: (() -> Void)?
    var onToggleLike: (() -> Void)?
    var onSettings: (() -> Void)?

    private let artworkView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "Not Playing")
    private let artistLabel = NSTextField(labelWithString: "")
    private let heartButton = NSButton()
    private let currentTimeLabel = NSTextField(labelWithString: "0:00")
    private let durationTimeLabel = NSTextField(labelWithString: "0:00")
    private let scrubSlider = NSSlider()
    private let shuffleButton = NSButton()
    private let previousButton = NSButton()
    private let playPauseButton = NSButton()
    private let nextButton = NSButton()
    private let repeatButton = NSButton()
    private let volumeSlider = NSSlider()
    private let settingsButton = NSButton()

    private var durationMs: UInt32 = 0
    private var positionMs: UInt32 = 0
    private var isPlaying = false
    private var isLiked = false
    private var shuffleOn = false
    private var repeatMode: RepeatMode = .off

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupViews()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupViews()
    }

    private func setupViews() {
        artworkView.wantsLayer = true
        artworkView.layer?.cornerRadius = 6
        artworkView.layer?.masksToBounds = true
        artworkView.imageScaling = .scaleProportionallyUpOrDown
        artworkView.imageFrameStyle = .none
        artworkView.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
        artworkView.contentTintColor = .tertiaryLabelColor
        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13, weight: .semibold)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        artistLabel.font = .systemFont(ofSize: 11)
        artistLabel.textColor = .secondaryLabelColor
        artistLabel.lineBreakMode = .byTruncatingTail
        artistLabel.maximumNumberOfLines = 1
        artistLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        artistLabel.translatesAutoresizingMaskIntoConstraints = false

        configureSymbolButton(heartButton, symbol: "heart", action: #selector(heartPressed))
        heartButton.toolTip = "Like / Unlike"

        for label in [currentTimeLabel, durationTimeLabel] {
            label.font = .monospacedDigitSystemFont(ofSize: 9, weight: .regular)
            label.textColor = .secondaryLabelColor
            label.alignment = .center
            label.translatesAutoresizingMaskIntoConstraints = false
            label.setContentHuggingPriority(.required, for: .horizontal)
            label.setContentCompressionResistancePriority(.required, for: .horizontal)
        }

        scrubSlider.minValue = 0
        scrubSlider.maxValue = 1
        scrubSlider.doubleValue = 0
        scrubSlider.isContinuous = false
        scrubSlider.controlSize = .small
        scrubSlider.target = self
        scrubSlider.action = #selector(scrubChanged)
        scrubSlider.translatesAutoresizingMaskIntoConstraints = false

        configureSymbolButton(shuffleButton, symbol: "shuffle", action: #selector(shufflePressed))
        configureSymbolButton(previousButton, symbol: "backward.fill", action: #selector(previousPressed))
        configureSymbolButton(playPauseButton, symbol: "play.fill", action: #selector(playPausePressed))
        configureSymbolButton(nextButton, symbol: "forward.fill", action: #selector(nextPressed))
        configureSymbolButton(repeatButton, symbol: "repeat", action: #selector(repeatPressed))
        playPauseButton.toolTip = "Play / Pause"
        shuffleButton.toolTip = "Shuffle"
        repeatButton.toolTip = "Repeat"
        previousButton.toolTip = "Previous"
        nextButton.toolTip = "Next"

        let speakerImage = NSImageView()
        speakerImage.image = NSImage(systemSymbolName: "speaker.wave.2.fill", accessibilityDescription: "Volume")
        speakerImage.contentTintColor = .secondaryLabelColor
        speakerImage.translatesAutoresizingMaskIntoConstraints = false
        speakerImage.widthAnchor.constraint(equalToConstant: 16).isActive = true

        volumeSlider.minValue = 0
        volumeSlider.maxValue = 1
        volumeSlider.doubleValue = 0.5
        volumeSlider.isContinuous = true
        volumeSlider.controlSize = .small
        volumeSlider.target = self
        volumeSlider.action = #selector(volumeChanged)
        volumeSlider.translatesAutoresizingMaskIntoConstraints = false

        configureSymbolButton(settingsButton, symbol: "gearshape", action: #selector(settingsPressed))
        settingsButton.toolTip = "Menu"

        let transportStack = NSStackView(views: [shuffleButton, previousButton, playPauseButton, nextButton, repeatButton])
        transportStack.orientation = .horizontal
        transportStack.alignment = .centerY
        transportStack.spacing = 18
        transportStack.distribution = .gravityAreas
        transportStack.translatesAutoresizingMaskIntoConstraints = false

        let volumeStack = NSStackView(views: [speakerImage, volumeSlider, settingsButton])
        volumeStack.orientation = .horizontal
        volumeStack.alignment = .centerY
        volumeStack.spacing = 7
        volumeStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(artworkView)
        addSubview(titleLabel)
        addSubview(artistLabel)
        addSubview(heartButton)
        addSubview(currentTimeLabel)
        addSubview(scrubSlider)
        addSubview(durationTimeLabel)
        addSubview(transportStack)
        addSubview(volumeStack)

        NSLayoutConstraint.activate([
            artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            artworkView.topAnchor.constraint(equalTo: topAnchor, constant: 10),
            artworkView.widthAnchor.constraint(equalToConstant: 46),
            artworkView.heightAnchor.constraint(equalToConstant: 46),

            titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(equalTo: heartButton.leadingAnchor, constant: -6),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 11),

            artistLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            artistLabel.trailingAnchor.constraint(equalTo: titleLabel.trailingAnchor),
            artistLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),

            heartButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            heartButton.centerYAnchor.constraint(equalTo: artworkView.centerYAnchor),
            heartButton.widthAnchor.constraint(equalToConstant: 22),
            heartButton.heightAnchor.constraint(equalToConstant: 22),

            currentTimeLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            currentTimeLabel.topAnchor.constraint(equalTo: artworkView.bottomAnchor, constant: 9),
            currentTimeLabel.widthAnchor.constraint(equalToConstant: 30),

            scrubSlider.leadingAnchor.constraint(equalTo: currentTimeLabel.trailingAnchor, constant: 5),
            scrubSlider.trailingAnchor.constraint(equalTo: durationTimeLabel.leadingAnchor, constant: -5),
            scrubSlider.centerYAnchor.constraint(equalTo: currentTimeLabel.centerYAnchor),

            durationTimeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            durationTimeLabel.centerYAnchor.constraint(equalTo: currentTimeLabel.centerYAnchor),
            durationTimeLabel.widthAnchor.constraint(equalToConstant: 30),

            transportStack.topAnchor.constraint(equalTo: currentTimeLabel.bottomAnchor, constant: 5),
            transportStack.centerXAnchor.constraint(equalTo: centerXAnchor),
            transportStack.heightAnchor.constraint(equalToConstant: 24),

            volumeStack.topAnchor.constraint(equalTo: transportStack.bottomAnchor, constant: 2),
            volumeStack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            volumeStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            volumeStack.heightAnchor.constraint(equalToConstant: 22),
            volumeStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),
        ])
    }

    private func configureSymbolButton(_ button: NSButton, symbol: String, action: Selector) {
        let configuration = NSImage.SymbolConfiguration(pointSize: 13, weight: .medium)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
            .withSymbolConfiguration(configuration)
        button.isBordered = false
        button.bezelStyle = .inline
        button.imagePosition = .imageOnly
        button.imageScaling = .scaleProportionallyDown
        button.contentTintColor = .labelColor
        button.target = self
        button.action = action
        button.translatesAutoresizingMaskIntoConstraints = false
        button.widthAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
        button.heightAnchor.constraint(greaterThanOrEqualToConstant: 22).isActive = true
    }

    // MARK: Updates

    func setTrack(_ track: EngineTrack?) {
        if let track {
            titleLabel.stringValue = track.title.isEmpty ? "Not Playing" : track.title
            artistLabel.stringValue = track.artist
            if durationMs == 0 {
                durationMs = track.durationMs
                durationTimeLabel.stringValue = Self.formatTime(track.durationMs)
            }
        } else {
            titleLabel.stringValue = "Not Playing"
            artistLabel.stringValue = ""
            durationMs = 0
            positionMs = 0
            durationTimeLabel.stringValue = "0:00"
            currentTimeLabel.stringValue = "0:00"
            scrubSlider.doubleValue = 0
            setArtwork(nil)
        }
    }

    func setArtwork(_ image: NSImage?) {
        if let image {
            artworkView.image = image
            artworkView.contentTintColor = nil
        } else {
            artworkView.image = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)
            artworkView.contentTintColor = .tertiaryLabelColor
        }
    }

    func setPlaybackState(_ state: PlaybackState) {
        isPlaying = state == .playing
        let symbol = isPlaying ? "pause.fill" : "play.fill"
        let configuration = NSImage.SymbolConfiguration(pointSize: 15, weight: .semibold)
        playPauseButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: isPlaying ? "Pause" : "Play")?
            .withSymbolConfiguration(configuration)
    }

    func setDuration(_ ms: UInt32) {
        durationMs = ms
        durationTimeLabel.stringValue = Self.formatTime(ms)
        if ms > 0 {
            scrubSlider.maxValue = Double(ms)
        } else {
            scrubSlider.maxValue = 1
            scrubSlider.doubleValue = 0
        }
    }

    func setPosition(_ ms: UInt32) {
        positionMs = min(ms, durationMs > 0 ? durationMs : ms)
        currentTimeLabel.stringValue = Self.formatTime(positionMs)
        if durationMs > 0 {
            scrubSlider.doubleValue = Double(positionMs)
        }
    }

    func setVolume(_ volume: UInt16) {
        volumeSlider.doubleValue = Double(volume) / Double(UInt16.max)
    }

    func setLiked(_ liked: Bool) {
        isLiked = liked
        let symbol = liked ? "heart.fill" : "heart"
        heartButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Like")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        heartButton.contentTintColor = liked ? .systemPink : .secondaryLabelColor
    }

    func setShuffle(_ enabled: Bool) {
        shuffleOn = enabled
        shuffleButton.contentTintColor = enabled ? .controlAccentColor : .secondaryLabelColor
    }

    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        let symbol: String
        switch mode {
        case .off: symbol = "repeat"
        case .context: symbol = "repeat"
        case .track: symbol = "repeat.1"
        }
        repeatButton.image = NSImage(systemSymbolName: symbol, accessibilityDescription: "Repeat")?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 13, weight: .medium))
        repeatButton.contentTintColor = mode == .off ? .secondaryLabelColor : .controlAccentColor
    }

    static func formatTime(_ milliseconds: UInt32) -> String {
        let totalSeconds = Int(milliseconds / 1000)
        let minutes = totalSeconds / 60
        let seconds = totalSeconds % 60
        return String(format: "%d:%02d", minutes, seconds)
    }

    // MARK: Actions

    @objc private func playPausePressed() { onPlayPause?() }
    @objc private func previousPressed() { onPrevious?() }
    @objc private func nextPressed() { onNext?() }
    @objc private func shufflePressed() { onToggleShuffle?() }
    @objc private func repeatPressed() { onCycleRepeat?() }
    @objc private func heartPressed() { onToggleLike?() }
    @objc private func settingsPressed() { onSettings?() }

    @objc private func scrubChanged() {
        guard durationMs > 0 else { return }
        let target = UInt32(max(0, min(Double(durationMs), scrubSlider.doubleValue)))
        positionMs = target
        currentTimeLabel.stringValue = Self.formatTime(target)
        onSeek?(target)
    }

    @objc private func volumeChanged() {
        let value = UInt16(max(0, min(Double(UInt16.max), volumeSlider.doubleValue * Double(UInt16.max))))
        onVolumeChange?(value)
    }
}
