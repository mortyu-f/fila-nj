import Darwin
import FilaBackendKit
import FilaClient
import FilaFileOps
import FilaProtocol
import FilaRemote
import Foundation

/// Sends local requests to the app's main file session or to the service
/// already holding the selected folder's security-scoped grant. Both enforce
/// the same file-layer guard, and the grant stays revocable during a share.
final class WebDAVFileService: RemoteFileService {
    private let scoped: LocalFileService?

    init(scoped: LocalFileService? = nil) {
        self.scoped = scoped
    }

    func list(_ directory: String) async throws -> [FileNode] {
        if let scoped {
            var entries: [FileNode] = []
            var cursor: UInt64 = 0
            defer {
                if cursor != 0 {
                    let open = cursor
                    Task { try? await scoped.closeDirectory(cursor: open) }
                }
            }
            repeat {
                try Task.checkCancellation()
                let page = try await scoped.list(directory: directory, cursor: cursor)
                cursor = page.cursor
                guard page.entries.count <= DirectoryReader.maximumEntryCount - entries.count else {
                    throw FilaFailure(errno: E2BIG, path: directory)
                }
                entries.append(contentsOf: page.entries)
            } while cursor != 0
            return entries
        }
        return try await DirectoryReader.entries(in: directory, session: FileSession.shared)
    }

    func details(of path: String) async throws -> FileDetails {
        if let scoped { return try await scoped.details(of: path) }
        return try await FileSession.shared.perform(retryOnDisconnect: true) { try await $0.details(of: path) }
    }

    func open(_ path: String, flags: Int32, mode: mode_t) async throws -> Int32 {
        if let scoped { return try await scoped.open(path, flags: flags, mode: mode) }
        return try await FileSession.shared.perform { try await $0.open(path, flags: flags, mode: mode) }
    }

    func create(_ template: NodeTemplate, at path: String) async throws {
        if let scoped { return try await scoped.create(template, at: path, mode: nil) }
        try await FileSession.shared.perform { try await $0.create(template, at: path) }
    }

    func setAttributes(_ change: AttributeChange, at path: String) async throws {
        if let scoped {
            _ = try await scoped.setAttributes(change, at: path)
            return
        }
        _ = try await FileSession.shared.perform { try await $0.setAttributes(change, at: path) }
    }

    func rename(_ source: String, to destination: String, exclusive: Bool) async throws {
        if let scoped {
            return try await scoped.rename(source, to: destination, exclusive: exclusive, overrideGuard: false)
        }
        try await FileSession.shared.perform { try await $0.rename(source, to: destination, exclusive: exclusive) }
    }

    func replaceItem(at target: String, withTemporary temporary: String) async throws {
        if let scoped { return try await scoped.replaceItem(at: target, withTemporary: temporary) }
        try await FileSession.shared.perform { try await $0.replaceItem(at: target, withTemporary: temporary) }
    }

    /// Through `OperationCenter`, not straight at the link.
    ///
    /// Two reasons, and neither is tidiness. Job events arrive on one stream
    /// with one consumer, and that consumer is `OperationCenter` — a second
    /// reader would take events away from the transfers list. And a copy
    /// someone started from a Finder window is still work this device is
    /// doing: it belongs in the list, with a stop button, next to the copies
    /// the user started by hand.
    func run(_ job: JobRequest) async throws {
        // Copy, move and delete are the only three the server issues. A search
        // reports its matches on a stream nothing here reads, so asking for one
        // would hang rather than fail.
        guard let kind = Self.kind(of: job) else { throw FilaFailure(code: .invalidRequest) }
        if let scoped {
            let failure = try await scoped.awaitScopedJob(job)
            guard failure.code == .success else { throw failure }
            return
        }
        // Silent because nobody in the app asked for this: a Finder window on a
        // mounted volume probes constantly, and a toast per `.DS_Store` it
        // fails to delete would bury the toasts about something the user did.
        // The row still appears in the transfers list, which is the point.
        let failure = try await FileSession.shared.operations.awaitJob(
            job,
            kind: kind,
            subtitle: OperationCenter.describe(job.sources, destination: job.destination),
            feedback: .silent,
        )
        guard failure.code == .success else { throw failure }
    }

    private static func kind(of job: JobRequest) -> OperationCenter.Kind? {
        switch job.kind {
        case .copy: .copy
        case .move, .restore: .move
        case .delete: job.useTrash ? .trash : .delete
        case .search, .compress, .extract: nil
        }
    }
}

/// SMB and WebDAV favorites are published for browsing and downloading. A
/// request names only entries relative to the favorite's backend path.
final class RemoteFavoriteShare: RemoteFileService {
    let isReadOnly = true
    private let service: any FileService
    private let root: ServicePath

    init(service: any FileService, root: ServicePath) {
        self.service = service
        self.root = root
    }

    private func location(_ path: String) throws -> ServicePath {
        root.appending(try ServicePath(path))
    }

    func list(_ directory: String) async throws -> [FileNode] {
        var nodes: [FileNode] = []
        for try await batch in try await service.list(location(directory)) {
            guard batch.count <= DirectoryReader.maximumEntryCount - nodes.count else {
                throw FilaFailure(errno: E2BIG, path: directory)
            }
            nodes.append(contentsOf: batch.map(Self.node))
        }
        return nodes
    }

    func details(of path: String) async throws -> FileDetails {
        let entry = try await service.details(location(path))
        return FileDetails(
            path: path, node: Self.node(entry), extendedAttributes: [],
            hasAccessControlList: false, isDestructionProtected: true,
        )
    }

    func open(_ path: String, flags: Int32, mode _: mode_t) async throws -> Int32 {
        guard flags & (O_ACCMODE | O_CREAT | O_TRUNC | O_APPEND) == O_RDONLY else {
            throw FilaFailure(errno: EROFS, path: path)
        }
        let remote = try location(path)
        guard try await service.details(remote).kind == .file else {
            throw FilaFailure(errno: EACCES, path: path)
        }
        let session = await FileSession.shared
        let workspace = try await session.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }
        let staged = workspace.appendingPathComponent("download").path
        let descriptor = try await session.perform {
            try await $0.open(staged, flags: O_RDWR | O_CREAT | O_EXCL | O_CLOEXEC, mode: 0o600)
        }
        do {
            try await service.copyContents(of: remote, to: descriptor) { _ in }
            guard lseek(descriptor, 0, SEEK_SET) == 0 else { throw FilaFailure(errno: errno, path: path) }
            return descriptor
        } catch {
            close(descriptor)
            throw error
        }
    }

    func create(_: NodeTemplate, at path: String) async throws { throw FilaFailure(errno: EROFS, path: path) }
    func setAttributes(_: AttributeChange, at path: String) async throws { throw FilaFailure(errno: EROFS, path: path) }
    func rename(_ source: String, to _: String, exclusive _: Bool) async throws { throw FilaFailure(errno: EROFS, path: source) }
    func replaceItem(at target: String, withTemporary _: String) async throws { throw FilaFailure(errno: EROFS, path: target) }
    func run(_: JobRequest) async throws { throw FilaFailure(errno: EROFS) }

    static func node(_ entry: FileEntry) -> FileNode {
        let kind: FileKind = switch entry.kind {
        case .file: .regular
        case .directory: .directory
        default: .unknown
        }
        let modified = entry.modified?.timeIntervalSince1970 ?? 0
        return FileNode(
            name: entry.name, kind: kind, size: entry.size ?? 0, allocatedSize: 0,
            modified: modified, created: modified, accessed: modified, mode: 0,
            ownerID: 0, groupID: 0, systemFlags: 0, linkCount: 0, inode: 0,
        )
    }
}
