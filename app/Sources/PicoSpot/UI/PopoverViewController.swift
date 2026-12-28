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
    var onAddToQueue: (SpotifyTrack) -> Void = { _ in }
    var onLikeTrack: (SpotifyTrack, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onUnlikeTrack: (SpotifyTrack, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onSaveAlbum: (SpotifyAlbum, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onUnsaveAlbum: (SpotifyAlbum, @escaping (Bool) -> Void) -> Void = { _, completion in completion(true) }
    var onRequestClose: () -> Void
}

@MainActor
final class PopoverViewController: NSViewController {
    enum BannerStyle { case info, error }

    enum LibraryDestination: String, CaseIterable {
        case home = "Home"
        case playlists = "Playlists"
        case liked = "Liked Songs"
        case albums = "Liked Albums"
        case queue = "Up Next"
        case recentlyPlayed = "Recently Played"

        var title: String { rawValue }
    }

    private enum HeaderAction {
        case seeAll(SearchFilter)
        case clearRecents
    }

    private enum Row {
        case header(String, action: HeaderAction? = nil)
        case back(String)
        case likedSongs
        case topResult(SearchTopResult)
        case track(SpotifyTrack, contextURI: String?)
        case album(SpotifyAlbum)
        case artist(SpotifyArtist)
        case playlist(SpotifyPlaylist)
        case recent(RecentSearchItem)
    }

    private enum SearchTopResult {
        case track(SpotifyTrack)
        case artist(SpotifyArtist)
        case album(SpotifyAlbum)
        case playlist(SpotifyPlaylist)

        var recentItem: RecentSearchItem {
            switch self {
            case .track(let track): return .track(track)
            case .artist(let artist): return .artist(artist)
            case .album(let album): return .album(album)
            case .playlist(let playlist): return .playlist(playlist)
            }
        }
    }

    private struct SearchSessionResult {
        let query: String
        let bestMatch: SpotifyBestMatch?
        var tracks: [SpotifyTrack]
        var tracksNextOffset: Int?
        var artists: [SpotifyArtist]
        var artistsNextOffset: Int?
        var albums: [SpotifyAlbum]
        var albumsNextOffset: Int?
        var playlists: [SpotifyPlaylist]
        var playlistsNextOffset: Int?
    }

    private struct ReturnSearchState {
        let query: String
        let filter: SearchFilter
        let result: SearchSessionResult?
        let rows: [Row]
        let selection: Int
    }

    private struct BannerNotice {
        let message: String
        let style: BannerStyle
        let actionTitle: String?
        let action: (() -> Void)?
    }

    private struct AlbumDetail {
        let album: SpotifyAlbum
        let id: String
        var tracks: [SpotifyTrack] = []
        var nextOffset: Int? = 0
        var loading = false
    }

    private struct ArtistDetail {
        let instance = UUID()
        let artist: SpotifyArtist
        let id: String
        var tracks: [SpotifyTrack] = []
        var albums: [SpotifyAlbum] = []
        var albumsNextOffset: Int? = 0
        var loadingMoreAlbums = false
        var loading = false
        var loaded = false
    }

    private var albumDetail: AlbumDetail?
    private var albumTask: Task<Void, Never>?
    private var artistDetail: ArtistDetail?
    private var artistTask: Task<Void, Never>?
    private var artistLookupTask: Task<Void, Never>?
    private var deviceMenuTask: Task<Void, Never>?
    private var returnSearch: ReturnSearchState?
    private var snapshot: [SpotifyTrack]?
    private var snapshotTask: Task<Void, Never>?
    private var homeRows: [Row]?
    private var homeHistory: [SpotifyPlayHistoryItem]?
    private var homeTask: Task<Void, Never>?
    private var dismissTask: Task<Void, Never>?
    private var likedRevision = 0
    private var likedAlbumsRevision = 0

    private struct PlaylistDetail {
        let instance = UUID()
        let playlist: SpotifyPlaylist
        var tracks: [SpotifyTrack]
        var nextOffset: Int?
        var loading: Bool
        var loaded: Bool
    }

    private let api: SpotifyWebAPIClient
    private let artworkCache: ArtworkCache
    private let actions: PopoverActions
    private let recentSearchesStore: RecentSearchesStore
    private let recentPlaylistsStore: RecentPlaylistsStore
    private let searchDebounceInterval: Duration
    private let progressTimerInterval: TimeInterval
    private let onboardingVC = OnboardingViewController()

    private let rootView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
    private let surfaceOverlay = SurfaceTintView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
    private let mainContainer = NSView()
    private let nowPlaying = NowPlayingView()

    // Fixed command bar
    private let searchBarContainer = NSView()
    private let searchIcon = NSImageView()
    private let searchDivider = HairlineView()
    private let searchFocusUnderline = NSView()
    private lazy var libraryEdge = searchField.trailingAnchor.constraint(equalTo: libraryButton.leadingAnchor, constant: -8)
    private lazy var recentEdge = searchField.trailingAnchor.constraint(equalTo: recentSearchesButton.leadingAnchor, constant: -6)
    private lazy var clearEdge = searchField.trailingAnchor.constraint(equalTo: clearSearchButton.leadingAnchor, constant: -8)
    private let searchField = NSTextField()
    private let recentSearchesButton = QuietSymbolButton()
    private let libraryButton = LibrarySelectorButton()
    private let clearSearchButton = QuietSymbolButton()

    // Spotify-style category filter pills (shown only while searching)
    private let searchFilterBar = SearchFilterBarView()
    private var searchFilterHeightConstraint: NSLayoutConstraint?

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
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()

    // Actions overlay (⌘K)
    private let actionsPanel = ActionsPanelView()
    private var isActionsOpen = false
    private weak var previousFirstResponder: NSResponder?

    // Data state
    private var libraryDestination: LibraryDestination = .home
    private var isSearching = false
    private var isShowingRecentSearches = false
    private var activeSearchFilter: SearchFilter = .all
    private var activeSearchResult: SearchSessionResult?
    private var rows: [Row] = [] {
        didSet { updatePrimaryAction() }
    }
    private var lastSearchRows: [Row] = []
    private var currentSearchQuery = ""
    private var searchTask: Task<Void, Never>?
    private var searchPaginationTask: Task<Void, Never>?
    private var searchLoadingDelayTask: Task<Void, Never>?
    private var searchCache: [String: SearchSessionResult] = [:]
    private var searchCacheOrder: [String] = []
    private let searchCacheLimit = 16
    private var isSearchingStatusVisible = false
    private var searchFailed = false

    private var playlists: [SpotifyPlaylist] = []
    private var playlistsNextOffset: Int? = 0
    private var playlistsLoaded = false
    private var playlistsLoading = false
    private var playlistDetail: PlaylistDetail?

    private var likedTracks: [SpotifyTrack] = []
    private var likedNextOffset: Int? = 0
    private var likedLoaded = false
    private var likedLoading = false
    private var knownSavedTrackURIs: Set<String> = []
    private var knownUnsavedTrackURIs: Set<String> = []

    private var likedAlbums: [SpotifyAlbum] = []
    private var likedAlbumsNextOffset: Int? = 0
    private var likedAlbumsLoaded = false
    private var likedAlbumsLoading = false
    private var knownSavedAlbumURIs: Set<String> = []
    private var knownUnsavedAlbumURIs: Set<String> = []

    private struct TrackedDataTask {
        let id: UUID
        let task: Task<Void, Never>
    }
    private var dataEpoch = 0
    private var dataTasks: [TrackedDataTask] = []

    private var isOnboardingVisible = true
    private var isPopoverVisible = false
    private var progressTimer: Timer?
    private var keyMonitor: Any?

    // Playback state
    private var currentTrack: EngineTrack?
    private var currentArtworkURL: URL?
    private var artworkAccent = PicoSpotTheme.fallbackAccent
    private var playbackState: PlaybackState = .stopped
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
        nowPlaying.onClickArtist = { [weak self] in self?.goToCurrentArtist() }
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

    private func updateStatusLabel() {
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
            text = detail.tracks.isEmpty ? (detail.loading ? "Loading tracks…" : "No tracks in this album") : ""
        } else if let detail = artistDetail {
            if !detail.tracks.isEmpty || !detail.albums.isEmpty {
                text = ""
            } else if detail.loading {
                text = "Loading artist…"
            } else if detail.loaded {
                text = "No tracks or albums found"
            } else {
                text = ""
            }
        } else if let detail = playlistDetail {
            if !detail.tracks.isEmpty {
                text = ""
            } else {
                text = detail.loading ? "Loading tracks…" : "No tracks in this playlist"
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
                } else if playlistsLoading {
                    text = "Loading playlists…"
                } else if playlistsLoaded {
                    text = "No playlists found"
                } else {
                    text = ""
                }
            case .liked:
                if !rows.isEmpty {
                    text = ""
                } else if likedLoading {
                    text = "Loading liked songs…"
                } else if likedLoaded {
                    text = "No liked songs yet"
                } else {
                    text = ""
                }
            case .albums:
                if !rows.isEmpty {
                    text = ""
                } else if likedAlbumsLoading {
                    text = "Loading liked albums…"
                } else if likedAlbumsLoaded {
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

    private func updateSearchFocusAppearance() {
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

    private func clearSnapshot() {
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

    private func clearAlbum() {
        albumTask?.cancel()
        albumTask = nil
        albumDetail = nil
    }

    private func clearArtist() {
        artistTask?.cancel()
        artistTask = nil
        artistDetail = nil
    }

    private func cancelArtistLookup() {
        artistLookupTask?.cancel()
        artistLookupTask = nil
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
            albumDetail?.loading = false
            artistTask?.cancel()
            artistTask = nil
            artistDetail?.loading = false
            artistDetail?.loadingMoreAlbums = false
            playlistDetail?.loading = false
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
        searchCache.removeAll()
        searchCacheOrder.removeAll()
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
        playlistsLoading = false
        likedLoading = false
        likedAlbumsLoading = false
        showError("")
        statusLabel.isHidden = true
        statusLabel.stringValue = ""
    }

    func invalidateLikedSongsCache() {
        likedRevision += 1
        likedLoaded = false
        likedLoading = false
        likedNextOffset = 0
        likedTracks = []
        if isPopoverVisible, !isSearching, !isShowingRecentSearches, albumDetail == nil, artistDetail == nil, playlistDetail == nil, libraryDestination == .liked {
            refreshCurrentView()
        }
    }

    func invalidateLikedAlbumsCache() {
        likedAlbumsRevision += 1
        likedAlbumsLoaded = false
        likedAlbumsLoading = false
        likedAlbumsNextOffset = 0
        likedAlbums = []
        if isPopoverVisible, !isSearching, !isShowingRecentSearches, albumDetail == nil, artistDetail == nil, playlistDetail == nil, libraryDestination == .albums {
            refreshCurrentView()
        }
    }

    func clearLibraryCache() {
        resetBrowsingTasks(keepLocation: false)
        playlists = []
        playlistsNextOffset = 0
        playlistsLoaded = false
        playlistsLoading = false
        likedTracks = []
        likedNextOffset = 0
        likedLoaded = false
        likedLoading = false
        knownSavedTrackURIs.removeAll()
        knownUnsavedTrackURIs.removeAll()
        likedAlbums = []
        likedAlbumsNextOffset = 0
        likedAlbumsLoaded = false
        likedAlbumsLoading = false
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

    private func recordLikedState(uri: String, saved: Bool) {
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

    private func isTrackSaved(_ track: SpotifyTrack) -> Bool {
        let uri = track.uri
        if knownSavedTrackURIs.contains(uri) { return true }
        if knownUnsavedTrackURIs.contains(uri) { return false }
        if currentTrack?.uri == uri { return liked }
        return likedTracks.contains { $0.uri == uri }
    }

    private func recordSavedAlbumState(uri: String, saved: Bool) {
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

    private func isAlbumSaved(_ album: SpotifyAlbum) -> Bool {
        if let uri = album.spotifyURI {
            if knownSavedAlbumURIs.contains(uri) { return true }
            if knownUnsavedAlbumURIs.contains(uri) { return false }
        }
        return likedAlbums.contains { Self.matches($0, album) }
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

    private func nowDate() -> Date {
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

    // MARK: Data loading

    private func refreshCurrentView() {
        updateSearchControlsVisibility()
        if isSearching {
            rows = lastSearchRows
            tableView.reloadData()
            selectedFirstIfNeeded()
            if lastSearchRows.isEmpty, !currentSearchQuery.isEmpty, activeSearchResult == nil {
                scheduleSearch(query: currentSearchQuery, debounce: false)
            }
        } else if isShowingRecentSearches {
            rows = buildRecentSearchRows()
            tableView.reloadData()
            selectedFirstIfNeeded()
        } else if let detail = albumDetail {
            rows = [.back(detail.album.name)] + trackRows(detail.tracks, context: detail.album.spotifyURI)
            tableView.reloadData()
            selectedFirstIfNeeded()
            if detail.nextOffset == 0 { loadAlbumTracks() }
        } else if let detail = artistDetail {
            rows = artistDetailRows(detail)
            tableView.reloadData()
            selectedFirstIfNeeded()
            if !detail.loaded && !detail.loading { loadArtist() }
        } else if let detail = playlistDetail {
            rows = [.back(detail.playlist.name)] + trackRows(detail.tracks, context: detail.playlist.spotifyURI)
            tableView.reloadData()
            selectedFirstIfNeeded()
            if !detail.loaded { loadMorePlaylistTracks() }
        } else {
            switch libraryDestination {
            case .home:
                rows = homeRows ?? []
                tableView.reloadData()
                selectedFirstIfNeeded()
                if homeRows == nil, homeTask == nil { loadHome() }
            case .queue, .recentlyPlayed:
                rows = trackRows(snapshot ?? [])
                tableView.reloadData()
                selectedFirstIfNeeded()
                if snapshot == nil, snapshotTask == nil { loadSnapshot() }
            case .playlists:
                rows = playlists.map { .playlist($0) }
                tableView.reloadData()
                selectedFirstIfNeeded()
                if !playlistsLoaded && !playlistsLoading {
                    loadPlaylists(reset: true)
                }
            case .liked:
                rows = trackRows(likedTracks)
                tableView.reloadData()
                selectedFirstIfNeeded()
                if !likedLoaded && !likedLoading {
                    loadLikedSongs(reset: true)
                }
            case .albums:
                rows = likedAlbums.map { .album($0) }
                tableView.reloadData()
                selectedFirstIfNeeded()
                if !likedAlbumsLoaded && !likedAlbumsLoading {
                    loadLikedAlbums(reset: true)
                }
            }
        }
        updateStatusLabel()
    }

    private func trackRows(_ tracks: [SpotifyTrack], context: String? = nil) -> [Row] {
        tracks.map { .track($0, contextURI: context) }
    }

    private func artistDetailRows(_ detail: ArtistDetail) -> [Row] {
        var built: [Row] = [.back(detail.artist.name)]
        if !detail.tracks.isEmpty {
            built.append(.header("Popular"))
            built.append(contentsOf: trackRows(detail.tracks))
        }
        if !detail.albums.isEmpty {
            built.append(.header("Albums"))
            built.append(contentsOf: detail.albums.map { .album($0) })
        }
        return built
    }

    private static let iso8601WithFractional: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()

    private static let iso8601Basic: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        return formatter
    }()

    private static func parseISO8601Date(_ raw: String?) -> Date? {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        return iso8601WithFractional.date(from: raw) ?? iso8601Basic.date(from: raw)
    }

    private static func playlistID(fromURI uri: String) -> String? {
        let prefix = "spotify:playlist:"
        guard uri.hasPrefix(prefix) else { return nil }
        let suffix = uri.dropFirst(prefix.count)
        return suffix.isEmpty ? nil : String(suffix)
    }

    private func recordRecentPlaylist(_ playlist: SpotifyPlaylist) {
        recentPlaylistsStore.record(playlist, at: nowDate())
        if let history = homeHistory {
            homeRows = Self.buildHomeFeed(
                from: history,
                playlists: playlists,
                recentPlaylists: recentPlaylistsStore.entries
            )
        }
    }

    private func playPlaylist(_ playlist: SpotifyPlaylist) {
        recordRecentPlaylist(playlist)
        actions.onPlayContext(playlist.spotifyURI)
    }

    private func loadHome() {
        let epoch = dataEpoch
        homeTask = Task { [weak self] in
            guard !Task.isCancelled, let self else { return }
            do {
                let history = try await self.api.recentlyPlayed(limit: 50, before: nil)
                guard !Task.isCancelled else { return }
                let localURIs = Set(self.recentPlaylistsStore.entries.map { $0.playlist.spotifyURI })
                let localIDs = Set(self.recentPlaylistsStore.entries.map { $0.playlist.id })
                let hasUnresolvedPlaylistContext = history.itemList.contains { item in
                    guard item.context?.type == "playlist",
                          let uri = item.context?.uri,
                          !uri.isEmpty else { return false }
                    if localURIs.contains(uri) { return false }
                    if let id = Self.playlistID(fromURI: uri), localIDs.contains(id) { return false }
                    return true
                }
                let availablePlaylists: [SpotifyPlaylist]
                if hasUnresolvedPlaylistContext {
                    if self.playlistsLoaded {
                        availablePlaylists = self.playlists
                    } else if let page = try? await self.api.playlists(offset: 0) {
                        availablePlaylists = page.itemList
                        if !Task.isCancelled, self.dataEpoch == epoch, !self.playlistsLoaded, !self.playlistsLoading {
                            self.playlists = page.itemList
                            self.playlistsNextOffset = page.next == nil || page.rawItemCount == 0 ? nil : page.rawItemCount
                            self.playlistsLoaded = true
                        }
                    } else {
                        availablePlaylists = []
                    }
                } else if self.playlistsLoaded {
                    availablePlaylists = self.playlists
                } else {
                    availablePlaylists = []
                }
                guard !Task.isCancelled else { return }
                self.homeTask = nil
                guard self.playlistDetail == nil, self.libraryDestination == .home,
                      !self.isSearching, !self.isShowingRecentSearches,
                      self.albumDetail == nil, self.artistDetail == nil else { return }
                self.homeHistory = history.itemList
                self.homeRows = Self.buildHomeFeed(
                    from: history.itemList,
                    playlists: availablePlaylists,
                    recentPlaylists: self.recentPlaylistsStore.entries
                )
                self.showError("")
                self.refreshCurrentView()
            } catch is CancellationError {
                guard self.libraryDestination == .home else { return }
                self.homeTask = nil
                self.updateStatusLabel()
            } catch {
                guard !Task.isCancelled else { return }
                self.homeTask = nil
                guard self.playlistDetail == nil, self.libraryDestination == .home,
                      !self.isSearching, !self.isShowingRecentSearches,
                      self.albumDetail == nil, self.artistDetail == nil else { return }
                if !self.recentPlaylistsStore.entries.isEmpty {
                    self.homeHistory = []
                    self.homeRows = Self.buildHomeFeed(
                        from: [],
                        playlists: self.playlists,
                        recentPlaylists: self.recentPlaylistsStore.entries
                    )
                    self.refreshCurrentView()
                } else {
                    self.updateStatusLabel()
                }
                let retry: () -> Void = { [weak self] in self?.switchLibrary(to: .home) }
                if case SpotifyAPIError.httpError(403, _) = error {
                    self.showInfo("Sign in again to allow access to Home.", actionTitle: "Retry", action: retry)
                } else {
                    self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry", action: retry)
                }
            }
        }
        updateStatusLabel()
    }

    private static func buildHomeFeed(
        from history: [SpotifyPlayHistoryItem],
        playlists: [SpotifyPlaylist],
        recentPlaylists: [RecentPlaylistEntry],
        maxRecentPlaylists: Int = 6,
        maxRecentAlbums: Int = 6
    ) -> [Row] {
        let libraryByURI = Dictionary(
            playlists.map { ($0.spotifyURI, $0) },
            uniquingKeysWith: { first, _ in first }
        )
        let libraryByID = Dictionary(
            playlists.map { ($0.id, $0) },
            uniquingKeysWith: { first, _ in first }
        )

        struct PlaylistCandidate {
            var playlist: SpotifyPlaylist
            var timestamp: Date?
            let order: Int
        }

        var candidates: [PlaylistCandidate] = []
        var indexByURI: [String: Int] = [:]
        var indexByID: [String: Int] = [:]

        for entry in recentPlaylists {
            let resolved = libraryByURI[entry.playlist.spotifyURI]
                ?? libraryByID[entry.playlist.id]
                ?? entry.playlist
            if let idx = indexByURI[resolved.spotifyURI] ?? indexByID[resolved.id] {
                if let existing = candidates[idx].timestamp {
                    candidates[idx].timestamp = max(existing, entry.lastUsedAt)
                } else {
                    candidates[idx].timestamp = entry.lastUsedAt
                }
            } else {
                let idx = candidates.count
                candidates.append(PlaylistCandidate(playlist: resolved, timestamp: entry.lastUsedAt, order: idx))
                indexByURI[resolved.spotifyURI] = idx
                indexByID[resolved.id] = idx
            }
        }

        for item in history {
            guard item.context?.type == "playlist",
                  let uri = item.context?.uri,
                  !uri.isEmpty else { continue }
            let extractedID = playlistID(fromURI: uri)
            let playedAt = parseISO8601Date(item.playedAt)
            if let idx = indexByURI[uri] ?? extractedID.flatMap({ indexByID[$0] }) {
                if let playedAt {
                    if let existing = candidates[idx].timestamp {
                        candidates[idx].timestamp = max(existing, playedAt)
                    } else {
                        candidates[idx].timestamp = playedAt
                    }
                }
            } else if let resolved = libraryByURI[uri] ?? extractedID.flatMap({ libraryByID[$0] }) {
                let idx = candidates.count
                candidates.append(PlaylistCandidate(playlist: resolved, timestamp: playedAt, order: idx))
                indexByURI[resolved.spotifyURI] = idx
                indexByID[resolved.id] = idx
            }
        }

        candidates.sort { lhs, rhs in
            switch (lhs.timestamp, rhs.timestamp) {
            case let (l?, r?):
                if l != r { return l > r }
                return lhs.order < rhs.order
            case (_?, nil):
                return true
            case (nil, _?):
                return false
            case (nil, nil):
                return lhs.order < rhs.order
            }
        }

        let mergedPlaylists = candidates.prefix(maxRecentPlaylists).map(\.playlist)

        var seenAlbums = Set<String>()
        var recentAlbums: [SpotifyAlbum] = []
        for item in history {
            guard recentAlbums.count < maxRecentAlbums else { break }
            if item.context?.type == "playlist" { continue }
            guard let album = item.track?.album,
                  hasIdentity(id: album.id, uri: album.spotifyURI),
                  !album.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { continue }
            let key = album.spotifyURI ?? album.id ?? album.name
            if seenAlbums.insert(key).inserted {
                recentAlbums.append(album)
            }
        }

        var built: [Row] = [.header("Jump Back In"), .likedSongs]
        built.append(contentsOf: mergedPlaylists.map { .playlist($0) })
        if !recentAlbums.isEmpty {
            built.append(.header("Recent Albums"))
            built.append(contentsOf: recentAlbums.map { .album($0) })
        }
        return built
    }

    private func loadSnapshot() {
        let destination = libraryDestination
        snapshotTask = Task { [weak self, api] in
            do {
                let tracks: [SpotifyTrack]
                if destination == .queue {
                    tracks = try await api.queue().queue
                } else {
                    tracks = try await api.recentlyPlayed().itemList.compactMap(\.track)
                }
                guard !Task.isCancelled, let self else { return }
                self.snapshotTask = nil
                guard self.playlistDetail == nil, self.libraryDestination == destination,
                      !self.isSearching, self.albumDetail == nil, self.artistDetail == nil else { return }
                self.snapshot = tracks
                self.showError("")
                self.refreshCurrentView()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.snapshotTask = nil
                guard self.playlistDetail == nil, self.libraryDestination == destination,
                      !self.isSearching, self.albumDetail == nil, self.artistDetail == nil else { return }
                self.updateStatusLabel()
                let retry: () -> Void = { [weak self] in self?.switchLibrary(to: destination) }
                if case SpotifyAPIError.httpError(403, _) = error {
                    self.showInfo("Sign in again to allow access to " + destination.title + ".", actionTitle: "Retry", action: retry)
                } else {
                    self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry", action: retry)
                }
            }
        }
        updateStatusLabel()
    }

    private func loadPlaylists(reset: Bool) {
        if playlistsLoading { return }
        if !reset {
            guard playlistsLoaded, playlistsNextOffset != nil else { return }
        }
        let offset = reset ? 0 : (playlistsNextOffset ?? 0)
        if reset {
            playlists = []
            playlistsNextOffset = 0
            playlistsLoaded = false
        }
        playlistsLoading = true
        updateStatusLabel()
        let epoch = dataEpoch
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await self.api.playlists(offset: offset)
                guard self.dataEpoch == epoch else { return }
                self.showError("")
                let items = page.itemList
                if reset {
                    self.playlists = items
                } else {
                    self.playlists.append(contentsOf: items)
                }
                self.playlistsNextOffset = page.next == nil || page.rawItemCount == 0 ? nil : offset + page.rawItemCount
                self.playlistsLoaded = true
                self.playlistsLoading = false
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.libraryDestination == .playlists, self.playlistDetail == nil {
                    let previous = self.tableView.selectedRow
                    let scrollOrigin = self.scrollView.contentView.bounds.origin
                    self.rows = self.playlists.map { .playlist($0) }
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                    if !reset {
                        self.scrollView.contentView.scroll(to: scrollOrigin)
                    }
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch else { return }
                self.playlistsLoading = false
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch else { return }
                self.playlistsLoading = false
                fputs("[PicoSpot] playlists error: \(error.localizedDescription)\n", stderr)
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.libraryDestination == .playlists, self.playlistDetail == nil {
                    self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry") { [weak self] in
                        self?.showError("")
                        self?.loadPlaylists(reset: reset)
                    }
                }
                self.updateStatusLabel()
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    private func loadLikedSongs(reset: Bool) {
        if likedLoading { return }
        if !reset {
            guard likedLoaded, likedNextOffset != nil else { return }
        }
        let offset = reset ? 0 : (likedNextOffset ?? 0)
        if reset {
            likedTracks = []
            likedNextOffset = 0
            likedLoaded = false
        }
        likedLoading = true
        updateStatusLabel()
        let epoch = dataEpoch
        let revision = likedRevision
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await self.api.likedSongs(offset: offset)
                guard self.dataEpoch == epoch, self.likedRevision == revision else { return }
                self.showError("")
                let tracks = page.itemList.compactMap(\.track)
                for track in tracks {
                    self.recordLikedState(uri: track.uri, saved: true)
                }
                if reset {
                    self.likedTracks = tracks
                } else {
                    self.likedTracks.append(contentsOf: tracks)
                }
                self.likedNextOffset = page.next == nil || page.rawItemCount == 0 ? nil : offset + page.rawItemCount
                self.likedLoaded = true
                self.likedLoading = false
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == .liked {
                    let previous = self.tableView.selectedRow
                    let scrollOrigin = self.scrollView.contentView.bounds.origin
                    self.rows = self.trackRows(self.likedTracks)
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                    if !reset {
                        self.scrollView.contentView.scroll(to: scrollOrigin)
                    }
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch, self.likedRevision == revision else { return }
                self.likedLoading = false
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch, self.likedRevision == revision else { return }
                self.likedLoading = false
                fputs("[PicoSpot] likedSongs error: \(error.localizedDescription)\n", stderr)
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == .liked {
                    self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry") { [weak self] in
                        self?.showError("")
                        self?.loadLikedSongs(reset: reset)
                    }
                }
                self.updateStatusLabel()
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    private func loadLikedAlbums(reset: Bool) {
        if likedAlbumsLoading { return }
        if !reset {
            guard likedAlbumsLoaded, likedAlbumsNextOffset != nil else { return }
        }
        let offset = reset ? 0 : (likedAlbumsNextOffset ?? 0)
        if reset {
            likedAlbums = []
            likedAlbumsNextOffset = 0
            likedAlbumsLoaded = false
        }
        likedAlbumsLoading = true
        updateStatusLabel()
        let epoch = dataEpoch
        let revision = likedAlbumsRevision
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await self.api.likedAlbums(offset: offset)
                guard self.dataEpoch == epoch, self.likedAlbumsRevision == revision else { return }
                self.showError("")
                let albums = page.itemList.compactMap(\.album)
                for album in albums {
                    if let uri = album.spotifyURI {
                        self.recordSavedAlbumState(uri: uri, saved: true)
                    }
                }
                if reset {
                    self.likedAlbums = albums
                } else {
                    self.likedAlbums.append(contentsOf: albums)
                }
                self.likedAlbumsNextOffset = page.next == nil || page.rawItemCount == 0 ? nil : offset + page.rawItemCount
                self.likedAlbumsLoaded = true
                self.likedAlbumsLoading = false
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == .albums {
                    let previous = self.tableView.selectedRow
                    let scrollOrigin = self.scrollView.contentView.bounds.origin
                    self.rows = self.likedAlbums.map { .album($0) }
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                    if !reset {
                        self.scrollView.contentView.scroll(to: scrollOrigin)
                    }
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch, self.likedAlbumsRevision == revision else { return }
                self.likedAlbumsLoading = false
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch, self.likedAlbumsRevision == revision else { return }
                self.likedAlbumsLoading = false
                fputs("[PicoSpot] likedAlbums error: \(error.localizedDescription)\n", stderr)
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == .albums {
                    self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry") { [weak self] in
                        self?.showError("")
                        self?.loadLikedAlbums(reset: reset)
                    }
                }
                self.updateStatusLabel()
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    private func loadMorePlaylistTracks() {
        guard var detail = playlistDetail, !detail.loading, detail.nextOffset != nil else { return }
        let offset = detail.nextOffset ?? 0
        detail.loading = true
        playlistDetail = detail
        updateStatusLabel()
        let playlist = detail.playlist
        let instance = detail.instance
        let epoch = dataEpoch
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await self.api.playlistTracks(playlistID: playlist.id, offset: offset)
                guard self.dataEpoch == epoch,
                      var current = self.playlistDetail,
                      current.instance == instance else { return }
                self.showError("")
                let newTracks = page.itemList.compactMap(\.track)
                current.tracks.append(contentsOf: newTracks)
                current.nextOffset = page.next == nil || page.rawItemCount == 0 ? nil : offset + page.rawItemCount
                current.loading = false
                current.loaded = true
                self.playlistDetail = current
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil {
                    let previous = self.tableView.selectedRow
                    let scrollOrigin = self.scrollView.contentView.bounds.origin
                    self.rows = [.back(current.playlist.name)] + self.trackRows(current.tracks, context: current.playlist.spotifyURI)
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                    if offset > 0 {
                        self.scrollView.contentView.scroll(to: scrollOrigin)
                    }
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch else { return }
                if var current = self.playlistDetail, current.instance == instance {
                    current.loading = false
                    self.playlistDetail = current
                }
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch else { return }
                guard self.playlistDetail?.instance == instance else { return }
                self.playlistDetail?.loading = false
                guard !self.isSearching, self.albumDetail == nil, self.artistDetail == nil else { return }
                self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry") { [weak self] in
                    self?.showError("")
                    self?.loadMorePlaylistTracks()
                }
                self.updateStatusLabel()
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    private func loadMoreForCurrentViewIfNeeded(row: Int) {
        if isSearching {
            guard row >= rows.count - 4 else { return }
            loadMoreSearchResultsIfNeeded()
            return
        }
        guard !isShowingRecentSearches, row >= rows.count - 6 else { return }
        if albumDetail != nil {
            loadAlbumTracks()
            return
        }
        if artistDetail != nil {
            loadMoreArtistAlbums()
            return
        }
        if playlistDetail != nil {
            loadMorePlaylistTracks()
            return
        }
        switch libraryDestination {
        case .home, .queue, .recentlyPlayed:
            break
        case .playlists:
            loadPlaylists(reset: false)
        case .liked:
            loadLikedSongs(reset: false)
        case .albums:
            loadLikedAlbums(reset: false)
        }
    }

    // MARK: Search

    private func updateSearchControlsVisibility() {
        let hasText = !searchField.stringValue.isEmpty
        let showRecentButton = !hasText && !recentSearchesStore.items.isEmpty
        libraryEdge.isActive = !hasText && !showRecentButton
        recentEdge.isActive = showRecentButton
        clearEdge.isActive = hasText
        libraryButton.isHidden = hasText
        recentSearchesButton.isHidden = !showRecentButton
        recentSearchesButton.normalTint = isShowingRecentSearches ? PicoSpotTheme.primaryInk : PicoSpotTheme.secondaryText
        clearSearchButton.isHidden = !hasText

        let showFilterBar = isSearching
        if searchFilterBar.isHidden == showFilterBar {
            searchFilterBar.isHidden = !showFilterBar
            searchFilterHeightConstraint?.constant = showFilterBar ? SearchFilterBarView.height : 0
            if isViewLoaded {
                view.layoutSubtreeIfNeeded()
            }
        }
    }

    @objc private func toggleRecentSearchesPressed() {
        guard !recentSearchesStore.items.isEmpty else {
            isShowingRecentSearches = false
            refreshCurrentView()
            return
        }
        isShowingRecentSearches.toggle()
        refreshCurrentView()
        focusSearch()
    }

    private func buildRecentSearchRows() -> [Row] {
        let items = recentSearchesStore.items
        guard !items.isEmpty else { return [] }
        return [.header("Recent searches", action: .clearRecents)] + items.map { .recent($0) }
    }

    private func recordRecentSearch(_ item: RecentSearchItem) {
        recentSearchesStore.record(item)
        updateSearchControlsVisibility()
    }

    private func removeRecentSearch(_ item: RecentSearchItem) {
        recentSearchesStore.remove(item)
        if recentSearchesStore.items.isEmpty {
            isShowingRecentSearches = false
        }
        refreshCurrentView()
    }

    private func clearAllRecentSearches() {
        recentSearchesStore.removeAll()
        isShowingRecentSearches = false
        refreshCurrentView()
    }

    @objc private func clearSearchPressed() {
        clearSearch()
        focusSearch()
    }

    private func selectSearchFilter(_ filter: SearchFilter) {
        guard isSearching else { return }
        searchPaginationTask?.cancel()
        searchPaginationTask = nil
        activeSearchFilter = filter
        searchFilterBar.setSelectedFilter(filter)
        guard let result = activeSearchResult else {
            updateStatusLabel()
            return
        }
        let newRows = buildSearchRows(result, filter: filter)
        applySearchRows(newRows, query: currentSearchQuery)
    }

    private func scheduleSearch(query: String, debounce: Bool = true) {
        cancelArtistLookup()
        searchTask?.cancel()
        searchTask = nil
        searchPaginationTask?.cancel()
        searchPaginationTask = nil
        searchLoadingDelayTask?.cancel()
        searchLoadingDelayTask = nil
        isShowingRecentSearches = false
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        currentSearchQuery = trimmed
        guard !trimmed.isEmpty else {
            isSearching = false
            isSearchingStatusVisible = false
            searchFailed = false
            activeSearchResult = nil
            activeSearchFilter = .all
            searchFilterBar.setSelectedFilter(.all)
            lastSearchRows = []
            scrollView.alphaValue = 1.0
            refreshCurrentView()
            return
        }
        isSearching = true
        searchFailed = false
        updateSearchControlsVisibility()
        let cacheKey = Self.normalizedSearchKey(trimmed)

        if let cached = cachedSearchResult(for: cacheKey) {
            isSearchingStatusVisible = false
            searchTask = nil
            scrollView.alphaValue = 1.0
            showError("")
            activeSearchResult = cached
            applySearchRows(buildSearchRows(cached, filter: activeSearchFilter), query: trimmed)
            return
        }

        // Keep prior rows visible at dimmed opacity while the new query loads.
        scrollView.alphaValue = rows.isEmpty ? 1.0 : 0.55
        if rows.isEmpty {
            if searchDebounceInterval == .zero {
                isSearchingStatusVisible = true
            } else {
                isSearchingStatusVisible = false
                searchLoadingDelayTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(300)) } catch { return }
                    guard !Task.isCancelled, let self,
                          self.isSearching, self.searchTask != nil,
                          self.rows.isEmpty else { return }
                    self.isSearchingStatusVisible = true
                    self.updateStatusLabel()
                }
            }
        } else {
            isSearchingStatusVisible = false
        }
        updateStatusLabel()

        let api = self.api
        let debounceInterval = self.searchDebounceInterval
        searchTask = Task { [weak self] in
            if debounce && debounceInterval > .zero {
                try? await Task.sleep(for: debounceInterval)
            }
            guard !Task.isCancelled else { return }
            do {
                let results = try await api.search(query: trimmed)
                guard !Task.isCancelled, let self else { return }
                guard self.currentSearchQuery == trimmed, self.isSearching else { return }
                self.searchTask = nil
                self.searchLoadingDelayTask?.cancel()
                self.searchLoadingDelayTask = nil
                self.isSearchingStatusVisible = false
                self.showError("")
                self.applySearchResults(results, query: trimmed)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.searchTask = nil
                self.searchLoadingDelayTask?.cancel()
                self.searchLoadingDelayTask = nil
                self.isSearchingStatusVisible = false
                self.searchFailed = true
                self.scrollView.alphaValue = 1.0
                if self.isSearching {
                    let presented = ErrorPresenter.present(error)
                    self.showError(presented.message, actionTitle: "Retry") { [weak self] in
                        self?.showError("")
                        self?.scheduleSearch(query: trimmed, debounce: false)
                    }
                }
                self.updateStatusLabel()
            }
        }
        updateStatusLabel()
    }

    private func loadMoreSearchResultsIfNeeded() {
        guard isSearching,
              searchTask == nil,
              searchPaginationTask == nil,
              let type = activeSearchFilter.searchType,
              let result = activeSearchResult else { return }

        let nextOffset: Int?
        switch activeSearchFilter {
        case .all: nextOffset = nil
        case .songs: nextOffset = result.tracksNextOffset
        case .artists: nextOffset = result.artistsNextOffset
        case .albums: nextOffset = result.albumsNextOffset
        case .playlists: nextOffset = result.playlistsNextOffset
        }
        guard let offset = nextOffset else { return }

        let query = result.query
        let filter = activeSearchFilter
        let api = self.api
        searchPaginationTask = Task { [weak self] in
            do {
                let page = try await api.search(query: query, type: type, offset: offset)
                guard !Task.isCancelled, let self else { return }
                self.searchPaginationTask = nil
                guard self.isSearching,
                      Self.normalizedSearchKey(self.currentSearchQuery) == Self.normalizedSearchKey(query),
                      var current = self.activeSearchResult else { return }

                switch filter {
                case .songs:
                    let incoming = page.trackItems
                    for item in incoming where !current.tracks.contains(where: { Self.matches($0, item) }) {
                        current.tracks.append(item)
                    }
                    let raw = page.tracks?.rawItemCount ?? 0
                    current.tracksNextOffset = (page.tracks?.next == nil || raw == 0) ? nil : offset + raw
                case .artists:
                    let incoming = page.artistItems
                    for item in incoming where !current.artists.contains(where: { Self.matches($0, item) }) {
                        current.artists.append(item)
                    }
                    let raw = page.artists?.rawItemCount ?? 0
                    current.artistsNextOffset = (page.artists?.next == nil || raw == 0) ? nil : offset + raw
                case .albums:
                    let incoming = page.albumItems
                    for item in incoming where !current.albums.contains(where: { Self.matches($0, item) }) {
                        current.albums.append(item)
                    }
                    let raw = page.albums?.rawItemCount ?? 0
                    current.albumsNextOffset = (page.albums?.next == nil || raw == 0) ? nil : offset + raw
                case .playlists:
                    let incoming = page.playlistItems
                    for item in incoming where !current.playlists.contains(where: { $0.id == item.id || $0.spotifyURI == item.spotifyURI }) {
                        current.playlists.append(item)
                    }
                    let raw = page.playlists?.rawItemCount ?? 0
                    current.playlistsNextOffset = (page.playlists?.next == nil || raw == 0) ? nil : offset + raw
                case .all:
                    break
                }

                self.activeSearchResult = current
                self.storeSearchResult(current, for: Self.normalizedSearchKey(query))
                if self.activeSearchFilter == filter {
                    let previous = self.tableView.selectedRow
                    let scrollOrigin = self.scrollView.contentView.bounds.origin
                    let updatedRows = self.buildSearchRows(current, filter: filter)
                    self.lastSearchRows = updatedRows
                    self.rows = updatedRows
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                    self.scrollView.contentView.scroll(to: scrollOrigin)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.searchPaginationTask = nil
            }
        }
    }

    private static func normalizedSearchKey(_ query: String) -> String {
        query
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
    }

    private func cachedSearchResult(for key: String) -> SearchSessionResult? {
        guard let result = searchCache[key] else { return nil }
        searchCacheOrder.removeAll { $0 == key }
        searchCacheOrder.append(key)
        return result
    }

    private func storeSearchResult(_ result: SearchSessionResult, for key: String) {
        searchCache[key] = result
        searchCacheOrder.removeAll { $0 == key }
        searchCacheOrder.append(key)
        while searchCacheOrder.count > searchCacheLimit {
            let evicted = searchCacheOrder.removeFirst()
            searchCache.removeValue(forKey: evicted)
        }
    }

    private static func searchMatchScore(name: String, normalizedQuery: String) -> Int {
        guard !normalizedQuery.isEmpty else { return 0 }
        let normalizedName = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if normalizedName == normalizedQuery { return 3 }
        if normalizedName.hasPrefix(normalizedQuery) { return 2 }
        if normalizedName.contains(normalizedQuery) { return 1 }
        return 0
    }

    private static func trackMatchScore(track: SpotifyTrack, normalizedQuery: String) -> Int {
        let base = searchMatchScore(name: track.name, normalizedQuery: normalizedQuery)
        let tokens = normalizedQuery.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard tokens.count >= 2 else { return base }
        let trackLower = track.name.lowercased()
        let artistLower = track.artistNames.lowercased()
        guard !artistLower.isEmpty else { return base }
        let combined = "\(artistLower) \(trackLower)"
        let hasTrackOnlyToken = tokens.contains { trackLower.contains($0) && !artistLower.contains($0) }
        let hasArtistOnlyToken = tokens.contains { artistLower.contains($0) && !trackLower.contains($0) }
        if hasTrackOnlyToken && hasArtistOnlyToken && tokens.allSatisfy({ combined.contains($0) }) {
            return max(base, 4)
        }
        return base
    }

    private static func pickTopResult(
        tracks: [SpotifyTrack],
        artists: [SpotifyArtist],
        albums: [SpotifyAlbum],
        normalizedQuery: String
    ) -> SearchTopResult? {
        // Equal scores use Spotify-like priority: matching names prefer
        // Artist > Album > Track; all-zero fallback prefers Track > Artist > Album.
        // Combined "artist + song" queries score 4 so the matching track wins.
        var best: (score: Int, priority: Int, result: SearchTopResult)?
        func consider(score: Int, matchPriority: Int, missPriority: Int, result: SearchTopResult) {
            let priority = score >= 1 ? matchPriority : missPriority
            if let current = best {
                if score > current.score || (score == current.score && priority > current.priority) {
                    best = (score, priority, result)
                }
            } else {
                best = (score, priority, result)
            }
        }
        if let track = tracks.first {
            consider(
                score: trackMatchScore(track: track, normalizedQuery: normalizedQuery),
                matchPriority: 1,
                missPriority: 3,
                result: .track(track)
            )
        }
        if let artist = artists.first {
            consider(
                score: searchMatchScore(name: artist.name, normalizedQuery: normalizedQuery),
                matchPriority: 3,
                missPriority: 2,
                result: .artist(artist)
            )
        }
        if let album = albums.first {
            consider(
                score: searchMatchScore(name: album.name, normalizedQuery: normalizedQuery),
                matchPriority: 2,
                missPriority: 1,
                result: .album(album)
            )
        }
        return best?.result
    }

    private func applySearchResults(_ results: SpotifySearchResponse, query: String) {
        let sessionResult = SearchSessionResult(
            query: query,
            bestMatch: results.bestMatch,
            tracks: results.trackItems,
            tracksNextOffset: (results.tracks?.next == nil || (results.tracks?.rawItemCount ?? 0) == 0) ? nil : results.tracks?.rawItemCount,
            artists: results.artistItems,
            artistsNextOffset: (results.artists?.next == nil || (results.artists?.rawItemCount ?? 0) == 0) ? nil : results.artists?.rawItemCount,
            albums: results.albumItems,
            albumsNextOffset: (results.albums?.next == nil || (results.albums?.rawItemCount ?? 0) == 0) ? nil : results.albums?.rawItemCount,
            playlists: results.playlistItems,
            playlistsNextOffset: (results.playlists?.next == nil || (results.playlists?.rawItemCount ?? 0) == 0) ? nil : results.playlists?.rawItemCount
        )
        activeSearchResult = sessionResult
        storeSearchResult(sessionResult, for: Self.normalizedSearchKey(query))
        let newRows = buildSearchRows(sessionResult, filter: activeSearchFilter)
        applySearchRows(newRows, query: query)
    }

    private func applySearchRows(_ newRows: [Row], query: String) {
        lastSearchRows = newRows
        rows = newRows
        scrollView.alphaValue = 1.0
        tableView.reloadData()
        selectedFirstIfNeeded()
        updateStatusLabel()
        let resultCount = newRows.reduce(into: 0) { count, row in
            if case .header = row { return }
            count += 1
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let announcement: String
        if resultCount == 0 {
            announcement = "No results for \(trimmedQuery)"
        } else if resultCount == 1 {
            announcement = "1 result for \(trimmedQuery)"
        } else {
            announcement = "\(resultCount) results for \(trimmedQuery)"
        }
        NSAccessibility.post(
            element: view,
            notification: .announcementRequested,
            userInfo: [
                .announcement: announcement,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    private func buildSearchRows(_ result: SearchSessionResult, filter: SearchFilter) -> [Row] {
        switch filter {
        case .songs:
            return result.tracks.map { .track($0, contextURI: nil) }
        case .artists:
            return result.artists.map { .artist($0) }
        case .albums:
            return result.albums.map { .album($0) }
        case .playlists:
            return result.playlists.map { .playlist($0) }
        case .all:
            break
        }

        let normalizedQuery = result.query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let tracks = result.tracks
        let artists = result.artists
        let albums = result.albums
        let playlists = result.playlists

        let usedBestMatch = result.bestMatch != nil
        let top: SearchTopResult?
        if let bestMatch = result.bestMatch {
            switch bestMatch {
            case .track(let track):
                top = .track(track)
            case .artist(let artist):
                top = .artist(artist)
            case .album(let album):
                top = .album(album)
            case .playlist(let playlist):
                top = .playlist(playlist)
            }
        } else {
            top = Self.pickTopResult(
                tracks: tracks,
                artists: artists,
                albums: albums,
                normalizedQuery: normalizedQuery
            )
        }

        var remainingTracks = tracks
        var remainingArtists = artists
        var remainingAlbums = albums
        var remainingPlaylists = playlists
        if let top {
            switch top {
            case .track(let topTrack):
                if usedBestMatch {
                    remainingTracks.removeAll { Self.matches($0, topTrack) }
                } else if !remainingTracks.isEmpty {
                    remainingTracks.removeFirst()
                }
            case .artist(let topArtist):
                if usedBestMatch {
                    remainingArtists.removeAll { Self.matches($0, topArtist) }
                } else if !remainingArtists.isEmpty {
                    remainingArtists.removeFirst()
                }
            case .album(let topAlbum):
                if usedBestMatch {
                    remainingAlbums.removeAll { Self.matches($0, topAlbum) }
                } else if !remainingAlbums.isEmpty {
                    remainingAlbums.removeFirst()
                }
            case .playlist(let topPlaylist):
                remainingPlaylists.removeAll {
                    $0.id == topPlaylist.id || $0.spotifyURI == topPlaylist.spotifyURI
                }
            }
        }

        var newRows: [Row] = []
        if let top {
            newRows.append(.header("Top Result"))
            newRows.append(.topResult(top))
        }
        let songRows = remainingTracks.prefix(5)
        if !songRows.isEmpty {
            let hasMore = remainingTracks.count > 5 || result.tracksNextOffset != nil
            newRows.append(.header("Songs", action: hasMore ? .seeAll(.songs) : nil))
            newRows.append(contentsOf: songRows.map { .track($0, contextURI: nil) })
        }
        let artistRows = remainingArtists.prefix(3)
        if !artistRows.isEmpty {
            let hasMore = remainingArtists.count > 3 || result.artistsNextOffset != nil
            newRows.append(.header("Artists", action: hasMore ? .seeAll(.artists) : nil))
            newRows.append(contentsOf: artistRows.map { .artist($0) })
        }
        let albumRows = remainingAlbums.prefix(4)
        if !albumRows.isEmpty {
            let hasMore = remainingAlbums.count > 4 || result.albumsNextOffset != nil
            newRows.append(.header("Albums", action: hasMore ? .seeAll(.albums) : nil))
            newRows.append(contentsOf: albumRows.map { .album($0) })
        }
        let playlistRows = remainingPlaylists.prefix(4)
        if !playlistRows.isEmpty {
            let hasMore = remainingPlaylists.count > 4 || result.playlistsNextOffset != nil
            newRows.append(.header("Playlists", action: hasMore ? .seeAll(.playlists) : nil))
            newRows.append(contentsOf: playlistRows.map { .playlist($0) })
        }
        return newRows
    }

    private static func matches(_ lhs: SpotifyTrack, _ rhs: SpotifyTrack) -> Bool {
        if !lhs.uri.isEmpty, lhs.uri == rhs.uri { return true }
        if let lhsID = lhs.id, let rhsID = rhs.id, !lhsID.isEmpty, lhsID == rhsID { return true }
        return false
    }

    private static func matches(_ lhs: SpotifyArtist, _ rhs: SpotifyArtist) -> Bool {
        if let lhsURI = lhs.spotifyURI, let rhsURI = rhs.spotifyURI, !lhsURI.isEmpty, lhsURI == rhsURI { return true }
        if let lhsID = lhs.id, let rhsID = rhs.id, !lhsID.isEmpty, lhsID == rhsID { return true }
        return false
    }

    private static func matches(_ lhs: SpotifyAlbum, _ rhs: SpotifyAlbum) -> Bool {
        if let lhsURI = lhs.spotifyURI, let rhsURI = rhs.spotifyURI, !lhsURI.isEmpty, lhsURI == rhsURI { return true }
        if let lhsID = lhs.id, let rhsID = rhs.id, !lhsID.isEmpty, lhsID == rhsID { return true }
        return false
    }

    private func clearSearch() {
        cancelArtistLookup()
        searchTask?.cancel()
        searchTask = nil
        searchPaginationTask?.cancel()
        searchPaginationTask = nil
        searchLoadingDelayTask?.cancel()
        searchLoadingDelayTask = nil
        isSearching = false
        isSearchingStatusVisible = false
        searchFailed = false
        activeSearchResult = nil
        activeSearchFilter = .all
        searchFilterBar.setSelectedFilter(.all)
        scrollView.alphaValue = 1.0
        currentSearchQuery = ""
        searchField.stringValue = ""
        lastSearchRows = []
        showError("")
        refreshCurrentView()
    }

    private func captureReturnSearch() -> ReturnSearchState {
        ReturnSearchState(
            query: currentSearchQuery,
            filter: activeSearchFilter,
            result: activeSearchResult,
            rows: lastSearchRows,
            selection: tableView.selectedRow
        )
    }

    private func enterAlbum(_ album: SpotifyAlbum) {
        guard let id = album.id ?? album.spotifyURI?.components(separatedBy: ":").last, !id.isEmpty else { return }
        cancelArtistLookup()
        clearAlbum()
        if isSearching {
            returnSearch = captureReturnSearch()
        } else if artistDetail == nil {
            returnSearch = nil
        }
        isShowingRecentSearches = false
        albumDetail = AlbumDetail(album: album, id: id)
        clearSearch()
    }

    private func loadAlbumTracks() {
        guard let detail = albumDetail, !detail.loading, let offset = detail.nextOffset else { return }
        albumDetail?.loading = true
        updateStatusLabel()
        let album = detail.album
        let id = detail.id
        albumTask = Task { [weak self, api] in
            guard !Task.isCancelled else { return }
            do {
                let page = try await api.albumTracks(albumID: id, offset: offset)
                guard !Task.isCancelled, let self else { return }
                self.showError("")
                let items = page.itemList
                self.albumDetail?.tracks.append(contentsOf: items.map { $0.withAlbum(album) })
                self.albumDetail?.nextOffset = page.next == nil || page.rawItemCount == 0 ? nil : offset + page.rawItemCount
                self.albumDetail?.loading = false
                guard !self.isSearching, let current = self.albumDetail else { return }
                let previous = self.tableView.selectedRow
                let origin = self.scrollView.contentView.bounds.origin
                self.rows = [.back(album.name)] + self.trackRows(current.tracks, context: album.spotifyURI)
                self.tableView.reloadData()
                self.restoreSelectionOrFirst(previous)
                if offset > 0 { self.scrollView.contentView.scroll(to: origin) }
                self.updateStatusLabel()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.albumDetail?.loading = false
                guard !self.isSearching, self.albumDetail != nil else { return }
                self.updateStatusLabel()
                self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry") { [weak self] in
                    self?.showError("")
                    self?.loadAlbumTracks()
                }
            }
        }
    }

    // MARK: Artist drill-down

    private struct ArtistFetchResult<Value: Sendable>: Sendable {
        let value: Value?
        let errorMessage: String?
        let cancelled: Bool
    }

    private static func fetchArtistPart<Value: Sendable>(
        _ operation: @Sendable () async throws -> Value
    ) async -> ArtistFetchResult<Value> {
        do {
            return ArtistFetchResult(value: try await operation(), errorMessage: nil, cancelled: false)
        } catch is CancellationError {
            return ArtistFetchResult(value: nil, errorMessage: nil, cancelled: true)
        } catch {
            return ArtistFetchResult(value: nil, errorMessage: ErrorPresenter.present(error).message, cancelled: false)
        }
    }

    private func enterArtist(_ artist: SpotifyArtist) {
        cancelArtistLookup()
        let rawID = artist.id?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !rawID.isEmpty else {
            if let uri = artist.spotifyURI {
                actions.onPlayContext(uri)
            }
            return
        }
        clearArtist()
        clearAlbum()
        if isSearching {
            returnSearch = captureReturnSearch()
        } else {
            returnSearch = nil
        }
        isShowingRecentSearches = false
        artistDetail = ArtistDetail(artist: artist, id: rawID)
        clearSearch()
    }

    private func loadArtist() {
        guard let detail = artistDetail, !detail.loading, !detail.loaded else { return }
        artistDetail?.loading = true
        updateStatusLabel()
        let artist = detail.artist
        let id = detail.id
        let instance = detail.instance
        let epoch = dataEpoch
        artistTask?.cancel()
        artistTask = Task { [weak self, api] in
            async let tracksOutcome: ArtistFetchResult<[SpotifyTrack]> = Self.fetchArtistPart {
                try await api.artistTopTracks(artistID: id, artistName: artist.name)
            }
            async let albumsOutcome: ArtistFetchResult<Paging<SpotifyAlbum>> = Self.fetchArtistPart {
                try await api.artistAlbums(artistID: id, offset: 0)
            }
            let (tracksResult, albumsResult) = await (tracksOutcome, albumsOutcome)
            guard !Task.isCancelled, !tracksResult.cancelled, !albumsResult.cancelled, let self else { return }
            guard self.dataEpoch == epoch,
                  var current = self.artistDetail,
                  current.instance == instance else { return }
            self.artistTask = nil
            current.tracks = tracksResult.value ?? []
            let albumItems = albumsResult.value?.itemList ?? []
            current.albums = albumItems
            if let albumsPage = albumsResult.value {
                current.albumsNextOffset = albumsPage.next == nil || albumsPage.rawItemCount == 0 ? nil : albumsPage.rawItemCount
            } else {
                current.albumsNextOffset = nil
            }
            current.loading = false
            current.loaded = true
            self.artistDetail = current
            if tracksResult.value != nil || albumsResult.value != nil {
                self.showError("")
            }
            if !self.isSearching, self.albumDetail == nil {
                let previous = self.tableView.selectedRow
                self.rows = self.artistDetailRows(current)
                self.tableView.reloadData()
                self.restoreSelectionOrFirst(previous)
            }
            self.updateStatusLabel()
            if tracksResult.value == nil, albumsResult.value == nil {
                let message = tracksResult.errorMessage ?? albumsResult.errorMessage ?? "Could not load artist."
                self.showError(message, actionTitle: "Retry") { [weak self] in
                    self?.showError("")
                    self?.retryArtistLoad(instance: instance)
                }
            }
        }
    }

    private func retryArtistLoad(instance: UUID) {
        guard var detail = artistDetail, detail.instance == instance else { return }
        detail.loading = false
        detail.loaded = false
        artistDetail = detail
        loadArtist()
    }

    private func loadMoreArtistAlbums() {
        guard var detail = artistDetail,
              detail.loaded,
              !detail.loading,
              !detail.loadingMoreAlbums,
              let offset = detail.albumsNextOffset else { return }
        detail.loadingMoreAlbums = true
        artistDetail = detail
        let artistID = detail.id
        let instance = detail.instance
        let epoch = dataEpoch
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await self.api.artistAlbums(artistID: artistID, offset: offset)
                guard self.dataEpoch == epoch,
                      !Task.isCancelled,
                      var current = self.artistDetail,
                      current.instance == instance else { return }
                self.showError("")
                let items = page.itemList
                current.albums.append(contentsOf: items)
                current.albumsNextOffset = page.next == nil || page.rawItemCount == 0 ? nil : offset + page.rawItemCount
                current.loadingMoreAlbums = false
                self.artistDetail = current
                if !self.isSearching, self.albumDetail == nil {
                    let previous = self.tableView.selectedRow
                    let origin = self.scrollView.contentView.bounds.origin
                    self.rows = self.artistDetailRows(current)
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                    if offset > 0 {
                        self.scrollView.contentView.scroll(to: origin)
                    }
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch else { return }
                if var current = self.artistDetail, current.instance == instance {
                    current.loadingMoreAlbums = false
                    self.artistDetail = current
                }
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch, !Task.isCancelled else { return }
                guard self.artistDetail?.instance == instance else { return }
                self.artistDetail?.loadingMoreAlbums = false
                guard !self.isSearching, self.albumDetail == nil else { return }
                self.updateStatusLabel()
                self.showError(ErrorPresenter.present(error).message, actionTitle: "Retry") { [weak self] in
                    self?.showError("")
                    self?.loadMoreArtistAlbums()
                }
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    private func exitDetail() {
        showError("")
        if albumDetail != nil {
            if artistDetail != nil {
                clearAlbum()
                refreshCurrentView()
                return
            }
            let previous = returnSearch
            clearAlbum()
            returnSearch = nil
            if let previous {
                restoreSearch(previous)
                return
            }
        } else if artistDetail != nil {
            let previous = returnSearch
            clearArtist()
            returnSearch = nil
            if let previous {
                restoreSearch(previous)
                return
            }
        } else {
            let previous = returnSearch
            playlistDetail = nil
            returnSearch = nil
            if let previous {
                restoreSearch(previous)
                return
            }
        }
        refreshCurrentView()
    }

    private func restoreSearch(_ previous: ReturnSearchState) {
        isSearching = true
        isShowingRecentSearches = false
        currentSearchQuery = previous.query
        activeSearchFilter = previous.filter
        searchFilterBar.setSelectedFilter(previous.filter)
        activeSearchResult = previous.result
        searchField.stringValue = previous.query
        lastSearchRows = previous.rows
        refreshCurrentView()
        restoreSelectionOrFirst(previous.selection)
    }

    // MARK: Playlist drill-down

    private func enterPlaylist(_ playlist: SpotifyPlaylist) {
        clearSnapshot()
        cancelArtistLookup()
        if isSearching {
            returnSearch = captureReturnSearch()
        } else {
            returnSearch = nil
        }
        isShowingRecentSearches = false
        playlistDetail = PlaylistDetail(
            playlist: playlist,
            tracks: [],
            nextOffset: 0,
            loading: false,
            loaded: false
        )
        clearSearch()
    }

    // MARK: Selection & activation

    private func isSelectableRow(_ row: Int) -> Bool {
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

    private func selectedFirstIfNeeded() {
        if let first = firstSelectableRow() {
            tableView.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
            tableView.scrollRowToVisible(0)
        } else {
            tableView.deselectAll(nil)
        }
    }

    private func restoreSelectionOrFirst(_ previousRow: Int) {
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

    private func playRow(_ row: Int) {
        guard rows.indices.contains(row), let entry = Self.trackFromRow(rows[row]) else { return }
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
                ? Self.wrappedFallbackURIs(from: likedTracks, startingAt: index)
                : Self.continuationURIs(from: likedTracks, startingAt: index)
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
            tracks = detail.tracks
        } else if let detail = artistDetail {
            tracks = detail.tracks
        } else if let detail = playlistDetail {
            tracks = detail.tracks
        } else {
            switch libraryDestination {
            case .liked:
                tracks = likedTracks
            case .queue, .recentlyPlayed:
                tracks = snapshot ?? []
            case .home, .playlists, .albums:
                tracks = []
            }
        }
        actions.onPlayTrack(track, nil, Self.continuationURIs(from: tracks, startingAt: index), nil, onFailure)
    }

    private func activateRow(_ row: Int) {
        guard rows.indices.contains(row) else { return }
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
        let row = tableView.selectedRow
        if isSelectableRow(row) {
            activateRow(row)
        } else if let first = firstSelectableRow() {
            tableView.selectRowIndexes(IndexSet(integer: first), byExtendingSelection: false)
            activateRow(first)
        }
    }

    @objc private func tableClicked() {
        let row = tableView.clickedRow
        guard row >= 0 else { return }
        if isSelectableRow(row) {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        activateRow(row)
    }

    // MARK: Now Playing artist navigation

    private static func primaryArtistName(from raw: String) -> String {
        raw.components(separatedBy: ", ")
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    private static func matchingArtist(named name: String, in artists: [SpotifyArtist]) -> SpotifyArtist? {
        let normalized = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let withID = artists.filter { artist in
            !(artist.id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        if let exact = withID.first(where: {
            $0.name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized
        }) {
            return exact
        }
        return withID.first
    }

    private static func hasIdentity(id: String?, uri: String?) -> Bool {
        let hasID = !(id?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        let hasURI = !(uri?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        return hasID || hasURI
    }

    private func goToCurrentArtist() {
        let primaryArtist = Self.primaryArtistName(from: currentTrack?.artist ?? "")
        guard !primaryArtist.isEmpty else { return }
        artistLookupTask?.cancel()
        let api = self.api
        artistLookupTask = Task { [weak self] in
            do {
                let results = try await api.search(query: primaryArtist)
                guard !Task.isCancelled, let self else { return }
                self.artistLookupTask = nil
                if let matched = Self.matchingArtist(named: primaryArtist, in: results.artistItems) {
                    self.enterArtist(matched)
                } else {
                    self.populateSearchForArtist(primaryArtist)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.artistLookupTask = nil
                self.populateSearchForArtist(primaryArtist)
            }
        }
    }

    private func populateSearchForArtist(_ artistName: String) {
        searchField.stringValue = artistName
        updateSearchControlsVisibility()
        scheduleSearch(query: artistName, debounce: false)
        focusSearch()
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
    var debugSearchCacheCount: Int { searchCache.count }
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
    var debugNowPlayingShuffleAccessibility: String { nowPlaying.debugShuffleAccessibility }
    var debugNowPlayingRepeatAccessibility: String { nowPlaying.debugRepeatAccessibility }
    var debugNowPlayingShuffleSymbol: String { nowPlaying.debugShuffleSymbolName }
    var debugNowPlayingRepeatSymbol: String { nowPlaying.debugRepeatSymbolName }
    var debugNowPlayingPlaybackState: PlaybackState { nowPlaying.debugPlaybackState }
    var debugNowPlayingArtistClickable: Bool { nowPlaying.debugArtistClickable }

    func debugClickNowPlayingShuffle() { nowPlaying.debugClickShuffle() }
    func debugClickNowPlayingRepeat() { nowPlaying.debugClickRepeat() }
    func debugClickNowPlayingArtist() { nowPlaying.debugClickArtist() }
    func debugFetchDeviceMenu() async -> NSMenu? { await fetchDeviceMenu() }
    func debugDeviceMenu(devices: [SpotifyDevice]) -> NSMenu { makeDeviceMenu(devices: devices) }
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

// MARK: - Row menus

extension PopoverViewController: NSMenuDelegate {
    func menuNeedsUpdate(_ menu: NSMenu) {
        populate(menu, row: tableView.clickedRow)
    }

    func debugMenu(for row: Int) -> NSMenu {
        let menu = NSMenu()
        populate(menu, row: row)
        return menu
    }

    private func toggleLike(for track: SpotifyTrack) {
        if isTrackSaved(track) {
            recordLikedState(uri: track.uri, saved: false)
            actions.onUnlikeTrack(track) { [weak self] succeeded in
                guard !succeeded else { return }
                self?.revertLikedState(uri: track.uri, intendedSaved: false)
            }
        } else {
            recordLikedState(uri: track.uri, saved: true)
            actions.onLikeTrack(track) { [weak self] succeeded in
                guard !succeeded else { return }
                self?.revertLikedState(uri: track.uri, intendedSaved: true)
            }
        }
    }

    private func populate(_ menu: NSMenu, row: Int) {
        menu.removeAllItems()
        guard isSelectableRow(row) else { return }
        if tableView.selectedRow != row {
            tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        }
        func add(_ title: String, _ perform: @escaping (PopoverViewController) -> Void) {
            let item = menu.addItem(withTitle: title, action: #selector(runMenuAction(_:)), keyEquivalent: "")
            item.target = self
            item.representedObject = perform
        }

        let recentRemoval: RecentSearchItem?
        let canonicalRow: Row
        switch rows[row] {
        case .topResult(let top):
            recentRemoval = nil
            switch top {
            case .track(let track): canonicalRow = .track(track, contextURI: nil)
            case .artist(let artist): canonicalRow = .artist(artist)
            case .album(let album): canonicalRow = .album(album)
            case .playlist(let playlist): canonicalRow = .playlist(playlist)
            }
        case .recent(let item):
            recentRemoval = item
            switch item {
            case .track(let track): canonicalRow = .track(track, contextURI: nil)
            case .artist(let artist): canonicalRow = .artist(artist)
            case .album(let album): canonicalRow = .album(album)
            case .playlist(let playlist): canonicalRow = .playlist(playlist)
            }
        default:
            recentRemoval = nil
            canonicalRow = rows[row]
        }

        let url: URL?
        switch canonicalRow {
        case .track(let track, _):
            add("Play") { $0.playRow(row) }
            add("Add to Queue") { $0.actions.onAddToQueue(track) }
            if isTrackSaved(track) {
                add("Remove from Liked Songs") { controller in
                    controller.recordLikedState(uri: track.uri, saved: false)
                    controller.actions.onUnlikeTrack(track) { [weak controller] succeeded in
                        guard !succeeded else { return }
                        controller?.revertLikedState(uri: track.uri, intendedSaved: false)
                    }
                }
            } else {
                add("Like Song") { controller in
                    controller.recordLikedState(uri: track.uri, saved: true)
                    controller.actions.onLikeTrack(track) { [weak controller] succeeded in
                        guard !succeeded else { return }
                        controller?.revertLikedState(uri: track.uri, intendedSaved: true)
                    }
                }
            }
            if let artist = track.artists?.first, Self.hasIdentity(id: artist.id, uri: artist.spotifyURI) {
                add("Go to Artist") { $0.enterArtist(artist) }
            }
            if let album = track.album, Self.hasIdentity(id: album.id, uri: album.spotifyURI) {
                add("Go to Album") { $0.enterAlbum(album) }
            }
            url = track.spotifyWebURL
        case .album(let album):
            add("View Tracks") { $0.enterAlbum(album) }
            if let uri = album.spotifyURI { add("Play Album") { $0.actions.onPlayContext(uri) } }
            if let uri = album.spotifyURI, Self.hasIdentity(id: album.id, uri: uri) {
                if isAlbumSaved(album) {
                    add("Remove from Liked Albums") { controller in
                        controller.recordSavedAlbumState(uri: uri, saved: false)
                        controller.actions.onUnsaveAlbum(album) { [weak controller] succeeded in
                            guard !succeeded else { return }
                            controller?.revertSavedAlbumState(uri: uri, intendedSaved: false)
                        }
                    }
                } else {
                    add("Save Album") { controller in
                        controller.recordSavedAlbumState(uri: uri, saved: true)
                        controller.actions.onSaveAlbum(album) { [weak controller] succeeded in
                            guard !succeeded else { return }
                            controller?.revertSavedAlbumState(uri: uri, intendedSaved: true)
                        }
                    }
                }
            }
            url = album.spotifyWebURL
        case .playlist(let playlist):
            add("Open Playlist") { $0.enterPlaylist(playlist) }
            add("Play Playlist") { $0.playPlaylist(playlist) }
            url = playlist.spotifyWebURL
        case .artist(let artist):
            add("View Artist") { $0.enterArtist(artist) }
            if let uri = artist.spotifyURI { add("Play Artist") { $0.actions.onPlayContext(uri) } }
            url = artist.spotifyWebURL
        case .likedSongs:
            add("Open Liked Songs") { $0.switchLibrary(to: .liked) }
            url = nil
        case .header, .back, .topResult, .recent:
            return
        }
        if let url {
            add("Copy Spotify Link") { controller in
                NSPasteboard.general.clearContents()
                if NSPasteboard.general.setString(url.absoluteString, forType: .string) {
                    controller.showToast("Link copied", autoDismissSeconds: 1.8)
                }
            }
        }
        if let recentRemoval {
            add("Remove from Recent Searches") { controller in
                controller.removeRecentSearch(recentRemoval)
            }
        }
    }

    @objc private func runMenuAction(_ sender: NSMenuItem) {
        let perform = sender.representedObject as? (PopoverViewController) -> Void
        perform?(self)
    }
}

// MARK: - NSTextFieldDelegate

extension PopoverViewController: NSTextFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSTextField) === searchField else { return }
        cancelArtistLookup()
        showError("")
        updateSearchControlsVisibility()
        let query = searchField.stringValue
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchTask?.cancel()
            searchTask = nil
            searchPaginationTask?.cancel()
            searchPaginationTask = nil
            searchLoadingDelayTask?.cancel()
            searchLoadingDelayTask = nil
            isSearching = false
            isShowingRecentSearches = false
            isSearchingStatusVisible = false
            searchFailed = false
            activeSearchResult = nil
            activeSearchFilter = .all
            searchFilterBar.setSelectedFilter(.all)
            scrollView.alphaValue = 1.0
            currentSearchQuery = ""
            lastSearchRows = []
            refreshCurrentView()
            return
        }
        scheduleSearch(query: query, debounce: true)
    }

    func controlTextDidBeginEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === searchField else { return }
        updateSearchFocusAppearance()
    }

    func controlTextDidEndEditing(_ obj: Notification) {
        guard (obj.object as? NSTextField) === searchField else { return }
        updateSearchFocusAppearance()
    }
}

// MARK: - NSTableViewDataSource / Delegate

extension PopoverViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return TrackRowView.rowHeight }
        switch rows[row] {
        case .header: return 26
        case .back: return 32
        case .topResult: return TopResultRowView.rowHeight
        default: return TrackRowView.rowHeight
        }
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? {
        let identifier = NSUserInterfaceItemIdentifier("LibraryRowView")
        let rowView: LibraryTableRowView
        if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? LibraryTableRowView {
            rowView = reused
        } else {
            rowView = LibraryTableRowView()
            rowView.identifier = identifier
        }
        rowView.isSelectableRow = isSelectableRow(row)
        return rowView
    }

    func tableView(_ tableView: NSTableView, shouldSelectRow row: Int) -> Bool {
        isSelectableRow(row)
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        loadMoreForCurrentViewIfNeeded(row: row)

        switch rows[row] {
        case .header(let title, let action):
            let identifier = NSUserInterfaceItemIdentifier("HeaderCell")
            let cell: HeaderCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? HeaderCellView {
                cell = reused
            } else {
                cell = HeaderCellView(frame: .zero)
                cell.identifier = identifier
            }
            switch action {
            case .seeAll(let filter):
                cell.configure(title: title, actionTitle: "See all") { [weak self] in
                    self?.selectSearchFilter(filter)
                }
            case .clearRecents:
                cell.configure(title: title, actionTitle: "Clear") { [weak self] in
                    self?.clearAllRecentSearches()
                }
            case nil:
                cell.configure(title: title)
            }
            return cell

        case .back(let title):
            return makeRowView(title: title, style: .back)
        case .likedSongs:
            return makeRowView(title: "Liked Songs", subtitle: "Your library", style: .likedSongs)
        case .topResult(let top):
            return makeTopResultView(for: top, row: row)
        case .track(let track, _):
            return makeTrackRowView(track: track)
        case .album(let album):
            return makeAlbumRowView(album: album)
        case .artist(let artist):
            return makeArtistRowView(artist: artist)
        case .playlist(let playlist):
            return makePlaylistRowView(playlist: playlist)
        case .recent(let item):
            return makeRecentRowView(item: item)
        }
    }

    private func makeTopResultView(for top: SearchTopResult, row: Int) -> TopResultRowView {
        let cell = tableView.makeView(withIdentifier: TopResultRowView.identifier, owner: self) as? TopResultRowView
            ?? TopResultRowView(frame: .zero)
        cell.identifier = TopResultRowView.identifier
        switch top {
        case .track(let track):
            let isCurrent = currentTrack?.uri == track.uri
            let onPlay: () -> Void = { [weak self] in
                guard let self else { return }
                if self.currentTrack?.uri == track.uri {
                    self.actions.onPlayPause()
                } else {
                    self.playRow(row)
                }
            }
            cell.configure(
                title: track.name,
                subtitle: track.artistNames,
                kind: .track(accent: isCurrent ? nowPlaying.accent : nil, isPlaying: playbackState == .playing),
                artworkURL: isPopoverVisible ? track.displayImageURL : nil,
                cache: artworkCache,
                onPlay: onPlay
            )
        case .artist(let artist):
            let onPlay: (() -> Void)? = artist.spotifyURI.map { uri in
                { [weak self] in
                    self?.recordRecentSearch(.artist(artist))
                    self?.actions.onPlayContext(uri)
                }
            }
            cell.configure(
                title: artist.name,
                subtitle: "",
                kind: .artist,
                artworkURL: isPopoverVisible ? artist.displayImageURL : nil,
                cache: artworkCache,
                onPlay: onPlay
            )
        case .album(let album):
            let onPlay: (() -> Void)? = album.spotifyURI.map { uri in
                { [weak self] in
                    self?.recordRecentSearch(.album(album))
                    self?.actions.onPlayContext(uri)
                }
            }
            cell.configure(
                title: album.name,
                subtitle: album.artistNames,
                kind: .album,
                artworkURL: isPopoverVisible ? album.displayImageURL : nil,
                cache: artworkCache,
                onPlay: onPlay
            )
        case .playlist(let playlist):
            let subtitle = playlist.tracks?.total.map { $0 == 1 ? "1 track" : "\($0) tracks" } ?? ""
            cell.configure(
                title: playlist.name,
                subtitle: subtitle,
                kind: .playlist,
                artworkURL: isPopoverVisible ? playlist.displayImageURL : nil,
                cache: artworkCache,
                onPlay: { [weak self] in
                    self?.recordRecentSearch(.playlist(playlist))
                    self?.playPlaylist(playlist)
                }
            )
        }
        return cell
    }

    private func makeTrackRowView(track: SpotifyTrack, removeRecent: RecentSearchItem? = nil) -> TrackRowView {
        let hover = TrackRowView.HoverActions(
            isSaved: isTrackSaved(track),
            onToggleLike: { [weak self] in self?.toggleLike(for: track) },
            onAddToQueue: { [weak self] in self?.actions.onAddToQueue(track) },
            onRemoveRecent: removeRecent.map { item in { [weak self] in self?.removeRecentSearch(item) } }
        )
        return makeRowView(
            title: track.name,
            subtitle: track.artistNames,
            style: .track(durationMs: track.durationMs, accent: currentTrack?.uri == track.uri ? nowPlaying.accent : nil,
                          isPlaying: playbackState == .playing),
            artworkURL: track.displayImageURL,
            hoverActions: hover
        )
    }

    private func makeAlbumRowView(album: SpotifyAlbum, removeRecent: RecentSearchItem? = nil) -> TrackRowView {
        let artist = album.artistNames.isEmpty ? "Album" : album.artistNames
        let hover = TrackRowView.HoverActions(
            onQuickPlay: album.spotifyURI.map { uri in { [weak self] in self?.actions.onPlayContext(uri) } },
            onRemoveRecent: removeRecent.map { item in { [weak self] in self?.removeRecentSearch(item) } }
        )
        return makeRowView(
            title: album.name,
            subtitle: (isSearching || isShowingRecentSearches || artistDetail == nil) ? artist : album.releaseYearAndType,
            style: .album,
            artworkURL: album.displayImageURL,
            hoverActions: hover
        )
    }

    private func makeArtistRowView(artist: SpotifyArtist, removeRecent: RecentSearchItem? = nil) -> TrackRowView {
        let hover = TrackRowView.HoverActions(
            onQuickPlay: artist.spotifyURI.map { uri in { [weak self] in self?.actions.onPlayContext(uri) } },
            onRemoveRecent: removeRecent.map { item in { [weak self] in self?.removeRecentSearch(item) } }
        )
        return makeRowView(
            title: artist.name,
            subtitle: "Artist",
            style: .artist,
            artworkURL: artist.displayImageURL,
            hoverActions: hover
        )
    }

    private func makePlaylistRowView(playlist: SpotifyPlaylist, removeRecent: RecentSearchItem? = nil) -> TrackRowView {
        let hover = TrackRowView.HoverActions(
            onQuickPlay: { [weak self] in self?.playPlaylist(playlist) },
            onRemoveRecent: removeRecent.map { item in { [weak self] in self?.removeRecentSearch(item) } }
        )
        return makeRowView(
            title: playlist.name,
            style: .playlist(trackCount: playlist.tracks?.total),
            artworkURL: playlist.displayImageURL,
            hoverActions: hover
        )
    }

    private func makeRecentRowView(item: RecentSearchItem) -> TrackRowView {
        switch item {
        case .track(let track): return makeTrackRowView(track: track, removeRecent: item)
        case .artist(let artist): return makeArtistRowView(artist: artist, removeRecent: item)
        case .album(let album): return makeAlbumRowView(album: album, removeRecent: item)
        case .playlist(let playlist): return makePlaylistRowView(playlist: playlist, removeRecent: item)
        }
    }

    private func makeRowView(title: String, subtitle: String = "", style: TrackRowView.Style,
                             artworkURL: URL? = nil, hoverActions: TrackRowView.HoverActions = TrackRowView.HoverActions()) -> TrackRowView {
        let cell = tableView.makeView(withIdentifier: TrackRowView.identifier, owner: self) as? TrackRowView
            ?? TrackRowView(frame: .zero)
        cell.identifier = TrackRowView.identifier
        cell.configure(title: title, subtitle: subtitle, style: style,
                       artworkURL: isPopoverVisible ? artworkURL : nil, cache: artworkCache,
                       hoverActions: hoverActions)
        return cell
    }

    func tableView(_ tableView: NSTableView, didRemove rowView: NSTableRowView, forRow row: Int) {
        let cell = rowView.view(atColumn: 0)
        (cell as? TrackRowView)?.resetContent()
        (cell as? TopResultRowView)?.resetContent()
    }

    func tableViewSelectionDidChange(_ notification: Notification) {
        updatePrimaryAction()
    }

    private func updatePrimaryAction() {
        let index = tableView.selectedRow
        guard rows.indices.contains(index) else {
            nowPlaying.setPrimaryAction(nil)
            return
        }
        switch rows[index] {
        case .track, .topResult(.track), .recent(.track):
            nowPlaying.setPrimaryAction("Play")
        case .artist, .playlist, .album, .likedSongs,
             .topResult(.artist), .topResult(.album), .topResult(.playlist),
             .recent(.artist), .recent(.album), .recent(.playlist):
            nowPlaying.setPrimaryAction("Open")
        case .back, .header:
            nowPlaying.setPrimaryAction(nil)
        }
    }
}

// MARK: - Supporting views

@MainActor
private final class SurfaceTintView: NSView {
    override func draw(_ dirtyRect: NSRect) {
        PicoSpotTheme.surfaceTint.setFill()
        bounds.fill()
        let highlight = PicoSpotTheme.surfaceHighlight
        NSGradient(starting: highlight.withAlphaComponent(0), ending: highlight)?
            .draw(in: bounds, angle: 90)

        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
        let px = 1.0 / scale
        let rimRect = bounds.insetBy(dx: px / 2.0, dy: px / 2.0)
        let rimPath = NSBezierPath(roundedRect: rimRect, xRadius: 13, yRadius: 13)
        rimPath.lineWidth = px
        PicoSpotTheme.innerRim.setStroke()
        rimPath.stroke()
    }
}

@MainActor
private final class LibrarySelectorButton: NSView {
    var onClick: (() -> Void)?
    var titleText: String = "Home" {
        didSet {
            label.stringValue = titleText
            setAccessibilityValue(titleText)
            invalidateIntrinsicContentSize()
        }
    }

    private let label = NSTextField(labelWithString: "Home")
    private let chevron = NSImageView()
    private var trackingAreaRef: NSTrackingArea?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6

        label.font = .systemFont(ofSize: 11.5, weight: .medium)
        label.textColor = PicoSpotTheme.secondaryText
        label.alignment = .right
        label.translatesAutoresizingMaskIntoConstraints = false

        chevron.image = NSImage(systemSymbolName: "chevron.up.chevron.down", accessibilityDescription: nil)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 9, weight: .medium))
        chevron.contentTintColor = PicoSpotTheme.secondaryText
        chevron.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(chevron)

        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 8),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            chevron.leadingAnchor.constraint(equalTo: label.trailingAnchor, constant: 5),
            chevron.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            chevron.centerYAnchor.constraint(equalTo: centerYAnchor, constant: 0.5),
            chevron.widthAnchor.constraint(equalToConstant: 10),
            chevron.heightAnchor.constraint(equalToConstant: 10),
        ])

        setAccessibilityRole(.popUpButton)
        setAccessibilityLabel("Library")
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds.insetBy(dx: 0.25, dy: 0.25), xRadius: 6, yRadius: 6)
        PicoSpotTheme.keycapFill.setFill()
        path.fill()
        PicoSpotTheme.innerRim.setStroke()
        path.lineWidth = 0.5
        path.stroke()
    }

    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeInActiveApp, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func mouseEntered(with event: NSEvent) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            self.layer?.backgroundColor = PicoSpotTheme.hoverFill.cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        layer?.backgroundColor = NSColor.clear.cgColor
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

@MainActor
private final class HeaderCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")
    private let actionButton = NSButton(title: "", target: nil, action: nil)
    private var onAction: (() -> Void)?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 11, weight: .medium)
        label.textColor = PicoSpotTheme.tertiaryText
        label.translatesAutoresizingMaskIntoConstraints = false

        actionButton.isBordered = false
        actionButton.bezelStyle = .inline
        actionButton.font = .systemFont(ofSize: 11, weight: .medium)
        actionButton.contentTintColor = PicoSpotTheme.secondaryText
        actionButton.target = self
        actionButton.action = #selector(actionPressed)
        actionButton.isHidden = true
        actionButton.translatesAutoresizingMaskIntoConstraints = false

        addSubview(label)
        addSubview(actionButton)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            actionButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
            actionButton.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String, actionTitle: String? = nil, onAction: (() -> Void)? = nil) {
        label.stringValue = title
        self.onAction = onAction
        if let actionTitle, onAction != nil {
            actionButton.title = actionTitle
            actionButton.isHidden = false
        } else {
            actionButton.title = ""
            actionButton.isHidden = true
        }
    }

    @objc private func actionPressed() {
        onAction?()
    }
}
