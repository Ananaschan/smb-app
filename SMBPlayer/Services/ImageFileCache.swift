import Foundation

actor ImageFileCache {
    static let maxFileSize: Int64 = 500 * 1024 * 1024

    enum TransferError: LocalizedError {
        case incomplete

        var errorDescription: String? { "图片未完整下载，请重试。" }
    }

    private let directory: URL
    private let byteLimit: Int64
    private let fileManager = FileManager.default
    private var downloads: [String: Task<URL, Error>] = [:]
    private var checkedExistingFiles = false

    init(directory: URL, byteLimit: Int64 = 1024 * 1024 * 1024) {
        self.directory = directory
        self.byteLimit = byteLimit
    }

    func cachedFile(for key: String, expectedSize: Int64) -> URL? {
        let url = directory.appendingPathComponent(key)
        if !checkedExistingFiles {
            checkedExistingFiles = true
            removeInterruptedDownloads()
            trim(protecting: url)
        }
        guard isComplete(url, expectedSize: expectedSize) else { return nil }
        try? fileManager.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
        return url
    }

    func file(
        for key: String,
        expectedSize: Int64,
        download: @escaping (URL) async throws -> Void
    ) async throws -> URL {
        if let cached = cachedFile(for: key, expectedSize: expectedSize) {
            return cached
        }
        if let pending = downloads[key] {
            return try await pending.value
        }

        let task = Task {
            let destination = directory.appendingPathComponent(key)
            let temporary = directory.appendingPathComponent(".\(UUID().uuidString).part")
            defer {
                downloads[key] = nil
                try? fileManager.removeItem(at: temporary)
            }
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try await download(temporary)
            guard isComplete(temporary, expectedSize: expectedSize) else {
                throw TransferError.incomplete
            }
            if fileManager.fileExists(atPath: destination.path) {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.moveItem(at: temporary, to: destination)
            trim(protecting: destination)
            return destination
        }
        downloads[key] = task
        return try await task.value
    }

    private func isComplete(_ url: URL, expectedSize: Int64) -> Bool {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize,
              size > 0, Int64(size) <= Self.maxFileSize else {
            return false
        }
        return expectedSize <= 0 || Int64(size) == expectedSize
    }

    private func removeInterruptedDownloads() {
        guard let urls = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        for url in urls where url.lastPathComponent.hasPrefix(".") && url.pathExtension == "part" {
            try? fileManager.removeItem(at: url)
        }
    }

    private func trim(protecting destination: URL) {
        let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles
        ) else { return }
        let files = urls.compactMap { url -> (url: URL, bytes: Int64, date: Date)? in
            guard let values = try? url.resourceValues(forKeys: keys),
                  values.isRegularFile == true, let size = values.fileSize else { return nil }
            return (url, Int64(size), values.contentModificationDate ?? .distantPast)
        }
        var total = files.reduce(0) { $0 + $1.bytes }
        guard total > byteLimit else { return }
        for file in files.sorted(by: { $0.date < $1.date }) {
            guard total > byteLimit else { break }
            guard file.url != destination, downloads[file.url.lastPathComponent] == nil else { continue }
            if (try? fileManager.removeItem(at: file.url)) != nil {
                total -= file.bytes
            }
        }
    }
}
