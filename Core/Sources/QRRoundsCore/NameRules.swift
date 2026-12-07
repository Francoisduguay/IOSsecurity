import Foundation

/// The rules for a name shown on a screen and written in the round log: a checkpoint's name, a
/// guard's name, the station's Bonjour name. One place, so every name gets the same checks.
enum NameRules {
    enum Problem: Equatable {
        /// Empty, only spaces, more than `maxCharacters` characters, or more than `maxBytes` UTF-8 bytes.
        case length
        /// A control character or an invisible formatting character.
        case characters
    }

    /// The first rule `name` breaks, or nil if it follows them all.
    static func problem(in name: String, maxCharacters: Int, maxBytes: Int) -> Problem? {
        // Bytes first: cheap, and it bounds the work done by the checks after it.
        guard name.utf8.count <= maxBytes,
              (1...maxCharacters).contains(name.count),
              name.contains(where: { !$0.isWhitespace }) else {
            return .length
        }
        guard !name.unicodeScalars.contains(where: isControlOrInvisible) else {
            return .characters
        }
        return nil
    }

    /// Control characters (Unicode category Cc: newline, tab, NUL…), invisible formatting characters
    /// (Cf: right-to-left override, zero-width space…) and line or paragraph separators (Zl, Zp).
    /// They could break a line of the round log, or make one name look like another.
    private static func isControlOrInvisible(_ scalar: Unicode.Scalar) -> Bool {
        switch scalar.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator:
            return true
        default:
            return false
        }
    }
}
