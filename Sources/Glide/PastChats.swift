import SwiftUI

/// A chat that ended when a new one was started.
struct PastChat: Identifiable, Equatable {
    /// Its file name.
    let id: String
    let date: Date
    let turns: [ChatLog.Turn]
    let title: String
    /// What a search looks through: the requests and replies, in lower case.
    let words: String

    init(id: String, date: Date, turns: [ChatLog.Turn]) {
        self.id = id
        self.date = date
        self.turns = turns
        let real = turns.filter { $0.notice != true }
        title = real.first.map { spokenText($0.request).split(whereSeparator: \.isNewline).joined(separator: " ") } ?? "Chat"
        let said = real.map { turn in
            guard case .replied(let reply) = turn.outcome else { return turn.request }
            return turn.request + "\n" + reply
        }
        // Enough to find a chat by; a few huge pasted texts must not slow the search box down.
        words = String(said.joined(separator: "\n").prefix(20_000)).lowercased()
    }

    /// Every word typed is somewhere in the chat.
    func matches(_ search: String) -> Bool {
        search.lowercased().split(whereSeparator: \.isWhitespace).allSatisfy { words.contains($0) }
    }
}

/// Earlier chats on disk, one file each. Everything here reads or writes files, so not for the main thread.
enum PastChats {
    static let keep = 30

    /// The time comes first in the name, in milliseconds, so names sort by age.
    /// `reopening`: the past chat about to be opened, which must not be the one that makes room.
    @discardableResult
    static func add(_ turns: [ChatLog.Turn], in folder: URL, at date: Date = Date(), reopening: String? = nil) -> Bool {
        guard turns.contains(where: { $0.notice != true }), let data = try? JSONEncoder().encode(turns) else { return false }
        let fm = FileManager.default
        try? fm.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let name = String(format: "%013lld", Int64(date.timeIntervalSince1970 * 1000)) + "-" + UUID().uuidString + ".json"
        guard fm.createFile(atPath: folder.appendingPathComponent(name).path, contents: data, attributes: [.posixPermissions: 0o600]) else { return false }
        for old in names(in: folder).dropFirst(keep) where old != reopening { remove(old, in: folder) }
        return true
    }

    /// Newest first. A chat this version cannot read is left out, and left on disk.
    static func load(in folder: URL) -> [PastChat] {
        names(in: folder).prefix(keep).compactMap { name in
            guard let stamp = Double(name.prefix(13)), let data = try? Data(contentsOf: folder.appendingPathComponent(name)),
                  let turns = try? JSONDecoder().decode([ChatLog.Turn].self, from: data) else { return nil }
            return PastChat(id: name, date: Date(timeIntervalSince1970: stamp / 1000), turns: turns)
        }
    }

    /// Deletes the chat, and the files its messages carried unless it was opened again and still needs them.
    static func remove(_ name: String, in folder: URL, keepingFiles: Bool = false) {
        guard isOwn(name) else { return }
        let url = folder.appendingPathComponent(name)
        let files = keepingFiles ? [] : Attachments.named(in: url) ?? []
        guard (try? FileManager.default.removeItem(at: url)) != nil else { return }
        Attachments.remove(Array(files), in: folder.deletingLastPathComponent().appendingPathComponent("attachments"))
    }

    /// For "Delete activity": every past chat, and a damaged one that was set aside. Its attachments are deleted with
    /// all the others. False when something could not be deleted.
    static func removeAll(in home: URL = Journal.home) -> Bool {
        let fm = FileManager.default
        let folder = home.appendingPathComponent("chats")
        let gone = !fm.fileExists(atPath: folder.path) || (try? fm.removeItem(at: folder)) != nil
        return DamagedFile.copies(of: home.appendingPathComponent("chat.json")).reduce(gone) { ok, url in
            (try? fm.removeItem(at: url)) != nil && ok
        }
    }

    /// Deletes attachments that no chat names: not the current one, a past one or a damaged one that was set aside.
    /// Does nothing when one of them cannot be read.
    static func tidyAttachments(besides current: Set<String>, chat: URL) {
        let home = chat.deletingLastPathComponent()
        let folder = home.appendingPathComponent("chats")
        var kept = current
        for url in names(in: folder).map({ folder.appendingPathComponent($0) }) + DamagedFile.copies(of: chat) {
            guard let named = Attachments.named(in: url) else { return }
            kept.formUnion(named)
        }
        Attachments.removeAll(except: kept, in: home.appendingPathComponent("attachments"))
    }

    private static func names(in folder: URL) -> [String] {
        ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter(isOwn).sorted(by: >)
    }

    private static func isOwn(_ name: String) -> Bool {
        name.range(of: #"^\d{13}-[0-9A-F-]{36}\.json$"#, options: .regularExpression) != nil
    }
}

/// A saved file Glide cannot understand is moved aside, never written over: it may be from a newer Glide.
enum DamagedFile {
    /// Keeps the newest one only. False when it could not be moved, and then it must not be written over.
    static func setAside(_ url: URL, at date: Date = Date()) -> Bool {
        let older = copies(of: url)
        let copy = url.appendingPathExtension("damaged-\(Int64(date.timeIntervalSince1970 * 1000))")
        guard (try? FileManager.default.moveItem(at: url, to: copy)) != nil else { return false }
        for old in older { try? FileManager.default.removeItem(at: old) }
        return true
    }

    static func copies(of url: URL) -> [URL] {
        let folder = url.deletingLastPathComponent()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
        return names.filter { $0.hasPrefix(url.lastPathComponent + ".damaged-") }.map { folder.appendingPathComponent($0) }
    }
}

/// The list behind the clock button in the chat header. Opening a chat shows it to read; "Continue this chat" makes it
/// the current one. One size in every state.
struct PastChatsView: View {
    @ObservedObject var log: ChatLog
    let resume: (PastChat) -> Void
    @State private var chats: [PastChat]?
    @State private var search = ""
    @State private var reading: PastChat?
    /// The chat whose Delete was clicked once.
    @State private var deleting: PastChat.ID?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let reading { reader(reading) } else { list }
        }
        .frame(width: 320, height: 400)
        .task { chats = await log.pastChats() }
    }

    private var shown: [PastChat] { (chats ?? []).filter { $0.matches(search) } }

    private var list: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: DS.Space.s) {
                Text("Past chats").font(DS.Font.heading).accessibilityAddTraits(.isHeader)
                TextField("Search past chats", text: $search)
                    .textFieldStyle(.roundedBorder)
                    .font(DS.Font.label)
                    .disabled(chats?.isEmpty != false)
            }
            .padding(DS.Space.m)
            line
            if chats == nil {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                Text(chats?.isEmpty == true ? "Nothing here yet. When you start a new chat, the old one is kept here." : "No chat has those words.")
                    .font(DS.Font.label).foregroundStyle(DS.secondary)
                    .multilineTextAlignment(.center)
                    .padding(DS.Space.xxl)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: DS.Space.xxs) {
                        ForEach(shown) { row($0) }
                    }
                    .padding(DS.Space.s)
                }
                .overlayScrollbar()
            }
        }
    }

    private func row(_ chat: PastChat) -> some View {
        HStack(spacing: DS.Space.s) {
            Button { reading = chat } label: {
                VStack(alignment: .leading, spacing: DS.Space.xxs) {
                    Text(chat.title).font(DS.Font.label).foregroundStyle(DS.text).lineLimit(1).truncationMode(.tail)
                    Text(chat.date.formatted(date: .abbreviated, time: .shortened)).font(DS.Font.caption).foregroundStyle(DS.secondary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(chat.title)
            // The first click only asks, in the same place and at the same width.
            Group {
                if deleting == chat.id {
                    Button("Delete", role: .destructive) { delete(chat) }.buttonStyle(.glideSecondary).controlSize(.small)
                } else {
                    Button { deleting = chat.id } label: {
                        Image(systemName: "trash").font(DS.Font.caption).foregroundStyle(DS.secondary)
                            .frame(width: DS.Size.smallControl, height: DS.Size.smallControl)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.press)
                    .help("Delete this chat")
                    .accessibilityLabel("Delete this chat")
                }
            }
            .frame(width: 56, alignment: .trailing)
        }
        .padding(.horizontal, DS.Space.s)
        .frame(height: 44)
        .background(DS.tile, in: RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous))
    }

    private func delete(_ chat: PastChat) {
        deleting = nil
        chats?.removeAll { $0.id == chat.id }
        log.deletePast(chat)
    }

    private func reader(_ chat: PastChat) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: DS.Space.s) {
                Button { reading = nil } label: {
                    Image(systemName: "chevron.left").font(.system(size: 12, weight: .semibold))
                        .frame(width: DS.Size.iconButton, height: DS.Size.iconButton)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.press)
                .help("Back to past chats")
                .accessibilityLabel("Back to past chats")
                Text(chat.title).font(DS.Font.heading).lineLimit(1).truncationMode(.tail).help(chat.title)
            }
            .padding(DS.Space.s)
            line
            ScrollView {
                LazyVStack(alignment: .leading, spacing: DS.Space.l) {
                    ForEach(chat.turns) { turn in
                        VStack(alignment: .leading, spacing: DS.Space.xs) {
                            Text(spokenText(turn.request, limit: 1000)).font(DS.Font.label.weight(.semibold))
                            switch turn.outcome {
                            case .replied(let reply): if !reply.isEmpty { ReplyText(text: reply) }
                            case .failed(let why): Text(why).font(DS.Font.label).foregroundStyle(DS.error)
                            case .working: EmptyView()
                            }
                        }
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .padding(DS.Space.m)
            }
            .overlayScrollbar()
            line
            Button("Continue this chat") { resume(chat) }
                .buttonStyle(.glidePrimary)
                .disabled(log.isWorking)
                .help(log.isWorking ? "You can do this once Glide has finished" : "The chat you have open now moves to Past chats")
                .frame(maxWidth: .infinity, alignment: .trailing)
                .padding(DS.Space.m)
        }
        .foregroundStyle(DS.text)
        .environment(\.openURL, ReplyLink.action)
    }

    private var line: some View { Rectangle().fill(DS.stroke).frame(height: 1) }
}
