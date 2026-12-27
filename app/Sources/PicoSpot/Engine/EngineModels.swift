import Foundation

struct EngineConfiguration: Sendable, Equatable {
    var deviceName: String
    var dataDir: String
    var cacheDir: String
    var initialVolume: UInt16
    var binaryURL: URL? = nil

    static var `default`: EngineConfiguration {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Caches")
        return EngineConfiguration(
            deviceName: "PicoSpot",
            dataDir: appSupport.appendingPathComponent("PicoSpot/soloist-data").path,
            cacheDir: caches.appendingPathComponent("PicoSpot/soloist-cache").path,
            initialVolume: 52428,
            binaryURL: nil
        )
    }
}

enum ConnectionState: Int, Sendable, Equatable {
    case disconnected = 0
    case connecting = 1
    case connected = 2
}

enum PlaybackState: Int, Sendable, Equatable {
    case stopped = 0
    case loading = 1
    case playing = 2
    case paused = 3
}

enum RepeatMode: Int, Sendable, Equatable {
    case off = 0
    case context = 1
    case track = 2
}

struct EngineTrack: Sendable, Equatable {
    let uri: String
    let title: String
    let artist: String
    let album: String
    let artworkURL: String
    let durationMs: UInt32

    var trackID: String? {
        let prefix = "spotify:track:"
        guard uri.hasPrefix(prefix) else { return nil }
        return String(uri.dropFirst(prefix.count))
    }
}

enum EngineEvent: Sendable, Equatable {
    case connectionChanged(ConnectionState, deviceID: String?)
    case authStateChanged(loggedIn: Bool)
    case playbackState(PlaybackState, positionMs: UInt32?, durationMs: UInt32)
    case trackChanged(EngineTrack)
    case positionSync(positionMs: UInt32, durationMs: UInt32)
    case volumeChanged(UInt16)
    case modesChanged(shuffle: Bool, repeatMode: RepeatMode)
    case deviceChanged(deviceName: String?, isActive: Bool)
    case error(code: Int32, message: String)
}

enum EngineBridgeError: LocalizedError, Equatable {
    case soloistBinaryNotFound
    case apiKeySetupFailed(String)
    case launchFailed(String)

    var errorDescription: String? {
        switch self {
        case .soloistBinaryNotFound:
            return "Spotify Soloist binary not found in ~/Library/Application Support/PicoSpot/bin/soloist."
        case .apiKeySetupFailed(let detail):
            return "Failed to save Soloist API key: \(detail)"
        case .launchFailed(let detail):
            return "Failed to start Spotify Soloist: \(detail)"
        }
    }
}
