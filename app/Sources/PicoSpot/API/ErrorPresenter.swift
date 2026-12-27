import Foundation

enum ErrorCategory: Equatable, Sendable {
    case offline
    case sessionExpired
    case invalidClient
    case premiumRequired
    case rateLimited
    case quotaExceeded
    case engineUnavailable
    case unknown
}

struct PresentedError: Equatable, Sendable {
    let category: ErrorCategory
    let message: String
    let actionTitle: String?
    let isPersistent: Bool
}

/// Turns low-level network, OAuth, Web API, and engine errors into plain-language
/// messages that never expose raw JSON, HTTP status codes, or error domains.
enum ErrorPresenter {
    // MARK: Public entry points

    static func present(_ error: Error) -> PresentedError {
        if let urlError = error as? URLError {
            return presentURLError(urlError)
        }
        if let spotifyError = error as? SpotifyAPIError {
            return presentSpotify(spotifyError)
        }
        if let oauthError = error as? OAuthError {
            return presentOAuthError(oauthError)
        }
        if let engineError = error as? EngineBridgeError {
            return presentEngineBridge(engineError)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return presentURLErrorCode(URLError.Code(rawValue: nsError.code))
        }
        return unknownError()
    }

    static func presentOAuth(_ error: Error) -> PresentedError {
        if let oauthError = error as? OAuthError {
            return presentOAuthError(oauthError)
        }
        if let urlError = error as? URLError {
            return presentURLError(urlError)
        }
        if let spotifyError = error as? SpotifyAPIError {
            return presentSpotify(spotifyError)
        }
        let nsError = error as NSError
        if nsError.domain == NSURLErrorDomain {
            return presentURLErrorCode(URLError.Code(rawValue: nsError.code))
        }
        return unknownError()
    }

    static func presentEngineError(code: Int32, rawMessage: String) -> PresentedError {
        let lower = rawMessage.lowercased()

        if code == 10 || lower.contains("expired") || lower.contains("90-day") {
            return PresentedError(
                category: .engineUnavailable,
                message: "Spotify Soloist's build has expired. Download the latest macOS build to continue.",
                actionTitle: "Download Latest",
                isPersistent: true
            )
        }

        if lower.contains("binary not found")
            || lower.contains("soloist binary")
            || lower.contains("not found in")
            || lower.contains("no such file") {
            return PresentedError(
                category: .engineUnavailable,
                message: "Spotify Soloist isn't installed. Place the soloist binary in ~/Library/Application Support/PicoSpot/bin/ and try again.",
                actionTitle: "Retry",
                isPersistent: true
            )
        }

        if lower.contains("api key")
            || lower.contains("invalid_client")
            || lower.contains("unauthorized")
            || lower.contains("access token")
            || lower.contains("401") {
            return PresentedError(
                category: .engineUnavailable,
                message: "Spotify Soloist couldn't sign in with your API key. Check your Soloist API key in the Spotify Developer Dashboard and try again.",
                actionTitle: "Retry",
                isPersistent: true
            )
        }

        return PresentedError(
            category: .engineUnavailable,
            message: "Spotify Soloist ran into a problem. Try restarting PicoSpot.",
            actionTitle: "Retry",
            isPersistent: false
        )
    }

    // MARK: Mappings

    private static func presentURLError(_ error: URLError) -> PresentedError {
        presentURLErrorCode(error.code)
    }

    private static func presentURLErrorCode(_ code: URLError.Code) -> PresentedError {
        switch code {
        case .notConnectedToInternet,
             .timedOut,
             .networkConnectionLost,
             .cannotFindHost,
             .cannotConnectToHost:
            return PresentedError(
                category: .offline,
                message: "You appear to be offline. Check your connection and try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        default:
            return PresentedError(
                category: .unknown,
                message: "Could not connect to Spotify. Check your connection and try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        }
    }

    private static func presentSpotify(_ error: SpotifyAPIError) -> PresentedError {
        switch error {
        case .unauthorized:
            return sessionExpired()
        case .quotaExceeded:
            return quotaExceeded()
        case .rateLimited:
            return rateLimited()
        case .httpError(let status, let body):
            let lower = body.lowercased()
            if status == 401 || lower.contains("invalid_grant") {
                return sessionExpired()
            }
            if lower.contains("quota_exceeded") {
                return quotaExceeded()
            }
            if status == 403,
               lower.contains("premium_required") || lower.contains("premium") {
                return PresentedError(
                    category: .premiumRequired,
                    message: "Playback control requires Spotify Premium. You can still browse and search.",
                    actionTitle: nil,
                    isPersistent: false
                )
            }
            if status == 429 {
                return rateLimited()
            }
            return PresentedError(
                category: .unknown,
                message: "Spotify couldn't complete that request. Please try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        case .invalidURL, .invalidResponse:
            return PresentedError(
                category: .unknown,
                message: "Spotify couldn't complete that request. Please try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        }
    }

    private static func presentOAuthError(_ error: OAuthError) -> PresentedError {
        switch error {
        case .notAuthenticated:
            return sessionExpired()
        case .tokenExchangeFailed(_, let body):
            let lower = body.lowercased()
            if lower.contains("invalid_client") {
                return PresentedError(
                    category: .invalidClient,
                    message: "Spotify didn't recognize this Client ID. Check it in your Developer Dashboard.",
                    actionTitle: "Open Dashboard",
                    isPersistent: true
                )
            }
            if lower.contains("invalid_grant") {
                return sessionExpired()
            }
            return PresentedError(
                category: .unknown,
                message: "Spotify couldn't complete sign-in. Please try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        case .listenerFailed:
            return PresentedError(
                category: .unknown,
                message: "Could not listen on 127.0.0.1:8898. Close any app using port 8898 and try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        case .authorizationDenied:
            return PresentedError(
                category: .unknown,
                message: "Spotify sign-in was cancelled. Try again when you're ready.",
                actionTitle: "Sign In",
                isPersistent: false
            )
        case .stateMismatch:
            return PresentedError(
                category: .unknown,
                message: "Spotify sign-in didn't complete. Please try again.",
                actionTitle: "Sign In",
                isPersistent: false
            )
        case .missingCode:
            return PresentedError(
                category: .unknown,
                message: "Spotify didn't finish signing you in. Please try again.",
                actionTitle: "Sign In",
                isPersistent: false
            )
        case .timeout:
            return PresentedError(
                category: .offline,
                message: "Spotify sign-in timed out. Check your connection and try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        case .invalidAuthorizationURL:
            return PresentedError(
                category: .unknown,
                message: "Could not start Spotify sign-in. Please try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        }
    }

    private static func presentEngineBridge(_ error: EngineBridgeError) -> PresentedError {
        switch error {
        case .soloistBinaryNotFound:
            return presentEngineError(code: -1, rawMessage: "Soloist binary not found")
        case .apiKeySetupFailed(let detail):
            return presentEngineError(code: -1, rawMessage: detail)
        case .launchFailed:
            return PresentedError(
                category: .engineUnavailable,
                message: "Could not start Spotify Soloist. Try again.",
                actionTitle: "Retry",
                isPersistent: false
            )
        }
    }

    private static func sessionExpired() -> PresentedError {
        PresentedError(
            category: .sessionExpired,
            message: "Spotify needs you to sign in again.",
            actionTitle: "Sign In",
            isPersistent: true
        )
    }

    private static func quotaExceeded() -> PresentedError {
        PresentedError(
            category: .quotaExceeded,
            message: "Spotify API quota reached for your developer app. Try again later.",
            actionTitle: nil,
            isPersistent: false
        )
    }

    private static func rateLimited() -> PresentedError {
        PresentedError(
            category: .rateLimited,
            message: "Spotify is busy right now. Wait a moment, then try again.",
            actionTitle: "Retry",
            isPersistent: false
        )
    }

    private static func unknownError() -> PresentedError {
        PresentedError(
            category: .unknown,
            message: "Something went wrong. Please try again.",
            actionTitle: "Retry",
            isPersistent: false
        )
    }
}
