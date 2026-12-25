import AppKit
import Foundation
import ImageIO
import Testing
@testable import PicoSpot

private final class ArtworkMockURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    nonisolated(unsafe) private static var pngData: Data = Data()

    static func setImageData(_ data: Data) {
        lock.lock()
        defer { lock.unlock() }
        pngData = data
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.lock.lock()
        let data = Self.pngData
        Self.lock.unlock()
        let resp = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite(.serialized) @MainActor struct ArtworkCacheTests {
    private static func makePNGData(width: Int, height: Int) throws -> Data {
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

    private func makeCache() throws -> (ArtworkCache, URLSession) {
        ArtworkMockURLProtocol.setImageData(try Self.makePNGData(width: 256, height: 256))
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [ArtworkMockURLProtocol.self]
        cfg.urlCache = nil
        let session = URLSession(configuration: cfg)
        return (ArtworkCache(session: session), session)
    }

    @Test func downsamplesArtworkEnforces16EntryLRUAndPurgesOnPopoverClose() async throws {
        let (cache, session) = try makeCache()
        defer { session.invalidateAndCancel() }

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
}
