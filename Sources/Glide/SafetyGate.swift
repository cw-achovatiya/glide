import AppKit
import ApplicationServices
import Carbon.HIToolbox

enum Risk: String {
    case send = "send this"
    case post = "post this"
    case pay = "pay or place this order"
    case delete = "delete this"

    /// The question's first words, such as "Send this".
    var asked: String { rawValue.prefix(1).uppercased() + rawValue.dropFirst() }

    /// Words in the model's confirm summary that name this kind of step.
    var words: Set<String> {
        switch self {
        case .send: ["send", "sends", "sending", "sent", "enviar", "envoyer", "senden", "inviare", "bhejo", "भेजें", "发送", "發送", "送信", "보내기", "إرسال", "отправить",
                     "verzenden", "versturen", "wyślij", "wysłać", "gönder", "kirim", "gửi", "skicka"]
        case .post: ["post", "posts", "posting", "posted", "publish", "tweet", "publicar", "publier", "veröffentlichen", "pubblicare", "发布", "發佈", "投稿", "게시", "نشر", "опубликовать",
                     "publiceren", "opublikuj", "opublikować", "yayınla", "publikasikan", "đăng", "publicera"]
        case .pay: ["pay", "order", "buy", "purchase"]
        case .delete: ["delete", "deleting", "deleted", "erase", "remove", "trash", "empty", "discard", "uninstall",
                       "eliminar", "borrar", "supprimer", "löschen", "excluir", "apagar", "eliminare", "hatao", "हटाएं", "删除", "刪除", "削除", "삭제", "حذف", "удалить"]
        }
    }
}

/// Where a control is, for the ring drawn while the user is asked about it. All are equal on purpose: a control that
/// moved a little while the user was reading is still the one they said yes to.
struct ControlFrame: Equatable {
    var rect: CGRect?
    static func == (a: ControlFrame, b: ControlFrame) -> Bool { true }
}

/// What an action is about to land on: the control under a click, or the focused one for a key.
struct ActionTarget: Equatable {
    var app = ""
    var role = ""
    var subrole = ""
    var names: [String] = []
    /// For a drag: the window under the drop point (its CGWindowList number), and where the drag starts.
    var window: Int?
    var dragStart: DragStart?
    /// For Return: the button the focused window presses for it, whatever has the focus.
    var defaultButton = ""
    /// What the dialog around the button says, read only for a button such as OK whose own name says nothing.
    var dialog = ""
    /// A browser's own text field, not one of the page: the address bar in any language. Read only when an address is typed.
    var outsidePage = false
    /// A menu item whose shortcut is ⌘V, whatever its name is in the user's language.
    var pastes = false
    /// Global screen points, read only when the step is risky.
    var frame = ControlFrame()

    var isPassword: Bool { role == "AXSecureTextField" || subrole == "AXSecureTextField" }
}

struct DragStart: Equatable {
    var app = ""
    /// The element under the start point.
    var role = ""
    var window: Int?
    /// The start window's bounds and the start point, in global screen points.
    var frame = CGRect.null
    var point = CGPoint.zero
}

enum RiskRules {
    private static let buttons: Set<String> = ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton"]
    private static let chatApps: Set<String> = [
        "com.apple.MobileSMS", "net.whatsapp.WhatsApp", "com.tinyspeck.slackmacgap", "ru.keepcoder.Telegram",
        "com.hnc.Discord", "com.microsoft.teams2", "com.microsoft.teams", "org.whispersystems.signal-desktop",
        "com.tencent.xinWeChat", "jp.naver.line.mac", "com.facebook.archon", "us.zoom.xos", "im.riot.app",
        "com.viber.osx", "com.skype.skype",
    ]
    private static let terminals: Set<String> = [
        "com.apple.Terminal", "com.googlecode.iterm2", "com.mitchellh.ghostty", "dev.warp.Warp-Stable",
        "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.anthropic.claudefordesktop",
    ]

    static let labels = patterns(few: ".*", more: ".*", orButton: (pay: "|donate( now)?|withdraw( funds| money)?|start (my |your )?free trial", delete: #"|uninstall\b.{0,30}"#))
    /// A long link is more likely a headline ("Pay attention to these five signs") than something it does, and
    /// a "Donate" link only opens a page.
    static let linkLabels = patterns(few: ".{0,25}", more: ".{0,40}", orButton: (pay: "", delete: "|uninstall"))

    private static func patterns(few: String, more: String, orButton: (pay: String, delete: String)) -> [(Risk, String)] {
        [
            // A price or count may follow the phrase after a separator ("Place order · $12.99"); a plain word may not ("Purchase history").
            (.pay, #"^(pay\b\#(few)|(place (your )?(order|bid)|buy now|order now|complete (purchase|order|payment)|confirm (and pay|payment|order|purchase)|submit (order|payment)|purchase|transfer (money|funds)|sign and pay\#(orButton.pay))(\s*[·•|:(\[$€£₹¥–—-]\#(more))?)$"#),
            // "Send to Back" and "Send Backward" order shapes in a drawing.
            (.send, #"^(send\b(?! (to back|to the back|backwards?)$)\#(few)|schedule send)$"#),
            (.post, #"^(post|publish|tweet|repost)( now| all| reply| comment)?$"#),
            (.delete, #"^((delete|erase)\b\#(more)|empty (the )?(trash|bin)|.{0,30}permanently.{0,30}|move to (the )?(trash|bin)|don't save|"#
                + #"discard( changes| draft)?|cancel (my |your )?(subscription|membership|order)\#(orButton.delete))$"#),
        ] + foreign + foreignMore
    }

    /// Whole labels only: these languages have no word breaks to rely on, or use the same word inside ordinary ones.
    /// Words that also mean "clear", "submit an order form" or "remove from a list" are left out where a clearer one exists.
    /// A price or count ("Pagar 20 €") and a shortcut hint ("Enviar (⌘Enter)") may follow.
    private static let foreign: [(Risk, String)] = [
        (.pay, "pagar( ahora| agora)?|comprar (ahora|agora)|realizar pedido|fazer pedido|confirmar (el )?(pago|pagamento|pedido)|"
            + "payer( maintenant)?|acheter maintenant|passer (la )?commande|(valider|confirmer) (le )?paiement|"
            + "bezahlen|jetzt (be)?zahlen|jetzt (kaufen|bestellen)|(kosten|zahlungs)pflichtig bestellen|zahlung bestätigen|"
            + "paga( ora| adesso)?|acquista ora|effettua (l')?ordine|conferma (il )?(pagamento|ordine)|"
            + "(अभी )?भुगतान करें|अभी खरीदें|ऑर्डर दें|bhugtan kar(ein|en|o)|"
            + "(立即|确认|確認)?(支付|付款)|立即(购买|購買)|提交(订单|訂單)|支払う|今すぐ(支払う|購入|買う)|支払いを確定(する)?|購入する|注文を確定(する)?|"
            + "결제(하기)?|지금 (결제|구매)|구매하기|주문하기|ادفع( الآن)?|دفع|اشتر الآن|تأكيد (الدفع|الطلب)|"
            + "оплатить( сейчас)?|купить сейчас|подтвердить (оплату|заказ)"),
        (.send, "enviar( ahora| agora| mensaje| mensagem| correo| e-?mail)?|envoyer( maintenant| le message)?|((jetzt|nachricht) )?senden|"
            + "invia( ora| messaggio)?|(संदेश )?भेज(ें|ो)|bhej(o|ein|en)|(发送|發送|傳送)(消息|訊息)?|(今すぐ)?送信(する)?|((메시지|지금) )?보내기|전송|"
            + "أرسل|إرسال( الآن)?|отправить( сейчас| сообщение)?"),
        (.post, "publicar( ahora| agora)?|tuitear|tweetar|postar|publier( maintenant)?|tweeter|posten|(beitrag )?veröffentlichen|twittern|"
            + "pubblica( ora)?|twitta|(पोस्ट|प्रकाशित|ट्वीट) करें|发布|發佈|發布|发表|發表|发帖|投稿(する)?|(ポスト|ツイート|公開)する|"
            + "게시(하기)?|트윗하기|نشر|انشر|опубликовать( сейчас)?|твитнуть"),
        (.delete, "(eliminar|borrar)( definitivamente| para siempre| todo| mensaje| correo)|eliminar|(vaciar|mover a) (la )?papelera|no guardar|"
            + "supprimer( définitivement)?|vider la corbeille|(placer|mettre|déplacer) (dans|vers) la corbeille|ne pas enregistrer|"
            + "(endgültig )?löschen|papierkorb (ent)?leeren|in den papierkorb( legen| verschieben)?|nicht (sichern|speichern)|"
            + "(excluir|apagar)( permanentemente| para sempre| tudo)?|esvaziar (a )?lixeira|mover para (a lixeira|lixeira|o lixo)|não (salvar|guardar)|"
            + "elimina( definitivamente)?|svuota (il )?cestino|sposta nel cestino|non salvare|"
            + "हटाएं|हटाएँ|मिटाएं|मिटाएँ|डिलीट करें|hatao|hata do|"
            + "(永久|彻底|徹底)?(删除|刪除)|清空(废纸篓|回收站|垃圾桶)|移[到至](废纸篓|回收站|垃圾桶)|不(存储|保存|儲存)|"
            + "(完全に)?削除(する)?|ゴミ箱(を空にする|に入れる|に移動)|保存しない|(영구 )?삭제(하기)?|휴지통 비우기|휴지통으로 이동|저장 안 함|"
            + "حذف( نهائي[ًا]{0,2})?|إفراغ سلة المهملات|نقل إلى سلة المهملات|عدم الحفظ|"
            + "удалить( навсегда| всё| все)?|очистить корзину|переместить в корзину|не сохранять"),
    ].map { ($0, wholeLabel($1)) }

    private static func wholeLabel(_ words: String) -> String { #"^(\#(words))(\P{L}{0,3}R?\P{L}{0,3}\d\P{L}{0,20})?( ?\(.{1,20}\))?$"# }

    /// Dutch, Polish, Turkish, Indonesian, Vietnamese and Swedish, one line each.
    private static let foreignMore: [(Risk, String)] = [
        (.pay, wholeLabel("""
            (nu )?betalen|nu (kopen|bestellen)|bestelling plaatsen|\
            zapłać( teraz)?|kup teraz|złóż zamówienie|(zamawiam|kupuję) i płacę|\
            (şimdi )?öde|ödeme yap|(şimdi )?satın al|siparişi (ver|onayla)|ödemeyi onayla|\
            bayar( sekarang)?|beli sekarang|buat pesanan|\
            thanh toán ngay|mua ngay|đặt hàng|xác nhận thanh toán|\
            betala( nu)?|köp nu|slutför köp
            """)),
        (.send, wholeLabel("""
            verzend(en)?|versturen|verstuur|\
            wyślij( teraz| wiadomość)?|\
            ((şimdi|mesaj|mesajı) )?gönder|\
            kirim( sekarang| pesan)?|\
            gửi( ngay| tin nhắn)?|\
            skicka( nu| meddelande)?
            """)),
        (.post, wholeLabel("""
            publiceren|bericht plaatsen|\
            opublikuj|\
            yayınla|\
            publikasikan|terbitkan|\
            đăng( bài)?|\
            publicera
            """)),
        (.delete, wholeLabel("""
            (definitief )?verwijder(en)?|prullenmand legen|(verplaats )?naar prullenmand|niet (bewaren|opslaan)|\
            usuń( trwale| na zawsze)?|opróżnij kosz|przenieś do kosza|nie (zachowuj|zapisuj)|\
            (kalıcı olarak )?sil|çöp sepetini boşalt|çöp sepetine taşı|kaydetme|\
            hapus( permanen| selamanya)?|kosongkan tong sampah|pindahkan ke tong sampah|jangan simpan|\
            (xóa|xoá)( vĩnh viễn)?|dọn sạch thùng rác|chuyển vào thùng rác|không lưu|\
            radera( permanent)?|töm papperskorgen|flytta till papperskorgen|spara inte
            """)),
    ]

    /// Buttons that say yes to whatever the dialog around them asks.
    static func isAnswer(_ label: String) -> Bool {
        matches(clean(label), "^(ok|okay|yes(,.{1,30})?|continue|confirm|proceed|remove|got it)$") || matches(clean(label), foreignAnswer)
    }

    private static let foreignAnswer = """
        ^(sí|aceptar|continuar|confirmar|quitar|oui|accepter|continuer|confirmer|retirer|\
        ja|weiter|fortfahren|bestätigen|entfernen|sì|si|accetta|continua|conferma|rimuovi|sim|aceitar|prosseguir|remover|\
        हाँ|हां|जारी रखें|पुष्टि करें|ठीक( है)?|是的?|好的?|确[定认]|確[定認]|继续|繼續|移除|はい|続ける|続行|了解|예|네|확인|계속|제거|\
        نعم|موافق|متابعة|استمرار|تأكيد|حسن[ًا]{1,2}|إزالة|да|ок|хорошо|продолжить|подтвердить|убрать|\
        doorgaan|akkoord|bevestig(en)?|tak|kontynuuj|potwierdź|dalej|evet|tamam|devam( et)?|onayla|kaldır|\
        ya|oke|lanjutkan|konfirmasi|có|đồng ý|tiếp tục|xác nhận|fortsätt|bekräfta)([,،、，].{1,30})?$
        """

    /// Asked only about `isAnswer` buttons. A settings sheet can mention deleting in passing, so a word alone is not enough.
    private static let dialogs: [(Risk, String)] = [
        (.delete, #"^(delete|erase|discard)\b|\b(delete|erase|discard)\b[^?]{0,120}\?|\bpermanently\b|\b(can't|cannot|can not) be undone\b|\bcan't undo\b|\bwill be (deleted|erased)\b"#),
        (.pay, #"\b(pay|purchase|buy)\b[^?]{0,120}\?|\bplace (the|your|this|my) order\b|\byou('ll| will) be charged\b|\bconfirm (your |the )?(payment|purchase)\b"#),
        (.send, #"\bsend\b[^?]{0,120}\?"#),
        (.post, #"\b(publish|tweet)\b[^?]{0,120}\?"#),
    ] + foreignDialogs

    /// The verb and the question that follows it. Chinese, Japanese and Korean have no word breaks, and may end a question without a mark.
    private static func question(_ words: String, joined: String) -> String {
        #"(\b(\#(words))\b|\#(joined))[^?？؟]{0,120}([?？؟]|吗|嗎|すか|습니까|까요)"#
    }

    /// The same questions in the languages of `foreign`.
    private static let foreignDialogs: [(Risk, String)] = [
        (.delete, question("""
            eliminar|borrar|descartar|supprimer|effacer|löschen|verwerfen|eliminare|cancellare|excluir|apagar|удалить|стереть|\
            verwijderen|usunąć|sil(mek|insin)|hapus|menghapus|xóa|xoá|radera
            """, joined: "删除|刪除|抹掉|清空|削除|消去|삭제|지우|حذف|हटा|मिटा|डिलीट")),
        (.delete, """
            no se puede deshacer|permanentemente|irréversible|définitivement|ne (peut|pourra) pas être annulée?|\
            endgültig|unwiderruflich|nicht (rückgängig gemacht|widerrufen) werden|definitivamente|non può essere annullat|irreversibil|\
            não (pode|poderá) ser desfeit|безвозвратно|(нельзя|невозможно) отменить|необратим|\
            永久(删除|刪除)|无法(撤销|恢复|还原)|無法(復原|還原)|不[可能](撤销|恢复)|元に戻(せません|すことはできません)|取り消せません|完全に削除|\
            되돌릴 수 없|취소할 수 없|영구적으로|لا يمكن التراجع|بشكل دائم|نهائي[ًا]{1,2}|पूर्ववत नहीं|स्थायी रूप से|\
            ongedaan (worden )?(gemaakt|maken)|nie można cofnąć|nieodwracaln|geri alınamaz|kalıcı olarak|(dapat|bisa) diurungkan|secara permanen|\
            không thể hoàn tác|vĩnh viễn|(kan|går) inte (att )?ångra
            """),
        (.delete, #"""
            \b(se eliminarán?|serán? eliminad|(sera|seront) supprimé|(verrà|verranno) eliminat|(será|serão) excluíd|будет удал[её]н|будут удалены)|\#
            \b(wird|werden)\b.{0,80}\bgelöscht|将被删除|將被刪除|削除されます|삭제됩니다|سيتم حذف|हटा दिया जाएगा|\#
            (wordt|worden) verwijderd|zostan(ie|ą) usunięt|silinecek|akan dihapus|sẽ bị (xóa|xoá)|kommer att raderas
            """#),
        (.pay, question("""
            pagar|comprar|payer|acheter|bezahlen|kaufen|pagare|acquistare|оплатить|купить|betalen|kopen|zapłacić|kupić|\
            öde(mek|nsin)|satın al(mak|ınsın)|bayar|membayar|membeli|thanh toán|mua|betala|köpa
            """, joined: "支付|付款|购买|購買|購入|支払|결제|구매|الدفع|شراء|भुगतान|खरीद")),
        (.pay, """
            se (te|le) cobrará|vous serez (débité|facturé)|abgebucht|in rechnung gestellt|(verrà|verranno) addebitat|será cobrad|\
            (будет|будут) списан|将(向[您你])?收取|請求されます|청구됩니다
            """),
        (.send, question("enviar|envoyer|senden|schicken|inviare|отправить|verzenden|versturen|wysłać|gönder(mek|ilsin)|kirim|mengirim|gửi|skicka",
                         joined: "发送|發送|傳送|送信|보내|전송|إرسال|भेज")),
        (.post, question("publicar|publier|veröffentlichen|posten|pubblicare|опубликовать|publiceren|opublikować|yayınla(mak|nsın)|publikasikan|đăng bài|publicera",
                         joined: "发布|發佈|發布|发表|發表|投稿|公開|게시|نشر|प्रकाशित")),
    ]

    private static func risk(ofButton label: String, link: Bool = false, in dialog: String) -> Risk? {
        if let risk = risk(ofLabel: label, link: link) { return risk }
        guard !dialog.isEmpty, isAnswer(label) else { return nil }
        let text = clean(dialog)
        return dialogs.first { matches(text, $0.1) }?.0
    }

    /// The names browsers give the address bar in English. In other languages it is known by its place, `outsidePage`.
    private static let addressBar = #"address and search bar|smart search field|enter address|^(address|url|location)( bar)?$"#

    static func isAddressBar(_ target: ActionTarget?) -> Bool {
        guard let target, TabbedApps.hasTabs(target.app) else { return false }
        return target.outsidePage || target.names.contains { matches($0, addressBar) }
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        // As NSString: a match that ends inside a Hindi syllable ("भेज" in "भेजो") is no Swift range, and would count as none.
        (text as NSString).range(of: pattern, options: [.regularExpression, .caseInsensitive]).location != NSNotFound
    }

    /// Web apps wrap shortcut hints in invisible direction marks and join words with no-break spaces.
    private static func clean(_ label: String) -> String {
        var scalars = String.UnicodeScalarView()
        for s in label.precomposedStringWithCanonicalMapping.unicodeScalars where s.properties.generalCategory != .format {
            scalars.append(s.properties.isWhitespace ? " " : s)
        }
        return straightApostrophes(String(scalars)).replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    private static func risk(ofLabel name: String, link: Bool = false) -> Risk? {
        let label = clean(name)
        return (link ? linkLabels : labels).first { matches(label, $0.1) }?.0
    }

    /// The window's default button as the target, when that is what makes Return risky.
    static func defaultButton(of target: ActionTarget?, causing risk: Risk) -> ActionTarget? {
        guard let target, !buttons.contains(target.role), self.risk(ofButton: target.defaultButton, in: target.dialog) == risk else { return nil }
        return ActionTarget(app: target.app, role: "AXButton", names: [target.defaultButton], dialog: target.dialog, frame: target.frame)
    }

    /// Whether the dialog's words, not the button's own, are what makes pressing it risky.
    static func dependsOnDialog(_ target: ActionTarget?) -> Bool {
        guard let target, !target.dialog.isEmpty else { return false }
        return !target.names.contains { risk(ofLabel: $0) != nil }
    }

    static func risk(of action: Action, on target: ActionTarget?) -> Risk? {
        switch action {
        case .click:
            return target.flatMap(pressing)
        case .key(let combo, _):
            guard let (code, flags) = try? Keys.parse(combo) else { return nil }
            return risk(ofKey: code, flags, on: target)
        case .type(let text):
            // Typed spaces and line breaks are real key presses, and a button that has the focus takes them.
            return text.contains(where: \.isWhitespace) ? target.flatMap(pressing) : nil
        default:
            return nil
        }
    }

    private static func pressing(_ target: ActionTarget) -> Risk? {
        guard buttons.contains(target.role) else { return nil }
        return target.names.lazy.compactMap { risk(ofButton: $0, link: target.role == "AXLink", in: target.dialog) }.first
    }

    private static let textEntry: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    private static func risk(ofKey code: CGKeyCode, _ flags: CGEventFlags, on target: ActionTarget?) -> Risk? {
        let command = flags.contains(.maskCommand)
        if code == 51 || code == 117 {
            guard command else { return nil }
            if !flags.isDisjoint(with: [.maskAlternate, .maskShift]) { return .delete }
            // In Finder it moves the selected files to the Trash; while a name is edited it only deletes text.
            guard code == 51, let target, target.app == "com.apple.finder" else { return nil }
            return textEntry.contains(target.role) ? nil : .delete
        }
        if let target, buttons.contains(target.role), code == 36 || code == 49 {
            return pressing(target)
        }
        if let target, isClaudeCode(target) { return nil }
        // Mail's ⌘⇧D, by character: the key that types D differs between layouts. Named keys above are physical.
        if command, flags.contains(.maskShift), target?.app == "com.apple.mail", code == (try? Keys.parse("cmd+d"))?.0 { return .send }
        guard code == 36 else { return nil }
        if command { return .send }
        guard !flags.contains(.maskShift), !flags.contains(.maskAlternate), let target else { return nil }
        // In a text area Return starts a new line instead of pressing the default button.
        if target.role != "AXTextArea", let risk = risk(ofButton: target.defaultButton, in: target.dialog) { return risk }
        if target.names.contains(where: { matches($0, #"\b(card number|cvc|cvv|expiry|expiration date|security code)\b"#) || matches(clean($0), foreignCard) }) { return .pay }
        if target.subrole == "AXSearchField" || target.names.contains(where: { isSearchName($0) || matches(clean($0), foreignSearch) }) { return nil }
        if chatApps.contains(target.app) { return .send }
        return target.names.contains { matches($0, #"\b(message|reply|comment|chat)\b"#) || matches(clean($0), foreignMessage) } ? .send : nil
    }

    // Field names in the languages of `foreign`. Words that also name an ordinary field (a due date, a sign-in code, news) are left out.
    private static let foreignCard = #"\b(número d[eo] (la )?(tarjeta|cartão)|numéro de (la )?carte|cryptogramme|kartennummer|kartenprüfnummer|prüfziffer|numero (della )?carta|"#
        + #"номер карты|срок действия карты|kaartnummer|numer karty|kart numarası|nomor kartu|số thẻ|kortnummer)\b|信用卡|银行卡号|卡[号號]|カード番号|카드 ?번호|رقم البطاقة|कार्ड (नंबर|संख्या)"#
    private static let foreignMessage = #"\b(mensaje|responder|comentarios?|comentar|répondre|commentaire|commenter|nachricht|antworten|kommentar|kommentieren|messaggio|rispondi|commento|commenta|"#
        + #"mensagem|comentários?|сообщени[ея]|ответить|комментари[йия]|комментировать|(een|je|uw|nieuw) bericht|beantwoorden|reageren|opmerking|wiadomość|odpowiedz|komentarz|"#
        + #"mesaj|mesajı|yanıtla|yorum|pesan|balas|komentar|tin nhắn|nhắn tin|bình luận|meddelande|svara|رد|الرد)\b|消息|訊息|回复|回覆|评论|評論|留言|メッセージ|返信|コメント|메시지|답장|댓글|رسالة|تعليق|संदेश|मैसेज|टिप्पणी"#
    /// Only where the name starts or ends as a search does, so a message box for a channel called "#suche" still asks.
    private static let foreignSearch = #"^(buscar|busca|búsqueda|rechercher?|suchen?|cerca(re)?|pesquisar?|procurar|поиск|искать|найти|zoek(en)?|szukaj|wyszukaj|ara|arama|cari|tìm( kiếm)?|sök)\b|"#
        + #"^(搜索|搜尋|搜寻|查找|検索|검색|بحث|البحث|खोजें)|(^| )(durchsuchen|suchen|검색|खोजें)$|を検索$"#

    /// "search" inside a name is not enough: "Message #job-search" and "#research" are message boxes.
    private static func isSearchName(_ name: String) -> Bool {
        // Every repeat is bounded: the name comes from the app or web page.
        matches(name, #"^search\b|\bsearch\W{0,5}(\([^)]{0,20}\)\W{0,5})?$|\bsearch (field|bar|box)\b"#)
            && !matches(name, #"#|\b(message(?! search)|reply|comment|chat(?! search))\b"#)
    }

    private static func isClaudeCode(_ target: ActionTarget) -> Bool {
        if terminals.contains(target.app) { return true }
        // A web page names its own fields, so the label only counts outside a browser.
        return !TabbedApps.hasTabs(target.app) && target.names.contains { matches($0, "claude code") }
    }

    /// Keyboards and dictation type "don’t" with a curly or modifier apostrophe.
    private static func plain(_ request: String) -> String {
        straightApostrophes(spokenText(request, limit: .max))
    }

    private static func straightApostrophes(_ text: String) -> String {
        text.replacingOccurrences(of: "[\u{2018}\u{2019}\u{02BC}\u{02B9}\u{2032}\u{00B4}\u{FF07}`]", with: "'", options: .regularExpression)
    }

    // Requests in the other languages whose buttons are known above. Only orders count as permission ("envía", not
    // "para enviar"), and any no, "before" or draft in the same request takes it back.
    private static let foreignSend = #"\b(env[ií]a(lo|la|le|les|los|las)?|envoie[sz]?|envoyez|sende|schicke?|invia(lo|la|gli|le)?|отправь(те)?)\b|发送|发给|發送|傳給|送って|送信して|보내\s?(줘|주세요)|전송해|أرسل|भेज(ो|ें| दो| दें)|"#
        + #"\b(verstuur|stuur|verzend|wyślij|gönder)\b|(?<!\b(att|để|untuk)\s)\b(kirim(kan)?|gửi|skicka)\b"#
    private static let foreignPost = #"\b(publ[ií]ca(lo|la)?|publique|publie[sz]?|veröffentliche|pubblica(lo|la)?|опубликуй(те)?)\b|发布|發佈|投稿して|게시해|انشر|पोस्ट कर|"#
        + #"\b(publiceer|opublikuj|yayınla|publikasikan|terbitkan)\b|(?<!\b(att|để)\s)\b(đăng bài|publicera)\b"#
    private static let foreignDelete = #"\b(b[oó]rra(lo|la|los|las)?|elim[ií]na(lo|la|los|las|li|le)?|supprime[sz]?|lösche|apag(a|ue)|exclu[ai]|удали(те)?|hatao|hata do)\b|删除|刪除|削除して|삭제해|지워|احذف|हटाओ|हटा दो|डिलीट कर|"#
        + #"\b(verwijder|usuń)\b|\bsil[.!\s]*$|(?<!\b(att|để|untuk)\s)\b(hapus(kan)?|xóa|xoá|radera)\b"#
    private static let foreignSending = #"\b(env[ií](ar|es|en|e|a|o)(lo|la|le|les|los|las)?|mand(ar|es|e|a)(lo|la|le|les)?|envo(yer|yez|ie|ies)|(ab|ge)?send(e|en|est|et)|(ge)?schick(e|en|t|st)?|invi(a|are|arlo|arla)|"#
        + #"publi(car|que|ques|er|ez|e|es)|post(ar|en)|pubblic(a|are|arlo)|veröffentlich\w{0,3})\b|отправ|посыла|публику|[发發送寄]|投稿|보내|전송|게시|رسل|إرسال|نشر|भेज|पोस्ट|"#
        + #"\b(verstu(ur|ren|urd)|stu(ur|ren)|verzend(en)?|publice(er|ren)|wyśl\w*|wysyła\w*|o?publikuj\w*|gönder\w*|yayınla\w*|(me?ng|di)?kirim(kan)?|publikasikan|terbitkan|gửi|đăng bài|skicka\w?|publicera)\b"#
    private static let foreignNo = #"\b(no|n[ãa]o|non|ne|pas|sans|sin|sem|senza|nicht|ohne|mat|nahi|не|без|لا|دون|بدون|borrador|rascunho|brouillon|entwurf|bozza|черновик\w{0,3}|antes|avant|bevor|prima|перед|قبل|مسودة)\b|\bn'|"#
        + "[不别別勿]|ない|せず|않|지\\s?마|말고|मत|नहीं|बिना|पहले|草稿|之前|前に|下書き|초안|전에|"
        + #"\b(niet|geen|zonder|nooit|eerst|voordat|nie|bez|najpierw|gönderme(den|yin)?|sakın|önce|taslak|jangan|tanpa|tidak|không|đừng|chưa|inte|utan|innan|utkast)\b"#

    /// The other ways of saying no, which only count right before the verb.
    private static let refusing = #"\b(not|cannot|can'?t|won'?t|(should|must|could|would|is|are|does|did|need|may|might)n'?t)\s+(\w+\s+){0,2}"#

    /// "mat" is Hindi for "don't" only beside a verb; otherwise it can be a name.
    private static let holdsBackSending = refusing + #"(send(ing)?|sent|post(ed|ing)?|publish(ed|ing)?|tweet(ed|ing)?)\b|"#
        + #"\b(don'?t|do\s+not|never|before (it goes|sending|posting|you)|nahi|without\s+(\w+\s+){0,3}(send|sending|post|posting|publishing|tweeting|"#
        + #"asking|checking|confirming|telling|showing|ok|okay|approval|permission)|(send|post|publish|tweet)\s+nothing)\b|"#
        + #"\bmat\s+(bhej\w*|kar\w*|do|dena|post|send)\b|\bbhej\w*\s+mat\b(?!\s+ko\b)"#

    /// A draft that is itself the thing to send: "send Raj the final draft", "send the one in my drafts". Not "I can send
    /// the draft later", nor "send me the draft".
    private static let sendsADraft =
        #"(?<!\b(i|we|can|could|may|might|will|ll|would|should|later)\s)\b(send|post|publish|tweet)\s+((?!(me|us)\b)\w+\s+)?"#
        + #"((the|my|this|that|these|those)\s+((?!(as|in|a|an|no|or|and|only|just)\b)\w+\s+)?drafts?\b|"#
        + #"(it|(the|this|that)\s+\w+)\s+(in|from)\s+(the|my)\s+drafts\b)"#

    /// The request says not to delete ("don't delete anything"). A no about something before it counts too: Glide then asks.
    private static func forbidsDeleting(_ request: String) -> Bool {
        let text = plain(request)
        if matches(text, #"\bbefore you\b|\b(delete|erase)\s+(mat|nahi)\b"#)
            || matches(text, refusing + #"(delet(e|ed|ing)|eras(e|ed|ing)|emptied|remov(e|ed|ing)|trash(ed|ing)?)\b"#)
            || matches(text, refusing + #"(empty (the )?(trash|bin)|mov(e|ing)\b.{0,60}?\bto (the )?(trash|bin))\b"#) { return true }
        guard let no = text.range(of: #"\b(don'?t|do\s+not|never|without|before|mat|nahi)\b"#, options: [.regularExpression, .caseInsensitive]) else { return false }
        return matches(String(text[no.upperBound...]),
                       #"\b(delet(e|ing)|eras(e|ing)|empty(ing)?|remov(e|ing)|trash(ing)?|asking|checking|confirming|telling|showing|ok|okay|approval|permission)\b"#)
    }

    /// Words added to a running task that may narrow it ("leave the PDFs alone", "only the old ones").
    static func limits(_ request: String) -> Bool {
        matches(plain(request), #"\b(\w+n't|dont|not|no|nothing|never|without|mat|nahi|leave|keep|skip|except|only|just|instead|wait|hold|stop|cancel|unless|until|before|first)\b"#)
            || matches(plain(request), foreignNo)
    }

    /// The request says not to send or post yet ("don't send", "draft a reply", "without sending").
    static func forbidsSending(_ request: String) -> Bool {
        let text = plain(request)
        if matches(text, holdsBackSending) || matches(text, foreignSending) && matches(text, foreignNo) { return true }
        // Any other word about a draft holds back: asking once too often is better than sending one.
        let rest = text.replacingOccurrences(of: sendsADraft, with: " ", options: [.regularExpression, .caseInsensitive])
        return matches(rest, #"\bdrafts?\b"#)
    }

    /// What the user's own words already permit, once each. Paying is never among them.
    static func granted(by request: String, askBeforeSending: Bool, forbidden: Bool? = nil) -> Set<Risk> {
        if request.hasPrefix("(heard hands-free)") { return [] }
        var allowed: Set<Risk> = []
        if matches(request, #"\b(send|bhej\w*)\b"#) { allowed.insert(.send) }
        if matches(request, #"\b(post|publish|tweet)\b"#) { allowed.insert(.post) }
        if matches(request, #"\b(delete|erase|empty (the )?(trash|bin)|move\b.{0,60}?\bto (the )?(trash|bin)|trash (it|this|that|these|those|them|the))\b"#),
           !forbidsDeleting(request) { allowed.insert(.delete) }
        for (risk, order) in [(Risk.send, foreignSend), (.post, foreignPost), (.delete, foreignDelete)]
        where matches(request, order) && !matches(plain(request), foreignNo) { allowed.insert(risk) }
        if askBeforeSending || (forbidden ?? forbidsSending(request)) { allowed.subtract([.send, .post]) }
        return allowed
    }
}

/// The one place text bound for a confirmation card is made safe to read: anything that can hide or reorder
/// what the dialog says (control, bidi, zero-width, separators, private-use, unassigned) becomes a visible marker.
enum ConfirmText {
    static func isHidden(_ s: Unicode.Scalar) -> Bool {
        switch s.properties.generalCategory {
        case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned, .surrogate: return true
        default: return false
        }
    }

    static func clean(_ text: String) -> String {
        var out = ""
        for s in text.unicodeScalars {
            if s == "\n" { out += "↵" } else if isHidden(s) { out += "‹U+" + String(format: "%04X", s.value) + "›" } else { out.unicodeScalars.append(s) }
        }
        return out
    }
}

/// Opening an address the user's own words did not contain is how a web page can steer Glide: its text reaches the model.
enum WebAddress {
    private static let fileExtensions: Set<String> = [
        "txt", "pdf", "doc", "docx", "xls", "xlsx", "ppt", "pptx", "png", "jpg", "jpeg", "gif", "heic", "md", "csv", "zip",
        "app", "key", "pages", "numbers", "mov", "mp4", "mp3", "m4a", "rtf", "json", "xml", "js", "py", "swift", "sh", "dmg", "pkg",
    ]

    /// How a person would say it: "youtube dot com" is youtube.com. Scheme and www are not part of what counts.
    static func said(_ request: String) -> String {
        var s = request.lowercased()
        for (spoken, written) in [(#"\s+dot\s+"#, "."), (#"\s+slash\s+"#, "/"), (#"\s+(dash|hyphen)\s+"#, "-"), (#"https?://"#, ""), (#"\bwww\."#, "")] {
            s = s.replacingOccurrences(of: spoken, with: written, options: .regularExpression)
        }
        return s
    }

    /// Links that only show a page or a draft in a known app and run nothing. Calls and meetings (tel, facetime,
    /// zoommtg) reach other people at once, and editor or terminal links (vscode, ssh, shortcuts) can run code, so they ask.
    private static let harmlessSchemes: Set<String> = ["x-apple.systempreferences", "mailto", "sms", "maps", "itms-apps", "macappstore"]

    private enum Kind {
        case web(host: String?, userInfo: Bool)
        case harmless
        case other
    }

    /// Nil for app names, paths and files.
    private static func kind(_ target: String) -> Kind? {
        let t = target.trimmingCharacters(in: .whitespacesAndNewlines)
        // "youtube.com:8080" reads as the scheme "youtube.com", so it asks: telling it from a dotted app scheme is not safe.
        let hasScheme = t.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*:"#, options: .regularExpression) != nil
        if !hasScheme {
            guard t.range(of: #"^(www\.)?[a-z0-9][a-z0-9-]*(\.[a-z0-9-]+)+(:\d+)?([/?#].*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil,
                  let c = URLComponents(string: "https://" + t), let host = c.host?.lowercased() else { return nil }
            let tld = host.split(separator: ".").last.map(String.init) ?? ""
            let ip = host.range(of: #"^\d{1,3}(\.\d{1,3}){3}$"#, options: .regularExpression) != nil
            // The system tool opens whatever NativeParser calls a domain as a website, so "evil.app/x" is one here too.
            let website = NativeParser.isDomain(t.lowercased()) || (tld.count >= 2 && tld.allSatisfy(\.isLetter) && !fileExtensions.contains(tld))
            guard ip || website else { return nil }
            return .web(host: host, userInfo: c.user != nil || c.password != nil)
        }
        guard let c = URLComponents(string: t), let scheme = c.scheme?.lowercased() else { return .other }
        if scheme == "file" { return nil }
        if scheme == "http" || scheme == "https" {
            // "youtube.com." is the same site as "youtube.com".
            let host = c.host.map { $0.lowercased().hasSuffix(".") ? String($0.lowercased().dropLast()) : $0.lowercased() }
            return .web(host: host, userInfo: c.user != nil || c.password != nil)
        }
        return harmlessSchemes.contains(scheme) ? .harmless : .other
    }

    private static func contains(_ said: String, host: String) -> Bool {
        let isHostChar: (Character) -> Bool = { $0.isLetter || $0.isNumber || $0 == "-" }
        var from = said.startIndex
        while let r = said.range(of: host, range: from..<said.endIndex) {
            let before = r.lowerBound == said.startIndex ? nil : said[said.index(before: r.lowerBound)]
            let after = r.upperBound == said.endIndex ? nil : said[r.upperBound]
            let afterIsMoreHost = after.map { isHostChar($0) || ($0 == "." && said[r.upperBound...].dropFirst().first.map(isHostChar) == true) } ?? false
            if !(before.map { isHostChar($0) || $0 == "." } ?? false), !afterIsMoreHost { return true }
            from = r.upperBound
        }
        return false
    }

    private static let notSiteNames: Set<String> = ["the", "my", "a", "an", "up", "me", "it", "this", "that", "new", "app", "page", "site", "website",
        // App names are not site names: "open mail" opens the Mail app, never mail.com.
        "mail", "notes", "terminal", "settings", "calendar", "photos", "messages", "music", "maps", "contacts", "reminders", "finder",
        "preview", "books", "podcasts", "news", "stocks", "home", "weather", "clock", "calculator", "facetime", "safari", "chrome",
        "slack", "zoom", "teams", "discord", "whatsapp", "telegram", "signal", "xcode", "system"]

    /// "open youtube" means youtube.com. Only the word right after an opening verb counts, so "check my mail" is not mail.com.
    private static func named(_ said: String, label: String) -> Bool {
        guard !notSiteNames.contains(label) else { return false }
        let pattern = #"\b(open|go to|visit|launch)\s+"# + NSRegularExpression.escapedPattern(for: label) + #"(?![\w.-])"#
        return said.range(of: pattern, options: .regularExpression) != nil
    }

    /// The site of a web address; nil for anything else, and for one with a user name in it, which can pose as another site.
    static func host(_ target: String) -> String? {
        guard case let .web(host, userInfo)? = kind(target), !userInfo else { return nil }
        return host
    }

    /// Typed text a browser would open rather than search for: a site, or a link of any kind ("javascript:…"). "TODO: call" is neither.
    static func opensSomething(_ text: String) -> Bool {
        host(text) != nil || text.range(of: #"^\s*[a-zA-Z][a-zA-Z0-9+.-]*:\S+\s*$"#, options: .regularExpression) != nil
    }

    /// "site:example.com shoes" looks like a link but is a search.
    static func isSearch(_ text: String) -> Bool {
        text.range(of: #"^\s*(site|define|filetype|intitle|inurl|intext|related|before|after):"#, options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// True for a web address whose host the request did not say, or a link that can run something.
    /// App names, paths and harmless links are never one. Relaxed mode skips the question for web addresses only.
    static func needsConfirmation(_ target: String, request: String, ultraFree: Bool = false) -> Bool {
        guard let kind = kind(target) else { return false }
        switch kind {
        case .harmless: return false
        case .other: return true
        case let .web(host, userInfo):
            if ultraFree { return false }
            guard let host, !userInfo else { return true }
            // Overheard hands-free speech is not the user naming an address.
            let said = request.hasPrefix("(heard hands-free)") ? "" : said(request)
            let bare = host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
            if contains(said, host: bare) || (bare == "mail.google.com" && named(said, label: "gmail")) { return false }
            let labels = bare.split(separator: ".")
            return !(labels.count == 2 && labels[1] == "com" && named(said, label: String(labels[0])))
        }
    }

    private static let programExtensions: Set<String> = ["command", "sh", "tool", "terminal", "pkg", "mpkg", "scpt", "scptd", "applescript", "workflow", "action"]

    /// A file whose opening runs something: a script, an installer, a workflow, or an app outside the system folders.
    static func runsProgram(_ target: String) -> Bool {
        var path = (target.trimmingCharacters(in: .whitespacesAndNewlines) as NSString).expandingTildeInPath
        if let url = URL(string: path), let scheme = url.scheme {
            guard scheme.lowercased() == "file" else { return false }
            path = url.path
        }
        path = (path as NSString).standardizingPath
        let ext = (path as NSString).pathExtension.lowercased()
        var isDirectory: ObjCBool = false
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
           !MacDesktop.documents.contains(ext), FileManager.default.isExecutableFile(atPath: path) { return true }
        if ext == "app" { return path.contains("/") && !path.hasPrefix("/Applications/") && !path.hasPrefix("/System/") }
        return programExtensions.contains(ext)
    }
}

/// What typing text may do. Decided from the text and the control it lands in, before any key is sent.
enum TypedRules {
    enum Verdict: Equatable {
        case allow
        case confirm(String)
        case deny(String)
    }

    static let maxInCodeApp = 2_000
    static let passwordRefusal = "Glide never types into a password field. Ask the user to type it themselves."
    /// Every repeat is bounded or possessive: the model's text reaches these, and a running match cannot be cancelled.
    static let shell = [
        #"\brm\s++(?:-\S*+\s++){0,100}?(?:-(?=[a-z]*?r)[a-z]++\b|--recursive\b)"#, #"\bsudo\b"#, #"\bmkfs\b"#,
        #"\bdd\s++(?:\S*+\s++){0,100}?(?:if|of)="#, #":\(\)\s*+\{"#,
        // rm spelled by brace expansion ({rm,-rf,~}) or by a glob (/bin/r? -rf, r[m], [r]m).
        #"\{(?:[^{}\s]{0,100}/)?rm\s*+,"#,
        #"(?<![\w.$-])(?:r(?:[?*]|\[[^\]\s]{1,10}\])|(?:[?*]|\[[^\]\s]{1,10}\])m)\S{0,10}\s++-[a-z]"#,
        // Anything piped into a shell: curl | sh, base64 -d | bash.
        #"\|\s*+(?:\S{0,100}/)?(?:ba|z)?sh\b"#,
        #"\b(?:ba|z)?sh\s++(?:-\w++\s++){0,20}?-(?=\w*?c)\w++\s.{0,400}?(?:\$\(|`)"#,
        #"\b(?:ba|z)?sh\s++<\(\s*+(?:curl|wget)\b"#,
        #"\bosascript\s++(?:\S*+\s++){0,50}?-[es]\b"#,
        #"\b(?:python[\d.]{0,10}|perl|ruby)\s++(?:\S*+\s++){0,20}?-[ce]\b.{0,400}?(?:curl|wget|os\.system|subprocess|exec|eval|__import__)"#,
        #"\bfind\s.{0,400}?\s-(?:delete\b|(?:exec|execdir|ok|okdir)\s++(?:\S{0,100}/)?(?:rm|unlink|rmdir|shred)\b)"#,
        #"\bch(?:mod|own)\s++(?:\S*+\s++){0,50}?-\w*?R"#,
        #"\bdiskutil\s+(?:erase|secureErase|zeroDisk|randomDisk|partitionDisk|reformat)"#, #"csrutil\s+disable"#,
        // An AI agent started with its own questions switched off would act on the Mac with nobody checking.
        #"\b(?:claude|codex|gemini|agy)\s.{0,200}?(?:(?<=\s)--(?:allow-)?dangerously[\w-]|(?<=\s)--yolo\b|--approval-mode[= ]\s?yolo\b|(?<=\s)--full-auto\b|(?<=\s)(?:--ask-for-approval|-a)[= ]\s?never\b|approval_policy\s?=\s?never\b|\bdanger-full-access\b|--permission-mode[= ]\s?bypassPermissions\b)"#,
    ].joined(separator: "|")
    /// Shell syntax that can hide a second command in one line: substitution, variables, pipes, chaining, redirects,
    /// brace and glob expansion and the home folder, words that run or define other text, and commands that destroy work.
    /// Plain commands after one yes pass; these ask again. Only reached for text of at most `maxInCodeApp` characters.
    /// shortcut: shell state from an approved line (a function named like a plain word) can still carry a later plain line; upgrade to exact-text approval.
    static let chaining = #"[|;&<>`${}*?\[\]~^]|(?:^|\s)!|^\s*+(?:\.|r)(?:\s|$)|\b(?:eval|exec|execdir|xargs|source|env|alias|function|unlink|fc|hash|truncate|tee|nc|ncat|netcat|socat|npx|bunx|uvx|grm|gfind|gshred)\b|-ok(?:dir)?\b|"#
        + #"\b(?:curl|wget)\b.{0,200}?(?:\s-[a-zA-Z]*[oOTd]|\s--(?:data|upload-file|output))|\b(?:node|deno|bun)\b.{0,200}?\s(?:-e|--eval)\b|\b(?:python[\d.]{0,10}|perl|ruby)\b.{0,200}?\s-[ce]\b|\bpnpm\s+dlx\b|\bpipx\s+run\b|"#
        + #"\b(?:pip3?|brew|npm|gem|cargo)\s+install\b|\b(?:ba|z)?sh\s+[^-\s]|\bosascript\s+[^-\s]|\bopen\b.{0,200}?\.(?:command|sh|app)\b|\bcp\s+/dev/null\b|\bsed\b.{0,200}?\s-(?:[a-zA-Z]*i|-in-place)|"#
        + #"\bdiskutil\s+(?:apfs\s+delete\w*|eraseVolume)\b|"#
        + #"\bgit\b.{0,200}?\b(?:reset\b.{0,200}?--hard|clean\b.{0,200}?(?:\s-[a-zA-Z]*f|--force)|push\b.{0,200}?(?:\s-[a-zA-Z]*f|--force|\s\+\S|\s:\S|--delete\b|--mirror\b|\s-d\b)|checkout\b.{0,200}?(?:\s--(?:\s|$)|\s\.(?:\s|$)|\s-f\b|--force\b)|restore\b|config\b|branch\b.{0,200}?\s-D\b|stash\s+clear\b|reflog\s+expire\b|switch\b.{0,200}?--discard-changes\b)"#
    /// Compiled once; a pattern that fails to compile treats every text as matching, so a typo cannot switch the rules off.
    private static let shellRegex = compiled(shell, options: [.caseInsensitive])
    private static let chainingRegex = compiled(chaining, options: [])

    static func compiled(_ pattern: String, options: NSRegularExpression.Options) -> NSRegularExpression? {
        do { return try NSRegularExpression(pattern: pattern, options: options) } catch {
            assertionFailure("invalid safety pattern: \(error)")
            return nil
        }
    }

    private static func matches(_ regex: NSRegularExpression?, _ text: String) -> Bool {
        guard let regex else { return true }
        return regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Terminals, editors, IDEs, automation tools, launchers and AI apps: what is typed there can run.
    /// Matched against bundle ids and app names; the short words are anchored so Descript and Vimeo are not among them.
    static let codeApps = #"(term|shell|console|iterm|warp|kitty|ghostty|alacritty|wezterm|hyper\b|tabby|script ?editor|script ?debugger|(^|\.)script|automator|vscode|vscodium|visual studio|todesktop|cursor|windsurf|exafunction|jetbrains|pycharm|python|com\.apple\.dt\.|xcode|dev\.zed|^zed$|sublime|panic\.nova|textmate|bbedit|emacs|(^|\.|mac|n)vimr?\b|android\.studio|anthropic|openai|raycast|alfred|shortcuts|workflow|keyboardmaestro|hammerspoon|bettertouchtool|jupyter|rstudio|docker)"#
    private static let extraCodeApps: Set<String> = [
        "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.anthropic.claudefordesktop",
    ]

    static func runsCode(_ bundle: String) -> Bool {
        !bundle.isEmpty && (extraCodeApps.contains(bundle) || bundle.range(of: codeApps, options: [.regularExpression, .caseInsensitive]) != nil)
    }

    /// An app as `open` is given it: a name, a path or a bundle id.
    static func namedAppRunsCode(_ name: String) -> Bool {
        runsCode(name) || InstalledApps.bundleID(of: name).map(runsCode) == true
    }

    /// Text typed here is a prompt for the model, so shell syntax and line breaks in it mean nothing.
    static let chatGPT = "com.openai.chat"

    static let maxScanned = 2_000

    /// Combining marks and variation selectors draw nothing of their own: "r\u{301}m" looks like a word the scan cannot read.
    static func isMark(_ s: Unicode.Scalar) -> Bool {
        let category = s.properties.generalCategory
        return category == .nonspacingMark || category == .enclosingMark || s.properties.isVariationSelector
    }

    static func isDangerousShell(_ text: String) -> Bool {
        // shortcut: only the first and last 2,000 code points are scanned, which keeps the bounded patterns fast; an app that
        // can run what is typed refuses more than that before this runs, so there every code point is scanned. Upgrade to linear patterns to scan it all.
        let scalars = text.unicodeScalars
        if scalars.count <= maxScanned { return scan(scalars) }
        return scan(scalars.prefix(maxScanned)) || scan(scalars.suffix(maxScanned))
    }

    private static func scan<S: Sequence<Unicode.Scalar>>(_ part: S) -> Bool {
        var scanned = String.UnicodeScalarView()
        for s in part {
            // Tabs, returns and unusual spaces separate words; turning them into nothing would glue "rm\t-rf" into "rm-rf".
            if s.properties.isWhitespace { scanned.append(" ") } else if !ConfirmText.isHidden(s), !isMark(s) { scanned.append(s) }
        }
        let visible = String(scanned)
            .replacingOccurrences(of: #"\$\{IFS[^}]*\}|\$IFS(\$\d)?"#, with: " ", options: .regularExpression)
        // An empty pair of backticks hides a word ("r``m"), a full pair runs a command, so one copy drops them and one keeps them.
        let copies = [#"[\\'"`]"#, #"[\\'"]"#].map { visible.replacingOccurrences(of: $0, with: "", options: .regularExpression) }
        return copies.contains { matches(shellRegex, $0) }
    }

    /// Quotes and backslashes vanish in the shell, so "ev''al" is eval: both the text and a copy without them are checked.
    static func chainsCommands(_ text: String) -> Bool {
        matches(chainingRegex, text) || matches(chainingRegex, text.replacingOccurrences(of: #"[\\'"]"#, with: "", options: .regularExpression))
    }

    static let pasteQuestion = "Paste into an app that can run it? Glide cannot see what will be pasted."
    static func pasteQuestion(_ text: String) -> String { "Paste this into an app that can run it? “\(text)”" }
    static let keyRefusal = "Keys that type a character are not pressed one by one in an app that can run what is typed. Use a type step for the text."
    private static let navigationKeys: Set<CGKeyCode> = [
        36, 76, 48, 53, 51, 117, 115, 119, 116, 121, 123, 124, 125, 126,
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111,
    ]

    /// A key in an app that can run what is typed: navigation, editing and shortcuts pass; a key that types a character
    /// is refused, so the model's text only arrives through `verdict`, which reads it. A key the user asked for passes.
    static func keyVerdict(_ combo: String, userAsked: Bool = false) -> Verdict {
        guard let (code, flags) = try? Keys.parse(combo) else { return .deny(keyRefusal) }
        if userAsked || flags.contains(.maskCommand) || flags.contains(.maskControl) || navigationKeys.contains(code) { return .allow }
        return .deny(keyRefusal)
    }

    static func typesCharacter(_ combo: String) -> Bool { keyVerdict(combo) != .allow }

    static let sessionRefusal = "That key locks the Mac, logs the user out or force-quits apps, and can lose unsaved work. Only the user may press it. Ask them to."

    /// Lock, log out and Force Quit. fn and the left or right side of a modifier make no difference.
    static func endsSession(_ combo: String) -> Bool {
        guard let (code, flags) = try? Keys.parse(combo) else { return false }
        let held = flags.intersection([.maskCommand, .maskControl, .maskAlternate, .maskShift])
        if code == 53 { return held.isSuperset(of: [.maskCommand, .maskAlternate]) }
        guard code == (try? Keys.parse("cmd+q"))?.0 else { return false }
        return [[.maskCommand, .maskControl], [.maskCommand, .maskShift], [.maskCommand, .maskAlternate, .maskShift]].contains(held)
    }

    /// The line a code app may be holding, after a key. Escape, ⌃U and the arrows leave or bring back what was typed,
    /// so only running the line or ⌃C starts a new one.
    /// shortcut: the caret is taken to be at the end, so a line edited in its middle is not followed; upgrade to reading the line on screen.
    static func line(_ line: String, afterKey combo: String, times: Int) -> String {
        guard !line.isEmpty, let (code, flags) = try? Keys.parse(combo) else { return line }
        let held = flags.intersection([.maskCommand, .maskControl, .maskAlternate])
        if held == .maskControl, code == (try? Keys.parse("ctrl+c"))?.0 { return "" }
        guard held.isEmpty else { return line }
        if code == 51 { return String(line.dropLast(max(times, 1))) }
        guard code == 36 || code == 76 else { return line }
        // The shell joins the next line on after a backslash, and waits for more after a pipe or &&.
        if line.hasSuffix("\\") { return String(line.dropLast()) }
        return line.range(of: #"(\||&&)\s*$"#, options: .regularExpression) == nil ? "" : line + " "
    }

    static func isPaste(combo: String) -> Bool {
        guard let (code, flags) = try? Keys.parse(combo) else { return false }
        let command = flags.contains(.maskCommand), control = flags.contains(.maskControl)
        return (command && code == (try? Keys.parse("cmd+v"))?.0)
            || (control && !command && code == (try? Keys.parse("ctrl+y"))?.0)
            || (control && flags.contains(.maskShift) && code == (try? Keys.parse("ctrl+v"))?.0)
    }

    /// A joiner between two emoji draws the one picture they make together (a family, a flag); anywhere else it hides.
    static func hasHiddenCharacter(_ text: String) -> Bool {
        let scalars = Array(text.unicodeScalars)
        let isPicture: (Unicode.Scalar) -> Bool = { $0.value > 0x7F && $0.properties.isEmoji }
        for (i, s) in scalars.enumerated() where ConfirmText.isHidden(s) {
            guard s == "\u{200D}", i > 0, i + 1 < scalars.count, isPicture(scalars[i + 1]) else { return true }
            let before = scalars[i - 1] == "\u{FE0F}" && i > 1 ? scalars[i - 2] : scalars[i - 1]
            if !isPicture(before) { return true }
        }
        return false
    }

    /// What a title bar, tab strip or splitter is made of; text, groups and an unread element are not among them.
    private static let frameRoles: Set<String> = ["AXWindow", "AXToolbar", "AXTabGroup", "AXRadioButton", "AXSplitter"]

    /// A drag that moves, resizes or splits the window it starts and ends in carries nothing into the app.
    /// shortcut: a title-bar drag is told by place (the top 40 pt, or 8 pt from a side or the bottom edge) and by a frame
    /// role at the start; a tab dragged within its own window passes too. Upgrade to reading the start element's subrole.
    static func movesItsOwnWindow(_ drop: ActionTarget) -> Bool {
        guard let start = drop.dragStart, let window = drop.window, start.window == window, start.app == drop.app,
              frameRoles.contains(start.role), !start.frame.isNull, start.frame.contains(start.point) else { return false }
        let p = start.point, f = start.frame
        let inTitleBar = p.y - f.minY <= 40
        let onEdge = p.x - f.minX <= 8 || f.maxX - p.x <= 8 || f.maxY - p.y <= 8
        return inTitleBar || onEdge || start.role == "AXSplitter"
    }

    static func isPaste(_ names: [String]) -> Bool {
        names.contains { $0.trimmingCharacters(in: .whitespaces).range(of: pasteWord, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// Context menus and buttons often show no shortcut, so the name is all there is to go by.
    private static let pasteWord = #"^((paste|einsetzen|einfügen|coller|pegar|incolla|colar|вставить|plakken|wklej|yapıştır|tempel|dán|klistra in|لصق)\b|粘贴|粘貼|貼上|貼り付け|ペースト|붙여넣기|पेस्ट|चिपका)"#

    static func verdict(_ text: String, on target: ActionTarget?) -> Verdict {
        if target?.isPassword == true { return .deny(passwordRefusal) }
        let codeApp = runsCode(target?.app ?? "")
        // Code points, not characters: thousands of combining marks make one character, and every code point is scanned.
        if codeApp, text.unicodeScalars.count > maxInCodeApp {
            return .deny("That is more than \(maxInCodeApp) characters, too much to check in an app that can run what is typed. Type a shorter piece.")
        }
        if isDangerousShell(text) { return .deny("That text is a dangerous shell command, so it was not typed.") }
        guard codeApp else { return .allow }
        if hasHiddenCharacter(target?.app == chatGPT ? text.replacingOccurrences(of: "\n", with: " ") : text) {
            return .deny("Line breaks and hidden characters are not typed into an app that can run what is typed. Type one plain line at a time.")
        }
        return .confirm("Type this into an app that can run it? “\(text)”")
    }
}

/// Windows macOS itself puts up to ask for a password, a fingerprint or a permission.
enum SystemPrompt {
    static let refusal = "This is a macOS security question. Only the user may answer it. Ask them to, then call look."
    /// These take the keyboard wherever the front app is. A permission box does not until it is clicked, so it is left out:
    /// one that nobody answered would otherwise stop all typing.
    private static let password: Set<String> = ["com.apple.SecurityAgent", "com.apple.LocalAuthentication.UIAgent"]
    private static let apps = password.union(["com.apple.UserNotificationCenter"])

    static func isOne(_ bundle: String) -> Bool { apps.contains(bundle) }

    static let bundle: (pid_t) -> String? = { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }

    /// The prompt under a point (global, top-left origin); nil also when the windows cannot be read.
    static func app(at point: CGPoint, in windows: NeverTouch.Windows? = NeverTouch.windows(), bundle: (pid_t) -> String? = bundle) -> String? {
        NeverTouch.owners(at: point, in: windows ?? []).lazy.compactMap(bundle).first(where: isOne)
    }

    static func takesKeys(in windows: NeverTouch.Windows? = NeverTouch.windows(), bundle: (pid_t) -> String? = bundle) -> Bool {
        let shown = (windows ?? []).filter { ($0[kCGWindowAlpha as String] as? Double ?? 1) > 0 && $0[kCGWindowLayer as String] as? Int ?? 0 > 0 }
        return Set(shown.compactMap { $0[kCGWindowOwnerPID as String] as? pid_t }).contains { bundle($0).map(password.contains) == true }
    }
}

/// The Dock and Window Server keep windows as large as the screen above all others, and clicks go through them.
enum PassThroughWindow {
    /// By process, since macOS names the Dock in the user's language ("程序坞"). The names cover a process it says nothing about.
    static func isOne(owner pid: pid_t?, name: String, bundle: (pid_t) -> String? = SystemPrompt.bundle) -> Bool {
        name == "Dock" || name == "Window Server" || pid.flatMap(bundle) == "com.apple.dock"
    }
}

/// Checks each step before it runs, whatever the model decided about calling `confirm`.
final class SafetyGate {
    /// Where the control is that a confirmation asks about, in global screen points with a top-left origin. Set only
    /// while the question is put to the user, for whoever draws it.
    @TaskLocal static var askingAbout: CGRect?

    private static let takeoverGrace: TimeInterval = 1.5

    private let probe: (Action) async -> ActionTarget?
    private let askBeforeSending: () -> Bool
    private let ultraFree: () -> Bool
    private let unrestricted: () -> Bool
    private let now: () -> Date
    /// The plain text a paste would put in, or nil when there is none or it cannot be read in time.
    private let pasteboard: () async -> String?
    private let lock = NSLock()
    private var allowed: Set<Risk> = []
    private var typingApproved: Set<String> = []
    /// Sites the user said yes to during this task.
    private var approvedHosts: Set<String> = []
    /// The model's own approved `confirm`: when it was given, and how many `act` batches had started by then.
    private var approval: (at: Date, acts: Int, words: Set<String>)?
    private var actsStarted = 0
    private var halted = false
    private var actsRunning = 0
    private var lastAct: Date?
    private var asking = false
    private var request = ""
    private var sendForbidden = false
    private var overheard = false
    /// The text a send would put out, while it is known for certain: one type step and nothing since that could change it.
    private enum Typed {
        case one(app: String, text: String)
        case several
    }
    private var typed: Typed?
    /// App, button and text of what was sent or posted in this task.
    private var sent: Set<[String]> = []
    /// What each code app's current line holds, by bundle id.
    private var lines: [String: String] = [:]
    private let secureInput: () -> Bool
    private let systemPrompt: () -> Bool
    /// The name people know the app of a bundle id by, for the question. Nil leaves the app out.
    private let appName: (String) -> String?

    static let runningAppName: (String) -> String? = { NSRunningApplication.runningApplications(withBundleIdentifier: $0).first?.localizedName }

    init(probe: @escaping (Action) async -> ActionTarget? = { _ in nil },
         askBeforeSending: @escaping () -> Bool = { Prefs.askBeforeSending },
         ultraFree: @escaping () -> Bool = { Prefs.ultraFree },
         unrestricted: @escaping () -> Bool = { Prefs.unrestricted },
         now: @escaping () -> Date = Date.init,
         pasteboard: @escaping () async -> String? = { await SafetyGate.pastedText() },
         secureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
         systemPrompt: @escaping () -> Bool = { SystemPrompt.takesKeys() },
         appName: @escaping (String) -> String? = { _ in nil }) {
        self.appName = appName
        self.secureInput = secureInput
        self.systemPrompt = systemPrompt
        self.probe = probe
        self.askBeforeSending = askBeforeSending
        self.ultraFree = ultraFree
        self.unrestricted = unrestricted
        self.now = now
        self.pasteboard = pasteboard
    }

    /// Another app can promise the pasteboard's text and be slow to hand it over, so the read is not waited on past a second.
    static func pastedText(timeout: Double = 1) async -> String? {
        let once = Once()
        // Dispatch, not tasks: a read that never returns must not hold a cooperative thread the timeout needs.
        return await withCheckedContinuation { c in
            DispatchQueue.global().async {
                let text = NSPasteboard.general.string(forType: .string)
                once.run { c.resume(returning: text) }
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { once.run { c.resume(returning: nil) } }
        }
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false
        func run(_ f: () -> Void) {
            let first = lock.withLock { () -> Bool in
                defer { done = true }
                return !done
            }
            if first { f() }
        }
    }

    /// True while a touch from the user should stop the task: during an `act` and just after it, so they can
    /// use the Mac while Glide thinks. Not while a confirmation waits for their click.
    var interruptible: Bool {
        lock.withLock {
            guard !asking, !halted else { return false }
            if actsRunning > 0 { return true }
            guard let lastAct else { return false }
            return now().timeIntervalSince(lastAct) < Self.takeoverGrace
        }
    }

    func acting<T>(_ body: () async throws -> T) async rethrows -> T {
        let number = lock.withLock { () -> Int in
            actsRunning += 1
            actsStarted += 1
            return actsStarted
        }
        defer {
            lock.withLock {
                actsRunning -= 1
                lastAct = now()
                if let approval, number > approval.acts { self.approval = nil }
            }
        }
        do { return try await body() } catch {
            // The step that failed may have been the typing.
            lock.withLock { typed = nil }
            throw error
        }
    }

    /// `joining`: the words add to a running task, which stays overheard, or told not to send, if it was.
    func begin(request: String, joining: Bool = false) {
        // Scanned once: on a very long prompt each scan takes a noticeable moment.
        let forbids = RiskRules.forbidsSending(request)
        let grants = RiskRules.granted(by: request, askBeforeSending: askBeforeSending(), forbidden: forbids)
        let overheardPrefix = "(heard hands-free)"
        let heard = request.hasPrefix(overheardPrefix)
        let keepsEarlier = joining && !forbids && !heard && !RiskRules.limits(request)
        lock.withLock {
            if keepsEarlier {
                allowed.formUnion(grants)
            } else {
                allowed = grants
                typingApproved = []
            }
            if !joining {
                approvedHosts = []
                typed = nil
                sent = []
                lines = [:]
            }
            // Overheard words never join the user's own: what they name would then count as said by the user.
            if !joining || self.request.hasPrefix(overheardPrefix) {
                self.request = request
            } else if !heard {
                self.request += "; " + request
            }
            overheard = heard || (joining && overheard)
            let allowsAgain = grants.contains(.send) || grants.contains(.post)
            sendForbidden = forbids || (joining && sendForbidden && !allowsAgain)
            approval = nil
            halted = false
        }
    }

    func end() { lock.withLock { lastAct = nil } }

    func halt() { lock.withLock { halted = true } }

    func asking<T>(_ body: () async -> T) async -> T {
        lock.withLock { asking = true }
        defer { lock.withLock { asking = false } }
        return await body()
    }

    /// `summary`: what the model's approved confirm said. Its words decide which risky step the yes covers.
    func userApproved(_ summary: String = "") {
        let words = Self.words(summary)
        lock.withLock { approval = (now(), actsStarted, words) }
    }

    private static let approvalLifetime: TimeInterval = 60
    private static let stopWords: Set<String> = [
        "a", "an", "the", "it", "this", "that", "these", "those", "to", "for", "of", "and", "or", "in", "on", "at", "by", "with",
        "from", "my", "your", "me", "i", "you", "now", "yes", "ok", "okay", "please", "all", "button", "click", "press", "go", "ahead",
    ]

    static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)).subtracting(stopWords)
    }

    /// `names`: the label of the control the risky step lands on.
    private func spend(_ risk: Risk, names: [String]) -> Bool {
        let label = names.reduce(into: risk.words) { $0.formUnion(Self.words($1)) }
        return lock.withLock {
            // Paying always asks for itself: a yes about something else must not pay. The model's yes lasts only until the
            // next `act` batch ends or a minute passes, and covers only a step its summary named, by kind or by label.
            // shortcut: a label word shared with the summary ("Delete email" after "Email Bob") still counts; upgrade to matching the summary's verb.
            if let approval, risk != .pay, !approval.words.isDisjoint(with: label) {
                self.approval = nil
                if now().timeIntervalSince(approval.at) < Self.approvalLifetime { return true }
            }
            return allowed.remove(risk) != nil
        }
    }

    var isOverheard: Bool { lock.withLock { overheard } }

    /// Unrestricted mode, unless the request was only overheard.
    var asksNothing: Bool {
        unrestricted() && lock.withLock { !overheard }
    }

    /// A send or post still asks when the user's words held it back.
    func approvesItself(_ summary: String) -> Bool {
        let sending = Risk.send.words.union(Risk.post.words)
        return asksNothing && !(lock.withLock({ sendForbidden }) && !Self.words(summary).isDisjoint(with: sending))
    }

    /// `label`: what Glide itself read on the control being clicked (an element list entry or OCR text). It counts
    /// as a button label when Accessibility finds nothing risky at that point, which it cannot in canvas and OCR-only apps.
    /// `userAsked`: a key from the user's own spoken command, not from the model. Returns the risk when a risky step was let through.
    @discardableResult
    func check(_ action: Action, label: String? = nil, userAsked: Bool = false, ask: (String) async -> ConfirmAnswer) async throws -> Risk? {
        if lock.withLock({ halted }) { throw CancellationError() }
        let said = userAsked && !isOverheard
        if !said, case .key(let combo, _) = action, TypedRules.endsSession(combo) { throw GlideError(TypedRules.sessionRefusal) }
        if case let .drag(x, y, toX, toY) = action {
            return try await checkDrag(action, from: CGPoint(x: x, y: y), to: CGPoint(x: toX, y: toY), ask: ask)
        }
        if asksNothing {
            // Nothing is refused or asked, but the risk is still reported to the plan.
            switch action {
            case .click, .key:
                let found = await probe(action)
                let named = label.map { ActionTarget(app: found?.app ?? "", role: "AXButton", names: [$0]) }
                let risk = RiskRules.risk(of: action, on: found) ?? RiskRules.risk(of: action, on: named)
                // Only a send or post the user held back goes on to the ordinary checks.
                if risk != .send && risk != .post || !lock.withLock({ sendForbidden }) { return risk }
            case .type:
                let risk = RiskRules.risk(of: action, on: await probe(action))
                if risk != .send && risk != .post || !lock.withLock({ sendForbidden }) { return risk }
            default:
                return nil
            }
        }
        let probed: ActionTarget?
        switch action {
        case .click, .key:
            probed = await probe(action)
            if !said { try refuseHandsOff(action, on: probed) }
            if TypedRules.runsCode(probed?.app ?? "") {
                try await checkInCodeApp(action, label: label, said: said, probed: probed, ask: ask)
            }
        case let .open(address, app):
            lock.withLock { typed = nil }
            // A terminal or editor given a file can run it, whatever the file is called.
            if WebAddress.runsProgram(address) || app.map(TypedRules.namedAppRunsCode) == true {
                try await confirmed("Open “\(address.prefix(300))”? Opening it can run a program.", action, probed: nil, ask: ask)
                return nil
            }
            try await checkAddress(address, action, probed: nil, ask: ask)
            return nil
        case let .type(text):
            let found = await probe(action)
            let app = found?.app ?? ""
            if !said { try refuseHandsOff(action, on: found) }
            if let risk = RiskRules.risk(of: action, on: found) {
                throw GlideError("a button that can \(risk.rawValue) has the focus, and typing would press it, so nothing was typed. Click a text field first.")
            }
            switch TypedRules.verdict(text, on: found) {
            case .allow:
                // Typed into the address bar, an address opens the same as with `open`.
                if RiskRules.isAddressBar(found), !WebAddress.isSearch(text) { try await checkAddress(text, action, probed: found, ask: ask) }
            case .deny(let why): throw GlideError(why)
            case .confirm(var question):
                // Judged with what is already on that line, or a command could arrive in pieces that each look harmless.
                let whole = lineSoFar(app) + text
                if whole != text {
                    switch TypedRules.verdict(whole, on: found) {
                    case .confirm(let full): question = full
                    case .deny, .allow: throw GlideError(Self.wholeLineRefusal)
                    }
                }
                // Both, because joining hides a word that starts this piece: "ls" and "eval x" make "lseval x".
                let chains = app != TypedRules.chatGPT && (TypedRules.chainsCommands(text) || TypedRules.chainsCommands(whole))
                // One yes covers plain commands in that app for this request; chained or redirected ones are shown again.
                if chains || !ultraFree() && !lock.withLock({ typingApproved.contains(app) }) {
                    try await confirmed(question, action, probed: found, ask: ask)
                    lock.withLock { _ = typingApproved.insert(app) }
                }
                add(text, toLineOf: app)
            }
            lock.withLock { typed = typed == nil ? .one(app: app, text: text) : .several }
            return nil
        default: return nil
        }
        // Whatever happens below, the text typed before this step is only still certain if this step sends it.
        let before = lock.withLock { () -> Typed? in
            defer { typed = Self.typed(typed, after: action) }
            return typed
        }
        let app = probed?.app ?? ""
        var target = probed
        if let label, RiskRules.risk(of: action, on: probed) == nil {
            target = ActionTarget(app: probed?.app ?? "", role: probed?.role == "AXLink" ? "AXLink" : "AXButton", names: [label])
        }
        guard let risk = RiskRules.risk(of: action, on: target) else {
            passed(action, in: app, risk: nil)
            return nil
        }
        if case .key = action, let button = RiskRules.defaultButton(of: target, causing: risk) { target = button }
        if case let .key(_, times) = action, times > 1 {
            throw GlideError("a key that can \(risk.rawValue) must be pressed once per step")
        }
        var message: String?
        if risk == .send || risk == .post, case let .one(typedIn, text)? = before, !app.isEmpty, typedIn == app { message = text }
        let sending = message.map { [app, target?.names.first ?? "", $0.split(whereSeparator: \.isWhitespace).joined(separator: " ")] }
        let again = sending.map { key in lock.withLock { sent.contains(key) } } ?? false
        if !again {
            // Only the title or Glide's own reading: help and placeholder text is the page's to write.
            if spend(risk, names: Array(target?.names.prefix(1) ?? [])) {
                passed(action, in: app, risk: risk, sent: sending)
                return risk
            }
            if ultraFree(), risk == .send || risk == .post, !lock.withLock({ sendForbidden }) {
                passed(action, in: app, risk: risk, sent: sending)
                return risk
            }
        }
        let place = app.isEmpty ? nil : appName(app)
        // "Send this in Mail (“Send”)" says it twice.
        let button = target?.names.first { !$0.isEmpty }.flatMap { place != nil && risk.words.contains($0.lowercased()) ? nil : $0 }
        var question = risk.asked + (place.map { " in \($0)" } ?? "") + (button.map { " (“\(String($0.prefix(60)))”)" } ?? "") + "?"
        if again { question += " The same text may already have been sent in this task." }
        if RiskRules.dependsOnDialog(target), let dialog = target?.dialog { question += " The box says: “\(dialog.prefix(100))”" }
        if let message { question += " Last typed: “\(message.prefix(Self.maxQuoted))\(message.count > Self.maxQuoted ? "…” (cut)" : "”")" }
        try await confirmed(question, action, probed: probed, about: target?.frame.rect, ask: ask)
        passed(action, in: app, risk: risk, sent: sending)
        return risk
    }

    private static let maxQuoted = 600

    /// Called once `action` is let through; a refused Return leaves the line as it was.
    private func passed(_ action: Action, in app: String, risk: Risk?, sent key: [String]? = nil) {
        lock.withLock {
            if case let .key(combo, times) = action { lines[app] = lines[app].map { TypedRules.line($0, afterKey: combo, times: times) } }
            if risk != nil { typed = nil }
            if let key { sent.insert(key) }
        }
    }

    /// A click or Tab goes to another field, where typing starts afresh. Any other key may have changed the text.
    private static func typed(_ typed: Typed?, after action: Action) -> Typed? {
        guard typed != nil, case .key(let combo, _) = action, (try? Keys.parse(combo))?.0 != 48 else { return nil }
        return .several
    }

    /// Steps only the user may take themselves: answering macOS's own questions and typing a password.
    private func refuseHandsOff(_ action: Action, on target: ActionTarget?) throws {
        if SystemPrompt.isOne(target?.app ?? "") { throw GlideError(SystemPrompt.refusal) }
        let entersText: Bool
        switch action {
        case .type: entersText = true
        case .key(let combo, _): entersText = TypedRules.typesCharacter(combo) || TypedRules.isPaste(combo: combo)
        default: return
        }
        if systemPrompt() { throw GlideError(SystemPrompt.refusal) }
        guard entersText else { return }
        // An app too slow to say what is focused may be showing a password field, and macOS knows when one is.
        // Terminals can keep that switch on for themselves.
        let unread = target?.role.isEmpty != false && !TypedRules.runsCode(target?.app ?? "")
        if target?.isPassword == true || unread && secureInput() { throw GlideError(TypedRules.passwordRefusal) }
    }

    private static let click = 12.0

    /// Pressing and letting go on the same button is a click, however far the pointer moved in between.
    private func checkDrag(_ action: Action, from: CGPoint, to: CGPoint, ask: (String) async -> ConfirmAnswer) async throws -> Risk? {
        if !asksNothing {
            lock.withLock { typed = nil }
            if let drop = await probe(action), TypedRules.runsCode(drop.app), !TypedRules.movesItsOwnWindow(drop) {
                throw GlideError("Glide does not drop anything into an app that can run it. To move or resize a window, use the window step.")
            }
        }
        let start = Action.click(x: from.x, y: from.y, button: "left", count: 1, modifiers: [])
        let end = Action.click(x: to.x, y: to.y, button: "left", count: 1, modifiers: [])
        if hypot(to.x - from.x, to.y - from.y) >= Self.click {
            let pressed = await probe(start), released = await probe(end)
            if !asksNothing {
                try refuseHandsOff(start, on: pressed)
                try refuseHandsOff(end, on: released)
            }
            guard RiskRules.risk(of: start, on: pressed) != nil, released == pressed else { return nil }
        }
        return try await check(end, ask: ask)
    }

    private static let wholeLineRefusal = "Together with what is already typed on that line, this cannot be typed safely. Press return to run the line or ctrl+c to drop it, then type one plain line."

    private func lineSoFar(_ app: String) -> String {
        app == TypedRules.chatGPT ? "" : lock.withLock { lines[app] ?? "" }
    }

    private func add(_ text: String, toLineOf app: String) {
        guard app != TypedRules.chatGPT else { return }
        lock.withLock { lines[app, default: ""] += text }
    }

    /// Asks before an address the user did not say; one yes covers that site for the rest of the task.
    private func checkAddress(_ address: String, _ action: Action, probed: ActionTarget?, ask: (String) async -> ConfirmAnswer) async throws {
        let host = WebAddress.host(address)
        let (said, approved) = lock.withLock { (request, host.map { approvedHosts.contains($0) } ?? false) }
        guard !approved, WebAddress.needsConfirmation(address, request: said, ultraFree: ultraFree()) else { return }
        try await confirmed("Open “\(address.prefix(300))”? You did not say this address.", action, probed: probed, ask: ask)
        if let host { lock.withLock { _ = approvedHosts.insert(host) } }
    }

    /// The model's key that types a character is refused; one the user said passes, unless the speech was overheard.
    /// A paste is judged by the text it would put in, like typing.
    private func checkInCodeApp(_ action: Action, label: String?, said: Bool, probed: ActionTarget?, ask: (String) async -> ConfirmAnswer) async throws {
        switch action {
        case let .key(combo, _):
            if TypedRules.isPaste(combo: combo) { return try await checkPaste(action, probed: probed, ask: ask) }
            if case .deny(let why) = TypedRules.keyVerdict(combo, userAsked: said) { throw GlideError(why) }
        case .click:
            let names = (probed?.names ?? []) + (label.map { [$0] } ?? [])
            if probed?.pastes == true || TypedRules.isPaste(names) { try await checkPaste(action, probed: probed, ask: ask) }
        default:
            return
        }
    }

    /// Dangerous or hidden text is refused, text that can chain a second command asks every time, plain text passes,
    /// and a pasteboard with no readable text asks. Relaxed mode changes none of this.
    /// shortcut: the pasteboard is read at the check, so another app writing to it before the paste lands is not seen; upgrade to pasting checked text through Glide's own pasteboard write.
    private func checkPaste(_ action: Action, probed: ActionTarget?, ask: (String) async -> ConfirmAnswer) async throws {
        guard let text = await pasteboard(), !text.isEmpty else {
            return try await confirmed(TypedRules.pasteQuestion, action, probed: probed, ask: ask)
        }
        if case .deny(let why) = TypedRules.verdict(text, on: probed) { throw GlideError(why) }
        let app = probed?.app ?? ""
        let whole = lineSoFar(app) + text
        if case .deny = TypedRules.verdict(whole, on: probed) { throw GlideError(Self.wholeLineRefusal) }
        if TypedRules.chainsCommands(text) || TypedRules.chainsCommands(whole) {
            try await confirmed(TypedRules.pasteQuestion(text), action, probed: probed, ask: ask)
            guard await pasteboard() == text else {
                throw GlideError("What would be pasted changed while waiting for the user's answer, so it was not pasted. Look again.")
            }
        }
        add(text, toLineOf: app)
    }

    /// One user answer for a step the user's words did not cover. The model's own approved confirm is spent only by a
    /// click or key risk (`spend`): typing and addresses always get their own question, with the text shown.
    private func confirmed(_ question: String, _ action: Action, probed: ActionTarget?, about frame: CGRect? = nil, ask: (String) async -> ConfirmAnswer) async throws {
        let answer = await Self.$askingAbout.withValue(frame) { await asking { await ask(ConfirmText.clean(question)) } }
        try Task.checkCancellation()
        if lock.withLock({ halted }) { throw CancellationError() }
        guard answer == .yes else { throw GlideError(answer.refusal) }
        guard await probe(action) == probed else {
            throw GlideError("the screen changed while waiting for the user's answer, so the step did not run. Look again.")
        }
    }
}

/// Which steps need the focused element read, how long to wait for it, and a short memory of the last answer.
enum FocusProbe {
    /// Only these keys act on the focused control (Return and Space press a Send button) or are judged by what it is
    /// (a paste, a key that types into a password field, ⌘⌫ in Finder).
    /// Other keys read the app alone, and an unreadable combo is probed to be safe.
    static func needsFocus(_ action: Action) -> Bool {
        guard case let .key(combo, _) = action else { return true }
        guard let (code, flags) = try? Keys.parse(combo) else { return true }
        return code == 36 || code == 49 || code == 76 || code == 51 && flags.contains(.maskCommand)
            || TypedRules.isPaste(combo: combo) || TypedRules.typesCharacter(combo)
    }

    static func isReturn(_ action: Action) -> Bool {
        guard case let .key(combo, _) = action else { return false }
        return (try? Keys.parse(combo))?.0 == 36
    }
}

enum AXProbe {
    static func target(for action: Action, on desktop: MacDesktop) async -> ActionTarget? {
        var app = await MainActor.run { NSWorkspace.shared.frontmostApplication }
        var element: AXUIElement?
        var bundle = app?.bundleIdentifier ?? ""
        var defaultButton = ""
        var pressedByReturn: AXUIElement?
        switch action {
        case let .drag(fromX, fromY, x, y):
            guard let p = desktop.screenRect(x: x, y: y, width: 0, height: 0)?.origin else { return ActionTarget(app: bundle) }
            var drop = ActionTarget(app: owner(at: p, else: bundle).app, window: window(at: p)?.number)
            if let s = desktop.screenRect(x: fromX, y: fromY, width: 0, height: 0)?.origin {
                let (startApp, hit) = owner(at: s, else: bundle)
                let w = window(at: s)
                drop.dragStart = DragStart(app: startApp, role: hit.flatMap { value($0, kAXRoleAttribute) as? String } ?? "",
                                           window: w?.number, frame: w?.bounds ?? .null, point: s)
            }
            return drop
        case .key, .type:
            // The agent's keys go only to the key target and spoken ones to the front app; while they differ, the one that
            // can run what is typed is checked, so a switch between this check and the keys cannot skip the rules.
            if let pid = desktop.targetApp, pid != app?.processIdentifier, let other = NSRunningApplication(processIdentifier: pid),
               TypedRules.runsCode(other.bundleIdentifier ?? "") {
                app = other
                bundle = other.bundleIdentifier ?? ""
            }
        default:
            break
        }
        switch action {
        case let .click(x, y, _, _, _):
            guard let p = desktop.screenRect(x: x, y: y, width: 0, height: 0)?.origin else { return nil }
            if let prompt = SystemPrompt.app(at: p) { return ActionTarget(app: prompt) }
            element = AXAccess.element(at: p, timeout: 0.6)
            // Terminals with little Accessibility give no element; the app under the point still decides the code-app rules.
            guard element != nil else {
                let owner = SilentPress.owner(of: p).flatMap { NSRunningApplication(processIdentifier: $0)?.bundleIdentifier }
                return ActionTarget(app: owner ?? bundle)
            }
            var pid: pid_t = 0
            if let element, AXUIElementGetPid(element, &pid) == .success {
                bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? bundle
            }
            element = element.map(control)
        case .key, .type:
            guard FocusProbe.needsFocus(action) else { return ActionTarget(app: bundle) }
            // shortcut: a focused-element query that times out gives no role; it then counts as a password field only while macOS reports secure input, so typing in slow apps still works.
            if let pid = app?.processIdentifier, let root = AXAccess.application(pid, timeout: 0.6) {
                element = child(root, kAXFocusedUIElementAttribute)
                if FocusProbe.isReturn(action), let window = child(root, kAXFocusedWindowAttribute),
                   let button = child(window, kAXDefaultButtonAttribute) {
                    pressedByReturn = button
                    defaultButton = [kAXTitleAttribute, kAXDescriptionAttribute].lazy
                        .compactMap { value(button, $0) as? String }.first { !$0.isEmpty } ?? ""
                }
            }
        default:
            return nil
        }
        let button = RiskRules.isAnswer(defaultButton) ? pressedByReturn : nil
        guard let element else {
            return framed(ActionTarget(app: bundle, defaultButton: defaultButton, dialog: button.map(dialogText) ?? ""), action, nil, pressedByReturn)
        }
        let role = value(element, kAXRoleAttribute) as? String ?? ""
        var keys = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
        if role == "AXStaticText" { keys.append(kAXValueAttribute) }
        var names = keys.compactMap { value(element, $0) as? String }.filter { !$0.isEmpty }
        // Web buttons often carry their label only in a child text node.
        if names.isEmpty, role == "AXButton" || role == "AXLink" {
            names = (value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(6)
                .compactMap { value($0, kAXValueAttribute) as? String }.filter { !$0.isEmpty }
        }
        let subrole = read(element, kAXSubroleAttribute)
        var target = ActionTarget(app: bundle, role: role, subrole: subrole.value as? String ?? "", names: names, defaultButton: defaultButton)
        if ["AXTextField", "AXTextArea", "AXComboBox"].contains(role), !target.isPassword {
            let protected = read(element, NSAccessibility.Attribute.containsProtectedContent.rawValue)
            if protected.value as? Bool == true {
                target.subrole = "AXSecureTextField"
            } else if subrole.timedOut || protected.timedOut {
                // Nobody knows yet that it is not a password field, so it is judged as one that could not be read.
                target.role = ""
            }
            if case .type(let text) = action, TabbedApps.hasTabs(bundle), target.subrole != "AXSearchField", WebAddress.opensSomething(text) {
                target.outsidePage = isOutsidePage(element)
            }
        }
        if role == "AXMenuItem", TypedRules.runsCode(bundle), (value(element, kAXMenuItemCmdCharAttribute) as? String)?.uppercased() == "V" {
            // Bit 3 says the shortcut has no ⌘.
            target.pastes = (value(element, kAXMenuItemCmdModifiersAttribute) as? Int ?? 0) & 8 == 0
        }
        let isButton = role == "AXButton" || role == "AXLink"
        let answer = isButton && names.contains(where: RiskRules.isAnswer) ? element : button
        target.dialog = answer.map(dialogText) ?? ""
        return framed(target, action, element, pressedByReturn)
    }

    /// Adds where the control is that a risky step presses. Other steps are not asked about, so nothing is read for them.
    private static func framed(_ target: ActionTarget, _ action: Action, _ element: AXUIElement?, _ defaultButton: AXUIElement?) -> ActionTarget {
        guard let risk = RiskRules.risk(of: action, on: target) else { return target }
        let pressed = RiskRules.defaultButton(of: target, causing: risk) == nil ? element : defaultButton
        guard let pressed, let p = value(pressed, kAXPositionAttribute), let s = value(pressed, kAXSizeAttribute),
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID() else { return target }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size),
              size.width > 1, size.height > 1 else { return target }
        var framed = target
        framed.frame.rect = CGRect(origin: origin, size: size)
        return framed
    }

    /// The title and text of the sheet or dialog around `button`, in order; empty when it is in none. At most about a second.
    private static func dialogText(around button: AXUIElement) -> String {
        let deadline = Date().addingTimeInterval(1)
        var node: AXUIElement? = button
        var dialog: AXUIElement?
        for _ in 0..<12 {
            guard let here = node, Date() < deadline else { return "" }
            let role = value(here, kAXRoleAttribute) as? String ?? "", subrole = value(here, kAXSubroleAttribute) as? String ?? ""
            if dialogRoles.contains(role) || dialogRoles.contains(subrole) {
                dialog = here
                break
            }
            if role == "AXWindow" { return "" }
            node = child(here, kAXParentAttribute)
        }
        guard let dialog else { return "" }
        var words = [value(dialog, kAXTitleAttribute) as? String ?? ""]
        var stack = [dialog]
        var seen = 0
        while let here = stack.popLast(), seen < 80, Date() < deadline {
            seen += 1
            AXUIElementSetMessagingTimeout(here, 0.6)
            let role = value(here, kAXRoleAttribute) as? String ?? ""
            if role == "AXStaticText" {
                words.append(value(here, kAXValueAttribute) as? String ?? "")
            } else if !["AXButton", "AXLink", "AXTextField", "AXTextArea", "AXComboBox"].contains(role) {
                stack += (value(here, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(80).reversed()
            }
        }
        return String(words.filter { !$0.isEmpty }.joined(separator: " ").prefix(300))
    }

    private static let dialogRoles: Set<String> = ["AXSheet", "AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"]

    private static func child(_ element: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let found = value(element, attribute), CFGetTypeID(found) == AXUIElementGetTypeID() else { return nil }
        let child = found as! AXUIElement
        AXUIElementSetMessagingTimeout(child, 0.6)
        return child
    }

    /// The app under a point by Accessibility, else by the window there, else `fallback`; and the element hit.
    private static func owner(at p: CGPoint, else fallback: String) -> (app: String, hit: AXUIElement?) {
        var pid: pid_t = 0
        if let hit = AXAccess.element(at: p, timeout: 0.6), AXUIElementGetPid(hit, &pid) == .success {
            return (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? fallback, hit)
        }
        if let owner = SilentPress.owner(of: p) { return (NSRunningApplication(processIdentifier: owner)?.bundleIdentifier ?? fallback, nil) }
        return (fallback, nil)
    }

    /// The ordinary window on top at a point, by the same rules as `SilentPress.owner`.
    private static func window(at point: CGPoint) -> (number: Int, bounds: CGRect)? {
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return nil }
        for info in list {
            guard info[kCGWindowOwnerPID as String] as? pid_t != getpid(),
                  let dict = info[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: dict), bounds.contains(point),
                  (info[kCGWindowAlpha as String] as? Double ?? 1) > 0
            else { continue }
            guard info[kCGWindowLayer as String] as? Int ?? 0 == 0 else {
                guard PassThroughWindow.isOne(owner: info[kCGWindowOwnerPID as String] as? pid_t, name: info[kCGWindowOwnerName as String] as? String ?? "")
                else { return nil }
                continue
            }
            guard let number = info[kCGWindowNumber as String] as? Int else { return nil }
            return (number, bounds)
        }
        return nil
    }

    /// A hit test returns the deepest node, often the text or icon inside the button.
    private static func control(_ hit: AXUIElement) -> AXUIElement {
        var element = hit
        for _ in 0..<4 {
            let role = value(element, kAXRoleAttribute) as? String ?? ""
            if ["AXButton", "AXLink", "AXMenuItem", "AXMenuButton"].contains(role) { return element }
            guard let parent = value(element, kAXParentAttribute), CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            element = parent as! AXUIElement
        }
        return hit
    }

    /// Whether a browser's field is its own and not one of the page: its window is reached without passing a page. False when that cannot be told in time.
    private static func isOutsidePage(_ field: AXUIElement) -> Bool {
        let deadline = Date().addingTimeInterval(0.6)
        var node = child(field, kAXParentAttribute)
        for _ in 0..<40 {
            guard let here = node, Date() < deadline else { return false }
            switch value(here, kAXRoleAttribute) as? String {
            case "AXWebArea": return false
            case "AXWindow": return true
            default: node = child(here, kAXParentAttribute)
            }
        }
        return false
    }

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? { read(element, attribute).value }

    private static func read(_ element: AXUIElement, _ attribute: String) -> (value: AnyObject?, timedOut: Bool) {
        var out: CFTypeRef?
        let answer = AXUIElementCopyAttributeValue(element, attribute as CFString, &out)
        return (answer == .success ? out : nil, answer == .cannotComplete)
    }
}
