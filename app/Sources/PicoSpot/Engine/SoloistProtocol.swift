import Foundation

/// Pure-Swift JSON parser & encoder for Spotify Soloist's local WebSocket API.
enum SoloistProtocol {
    static func volumePercent(from rawVolume: UInt16) -> Int {
        Int((Double(rawVolume) / Double(UInt16.max) * 100.0).rounded())
    }

    static func rawVolume(from percent: Int) -> UInt16 {
        let clamped = max(0, min(100, percent))
        return UInt16((Double(clamped) / 100.0 * Double(UInt16.max)).rounded())
    }

    static func encodeCommand(_ command: String, extra: [String: Any] = [:]) -> String? {
        var payload: [String: Any] = [
            "type": "command",
            "command": command,
        ]
        for (k, v) in extra {
            payload[k] = v
        }
        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }
        return text
    }

    /// Parses a single JSON text frame from Soloist into zero or more `EngineEvent`s.
    static func parseEvents(from text: String,
                            lastTrackURI: inout String?,
                            lastDurationMs: inout UInt32) -> [EngineEvent] {
        var lastShuffle = false
        var lastRepeatMode: RepeatMode = .off
        return parseEvents(
            from: text,
            lastTrackURI: &lastTrackURI,
            lastDurationMs: &lastDurationMs,
            lastShuffle: &lastShuffle,
            lastRepeatMode: &lastRepeatMode
        )
    }

    static func parseEvents(from text: String,
                            lastTrackURI: inout String?,
                            lastDurationMs: inout UInt32,
                            lastShuffle: inout Bool,
                            lastRepeatMode: inout RepeatMode) -> [EngineEvent] {
        guard let data = text.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let type = json["type"] as? String else {
            return []
        }

        switch type {
        case "auth_state":
            let loggedIn: Bool
            if let flag = json["logged_in"] as? Bool {
                loggedIn = flag
            } else if let state = json["state"] as? String {
                loggedIn = state.lowercased() == "logged_in"
            } else {
                loggedIn = false
            }
            return [.authStateChanged(loggedIn: loggedIn)]

        case "playback_state", "playback_changed", "track_changed":
            return parsePlaybackSnapshot(
                json,
                lastTrackURI: &lastTrackURI,
                lastDurationMs: &lastDurationMs,
                lastShuffle: &lastShuffle,
                lastRepeatMode: &lastRepeatMode
            )

        case "position_sync":
            let posDict = (json["position"] as? [String: Any]) ?? json
            guard let posMs = uint32Value(posDict["position_ms"]) ?? uint32Value(json["position_ms"]) else {
                return []
            }
            let durMs = uint32Value(posDict["duration_ms"])
                ?? uint32Value(json["duration_ms"])
                ?? lastDurationMs
            if durMs > 0 {
                lastDurationMs = durMs
            }
            return [.positionSync(positionMs: posMs, durationMs: durMs)]

        case "volume_changed":
            if let vol = intValue(json["volume"]) {
                return [.volumeChanged(rawVolume(from: vol))]
            }
            return []

        case "options_changed":
            if let options = json["options"] as? [String: Any] {
                return [parseOptions(
                    options,
                    lastShuffle: &lastShuffle,
                    lastRepeatMode: &lastRepeatMode
                )]
            }
            return []

        case "device_changed":
            let isActive = (json["is_active"] as? Bool) ?? false
            return [.deviceChanged(deviceName: parseDeviceName(json), isActive: isActive)]

        case "error":
            let msg = (json["message"] as? String)
                ?? (json["error"] as? String)
                ?? "Soloist reported an error."
            return [.error(code: -1, message: msg)]

        default:
            return []
        }
    }

    private static func parsePlaybackSnapshot(_ json: [String: Any],
                                              lastTrackURI: inout String?,
                                              lastDurationMs: inout UInt32,
                                              lastShuffle: inout Bool,
                                              lastRepeatMode: inout RepeatMode) -> [EngineEvent] {
        var events: [EngineEvent] = []

        if let item = json["item"] as? [String: Any],
           let track = parseEntityTrack(item) {
            if track.uri != lastTrackURI {
                lastTrackURI = track.uri
                lastDurationMs = track.durationMs
                events.append(.trackChanged(track))
            } else if track.durationMs > 0 {
                lastDurationMs = track.durationMs
            }
        }

        if let status = json["status"] as? String {
            let state: PlaybackState
            switch status.lowercased() {
            case "playing": state = .playing
            case "paused": state = .paused
            case "buffering", "loading": state = .loading
            default: state = .stopped
            }
            let posDict = json["position"] as? [String: Any]
            let posMs = uint32Value(posDict?["position_ms"]) ?? uint32Value(json["position_ms"])
            events.append(.playbackState(state, positionMs: posMs, durationMs: lastDurationMs))
        }

        if let vol = intValue(json["volume"]) {
            events.append(.volumeChanged(rawVolume(from: vol)))
        }

        if let options = json["options"] as? [String: Any] {
            events.append(parseOptions(
                options,
                lastShuffle: &lastShuffle,
                lastRepeatMode: &lastRepeatMode
            ))
        }

        if let isActive = json["is_active"] as? Bool {
            events.append(.deviceChanged(deviceName: parseDeviceName(json), isActive: isActive))
        }

        return events
    }

    private static func parseDeviceName(_ json: [String: Any]) -> String? {
        let nestedDevice = json["device"] as? [String: Any]
        return (json["device_name"] as? String)
            ?? (json["active_device_name"] as? String)
            ?? (nestedDevice?["name"] as? String)
    }

    private static func parseOptions(_ options: [String: Any],
                                     lastShuffle: inout Bool,
                                     lastRepeatMode: inout RepeatMode) -> EngineEvent {
        let shuffle = (options["shuffle"] as? Bool)
            ?? (options["shuffling_context"] as? Bool)
            ?? lastShuffle
        let repeatMode: RepeatMode
        if let repStr = options["repeat"] as? String {
            switch repStr.lowercased() {
            case "track": repeatMode = .track
            case "context": repeatMode = .context
            default: repeatMode = .off
            }
        } else if let trackFlag = options["repeating_track"] as? Bool {
            if trackFlag {
                repeatMode = .track
            } else if let contextFlag = options["repeating_context"] as? Bool {
                repeatMode = contextFlag ? .context : .off
            } else {
                repeatMode = lastRepeatMode == .context ? .context : .off
            }
        } else if let contextFlag = options["repeating_context"] as? Bool {
            if contextFlag {
                repeatMode = .context
            } else {
                repeatMode = lastRepeatMode == .track ? .track : .off
            }
        } else {
            repeatMode = lastRepeatMode
        }
        lastShuffle = shuffle
        lastRepeatMode = repeatMode
        return .modesChanged(shuffle: shuffle, repeatMode: repeatMode)
    }

    static func repeatCommands(from current: RepeatMode,
                               to target: RepeatMode) -> [(command: String, enabled: Bool)] {
        let wantTrack = target == .track
        let wantContext = target == .context
        let hadTrack = current == .track
        let hadContext = current == .context
        var commands: [(command: String, enabled: Bool)] = []
        // Send the enable first so Soloist never emits an intermediate `.off` state.
        if wantTrack && !hadTrack {
            commands.append(("set_repeat_track", true))
        }
        if wantContext && !hadContext {
            commands.append(("set_repeat_context", true))
        }
        if !wantTrack && hadTrack {
            commands.append(("set_repeat_track", false))
        }
        if !wantContext && hadContext {
            commands.append(("set_repeat_context", false))
        }
        return commands
    }

    private static func parseEntityTrack(_ item: [String: Any]) -> EngineTrack? {
        guard let uri = item["uri"] as? String, !uri.isEmpty else { return nil }
        let decorations = item["decorations"] as? [String: Any]
        let identity = decorations?["identity"] as? [String: Any]
        let playback = decorations?["playback"] as? [String: Any]
        let visual = decorations?["visual_identity"] as? [String: Any]

        let title = (identity?["name"] as? String)
            ?? (item["name"] as? String)
            ?? ""
        let durationMs = uint32Value(playback?["duration_ms"])
            ?? uint32Value(item["duration_ms"])
            ?? 0

        var artistNames: [String] = []
        if let creators = decorations?["creators"] as? [[String: Any]] {
            for creator in creators {
                let target = (creator["entity"] as? [String: Any]) ?? creator
                if let cDec = target["decorations"] as? [String: Any],
                   let cId = cDec["identity"] as? [String: Any],
                   let name = cId["name"] as? String, !name.isEmpty {
                    artistNames.append(name)
                } else if let name = target["name"] as? String, !name.isEmpty {
                    artistNames.append(name)
                }
            }
        }

        var albumName = ""
        if let parent = decorations?["parent"] as? [String: Any] {
            let target = (parent["entity"] as? [String: Any]) ?? parent
            if let pDec = target["decorations"] as? [String: Any],
               let pId = pDec["identity"] as? [String: Any],
               let name = pId["name"] as? String {
                albumName = name
            } else if let name = target["name"] as? String {
                albumName = name
            }
        }

        var artworkURL = ""
        if let covers = visual?["cover"] as? [[String: Any]] {
            if let preferred = covers.first(where: { ($0["size"] as? String) == "default" }),
               let url = preferred["url"] as? String {
                artworkURL = url
            } else if let firstURL = covers.first?["url"] as? String {
                artworkURL = firstURL
            }
        }

        return EngineTrack(
            uri: uri,
            title: title,
            artist: artistNames.joined(separator: ", "),
            album: albumName,
            artworkURL: artworkURL,
            durationMs: durationMs
        )
    }

    private static func uint32Value(_ value: Any?) -> UInt32? {
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return nil
            }
            return UInt32(clamping: max(0, n.int64Value))
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber {
            if CFGetTypeID(n) == CFBooleanGetTypeID() {
                return nil
            }
            return n.intValue
        }
        return nil
    }
}

final class LogLineBuffer: @unchecked Sendable {
    private let lock = NSLock()
    private var pending: [UInt8] = []

    func append(_ data: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(contentsOf: data)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            var lineBytes = pending[..<newline]
            if lineBytes.last == 0x0D {
                lineBytes = lineBytes.dropLast()
            }
            pending.removeFirst(newline + 1)
            lines.append(String(decoding: lineBytes, as: UTF8.self))
        }
        return lines
    }

    func takeRemainder() -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard !pending.isEmpty else { return nil }
        let line = String(decoding: pending[...], as: UTF8.self)
        pending.removeAll(keepingCapacity: false)
        return line
    }
}
