import XCTest
@testable import SMBPlayer

final class SMBFileTests: XCTestCase {
    func testServerAddressValidation() {
        let server = SMBServer(displayName: "Home PC", host: " 192.168.1.20 ", port: 1445)
        XCTAssertEqual(server.baseURL?.host, "192.168.1.20")
        XCTAssertEqual(server.baseURL?.port, 1445)

        for port in [-1, 0, 65_536] {
            XCTAssertNil(SMBServer(displayName: "PC", host: "localhost", port: port).baseURL)
        }
        XCTAssertNil(SMBServer(displayName: "PC", host: "smb://localhost/share").baseURL)
    }

    @MainActor
    func testRecursiveDeletionUsesOriginalNamesAndDeletesLeavesFirst() async throws {
        let root = RemoteItem(name: "Photos", path: "Photos", isDirectory: true, size: 0, modifiedAt: nil)
        let name = "いちこ\u{3099} 👩🏽‍💻"
        let childPath = "Photos/\(name)"
        let child = try XCTUnwrap(RemoteItem(remoteRow: [
            .nameKey: name,
            .pathKey: "/Photos/いちご 👩🏽‍💻",
            .fileResourceTypeKey: URLFileResourceType.directory
        ], basePath: root.path))
        let photo = RemoteItem(name: "한글.jpg", path: "\(childPath)/한글.jpg", isDirectory: false,
                               size: 1, modifiedAt: nil)
        var listed: [[UInt8]] = []
        var deleted: [[UInt8]] = []

        try await SMBDeletion.remove(root) { path in
            listed.append(Array(path.utf8))
            return path == root.path ? [child] : [photo]
        } deleteItem: { item in
            deleted.append(Array(item.path.utf8))
        }

        XCTAssertEqual(listed, [Array(root.path.utf8), Array(childPath.utf8)])
        XCTAssertEqual(deleted, [Array(photo.path.utf8), Array(childPath.utf8), Array(root.path.utf8)])
    }

    @MainActor
    func testListingFailureStopsDeletionBeforeAnyItemIsRemoved() async throws {
        let root = RemoteItem(name: "Photos", path: "Photos", isDirectory: true, size: 0, modifiedAt: nil)
        var deletionStarted = false

        do {
            try await SMBDeletion.remove(root) { _ in
                throw POSIXError(.ECONNRESET)
            } deleteItem: { _ in
                deletionStarted = true
            }
            XCTFail("Expected directory enumeration to fail.")
        } catch let error as POSIXError {
            XCTAssertEqual(error.code, .ECONNRESET)
        }

        XCTAssertFalse(deletionStarted)
    }

    @MainActor
    func testDeletionReportsPartialFailureWithoutRetryingTheWrite() async throws {
        let root = RemoteItem(name: "Photos", path: "Photos", isDirectory: true, size: 0, modifiedAt: nil)
        let photo = RemoteItem(name: "a.jpg", path: "Photos/a.jpg", isDirectory: false,
                              size: 1, modifiedAt: nil)
        var attempted: [String] = []

        do {
            try await SMBDeletion.remove(root) { _ in [photo] } deleteItem: { item in
                attempted.append(item.path)
                if item.isDirectory { throw POSIXError(.EACCES) }
            }
            XCTFail("Expected a partial deletion error.")
        } catch SMBServiceError.partialDeletion(let removed, let cause) {
            XCTAssertEqual(removed, 1)
            XCTAssertEqual((cause as? POSIXError)?.code, .EACCES)
        }

        XCTAssertEqual(attempted, [photo.path, root.path])
    }
}
