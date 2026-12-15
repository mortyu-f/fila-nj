import FilaBackendKit
import FilaClient
import FilaLog
import FilaProtocol
import FilaRemote
import Foundation
import UIKit

enum SharingFolder: Equatable {
    case local(String)
    case backend(FileLocation)
    case unavailable

    @MainActor var displayName: String {
        switch self {
        case let .local(path):
            if SidebarLocation.isDocuments(path) { return String(localized: "Fila Documents") }
            if path == "/" { return String(localized: "Root") }
            return FilePresentation.visibleName((path as NSString).lastPathComponent)
        case let .backend(location):
            let backend = BackendComposition.registry.backend(location.backend)
            return location.path.name.map(FilePresentation.visibleName)
                ?? backend?.root.displayName ?? String(localized: "Unable to Read Folder")
        case .unavailable:
            return String(localized: "Unable to Read Folder")
        }
    }

    var isReadOnly: Bool {
        guard case let .backend(location) = self else { return false }
        return !AuthorizedFolders.owns(location.backend)
    }
}

extension Notification.Name {
    /// The server started, stopped, or logged a line. `FileSharingViewController`
    /// is the only listener; it is a notification rather than a callback because
    /// that is how everything else in this app announces itself, and because a
    /// screen that has gone away must not have to remember to unsubscribe.
    static let filaRemoteServerChanged = Notification.Name("wiki.qaq.fila.remote")
}

/// The WebDAV server as the app holds it: one for the process, started and
/// stopped by the user, mirrored onto the main actor so a screen can read it.
///
/// Every security decision this feature makes is visible from here. It is off
/// until someone turns it on; it will not start without a password; and it goes
/// down when the app leaves the screen unless the user has said otherwise —
/// which, being honest about it, iOS is going to enforce shortly afterwards
/// whatever the switch says.
@MainActor
final class FileSharingServer {
    static let shared = FileSharingServer()

    private(set) var status: WebDAVServer.Status = .stopped
    private(set) var log: [WebDAVServer.LogEntry] = []
    /// Set when a start failed, and cleared by the next one. A port already in
    /// use is the only way this happens in practice.
    private(set) var startFailure: String?

    private let server = WebDAVServer(service: WebDAVFileService())
    private var background: UIBackgroundTaskIdentifier = .invalid

    var isRunning: Bool {
        if case .running = status {
            return true
        }
        return false
    }

    /// `http://192.168.x.x:8080` — the string somebody types into a browser.
    var addresses: [String] {
        guard case let .running(port) = status else { return [] }
        return RemoteAddress.localAddresses().map { "http://\($0):\(port)" }
    }

    private init() {
        // `onChange` fires on the listener's queue; everything published from
        // here has to arrive on the main actor, and this is the one hop.
        server.onChange = { [weak self] in
            Task { @MainActor in self?.refresh() }
        }
        let notifications = NotificationCenter.default
        notifications.addObserver(
            self,
            selector: #selector(applicationWillResign),
            name: UIApplication.willResignActiveNotification,
            object: nil,
        )
        notifications.addObserver(
            self,
            selector: #selector(applicationDidBecomeActive),
            name: UIApplication.didBecomeActiveNotification,
            object: nil,
        )
    }

    // MARK: - Control

    /// True from the tap until the listener is up, including the round trip
    /// that canonicalises the shared folder; the switch stays on across it.
    var isStarting: Bool {
        resolvingRoot || status == .starting
    }

    private var resolvingRoot = false
    /// Which start the root being resolved belongs to. That wait has no end
    /// while the daemon is not up, and nothing can cancel it, so a stop — the
    /// switch turned off, or the app leaving the screen — moves this on and
    /// the start that finally hears back finds it is no longer wanted.
    private var startGeneration: UInt64 = 0
    private var sharedBackend: BackendID?

    func start() {
        let preferences = AppPreferences.shared
        startFailure = nil
        resolvingRoot = true
        startGeneration &+= 1
        let generation = startGeneration
        let folder = preferences.serverFolder
        if case let .backend(location) = folder {
            sharedBackend = location.backend
        } else {
            sharedBackend = nil
        }
        refresh()
        Task {
            let share = try? await resolve(folder)
            guard generation == startGeneration else { return }
            resolvingRoot = false
            guard let share else {
                sharedBackend = nil
                FilaLog.warning("sharing not started: selected folder unavailable")
                startFailure = String(
                    localized: "The shared folder is unavailable. Choose another folder and start sharing again.",
                )
                refresh()
                return
            }
            start(root: share.root, service: share.service)
        }
    }

    private func resolve(_ folder: SharingFolder) async throws -> (root: String, service: any RemoteFileService)? {
        let path: String
        let service: WebDAVFileService
        switch folder {
        case let .local(localPath):
            path = localPath
            service = WebDAVFileService()
        case let .backend(location):
            guard let backend = BackendComposition.registry.backend(location.backend) as? any FileBackend else { return nil }
            if AuthorizedFolders.owns(location.backend) {
                guard let local = backend as? LocalFileBackend,
                      let scoped = local.access as? LocalFileService else { return nil }
                path = local.absolutePath(location.path)
                service = WebDAVFileService(scoped: scoped)
            } else {
                let fileService = try await backend.fileService()
                guard try await fileService.details(location.path).kind == .directory else { return nil }
                return ("/", RemoteFavoriteShare(service: fileService, root: location.path))
            }
        case .unavailable:
            return nil
        }
        // Each local adapter resolves through its own file layer. In particular
        // a granted folder never goes through the privileged daemon.
        guard let resolved = await service.resolvedPath(of: path),
              try await service.details(of: resolved).node.kind == .directory else { return nil }
        return (resolved, service)
    }

    private func start(root: String, service: any RemoteFileService) {
        let preferences = AppPreferences.shared
        do {
            try server.start(.init(
                port: preferences.serverPort,
                username: preferences.serverUsername,
                password: preferences.serverPassword,
                root: root,
                // Not advertised: the browser is the client, and a Finder
                // sidebar entry only invites the WebDAV mount nobody wanted.
                advertisesBonjour: false,
                serviceName: UIDevice.current.name,
                // `WebUI/dist`, copied in by the "Build Web UI" build phase.
                webRoot: Bundle.main.url(forResource: "WebUI", withExtension: nil),
                // The page's row icons are the pictures the app draws.
                typeIcon: { name, isDirectory in
                    await MainActor.run {
                        FilePresentation.image(kind: isDirectory ? .directory : .regular, name: name)?.pngData()
                    }
                },
            ), service: service)
        } catch {
            // The listener's own failures already log themselves; this is the
            // pair the server refuses before there is one — no password, or a
            // port number that is not one.
            FilaLog.warning("sharing refused to start on port \(preferences.serverPort): \(error)")
            startFailure = String(localized: "Unable to start sharing. Check the port number and try again.")
        }
        refresh()
    }

    func stop() {
        // Also a start still waiting for its root: it must not bring the
        // listener up once the daemon answers.
        startGeneration &+= 1
        resolvingRoot = false
        sharedBackend = nil
        server.stop()
        endBackgroundTask()
        refresh()
    }

    func stopSharing(backend: BackendID) {
        if sharedBackend == backend, isStarting || isRunning { stop() }
    }

    func clearLog() {
        server.clearLog()
    }

    // MARK: - Leaving the screen

    /// **iOS suspends this app a few seconds after it leaves the screen, and a
    /// suspended process does not answer a socket.** *Keep Running in
    /// Background* buys the grace period `beginBackgroundTask` grants — long
    /// enough for a transfer that was already moving to land — and nothing
    /// more. There is no background mode that would make it more than that: a
    /// file manager is not audio, not navigation and not VoIP, and claiming one
    /// of those to hold a socket open is how an app gets pulled.
    ///
    /// So the switch is honest rather than aspirational: off, the server stops
    /// the moment the app does, and the user is not left believing their laptop
    /// still has a mount.
    @objc private func applicationWillResign() {
        guard isRunning || isStarting else { return }
        guard AppPreferences.shared.keepsServerRunningInBackground else {
            stop()
            return
        }
        endBackgroundTask()
        background = UIApplication.shared.beginBackgroundTask(withName: "wiki.qaq.fila.webdav") { [weak self] in
            // The grace period is over and the app is about to be suspended.
            // Stopping here rather than being frozen mid-request means the
            // client is told, instead of waiting for a timeout.
            Task { @MainActor in self?.stop() }
        }
    }

    @objc private func applicationDidBecomeActive() {
        endBackgroundTask()
    }

    private func endBackgroundTask() {
        guard background != .invalid else { return }
        UIApplication.shared.endBackgroundTask(background)
        background = .invalid
    }

    private func refresh() {
        status = server.status
        log = server.log.reversed()
        NotificationCenter.default.post(name: .filaRemoteServerChanged, object: nil)
    }
}
