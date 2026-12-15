import FilaBackendKit
import FilaFileOps
import FilaLog
import Foundation

/// Publishes the current destination list for the extension without opening
/// any of the directories or making a network request.
@MainActor
final class SaveActionCatalog {
    static let shared = SaveActionCatalog()

    private var lastExport: SaveActionDestinations?
    private var preparedKeys = Set<String>()
    private var updates: Task<Void, Never>?

    func start() {
        guard updates == nil else { return }
        let changes = BackendComposition.sidebar.updates()
        publish()
        updates = Task { for await _ in changes { publish() } }
    }

    func publish() {
        guard let group = SharedDocuments.groupContainer() else { return }
        let grants = AuthorizedFolders.shared
        let authorized = grants.roots.compactMap { root -> SaveActionDestinations.Row? in
            guard let location = grants.saveActionRoot(root.location.backend) else { return nil }
            return .init(title: root.displayName, location: location)
        }

        var profiles: [BackendID: SaveActionDestinations.RemoteProfile] = [:]
        let servers = BackendComposition.fileBackends.compactMap { backend -> SaveActionDestinations.Row? in
            guard let remote = backend as? any SaveActionRemoteBackend,
                  let profile = try? remote.saveActionProfile() else { return nil }
            profiles[remote.id] = profile
            if let key = profile.credentialKey, preparedKeys.insert(key).inserted {
                do {
                    let secret = try BackendComposition.host.credentials.secret(for: key)
                    if !KeychainCredentialStore.updateSaveActionSecret(secret, for: key) {
                        preparedKeys.remove(key)
                    }
                } catch {
                    preparedKeys.remove(key)
                    FilaLog.warning("Could not read a Save to Fila credential: \(error)")
                }
            }
            return .init(title: backend.root.displayName, detail: backend.root.detail, location: .server(profile, .root))
        }
        preparedKeys.formIntersection(profiles.values.compactMap(\.credentialKey))

        let local = FileSession.shared.local
        let documents = SidebarLocation.documentsPath
        let localGrants = authorized.sorted { lhs, rhs in
            func depth(_ row: SaveActionDestinations.Row) -> Int {
                guard case let .authorized(_, path, _) = row.location else { return 0 }
                return path.utf8.count
            }
            return depth(lhs) > depth(rhs)
        }
        let favorites = SidebarLocation.favorites.compactMap { item -> SaveActionDestinations.Row? in
            let location: SaveActionDestinations.Location
            if item.backend == local.id {
                let absolute = local.absolutePath(item.path)
                if let documents, let relative = Self.relativePath(absolute, under: documents) {
                    location = .documents(relative)
                } else if let granted = Self.containingGrant(absolute, among: localGrants) {
                    location = granted
                } else {
                    location = .localPath(absolute)
                }
            } else if let granted = grants.saveActionRoot(item.backend, path: item.path) {
                location = granted
            } else if let profile = profiles[item.backend] {
                location = .server(profile, item.path)
            } else {
                return nil
            }
            let root = BackendComposition.registry.backend(item.backend)?.root.displayName ?? local.root.displayName
            let title = item.path.name ?? root
            let detail = [root, item.path.parent?.description ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
            return .init(title: FilePresentation.visibleName(title), detail: detail, location: location)
        }
        let catalog = SaveActionDestinations(authorized: authorized, servers: servers, favorites: favorites)
        guard catalog != lastExport else { return }
        do {
            let data = try JSONEncoder().encode(catalog)
            try data.write(to: group.appendingPathComponent(SaveActionDestinations.filename), options: .atomic)
            lastExport = catalog
        } catch {
            FilaLog.warning("Could not publish Save to Fila destinations: \(error)")
        }
    }

    private static func containingGrant(_ path: String, among grants: [SaveActionDestinations.Row]) -> SaveActionDestinations.Location? {
        for grant in grants {
            if case let .authorized(bookmark, root, _) = grant.location, let relative = relativePath(path, under: root) {
                return .authorized(bookmark: bookmark, rootPath: root, path: relative)
            }
        }
        return nil
    }

    private static func relativePath(_ path: String, under root: String) -> ServicePath? {
        if path.utf8.elementsEqual(root.utf8) { return .root }
        let prefix = root.hasSuffix("/") ? root : root + "/"
        guard path.utf8.starts(with: prefix.utf8) else { return nil }
        return try? ServicePath(String(decoding: path.utf8.dropFirst(prefix.utf8.count), as: UTF8.self))
    }
}
