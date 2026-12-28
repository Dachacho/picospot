import Foundation
import Testing
@testable import PicoSpot

@Suite(.serialized) @MainActor struct EngineBridgeIntegrationTests {
    /// Launches a real fake `soloist` child process speaking RFC-6455 WebSocket
    /// on `127.0.0.1:0` and verifies the full `EngineBridge` lifecycle:
    /// `setup-api-key` via stdin, `.device_id` fallback, `ws.port` discovery,
    /// live WS event parsing (`auth_state`, `playback_state`, `options_changed`,
    /// `playback_changed` with nil position), outbound commands, and clean teardown.
    @Test func fullProcessAndWebSocketLifecycleIntegration() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picospot-int-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let binURL = root.appendingPathComponent("soloist")
        let keyCaptureURL = root.appendingPathComponent("captured_key.txt")
        let argsCaptureURL = root.appendingPathComponent("captured_args.txt")
        let cmdLogURL = root.appendingPathComponent("commands.jsonl")
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fakeSoloist = """
        #!/usr/bin/env python3
        import base64, hashlib, json, os, signal, socket, struct, sys

        if len(sys.argv) > 1 and sys.argv[1] == "setup-api-key":
            # Verify API key is never passed on argv
            assert "test-secret-key" not in " ".join(sys.argv), "API key leaked in argv!"
            key = sys.stdin.read().strip()
            with open(\(Self.pyString(keyCaptureURL.path)), "w") as f:
                f.write(key)
            sys.exit(0)

        with open(\(Self.pyString(argsCaptureURL.path)), "w") as f:
            f.write(" ".join(sys.argv))

        data_dir = sys.argv[sys.argv.index("-D") + 1]
        with open(os.path.join(data_dir, "soloist.pid"), "w") as f:
            f.write(str(os.getpid()))
        with open(os.path.join(data_dir, ".device_id"), "w") as f:
            f.write("fake-device-123")

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        port = srv.getsockname()[1]
        srv.listen(4)

        with open(os.path.join(data_dir, "ws.port"), "w") as f:
            f.write(str(port))

        running = True
        def handle_term(signum, frame):
            global running
            running = False
            try: srv.close()
            except Exception: pass
            sys.exit(0)
        signal.signal(signal.SIGTERM, handle_term)

        def send_text(conn, obj):
            data = json.dumps(obj).encode("utf-8")
            l = len(data)
            if l < 126:
                hdr = bytes([0x81, l])
            else:
                hdr = struct.pack("!BBH", 0x81, 126, l)
            conn.sendall(hdr + data)

        def recv_exact(conn, buf, n):
            while len(buf) < n:
                chunk = conn.recv(4096)
                if not chunk:
                    raise EOFError()
                buf += chunk
            return buf[:n], buf[n:]

        conn, _ = srv.accept()
        req = b""
        while b"\\r\\n\\r\\n" not in req:
            req += conn.recv(4096)
        hdr_part, left = req.split(b"\\r\\n\\r\\n", 1)
        ws_key = ""
        for line in hdr_part.decode().split("\\r\\n"):
            if line.lower().startswith("sec-websocket-key:"):
                ws_key = line.split(":", 1)[1].strip()
        accept = base64.b64encode(hashlib.sha1((ws_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        conn.sendall(
            f"HTTP/1.1 101 Switching Protocols\\r\\nUpgrade: websocket\\r\\nConnection: Upgrade\\r\\nSec-WebSocket-Accept: {accept}\\r\\n\\r\\n".encode()
        )

        # Emit realistic initial Soloist frames
        send_text(conn, {"type": "auth_state", "logged_in": True})
        send_text(conn, {
            "type": "playback_state",
            "status": "playing",
            "volume": 75,
            "position": {"position_ms": 12000},
            "options": {"shuffle": False, "repeat": "off"},
            "item": {
                "uri": "spotify:track:int1",
                "decorations": {
                    "identity": {"name": "Integration Song"},
                    "playback": {"duration_ms": 200000},
                    "creators": [{"entity": {"decorations": {"identity": {"name": "Test Band"}}}}],
                    "parent": {"entity": {"decorations": {"identity": {"name": "Test Album"}}}},
                    "visual_identity": {"cover": [{"url": "https://img.example/c.jpg", "size": "default"}]}
                }
            }
        })
        send_text(conn, {"type": "options_changed", "options": {"shuffle": True, "repeat": "track"}})
        # Partial options update: shuffle only; repeat must remain "track".
        send_text(conn, {"type": "options_changed", "options": {"shuffle": False}})
        send_text(conn, {"type": "playback_changed", "status": "paused"})

        while running:
            try:
                head, left = recv_exact(conn, left, 2)
                opcode = head[0] & 0x0F
                masked = bool(head[1] & 0x80)
                length = head[1] & 0x7F
                if length == 126:
                    ext, left = recv_exact(conn, left, 2)
                    length = struct.unpack("!H", ext)[0]
                mask_key = b""
                if masked:
                    mask_key, left = recv_exact(conn, left, 4)
                payload, left = recv_exact(conn, left, length)
                if masked:
                    payload = bytes(b ^ mask_key[i % 4] for i, b in enumerate(payload))
                if opcode == 8:
                    break
                if opcode == 1:
                    with open(\(Self.pyString(cmdLogURL.path)), "a") as f:
                        f.write(payload.decode("utf-8") + "\\n")
            except Exception:
                break
        """

        try fakeSoloist.write(to: binURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

        var events: [EngineEvent] = []
        let config = EngineConfiguration(
            deviceName: "PicoSpotTest",
            dataDir: dataDir.path,
            cacheDir: cacheDir.path,
            initialVolume: 52428,
            binaryURL: binURL
        )
        let bridge = EngineBridge(configuration: config) { event in
            events.append(event)
        }
        defer { bridge.shutdown() }

        // Updated volume must be used by the next engine launch.
        bridge.updateInitialVolume(32_768)
        bridge.start(apiKey: "test-secret-key")

        let gotPaused = await waitUntil(timeout: 12) {
            events.contains(.playbackState(.paused, positionMs: nil, durationMs: 200_000))
        }
        #expect(gotPaused)

        // 1. API key arrived via stdin and launch args reflect updateInitialVolume.
        let capturedKey = try String(contentsOf: keyCaptureURL, encoding: .utf8)
        #expect(capturedKey == "test-secret-key")
        let capturedArgs = try String(contentsOf: argsCaptureURL, encoding: .utf8)
        #expect(capturedArgs.contains("-i 50"))

        // 2. Device ID discovered from .device_id fallback
        #expect(bridge.isConnected)
        #expect(bridge.isLoggedIn)
        #expect(bridge.deviceID == "fake-device-123")
        #expect(events.contains(.connectionChanged(.connected, deviceID: "fake-device-123")))

        // 3. Initial events + options_changed + partial options + playback_changed(positionMs: nil)
        #expect(events.contains(.authStateChanged(loggedIn: true)))
        #expect(events.contains(.trackChanged(EngineTrack(
            uri: "spotify:track:int1",
            title: "Integration Song",
            artist: "Test Band",
            album: "Test Album",
            artworkURL: "https://img.example/c.jpg",
            durationMs: 200_000
        ))))
        #expect(events.contains(.playbackState(.playing, positionMs: 12_000, durationMs: 200_000)))
        #expect(events.contains(.modesChanged(shuffle: true, repeatMode: .track)))
        #expect(events.contains(.modesChanged(shuffle: false, repeatMode: .track)))
        #expect(events.contains(.playbackState(.paused, positionMs: nil, durationMs: 200_000)))

        // 4. Send outbound commands over real WebSocket
        #expect(bridge.playURI("spotify:track:xyz"))
        #expect(bridge.seek(positionMs: 42_000))
        #expect(bridge.setShuffle(false))
        #expect(bridge.setRepeat(.context))
        #expect(bridge.pause())

        let expectedCommands: Set<String> = [
            "activate", "play", "seek", "set_shuffle",
            "set_repeat_context", "set_repeat_track", "pause",
        ]
        var recordedCommands: [String] = []
        let commandsArrived = await waitUntil(timeout: 8) {
            guard let raw = try? String(contentsOf: cmdLogURL, encoding: .utf8) else { return false }
            let lines = raw.split(separator: "\n").map(String.init)
            recordedCommands = lines
            let names = Set(lines.compactMap { Self.commandName(from: $0) })
            return expectedCommands.isSubset(of: names)
        }
        #expect(commandsArrived)

        let commandNames: [String] = recordedCommands.compactMap { Self.commandName(from: $0) }
        #expect(commandNames.contains("activate"))
        #expect(commandNames.contains("play"))
        #expect(commandNames.contains("seek"))
        #expect(commandNames.contains("set_shuffle"))
        #expect(commandNames.contains("set_repeat_context"))
        #expect(commandNames.contains("set_repeat_track"))
        #expect(commandNames.contains("pause"))

        // Switching from track -> context must enable context before disabling track
        // so Soloist never emits an intermediate `.off` state.
        let contextIndex = try #require(commandNames.firstIndex(of: "set_repeat_context"))
        let trackIndex = try #require(commandNames.firstIndex(of: "set_repeat_track"))
        #expect(contextIndex < trackIndex)

        // 5. Shutdown terminates the child process cleanly
        let pidStr = try String(contentsOf: dataDir.appendingPathComponent("soloist.pid"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(Int32(pidStr))
        bridge.shutdown()
        #expect(!bridge.isConnected)
        let processExited = await waitUntil(timeout: 3) { kill(pid, 0) != 0 }
        #expect(processExited)
    }

    @Test func staleSoloistProcessIsTerminatedBeforeLaunch() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picospot-orphan-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        // Cache an immutable ad-hoc signed Mach-O executable literally named
        // `soloist` so Darwin `proc_pidpath` resolves its lastPathComponent as
        // "soloist" without invoking `/usr/bin/cc` on every test run. Compiling
        // to a per-process temp path and atomically renaming makes concurrent
        // runs safe.
        let orphanBinary = try Self.cachedOrphanSoloistBinary(fileManager: fm)
        let dummyLauncher = root.appendingPathComponent("dummy_soloist")
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let orphan = Process()
        orphan.executableURL = orphanBinary
        try orphan.run()
        let orphanPID = orphan.processIdentifier
        defer {
            if orphan.isRunning {
                kill(orphanPID, SIGKILL)
                orphan.waitUntilExit()
            }
        }
        // Confirm the orphan stays genuinely alive before EngineBridge starts.
        try await Task.sleep(for: .milliseconds(25))
        #expect(orphan.isRunning)

        try "\(orphanPID)\n".write(
            to: dataDir.appendingPathComponent("soloist.pid"),
            atomically: true,
            encoding: .utf8
        )

        let exitImmediately = "#!/bin/sh\nexit 0\n"
        try exitImmediately.write(to: dummyLauncher, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dummyLauncher.path)

        let config = EngineConfiguration(
            deviceName: "PicoSpotOrphanTest",
            dataDir: dataDir.path,
            cacheDir: cacheDir.path,
            initialVolume: 52428,
            binaryURL: dummyLauncher
        )
        let bridge = EngineBridge(configuration: config, onEvent: { _ in })
        defer { bridge.shutdown() }

        bridge.start(apiKey: nil)

        // Bounded check (do not hang 30s if cleanup is broken; cleanup is
        // synchronous before launch so healthy runs pass immediately).
        let terminated = await waitUntil(timeout: 1.5) { !orphan.isRunning }
        // Orphaned `soloist` must have been terminated before launch.
        #expect(terminated)
    }

    @Test func setupAPIKeyDrainsLargeStdoutAndStderrWithoutDeadlock() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picospot-key-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let binURL = root.appendingPathComponent("fake-soloist")
        let keyCaptureURL = root.appendingPathComponent("captured_key.txt")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let script = """
        #!/usr/bin/env python3
        import sys

        assert "large-key" not in " ".join(sys.argv), "API key leaked in argv!"
        key = sys.stdin.read().strip()
        with open(\(Self.pyString(keyCaptureURL.path)), "w") as f:
            f.write(key)
        sys.stdout.write("o" * 200000)
        sys.stdout.flush()
        sys.stderr.write("stderr line\\n" * 20000)
        sys.stderr.flush()
        sys.exit(0)
        """
        try script.write(to: binURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

        let outcome: String? = await withTaskGroup(of: String?.self, returning: String?.self) { group in
            group.addTask {
                do {
                    try await Task.detached(priority: .userInitiated) {
                        try EngineBridge.setupAPIKey(
                            "large-key",
                            dataDir: dataDir.path,
                            binary: binURL
                        )
                    }.value
                    return nil
                } catch {
                    return error.localizedDescription
                }
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(8))
                return "timed out"
            }
            let first = await group.next() ?? "timed out"
            group.cancelAll()
            return first
        }

        #expect(outcome == nil)
        let capturedKey = try String(contentsOf: keyCaptureURL, encoding: .utf8)
        #expect(capturedKey == "large-key")
    }

    @Test func webSocketHandshakeIsVerifiedAndReconnectsAfterUnexpectedClose() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picospot-ws-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let binURL = root.appendingPathComponent("soloist")
        let acceptedMarker = root.appendingPathComponent("accepted.txt")
        let handshakeGate = root.appendingPathComponent("handshake_go.txt")
        let closeGate = root.appendingPathComponent("close_first.txt")
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let fakeSoloist = """
        #!/usr/bin/env python3
        import base64, hashlib, json, os, signal, socket, struct, sys, time

        data_dir = sys.argv[sys.argv.index("-D") + 1]
        with open(os.path.join(data_dir, "soloist.pid"), "w") as f:
            f.write(str(os.getpid()))
        with open(os.path.join(data_dir, ".device_id"), "w") as f:
            f.write("reconnect-device")

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        port = srv.getsockname()[1]
        srv.listen(4)
        with open(os.path.join(data_dir, "ws.port"), "w") as f:
            f.write(str(port))

        running = True
        def handle_term(signum, frame):
            global running
            running = False
            try: srv.close()
            except Exception: pass
            sys.exit(0)
        signal.signal(signal.SIGTERM, handle_term)

        def send_text(conn, obj):
            data = json.dumps(obj).encode("utf-8")
            l = len(data)
            if l < 126:
                hdr = bytes([0x81, l])
            else:
                hdr = struct.pack("!BBH", 0x81, 126, l)
            conn.sendall(hdr + data)

        def read_request(conn):
            req = b""
            while b"\\r\\n\\r\\n" not in req:
                chunk = conn.recv(4096)
                if not chunk:
                    raise EOFError()
                req += chunk
            hdr_part, _ = req.split(b"\\r\\n\\r\\n", 1)
            ws_key = ""
            for line in hdr_part.decode().split("\\r\\n"):
                if line.lower().startswith("sec-websocket-key:"):
                    ws_key = line.split(":", 1)[1].strip()
            return base64.b64encode(
                hashlib.sha1((ws_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()
            ).decode()

        def complete_handshake(conn, accept):
            conn.sendall(
                f"HTTP/1.1 101 Switching Protocols\\r\\nUpgrade: websocket\\r\\nConnection: Upgrade\\r\\nSec-WebSocket-Accept: {accept}\\r\\n\\r\\n".encode()
            )

        # First connection: hold the HTTP 101 handshake until the test verifies
        # EngineBridge does not report connected before the socket is actually open,
        # and hold closing until the test confirms the first connection is active.
        try:
            conn, _ = srv.accept()
            accept = read_request(conn)
            with open(\(Self.pyString(acceptedMarker.path)), "w") as f:
                f.write("accepted")
            deadline = time.monotonic() + 8.0
            while running and time.monotonic() < deadline and not os.path.exists(\(Self.pyString(handshakeGate.path))):
                time.sleep(0.01)
            complete_handshake(conn, accept)
            send_text(conn, {"type": "auth_state", "logged_in": True})
            send_text(conn, {
                "type": "playback_state",
                "status": "playing",
                "position": {"position_ms": 1000},
                "item": {"uri": "spotify:track:first", "duration_ms": 111000}
            })
            deadline = time.monotonic() + 8.0
            while running and time.monotonic() < deadline and not os.path.exists(\(Self.pyString(closeGate.path))):
                time.sleep(0.01)
            conn.close()
        except Exception:
            pass

        # Second connection: EngineBridge should reconnect while the process
        # is still running.
        try:
            conn2, _ = srv.accept()
            accept2 = read_request(conn2)
            complete_handshake(conn2, accept2)
            send_text(conn2, {"type": "auth_state", "logged_in": True})
            send_text(conn2, {
                "type": "playback_state",
                "status": "playing",
                "position": {"position_ms": 2000},
                "item": {"uri": "spotify:track:second", "duration_ms": 222000}
            })
            while running:
                conn2.settimeout(0.2)
                try:
                    data = conn2.recv(4096)
                    if not data:
                        break
                except socket.timeout:
                    continue
                except Exception:
                    break
        except Exception:
            pass
        """
        try fakeSoloist.write(to: binURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

        var events: [EngineEvent] = []
        let config = EngineConfiguration(
            deviceName: "PicoSpotReconnectTest",
            dataDir: dataDir.path,
            cacheDir: cacheDir.path,
            initialVolume: 52428,
            binaryURL: binURL
        )
        let bridge = EngineBridge(configuration: config) { event in
            events.append(event)
        }
        defer { bridge.shutdown() }

        bridge.start(apiKey: nil)

        let accepted = await waitUntil(timeout: 10) {
            fm.fileExists(atPath: acceptedMarker.path)
        }
        #expect(accepted)
        // The server accepted TCP and read the upgrade request but has not sent
        // HTTP 101 yet; EngineBridge must still report disconnected.
        #expect(!bridge.isConnected)
        try "go".write(to: handshakeGate, atomically: true, encoding: .utf8)

        let sawFirst = await waitUntil(timeout: 10) {
            events.contains(.playbackState(.playing, positionMs: 1000, durationMs: 111_000))
        }
        #expect(sawFirst)
        #expect(bridge.isConnected)
        #expect(events.contains(.connectionChanged(.connected, deviceID: "reconnect-device")))
        try "close".write(to: closeGate, atomically: true, encoding: .utf8)

        let sawReconnect = await waitUntil(timeout: 10) {
            events.contains(.playbackState(.playing, positionMs: 2000, durationMs: 222_000))
        }
        #expect(sawReconnect)
        #expect(bridge.isConnected)
        #expect(!events.contains(.connectionChanged(.disconnected, deviceID: nil)))
    }

    @Test func processExitReportsRealErrorAndCancelsStartupWait() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picospot-exit-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let launcher = root.appendingPathComponent("soloist")
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        try "#!/bin/sh\nexit 10\n".write(to: launcher, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: launcher.path)

        var events: [EngineEvent] = []
        let config = EngineConfiguration(
            deviceName: "PicoSpotExitTest",
            dataDir: dataDir.path,
            cacheDir: cacheDir.path,
            initialVolume: 52428,
            binaryURL: launcher
        )
        let bridge = EngineBridge(configuration: config) { event in
            events.append(event)
        }
        defer { bridge.shutdown() }

        bridge.start(apiKey: nil)

        let sawExitError = await waitUntil(timeout: 8) {
            events.contains(.error(
                code: 10,
                message: "Spotify Soloist build expired (90-day limit). Download the latest macOS build to continue."
            ))
        }
        #expect(sawExitError)
        #expect(events.contains(.connectionChanged(.disconnected, deviceID: nil)))
        #expect(!bridge.isConnected)

        try await Task.sleep(for: .milliseconds(120))
        let timeoutOverwroteExit = events.contains { event in
            if case .error(let code, let message) = event {
                return code == -1 && message.contains("Timed out waiting")
            }
            return false
        }
        #expect(!timeoutOverwroteExit)
    }

    @Test func deviceIDWrittenAfterAuthIsDiscoveredAndActivateSendsOnlyActivateCommand() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picospot-auth-dev-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        let binURL = root.appendingPathComponent("soloist")
        let cmdLogURL = root.appendingPathComponent("commands.jsonl")
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        // Unlike the normal startup test, `.device_id` does NOT exist when WS opens;
        // Soloist writes `.device_id` right before emitting `auth_state(logged_in=True)`.
        let fakeSoloist = """
        #!/usr/bin/env python3
        import base64, hashlib, json, os, signal, socket, struct, sys

        data_dir = sys.argv[sys.argv.index("-D") + 1]
        with open(os.path.join(data_dir, "soloist.pid"), "w") as f:
            f.write(str(os.getpid()))

        srv = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        srv.bind(("127.0.0.1", 0))
        port = srv.getsockname()[1]
        srv.listen(4)
        with open(os.path.join(data_dir, "ws.port"), "w") as f:
            f.write(str(port))

        running = True
        def handle_term(signum, frame):
            global running
            running = False
            try: srv.close()
            except Exception: pass
            sys.exit(0)
        signal.signal(signal.SIGTERM, handle_term)

        def send_text(conn, obj):
            data = json.dumps(obj).encode("utf-8")
            l = len(data)
            hdr = bytes([0x81, l]) if l < 126 else struct.pack("!BBH", 0x81, 126, l)
            conn.sendall(hdr + data)

        def recv_exact(conn, buf, n):
            while len(buf) < n:
                chunk = conn.recv(4096)
                if not chunk:
                    raise EOFError()
                buf += chunk
            return buf[:n], buf[n:]

        conn, _ = srv.accept()
        req = b""
        while b"\\r\\n\\r\\n" not in req:
            req += conn.recv(4096)
        hdr_part, left = req.split(b"\\r\\n\\r\\n", 1)
        ws_key = ""
        for line in hdr_part.decode().split("\\r\\n"):
            if line.lower().startswith("sec-websocket-key:"):
                ws_key = line.split(":", 1)[1].strip()
        accept = base64.b64encode(hashlib.sha1((ws_key + "258EAFA5-E914-47DA-95CA-C5AB0DC85B11").encode()).digest()).decode()
        conn.sendall(
            f"HTTP/1.1 101 Switching Protocols\\r\\nUpgrade: websocket\\r\\nConnection: Upgrade\\r\\nSec-WebSocket-Accept: {accept}\\r\\n\\r\\n".encode()
        )

        # Write `.device_id` only at login time (after WS handshake).
        with open(os.path.join(data_dir, ".device_id"), "w") as f:
            f.write("late-device-456")
        send_text(conn, {"type": "auth_state", "logged_in": True})

        while running:
            try:
                head, left = recv_exact(conn, left, 2)
                opcode = head[0] & 0x0F
                masked = bool(head[1] & 0x80)
                length = head[1] & 0x7F
                if length == 126:
                    ext, left = recv_exact(conn, left, 2)
                    length = struct.unpack("!H", ext)[0]
                mask_key = b""
                if masked:
                    mask_key, left = recv_exact(conn, left, 4)
                payload, left = recv_exact(conn, left, length)
                if masked:
                    payload = bytes(b ^ mask_key[i % 4] for i, b in enumerate(payload))
                if opcode == 8:
                    break
                if opcode == 1:
                    with open(\(Self.pyString(cmdLogURL.path)), "a") as f:
                        f.write(payload.decode("utf-8") + "\\n")
            except Exception:
                break
        """
        try fakeSoloist.write(to: binURL, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: binURL.path)

        var events: [EngineEvent] = []
        let config = EngineConfiguration(
            deviceName: "PicoSpotLateDeviceTest",
            dataDir: dataDir.path,
            cacheDir: cacheDir.path,
            initialVolume: 52428,
            binaryURL: binURL
        )
        let bridge = EngineBridge(configuration: config) { event in
            events.append(event)
        }
        defer { bridge.shutdown() }

        bridge.start(apiKey: nil)

        let discovered = await waitUntil(timeout: 10) {
            bridge.isLoggedIn && bridge.deviceID == "late-device-456"
        }
        #expect(discovered)
        #expect(events.contains(.connectionChanged(.connected, deviceID: "late-device-456")))

        // Explicit `activate()` must send only `activate` (never a standalone `play`).
        #expect(bridge.activate())
        var commands: [String] = []
        let gotActivate = await waitUntil(timeout: 5) {
            guard let raw = try? String(contentsOf: cmdLogURL, encoding: .utf8) else { return false }
            commands = raw.split(separator: "\n").compactMap { Self.commandName(from: String($0)) }
            return commands.contains("activate")
        }
        #expect(gotActivate)
        #expect(commands == ["activate"])
    }

    private func waitUntil(timeout: TimeInterval,
                           poll: Duration = .milliseconds(10),
                           condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if condition() { return true }
            try? await Task.sleep(for: poll)
        }
        return condition()
    }

    private static func commandName(from line: String) -> String? {
        guard let data = line.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["command"] as? String
    }

    private static func cachedOrphanSoloistBinary(fileManager fm: FileManager) throws -> URL {
        let cacheDir = fm.temporaryDirectory.appendingPathComponent("picospot-test-orphan-soloist-v1", isDirectory: true)
        let cachedBinary = cacheDir.appendingPathComponent("soloist")
        if fm.isExecutableFile(atPath: cachedBinary.path) {
            return cachedBinary
        }
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        let unique = UUID().uuidString
        let srcURL = cacheDir.appendingPathComponent("soloist-\(unique).c")
        let tmpBinURL = cacheDir.appendingPathComponent("soloist-\(unique)")
        defer {
            try? fm.removeItem(at: srcURL)
            try? fm.removeItem(at: tmpBinURL)
        }
        try "#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n".write(
            to: srcURL,
            atomically: true,
            encoding: .utf8
        )
        let cc = Process()
        cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
        cc.arguments = [srcURL.path, "-o", tmpBinURL.path]
        try cc.run()
        cc.waitUntilExit()
        #expect(cc.terminationStatus == 0)
        // Atomic replace ensures parallel workers never execute a half-written binary.
        _ = rename(tmpBinURL.path, cachedBinary.path)
        return cachedBinary
    }

    private static func pyString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
