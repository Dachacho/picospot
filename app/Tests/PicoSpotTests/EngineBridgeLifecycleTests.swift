import Testing
import CPicoSpotCore
@testable import PicoSpot

@Suite struct EngineBridgeLifecycleTests {
    private func makeConfiguration() -> EngineConfiguration {
        EngineConfiguration(
            deviceName: "PicoSpotTest",
            cacheDir: nil,
            initialVolume: 32768
        )
    }

    @Test @MainActor func playPauseBeforeConnectReturnsNotConnected() throws {
        let bridge = try EngineBridge(configuration: makeConfiguration()) { _ in }
        defer { bridge.shutdown() }

        #expect(bridge.playPause() == PICOSPOT_ERR_NOT_CONNECTED)
    }

    @Test @MainActor func playbackCommandsBeforeConnectReturnNotConnected() throws {
        let bridge = try EngineBridge(configuration: makeConfiguration()) { _ in }
        defer { bridge.shutdown() }

        #expect(bridge.play() == PICOSPOT_ERR_NOT_CONNECTED)
        #expect(bridge.pause() == PICOSPOT_ERR_NOT_CONNECTED)
        #expect(bridge.next() == PICOSPOT_ERR_NOT_CONNECTED)
        #expect(bridge.previous() == PICOSPOT_ERR_NOT_CONNECTED)
    }

    @Test @MainActor func shutdownIsIdempotent() throws {
        let bridge = try EngineBridge(configuration: makeConfiguration()) { _ in }

        bridge.shutdown()
        bridge.shutdown()
        bridge.shutdown()
    }

    @Test @MainActor func callsAfterShutdownReturnInternalError() throws {
        let bridge = try EngineBridge(configuration: makeConfiguration()) { _ in }
        bridge.shutdown()

        #expect(bridge.playPause() == PICOSPOT_ERR_INTERNAL)
        #expect(bridge.play() == PICOSPOT_ERR_INTERNAL)
        #expect(bridge.pause() == PICOSPOT_ERR_INTERNAL)
        #expect(bridge.setVolume(1000) == PICOSPOT_ERR_INTERNAL)
    }
}
