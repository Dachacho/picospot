import AppKit

// MARK: Data loading

extension PopoverViewController {
    func refreshCurrentView() {
        updateSearchControlsVisibility()
        if isSearching {
            rows = lastSearchRows
            tableView.reloadData()
            selectedFirstIfNeeded()
            if lastSearchRows.isEmpty, !currentSearchQuery.isEmpty, activeSearchResult == nil {
                scheduleSearch(query: currentSearchQuery, debounce: false)
            }
        } else if isShowingRecentSearches {
            rows = SearchStore.buildRecentSearchRows(from: recentSearchesStore.items)
            tableView.reloadData()
            selectedFirstIfNeeded()
        } else if let detail = albumDetail {
            rows = [.back(detail.album.name)] + trackRows(detail.tracksPage.items, context: detail.album.spotifyURI)
            tableView.reloadData()
            selectedFirstIfNeeded()
            if detail.tracksPage.nextOffset == 0 { loadAlbumTracks() }
        } else if let detail = artistDetail {
            rows = artistDetailRows(detail)
            tableView.reloadData()
            selectedFirstIfNeeded()
            if !detail.loaded && !detail.loading { loadArtist() }
        } else if let detail = playlistDetail {
            rows = [.back(detail.playlist.name)] + trackRows(detail.tracksPage.items, context: detail.playlist.spotifyURI)
            tableView.reloadData()
            selectedFirstIfNeeded()
            if !detail.tracksPage.loaded { loadMorePlaylistTracks() }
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
                rows = playlistsPage.items.map { .playlist($0) }
                tableView.reloadData()
                selectedFirstIfNeeded()
                if !playlistsPage.loaded && !playlistsPage.loading {
                    loadPlaylists(reset: true)
                }
            case .liked:
                rows = trackRows(likedSongsPage.items)
                tableView.reloadData()
                selectedFirstIfNeeded()
                if !likedSongsPage.loaded && !likedSongsPage.loading {
                    loadLikedSongs(reset: true)
                }
            case .albums:
                rows = likedAlbumsPage.items.map { .album($0) }
                tableView.reloadData()
                selectedFirstIfNeeded()
                if !likedAlbumsPage.loaded && !likedAlbumsPage.loading {
                    loadLikedAlbums(reset: true)
                }
            }
        }
        updateStatusLabel()
    }

    func reloadRowsPreservingScroll(_ newRows: [Row], preserveScroll: Bool) {
        let previous = tableView.selectedRow
        let scrollOrigin = scrollView.contentView.bounds.origin
        rows = newRows
        tableView.reloadData()
        restoreSelectionOrFirst(previous)
        if preserveScroll {
            scrollView.contentView.scroll(to: scrollOrigin)
        }
    }

    private func showRetryError(_ message: String, retry: @escaping (PopoverViewController) -> Void) {
        showError(message, actionTitle: "Retry") { [weak self] in
            guard let self else { return }
            self.showError("")
            retry(self)
        }
    }

    private func showRetryError(_ error: Error, retry: @escaping (PopoverViewController) -> Void) {
        showRetryError(ErrorPresenter.present(error).message, retry: retry)
    }

    func trackRows(_ tracks: [SpotifyTrack], context: String? = nil) -> [Row] {
        tracks.map { .track($0, contextURI: context) }
    }

    func artistDetailRows(_ detail: ArtistDetail) -> [Row] {
        var built: [Row] = [.back(detail.artist.name)]
        if !detail.tracks.isEmpty {
            built.append(.header("Popular"))
            built.append(contentsOf: trackRows(detail.tracks))
        }
        if !detail.albumsPage.items.isEmpty {
            built.append(.header("Albums"))
            built.append(contentsOf: detail.albumsPage.items.map { .album($0) })
        }
        return built
    }

    func recordRecentPlaylist(_ playlist: SpotifyPlaylist) {
        recentPlaylistsStore.record(playlist, at: nowDate())
        if let history = homeHistory {
            homeRows = HomeFeedBuilder.buildHomeFeed(
                from: history,
                playlists: playlistsPage.items,
                recentPlaylists: recentPlaylistsStore.entries
            )
        }
    }

    func playPlaylist(_ playlist: SpotifyPlaylist) {
        recordRecentPlaylist(playlist)
        actions.onPlayContext(playlist.spotifyURI)
    }

    func loadHome() {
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
                    if let id = HomeFeedBuilder.playlistID(fromURI: uri), localIDs.contains(id) { return false }
                    return true
                }
                let availablePlaylists: [SpotifyPlaylist]
                if hasUnresolvedPlaylistContext {
                    if self.playlistsPage.loaded {
                        availablePlaylists = self.playlistsPage.items
                    } else if let page = try? await self.api.playlists(offset: 0) {
                        availablePlaylists = page.itemList
                        if !Task.isCancelled, self.dataEpoch == epoch, !self.playlistsPage.loaded, !self.playlistsPage.loading {
                            self.playlistsPage.finishPage(
                                items: page.itemList,
                                rawItemCount: page.rawItemCount,
                                hasNext: page.next != nil,
                                offset: 0,
                                reset: true
                            )
                        }
                    } else {
                        availablePlaylists = []
                    }
                } else if self.playlistsPage.loaded {
                    availablePlaylists = self.playlistsPage.items
                } else {
                    availablePlaylists = []
                }
                guard !Task.isCancelled else { return }
                self.homeTask = nil
                guard self.playlistDetail == nil, self.libraryDestination == .home,
                      !self.isSearching, !self.isShowingRecentSearches,
                      self.albumDetail == nil, self.artistDetail == nil else { return }
                self.homeHistory = history.itemList
                self.homeRows = HomeFeedBuilder.buildHomeFeed(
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
                    self.homeRows = HomeFeedBuilder.buildHomeFeed(
                        from: [],
                        playlists: self.playlistsPage.items,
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

    func loadSnapshot() {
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

    private func loadPaginatedLibraryList<Item, PageItem>(
        reset: Bool,
        destination: LibraryDestination,
        keyPath: ReferenceWritableKeyPath<PopoverViewController, PaginatedList<Item>>,
        errorTag: String,
        revision: @escaping () -> Int = { 0 },
        fetch: @escaping (Int) async throws -> Paging<PageItem>,
        extract: @escaping (Paging<PageItem>) -> [Item],
        onItems: @escaping ([Item]) -> Void = { _ in },
        makeRows: @escaping ([Item]) -> [Row],
        retry: @escaping (PopoverViewController, Bool) -> Void
    ) {
        guard let offset = self[keyPath: keyPath].beginLoad(reset: reset) else { return }
        updateStatusLabel()
        let epoch = dataEpoch
        let expectedRevision = revision()
        let taskID = UUID()
        let task = Task { [weak self] in
            guard let self else { return }
            defer { self.dataTasks.removeAll { $0.id == taskID } }
            do {
                let page = try await fetch(offset)
                guard self.dataEpoch == epoch, revision() == expectedRevision else { return }
                self.showError("")
                let items = extract(page)
                onItems(items)
                self[keyPath: keyPath].finishPage(
                    items: items,
                    rawItemCount: page.rawItemCount,
                    hasNext: page.next != nil,
                    offset: offset,
                    reset: reset
                )
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == destination {
                    self.reloadRowsPreservingScroll(makeRows(self[keyPath: keyPath].items), preserveScroll: !reset)
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch, revision() == expectedRevision else { return }
                self[keyPath: keyPath].loading = false
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch, revision() == expectedRevision else { return }
                self[keyPath: keyPath].loading = false
                fputs("[PicoSpot] \(errorTag) error: \(error.localizedDescription)\n", stderr)
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil, self.playlistDetail == nil, self.libraryDestination == destination {
                    self.showRetryError(error) { retry($0, reset) }
                }
                self.updateStatusLabel()
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    func loadPlaylists(reset: Bool) {
        loadPaginatedLibraryList(
            reset: reset,
            destination: .playlists,
            keyPath: \.playlistsPage,
            errorTag: "playlists",
            fetch: { [api] offset in try await api.playlists(offset: offset) },
            extract: { $0.itemList },
            makeRows: { $0.map { .playlist($0) } },
            retry: { controller, reset in controller.loadPlaylists(reset: reset) }
        )
    }

    func loadLikedSongs(reset: Bool) {
        loadPaginatedLibraryList(
            reset: reset,
            destination: .liked,
            keyPath: \.likedSongsPage,
            errorTag: "likedSongs",
            revision: { [weak self] in self?.likedRevision ?? -1 },
            fetch: { [api] offset in try await api.likedSongs(offset: offset) },
            extract: { $0.itemList.compactMap(\.track) },
            onItems: { [weak self] tracks in
                guard let self else { return }
                for track in tracks {
                    self.recordLikedState(uri: track.uri, saved: true)
                }
            },
            makeRows: { [weak self] tracks in self?.trackRows(tracks) ?? [] },
            retry: { controller, reset in controller.loadLikedSongs(reset: reset) }
        )
    }

    func loadLikedAlbums(reset: Bool) {
        loadPaginatedLibraryList(
            reset: reset,
            destination: .albums,
            keyPath: \.likedAlbumsPage,
            errorTag: "likedAlbums",
            revision: { [weak self] in self?.likedAlbumsRevision ?? -1 },
            fetch: { [api] offset in try await api.likedAlbums(offset: offset) },
            extract: { $0.itemList.compactMap(\.album) },
            onItems: { [weak self] albums in
                guard let self else { return }
                for album in albums {
                    if let uri = album.spotifyURI {
                        self.recordSavedAlbumState(uri: uri, saved: true)
                    }
                }
            },
            makeRows: { $0.map { .album($0) } },
            retry: { controller, reset in controller.loadLikedAlbums(reset: reset) }
        )
    }

    func loadMorePlaylistTracks() {
        guard var detail = playlistDetail, let offset = detail.tracksPage.beginNextPage() else { return }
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
                current.tracksPage.finishPage(
                    items: page.itemList.compactMap(\.track),
                    rawItemCount: page.rawItemCount,
                    hasNext: page.next != nil,
                    offset: offset,
                    reset: false
                )
                self.playlistDetail = current
                if !self.isSearching, self.albumDetail == nil, self.artistDetail == nil {
                    self.reloadRowsPreservingScroll(
                        [.back(current.playlist.name)] + self.trackRows(current.tracksPage.items, context: current.playlist.spotifyURI),
                        preserveScroll: offset > 0
                    )
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch else { return }
                if var current = self.playlistDetail, current.instance == instance {
                    current.tracksPage.loading = false
                    self.playlistDetail = current
                }
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch else { return }
                guard self.playlistDetail?.instance == instance else { return }
                self.playlistDetail?.tracksPage.loading = false
                guard !self.isSearching, self.albumDetail == nil, self.artistDetail == nil else { return }
                self.showRetryError(error) { $0.loadMorePlaylistTracks() }
                self.updateStatusLabel()
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    func loadMoreForCurrentViewIfNeeded(row: Int) {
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

    // MARK: Album / Artist / Playlist drill-down

    func enterAlbum(_ album: SpotifyAlbum) {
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

    func loadAlbumTracks() {
        guard var detail = albumDetail, let offset = detail.tracksPage.beginNextPage() else { return }
        albumDetail = detail
        updateStatusLabel()
        let album = detail.album
        let id = detail.id
        albumTask = Task { [weak self, api] in
            guard !Task.isCancelled else { return }
            do {
                let page = try await api.albumTracks(albumID: id, offset: offset)
                guard !Task.isCancelled, let self else { return }
                self.showError("")
                self.albumDetail?.tracksPage.finishPage(
                    items: page.itemList.map { $0.withAlbum(album) },
                    rawItemCount: page.rawItemCount,
                    hasNext: page.next != nil,
                    offset: offset,
                    reset: false
                )
                guard !self.isSearching, let current = self.albumDetail else { return }
                self.reloadRowsPreservingScroll(
                    [.back(album.name)] + self.trackRows(current.tracksPage.items, context: album.spotifyURI),
                    preserveScroll: offset > 0
                )
                self.updateStatusLabel()
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.albumDetail?.tracksPage.loading = false
                guard !self.isSearching, self.albumDetail != nil else { return }
                self.updateStatusLabel()
                self.showRetryError(error) { $0.loadAlbumTracks() }
            }
        }
    }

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

    func enterArtist(_ artist: SpotifyArtist) {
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

    func loadArtist() {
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
            if let albumsPage = albumsResult.value {
                current.albumsPage.finishPage(
                    items: albumsPage.itemList,
                    rawItemCount: albumsPage.rawItemCount,
                    hasNext: albumsPage.next != nil,
                    offset: 0,
                    reset: true
                )
            } else {
                current.albumsPage.items = []
                current.albumsPage.nextOffset = nil
                current.albumsPage.loading = false
                current.albumsPage.loaded = true
            }
            current.loading = false
            current.loaded = true
            self.artistDetail = current
            if tracksResult.value != nil || albumsResult.value != nil {
                self.showError("")
            }
            if !self.isSearching, self.albumDetail == nil {
                self.reloadRowsPreservingScroll(self.artistDetailRows(current), preserveScroll: false)
            }
            self.updateStatusLabel()
            if tracksResult.value == nil, albumsResult.value == nil {
                let message = tracksResult.errorMessage ?? albumsResult.errorMessage ?? "Could not load artist."
                self.showRetryError(message) { $0.retryArtistLoad(instance: instance) }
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

    func loadMoreArtistAlbums() {
        guard var detail = artistDetail,
              detail.loaded,
              !detail.loading,
              let offset = detail.albumsPage.beginLoad(reset: false) else { return }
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
                current.albumsPage.finishPage(
                    items: page.itemList,
                    rawItemCount: page.rawItemCount,
                    hasNext: page.next != nil,
                    offset: offset,
                    reset: false
                )
                self.artistDetail = current
                if !self.isSearching, self.albumDetail == nil {
                    self.reloadRowsPreservingScroll(self.artistDetailRows(current), preserveScroll: offset > 0)
                }
                self.updateStatusLabel()
            } catch is CancellationError {
                guard self.dataEpoch == epoch else { return }
                if var current = self.artistDetail, current.instance == instance {
                    current.albumsPage.loading = false
                    self.artistDetail = current
                }
                self.updateStatusLabel()
            } catch {
                guard self.dataEpoch == epoch, !Task.isCancelled else { return }
                guard self.artistDetail?.instance == instance else { return }
                self.artistDetail?.albumsPage.loading = false
                guard !self.isSearching, self.albumDetail == nil else { return }
                self.updateStatusLabel()
                self.showRetryError(error) { $0.loadMoreArtistAlbums() }
            }
        }
        dataTasks.append(TrackedDataTask(id: taskID, task: task))
    }

    func exitDetail() {
        showError("")
        if albumDetail != nil && artistDetail != nil {
            clearAlbum()
            refreshCurrentView()
            return
        }
        if albumDetail != nil {
            clearAlbum()
        } else if artistDetail != nil {
            clearArtist()
        } else {
            playlistDetail = nil
        }
        let previous = returnSearch
        returnSearch = nil
        if let previous {
            restoreSearch(previous)
        } else {
            refreshCurrentView()
        }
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

    func enterPlaylist(_ playlist: SpotifyPlaylist) {
        clearSnapshot()
        cancelArtistLookup()
        if isSearching {
            returnSearch = captureReturnSearch()
        } else {
            returnSearch = nil
        }
        isShowingRecentSearches = false
        playlistDetail = PlaylistDetail(playlist: playlist)
        clearSearch()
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

    func cancelArtistLookup() {
        artistLookupTask?.cancel()
        artistLookupTask = nil
    }

    func openCurrentTrackArtist() {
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
}
