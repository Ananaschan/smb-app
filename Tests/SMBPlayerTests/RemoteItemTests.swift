import XCTest
@testable import SMBPlayer

final class RemoteItemTests: XCTestCase {
    func testAutomaticSortUsesNewestFolderFirstAndFileNamesAscending() {
        let older = Date(timeIntervalSince1970: 1_000)
        let newer = Date(timeIntervalSince1970: 2_000)
        let entries: [RemoteItem] = [
            .init(name: "B.jpg", path: "B.jpg", isDirectory: false, size: 1, modifiedAt: newer),
            .init(name: "First Set", path: "First Set", isDirectory: true, size: 0, modifiedAt: older),
            .init(name: "Archive", path: "Archive", isDirectory: true, size: 0, modifiedAt: nil),
            .init(name: "Last Set", path: "Last Set", isDirectory: true, size: 0, modifiedAt: newer),
            .init(name: "A.jpg", path: "A.jpg", isDirectory: false, size: 1, modifiedAt: older),
            .init(name: "Another Set", path: "Another Set", isDirectory: true, size: 0, modifiedAt: older)
        ]

        let sorted = entries.sorted {
            RemoteFileSort.compares($0, $1, sort: .automatic, ascending: true)
        }

        XCTAssertEqual(sorted.map(\.name), ["Last Set", "Another Set", "First Set", "Archive", "A.jpg", "B.jpg"])
    }

    func testDirectoriesComeFirstWhenSortingByName() {
        let folder = RemoteItem(
            name: "Zeta 文件夹",
            path: "zeta",
            isDirectory: true,
            size: 0,
            modifiedAt: nil
        )
        let file = RemoteItem(
            name: "Alpha.mp4",
            path: "alpha.mp4",
            isDirectory: false,
            size: 100,
            modifiedAt: nil
        )

        XCTAssertTrue(
            RemoteFileSort.compares(
                folder,
                file,
                sort: .name,
                ascending: true
            )
        )
    }

    func testDateSortingDescending() {
        let older = RemoteItem(
            name: "old.jpg",
            path: "old.jpg",
            isDirectory: false,
            size: 1,
            modifiedAt: Date(timeIntervalSince1970: 1_000)
        )
        let newer = RemoteItem(
            name: "new.jpg",
            path: "new.jpg",
            isDirectory: false,
            size: 1,
            modifiedAt: Date(timeIntervalSince1970: 2_000)
        )

        XCTAssertTrue(
            RemoteFileSort.compares(
                newer,
                older,
                sort: .date,
                ascending: false
            )
        )
    }

    func testParentPath() {
        XCTAssertEqual(
            RemoteItem.parentPath(of: "Movies/2026/example.mkv"),
            "Movies/2026"
        )
        XCTAssertEqual(RemoteItem.parentPath(of: "root.mkv"), "")
    }

    func testJoiningPaths() {
        XCTAssertEqual(RemoteItem.path(byJoining: "Movies", "a.mkv"), "Movies/a.mkv")
        XCTAssertEqual(RemoteItem.path(byJoining: "", "a.mkv"), "a.mkv")
    }

    func testRemoteDirectoryKeepsOriginalUnicodeAtShareRoot() throws {
        let name = "いちこ\u{3099}"
        let row: [URLResourceKey: Any] = [
            .nameKey: name,
            .pathKey: "いちご",
            .fileResourceTypeKey: URLFileResourceType.directory
        ]

        let folder = try XCTUnwrap(RemoteItem(remoteRow: row, basePath: ""))

        XCTAssertTrue(folder.isDirectory)
        XCTAssertEqual(Array(folder.path.utf8), Array(name.utf8))
    }

    func testNestedRemoteDirectoryKeepsOriginalRelativePath() throws {
        let parent = "いちこ\u{3099}/한글"
        let name = "👩🏽‍💻 #100%20"
        let row: [URLResourceKey: Any] = [
            .nameKey: name,
            .pathKey: "/いちご/한글/👩🏽‍💻 #100%20",
            .fileResourceTypeKey: URLFileResourceType.directory
        ]

        let folder = try XCTUnwrap(RemoteItem(remoteRow: row, basePath: parent))

        XCTAssertEqual(Array(folder.path.utf8), Array("\(parent)/\(name)".utf8))
    }
}
