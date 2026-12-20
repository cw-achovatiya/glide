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

    /// The words heard after a stretch of Glide's own voice. The heard words are followed through `spoken` in
    /// order, allowing one dropped or garbled word at a time; two in a row that are not Glide's end the stretch.
    /// Everything comes back when what was heard does not start with Glide's words.
    static func afterEcho(_ heard: [String], spoken: [String]) -> [String] {
        // The first or second word heard may be where the microphone joined Glide's sentence.
        guard let start = heard.prefix(2).firstIndex(where: spoken.contains), let first = spoken.firstIndex(of: heard[start])
        else { return heard }
        var next = first + 1, lastEcho = start, misses = 0
        for i in heard.indices.dropFirst(start + 1) {
            if let found = spoken[min(next, spoken.count)..<min(next + 2, spoken.count)].firstIndex(of: heard[i]) {
                next = found + 1
                lastEcho = i
                misses = 0
            } else {
                misses += 1
                if misses == 2 { break }
                // Most likely a garbled word standing in for Glide's.
                next += 1
            }
        }
        return Array(heard[(lastEcho + 1)...])
    }
}
