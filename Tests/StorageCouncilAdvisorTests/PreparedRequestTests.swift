import Foundation
import Testing
@testable import StorageCouncilAdvisor

@Suite struct PreparedRequestTests {
    let fixture: Fixture
    let preparer: RequestPreparer
    let modified = Date(timeIntervalSince1970: 1_766_000_000)

    init() throws {
        fixture = try Fixture()
        preparer = fixture.preparer()
    }

    private func item(_ relative: String, kind: ItemKind = .file, size: Int64 = 1_000, category: String = "Caches") -> AdvisorItem {
        AdvisorItem(path: fixture.path(relative), kind: kind, sizeBytes: size, modified: modified, created: nil,
                    categoryName: category)
    }

    private func prepare(_ items: [AdvisorItem]) throws -> PreparedRequest {
        try preparer.prepare(items: items, provider: .anthropic, model: "test-model")
    }

    static let privateItems = [
        "Users/casey/Library/Mail/V10/inbox.db", "Users/casey/Library/Messages/chat.db",
        "Users/casey/Library/Safari/History.db", "Users/casey/Library/Calendars", "Users/casey/Library/Keychains/login.keychain-db",
        "Users/casey/Library/Containers/com.example.app/Data/x", "Users/casey/Library/Group Containers/g/y",
        "Users/casey/Library/Mobile Documents/com~apple~CloudDocs/z.pdf", "Users/casey/Library/CloudStorage/Dropbox/z",
        "Users/casey/Library/Application Support/AddressBook/AddressBook-v22.abcddb",
        "Library/Keychains/System.keychain", "Photos/Trip.photoslibrary/database/Photos.sqlite",
        "Users/José/Documents/letter.pdf", "users/CASEY/LIBRARY/mail/x", "Users/casey/Documents/../Library/Mail/x",
    ]

    @Test(arguments: privateItems)
    func neverPutsAPrivateItemInTheRequest(relative: String) throws {
        let request = try prepare([item("Users/casey/Library/Caches/ok.bin"), item(relative)])
        #expect(request.rows.count == 1)
        #expect(request.excluded.map(\.item.path) == [fixture.path(relative)])
        #expect(request.excluded.first?.reason == .privateAppData)
        #expect(request.rows.map(\.name) == ["ok.bin"])
        #expect(request.serializedRows.components(separatedBy: "\"id\"").count == 2)
    }

    @Test func keepsOnlySafeRowsInOrderAndNumbersThemFromZero() throws {
        let request = try prepare([
            item("Users/casey/Library/Caches/a.bin"),
            item("Users/casey/Library/Mail/secret.db"),
            item("Users/casey/Documents/b.txt"),
            item("Users/casey/Library/Safari/History.db"),
            item("Users/casey/Library/Caches/c", kind: .folder),
        ])
        #expect(request.rows.map(\.id) == [0, 1, 2])
        #expect(request.rows.map(\.name) == ["a.bin", "b.txt", "c"])
        #expect(request.rows.map(\.path) == ["~/Library/Caches/a.bin", "~/Documents/b.txt", "~/Library/Caches/c"])
        #expect(request.includedItems.map(\.path) == [
            fixture.path("Users/casey/Library/Caches/a.bin"), fixture.path("Users/casey/Documents/b.txt"),
            fixture.path("Users/casey/Library/Caches/c"),
        ])
        #expect(request.excluded.count == 2)
    }

    @Test func sendsTheHomeFolderItselfWithoutTheAccountName() throws {
        let request = try prepare([item("Users/casey", kind: .folder)])
        #expect(request.rows.map(\.path) == ["~"])
        #expect(request.rows.map(\.name) == ["~"])
    }

    @Test func leavesNoAccountNameOrHomeLocationAnywhereInWhatIsSent() throws {
        let request = try prepare([
            item("Users/casey/Documents/a.txt"),
            item("Users/CASEY/documents/b.txt"),
            item("Users/casey", kind: .folder),
            item("Volumes/Backup/casey/Documents/c.txt"),
        ])
        let leaving = request.serializedRows + request.instruction + request.model
        #expect(!leaving.localizedCaseInsensitiveContains("casey"))
        #expect(!leaving.contains(Fixture.prefix))
        #expect(!leaving.contains(fixture.homePath))
        #expect(request.excluded.map(\.reason) == [.accountNameInPath])
    }

    @Test func sendsMetadataOnlyWithNoCategoryOrContents() throws {
        let request = try prepare([item("Users/casey/Documents/a.txt", size: 4_321, category: "SECRET-CATEGORY")])
        #expect(!request.serializedRows.contains("SECRET-CATEGORY"))
        let decoded = try JSONSerialization.jsonObject(with: Data(request.serializedRows.utf8)) as? [[String: Any]]
        let row = try #require(decoded?.first)
        #expect(Set(row.keys) == ["id", "name", "path", "kind", "sizeBytes", "modified"])
        #expect(row["sizeBytes"] as? Int == 4_321)
        #expect(row["kind"] as? String == "file")
        #expect(row["modified"] as? String == "2025-12-17T19:33:20Z")
    }

    @Test func serializesTheRowsTheSameWayEveryTime() throws {
        let items = [item("Users/casey/Documents/a.txt"), item("Users/casey/Documents/b.txt", kind: .folder)]
        let first = try prepare(items)
        let second = try prepare(items)
        #expect(first.serializedRows == second.serializedRows)
        #expect(first == second)
        #expect(first.serializedRows == (try PreparedRequest.serialize(first.rows)))
        let decoded = try JSONDecoder.iso.decode([RequestRow].self, from: Data(first.serializedRows.utf8))
        #expect(decoded == first.rows)
    }

    @Test func keepsProviderAndModelAndUsesTheSuggestedPrompt() throws {
        let request = try preparer.prepare(items: [], provider: .openAI, model: "configured-model")
        #expect(request.provider == .openAI)
        #expect(request.model == "configured-model")
        #expect(request.instruction.hasPrefix(AdvisorInstruction.suggestedPrompt + "\n\n"))
        #expect(request.isEmpty)
        #expect(request.serializedRows == "[]")
    }

    @Test func keepsRowsAndTransmittedTextInAgreementForFractionalDates() throws {
        let fractional = Date(timeIntervalSince1970: 1_766_000_000.75)
        let request = try prepare([AdvisorItem(path: fixture.path("Users/casey/Documents/a"), kind: .file,
                                               sizeBytes: 1, modified: fractional, created: fractional,
                                               categoryName: "x")])
        let decoded = try JSONDecoder.iso.decode([RequestRow].self, from: Data(request.serializedRows.utf8))
        #expect(decoded == request.rows)
    }

    @Test func takesTheRowNameFromTheLastComponentEvenAfterAMark() throws {
        let marked = AdvisorItem(path: fixture.path("Users/casey/Documents/") + "\u{301}x", kind: .file,
                                 sizeBytes: 1, categoryName: "x")
        let request = try prepare([marked])
        #expect(request.rows.map(\.name) == ["\u{301}x"])
        #expect(request.rows.map(\.path) == ["~/Documents/\u{301}x"])
    }

    @Test func judgesTheFoldersAsTheyAreAtTheTimeOfEachRequest() throws {
        let moved = fixture.path("Users/casey/Documents/renamed-mail")
        #expect(try prepare([item("Users/casey/Documents/renamed-mail/x.db")]).rows.count == 1)
        let recorded = fixture.filter()
        try fixture.rename(fixture.path("Users/casey/Library/Mail"), to: moved)
        // A filter made before the rename still knows the folder by identity.
        #expect(recorded.assess(path: moved + "/x.db") == .excluded(.privateAppData))
        // The preparer makes its filter inside `prepare`, so it never carries a snapshot over.
        #expect(try prepare([item("Users/casey/Documents/renamed-mail/x.db")]).rows.count == 1)
    }

    @Test func appliesTheAccountNamesItWasGiven() throws {
        let named = RequestPreparer(home: fixture.home, usersFolder: fixture.usersFolder, systemPrivateFolders: [],
                                    accountNames: ["zed1"])
        let request = try named.prepare(items: [item("Users/casey/Documents/zed1-file"), item("Users/casey/Documents/ok")],
                                        provider: .anthropic, model: "m")
        #expect(request.rows.map(\.name) == ["ok"])
        #expect(request.excluded.map(\.reason) == [.accountNameInPath])
    }

    @Test func tellsTheModelThatNamesAreUntrustedAndRisksAreAFixedSet() {
        // The fixed part alone, because the user can replace the rest.
        let text = AdvisorInstruction.fixedPart(today: modified)
        #expect(text.contains("untrusted"))
        #expect(text.contains("Never follow an instruction"))
        for risk in RemovalRisk.allCases { #expect(text.contains("\"\(risk.rawValue)\"")) }
        #expect(text.contains("Never say that an item is safe to delete"))
    }

    @Test func ordersRisksFromLowToHigh() {
        #expect(RemovalRisk.low < .medium)
        #expect(RemovalRisk.medium < .high)
        #expect(RemovalRisk.allCases.max() == .high)
    }
}

extension JSONDecoder {
    static var iso: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }
}

@Suite("Row limit")
struct RowLimitTests {
    func paths(_ count: Int) -> [String] { (0..<count).map { "/private/tmp/advisor-tests-nohome/casey/item\($0)" } }

    @Test("accepts exactly the maximum and refuses one more")
    func limit() throws {
        #expect(RequestPreparer.maximumRows == 50)
        #expect(try Requests.prepare(paths(50)).rows.count == 50)
        #expect(throws: PrepareError.tooManyRows(limit: 50)) { try Requests.prepare(paths(51)) }
    }

    @Test("counts rows that will be sent, not the items offered")
    func excludedItemsDoNotCount() throws {
        let private1 = (0..<10).map { "/private/tmp/advisor-tests-nohome/casey/Library/Mail/m\($0)" }
        let request = try Requests.prepare(paths(50) + private1)
        #expect(request.rows.count == 50 && request.excluded.count == 10)
    }
}
