import Foundation

/// Deterministic offline cleanup for stutters, pure vocal fillers, and horizontal whitespace.
/// Preserves newlines, URLs, filenames, and mixed Burmese + English script cleanly.
public struct RuleBasedTextEnhancer: TextEnhancer, Sendable {
    public init() {}

    public func enhance(rawTranscript: String, glossary: [String] = []) async throws -> EnhancementResult {
        let cleaned = Self.clean(rawTranscript)
        return EnhancementResult(text: cleaned, modelUsed: "local-rules", latencyMilliseconds: 0)
    }

    public static func clean(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return "" }

        let lines = trimmed.components(separatedBy: "\n")
        let cleanedLines = lines.map { cleanLine($0) }
        return cleanedLines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func cleanLine(_ line: String) -> String {
        var text = line.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return "" }

        // 1. Remove unambiguous English non-lexical fillers at standalone word boundaries.
        let englishFillerPattern = #"(?i)(?:^|(?<=[ \t,.;:!?]))(?:um+|uh+|erm+|uhh+|umm+|hmm+)(?:[, \t]+|(?=$|[.!?]))"#
        text = text.replacingOccurrences(of: englishFillerPattern, with: " ", options: .regularExpression)

        // 2. Remove unambiguous Burmese hesitation fillers when standalone or comma-delimited.
        let burmeseFillerPattern = #"(?:^|(?<=[ \t,၊]))(?:အင်း+|အဲ+|ဟိုဟာ)(?:[ \t,၊]+|(?=$|[။]))"#
        text = text.replacingOccurrences(of: burmeseFillerPattern, with: " ", options: .regularExpression)

        // 3. Collapse immediate standalone word stutters ("the the", "is is") without touching filenames/paths.
        let stutterPattern = #"(?i)(?<![./\\_-])\b([A-Za-z]{2,})[ \t]+\1\b(?![./\\_-])"#
        text = text.replacingOccurrences(of: stutterPattern, with: "$1", options: .regularExpression)

        // 4. Normalize horizontal spaces only (never collapse newlines, never break URLs or filenames).
        text = text.replacingOccurrences(of: #"[ \t]+"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"[ \t]+([,.;:!?၊။])"#, with: "$1", options: .regularExpression)

        return text.trimmingCharacters(in: .whitespaces)
    }
}
