import AppKit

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

    private func setTrackLiked(_ track: SpotifyTrack, saved: Bool) {
        recordLikedState(uri: track.uri, saved: saved)
        let onComplete: (Bool) -> Void = { [weak self] succeeded in
            guard !succeeded else { return }
            self?.revertLikedState(uri: track.uri, intendedSaved: saved)
        }
        if saved {
            actions.onLikeTrack(track, onComplete)
        } else {
            actions.onUnlikeTrack(track, onComplete)
        }
    }

    private func setAlbumSaved(_ album: SpotifyAlbum, uri: String, saved: Bool) {
        recordSavedAlbumState(uri: uri, saved: saved)
        let onComplete: (Bool) -> Void = { [weak self] succeeded in
            guard !succeeded else { return }
            self?.revertSavedAlbumState(uri: uri, intendedSaved: saved)
        }
        if saved {
            actions.onSaveAlbum(album, onComplete)
        } else {
            actions.onUnsaveAlbum(album, onComplete)
        }
    }

    private static func canonicalRow(for item: RecentSearchItem) -> Row {
        switch item {
        case .track(let track): return .track(track, contextURI: nil)
        case .artist(let artist): return .artist(artist)
        case .album(let album): return .album(album)
        case .playlist(let playlist): return .playlist(playlist)
        }
    }

    func toggleLike(for track: SpotifyTrack) {
        setTrackLiked(track, saved: !isTrackSaved(track))
    }

    private func populate(_ menu: NSMenu, row: Int) {
        menu.removeAllItems()
        guard !hasStaleSearchRows, isSelectableRow(row) else { return }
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
            canonicalRow = Self.canonicalRow(for: top.recentItem)
        case .recent(let item):
            recentRemoval = item
            canonicalRow = Self.canonicalRow(for: item)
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
                    controller.setTrackLiked(track, saved: false)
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
            if let artist = track.artists?.first, PopoverIdentity.hasIdentity(id: artist.id, uri: artist.spotifyURI) {
                add("Go to Artist") { $0.enterArtist(artist) }
            }
            if let album = track.album, PopoverIdentity.hasIdentity(id: album.id, uri: album.spotifyURI) {
                add("Go to Album") { $0.enterAlbum(album) }
            }
            url = track.spotifyWebURL
        case .album(let album):
            add("View Tracks") { $0.enterAlbum(album) }
            if let uri = album.spotifyURI { add("Play Album") { $0.actions.onPlayContext(uri) } }
            if let uri = album.spotifyURI, PopoverIdentity.hasIdentity(id: album.id, uri: uri) {
                let saved = isAlbumSaved(album)
                add(saved ? "Remove from Liked Albums" : "Save Album") { controller in
                    controller.setAlbumSaved(album, uri: uri, saved: !saved)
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
