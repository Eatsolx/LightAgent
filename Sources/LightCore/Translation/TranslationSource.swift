import Foundation
import NaturalLanguage

/// Decide the translation direction locally. Only the original selection,
/// never the sample used for recognition, is sent to the translation model.
public enum TranslationSource: Sendable {
    case chinese, english, other

    public var target: TranslationTarget { self == .chinese ? .english : .chinese }

    public init(_ text: String) {
        // TeX commands, code and URLs can easily outweigh a short sentence.
        let sample = String(text.prefix(4096)).replacingOccurrences(
            of: #"(?s)```.*?```|`[^`\n]+`|\$\$.*?\$\$|\$[^$\n]+\$|\\\(.*?\\\)|\\\[.*?\\\]|https?://[^\s)]+"#,
            with: " ", options: .regularExpression
        )
        // Use Script, not Script_Extensions: punctuation such as 。 is
        // shared between written Chinese, Japanese and Korean.
        if sample.contains(/[\p{sc=Hiragana}\p{sc=Katakana}\p{sc=Hangul}]/) {
            self = .other
            return
        }

        // A single Han character can be a whole selection. Count a Latin
        // name as one word, so e.g. “OpenCode 怎么用？” stays Chinese.
        let han = sample.matches(of: /\p{sc=Han}/).count
        let words = sample.matches(of: /[\p{L}&&[^\p{sc=Han}]]+/).count
        if han > 0, words == 0 {
            self = .chinese
            return
        }

        let recognizer = NLLanguageRecognizer()
        recognizer.processString(sample)
        let scores = recognizer.languageHypotheses(withMaximum: 1)
        // An English sentence can end with a long Chinese name or quotation.
        if words >= 2, scores[.english, default: 0] > 0.8,
            sample.contains(/^\P{L}*\p{sc=Latin}+\s+\p{sc=Latin}+/)
        {
            self = .english
        } else if han > words {
            self = .chinese
        } else if scores[.english] != nil || (sample.contains(/\p{sc=Latin}/) && (scores.values.first ?? 0) < 0.5) {
            self = .english
        } else {
            self = .other
        }
    }
}
