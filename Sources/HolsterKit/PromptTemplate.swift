import Foundation

public enum PromptTemplate {
    /// Fills {selection} and {clipboard}. Unknown placeholders are left as-is
    /// so prompt text about placeholders survives untouched.
    public static func render(_ template: String, selection: String, clipboard: String? = nil) -> String {
        var result = template.replacingOccurrences(of: "{selection}", with: selection)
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
}
