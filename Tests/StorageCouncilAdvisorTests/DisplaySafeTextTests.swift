import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite("Display safe text")
struct DisplaySafeTextTests {
    @Test("replaces characters that change display order or hide text with visible markers", arguments: [
        ("a\u{202E}b", "a<U+202E>b"),       // right to left override
        ("a\u{202D}b", "a<U+202D>b"),
        ("a\u{2066}b\u{2069}", "a<U+2066>b<U+2069>"),  // isolates
        ("a\u{200F}b", "a<U+200F>b"),       // right to left mark
        ("a\u{061C}b", "a<U+061C>b"),       // Arabic letter mark
        ("a\u{200B}b", "a<U+200B>b"),       // zero width space
        ("a\u{FEFF}b", "a<U+FEFF>b"),       // byte order mark
        ("a\u{2028}b\u{2029}", "a<U+2028>b<U+2029>"),  // line and paragraph separators
        ("a\nb\tc\u{0}d", "a<U+000A>b<U+0009>c<U+0000>d"),
        ("a\u{1B}[2Jb", "a<U+001B>[2Jb"),
        ("a\u{E000}b", "a<U+E000>b"),       // private use
        ("a\u{10FFFF}b", "a<U+10FFFF>b"),   // not a character
        ("a\u{FE0F}", "a<U+FE0F>"),        // variation selector
        ("a\u{E0100}", "a<U+E0100>"),      // variation selector supplement
        ("a\u{3164}b", "a<U+3164>b"),      // Hangul filler
        ("a\u{034F}b", "a<U+034F>b"),      // combining grapheme joiner
        ("a\u{E0041}", "a<U+E0041>"),      // tag character
        ("a\u{FFF9}b", "a<U+FFF9>b"),      // interlinear annotation
        ("a\u{2800}b", "a<U+2800>b"),      // braille blank
        ("a\u{2003}b\u{3000}", "a<U+2003>b<U+3000>"),  // wide spaces
    ])
    func escapes(input: String, expected: String) {
        #expect(DisplaySafeText.escaped(input) == expected)
    }

    @Test("leaves ordinary and international names alone", arguments: [
        "report 2025.pdf", "Café", "Cafe\u{301}", "日本語のフォルダ", "مجلد", "עברית", "Ünïcödé-ñame", "emoji 😀", "a b", "a\u{A0}b",
    ])
    func keeps(_ name: String) {
        #expect(DisplaySafeText.escaped(name).unicodeScalars.elementsEqual(name.unicodeScalars))
    }

    @Test("the result holds nothing that reorders or hides text")
    func resultIsClean() {
        let nasty = "x\u{202A}\u{202B}\u{202C}\u{202D}\u{202E}\u{2066}\u{2067}\u{2068}\u{2069}\u{200E}\u{200F}\u{200B}\u{200C}\u{200D}\u{2060}y"
        let result = DisplaySafeText.escaped(nasty)
        for scalar in result.unicodeScalars {
            #expect(![.control, .format, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory))
        }
        #expect(result.hasPrefix("x<U+202A>") && result.hasSuffix("<U+2060>y"))
    }

    @Test("a request shows and sends the escaped name, never the raw character")
    func requestUsesEscapes() throws {
        let name = "invoice\u{202E}fdp.exe"
        let request = try Requests.prepare(["/private/tmp/advisor-tests-nohome/casey/Downloads/" + name])
        #expect(request.rows[0].name == "invoice<U+202E>fdp.exe")
        #expect(request.rows[0].path == "~/Downloads/invoice<U+202E>fdp.exe")
        #expect(!request.serializedRows.unicodeScalars.contains("\u{202E}"))
        for provider in ProviderID.allCases {
            let client: any ProviderClient = provider == .anthropic ? AnthropicClient() : OpenAIClient()
            let sent = try client.body(for: Requests.prepare(["/private/tmp/advisor-tests-nohome/casey/" + name], provider: provider))
            #expect(!String(decoding: sent, as: UTF8.self).unicodeScalars.contains("\u{202E}"))
        }
    }

    @Test("an escaped name is still kept out when it holds the account name")
    func privacyUsesTheRealName() throws {
        let preparer = RequestPreparer(
            home: Requests.home, usersFolder: Requests.home.deletingLastPathComponent(),
            systemPrivateFolders: [], accountNames: ["casey"], dates: NoDates())
        let item = Requests.item("/private/tmp/advisor-tests-nohome/casey/Documents/ca\u{200B}sey-notes")
        let request = try preparer.prepare(items: [item], provider: .anthropic, model: "m")
        #expect(request.rows.isEmpty)
        #expect(request.excluded.map(\.reason) == [.accountNameInPath])
    }
}

@Suite("Item dates")
struct ItemDatesTests {
    final class Recorder: ItemDateSource, @unchecked Sendable {
        private let lock = NSLock()
        private var paths: [String] = []
        let result: ItemDates
        init(_ result: ItemDates) { self.result = result }
        var asked: [String] { lock.withLock { paths } }
        func dates(atPath path: String) -> ItemDates {
            lock.withLock { paths.append(path) }
            return result
        }
    }

    let modified = Date(timeIntervalSince1970: 1_700_000_123.9)
    let created = Date(timeIntervalSince1970: 1_600_000_456.4)

    func preparer(_ source: any ItemDateSource) -> RequestPreparer {
        RequestPreparer(home: Requests.home, usersFolder: Requests.home.deletingLastPathComponent(),
                        systemPrivateFolders: [], accountNames: [], dates: source)
    }

    @Test("fills missing dates from the source, in whole seconds")
    func fillsMissing() throws {
        let source = Recorder(ItemDates(modified: modified, created: created))
        let request = try preparer(source).prepare(
            items: [Requests.item("/private/tmp/advisor-tests-nohome/casey/a")], provider: .anthropic, model: "m")
        #expect(request.rows[0].modified == Date(timeIntervalSince1970: 1_700_000_123))
        #expect(request.rows[0].created == Date(timeIntervalSince1970: 1_600_000_456))
        #expect(request.serializedRows.contains("2023-11-14T22:15:23Z"))
    }

    @Test("a date the caller supplied is kept")
    func suppliedWins() throws {
        let source = Recorder(ItemDates(modified: modified, created: created))
        var item = Requests.item("/private/tmp/advisor-tests-nohome/casey/a")
        item.modified = Date(timeIntervalSince1970: 5_000)
        item.created = Date(timeIntervalSince1970: 4_000)
        let request = try preparer(source).prepare(items: [item], provider: .anthropic, model: "m")
        #expect(request.rows[0].modified == Date(timeIntervalSince1970: 5_000))
        #expect(request.rows[0].created == Date(timeIntervalSince1970: 4_000))
        #expect(source.asked.isEmpty)
    }

    @Test("one supplied date does not stop the other from being read")
    func partialDates() throws {
        let source = Recorder(ItemDates(modified: modified, created: created))
        var item = Requests.item("/private/tmp/advisor-tests-nohome/casey/a")
        item.created = Date(timeIntervalSince1970: 4_000)
        let request = try preparer(source).prepare(items: [item], provider: .anthropic, model: "m")
        #expect(request.rows[0].modified == Date(timeIntervalSince1970: 1_700_000_123))
        #expect(request.rows[0].created == Date(timeIntervalSince1970: 4_000))
        var other = Requests.item("/private/tmp/advisor-tests-nohome/casey/b")
        other.modified = Date(timeIntervalSince1970: 5_000)
        let second = try preparer(source).prepare(items: [other], provider: .anthropic, model: "m")
        #expect(second.rows[0].created == Date(timeIntervalSince1970: 1_600_000_456))
    }

    @Test("no date is read when the request is over the row limit")
    func limitBeforeDates() throws {
        let source = Recorder(ItemDates(modified: modified, created: created))
        let items = (0..<(RequestPreparer.maximumRows + 1)).map { Requests.item("/private/tmp/advisor-tests-nohome/casey/i\($0)") }
        #expect(throws: PrepareError.tooManyRows(limit: RequestPreparer.maximumRows)) {
            try preparer(source).prepare(items: items, provider: .anthropic, model: "m")
        }
        #expect(source.asked.isEmpty)
    }

    @Test("a missing timestamp is no date, and a path with a NUL has none")
    func unrecordedAndNul() throws {
        let fixture = try Fixture()
        let file = fixture.path("Users/casey/Documents/zero.txt")
        try Data("x".utf8).write(to: URL(filePath: file))
        // The epoch itself stands for "not recorded" on the volume, so it is not a date.
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSince1970: 0)], ofItemAtPath: file)
        #expect(FileSystemDates().dates(atPath: file).modified == nil)
        let real = fixture.path("Users/casey/Documents/real.txt")
        try Data("x".utf8).write(to: URL(filePath: real))
        #expect(FileSystemDates().dates(atPath: real + "\u{0}zzz") == ItemDates())
    }

    @Test("dates are read only for items that will be sent")
    func privateItemsAreNotRead() throws {
        let source = Recorder(ItemDates(modified: modified, created: created))
        let items = ["/private/tmp/advisor-tests-nohome/casey/Library/Mail/m", "/private/tmp/advisor-tests-nohome/casey/ok"]
            .map { Requests.item($0) }
        let request = try preparer(source).prepare(items: items, provider: .anthropic, model: "m")
        #expect(request.rows.count == 1 && request.excluded.count == 1)
        #expect(source.asked == ["/private/tmp/advisor-tests-nohome/casey/ok"])
    }

    @Test("the file system source reads a fixture file's dates, and a missing file has none")
    func fileSystem() throws {
        let fixture = try Fixture()
        let file = fixture.path("Users/casey/Documents/note.txt")
        try Data("x".utf8).write(to: URL(filePath: file))
        let when = Date(timeIntervalSince1970: 1_500_000_000)
        try FileManager.default.setAttributes([.modificationDate: when, .creationDate: when], ofItemAtPath: file)

        let read = FileSystemDates().dates(atPath: file)
        #expect(read.modified.map { abs($0.timeIntervalSince(when)) < 1 } == true)
        #expect(read.created.map { abs($0.timeIntervalSince(when)) < 1 } == true)
        #expect(FileSystemDates().dates(atPath: fixture.path("Users/casey/Documents/missing")) == ItemDates())

        let request = try fixture.preparer().prepare(items: [Requests.item(file, kind: .file)], provider: .anthropic, model: "m")
        #expect(request.rows[0].modified == Date(timeIntervalSince1970: 1_500_000_000))
    }

    @Test("a link reports its own dates and the target is not followed")
    func linkNotFollowed() throws {
        let fixture = try Fixture()
        let target = fixture.path("Users/casey/Documents/target.txt")
        try Data("x".utf8).write(to: URL(filePath: target))
        let old = Date(timeIntervalSince1970: 1_000_000_000)
        try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: target)
        try fixture.link("Users/casey/Documents/alias", to: target)
        let linkDates = FileSystemDates().dates(atPath: fixture.path("Users/casey/Documents/alias"))
        #expect(linkDates.modified.map { $0.timeIntervalSince(old) > 1_000 } == true)
        // A trailing slash must not make the lookup follow the link.
        let slashed = FileSystemDates().dates(atPath: fixture.path("Users/casey/Documents/alias") + "/")
        #expect(slashed == linkDates)
    }
}
