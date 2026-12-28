import Foundation
import Testing
@testable import PicoSpot

/// Thread-safe counter for asserting how many times token callbacks run.
private final class TokenCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    @discardableResult
    func increment() -> Int {
        lock.lock()
        defer { lock.unlock() }
        value += 1
        return value
    }

    var count: Int {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

/// URLProtocol stub with lock-guarded static state for injecting responses
/// into a URLSession owned by the client under test.
private final class MockURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?
    nonisolated(unsafe) private static var recordedRequests: [URLRequest] = []

    static func reset(handler: @escaping Handler) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
        recordedRequests = []
    }

    static func reset() {
        lock.lock()
        defer { lock.unlock() }
        handler = nil
        recordedRequests = []
    }

    static var requests: [URLRequest] {
        lock.lock()
        defer { lock.unlock() }
        return recordedRequests
    }

    private static func extractBody(from request: URLRequest) -> Data? {
        if let body = request.httpBody {
            return body
        }
        guard let stream = request.httpBodyStream else { return nil }
        stream.open()
        defer { stream.close() }
        var data = Data()
        let bufferSize = 4096
        var buffer = [UInt8](repeating: 0, count: bufferSize)
        while stream.hasBytesAvailable {
            let read = stream.read(&buffer, maxLength: bufferSize)
            if read <= 0 { break }
            data.append(buffer, count: read)
        }
        return data
    }

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        var recorded = request
        if recorded.httpBody == nil, let body = Self.extractBody(from: request) {
            recorded.httpBody = body
        }

        Self.lock.lock()
        Self.recordedRequests.append(recorded)
        let currentHandler = Self.handler
        Self.lock.unlock()

        guard let currentHandler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }

        do {
            let (response, data) = try currentHandler(recorded)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeTokenProvider(
    validToken: @escaping @Sendable () async throws -> String,
    forceRefresh: @escaping @Sendable () async throws -> String
) -> SpotifyTokenProvider {
    SpotifyTokenProvider(
        validToken: validToken,
        forceRefresh: { _ in try await forceRefresh() }
    )
}

private func mockResponse(
    url: URL = URL(string: "https://api.spotify.com/v1/me/playlists")!,
    status: Int,
    headers: [String: String] = [:]
) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)!
}

private func makeMockSession() -> URLSession {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [MockURLProtocol.self]
    configuration.urlCache = nil
    return URLSession(configuration: configuration)
}

@Suite(.serialized) struct SpotifyWebAPIClientRetryTests {
    @Test func defaultSessionConfigurationDisablesResponseCaching() {
        let config = SpotifyWebAPIClient.defaultSessionConfiguration()
        #expect(config.urlCache == nil)
        #expect(config.requestCachePolicy == .reloadIgnoringLocalCacheData)
    }

    @Test func albumQueueAndRecentURLs() {
        typealias API = SpotifyWebAPIClient
        #expect(API.albumTracksURL(albumID: "a", offset: 75)?.absoluteString ==
                "https://api.spotify.com/v1/albums/a/tracks?limit=50&offset=75")
        let queue = "https://api.spotify.com/v1/me/player/queue"
        #expect(API.queueURL()?.absoluteString == queue)
        #expect(API.addToQueueURL(uri: "spotify:track:t", deviceID: nil)?.absoluteString ==
                queue + "?uri=spotify:track:t")
        #expect(API.addToQueueURL(uri: "spotify:track:t", deviceID: "d&1")?.absoluteString ==
                queue + "?uri=spotify:track:t&device_id=d%261")
        #expect(API.recentlyPlayedURL()?.absoluteString ==
                "https://api.spotify.com/v1/me/player/recently-played?limit=50")
        #expect(API.recentlyPlayedURL(limit: 12)?.query == "limit=12")
    }

    @Test func albumQueueAndHistoryRequests() async throws {
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let tokens = makeTokenProvider(validToken: { "test" }, forceRefresh: { throw URLError(.badServerResponse) })
        let base = URL(string: "https://example.org")!
        let client = SpotifyWebAPIClient(tokens: tokens, session: session, baseURL: base)
        MockURLProtocol.reset { request in
            guard let url = request.url, url.host == base.host else { throw URLError(.badURL) }
            let body: String
            switch (request.httpMethod, url.path, url.query) {
            case ("GET", "/v1/albums/a/tracks", "limit=50&offset=50"):
                body = #"{"items":[{"uri":"spotify:track:t","name":"Title"}],"total":51}"#
            case ("GET", "/v1/me/player/queue", nil):
                body = #"{"queue":[null,{"uri":"spotify:track:q","name":"Next"}]}"#
            case ("POST", "/v1/me/player/queue", "uri=spotify:track:t&device_id=d"),
                 ("POST", "/v1/me/player/queue", "uri=spotify:track:t"):
                return (mockResponse(url: url, status: 204), Data())
            case ("GET", "/v1/me/player/recently-played", "limit=50"),
                 ("GET", "/v1/me/player/recently-played", "limit=7"):
                body = #"{"items":[{"track":{"uri":"spotify:track:r","name":"Recent"}}]}"#
            default:
                throw URLError(.unsupportedURL)
            }
            return (mockResponse(url: url, status: 200), Data(body.utf8))
        }
        defer { MockURLProtocol.reset() }

        let album = try await client.albumTracks(albumID: "a", offset: 50)
        #expect(album.itemList.first?.name == "Title")
        #expect(album.total == 51)
        let queue = try await client.queue()
        #expect(queue.queue.map(\.name) == ["Next"])
        try await client.addToQueue(uri: "spotify:track:t", deviceID: "d")
        try await client.addToQueue(uri: "spotify:track:t")
        let history = try await client.recentlyPlayed()
        #expect(history.itemList.first?.track?.name == "Recent")
        _ = try await client.recentlyPlayed(limit: 7)
        #expect(MockURLProtocol.requests.suffix(4).map { $0.url?.query } ==
                ["uri=spotify:track:t&device_id=d", "uri=spotify:track:t", "limit=50", "limit=7"])
    }

    @Test func unauthorized401ForcesRefreshAndRetriesOnceWithNewBearerToken() async throws {
        let refreshCalls = TokenCounter()
        let validCalls = TokenCounter()
        let tokens = makeTokenProvider(
            validToken: {
                validCalls.increment()
                return "old-token"
            },
            forceRefresh: {
                refreshCalls.increment()
                return "new-token"
            }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { request in
            if request.value(forHTTPHeaderField: "Authorization") == "Bearer old-token" {
                return (mockResponse(status: 401), Data("{\"error\":{\"status\":401}}".utf8))
            }
            let body = """
            {"items":[{"id":"p1","name":"Mix"}],"next":null,"total":1}
            """
            return (mockResponse(status: 200), Data(body.utf8))
        }
        defer { MockURLProtocol.reset() }

        let page = try await client.playlists()

        #expect(page.itemList.count == 1)
        #expect(page.itemList.first?.id == "p1")
        #expect(validCalls.count == 1)
        #expect(refreshCalls.count == 1)

        let requests = MockURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer old-token")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer new-token")
        #expect(requests[0].url?.path == "/v1/me/playlists")
        #expect(requests[1].url?.path == "/v1/me/playlists")
    }

    @Test func repeated401AfterRefreshThrowsUnauthorizedWithoutInfiniteLoop() async throws {
        let refreshCalls = TokenCounter()
        let tokens = makeTokenProvider(
            validToken: { "old-token" },
            forceRefresh: {
                refreshCalls.increment()
                return "new-token"
            }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { _ in
            (mockResponse(status: 401), Data("unauthorized".utf8))
        }
        defer { MockURLProtocol.reset() }

        do {
            _ = try await client.playlists()
            Issue.record("Expected unauthorized error")
        } catch let error as SpotifyAPIError {
            #expect(error == .unauthorized)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(refreshCalls.count == 1)
        let requests = MockURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer old-token")
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == "Bearer new-token")
    }

    @Test func rateLimited429WithZeroRetryAfterRetriesAndSucceeds() async throws {
        let attempts = TokenCounter()
        let validCalls = TokenCounter()
        let refreshCalls = TokenCounter()
        let tokens = makeTokenProvider(
            validToken: {
                validCalls.increment()
                return "token"
            },
            forceRefresh: {
                refreshCalls.increment()
                return "refreshed-token"
            }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { _ in
            if attempts.increment() == 1 {
                return (
                    mockResponse(status: 429, headers: ["Retry-After": "0"]),
                    Data("rate limited".utf8)
                )
            }
            return (mockResponse(status: 200), Data("[true]".utf8))
        }
        defer { MockURLProtocol.reset() }

        let liked = try await client.trackIsLiked(trackID: "track-1")

        #expect(liked)
        #expect(attempts.count == 2)
        #expect(validCalls.count == 1)
        #expect(refreshCalls.count == 0)
        let requests = MockURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[1].url?.path == "/v1/me/library/contains")
        #expect(requests[1].url?.query == "uris=spotify:track:track-1")
    }

    @Test func rateLimited429WithLongRetryAfterFailsFast() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)
        client.resetRateLimitGate()
        defer { client.resetRateLimitGate() }

        MockURLProtocol.reset { _ in
            (
                mockResponse(status: 429, headers: ["Retry-After": "60"]),
                Data("rate limited".utf8)
            )
        }
        defer { MockURLProtocol.reset() }

        do {
            _ = try await client.playlists()
            Issue.record("Expected rateLimited error")
        } catch let error as SpotifyAPIError {
            #expect(error == .rateLimited)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(MockURLProtocol.requests.count == 1)
    }

    @Test func quotaExceeded429ThrowsImmediatelyWithoutRetrying() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)
        client.resetRateLimitGate()
        defer { client.resetRateLimitGate() }

        MockURLProtocol.reset { request in
            let url = request.url!
            let body = #"{"error":{"status":429,"reason":"QUOTA_EXCEEDED","message":"API requests exceeded quota"}}"#
            return (
                mockResponse(url: url, status: 429, headers: ["Retry-After": "0"]),
                Data(body.utf8)
            )
        }
        defer { MockURLProtocol.reset() }

        do {
            _ = try await client.search(query: "quota")
            Issue.record("Expected quotaExceeded error")
        } catch let error as SpotifyAPIError {
            #expect(error == .quotaExceeded)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(MockURLProtocol.requests.count == 1)
        #expect(client.activeRateLimitRemainingSeconds == 0)
    }

    @Test func quotaExceededDetectionReadsNestedAndTopLevelReasons() {
        #expect(SpotifyAPIError.isQuotaExceeded(
            body: #"{"error":{"status":429,"reason":"QUOTA_EXCEEDED"}}"#
        ))
        #expect(SpotifyAPIError.isQuotaExceeded(
            body: #"{"reason":"QUOTA_EXCEEDED"}"#
        ))
        #expect(!SpotifyAPIError.isQuotaExceeded(
            body: #"{"error":{"status":429,"reason":"RATE_LIMITED"}}"#
        ))
        #expect(!SpotifyAPIError.isQuotaExceeded(body: "rate limited"))
        #expect(!SpotifyAPIError.isQuotaExceeded(body: ""))
    }

    @Test func rateLimitGateFailsFastAcrossEndpointsUntilResetAndIsolatesClients() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)
        let otherClient = SpotifyWebAPIClient(tokens: tokens, session: session)
        client.resetRateLimitGate()
        defer { client.resetRateLimitGate() }

        MockURLProtocol.reset { request in
            let url = request.url!
            return (
                mockResponse(url: url, status: 429, headers: ["Retry-After": "60"]),
                Data("rate limited".utf8)
            )
        }
        defer { MockURLProtocol.reset() }

        do {
            _ = try await client.playlists()
            Issue.record("Expected rateLimited error")
        } catch let error as SpotifyAPIError {
            #expect(error == .rateLimited)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }

        #expect(MockURLProtocol.requests.count == 1)
        #expect(client.activeRateLimitRemainingSeconds > 0)
        #expect(otherClient.activeRateLimitRemainingSeconds == 0)

        // Subsequent calls on the same client must fail fast without hitting the network.
        do {
            _ = try await client.devices()
            Issue.record("Expected rateLimited error from active gate")
        } catch let error as SpotifyAPIError {
            #expect(error == .rateLimited)
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
        #expect(MockURLProtocol.requests.count == 1)

        client.resetRateLimitGate()
        #expect(client.activeRateLimitRemainingSeconds == 0)

        MockURLProtocol.reset { request in
            let url = request.url!
            return (
                mockResponse(url: url, status: 200),
                Data(#"{"devices":[]}"#.utf8)
            )
        }
        let devices = try await client.devices()
        #expect(devices.isEmpty)
        #expect(MockURLProtocol.requests.count == 1)
    }

    @Test func playlistTracksUsesItemsFirstAndFallsBackToTracksOn404() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { request in
            if request.url?.path.hasSuffix("/items") == true {
                return (mockResponse(status: 404), Data("not found".utf8))
            }
            let body = """
            {"items":[{"track":{"id":"t1","uri":"spotify:track:t1","name":"Legacy Track","duration_ms":120000}}],"next":null}
            """
            return (mockResponse(status: 200), Data(body.utf8))
        }
        defer { MockURLProtocol.reset() }

        let page = try await client.playlistTracks(playlistID: "pl1")
        #expect(page.itemList.first?.track?.name == "Legacy Track")
        #expect(MockURLProtocol.requests.count == 2)
        #expect(MockURLProtocol.requests[0].url?.path == "/v1/playlists/pl1/items")
        #expect(MockURLProtocol.requests[1].url?.path == "/v1/playlists/pl1/tracks")
    }

    @Test func likeAndUnlikeUsePutAndDeleteWithURIsQuery() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { _ in
            (mockResponse(status: 200), Data())
        }
        defer { MockURLProtocol.reset() }

        try await client.likeTrack(trackID: "t2")
        try await client.unlikeTrack(trackID: "t2")

        let requests = MockURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[0].httpMethod == "PUT")
        #expect(requests[1].httpMethod == "DELETE")
        for request in requests {
            #expect(request.url?.path == "/v1/me/library")
            #expect(request.url?.query == "uris=spotify:track:t2")
            #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")
        }
    }

    @Test func playSendsDeviceIDAndJSONBody() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { _ in
            (mockResponse(status: 200), Data())
        }
        defer { MockURLProtocol.reset() }

        try await client.play(
            deviceID: "device-1",
            contextURI: "spotify:playlist:p1",
            offsetURI: "spotify:track:t3"
        )

        let requests = MockURLProtocol.requests
        #expect(requests.count == 1)
        let request = try #require(requests.first)
        #expect(request.httpMethod == "PUT")
        #expect(request.url?.path == "/v1/me/player/play")
        #expect(request.url?.query == "device_id=device-1")
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer token")

        let body = try #require(request.httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect((json["context_uri"] as? String) == "spotify:playlist:p1")
        #expect(((json["offset"] as? [String: Any])?["uri"] as? String) == "spotify:track:t3")
        #expect(json["uris"] == nil)
    }

    @Test func artistTopTracksFallsBackToSearchOn403() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { request in
            let url = request.url!
            if url.path.hasSuffix("/top-tracks") {
                return (mockResponse(url: url, status: 403), Data(#"{"error":{"status":403}}"#.utf8))
            }
            let body = """
            {"tracks":{"items":[{"id":"t1","uri":"spotify:track:t1","name":"Fallback Track","duration_ms":123000}]}}
            """
            return (mockResponse(url: url, status: 200), Data(body.utf8))
        }
        defer { MockURLProtocol.reset() }

        let tracks = try await client.artistTopTracks(artistID: "artist-1", artistName: "Daft Punk")
        #expect(tracks.map(\.uri) == ["spotify:track:t1"])

        let requests = MockURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[0].url?.path == "/v1/artists/artist-1/top-tracks")
        #expect(requests[1].url?.path == "/v1/search")
        let components = try #require(requests[1].url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["q"] == "artist:\"Daft Punk\"")
        #expect(items["limit"] == "10")
    }

    @Test func searchDecodesAndUsesTrackAlbumArtistPlaylistTypes() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { _ in
            let body = """
            {"tracks":{"items":[{"id":"s1","uri":"spotify:track:s1","name":"Found","duration_ms":1000}]},
             "playlists":{"items":[{"id":"p1","uri":"spotify:playlist:p1","name":"Found Mix"}]}}
            """
            return (mockResponse(status: 200), Data(body.utf8))
        }
        defer { MockURLProtocol.reset() }

        let result = try await client.search(query: "found song")
        #expect(result.trackItems.first?.name == "Found")
        #expect(result.albumItems.isEmpty)
        #expect(result.artistItems.isEmpty)
        #expect(result.playlistItems.map(\.name) == ["Found Mix"])

        let request = try #require(MockURLProtocol.requests.first)
        let components = try #require(request.url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false) })
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(items["q"] == "found song")
        #expect(items["best_match"] == "true")
        #expect(items["type"] == "track,album,artist,playlist")
        #expect(items["limit"] == "10")
    }

    @Test func devicesAndTransferPlaybackRoundTrip() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { request in
            let url = request.url!
            switch (request.httpMethod, url.path) {
            case ("GET", "/v1/me/player/devices"):
                let body = """
                {"devices":[{"id":"d1","is_active":true,"name":"Desk","type":"Computer"}]}
                """
                return (mockResponse(url: url, status: 200), Data(body.utf8))
            case ("PUT", "/v1/me/player"):
                return (mockResponse(url: url, status: 204), Data())
            default:
                throw URLError(.unsupportedURL)
            }
        }
        defer { MockURLProtocol.reset() }

        let devices = try await client.devices()
        #expect(devices.map(\.name) == ["Desk"])
        #expect(devices.first?.isActive == true)

        try await client.transferPlayback(deviceID: "d1", play: true)

        let requests = MockURLProtocol.requests
        #expect(requests.count == 2)
        #expect(requests[0].httpMethod == "GET")
        #expect(requests[0].url?.path == "/v1/me/player/devices")
        #expect(requests[1].httpMethod == "PUT")
        #expect(requests[1].url?.path == "/v1/me/player")
        #expect(requests[1].value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try #require(requests[1].httpBody)
        let json = try #require(JSONSerialization.jsonObject(with: body) as? [String: Any])
        #expect(json["device_ids"] as? [String] == ["d1"])
        #expect(json["play"] as? Bool == true)
    }

    @Test func artistAlbumsURLSupportsOffsetPagination() throws {
        let url = try #require(SpotifyWebAPIClient.artistAlbumsURL(artistID: "ar1", offset: 20))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = Dictionary(uniqueKeysWithValues: (components.queryItems ?? []).map { ($0.name, $0.value ?? "") })
        #expect(components.path == "/v1/artists/ar1/albums")
        #expect(items["include_groups"] == "album,single")
        #expect(items["limit"] == "10")
        #expect(items["offset"] == "20")
    }

    @Test func spotifyErrorDescriptionPrefersJSONErrorMessage() {
        let notFound = SpotifyAPIError.httpError(
            status: 404,
            body: #"{"error":{"status":404,"message":"No active device found"}}"#
        )
        #expect(notFound.localizedDescription ==
                "Spotify request failed (HTTP 404): No active device found")
        #expect(!notFound.localizedDescription.contains("{"))

        let forbidden = SpotifyAPIError.httpError(
            status: 403,
            body: #"{"error":{"status":403,"message":"Player command failed: Premium required"}}"#
        )
        #expect(forbidden.localizedDescription ==
                "Spotify rejected this request (HTTP 403). Playback requires Spotify Premium, or this action is not permitted. Player command failed: Premium required")
        #expect(!forbidden.localizedDescription.contains("{"))

        let blankMessage = SpotifyAPIError.httpError(
            status: 400,
            body: #"{"error":{"status":400,"message":"   "}}"#
        )
        #expect(blankMessage.localizedDescription ==
                #"Spotify request failed (HTTP 400): {"error":{"status":400,"message":"   "}}"#)
    }

    @Test func spotifyErrorDescriptionFallsBackToTrimmedBodyForNonJSON() {
        let plain = SpotifyAPIError.httpError(status: 500, body: "  gateway timeout \n")
        #expect(plain.localizedDescription == "Spotify request failed (HTTP 500): gateway timeout")

        let jsonWithoutMessage = SpotifyAPIError.httpError(
            status: 502,
            body: #"{"error":"bad_gateway"}"#
        )
        #expect(jsonWithoutMessage.localizedDescription ==
                #"Spotify request failed (HTTP 502): {"error":"bad_gateway"}"#)

        let empty = SpotifyAPIError.httpError(status: 503, body: "   \n")
        #expect(empty.localizedDescription == "Spotify request failed (HTTP 503).")
    }

    @Test func httpErrorResponseSurfacesFriendlyMessage() async throws {
        let tokens = makeTokenProvider(
            validToken: { "token" },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        defer { session.invalidateAndCancel() }
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        MockURLProtocol.reset { request in
            let url = request.url!
            return (
                mockResponse(url: url, status: 404),
                Data(#"{"error":{"status":404,"message":"No active device found"}}"#.utf8)
            )
        }
        defer { MockURLProtocol.reset() }

        do {
            try await client.addToQueue(uri: "spotify:track:t")
            Issue.record("Expected httpError")
        } catch let error as SpotifyAPIError {
            #expect(error.localizedDescription ==
                    "Spotify request failed (HTTP 404): No active device found")
        } catch {
            Issue.record("Unexpected error: \(error)")
        }
    }

    @Test func cancelledTaskThrowsBeforeTouchingURLSession() async throws {
        let tokenRequests = TokenCounter()
        let tokens = makeTokenProvider(
            validToken: {
                tokenRequests.increment()
                return "token"
            },
            forceRefresh: { "token" }
        )
        let session = makeMockSession()
        // Invalidate immediately: if execute() forgets Task.checkCancellation(),
        // URLSession.data(for:) throws an uncaught NSGenericException.
        session.invalidateAndCancel()
        let client = SpotifyWebAPIClient(tokens: tokens, session: session)

        let task = Task<Bool, Never> {
            withUnsafeCurrentTask { $0?.cancel() }
            do {
                _ = try await client.albumTracks(albumID: "alb1", offset: 0)
                return false
            } catch is CancellationError {
                return true
            } catch {
                return false
            }
        }
        let threwCancellation = await task.value
        #expect(threwCancellation)
        #expect(tokenRequests.count == 0)
    }
}
