import Darwin
import FilaProtocol
import Foundation

/// The documents directory used by both Fila and its Save to Fila action.
public enum SharedDocuments {
    public static func groupIdentifier(in bundle: Bundle = .main) -> String? {
        guard let configured = bundle.object(forInfoDictionaryKey: "FilaAppGroupIdentifier") as? String,
              !configured.isEmpty else { return nil }
        return appGroupIdentifiers(configured: configured, bundleIdentifier: bundle.bundleIdentifier)
            .first { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) != nil }
    }

    public static func groupContainer(in bundle: Bundle = .main) -> URL? {
        groupIdentifier(in: bundle).flatMap { FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0) }
    }

    /// SideStore appends its team ID to the original app ID, then puts an
    /// extension's suffix after that. It assigns both the same suffixed group
    /// without rewriting Fila's custom Info.plist key.
    static func appGroupIdentifiers(configured: String, bundleIdentifier: String?) -> [String] {
        guard configured.hasPrefix("group."), let bundleIdentifier else { return [configured] }
        let prefix = String(configured.dropFirst("group.".count)) + "."
        guard bundleIdentifier.hasPrefix(prefix) else { return [configured] }
        let suffix = bundleIdentifier.dropFirst(prefix.count)
        let team = suffix.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: false).first ?? ""
        guard team.utf8.count == 10,
              team.utf8.allSatisfy({ (65 ... 90).contains($0) || (48 ... 57).contains($0) })
        else { return [configured] }
        return [configured + "." + String(team), configured]
    }

    public static func directory(in group: URL) throws -> URL {
        let group = try FilaPath.resolve(group.path)
        let documents = URL(fileURLWithPath: group).appendingPathComponent("Documents", isDirectory: true)
        let operations = FileOperations(bootstrapRoot: group)
        var status = stat()
        if lstat(documents.path, &status) != 0 {
            guard errno == ENOENT else { throw FilaFailure(errno: errno) }
            do { try operations.create(.directory, at: documents.path, mode: 0o700) }
            catch let error as FilaFailure where error.systemError == EEXIST {}
        }
        guard lstat(documents.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
            throw FilaFailure(errno: EINVAL)
        }
        return documents
    }

    /// Exclusive atomic copies preserve existing names and never alter the source.
    @discardableResult
    public static func save(_ source: URL, suggestedName: String?, in documents: URL) throws -> URL {
        var status = stat()
        guard lstat(documents.path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
            throw FilaFailure(errno: EINVAL)
        }
        let name = try filename(for: source, suggestedName: suggestedName)
        let operations = FileOperations(bootstrapRoot: documents.path, writableRoot: documents.path)
        for index in 0 ..< 1000 {
            let candidate = availableName(name, index: index)
            let destination = URL(fileURLWithPath: FilaPath.join(documents.path, candidate))
            if lstat(destination.path, &status) == 0 {
                continue
            }
            guard errno == ENOENT else { throw FilaFailure(errno: errno) }
            do {
                try operations.copyRegularFile(at: source.path, to: destination.path)
                return destination
            } catch let error as FilaFailure where error.systemError == EEXIST { continue }
        }
        throw FilaFailure(errno: EEXIST)
    }

    public static func filename(for source: URL, suggestedName: String?) throws -> String {
        var name = (suggestedName ?? source.lastPathComponent) as NSString
        guard name.lastPathComponent == name as String, name.length > 0,
              name as String != ".", name as String != "..", !(name as String).utf8.contains(0)
        else {
            throw FilaFailure(errno: EINVAL)
        }
        if name.pathExtension.isEmpty, !source.pathExtension.isEmpty {
            name = ((name as String) + "." + source.pathExtension) as NSString
        }
        return name as String
    }

    public static func availableName(_ filename: String, index: Int) -> String {
        guard index != 0 else { return filename }
        let name = filename as NSString
        let suffix = name.pathExtension.isEmpty ? "" : "." + name.pathExtension
        return "\(name.deletingPathExtension) (\(index))\(suffix)"
    }
}
