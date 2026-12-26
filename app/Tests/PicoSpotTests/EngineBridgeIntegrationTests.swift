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

        bridge.start(apiKey: "test-secret-key")

        // Wait up to 5s for WS events to arrive
        let deadline = Date().addingTimeInterval(5.0)
        while Date() < deadline {
            if events.contains(.playbackState(.paused, positionMs: nil, durationMs: 200_000)) {
                break
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        // 1. API key arrived via stdin
        let capturedKey = try String(contentsOf: keyCaptureURL, encoding: .utf8)
        #expect(capturedKey == "test-secret-key")

        // 2. Device ID discovered from .device_id fallback
        #expect(bridge.isConnected)
        #expect(bridge.isLoggedIn)
        #expect(bridge.deviceID == "fake-device-123")
        #expect(events.contains(.connectionChanged(.connected, deviceID: "fake-device-123")))

        // 3. Initial events + options_changed + playback_changed(positionMs: nil)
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
        #expect(events.contains(.playbackState(.paused, positionMs: nil, durationMs: 200_000)))

        // 4. Send outbound commands over real WebSocket
        #expect(bridge.playURI("spotify:track:xyz"))
        #expect(bridge.seek(positionMs: 42_000))
        #expect(bridge.setShuffle(false))
        #expect(bridge.setRepeat(.context))
        #expect(bridge.pause())

        let cmdDeadline = Date().addingTimeInterval(3.0)
        var recordedCommands: [String] = []
        while Date() < cmdDeadline {
            if let raw = try? String(contentsOf: cmdLogURL, encoding: .utf8) {
                let lines = raw.split(separator: "\n").map(String.init)
                if lines.count >= 6 {
                    recordedCommands = lines
                    break
                }
            }
            try await Task.sleep(for: .milliseconds(10))
        }

        let commandNames: [String] = recordedCommands.compactMap { line in
            guard let data = line.data(using: .utf8),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
            return json["command"] as? String
        }
        #expect(commandNames.contains("activate"))
        #expect(commandNames.contains("play"))
        #expect(commandNames.contains("seek"))
        #expect(commandNames.contains("set_shuffle"))
        #expect(commandNames.contains("set_repeat_context"))
        #expect(commandNames.contains("pause"))

        // 5. Shutdown terminates the child process cleanly
        let pidStr = try String(contentsOf: dataDir.appendingPathComponent("soloist.pid"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = try #require(Int32(pidStr))
        bridge.shutdown()
        #expect(!bridge.isConnected)
        #expect(kill(pid, 0) != 0)
    }

    @Test func staleSoloistProcessIsTerminatedBeforeLaunch() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("picospot-orphan-\(UUID().uuidString)", isDirectory: true)
        let dataDir = root.appendingPathComponent("data", isDirectory: true)
        let cacheDir = root.appendingPathComponent("cache", isDirectory: true)
        // Reuse a cached ad-hoc signed Mach-O executable literally named `soloist`
        // so Darwin `proc_pidpath` resolves its lastPathComponent as "soloist" without
        // invoking `/usr/bin/cc` on every test run.
        let cachedBinDir = fm.temporaryDirectory.appendingPathComponent("picospot-test-soloist-v1", isDirectory: true)
        let orphanBinary = cachedBinDir.appendingPathComponent("soloist")
        let dummyLauncher = root.appendingPathComponent("dummy_soloist")
        try fm.createDirectory(at: dataDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cacheDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: cachedBinDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        if !fm.isExecutableFile(atPath: orphanBinary.path) {
            let orphanSource = root.appendingPathComponent("soloist.c")
            let tmpBinary = root.appendingPathComponent("soloist")
            try "#include <unistd.h>\nint main(void) { sleep(30); return 0; }\n".write(
                to: orphanSource,
                atomically: true,
                encoding: .utf8
            )
            let cc = Process()
            cc.executableURL = URL(fileURLWithPath: "/usr/bin/cc")
            cc.arguments = [orphanSource.path, "-o", tmpBinary.path]
            try cc.run()
            cc.waitUntilExit()
            #expect(cc.terminationStatus == 0)
            try? fm.moveItem(at: tmpBinary, to: orphanBinary)
        }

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
        try await Task.sleep(for: .milliseconds(15))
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

        // Bounded check (do not hang 30s if cleanup is broken).
        let deadline = Date().addingTimeInterval(1.5)
        while orphan.isRunning && Date() < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }

        // Orphaned `soloist` must have been terminated before launch.
        #expect(!orphan.isRunning)
    }

    private static func pyString(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(escaped)\""
    }
}
