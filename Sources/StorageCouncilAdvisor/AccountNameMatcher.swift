import Foundation

/// Finds the account name in text that would be sent.
///
/// Both sides are reduced to a key first: case, accents, width and
/// compatibility variants, letters such as ø that Latin has an ASCII form for, combining marks and invisible characters no longer
/// tell two spellings apart, and every run of other characters, such as `_`,
/// `-`, `.` or a space, becomes one space. `Casey`, `ｃａｓｅｙ` and
/// `cas\u{200B}ey` are one key, and so are `yab_tesfu` and `yab-tesfu`.
///
/// A name of `minimumSubstringLength` letters or digits or more is found
/// anywhere in a word, and also with every separator removed from both sides,
/// so `yab_tesfu` is found in `yabtesfu` and `YabTesfu-old`. That comparison
/// can also match across two folder names, which only withholds more. A shorter name made of ASCII letters is found only as a
/// whole word, because a name such as `li` or `al` would otherwise sit inside
/// `Applications` and `Library` and hold back every item. A short name in
/// another script does not collide with English words and is found anywhere.
///
/// Matching compares Unicode scalars. Comparing characters would let a
/// spacing mark or a prepended character next to the name hide it.
struct AccountNameMatcher: Sendable {
    static let minimumSubstringLength = 4

    /// Marks and modifier letters (such as the Arabic tatweel) carry no letter of their own.
    private static let ignoredCategories: Set<Unicode.GeneralCategory> = [
        .nonspacingMark, .spacingMark, .enclosingMark, .modifierLetter,
    ]

    /// Keys with the separators removed.
    private let anywhereNames: [String]
    /// Whole word names with a space at each end.
    private let wholeWordNames: [String]

    init(names: [String]) {
        var anywhere: [String] = []
        var wholeWord: [String] = []
        for name in names {
            let key = Self.key(name)
            guard !key.isEmpty else { continue }
            let letters = key.unicodeScalars.filter { $0 != " " }.count
            // Tested on the name as given: folding turns `Jö` into ASCII `jo`.
            let isASCIIName = name.unicodeScalars.allSatisfy(\.isASCII)
            if letters >= Self.minimumSubstringLength || !isASCIIName {
                anywhere.append(Self.withoutSeparators(key))
            } else {
                wholeWord.append(" " + key + " ")
            }
        }
        anywhereNames = anywhere
        wholeWordNames = wholeWord
    }

    func isIn(_ text: String) -> Bool {
        let key = Self.key(text)
        if !anywhereNames.isEmpty {
            let compact = Self.withoutSeparators(key)
            if anywhereNames.contains(where: { compact.utf8.firstRange(of: $0.utf8) != nil }) { return true }
        }
        guard !wholeWordNames.isEmpty else { return false }
        let padded = " " + key + " "
        return wholeWordNames.contains { padded.utf8.firstRange(of: $0.utf8) != nil }
    }

    private static func withoutSeparators(_ key: String) -> String {
        key.replacingOccurrences(of: " ", with: "")
    }

    static func key(_ text: String) -> String {
        // Invisible characters go first: the Latin transform would turn a soft hyphen into a separator.
        let compatible = withoutIgnorable(text.precomposedStringWithCompatibilityMapping)
        // Letters such as ø, ł and ı have no decomposition, so folding alone leaves them.
        let latin = compatible.applyingTransform(StringTransform("Latin-ASCII"), reverse: false) ?? compatible
        // Case is folded after the transform, which turns small capitals into capitals.
        let folded = latin.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return withoutIgnorable(folded.decomposedStringWithCanonicalMapping)
            .unicodeScalars
            .split(whereSeparator: { !CharacterSet.alphanumerics.contains($0) })
            .map { String(String.UnicodeScalarView($0)) }
            .joined(separator: " ")
    }

    private static func withoutIgnorable(_ text: String) -> String {
        var kept = String.UnicodeScalarView()
        for scalar in text.unicodeScalars
        where !scalar.properties.isDefaultIgnorableCodePoint && !ignoredCategories.contains(scalar.properties.generalCategory) {
            kept.append(scalar)
        }
        return String(kept)
    }
}
