import CryptoKit
import Foundation
#if canImport(UIKit)
import UIKit
#endif

/// Image cover cache backed by NSCache + purgeable disk cache (`Library/Caches/bloodPlayer/covers`)
/// + protected offline cover store (`Application Support/bloodPlayer/offline_covers`) that survives
/// iOS cache eviction and manual cache clearing.
actor CoverCache {
    static let shared = CoverCache()

    private let memoryCache = NSCache<NSString, PlatformImage>()
    private let diskDir: URL
    private let offlineDir: URL
    private let maxWorkers = 4
    private var activeWorkers = 0
    private var waiters: [CheckedContinuation<Void, Never>] = []
    private var inFlight: [String: Task<PlatformImage?, Never>] = [:]

    init() {
        let fm = FileManager.default
        let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first!
        let dir = caches.appendingPathComponent("bloodPlayer/covers", isDirectory: true)
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        self.diskDir = dir

        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        var offDir = appSupport.appendingPathComponent("bloodPlayer/offline_covers", isDirectory: true)
        try? fm.createDirectory(at: offDir, withIntermediateDirectories: true)
        var resValues = URLResourceValues()
        resValues.isExcludedFromBackup = true
        try? offDir.setResourceValues(resValues)
        self.offlineDir = offDir

        memoryCache.countLimit = 120
        memoryCache.totalCostLimit = 24 * 1024 * 1024 // 24 MB RAM cap

        #if canImport(UIKit)
        NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            Task { await self?.flushMemory() }
        }
        #endif
    }

    private func flushMemory() {
        memoryCache.removeAllObjects()
    }

    func image(for coverRef: String?) async -> PlatformImage? {
        guard let ref = coverRef?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ref.isEmpty else {
            return nil
        }

        // Fast memory lookup
        if let cached = memoryCache.object(forKey: ref as NSString) {
            return cached
        }

        // Local file path lookup
        if ref.hasPrefix("file://"), let url = URL(string: ref),
           let data = try? Data(contentsOf: url),
           let img = PlatformImage(data: data) {
            storeInMemory(img, for: ref)
            return img
        }

        // Protected offline cover lookup (survives iOS Caches purge & clearAll)
        let offlineURL = offlineDiskURL(for: ref)
        if let data = try? Data(contentsOf: offlineURL),
           let img = PlatformImage(data: data) {
            storeInMemory(img, for: ref)
            return img
        }

        // Purgeable disk cache lookup
        let fileURL = diskURL(for: ref)
        if let data = try? Data(contentsOf: fileURL),
           let img = PlatformImage(data: data) {
            storeInMemory(img, for: ref)
            return img
        }

        // Coalesce duplicate in-flight requests
        if let existing = inFlight[ref] {
            return await existing.value
        }

        guard let remoteURL = URL(string: ref),
              remoteURL.scheme == "http" || remoteURL.scheme == "https" else {
            return nil
        }

        let task = Task<PlatformImage?, Never> { [weak self] in
            guard let self else { return nil }
            await self.acquireWorker()
            defer { Task { await self.releaseWorker() } }

            var request = URLRequest(url: remoteURL)
            request.timeoutInterval = 10
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  let http = response as? HTTPURLResponse,
                  (200...299).contains(http.statusCode),
                  let img = PlatformImage(data: data) else {
                return nil
            }

            try? data.write(to: fileURL, options: [.atomic])
            await self.storeInMemory(img, for: ref)
            return img
        }

        inFlight[ref] = task
        let result = await task.value
        inFlight[ref] = nil
        return result
    }

    /// Ensures a cover image is saved in protected `Application Support/bloodPlayer/offline_covers`
    /// so downloaded tracks, playlists, and albums always retain artwork offline.
    func pinOffline(for coverRef: String?) async {
        guard let ref = coverRef?.trimmingCharacters(in: .whitespacesAndNewlines),
              !ref.isEmpty,
              !ref.hasPrefix("file://") else {
            return
        }
        let dest = offlineDiskURL(for: ref)
        if FileManager.default.fileExists(atPath: dest.path) {
            return
        }
        let cached = diskURL(for: ref)
        if let data = try? Data(contentsOf: cached) {
            try? data.write(to: dest, options: [.atomic])
            return
        }
        guard let remoteURL = URL(string: ref),
              remoteURL.scheme == "http" || remoteURL.scheme == "https" else {
            return
        }
        var request = URLRequest(url: remoteURL)
        request.timeoutInterval = 12
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let img = PlatformImage(data: data) else {
            return
        }
        try? data.write(to: dest, options: [.atomic])
        storeInMemory(img, for: ref)
    }

    func storeRawData(_ data: Data, forKey key: String) {
        let url = diskURL(for: key)
        try? data.write(to: url, options: [.atomic])
        if let img = PlatformImage(data: data) {
            memoryCache.setObject(img, forKey: key as NSString)
        }
    }

    func clearAll() {
        memoryCache.removeAllObjects()
        if let items = try? FileManager.default.contentsOfDirectory(
            at: diskDir,
            includingPropertiesForKeys: nil
        ) {
            for item in items {
                try? FileManager.default.removeItem(at: item)
            }
        }
    }

    private func storeInMemory(_ img: PlatformImage, for key: String) {
        #if canImport(UIKit)
        let cost = img.cgImage.map { $0.bytesPerRow * $0.height } ?? 0
        memoryCache.setObject(img, forKey: key as NSString, cost: cost)
        #else
        memoryCache.setObject(img, forKey: key as NSString)
        #endif
    }

    private func diskURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return diskDir.appendingPathComponent("\(hex).img")
    }

    private func offlineDiskURL(for key: String) -> URL {
        let digest = SHA256.hash(data: Data(key.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return offlineDir.appendingPathComponent("\(hex).img")
    }

    private func acquireWorker() async {
        if activeWorkers < maxWorkers {
            activeWorkers += 1
            return
        }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    private func releaseWorker() {
        if let next = waiters.first {
            waiters.removeFirst()
            next.resume()
        } else {
            activeWorkers = max(0, activeWorkers - 1)
        }
    }
}
