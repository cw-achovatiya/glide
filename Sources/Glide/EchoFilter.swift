import Foundation

/// Tells Glide's own voice, picked up by the microphone, apart from the user talking.
enum EchoFilter {
    /// Lowercased words of letters and digits only, so punctuation and recogniser casing don't matter.
    /// Hindi spoken from Devanagari is compared in Roman letters, as the recogniser writes it.
    static func words(_ text: String) -> [String] {
        let latin = TextPolish.hasDevanagari(text) ? romanized(text) : text
        return latin.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// Like `TextPolish.romanizeLocally`, but without the final "a" transliteration adds and nobody says
    /// ("मेल" is "mel", not "mela"). It must go before the accents do, or "kyā" would lose its "a" too.
    private static func romanized(_ text: String) -> String {
        let latin = text.applyingTransform(.toLatin, reverse: false) ?? text
        let spoken = latin.replacingOccurrences(of: #"(?<=[^\saeiouāēīōū])a\b"#, with: "", options: .regularExpression)
        return spoken.applyingTransform(.stripDiacritics, reverse: false) ?? spoken
    }

    /// True when most of what was heard (70% of its words, in order) is something Glide just said.
    static func isEcho(_ heard: String, spoken: String) -> Bool {
        isEcho(words(heard), spoken: words(spoken))
    }

    static func isEcho(_ heard: [String], spoken: [String]) -> Bool {
        // A short reply ("send it", "yes please") can share words with anything Glide said; never drop one.
        guard heard.count >= 3, !spoken.isEmpty else { return false }
        // Longest common subsequence of words: the recogniser drops and garbles some of them.
        var row = [Int](repeating: 0, count: spoken.count + 1)
        for word in heard {
            var diagonal = 0
            for j in 1...spoken.count {
                let above = row[j]
                row[j] = word == spoken[j - 1] ? diagonal + 1 : max(row[j], row[j - 1])
                diagonal = above
            }
        }
        return Double(row[spoken.count]) >= Double(heard.count) * 0.7
    }
}
