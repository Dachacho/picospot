import Foundation
import CPicoSpotCore

struct EngineConfiguration: Sendable, Equatable {
    var deviceName: String
    var cacheDir: String?
    var initialVolume: UInt16

    static let `default` = EngineConfiguration(
        deviceName: "PicoSpot",
        cacheDir: nil,
        initialVolume: 32768
    )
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
    case playbackState(PlaybackState, positionMs: UInt32, durationMs: UInt32)
    case trackChanged(EngineTrack)
    case positionSync(positionMs: UInt32, durationMs: UInt32)
    case volumeChanged(UInt16)
    case modesChanged(shuffle: Bool, repeatMode: RepeatMode)
    case error(code: Int32, message: String)
}

extension EngineEvent {
    /// Copies every C string synchronously before the C event struct goes out
    /// of scope. Must only be called from the C callback trampoline.
    init(cEvent event: UnsafePointer<PicoSpotEvent>) {
        let raw = event.pointee
        func copyString(_ pointer: UnsafePointer<CChar>?) -> String {
            guard let pointer else { return "" }
            return String(cString: pointer)
        }

        let kind = Int(raw.kind.rawValue)
        switch kind {
        case 1: // PICOSPOT_EVENT_CONNECTION_CHANGED
            let state = ConnectionState(rawValue: Int(raw.connection_state.rawValue)) ?? .disconnected
            let message = copyString(raw.message)
            self = .connectionChanged(state, deviceID: message.isEmpty ? nil : message)
        case 2: // PICOSPOT_EVENT_PLAYBACK_STATE
            let state = PlaybackState(rawValue: Int(raw.playback_state.rawValue)) ?? .stopped
            self = .playbackState(state, positionMs: raw.position_ms, durationMs: raw.duration_ms)
        case 3: // PICOSPOT_EVENT_TRACK_CHANGED
            let track = EngineTrack(
                uri: copyString(raw.track_uri),
                title: copyString(raw.title),
                artist: copyString(raw.artist),
                album: copyString(raw.album),
                artworkURL: copyString(raw.artwork_url),
                durationMs: raw.duration_ms
            )
            self = .trackChanged(track)
        case 4: // PICOSPOT_EVENT_POSITION_SYNC
            self = .positionSync(positionMs: raw.position_ms, durationMs: raw.duration_ms)
        case 5: // PICOSPOT_EVENT_VOLUME_CHANGED
            self = .volumeChanged(raw.volume)
        case 6: // PICOSPOT_EVENT_MODES_CHANGED
            let repeatMode = RepeatMode(rawValue: Int(raw.repeat_mode.rawValue)) ?? .off
            self = .modesChanged(shuffle: raw.shuffle, repeatMode: repeatMode)
        default: // PICOSPOT_EVENT_ERROR
            self = .error(code: raw.error_code, message: copyString(raw.message))
        }
    }
}

enum EngineBridgeError: LocalizedError {
    case creationFailed

    var errorDescription: String? {
        switch self {
        case .creationFailed:
            return "Failed to create the PicoSpot audio engine."
        }
    }
}
