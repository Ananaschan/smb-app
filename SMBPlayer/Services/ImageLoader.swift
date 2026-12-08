import CryptoKit
import Foundation
import ImageIO
import UIKit

enum MediaCacheKey {
    static func make(for item: RemoteItem, server: SMBServer, share: String) -> String {
        let parts = [
            server.id.uuidString, server.host, String(server.port), server.domain,
            server.resolvedUsername, share, item.path, String(item.size),
            item.modifiedAt.map { String($0.timeIntervalSince1970) } ?? ""
        ]
        let digest = SHA256.hash(data: Data(parts.joined(separator: "\u{0}").utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}

actor ImageLoader {
    static let shared = ImageLoader()

    private static let jpegPrefixLength: UInt64 = 256 * 1024
    private static let transferLimit = 3
    private let memory = NSCache<NSString, UIImage>()
    private let files = ImageFileCache(
        directory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("images", isDirectory: true)
    )
    private var activeTransfers = 0
    private var transferWaiters: [CheckedContinuation<Void, Never>] = []

    init() {
        memory.totalCostLimit = 128 * 1024 * 1024
    }

    func thumbnail(for item: RemoteItem, service: SMBFileService) async throws -> UIImage? {
        try await image(for: item, service: service, maxPixelSize: 512, preferEmbedded: true)
    }

    func fullImage(for item: RemoteItem, service: SMBFileService) async throws -> UIImage? {
        try await image(for: item, service: service, maxPixelSize: 4096, preferEmbedded: false)
    }

    private func image(
        for item: RemoteItem,
        service: SMBFileService,
        maxPixelSize: Int,
        preferEmbedded: Bool
    ) async throws -> UIImage? {
        try Task.checkCancellation()
        let key = MediaCacheKey.make(for: item, server: service.server, share: service.share)
        let memoryKey = "\(key)-\(maxPixelSize)" as NSString
        if let cached = memory.object(forKey: memoryKey) {
            return cached
        }

        if let cachedURL = await files.cachedFile(for: key, expectedSize: item.size) {
            try Task.checkCancellation()
            return decodeFile(cachedURL, maxPixelSize: maxPixelSize, memoryKey: memoryKey)
        }

        if preferEmbedded, item.size > Int64(Self.jpegPrefixLength) * 2,
           item.fileExtension == "jpg" || item.fileExtension == "jpeg" {
            let prefix = try await withTransfer {
                try await service.read(item.path, range: 0..<Self.jpegPrefixLength)
            }
            try Task.checkCancellation()
            if let image = embeddedThumbnail(in: prefix, maxPixelSize: maxPixelSize) {
                return remember(image, key: memoryKey)
            }
        }

        guard item.size <= ImageFileCache.maxFileSize else { return nil }
        let fileURL = try await files.file(for: key, expectedSize: item.size) { destination in
            try await self.withTransfer {
                try await service.download(item.path, to: destination)
            }
        }
        try Task.checkCancellation()
        return decodeFile(fileURL, maxPixelSize: maxPixelSize, memoryKey: memoryKey)
    }

    private func decodeFile(_ fileURL: URL, maxPixelSize: Int, memoryKey: NSString) -> UIImage? {
        if let cached = memory.object(forKey: memoryKey) {
            return cached
        }
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil),
              let image = decode(source, maxPixelSize: maxPixelSize, embeddedOnly: false) else {
            return nil
        }
        return remember(image, key: memoryKey)
    }

    private func embeddedThumbnail(in prefix: Data, maxPixelSize: Int) -> CGImage? {
        let source = CGImageSourceCreateIncremental(nil)
        CGImageSourceUpdateData(source, prefix as CFData, false)
        return decode(source, maxPixelSize: maxPixelSize, embeddedOnly: true)
    }

    private func decode(_ source: CGImageSource, maxPixelSize: Int, embeddedOnly: Bool) -> CGImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: !embeddedOnly,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }

    private func remember(_ cgImage: CGImage, key: NSString) -> UIImage {
        let image = UIImage(cgImage: cgImage)
        memory.setObject(image, forKey: key, cost: cgImage.bytesPerRow * cgImage.height)
        return image
    }

    private func withTransfer<T>(_ operation: () async throws -> T) async throws -> T {
        if activeTransfers == Self.transferLimit {
            await withCheckedContinuation { transferWaiters.append($0) }
        } else {
            activeTransfers += 1
        }
        defer {
            if transferWaiters.isEmpty {
                activeTransfers -= 1
            } else {
                transferWaiters.removeFirst().resume()
            }
        }
        try Task.checkCancellation()
        return try await operation()
    }
}
