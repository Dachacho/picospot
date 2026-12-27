import Foundation
import Testing
@testable import PicoSpot

@Suite struct ErrorPresenterTests {
    @Test func offlineURLErrorsMapToPlainOfflineMessage() {
        let offlineCodes: [URLError.Code] = [
            .notConnectedToInternet,
            .timedOut,
            .networkConnectionLost,
            .cannotFindHost,
            .cannotConnectToHost,
        ]
        for code in offlineCodes {
            let presented = ErrorPresenter.present(URLError(code))
            #expect(presented.category == .offline)
            #expect(presented.message == "You appear to be offline. Check your connection and try again.")
            #expect(presented.actionTitle == "Retry")
            #expect(presented.isPersistent == false)
            #expect(!presented.message.contains("NSURLErrorDomain"))
            #expect(!presented.message.contains("URLError"))
        }
    }

    @Test func unauthorizedMapsToSessionExpired() {
        let presented = ErrorPresenter.present(SpotifyAPIError.unauthorized)
        #expect(presented.category == .sessionExpired)
        #expect(presented.message == "Spotify needs you to sign in again.")
        #expect(presented.actionTitle == "Sign In")
        #expect(presented.isPersistent == true)

        let oauthPresented = ErrorPresenter.present(OAuthError.notAuthenticated)
        #expect(oauthPresented == presented)

        let viaOAuth = ErrorPresenter.presentOAuth(OAuthError.notAuthenticated)
        #expect(viaOAuth == presented)
    }

    @Test func invalidGrantMapsToSessionExpired() {
        let error = OAuthError.tokenExchangeFailed(
            400,
            #"{"error":"invalid_grant","error_description":"Refresh token expired"}"#
        )
        let presented = ErrorPresenter.presentOAuth(error)
        #expect(presented.category == .sessionExpired)
        #expect(presented.message == "Spotify needs you to sign in again.")
        #expect(presented.actionTitle == "Sign In")
        #expect(presented.isPersistent == true)
        #expect(!presented.message.contains("invalid_grant"))
        #expect(!presented.message.contains("{"))

        let viaPresent = ErrorPresenter.present(error)
        #expect(viaPresent == presented)
    }

    @Test func invalidClientMapsToInvalidClient() {
        let error = OAuthError.tokenExchangeFailed(
            400,
            #"{"error":"invalid_client","error_description":"Invalid client"}"#
        )
        let presented = ErrorPresenter.presentOAuth(error)
        #expect(presented.category == .invalidClient)
        #expect(presented.message == "Spotify didn't recognize this Client ID. Check it in your Developer Dashboard.")
        #expect(presented.actionTitle == "Open Dashboard")
        #expect(presented.isPersistent == true)
        #expect(!presented.message.contains("{"))

        let viaPresent = ErrorPresenter.present(error)
        #expect(viaPresent == presented)
    }

    @Test func listenerFailedMapsToPortConflictMessage() {
        let presented = ErrorPresenter.presentOAuth(
            OAuthError.listenerFailed("bind(2) failed: Address already in use")
        )
        #expect(presented.message == "Could not listen on 127.0.0.1:8898. Close any app using port 8898 and try again.")
        #expect(!presented.message.contains("bind"))
        #expect(!presented.message.contains("Address already in use"))
    }

    @Test func premiumRequired403MapsToPremiumMessage() {
        for body in [
            #"{"error":{"status":403,"reason":"PREMIUM_REQUIRED","message":"Player command failed"}}"#,
            #"{"error":{"status":403,"message":"Player command failed: Premium required"}}"#,
        ] {
            let presented = ErrorPresenter.present(SpotifyAPIError.httpError(status: 403, body: body))
            #expect(presented.category == .premiumRequired)
            #expect(presented.message == "Playback control requires Spotify Premium. You can still browse and search.")
            #expect(presented.actionTitle == nil)
            #expect(presented.isPersistent == false)
            #expect(!presented.message.contains("403"))
            #expect(!presented.message.contains("{"))
        }
    }

    @Test func quotaAndRateLimitMapToPlainMessages() {
        let quota = ErrorPresenter.present(SpotifyAPIError.quotaExceeded)
        #expect(quota.category == .quotaExceeded)
        #expect(quota.message == "Spotify API quota reached for your developer app. Try again later.")
        #expect(quota.actionTitle == nil)
        #expect(quota.isPersistent == false)

        let quotaFromBody = ErrorPresenter.present(
            SpotifyAPIError.httpError(
                status: 429,
                body: #"{"error":{"status":429,"reason":"QUOTA_EXCEEDED"}}"#
            )
        )
        #expect(quotaFromBody == quota)

        let rate = ErrorPresenter.present(SpotifyAPIError.rateLimited)
        #expect(rate.category == .rateLimited)
        #expect(rate.message == "Spotify is busy right now. Wait a moment, then try again.")
        #expect(rate.actionTitle == "Retry")
        #expect(rate.isPersistent == false)
    }

    @Test func otherHTTPErrorsNeverLeakRawBodyOrStatusCode() {
        let presented = ErrorPresenter.present(
            SpotifyAPIError.httpError(
                status: 500,
                body: #"{"error":{"status":500,"message":"Internal server exploded"}}"#
            )
        )
        #expect(presented.category == .unknown)
        #expect(!presented.message.contains("500"))
        #expect(!presented.message.contains("{"))
        #expect(!presented.message.contains("exploded"))
        #expect(!presented.message.contains("HTTP"))
        #expect(presented.actionTitle == "Retry")
    }

    @Test func soloistExpiredBuildMapsToEngineUpdateMessage() {
        let presented = ErrorPresenter.presentEngineError(
            code: 10,
            rawMessage: "Spotify Soloist build expired (90-day limit). Download the latest macOS build to continue."
        )
        #expect(presented.category == .engineUnavailable)
        #expect(!presented.message.contains("10"))
        #expect(!presented.message.contains("90-day"))
        #expect(presented.message.lowercased().contains("expired"))
        #expect(presented.message.lowercased().contains("download"))
        #expect(presented.message.contains("Soloist"))
    }

    @Test func soloistMissingBinaryMapsCleanly() {
        let raw = "Spotify Soloist binary not found in ~/Library/Application Support/PicoSpot/bin/soloist."
        let presented = ErrorPresenter.presentEngineError(code: -1, rawMessage: raw)
        #expect(presented.category == .engineUnavailable)
        #expect(presented.message.contains("Soloist"))
        #expect(presented.message.lowercased().contains("bin"))
        #expect(!presented.message.contains("{"))

        let viaError = ErrorPresenter.present(EngineBridgeError.soloistBinaryNotFound)
        #expect(viaError.category == .engineUnavailable)
        #expect(viaError.message == presented.message)
    }

    @Test func soloistInvalidAPIKeyMapsCleanly() {
        let raw = "Spotify Soloist exited (code 3). Check your Soloist API key."
        let presented = ErrorPresenter.presentEngineError(code: 3, rawMessage: raw)
        #expect(presented.category == .engineUnavailable)
        #expect(presented.message.lowercased().contains("api key"))
        #expect(!presented.message.contains("code 3"))
        #expect(!presented.message.contains("{"))

        let setup = ErrorPresenter.present(EngineBridgeError.apiKeySetupFailed("invalid API key (401)"))
        #expect(setup.category == .engineUnavailable)
        #expect(setup.message.lowercased().contains("api key"))
        #expect(!setup.message.contains("401"))
    }

    @Test func genericEngineErrorAndUnknownErrorArePlain() {
        let engine = ErrorPresenter.presentEngineError(code: 1, rawMessage: "boom: raw output")
        #expect(engine.category == .engineUnavailable)
        #expect(engine.message == "Spotify Soloist ran into a problem. Try restarting PicoSpot.")
        #expect(!engine.message.contains("boom"))

        struct OddError: Error {}
        let unknown = ErrorPresenter.present(OddError())
        #expect(unknown.category == .unknown)
        #expect(unknown.message == "Something went wrong. Please try again.")
        #expect(unknown.actionTitle == "Retry")
        #expect(unknown.isPersistent == false)
    }

    @Test func oauthTimeoutAndCancellationArePresentedPlainly() {
        let timeout = ErrorPresenter.presentOAuth(OAuthError.timeout)
        #expect(timeout.category == .offline)
        #expect(timeout.actionTitle == "Retry")
        #expect(!timeout.message.contains("HTTP"))

        let denied = ErrorPresenter.presentOAuth(OAuthError.authorizationDenied("access_denied"))
        #expect(denied.category == .unknown)
        #expect(!denied.message.contains("access_denied"))

        let exchange = ErrorPresenter.presentOAuth(
            OAuthError.tokenExchangeFailed(503, #"{"error":"temporarily_unavailable"}"#)
        )
        #expect(!exchange.message.contains("503"))
        #expect(!exchange.message.contains("{"))
        #expect(!exchange.message.contains("temporarily_unavailable"))
    }
}
