import AppKit
import Foundation
import ImageIO

/// Downsampling artwork cache.
///
/// Never decodes full-size Spotify artwork. Every image is decoded with
/// `CGImageSourceCreateThumbnailAtIndex` at `maxPixelSize` (80 for list rows,
/// 128 for Now Playing). The cache is a bounded LRU of at most 16 images.
@MainActor
final class ArtworkCache {
    static let shared = ArtworkCache()

    private struct Entry {
        let image: NSImage
        let maxPixelSize: Int
    }

    private let session: URLSession
    private let maxEntries = 16
    private var entries: [String: Entry] = [:]
    private var recency: [String] = []
    private var inFlight: [String: Task<SendableCGImage?, Never>] = [:]
    private var cacheEpoch = 0
    private var protectedKey: String?

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.urlCache = URLCache(memoryCapacity: 512 * 1024, diskCapacity: 0)
            config.requestCachePolicy = .returnCacheDataElseLoad
            self.session = URLSession(configuration: config)
        }
    }

    var count: Int { entries.count }

    func image(for url: URL, maxPixelSize: Int) async -> NSImage? {
        let key = Self.key(url: url, maxPixelSize: maxPixelSize)
        let startEpoch = cacheEpoch
        if let entry = entries[key] {
            touch(key)
            return entry.image
        }
        let decoded: SendableCGImage?
        if let existing = inFlight[key] {
            decoded = await existing.value
        } else {
            let session = self.session
            let task = Task<SendableCGImage?, Never> {
                do {
                    var request = URLRequest(url: url)
                    request.timeoutInterval = 20
                    let (data, response) = try await session.data(for: request)
                    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                        return nil
                    }
                    return await Self.decodeThumbnail(data: data, maxPixelSize: maxPixelSize)
                } catch {
                    return nil
                }
            }
            inFlight[key] = task
            decoded = await task.value
            inFlight.removeValue(forKey: key)
        }

        guard let cgImage = decoded?.image else { return nil }
        let image = NSImage(
            cgImage: cgImage,
            size: NSSize(width: cgImage.width, height: cgImage.height)
        )
        // A popover-close purge may have happened while this request was in
        // flight. Only allow caching if the epoch is unchanged or this is the
        // protected Now Playing image from the latest purge.
        if startEpoch == cacheEpoch || key == protectedKey {
            if entries[key] == nil {
                store(key: key, image: image, maxPixelSize: maxPixelSize)
            } else {
                touch(key)
            }
        }
        return image
    }

    /// Purges all row thumbnails while keeping only the currently-playing
    /// Now Playing artwork (128px). Called when the popover closes.
    func purgeKeepingOnlyNowPlaying(artworkURL: URL?) {
        cacheEpoch += 1
        let keepKey = artworkURL.map { Self.key(url: $0, maxPixelSize: 128) }
        protectedKey = keepKey
        for key in entries.keys where key != keepKey {
            entries.removeValue(forKey: key)
        }
        recency = recency.filter { $0 == keepKey }
        for (key, task) in inFlight where key != keepKey {
            task.cancel()
            inFlight.removeValue(forKey: key)
        }
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    func clearAll() {
        cacheEpoch += 1
        protectedKey = nil
        entries.removeAll()
        recency.removeAll()
        for task in inFlight.values {
            task.cancel()
        }
        inFlight.removeAll()
    }

    private func store(key: String, image: NSImage, maxPixelSize: Int) {
        while entries.count >= maxEntries, let oldest = recency.first {
            recency.removeFirst()
            entries.removeValue(forKey: oldest)
        }
        entries[key] = Entry(image: image, maxPixelSize: maxPixelSize)
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private func touch(_ key: String) {
        recency.removeAll { $0 == key }
        recency.append(key)
    }

    private static func key(url: URL, maxPixelSize: Int) -> String {
        "\(maxPixelSize)|\(url.absoluteString)"
    }

    private struct SendableCGImage: @unchecked Sendable {
        let image: CGImage
    }

    nonisolated private static func decodeThumbnail(data: Data, maxPixelSize: Int) async -> SendableCGImage? {
        await Task.detached(priority: .userInitiated) {
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            return SendableCGImage(image: cgImage)
        }.value
    }
}
