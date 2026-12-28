import Darwin
import Foundation

private final class LockedDataBox: @unchecked Sendable {
    private let lock = NSLock()
    private var value = Data()

    func set(_ data: Data) {
        lock.lock()
        value = data
        lock.unlock()
    }

    func get() -> Data {
        lock.lock()
        defer { lock.unlock() }
        return value
    }
}

private final class ProcessBox: @unchecked Sendable {
    let process: Process

    init(_ process: Process) {
        self.process = process
    }
}

private final class WebSocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
    private let onOpen: @Sendable (URLSessionWebSocketTask) -> Void
    private let onClose: @Sendable (URLSessionWebSocketTask) -> Void
    private let onComplete: @Sendable (URLSessionWebSocketTask, Error?) -> Void

    init(onOpen: @escaping @Sendable (URLSessionWebSocketTask) -> Void,
         onClose: @escaping @Sendable (URLSessionWebSocketTask) -> Void,
         onComplete: @escaping @Sendable (URLSessionWebSocketTask, Error?) -> Void) {
        self.onOpen = onOpen
        self.onClose = onClose
        self.onComplete = onComplete
    }

    func urlSession(_ session: URLSession,
                    webSocketTask: URLSessionWebSocketTask,
                    didOpenWithProtocol protocol: String?) {
        onOpen(webSocketTask)
    }

    func urlSession(_ session: URLSession,
                    webSocketTask: URLSessionWebSocketTask,
                    didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
                    reason: Data?) {
        onClose(webSocketTask)
    }

    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    didCompleteWithError error: Error?) {
        guard let wsTask = task as? URLSessionWebSocketTask else { return }
        onComplete(wsTask, error)
    }
}

/// Manages the local headless Spotify Soloist process and communicates with it
/// over its local loopback WebSocket API (`--ws 127.0.0.1:0`).
@MainActor
final class EngineBridge {
    private var configuration: EngineConfiguration
    private var onEvent: ((EngineEvent) -> Void)?

    private var process: Process?
    private var wsTask: URLSessionWebSocketTask?
    private var wsSession: URLSession?
    private var wsDelegate: WebSocketDelegate?
    private var startupTask: Task<Void, Never>?
    private var receiveTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var handshakeTimeoutTask: Task<Void, Never>?
    private var reconnectAttempt = 0
    private var currentPort: Int?
    private var wsPortFileURL: URL?
    private static let maxReconnectAttempts = 3

    private var isShutdown = false
    private(set) var isConnected = false
    private(set) var isLoggedIn = false
    private(set) var deviceID: String?

    private var currentPlaybackState: PlaybackState = .stopped
    private var lastTrackURI: String?
    private var lastDurationMs: UInt32 = 0
    private var lastShuffle = false
    private var lastRepeatMode: RepeatMode = .off

    init(configuration: EngineConfiguration = .default,
         onEvent: @escaping (EngineEvent) -> Void) {
        self.configuration = configuration
        self.onEvent = onEvent
    }

    func updateInitialVolume(_ volume: UInt16) {
        configuration.initialVolume = volume
    }

    // MARK: Binary discovery & API key setup

    nonisolated static func findSoloistBinary() -> URL? {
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

    nonisolated static func setupAPIKey(_ apiKey: String,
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
        proc.standardOutput = FileHandle.nullDevice
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            throw EngineBridgeError.apiKeySetupFailed(error.localizedDescription)
        }

        // Close our write end so the background stderr drain reaches EOF when the child exits.
        try? errPipe.fileHandleForWriting.close()

        let errorData = LockedDataBox()
        let drainGroup = DispatchGroup()
        drainGroup.enter()
        DispatchQueue.global(qos: .utility).async {
            let data = errPipe.fileHandleForReading.readDataToEndOfFile()
            errorData.set(data)
            drainGroup.leave()
        }

        if let data = "\(apiKey.trimmingCharacters(in: .whitespacesAndNewlines))\n".data(using: .utf8) {
            stdinPipe.fileHandleForWriting.write(data)
        }
        try? stdinPipe.fileHandleForWriting.close()
        proc.waitUntilExit()
        drainGroup.wait()

        guard proc.terminationStatus == 0 else {
            let errText = String(data: errorData.get(), encoding: .utf8)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            throw EngineBridgeError.apiKeySetupFailed(errText.isEmpty ? "Exit code \(proc.terminationStatus)" : errText)
        }
    }

    nonisolated private static func terminateStaleSoloistIfNeeded(dataDir: String) {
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

        let configuration = self.configuration
        let binaryURL = binary
        let trimmedKey = apiKey?.trimmingCharacters(in: .whitespacesAndNewlines)
        let wsPortURL = URL(fileURLWithPath: configuration.dataDir).appendingPathComponent("ws.port")
        try? fm.removeItem(at: wsPortURL)
        self.wsPortFileURL = wsPortURL
        self.currentPort = nil
        emit(.connectionChanged(.connecting, deviceID: nil))

        startupTask = Task { [weak self] in
            guard let self else { return }

            // Blocking subprocess waits run off the main actor so UI stays responsive.
            let setupError: String? = await Task.detached(priority: .userInitiated) {
                // Terminate any orphaned soloist left behind by a prior crash/force-quit
                // so `.lock` does not block `setup-api-key` or process startup.
                Self.terminateStaleSoloistIfNeeded(dataDir: configuration.dataDir)

                if let key = trimmedKey, !key.isEmpty {
                    do {
                        try Self.setupAPIKey(key, dataDir: configuration.dataDir, binary: binaryURL)
                    } catch {
                        return error.localizedDescription
                    }
                }
                return nil
            }.value

            guard !Task.isCancelled, !self.isShutdown else { return }

            if let setupError {
                self.emit(.error(code: -1, message: setupError))
                self.emit(.connectionChanged(.disconnected, deviceID: nil))
                return
            }

            // Remove any stale ws.port right before launching so we wait for the new instance.
            try? FileManager.default.removeItem(at: wsPortURL)

            let proc = Process()
            proc.executableURL = binaryURL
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

            Self.attachTerminationHandler(to: proc) { [weak self] terminated, code in
                Task { @MainActor [weak self] in
                    guard let self, self.process === terminated else { return }
                    self.handleProcessExit(status: code)
                }
            }
            Self.attachLogReader(outPipe.fileHandleForReading) { [weak self] parsedID in
                Task { @MainActor [weak self] in
                    guard let self, self.process === proc else { return }
                    let changed = self.deviceID != parsedID
                    self.deviceID = parsedID
                    if self.isConnected && changed {
                        self.emit(.connectionChanged(.connected, deviceID: parsedID))
                    }
                }
            }
            Self.attachLogReader(errPipe.fileHandleForReading) { [weak self] parsedID in
                Task { @MainActor [weak self] in
                    guard let self, self.process === proc else { return }
                    let changed = self.deviceID != parsedID
                    self.deviceID = parsedID
                    if self.isConnected && changed {
                        self.emit(.connectionChanged(.connected, deviceID: parsedID))
                    }
                }
            }

            self.process = proc

            do {
                try proc.run()
            } catch {
                self.process = nil
                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil
                self.emit(.error(code: -1, message: EngineBridgeError.launchFailed(error.localizedDescription).localizedDescription))
                self.emit(.connectionChanged(.disconnected, deviceID: nil))
                return
            }

            await self.waitForWebSocketAndConnect(portFileURL: wsPortURL)
        }
    }

    func disconnect() {
        stopEngine(terminateSynchronously: false)
    }

    private func stopEngine(terminateSynchronously: Bool) {
        startupTask?.cancel()
        startupTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        reconnectAttempt = 0
        wsPortFileURL = nil
        currentPort = nil

        let oldTask = wsTask
        let oldSession = wsSession
        wsTask = nil
        wsSession = nil
        wsDelegate = nil
        oldTask?.cancel(with: .normalClosure, reason: nil)
        oldSession?.invalidateAndCancel()

        if let proc = process {
            process = nil
            Self.stopProcess(proc, waitSynchronously: terminateSynchronously)
        }

        isConnected = false
        isLoggedIn = false
        deviceID = nil
        lastTrackURI = nil
        lastDurationMs = 0
        lastShuffle = false
        lastRepeatMode = .off
        currentPlaybackState = .stopped
    }

    func shutdown() {
        guard !isShutdown else { return }
        isShutdown = true
        onEvent = nil
        stopEngine(terminateSynchronously: true)
    }

    nonisolated private static func stopProcess(_ proc: Process, waitSynchronously: Bool) {
        guard proc.isRunning else { return }
        proc.terminate()
        if waitSynchronously {
            let deadline = Date().addingTimeInterval(0.8)
            while proc.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.02)
            }
            if proc.isRunning {
                kill(proc.processIdentifier, SIGKILL)
            }
            return
        }

        let pid = proc.processIdentifier
        let box = ProcessBox(proc)
        Task.detached(priority: .utility) {
            let deadline = Date().addingTimeInterval(0.8)
            while box.process.isRunning && Date() < deadline {
                try? await Task.sleep(for: .milliseconds(20))
            }
            if box.process.isRunning {
                kill(pid, SIGKILL)
            }
        }
    }

    // MARK: Playback Controls

    @discardableResult
    func activate() -> Bool {
        guard isConnected else { return false }
        sendCommand("activate")
        return true
    }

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
        lastShuffle = enabled
        return true
    }

    @discardableResult
    func setRepeat(_ mode: RepeatMode) -> Bool {
        guard isConnected else { return false }
        for command in SoloistProtocol.repeatCommands(from: lastRepeatMode, to: mode) {
            sendCommand(command.command, extra: ["enabled": command.enabled])
        }
        lastRepeatMode = mode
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
        Self.sendWebSocketString(text, command: command, on: wsTask) { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, self.wsTask === wsTask, !self.isShutdown else { return }
                fputs("[PicoSpot] Soloist WS send(\(command)) error: \(error.localizedDescription)\n", stderr)
                self.handleWebSocketFailure(task: wsTask, reason: "send(\(command)) failed")
            }
        }
    }

    nonisolated private static func sendWebSocketString(
        _ text: String,
        command: String,
        on wsTask: URLSessionWebSocketTask,
        onFailure: @escaping @Sendable (Error) -> Void
    ) {
        wsTask.send(.string(text)) { error in
            if let error {
                onFailure(error)
            }
        }
    }

    private func waitForWebSocketAndConnect(portFileURL: URL) async {
        var port: Int?
        for _ in 0..<500 {
            if Task.isCancelled || isShutdown { return }
            if let raw = try? String(contentsOf: portFileURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let parsed = Int(raw), parsed > 0 {
                port = parsed
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
        }

        guard !Task.isCancelled, !isShutdown else { return }
        guard let port, let url = URL(string: "ws://127.0.0.1:\(port)") else {
            emit(.error(code: -1, message: "Timed out waiting for Spotify Soloist WebSocket server."))
            emit(.connectionChanged(.disconnected, deviceID: nil))
            return
        }

        wsPortFileURL = portFileURL
        connectWebSocket(url: url, port: port)
    }

    private func connectWebSocket(url: URL, port: Int) {
        guard !isShutdown else { return }
        teardownSocket()

        if deviceID == nil || deviceID?.isEmpty == true,
           let persistedID = readPersistedDeviceID() {
            deviceID = persistedID
        }

        let config = URLSessionConfiguration.ephemeral
        let delegate = WebSocketDelegate(
            onOpen: { [weak self] task in
                Task { @MainActor [weak self] in
                    self?.handleWebSocketOpened(task: task)
                }
            },
            onClose: { [weak self] task in
                Task { @MainActor [weak self] in
                    self?.handleWebSocketFailure(task: task, reason: "WebSocket closed")
                }
            },
            onComplete: { [weak self] task, error in
                guard let error else { return }
                let message = error.localizedDescription
                Task { @MainActor [weak self] in
                    self?.handleWebSocketFailure(task: task, reason: message)
                }
            }
        )
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.webSocketTask(with: url)
        self.wsDelegate = delegate
        self.wsSession = session
        self.wsTask = task
        self.currentPort = port
        task.resume()

        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            guard !Task.isCancelled, let self else { return }
            guard self.wsTask === task, !self.isConnected else { return }
            self.handleWebSocketFailure(task: task, reason: "WebSocket handshake timed out")
        }
    }

    private func teardownSocket() {
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        let oldTask = wsTask
        let oldSession = wsSession
        wsTask = nil
        wsSession = nil
        wsDelegate = nil
        oldTask?.cancel(with: .normalClosure, reason: nil)
        oldSession?.invalidateAndCancel()
    }

    private func handleWebSocketOpened(task: URLSessionWebSocketTask) {
        guard !isShutdown, wsTask === task, process?.isRunning == true else { return }
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        reconnectAttempt = 0
        let wasConnected = isConnected
        isConnected = true
        if !wasConnected {
            emit(.connectionChanged(.connected, deviceID: deviceID))
        }
        if receiveTask == nil {
            receiveTask = Task { [weak self] in
                guard let self else { return }
                await self.receiveLoop(task: task)
            }
        }
    }

    private func receiveLoop(task: URLSessionWebSocketTask) async {
        while !Task.isCancelled && !isShutdown {
            do {
                let message = try await task.receive()
                guard !Task.isCancelled, !isShutdown, wsTask === task else { return }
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
                if Task.isCancelled || isShutdown || wsTask !== task {
                    return
                }
                fputs("[PicoSpot] Soloist WS closed: \(error.localizedDescription)\n", stderr)
                handleWebSocketFailure(task: task, reason: error.localizedDescription)
                return
            }
        }
    }

    private func handleWebSocketFailure(task: URLSessionWebSocketTask, reason: String) {
        guard wsTask === task, !isShutdown else { return }
        teardownSocket()
        isConnected = false

        guard let proc = process, proc.isRunning else {
            reconnectAttempt = 0
            emit(.connectionChanged(.disconnected, deviceID: nil))
            return
        }

        if reconnectAttempt < Self.maxReconnectAttempts {
            reconnectAttempt += 1
            scheduleReconnect()
        } else {
            reconnectAttempt = 0
            fputs("[PicoSpot] Soloist WS reconnect failed after \(Self.maxReconnectAttempts) attempts: \(reason)\n", stderr)
            emit(.connectionChanged(.disconnected, deviceID: nil))
        }
    }

    private func scheduleReconnect() {
        guard reconnectTask == nil else { return }
        let attempt = reconnectAttempt
        reconnectTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(for: .milliseconds(200 * attempt))
            guard !Task.isCancelled, !self.isShutdown, self.process?.isRunning == true else {
                if !Task.isCancelled && !self.isShutdown {
                    self.reconnectTask = nil
                    self.reconnectAttempt = 0
                    self.emit(.connectionChanged(.disconnected, deviceID: nil))
                }
                return
            }
            self.reconnectTask = nil
            let port: Int?
            if let currentPort = self.currentPort {
                port = currentPort
            } else if let fileURL = self.wsPortFileURL,
                      let raw = try? String(contentsOf: fileURL, encoding: .utf8)
                        .trimmingCharacters(in: .whitespacesAndNewlines),
                      let parsed = Int(raw), parsed > 0 {
                port = parsed
            } else {
                port = nil
            }
            guard let port, let url = URL(string: "ws://127.0.0.1:\(port)") else {
                self.reconnectAttempt = 0
                self.emit(.connectionChanged(.disconnected, deviceID: nil))
                return
            }
            self.connectWebSocket(url: url, port: port)
        }
    }

    private func readPersistedDeviceID() -> String? {
        let deviceIDURL = URL(fileURLWithPath: configuration.dataDir).appendingPathComponent(".device_id")
        guard let persistedID = try? String(contentsOf: deviceIDURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !persistedID.isEmpty else {
            return nil
        }
        return persistedID
    }

    private func handleWebSocketText(_ text: String) {
        let events = SoloistProtocol.parseEvents(
            from: text,
            lastTrackURI: &lastTrackURI,
            lastDurationMs: &lastDurationMs,
            lastShuffle: &lastShuffle,
            lastRepeatMode: &lastRepeatMode
        )
        for event in events {
            if case .authStateChanged(let loggedIn) = event {
                isLoggedIn = loggedIn
                if loggedIn, (deviceID == nil || deviceID?.isEmpty == true),
                   let persistedID = readPersistedDeviceID() {
                    deviceID = persistedID
                    if isConnected {
                        emit(.connectionChanged(.connected, deviceID: persistedID))
                    }
                }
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

    nonisolated static func parseDeviceID(from line: String) -> String? {
        guard let range = line.range(of: "device_id=") else { return nil }
        let rest = line[range.upperBound...]
        let id = rest.prefix { !$0.isWhitespace && $0 != "," }
        return id.isEmpty ? nil : String(id)
    }

    nonisolated static func attachLogReader(
        _ handle: FileHandle,
        onDeviceID: @escaping @Sendable (String) -> Void
    ) {
        let buffer = LogLineBuffer()
        handle.readabilityHandler = { fh in
            let data = fh.availableData
            if data.isEmpty {
                fh.readabilityHandler = nil
                if let remainder = buffer.takeRemainder() {
                    processLogLine(remainder, onDeviceID: onDeviceID)
                }
                return
            }
            for line in buffer.append(data) {
                processLogLine(line, onDeviceID: onDeviceID)
            }
        }
    }

    nonisolated private static func processLogLine(
        _ line: String,
        onDeviceID: @Sendable (String) -> Void
    ) {
        fputs("[Soloist] \(line)\n", stderr)
        if let id = parseDeviceID(from: line) {
            onDeviceID(id)
        }
    }

    private func handleProcessExit(status: Int32) {
        startupTask?.cancel()
        startupTask = nil
        receiveTask?.cancel()
        receiveTask = nil
        reconnectTask?.cancel()
        reconnectTask = nil
        handshakeTimeoutTask?.cancel()
        handshakeTimeoutTask = nil
        let oldTask = wsTask
        let oldSession = wsSession
        wsTask = nil
        wsSession = nil
        wsDelegate = nil
        oldTask?.cancel(with: .normalClosure, reason: nil)
        oldSession?.invalidateAndCancel()
        reconnectAttempt = 0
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
