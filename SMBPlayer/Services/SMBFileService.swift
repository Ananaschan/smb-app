import Foundation
import AMSMB2

struct SMBShare: Identifiable, Hashable {
    var id: String { name }
    let name: String
    let comment: String
}

enum SMBServiceError: LocalizedError {
    case invalidURL
    case partialDeletion(removed: Int, cause: Error)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "服务器地址无效"
        case .partialDeletion(let removed, let cause):
            return "已删除 \(removed) 项，其余项目未能全部删除。\(cause.localizedDescription)"
        }
    }
}

@MainActor
final class SMBFileService: ObservableObject {
    @Published var entries: [RemoteItem] = []
    @Published var errorMessage: String?

    nonisolated let server: SMBServer
    nonisolated let share: String
    private let password: String
    private var manager: SMB2Manager?
    private var connectionTask: Task<SMB2Manager, Error>?

    init(server: SMBServer, share: String, password: String) {
        self.server = server
        self.share = share
        self.password = password
    }

    func listShares() async throws -> [SMBShare] {
        AppLogger.shared.log("listShares \(server.displayName) @ \(server.host)")
        guard let manager = makeManager() else {
            AppLogger.shared.log("listShares failed: invalidURL")
            throw SMBServiceError.invalidURL
        }
        manager.timeout = 30
        do {
            let shares = try await manager.listShares()
            let result = shares
                .filter { !$0.name.hasSuffix("$") }
                .map { SMBShare(name: $0.name, comment: $0.comment) }
            AppLogger.shared.log("listShares found \(result.count) shares")
            return result
        } catch {
            AppLogger.shared.log("listShares failed: \(error.localizedDescription)")
            throw error
        }
    }

    private func connectedManager() async throws -> SMB2Manager {
        if let manager {
            return manager
        }
        if let connectionTask {
            return try await connectionTask.value
        }
        guard let candidate = makeManager() else {
            throw SMBServiceError.invalidURL
        }

        let task = Task {
            defer { connectionTask = nil }
            AppLogger.shared.log("connect share \(share) @ \(server.host)")
            try await candidate.connectShare(name: share)
            manager = candidate
            return candidate
        }
        connectionTask = task
        return try await task.value
    }

    func listDirectory(at path: String) async throws -> [RemoteItem] {
        AppLogger.shared.log("listDirectory path=\(path) share=\(share)")
        do {
            let items = try await withManager(retryRead: true) { manager in
                try await listDirectory(at: path, using: manager)
            }
            AppLogger.shared.log("listDirectory found \(items.count) items")
            return items
        } catch {
            AppLogger.shared.log("listDirectory failed: \(error.localizedDescription)")
            throw error
        }
    }

    func read(_ path: String, range: Range<UInt64>? = nil) async throws -> Data {
        try await withManager(retryRead: true) { manager in
            try await manager.contents(atPath: path, range: range)
        }
    }

    func download(_ path: String, to url: URL) async throws {
        AppLogger.shared.log("download \(path)")
        do {
            try await withManager(retryRead: true) { manager in
                try await manager.downloadItem(atPath: path, to: url, progress: nil)
            }
            AppLogger.shared.log("download completed \(path)")
        } catch {
            AppLogger.shared.log("download failed: \(error.localizedDescription)")
            throw error
        }
    }

    func createFolder(named name: String, in path: String) async throws {
        try await withManager { manager in
            try await manager.createDirectory(atPath: RemoteItem.path(byJoining: path, name))
        }
    }

    func createEmptyFile(named name: String, in path: String) async throws {
        try await withManager { manager in
            try await manager.write(
                data: Data(),
                toPath: RemoteItem.path(byJoining: path, name),
                progress: nil
            )
        }
    }

    func rename(_ item: RemoteItem, newName: String, in path: String) async throws {
        try await withManager { manager in
            let destination = RemoteItem.path(byJoining: path, newName)
            try await manager.moveItem(atPath: item.path, toPath: destination)
        }
    }

    func delete(_ item: RemoteItem) async throws {
        try await withManager { manager in
            try await SMBDeletion.remove(item) { path in
                try await listDirectory(at: path, using: manager)
            } deleteItem: { entry in
                if entry.isDirectory {
                    try await manager.removeDirectory(atPath: entry.path, recursive: false)
                } else {
                    try await manager.removeFile(atPath: entry.path)
                }
            }
        }
    }

    private func listDirectory(at path: String, using manager: SMB2Manager) async throws -> [RemoteItem] {
        let rows = try await manager.contentsOfDirectory(atPath: path)
        return rows.compactMap { RemoteItem(remoteRow: $0, basePath: path) }
    }

    private func withManager<T>(
        retryRead: Bool = false,
        _ operation: (SMB2Manager) async throws -> T
    ) async throws -> T {
        do {
            return try await perform(operation)
        } catch where retryRead && Self.isConnectionFailure(error) {
            return try await perform(operation)
        }
    }

    private func perform<T>(_ operation: (SMB2Manager) async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let manager = try await connectedManager()
        try Task.checkCancellation()
        do {
            return try await operation(manager)
        } catch {
            if self.manager === manager, Self.isConnectionFailure(error) {
                self.manager = nil
            }
            throw error
        }
    }

    private static func isConnectionFailure(_ error: Error) -> Bool {
        if case .partialDeletion(_, let cause)? = error as? SMBServiceError {
            return isConnectionFailure(cause)
        }
        guard let code = (error as? POSIXError)?.code else { return false }
        switch code {
        case .ECONNRESET, .ECONNABORTED, .ECONNREFUSED, .EHOSTDOWN, .EHOSTUNREACH,
             .ENETDOWN, .ENETRESET, .ENETUNREACH, .ENOTCONN, .EPIPE, .ETIMEDOUT, .EIO:
            return true
        default:
            return false
        }
    }

    private func makeManager() -> SMB2Manager? {
        guard let url = server.baseURL else { return nil }
        return SMB2Manager(
            url: url,
            domain: server.domain,
            credential: URLCredential(
                user: server.resolvedUsername,
                password: password,
                persistence: .forSession
            )
        )
    }
}

@MainActor
enum SMBDeletion {
    static func remove(
        _ root: RemoteItem,
        children: (String) async throws -> [RemoteItem],
        deleteItem: (RemoteItem) async throws -> Void
    ) async throws {
        var pending = [root]
        var visited: [RemoteItem] = []
        while let item = pending.popLast() {
            try Task.checkCancellation()
            visited.append(item)
            if item.isDirectory {
                pending.append(contentsOf: try await children(item.path))
            }
        }

        var removed = 0
        do {
            for item in visited.reversed() {
                try Task.checkCancellation()
                try await deleteItem(item)
                removed += 1
            }
        } catch {
            guard removed > 0 else { throw error }
            throw SMBServiceError.partialDeletion(removed: removed, cause: error)
        }
    }
}
