import Combine
import FilaBackendKit
import FilaBackendUI
import FilaClient
import FilaLog
import FilaProtocol
import UIKit

/// Owns the process's clipboard transfers. The running task owns its connections
/// and descriptors. A paused transfer keeps only its selection, its cursors
/// and a private workspace that FileSession scavenges at the next launch.
@MainActor
final class ClipboardPaste {
    static let shared = ClipboardPaste()

    enum Phase { case paused, running, pausing }
    private enum Interruption { case pause, stop }

    struct Row {
        let id: UUID
        let name: String
        let phase: Phase
        let progress: JobProgress?
    }

    @MainActor private final class Job {
        let id = UUID()
        let items: [FileLocation]
        let folder: FileReference
        let mode: TransferMode
        let name: String
        var progress: JobProgress?
        var interruption: Interruption?
        var workspace: URL?
        var overwrite = false
        var needsReplacement = false
        var awaitingReplacement = false
        var nativeJob: UInt64?
        var rootSizes: [Int64]?
        var nextRoot = 0
        var rootBytesDone: Int64 = 0

        init(items: [FileLocation], folder: FileReference, mode: TransferMode) {
            self.items = items
            self.folder = folder
            self.mode = mode
            name = items.first?.path.name ?? folder.name
        }
    }

    private var jobs: [Job] = []
    private var active: Job?
    private var work: Task<Void, Never>?
    private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    private let events = PassthroughSubject<Void, Never>()
    var updates: AnyPublisher<Void, Never> { events.eraseToAnyPublisher() }
    var hasJobs: Bool { !jobs.isEmpty }

    var rows: [Row] {
        jobs.map { job in
            let phase: Phase = active !== job ? .paused : job.interruption == nil ? .running : .pausing
            let current = job.progress?.currentPath ?? ""
            let name = current.isEmpty ? job.name : (current as NSString).lastPathComponent
            return Row(id: job.id, name: name, phase: phase, progress: job.progress)
        }
    }

    static func paste(into folder: FileReference, mode: TransferMode, from presenter: UIViewController) {
        shared.enqueue(into: folder, mode: mode, from: presenter)
    }

    private func enqueue(into folder: FileReference, mode: TransferMode, from presenter: UIViewController) {
        let clipboard = FileClipboard.shared
        guard !clipboard.isEmpty else { return }
        let job = Job(items: clipboard.items, folder: folder, mode: mode)
        jobs.append(job)
        clipboard.clear()
        if active == nil {
            start(job, from: presenter, showsProgress: true)
        } else {
            Toast.show(String(localized: "Transfer Paused"))
        }
    }

    func resumeFromClipboard(_ id: UUID, from presenter: UIViewController) {
        guard let job = jobs.first(where: { $0.id == id }), !job.awaitingReplacement else { return }
        guard active == nil else {
            Toast.show(String(localized: "Another transfer is running."))
            return
        }
        if job.needsReplacement {
            Task { await resolveCollision(job, from: presenter, showsProgress: false) }
        } else {
            start(job, from: presenter, showsProgress: false)
        }
    }

    func pause(_ id: UUID) {
        guard let job = active, job.id == id, job.interruption == nil else { return }
        job.interruption = .pause
        interrupt(job)
        changed()
    }

    func stop(_ id: UUID) {
        guard let job = jobs.first(where: { $0.id == id }) else { return }
        jobs.removeAll { $0 === job }
        if active === job {
            job.interruption = .stop
            interrupt(job)
        } else {
            discardWorkspace(job)
            FilaLog.info("paste \(job.id) stopped")
        }
        changed()
    }

    func clear() {
        for id in jobs.map(\.id) { stop(id) }
        FileClipboard.shared.clear()
    }

    private func start(_ job: Job, from presenter: UIViewController, showsProgress: Bool) {
        active = job
        job.interruption = nil
        let kind: OperationCenter.Kind = job.mode == .move ? .move : .copy
        FilaLog.info("paste \(job.id) \(kind.rawValue) · \(job.items.count) items · \(job.folder.name)")
        let cover = showsProgress ? JobCover { [weak presenter] in presenter } : nil
        let visibility = CurrentValueSubject<Bool, Never>(true)
        cover?.show(OperationCoverViewController.Source(
            snapshot: { [weak self, weak job] in
                guard let self, let job, visibility.value, active === job, job.interruption == nil else { return nil }
                return .init(title: kind.runningTitle, subtitle: job.name, progress: job.progress, isCancellable: true)
            },
            changes: events.merge(with: visibility.map { _ in () }).eraseToAnyPublisher(),
            cancel: { [weak self] in self?.stop(job.id) },
            background: {
                visibility.value = false
                Toast.show(String(localized: "Transfer will continue in the background."))
            },
            pause: { [weak self] in self?.pause(job.id) },
        ))
        backgroundTask = UIApplication.shared.beginBackgroundTask(withName: "Fila clipboard transfer") { [weak self, weak job] in
            Task { @MainActor in
                guard let self, let job, self.active === job else { return }
                self.pause(job.id)
                self.endBackgroundTask()
            }
        }
        work = Task { [weak presenter] in
            let result = await run(job, kind: kind)
            settle(job, result: result)
            await cover?.settled()
            if job.needsReplacement {
                if visibility.value, let presenter, presenter.viewIfLoaded?.window != nil {
                    await resolveCollision(job, from: presenter, showsProgress: showsProgress)
                }
            } else if let failure = result.failure, !result.wasCancelled, job.interruption != .stop {
                FileDelivery.report(failure, mode: job.mode, batch: result.publishedFiles > 0)
            }
        }
        changed()
    }

    private func resolveCollision(_ job: Job, from presenter: UIViewController, showsProgress: Bool) async {
        guard jobs.contains(where: { $0 === job }), !job.awaitingReplacement else { return }
        job.awaitingReplacement = true
        let message = String.LocalizationValue("Files with the same names will be replaced; this cannot be undone. Folders with the same names are merged, and what they already hold is kept.")
        let confirmed = await FileDelivery.confirmReplacement(message, from: presenter)
        job.awaitingReplacement = false
        guard jobs.contains(where: { $0 === job }) else { return }
        if confirmed {
            job.needsReplacement = false
            job.overwrite = true
            if active == nil {
                start(job, from: presenter, showsProgress: showsProgress)
            } else {
                changed()
            }
        } else {
            stop(job.id)
        }
    }

    private func interrupt(_ job: Job) {
        work?.cancel()
        if let identifier = job.nativeJob,
           let operation = FileSession.shared.operations.operation(forJob: identifier), operation.isRunning {
            FileSession.shared.operations.cancel(operation)
        }
    }

    private func settle(_ job: Job, result: TransferOutcome) {
        active = nil
        work = nil
        endBackgroundTask()
        if job.interruption == .pause, result.wasCancelled {
            FilaLog.info("paste \(job.id) paused")
            Toast.show(String(localized: "Transfer Paused"))
        } else if job.interruption != .stop, !job.overwrite, Self.isCollision(result.failure) {
            job.needsReplacement = true
        } else {
            jobs.removeAll { $0 === job }
            discardWorkspace(job)
            if result.succeeded {
                FilaLog.info("paste \(job.id) completed")
            } else if result.wasCancelled {
                FilaLog.info("paste \(job.id) stopped")
            } else if let failure = result.failure {
                FilaLog.warning("paste \(job.id) failed · \(failure)")
            }
        }
        changed()
    }

    private static func isCollision(_ error: Error?) -> Bool {
        if case .alreadyExists? = error as? WriteFailure { return true }
        return (error as? FilaFailure)?.systemError == EEXIST
    }

    private func changed() {
        events.send()
        NotificationCenter.default.post(name: .filaClipboardChanged, object: nil)
    }

    private func endBackgroundTask() {
        guard backgroundTask != .invalid else { return }
        let identifier = backgroundTask
        backgroundTask = .invalid
        UIApplication.shared.endBackgroundTask(identifier)
    }

    private func discardWorkspace(_ job: Job) {
        guard let workspace = job.workspace else { return }
        job.workspace = nil
        try? FileManager.default.removeItem(at: workspace)
    }

    private func run(_ job: Job, kind: OperationCenter.Kind) async -> TransferOutcome {
        do {
            let local = FileSession.shared.local
            if case let .local(directory) = job.folder, job.items.allSatisfy({ $0.backend == local.id }) {
                try await native(job, into: directory, kind: kind)
                return .init(failure: nil, affected: [], publishedFiles: job.nextRoot)
            }
            return try await transfer(job)
        } catch {
            return .init(failure: error, affected: [], publishedFiles: job.nextRoot)
        }
    }

    private func transfer(_ job: Job) async throws -> TransferOutcome {
        let session = FileSession.shared
        let location: FileLocation
        switch job.folder {
        case let .remote(target):
            location = target
        case let .local(directory):
            guard let path = session.local.servicePath(forAbsolute: directory) else { throw TransferRefusal.destinationNotWritable }
            location = FileLocation(backend: session.local.id, path: path)
        }

        let backends = BackendComposition.fileBackends
        guard let from = job.items.first?.backend, job.items.allSatisfy({ $0.backend == from }),
              let source = backends.first(where: { $0.id == from }) else { throw TransferRefusal.nothingToTransfer }
        guard let destination = backends.first(where: { $0.id == location.backend }),
              let writable = try await destination.fileService() as? any WritableFileService else {
            throw TransferRefusal.destinationNotWritable
        }
        let workspace: URL
        if let existing = job.workspace {
            workspace = existing
        } else {
            workspace = try await session.makeTemporaryDirectory()
            job.workspace = workspace
        }
        let request = try await TransferRequest(
            source: .init(backend: from, service: source.fileService(), paths: job.items.map(\.path)),
            destination: .init(backend: location.backend, service: writable, directory: location.path),
            mode: job.mode, policy: job.overwrite ? .replace : .failIfExists,
        )
        let relay = OperationCenter.ProgressRelay { [weak self, weak job] progress in
            guard let self, let job, active === job, job.interruption == nil else { return }
            job.progress = progress
            events.send()
        }
        let outcome = await FileTransfer.run(request, staging: workspace, checkpointing: true) { progress in
            relay.post(.init(
                bytesDone: progress.bytesDone, bytesTotal: progress.planning ? 0 : progress.bytesTotal,
                itemsDone: progress.itemsDone, itemsTotal: progress.planning ? 0 : progress.itemsTotal,
                currentPath: progress.currentName,
            ))
        }
        for backend in backends {
            backend.invalidate(outcome.affected.filter { $0.backend == backend.id }.map(\.path))
        }
        return outcome
    }

    private func native(_ job: Job, into directory: String, kind: OperationCenter.Kind) async throws {
        let session = FileSession.shared
        let center = session.operations
        let paths = job.items.map { session.local.absolutePath($0.path) }
        if job.rootSizes == nil {
            var names = Set<String>()
            for item in job.items {
                guard let name = item.path.name else { throw TransferRefusal.nothingToTransfer }
                guard names.insert(name).inserted else { throw TransferRefusal.conflictingNames(name) }
            }
            var totals: [Int64] = []
            let service = try await session.local.fileService()
            for item in job.items {
                let name = item.path.name ?? job.name
                job.progress = .init(bytesDone: 0, bytesTotal: 0, itemsDone: 0, itemsTotal: 0, currentPath: name)
                events.send()
                do {
                    totals.append(try await Self.size(item.path, in: service))
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // Estimating the progress of a native copy is advisory.
                    // The native job remains the authority on permissions.
                    totals.append(0)
                }
            }
            job.rootSizes = totals
        }
        guard let sizes = job.rootSizes else { return }
        let total = sizes.reduce(Int64(0), Self.addBytes)
        while job.nextRoot < paths.count {
            try Task.checkCancellation()
            let index = job.nextRoot
            let path = paths[index]
            let name = (path as NSString).lastPathComponent
            let base = job.rootBytesDone
            job.progress = .init(bytesDone: base, bytesTotal: total, itemsDone: Int64(index), itemsTotal: Int64(paths.count), currentPath: name)
            events.send()
            let observation = center.$operations.sink { [weak self, weak job] operations in
                guard let self, let job, active === job, job.interruption == nil, let id = job.nativeJob,
                      let progress = operations.first(where: {
                          if case let .job(identifier) = $0.control { return identifier == id }
                          return false
                      })?.progress else { return }
                job.progress = .init(
                    bytesDone: Self.addBytes(base, min(sizes[index], progress.bytesDone)),
                    bytesTotal: total, itemsDone: Int64(index), itemsTotal: Int64(paths.count),
                    currentPath: progress.currentPath.isEmpty ? name : progress.currentPath,
                )
                events.send()
            }
            defer { observation.cancel(); job.nativeJob = nil }
            let result = try await center.awaitJob(
                JobRequest(
                    kind: job.mode == .move ? .move : .copy, sources: [path], destination: directory,
                    overwrite: job.overwrite, finishesPublishedMove: true,
                ),
                kind: kind, subtitle: name, feedback: .silent, persistsInterruption: false,
                started: { [weak self, weak job] identifier in
                    guard let self, let job, active === job else { return }
                    job.nativeJob = identifier
                    if job.interruption != nil { interrupt(job) }
                },
            )
            if result.code == .cancelled { throw CancellationError() }
            guard result.code == .success else { throw result }
            job.nextRoot += 1
            job.rootBytesDone = Self.addBytes(base, sizes[index])
        }
    }

    nonisolated private static func size(_ path: ServicePath, in service: any FileService) async throws -> Int64 {
        try Task.checkCancellation()
        let entry = try await service.details(path)
        guard entry.kind == .directory else { return max(0, entry.size ?? 0) }
        var pending = [path]
        var bytes: Int64 = 0
        while let directory = pending.popLast() {
            try Task.checkCancellation()
            for try await batch in try await service.list(directory) {
                try Task.checkCancellation()
                for child in batch {
                    if child.kind == .directory {
                        try pending.append(directory.appending(child.name))
                    } else if child.kind == .file {
                        bytes = addBytes(bytes, max(0, child.size ?? 0))
                    }
                }
            }
        }
        return bytes
    }

    nonisolated private static func addBytes(_ first: Int64, _ second: Int64) -> Int64 {
        let (sum, overflow) = first.addingReportingOverflow(second)
        return overflow ? .max : sum
    }
}
