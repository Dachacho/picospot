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
