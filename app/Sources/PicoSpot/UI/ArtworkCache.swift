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

    private struct InFlight {
        let token: UUID
        let task: Task<SendableCGImage?, Never>
        var waiterIDs: Set<UUID>
    }

    private let session: URLSession
    private let maxEntries = 16
    private var entries: [String: Entry] = [:]
    private var recency: [String] = []
    private var inFlight: [String: InFlight] = [:]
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

    /// Synchronous cache lookup for row views. Updates LRU recency on a hit.
    func cachedImage(for url: URL, maxPixelSize: Int) -> NSImage? {
        let key = Self.key(url: url, maxPixelSize: maxPixelSize)
        guard let entry = entries[key] else { return nil }
        touch(key)
        return entry.image
    }

    /// Pins the currently-playing Now Playing artwork key so LRU eviction skips it.
    func setProtectedNowPlaying(artworkURL: URL?) {
        protectedKey = artworkURL.map { Self.key(url: $0, maxPixelSize: 128) }
    }

    func image(for url: URL, maxPixelSize: Int) async -> NSImage? {
        if Task.isCancelled { return nil }
        let key = Self.key(url: url, maxPixelSize: maxPixelSize)
        let startEpoch = cacheEpoch
        if let entry = entries[key] {
            touch(key)
            return entry.image
        }

        let waiterID = UUID()
        let entry: InFlight
        if var existing = inFlight[key] {
            existing.waiterIDs.insert(waiterID)
            inFlight[key] = existing
            entry = existing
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
            let newEntry = InFlight(token: UUID(), task: task, waiterIDs: [waiterID])
            inFlight[key] = newEntry
            entry = newEntry
        }

        let token = entry.token
        let decoded: SendableCGImage? = await withTaskCancellationHandler {
            await entry.task.value
        } onCancel: { [weak self, key, token, waiterID] in
            Task { @MainActor in
                self?.cancelWaiter(key: key, token: token, waiterID: waiterID)
            }
        }
        finishWaiter(key: key, token: token)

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
        setProtectedNowPlaying(artworkURL: artworkURL)
        let keepKey = protectedKey
        for key in entries.keys where key != keepKey {
            entries.removeValue(forKey: key)
        }
        recency = recency.filter { $0 == keepKey }
        for key in Array(inFlight.keys) where key != keepKey {
            inFlight[key]?.task.cancel()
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
            task.task.cancel()
        }
        inFlight.removeAll()
        session.configuration.urlCache?.removeAllCachedResponses()
    }

    private func cancelWaiter(key: String, token: UUID, waiterID: UUID) {
        guard var entry = inFlight[key], entry.token == token else { return }
        entry.waiterIDs.remove(waiterID)
        if entry.waiterIDs.isEmpty, key != protectedKey {
            entry.task.cancel()
            inFlight.removeValue(forKey: key)
        } else {
            inFlight[key] = entry
        }
    }

    private func finishWaiter(key: String, token: UUID) {
        if inFlight[key]?.token == token {
            inFlight.removeValue(forKey: key)
        }
    }

    private func store(key: String, image: NSImage, maxPixelSize: Int) {
        while entries.count >= maxEntries {
            guard let evictIndex = recency.firstIndex(where: { $0 != protectedKey }) else {
                break
            }
            let oldest = recency.remove(at: evictIndex)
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

    struct SendableCGImage: @unchecked Sendable {
        let image: CGImage
    }

    nonisolated static func decodeThumbnail(data: Data, maxPixelSize: Int) async -> SendableCGImage? {
        if Task.isCancelled { return nil }
        let task = Task.detached(priority: .userInitiated) { () -> SendableCGImage? in
            if Task.isCancelled { return nil }
            guard let source = CGImageSourceCreateWithData(data as CFData, nil) else {
                return nil
            }
            if Task.isCancelled { return nil }
            let options: [CFString: Any] = [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceShouldCacheImmediately: true,
            ]
            guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
                return nil
            }
            if Task.isCancelled { return nil }
            return SendableCGImage(image: cgImage)
        }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }
}
