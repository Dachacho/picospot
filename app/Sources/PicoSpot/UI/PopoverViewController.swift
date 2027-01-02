import AppKit

@MainActor
struct PopoverActions {
    var onSignIn: (String, String) -> Void
    var onCancelSignIn: () -> Void = {}
    var onPlayTrack: (SpotifyTrack, String?, [String]?, Int?, @escaping () -> Void) -> Void
    var onPlayContext: (String) -> Void
    var onPlayPause: () -> Void
    var onPrevious: () -> Void
    var onNext: () -> Void
    var onSeek: (UInt32) -> Void
    var onSetVolume: (UInt16) -> Void
    var onToggleShuffle: () -> Void
    var onCycleRepeat: () -> Void
    var onToggleLike: () -> Void
    var onSettings: () -> Void
    var onSetSoloistKey: () -> Void = {}
    var onInstallSoloist: () -> Void = {}
    var onAddToQueue: (SpotifyTrack) -> Void = { _ in }
    var onLikeTrack: (SpotifyTrack, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onUnlikeTrack: (SpotifyTrack, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onSaveAlbum: (SpotifyAlbum, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onUnsaveAlbum: (SpotifyAlbum, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onRequestClose: () -> Void
}

@MainActor
final class PopoverViewController: NSViewController {
    typealias BannerStyle = PopoverBannerStyle
    typealias HeaderAction = PopoverHeaderAction
    typealias Row = PopoverRow

    enum LibraryDestination: String, CaseIterable {
        case home = "Home"
        case playlists = "Playlists"
        case liked = "Liked Songs"
        case albums = "Liked Albums"
        case queue = "Up Next"
        case recentlyPlayed = "Recently Played"

        var title: String { rawValue }
    }

    var albumDetail: AlbumDetail?
    var albumTask: Task<Void, Never>?
    var artistDetail: ArtistDetail?
    var artistTask: Task<Void, Never>?
    var artistLookupTask: Task<Void, Never>?
    private var deviceMenuTask: Task<Void, Never>?
    var returnSearch: ReturnSearchState?
    var snapshot: [SpotifyTrack]?
    var snapshotTask: Task<Void, Never>?
    var homeRows: [Row]?
    var homeHistory: [SpotifyPlayHistoryItem]?
    var homeTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    var likedRevision = 0
    var likedAlbumsRevision = 0

    let api: SpotifyWebAPIClient
    let artworkCache: ArtworkCache
    let actions: PopoverActions
    let recentSearchesStore: RecentSearchesStore
    let recentPlaylistsStore: RecentPlaylistsStore
    let searchDebounceInterval: Duration
    private let progressTimerInterval: TimeInterval
    private let onboardingVC = OnboardingViewController()

    private let rootView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
    private let surfaceOverlay = SurfaceTintView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
    private let mainContainer = NSView()
    let nowPlaying = NowPlayingView()

    // Fixed command bar
    private let searchBarContainer = NSView()
    private let searchIcon = NSImageView()
    private let searchDivider = HairlineView()
    private let searchFocusUnderline = NSView()
    lazy var libraryEdge = searchField.trailingAnchor.constraint(equalTo: libraryButton.leadingAnchor, constant: -8)
    lazy var recentEdge = searchField.trailingAnchor.constraint(equalTo: recentSearchesButton.leadingAnchor, constant: -6)
    lazy var clearEdge = searchField.trailingAnchor.constraint(equalTo: clearSearchButton.leadingAnchor, constant: -8)
    let searchField = NSTextField()
    let recentSearchesButton = QuietSymbolButton()
    let libraryButton = LibrarySelectorButton()
    let clearSearchButton = QuietSymbolButton()

    // Spotify-style category filter pills (shown only while searching)
    let searchFilterBar = SearchFilterBarView()
    var searchFilterHeightConstraint: NSLayoutConstraint?

    // Recoverable error bar (below search, shrinks only the list)
    private let errorContainer = NSView()
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private let errorActionButton = NSButton(title: "Retry", target: nil, action: nil)
    private var errorCollapsedConstraint: NSLayoutConstraint?
    private var errorActionHandler: (() -> Void)?
    private var persistentNotice: BannerNotice?
    private var transientError: BannerNotice?

    // Non-layout-shifting floating toast pill
    private let toastPill = NSView()
    private let toastLabel = NSTextField(labelWithString: "")
    private let toastActionButton = NSButton(title: "", target: nil, action: nil)
    private let toastStack = NSStackView()
    private var toastActionHandler: (() -> Void)?
    private var toastDismissTask: Task<Void, Never>?
    private var displayOptionsRefreshCount = 0

    // List
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    let scrollView = NSScrollView()
    let tableView = NSTableView()

    // Actions overlay (⌘K)
    private let actionsPanel = ActionsPanelView()
    private var isActionsOpen = false
    private weak var previousFirstResponder: NSResponder?

    // Data state
    var libraryDestination: LibraryDestination = .home
    var isSearching = false
    var isShowingRecentSearches = false
    var activeSearchFilter: SearchFilter = .all
    var activeSearchResult: SearchSessionResult?
    var rows: [Row] = [] {
        didSet { updatePrimaryAction() }
    }
    var lastSearchRows: [Row] = []
    var currentSearchQuery = ""
    var searchTask: Task<Void, Never>?
    var searchPaginationTask: Task<Void, Never>?
    var searchLoadingDelayTask: Task<Void, Never>?
    var searchStore = SearchStore()
    var isSearchingStatusVisible = false
    var searchFailed = false

    var playlistsPage = PaginatedList<SpotifyPlaylist>()
    var playlistDetail: PlaylistDetail?

    var likedSongsPage = PaginatedList<SpotifyTrack>()
    private var knownSavedTrackURIs: Set<String> = []
    private var knownUnsavedTrackURIs: Set<String> = []

    var likedAlbumsPage = PaginatedList<SpotifyAlbum>()
    private var knownSavedAlbumURIs: Set<String> = []
    private var knownUnsavedAlbumURIs: Set<String> = []

    struct TrackedDataTask {
        let id: UUID
        let task: Task<Void, Never>
    }
    var dataEpoch = 0
    var dataTasks: [TrackedDataTask] = []

    private var isOnboardingVisible = true
    var isPopoverVisible = false
    private var progressTimer: Timer?
    private var keyMonitor: Any?

    // Playback state
    var currentTrack: EngineTrack?
    private var currentArtworkURL: URL?
    private var artworkAccent = PicoSpotTheme.fallbackAccent
    var playbackState: PlaybackState = .stopped
    private var currentPositionMs: UInt32 = 0
    private var currentDurationMs: UInt32 = 0
    private var positionAnchorDate: Date?
    private var clockOffset: TimeInterval = 0
    private var volume: UInt16 = 52428
    private var activeDeviceName: String?
    private var liked = false
    private var shuffleOn = false
    private var repeatMode: RepeatMode = .off

    init(
        api: SpotifyWebAPIClient,
        artworkCache: ArtworkCache,
        actions: PopoverActions,
        recentSearchesStore: RecentSearchesStore = RecentSearchesStore(),
        recentPlaylistsStore: RecentPlaylistsStore = RecentPlaylistsStore(),
        searchDebounceInterval: Duration = .milliseconds(250),
        progressTimerInterval: TimeInterval = 1.0
    ) {
        self.api = api
        self.artworkCache = artworkCache
        self.actions = actions
        self.recentSearchesStore = recentSearchesStore
        self.recentPlaylistsStore = recentPlaylistsStore
        self.searchDebounceInterval = searchDebounceInterval
        self.progressTimerInterval = progressTimerInterval
        super.init(nibName: nil, bundle: nil)
        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(accessibilityDisplayOptionsDidChange(_:)),
            name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil
        )
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    deinit {
        NotificationCenter.default.removeObserver(self)
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    override func loadView() {
        rootView.material = .popover
        rootView.blendingMode = .behindWindow
        rootView.state = .active
        rootView.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            rootView.widthAnchor.constraint(equalToConstant: 340),
            rootView.heightAnchor.constraint(equalToConstant: 480),
        ])
        self.view = rootView

        surfaceOverlay.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(surfaceOverlay)
        NSLayoutConstraint.activate([
            surfaceOverlay.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            surfaceOverlay.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            surfaceOverlay.topAnchor.constraint(equalTo: rootView.topAnchor),
            surfaceOverlay.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])

        setupMainUI()
        setupOnboarding()
        showOnboarding()
    }

    // MARK: View construction

    private func setupMainUI() {
        mainContainer.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(mainContainer)

        nowPlaying.translatesAutoresizingMaskIntoConstraints = false
        wireNowPlaying()

        searchBarContainer.translatesAutoresizingMaskIntoConstraints = false
        searchDivider.translatesAutoresizingMaskIntoConstraints = false
        searchBarContainer.addSubview(searchDivider)

        searchFocusUnderline.wantsLayer = true
        searchFocusUnderline.isHidden = true
        searchFocusUnderline.translatesAutoresizingMaskIntoConstraints = false
        searchBarContainer.addSubview(searchFocusUnderline)

        searchIcon.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 14, weight: .medium))
        searchIcon.contentTintColor = PicoSpotTheme.secondaryText
        searchIcon.translatesAutoresizingMaskIntoConstraints = false

        searchField.isBordered = false
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = .systemFont(ofSize: 14.5, weight: .regular)
        searchField.textColor = PicoSpotTheme.primaryInk
        searchField.placeholderAttributedString = NSAttributedString(
            string: "Search Spotify…",
            attributes: [
                .font: NSFont.systemFont(ofSize: 14.5, weight: .regular),
                .foregroundColor: PicoSpotTheme.tertiaryText,
            ]
        )
        searchField.lineBreakMode = .byTruncatingTail
        searchField.usesSingleLineMode = true
        searchField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        searchField.delegate = self
        searchField.setAccessibilityLabel("Search Spotify")
        searchField.translatesAutoresizingMaskIntoConstraints = false

        recentSearchesButton.setSymbol("clock.arrow.circlepath", pointSize: 12.5, weight: .medium, accessibility: "Recent searches")
        recentSearchesButton.normalTint = PicoSpotTheme.secondaryText
        recentSearchesButton.cornerRadius = 11
        recentSearchesButton.toolTip = "Recent searches"
        recentSearchesButton.target = self
        recentSearchesButton.action = #selector(toggleRecentSearchesPressed)
        recentSearchesButton.isHidden = recentSearchesStore.items.isEmpty
        recentSearchesButton.translatesAutoresizingMaskIntoConstraints = false

        libraryButton.titleText = libraryDestination.title
        libraryButton.onClick = { [weak self] in self?.showLibraryMenu() }
        libraryButton.translatesAutoresizingMaskIntoConstraints = false

        clearSearchButton.setSymbol("xmark.circle.fill", pointSize: 13, weight: .regular, accessibility: "Clear search")
        clearSearchButton.normalTint = PicoSpotTheme.secondaryText
        clearSearchButton.cornerRadius = 11
        clearSearchButton.target = self
        clearSearchButton.action = #selector(clearSearchPressed)
        clearSearchButton.isHidden = true
        clearSearchButton.translatesAutoresizingMaskIntoConstraints = false

        searchBarContainer.addSubview(searchIcon)
        searchBarContainer.addSubview(searchField)
        searchBarContainer.addSubview(recentSearchesButton)
        searchBarContainer.addSubview(libraryButton)
        searchBarContainer.addSubview(clearSearchButton)

        // Category filter pills (visible only during search)
        searchFilterBar.isHidden = true
        searchFilterBar.translatesAutoresizingMaskIntoConstraints = false
        searchFilterBar.onSelectFilter = { [weak self] filter in
            self?.selectSearchFilter(filter)
        }
        let filterHeight = searchFilterBar.heightAnchor.constraint(equalToConstant: 0)
        searchFilterHeightConstraint = filterHeight

        // Error banner (below search, shrinks only list)
        errorContainer.isHidden = true
        errorContainer.translatesAutoresizingMaskIntoConstraints = false
        let collapsedConstraint = errorContainer.heightAnchor.constraint(equalToConstant: 0)
        errorCollapsedConstraint = collapsedConstraint

        errorLabel.font = .systemFont(ofSize: 11, weight: .regular)
        errorLabel.textColor = .systemRed
        errorLabel.alignment = .left
        errorLabel.maximumNumberOfLines = 2
        errorLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        errorLabel.translatesAutoresizingMaskIntoConstraints = false

        errorActionButton.bezelStyle = .inline
        errorActionButton.isBordered = false
        errorActionButton.font = .systemFont(ofSize: 11, weight: .medium)
        errorActionButton.contentTintColor = PicoSpotTheme.primaryInk
        errorActionButton.target = self
        errorActionButton.action = #selector(errorActionPressed)
        errorActionButton.isHidden = true
        errorActionButton.setContentHuggingPriority(.required, for: .horizontal)
        errorActionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        errorActionButton.translatesAutoresizingMaskIntoConstraints = false

        errorContainer.addSubview(errorLabel)
        errorContainer.addSubview(errorActionButton)

        // Status label centered in list area
        statusLabel.font = .systemFont(ofSize: 12, weight: .regular)
        statusLabel.textColor = PicoSpotTheme.secondaryText
        statusLabel.alignment = .center
        statusLabel.maximumNumberOfLines = 2
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        // Virtual NSTableView
        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MainColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.autoresizingMask = [.width]
        tableView.headerView = nil
        tableView.style = .plain
        tableView.backgroundColor = .clear
        tableView.rowSizeStyle = .custom
        tableView.intercellSpacing = .zero
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.delegate = self
        let menu = NSMenu()
        menu.delegate = self
        tableView.menu = menu
        tableView.dataSource = self
        tableView.target = self
        tableView.action = #selector(tableClicked)
        tableView.columnAutoresizingStyle = .uniformColumnAutoresizingStyle

        scrollView.documentView = tableView
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.scrollerStyle = .overlay
        scrollView.drawsBackground = false
        scrollView.borderType = .noBorder
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(scrollViewBoundsDidChange(_:)),
            name: NSView.boundsDidChangeNotification,
            object: scrollView.contentView
        )
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        // Floating toast pill (overlays the list without reflowing it)
        toastPill.wantsLayer = true
        toastPill.layer?.cornerRadius = 16
        toastPill.layer?.cornerCurve = .continuous
        toastPill.layer?.borderWidth = 0.5
        toastPill.isHidden = true
        toastPill.translatesAutoresizingMaskIntoConstraints = false

        toastLabel.font = .systemFont(ofSize: 12, weight: .medium)
        toastLabel.textColor = PicoSpotTheme.primaryInk
        toastLabel.lineBreakMode = .byTruncatingTail
        toastLabel.maximumNumberOfLines = 1
        toastLabel.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        toastLabel.translatesAutoresizingMaskIntoConstraints = false

        toastActionButton.isBordered = false
        toastActionButton.bezelStyle = .inline
        toastActionButton.font = .systemFont(ofSize: 12, weight: .semibold)
        toastActionButton.contentTintColor = PicoSpotTheme.fallbackAccent
        toastActionButton.target = self
        toastActionButton.action = #selector(toastActionPressed)
        toastActionButton.isHidden = true
        toastActionButton.setContentHuggingPriority(.required, for: .horizontal)
        toastActionButton.setContentCompressionResistancePriority(.required, for: .horizontal)
        toastActionButton.translatesAutoresizingMaskIntoConstraints = false

        toastStack.orientation = .horizontal
        toastStack.alignment = .centerY
        toastStack.spacing = 10
        toastStack.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 0, right: 12)
        toastStack.detachesHiddenViews = true
        toastStack.translatesAutoresizingMaskIntoConstraints = false
        toastStack.addArrangedSubview(toastLabel)
        toastStack.addArrangedSubview(toastActionButton)
        toastPill.addSubview(toastStack)
        updateToastAppearance()

        // Actions overlay (⌘K)
        actionsPanel.isHidden = true
        actionsPanel.translatesAutoresizingMaskIntoConstraints = false
        actionsPanel.onDismiss = { [weak self] in self?.setActionsOpen(false) }
        actionsPanel.onToggleLike = { [weak self] in self?.actions.onToggleLike() }
        actionsPanel.onToggleShuffle = { [weak self] in self?.actions.onToggleShuffle() }
        actionsPanel.onCycleRepeat = { [weak self] in self?.actions.onCycleRepeat() }
        actionsPanel.onSetVolume = { [weak self] newVolume in
            self?.volume = newVolume
            self?.nowPlaying.setVolume(newVolume)
            self?.actions.onSetVolume(newVolume)
        }
        actionsPanel.onOpenDevices = { [weak self] in self?.openDeviceSwitcher() }
        actionsPanel.onOpenAppMenu = { [weak self] in self?.actions.onSettings() }

        for subview in [nowPlaying, searchBarContainer, searchFilterBar, errorContainer, scrollView, statusLabel, toastPill, actionsPanel] {
            mainContainer.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            mainContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            mainContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            mainContainer.topAnchor.constraint(equalTo: rootView.topAnchor),
            mainContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            nowPlaying.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor),
            nowPlaying.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor),
            nowPlaying.bottomAnchor.constraint(equalTo: mainContainer.bottomAnchor),
            nowPlaying.heightAnchor.constraint(equalToConstant: NowPlayingView.height),

            searchBarContainer.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor),
            searchBarContainer.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor),
            searchBarContainer.topAnchor.constraint(equalTo: mainContainer.topAnchor),
            searchBarContainer.heightAnchor.constraint(equalToConstant: 52),
            searchDivider.leadingAnchor.constraint(equalTo: searchBarContainer.leadingAnchor),
            searchDivider.trailingAnchor.constraint(equalTo: searchBarContainer.trailingAnchor),
            searchDivider.bottomAnchor.constraint(equalTo: searchBarContainer.bottomAnchor),
            searchDivider.heightAnchor.constraint(equalToConstant: 1),

            searchFocusUnderline.leadingAnchor.constraint(equalTo: searchBarContainer.leadingAnchor),
            searchFocusUnderline.trailingAnchor.constraint(equalTo: searchBarContainer.trailingAnchor),
            searchFocusUnderline.bottomAnchor.constraint(equalTo: searchBarContainer.bottomAnchor),
            searchFocusUnderline.heightAnchor.constraint(equalToConstant: 1.5),

            searchIcon.leadingAnchor.constraint(equalTo: searchBarContainer.leadingAnchor, constant: 17),
            searchIcon.centerYAnchor.constraint(equalTo: searchBarContainer.centerYAnchor),
            searchIcon.widthAnchor.constraint(equalToConstant: 16),
            searchIcon.heightAnchor.constraint(equalToConstant: 16),

            searchField.leadingAnchor.constraint(equalTo: searchBarContainer.leadingAnchor, constant: 41),
            libraryEdge,
            searchField.centerYAnchor.constraint(equalTo: searchBarContainer.centerYAnchor),

            recentSearchesButton.trailingAnchor.constraint(equalTo: libraryButton.leadingAnchor, constant: -4),
            recentSearchesButton.centerYAnchor.constraint(equalTo: searchBarContainer.centerYAnchor),
            recentSearchesButton.widthAnchor.constraint(equalToConstant: 24),
            recentSearchesButton.heightAnchor.constraint(equalToConstant: 24),

            libraryButton.trailingAnchor.constraint(equalTo: searchBarContainer.trailingAnchor, constant: -16),
            libraryButton.centerYAnchor.constraint(equalTo: searchBarContainer.centerYAnchor),
            libraryButton.heightAnchor.constraint(equalToConstant: 25),

            clearSearchButton.trailingAnchor.constraint(equalTo: searchBarContainer.trailingAnchor, constant: -16),
            clearSearchButton.centerYAnchor.constraint(equalTo: searchBarContainer.centerYAnchor),
            clearSearchButton.widthAnchor.constraint(equalToConstant: 24),
            clearSearchButton.heightAnchor.constraint(equalToConstant: 24),

            searchFilterBar.topAnchor.constraint(equalTo: searchBarContainer.bottomAnchor),
            searchFilterBar.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor),
            searchFilterBar.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor),
            filterHeight,

            errorContainer.topAnchor.constraint(equalTo: searchFilterBar.bottomAnchor),
            errorContainer.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor, constant: 19),
            errorContainer.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor, constant: -19),
            collapsedConstraint,

            errorLabel.topAnchor.constraint(equalTo: errorContainer.topAnchor),
            errorLabel.bottomAnchor.constraint(equalTo: errorContainer.bottomAnchor),
            errorLabel.leadingAnchor.constraint(equalTo: errorContainer.leadingAnchor),
            errorLabel.trailingAnchor.constraint(lessThanOrEqualTo: errorActionButton.leadingAnchor, constant: -8),

            errorActionButton.trailingAnchor.constraint(equalTo: errorContainer.trailingAnchor),
            errorActionButton.centerYAnchor.constraint(equalTo: errorLabel.centerYAnchor),

            scrollView.topAnchor.constraint(equalTo: errorContainer.bottomAnchor, constant: 7),
            scrollView.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: nowPlaying.topAnchor, constant: -7),

            statusLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor, constant: 24),
            statusLabel.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor, constant: -24),

            toastPill.centerXAnchor.constraint(equalTo: mainContainer.centerXAnchor),
            toastPill.bottomAnchor.constraint(equalTo: nowPlaying.topAnchor, constant: -12),
            toastPill.leadingAnchor.constraint(greaterThanOrEqualTo: mainContainer.leadingAnchor, constant: 16),
            toastPill.trailingAnchor.constraint(lessThanOrEqualTo: mainContainer.trailingAnchor, constant: -16),
            toastPill.heightAnchor.constraint(equalToConstant: 32),

            toastStack.leadingAnchor.constraint(equalTo: toastPill.leadingAnchor),
            toastStack.trailingAnchor.constraint(equalTo: toastPill.trailingAnchor),
            toastStack.topAnchor.constraint(equalTo: toastPill.topAnchor),
            toastStack.bottomAnchor.constraint(equalTo: toastPill.bottomAnchor),
            toastLabel.widthAnchor.constraint(lessThanOrEqualToConstant: 220),

            actionsPanel.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor),
            actionsPanel.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor),
            actionsPanel.topAnchor.constraint(equalTo: mainContainer.topAnchor),
            actionsPanel.bottomAnchor.constraint(equalTo: mainContainer.bottomAnchor),
        ])

        nowPlaying.setPlaybackState(.stopped)
        nowPlaying.setLiked(false)
        nowPlaying.setShuffleRepeat(shuffle: shuffleOn, repeatMode: repeatMode)
        syncActionsPanel()
        applyPlatformCompactMetrics()
        mainContainer.isHidden = true
    }

    private func applyPlatformCompactMetrics() {
        let setter = NSSelectorFromString("setPrefersCompactControlSizeMetrics:")
        let controls: [NSView] = [searchField, recentSearchesButton, clearSearchButton, libraryButton, errorActionButton, toastActionButton]
        for control in controls where control.responds(to: setter) {
            control.setValue(NSNumber(value: true), forKey: "prefersCompactControlSizeMetrics")
        }
    }

    private func setupOnboarding() {
        addChild(onboardingVC)
        let onboardingView = onboardingVC.view
        onboardingView.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(onboardingView)
        NSLayoutConstraint.activate([
            onboardingView.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            onboardingView.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            onboardingView.topAnchor.constraint(equalTo: rootView.topAnchor),
            onboardingView.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),
        ])
        onboardingVC.onSignIn = { [weak self] clientID, soloistKey in
            self?.actions.onSignIn(clientID, soloistKey)
        }
        onboardingVC.onCancelSignIn = { [weak self] in
            self?.actions.onCancelSignIn()
        }
        onboardingVC.onInstallSoloist = { [weak self] in
            self?.actions.onInstallSoloist()
        }
    }

    private func wireNowPlaying() {
        nowPlaying.onPlayPause = { [weak self] in self?.actions.onPlayPause() }
        nowPlaying.onPrevious = { [weak self] in self?.actions.onPrevious() }
        nowPlaying.onNext = { [weak self] in self?.actions.onNext() }
        nowPlaying.onSeek = { [weak self] ms in
            guard let self else { return }
            self.setPosition(positionMs: ms, durationMs: self.currentDurationMs)
            self.actions.onSeek(ms)
        }
        nowPlaying.onToggleLike = { [weak self] in self?.actions.onToggleLike() }
        nowPlaying.onToggleShuffle = { [weak self] in self?.actions.onToggleShuffle() }
        nowPlaying.onCycleRepeat = { [weak self] in self?.actions.onCycleRepeat() }
        nowPlaying.onClickArtist = { [weak self] in self?.openCurrentTrackArtist() }
        nowPlaying.onActivateSelection = { [weak self] in self?.activateSelectedRow() }
        nowPlaying.onOpenDevices = { [weak self] in self?.openDeviceSwitcher() }
        nowPlaying.onOpenActions = { [weak self] in
            guard let self else { return }
            self.setActionsOpen(!self.isActionsOpen)
        }
    }

    // MARK: Mode switching

    func showOnboarding(message: String? = nil) {
        isOnboardingVisible = true
        setActionsOpen(false)
        mainContainer.isHidden = true
        onboardingVC.view.isHidden = false
        onboardingVC.setBusy(false)
        if let message {
            onboardingVC.showError(message)
        }
        updateSearchFocusAppearance()
        invalidateProgressTimer()
    }

    func showMain() {
        isOnboardingVisible = false
        onboardingVC.showError("")
        onboardingVC.view.isHidden = true
        mainContainer.isHidden = false
        refreshCurrentView()
        advanceProgressToNow()
        updateProgressTimer()
        focusSearch()
    }

    func setOnboardingBusy(_ busy: Bool, message: String? = nil) {
        onboardingVC.setBusy(busy, message: message)
    }

    func showOnboardingError(_ message: String) {
        onboardingVC.showError(message)
    }

    func prefillClientID(_ clientID: String) {
        onboardingVC.prefillClientID(clientID)
    }

    func prefillSoloistKey(_ key: String) {
        onboardingVC.prefillSoloistKey(key)
    }

    func clearOnboardingFields() {
        onboardingVC.clearFields()
    }

    func clearOnboardingDraft() {
        onboardingVC.clearSavedDraft()
    }

    func showPersistentNotice(_ message: String, style: BannerStyle = .error,
                              actionTitle: String? = nil, action: (() -> Void)? = nil) {
        if message.isEmpty {
            persistentNotice = nil
        } else {
            persistentNotice = BannerNotice(message: message, style: style, actionTitle: actionTitle, action: action)
        }
        renderBanner()
    }

    func clearPersistentNotice() {
        persistentNotice = nil
        renderBanner()
    }

    func showToast(_ message: String, actionTitle: String? = nil, action: (() -> Void)? = nil,
                   autoDismissSeconds: Double = 2.5) {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        let text = message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            clearToast()
            return
        }
        toastLabel.stringValue = message
        if let actionTitle, let action, !actionTitle.isEmpty {
            toastActionButton.title = actionTitle
            toastActionButton.isHidden = false
            toastActionHandler = action
        } else {
            toastActionButton.title = ""
            toastActionButton.isHidden = true
            toastActionHandler = nil
        }
        updateToastAppearance()
        toastPill.isHidden = false
        if isViewLoaded {
            view.layoutSubtreeIfNeeded()
        }
        NSAccessibility.post(
            element: toastPill,
            notification: .announcementRequested,
            userInfo: [
                .announcement: message,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
        if autoDismissSeconds > 0 {
            toastDismissTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(autoDismissSeconds)) } catch { return }
                guard !Task.isCancelled else { return }
                self?.clearToast()
            }
        }
    }

    private func clearToast() {
        toastDismissTask?.cancel()
        toastDismissTask = nil
        toastLabel.stringValue = ""
        toastActionButton.title = ""
        toastActionButton.isHidden = true
        toastActionHandler = nil
        toastPill.isHidden = true
    }

    private func updateToastAppearance() {
        let appearance = isViewLoaded ? view.effectiveAppearance : NSApp.effectiveAppearance
        appearance.performAsCurrentDrawingAppearance {
            toastPill.layer?.backgroundColor = PicoSpotTheme.actionsSurface.cgColor
            toastPill.layer?.borderColor = PicoSpotTheme.actionsBorder.cgColor
        }
        toastLabel.textColor = PicoSpotTheme.primaryInk
        toastActionButton.contentTintColor = PicoSpotTheme.fallbackAccent
    }

    @objc private func toastActionPressed() {
        let action = toastActionHandler
        clearToast()
        action?()
    }

    func setActiveDeviceName(_ name: String?) {
        let trimmed = name?.trimmingCharacters(in: .whitespacesAndNewlines)
        activeDeviceName = (trimmed?.isEmpty ?? true) ? nil : trimmed
        nowPlaying.setActiveDeviceName(activeDeviceName)
        syncActionsPanel()
    }

    func isKnownSavedTrack(uri: String) -> Bool? {
        if knownSavedTrackURIs.contains(uri) { return true }
        if knownUnsavedTrackURIs.contains(uri) { return false }
        return nil
    }

    func isKnownSavedAlbum(uri: String) -> Bool? {
        if knownSavedAlbumURIs.contains(uri) { return true }
        if knownUnsavedAlbumURIs.contains(uri) { return false }
        return nil
    }

    func setSoloistBinaryMissing(_ missing: Bool) {
        onboardingVC.setSoloistBinaryMissing(missing)
    }

    func showInfo(_ message: String, actionTitle: String? = nil, action: (() -> Void)? = nil,
                  autoDismissSeconds: Double? = nil) {
        showError(message, style: .info, actionTitle: actionTitle, action: action)
        if let seconds = autoDismissSeconds {
            dismissTask = Task { [weak self] in
                do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                self?.showError("")
            }
        }
    }

    func showError(_ message: String, style: BannerStyle = .error,
                   actionTitle: String? = nil, action: (() -> Void)? = nil) {
        dismissTask?.cancel()
        dismissTask = nil
        if message.isEmpty {
            transientError = nil
        } else {
            transientError = BannerNotice(message: message, style: style, actionTitle: actionTitle, action: action)
        }
        renderBanner()
    }

    private func activeBanner() -> BannerNotice? {
        if let transient = transientError, !transient.message.isEmpty { return transient }
        if let persistent = persistentNotice, !persistent.message.isEmpty { return persistent }
        return nil
    }

    private func renderBanner() {
        let notice = activeBanner()
        let message = notice?.message ?? ""
        errorLabel.textColor = notice?.style == .error ? .systemRed : PicoSpotTheme.secondaryText
        errorLabel.stringValue = message
        errorContainer.isHidden = message.isEmpty
        errorCollapsedConstraint?.isActive = message.isEmpty
        if let notice, let actionTitle = notice.actionTitle, let action = notice.action, !message.isEmpty {
            errorActionButton.title = actionTitle
            errorActionButton.isHidden = false
            errorActionHandler = action
        } else {
            errorActionButton.isHidden = true
            errorActionHandler = nil
        }
        if isViewLoaded {
            view.layoutSubtreeIfNeeded()
        }
    }

    @objc private func errorActionPressed() {
        errorActionHandler?()
    }

    func updateStatusLabel() {
        let text: String
        if isSearching {
            if !rows.isEmpty {
                text = ""
            } else if searchTask != nil {
                text = isSearchingStatusVisible ? "Searching…" : ""
            } else if searchTask == nil, !currentSearchQuery.isEmpty, !searchFailed {
                switch activeSearchFilter {
                case .all:
                    text = "No results for ‘\(currentSearchQuery)’\nTry a shorter title or artist name."
                case .songs:
                    text = "No songs for ‘\(currentSearchQuery)’"
                case .artists:
                    text = "No artists for ‘\(currentSearchQuery)’"
                case .albums:
                    text = "No albums for ‘\(currentSearchQuery)’"
                case .playlists:
                    text = "No playlists for ‘\(currentSearchQuery)’"
                }
            } else {
                text = ""
            }
        } else if isShowingRecentSearches {
            text = recentSearchesStore.items.isEmpty ? "No recent searches" : ""
        } else if let detail = albumDetail {
            text = detail.tracksPage.items.isEmpty ? (detail.tracksPage.loading ? "Loading tracks…" : "No tracks in this album") : ""
        } else if let detail = artistDetail {
            if !detail.tracks.isEmpty || !detail.albumsPage.items.isEmpty {
                text = ""
            } else if detail.loading {
                text = "Loading artist…"
            } else if detail.loaded {
                text = "No tracks or albums found"
            } else {
                text = ""
            }
        } else if let detail = playlistDetail {
            if !detail.tracksPage.items.isEmpty {
                text = ""
            } else {
                text = detail.tracksPage.loading ? "Loading tracks…" : "No tracks in this playlist"
            }
        } else {
            switch libraryDestination {
            case .home:
                if homeTask != nil {
                    text = "Loading…"
                } else {
                    text = ""
                }
            case .queue, .recentlyPlayed:
                if snapshotTask != nil {
                    text = "Loading…"
                } else if snapshot?.isEmpty == true {
                    text = libraryDestination == .queue ? "Queue is empty" : "No recently played tracks"
                } else {
                    text = ""
                }
            case .playlists:
                if !rows.isEmpty {
                    text = ""
                } else if playlistsPage.loading {
                    text = "Loading playlists…"
                } else if playlistsPage.loaded {
                    text = "No playlists found"
                } else {
                    text = ""
                }
            case .liked:
                if !rows.isEmpty {
                    text = ""
                } else if likedSongsPage.loading {
                    text = "Loading liked songs…"
                } else if likedSongsPage.loaded {
                    text = "No liked songs yet"
                } else {
                    text = ""
                }
            case .albums:
                if !rows.isEmpty {
                    text = ""
                } else if likedAlbumsPage.loading {
                    text = "Loading liked albums…"
                } else if likedAlbumsPage.loaded {
                    text = "No liked albums yet"
                } else {
                    text = ""
                }
            }
        }
        statusLabel.stringValue = text
        statusLabel.isHidden = text.isEmpty
    }

    func focusSearch() {
        guard !isOnboardingVisible else {
            onboardingVC.focusClientID()
            updateSearchFocusAppearance()
            return
        }
        view.window?.makeFirstResponder(searchField)
        updateSearchFocusAppearance()
    }

    func updateSearchFocusAppearance() {
        guard isViewLoaded else { return }
        let focused = !isOnboardingVisible && (searchField.currentEditor() != nil || view.window?.firstResponder === searchField)
        searchFocusUnderline.isHidden = !focused
        if focused {
            view.effectiveAppearance.performAsCurrentDrawingAppearance {
                searchFocusUnderline.layer?.backgroundColor = PicoSpotTheme.focusRingColor.cgColor
            }
        }
        searchBarContainer.needsDisplay = true
    }

    @objc private func accessibilityDisplayOptionsDidChange(_ notification: Notification) {
        accessibilityDisplayOptionsDidChange()
    }

    private func accessibilityDisplayOptionsDidChange() {
        displayOptionsRefreshCount += 1
        guard isViewLoaded else { return }
        surfaceOverlay.needsDisplay = true
        nowPlaying.refreshAccessibilityDisplayOptions()
        actionsPanel.refreshAccessibilityDisplayOptions()
        searchIcon.contentTintColor = PicoSpotTheme.secondaryText
        searchField.textColor = PicoSpotTheme.primaryInk
        statusLabel.textColor = PicoSpotTheme.secondaryText
        searchDivider.needsDisplay = true
        searchFilterBar.refreshAccessibilityAppearance()
        updateSearchFocusAppearance()
        updateToastAppearance()
        if let notice = activeBanner() {
            errorLabel.textColor = notice.style == .error ? .systemRed : PicoSpotTheme.secondaryText
        }
        tableView.enumerateAvailableRowViews { row, _ in
            let cell = row.view(atColumn: 0)
            (cell as? TrackRowView)?.refreshAccessibilityAppearance()
            (cell as? TopResultRowView)?.refreshAccessibilityAppearance()
        }
    }

    @objc private func scrollViewBoundsDidChange(_ notification: Notification) {
        tableView.enumerateAvailableRowViews { row, _ in
            (row as? LibraryTableRowView)?.clearHover()
        }
    }

    // MARK: Actions overlay (⌘K)

    func setActionsOpen(_ open: Bool) {
        guard !isOnboardingVisible else {
            isActionsOpen = false
            actionsPanel.isHidden = true
            return
        }
        if open == isActionsOpen { return }
        isActionsOpen = open
        if open {
            previousFirstResponder = view.window?.firstResponder
            syncActionsPanel()
            actionsPanel.resetSelection()
            actionsPanel.setPanelVisible(true)
        } else {
            actionsPanel.setPanelVisible(false)
            if let previous = previousFirstResponder {
                view.window?.makeFirstResponder(previous)
            } else {
                focusSearch()
            }
            previousFirstResponder = nil
        }
    }

    private func syncActionsPanel() {
        actionsPanel.configure(
            trackTitle: currentTrack?.title,
            liked: liked,
            shuffle: shuffleOn,
            repeatMode: repeatMode,
            volume: volume,
            activeDeviceName: activeDeviceName
        )
    }

    // MARK: Library selector

    private func makeLibraryMenu() -> NSMenu {
        let menu = NSMenu()
        for (index, destination) in LibraryDestination.allCases.enumerated() {
            let item = menu.addItem(withTitle: destination.title, action: #selector(selectDestination(_:)), keyEquivalent: String(index + 1))
            item.target = self
            item.tag = index
            item.keyEquivalentModifierMask = [.command]
            item.state = destination == libraryDestination ? .on : .off
        }
        return menu
    }

    private func showLibraryMenu() {
        let menu = makeLibraryMenu()
        let anchor = NSPoint(x: 0, y: libraryButton.bounds.height + 4)
        menu.popUp(positioning: nil, at: anchor, in: libraryButton)
    }

    @objc private func selectDestination(_ item: NSMenuItem) {
        switchLibrary(to: LibraryDestination.allCases[item.tag])
    }

    func clearSnapshot() {
        snapshotTask?.cancel()
        snapshotTask = nil
        snapshot = nil
    }

    private func clearHome() {
        homeTask?.cancel()
        homeTask = nil
        homeRows = nil
        homeHistory = nil
    }

    func clearAlbum() {
        albumTask?.cancel()
        albumTask = nil
        albumDetail = nil
    }

    func clearArtist() {
        artistTask?.cancel()
        artistTask = nil
        artistDetail = nil
    }

    func switchLibrary(to destination: LibraryDestination) {
        setActionsOpen(false)
        isShowingRecentSearches = false
        clearSnapshot()
        clearHome()
        clearAlbum()
        clearArtist()
        cancelArtistLookup()
        returnSearch = nil
        playlistDetail = nil
        libraryDestination = destination
        libraryButton.titleText = destination.title
        clearSearch()
    }

    // MARK: Popover lifecycle

    func handlePopoverWillShow() {
        isPopoverVisible = true
        rootView.state = .active
        installKeyMonitor()
        advanceProgressToNow()
        updateProgressTimer()
        if !isOnboardingVisible {
            refreshCurrentView()
        }
        focusSearch()
    }

    func handlePopoverClosed() {
        isPopoverVisible = false
        rootView.state = .inactive
        invalidateProgressTimer()
        removeKeyMonitor()
        setActionsOpen(false)
        clearToast()
        nowPlaying.cancelScrubbing()
        resetBrowsingTasks(keepLocation: true)
        updateSearchFocusAppearance()
        artworkCache.purgeKeepingOnlyNowPlaying(artworkURL: currentArtworkURL)
    }

    private func resetBrowsingTasks(keepLocation: Bool) {
        clearSnapshot()
        clearHome()
        cancelArtistLookup()
        deviceMenuTask?.cancel()
        deviceMenuTask = nil
        tableView.menu?.removeAllItems()
        if keepLocation {
            albumTask?.cancel()
            albumTask = nil
            albumDetail?.tracksPage.loading = false
            artistTask?.cancel()
            artistTask = nil
            artistDetail?.loading = false
            artistDetail?.albumsPage.loading = false
            playlistDetail?.tracksPage.loading = false
            returnSearch = nil
        } else {
            libraryDestination = .home
            libraryButton.titleText = libraryDestination.title
            playlistDetail = nil
            clearAlbum()
            clearArtist()
            returnSearch = nil
        }
        searchTask?.cancel()
        searchTask = nil
        searchPaginationTask?.cancel()
        searchPaginationTask = nil
        searchLoadingDelayTask?.cancel()
        searchLoadingDelayTask = nil
        searchStore.clearCache()
        activeSearchResult = nil
        activeSearchFilter = .all
        searchFilterBar.setSelectedFilter(.all)
        dataEpoch += 1
        for tracked in dataTasks {
            tracked.task.cancel()
        }
        dataTasks.removeAll()
        isSearching = false
        isShowingRecentSearches = false
        isSearchingStatusVisible = false
        searchFailed = false
        scrollView.alphaValue = 1.0
        currentSearchQuery = ""
        searchField.stringValue = ""
        updateSearchControlsVisibility()
        lastSearchRows = []
        rows = []
        tableView.reloadData()
        playlistsPage.loading = false
        likedSongsPage.loading = false
        likedAlbumsPage.loading = false
        showError("")
        statusLabel.isHidden = true
        statusLabel.stringValue = ""
    }

    func invalidateLikedSongsCache() {
        likedRevision += 1
        likedSongsPage.reset()
        if isPopoverVisible, !isSearching, !isShowingRecentSearches, albumDetail == nil, artistDetail == nil, playlistDetail == nil, libraryDestination == .liked {
            refreshCurrentView()
        }
    }

    func invalidateLikedAlbumsCache() {
        likedAlbumsRevision += 1
        likedAlbumsPage.reset()
        if isPopoverVisible, !isSearching, !isShowingRecentSearches, albumDetail == nil, artistDetail == nil, playlistDetail == nil, libraryDestination == .albums {
            refreshCurrentView()
        }
    }

    func clearLibraryCache() {
        resetBrowsingTasks(keepLocation: false)
        playlistsPage.reset()
        likedSongsPage.reset()
        knownSavedTrackURIs.removeAll()
        knownUnsavedTrackURIs.removeAll()
        likedAlbumsPage.reset()
        knownSavedAlbumURIs.removeAll()
        knownUnsavedAlbumURIs.removeAll()
        recentSearchesStore.removeAll()
        recentPlaylistsStore.removeAll()
        updateSearchControlsVisibility()
    }

    // MARK: Engine state updates

    func setNowPlayingTrack(_ track: EngineTrack?) {
        nowPlaying.cancelScrubbing()
        let previousTrackURI = currentTrack?.uri
        currentTrack = track
        currentArtworkURL = Self.resolvedArtworkURL(from: track)
        if track == nil || currentArtworkURL == nil {
            artworkAccent = PicoSpotTheme.fallbackAccent
        }
        currentPositionMs = 0
        currentDurationMs = track?.durationMs ?? 0
        positionAnchorDate = (track != nil && playbackState == .playing) ? nowDate() : nil
        liked = false
        nowPlaying.setTrack(track)
        nowPlaying.setArtwork(nil)
        updatePlaybackAccent()
        nowPlaying.setDuration(currentDurationMs)
        nowPlaying.setPosition(0)
        nowPlaying.setLiked(false)
        syncActionsPanel()
        reloadVisibleRowsPreservingSelection()
        if track?.uri != previousTrackURI {
            refreshQueueIfVisible()
        }
    }

    private static func resolvedArtworkURL(from track: EngineTrack?) -> URL? {
        guard let raw = track?.artworkURL.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty else { return nil }
        return URL(string: raw)
    }

    func setNowPlayingArtwork(_ image: NSImage?) {
        let cover = currentTrack == nil ? nil : image
        nowPlaying.setArtwork(cover)
        if let cover {
            artworkAccent = PicoSpotTheme.extractAccent(from: cover)
        } else if currentTrack == nil || currentArtworkURL == nil {
            artworkAccent = PicoSpotTheme.fallbackAccent
        }
        // An active track with a pending cover keeps the outgoing accent until its art arrives.
        updatePlaybackAccent()
    }

    private func updatePlaybackAccent() {
        // A cover can arrive before the first playback event or after a stop.
        let accent = playbackState == .stopped ? PicoSpotTheme.fallbackAccent : artworkAccent
        guard nowPlaying.accent !== accent else { return }
        nowPlaying.accent = accent
        // Update existing rows in place without restarting their thumbnail requests.
        tableView.enumerateAvailableRowViews { row, _ in
            let cell = row.view(atColumn: 0)
            (cell as? TrackRowView)?.updatePlaybackAccent(accent)
            (cell as? TopResultRowView)?.updatePlaybackAccent(accent)
        }
    }

    func setPlaybackState(_ state: PlaybackState, positionMs: UInt32?, durationMs: UInt32) {
        if positionMs == nil, playbackState == .playing {
            advanceProgressToNow()
        }
        playbackState = state
        updatePlaybackAccent()
        if durationMs > 0 {
            currentDurationMs = durationMs
            nowPlaying.setDuration(durationMs)
        }
        if let positionMs {
            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)
            nowPlaying.setPosition(currentPositionMs)
        }
        positionAnchorDate = (state == .playing) ? nowDate() : nil
        nowPlaying.setPlaybackState(state)
        updateProgressTimer()
        reloadVisibleRowsPreservingSelection()
    }

    func revertOptimisticPlaybackState() {
        nowPlaying.setPlaybackState(playbackState)
    }

    func setPosition(positionMs: UInt32, durationMs: UInt32) {
        if durationMs > 0 {
            currentDurationMs = durationMs
            nowPlaying.setDuration(durationMs)
        }
        currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)
        positionAnchorDate = (playbackState == .playing) ? nowDate() : nil
        nowPlaying.setPosition(currentPositionMs)
    }

    func setVolume(_ volume: UInt16) {
        self.volume = volume
        nowPlaying.setVolume(volume)
        syncActionsPanel()
    }

    func setLiked(_ isLiked: Bool) {
        liked = isLiked
        if let uri = currentTrack?.uri {
            recordLikedState(uri: uri, saved: isLiked)
        }
        nowPlaying.setLiked(isLiked)
        if isActionsOpen {
            syncActionsPanel()
        }
    }

    func recordLikedState(uri: String, saved: Bool) {
        guard !uri.isEmpty else { return }
        if saved {
            knownSavedTrackURIs.insert(uri)
            knownUnsavedTrackURIs.remove(uri)
        } else {
            knownUnsavedTrackURIs.insert(uri)
            knownSavedTrackURIs.remove(uri)
        }
    }

    func syncSavedTrackState(uri: String, saved: Bool) {
        recordLikedState(uri: uri, saved: saved)
        reloadVisibleRowsPreservingSelection()
    }

    func revertLikedState(uri: String, intendedSaved: Bool) {
        recordLikedState(uri: uri, saved: !intendedSaved)
        reloadVisibleRowsPreservingSelection()
    }

    func isTrackSaved(_ track: SpotifyTrack) -> Bool {
        let uri = track.uri
        if knownSavedTrackURIs.contains(uri) { return true }
        if knownUnsavedTrackURIs.contains(uri) { return false }
        if currentTrack?.uri == uri { return liked }
        return likedSongsPage.items.contains { $0.uri == uri }
    }

    func recordSavedAlbumState(uri: String, saved: Bool) {
        guard !uri.isEmpty else { return }
        if saved {
            knownSavedAlbumURIs.insert(uri)
            knownUnsavedAlbumURIs.remove(uri)
        } else {
            knownUnsavedAlbumURIs.insert(uri)
            knownSavedAlbumURIs.remove(uri)
        }
    }

    func syncSavedAlbumState(uri: String, saved: Bool) {
        recordSavedAlbumState(uri: uri, saved: saved)
        reloadVisibleRowsPreservingSelection()
    }

    func revertSavedAlbumState(uri: String, intendedSaved: Bool) {
        recordSavedAlbumState(uri: uri, saved: !intendedSaved)
        reloadVisibleRowsPreservingSelection()
    }

    func isAlbumSaved(_ album: SpotifyAlbum) -> Bool {
        if let uri = album.spotifyURI {
            if knownSavedAlbumURIs.contains(uri) { return true }
            if knownUnsavedAlbumURIs.contains(uri) { return false }
        }
        return likedAlbumsPage.items.contains { PopoverIdentity.matches($0, album) }
    }

    func refreshQueueIfVisible() {
        guard isPopoverVisible,
              !isSearching,
              albumDetail == nil,
              artistDetail == nil,
              libraryDestination == .queue else { return }
        snapshotTask?.cancel()
        snapshotTask = nil
        loadSnapshot()
    }

    func setShuffleRepeat(shuffle: Bool, repeatMode: RepeatMode) {
        shuffleOn = shuffle
        self.repeatMode = repeatMode
        nowPlaying.setShuffleRepeat(shuffle: shuffle, repeatMode: repeatMode)
        if isActionsOpen {
            syncActionsPanel()
        }
    }

    private func reloadVisibleRowsPreservingSelection() {
        guard isPopoverVisible else { return }
        let selected = tableView.selectedRow
        let visibleRange = tableView.rows(in: tableView.visibleRect)
        guard visibleRange.length > 0 else { return }
        let rowIndexes = IndexSet(integersIn: visibleRange.location..<(visibleRange.location + visibleRange.length))
        tableView.reloadData(forRowIndexes: rowIndexes, columnIndexes: IndexSet(integer: 0))
        if isSelectableRow(selected) {
            tableView.selectRowIndexes(IndexSet(integer: selected), byExtendingSelection: false)
        }
    }

    // MARK: Progress timer (only open + playing)

    private func updateProgressTimer() {
        let shouldRun = isPopoverVisible && playbackState == .playing && !isOnboardingVisible
        if shouldRun {
            guard progressTimer == nil else { return }
            let timer = Timer(timeInterval: progressTimerInterval, target: self, selector: #selector(progressTick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            progressTimer = timer
        } else {
            invalidateProgressTimer()
        }
    }

    private func invalidateProgressTimer() {
        progressTimer?.invalidate()
        progressTimer = nil
    }

    func nowDate() -> Date {
        Date().addingTimeInterval(clockOffset)
    }

    /// Advances the visible position using wall-clock elapsed time so a stopped
    /// timer (popover hidden) never leaves the timeline stuck in the past.
    private func advanceProgressToNow() {
        let now = nowDate()
        guard playbackState == .playing, let anchor = positionAnchorDate else { return }
        positionAnchorDate = now
        let elapsed = now.timeIntervalSince(anchor)
        guard elapsed > 0 else { return }
        let elapsedMs = UInt32(min(Double(UInt32.max), elapsed * 1000))
        let (sum, overflow) = currentPositionMs.addingReportingOverflow(elapsedMs)
        let next = overflow ? UInt32.max : sum
        if currentDurationMs > 0 {
            currentPositionMs = min(next, currentDurationMs)
        } else {
            currentPositionMs = next
        }
        nowPlaying.setPosition(currentPositionMs)
    }

    @objc private func progressTick() {
        guard isPopoverVisible, playbackState == .playing else {
            invalidateProgressTimer()
            return
        }
        advanceProgressToNow()
    }

    // MARK: Selection & activation

    func isSelectableRow(_ row: Int) -> Bool {
        guard rows.indices.contains(row) else { return false }
        switch rows[row] {
        case .header, .back:
            return false
        default:
            return true
        }
    }

    private func firstSelectableRow() -> Int? {
        rows.indices.first(where: { isSelectableRow($0) })
    }

    func selectedFirstIfNeeded() {
        if let first = firstSelectableRow() {
            tableView.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        } else {
            tableView.deselectAll(nil)
        }
    }

    func restoreSelectionOrFirst(_ previousRow: Int) {
        if isSelectableRow(previousRow) {
            tableView.selectRowIndexes(IndexSet(integer: previousRow), byExtendingSelection: false)
        } else {
            selectedFirstIfNeeded()
        }
    }

    private func moveSelection(by delta: Int) {
        let selectable = rows.indices.filter { isSelectableRow($0) }
        guard !selectable.isEmpty else { return }
        let current = tableView.selectedRow
        let nextIndex: Int
        if let position = selectable.firstIndex(of: current) {
            let candidate = position + delta
            if candidate < 0 {
                nextIndex = selectable.last!
            } else if candidate >= selectable.count {
                nextIndex = selectable.first!
            } else {
                nextIndex = selectable[candidate]
            }
        } else {
            nextIndex = delta >= 0 ? selectable.first! : selectable.last!
        }
        tableView.selectRowIndexes(IndexSet(integer: nextIndex), byExtendingSelection: false)
        tableView.scrollRowToVisible(nextIndex)
    }

    static func continuationURIs(from tracks: [SpotifyTrack], startingAt index: Int, maxCount: Int = 50) -> [String] {
        guard maxCount > 0, tracks.indices.contains(index) else { return [] }
        var seen = Set<String>()
        var uris: [String] = []
        uris.reserveCapacity(min(maxCount, tracks.count - index))
        for track in tracks[index...] {
            let uri = track.uri
            guard !uri.isEmpty, seen.insert(uri).inserted else { continue }
            uris.append(uri)
            if uris.count == maxCount { break }
        }
        return uris
    }

    /// Fallback URI batch when shuffle is enabled: keeps the clicked track first
    /// so playback starts on it, then includes tracks from both after and before
    /// `index` so tracks near the end of a page still have a full shuffle pool.
    static func wrappedFallbackURIs(from tracks: [SpotifyTrack], startingAt index: Int, maxCount: Int = 100) -> [String] {
        guard maxCount > 0, tracks.indices.contains(index) else { return [] }
        var seen = Set<String>()
        var uris: [String] = []
        uris.reserveCapacity(min(maxCount, tracks.count))
        for track in tracks[index...] {
            let uri = track.uri
            guard !uri.isEmpty, seen.insert(uri).inserted else { continue }
            uris.append(uri)
            if uris.count == maxCount { return uris }
        }
        for track in tracks[..<index] {
            let uri = track.uri
            guard !uri.isEmpty, seen.insert(uri).inserted else { continue }
            uris.append(uri)
            if uris.count == maxCount { break }
        }
        return uris
    }

    private static func trackFromRow(_ row: Row) -> (track: SpotifyTrack, contextURI: String?)? {
        switch row {
        case .track(let track, let contextURI):
            return (track, contextURI)
        case .topResult(.track(let track)):
            return (track, nil)
        case .recent(.track(let track)):
            return (track, nil)
        default:
            return nil
        }
    }

    private func trackIndex(forRow row: Int) -> Int? {
        guard rows.indices.contains(row), Self.trackFromRow(rows[row]) != nil else { return nil }
        return rows[..<row].reduce(0) { count, candidate in
            Self.trackFromRow(candidate) != nil ? count + 1 : count
        }
    }

    func playRow(_ row: Int) {
        guard !hasStaleSearchRows, rows.indices.contains(row), let entry = Self.trackFromRow(rows[row]) else { return }
        let track = entry.track
        let contextURI = entry.contextURI
        if isSearching || isShowingRecentSearches {
            recordRecentSearch(.track(track))
        }
        nowPlaying.setPlaybackState(.loading)
        let onFailure: () -> Void = { [weak self] in
            self?.revertOptimisticPlaybackState()
        }
        if let contextURI {
            if let detail = playlistDetail, detail.playlist.spotifyURI == contextURI {
                recordRecentPlaylist(detail.playlist)
            }
            actions.onPlayTrack(track, contextURI, nil, nil, onFailure)
            return
        }
        let index = trackIndex(forRow: row) ?? 0
        if !isSearching, !isShowingRecentSearches, albumDetail == nil, artistDetail == nil, playlistDetail == nil, libraryDestination == .liked {
            let fallbackURIs = shuffleOn
                ? Self.wrappedFallbackURIs(from: likedSongsPage.items, startingAt: index)
                : Self.continuationURIs(from: likedSongsPage.items, startingAt: index)
            actions.onPlayTrack(
                track,
                SpotifyWebAPIClient.likedSongsContextSentinel,
                fallbackURIs,
                index,
                onFailure
            )
            return
        }
        let tracks: [SpotifyTrack]
        if isSearching || isShowingRecentSearches {
            tracks = rows.compactMap { Self.trackFromRow($0)?.track }
        } else if let detail = albumDetail {
            tracks = detail.tracksPage.items
        } else if let detail = artistDetail {
            tracks = detail.tracks
        } else if let detail = playlistDetail {
            tracks = detail.tracksPage.items
        } else {
            switch libraryDestination {
            case .liked:
                tracks = likedSongsPage.items
            case .queue, .recentlyPlayed:
                tracks = snapshot ?? []
            case .home, .playlists, .albums:
                tracks = []
            }
        }
        actions.onPlayTrack(track, nil, Self.continuationURIs(from: tracks, startingAt: index), nil, onFailure)
    }

    private func activateRow(_ row: Int) {
        guard !hasStaleSearchRows, rows.indices.contains(row) else { return }
        switch rows[row] {
        case .header:
            break
        case .back:
            exitDetail()
        case .likedSongs:
            switchLibrary(to: .liked)
        case .topResult(let top):
            recordRecentSearch(top.recentItem)
            switch top {
            case .track:
                playRow(row)
            case .artist(let artist):
                enterArtist(artist)
            case .album(let album):
                enterAlbum(album)
            case .playlist(let playlist):
                enterPlaylist(playlist)
            }
        case .track:
            playRow(row)
        case .album(let album):
            if isSearching { recordRecentSearch(.album(album)) }
            enterAlbum(album)
        case .artist(let artist):
            if isSearching { recordRecentSearch(.artist(artist)) }
            enterArtist(artist)
        case .playlist(let playlist):
            if isSearching { recordRecentSearch(.playlist(playlist)) }
            enterPlaylist(playlist)
        case .recent(let item):
            recordRecentSearch(item)
            switch item {
            case .track:
                playRow(row)
            case .artist(let artist):
                enterArtist(artist)
            case .album(let album):
                enterAlbum(album)
            case .playlist(let playlist):
                enterPlaylist(playlist)
            }
        }
    }

    private func activateSelectedRow() {
        guard !hasStaleSearchRows else { return }
        let row = tableView.selectedRow
        if isSelectableRow(row) {
            activateRow(row)
        } else if let first = firstSelectableRow() {
            tableView.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
            activateRow(first)
        }
    }

    @objc private func tableClicked() {
        guard !hasStaleSearchRows else { return }
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        if isSelectableRow(row) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        activateRow(row)
    }

    // MARK: Spotify Connect device switcher

    private func openDeviceSwitcher() {
        setActionsOpen(false)
        deviceMenuTask?.cancel()
        showToast("Loading devices…", autoDismissSeconds: 0)
        deviceMenuTask = Task { [weak self] in
            guard let self else { return }
            guard let menu = await self.fetchDeviceMenu() else {
                if !Task.isCancelled { self.clearToast() }
                return
            }
            guard !Task.isCancelled, self.isPopoverVisible else {
                if !Task.isCancelled { self.clearToast() }
                return
            }
            self.deviceMenuTask = nil
            self.clearToast()
            let anchor = self.nowPlaying.deviceMenuAnchorView
            let point = NSPoint(x: 0, y: anchor.bounds.height + 4)
            menu.popUp(positioning: nil, at: point, in: anchor)
        }
    }

    private func fetchDeviceMenu() async -> NSMenu? {
        do {
            let devices = try await api.devices()
            guard !Task.isCancelled else { return nil }
            return makeDeviceMenu(devices: devices)
        } catch is CancellationError {
            return nil
        } catch {
            guard !Task.isCancelled else { return nil }
            showError(ErrorPresenter.present(error).message)
            return nil
        }
    }

    func makeDeviceMenu(devices: [SpotifyDevice]) -> NSMenu {
        let menu = NSMenu()
        if devices.isEmpty {
            let emptyItem = menu.addItem(withTitle: "No Connect devices found", action: nil, keyEquivalent: "")
            emptyItem.isEnabled = false
            return menu
        }
        for device in devices {
            let title = "\(device.name) (\(device.type))"
            let item = menu.addItem(withTitle: title, action: #selector(selectDevice(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = device
            item.state = device.isActive ? .on : .off
            item.isEnabled = device.isRestricted != true
        }
        return menu
    }

    @objc private func selectDevice(_ sender: NSMenuItem) {
        guard let device = sender.representedObject as? SpotifyDevice,
              let deviceID = device.id?.trimmingCharacters(in: .whitespacesAndNewlines),
              !deviceID.isEmpty else { return }
        let api = self.api
        Task { [weak self] in
            do {
                try await api.transferPlayback(deviceID: deviceID, play: true)
                guard !Task.isCancelled, let self, self.isPopoverVisible else { return }
                self.showInfo("Connecting to \(device.name)…", autoDismissSeconds: 1.8)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self, self.isPopoverVisible else { return }
                self.showError(ErrorPresenter.present(error).message)
            }
        }
    }

    // MARK: Testing hooks (internal, zero runtime overhead)

    var debugStatusText: String { statusLabel.stringValue }
    var debugIsStatusHidden: Bool { statusLabel.isHidden }
    var debugCurrentPositionMs: UInt32 { currentPositionMs }
    func debugAdvanceClock(by seconds: TimeInterval) { clockOffset += seconds }
    var debugIsInPlaylistDetail: Bool { playlistDetail != nil }
    var debugIsInAlbumDetail: Bool { albumDetail != nil }
    var debugIsInArtistDetail: Bool { artistDetail != nil }
    var debugSnapshotCount: Int { snapshot?.count ?? 0 }
    var debugBannerIsError: Bool { errorLabel.textColor == .systemRed }
    var debugBannerText: String { errorLabel.stringValue }
    var debugToastText: String { toastLabel.stringValue }
    var debugIsToastVisible: Bool { !toastPill.isHidden }
    var debugErrorContainerFrame: NSRect { errorContainer.frame }
    var debugScrollViewFrame: NSRect { scrollView.frame }
    var debugSearchCacheCount: Int { searchStore.cacheCount }
    var debugScrollViewAlpha: CGFloat { scrollView.alphaValue }
    var debugSearchFocusCueVisible: Bool { !searchFocusUnderline.isHidden }
    var debugActiveDeviceName: String? { activeDeviceName }
    var debugDisplayOptionsRefreshCount: Int { displayOptionsRefreshCount }
    var debugRowCount: Int { rows.count }
    var debugIsActionsOpen: Bool { isActionsOpen }
    var debugIsSearching: Bool { isSearching }
    var debugLibraryDestination: LibraryDestination { libraryDestination }
    var debugSelectedRow: Int { tableView.selectedRow }
    var debugNowPlayingDurationText: String { nowPlaying.debugDurationText }
    var debugHighlightedTickIndex: Int? { nowPlaying.debugHighlightedTickIndex }
    var debugScrubberEnabled: Bool { nowPlaying.debugScrubberEnabled }
    var debugNowPlayingShuffleOn: Bool { nowPlaying.debugShuffleOn }
    var debugNowPlayingRepeatMode: RepeatMode { nowPlaying.debugRepeatMode }
    var debugNowPlayingShuffleTooltip: String { nowPlaying.debugShuffleTooltip }
    var debugNowPlayingRepeatTooltip: String { nowPlaying.debugRepeatTooltip }
    var debugNowPlayingRepeatSymbol: String { nowPlaying.debugRepeatSymbolName }
    var debugNowPlayingPlaybackState: PlaybackState { nowPlaying.debugPlaybackState }
    var debugNowPlayingArtistClickable: Bool { nowPlaying.debugArtistClickable }

    func debugClickNowPlayingShuffle() { nowPlaying.debugClickShuffle() }
    func debugClickNowPlayingRepeat() { nowPlaying.debugClickRepeat() }
    func debugClickNowPlayingArtist() { nowPlaying.debugClickArtist() }
    func debugFetchDeviceMenu() async -> NSMenu? { await fetchDeviceMenu() }
    func debugLoadMoreForCurrentViewIfNeeded(row: Int) { loadMoreForCurrentViewIfNeeded(row: row) }

    var debugActiveSearchFilter: SearchFilter { activeSearchFilter }
    var debugIsFilterBarVisible: Bool { !searchFilterBar.isHidden }
    var debugIsShowingRecentSearches: Bool { isShowingRecentSearches }
    var debugRecentSearchCount: Int { recentSearchesStore.items.count }
    var debugRecentPlaylistCount: Int { recentPlaylistsStore.entries.count }
    func debugSelectSearchFilter(_ filter: SearchFilter) { selectSearchFilter(filter) }
    func debugToggleRecentSearches() { toggleRecentSearchesPressed() }

    func debugRowTrailingText(at row: Int) -> String? {
        guard rows.indices.contains(row) else { return nil }
        let view = self.tableView(self.tableView, viewFor: nil, row: row)
        if let trackRow = view as? TrackRowView { return trackRow.debugTrailingText }
        if let topRow = view as? TopResultRowView { return topRow.debugTrailingText }
        return nil
    }

    func debugRowTitleText(at row: Int) -> String? {
        guard rows.indices.contains(row) else { return nil }
        let view = self.tableView(self.tableView, viewFor: nil, row: row)
        if let trackRow = view as? TrackRowView { return trackRow.debugTitleText }
        if let topRow = view as? TopResultRowView { return topRow.debugTitleText }
        return nil
    }

    func debugTopResultView(at row: Int) -> TopResultRowView? {
        guard rows.indices.contains(row) else { return nil }
        return self.tableView(self.tableView, viewFor: nil, row: row) as? TopResultRowView
    }

    func debugTrackRowView(at row: Int) -> TrackRowView? {
        guard rows.indices.contains(row) else { return nil }
        return self.tableView(self.tableView, viewFor: nil, row: row) as? TrackRowView
    }

    func debugSetSearchText(_ text: String) {
        searchField.stringValue = text
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField))
    }

    func debugEnterPlaylist(_ playlist: SpotifyPlaylist) {
        enterPlaylist(playlist)
    }

    func debugEnterArtist(_ artist: SpotifyArtist) {
        enterArtist(artist)
    }

    func debugEnterAlbum(_ album: SpotifyAlbum) {
        enterAlbum(album)
    }

    func debugRowTrackURIs() -> [String] {
        rows.compactMap { Self.trackFromRow($0)?.track.uri }
    }

    func debugRowAlbumIDs() -> [String] {
        rows.compactMap { row in
            if case .album(let album) = row { return album.id ?? album.albumIDFromURI }
            return nil
        }
    }

    func debugRowPlaylistIDs() -> [String] {
        rows.compactMap { row in
            if case .playlist(let playlist) = row { return playlist.id }
            return nil
        }
    }

    var debugSearchFieldText: String { searchField.stringValue }
    var debugSearchHasFocus: Bool {
        searchField.currentEditor() != nil || view.window?.firstResponder === searchField
    }
    var debugKnownSavedTrackURIs: Set<String> { knownSavedTrackURIs }
    var debugKnownUnsavedTrackURIs: Set<String> { knownUnsavedTrackURIs }
    var debugKnownSavedAlbumURIs: Set<String> { knownSavedAlbumURIs }
    var debugKnownUnsavedAlbumURIs: Set<String> { knownUnsavedAlbumURIs }
    var debugScrollOriginY: CGFloat { scrollView.contentView.bounds.origin.y }
    var debugSnapshotTaskActive: Bool { snapshotTask != nil }

    func debugScrollTo(y: CGFloat) {
        scrollView.contentView.scroll(to: NSPoint(x: 0, y: y))
        scrollView.reflectScrolledClipView(scrollView.contentView)
    }

    func debugLibraryMenu() -> NSMenu {
        makeLibraryMenu()
    }

    @discardableResult
    func debugHandleKeyDown(_ event: NSEvent) -> NSEvent? {
        handleKeyDown(event)
    }

    // MARK: Keyboard monitor (popover-scoped, no Accessibility permission)

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPopoverVisible, event.window === self.view.window else { return event }
            return self.handleKeyDown(event)
        }
    }

    private func removeKeyMonitor() {
        if let keyMonitor {
            NSEvent.removeMonitor(keyMonitor)
        }
        keyMonitor = nil
    }

    private func handleKeyDown(_ event: NSEvent) -> NSEvent? {
        if (searchField.currentEditor() as? NSTextView)?.hasMarkedText() == true {
            return event
        }
        updateSearchFocusAppearance()
        if isOnboardingVisible {
            if event.keyCode == 53 {
                actions.onRequestClose()
                return nil
            }
            return event
        }

        let modifiers = event.modifierFlags.intersection([.command, .shift, .control, .option])
        if modifiers == .command {
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "k": setActionsOpen(!isActionsOpen)
            case "f":
                setActionsOpen(false)
                focusSearch()
            case "l": actions.onToggleLike()
            case "1": switchLibrary(to: .home)
            case "2": switchLibrary(to: .playlists)
            case "3": switchLibrary(to: .liked)
            case "4": switchLibrary(to: .albums)
            case "5": switchLibrary(to: .queue)
            case "6": switchLibrary(to: .recentlyPlayed)
            case ".": actions.onPlayPause()
            case "[": actions.onPrevious()
            case "]": actions.onNext()
            default: return event
            }
            return nil
        }
        if modifiers == .option, isSearching, !isActionsOpen {
            if event.keyCode == 123 { // Option+Left
                let next = searchFilterBar.cycleFilter(by: -1)
                selectSearchFilter(next)
                return nil
            } else if event.keyCode == 124 { // Option+Right
                let next = searchFilterBar.cycleFilter(by: 1)
                selectSearchFilter(next)
                return nil
            }
        }
        guard modifiers.isEmpty else { return event }

        // Under Full Keyboard Access, let focused buttons and the seek scrubber
        // handle their own Space / Return / arrow keys instead of hijacking them.
        if let responder = view.window?.firstResponder as? NSView,
           responder is NSButton || responder is TickScrubberView {
            switch event.keyCode {
            case 49, 36, 76, 123, 124:
                return event
            default:
                break
            }
        }

        if isActionsOpen {
            switch event.keyCode {
            case 123, 124:
                _ = actionsPanel.adjustVolume(byFractionDelta: event.keyCode == 123 ? -0.05 : 0.05)
                return nil
            case 53: // Esc
                setActionsOpen(false)
                return nil
            case 125: // Down
                actionsPanel.moveSelection(by: 1)
                return nil
            case 126: // Up
                actionsPanel.moveSelection(by: -1)
                return nil
            case 36, 76: // Return / Enter
                actionsPanel.activateSelected()
                return nil
            default:
                return nil
            }
        }

        switch event.keyCode {
        case 49: // Space
            let isEditingSearch = searchField.currentEditor() != nil || view.window?.firstResponder === searchField
            if isEditingSearch && !searchField.stringValue.isEmpty {
                return event
            }
            actions.onPlayPause()
            return nil
        case 125: // down arrow
            moveSelection(by: 1)
            return nil
        case 126: // up arrow
            moveSelection(by: -1)
            return nil
        case 36, 76: // return / enter
            activateSelectedRow()
            return nil
        case 123: // left arrow
            if searchField.stringValue.isEmpty, !isSearching,
               albumDetail != nil || artistDetail != nil || playlistDetail != nil {
                exitDetail()
                return nil
            }
            return event
        case 53: // escape (progressive: Actions -> Search -> Recent Searches -> Playlist/Artist detail -> Close)
            if !searchField.stringValue.isEmpty || isSearching {
                clearSearch()
            } else if isShowingRecentSearches {
                isShowingRecentSearches = false
                refreshCurrentView()
            } else if albumDetail != nil || artistDetail != nil || playlistDetail != nil {
                exitDetail()
            } else {
                actions.onRequestClose()
            }
            return nil
        default:
            return event
        }
    }
}

