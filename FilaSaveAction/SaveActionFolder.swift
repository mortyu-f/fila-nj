import Darwin
import FilaBackendKit
import FilaFileOps
import FilaProtocol
import FilaSaveSupport
import Foundation

enum SaveActionFolder: Sendable {
    case local(LocalScope, ServicePath)
    case remote(any WritableFileService, ServicePath)

    struct NeedsGrant: Error {
        let root: String
        let path: ServicePath
    }

    final class LocalScope: Sendable {
        private let url: URL
        private let scoped: Bool

        init(_ url: URL, scoped: Bool = false) throws {
            guard !scoped || url.startAccessingSecurityScopedResource() else {
                throw CocoaError(.fileReadNoPermission)
            }
            self.url = url
            self.scoped = scoped
        }

        deinit { if scoped { url.stopAccessingSecurityScopedResource() } }

        func directory(_ path: ServicePath) throws -> URL {
            let root = try FilaPath.resolve(url.path)
            let child = path.components.reduce(root, FilaPath.join)
            let resolved = try FilaPath.resolve(child)
            // Keep every visited path under the same grant and do not
            // follow a nested link, including one changed after listing.
            guard resolved.utf8.elementsEqual(child.utf8),
                  !resolved.split(separator: "/").contains(Substring(FilaTrash.directoryName)) else {
                throw CocoaError(.fileReadNoPermission)
            }
            let result = URL(fileURLWithPath: resolved, isDirectory: true)
            guard try result.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else {
                throw CocoaError(.fileReadUnknown)
            }
            return result
        }

        func save(_ source: URL, suggestedName: String?, path: ServicePath) throws {
            let directory = try directory(path)
            if !scoped {
                try SharedDocuments.save(source, suggestedName: suggestedName, in: directory)
                return
            }
            var coordinationError: NSError?
            var write: Result<Void, Error>?
            NSFileCoordinator().coordinate(writingItemAt: directory, options: [], error: &coordinationError) { coordinated in
                write = Result {
                    // A provider that redirected the directory must be
                    // resolved through the user's grant again.
                    guard try FilaPath.resolve(coordinated.path).utf8.elementsEqual(directory.path.utf8) else {
                        throw CocoaError(.fileWriteNoPermission)
                    }
                    try SharedDocuments.save(source, suggestedName: suggestedName, in: coordinated)
                }
            }
            if let coordinationError { throw coordinationError }
            guard let write else { throw CocoaError(.fileWriteUnknown) }
            try write.get()
        }
    }

    static func open(_ location: SaveActionDestinations.Location, group: URL, groupID: String) throws -> SaveActionFolder {
        switch location {
        case let .documents(path):
            return .local(try LocalScope(SharedDocuments.directory(in: group)), path)
        case let .authorized(bookmark, root, path):
            do {
                var stale = false
                let url = try URL(resolvingBookmarkData: bookmark, options: [.withoutUI], relativeTo: nil, bookmarkDataIsStale: &stale)
                let scope = try LocalScope(url, scoped: true)
                _ = try scope.directory(path)
                return .local(scope, path)
            } catch {
                throw NeedsGrant(root: root, path: path)
            }
        case let .server(profile, path):
            let password = try profile.credentialKey.flatMap { try SaveActionKeychain(group: groupID).secret(for: $0) }
            return .remote(try SaveActionRemoteService.make(profile, password: password), path)
        case let .localPath(path):
            throw NeedsGrant(root: path, path: .root)
        }
    }

    func child(_ name: String) throws -> SaveActionFolder {
        switch self {
        case let .local(scope, path): .local(scope, try path.appending(name))
        case let .remote(service, path): .remote(service, try path.appending(name))
        }
    }

    func subfolders() async throws -> [String] {
        var names = Set<String>()
        switch self {
        case let .local(scope, path):
            let directory = try scope.directory(path)
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey]
            let children = try FileManager.default.contentsOfDirectory(
                at: directory, includingPropertiesForKeys: Array(keys),
            )
            for child in children {
                let values = try? child.resourceValues(forKeys: keys)
                if values?.isDirectory == true, values?.isSymbolicLink == false,
                   child.lastPathComponent != FilaTrash.directoryName {
                    names.insert(child.lastPathComponent)
                }
            }
        case let .remote(service, path):
            for try await batch in try await service.list(path) {
                try Task.checkCancellation()
                for item in batch where item.kind == .directory {
                    names.insert(item.name)
                }
                guard names.count <= 50_000 else { throw POSIXError(.E2BIG) }
            }
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func upload(_ staged: URL) async throws {
        guard case let .remote(service, path) = self else { throw POSIXError(.EINVAL) }
        let descriptor = try FileOperations(bootstrapRoot: "").open(staged.path, flags: O_RDONLY | O_NOFOLLOW, mode: 0)
        defer { close(descriptor) }
        var metadata = stat()
        guard fstat(descriptor, &metadata) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard metadata.st_mode & S_IFMT == S_IFREG else { throw POSIXError(.EINVAL) }
        for index in 0 ..< 1000 {
            try Task.checkCancellation()
            let target = try path.appending(SharedDocuments.availableName(staged.lastPathComponent, index: index))
            do {
                try await service.writeFile(from: descriptor, size: Int64(metadata.st_size), to: target, policy: .failIfExists) { _ in }
                return
            } catch WriteFailure.alreadyExists {
                guard lseek(descriptor, 0, SEEK_SET) == 0 else { throw POSIXError(.EIO) }
            }
        }
        throw POSIXError(.EEXIST)
    }
}
