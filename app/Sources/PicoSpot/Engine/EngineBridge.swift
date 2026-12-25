import Darwin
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
            return parsePlaybackSnapshot(json, lastTrackURI: &lastTrackURI, lastDurationMs: &lastDurationMs)

        case "position_sync":
            let posDict = (json["position"] as? [String: Any]) ?? json
            let posMs = uint32Value(posDict["position_ms"]) ?? 0
            let durMs = uint32Value(posDict["duration_ms"]) ?? lastDurationMs
            return [.positionSync(positionMs: posMs, durationMs: durMs)]

        case "volume_changed":
            if let vol = intValue(json["volume"]) {
                return [.volumeChanged(rawVolume(from: vol))]
            }
            return []

        case "options_changed":
            if let options = json["options"] as? [String: Any] {
                return [parseOptions(options)]
            }
            return []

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
                                              lastDurationMs: inout UInt32) -> [EngineEvent] {
        var events: [EngineEvent] = []

        if let item = json["item"] as? [String: Any],
           let track = parseEntityTrack(item) {
            if track.durationMs > 0 {
                lastDurationMs = track.durationMs
            }
            if track.uri != lastTrackURI {
                lastTrackURI = track.uri
                events.append(.trackChanged(track))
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
            events.append(parseOptions(options))
        }

        return events
    }

    private static func parseOptions(_ options: [String: Any]) -> EngineEvent {
        let shuffle = (options["shuffle"] as? Bool)
            ?? (options["shuffling_context"] as? Bool)
            ?? false
        let repeatMode: RepeatMode
        if let repStr = options["repeat"] as? String {
            switch repStr.lowercased() {
            case "track": repeatMode = .track
            case "context": repeatMode = .context
            default: repeatMode = .off
            }
        } else if (options["repeating_track"] as? Bool) == true {
            repeatMode = .track
        } else if (options["repeating_context"] as? Bool) == true {
            repeatMode = .context
        } else {
            repeatMode = .off
        }
        return .modesChanged(shuffle: shuffle, repeatMode: repeatMode)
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
            return UInt32(max(0, n.int64Value))
        }
        return nil
    }

    private static func intValue(_ value: Any?) -> Int? {
        if let n = value as? NSNumber {
            return n.intValue
        }
        return nil
    }
}

/// Manages the local headless Spotify Soloist process and communicates with it
/// over its local loopback WebSocket API (`--ws 127.0.0.1:0`).
@MainActor
final class EngineBridge {
    private let configuration: EngineConfiguration
    private var onEvent: ((EngineEvent) -> Void)?

    private var process: Process?
    private var wsTask: URLSessionWebSocketTask?
    private var wsSession: URLSession?
    private var startupTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?

    private var isShutdown = false
    private(set) var isConnected = false
    private(set) var isLoggedIn = false
    private(set) var deviceID: String?

    private var currentPlaybackState: PlaybackState = .stopped
    private var lastTrackURI: String?
    private var lastDurationMs: UInt32 = 0

    init(configuration: EngineConfiguration = .default,
         onEvent: @escaping (EngineEvent) -> Void) {
        self.configuration = configuration
        self.onEvent = onEvent
    }

    // MARK: Binary discovery & API key setup

    static func findSoloistBinary() -> URL? {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        let candidates: [URL] = [
            appSupport.appendingPathComponent("PicoSpot/bin/soloist"),
            Bundle.main.bundleURL.appendingPathComponent("Contents/Resources/soloist"),
            URL(fileURLWithPath: "/opt/homebrew/bin/soloist"),
            URL(fileURLWithPath: "/usr/local/bin/soloist"),
            URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent(".local/bin/soloist"),
        ]
        return candidates.first { fm.isExecutableFile(atPath: $0.path) }
    }

    static func setupAPIKey(_ apiKey: String,
                            dataDir: String = EngineConfiguration.default.dataDir,
                            binary: URL? = nil) throws {
        guard let binary = binary ?? findSoloistBinary() else {
            throw EngineBridgeError.soloistBinaryNotFound
        }
        let fm = FileManager.default
        try fm.createDirectory(atPath: dataDir, withIntermediateDirectories: true)

        let proc = Process()
        proc.executableURL = binary
        proc.arguments = ["setup-api-key", "--data-dir", dataDir]

        let stdinPipe = Pipe()
        let errPipe = Pipe()
        proc.standardInput = stdinPipe
        proc.standardOutput = Pipe()
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            throw EngineBridgeError.apiKeySetupFailed(error.localizedDescription)
        }

        if let data = "\(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))\n".data(using: .utf8) {
            stdinPipe.fileHandleForWriting.write(data)
        }
        try? stdinPipe.fileHandleForWriting.close()
        proc.waitUntilExit()

        guard proc.terminationStatus == 0 else {
            let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
            let errText = String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw EngineBridgeError.apiKeySetupFailed(errText.isEmpty ? "Exit code \(proc.terminationStatus)" : errText)
        }
    }

    private static func terminateStaleSoloistIfNeeded(dataDir: String) {
        let pidURL = URL(fileURLWithPath: dataDir).appendingPathComponent("soloist.pid")
        guard let raw = try? String(contentsOf: pidURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              let pidInt = Int32(raw),
              pidInt > 1,
              pidInt != getpid(),
              kill(pidInt, 0) == 0 else {
            return
        }
        // Verify the PID is actually a `soloist` binary before signaling it.
        var pathBuffer = [CChar](repeating: 0, count: Int(MAXPATHLEN) * 4)
        let len = proc_pidpath(pidInt, &pathBuffer, UInt32(pathBuffer.count))
        guard len > 0 else { return }
        let execPath = String(decoding: pathBuffer.prefix(Int(len)).map { UInt8(bitPattern: $0) }, as: UTF8.self)
        guard URL(fileURLWithPath: execPath).lastPathComponent == "soloist" else { return }

        kill(pidInt, SIGTERM)
        let deadline = Date().addingTimeInterval(0.8)
        while kill(pidInt, 0) == 0 && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.02)
        }
        if kill(pidInt, 0) == 0 {
            kill(pidInt, SIGKILL)
        }
    }

    // MARK: Lifecycle

    func start(apiKey: String? = nil) {
        guard !isShutdown else { return }
        disconnect()

        guard let binary = configuration.binaryURL ?? Self.findSoloistBinary() else {
            emit(.error(code: -1, message: EngineBridgeError.soloistBinaryNotFound.localizedDescription))
            emit(.connectionChanged(.disconnected, deviceID: nil))
            return
        }

        let fm = FileManager.default
        do {
            try fm.createDirectory(atPath: configuration.dataDir, withIntermediateDirectories: true)
            try fm.createDirectory(atPath: configuration.cacheDir, withIntermediateDirectories: true)
        } catch {
            emit(.error(code: -1, message: "Could not create Soloist directories: \(error.localizedDescription)"))
            return
        }

        // Terminate any orphaned soloist left behind by a prior crash/force-quit
        // so `.lock` does not block `setup-api-key` or process startup.
        Self.terminateStaleSoloistIfNeeded(dataDir: configuration.dataDir)

        if let apiKey, !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            do {
                try Self.setupAPIKey(apiKey, dataDir: configuration.dataDir, binary: binary)
            } catch {
                emit(.error(code: -1, message: error.localizedDescription))
                return
            }
        }

        // Remove any stale ws.port before launching so we wait for the new instance.
        let wsPortURL = URL(fileURLWithPath: configuration.dataDir).appendingPathComponent("ws.port")
        try? fm.removeItem(at: wsPortURL)

        let proc = Process()
        proc.executableURL = binary
        let initialPercent = SoloistProtocol.volumePercent(from: configuration.initialVolume)
        proc.arguments = [
            "-n", configuration.deviceName,
            "--integrator-name", "PicoSpot",
            "-D", configuration.dataDir,
            "-C", configuration.cacheDir,
            "-z", "100",
            "-i", String(initialPercent),
            "-w", "127.0.0.1:0",
        ]

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        Self.attachLogReader(outPipe.fileHandleForReading) { [weak self] parsedID in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.deviceID = parsedID
                if self.isConnected {
                    self.emit(.connectionChanged(.connected, deviceID: parsedID))
                }
            }
        }
        Self.attachLogReader(errPipe.fileHandleForReading) { [weak self] parsedID in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.deviceID = parsedID
                if self.isConnected {
                    self.emit(.connectionChanged(.connected, deviceID: parsedID))
                }
            }
        }

        Self.attachTerminationHandler(to: proc) { [weak self] terminated, code in
            Task { @MainActor [weak self] in
                guard let self, self.process === terminated else { return }
                self.handleProcessExit(status: code)
            }
        }

        emit(.connectionChanged(.connecting, deviceID: nil))

        do {
            try proc.run()
            self.process = proc
        } catch {
            emit(.error(code: -1, message: EngineBridgeError.launchFailed(error.localizedDescription).localizedDescription))
            emit(.connectionChanged(.disconnected, deviceID: nil))
            return
        }

        startupTask = Task { [weak self] in
            guard let self else { return }
            await self.waitForWebSocketAndConnect(portFileURL: wsPortURL)
        }
    }

    func disconnect() {
        startupTask?.cancel()
        startupTask = nil
        receiveTask?.cancel()
        receiveTask = nil

        wsTask?.cancel(with: .normalClosure, reason: nil)
        wsTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil

        if let proc = process {
            process = nil
            if proc.isRunning {
                proc.terminate()
                let deadline = Date().addingTimeInterval(0.8)
                while proc.isRunning && Date() < deadline {
                    Thread.sleep(forTimeInterval: 0.02)
                }
                if proc.isRunning {
                    kill(proc.processIdentifier, SIGKILL)
                }
            }
        }

        isConnected = false
        isLoggedIn = false
        deviceID = nil
        lastTrackURI = nil
        lastDurationMs = 0
        currentPlaybackState = .stopped
    }

    func shutdown() {
        guard !isShutdown else { return }
        isShutdown = true
        onEvent = nil
        disconnect()
    }

    // MARK: Playback Controls

    @discardableResult
    func playURI(_ uri: String) -> Bool {
        guard isConnected else { return false }
        sendCommand("activate")
        sendCommand("play", extra: ["uri": uri])
        return true
    }

    @discardableResult
    func play() -> Bool {
        guard isConnected else { return false }
        sendCommand("play")
        return true
    }

    @discardableResult
    func pause() -> Bool {
        guard isConnected else { return false }
        sendCommand("pause")
        return true
    }

    @discardableResult
    func playPause() -> Bool {
        guard isConnected else { return false }
        if currentPlaybackState == .playing {
            sendCommand("pause")
        } else {
            sendCommand("play")
        }
        return true
    }

    @discardableResult
    func next() -> Bool {
        guard isConnected else { return false }
        sendCommand("skip_next")
        return true
    }

    @discardableResult
    func previous() -> Bool {
        guard isConnected else { return false }
        sendCommand("skip_prev")
        return true
    }

    @discardableResult
    func seek(positionMs: UInt32) -> Bool {
        guard isConnected else { return false }
        sendCommand("seek", extra: ["position_ms": Int(positionMs)])
        return true
    }

    @discardableResult
    func setVolume(_ volume: UInt16) -> Bool {
        guard isConnected else { return false }
        sendCommand("set_volume", extra: ["volume": SoloistProtocol.volumePercent(from: volume)])
        return true
    }

    @discardableResult
    func setShuffle(_ enabled: Bool) -> Bool {
        guard isConnected else { return false }
        sendCommand("set_shuffle", extra: ["enabled": enabled])
        return true
    }

    @discardableResult
    func setRepeat(_ mode: RepeatMode) -> Bool {
        guard isConnected else { return false }
        switch mode {
        case .off:
            sendCommand("set_repeat_track", extra: ["enabled": false])
            sendCommand("set_repeat_context", extra: ["enabled": false])
        case .context:
            sendCommand("set_repeat_track", extra: ["enabled": false])
            sendCommand("set_repeat_context", extra: ["enabled": true])
        case .track:
            sendCommand("set_repeat_context", extra: ["enabled": false])
            sendCommand("set_repeat_track", extra: ["enabled": true])
        }
        return true
    }

    // MARK: Internals

    private func emit(_ event: EngineEvent) {
        guard !isShutdown else { return }
        if case .playbackState(let state, _, _) = event {
            currentPlaybackState = state
        }
        onEvent?(event)
    }

    private func sendCommand(_ command: String, extra: [String: Any] = [:]) {
        guard let wsTask, let text = SoloistProtocol.encodeCommand(command, extra: extra) else { return }
        Self.sendWebSocketString(text, command: command, on: wsTask)
    }

    nonisolated private static func sendWebSocketString(_ text: String,
                                                        command: String,
                                                        on wsTask: URLSessionWebSocketTask) {
        wsTask.send(.string(text)) { error in
            if let error {
                fputs("[PicoSpot] Soloist WS send(\(command)) error: \(error.localizedDescription)\n", stderr)
            }
        }
    }

    private func waitForWebSocketAndConnect(portFileURL: URL) async {
        var port: Int?
        for _ in 0..<100 {
            if Task.isCancelled || isShutdown { return }
            if let raw = try? String(contentsOf: portFileURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int(raw), parsed > 0 {
                port = parsed
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }

        guard !Task.isCancelled, !isShutdown else { return }
        guard let port, let url = URL(string: "ws://127.0.0.1:\(port)") else {
            emit(.error(code: -1, message: "Timed out waiting for Spotify Soloist WebSocket server."))
            emit(.connectionChanged(.disconnected, deviceID: nil))
            return
        }

        let config = URLSessionConfiguration.ephemeral
        let session = URLSession(configuration: config)
        let task = session.webSocketTask(with: url)
        self.wsSession = session
        self.wsTask = task
        task.resume()

        if deviceID == nil || deviceID?.isEmpty == true {
            let deviceIDURL = URL(fileURLWithPath: configuration.dataDir).appendingPathComponent(".device_id")
            if let persistedID = try? String(contentsOf: deviceIDURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !persistedID.isEmpty {
                deviceID = persistedID
            }
        }

        isConnected = true
        emit(.connectionChanged(.connected, deviceID: deviceID))

        receiveTask = Task { [weak self] in
            guard let self else { return }
            await self.receiveLoop(task: task)
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled && !isShutdown {
            do {
                let message = try await task.receive()
                let text: String?
                switch message {
                case .string(let s): text = s
                case .data(let d): text = String(data: d, encoding: .utf8)
                @unknown default: text = nil
                }
                if let text {
                    handleWebSocketText(text)
                }
            } catch {
                if !Task.isCancelled && !isShutdown {
                    fputs("[PicoSpot] Soloist WS closed: \(error.localizedDescription)\n", stderr)
                    isConnected = false
                    emit(.connectionChanged(.disconnected, deviceID: nil))
                }
                break
            }
        }
    }

    private func handleWebSocketText(_ text: String) {
        let events = SoloistProtocol.parseEvents(
            from: text,
            lastTrackURI: &lastTrackURI,
            lastDurationMs: &lastDurationMs
        )
        for event in events {
            if case .authStateChanged(let loggedIn) = event {
                isLoggedIn = loggedIn
            }
            emit(event)
        }
    }

    nonisolated private static func attachTerminationHandler(
        to process: Process,
        onExit: @escaping @Sendable (Process, Int32) -> Void
    ) {
        process.terminationHandler = { terminated in
            onExit(terminated, terminated.terminationStatus)
        }
    }

    nonisolated private static func attachLogReader(
        _ handle: FileHandle,
        onDeviceID: @escaping @Sendable (String) -> Void
    ) {
        handle.readabilityHandler = { fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                return
            }
            guard let line = String(data: data, encoding: .utf8) else { return }
            fputs("[Soloist] \(line)", stderr)
            if let range = line.range(of: "device_id=") {
                let rest = line[range.upperBound...]
                let id = rest.prefix { !$0.isWhitespace && $0 != "," }
                if !id.isEmpty {
                    onDeviceID(String(id))
                }
            }
        }
    }

    private func handleProcessExit(status: Int32) {
        process = nil
        isConnected = false
        isLoggedIn = false
        if isShutdown { return }
        if status == 10 {
            emit(.error(code: 10, message: "Spotify Soloist build expired (90-day limit). Download the latest macOS build to continue."))
        } else if status != 0 && status != 15 {
            emit(.error(code: status, message: "Spotify Soloist exited (code \(status)). Check your Soloist API key."))
        }
        emit(.connectionChanged(.disconnected, deviceID: nil))
    }
}
