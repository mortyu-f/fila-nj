import FilaBackendKit
import FilaFileOps
import SnapKit
import UIKit
import UniformTypeIdentifiers

/// Presents the destination picker within the action. The host's file
/// representations stay valid until the extension finishes the import.
final class SaveActionViewController: UIViewController, UIDocumentPickerDelegate {
    private let navigator = UINavigationController()
    private var workspace: (group: URL, identifier: String)?
    private var authorization: (request: SaveActionFolder.NeedsGrant, row: SaveActionDestinations.Row)?
    private var providers: [NSItemProvider] = []

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .systemBackground
        providers = (extensionContext?.inputItems as? [NSExtensionItem] ?? []).flatMap { $0.attachments ?? [] }
        addChild(navigator)
        view.addSubview(navigator.view)
        navigator.view.snp.makeConstraints { $0.edges.equalToSuperview() }
        navigator.didMove(toParent: self)

        guard let identifier = SharedDocuments.groupIdentifier(),
              let group = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) else {
            showResult(String(localized: "Shared Fila Documents is unavailable. The app and its sharing extension need the same App Group."))
            return
        }
        workspace = (group, identifier)
        guard !providers.isEmpty, providers.count <= 100 else {
            showResult(String(localized: "Unable to save the selected files."))
            return
        }
        showDestinations()
    }

    private var catalog: SaveActionDestinations {
        guard let group = workspace?.group,
              let data = try? Data(contentsOf: group.appendingPathComponent(SaveActionDestinations.filename)) else { return .init() }
        return (try? JSONDecoder().decode(SaveActionDestinations.self, from: data)) ?? .init()
    }

    private func showDestinations() {
        let saved = catalog
        let page = SaveActionList(title: String(localized: "Save to fila-nj"))
        page.navigationItem.leftBarButtonItem = UIBarButtonItem(
            title: String(localized: "Cancel"), style: .plain, target: self, action: #selector(finish),
        )

        func choices(_ rows: [SaveActionDestinations.Row]) -> [SaveActionList.Row] {
            rows.map { row in .init(title: row.title, detail: row.detail, folder: true) { [weak self] in self?.open(row) } }
        }

        let documents = SaveActionDestinations.Row(title: String(localized: "Fila Documents"), location: .documents(.root))
        page.sections = [
            .init(title: String(localized: "Places"), rows: choices([documents])),
            .init(title: String(localized: "Authorized Folders"), rows: choices(saved.authorized)),
            .init(title: String(localized: "Servers"), rows: choices(saved.servers)),
            .init(title: String(localized: "Personal Favorites"), rows: choices(saved.favorites)),
        ].filter { !$0.rows.isEmpty }
        navigator.setViewControllers([page], animated: false)
    }

    private func open(_ row: SaveActionDestinations.Row) {
        guard let workspace else { return }
        do {
            let folder = try SaveActionFolder.open(row.location, group: workspace.group, groupID: workspace.identifier)
            browse(folder, title: row.title, from: row)
        } catch let request as SaveActionFolder.NeedsGrant {
            requestFolder(request, row: row)
        } catch {
            showFolderError(error, title: row.title)
        }
    }

    private func requestFolder(_ request: SaveActionFolder.NeedsGrant, row: SaveActionDestinations.Row) {
        let page = SaveActionList(title: row.title)
        page.sections = [.init(title: nil, rows: [
            .init(title: String(localized: "Choose the same folder in Files to allow access."), detail: request.root),
            .init(title: String(localized: "Authorize Folder…")) { [weak self] in
                guard let self else { return }
                let picker = UIDocumentPickerViewController(forOpeningContentTypes: [.folder], asCopy: false)
                picker.directoryURL = URL(fileURLWithPath: request.root, isDirectory: true)
                picker.delegate = self
                authorization = (request, row)
                present(picker, animated: true)
            },
        ])]
        navigator.pushViewController(page, animated: true)
    }

    func documentPickerWasCancelled(_: UIDocumentPickerViewController) { authorization = nil }

    func documentPicker(_: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard let pending = authorization else { return }
        authorization = nil
        guard let url = urls.first else { return }
        do {
            let scope = try SaveActionFolder.LocalScope(url, scoped: true)
            let picked = try scope.directory(.root).path
            guard let expected = try? FilaPath.resolve(pending.request.root),
                  picked.utf8.elementsEqual(expected.utf8) else {
                showFolderError(PickerError.differentFolder, title: pending.row.title)
                return
            }
            browse(.local(scope, pending.request.path), title: pending.row.title, from: pending.row)
        } catch {
            showFolderError(error, title: pending.row.title)
        }
    }

    private func browse(_ folder: SaveActionFolder, title: String, from source: SaveActionDestinations.Row) {
        let page = SaveActionList(title: title)
        let save = UIBarButtonItem(
            title: String(localized: "Save Here"), style: .done,
            target: nil, action: nil,
        )
        save.primaryAction = UIAction { [weak self] _ in self?.saveFiles(into: folder, source: source) }
        save.isEnabled = false
        page.navigationItem.rightBarButtonItem = save
        page.sections = [.init(title: nil, rows: [.init(title: String(localized: "Reading Folder…"))])]
        navigator.pushViewController(page, animated: true)

        page.work = Task { [weak self, weak page] in
            do {
                let folders = try await folder.subfolders()
                guard !Task.isCancelled, let page else { return }
                let rows = folders.map { name in
                    SaveActionList.Row(title: name, folder: true) { [weak self] in
                        do {
                            let child = try folder.child(name)
                            self?.browse(child, title: name, from: source)
                        } catch {
                            self?.showFolderError(error, title: name)
                        }
                    }
                }
                page.sections = [.init(title: nil, rows: rows.isEmpty
                    ? [.init(title: String(localized: "This folder is empty. You can still choose it."))]
                    : rows)]
                save.isEnabled = true
            } catch {
                guard !Task.isCancelled else { return }
                page?.sections = [.init(title: nil, rows: [
                    .init(title: String(localized: "Unable to Read Folder"), detail: error.localizedDescription),
                ])]
            }
        }
    }

    private func showFolderError(_ error: Error, title: String) {
        let page = SaveActionList(title: title)
        page.sections = [.init(title: nil, rows: [
            .init(title: String(localized: "Unable to Read Folder"), detail: error.localizedDescription),
        ])]
        navigator.pushViewController(page, animated: true)
    }

    private func saveFiles(into folder: SaveActionFolder, source: SaveActionDestinations.Row) {
        let page = SaveActionList(title: String(localized: "Save to fila-nj"))
        page.sections = [.init(title: nil, rows: [.init(title: String(localized: "Saving to fila-nj…"))])]
        navigator.setViewControllers([page], animated: false)
        page.work = Task { [weak self] in
            guard let self else { return }
            var saved = 0
            do {
                for provider in providers {
                    try Task.checkCancellation()
                    guard canSave(to: source.location) else { throw PickerError.destinationChanged }
                    try await Self.save(provider, into: folder)
                    saved += 1
                }
                showResult(String(localized: "Saved \(saved) files."))
            } catch {
                showResult(String(localized: "Saved \(saved) of \(providers.count) files.") + "\n\n" + error.localizedDescription)
            }
        }
    }

    private func canSave(to location: SaveActionDestinations.Location) -> Bool {
        // Fila Documents is available before the main app publishes a catalog.
        if case let .documents(path) = location, path.isRoot { return true }
        let current = catalog
        return (current.authorized + current.servers + current.favorites).contains { $0.location == location }
    }

    private func showResult(_ message: String) {
        let page = SaveActionList(title: String(localized: "Save to fila-nj"))
        page.sections = [.init(title: nil, rows: [.init(title: message)])]
        page.navigationItem.rightBarButtonItem = UIBarButtonItem(
            title: String(localized: "Done"), style: .done, target: self, action: #selector(finish),
        )
        navigator.setViewControllers([page], animated: false)
    }

    @objc private func finish() {
        extensionContext?.completeRequest(returningItems: nil)
    }

    private enum PickerError: LocalizedError {
        case differentFolder, destinationChanged

        var errorDescription: String? {
            switch self {
            case .differentFolder: String(localized: "Choose the same folder in Files to allow access.")
            case .destinationChanged: String(localized: "The destination changed. Open the share menu and choose it again.")
            }
        }
    }

    private static func save(_ provider: NSItemProvider, into folder: SaveActionFolder) async throws {
        switch folder {
        case let .local(scope, path):
            try await receive(provider) { url, name in try scope.save(url, suggestedName: name, path: path) }
        case .remote:
            let workspace = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            try FileManager.default.createDirectory(at: workspace, withIntermediateDirectories: false)
            defer { try? FileManager.default.removeItem(at: workspace) }
            let staged = try await receive(provider) { url, name in
                try SharedDocuments.save(url, suggestedName: name, in: workspace)
            }
            try await folder.upload(staged)
        }
    }

    private static func receive<T: Sendable>(
        _ provider: NSItemProvider,
        copy: @escaping @Sendable (URL, String?) throws -> T,
    ) async throws -> T {
        let type = provider.registeredTypeIdentifiers.first { candidate in
            guard let type = UTType(candidate) else { return false }
            return type.conforms(to: .data) && !type.conforms(to: .url)
        }
        let suggestedName = provider.suggestedName
        // The provider's temporary URL is valid only during this callback.
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<T, Error>) in
            @Sendable func receive(_ url: URL?, _ error: Error?) {
                continuation.resume(with: Result {
                    guard let url, url.isFileURL else { throw error ?? POSIXError(.EINVAL) }
                    let scoped = url.startAccessingSecurityScopedResource()
                    defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                    return try copy(url, suggestedName)
                })
            }
            if let type {
                provider.loadFileRepresentation(forTypeIdentifier: type, completionHandler: receive)
            } else if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, error in
                    receive(item as? URL, error)
                }
            } else {
                continuation.resume(throwing: POSIXError(.ENOTSUP))
            }
        }
    }
}
