import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaLog
import UIKit
import UniformTypeIdentifiers

/// These grants belong to this app process and never go through filad.
@MainActor
final class AuthorizedFolders: NSObject, UIDocumentPickerDelegate {
    static let shared = AuthorizedFolders()
    nonisolated static let title = String(localized: "Authorized Folders")

    private nonisolated static let backendPrefix = "authorized-folder:"

    nonisolated static func owns(_ id: BackendID) -> Bool {
        id.rawValue.hasPrefix(backendPrefix)
    }

    private struct Grant: Codable {
        let id: UUID
        var bookmark: Data
        var displayName: String?
        var customName: String?

        var backendID: BackendID { BackendID(AuthorizedFolders.backendPrefix + id.uuidString) }
    }

    private let defaults = UserDefaults.standard
    private let storageKey = "authorizedFolderBookmarks"
    private let promptKey = "didRequestAuthorizedFolder"
    private var grants: [Grant] = []
    private var openOnSelection: ((BackendLocation) -> Void)?
    private var folders: [BackendID: LocalFileBackend] = [:]

    var roots: [BackendRoot] {
        grants.compactMap { folders[$0.backendID]?.root }
    }

    func saveActionRoot(_ id: BackendID, path: ServicePath = .root) -> SaveActionDestinations.Location? {
        guard let folder = folders[id], let grant = grants.first(where: { $0.backendID == id }) else { return nil }
        return .authorized(bookmark: grant.bookmark, rootPath: folder.rootPath, path: path)
    }

    func restore() {
        guard let data = defaults.data(forKey: storageKey) else { return }
        do {
            grants = try JSONDecoder().decode([Grant].self, from: data)
        } catch {
            FilaLog.warning("Could not read authorized folder bookmarks: \(error)")
            return
        }
        for index in grants.indices {
            do {
                var stale = false
                let url = try URL(
                    resolvingBookmarkData: grants[index].bookmark,
                    options: [.withoutUI],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale,
                )
                var grant = grants[index]
                try register(&grant, at: url)
                grants[index] = grant
                if stale {
                    grants[index].bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: [.localizedNameKey, .nameKey])
                }
            } catch {
                FilaLog.warning("Could not restore an authorized folder: \(error)")
            }
        }
        try? save()
    }

    func requestFirstLaunch(from presenter: UIViewController, open: @escaping (BackendLocation) -> Void) {
        guard !defaults.bool(forKey: promptKey) else { return }
        request(from: presenter, open: open)
    }

    func request(from presenter: UIViewController, open: @escaping (BackendLocation) -> Void) {
        guard openOnSelection == nil, presenter.viewIfLoaded?.window != nil,
              presenter.presentedViewController == nil
        else { return }
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
        picker.delegate = self
        openOnSelection = open
        defaults.set(true, forKey: promptKey)
        presenter.anchor(picker, to: presenter.view)
        presenter.present(picker, animated: true)
    }

    func documentPickerWasCancelled(_: UIDocumentPickerViewController) {
        openOnSelection = nil
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        let open = openOnSelection
        openOnSelection = nil
        guard let url = urls.first else { return }
        controller.dismiss(animated: true) {
            do {
                let location = try self.add(url)
                open?(location)
            } catch {
                FeedbackAlert.show(Self.title, message: FailureMessage.text(for: error))
            }
        }
    }

    private func add(_ url: URL) throws -> BackendLocation {
        guard url.startAccessingSecurityScopedResource() else {
            throw CocoaError(.fileReadNoPermission)
        }
        defer { url.stopAccessingSecurityScopedResource() }

        if let existing = folders.values.first(where: { $0.rootPath == url.path }) {
            return existing.root.location
        }
        let bookmark = try url.bookmarkData(options: .minimalBookmark, includingResourceValuesForKeys: [.localizedNameKey, .nameKey])
        var grant = Grant(id: UUID(), bookmark: bookmark)
        try register(&grant, at: url)
        grants.append(grant)
        try save()
        return .root(of: grant.backendID)
    }

    private func save() throws {
        defaults.set(try JSONEncoder().encode(grants), forKey: storageKey)
    }

    func remove(_ id: BackendID) async throws {
        let updated = grants.filter { $0.backendID != id }
        guard updated.count != grants.count else { return }
        defaults.set(try JSONEncoder().encode(updated), forKey: storageKey)
        grants = updated
        let backend = folders.removeValue(forKey: id)
        BackendComposition.host.removeBackend(id)
        defaults.removeObject(forKey: id.rawValue)
        await (backend?.access as? LocalFileService)?.revokeSecurityScopedAccess()
    }

    func setCustomName(_ name: String, for id: BackendID) throws {
        guard let index = grants.firstIndex(where: { $0.backendID == id }), let backend = folders[id] else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        var updated = grants
        updated[index].customName = name
        defaults.set(try JSONEncoder().encode(updated), forKey: storageKey)
        grants = updated
        backend.setDisplayName(name)
    }

    private func register(_ grant: inout Grant, at url: URL) throws {
        let access = try LocalFileService(securityScopedFolder: url)
        let values = try? url.resourceValues(forKeys: [.localizedNameKey, .nameKey])
        let leaf = url.lastPathComponent
        // Some Files providers expose an item's root on disk as Documents,
        // with its actual name available only in the provider's metadata.
        let providerName = [values?.localizedName, values?.name]
            .compactMap { $0 }
            .first { !$0.isEmpty && $0.caseInsensitiveCompare("Documents") != .orderedSame }
        let name = leaf.caseInsensitiveCompare("Documents") == .orderedSame
            ? (providerName ?? grant.displayName ?? leaf)
            : (leaf.isEmpty || leaf == "/" ? (providerName ?? grant.displayName ?? url.path) : leaf)
        grant.displayName = name
        let backend = LocalFileBackend(
            access: access,
            rootPath: url.path,
            displayName: grant.customName ?? name,
            artworkName: "folder",
            storage: UserDefaultsStorage<LocalFilePreferences>(defaults: defaults, key: grant.backendID.rawValue),
            environment: .init(),
            defaultFavorites: [],
            identifier: grant.backendID,
        )
        try BackendComposition.host.addBackend(backend) { location in
            guard let path = try? ServicePath(location.item) else { return nil }
            return FileServiceBrowserViewController(backend: backend, path: path)
        }
        folders[grant.backendID] = backend
    }
}
