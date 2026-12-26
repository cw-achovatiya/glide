import Foundation

/// Takes keys, tokens and passwords out of text bound for a log, the saved activity or an error message.
enum Redact {
    /// "ANTHROPIC_API_KEY", "accessToken" and "PGPASSWORD" count, "tokens" does not.
    private static let name = #"(?:(?<![a-z0-9])(?:(?:api|access|secret|auth|refresh|session|client)[ _-]?(?:key|token|secret)|secret|token|pwd)|password|passwd|passphrase)"#

    /// Every repeat is bounded: the text comes from other programs.
    private static let rules: [(regex: NSRegularExpression?, template: String)] = [
        (#"-----BEGIN [A-Z ]{0,30}PRIVATE KEY-----[\s\S]{0,8000}?-----END [A-Z ]{0,30}PRIVATE KEY-----"#, "[key]"),
        (#"\b(?:sk-|sk_live_|sk_test_|rk_live_|glpat-|ya29\.)[\w-]{16,300}"#, "[key]"),
        // The exact length: "npm_config_…" and "npm_package_…" are ordinary names.
        (#"\bnpm_[A-Za-z0-9]{36}\b"#, "[key]"),
        (#"\bAIza[\w-]{30,60}"#, "[key]"),
        (#"\b(?:AKIA|ASIA)[0-9A-Z]{16}\b"#, "[key]"),
        (#"\b(?:ABSK|bedrock-api-key-)[\w+/=-]{20,4000}"#, "[key]"),
        (#"\b(?:gh[pousr]_|github_pat_|xox[abeoprs]-)[\w-]{16,300}"#, "[key]"),
        (#"\beyJ[\w-]{5,4000}\.[\w-]{5,4000}(?:\.[\w-]{0,4000})?"#, "[key]"),
        (#"(\bauthorization["']?\s{0,3}[:=]\s{0,3}["']?(?:(?:basic|bearer|token)\s{1,3})?)[^\s"',;]{4,4000}"#, "$1[key]"),
        (#"(\b(?:bearer|basic)\s{1,3})(?=\S{0,300}\d)[\w.~+/=-]{12,4000}"#, "$1[key]"),
        (#"([a-z][a-z0-9+.-]{1,20}://)[^\s/@:]{1,200}:[^\s/@]{1,400}@"#, "$1[key]@"),
        // After "=" or in quotes it is a value. After ":" or "is" it can be an ordinary word ("The password is wrong"),
        // so there it needs a digit.
        // A quoted value runs to its closing quote, spaces included.
        ("(" + name + #"["']?\s{0,2}[:=]\s{0,2})(["'])(?:(?!\2).){4,4000}\2"#, "$1$2[key]$2"),
        ("(" + name + #"["']?\s{0,2}(?:=\s{0,2}["']?|:\s{0,2}["']))[^\s"',;&]{4,4000}"#, "$1[key]"),
        (#"(--(?:password|passwd|token|secret|api-key)\s{1,3})(["'])(?:(?!\2).){4,4000}\2"#, "$1$2[key]$2"),
        (#"(--(?:password|passwd|token|secret|api-key)\s{1,3})[^\s"'-][^\s"']{3,4000}"#, "$1[key]"),
        (#"(\bkey=)[^\s"',;&]{8,4000}"#, "$1[key]"),
        ("(" + name + #"(?:\s{0,2}:\s{0,2}|\s(?:is|as)\s))(?=\S{0,300}\d)[^\s"',;&]{4,4000}"#, "$1[key]"),
    ].map { (TypedRules.compiled($0.0, options: [.caseInsensitive]), $0.1) }

    /// `typed`: text Glide was told to type, which can be a password the user gave it. Very short pieces are left,
    /// or ordinary words would lose their letters.
    static func clean(_ text: String, typed: [String] = []) -> String {
        var out = text
        for piece in Set(typed).sorted(by: { $0.count > $1.count }) where piece.count >= 4 {
            out = out.replacingOccurrences(of: piece, with: "[typed \(piece.count) characters]")
        }
        for (regex, template) in rules {
            guard let regex else { continue }
            out = regex.stringByReplacingMatches(in: out, range: NSRange(out.startIndex..., in: out), withTemplate: template)
        }
        return out
    }
}
