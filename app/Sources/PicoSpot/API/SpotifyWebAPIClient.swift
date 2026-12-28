import Foundation

enum SpotifyAPIError: LocalizedError, Equatable {
    case invalidURL
    case invalidResponse
    case unauthorized
    case httpError(status: Int, body: String)
    case rateLimited
    case quotaExceeded

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "Could not build the Spotify Web API request."
        case .invalidResponse:
            return "Spotify returned an invalid response."
        case .unauthorized:
            return "Spotify authorization expired. Please sign in again."
        case .httpError(let status, let body):
            let detail = Self.friendlyErrorDetail(from: body)
            if status == 403 {
                let base = "Spotify rejected this request (HTTP 403). Playback requires Spotify Premium, or this action is not permitted."
                return detail.isEmpty ? base : "\(base) \(detail)"
            }
            return detail.isEmpty
                ? "Spotify request failed (HTTP \(status))."
                : "Spotify request failed (HTTP \(status)): \(detail)"
        case .rateLimited:
            return "Spotify rate limit reached. Please try again shortly."
        case .quotaExceeded:
            return "Spotify API quota reached for your developer app. Try again later."
        }
    }

    /// Detects Spotify's `QUOTA_EXCEEDED` 429 payload, which is a developer-app
    /// quota exhaustion rather than a transient rate limit and must not be retried.
    static func isQuotaExceeded(body: String) -> Bool {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return false
        }
        if let error = json["error"] as? [String: Any],
           let reason = error["reason"] as? String,
           reason == "QUOTA_EXCEEDED" {
            return true
        }
        if let reason = json["reason"] as? String,
           reason == "QUOTA_EXCEEDED" {
            return true
        }
        return false
    }

    /// Extracts Spotify's human-readable `error.message` from JSON error payloads.
    /// Falls back to the trimmed raw body when the body is not a Spotify JSON error.
    static func friendlyErrorDetail(from body: String) -> String {
        let trimmed = body.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let error = json["error"] as? [String: Any],
              let message = error["message"] as? String else {
            return trimmed
        }
        let cleaned = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return cleaned.isEmpty ? trimmed : cleaned
    }
}

struct SpotifyTokenProvider: Sendable {
    let validToken: @Sendable () async throws -> String
    let forceRefresh: @Sendable (String) async throws -> String

    init(auth: AuthManager) {
        self.validToken = { try await auth.validAccessToken() }
        self.forceRefresh = { staleToken in
            try await auth.forceRefreshAccessToken(staleToken: staleToken)
        }
    }

    init(validToken: @escaping @Sendable () async throws -> String,
         forceRefresh: @escaping @Sendable (String) async throws -> String) {
        self.validToken = validToken
        self.forceRefresh = forceRefresh
    }
}

/// Stateless, thread-safe Spotify Web API client. All mutable token state lives
/// in `AuthManager`; this type only builds requests and decodes responses.
final class SpotifyWebAPIClient: Sendable {
    static let baseURL = URL(string: "https://api.spotify.com")!

    private let rateLimitLock = NSLock()
    nonisolated(unsafe) private var rateLimitUntil: Date?

    private let session: URLSession
    private let tokens: SpotifyTokenProvider
    private let baseURL: URL

    init(tokens: SpotifyTokenProvider,
         session: URLSession? = nil,
         baseURL: URL = SpotifyWebAPIClient.baseURL) {
        self.tokens = tokens
        self.baseURL = baseURL
        if let session {
            self.session = session
        } else {
            self.session = URLSession(configuration: Self.defaultSessionConfiguration())
        }
    }

    /// Authenticated GET responses must never be served from a shared/stale cache
    /// (including responses cached under another account).
    static func defaultSessionConfiguration() -> URLSessionConfiguration {
        let config = URLSessionConfiguration.default
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return config
    }

    // MARK: Endpoint URL builders (also unit-tested)

    enum SearchType: String, CaseIterable, Sendable {
        case track
        case artist
        case album
        case playlist
    }

    static func searchURL(query: String, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/search"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "best_match", value: "true"),
            URLQueryItem(name: "type", value: "track,album,artist,playlist"),
            // 2026 Personal Tier returns at most 10 items per type. Always request 10.
            URLQueryItem(name: "limit", value: "10"),
        ]
        // URLComponents leaves literal `+` unencoded in query strings, but servers
        // decode raw `+` as a space. Encode it explicitly as `%2B` (e.g. `C++`).
        if let encodedQuery = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }
        return components?.url
    }

    static func searchURL(query: String, type: SearchType, offset: Int = 0, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/search"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "type", value: type.rawValue),
            // 2026 Personal Tier returns at most 10 items per type. Always request 10.
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "offset", value: String(max(0, offset))),
        ]
        if let encodedQuery = components?.percentEncodedQuery {
            components?.percentEncodedQuery = encodedQuery.replacingOccurrences(of: "+", with: "%2B")
        }
        return components?.url
    }

    static func playlistsURL(offset: Int, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/me/playlists"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        return components?.url
    }

    static func playlistTracksURL(playlistID: String, offset: Int, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1/playlists/\(playlistID)/tracks"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset)),
            URLQueryItem(
                name: "fields",
                value: "items(track(id,uri,name,duration_ms,artists(name),album(name,images))),next"
            ),
        ]
        return components?.url
    }

    static func playlistItemsURL(playlistID: String, offset: Int, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(
            url: baseURL.appendingPathComponent("v1/playlists/\(playlistID)/items"),
            resolvingAgainstBaseURL: false
        )
        components?.queryItems = [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        return components?.url
    }

    static func likedSongsURL(offset: Int, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/me/tracks"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        return components?.url
    }

    static func likedAlbumsURL(offset: Int, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/me/albums"), resolvingAgainstBaseURL: false)
        components?.queryItems = [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset)),
        ]
        return components?.url
    }

    private static func trackURI(from trackID: String) -> String {
        trackID.hasPrefix("spotify:") ? trackID : "spotify:track:\(trackID)"
    }

    private static func albumURI(from albumID: String) -> String {
        albumID.hasPrefix("spotify:") ? albumID : "spotify:album:\(albumID)"
    }

    static func libraryContainsURL(uri: String, baseURL: URL = baseURL) -> URL? {
        // 2026 Spotify Web API migrated `/me/tracks/contains?ids=` and `/me/albums/contains?ids=` -> `/me/library/contains?uris=`.
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/me/library/contains"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "uris", value: uri)]
        return components?.url
    }

    static func libraryMutationURL(uri: String, baseURL: URL = baseURL) -> URL? {
        // 2026 Spotify Web API migrated `PUT/DELETE /me/tracks` and `/me/albums` -> `PUT/DELETE /me/library?uris=`.
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/me/library"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "uris", value: uri)]
        return components?.url
    }

    static func containsURL(trackID: String, baseURL: URL = baseURL) -> URL? {
        libraryContainsURL(uri: trackURI(from: trackID), baseURL: baseURL)
    }

    static func tracksMutationURL(trackID: String, baseURL: URL = baseURL) -> URL? {
        libraryMutationURL(uri: trackURI(from: trackID), baseURL: baseURL)
    }

    static func albumContainsURL(albumID: String, baseURL: URL = baseURL) -> URL? {
        libraryContainsURL(uri: albumURI(from: albumID), baseURL: baseURL)
    }

    static func albumsMutationURL(albumID: String, baseURL: URL = baseURL) -> URL? {
        libraryMutationURL(uri: albumURI(from: albumID), baseURL: baseURL)
    }

    /// Placeholder context URI emitted by the UI for Liked Songs rows; resolved to
    /// `spotify:user:<id>:collection` via `GET /v1/me` before calling `/v1/me/player/play`.
    static let likedSongsContextSentinel = "spotify:collection"

    static func currentUserURL(baseURL: URL = baseURL) -> URL? {
        baseURL.appendingPathComponent("v1/me")
    }

    static func shuffleURL(state: Bool, deviceID: String? = nil, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/me/player/shuffle"), resolvingAgainstBaseURL: false)
        var items = [URLQueryItem(name: "state", value: state ? "true" : "false")]
        if let deviceID, !deviceID.isEmpty {
            items.append(URLQueryItem(name: "device_id", value: deviceID))
        }
        components?.queryItems = items
        return components?.url
    }

    static func playURL(deviceID: String, baseURL: URL = baseURL) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent("v1/me/player/play"), resolvingAgainstBaseURL: false)
        components?.queryItems = [URLQueryItem(name: "device_id", value: deviceID)]
        return components?.url
    }

    static func recentlyPlayedURL(limit: Int = 50, baseURL: URL = baseURL) -> URL? {
        recentlyPlayedURL(limit: limit, before: nil, baseURL: baseURL)
    }

    static func recentlyPlayedURL(limit: Int = 50, before: String?, baseURL: URL = baseURL) -> URL? {
        var items = [URLQueryItem(name: "limit", value: String(min(50, max(1, limit))))]
        if let before, !before.isEmpty {
            items.append(URLQueryItem(name: "before", value: before))
        }
        return baseURL.appendingPathComponent("v1/me/player/recently-played").appending(queryItems: items)
    }

    static func albumTracksURL(albumID: String, offset: Int = 0, baseURL: URL = baseURL) -> URL? {
        baseURL.appendingPathComponent("v1/albums/\(albumID)/tracks").appending(queryItems: [
            URLQueryItem(name: "limit", value: "50"),
            URLQueryItem(name: "offset", value: String(offset)),
        ])
    }

    static func artistTopTracksURL(artistID: String, baseURL: URL = baseURL) -> URL? {
        baseURL.appendingPathComponent("v1/artists/\(artistID)/top-tracks")
    }

    static func artistAlbumsURL(artistID: String, offset: Int = 0, baseURL: URL = baseURL) -> URL? {
        baseURL.appendingPathComponent("v1/artists/\(artistID)/albums").appending(queryItems: [
            URLQueryItem(name: "include_groups", value: "album,single"),
            // 2026 Web API rejects limits above 10 on artist albums with HTTP 400 "Invalid limit".
            URLQueryItem(name: "limit", value: "10"),
            URLQueryItem(name: "offset", value: String(offset)),
        ])
    }

    static func queueURL(baseURL: URL = baseURL) -> URL? {
        baseURL.appendingPathComponent("v1/me/player/queue")
    }

    static func addToQueueURL(uri: String, deviceID: String? = nil, baseURL: URL = baseURL) -> URL? {
        var items = [URLQueryItem(name: "uri", value: uri)]
        if let deviceID, !deviceID.isEmpty {
            items.append(URLQueryItem(name: "device_id", value: deviceID))
        }
        return queueURL(baseURL: baseURL)?.appending(queryItems: items)
    }

    static func devicesURL(baseURL: URL = baseURL) -> URL? {
        baseURL.appendingPathComponent("v1/me/player/devices")
    }

    static func transferPlaybackURL(baseURL: URL = baseURL) -> URL? {
        baseURL.appendingPathComponent("v1/me/player")
    }

    // MARK: API Methods

    private func get<Response: Decodable>(_ url: URL?) async throws -> Response {
        guard let url else { throw SpotifyAPIError.invalidURL }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        return try Self.decode(Response.self, from: data)
    }

    func recentlyPlayed(limit: Int = 50) async throws -> SpotifyRecentlyPlayedResponse {
        try await get(Self.recentlyPlayedURL(limit: limit, baseURL: baseURL))
    }

    func recentlyPlayed(limit: Int = 50, before: String?) async throws -> CursorPaging<SpotifyPlayHistoryItem> {
        try await get(Self.recentlyPlayedURL(limit: limit, before: before, baseURL: baseURL))
    }

    func albumTracks(albumID: String, offset: Int = 0) async throws -> Paging<SpotifyTrack> {
        try await get(Self.albumTracksURL(albumID: albumID, offset: offset, baseURL: baseURL))
    }

    func artistTopTracks(artistID: String, artistName: String? = nil) async throws -> [SpotifyTrack] {
        do {
            let response: SpotifyArtistTopTracksResponse = try await get(
                Self.artistTopTracksURL(artistID: artistID, baseURL: baseURL)
            )
            return response.tracks
        } catch let error as SpotifyAPIError {
            // 2026 Personal Tier restricts /top-tracks with 403/404; fall back to search.
            guard case .httpError(let status, _) = error, status == 403 || status == 404 else {
                throw error
            }
            let trimmedName = artistName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !trimmedName.isEmpty else { throw error }
            let results = try await search(query: "artist:\"\(trimmedName)\"")
            return results.trackItems
        }
    }

    func artistAlbums(artistID: String, offset: Int = 0) async throws -> Paging<SpotifyAlbum> {
        try await get(Self.artistAlbumsURL(artistID: artistID, offset: offset, baseURL: baseURL))
    }

    func queue() async throws -> SpotifyQueueResponse {
        try await get(Self.queueURL(baseURL: baseURL))
    }

    func addToQueue(uri: String, deviceID: String? = nil) async throws {
        guard let url = Self.addToQueueURL(uri: uri, deviceID: deviceID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        _ = try await execute(makeRequest(url: url, method: "POST"))
    }

    func devices() async throws -> [SpotifyDevice] {
        let response: SpotifyDevicesResponse = try await get(Self.devicesURL(baseURL: baseURL))
        return response.devices
    }

    func transferPlayback(deviceID: String, play: Bool = true) async throws {
        guard let url = Self.transferPlaybackURL(baseURL: baseURL) else { throw SpotifyAPIError.invalidURL }
        var request = makeRequest(url: url, method: "PUT")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(SpotifyTransferPlaybackRequest(deviceIDs: [deviceID], play: play))
        _ = try await execute(request)
    }

    func search(query: String) async throws -> SpotifySearchResponse {
        guard let url = Self.searchURL(query: query, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        return try Self.decode(SpotifySearchResponse.self, from: data)
    }

    func search(query: String, type: SearchType, offset: Int = 0) async throws -> SpotifySearchResponse {
        guard let url = Self.searchURL(query: query, type: type, offset: offset, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        return try Self.decode(SpotifySearchResponse.self, from: data)
    }

    func playlists(offset: Int = 0) async throws -> Paging<SpotifyPlaylist> {
        guard let url = Self.playlistsURL(offset: offset, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        return try Self.decode(Paging<SpotifyPlaylist>.self, from: data)
    }

    func playlistTracks(playlistID: String, offset: Int = 0) async throws -> Paging<SpotifyPlaylistTrackItem> {
        // 2026 Spotify Web API uses `/playlists/{id}/items` (`/tracks` returns 403).
        guard let itemsURL = Self.playlistItemsURL(playlistID: playlistID, offset: offset, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        do {
            let data = try await execute(makeRequest(url: itemsURL, method: "GET"))
            return try Self.decode(Paging<SpotifyPlaylistTrackItem>.self, from: data)
        } catch let SpotifyAPIError.httpError(status, _) where status == 404 {
            guard let fallbackURL = Self.playlistTracksURL(playlistID: playlistID, offset: offset, baseURL: baseURL) else {
                throw SpotifyAPIError.invalidURL
            }
            let data = try await execute(makeRequest(url: fallbackURL, method: "GET"))
            return try Self.decode(Paging<SpotifyPlaylistTrackItem>.self, from: data)
        }
    }

    func likedSongs(offset: Int = 0) async throws -> Paging<SpotifySavedTrack> {
        guard let url = Self.likedSongsURL(offset: offset, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        return try Self.decode(Paging<SpotifySavedTrack>.self, from: data)
    }

    func likedAlbums(offset: Int = 0) async throws -> Paging<SpotifySavedAlbum> {
        guard let url = Self.likedAlbumsURL(offset: offset, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        return try Self.decode(Paging<SpotifySavedAlbum>.self, from: data)
    }

    func trackIsLiked(trackID: String) async throws -> Bool {
        guard let url = Self.containsURL(trackID: trackID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        let values = try Self.decode([Bool].self, from: data)
        return values.first ?? false
    }

    func likeTrack(trackID: String) async throws {
        guard let url = Self.tracksMutationURL(trackID: trackID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        _ = try await execute(makeRequest(url: url, method: "PUT"))
    }

    func unlikeTrack(trackID: String) async throws {
        guard let url = Self.tracksMutationURL(trackID: trackID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        _ = try await execute(makeRequest(url: url, method: "DELETE"))
    }

    func albumIsSaved(albumID: String) async throws -> Bool {
        guard let url = Self.albumContainsURL(albumID: albumID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let data = try await execute(makeRequest(url: url, method: "GET"))
        let values = try Self.decode([Bool].self, from: data)
        return values.first ?? false
    }

    func saveAlbum(albumID: String) async throws {
        guard let url = Self.albumsMutationURL(albumID: albumID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        _ = try await execute(makeRequest(url: url, method: "PUT"))
    }

    func unsaveAlbum(albumID: String) async throws {
        guard let url = Self.albumsMutationURL(albumID: albumID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        _ = try await execute(makeRequest(url: url, method: "DELETE"))
    }

    func currentUser() async throws -> SpotifyUserProfile {
        try await get(Self.currentUserURL(baseURL: baseURL))
    }

    func setShuffle(_ state: Bool, deviceID: String? = nil) async throws {
        guard let url = Self.shuffleURL(state: state, deviceID: deviceID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        _ = try await execute(makeRequest(url: url, method: "PUT"))
    }

    func play(deviceID: String, contextURI: String? = nil, uris: [String]? = nil,
              offsetURI: String? = nil, offsetPosition: Int? = nil) async throws {
        guard let url = Self.playURL(deviceID: deviceID, baseURL: baseURL) else {
            throw SpotifyAPIError.invalidURL
        }
        let offset: SpotifyPlaybackOffset?
        if let offsetURI {
            offset = SpotifyPlaybackOffset(uri: offsetURI)
        } else if let offsetPosition {
            offset = SpotifyPlaybackOffset(position: offsetPosition)
        } else {
            offset = nil
        }
        let payload = SpotifyPlaybackRequest(
            contextURI: contextURI,
            uris: uris,
            offset: offset
        )
        var request = makeRequest(url: url, method: "PUT")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONEncoder().encode(payload)
        _ = try await execute(request)
    }

    // MARK: Retry / error handling

    /// Remaining seconds in the Retry-After window (0 when no gate is active).
    var activeRateLimitRemainingSeconds: TimeInterval {
        currentRateLimitRemaining()
    }

    /// Clears the Retry-After gate (used by tests for isolation).
    func resetRateLimitGate() {
        rateLimitLock.lock()
        rateLimitUntil = nil
        rateLimitLock.unlock()
    }

    private func currentRateLimitRemaining(now: Date = Date()) -> TimeInterval {
        rateLimitLock.lock()
        defer { rateLimitLock.unlock() }
        guard let until = rateLimitUntil else { return 0 }
        let remaining = until.timeIntervalSince(now)
        if remaining <= 0 {
            rateLimitUntil = nil
            return 0
        }
        return remaining
    }

    private func setRateLimit(until date: Date) {
        rateLimitLock.lock()
        defer { rateLimitLock.unlock() }
        if let existing = rateLimitUntil, existing >= date {
            return
        }
        rateLimitUntil = date
    }

    static func retryDelay(from response: HTTPURLResponse,
                           now: Date = Date()) -> TimeInterval? {
        guard let raw = response.value(forHTTPHeaderField: "Retry-After") else { return nil }
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if let seconds = TimeInterval(trimmed) {
            // Cap long server-requested sleeps so the UI request doesn't hang.
            return min(max(0, seconds), 60)
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss zzz"
        if let date = formatter.date(from: trimmed) {
            return min(max(0, date.timeIntervalSince(now)), 60)
        }
        return nil
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        try JSONDecoder().decode(type, from: data)
    }

    private func makeRequest(url: URL, method: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        return request
    }

    private func execute(_ baseRequest: URLRequest) async throws -> Data {
        try Task.checkCancellation()
        // Fail fast while a Retry-After window is active so concurrent
        // or subsequent requests do not hammer Spotify.
        if currentRateLimitRemaining() > 0 {
            throw SpotifyAPIError.rateLimited
        }
        var token = try await tokens.validToken()
        var didRefresh = false
        var rateLimitAttempts = 0

        while true {
            try Task.checkCancellation()
            if currentRateLimitRemaining() > 0 {
                throw SpotifyAPIError.rateLimited
            }
            var request = baseRequest
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")

            let data: Data
            let response: URLResponse
            do {
                try Task.checkCancellation()
                (data, response) = try await session.data(for: request)
            } catch {
                throw error
            }

            guard let http = response as? HTTPURLResponse else {
                throw SpotifyAPIError.invalidResponse
            }

            switch http.statusCode {
            case 200..<300:
                return data
            case 401 where !didRefresh:
                didRefresh = true
                token = try await tokens.forceRefresh(token)
            case 429:
                let body = String(data: data, encoding: .utf8) ?? ""
                // Developer-app quota exhaustion is not a transient rate limit:
                // never auto-retry it.
                if SpotifyAPIError.isQuotaExceeded(body: body) {
                    throw SpotifyAPIError.quotaExceeded
                }
                let delay = Self.retryDelay(from: http) ?? 1
                // Never hang the UI for long Retry-After windows (e.g. 60s+).
                if rateLimitAttempts < 2, delay <= 5 {
                    rateLimitAttempts += 1
                    if delay > 0 {
                        try await Task.sleep(for: .milliseconds(Int(delay * 1000)))
                    }
                } else {
                    setRateLimit(until: Date().addingTimeInterval(delay))
                    throw SpotifyAPIError.rateLimited
                }
            default:
                if http.statusCode == 401 {
                    throw SpotifyAPIError.unauthorized
                }
                let body = String(data: data, encoding: .utf8) ?? ""
                throw SpotifyAPIError.httpError(status: http.statusCode, body: body)
            }
        }
    }
}
