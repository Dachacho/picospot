import Darwin
import Foundation

/// Pure coordinator for starting track/context playback via the Spotify Web API
/// with native Liked Songs collection context resolution (`spotify:user:<id>:collection`),
/// automatic Soloist device activation + retry on recoverable Connect device errors
/// (e.g. HTTP 404 right after launch/wake before Soloist is active), and graceful
/// fallback to `offset.position` and `uris`.
@MainActor
enum PlaybackStarter {
    static func isRecoverableDeviceError(_ error: Error) -> Bool {
        guard case SpotifyAPIError.httpError(let status, _) = error else {
            return false
        }
        return status == 404 || status == 502 || status == 503 || status == 504
    }

    private static func performWithDeviceActivationRetry(
        hasAttemptedActivation: inout Bool,
        postActivateRetryDelay: Duration,
        activateDevice: (() async -> Bool)?,
        operation: () async throws -> Void
    ) async throws {
        do {
            try await operation()
        } catch {
            guard !hasAttemptedActivation,
                  isRecoverableDeviceError(error),
                  let activateDevice else {
                throw error
            }
            hasAttemptedActivation = true
            guard await activateDevice() else {
                throw error
            }
            do {
                try await operation()
            } catch let retryError {
                guard isRecoverableDeviceError(retryError) else {
                    throw retryError
                }
                if postActivateRetryDelay > .zero {
                    try await Task.sleep(for: postActivateRetryDelay)
                }
                try await operation()
            }
        }
    }

    static func playTrackViaWebAPI(
        trackURI: String,
        contextURI: String?,
        fallbackURIs: [String]?,
        offsetPosition: Int?,
        postActivateRetryDelay: Duration = .milliseconds(350),
        activateDevice: (() async -> Bool)? = nil,
        resolveCollectionURI: () async -> String?,
        playContextWithURI: (_ contextURI: String, _ offsetURI: String) async throws -> Void,
        playContextWithPosition: (_ contextURI: String, _ offsetPosition: Int) async throws -> Void,
        playURIs: (_ uris: [String]) async throws -> Void
    ) async throws -> Bool {
        var hasAttemptedActivation = false

        if contextURI == SpotifyWebAPIClient.likedSongsContextSentinel {
            if let collectionURI = await resolveCollectionURI(), !collectionURI.isEmpty {
                do {
                    try await performWithDeviceActivationRetry(
                        hasAttemptedActivation: &hasAttemptedActivation,
                        postActivateRetryDelay: postActivateRetryDelay,
                        activateDevice: activateDevice
                    ) {
                        try await playContextWithURI(collectionURI, trackURI)
                    }
                    return true
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    if let offsetPosition {
                        do {
                            try await performWithDeviceActivationRetry(
                                hasAttemptedActivation: &hasAttemptedActivation,
                                postActivateRetryDelay: postActivateRetryDelay,
                                activateDevice: activateDevice
                            ) {
                                try await playContextWithPosition(collectionURI, offsetPosition)
                            }
                            return true
                        } catch is CancellationError {
                            throw CancellationError()
                        } catch {
                            fputs("[PicoSpot] Liked Songs collection play failed (\(error.localizedDescription)); falling back to URIs\n", stderr)
                        }
                    } else {
                        fputs("[PicoSpot] Liked Songs collection play failed (\(error.localizedDescription)); falling back to URIs\n", stderr)
                    }
                }
            }
            if let fallbackURIs, fallbackURIs.count > 1 {
                try await performWithDeviceActivationRetry(
                    hasAttemptedActivation: &hasAttemptedActivation,
                    postActivateRetryDelay: postActivateRetryDelay,
                    activateDevice: activateDevice
                ) {
                    try await playURIs(fallbackURIs)
                }
                return true
            }
            return false
        }

        if let contextURI {
            try await performWithDeviceActivationRetry(
                hasAttemptedActivation: &hasAttemptedActivation,
                postActivateRetryDelay: postActivateRetryDelay,
                activateDevice: activateDevice
            ) {
                try await playContextWithURI(contextURI, trackURI)
            }
            return true
        }
        if let fallbackURIs, fallbackURIs.count > 1 {
            try await performWithDeviceActivationRetry(
                hasAttemptedActivation: &hasAttemptedActivation,
                postActivateRetryDelay: postActivateRetryDelay,
                activateDevice: activateDevice
            ) {
                try await playURIs(fallbackURIs)
            }
            return true
        }
        return false
    }

    static func playContextViaWebAPI(
        contextURI: String,
        postActivateRetryDelay: Duration = .milliseconds(350),
        activateDevice: (() async -> Bool)? = nil,
        playContext: (_ contextURI: String) async throws -> Void
    ) async throws {
        var hasAttemptedActivation = false
        try await performWithDeviceActivationRetry(
            hasAttemptedActivation: &hasAttemptedActivation,
            postActivateRetryDelay: postActivateRetryDelay,
            activateDevice: activateDevice
        ) {
            try await playContext(contextURI)
        }
    }
}
