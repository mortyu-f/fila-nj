import FilaBackendKit
import FilaSMBClient
import FilaWebDAVClient
import Foundation

public enum SaveActionRemoteService {
    public static func make(_ record: SaveActionDestinations.RemoteProfile, password: String?) throws -> any WritableFileService {
        let decoder = JSONDecoder()
        switch record.kind {
        case .smb:
            let profile = try decoder.decode(SMBProfile.self, from: record.profile)
            guard profile.validationFailure == nil else { throw CocoaError(.fileReadCorruptFile) }
            return SMBFileService(profile: profile, password: password)
        case .webdav:
            let profile = try decoder.decode(WebDAVProfile.self, from: record.profile)
            guard let service = WebDAVFileService(profile: profile, password: password) else {
                throw CocoaError(.fileReadCorruptFile)
            }
            return service
        }
    }
}
