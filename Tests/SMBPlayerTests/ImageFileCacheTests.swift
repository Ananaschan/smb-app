import XCTest
@testable import SMBPlayer

final class ImageFileCacheTests: XCTestCase {
    func testMediaCacheIsolatesSharesAndServerProfiles() {
        let item = RemoteItem(name: "a.jpg", path: "Photos/a.jpg", isDirectory: false,
                              size: 3, modifiedAt: nil)
        let server = SMBServer(displayName: "Home PC", host: "localhost")
        let secondProfile = SMBServer(displayName: "Home PC", host: "localhost")
        let key = MediaCacheKey.make(for: item, server: server, share: "Family")

        XCTAssertEqual(key, MediaCacheKey.make(for: item, server: server, share: "Family"))
        XCTAssertNotEqual(key, MediaCacheKey.make(for: item, server: server, share: "Work"))
        XCTAssertNotEqual(key, MediaCacheKey.make(for: item, server: secondProfile, share: "Family"))
    }

    func testInterruptedDownloadDoesNotPublishAndCanBeRetried() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data([0]).write(to: directory.appendingPathComponent(".previous-download.part"))
        let cache = ImageFileCache(directory: directory)

        do {
            _ = try await cache.file(for: "photo", expectedSize: 3) { temporary in
                try Data([1]).write(to: temporary)
                throw POSIXError(.ECONNRESET)
            }
            XCTFail("Expected the interrupted download to throw.")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ECONNRESET)
        }

        let cached = await cache.cachedFile(for: "photo", expectedSize: 3)
        XCTAssertNil(cached)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: directory.path), [])

        let photo = try await cache.file(for: "photo", expectedSize: 3) { temporary in
            try Data([1, 2, 3]).write(to: temporary)
        }
        XCTAssertEqual(try Data(contentsOf: photo), Data([1, 2, 3]))
    }

    func testTruncatedTransferIsRejectedEvenWhenTheDownloadReturnsSuccess() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ImageFileCache(directory: directory)

        do {
            _ = try await cache.file(for: "photo", expectedSize: 3) { temporary in
                try Data([1]).write(to: temporary)
            }
            XCTFail("Expected the size check to fail.")
        } catch ImageFileCache.TransferError.incomplete {
            let cached = await cache.cachedFile(for: "photo", expectedSize: 3)
            XCTAssertNil(cached)
        }
    }

    func testConcurrentReadersShareTheDownload() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ImageFileCache(directory: directory)
        let probe = DownloadProbe()

        async let thumbnail = cache.file(for: "photo", expectedSize: 3) { try await probe.download(to: $0) }
        async let preview = cache.file(for: "photo", expectedSize: 3) { try await probe.download(to: $0) }
        let (first, second) = try await (thumbnail, preview)
        let attempts = await probe.attempts
        XCTAssertEqual(first, second)
        XCTAssertEqual(attempts, 1)
    }

    func testCacheEvictsTheOldestOriginalAfterExceedingItsBudget() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let cache = ImageFileCache(directory: directory, byteLimit: 5)

        let first = try await cache.file(for: "first", expectedSize: 3) { try Data([1, 2, 3]).write(to: $0) }
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1)], ofItemAtPath: first.path)
        let second = try await cache.file(for: "second", expectedSize: 3) { try Data([4, 5, 6]).write(to: $0) }

        XCTAssertFalse(FileManager.default.fileExists(atPath: first.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: second.path))
    }

    private func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
    }
}

private actor DownloadProbe {
    private(set) var attempts = 0

    func download(to url: URL) async throws {
        attempts += 1
        try await Task.sleep(nanoseconds: 50_000_000)
        try Data([1, 2, 3]).write(to: url)
    }
}
