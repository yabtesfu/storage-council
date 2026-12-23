import Testing
@testable import StorageCouncilAdvisor

@Suite struct AccountNameMatcherTests {
    @Test func findsALongNameAnywhereInAWord() {
        let matcher = AccountNameMatcher(names: ["casey"])
        #expect(matcher.isIn("~/Backups/casey/x"))
        #expect(matcher.isIn("/Volumes/casey-backup/x"))
        #expect(matcher.isIn("~/Documents/Casey notes.txt"))
        #expect(matcher.isIn("~/Documents/notesbycaseyfinal.txt"))
        #expect(!matcher.isIn("~/Documents/notes.txt"))
    }

    @Test func findsAShortNameOnlyAsAWholeWord() {
        let matcher = AccountNameMatcher(names: ["li"])
        #expect(matcher.isIn("~/Backups/li/x"))
        #expect(matcher.isIn("~/Documents/li-notes.txt"))
        #expect(matcher.isIn("~/Documents/Li.txt"))
        #expect(!matcher.isIn("/Applications/Xcode.app"))
        #expect(!matcher.isIn("~/Library/Caches/x"))
        #expect(!matcher.isIn("~/Documents/lists.txt"))
    }

    @Test func switchesFromWholeWordToAnywhereAtFourCharacters() {
        #expect(!AccountNameMatcher(names: ["bob"]).isIn("~/bobcat/x"))
        #expect(AccountNameMatcher(names: ["bobo"]).isIn("~/bobocat/x"))
    }

    @Test(arguments: [
        "/Volumes/casey\u{301}/x", "/Volumes/C\u{FF21}SEY/x", "/Volumes/cas\u{200B}ey/x",
        "/Volumes/CASEY/x", "/Volumes/c\u{E1}sey/x",
    ])
    func seesThroughSpellingsThatLookTheSame(path: String) {
        #expect(AccountNameMatcher(names: ["casey"]).isIn(path))
    }

    @Test func seesThroughAccentsOnEitherSide() {
        #expect(AccountNameMatcher(names: ["jose"]).isIn("/Volumes/Jos\u{E9}/x"))
        #expect(AccountNameMatcher(names: ["Jos\u{E9}"]).isIn("/Volumes/jose/x"))
        #expect(AccountNameMatcher(names: ["Jos\u{E9}"]).isIn("/Volumes/Jose\u{301}/x"))
    }

    @Test func seesThroughLettersThatDoNotDecomposeIntoAMark() {
        #expect(AccountNameMatcher(names: ["bjorn"]).isIn("/Volumes/Bj\u{F8}rn/x"))
        #expect(AccountNameMatcher(names: ["Bj\u{F8}rn"]).isIn("/Volumes/bjorn/x"))
        #expect(AccountNameMatcher(names: ["isik"]).isIn("/Volumes/\u{131}\u{15F}\u{131}k/x"))
        #expect(AccountNameMatcher(names: ["lukasz"]).isIn("/Volumes/\u{141}uka\u{15B}z/x"))
    }

    @Test func seesThroughSmallCapitals() {
        #expect(AccountNameMatcher(names: ["yabtesfu"]).isIn("~/\u{028F}\u{1D00}\u{0299}\u{1D1B}\u{1D07}\u{A731}\u{A730}\u{1D1C}"))
        #expect(AccountNameMatcher(names: ["li"]).isIn("~/\u{029F}\u{026A}/x"))
    }

    @Test func findsAShortNameWithAccentedLettersInsideWords() {
        #expect(AccountNameMatcher(names: ["J\u{F6}"]).isIn("~/J\u{F6}rg/x"))
        #expect(AccountNameMatcher(names: ["\u{141}\u{F3}"]).isIn("~/\u{141}\u{F3}d\u{17A}/x"))
        #expect(!AccountNameMatcher(names: ["jo"]).isIn("~/Jorg/x"))
    }

    @Test(arguments: ["\u{0903}", "\u{093E}", "\u{02C7}", "\u{0640}", "\u{200B}", "\u{00AD}"])
    func ignoresMarksAndFillerInsideTheName(filler: String) {
        #expect(AccountNameMatcher(names: ["yabtesfu"]).isIn("~/yab" + filler + "tesfu/x"))
        #expect(AccountNameMatcher(names: ["li"]).isIn("~/l" + filler + "i/x"))
    }

    @Test func ignoresNamesThatAreEmptyOnceReduced() {
        let matcher = AccountNameMatcher(names: ["", "  ", "\u{200B}"])
        #expect(!matcher.isIn("/Applications/Xcode.app"))
        #expect(!matcher.isIn("/"))
        #expect(!matcher.isIn("~"))
    }

    @Test func keepsANameWithASeparatorInsideItWhole() {
        let matcher = AccountNameMatcher(names: ["yab_tesfu"])
        #expect(matcher.isIn("/Volumes/yab_tesfu-old/x"))
        #expect(!matcher.isIn("/Volumes/yab/x"))
    }

    @Test(arguments: ["\u{0903}", "\u{093E}", "\u{0600}", "\u{200D}", "\u{0301}"])
    func isNotHiddenByACharacterNextToTheName(extra: String) {
        let matcher = AccountNameMatcher(names: ["casey"])
        #expect(matcher.isIn("/Volumes/casey" + extra + "/x"))
        #expect(matcher.isIn("/Volumes/" + extra + "casey/x"))
    }

    @Test func ignoresSpacesAndSeparatorsAtTheEndsOfAName() {
        #expect(AccountNameMatcher(names: [" casey"]).isIn("/Volumes/casey/x"))
        #expect(AccountNameMatcher(names: ["casey "]).isIn("/Volumes/casey/x"))
        #expect(AccountNameMatcher(names: ["li.."]).isIn("/Volumes/li/x"))
        #expect(!AccountNameMatcher(names: ["li.."]).isIn("/Applications/Xcode.app"))
    }

    @Test(arguments: [
        "/opt/yab_tesfu/x", "/opt/yab.tesfu/x", "/opt/yabtesfu/x", "/Volumes/Backup/YabTesfu-old/x",
        "/opt/YAB TESFU/x", "/opt/yab/tesfu/x", "/opt/notes-by-yabtesfu.txt",
    ])
    func findsAnAccountNameWrittenWithOrWithoutSeparators(path: String) {
        #expect(AccountNameMatcher(names: ["yab_tesfu"]).isIn(path))
        #expect(AccountNameMatcher(names: ["yabtesfu"]).isIn(path))
    }

    @Test func stillIgnoresPathsWithoutTheName() {
        let matcher = AccountNameMatcher(names: ["yab_tesfu"])
        #expect(!matcher.isIn("/Applications/Xcode.app/Contents"))
        #expect(!matcher.isIn("/opt/yab/x"))
        #expect(!matcher.isIn("/opt/tesfu/x"))
    }

    @Test func treatsSeparatorsAsOne() {
        let matcher = AccountNameMatcher(names: ["yab_tesfu"])
        #expect(matcher.isIn("/Volumes/yab-tesfu/x"))
        #expect(matcher.isIn("/Volumes/yab tesfu/x"))
        #expect(matcher.isIn("/Volumes/yab.tesfu/x"))
        #expect(AccountNameMatcher(names: ["yab tesfu"]).isIn("/Volumes/yab_tesfu/x"))
    }

    @Test func seesThroughCompatibilityLetters() {
        let matcher = AccountNameMatcher(names: ["casey"])
        #expect(matcher.isIn("/Volumes/\u{1D41C}\u{1D41A}\u{1D42C}\u{1D41E}\u{1D432}/x"))
        #expect(matcher.isIn("/Volumes/\u{24D2}\u{24D0}\u{24E2}\u{24D4}\u{24E8}/x"))
        #expect(AccountNameMatcher(names: ["fiona"]).isIn("/Volumes/\u{FB01}ona/x"))
    }

    @Test func findsAShortNameInAScriptWithoutSpaces() {
        let matcher = AccountNameMatcher(names: ["\u{674E}\u{5C0F}\u{9F99}"])
        #expect(matcher.isIn("/Volumes/\u{674E}\u{5C0F}\u{9F99}\u{7684}\u{7167}\u{7247}/x"))
        #expect(!matcher.isIn("/Volumes/Backup/x"))
    }

    @Test func removesMarksTheDiacriticFoldingLeaves() {
        // U+05B7 is a Hebrew vowel point and U+064E an Arabic fatha: marks with no base letter meaning here.
        for mark in ["\u{05B7}", "\u{064E}", "\u{0E31}"] {
            #expect(AccountNameMatcher(names: ["casey"]).isIn("/Volumes/ca" + mark + "sey/x"), "\(mark.unicodeScalars.first!.value)")
        }
    }
}
