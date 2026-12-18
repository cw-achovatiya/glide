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
    private var refs: [Int: AXUIElement] = [:]
    private var pid: pid_t = 0
    private var bounds = CGRect.zero
    private var scale = 1.0
    private var enabledPIDs = Set<pid_t>()

    /// The table of `pid`'s focused window and whatever is open on top of it, in pixels of the
    /// captured display (`bounds` in global points, `scale` pixels per point). Ids stay stable
    /// against the previous read of the same app; the diff says what changed since then.
    func read(pid: pid_t, bounds: CGRect, scale: Double) -> ElementDiff {
        enableAccessibility(pid: pid)
        let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "app"
        guard let walk = Walk(pid: pid, bounds: bounds, scale: scale) else {
            return ElementDiff(table: ElementTable(app: name, elements: []), added: [], removed: [], changed: [], before: 0)
        }
        walk.run()
        let ordered = ElementTable.ordered(walk.found.map(\.element))
        let fresh = ElementTable(app: name, elements: ordered.elements, truncated: ordered.cut || walk.truncated)

        return lock.withLock {
            let previous = self.pid == pid ? last : nil
            let diff = (previous ?? ElementTable(app: name, elements: [])).diff(to: fresh)
            refs = [:]
            for (i, e) in diff.table.elements.enumerated() {
                refs[e.id] = walk.found[ordered.elements[i].id].ref
            }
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
        guard let (ref, bounds, scale) = lock.withLock({ refs[id].map { ($0, self.bounds, self.scale) } }) else { return nil }
        AXUIElementSetMessagingTimeout(ref, Self.messagingTimeout)
        let node = Node(ref)
        guard let role = Walk.plainRole(node.role, subrole: node.subrole), let frame = node.frame,
              let rect = Walk.pixels(frame, clip: bounds, bounds: bounds, scale: scale)
        else { return nil }
        return UIElement(id: id, role: role, name: Walk.name(of: node, role: role), value: nil, rect: rect, enabled: node.enabled)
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
        guard let ref = lock.withLock({ refs[id] }) else { return true }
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

    private static let browsers: Set<String> = [
        "com.google.Chrome", "com.google.Chrome.beta", "com.google.Chrome.canary", "org.chromium.Chromium",
        "com.brave.Browser", "com.microsoft.edgemac", "company.thebrowser.Browser", "com.vivaldi.Vivaldi",
        "com.operasoftware.Opera", "org.mozilla.firefox",
    ]

    /// Chromium and Electron build their accessibility tree only when asked. `AXManualAccessibility`
    /// is tried first because it has no side effects; `AXEnhancedUserInterface` is the fallback for
    /// browsers that ignore it, and it makes window moves and resizes animate or land wrong, so wrap
    /// those in `withEnhancedUIOff`. Asked once per process, with a short wait the first time.
    private func enableAccessibility(pid: pid_t) {
        let first = lock.withLock { enabledPIDs.insert(pid).inserted }
        guard first, let app = NSRunningApplication(processIdentifier: pid) else { return }
        let isBrowser = Self.browsers.contains(app.bundleIdentifier ?? "")
        let isElectron = app.bundleURL.map {
            FileManager.default.fileExists(atPath: $0.appendingPathComponent("Contents/Frameworks/Electron Framework.framework").path)
        } ?? false
        guard isBrowser || isElectron else { return }
        guard let root = AXAccess.application(pid, timeout: Self.messagingTimeout) else { return }
        let manual = AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue) == .success
        if !manual && isBrowser {
            AXUIElementSetAttributeValue(root, "AXEnhancedUserInterface" as CFString, kCFBooleanTrue)
        }
        Thread.sleep(forTimeInterval: 0.3)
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
    var subrole: String { string(1) }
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

    static func single(_ ref: AXUIElement, _ attribute: String) -> AXUIElement? {
        AXUIElementSetMessagingTimeout(ref, ElementReader.messagingTimeout)
        var out: CFTypeRef?
        guard AXUIElementCopyAttributeValue(ref, attribute as CFString, &out) == .success, let v = out,
              CFGetTypeID(v) == AXUIElementGetTypeID()
        else { return nil }
        return (v as! AXUIElement)
    }
}

private final class Walk {
    private(set) var found: [(element: UIElement, ref: AXUIElement)] = []
    private(set) var truncated = false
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

    /// Title, description, placeholder or tooltip; static text is named by its text, and web
    /// buttons and links often only by the text inside them.
    static func name(of n: Node, role: String) -> String {
        if role == "text" { return n.value ?? "" }
        let own = [n.title, n.label, n.placeholder, n.help].first { !$0.isEmpty } ?? ""
        guard own.isEmpty, role == "button" || role == "link" else { return own }
        return n.children.prefix(3).compactMap { Node($0).value }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    /// Frame in display pixels, clipped to `clip`; nil when its centre is not inside `clip`.
    static func pixels(_ frame: CGRect, clip: CGRect, bounds: CGRect, scale: Double) -> CGRect? {
        guard frame.width > 1, frame.height > 1, clip.contains(CGPoint(x: frame.midX, y: frame.midY)) else { return nil }
        let r = frame.intersection(clip)
        return CGRect(x: (r.minX - bounds.minX) * scale, y: (r.minY - bounds.minY) * scale,
                      width: r.width * scale, height: r.height * scale)
    }

    func run() {
        let window = Node.single(root, kAXFocusedWindowAttribute) ?? Node.single(root, kAXMainWindowAttribute)
        let overlays = openOverlays(window: window)
        var stack: [(ref: AXUIElement, clip: CGRect, layer: String?)] = window.map { [($0, bounds, nil)] } ?? []
        stack += overlays.reversed().map { ($0.ref, bounds, $0.layer) }
        let deadline = Date().addingTimeInterval(ElementReader.budget)
        var seen = 0
        while let (ref, inherited, parentLayer) = stack.popLast() {
            guard seen < ElementReader.maxNodes, Date() < deadline else {
                truncated = true
                return
            }
            seen += 1
            let isOverlayRoot = overlays.contains { CFEqual($0.ref, ref) }
            if isOverlayRoot && parentLayer == nil { continue }  // walked from its own entry
            let n = Node(ref)
            let layer = Self.layer(role: n.role, subrole: n.subrole) ?? parentLayer
            guard let frame = n.frame else {
                push(n.children, clip: inherited, layer: layer, onto: &stack)
                continue
            }
            if Self.isSecure(role: n.role, subrole: n.subrole) {
                add(n, role: "password field", frame: frame, clip: inherited, layer: layer, value: nil)
                continue
            }
            var clip = inherited
            if n.role == "AXWindow" || n.role == "AXScrollArea" || layer != nil && layer != parentLayer {
                clip = clip.intersection(frame)
            }
            if clip.isNull || clip.isEmpty { continue }
            if let role = Self.plainRole(n.role, subrole: n.subrole) {
                add(n, role: role, frame: frame, clip: clip, layer: layer, value: role == "text" ? nil : n.value)
            }
            if !Self.textEntry.contains(n.role) && n.role != "AXStaticText" {
                push(n.children, clip: clip, layer: layer, onto: &stack)
            }
        }
    }

    private func push(_ children: [AXUIElement], clip: CGRect, layer: String?,
                      onto stack: inout [(ref: AXUIElement, clip: CGRect, layer: String?)]) {
        stack += children.reversed().map { ($0, clip, layer) }
    }

    private func add(_ n: Node, role: String, frame: CGRect, clip: CGRect, layer: String?, value: String?) {
        guard let rect = Self.pixels(frame, clip: clip, bounds: bounds, scale: scale) else { return }
        let name = Self.name(of: n, role: role)
        let element = UIElement(id: found.count, role: role, name: name, value: value, rect: rect, enabled: n.enabled, layer: layer)
        let listed = !name.isEmpty || !(value ?? "").isEmpty || role == "password field"
        if listed { found.append((element, n.ref)) }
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
        var p = Node.single(root, kAXFocusedUIElementAttribute)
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

/// `Glide --eval-elements` reads the element list of every open app and prints counts and timing only,
/// never names or values, to show where the list is good enough to click by.
@MainActor
func runElementsEval() async -> Bool {
    guard AXIsProcessTrusted() else {
        print("Accessibility is off for this process; run it through /Applications/Glide.app")
        return false
    }
    let bounds = CGDisplayBounds(CGMainDisplayID())
    let scale = min(1, frameLongEdge / max(bounds.width, bounds.height))
    let reader = ElementReader()
    for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
        _ = reader.read(pid: app.processIdentifier, bounds: bounds, scale: scale)
        let start = Date()
        let table = reader.read(pid: app.processIdentifier, bounds: bounds, scale: scale).table
        let ms = Int(Date().timeIntervalSince(start) * 1000)
        let named = table.elements.filter { $0.isActionable && !$0.name.isEmpty }.count
        print("\(app.localizedName ?? "?"): listed \(table.elements.count), named controls \(named), "
            + "~\(table.text.count / 4) tokens, \(ms) ms\(table.truncated ? ", cut short" : "")\(table.isThin ? ", THIN" : "")")
    }
    return true
}
