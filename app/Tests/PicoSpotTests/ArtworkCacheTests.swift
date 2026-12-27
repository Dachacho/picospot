import AppKit
import Foundation
import ImageIO
import Testing
@testable import PicoSpot

private final class ArtworkMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pngData: Data = Data()
    nonisolated(unsafe) private static var autoRespond = true
    nonisolated(unsafe) private static var pending: [ArtworkMockURLProtocol] = []
    nonisolated(unsafe) private static var startedURLs: [URL] = []
    nonisolated(unsafe) private static var stoppedURLs: [URL] = []
    private var completed = false

    static func setImageData(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        pngData = data
    }

    static func reset(autoRespond: Bool = true) {
        lock.lock()
        defer { lock.unlock() }
        self.autoRespond = autoRespond
        pending.removeAll()
        startedURLs.removeAll()
        stoppedURLs.removeAll()
    }

    static func startedCount(for url: URL) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return startedURLs.filter { $0 == url }.count
    }

    static func stoppedCount(for url: URL) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return stoppedURLs.filter { $0 == url }.count
    }

    static func completeAllPending() {
        lock.lock()
        let items = pending
        pending.removeAll()
        let data = pngData
        lock.unlock()
        for item in items {
            item.respondIfNeeded(data: data)
        }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let auto = Self.autoRespond
        let data = Self.pngData
        if let url = request.url {
            Self.startedURLs.append(url)
        }
        if !auto {
            Self.pending.append(self)
        }
        Self.lock.unlock()
        if auto {
            respondIfNeeded(data: data)
        }
    }

    private func respondIfNeeded(data: Data) {
        Self.lock.lock()
        guard !completed else {
            Self.lock.unlock()
            return
        }
        completed = true
        Self.lock.unlock()
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        Self.lock.lock()
        completed = true
        if let url = request.url {
            Self.stoppedURLs.append(url)
        }
        Self.pending.removeAll { $0 === self }
        Self.lock.unlock()
    }
}

private final class RecordingURLCache: URLCache, @unchecked Sendable {
    private let lock = NSLock()
    private var removeCount = 0

    var removeAllCachedResponsesCallCount: Int {
        lock.lock()
        defer { lock.unlock() }
        return removeCount
    }

    override func removeAllCachedResponses() {
        lock.lock()
        removeCount += 1
        lock.unlock()
        super.removeAllCachedResponses()
    }
}

@Suite(.serialized) @MainActor struct ArtworkCacheTests {
    static func makePNGData(width: Int, height: Int) throws -> Data {
        let rep = try #require(NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: width,
            pixelsHigh: height,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ))
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSColor.systemPink.setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        NSGraphicsContext.restoreGraphicsState()
        return try #require(rep.representation(using: .png, properties: [:]))
    }

    private func makeCache(autoRespond: Bool = true) throws -> (ArtworkCache, URLSession) {
        ArtworkMockURLProtocol.setImageData(try Self.makePNGData(width: 256, height: 256))
        ArtworkMockURLProtocol.reset(autoRespond: autoRespond)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ArtworkMockURLProtocol.self]
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)
        return (ArtworkCache(session: session), session)
    }

    private func waitUntil(
        timeout: Duration = .seconds(2),
        _ condition: @MainActor () -> Bool
    ) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            if ContinuousClock.now >= deadline {
                return false
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return true
    }

    @Test func downsamplesArtworkEnforces16EntryLRUAndPurgesOnPopoverClose() async throws {
        let (cache, session) = try makeCache()
        defer {
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        let nowPlayingURL = URL(string: "https://img.example/now-playing.png")!
        let npImage = try #require(await cache.image(for: nowPlayingURL, maxPixelSize: 128))
        #expect(Int(npImage.size.width) <= 128)
        #expect(Int(npImage.size.height) <= 128)

        // Load 20 distinct row thumbnails (80px) -> cache must cap at 16 entries.
        for i in 0..<20 {
            let url = URL(string: "https://img.example/row-\(i).png")!
            let rowImg = try #require(await cache.image(for: url, maxPixelSize: 80))
            #expect(Int(rowImg.size.width) <= 80)
        }
        #expect(cache.count == 16)

        // Re-fetch Now Playing so it's in the cache, then purge on popover close.
        _ = await cache.image(for: nowPlayingURL, maxPixelSize: 128)
        cache.purgeKeepingOnlyNowPlaying(artworkURL: nowPlayingURL)
        #expect(cache.count == 1)

        // Purging with nil drops everything.
        cache.purgeKeepingOnlyNowPlaying(artworkURL: nil)
        #expect(cache.count == 0)
    }

    @Test func protectedNowPlayingArtworkSurvivesLRUEviction() async throws {
        let (cache, session) = try makeCache()
        defer {
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        let nowPlayingURL = URL(string: "https://img.example/pinned-now-playing.png")!
        cache.setProtectedNowPlaying(artworkURL: nowPlayingURL)
        _ = try #require(await cache.image(for: nowPlayingURL, maxPixelSize: 128))

        // Now Playing was the oldest entry; loading 20 rows must skip it when evicting.
        for i in 0..<20 {
            let url = URL(string: "https://img.example/pinned-row-\(i).png")!
            _ = try #require(await cache.image(for: url, maxPixelSize: 80))
        }
        #expect(cache.count == 16)
        #expect(cache.cachedImage(for: nowPlayingURL, maxPixelSize: 128) != nil)
        #expect(cache.cachedImage(for: URL(string: "https://img.example/pinned-row-0.png")!, maxPixelSize: 80) == nil)
        #expect(cache.cachedImage(for: URL(string: "https://img.example/pinned-row-19.png")!, maxPixelSize: 80) != nil)

        // Purging with the URL also updates the protected key.
        cache.purgeKeepingOnlyNowPlaying(artworkURL: nowPlayingURL)
        #expect(cache.count == 1)
        for i in 0..<20 {
            let url = URL(string: "https://img.example/pinned-after-purge-\(i).png")!
            _ = try #require(await cache.image(for: url, maxPixelSize: 80))
        }
        #expect(cache.count == 16)
        #expect(cache.cachedImage(for: nowPlayingURL, maxPixelSize: 128) != nil)
    }

    @Test func cachedImageReturnsNilOnMissAndRefreshesLRUOnHit() async throws {
        let (cache, session) = try makeCache()
        defer {
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        let missURL = URL(string: "https://img.example/missing.png")!
        #expect(cache.cachedImage(for: missURL, maxPixelSize: 80) == nil)

        let firstURL = URL(string: "https://img.example/cached-first.png")!
        let firstImage = try #require(await cache.image(for: firstURL, maxPixelSize: 80))
        #expect(Int(firstImage.size.width) <= 80)
        #expect(cache.cachedImage(for: firstURL, maxPixelSize: 80) != nil)
        // Key includes maxPixelSize, so a different size is a miss.
        #expect(cache.cachedImage(for: firstURL, maxPixelSize: 128) == nil)

        for i in 1..<16 {
            let url = URL(string: "https://img.example/cached-row-\(i).png")!
            _ = try #require(await cache.image(for: url, maxPixelSize: 80))
        }
        #expect(cache.count == 16)

        // Synchronous hit refreshes recency so firstURL is no longer the LRU victim.
        #expect(cache.cachedImage(for: firstURL, maxPixelSize: 80) != nil)
        let newURL = URL(string: "https://img.example/cached-row-16.png")!
        _ = try #require(await cache.image(for: newURL, maxPixelSize: 80))
        #expect(cache.count == 16)
        #expect(cache.cachedImage(for: firstURL, maxPixelSize: 80) != nil)
        #expect(cache.cachedImage(for: URL(string: "https://img.example/cached-row-1.png")!, maxPixelSize: 80) == nil)
    }

    @Test func cancellingSoleWaiterCancelsUnderlyingRequest() async throws {
        let (cache, session) = try makeCache(autoRespond: false)
        defer {
            ArtworkMockURLProtocol.completeAllPending()
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        let url = URL(string: "https://img.example/cancel.png")!
        let task = Task { _ = await cache.image(for: url, maxPixelSize: 80) }
        let didStart = await waitUntil { ArtworkMockURLProtocol.startedCount(for: url) == 1 }
        #expect(didStart)

        task.cancel()
        let didStop = await waitUntil { ArtworkMockURLProtocol.stoppedCount(for: url) == 1 }
        ArtworkMockURLProtocol.completeAllPending()
        await task.value
        #expect(didStop)
        #expect(cache.count == 0)
    }

    @Test func cancellingOneOfTwoWaitersKeepsSharedRequestAlive() async throws {
        let (cache, session) = try makeCache(autoRespond: false)
        defer {
            ArtworkMockURLProtocol.completeAllPending()
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        let url = URL(string: "https://img.example/shared.png")!
        let first = Task { _ = await cache.image(for: url, maxPixelSize: 80) }
        let didStart = await waitUntil { ArtworkMockURLProtocol.startedCount(for: url) == 1 }
        #expect(didStart)

        let second = Task { _ = await cache.image(for: url, maxPixelSize: 80) }
        try await Task.sleep(for: .milliseconds(30))
        #expect(ArtworkMockURLProtocol.startedCount(for: url) == 1)

        first.cancel()
        try await Task.sleep(for: .milliseconds(30))
        #expect(ArtworkMockURLProtocol.stoppedCount(for: url) == 0)

        ArtworkMockURLProtocol.completeAllPending()
        await first.value
        await second.value
        #expect(cache.cachedImage(for: url, maxPixelSize: 80) != nil)
    }

    @Test func staleWaiterDoesNotRemoveReplacementInFlightTask() async throws {
        let (cache, session) = try makeCache(autoRespond: false)
        defer {
            ArtworkMockURLProtocol.completeAllPending()
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        let url = URL(string: "https://img.example/stale-waiter.png")!
        let first = Task { _ = await cache.image(for: url, maxPixelSize: 80) }
        let firstStarted = await waitUntil { ArtworkMockURLProtocol.startedCount(for: url) == 1 }
        #expect(firstStarted)

        // Enqueue the replacement before clearing so it registers its in-flight
        // entry as soon as the MainActor yields.
        let second = Task { _ = await cache.image(for: url, maxPixelSize: 80) }
        cache.clearAll()
        let secondStarted = await waitUntil { ArtworkMockURLProtocol.startedCount(for: url) == 2 }
        #expect(secondStarted)
        await first.value

        // The replacement must still be in flight; a third caller joins it
        // instead of starting a duplicate network request.
        let third = Task { _ = await cache.image(for: url, maxPixelSize: 80) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(ArtworkMockURLProtocol.startedCount(for: url) == 2)

        ArtworkMockURLProtocol.completeAllPending()
        await second.value
        await third.value
        #expect(cache.cachedImage(for: url, maxPixelSize: 80) != nil)
    }

    @Test func clearAllRemovesURLCacheResponses() async throws {
        let urlCache = RecordingURLCache(memoryCapacity: 512 * 1024, diskCapacity: 0, directory: nil)
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ArtworkMockURLProtocol.self]
        cfg.urlCache = urlCache
        let session = URLSession(configuration: cfg)
        defer {
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        ArtworkMockURLProtocol.setImageData(try Self.makePNGData(width: 64, height: 64))
        ArtworkMockURLProtocol.reset()
        let cache = ArtworkCache(session: session)
        let url = URL(string: "https://img.example/urlcache.png")!
        _ = try #require(await cache.image(for: url, maxPixelSize: 80))

        let before = urlCache.removeAllCachedResponsesCallCount
        cache.clearAll()
        #expect(urlCache.removeAllCachedResponsesCallCount == before + 1)
    }

    @Test func cancelledCallerReturnsNilWithoutStartingRequest() async throws {
        let (cache, session) = try makeCache()
        defer {
            session.invalidateAndCancel()
            ArtworkMockURLProtocol.reset()
        }

        let url = URL(string: "https://img.example/pre-cancelled.png")!
        let task = Task {
            while !Task.isCancelled {
                await Task.yield()
            }
            _ = await cache.image(for: url, maxPixelSize: 80)
        }
        task.cancel()
        await task.value
        #expect(ArtworkMockURLProtocol.startedCount(for: url) == 0)
        #expect(cache.count == 0)
    }

    @Test func decodeThumbnailRespectsCancellation() async throws {
        let png = try Self.makePNGData(width: 64, height: 64)
        let decoded = await ArtworkCache.decodeThumbnail(data: png, maxPixelSize: 32)
        #expect(decoded != nil)
        #expect((decoded?.image.width ?? 0) <= 32)

        let cancelled = Task { () -> ArtworkCache.SendableCGImage? in
            while !Task.isCancelled {
                await Task.yield()
            }
            return await ArtworkCache.decodeThumbnail(data: png, maxPixelSize: 32)
        }
        cancelled.cancel()
        let cancelledResult = await cancelled.value
        #expect(cancelledResult == nil)
    }
}
