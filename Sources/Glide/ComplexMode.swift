import AppKit

/// Long jobs done together with the user: a stronger model, file access, a session that keeps its
/// context, and the chat docked beside the work.
enum ComplexMode {
    static var on: Bool {
        get { UserDefaults.standard.bool(forKey: "complexMode") }
        set { UserDefaults.standard.set(newValue, forKey: "complexMode") }
    }

    static var model: String {
        get { UserDefaults.standard.string(forKey: "complexModel") ?? "opus" }
        set { UserDefaults.standard.set(newValue, forKey: "complexModel") }
    }

    static let effort = "medium"
    static let stepLimit = 1500
    static let fileTools = ["Read", "Write", "Edit", "Glob", "Grep"]
    static var folders: [String] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return ["Downloads", "Documents", "Desktop"].map { home.appendingPathComponent($0).path }
    }

    static func tools(adding base: String) -> String {
        var list = base.split(separator: ",").map(String.init)
        for tool in fileTools where !list.contains(tool) { list.append(tool) }
        return list.joined(separator: ",")
    }

    static let prompt = """


        Complex mode is on. This is a long job you do together with the user, who is watching in a chat panel beside \
        their work and can write to you at any time. These rules come on top of everything above.
        - Start by saying the job back as a short checklist: the goal, how many, which fields, what to skip, where the \
        result goes. Ask only about something that would change the result; otherwise start.
        - Read every file the user mentions first (Downloads, Documents and Desktop are open to you), and say how many \
        entries you read from it. If you cannot read it, say so and ask for a CSV or for it to be opened on screen.
        - Keep a task file at ~/.glide/tasks/<short-name>.md with the user's own instructions, the plan, what is done and \
        what is next. Update it as you go and re-read it after any interruption, new message or gap in your memory.
        - Save each result as soon as you have verified it, with where you saw it, in a file in ~/Downloads (CSV for \
        lists). Never hold results only in the conversation.
        - Before adding an item, check it against what the user said to skip and against what you already saved.
        - Record only what you saw on screen or in a file. Write "not found" for the rest; never guess a name, title, \
        company, email or number.
        - Do not stop because a page ended or one approach failed: scroll, paginate or change the search. Finish at the \
        number asked for, when there is provably no more, or when the user says stop. Report found against asked.
        - Every few steps write one short plain sentence about where you are ("12 of 25 found, 4 skipped as already in \
        your list"), then carry on without waiting.
        - A message from the user mid-job is a conversation: answer a question and keep going, apply a correction to the \
        plan and to what you already saved.
        - Work at a human pace on websites. On a captcha, login, usage limit or unusual-activity warning, stop and hand \
        it to the user; do not retry or work around it.
        - When done, give the count, what was skipped, anything you could not verify, and the file's path.
        """

    /// A request that reads like several instructions in one, where Quick mode tends to lose the thread.
    static func looksComplex(_ request: String) -> Bool {
        let text = spokenText(request, limit: 4000).lowercased()
        let words = text.split { !$0.isLetter && !$0.isNumber }
        if words.count >= 45 { return true }
        guard words.count >= 15 else { return false }
        let jobs = ["leads", "prospects", "list of", "every ", "each ", "all the", "spreadsheet", "research", "compare", "scrape", "collect"]
        let joins = ["and then", "also", "after that", "make sure", "ignore", "skip", "except", "but not"]
        return jobs.contains { text.contains($0) } && joins.contains { text.contains($0) }
    }

    enum Choice { case complex, quick }

    @MainActor static func suggest() -> Choice {
        let alert = NSAlert()
        alert.messageText = "This looks like a bigger task"
        alert.informativeText = "Complex mode uses a stronger model, remembers every step, can read files in your Downloads, Documents and Desktop, and opens a chat beside your work so you can guide it."
        alert.addButton(withTitle: "Use Complex mode")
        alert.addButton(withTitle: "Just do it")
        NSApp.activate(ignoringOtherApps: true)
        return alert.runModal() == .alertFirstButtonReturn ? .complex : .quick
    }
}
