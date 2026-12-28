import Foundation

/// Pure helpers for reasoning about the text in Codex's message box.
///
/// The bar never edits the message box directly. It sometimes types a search into
/// Codex's `/model` menu (the menu reads its search from the message box), and these
/// helpers decide whether that search can be removed again without touching anything
/// the user wrote.
public enum ComposerText {
    public enum CleanupState { case restored, remaining, unverified }

    /// An unavailable AX value is unknown, never an empty draft or evidence that
    /// the bar's text remains. Only claim leftovers when the exact insertion is read.
    public static func cleanupState(_ typed: String, before: String, after: String?) -> CleanupState {
        guard let after else { return .unverified }
        if after == before { return .restored }
        return onlyAdded(typed, before: before, after: after) ? .remaining : .unverified
    }

    /// Removes editor markers while retaining joiners used in emoji and written languages.
    public static func stripInvisibleCharacters(_ text: String) -> String {
        let invisible: Set<UnicodeScalar> = ["\u{200B}", "\u{FEFF}"]
        var result = String.UnicodeScalarView()
        result.reserveCapacity(text.unicodeScalars.count)
        for scalar in text.unicodeScalars where !invisible.contains(scalar) {
            result.append(scalar)
        }
        return String(result)
    }

    /// Normalizes editor-induced formatting differences (`\r\n`, NBSP, zero-width markers,
    /// trailing per-line spaces, and collapsed blank lines from `<p>` boundaries) for safe
    /// post-paste verification. Use matchesOriginalDraft before modifying a composer.
    public static func normalizeForDraftComparison(_ text: String) -> String {
        let cleaned = stripInvisibleCharacters(text)
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\u{00A0}", with: " ")
        let lines = cleaned
            .components(separatedBy: "\n")
            .map { line -> String in
                var trimmed = line
                while let last = trimmed.last, last == " " || last == "\t" {
                    trimmed.removeLast()
                }
                return trimmed
            }
            .filter { !$0.isEmpty }
        return lines.joined(separator: "\n")
    }

    /// Before editing, only tolerate line-ending conversions. Blank lines, trailing spaces,
    /// nonbreaking spaces and joiners can all be deliberate edits.
    public static func matchesOriginalDraft(live: String, expected: String) -> Bool {
        func lineEndings(_ value: String) -> String {
            value.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n")
        }
        return live == expected || lineEndings(live) == lineEndings(expected)
    }

    /// True when the live composer text matches `expected` after normalizing rich-text editor
    /// whitespace quirks (such as Lexical/ProseMirror turning `\n\n` into single `<p>` breaks).
    public static func matchesReplacedDraft(live: String, expected: String) -> Bool {
        let normExpected = normalizeForDraftComparison(expected)
        let normLive = normalizeForDraftComparison(live)
        if normExpected.isEmpty {
            return normLive.isEmpty
        }
        return normLive == normExpected
    }

    /// The message box's real text, given its Accessibility value and placeholder.
    ///
    /// When the box is empty, Chromium reports the placeholder paragraph as the value
    /// (observed on Codex desktop 26.917: value `"\nDo anything"`, title `Do anything`).
    /// Treat that as empty so before/after comparisons are about actual text.
    public static func visibleText(value: String, placeholder: String) -> String {
        let cleaned = stripInvisibleCharacters(value)
        guard !placeholder.isEmpty else { return cleaned }
        let trimmed = cleaned.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed == placeholder.trimmingCharacters(in: .whitespacesAndNewlines) ? "" : cleaned
    }

    /// True when `after` is `before` with exactly `query` inserted at one position,
    /// i.e. the only change in the message box is the search the bar typed.
    ///
    /// Only then is it safe to press Backspace `query.count` times: the caret sits right
    /// after the search (we just typed it) and nothing else changed. Any other
    /// difference (lost keystrokes, user edits) means we must not delete anything.
    public static func onlyAdded(_ query: String, before: String, after: String) -> Bool {
        guard !query.isEmpty, after.count == before.count + query.count else { return false }
        let a = Array(after), b = Array(before), q = Array(query)
        // Try every insertion point; drafts are short enough that this is instant.
        for start in 0...b.count where Array(a[start..<(start + q.count)]) == q {
            if Array(a[..<start]) == Array(b[..<start]),
               Array(a[(start + q.count)...]) == Array(b[start...]) {
                return true
            }
        }
        return false
    }
}
