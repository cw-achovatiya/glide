import AppKit
import ApplicationServices

enum Risk: String {
    case send = "send this"
    case post = "post this"
    case pay = "pay or place this order"
    case delete = "delete this"
}

/// What an action is about to land on: the control under a click, or the focused one for a key.
struct ActionTarget: Equatable {
    var app = ""
    var role = ""
    var subrole = ""
    var names: [String] = []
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

    private static let labels: [(Risk, String)] = [
        (.pay, #"^(pay\b.{0,25}|place (your )?order|buy now|order now|complete (purchase|order|payment)|confirm (and pay|payment|order|purchase)|submit (order|payment)|purchase)$"#),
        (.send, #"^(send\b.{0,25}|schedule send)$"#),
        (.post, #"^(post|publish|tweet|repost)( now| all| reply| comment)?$"#),
        (.delete, #"^((delete|erase)\b.{0,40}|empty (the )?(trash|bin)|.{0,30}permanently.{0,30})$"#),
    ]

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static func risk(ofLabel name: String) -> Risk? {
        // Web apps wrap shortcut hints in invisible direction marks.
        let clean = String(String.UnicodeScalarView(name.unicodeScalars.filter { $0.properties.generalCategory != .format }))
            .trimmingCharacters(in: .whitespacesAndNewlines)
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

    /// What the user's own words already permit, once each. Paying is never among them.
    static func granted(by request: String, askBeforeSending: Bool) -> Set<Risk> {
        if request.hasPrefix("(heard hands-free)") { return [] }
        if matches(request, #"\b(don'?t|do not|without|never|draft|before (it goes|sending|posting|you)|mat|nahi)\b"#) { return [] }
        var allowed: Set<Risk> = []
        if matches(request, #"\b(send|bhej\w*)\b"#) { allowed.insert(.send) }
        if matches(request, #"\b(post|publish|tweet)\b"#) { allowed.insert(.post) }
        if matches(request, #"\b(delete|erase|empty (the )?(trash|bin))\b"#) { allowed.insert(.delete) }
        if askBeforeSending { allowed.subtract([.send, .post]) }
        return allowed
    }
}

/// Checks each step before it runs, whatever the model decided about calling `confirm`.
final class SafetyGate {
    private static let takeoverGrace: TimeInterval = 1.5

    private let probe: (Action) async -> ActionTarget?
    private let askBeforeSending: () -> Bool
    private let now: () -> Date
    private let lock = NSLock()
    private var allowed: Set<Risk> = []
    private var approvedByUser = false
    private var halted = false
    private var actsRunning = 0
    private var lastAct: Date?
    private var asking = false

    init(probe: @escaping (Action) async -> ActionTarget? = { _ in nil },
         askBeforeSending: @escaping () -> Bool = { Prefs.askBeforeSending },
         now: @escaping () -> Date = Date.init) {
        self.probe = probe
        self.askBeforeSending = askBeforeSending
        self.now = now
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
        lock.withLock { actsRunning += 1 }
        defer {
            lock.withLock {
                actsRunning -= 1
                lastAct = now()
            }
        }
        return try await body()
    }

    func begin(request: String) {
        let grants = RiskRules.granted(by: request, askBeforeSending: askBeforeSending())
        lock.withLock {
            allowed = grants
            approvedByUser = false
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

    func userApproved() { lock.withLock { approvedByUser = true } }

    private func spend(_ risk: Risk) -> Bool {
        lock.withLock {
            if approvedByUser {
                approvedByUser = false
                return true
            }
            return allowed.remove(risk) != nil
        }
    }

    /// `label`: what Glide itself read on the control being clicked (an element list entry or OCR text). It counts
    /// as a button label when Accessibility finds nothing risky at that point, which it cannot in canvas and OCR-only apps.
    /// Returns the risk when a risky step was let through.
    @discardableResult
    func check(_ action: Action, label: String? = nil, ask: (String) async -> Bool) async throws -> Risk? {
        if lock.withLock({ halted }) { throw CancellationError() }
        switch action {
        case .click, .key: break
        default: return nil
        }
        let probed = await probe(action)
        var target = probed
        if let label, RiskRules.risk(of: action, on: probed) == nil {
            target = ActionTarget(app: probed?.app ?? "", role: "AXButton", names: [label])
        }
        guard let risk = RiskRules.risk(of: action, on: target) else { return nil }
        if case let .key(_, times) = action, times > 1 {
            throw GlideError("a key that can \(risk.rawValue) must be pressed once per step")
        }
        if spend(risk) { return risk }
        let name = target?.names.first { !$0.isEmpty }.map { " (“\(String($0.prefix(60)))”)" } ?? ""
        let ok = await asking { await ask("Glide is about to \(risk.rawValue)\(name). OK?") }
        try Task.checkCancellation()
        if lock.withLock({ halted }) { throw CancellationError() }
        guard ok else {
            throw GlideError("The user declined. Do not do it, by this or any other route. Leave things as they are and say what is left.")
        }
        guard await probe(action) == probed else {
            throw GlideError("the screen changed while waiting for the user's answer, so the step did not run. Look again.")
        }
        return risk
    }
}

enum AXProbe {
    static func target(for action: Action, on desktop: MacDesktop) async -> ActionTarget? {
        let app = await MainActor.run { NSWorkspace.shared.frontmostApplication }
        var element: AXUIElement?
        var bundle = app?.bundleIdentifier ?? ""
        switch action {
        case let .click(x, y, _, _, _):
            guard let p = desktop.screenRect(x: x, y: y, width: 0, height: 0)?.origin else { return nil }
            element = AXAccess.element(at: p, timeout: 0.6)
            guard element != nil else { return nil }
            var pid: pid_t = 0
            if let element, AXUIElementGetPid(element, &pid) == .success {
                bundle = NSRunningApplication(processIdentifier: pid)?.bundleIdentifier ?? bundle
            }
            element = element.map(control)
        case .key:
            if let pid = app?.processIdentifier, let root = AXAccess.application(pid, timeout: 0.6) {
                element = value(root, kAXFocusedUIElementAttribute).map { $0 as! AXUIElement }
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
