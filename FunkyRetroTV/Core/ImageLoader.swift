import SwiftUI
import UIKit

/// Fast in-memory + disk-cached image loader for retro box art, system icons, and save screenshots.
final class RetroImageCache {
    static let shared = RetroImageCache()

    private let memCache = NSCache<NSString, UIImage>()
    private let session: URLSession
    private var inFlight: [URL: Task<UIImage?, Never>] = [:]
    private let lock = NSLock()

    private init() {
        memCache.countLimit = 450
        memCache.totalCostLimit = 90 * 1024 * 1024
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(memoryCapacity: 24 * 1024 * 1024, diskCapacity: 150 * 1024 * 1024, diskPath: "retro_img_cache")
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.timeoutIntervalForRequest = 10
        cfg.httpMaximumConnectionsPerHost = 8
        self.session = URLSession(configuration: cfg)
    }

    func cached(_ url: URL) -> UIImage? {
        memCache.object(forKey: url.absoluteString as NSString)
    }

    func load(_ url: URL, bypassCache: Bool = false) async -> UIImage? {
        if !bypassCache, let hit = cached(url) { return hit }

        let task: Task<UIImage?, Never>
        lock.lock()
        if !bypassCache, let existing = inFlight[url] {
            task = existing
        } else {
            let created = Task<UIImage?, Never> {
                defer {
                    self.lock.lock()
                    self.inFlight.removeValue(forKey: url)
                    self.lock.unlock()
                }
                var req = URLRequest(url: url)
                if bypassCache { req.cachePolicy = .reloadIgnoringLocalCacheData }
                guard let (data, resp) = try? await self.session.data(for: req),
                      let http = resp as? HTTPURLResponse,
                      (200...299).contains(http.statusCode),
                      let img = UIImage(data: data) else {
                    return nil
                }
                let cost = Int(img.size.width * img.size.height * img.scale * img.scale * 4)
                self.memCache.setObject(img, forKey: url.absoluteString as NSString, cost: cost)
                return img
            }
            if !bypassCache { inFlight[url] = created }
            task = created
        }
        lock.unlock()
        return await task.value
    }

    func clearMemory() {
        memCache.removeAllObjects()
    }
}

struct RetroAsyncImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fit
    var bypassCache: Bool = false
    @ViewBuilder let placeholder: () -> Placeholder

    @State private var image: UIImage?
    @State private var loadedURL: URL?

    var body: some View {
        ZStack {
            if let img = image {
                Image(uiImage: img)
                    .resizable()
                    .aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url else {
                image = nil
                loadedURL = nil
                return
            }
            if loadedURL == url && image != nil { return }
            if !bypassCache, let cached = RetroImageCache.shared.cached(url) {
                image = cached
                loadedURL = url
                return
            }
            image = nil
            if let fetched = await RetroImageCache.shared.load(url, bypassCache: bypassCache) {
                if !Task.isCancelled {
                    image = fetched
                    loadedURL = url
                }
            }
        }
    }
}
