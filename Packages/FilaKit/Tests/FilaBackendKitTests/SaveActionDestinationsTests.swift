import FilaBackendKit
import Foundation
import Testing

struct SaveActionDestinationsTests {
    @Test
    func `Folder categories retain their own roots and subpaths across processes`() throws {
        let bookmark = Data([1, 2, 3])
        let work = try ServicePath("2026/Reports")
        let profile = SaveActionDestinations.RemoteProfile(kind: .webdav, profile: Data("example".utf8), credentialKey: "example-key")
        let catalog = SaveActionDestinations(
            authorized: [.init(title: "Local", location: .authorized(bookmark: bookmark, rootPath: "/Local", path: .root))],
            servers: [.init(title: "Server", location: .server(profile, .root))],
            favorites: [
                .init(title: "Reports", location: .documents(work)),
                .init(title: "Reports", location: .authorized(bookmark: bookmark, rootPath: "/Local", path: work)),
                .init(title: "Reports", location: .server(profile, work)),
            ],
        )
        let restored = try JSONDecoder().decode(SaveActionDestinations.self, from: JSONEncoder().encode(catalog))
        #expect(restored == catalog)
        #expect(restored.favorites[0].location != restored.favorites[1].location)
        #expect(restored.favorites[1].location != restored.favorites[2].location)
    }
}
