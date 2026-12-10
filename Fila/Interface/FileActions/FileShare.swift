import Darwin
import FilaBackendKit
import FilaBackendUI
import FilaProtocol
import UIKit

/// Stages only files and keeps each temporary copy alive until iOS finishes
/// sharing it. Separate workspaces preserve the names of same-named items.
@MainActor
enum FileShare {
    static func present(_ files: [FileReference], from presenter: UIViewController) {
        guard !files.isEmpty else { return }
        Task {
            var workspaces: [URL] = []
            var handedOff = false
            defer {
                if !handedOff { discard(workspaces) }
            }
            do {
                let snapshots = try await ProgressCard.run(
                    title: String(localized: "Preparing…"),
                    message: "",
                    cancellable: true,
                    from: presenter,
                ) { _ in
                    var snapshots: [URL] = []
                    for file in files {
                        try Task.checkCancellation()
                        switch file {
                        case let .local(path):
                            let snapshot = try await FileSession.shared.stage(path)
                            workspaces.append(snapshot.deletingLastPathComponent())
                            snapshots.append(snapshot)
                        case let .remote(location):
                            guard let backend = BackendComposition.fileBackends.first(where: { $0.id == location.backend }),
                                  let name = location.path.name else {
                                throw FilaFailure(code: .notFound, path: location.path.description)
                            }
                            let service = try await backend.fileService()
                            guard try await service.details(location.path).kind == .file else {
                                throw FilaFailure(code: .invalidRequest, path: location.path.description)
                            }
                            let workspace = try await FileSession.shared.makeTemporaryDirectory()
                            workspaces.append(workspace)
                            let snapshot = workspace.appendingPathComponent(name)
                            let descriptor = Darwin.open(snapshot.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
                            guard descriptor >= 0 else {
                                throw FilaFailure(code: .operationFailed, systemError: errno, path: name)
                            }
                            defer { close(descriptor) }
                            try await service.copyContents(of: location.path, to: descriptor) { _ in }
                            snapshots.append(snapshot)
                        }
                    }
                    return snapshots
                }
                guard presenter.viewIfLoaded?.window != nil,
                      presenter.navigationController?.topViewController === presenter || presenter is UISearchController,
                      presenter.presentedViewController == nil else { return }
                let sheet = UIActivityViewController(activityItems: snapshots, applicationActivities: nil)
                sheet.completionWithItemsHandler = { [workspaces] _, _, _, _ in discard(workspaces) }
                presenter.anchor(sheet, to: presenter.view)
                presenter.present(sheet, animated: true)
                handedOff = true
            } catch is CancellationError {
            } catch {
                FeedbackAlert.show(String(localized: "Share"), message: FailureMessage.text(for: error))
            }
        }
    }

    private nonisolated static func discard(_ workspaces: [URL]) {
        for workspace in workspaces {
            try? FileManager.default.removeItem(at: workspace)
        }
    }
}
