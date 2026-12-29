import AppKit

// MARK: Search

extension PopoverViewController {
    /// True while a new search query is in flight (or failed) and the visible rows
    /// still belong to an earlier query or library view.
    var hasStaleSearchRows: Bool {
        guard isSearching else { return false }
        guard let result = activeSearchResult else { return true }
        return SearchStore.normalizedKey(result.query) != SearchStore.normalizedKey(currentSearchQuery)
    }

    func updateSearchControlsVisibility() {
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

    @objc func toggleRecentSearchesPressed() {
        guard !recentSearchesStore.items.isEmpty else {
            isShowingRecentSearches = false
            refreshCurrentView()
            return
        }
        isShowingRecentSearches.toggle()
        refreshCurrentView()
        focusSearch()
    }

    func recordRecentSearch(_ item: RecentSearchItem) {
        recentSearchesStore.record(item)
        updateSearchControlsVisibility()
    }

    func removeRecentSearch(_ item: RecentSearchItem) {
        recentSearchesStore.remove(item)
        if recentSearchesStore.items.isEmpty {
            isShowingRecentSearches = false
        }
        refreshCurrentView()
    }

    func clearAllRecentSearches() {
        recentSearchesStore.removeAll()
        isShowingRecentSearches = false
        refreshCurrentView()
    }

    @objc func clearSearchPressed() {
        clearSearch()
        focusSearch()
    }

    func selectSearchFilter(_ filter: SearchFilter) {
        guard isSearching else { return }
        searchPaginationTask?.cancel()
        searchPaginationTask = nil
        activeSearchFilter = filter
        searchFilterBar.setSelectedFilter(filter)
        guard let result = activeSearchResult else {
            updateStatusLabel()
            return
        }
        let newRows = SearchStore.buildSearchRows(result, filter: filter)
        applySearchRows(newRows, query: currentSearchQuery)
    }

    func scheduleSearch(query: String, debounce: Bool = true) {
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
        if let cached = searchStore.cachedResult(for: trimmed) {
            isSearchingStatusVisible = false
            searchTask = nil
            scrollView.alphaValue = 1.0
            showError("")
            activeSearchResult = cached
            applySearchRows(SearchStore.buildSearchRows(cached, filter: activeSearchFilter), query: trimmed)
            return
        }

        // Keep prior rows visible at dimmed opacity while the new query loads.
        scrollView.alphaValue = rows.isEmpty ? 1.0 : 0.55
        updatePrimaryAction()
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
                self.updatePrimaryAction()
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

    func loadMoreSearchResultsIfNeeded() {
        guard isSearching,
              searchTask == nil,
              searchPaginationTask == nil,
              let type = activeSearchFilter.searchType,
              let result = activeSearchResult else { return }

        guard let offset = SearchStore.nextOffset(in: result, for: activeSearchFilter) else { return }

        let query = result.query
        let filter = activeSearchFilter
        let api = self.api
        searchPaginationTask = Task { [weak self] in
            do {
                let page = try await api.search(query: query, type: type, offset: offset)
                guard !Task.isCancelled, let self else { return }
                self.searchPaginationTask = nil
                guard self.isSearching,
                      SearchStore.normalizedKey(self.currentSearchQuery) == SearchStore.normalizedKey(query),
                      var current = self.activeSearchResult else { return }

                SearchStore.mergePage(page, into: &current, filter: filter, offset: offset)

                self.activeSearchResult = current
                self.searchStore.store(current, for: query)
                if self.activeSearchFilter == filter {
                    let updatedRows = SearchStore.buildSearchRows(current, filter: filter)
                    self.lastSearchRows = updatedRows
                    self.reloadRowsPreservingScroll(updatedRows, preserveScroll: true)
                }
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled, let self else { return }
                self.searchPaginationTask = nil
            }
        }
    }

    func applySearchResults(_ results: SpotifySearchResponse, query: String) {
        let sessionResult = SearchStore.makeSessionResult(from: results, query: query)
        activeSearchResult = sessionResult
        searchStore.store(sessionResult, for: query)
        let newRows = SearchStore.buildSearchRows(sessionResult, filter: activeSearchFilter)
        applySearchRows(newRows, query: query)
    }

    func applySearchRows(_ newRows: [Row], query: String) {
        lastSearchRows = newRows
        rows = newRows
        scrollView.alphaValue = 1.0
        tableView.reloadData()
        selectedFirstIfNeeded()
        updateStatusLabel()
        let announcement = SearchStore.searchResultAnnouncement(rows: newRows, query: query)
        NSAccessibility.post(
            element: view,
            notification: .announcementRequested,
            userInfo: [
                .announcement: announcement,
                .priority: NSAccessibilityPriorityLevel.medium.rawValue,
            ]
        )
    }

    func clearSearch() {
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

    func captureReturnSearch() -> ReturnSearchState {
        ReturnSearchState(
            query: currentSearchQuery,
            filter: activeSearchFilter,
            result: activeSearchResult,
            rows: lastSearchRows,
            selection: tableView.selectedRow
        )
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
