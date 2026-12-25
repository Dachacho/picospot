import AppKit

@MainActor
final class TrackRowView: NSTableCellView {
    static let identifier = NSUserInterfaceItemIdentifier("TrackRowView")

    private let artworkView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subtitleLabel = NSTextField(labelWithString: "")
    private let durationLabel = NSTextField(labelWithString: "")

    private var artworkTask: Task<Void, Never>?
    private var currentArtworkURL: URL?
    private let placeholderImage = NSImage(systemSymbolName: "music.note", accessibilityDescription: nil)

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
        artworkView.layer?.cornerRadius = 5
        artworkView.layer?.masksToBounds = true
        artworkView.imageScaling = .scaleProportionallyUpOrDown
        artworkView.imageFrameStyle = .none
        artworkView.image = placeholderImage
        artworkView.contentTintColor = .tertiaryLabelColor
        artworkView.translatesAutoresizingMaskIntoConstraints = false

        titleLabel.font = .systemFont(ofSize: 13, weight: .medium)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.maximumNumberOfLines = 1
        titleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subtitleLabel.font = .systemFont(ofSize: 11)
        subtitleLabel.textColor = .secondaryLabelColor
        subtitleLabel.lineBreakMode = .byTruncatingTail
        subtitleLabel.maximumNumberOfLines = 1
        subtitleLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        subtitleLabel.translatesAutoresizingMaskIntoConstraints = false

        durationLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        durationLabel.textColor = .secondaryLabelColor
        durationLabel.alignment = .right
        durationLabel.setContentHuggingPriority(.required, for: .horizontal)
        durationLabel.setContentCompressionResistancePriority(.required, for: .horizontal)
        durationLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(artworkView)
        addSubview(titleLabel)
        addSubview(subtitleLabel)
        addSubview(durationLabel)

        NSLayoutConstraint.activate([
            artworkView.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            artworkView.centerYAnchor.constraint(equalTo: centerYAnchor),
            artworkView.widthAnchor.constraint(equalToConstant: 36),
            artworkView.heightAnchor.constraint(equalToConstant: 36),

            titleLabel.leadingAnchor.constraint(equalTo: artworkView.trailingAnchor, constant: 9),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -6),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 6),

            subtitleLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subtitleLabel.trailingAnchor.constraint(lessThanOrEqualTo: durationLabel.leadingAnchor, constant: -6),
            subtitleLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1),

            durationLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            durationLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            durationLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 28),
        ])
    }

    func configure(title: String,
                   subtitle: String,
                   durationText: String,
                   artworkURL: URL?,
                   cache: ArtworkCache) {
        artworkTask?.cancel()
        artworkTask = nil
        currentArtworkURL = artworkURL

        titleLabel.stringValue = title
        subtitleLabel.stringValue = subtitle
        durationLabel.stringValue = durationText
        artworkView.image = placeholderImage
        artworkView.contentTintColor = .tertiaryLabelColor

        guard let artworkURL else { return }
        artworkTask = Task { [weak self] in
            let image = await cache.image(for: artworkURL, maxPixelSize: 80)
            guard !Task.isCancelled, let self, self.currentArtworkURL == artworkURL else { return }
            if let image {
                self.artworkView.image = image
                self.artworkView.contentTintColor = nil
            }
        }
    }

    override func prepareForReuse() {
        super.prepareForReuse()
        resetContent()
    }

    /// Drops the decoded row thumbnail and labels while retaining the reusable
    /// view instance. Called on popover close for memory reclamation.
    func resetContent() {
        artworkTask?.cancel()
        artworkTask = nil
        currentArtworkURL = nil
        artworkView.image = placeholderImage
        artworkView.contentTintColor = .tertiaryLabelColor
        titleLabel.stringValue = ""
        subtitleLabel.stringValue = ""
        durationLabel.stringValue = ""
    }

    deinit {
        artworkTask?.cancel()
    }
}
