/// A spoken or typed answer to the "Do it / Don't" card. Only whole, plain answers count:
/// "yes but change the subject" is new direction, not an approval.
enum ConfirmReply: Equatable {
    case yes, no

    private static let yeses: Set<String> = [
        "yes", "yeah", "yep", "yes please", "yes do it", "do it", "go ahead", "yes go ahead", "ok", "okay", "sure",
        "confirm", "confirmed", "approve", "send it", "yes send it", "haan", "ha", "haan karo", "kar do", "haan kar do",
        "हाँ", "हां", "हाँ करो", "कर दो",
    ]
    private static let nos: Set<String> = [
        "no", "nope", "no thanks", "dont", "dont do it", "no dont", "cancel", "stop", "nahi", "nahin", "mat karo",
        "नहीं", "मत करो",
    ]

    init?(_ text: String) {
        let kept = text.lowercased().unicodeScalars.filter {
            $0.properties.isAlphabetic || $0.properties.generalCategory == .nonspacingMark || $0.properties.isWhitespace
        }
        let words = String(String.UnicodeScalarView(kept)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if Self.yeses.contains(words) { self = .yes } else if Self.nos.contains(words) { self = .no } else { return nil }
    }
}
