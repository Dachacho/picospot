import AppKit

@MainActor
struct PopoverActions {
    var onSignIn: (String, String) -> Void
    var onPlayTrack: (SpotifyTrack, String?) -> Void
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
    var onRequestClose: () -> Void
}

@MainActor
final class PopoverViewController: NSViewController {
    private enum Tab: Int {
        case search = 0
        case playlists = 1
        case liked = 2
    }

    private enum Row {
        case header(String)
        case back(String)
        case track(SpotifyTrack, contextURI: String?)
        case album(SpotifyAlbum)
        case artist(SpotifyArtist)
        case playlist(SpotifyPlaylist)
    }

    private struct PlaylistDetail {
        let playlist: SpotifyPlaylist
        var tracks: [SpotifyTrack]
        var nextOffset: Int?
        var loading: Bool
        var loaded: Bool
    }

    private let api: SpotifyWebAPIClient
    private let artworkCache: ArtworkCache
    private let actions: PopoverActions
    private let onboardingVC = OnboardingViewController()

    private let rootView = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: 340, height: 480))
    private let mainContainer = NSView()
    private let searchField = NSSearchField()
    private let segmented = NSSegmentedControl(labels: ["Search", "Playlists", "Liked Songs"],
                                               trackingMode: .selectOne,
                                               target: nil,
                                               action: nil)
    private let errorLabel = NSTextField(wrappingLabelWithString: "")
    private var errorCollapsedConstraint: NSLayoutConstraint?
    private let statusLabel = NSTextField(wrappingLabelWithString: "")
    private let scrollView = NSScrollView()
    private let tableView = NSTableView()
    private let nowPlaying = NowPlayingView()

    private var currentTab: Tab = .playlists
    private var rows: [Row] = []
    private var lastSearchRows: [Row] = []
    private var currentSearchQuery = ""
    private var searchTask: Task<Void, Never>?

    private var playlists: [SpotifyPlaylist] = []
    private var playlistsNextOffset: Int? = 0
    private var playlistsLoaded = false
    private var playlistsLoading = false
    private var playlistDetail: PlaylistDetail?

    private var likedTracks: [SpotifyTrack] = []
    private var likedNextOffset: Int? = 0
    private var likedLoaded = false
    private var likedLoading = false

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
    private final class WeakRowView {
        weak var view: TrackRowView?
    }
    private var liveRowViews: [WeakRowView] = []

    private var currentTrack: EngineTrack?
    private var currentArtworkURL: URL?
    private var playbackState: PlaybackState = .stopped
    private var currentPositionMs: UInt32 = 0
    private var currentDurationMs: UInt32 = 0
    private var liked = false
    private var shuffleOn = false
    private var repeatMode: RepeatMode = .off

    init(api: SpotifyWebAPIClient, artworkCache: ArtworkCache, actions: PopoverActions) {
        self.api = api
        self.artworkCache = artworkCache
        self.actions = actions
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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

        setupMainUI()
        setupOnboarding()
        showOnboarding()
    }

    // MARK: View construction

    private func setupMainUI() {
        mainContainer.translatesAutoresizingMaskIntoConstraints = false
        rootView.addSubview(mainContainer)

        searchField.placeholderString = "Search tracks, albums, artists…"
        searchField.font = .systemFont(ofSize: 13)
        searchField.delegate = self
        searchField.sendsWholeSearchString = false
        searchField.translatesAutoresizingMaskIntoConstraints = false

        segmented.selectedSegment = Tab.playlists.rawValue
        segmented.controlSize = .small
        segmented.target = self
        segmented.action = #selector(tabChanged)
        segmented.translatesAutoresizingMaskIntoConstraints = false

        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.textColor = .systemRed
        errorLabel.alignment = .center
        errorLabel.isHidden = true
        errorLabel.translatesAutoresizingMaskIntoConstraints = false
        let collapsedConstraint = errorLabel.heightAnchor.constraint(equalToConstant: 0)
        errorCollapsedConstraint = collapsedConstraint

        statusLabel.font = .systemFont(ofSize: 12)
        statusLabel.textColor = .secondaryLabelColor
        statusLabel.alignment = .center
        statusLabel.isHidden = true
        statusLabel.translatesAutoresizingMaskIntoConstraints = false

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("MainColumn"))
        column.resizingMask = .autoresizingMask
        tableView.addTableColumn(column)
        tableView.autoresizingMask = [.width]
        tableView.headerView = nil
        tableView.backgroundColor = .clear
        tableView.rowSizeStyle = .custom
        tableView.intercellSpacing = NSSize(width: 0, height: 1)
        tableView.selectionHighlightStyle = .regular
        tableView.allowsEmptySelection = true
        tableView.allowsMultipleSelection = false
        tableView.delegate = self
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
        scrollView.translatesAutoresizingMaskIntoConstraints = false

        nowPlaying.translatesAutoresizingMaskIntoConstraints = false
        wireNowPlaying()

        for subview in [searchField, segmented, errorLabel, scrollView, statusLabel, nowPlaying] {
            mainContainer.addSubview(subview)
        }

        NSLayoutConstraint.activate([
            mainContainer.leadingAnchor.constraint(equalTo: rootView.leadingAnchor),
            mainContainer.trailingAnchor.constraint(equalTo: rootView.trailingAnchor),
            mainContainer.topAnchor.constraint(equalTo: rootView.topAnchor),
            mainContainer.bottomAnchor.constraint(equalTo: rootView.bottomAnchor),

            searchField.topAnchor.constraint(equalTo: mainContainer.topAnchor, constant: 10),
            searchField.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor, constant: -12),
            searchField.heightAnchor.constraint(equalToConstant: 24),

            segmented.topAnchor.constraint(equalTo: searchField.bottomAnchor, constant: 8),
            segmented.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor, constant: 12),
            segmented.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor, constant: -12),
            segmented.heightAnchor.constraint(equalToConstant: 22),

            errorLabel.topAnchor.constraint(equalTo: segmented.bottomAnchor, constant: 4),
            errorLabel.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor, constant: 12),
            errorLabel.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor, constant: -12),
            collapsedConstraint,

            scrollView.topAnchor.constraint(equalTo: errorLabel.bottomAnchor, constant: 4),
            scrollView.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor),
            scrollView.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor),
            scrollView.bottomAnchor.constraint(equalTo: nowPlaying.topAnchor, constant: -4),

            statusLabel.centerYAnchor.constraint(equalTo: scrollView.centerYAnchor),
            statusLabel.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor, constant: 20),
            statusLabel.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor, constant: -20),

            nowPlaying.leadingAnchor.constraint(equalTo: mainContainer.leadingAnchor),
            nowPlaying.trailingAnchor.constraint(equalTo: mainContainer.trailingAnchor),
            nowPlaying.bottomAnchor.constraint(equalTo: mainContainer.bottomAnchor),
            nowPlaying.heightAnchor.constraint(equalToConstant: 136),
        ])

        nowPlaying.setVolume(32768)
        nowPlaying.setPlaybackState(.stopped)
        nowPlaying.setShuffle(false)
        nowPlaying.setRepeat(.off)
        nowPlaying.setLiked(false)
        mainContainer.isHidden = true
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
    }

    private func wireNowPlaying() {
        nowPlaying.onPlayPause = { [weak self] in self?.actions.onPlayPause() }
        nowPlaying.onPrevious = { [weak self] in self?.actions.onPrevious() }
        nowPlaying.onNext = { [weak self] in self?.actions.onNext() }
        nowPlaying.onSeek = { [weak self] ms in
            self?.currentPositionMs = ms
            self?.actions.onSeek(ms)
        }
        nowPlaying.onVolumeChange = { [weak self] volume in self?.actions.onSetVolume(volume) }
        nowPlaying.onToggleShuffle = { [weak self] in self?.actions.onToggleShuffle() }
        nowPlaying.onCycleRepeat = { [weak self] in self?.actions.onCycleRepeat() }
        nowPlaying.onToggleLike = { [weak self] in self?.actions.onToggleLike() }
        nowPlaying.onSettings = { [weak self] in self?.actions.onSettings() }
    }

    // MARK: Mode switching

    func showOnboarding(message: String? = nil) {
        isOnboardingVisible = true
        mainContainer.isHidden = true
        onboardingVC.view.isHidden = false
        onboardingVC.setBusy(false)
        if let message {
            onboardingVC.showError(message)
        }
        invalidateProgressTimer()
    }

    func showMain() {
        isOnboardingVisible = false
        onboardingVC.showError("")
        onboardingVC.view.isHidden = true
        mainContainer.isHidden = false
        if currentTab == .search && lastSearchRows.isEmpty {
            currentTab = .playlists
            segmented.selectedSegment = Tab.playlists.rawValue
        }
        refreshCurrentTab()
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

    func showError(_ message: String) {
        errorLabel.stringValue = message
        errorLabel.isHidden = message.isEmpty
        errorCollapsedConstraint?.isActive = message.isEmpty
        if isViewLoaded {
            view.layoutSubtreeIfNeeded()
        }
    }

    private func updateStatusLabel() {
        let text: String
        switch currentTab {
        case .playlists:
            if let detail = playlistDetail {
                if !detail.tracks.isEmpty {
                    text = ""
                } else {
                    text = detail.loading ? "Loading tracks…" : "No tracks in this playlist"
                }
            } else if !rows.isEmpty {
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
                text = "No liked songs found"
            } else {
                text = ""
            }
        case .search:
            if !rows.isEmpty {
                text = ""
            } else if searchTask != nil {
                text = "Searching…"
            } else if currentSearchQuery.isEmpty {
                text = "Type to search tracks, albums, or artists"
            } else {
                text = "No results for \"\(currentSearchQuery)\""
            }
        }
        statusLabel.stringValue = text
        statusLabel.isHidden = text.isEmpty
    }

    func focusSearch() {
        guard !isOnboardingVisible else {
            onboardingVC.focusClientID()
            return
        }
        view.window?.makeFirstResponder(searchField)
    }

    // MARK: Popover lifecycle

    func handlePopoverWillShow() {
        isPopoverVisible = true
        installKeyMonitor()
        updateProgressTimer()
        if !isOnboardingVisible {
            refreshCurrentTab()
        }
        focusSearch()
    }

    func handlePopoverClosed() {
        isPopoverVisible = false
        invalidateProgressTimer()
        removeKeyMonitor()
        searchTask?.cancel()
        searchTask = nil
        dataEpoch += 1
        for tracked in dataTasks {
            tracked.task.cancel()
        }
        dataTasks.removeAll()
        currentSearchQuery = ""
        searchField.stringValue = ""
        lastSearchRows = []
        rows = []
        tableView.reloadData()
        playlistsLoading = false
        likedLoading = false
        playlistDetail = nil
        errorCollapsedConstraint?.isActive = true
        errorLabel.isHidden = true
        errorLabel.stringValue = ""
        statusLabel.isHidden = true
        statusLabel.stringValue = ""
        if currentTab == .search {
            currentTab = .playlists
            segmented.selectedSegment = Tab.playlists.rawValue
        }
        // Release row thumbnails held by reusable cell views, then trim the
        // artwork cache down to the single active Now Playing image.
        for box in liveRowViews {
            box.view?.resetContent()
        }
        liveRowViews.removeAll()
        artworkCache.purgeKeepingOnlyNowPlaying(artworkURL: currentArtworkURL)
    }

    func clearLibraryCache() {
        playlists = []
        playlistsNextOffset = 0
        playlistsLoaded = false
        playlistsLoading = false
        playlistDetail = nil
        likedTracks = []
        likedNextOffset = 0
        likedLoaded = false
        likedLoading = false
    }

    // MARK: Engine state updates

    func setNowPlayingTrack(_ track: EngineTrack?) {
        currentTrack = track
        currentArtworkURL = track.flatMap { URL(string: $0.artworkURL) }
        currentPositionMs = 0
        currentDurationMs = track?.durationMs ?? 0
        liked = false
        nowPlaying.setTrack(track)
        nowPlaying.setArtwork(nil)
        nowPlaying.setDuration(currentDurationMs)
        nowPlaying.setPosition(0)
        nowPlaying.setLiked(false)
    }

    func setNowPlayingArtwork(_ image: NSImage?) {
        nowPlaying.setArtwork(image)
    }

    func setPlaybackState(_ state: PlaybackState, positionMs: UInt32?, durationMs: UInt32) {
        playbackState = state
        if durationMs > 0 {
            currentDurationMs = durationMs
            nowPlaying.setDuration(durationMs)
        }
        if let positionMs {
            currentPositionMs = min(positionMs, currentDurationMs > 0 ? currentDurationMs : positionMs)
            nowPlaying.setPosition(currentPositionMs)
        }
        nowPlaying.setPlaybackState(state)
        updateProgressTimer()
    }

    func setPosition(positionMs: UInt32, durationMs: UInt32) {
        if durationMs > 0 {
            currentDurationMs = durationMs
            nowPlaying.setDuration(durationMs)
        }
        currentPositionMs = positionMs
        nowPlaying.setPosition(positionMs)
    }

    func setVolume(_ volume: UInt16) {
        nowPlaying.setVolume(volume)
    }

    func setLiked(_ isLiked: Bool) {
        liked = isLiked
        nowPlaying.setLiked(isLiked)
    }

    func setShuffleRepeat(shuffle: Bool, repeatMode: RepeatMode) {
        shuffleOn = shuffle
        self.repeatMode = repeatMode
        nowPlaying.setShuffle(shuffle)
        nowPlaying.setRepeat(repeatMode)
    }

    // MARK: Progress timer (only open + playing)

    private func updateProgressTimer() {
        let shouldRun = isPopoverVisible && playbackState == .playing && !isOnboardingVisible
        if shouldRun {
            guard progressTimer == nil else { return }
            let timer = Timer(timeInterval: 1.0, target: self, selector: #selector(progressTick), userInfo: nil, repeats: true)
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

    @objc private func progressTick() {
        guard isPopoverVisible, playbackState == .playing else {
            invalidateProgressTimer()
            return
        }
        let next = currentPositionMs &+ 1000
        if currentDurationMs > 0 {
            currentPositionMs = min(next, currentDurationMs)
        } else {
            currentPositionMs = next
        }
        nowPlaying.setPosition(currentPositionMs)
    }

    // MARK: Tabs & data loading

    @objc private func tabChanged() {
        let tab = Tab(rawValue: segmented.selectedSegment) ?? .search
        switchTab(to: tab)
    }

    private func switchTab(to tab: Tab) {
        currentTab = tab
        segmented.selectedSegment = tab.rawValue
        refreshCurrentTab()
    }

    private func refreshCurrentTab() {
        switch currentTab {
        case .search:
            rows = lastSearchRows
            tableView.reloadData()
            selectedFirstIfNeeded()
            if lastSearchRows.isEmpty, !currentSearchQuery.isEmpty {
                scheduleSearch(query: currentSearchQuery, debounce: false)
            }
        case .playlists:
            if let detail = playlistDetail {
                rows = [.back(detail.playlist.name)] + detail.tracks.map { .track($0, contextURI: detail.playlist.spotifyURI) }
                tableView.reloadData()
                selectedFirstIfNeeded()
            } else {
                rows = playlists.map { .playlist($0) }
                tableView.reloadData()
                selectedFirstIfNeeded()
                if !playlistsLoaded && !playlistsLoading {
                    loadPlaylists(reset: true)
                }
            }
        case .liked:
            rows = likedTracks.map { .track($0, contextURI: nil) }
            tableView.reloadData()
            selectedFirstIfNeeded()
            if !likedLoaded && !likedLoading {
                loadLikedSongs(reset: true)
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
                let items = page.itemList
                if reset {
                    self.playlists = items
                } else {
                    self.playlists.append(contentsOf: items)
                }
                self.playlistsNextOffset = page.next == nil ? nil : offset + items.count
                self.playlistsLoaded = true
                self.playlistsLoading = false
                if self.currentTab == .playlists, self.playlistDetail == nil {
                    self.showError("")
                    let previous = self.tableView.selectedRow
                    self.rows = self.playlists.map { .playlist($0) }
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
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
                if self.currentTab == .playlists {
                    self.showError(error.localizedDescription)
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
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await self.api.likedSongs(offset: offset)
                guard self.dataEpoch == epoch else { return }
                let tracks = page.itemList.compactMap(\.track)
                if reset {
                    self.likedTracks = tracks
                } else {
                    self.likedTracks.append(contentsOf: tracks)
                }
                self.likedNextOffset = page.next == nil ? nil : offset + page.itemList.count
                self.likedLoaded = true
                self.likedLoading = false
                if self.currentTab == .liked {
                    self.showError("")
                    let previous = self.tableView.selectedRow
                    self.rows = self.likedTracks.map { .track($0, contextURI: nil) }
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch else { return }
                self.likedLoading = false
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch else { return }
                self.likedLoading = false
                fputs("[PicoSpot] likedSongs error: \(error.localizedDescription)\n", stderr)
                if self.currentTab == .liked {
                    self.showError(error.localizedDescription)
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
        let epoch = dataEpoch
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await self.api.playlistTracks(playlistID: playlist.id, offset: offset)
                guard self.dataEpoch == epoch,
                      var current = self.playlistDetail,
                      current.playlist.id == playlist.id else { return }
                let newTracks = page.itemList.compactMap(\.track)
                current.tracks.append(contentsOf: newTracks)
                current.nextOffset = page.next == nil ? nil : offset + page.itemList.count
                current.loading = false
                current.loaded = true
                self.playlistDetail = current
                if self.currentTab == .playlists {
                    let previous = self.tableView.selectedRow
                    self.rows = [.back(current.playlist.name)] + current.tracks.map {
                        .track($0, contextURI: current.playlist.spotifyURI)
                    }
                    self.tableView.reloadData()
                    self.restoreSelectionOrFirst(previous)
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch else { return }
                if var current = self.playlistDetail, current.playlist.id == playlist.id {
                    current.loading = false
                    self.playlistDetail = current
                }
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch else { return }
                if var current = self.playlistDetail, current.playlist.id == playlist.id {
                    current.loading = false
                    self.playlistDetail = current
                }
                self.showError(error.localizedDescription)
                self.updateStatusLabel()
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    private func loadMoreForCurrentTabIfNeeded(row: Int) {
        guard row >= rows.count - 6 else { return }
        switch currentTab {
        case .playlists:
            if playlistDetail != nil {
                loadMorePlaylistTracks()
            } else {
                loadPlaylists(reset: false)
            }
        case .liked:
            loadLikedSongs(reset: false)
        case .search:
            break
        }
    }

    // MARK: Search

    private func scheduleSearch(query: String, debounce: Bool = true) {
        searchTask?.cancel()
        searchTask = nil
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        currentSearchQuery = trimmed
        guard !trimmed.isEmpty else {
            lastSearchRows = []
            rows = []
            tableView.reloadData()
            updateStatusLabel()
            return
        }
        let api = self.api
        searchTask = Task { [weak self] in
            if debounce {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
            }
            do {
                let results = try await api.search(query: trimmed)
                guard !Task.isCancelled, let self else { return }
                guard self.currentSearchQuery == trimmed, self.currentTab == .search else { return }
                self.searchTask = nil
                self.showError("")
                self.applySearchResults(results)
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.searchTask = nil
                if self.currentTab == .search {
                    self.showError(error.localizedDescription)
                }
                self.updateStatusLabel()
            }
        }
        updateStatusLabel()
    }

    private func applySearchResults(_ results: SpotifySearchResponse) {
        var newRows: [Row] = []
        if !results.trackItems.isEmpty {
            newRows.append(.header("Tracks"))
            newRows.append(contentsOf: results.trackItems.map { .track($0, contextURI: nil) })
        }
        if !results.albumItems.isEmpty {
            newRows.append(.header("Albums"))
            newRows.append(contentsOf: results.albumItems.map { .album($0) })
        }
        if !results.artistItems.isEmpty {
            newRows.append(.header("Artists"))
            newRows.append(contentsOf: results.artistItems.map { .artist($0) })
        }
        lastSearchRows = newRows
        rows = newRows
        tableView.reloadData()
        selectedFirstIfNeeded()
        updateStatusLabel()
    }

    private func clearSearch() {
        searchTask?.cancel()
        searchTask = nil
        currentSearchQuery = ""
        searchField.stringValue = ""
        lastSearchRows = []
        rows = []
        tableView.reloadData()
        updateStatusLabel()
    }

    // MARK: Playlist drill-down

    private func enterPlaylist(_ playlist: SpotifyPlaylist) {
        playlistDetail = PlaylistDetail(
            playlist: playlist,
            tracks: [],
            nextOffset: 0,
            loading: false,
            loaded: false
        )
        rows = [.back(playlist.name)]
        tableView.reloadData()
        updateStatusLabel()
        loadMorePlaylistTracks()
    }

    private func exitPlaylist() {
        playlistDetail = nil
        rows = playlists.map { .playlist($0) }
        tableView.reloadData()
        selectedFirstIfNeeded()
        updateStatusLabel()
        if !playlistsLoaded && !playlistsLoading {
            loadPlaylists(reset: true)
        }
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

    private func activateRow(_ row: Int) {
        guard rows.indices.contains(row) else { return }
        switch rows[row] {
        case .header:
            break
        case .back:
            exitPlaylist()
        case .track(let track, let contextURI):
            actions.onPlayTrack(track, contextURI)
        case .album(let album):
            if let uri = album.spotifyURI {
                actions.onPlayContext(uri)
            }
        case .artist(let artist):
            if let uri = artist.spotifyURI {
                actions.onPlayContext(uri)
            }
        case .playlist(let playlist):
            enterPlaylist(playlist)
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
        activateRow(row)
    }

    // MARK: Testing hooks (internal, zero runtime overhead)

    var debugStatusText: String { statusLabel.stringValue }
    var debugIsStatusHidden: Bool { statusLabel.isHidden }
    var debugCurrentPositionMs: UInt32 { currentPositionMs }
    var debugIsInPlaylistDetail: Bool { playlistDetail != nil }
    var debugRowCount: Int { rows.count }

    func debugSetSearchText(_ text: String) {
        searchField.stringValue = text
        controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: searchField))
    }

    func debugEnterPlaylist(_ playlist: SpotifyPlaylist) {
        enterPlaylist(playlist)
    }

    @discardableResult
    func debugHandleKeyDown(_ event: NSEvent) -> NSEvent? {
        handleKeyDown(event)
    }

    // MARK: Keyboard monitor (popover-scoped, no Accessibility permission)

    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, self.isPopoverVisible else { return event }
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
        if isOnboardingVisible {
            if event.keyCode == 53 {
                actions.onRequestClose()
                return nil
            }
            return event
        }
        if event.modifierFlags.contains(.command) {
            return event
        }
        switch event.keyCode {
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
            if searchField.stringValue.isEmpty, currentTab == .playlists, playlistDetail != nil {
                exitPlaylist()
                return nil
            }
            return event
        case 53: // escape
            if !searchField.stringValue.isEmpty {
                clearSearch()
            } else if currentTab == .playlists, playlistDetail != nil {
                exitPlaylist()
            } else {
                actions.onRequestClose()
            }
            return nil
        default:
            return event
        }
    }
}

// MARK: - NSSearchFieldDelegate

extension PopoverViewController: NSSearchFieldDelegate {
    func controlTextDidChange(_ obj: Notification) {
        guard (obj.object as? NSSearchField) === searchField else { return }
        showError("")
        if currentTab != .search {
            currentTab = .search
            segmented.selectedSegment = Tab.search.rawValue
        }
        let query = searchField.stringValue
        if query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            searchTask?.cancel()
            searchTask = nil
            currentSearchQuery = ""
            lastSearchRows = []
            rows = []
            tableView.reloadData()
            updateStatusLabel()
            return
        }
        scheduleSearch(query: query, debounce: true)
    }
}

// MARK: - NSTableViewDataSource / Delegate

extension PopoverViewController: NSTableViewDataSource, NSTableViewDelegate {
    func numberOfRows(in tableView: NSTableView) -> Int {
        rows.count
    }

    func tableView(_ tableView: NSTableView, heightOfRow row: Int) -> CGFloat {
        guard rows.indices.contains(row) else { return 48 }
        switch rows[row] {
        case .header: return 22
        case .back: return 30
        default: return 48
        }
    }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard rows.indices.contains(row) else { return nil }
        loadMoreForCurrentTabIfNeeded(row: row)

        switch rows[row] {
        case .header(let title):
            let identifier = NSUserInterfaceItemIdentifier("HeaderCell")
            let cell: HeaderCellView
            if let reused = tableView.makeView(withIdentifier: identifier, owner: self) as? HeaderCellView {
                cell = reused
            } else {
                cell = HeaderCellView(frame: .zero)
                cell.identifier = identifier
            }
            cell.configure(title: title)
            return cell

        case .back(let playlistName):
            return makeTrackRow(
                tableView: tableView,
                title: "‹ Back",
                subtitle: playlistName,
                durationText: "",
                artworkURL: nil
            )

        case .track(let track, _):
            let subtitle: String
            if let albumName = track.album?.name, !albumName.isEmpty {
                subtitle = "\(track.artistNames) • \(albumName)"
            } else {
                subtitle = track.artistNames
            }
            return makeTrackRow(
                tableView: tableView,
                title: track.name,
                subtitle: subtitle,
                durationText: NowPlayingView.formatTime(UInt32(max(0, track.durationMs))),
                artworkURL: track.displayImageURL
            )

        case .album(let album):
            return makeTrackRow(
                tableView: tableView,
                title: album.name,
                subtitle: album.artistNames.isEmpty ? "Album" : album.artistNames,
                durationText: "",
                artworkURL: album.displayImageURL
            )

        case .artist(let artist):
            return makeTrackRow(
                tableView: tableView,
                title: artist.name,
                subtitle: "Artist",
                durationText: "",
                artworkURL: artist.displayImageURL
            )

        case .playlist(let playlist):
            let subtitle: String
            if let total = playlist.tracks?.total {
                subtitle = "Playlist • \(total) tracks"
            } else {
                subtitle = "Playlist"
            }
            return makeTrackRow(
                tableView: tableView,
                title: playlist.name,
                subtitle: subtitle,
                durationText: "",
                artworkURL: playlist.displayImageURL
            )
        }
    }

    private func makeTrackRow(tableView: NSTableView,
                              title: String,
                              subtitle: String,
                              durationText: String,
                              artworkURL: URL?) -> NSView {
        let view: TrackRowView
        if let reused = tableView.makeView(withIdentifier: TrackRowView.identifier, owner: self) as? TrackRowView {
            view = reused
        } else {
            view = TrackRowView(frame: .zero)
            view.identifier = TrackRowView.identifier
        }
        view.configure(
            title: title,
            subtitle: subtitle,
            durationText: durationText,
            artworkURL: artworkURL,
            cache: artworkCache
        )
        liveRowViews.removeAll { $0.view == nil }
        if !liveRowViews.contains(where: { $0.view === view }) {
            let box = WeakRowView()
            box.view = view
            liveRowViews.append(box)
        }
        return view
    }
}

private final class HeaderCellView: NSTableCellView {
    private let label = NSTextField(labelWithString: "")

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        label.font = .systemFont(ofSize: 10, weight: .semibold)
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
        ])
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func configure(title: String) {
        label.stringValue = title.uppercased()
    }
}
