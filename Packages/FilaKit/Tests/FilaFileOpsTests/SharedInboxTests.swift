@testable import FilaFileOps
import Foundation
import Testing

@Suite("Shared Inbox")
struct SharedInboxTests {
    @Test(arguments: ["wiki.qaq.fila.ABCDE12345", "wiki.qaq.fila.ABCDE12345.saveaction"])
    func `SideStore app and extension prefer the same team-suffixed group`(bundleIdentifier: String) {
        let group = "group.wiki.qaq.fila"
        #expect(SharedInbox.appGroupIdentifiers(configured: group, bundleIdentifier: bundleIdentifier) == [
            group + ".ABCDE12345", group,
        ])
    }

    @Test(arguments: ["wiki.qaq.fila", "wiki.qaq.fila.saveaction", "other.fila.ABCDE12345"])
    func `Ordinary builds keep the configured group`(bundleIdentifier: String) {
        let group = "group.wiki.qaq.fila"
        #expect(SharedInbox.appGroupIdentifiers(configured: group, bundleIdentifier: bundleIdentifier) == [group])
    }

    @Test
    func `Imports preserve existing names and source bytes`() throws {
        let scratch = Scratch()
        let group = URL(fileURLWithPath: scratch.directory("group"))
        let source = URL(fileURLWithPath: scratch.path("example.txt"))
        try Data("first".utf8).write(to: source)
        let inbox = try SharedInbox.directory(in: group)
        try SharedInbox.save(source, suggestedName: "example.txt", in: inbox)
        try Data("second".utf8).write(to: source)
        try SharedInbox.save(source, suggestedName: "example.txt", in: inbox)
        #expect(try String(contentsOf: inbox.appendingPathComponent("example.txt"), encoding: .utf8) == "first")
        #expect(try String(contentsOf: inbox.appendingPathComponent("example (1).txt"), encoding: .utf8) == "second")
        #expect(try String(contentsOf: source, encoding: .utf8) == "second")
        #expect(throws: (any Error).self) { try SharedInbox.save(source, suggestedName: "../escape", in: inbox) }
    }

    @Test
    func `An Inbox symlink is not a writable destination`() throws {
        let scratch = Scratch()
        let group = URL(fileURLWithPath: scratch.directory("group"))
        let outside = scratch.directory("outside")
        #expect(symlink(outside, group.appendingPathComponent("Inbox").path) == 0)
        #expect(throws: (any Error).self) { try SharedInbox.directory(in: group) }
    }
}
