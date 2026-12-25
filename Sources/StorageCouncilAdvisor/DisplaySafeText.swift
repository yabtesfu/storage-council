import Foundation

/// Makes a file name or path safe to show and to send as it appears.
///
/// Some characters change how text is displayed without being visible
/// themselves: direction overrides and isolates can reorder a name on screen,
/// zero width and other default ignorable characters (variation selectors, tag
/// characters, Hangul fillers) can hide text, and line separators can start a
/// fake second line. Each is replaced by a visible marker such as `<U+202E>`, so
/// the sheet shows what is transmitted and no invisible text is sent.
///
/// Ordinary right to left letters are kept, so a path that mixes Hebrew or
/// Arabic with digits and slashes still displays by the bidirectional rules.
/// Emoji written with a variation selector show the marker after the emoji.
///
/// A name that really contains the marker text is not told apart from an
/// escaped character. That is acceptable because the sheet and the request carry
/// the same text.
public enum DisplaySafeText {
    private static let hidden: Set<Unicode.GeneralCategory> = [
        .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .surrogate, .unassigned,
    ]

    /// Blank looking characters other than the plain and the no break space can pad
    /// a name until its ending is out of view.
    private static func needsEscape(_ scalar: Unicode.Scalar) -> Bool {
        let properties = scalar.properties
        if hidden.contains(properties.generalCategory) || properties.isDefaultIgnorableCodePoint { return true }
        if properties.generalCategory == .spaceSeparator { return scalar != " " && scalar != "\u{A0}" }
        return scalar == "\u{2800}"
    }

    public static func escaped(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if needsEscape(scalar) {
                let digits = String(scalar.value, radix: 16, uppercase: true)
                result.append(contentsOf: "<U+\(String(repeating: "0", count: max(0, 4 - digits.count)))\(digits)>".unicodeScalars)
            } else {
                result.append(scalar)
            }
        }
        return String(result)
    }
}
