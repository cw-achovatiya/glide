import Foundation

/// A spoken or typed answer to the "Do it / Don't" card. Only whole, plain answers count:
/// "yes but change the subject" is new direction, not an approval.
enum ConfirmReply: Equatable {
    case yes, no

    private static let yeses: Set<String> = [
        "yes", "yeah", "yep", "yes please", "yes do it", "do it", "go ahead", "yes go ahead", "ok", "okay", "sure",
        "confirm", "confirmed", "approve", "send it", "yes send it", "yes send", "yes please do", "please do",
        "haan", "ha", "haan karo", "kar do", "haan kar do",
        "हाँ", "हां", "हाँ करो", "कर दो",
    ]
    private static let nos: Set<String> = [
        "no", "nope", "no thanks", "dont", "dont do it", "no dont", "no dont do it", "not now", "no not now",
        "dont send", "dont send it", "skip", "skip it", "cancel", "stop", "nahi", "nahin", "mat karo",
        "नहीं", "मत करो",
    ]

    init?(_ text: String, language: String = Prefs.language) {
        let kept = text.lowercased().unicodeScalars.filter {
            $0.properties.isAlphabetic || $0.properties.generalCategory == .nonspacingMark || $0.properties.isWhitespace
        }
        let words = String(String.UnicodeScalarView(kept)).split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let own = SpokenWords.of(language)
        if Self.nos.contains(words) || own?.no.contains(words) == true || own?.stop.contains(words) == true {
            self = .no
        } else if Self.yeses.contains(words) || own?.yes.contains(words) == true {
            self = .yes
        } else {
            return nil
        }
    }
}

/// Whole answers in languages besides English and Hindi, which are always understood. Only the language chosen in
/// Settings counts, so a word cannot approve something because it means yes in another one. Written as `ConfirmReply`
/// compares them: lower case and without punctuation.
struct SpokenWords {
    let yes: Set<String>
    let no: Set<String>
    let stop: Set<String>

    private init(yes: String, no: String, stop: String) {
        func phrases(_ list: String) -> Set<String> { Set(list.components(separatedBy: ", ")) }
        self.yes = phrases(yes)
        self.no = phrases(no)
        self.stop = phrases(stop)
    }

    /// `language` as in `Prefs.language`, e.g. "es-MX".
    static func of(_ language: String) -> SpokenWords? {
        table[String(language.prefix { $0 != "-" && $0 != "_" }).lowercased()]
    }

    /// `phrase` is only a stop word: lower case, without punctuation.
    static func isStop(_ phrase: String, language: String = Prefs.language) -> Bool {
        of(language)?.stop.contains(phrase) == true
    }

    private static let table: [String: SpokenWords] = [
        "es": SpokenWords(yes: "sí, si, sí por favor, hazlo, sí hazlo, adelante, vale, de acuerdo, confirmo, envíalo, sí envíalo",
                          no: "ahora no, no gracias, no lo hagas, no lo envíes",
                          stop: "para, para ya, detente, basta, alto, cancela, cancelar"),
        "fr": SpokenWords(yes: "oui, oui sil te plaît, daccord, vasy, vas y, fais le, faisle, je confirme, envoie le, envoiele",
                          no: "non, non merci, pas maintenant, ne le fais pas, ne lenvoie pas",
                          stop: "arrête, arrêtez, arrête toi, arrêtetoi, ça suffit, annule, annuler"),
        "de": SpokenWords(yes: "ja, ja bitte, mach es, mach das, ja mach das, in ordnung, einverstanden, sende es, ja sende es",
                          no: "nein, nein danke, nicht jetzt, jetzt nicht, lass es, mach das nicht, nicht senden",
                          stop: "stopp, halt, hör auf, anhalten, abbrechen"),
        "it": SpokenWords(yes: "sì, si, sì grazie, fallo, sì fallo, va bene, daccordo, procedi, confermo, invialo",
                          no: "no grazie, non ora, non farlo, non inviarlo",
                          stop: "fermati, ferma, basta, annulla"),
        "pt": SpokenWords(yes: "sim, sim por favor, pode fazer, pode enviar, faça isso, vai em frente, está bem, tá bom, confirmo",
                          no: "não, não obrigado, não obrigada, agora não, não faça isso, não envie",
                          stop: "pare, para, parar, chega, cancela, cancelar"),
        "ru": SpokenWords(yes: "да, да пожалуйста, хорошо, ладно, давай, сделай, подтверждаю, отправь",
                          no: "нет, нет спасибо, не надо, не сейчас, не делай, не отправляй",
                          stop: "стоп, остановись, остановить, хватит, прекрати, отмена, отмени"),
        "zh": SpokenWords(yes: "是, 是的, 好, 好的, 可以, 行, 确认, 確認, 确定, 確定",
                          no: "不, 不是, 不要, 不行, 不用, 先不要, 别, 別",
                          stop: "停, 停止, 停下, 停一下, 取消"),
        "ja": SpokenWords(yes: "はい, はいお願いします, お願いします, うん, いいよ, いいですよ, 実行して, やって",
                          no: "いいえ, いや, だめ, ダメ, しないで, 今はいい, 今はやめて",
                          stop: "止めて, とめて, 止まって, やめて, ストップ, 停止, 中止, キャンセル"),
        "ko": SpokenWords(yes: "네, 예, 응, 그래, 좋아, 좋아요, 해줘, 해 줘, 네 해주세요, 네 해 주세요, 확인",
                          no: "아니, 아니요, 아니오, 지금은 아니야, 하지마, 하지 마, 하지 마세요",
                          stop: "멈춰, 그만, 그만해, 중지, 정지, 스톱, 취소"),
        "ar": SpokenWords(yes: "نعم, أجل, ايوه, أيوه, موافق, حسنا, حسنًا, تمام, افعل ذلك, أرسلها",
                          no: "لا, لا شكرا, لا شكرًا, ليس الآن, لا تفعل, لا ترسلها",
                          stop: "توقف, قف, كفى, إلغاء, الغاء"),
    ]
}
