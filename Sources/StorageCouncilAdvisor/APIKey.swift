import Foundation

/// An API key. It prints as a placeholder, so it cannot reach a log, an error or
/// a test report by being interpolated. Only `withValue` hands out the text, and
/// only the code that builds a request header should call it.
public struct APIKey: Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    private let value: String

    public static let maximumLength = 512

    /// `nil` when the text is empty or holds anything but visible ASCII. A space,
    /// a line break or a control character in a header value would let a pasted
    /// key add headers to the request. Surrounding whitespace is trimmed first,
    /// since pasting often adds a trailing newline.
    public init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed.utf8.count <= Self.maximumLength,
              trimmed.utf8.allSatisfy({ $0 >= 0x21 && $0 <= 0x7E })
        else { return nil }
        value = trimmed
    }

    public var description: String { "APIKey(redacted)" }
    public var debugDescription: String { "APIKey(redacted)" }
    public var customMirror: Mirror { Mirror(self, children: [])}

    func withValue<R>(_ body: (String) throws -> R) rethrows -> R {
        try body(value)
    }
}
