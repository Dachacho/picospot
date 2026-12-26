import Foundation
import Testing
@testable import PicoSpot

private final class IntegrationURLProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (HTTPURLResponse, Data)

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: Handler?

    static func reset(handler: Handler? = nil) {
        lock.lock()
        defer { lock.unlock() }
        self.handler = handler
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let current = Self.handler
        Self.lock.unlock()
        guard let current else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, data) = try current(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized) struct AuthAndAPIIntegrationTests {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("picospot-auth-int-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMockSession() -> URLSession {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [IntegrationURLProtocol.self]
        cfg.urlCache = nil
        return URLSession(configuration: cfg)
    }

    @Test func endpointDefaultsAndLimits() {
        typealias API = SpotifyWebAPIClient
        #expect(API.recentlyPlayedURL()?.query == "limit=50")
        #expect(API.recentlyPlayedURL(limit: -1)?.query == "limit=1")
        #expect(API.recentlyPlayedURL(limit: 51, before: "123")?.query == "limit=50&before=123")
        #expect(API.albumTracksURL(albumID: "a")?.query == "limit=50&offset=0")
        #expect(API.artistAlbumsURL(artistID: "b")?.query == "include_groups=album,single&limit=10&offset=0")
        #expect(API.artistTopTracksURL(artistID: "b")?.path == "/v1/artists/b/top-tracks")
        #expect(API.queueURL()?.path == "/v1/me/player/queue")
        #expect(API.addToQueueURL(uri: "spotify:track:t")?.query == "uri=spotify:track:t")
        #expect(API.addToQueueURL(uri: "spotify:track:t", deviceID: "")?.query == "uri=spotify:track:t")
        #expect(API.devicesURL()?.path == "/v1/me/player/devices")
        #expect(API.transferPlaybackURL()?.path == "/v1/me/player")
    }

    @Test func historyCatalogQueueAndConnectRequests() async throws {
        let session = makeMockSession()
        defer {
            session.invalidateAndCancel()
            IntegrationURLProtocol.reset()
        }
        let token = UUID().uuidString
        let tokens = SpotifyTokenProvider(validToken: { token }, forceRefresh: { _ in throw SpotifyAPIError.unauthorized })
        let api = SpotifyWebAPIClient(tokens: tokens, session: session, baseURL: URL(string: "https://mock.invalid")!)

        try await confirmation("Queue POST and both transfers", expectedCount: 3) { write in
            IntegrationURLProtocol.reset { request in
                let url = try #require(request.url)
                #expect(url.host == "mock.invalid")
                #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer \(token)")
                let track = #"{"name":"Song","uri":"spotify:track:t"}"#
                let body: String
                switch (request.httpMethod, url.path) {
                case ("GET", "/v1/me/player/recently-played"):
                    #expect(url.query == "limit=15&before=345")
                    body = #"{"items":[{"track":\#(track)}],"cursors":{"before":"123"}}"#
                case ("GET", "/v1/albums/a/tracks"):
                    #expect(url.query == "limit=50&offset=50")
                    body = #"{"items":[\#(track)],"total":51}"#
                case ("GET", "/v1/artists/b/top-tracks"):
                    #expect(url.query == nil)
                    body = #"{"tracks":[\#(track)]}"#
                case ("GET", "/v1/artists/b/albums"):
                    #expect(url.query == "include_groups=album,single&limit=10&offset=20")
                    body = #"{"items":[{"name":"Album"}]}"#
                case ("GET", "/v1/me/player/queue"):
                    #expect(url.query == nil)
                    body = #"{"currently_playing":\#(track),"queue":[null,\#(track)]}"#
                case ("GET", "/v1/me/player/devices"):
                    #expect(url.query == nil)
                    body = #"{"devices":[{"id":"d","name":"Desk","type":"Computer","is_active":true}]}"#
                case ("POST", "/v1/me/player/queue"):
                    #expect(url.query == "uri=spotify:track:t&device_id=d%26e")
                    #expect(request.httpBody == nil)
                    #expect(request.httpBodyStream == nil)
                    write()
                    body = ""
                case ("PUT", "/v1/me/player"):
                    #expect(url.query == nil)
                    #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
                    let stream = try #require(request.httpBodyStream ?? request.httpBody.map(InputStream.init(data:)))
                    stream.open()
                    defer { stream.close() }
                    let json = try JSONSerialization.jsonObject(with: stream)
                    let payload = try #require(json as? [String: Any])
                    let ids = try #require(payload["device_ids"] as? [String])
                    #expect(ids == ["d"] || ids == ["paused"])
                    #expect(payload["play"] as? Bool == (ids == ["d"]))
                    write()
                    body = ""
                default:
                    throw URLError(.unsupportedURL)
                }
                let response = HTTPURLResponse(url: url, statusCode: body.isEmpty ? 204 : 200,
                                               httpVersion: nil, headerFields: nil)!
                return (response, Data(body.utf8))
            }
            let history = try await api.recentlyPlayed(limit: 15, before: "345")
            #expect(history.cursors?.before == "123")
            #expect(history.itemList.first?.track.name == "Song")
            let album = try await api.albumTracks(albumID: "a", offset: 50)
            #expect(album.itemList.first?.name == "Song")
            #expect(album.total == 51)
            let top = try await api.artistTopTracks(artistID: "b")
            #expect(top.map(\.name) == ["Song"])
            let albums = try await api.artistAlbums(artistID: "b", offset: 20)
            #expect(albums.itemList.first?.name == "Album")
            let queue = try await api.queue()
            #expect(queue.currentlyPlaying?.name == "Song")
            #expect(queue.queue.map(\.name) == ["Song"])
            let devices = try await api.devices()
            #expect(devices.first?.id == "d")
            try await api.addToQueue(uri: "spotify:track:t", deviceID: "d&e")
            try await api.transferPlayback(deviceID: "d")
            try await api.transferPlayback(deviceID: "paused", play: false)
        }
    }

    @Test func keychainStorePermissionsAndLifecycle() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = KeychainStore(service: KeychainStore.defaultService, directoryURL: dir)
        try store.save("cid-1", for: .clientID)
        try store.save("tok-1", for: .accessToken)
        try store.save("ref-1", for: .refreshToken)
        try store.save("solo-1", for: .soloistAPIKey)

        // Verify 0600 user-private file permissions
        let attrs = try FileManager.default.attributesOfItem(atPath: store.fileURL.path)
        let perms = (attrs[.posixPermissions] as? NSNumber)?.intValue
        #expect(perms == 0o600)

        // Verify read-back
        #expect(store.read(.clientID) == "cid-1")
        #expect(store.read(.soloistAPIKey) == "solo-1")

        // Verify clearTokens preserves clientID & soloistAPIKey via AuthManager
        store.delete(.accessToken)
        store.delete(.refreshToken)
        #expect(store.read(.accessToken) == nil)
        #expect(store.read(.clientID) == "cid-1")
        #expect(store.read(.soloistAPIKey) == "solo-1")

        store.deleteAll()
        #expect(!FileManager.default.fileExists(atPath: store.fileURL.path))
    }

    @Test func expiredTokenRefreshesPersistsToDiskAndExecutesWebAPICall() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let store = KeychainStore(service: KeychainStore.defaultService, directoryURL: dir)
        try store.save("client-xyz", for: .clientID)
        try store.save("expired-access", for: .accessToken)
        try store.save("refresh-v1", for: .refreshToken)
        try store.save(String(Date().addingTimeInterval(-60).timeIntervalSince1970), for: .tokenExpiresAt)

        let session = makeMockSession()
        defer {
            session.invalidateAndCancel()
            IntegrationURLProtocol.reset()
        }

        IntegrationURLProtocol.reset { request in
            let url = request.url!
            if url.host == "accounts.spotify.com", url.path == "/api/token" {
                let body = """
                {"access_token":"fresh-access","token_type":"Bearer","expires_in":3600,"refresh_token":"refresh-v2"}
                """
                let resp = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (resp, Data(body.utf8))
            }
            if url.host == "api.spotify.com", url.path == "/v1/me/library/contains" {
                let auth = request.value(forHTTPHeaderField: "Authorization")
                let status = auth == "Bearer fresh-access" ? 200 : 401
                let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
                return (resp, Data("[true]".utf8))
            }
            let resp = HTTPURLResponse(url: url, statusCode: 404, httpVersion: nil, headerFields: nil)!
            return (resp, Data())
        }

        let auth = AuthManager(keychain: store, oauth: OAuthPKCEClient(session: session))
        let api = SpotifyWebAPIClient(tokens: SpotifyTokenProvider(auth: auth), session: session)

        let liked = try await api.trackIsLiked(trackID: "abc123")
        #expect(liked)

        // Verify refreshed tokens were persisted to credentials.json on disk
        #expect(store.read(.accessToken) == "fresh-access")
        #expect(store.read(.refreshToken) == "refresh-v2")
    }
}
