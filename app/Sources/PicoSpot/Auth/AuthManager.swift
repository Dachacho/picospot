import Foundation

/// Owns credential-store-backed Spotify tokens and serialises token refreshes.
///
/// PicoSpot maintains two independent OAuth PKCE token pairs:
/// 1. **Web API tokens** (user's BYO Spotify Developer Client ID) — used for
///    playlists, liked songs, search, and playback metadata without hitting
///    shared Client ID rate limits.
/// 2. **Streaming tokens** (`librespot`'s Client ID, `streaming` scope) — used
///    exclusively by the embedded `librespot` audio / Spotify Connect engine,
///    since Spotify's `login5` rejects third-party Developer Client ID tokens
///    with `INVALID_CREDENTIALS`.
actor AuthManager {
    private let keychain: KeychainStore
    private let oauth: OAuthPKCEClient

    private var clientID: String?
    private var accessToken: String?
    private var refreshToken: String?
    private var expiresAt: Date?

    private var streamingAccessToken: String?
    private var streamingRefreshToken: String?
    private var streamingExpiresAt: Date?

    init(keychain: KeychainStore = KeychainStore(),
         oauth: OAuthPKCEClient = OAuthPKCEClient()) {
        self.keychain = keychain
        self.oauth = oauth

        self.clientID = keychain.read(.clientID)
        self.accessToken = keychain.read(.accessToken)
        self.refreshToken = keychain.read(.refreshToken)
        if let rawExpiry = keychain.read(.tokenExpiresAt), let seconds = Double(rawExpiry) {
            self.expiresAt = Date(timeIntervalSince1970: seconds)
        }

        self.streamingAccessToken = keychain.read(.streamingAccessToken)
        self.streamingRefreshToken = keychain.read(.streamingRefreshToken)
        if let rawExpiry = keychain.read(.streamingTokenExpiresAt), let seconds = Double(rawExpiry) {
            self.streamingExpiresAt = Date(timeIntervalSince1970: seconds)
        }
    }

    func hasCredentials() -> Bool {
        guard let clientID, !clientID.isEmpty,
              let refreshToken, !refreshToken.isEmpty else {
            return false
        }
        return true
    }

    func hasStreamingCredentials() -> Bool {
        guard let streamingRefreshToken, !streamingRefreshToken.isEmpty else {
            return false
        }
        return true
    }

    func storedClientID() -> String? {
        clientID
    }

    /// Runs the Web API OAuth PKCE flow with the user's BYO Client ID, followed
    /// by the `librespot` streaming OAuth PKCE flow, returning the streaming
    /// access token for the embedded audio engine.
    func signIn(clientID: String) async throws -> String {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw OAuthError.notAuthenticated
        }
        let webResponse = try await oauth.authenticate(clientID: trimmed, scopes: OAuthPKCEClient.scopes)
        try persistWebAPI(clientID: trimmed, response: webResponse, fallbackRefreshToken: nil)

        // Brief pause so the loopback port finishes releasing between the two redirects.
        try? await Task.sleep(for: .milliseconds(150))
        return try await signInStreaming()
    }

    /// Authorizes only the embedded `librespot` streaming session.
    func signInStreaming() async throws -> String {
        let streamResponse = try await oauth.authenticate(
            clientID: OAuthPKCEClient.defaultClientID,
            scopes: OAuthPKCEClient.streamingScopes
        )
        try persistStreaming(response: streamResponse, fallbackRefreshToken: nil)
        return streamResponse.accessToken
    }

    /// Returns a valid Web API access token, refreshing automatically when
    /// within 120 seconds of expiry or missing.
    func validAccessToken() async throws -> String {
        if let accessToken, !accessToken.isEmpty,
           !OAuthPKCEClient.needsRefresh(expiresAt: expiresAt) {
            return accessToken
        }
        return try await forceRefreshAccessToken()
    }

    /// Forces a Web API token refresh (used after HTTP 401 from the Web API).
    func forceRefreshAccessToken(staleToken: String? = nil) async throws -> String {
        if let staleToken,
           let accessToken,
           accessToken != staleToken,
           !OAuthPKCEClient.needsRefresh(expiresAt: expiresAt) {
            return accessToken
        }
        guard let clientID, !clientID.isEmpty,
              let refreshToken, !refreshToken.isEmpty else {
            throw OAuthError.notAuthenticated
        }
        let response = try await oauth.refresh(clientID: clientID, refreshToken: refreshToken)
        try persistWebAPI(clientID: clientID, response: response, fallbackRefreshToken: refreshToken)
        return response.accessToken
    }

    /// Returns a valid `librespot` streaming access token, refreshing when needed.
    func validStreamingAccessToken() async throws -> String {
        if let streamingAccessToken, !streamingAccessToken.isEmpty,
           !OAuthPKCEClient.needsRefresh(expiresAt: streamingExpiresAt) {
            return streamingAccessToken
        }
        return try await forceRefreshStreamingAccessToken()
    }

    /// Forces a `librespot` streaming token refresh.
    func forceRefreshStreamingAccessToken() async throws -> String {
        guard let streamingRefreshToken, !streamingRefreshToken.isEmpty else {
            throw OAuthError.notAuthenticated
        }
        let response = try await oauth.refresh(
            clientID: OAuthPKCEClient.defaultClientID,
            refreshToken: streamingRefreshToken
        )
        try persistStreaming(response: response, fallbackRefreshToken: streamingRefreshToken)
        return response.accessToken
    }

    /// Clears OAuth tokens while preserving the BYO Client ID for re-sign-in.
    func clearTokens() {
        keychain.delete(.accessToken)
        keychain.delete(.refreshToken)
        keychain.delete(.tokenExpiresAt)
        keychain.delete(.streamingAccessToken)
        keychain.delete(.streamingRefreshToken)
        keychain.delete(.streamingTokenExpiresAt)
        accessToken = nil
        refreshToken = nil
        expiresAt = nil
        streamingAccessToken = nil
        streamingRefreshToken = nil
        streamingExpiresAt = nil
    }

    func signOut() {
        keychain.deleteAll()
        clientID = nil
        accessToken = nil
        refreshToken = nil
        expiresAt = nil
        streamingAccessToken = nil
        streamingRefreshToken = nil
        streamingExpiresAt = nil
    }

    private func persistWebAPI(clientID: String,
                               response: OAuthTokenResponse,
                               fallbackRefreshToken: String?) throws {
        let newRefresh = response.refreshToken ?? fallbackRefreshToken
        let expiry = Date().addingTimeInterval(TimeInterval(response.expiresIn))

        try keychain.save(clientID, for: .clientID)
        try keychain.save(response.accessToken, for: .accessToken)
        if let newRefresh {
            try keychain.save(newRefresh, for: .refreshToken)
        }
        try keychain.save(String(expiry.timeIntervalSince1970), for: .tokenExpiresAt)

        self.clientID = clientID
        self.accessToken = response.accessToken
        if let newRefresh {
            self.refreshToken = newRefresh
        }
        self.expiresAt = expiry
    }

    private func persistStreaming(response: OAuthTokenResponse,
                                  fallbackRefreshToken: String?) throws {
        let newRefresh = response.refreshToken ?? fallbackRefreshToken
        let expiry = Date().addingTimeInterval(TimeInterval(response.expiresIn))

        try keychain.save(response.accessToken, for: .streamingAccessToken)
        if let newRefresh {
            try keychain.save(newRefresh, for: .streamingRefreshToken)
        }
        try keychain.save(String(expiry.timeIntervalSince1970), for: .streamingTokenExpiresAt)

        self.streamingAccessToken = response.accessToken
        if let newRefresh {
            self.streamingRefreshToken = newRefresh
        }
        self.streamingExpiresAt = expiry
    }
}
