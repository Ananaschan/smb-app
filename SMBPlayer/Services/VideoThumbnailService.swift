import Foundation
import ImageIO
import MobileVLCKit
import UIKit

@MainActor
final class VideoThumbnailService {
    static let shared = VideoThumbnailService()

    private struct Request {
        let task: Task<UIImage?, Never>
        var viewers: Set<UUID>
    }

    private let memory = NSCache<NSString, UIImage>()
    private var requests: [String: Request] = [:]
    // VLC uses one thumbnail player at a time. Canceled requests skip their turn.
    private var lastTask: Task<Void, Never>?

    private init() {
        memory.countLimit = 128
    }

    func thumbnail(for item: RemoteItem, server: SMBServer, share: String) async -> UIImage? {
        guard !Task.isCancelled else { return nil }
        let key = MediaCacheKey.make(for: item, server: server, share: share)
        if let cached = cachedImage(for: key) {
            return cached
        }

        let viewer = UUID()
        let task: Task<UIImage?, Never>
        if var request = requests[key] {
            request.viewers.insert(viewer)
            requests[key] = request
            task = request.task
        } else {
            let previousTask = lastTask
            task = Task {
                if let previousTask {
                    await previousTask.value
                }
                guard !Task.isCancelled else { return nil }
                if let cached = cachedImage(for: key) {
                    return cached
                }
                guard let image = try? await generateThumbnail(item: item, server: server, share: share),
                      !Task.isCancelled else { return nil }
                if let cached = cachedImage(for: key) {
                    return cached
                }
                store(image, for: key)
                return image
            }
            requests[key] = Request(task: task, viewers: [viewer])
            lastTask = Task { _ = await task.value }
        }

        return await withTaskCancellationHandler {
            let image = await task.value
            removeViewer(viewer, for: key)
            return Task.isCancelled ? nil : image
        } onCancel: {
            Task { @MainActor in self.removeViewer(viewer, for: key) }
        }
    }

    private func removeViewer(_ viewer: UUID, for key: String) {
        guard var request = requests[key], request.viewers.remove(viewer) != nil else { return }
        if request.viewers.isEmpty {
            requests[key] = nil
            request.task.cancel()
        } else {
            requests[key] = request
        }
    }

    static func captureLastFrame(player: VLCMediaPlayer, item: RemoteItem, server: SMBServer, share: String) {
        guard player.hasVideoOut else { return }
        let key = MediaCacheKey.make(for: item, server: server, share: share)
        let temporary = temporarySnapshotURL()
        player.saveVideoSnapshot(at: temporary.path, withWidth: 640, andHeight: 360)
        Task {
            defer { try? FileManager.default.removeItem(at: temporary) }
            if let image = try? await waitForSnapshot(at: temporary) {
                shared.store(image, for: key)
            }
        }
    }

    private func generateThumbnail(for url: URL) async throws -> UIImage? {
        let player = VLCMediaPlayer()
        player.drawable = UIView(frame: CGRect(x: 0, y: 0, width: 320, height: 180))
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1000")
        media.addOption(":no-audio")
        player.media = media
        player.play()
        defer { player.stop() }

        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(8))
        while !player.hasVideoOut || player.time.intValue <= 0 {
            guard clock.now < deadline, player.state != .error, player.state != .ended else { return nil }
            try await Task.sleep(nanoseconds: 80_000_000)
        }

        try Task.checkCancellation()
        let temporary = Self.temporarySnapshotURL()
        defer { try? FileManager.default.removeItem(at: temporary) }
        player.saveVideoSnapshot(at: temporary.path, withWidth: 320, andHeight: 180)
        return try await Self.waitForSnapshot(at: temporary)
    }

    private func generateThumbnail(item: RemoteItem, server: SMBServer, share: String) async throws -> UIImage? {
        guard let url = VLCPlayerViewModel.smbURL(
            path: item.path,
            server: server,
            share: share,
            password: KeychainStore.password(for: server) ?? ""
        ) else { return nil }
        return try await generateThumbnail(for: url)
    }

    private static func waitForSnapshot(at url: URL) async throws -> UIImage? {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(2))
        while clock.now < deadline {
            try Task.checkCancellation()
            if FileManager.default.fileExists(atPath: url.path),
               let source = CGImageSourceCreateWithURL(url as CFURL, nil),
               CGImageSourceGetStatus(source) == .statusComplete,
               let frame = CGImageSourceCreateImageAtIndex(source, 0, nil) {
                return UIImage(cgImage: frame)
            }
            try await Task.sleep(nanoseconds: 80_000_000)
        }
        return nil
    }

    private static func temporarySnapshotURL() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("vt-\(UUID().uuidString).png")
    }

    private func cachedImage(for key: String) -> UIImage? {
        if let image = memory.object(forKey: key as NSString) {
            return image
        }
        guard let image = UIImage(contentsOfFile: cacheFile(for: key).path) else { return nil }
        memory.setObject(image, forKey: key as NSString)
        return image
    }

    private func store(_ image: UIImage, for key: String) {
        memory.setObject(image, forKey: key as NSString)
        let url = cacheFile(for: key)
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? image.pngData()?.write(to: url, options: .atomic)
    }

    private func cacheFile(for key: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("videos", isDirectory: true)
            .appendingPathComponent("\(key).png")
    }
}
