import Foundation
import CPicoSpotCore

/// Retained callback context passed to C as opaque `user_data`.
///
/// Holding the handler in a dedicated box (instead of passing the bridge
/// itself unretained) means a queued main-queue callback can never dereference
/// a deallocated `EngineBridge`. The box is closed on shutdown and released on
/// the main queue after all previously queued callbacks have drained.
@MainActor
private final class EngineCallbackBox {
    var isClosed = false
    var handler: ((EngineEvent) -> Void)?

    func deliver(_ event: EngineEvent) {
        guard !isClosed else { return }
        handler?(event)
    }
}

/// Safe `@MainActor` wrapper around the opaque `PicoSpotEngine *` C handle.
///
/// The C callback trampoline copies all strings synchronously into a
/// `Sendable` `EngineEvent` before dispatching to the main queue.
@MainActor
final class EngineBridge {
    private var handle: OpaquePointer?
    private var isShutdown = false
    private var onEvent: ((EngineEvent) -> Void)?
    private let callbackBox = EngineCallbackBox()
    private var callbackBoxPointer: UnsafeMutableRawPointer?

    init(configuration: EngineConfiguration = .default,
         onEvent: @escaping (EngineEvent) -> Void) throws {
        self.onEvent = onEvent
        callbackBox.handler = { [weak self] event in
            self?.receive(event)
        }

        let boxPointer = Unmanaged.passRetained(callbackBox).toOpaque()

        let created: OpaquePointer? = configuration.deviceName.withCString { namePointer in
            var config = PicoSpotConfig(
                device_name: namePointer,
                cache_dir: nil,
                initial_volume: configuration.initialVolume
            )
            if let cacheDir = configuration.cacheDir {
                return cacheDir.withCString { cachePointer in
                    config.cache_dir = cachePointer
                    return picospot_create(&config, picoSpotEventTrampoline, boxPointer)
                }
            }
            return picospot_create(&config, picoSpotEventTrampoline, boxPointer)
        }

        guard let created else {
            callbackBox.handler = nil
            callbackBox.isClosed = true
            Unmanaged<EngineCallbackBox>.fromOpaque(boxPointer).release()
            throw EngineBridgeError.creationFailed
        }
        handle = created
        callbackBoxPointer = boxPointer
    }

    fileprivate func receive(_ event: EngineEvent) {
        guard !isShutdown, handle != nil else { return }
        onEvent?(event)
    }

    // MARK: Session / Auth

    @discardableResult
    func connectWithToken(_ accessToken: String) -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return accessToken.withCString { picospot_connect_with_token(handle, $0) }
    }

    @discardableResult
    func disconnect() -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_disconnect(handle)
    }

    // MARK: Playback Controls

    @discardableResult
    func playURI(_ uri: String) -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return uri.withCString { picospot_play_uri(handle, $0) }
    }

    @discardableResult
    func play() -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_play(handle)
    }

    @discardableResult
    func pause() -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_pause(handle)
    }

    @discardableResult
    func playPause() -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_play_pause(handle)
    }

    @discardableResult
    func next() -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_next(handle)
    }

    @discardableResult
    func previous() -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_previous(handle)
    }

    @discardableResult
    func seek(positionMs: UInt32) -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_seek(handle, positionMs)
    }

    @discardableResult
    func setVolume(_ volume: UInt16) -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_set_volume(handle, volume)
    }

    @discardableResult
    func setShuffle(_ enabled: Bool) -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        return picospot_set_shuffle(handle, enabled)
    }

    @discardableResult
    func setRepeat(_ mode: RepeatMode) -> PicoSpotResult {
        guard let handle, !isShutdown else { return PICOSPOT_ERR_INTERNAL }
        let cMode = PicoSpotRepeatMode(rawValue: UInt32(mode.rawValue))
        return picospot_set_repeat(handle, cMode)
    }

    // MARK: Lifecycle

    /// Stops the Tokio engine and guarantees no callbacks fire afterwards.
    func shutdown() {
        guard let handle else { return }
        isShutdown = true
        self.handle = nil
        onEvent = nil
        callbackBox.isClosed = true
        callbackBox.handler = nil

        picospot_destroy(handle)

        if let pointer = callbackBoxPointer {
            callbackBoxPointer = nil
            let bits = UInt(bitPattern: pointer)
            // FIFO ordering guarantees this runs after any event blocks that
            // were already queued before shutdown.
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let rawPointer = UnsafeMutableRawPointer(bitPattern: bits) else { return }
                    Unmanaged<EngineCallbackBox>.fromOpaque(rawPointer).release()
                }
            }
        }
    }
}

/// C callback trampoline. Runs on a Rust Tokio thread.
///
/// Per the FFI contract, every C string is copied synchronously here (inside
/// `EngineEvent(cEvent:)`) before hopping to the main queue.
private func picoSpotEventTrampoline(
    _ event: UnsafePointer<PicoSpotEvent>?,
    _ userData: UnsafeMutableRawPointer?
) {
    guard let event, let userData else { return }
    let swiftEvent = EngineEvent(cEvent: event)
    let boxBits = UInt(bitPattern: userData)

    DispatchQueue.main.async {
        MainActor.assumeIsolated {
            guard let pointer = UnsafeMutableRawPointer(bitPattern: boxBits) else { return }
            let box = Unmanaged<EngineCallbackBox>.fromOpaque(pointer).takeUnretainedValue()
            box.deliver(swiftEvent)
        }
    }
}
