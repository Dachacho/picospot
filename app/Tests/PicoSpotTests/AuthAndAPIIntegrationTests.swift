import Darwin
import Foundation
import Network
import Testing
@testable import PicoSpot

private actor CallbackCounter {
    private var count = 0

    func increment() {
        count += 1
    }

    func value() -> Int {
        count
    }
}

private struct SocketTestError: Error, CustomStringConvertible {
    let description: String
}

private func tcpPost(port: UInt16, chunks: [String], pauseMilliseconds: UInt32 = 50) throws -> String {
    let fd = socket(AF_INET, SOCK_STREAM, 0)
    guard fd >= 0 else {
        throw SocketTestError(description: "socket failed: errno \(errno)")
    }
    defer { Darwin.close(fd) }

    var yes: Int32 = 1
    _ = setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))

    var timeout = timeval(tv_sec: 5, tv_usec: 0)
    _ = setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))

    var addr = sockaddr_in()
    addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
    addr.sin_family = sa_family_t(AF_INET)
    addr.sin_port = port.bigEndian
    addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))

    let connectResult = withUnsafePointer(to: &addr) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPointer in
            connect(fd, sockaddrPointer, socklen_t(MemoryLayout<sockaddr_in>.size))
        }
    }
    guard connectResult == 0 else {
        throw SocketTestError(description: "connect failed: errno \(errno)")
    }

    for (index, chunk) in chunks.enumerated() {
        let bytes = Array(chunk.utf8)
        var sent = 0
        while sent < bytes.count {
            let written = bytes.withUnsafeBytes { rawBuffer -> Int in
                guard let base = rawBuffer.baseAddress else { return 0 }
                return Darwin.send(fd, base.advanced(by: sent), bytes.count - sent, 0)
            }
            guard written > 0 else {
                throw SocketTestError(description: "send failed: errno \(errno)")
            }
            sent += written
        }
        if index < chunks.count - 1 && pauseMilliseconds > 0 {
            usleep(pauseMilliseconds * 1000)
        }
    }

    var response = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while true {
        let count = recv(fd, &buffer, buffer.count, 0)
        if count > 0 {
            response.append(contentsOf: buffer[0..<count])
        } else if count == 0 {
            break
        } else if errno == EINTR {
            continue
        } else {
            break
        }
    }
    return String(data: response, encoding: .utf8) ?? ""
}

private func startTestCallbackServer(
    expectedState: String
) async throws -> (LoopbackCallbackServer, UInt16) {
    var lastError: Error?
    for _ in 0..<10 {
        let port = UInt16.random(in: 20000...60000)
        guard let nwPort = NWEndpoint.Port(rawValue: port) else { continue }
        let server = LoopbackCallbackServer(port: nwPort, expectedState: expectedState)
        do {
            try await server.start()
            return (server, port)
        } catch {
            lastError = error
            server.cancel()
        }
    }
    throw lastError ?? SocketTestError(description: "could not start loopback server")
}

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
        #expect(API.currentUserURL()?.path == "/v1/me")
        #expect(API.shuffleURL(state: true)?.query == "state=true")
        #expect(API.shuffleURL(state: false, deviceID: "dev-1")?.query == "state=false&device_id=dev-1")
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

        try await confirmation("Queue POST, transfers, shuffle, and play", expectedCount: 5) { write in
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
                case ("GET", "/v1/me"):
                    #expect(url.query == nil)
                    body = #"{"id":"user_123","uri":"spotify:user:user_123"}"#
                case ("PUT", "/v1/me/player/shuffle"):
                    #expect(url.query == "state=true&device_id=d")
                    write()
                    body = ""
                case ("PUT", "/v1/me/player/play"):
                    #expect(url.query == "device_id=d")
                    let stream = try #require(request.httpBodyStream ?? request.httpBody.map(InputStream.init(data:)))
                    stream.open()
                    defer { stream.close() }
                    let json = try JSONSerialization.jsonObject(with: stream)
                    let payload = try #require(json as? [String: Any])
                    #expect(payload["context_uri"] as? String == "spotify:user:user_123:collection")
                    let offset = try #require(payload["offset"] as? [String: Any])
                    #expect(offset["position"] as? Int == 4)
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
            #expect(history.itemList.first?.track?.name == "Song")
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
            let me = try await api.currentUser()
            #expect(me.likedSongsCollectionURI == "spotify:user:user_123:collection")
            try await api.play(deviceID: "d", contextURI: me.likedSongsCollectionURI, offsetPosition: 4)
            try await api.setShuffle(true, deviceID: "d")
        }
    }

    @Test func keychainBatchSaveTightensDirectoryPermissionsAndWritesAtomically() throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dir.path)

        let store = KeychainStore(service: KeychainStore.defaultService, directoryURL: dir)
        try store.save([
            .clientID: "cid",
            .accessToken: "tok",
            .refreshToken: "ref",
            .tokenExpiresAt: "1700000000",
            .soloistAPIKey: "solo",
        ])

        let dirPerms = (try FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(dirPerms == 0o700)
        let filePerms = (try FileManager.default.attributesOfItem(atPath: store.fileURL.path)[.posixPermissions] as? NSNumber)?.intValue
        #expect(filePerms == 0o600)
        let contents = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(contents == [store.fileURL.lastPathComponent])

        #expect(store.read(.clientID) == "cid")
        #expect(store.read(.accessToken) == "tok")
        #expect(store.read(.refreshToken) == "ref")
        #expect(store.read(.tokenExpiresAt) == "1700000000")
        #expect(store.read(.soloistAPIKey) == "solo")

        try store.save([.accessToken: "tok-2", .refreshToken: "ref-2"])
        #expect(store.read(.accessToken) == "tok-2")
        #expect(store.read(.refreshToken) == "ref-2")
        #expect(store.read(.clientID) == "cid")
        #expect(store.read(.soloistAPIKey) == "solo")
    }

    @Test func signInPersistsSoloistKeyOnlyAfterOAuthSucceeds() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = KeychainStore(service: KeychainStore.defaultService, directoryURL: dir)
        try store.save("existing-solo", for: .soloistAPIKey)

        let failingOAuth = OAuthPKCEClient(authenticateOverride: { _, _ in
            throw OAuthError.authorizationDenied("access_denied")
        })
        let failingAuth = AuthManager(keychain: store, oauth: failingOAuth)
        do {
            _ = try await failingAuth.signIn(clientID: "client-1", soloistAPIKey: "new-solo")
            Issue.record("signIn should have failed")
        } catch let error as OAuthError {
            #expect(error == .authorizationDenied("access_denied"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }
        #expect(store.read(.soloistAPIKey) == "existing-solo")
        #expect(store.read(.clientID) == nil)
        let failingStoredSoloist = await failingAuth.storedSoloistAPIKey()
        #expect(failingStoredSoloist == "existing-solo")

        let succeedingOAuth = OAuthPKCEClient(authenticateOverride: { _, _ in
            OAuthTokenResponse(
                accessToken: "new-access",
                tokenType: "Bearer",
                expiresIn: 3600,
                refreshToken: "new-refresh",
                scope: nil
            )
        })
        let succeedingAuth = AuthManager(keychain: store, oauth: succeedingOAuth)
        let token = try await succeedingAuth.signIn(clientID: "client-2", soloistAPIKey: "new-solo")
        #expect(token == "new-access")
        #expect(store.read(.clientID) == "client-2")
        #expect(store.read(.accessToken) == "new-access")
        #expect(store.read(.refreshToken) == "new-refresh")
        #expect(store.read(.tokenExpiresAt) != nil)
        #expect(store.read(.soloistAPIKey) == "new-solo")
        let storedSoloist = await succeedingAuth.storedSoloistAPIKey()
        #expect(storedSoloist == "new-solo")
        let files = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        #expect(files == [store.fileURL.lastPathComponent])
    }

    @Test func revokedRefreshTokenClearsSessionAndNotifiesHandler() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = KeychainStore(service: KeychainStore.defaultService, directoryURL: dir)
        try store.save([
            .clientID: "client-1",
            .accessToken: "expired-access",
            .refreshToken: "revoked-refresh",
            .tokenExpiresAt: String(Date().addingTimeInterval(-60).timeIntervalSince1970),
            .soloistAPIKey: "solo-key",
        ])

        let oauth = OAuthPKCEClient(refreshOverride: { _, _ in
            throw OAuthError.tokenExchangeFailed(
                400,
                #"{"error":"invalid_grant","error_description":"Refresh token revoked"}"#
            )
        })
        let auth = AuthManager(keychain: store, oauth: oauth)
        let counter = CallbackCounter()
        await auth.setOnSessionExpired {
            await counter.increment()
        }

        do {
            _ = try await auth.validAccessToken()
            Issue.record("validAccessToken should fail after invalid_grant")
        } catch let error as OAuthError {
            #expect(error == .notAuthenticated)
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        #expect(store.read(.accessToken) == nil)
        #expect(store.read(.refreshToken) == nil)
        #expect(store.read(.tokenExpiresAt) == nil)
        #expect(store.read(.clientID) == "client-1")
        #expect(store.read(.soloistAPIKey) == "solo-key")
        let callbackCount = await counter.value()
        #expect(callbackCount == 1)
        let hasCredentials = await auth.hasCredentials()
        #expect(!hasCredentials)
        let storedSoloist = await auth.storedSoloistAPIKey()
        #expect(storedSoloist == "solo-key")
    }

    @Test func transientRefreshFailurePreservesTokens() async throws {
        let dir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let store = KeychainStore(service: KeychainStore.defaultService, directoryURL: dir)
        try store.save([
            .clientID: "client-1",
            .accessToken: "expired-access",
            .refreshToken: "good-refresh",
            .tokenExpiresAt: String(Date().addingTimeInterval(-60).timeIntervalSince1970),
        ])

        let oauth = OAuthPKCEClient(refreshOverride: { _, _ in
            throw OAuthError.tokenExchangeFailed(503, "Service Unavailable")
        })
        let auth = AuthManager(keychain: store, oauth: oauth)
        let counter = CallbackCounter()
        await auth.setOnSessionExpired {
            await counter.increment()
        }

        do {
            _ = try await auth.validAccessToken()
            Issue.record("validAccessToken should fail on transient server error")
        } catch let error as OAuthError {
            #expect(error == .tokenExchangeFailed(503, "Service Unavailable"))
        } catch {
            Issue.record("unexpected error: \(error)")
        }

        #expect(store.read(.refreshToken) == "good-refresh")
        #expect(store.read(.clientID) == "client-1")
        let callbackCount = await counter.value()
        #expect(callbackCount == 0)
    }

    @Test func loopbackRejectsWrongStateAndKeepsWaiting() async throws {
        let (server, port) = try await startTestCallbackServer(expectedState: "good-state")
        defer { server.cancel() }
        async let callback = server.waitForCallback(timeout: .seconds(10))

        let missingState = try tcpPost(
            port: port,
            chunks: ["GET /login?code=abc HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"]
        )
        #expect(missingState.hasPrefix("HTTP/1.1 400"))

        let wrongState = try tcpPost(
            port: port,
            chunks: ["GET /login?state=bad&code=abc HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"]
        )
        #expect(wrongState.hasPrefix("HTTP/1.1 400"))

        let valid = try tcpPost(
            port: port,
            chunks: ["GET /login?state=good-state&code=ok-code HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"]
        )
        #expect(valid.hasPrefix("HTTP/1.1 200"))

        let url = try await callback
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        let items = components.queryItems ?? []
        #expect(items.first(where: { $0.name == "state" })?.value == "good-state")
        #expect(items.first(where: { $0.name == "code" })?.value == "ok-code")
    }

    @Test func loopbackBuffersFragmentedRequestUntilRequestLineCompletes() async throws {
        let (server, port) = try await startTestCallbackServer(expectedState: "frag-state")
        defer { server.cancel() }
        async let callback = server.waitForCallback(timeout: .seconds(10))

        let response = try tcpPost(
            port: port,
            chunks: [
                "GET /login?state=frag-state&cod",
                "e=fragmented-code HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
            ],
            pauseMilliseconds: 100
        )
        #expect(response.hasPrefix("HTTP/1.1 200"))

        let url = try await callback
        #expect(url.absoluteString.contains("code=fragmented-code"))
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
