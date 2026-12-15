import Foundation

/// A presentation and routing snapshot exported by the app for the action
/// extension. Passwords live separately in the App Group's keychain access group.
public struct SaveActionDestinations: Codable, Equatable, Sendable {
    public static let filename = ".fila-save-destinations-v1.json"

    public struct Row: Codable, Equatable, Sendable {
        public let title: String
        public let detail: String?
        public let location: Location

        public init(title: String, detail: String? = nil, location: Location) {
            self.title = title
            self.detail = detail
            self.location = location
        }
    }

    public enum Location: Codable, Equatable, Sendable {
        case documents(ServicePath)
        case authorized(bookmark: Data, rootPath: String, path: ServicePath)
        case server(RemoteProfile, ServicePath)
        /// A favorite outside the app group and any existing grant. The
        /// extension can ask Files for access to this exact directory.
        case localPath(String)
    }

    public struct RemoteProfile: Codable, Equatable, Sendable {
        public enum Kind: String, Codable, Sendable { case smb, webdav }
        public let kind: Kind
        public let profile: Data
        public let credentialKey: String?

        public init(kind: Kind, profile: Data, credentialKey: String?) {
            self.kind = kind
            self.profile = profile
            self.credentialKey = credentialKey
        }
    }

    public let authorized: [Row]
    public let servers: [Row]
    public let favorites: [Row]

    public init(authorized: [Row] = [], servers: [Row] = [], favorites: [Row] = []) {
        self.authorized = authorized
        self.servers = servers
        self.favorites = favorites
    }
}

@MainActor
public protocol SaveActionRemoteBackend: FileBackend {
    func saveActionProfile() throws -> SaveActionDestinations.RemoteProfile
}
