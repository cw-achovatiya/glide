import AppKit
import ApplicationServices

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
        case .send: ["send", "sends", "sending", "sent"]
        case .post: ["post", "posts", "posting", "posted", "publish", "tweet"]
        case .pay: ["pay", "order", "buy", "purchase"]
        case .delete: ["delete", "deleting", "deleted", "erase", "remove", "trash", "empty"]
        }
    }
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
    private static let browsers: Set<String> = [
        "com.google.Chrome", "com.apple.Safari", "org.mozilla.firefox", "company.thebrowser.Browser",
        "company.thebrowser.dia", "com.microsoft.edgemac", "com.brave.Browser",
    ]

    static let labels: [(Risk, String)] = [
        // A price or count may follow the phrase after a separator ("Place order · $12.99"); a plain word may not ("Purchase history").
        (.pay, #"^(pay\b.{0,25}|(place (your )?order|buy now|order now|complete (purchase|order|payment)|confirm (and pay|payment|order|purchase)|submit (order|payment)|purchase)(\s*[·•|:(\[$€£₹¥–—-].{0,40})?)$"#),
        (.send, #"^(send\b.{0,25}|schedule send)$"#),
        (.post, #"^(post|publish|tweet|repost)( now| all| reply| comment)?$"#),
        (.delete, #"^((delete|erase)\b.{0,40}|empty (the )?(trash|bin)|.{0,30}permanently.{0,30})$"#),
    ]

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func risk(ofLabel name: String) -> Risk? {
        // Web apps wrap shortcut hints in invisible direction marks and join words with no-break spaces.
        var scalars = String.UnicodeScalarView()
        for s in name.unicodeScalars where s.properties.generalCategory != .format {
            scalars.append(s.properties.isWhitespace ? " " : s)
        }
        let clean = String(scalars).replacingOccurrences(of: " {2,}", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return labels.first { matches(clean, $0.1) }?.0
    }

    static func risk(of action: Action, on target: ActionTarget?) -> Risk? {
        switch action {
        case .click:
            return target.flatMap(pressing)
        case .key(let combo, _):
            guard let (code, flags) = try? Keys.parse(combo) else { return nil }
            return risk(ofKey: code, flags, on: target)
        default:
            return nil
        }
    }

    private static func pressing(_ target: ActionTarget) -> Risk? {
        guard buttons.contains(target.role) else { return nil }
        return target.names.lazy.compactMap(risk(ofLabel:)).first
    }

    private static func risk(ofKey code: CGKeyCode, _ flags: CGEventFlags, on target: ActionTarget?) -> Risk? {
        let command = flags.contains(.maskCommand)
        if code == 51 || code == 117 {
            return command && !flags.isDisjoint(with: [.maskAlternate, .maskShift]) ? .delete : nil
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
        if target.subrole == "AXSearchField" || target.names.contains(where: { matches($0, "search") }) { return nil }
        if chatApps.contains(target.app) { return .send }
        return target.names.contains { matches($0, #"\b(message|reply|comment|chat)\b"#) } ? .send : nil
    }

    private static func isClaudeCode(_ target: ActionTarget) -> Bool {
        if terminals.contains(target.app) { return true }
        // A web page names its own fields, so the label only counts outside a browser.
        return !browsers.contains(target.app) && target.names.contains { matches($0, "claude code") }
    }

    /// The request says not to send or post yet ("don't send", "draft", "without").
    static func forbidsSending(_ request: String) -> Bool {
        // Keyboards and dictation type "don’t" with a curly or modifier apostrophe.
        let plain = request.replacingOccurrences(of: "[\u{2018}\u{2019}\u{02BC}\u{02B9}\u{2032}\u{00B4}\u{FF07}`]", with: "'", options: .regularExpression)
        return matches(plain, #"\b(don'?t|do\s+not|without|never|draft|before (it goes|sending|posting|you)|mat|nahi)\b"#)
    }

    /// What the user's own words already permit, once each. Paying is never among them.
    static func granted(by request: String, askBeforeSending: Bool, forbidden: Bool? = nil) -> Set<Risk> {
        if request.hasPrefix("(heard hands-free)") { return [] }
        if forbidden ?? forbidsSending(request) { return [] }
        var allowed: Set<Risk> = []
        if matches(request, #"\b(send|bhej\w*)\b"#) { allowed.insert(.send) }
        if matches(request, #"\b(post|publish|tweet)\b"#) { allowed.insert(.post) }
        if matches(request, #"\b(delete|erase|empty (the )?(trash|bin))\b"#) { allowed.insert(.delete) }
        if askBeforeSending { allowed.subtract([.send, .post]) }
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

    /// True for a web address whose host the request did not say, or a link that can run something.
    /// App names, paths and harmless links are never one. Ultra free mode skips the question for web addresses only.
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
            if contains(said, host: bare) { return false }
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
        var isDirectory: ObjCBool = false
        if path.hasPrefix("/"), FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory), !isDirectory.boolValue,
           FileManager.default.isExecutableFile(atPath: path) { return true }
        let ext = (path as NSString).pathExtension.lowercased()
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
    static let codeApps = #"(term|shell|console|iterm|warp|kitty|ghostty|alacritty|wezterm|hyper\b|tabby|script|automator|vscode|vscodium|todesktop|cursor|windsurf|exafunction|jetbrains|com\.apple\.dt\.|xcode|dev\.zed|sublime|panic\.nova|textmate|bbedit|emacs|vim|android\.studio|anthropic|openai|raycast|alfred|shortcuts|workflow|keyboardmaestro|hammerspoon|bettertouchtool|jupyter|rstudio|docker)"#
    private static let extraCodeApps: Set<String> = [
        "com.mitchellh.ghostty", "dev.warp.Warp-Stable", "net.kovidgoyal.kitty", "com.github.wez.wezterm", "com.anthropic.claudefordesktop",
    ]

    static func runsCode(_ bundle: String) -> Bool {
        !bundle.isEmpty && (extraCodeApps.contains(bundle) || bundle.range(of: codeApps, options: [.regularExpression, .caseInsensitive]) != nil)
    }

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
        names.contains { $0.trimmingCharacters(in: .whitespaces).range(of: #"^paste\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    static func verdict(_ text: String, on target: ActionTarget?) -> Verdict {
        if target?.role == "AXSecureTextField" || target?.subrole == "AXSecureTextField" {
            return .deny(passwordRefusal)
        }
        let codeApp = runsCode(target?.app ?? "")
        // Code points, not characters: thousands of combining marks make one character, and every code point is scanned.
        if codeApp, text.unicodeScalars.count > maxInCodeApp {
            return .deny("That is more than \(maxInCodeApp) characters, too much to check in an app that can run what is typed. Type a shorter piece.")
        }
        if isDangerousShell(text) { return .deny("That text is a dangerous shell command, so it was not typed.") }
        guard codeApp else { return .allow }
        if hasHiddenCharacter(text) {
            return .deny("Line breaks and hidden characters are not typed into an app that can run what is typed. Type one plain line at a time.")
        }
        return .confirm("Type this into an app that can run it? “\(text)”")
    }
}

/// Checks each step before it runs, whatever the model decided about calling `confirm`.
final class SafetyGate {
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

    init(probe: @escaping (Action) async -> ActionTarget? = { _ in nil },
         askBeforeSending: @escaping () -> Bool = { Prefs.askBeforeSending },
         ultraFree: @escaping () -> Bool = { Prefs.ultraFree },
         unrestricted: @escaping () -> Bool = { Prefs.unrestricted },
         now: @escaping () -> Date = Date.init,
         pasteboard: @escaping () async -> String? = { await SafetyGate.pastedText() }) {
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
        return try await body()
    }

    /// `joining`: the words add to a running task, which stays overheard, or told not to send, if it was.
    func begin(request: String, joining: Bool = false) {
        // Scanned once: on a very long prompt each scan takes a noticeable moment.
        let forbids = RiskRules.forbidsSending(request)
        let grants = RiskRules.granted(by: request, askBeforeSending: askBeforeSending(), forbidden: forbids)
        lock.withLock {
            allowed = grants
            typingApproved = []
            self.request = request
            overheard = request.hasPrefix("(heard hands-free)") || (joining && overheard)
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
    func check(_ action: Action, label: String? = nil, userAsked: Bool = false, ask: (String) async -> Bool) async throws -> Risk? {
        if lock.withLock({ halted }) { throw CancellationError() }
        if asksNothing {
            // Nothing is refused or asked, but the risk is still reported to the plan.
            switch action {
            case .click, .key:
                let found = await probe(action)
                let named = label.map { ActionTarget(app: found?.app ?? "", role: "AXButton", names: [$0]) }
                let risk = RiskRules.risk(of: action, on: found) ?? RiskRules.risk(of: action, on: named)
                // Only a send or post the user held back goes on to the ordinary checks.
                if risk != .send && risk != .post || !lock.withLock({ sendForbidden }) { return risk }
            default:
                return nil
            }
        }
        let probed: ActionTarget?
        switch action {
        case .click, .key:
            probed = await probe(action)
            if TypedRules.runsCode(probed?.app ?? "") {
                try await checkInCodeApp(action, label: label, userAsked: userAsked, probed: probed, ask: ask)
            }
        case .drag:
            if let drop = await probe(action), TypedRules.runsCode(drop.app), !TypedRules.movesItsOwnWindow(drop) {
                throw GlideError("Glide does not drop anything into an app that can run it. To move or resize a window, use the window step.")
            }
            return nil
        case let .open(address, app):
            let shown = String(address.prefix(300))
            // A terminal or editor given a file can run it, whatever the file is called.
            if WebAddress.runsProgram(address) || app.map(TypedRules.runsCode) == true {
                try await confirmed("Open “\(shown)”? Opening it can run a program.", action, probed: nil, ask: ask)
                return nil
            }
            guard WebAddress.needsConfirmation(address, request: lock.withLock({ request }), ultraFree: ultraFree()) else { return nil }
            try await confirmed("Open “\(shown)”? You did not say this address.", action, probed: nil, ask: ask)
            return nil
        case let .type(text):
            let found = await probe(action)
            switch TypedRules.verdict(text, on: found) {
            case .allow: return nil
            case .deny(let why): throw GlideError(why)
            case .confirm(let question):
                let app = found?.app ?? ""
                if ultraFree(), !TypedRules.chainsCommands(text) { return nil }
                // One yes covers plain commands in that app for this request; chained or redirected ones are shown again.
                if !app.isEmpty, lock.withLock({ typingApproved.contains(app) }), !TypedRules.chainsCommands(text) { return nil }
                try await confirmed(question, action, probed: found, ask: ask)
                if !app.isEmpty { lock.withLock { _ = typingApproved.insert(app) } }
            }
            return nil
        default: return nil
        }
        var target = probed
        if let label, RiskRules.risk(of: action, on: probed) == nil {
            target = ActionTarget(app: probed?.app ?? "", role: "AXButton", names: [label])
        }
        guard let risk = RiskRules.risk(of: action, on: target) else { return nil }
        if case let .key(_, times) = action, times > 1 {
            throw GlideError("a key that can \(risk.rawValue) must be pressed once per step")
        }
        // Only the title or Glide's own reading: help and placeholder text is the page's to write.
        if spend(risk, names: Array(target?.names.prefix(1) ?? [])) { return risk }
        if ultraFree(), risk == .send || risk == .post, !lock.withLock({ sendForbidden }) { return risk }
        let name = target?.names.first { !$0.isEmpty }.map { " (“\(String($0.prefix(60)))”)" } ?? ""
        try await confirmed("\(risk.asked)\(name)?", action, probed: probed, ask: ask)
        return risk
    }

    /// The model's key that types a character is refused; one the user said passes, unless the speech was overheard.
    /// A paste is judged by the text it would put in, like typing.
    private func checkInCodeApp(_ action: Action, label: String?, userAsked: Bool, probed: ActionTarget?, ask: (String) async -> Bool) async throws {
        switch action {
        case let .key(combo, _):
            if TypedRules.isPaste(combo: combo) { return try await checkPaste(action, probed: probed, ask: ask) }
            let said = userAsked && !lock.withLock({ request }).hasPrefix("(heard hands-free)")
            if case .deny(let why) = TypedRules.keyVerdict(combo, userAsked: said) { throw GlideError(why) }
        case .click:
            let names = (probed?.names ?? []) + (label.map { [$0] } ?? [])
            if TypedRules.isPaste(names) { try await checkPaste(action, probed: probed, ask: ask) }
        default:
            return
        }
    }

    /// Dangerous or hidden text is refused, text that can chain a second command asks every time, plain text passes,
    /// and a pasteboard with no readable text asks. Ultra free mode changes none of this.
    /// shortcut: the pasteboard is read at the check, so another app writing to it before the paste lands is not seen; upgrade to pasting checked text through Glide's own pasteboard write.
    private func checkPaste(_ action: Action, probed: ActionTarget?, ask: (String) async -> Bool) async throws {
        guard let text = await pasteboard(), !text.isEmpty else {
            return try await confirmed(TypedRules.pasteQuestion, action, probed: probed, ask: ask)
        }
        if case .deny(let why) = TypedRules.verdict(text, on: probed) { throw GlideError(why) }
        guard TypedRules.chainsCommands(text) else { return }
        try await confirmed(TypedRules.pasteQuestion(text), action, probed: probed, ask: ask)
        guard await pasteboard() == text else {
            throw GlideError("What would be pasted changed while waiting for the user's answer, so it was not pasted. Look again.")
        }
    }

    /// One user answer for a step the user's words did not cover. The model's own approved confirm is spent only by a
    /// click or key risk (`spend`): typing and addresses always get their own question, with the text shown.
    private func confirmed(_ question: String, _ action: Action, probed: ActionTarget?, ask: (String) async -> Bool) async throws {
        let ok = await asking { await ask(ConfirmText.clean(question)) }
        try Task.checkCancellation()
        if lock.withLock({ halted }) { throw CancellationError() }
        guard ok else {
            throw GlideError("The user declined. Do not do it, by this or any other route. Leave things as they are and say what is left.")
        }
        guard await probe(action) == probed else {
            throw GlideError("the screen changed while waiting for the user's answer, so the step did not run. Look again.")
        }
    }
}

/// Which steps need the focused element read, how long to wait for it, and a short memory of the last answer.
enum FocusProbe {
    /// Only these keys act on the focused control (Return and Space press a Send button) or are judged by what it is (a paste).
    /// Other keys read the app alone, and an unreadable combo is probed to be safe.
    static func needsFocus(_ action: Action) -> Bool {
        guard case let .key(combo, _) = action else { return true }
        guard let (code, _) = try? Keys.parse(combo) else { return true }
        return code == 36 || code == 49 || code == 76 || TypedRules.isPaste(combo: combo)
    }
}

enum AXProbe {
    static func target(for action: Action, on desktop: MacDesktop) async -> ActionTarget? {
        var app = await MainActor.run { NSWorkspace.shared.frontmostApplication }
        var element: AXUIElement?
        var bundle = app?.bundleIdentifier ?? ""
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
            // shortcut: a focused-element query that times out gives no role, so a password field then passes as plain text; typing stays allowed rather than broken.
            if let pid = app?.processIdentifier, let root = AXAccess.application(pid, timeout: 0.6),
               let focused = value(root, kAXFocusedUIElementAttribute), CFGetTypeID(focused) == AXUIElementGetTypeID() {
                element = (focused as! AXUIElement)
            }
        default:
            return nil
        }
        guard let element else { return ActionTarget(app: bundle) }
        let role = value(element, kAXRoleAttribute) as? String ?? ""
        var keys = [kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute, kAXHelpAttribute]
        if role == "AXStaticText" { keys.append(kAXValueAttribute) }
        var names = keys.compactMap { value(element, $0) as? String }.filter { !$0.isEmpty }
        // Web buttons often carry their label only in a child text node.
        if names.isEmpty, role == "AXButton" || role == "AXLink" {
            names = (value(element, kAXChildrenAttribute) as? [AXUIElement] ?? []).prefix(6)
                .compactMap { value($0, kAXValueAttribute) as? String }.filter { !$0.isEmpty }
        }
        return ActionTarget(app: bundle, role: role, subrole: value(element, kAXSubroleAttribute) as? String ?? "", names: names)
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
                let name = info[kCGWindowOwnerName as String] as? String ?? ""
                if name != "Dock" && name != "Window Server" { return nil }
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

    private static func value(_ element: AXUIElement, _ attribute: String) -> AnyObject? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, attribute as CFString, &out) == .success ? out : nil
    }
}
