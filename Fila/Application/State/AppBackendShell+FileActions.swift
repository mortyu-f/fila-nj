import AlertController
import FilaBackendKit
import FilaBackendUI
import FilaProtocol
import UIKit

extension AppBackendShell {
    func shareFiles(_ files: [FileLocation], from presenter: UIViewController) {
        FileShare.present(files.map(FileReference.remote), from: presenter)
    }

    func authorizeFolder(from presenter: UIViewController) {
        AuthorizedFolders.shared.request(from: presenter) { [weak presenter] location in
            guard let screen = SidebarLocation.screen(for: location) else { return }
            presenter?.shell?.replace(screen)
        }
    }

    func editActions(
        in backend: any FileBackend,
        directory: ServicePath,
        entry: FileEntry?,
        from presenter: UIViewController,
    ) -> [UIMenuElement] {
        guard let entry else {
            let newFolder = UIAction(title: String(localized: "New Folder"), image: UIImage(systemName: "folder.badge.plus")) { [weak presenter] _ in
                guard let presenter else { return }
                let prompt = AlertInputViewController(
                    title: String.LocalizationValue("New Folder"),
                    message: String.LocalizationValue("The folder is created in the current location."),
                    placeholder: String.LocalizationValue("Folder name"),
                    text: "",
                    doneButtonText: String.LocalizationValue("Create"),
                ) { name in
                    self.mutate(backend, directory: directory) { service in
                        try await service.createDirectory(directory.appending(name))
                    }
                }.typingLiterally()
                presenter.present(prompt, animated: true)
            }
            guard directory.isRoot,
                  AuthorizedFolders.shared.roots.contains(where: { $0.location.backend == backend.id })
            else { return [newFolder] }
            let renameBookmark = UIAction(title: String(localized: "Rename Folder Bookmark…"), image: UIImage(systemName: "pencil")) { [weak presenter] _ in
                guard let presenter else { return }
                let prompt = AlertInputViewController(
                    title: String.LocalizationValue("Rename Folder Bookmark…"),
                    message: String.LocalizationValue("Choose the name displayed in Fila."),
                    placeholder: String.LocalizationValue("Name"),
                    text: backend.root.displayName,
                    doneButtonText: String.LocalizationValue("Save"),
                ) { name in
                    do { try AuthorizedFolders.shared.setCustomName(name, for: backend.id) }
                    catch { self.reportFileActionError(error) }
                }
                presenter.present(prompt, animated: true)
            }
            return [newFolder, renameBookmark]
        }
        guard let path = try? directory.appending(entry.name) else { return [] }
        let rename = UIAction(title: String(localized: "Rename"), image: UIImage(systemName: "pencil")) { [weak presenter] _ in
            guard let presenter else { return }
            let prompt = AlertInputViewController(
                title: String.LocalizationValue("Rename"),
                message: String.LocalizationValue("Enter a new name. The item stays in the same folder."),
                placeholder: String.LocalizationValue("New name"),
                text: entry.name,
                doneButtonText: String.LocalizationValue("Rename"),
            ) { name in
                guard !name.utf8.elementsEqual(entry.name.utf8) else { return }
                self.mutate(backend, directory: directory) { service in
                    try await service.move(path, to: directory.appending(name), policy: .failIfExists)
                }
            }.typingLiterally()
            presenter.present(prompt, animated: true)
        }
        let isDirectory = entry.kind == .directory
        let remove = UIAction(
            title: isDirectory ? String(localized: "Delete Empty Folder") : String(localized: "Delete"),
            image: UIImage(systemName: "trash"),
            attributes: .destructive,
        ) { [weak presenter] _ in
            guard let presenter else { return }
            self.confirmPermanentDeletion(
                from: presenter,
                title: entry.name,
                message: String(localized: "This item will be permanently deleted."),
                confirmTitle: String(localized: "Delete"),
            ) {
                self.mutate(backend, directory: directory) { service in
                    if isDirectory {
                        try await service.removeEmptyDirectory(path)
                    } else {
                        try await service.removeFile(path)
                    }
                }
            }
        }
        guard entry.kind == .file || isDirectory else { return [rename, remove] }
        var actions: [UIMenuElement] = [rename, remove]
        if entry.kind == .file, FileActions.offersExtraction(entry.name) {
            actions.append(UIAction(title: String(localized: "Extract"), image: UIImage(systemName: "archivebox")) { [weak presenter] _ in
                guard let presenter else { return }
                self.runArchive(in: backend, path: path, folder: directory, from: presenter, format: nil)
            })
        }
        actions.append(CompressViewController.formatMenu { [weak presenter] format in
            guard let presenter else { return }
            self.runArchive(in: backend, path: path, folder: directory, from: presenter, format: format)
        })
        return actions
    }

    private func mutate(
        _ backend: any FileBackend,
        directory: ServicePath,
        operation: @escaping (any WritableFileService) async throws -> Void,
    ) {
        Task {
            defer { backend.invalidate([directory]) }
            do {
                guard let service = try await backend.fileService() as? any WritableFileService else {
                    throw TransferRefusal.destinationNotWritable
                }
                try await operation(service)
            } catch { reportFileActionError(error) }
        }
    }

    private func runArchive(
        in backend: any FileBackend,
        path: ServicePath,
        folder: ServicePath,
        from presenter: UIViewController,
        format: ArchiveFormat?,
    ) {
        Task {
            do {
                try await withProgress(
                    title: format == nil ? String(localized: "Extract") : String(localized: "Compress"),
                    message: path.name ?? "",
                    cancellable: false,
                    from: presenter,
                ) { _ in
                    try await self.archive(in: backend, source: path, folder: folder, format: format)
                }
                toast(String(localized: "Done"))
            } catch { reportFileActionError(error) }
        }
    }

    private func archive(in backend: any FileBackend, source: ServicePath, folder: ServicePath, format: ArchiveFormat?) async throws {
        guard let name = source.name else { throw TransferRefusal.nothingToTransfer }
        let session = FileSession.shared
        let workspace = try await session.makeTemporaryDirectory()
        defer { try? FileManager.default.removeItem(at: workspace) }

        let input = workspace.appendingPathComponent("input", isDirectory: true)
        let output = workspace.appendingPathComponent("output", isDirectory: true)
        let staging = workspace.appendingPathComponent("staging", isDirectory: true)
        for directory in [input, output, staging] {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        }
        let temporaryID = BackendID("archive-workspace")
        guard let inputService = session.local.service(rootedAt: input.path) as? any WritableFileService else {
            throw TransferRefusal.destinationNotWritable
        }
        let sourceService = try await backend.fileService()
        let download = TransferRequest(
            source: TransferSource(backend: backend.id, service: sourceService, paths: [source]),
            destination: TransferDestination(backend: temporaryID, service: inputService, directory: .root),
            mode: .copy,
            policy: .failIfExists,
        )
        let staged = await FileTransfer.run(download, staging: staging) { _ in }
        if let error = staged.failure { throw error }

        let inputPath = input.appendingPathComponent(name).path
        let outputName = format.map { name + "." + $0.filenameExtension }
            ?? name + " " + String(localized: "Extracted")
        let outputPath = output.appendingPathComponent(outputName).path
        let request = JobRequest(
            kind: format == nil ? .extract : .compress,
            sources: [inputPath],
            destination: outputPath,
            archive: format.map { ArchiveOptions(format: $0) } ?? ArchiveOptions(),
        )
        let result = try await session.operations.awaitJob(
            request,
            kind: format == nil ? .extract : .compress,
            subtitle: name,
            feedback: .silent,
        )
        guard result.code == .success else { throw result }

        let published = await session.operations.transfer(
            localPaths: [outputPath],
            into: FileLocation(backend: backend.id, path: folder),
            mode: .copy,
            policy: .failIfExists,
        )
        if let error = published.failure { throw error }
    }

    private func reportFileActionError(_ error: Error) {
        guard !(error is CancellationError) else { return }
        alert(title: String(localized: "Operation Failed"), message: FailureMessage.text(for: error, whileWriting: true))
    }
}
