#if canImport(UIKit)
    import FilaBackendKit
    import UIKit

    struct FileServiceSearchHit: Hashable, Sendable {
        let path: ServicePath
        let entry: FileEntry
    }

    /// Searches names within one authorized or remote backend, using the same
    /// paged listing as its folder browser. Subfolder searches never follow links.
    final class FileServiceSearchViewController: BackendListViewController<FileServiceSearchHit>,
        UICollectionViewDelegate, UISearchBarDelegate, UISearchControllerDelegate
    {
        typealias Hit = FileServiceSearchHit

        private let backend: any FileBackend
        private let directory: ServicePath
        private let open: (FileEntry, ServicePath, UIViewController) -> Void
        private var query = ""
        private var recursive = false
        private var didFocus = false
        private let cell = UICollectionView.CellRegistration<BackendRowCell, Hit> { cell, _, hit in
            let icon = BackendScreens.shell?.fileIcon(named: hit.entry.name, isDirectory: hit.entry.entersDirectory)
            cell.configure(name: hit.entry.name, detail: hit.path.parent?.description, image: icon)
            cell.accessories = hit.entry.entersDirectory ? [.disclosureIndicator()] : []
        }

        init(backend: any FileBackend, directory: ServicePath, open: @escaping (FileEntry, ServicePath, UIViewController) -> Void) {
            self.backend = backend
            self.directory = directory
            self.open = open
            super.init()
            title = String(localized: "Search", bundle: .module)
        }

        override func viewDidLoad() {
            super.viewDidLoad()
            collectionView.delegate = self
            definesPresentationContext = true
            let search = UISearchController(searchResultsController: nil)
            search.delegate = self
            search.searchBar.delegate = self
            search.searchBar.placeholder = String(localized: "Search file names", bundle: .module)
            search.searchBar.autocapitalizationType = .none
            search.searchBar.autocorrectionType = .no
            search.searchBar.searchTextField.smartQuotesType = .no
            search.searchBar.searchTextField.smartDashesType = .no
            search.searchBar.scopeButtonTitles = [
                String(localized: "This Folder", bundle: .module),
                String(localized: "Subfolders", bundle: .module),
            ]
            search.searchBar.showsScopeBar = true
            search.obscuresBackgroundDuringPresentation = false
            search.hidesNavigationBarDuringPresentation = false
            installSearch(search)
        }

        override func viewDidAppear(_ animated: Bool) {
            super.viewDidAppear(animated)
            guard !didFocus else { return }
            didFocus = true
            navigationItem.searchController?.isActive = true
        }

        func didPresentSearchController(_ searchController: UISearchController) {
            searchController.searchBar.becomeFirstResponder()
        }

        func searchBar(_ searchBar: UISearchBar, textDidChange searchText: String) {
            // A remote walk is explicit; typing should not restart it per key.
            query = recursive ? "" : searchText
            reload()
        }

        func searchBar(_ searchBar: UISearchBar, selectedScopeButtonIndexDidChange index: Int) {
            recursive = index == 1
            query = recursive ? "" : searchBar.text ?? ""
            reload()
        }

        func searchBarSearchButtonClicked(_ searchBar: UISearchBar) {
            query = searchBar.text ?? ""
            searchBar.resignFirstResponder()
            reload()
        }

        override var maximumItemCount: Int { 10000 }

        override func makeCell(_ collectionView: UICollectionView, at indexPath: IndexPath, for item: Hit) -> UICollectionViewCell {
            collectionView.dequeueConfiguredReusableCell(using: cell, for: indexPath, item: item)
        }

        override func load() -> AsyncThrowingStream<[Hit], Error> {
            let (backend, directory, query, recursive) = (backend, directory, query, recursive)
            let limit = maximumItemCount
            return AsyncThrowingStream { continuation in
                let task = Task {
                    do {
                        guard !query.isEmpty else {
                            continuation.finish()
                            return
                        }
                        let service = try await backend.fileService()
                        var pending = [directory]
                        var visited = Set<ServicePath>()
                        var matches = Set<ServicePath>()
                        while let folder = pending.popLast() {
                            guard visited.insert(folder).inserted else { continue }
                            try Task.checkCancellation()
                            for try await batch in try await service.list(folder) {
                                try Task.checkCancellation()
                                var hits: [Hit] = []
                                for entry in batch {
                                    guard let path = try? folder.appending(entry.name) else { continue }
                                    if recursive, entry.kind == .directory { pending.append(path) }
                                    if entry.name.localizedStandardContains(query), matches.insert(path).inserted {
                                        hits.append(Hit(path: path, entry: entry))
                                        if matches.count > limit { break }
                                    }
                                }
                                if !hits.isEmpty { continuation.yield(hits) }
                                if matches.count > limit {
                                    continuation.finish()
                                    return
                                }
                            }
                        }
                        continuation.finish()
                    } catch {
                        continuation.finish(throwing: error)
                    }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        }

        override var statusContent: StatusView.Content? {
            guard visible.isEmpty, !query.isEmpty else { return nil }
            if isLoading {
                return .loading(String(localized: "Searching…", bundle: .module))
            }
            if let error = loadFailure {
                return .message(
                    symbol: "exclamationmark.triangle",
                    title: String(localized: "Unable to List Folder", bundle: .module),
                    detail: BackendScreens.shell?.failureText(for: error) ?? error.localizedDescription,
                    button: String(localized: "Try Again", bundle: .module),
                )
            }
            return .message(symbol: "magnifyingglass", title: String(localized: "No Matches", bundle: .module))
        }

        override func statusAction() { reload() }

        override func loadDidFail(_ error: Error, hadRows: Bool) {
            guard hadRows, let shell = BackendScreens.shell else { return }
            shell.alert(title: String(localized: "Unable to List Folder", bundle: .module), message: shell.failureText(for: error))
        }

        override func loadDidComplete(received _: Int, elapsed _: TimeInterval, failed: Bool) async {
            if !failed, isTruncated {
                BackendScreens.shell?.toast(String(localized: "Showing the first \(maximumItemCount) items", bundle: .module))
            }
        }

        func collectionView(_ collectionView: UICollectionView, didSelectItemAt indexPath: IndexPath) {
            collectionView.deselectItem(at: indexPath, animated: true)
            guard let hit = dataSource.itemIdentifier(for: indexPath) else { return }
            navigationItem.searchController?.searchBar.resignFirstResponder()
            open(hit.entry, hit.path, self)
        }
    }
#endif
