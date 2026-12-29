import Foundation
import NaturalLanguage

public enum PromptTemplate {
    /// Fills {selection} and {clipboard}; unknown placeholders are left as-is
    /// so prompt text about placeholders survives untouched.
    public static func render(_ template: String, selection: String, clipboard: String? = nil) -> String {
        let language = needsLanguage(template) ? detectedLanguage(of: selection) : nil
        var result = resolveConditionals(in: template, language: language)
        if let language {
            result = result.replacingOccurrences(of: "{language}", with: language.name)
        }
        result = result.replacingOccurrences(of: "{selection}", with: selection)
        if let clipboard {
            result = result.replacingOccurrences(of: "{clipboard}", with: clipboard)
        }
        return result
    }

    /// The fixed text before the first placeholder, and the rest. nil when
    /// there is no placeholder or nothing but whitespace in front of it.
    static func split(_ template: String) -> (fixed: String, rest: String)? {
        guard let start = ["{selection}", "{clipboard}"]
            .compactMap({ template.range(of: $0)?.lowerBound }).min() else { return nil }
        let fixed = String(template[..<start])
        guard !fixed.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return (fixed, String(template[start...]))
    }

    private struct Language {
        let code: String
        let name: String
    }

    /// On-device models lose accuracy on conditional prompts, so templates
    /// branch on language before the model sees them.
    private static func needsLanguage(_ template: String) -> Bool {
        template.contains("{language}") || template.contains("{if ")
    }

    private static func detectedLanguage(of text: String) -> Language? {
        let recognizer = NLLanguageRecognizer()
        recognizer.processString(text)
        guard let code = recognizer.dominantLanguage?.rawValue else { return nil }
        let name = Locale(identifier: "en").localizedString(forLanguageCode: code) ?? code
        return Language(code: code, name: name)
    }

    private static func resolveConditionals(in template: String, language: Language?) -> String {
        var output = ""
        var rest = template[...]
        while let ifRange = rest.range(of: "{if ") {
            output += rest[..<ifRange.lowerBound]
            guard let openEnd = rest[ifRange.upperBound...].firstIndex(of: "}") else {
                output += rest[ifRange.lowerBound...]
                return output
            }
            let condition = rest[ifRange.upperBound..<openEnd]
                .trimmingCharacters(in: .whitespaces)
            let bodyStart = rest.index(after: openEnd)
            guard let endRange = rest.range(of: "{/if}", range: bodyStart..<rest.endIndex) else {
                output += rest[ifRange.lowerBound...]
                return output
            }
            let body = rest[bodyStart..<endRange.lowerBound]
            let elseRange = body.range(of: "{else}")
            let trueText = rest[bodyStart..<(elseRange?.lowerBound ?? endRange.lowerBound)]
            let falseText = elseRange.map {
                rest[$0.upperBound..<endRange.lowerBound]
            } ?? ""
            let chosen = matches(condition: condition, language: language) ? trueText : falseText
            output += resolveConditionals(in: String(chosen), language: language)
            rest = rest[endRange.upperBound...]
        }
        output += rest
        return output
    }

    private static func matches(condition: String, language: Language?) -> Bool {
        let parts = condition.components(separatedBy: "==")
        guard parts.count == 2,
              parts[0].trimmingCharacters(in: .whitespaces).lowercased() == "language",
              let language else { return false }
        let expected = parts[1].trimmingCharacters(in: .whitespaces).lowercased()
        return expected == language.name.lowercased() || expected == language.code.lowercased()
    }
}
