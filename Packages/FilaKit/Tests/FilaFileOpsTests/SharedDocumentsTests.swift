@testable import FilaFileOps
import Foundation
import Testing

@Suite("Shared Documents")
struct SharedDocumentsTests {
    @Test(arguments: ["wiki.qaq.fila.ABCDE12345", "wiki.qaq.fila.ABCDE12345.saveaction"])
    func `SideStore app and extension prefer the same team-suffixed group`(bundleIdentifier: String) {
        let group = "group.wiki.qaq.fila"
        #expect(SharedDocuments.appGroupIdentifiers(configured: group, bundleIdentifier: bundleIdentifier) == [
            group + ".ABCDE12345", group,
        ])
    }

    @Test(arguments: ["wiki.qaq.fila", "wiki.qaq.fila.saveaction", "other.fila.ABCDE12345"])
    func `Ordinary builds keep the configured group`(bundleIdentifier: String) {
        let group = "group.wiki.qaq.fila"
        #expect(SharedDocuments.appGroupIdentifiers(configured: group, bundleIdentifier: bundleIdentifier) == [group])
    }

    @Test
    func `Imports preserve existing names and source bytes`() throws {
        let scratch = Scratch()
        let group = URL(fileURLWithPath: scratch.directory("group"))
        let source = URL(fileURLWithPath: scratch.path("example.txt"))
        try Data("first".utf8).write(to: source)
        let documents = try SharedDocuments.directory(in: group)
        #expect(documents.lastPathComponent == "Documents")
        #expect(!FileManager.default.fileExists(atPath: group.appendingPathComponent("Inbox").path))
        try SharedDocuments.save(source, suggestedName: "example.txt", in: documents)
        try Data("second".utf8).write(to: source)
        try SharedDocuments.save(source, suggestedName: "example.txt", in: documents)
        #expect(try String(contentsOf: documents.appendingPathComponent("example.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: documents.appendingPathComponent("example (1).txt"), encoding: .utf8) == "second")
        #expect(try String(contentsOf: source, encoding: .utf8) == "second")
        #expect(throws: (any Error).self) { try SharedDocuments.save(source, suggestedName: "../escape", in: documents) }
    }

    @Test
    func `A Documents symlink is not a writable destination`() throws {
        let scratch = Scratch()
        let group = URL(fileURLWithPath: scratch.directory("group"))
        let outside = scratch.directory("outside")
        #expect(symlink(outside, group.appendingPathComponent("Documents").path) == 0)
        #expect(throws: (any Error).self) { try SharedDocuments.directory(in: group) }
    }
}
