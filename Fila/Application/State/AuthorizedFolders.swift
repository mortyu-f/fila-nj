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
    static let title = String(localized: "Authorized Folders")

    private struct Grant: Codable {
        let id: UUID
        var bookmark: Data

        var backendID: BackendID { BackendID("authorized-folder:" + id.uuidString) }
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
                try register(grants[index], at: url)
                if stale {
                    grants[index].bookmark = try url.bookmarkData(options: .minimalBookmark)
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
        let grant = try Grant(id: UUID(), bookmark: url.bookmarkData(options: .minimalBookmark))
        try register(grant, at: url)
        grants.append(grant)
        try save()
        return .root(of: grant.backendID)
    }

    private func save() throws {
        defaults.set(try JSONEncoder().encode(grants), forKey: storageKey)
    }

    private func register(_ grant: Grant, at url: URL) throws {
        let backend = try LocalFileBackend(
            access: LocalFileService(securityScopedFolder: url),
            rootPath: url.path,
            displayName: url.lastPathComponent,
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
