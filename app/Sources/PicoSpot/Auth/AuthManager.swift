import Foundation

/// Owns credential-store-backed Spotify Web API OAuth tokens and the
/// Spotify Soloist API key, serialising token refreshes.
actor AuthManager {
    private let keychain: KeychainStore
    private let oauth: OAuthPKCEClient

    private var clientID: String?
    private var accessToken: String?
    private var refreshToken: String?
    private var expiresAt: Date?
    private var soloistAPIKey: String?

    init(keychain: KeychainStore = KeychainStore(),
         oauth: OAuthPKCEClient = OAuthPKCEClient()) {
        self.keychain = keychain
        self.oauth = oauth

        keychain.purgeLegacyStreamingKeys()

        self.clientID = keychain.read(.clientID)
        self.accessToken = keychain.read(.accessToken)
        self.refreshToken = keychain.read(.refreshToken)
        if let rawExpiry = keychain.read(.tokenExpiresAt), let seconds = Double(rawExpiry) {
            self.expiresAt = Date(timeIntervalSince1970: seconds)
        }
        self.soloistAPIKey = keychain.read(.soloistAPIKey)
    }

    func hasCredentials() -> Bool {
        guard let clientID, !clientID.isEmpty,
              let refreshToken, !refreshToken.isEmpty else {
            return false
        }
        return true
    }

    func storedClientID() -> String? {
        clientID
    }

    func storedSoloistAPIKey() -> String? {
        soloistAPIKey
    }

    func saveSoloistAPIKey(_ key: String) throws {
        let trimmed = key.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try keychain.save(trimmed, for: .soloistAPIKey)
        self.soloistAPIKey = trimmed
    }

    func signIn(clientID: String, soloistAPIKey: String? = nil) async throws -> String {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw OAuthError.notAuthenticated
        }
        if let soloistAPIKey, !soloistAPIKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            try saveSoloistAPIKey(soloistAPIKey)
        }
        let response = try await oauth.authenticate(clientID: trimmed, scopes: OAuthPKCEClient.scopes)
        try persistWebAPI(clientID: trimmed, response: response, fallbackRefreshToken: nil)
        return response.accessToken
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

    /// Clears OAuth tokens while preserving the BYO Client ID and Soloist API key.
    func clearTokens() {
        keychain.delete(.accessToken)
        keychain.delete(.refreshToken)
        keychain.delete(.tokenExpiresAt)
        accessToken = nil
        refreshToken = nil
        expiresAt = nil
    }

    func signOut() {
        keychain.deleteAll()
        clientID = nil
        accessToken = nil
        refreshToken = nil
        expiresAt = nil
        soloistAPIKey = nil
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
}
