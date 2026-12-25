// The walk of open menus, popovers and sheets and the secure-field rule follow Freefall
// (app/Sources/FreefallClient/LiveSupport.swift, AX.swift, Elements.swift).
// Copyright (c) 2026 Freefall contributors. MIT License: permission is granted free of charge to use,
// copy, modify, merge, publish, distribute, sublicense and/or sell copies, provided this copyright
// notice and permission notice are included. The software is provided "as is", without warranty.

import AppKit
import ApplicationServices

/// Reads one app's numbered element table through Accessibility and keeps a handle per id,
/// so an id can be re-read right before acting on it. Only the app asked for is read; password
/// fields are listed without their value and nothing under them is walked.
final class ElementReader: @unchecked Sendable {
    static let maxNodes = 4000
    static let budget: TimeInterval = 0.15
    static let messagingTimeout: Float = 0.25

    private let lock = NSLock()
    private var last: ElementTable?
    /// The element behind each id, with the area it was visible in when it was read.
    /// `isGroup`: a web page's container that takes a press, listed as a button.
    private var refs: [Int: (ref: AXUIElement, clip: CGRect, isGroup: Bool)] = [:]
    private var pid: pid_t = 0
    private var bounds = CGRect.zero
    private var scale = 1.0
    private static let accessibilityTries = 3
    /// How often each app was asked for its accessibility tree; at the limit it is not asked again.
    private var asked: [pid_t: Int] = [:]

    /// The table of `pid`'s focused window and whatever is open on top of it, in pixels of the
    /// captured display (`bounds` in global points, `scale` pixels per point). Ids stay stable
    /// against the previous read of the same app; the diff says what changed since then.
    func read(pid: pid_t, bounds: CGRect, scale: Double) -> ElementDiff {
        let woke = enableAccessibility(pid: pid)
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "app"
        guard var walk = Walk(pid: pid, bounds: bounds, scale: scale) else {
            return ElementDiff(table: ElementTable(app: name, elements: []), added: [], removed: [], changed: [], before: 0)
        }
        walk.run()
        if woke, !Thread.isMainThread {
            // The toolbar is there at once; the page can take a second or two to be built.
            var reads = [(count: walk.found.count, web: walk.sawWebArea)]
            let limit = Date().addingTimeInterval(2)
            while !Self.isBuilt(reads), Date() < limit, !Task.isCancelled {
                Thread.sleep(forTimeInterval: 0.15)
                guard let again = Walk(pid: pid, bounds: bounds, scale: scale) else { break }
                again.run()
                walk = again
                reads.append((walk.found.count, walk.sawWebArea))
            }
        }
        let ordered = ElementTable.ordered(walk.found.map(\.element), cap: .max).elements
        let fresh = ElementTable(app: name, elements: ordered, truncated: walk.truncated)
        let selection = walk.focused.flatMap { Node($0).selectedText }

        return lock.withLock {
            let previous = self.pid == pid ? last : nil
            var diff = (previous ?? ElementTable(app: name, elements: [])).diff(to: fresh)
            // A walk that was cut short says nothing about what it did not reach, so those handles stay usable.
            if previous == nil || !walk.truncated || refs.count > Self.maxNodes { refs = [:] }
            for (i, e) in diff.table.elements.enumerated() {
                let found = walk.found[ordered[i].id]
                refs[e.id] = (found.ref, found.clip, found.isGroup)
                if let focused = walk.focused, CFEqual(focused, found.ref) { diff.table.focus = e.id }
            }
            diff.table.selection = selection
            last = diff.table
            self.pid = pid
            self.bounds = bounds
            self.scale = scale
            return diff
        }
    }

    var table: ElementTable? { lock.withLock { last } }

    /// The element behind `id` as it is now, read live; nil when it is gone or off the display.
    func reread(id: Int) -> UIElement? {
        guard let (ref, clip, isGroup, bounds, scale) = lock.withLock({ refs[id].map { ($0.ref, $0.clip, $0.isGroup, self.bounds, self.scale) } }) else { return nil }
        AXUIElementSetMessagingTimeout(ref, Self.messagingTimeout)
        let node = Node(ref)
        let groupRole = isGroup && Walk.isPressableGroup(node) ? "button" : nil
        guard let role = Walk.plainRole(node.role, subrole: node.subrole) ?? groupRole, let frame = node.frame,
              let rect = Self.pixels(frame, clip: clip, bounds: bounds, scale: scale)
        else { return nil }
        let name = Walk.name(of: node, role: role, deadline: Date().addingTimeInterval(0.5))
        return UIElement(id: id, role: role, name: name, value: nil, rect: rect, enabled: node.enabled)
    }

    /// The text a field holds now; nil for a password field, and where it cannot be read.
    func fieldValue(of id: Int) -> String? {
        guard let ref = lock.withLock({ refs[id]?.ref }) else { return nil }
        let node = Node(ref)
        return Walk.isSecure(role: node.role, subrole: node.subrole) ? nil : node.value
    }

    /// Gives the field the keyboard and selects `range` (UTF-16 units). False when the field did not take it.
    func select(_ range: NSRange, in id: Int) -> Bool {
        guard let ref = lock.withLock({ refs[id]?.ref }) else { return false }
        let node = Node(ref)
        guard !Walk.isSecure(role: node.role, subrole: node.subrole) else { return false }
        var wanted = CFRange(location: range.location, length: range.length)
        guard let value = AXValueCreate(.cfRange, &wanted) else { return false }
        AXUIElementSetAttributeValue(ref, kAXFocusedAttribute as CFString, kCFBooleanTrue)
        AXUIElementSetAttributeValue(ref, kAXSelectedTextRangeAttribute as CFString, value)
        guard let now = node.selectedRange else { return false }
        return now.location == wanted.location && now.length == wanted.length
    }

    /// Less of an element than this showing, each way, is a sliver nobody can use.
    private static let leastVisible: CGFloat = 6

    /// The visible part of `frame` in display pixels; nil when `clip` hides all or nearly all of it. Its centre need
    /// not be visible: a long document's text area is far taller than the window it scrolls in.
    static func pixels(_ frame: CGRect, clip: CGRect, bounds: CGRect, scale: Double) -> CGRect? {
        let r = frame.intersection(clip)
        guard frame.width > 1, frame.height > 1, !r.isNull,
              r.width >= min(leastVisible, frame.width), r.height >= min(leastVisible, frame.height)
        else { return nil }
        return CGRect(x: (r.minX - bounds.minX) * scale, y: (r.minY - bounds.minY) * scale,
                      width: r.width * scale, height: r.height * scale)
    }

    /// nil when `id` is still what the table listed; otherwise why it may not be used.
    func staleReason(id: Int) -> String? {
        guard let listed = table?.element(id: id) else { return "there is no element #\(id) in the current list" }
        return listed.staleReason(now: reread(id: id))
    }

    /// True when a click at `point` (global points) would land on something other than `id`: a window
    /// of another app, or another window of the same app (a sheet or panel) on top of it. A hit inside
    /// the element, or a hit test that fails, is not counted: the safety gate inspects whatever is there.
    func isCovered(id: Int, at point: CGPoint) -> Bool {
        guard let ref = lock.withLock({ refs[id]?.ref }) else { return true }
        guard let hit = AXAccess.element(at: point, timeout: Self.messagingTimeout) else { return false }
        var hitPID: pid_t = 0, refPID: pid_t = 0
        if AXUIElementGetPid(hit, &hitPID) == .success, AXUIElementGetPid(ref, &refPID) == .success, hitPID != refPID { return true }
        var node: AXUIElement? = hit
        for _ in 0..<12 {
            guard let n = node else { break }
            if CFEqual(n, ref) { return false }
            node = Node.single(n, kAXParentAttribute)
        }
        guard let hitWindow = Node.single(hit, kAXWindowAttribute), let refWindow = Node.single(ref, kAXWindowAttribute) else { return false }
        return !CFEqual(hitWindow, refWindow)
    }

    // MARK: Turning on accessibility in Chromium and Electron apps

    /// Browsers that may build their accessibility tree only when asked.
    private static let builtOnRequest: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "company.thebrowser.dia",
        "com.vivaldi.Vivaldi", "com.operasoftware.Opera", "com.operasoftware.OperaGX", "ai.perplexity.comet",
        "com.openai.atlas", "org.mozilla.firefox",
    ]

    /// Also its beta and developer channels, which add to the same id.
    private static func isOne(_ bundle: String, of browsers: Set<String>) -> Bool {
        browsers.contains { bundle == $0 || bundle.hasPrefix($0 + ".") }
    }

    /// Whether a page that was just asked for has been built: it is there, and no longer growing.
    static func isBuilt(_ reads: [(count: Int, web: Bool)]) -> Bool {
        guard reads.count > 1, let last = reads.last else { return false }
        return last.web && last.count == reads[reads.count - 2].count
    }

    /// Chromium and Electron build their accessibility tree only when asked. `AXManualAccessibility`
    /// is tried first because it has no side effects; `AXEnhancedUserInterface` is the fallback for
    /// browsers that ignore it, and it makes window moves and resizes animate or land wrong, so wrap
    /// those in `withEnhancedUIOff`. Every app is asked once per process, since one built on Chromium cannot be told
    /// by its name and the others refuse, and again on a later read when it was too busy to answer, as it often is
    /// while it launches. True when it is an app that now builds its tree.
    private func enableAccessibility(pid: pid_t) -> Bool {
        let tries = lock.withLock { () -> Int in
            defer { asked[pid] = Self.accessibilityTries }
            return asked[pid] ?? 0
        }
        guard tries < Self.accessibilityTries, pid != getpid(), let app = NSRunningApplication(processIdentifier: pid) else { return false }
        // Safari and the like need no asking, and would only be waited for here.
        let isBrowser = Self.isOne(app.bundleIdentifier ?? "", of: Self.builtOnRequest)
        let isElectron = app.bundleURL.map {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        } ?? false
        guard let root = AXAccess.application(pid, timeout: Self.messagingTimeout) else { return false }
        var answer = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        if answer != .success && isBrowser {
            answer = AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        if answer == .cannotComplete {
            lock.withLock { asked[pid] = tries + 1 }
            return false
        }
        // Some Electron versions do as asked and still answer with an error.
        guard answer == .success || isBrowser || isElectron else { return false }
        // Chromium starts building once something asks for a role.
        _ = Node(root)
        _ = Node.single(root, kAXFocusedWindowAttribute).map(Node.init)
        return true
    }

    /// Runs `body` (a window move or resize) with `AXEnhancedUserInterface` off, then puts it back.
    static func withEnhancedUIOff<T>(pid: pid_t, _ body: () -> T) -> T {
        guard let root = AXAccess.application(pid, timeout: messagingTimeout) else { return body() }
        let key = "AXEnhancedUserInterface" as CFString
        var current: CFTypeRef?
        let wasOn = AXUIElementCopyAttributeValue(root, key, &current) == .success && (current as? Bool) == true
        if wasOn { AXUIElementSetAttributeValue(root, key, kCFBooleanFalse) }
        defer { if wasOn { AXUIElementSetAttributeValue(root, key, kCFBooleanTrue) } }
        return body()
    }
}

/// The attributes the walk needs from one element, fetched in a single Accessibility call.
private struct Node {
    let ref: AXUIElement
    private let values: [CFTypeRef?]

    static let attributes = [
        kAXRoleAttribute, kAXSubroleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXPlaceholderValueAttribute,
        kAXHelpAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXEnabledAttribute, kAXChildrenAttribute,
        "AXContainsProtectedContent",
    ] as [CFString]

    init(_ ref: AXUIElement) {
        self.ref = ref
        // The timeout belongs to each element object, not to its app; without it a hung app stalls each read for seconds.
        AXUIElementSetMessagingTimeout(ref, ElementReader.messagingTimeout)
        var out: CFArray?
        guard AXUIElementCopyMultipleAttributeValues(ref, Self.attributes as CFArray, [], &out) == .success,
              let array = out as? [CFTypeRef], array.count == Self.attributes.count
        else {
            values = Array(repeating: nil, count: Self.attributes.count)
            return
        }
        // A missing attribute comes back as an AXValue holding the error.
        values = array.map { v in
            CFGetTypeID(v) == AXValueGetTypeID() && AXValueGetType(v as! AXValue) == .axError ? nil : v
        }
    }

    private func string(_ i: Int) -> String { values[i] as? String ?? "" }
    var role: String { string(0) }
    /// A field that says it holds protected text counts as a password field, whatever it calls itself.
    var subrole: String {
        let protected = values[10] as? Bool == true && ["AXTextField", "AXTextArea", "AXComboBox"].contains(role)
        return protected ? "AXSecureTextField" : string(1)
    }
    var title: String { string(2) }
    var label: String { string(3) }
    var placeholder: String { string(4) }
    var help: String { string(5) }
    var enabled: Bool { values[8] as? Bool ?? true }
    var children: [AXUIElement] { values[9] as? [AXUIElement] ?? [] }

    var frame: CGRect? {
        guard let p = values[6], let s = values[7],
              CFGetTypeID(p) == AXValueGetTypeID(), CFGetTypeID(s) == AXValueGetTypeID()
        else { return nil }
        var origin = CGPoint.zero, size = CGSize.zero
        guard AXValueGetValue(p as! AXValue, .cgPoint, &origin), AXValueGetValue(s as! AXValue, .cgSize, &size) else { return nil }
        return CGRect(origin: origin, size: size)
    }

    var value: String? {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, kAXValueAttribute as CFString, &out) == .success else { return nil }
        if let s = out as? String { return s }
        return (out as? NSNumber)?.stringValue
    }

    var selectedRange: CFRange? {
        var out: CFTypeRef?
        var range = CFRange()
        guard AXUIElementCopyAttributeValue(ref, kAXSelectedTextRangeAttribute as CFString, &out) == .success, let v = out,
              CFGetTypeID(v) == AXValueGetTypeID(), AXValueGetValue(v as! AXValue, .cfRange, &range)
        else { return nil }
        return range
    }

    /// The first part of what is selected in here; nil in a password field.
    var selectedText: String? {
        guard !Walk.isSecure(role: role, subrole: subrole) else { return nil }
        // A whole book can be selected, and all of it would be copied over.
        if let length = selectedRange?.length, length < 1 || length > 20_000 { return nil }
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, kAXSelectedTextAttribute as CFString, &out) == .success, let text = out as? String, !text.isEmpty
        else { return nil }
        return String(text.prefix(500))
    }

    static func list(_ ref: AXUIElement, _ attribute: String) -> [AXUIElement] {
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, attribute as CFString, &out) == .success else { return [] }
        return out as? [AXUIElement] ?? []
    }

    static func single(_ ref: AXUIElement, _ attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(ref, ElementReader.messagingTimeout)
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, attribute as CFString, &out) == .success, let v = out,
              CFGetTypeID(v) == AXUIElementGetTypeID()
        else { return nil }
        return (v as! AXUIElement)
    }
}

/// The order a window's elements are read in: a long list scrolled out of view must not use up the time before the
/// buttons after it are reached.
enum WalkOrder {
    /// Visits `roots` and what `visit` returns for each, depth first; the children of an off-screen one wait until the
    /// rest is done. False when `limit` or the time ran out before everything on screen was read.
    static func run<N>(_ roots: [N], limit: Int, expired: () -> Bool, visit: (N) -> (children: [N], offscreen: Bool)) -> Bool {
        var now = Array(roots.reversed()), later: [N] = []
        var seen = 0
        while true {
            let isLater = now.isEmpty
            guard let node = now.popLast() ?? later.popLast() else { return true }
            guard seen < limit, !expired() else { return isLater }
            seen += 1
            let (children, offscreen) = visit(node)
            if isLater || offscreen { later += children.reversed() } else { now += children.reversed() }
        }
    }

    static func isOffscreen(_ frame: CGRect, clip: CGRect) -> Bool {
        frame.width > 2 && frame.height > 2 && !frame.intersects(clip)
    }
}

private final class Walk {
    private(set) var found: [(element: UIElement, ref: AXUIElement, clip: CGRect, isGroup: Bool)] = []
    private(set) var truncated = false
    private(set) var sawWebArea = false
    private(set) var focused: AXUIElement?
    private var groupsAsked = 0
    private var deadline = Date.distantFuture
    private let root: AXUIElement
    private let bounds: CGRect
    private let scale: Double

    init?(pid: pid_t, bounds: CGRect, scale: Double) {
        guard let app = AXAccess.application(pid, timeout: ElementReader.messagingTimeout) else { return nil }
        root = app
        self.bounds = bounds
        self.scale = scale
    }

    private static let roles: [String: String] = [
        "AXButton": "button", "AXTextField": "text field", "AXTextArea": "text area", "AXSearchField": "search field",
        "AXComboBox": "combo box", "AXLink": "link", "AXMenuItem": "menu item", "AXMenuBarItem": "menu",
        "AXCheckBox": "checkbox", "AXRadioButton": "radio button", "AXPopUpButton": "pop-up button",
        "AXMenuButton": "menu button", "AXTab": "tab", "AXDisclosureTriangle": "disclosure", "AXSlider": "slider",
        "AXIncrementor": "stepper", "AXCell": "cell", "AXRow": "row", "AXStaticText": "text", "AXImage": "image",
        "AXHeading": "heading",
    ]
    private static let textEntry: Set<String> = ["AXTextField", "AXTextArea", "AXSearchField", "AXComboBox"]

    static func plainRole(_ role: String, subrole: String) -> String? {
        if isSecure(role: role, subrole: subrole) { return "password field" }
        if subrole == "AXTabButton" { return "tab" }
        if subrole == "AXSwitch" { return "switch" }
        return roles[role]
    }

    static func isSecure(role: String, subrole: String) -> Bool {
        role == "AXSecureTextField" || subrole == "AXSecureTextField"
    }

    static func layer(role: String, subrole: String) -> String? {
        switch role {
        case "AXMenu": return "menu"
        case "AXPopover": return "popover"
        case "AXSheet": return "sheet"
        case "AXDialog": return "dialog"
        default:
            let dialogs: Set<String> = ["AXDialog", "AXSystemDialog", "AXApplicationDialog", "AXApplicationAlertDialog"]
            return dialogs.contains(subrole) ? "dialog" : nil
        }
    }

    /// Table cells are left out: the text in them is listed already, and naming both would crowd out the buttons.
    private static let namedByContent: Set<String> = [
        "button", "link", "checkbox", "switch", "radio button", "tab", "row", "pop-up button", "menu button",
    ]

    /// Title, description, placeholder or tooltip; static text is named by its text, and controls often only by
    /// the text and icons inside them.
    static func name(of n: Node, role: String, deadline: Date) -> String {
        if role == "text" { return n.value ?? "" }
        let own = [n.title, n.label, n.placeholder, n.help].first { !$0.isEmpty } ?? ""
        guard own.isEmpty, namedByContent.contains(role) else { return own }
        return innerName(of: n, deadline: deadline)
    }

    private static func innerName(of n: Node, deadline: Date) -> String {
        var parts: [String] = []
        var left = 24
        func gather(_ refs: [AXUIElement], depth: Int) {
            for ref in refs {
                guard left > 0, Date() < deadline else { return }
                left -= 1
                let child = Node(ref)
                if isSecure(role: child.role, subrole: child.subrole) || textEntry.contains(child.role) { continue }
                let part = (child.role == "AXStaticText" ? child.value : nil) ?? [child.title, child.label].first { !$0.isEmpty } ?? ""
                if part.isEmpty {
                    if depth < 3 { gather(child.children, depth: depth + 1) }
                } else if !parts.contains(part) {
                    parts.append(part)
                }
            }
        }
        gather(n.children, depth: 1)
        // Half a name would read as a changed label the next time.
        return Date() < deadline ? String(parts.joined(separator: " ").prefix(120)) : ""
    }

    static func isPressableGroup(_ n: Node) -> Bool {
        guard n.role == "AXGroup" || n.role == "AXUnknown" else { return false }
        var actions: CFArray?
        return AXUIElementCopyActionNames(n.ref, &actions) == .success && (actions as? [String])?.contains(kAXPressAction) == true
    }

    /// The children worth walking. A long table is asked for the rows it shows instead of all it has.
    private static func children(of n: Node) -> [AXUIElement] {
        let all = n.children
        guard all.count > 50, ["AXTable", "AXOutline", "AXList"].contains(n.role) else { return all }
        let visible = Node.list(n.ref, n.role == "AXList" ? kAXVisibleChildrenAttribute : kAXVisibleRowsAttribute)
        guard !visible.isEmpty else { return all }
        return [Node.single(n.ref, kAXHeaderAttribute)].compactMap { $0 } + visible
    }

    private struct Item {
        let ref: AXUIElement
        let clip: CGRect
        let layer: String?
        var inWeb = false
    }

    func run() {
        let window = Node.single(root, kAXFocusedWindowAttribute) ?? Node.single(root, kAXMainWindowAttribute)
        let overlays = openOverlays(window: window)
        let roots = overlays.map { Item(ref: $0.ref, clip: bounds, layer: $0.layer) } + (window.map { [Item(ref: $0, clip: bounds, layer: nil)] } ?? [])
        let deadline = Date().addingTimeInterval(ElementReader.budget)
        self.deadline = deadline
        let finished = WalkOrder.run(roots, limit: ElementReader.maxNodes, expired: { Date() >= deadline }) { item in
            let isOverlayRoot = overlays.contains { CFEqual($0.ref, item.ref) }
            if isOverlayRoot && item.layer == nil { return ([], false) }  // walked from its own entry
            return visit(item)
        }
        truncated = !finished
        dropDoubledGroups()
    }

    private func visit(_ item: Item) -> (children: [Item], offscreen: Bool) {
        let n = Node(item.ref)
        let layer = Self.layer(role: n.role, subrole: n.subrole) ?? item.layer
        if n.role == "AXWebArea" { sawWebArea = true }
        let inWeb = item.inWeb || n.role == "AXWebArea"
        guard let frame = n.frame else {
            return (Self.children(of: n).map { Item(ref: $0, clip: item.clip, layer: layer, inWeb: inWeb) }, false)
        }
        if Self.isSecure(role: n.role, subrole: n.subrole) {
            add(n, role: "password field", frame: frame, clip: item.clip, layer: layer, value: nil)
            return ([], false)
        }
        let offscreen = WalkOrder.isOffscreen(frame, clip: item.clip)
        if offscreen, n.role == "AXRow" || n.role == "AXCell" { return ([], true) }
        var clip = item.clip
        if n.role == "AXWindow" || n.role == "AXScrollArea" || layer != nil && layer != item.layer {
            clip = clip.intersection(frame)
        }
        if clip.isNull || clip.isEmpty { return ([], offscreen) }
        if let role = Self.plainRole(n.role, subrole: n.subrole) {
            add(n, role: role, frame: frame, clip: clip, layer: layer, value: role == "text" ? nil : n.value)
        } else if inWeb, !offscreen {
            addGroup(n, frame: frame, clip: clip, layer: layer)
        }
        if Self.textEntry.contains(n.role) || n.role == "AXStaticText" { return ([], offscreen) }
        return (Self.children(of: n).map { Item(ref: $0, clip: clip, layer: layer, inWeb: inWeb) }, offscreen)
    }

    private func add(_ n: Node, role: String, frame: CGRect, clip: CGRect, layer: String?, value: String?, isGroup: Bool = false) {
        guard let rect = ElementReader.pixels(frame, clip: clip, bounds: bounds, scale: scale) else { return }
        let name = Self.name(of: n, role: role, deadline: deadline)
        let element = UIElement(id: found.count, role: role, name: name, value: value, rect: rect, enabled: n.enabled, layer: layer)
        let listed = !name.isEmpty || !(value ?? "").isEmpty || role == "password field"
        if listed { found.append((element, n.ref, clip, isGroup)) }
    }

    /// Many buttons on web pages are plain containers that take a press. A large one is a whole section, not a button.
    private func addGroup(_ n: Node, frame: CGRect, clip: CGRect, layer: String?) {
        let shown = frame.intersection(clip)
        guard n.role == "AXGroup" || n.role == "AXUnknown", groupsAsked < 150, !shown.isNull, shown.width <= 500, shown.height <= 150 else { return }
        groupsAsked += 1
        if Self.isPressableGroup(n) { add(n, role: "button", frame: frame, clip: clip, layer: layer, value: nil, isGroup: true) }
    }

    /// A container around a real button of the same name is the same thing twice. What is inside it comes after it.
    private func dropDoubledGroups() {
        guard found.contains(where: \.isGroup) else { return }
        let kept = found.indices.filter { i in
            let outer = found[i]
            guard outer.isGroup else { return true }
            return !found[(i + 1)...].contains {
                $0.element.isActionable && $0.element.name == outer.element.name && outer.element.rect.insetBy(dx: -1, dy: -1).contains($0.element.rect)
            }
        }
        found = kept.enumerated().map { id, i in
            var entry = found[i]
            entry.element.id = id
            return entry
        }
    }

    /// Menus, popovers, sheets and dialogs that are open now, found with a few reads and no walk:
    /// context and pop-up menus on the app, sheets and popovers in the window, the open menu-bar
    /// menu, and the container the focus sits in. Closed menus have no frame and are skipped.
    private func openOverlays(window: AXUIElement?) -> [(ref: AXUIElement, layer: String)] {
        var out: [(ref: AXUIElement, layer: String)] = []
        func add(_ ref: AXUIElement) {
            let n = Node(ref)
            guard let layer = Self.layer(role: n.role, subrole: n.subrole), let f = n.frame, f.width > 1, f.height > 1,
                  !out.contains(where: { CFEqual($0.ref, ref) })
            else { return }
            out.append((ref, layer))
        }
        Node(root).children.forEach(add)
        if let window { Node(window).children.forEach(add) }
        if let bar = Node.single(root, kAXMenuBarAttribute) {
            for item in Node(bar).children where Self.isSelected(item) { Node(item).children.forEach(add) }
        }
        focused = Node.single(root, kAXFocusedUIElementAttribute)
        var p = focused
        for _ in 0..<16 {
            guard let ref = p else { break }
            let n = Node(ref)
            if Self.layer(role: n.role, subrole: n.subrole) != nil {
                add(ref)
                break
            }
            if n.role == "AXApplication" || n.role == "AXWindow" { break }
            p = Node.single(ref, kAXParentAttribute)
        }
        return out
    }

    private static func isSelected(_ ref: AXUIElement) -> Bool {
        AXUIElementSetMessagingTimeout(ref, ElementReader.messagingTimeout)
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(ref, kAXSelectedAttribute as CFString, &out) == .success && (out as? Bool) == true
    }
}

/// A menu command named by its path, such as "File > Export > PDF".
enum MenuPath {
    static func parse(_ path: String) throws -> [String] {
        let parts = path.components(separatedBy: ">").map { $0.trimmingCharacters(in: .whitespaces) }
        guard (2...6).contains(parts.count), !parts.contains("") else { throw GlideError("'path' must look like \"File > Export > PDF\"") }
        return parts
    }

    /// The one title that is `want`: exactly, or else ignoring case and the dots that end a title.
    static func match(_ want: String, in titles: [String]) throws -> Int {
        func plain(_ s: String) -> String {
            s.replacingOccurrences(of: "…", with: "").replacingOccurrences(of: "...", with: "").trimmingCharacters(in: .whitespaces).lowercased()
        }
        let exact = titles.indices.filter { titles[$0] == want }
        let found = exact.isEmpty ? titles.indices.filter { plain(titles[$0]) == plain(want) } : exact
        func quoted(_ s: String) -> String { "\"\(ElementTable.clean(s, limit: 40))\"" }
        if found.count == 1, let only = found.first { return only }
        guard found.isEmpty else {
            throw GlideError("\(found.count) menu items fit \(quoted(want)) (\(found.prefix(5).map { quoted(titles[$0]) }.joined(separator: ", "))), so none was chosen")
        }
        let there = titles.filter { !$0.isEmpty }.prefix(15).map(quoted).joined(separator: ", ")
        throw GlideError("there is no \(quoted(want)) in that menu. It has: \(there.isEmpty ? "nothing Glide can read" : there)")
    }

    struct Found {
        let item: AXUIElement
        let titles: [String]
        /// Where the menu it is in sits in the menu bar, in global points.
        let bar: CGRect

        /// Whether the app got the command. One that opens a dialog often answers late.
        func press() -> Bool {
            AXUIElementSetMessagingTimeout(item, 1)
            return SilentPress.took(AXUIElementPerformAction(item, kAXPressAction as CFString))
        }
    }

    /// Reads the closed menus of `pid` level by level. The Apple menu, which holds Shut Down and Log Out, is left out.
    static func find(_ path: [String], pid: pid_t) throws -> Found {
        guard let root = AXAccess.application(pid, timeout: ElementReader.messagingTimeout),
              let bar = Node.single(root, kAXMenuBarAttribute)
        else { throw GlideError("this app's menus cannot be read; use the screen") }
        let deadline = Date().addingTimeInterval(2)
        var level = Array(Node(bar).children.dropFirst())
        var titles: [String] = []
        var place = CGRect.null
        var seen = 0
        for (depth, want) in path.enumerated() {
            var nodes: [Node] = []
            for ref in level {
                seen += 1
                guard seen <= 400, Date() < deadline else { throw GlideError("this app's menus are too long or too slow to read; use the screen") }
                nodes.append(Node(ref))
            }
            let node = nodes[try match(want, in: nodes.map(\.title))]
            titles.append(node.title)
            if depth == 0 { place = node.frame ?? .null }
            guard node.enabled else { throw GlideError("\"\(ElementTable.clean(node.title, limit: 40))\" is switched off in the menu right now") }
            if depth == path.count - 1 { return Found(item: node.ref, titles: titles, bar: place) }
            level = node.children.flatMap { Node($0).children }
        }
        throw GlideError("that menu item was not found")
    }
}

/// `Glide --eval-elements` reads the element list of every open app and prints counts and timing only,
/// never names or values, to show where the list is good enough to click by.
@MainActor
func runElementsEval() async -> Bool {
    guard AXIsProcessTrusted() else {
        print("Accessibility is off for this process; run it through /Applications/Glide.app")
        return false
    }
    let bounds = CGDisplayBounds(CGMainDisplayID())
    let scale = frameScale(for: bounds.size)
    let reader = ElementReader()
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
        _ = reader.read(pid: app.processIdentifier, bounds: bounds, scale: scale)
        let start = Date()
        let table = reader.read(pid: app.processIdentifier, bounds: bounds, scale: scale).table
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let named = table.elements.filter { $0.isActionable && !$0.name.isEmpty }.count
        print("\(app.localizedName ?? "?"): listed \(table.listed.elements.count) of \(table.elements.count), named controls \(named), "
            + "~\(table.text.count / 4) tokens, \(ms) ms\(table.truncated ? ", cut short" : "")\(table.isThin ? ", THIN" : "")")
    }
    return true
}
