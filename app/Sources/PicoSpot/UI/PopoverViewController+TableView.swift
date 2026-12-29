import AppKit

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
                guard let self, !self.hasStaleSearchRows else { return }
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
                    guard let self, !self.hasStaleSearchRows else { return }
                    self.recordRecentSearch(.artist(artist))
                    self.actions.onPlayContext(uri)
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
                    guard let self, !self.hasStaleSearchRows else { return }
                    self.recordRecentSearch(.album(album))
                    self.actions.onPlayContext(uri)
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
                    guard let self, !self.hasStaleSearchRows else { return }
                    self.recordRecentSearch(.playlist(playlist))
                    self.playPlaylist(playlist)
                }
            )
        }
        return cell
    }

    private func makeTrackRowView(track: SpotifyTrack, removeRecent: RecentSearchItem? = nil) -> TrackRowView {
        let hover = TrackRowView.HoverActions(
            isSaved: isTrackSaved(track),
            onToggleLike: { [weak self] in
                guard let self, !self.hasStaleSearchRows else { return }
                self.toggleLike(for: track)
            },
            onAddToQueue: { [weak self] in
                guard let self, !self.hasStaleSearchRows else { return }
                self.actions.onAddToQueue(track)
            },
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
            onQuickPlay: album.spotifyURI.map { uri in
                { [weak self] in
                    guard let self, !self.hasStaleSearchRows else { return }
                    self.actions.onPlayContext(uri)
                }
            },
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
            onQuickPlay: artist.spotifyURI.map { uri in
                { [weak self] in
                    guard let self, !self.hasStaleSearchRows else { return }
                    self.actions.onPlayContext(uri)
                }
            },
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
            onQuickPlay: { [weak self] in
                guard let self, !self.hasStaleSearchRows else { return }
                self.playPlaylist(playlist)
            },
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

    func updatePrimaryAction() {
        guard !hasStaleSearchRows else {
            nowPlaying.setPrimaryAction(nil)
            return
        }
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
