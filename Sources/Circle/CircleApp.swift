import SwiftUI
import AppKit
import Carbon.HIToolbox
import CircleCore

@main
struct CircleApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel.shared

    var body: some Scene {
        Window("Circle", id: "main") {
            RootView()
                .environment(app)
                .frame(minWidth: 300, minHeight: 220)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1040, height: 700)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Check for Updates…") { Updater.shared.check() }
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { Settings.shared.open() }.keyboardShortcut(",")
                Button("Keymap…") { app.keymap.openFile() }
                Button("Sync & Account…") { app.accountOpen = true }
            }
            CommandGroup(replacing: .newItem) {
                if app.place == .tasks {
                    Button("New Todo") { app.focusInput(top: true) }.keyboardShortcut("n")
                    Button("New Section") { app.newSection() }.keyboardShortcut("n", modifiers: [.command, .shift])
                    // ⌘L itself is handled by the list (it works on a whole selection); this is the menu twin.
                    Button("Toggle Note / Todo   ⌘L") { if let b = app.buffer { b.perform(.toggleType) } else { app.perform(.toggleType) } }
                    Button("Sketch   ⌘E") { app.buffer?.perform(.sketch) }
                } else {
                    Button("New Note") { app.newNote() }.keyboardShortcut("n")
                    Button("New Folder…") { app.newFolderPrompt() }.keyboardShortcut("n", modifiers: [.command, .shift])
                    Button("Delete Note") { if let id = app.noteID { app.deleteNote(id) } }.disabled(app.noteID == nil)
                }
            }
            CommandMenu("Format") {
                let notes = app.place == .today || (app.place != .tasks && app.noteID != nil)
                Button("Heading") { app.noteEditor?.toggle(.h1) }.keyboardShortcut("h", modifiers: [.command, .shift]).disabled(!notes)
                Button("Subheading") { app.noteEditor?.toggle(.h2) }.keyboardShortcut("j", modifiers: [.command, .shift]).disabled(!notes)
                Divider()
                Button("Checklist") { app.noteEditor?.toggle(.check) }.keyboardShortcut("l", modifiers: [.command, .shift]).disabled(!notes)
                Button("Mark as Checked") { app.noteEditor?.toggleChecked() }.keyboardShortcut("u", modifiers: [.command, .shift]).disabled(!notes)
                Button("Bulleted List") { app.noteEditor?.toggle(.bullet) }.keyboardShortcut("7", modifiers: [.command, .shift]).disabled(!notes)
                Divider()
                Button("Insert Sketch") { app.noteEditor?.insertSketch() }.keyboardShortcut("e").disabled(!notes)
            }
            CommandGroup(before: .sidebar) {
                Button(app.sidebarShown ? "Hide Sidebar" : "Show Sidebar") { app.sidebarShown.toggle() }
                    .keyboardShortcut("s", modifiers: [.command, .option])
                Button("Today") { app.go(.today) }.keyboardShortcut("t", modifiers: [.command, .option])
                Button("All Notes") { app.go(.all) }
                Button("Tasks") { app.go(.tasks) }
                Divider()
            }
            CommandGroup(before: .toolbar) {
                Button("Bigger") { Settings.shared.zoom(1) }.keyboardShortcut("=")
                Button("Smaller") { Settings.shared.zoom(-1) }.keyboardShortcut("-")
                Button("Actual Size") { Settings.shared.zoom(0) }.keyboardShortcut("0")
                Divider()
            }
            CommandMenu("Vault") {
                ForEach(Array(app.vaults.vaults.enumerated()), id: \.element.id) { i, v in
                    Button((app.store.vault == v.id ? "✓ " : "    ") + v.name + (v.unlocked ? "" : "  (locked)")) { app.openVault(v.id) }
                        .keyboardShortcut(i < 9 ? KeyEquivalent(Character(String(i + 1))) : KeyEquivalent(" "),
                                          modifiers: i < 9 ? [.control] : [])
                }
                Divider()
                Button("New Vault…") { app.newVault() }
                Button("Unlock Vault with Code…") { app.unlockVault(nil) }
                Button("Show Vault Code…") { app.showVaultCode() }.disabled(app.store.vault.isEmpty)
                Button("Rename Vault…") { app.renameVault() }.disabled(app.store.vault.isEmpty)
                Divider()
                Button(app.store.vault.isEmpty ? "Lock Personal on This Mac…" : "Lock Vault on This Mac…") { app.lockVault() }
                    .disabled(app.store.vault.isEmpty && app.account.session == nil)
                Button("Delete Vault…") { app.deleteVault() }.disabled(app.store.vault.isEmpty)
            }
            CommandMenu("Go") {
                // Menu shortcuts work even while typing in a field; list keys live in keymap.json.
                Button("Command Palette") { app.paletteOpen.toggle() }.keyboardShortcut("k")
                Button("Details Panel") { app.panelOpen.toggle(); if !app.panelOpen { app.focusRequest = .list } }.keyboardShortcut("j")
                Button("Hand to Agent") { app.runSelected() }.keyboardShortcut(.return, modifiers: [.command, .shift])
                Button("Back") { app.perform(.back) }.keyboardShortcut("[")
                Divider()
                Button("Keyboard Shortcuts") { app.helpOpen.toggle() }.keyboardShortcut("/")
                Button("Edit Keymap…") { app.keymap.openFile() }
                Button("Reload Keymap") { app.reloadKeymap() }
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var hotKey: HotKey?
    static weak var shared: AppDelegate?

    func applicationDidFinishLaunching(_ n: Notification) {
        Updater.shared.start()
        // Diagnostics: can this build put a synced (iCloud Keychain) item in the keychain?
        if CommandLine.arguments.contains("--keychain-selftest") {
            let account = "selftest-\(UUID().uuidString)"
            let place = Secrets.save(Data("ok".utf8), account: account, synced: true)
            let readBack = Secrets.load(account: account).flatMap { String(data: $0, encoding: .utf8) }
            Secrets.delete(account: account)
            let gone = Secrets.load(account: account) == nil
            let line = "saved=\(place.map { "\($0)" } ?? "nil") read=\(readBack ?? "nil") deleted=\(gone)\n"
            let out = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("dev/lab/circle/build/keychain.txt")
            try? line.write(to: out, atomically: true, encoding: .utf8)
            exit(0)
        }
        AppDelegate.shared = self
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
        MainActor.assumeIsolated { AppModel.shared.boot() }
        registerHotkey()
        // ⌘+ typed with shift ("+") isn't the menu's ⌘= chord; treat it the same.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            let mods = e.modifierFlags.intersection(.deviceIndependentFlagsMask)
            if mods.contains(.command), !mods.contains(.control), !mods.contains(.option), e.charactersIgnoringModifiers == "+" {
                MainActor.assumeIsolated { Settings.shared.zoom(1) }
                return nil
            }
            return e
        }
    }

    /// Summon chord from keymap.json ("global"), default ⌃⌥Space.
    func registerHotkey() {
        hotKey = nil
        let hk = MainActor.assumeIsolated { AppModel.shared.keymap.carbonHotkey }
            ?? (UInt32(kVK_Space), UInt32(controlKey | optionKey))
        hotKey = HotKey(keyCode: hk.code, modifiers: hk.mods) {
            MainActor.assumeIsolated { AppModel.shared.summon() }
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { MainActor.assumeIsolated { AppModel.shared.summon() } }
        return true
    }
}

enum Field: Hashable { case input, list, edit, palette, notes, title, remind }

struct DropHint: Equatable {
    let id: String
    let after: Bool
    let nest: Bool
    /// Indent level the drop line shows (and the item will land at).
    var depth: Int = 0
    /// For "after" drops at a shallower level: the ancestor of `id` to place after.
    var anchor: String? = nil
}

@MainActor @Observable
final class AppModel {
    /// The list buffer, for menu commands that act on its selection (⌘L, ⌘E).
    @ObservationIgnored weak var buffer: BufferController?
    /// The sketch open as a canvas over the list, if any.
    var canvasID: String?

    // MARK: notes

    enum Place: Hashable { case today, all, folder(String), tasks }
    /// What the main area shows. Circle always opens on Today: a page ready to write on.
    var place: Place = .today
    /// The day Today shows (‹ › step through earlier days).
    var day: Date = Calendar.current.startOfDay(for: Date())
    var noteID: String? = UserDefaults.standard.string(forKey: "noteID") { didSet { UserDefaults.standard.set(noteID, forKey: "noteID") } }
    var noteQuery = ""
    /// The library (Today, notes, folders, Tasks). Hidden by default: the page comes first.
    var sidebarShown = UserDefaults.standard.bool(forKey: "libraryShown") { didSet { UserDefaults.standard.set(sidebarShown, forKey: "libraryShown") } }
    var noteFocusToken = 0
    @ObservationIgnored weak var noteEditor: NoteEditorController?

    func shiftDay(_ n: Int) {
        noteEditor?.flush()
        guard let d = Calendar.current.date(byAdding: .day, value: n, to: day), d <= Date() else { return }
        day = Calendar.current.startOfDay(for: d)
    }

    func goToday() {
        noteEditor?.flush()
        day = Calendar.current.startOfDay(for: Date())
        place = .today
    }

    /// The sidebar shows when asked for and there's room (narrow windows hide it).
    var sidebarVisible: Bool { sidebarShown && windowWidth >= 640 }

    var placeTitle: String {
        switch place {
        case .today: return "Today"
        case .all: return "All Notes"
        case .tasks: return "Tasks"
        case .folder(let f): return store.todo(f)?.title ?? "Folder"
        }
    }

    /// The notes in view (place and search), grouped by when they were last edited.
    var noteGroups: [(String, [Todo])] {
        var ps = store.pages.filter { !$0.notes.isEmpty || $0.id == noteID }
        if case .folder(let f) = place { ps = ps.filter { $0.parent == f } }
        let q = noteQuery.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty { ps = ps.filter { $0.title.lowercased().contains(q) || $0.notes.lowercased().contains(q) } }
        var out: [(String, [Todo])] = []
        for p in ps {
            let g = NoteFormat.group(p.updatedAt)
            if out.last?.0 == g { out[out.count - 1].1.append(p) } else { out.append((g, [p])) }
        }
        return out
    }

    func go(_ p: Place) {
        noteEditor?.flush()
        if p == .tasks || p == .today { dropIfEmpty(noteID) }
        if p == .today { day = Calendar.current.startOfDay(for: Date()) }
        place = p
        if case .folder(let f) = p, let n = store.todo(noteID), n.parent != f { noteID = nil }
        if p == .tasks { focusList() }
    }

    func newNote() {
        noteEditor?.flush()
        dropIfEmpty(noteID)
        if place == .tasks || place == .today { place = .all }
        var folder = ""
        if case .folder(let f) = place { folder = f }
        noteQuery = ""
        let t = store.newPage(folder: folder)
        noteID = t.id
        noteFocusToken &+= 1
    }

    func openNote(_ id: String?) {
        guard id != noteID else { return }
        noteEditor?.flush()
        dropIfEmpty(noteID)
        noteID = id
    }

    /// A note left empty goes away, like a new note you never typed into.
    private func dropIfEmpty(_ id: String?) {
        guard let id, let t = store.todo(id), t.kind == .page, !t.deleted,
              t.notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.deleteNote(id)
    }

    func deleteNote(_ id: String) {
        noteEditor?.flush()
        // Select the neighbor so the list keeps its place.
        let flat = noteGroups.flatMap(\.1)
        let next = flat.firstIndex { $0.id == id }.flatMap { i in i + 1 < flat.count ? flat[i + 1].id : (i > 0 ? flat[i - 1].id : nil) }
        store.deleteNote(id)
        if noteID == id { noteID = next }
    }

    func newFolderPrompt() {
        guard let name = ask("New folder", detail: nil, value: "")?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
        let f = store.newFolder(name)
        go(.folder(f.id))
    }

    func renameFolderPrompt(_ id: String) {
        guard let f = store.todo(id),
              let name = ask("Rename folder", detail: nil, value: f.title)?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return }
        store.renameFolder(id, name)
    }

    func deleteFolderPrompt(_ id: String) {
        guard let f = store.todo(id), confirm("Delete \"\(f.title)\"?", "Its notes stay, in All Notes.", button: "Delete") else { return }
        store.deleteNote(id)
        if place == .folder(id) { place = .all }
    }

    func openCanvas(_ id: String) {
        guard store.todo(id)?.kind == .sketch else { return }
        panelOpen = false; paletteOpen = false
        canvasID = id
    }

    func closeCanvas() {
        guard let id = canvasID else { return }
        canvasID = nil
        if let p = store.todo(store.todo(id)?.parent), p.kind == .page {
            noteFocusToken &+= 1
        } else {
            moveCaret(to: id, column: nil)
        }
    }
    static let shared = AppModel()

    let store: Store
    let registry: AgentRegistry
    let runner: AgentRunner
    let keymap = Keymap()
    @ObservationIgnored let sync: SyncClient
    /// The account's vaults (directory from the server) and which are unlocked on this Mac.
    let vaults = VaultIndex()
    @ObservationIgnored var reminders: Reminders?
    /// Sign in with Apple + the end-to-end encryption key.
    var account: Account!
    var accountOpen = false
    /// Where `back` (⌘[) returns to after following links.
    @ObservationIgnored var history: [String] = []

    init() {
        let s = Store(), r = AgentRegistry()
        store = s
        registry = r
        runner = AgentRunner(store: s, registry: r)
        sync = SyncClient(store: s)
        account = Account(app: self)
        sync.account = account
        vaults.attach(account)
    }

    var focusRequest: Field? = .input
    /// Bumped to put the keyboard in the list buffer.
    var listFocusToken = 0
    /// Bumped with `caretRequest` set to move the buffer's caret to a line (and column).
    var caretToken = 0
    @ObservationIgnored var caretRequest: (id: String, column: Int?)?
    var insertAfter: String?          // "o" adds below this id
    var editingID: String?
    var paletteOpen = false { didSet { if !paletteOpen { focusRequest = .list } } }
    var panelOpen = false
    var helpOpen = false
    /// Bumped to ask the details panel to edit its title (e while details are open).
    var titleEditRequest = 0
    /// Shows the reminder field in details while one is being typed (m).
    var remindEditing = false
    /// Where the keyboard is (for the status line hints).
    var currentFocus: Field?
    /// Text to drop into the input line (New Section puts "# ").
    var inputPrefill: String?
    /// Details panel width beside the list (saved when a drag ends).
    var panelWidth: CGFloat = {
        let w = UserDefaults.standard.double(forKey: "panelWidth"); return w > 0 ? w : 420
    }()
    var clampedPanelWidth: CGFloat { min(max(panelWidth, 260), max(260, windowWidth - 280)) }
    /// Current window width; below ~640pt the layout goes compact.
    var windowWidth: CGFloat = 800
    var settings: Settings { Settings.shared }
    /// One column: the details panel replaces the list instead of sitting beside it.
    var compact: Bool {
        settings.panel == "overlay" || (settings.panel == "auto" && windowWidth < 640)
    }
    /// In-app drag state for the list.
    static let endDropID = "__end__"
    var dropHint: DropHint?
    var draggingID: String?
    var dragPoint: CGPoint = .zero
    @ObservationIgnored var rowFrames: [String: CGRect] = [:]
    var flash: String?
    @ObservationIgnored var openWindow: OpenWindowAction?
    @ObservationIgnored private var flashWork: DispatchWorkItem?

    func boot() {
        let r = Reminders(app: self)
        reminders = r
        store.onRebuilt = { [weak r] todos in r?.sync(todos) }
        r.sync(store.allLive)
        settings.onReload = { [weak self] in
            guard let self else { return }
            if store.hideDone != settings.hideCompleted { store.hideDone = settings.hideCompleted }
            store.autoArchive = settings.logbook != "never"
            say(settings.error ?? "settings reloaded")
        }
        vaults.reload()
        openUsableVault()
        sync.start()
        registry.scan()
    }

    // MARK: vaults

    var vaultName: String { vaults.name(store.vault) }

    /// After sign-in, unlock or lock: reconnect, and leave a vault this Mac can no longer open.
    func vaultsChanged() {
        vaults.reload()
        openUsableVault()
        sync.reload()
    }

    /// Keeps the open vault one this Mac can actually read (Personal needs the account key).
    func openUsableVault() {
        guard account.session != nil, !vaults.isUnlocked(store.vault) else { return }
        if let first = vaults.unlocked.first { openVault(first.id) }
    }

    func openVault(_ id: String) {
        guard id != store.vault else { return }
        if account.session != nil, !vaults.isUnlocked(id) {
            if id.isEmpty { accountOpen = true } else { unlockVault(id) }
            return
        }
        noteEditor?.flush()
        panelOpen = false; paletteOpen = false; history = []; noteID = nil; noteQuery = ""
        if case .folder = place { place = .all }
        store.switchVault(id)
        sync.reload()
        reminders?.sync(store.allLive)
        focusList()
        say(vaultName)
    }

    func newVault() {
        guard account.session != nil else { accountOpen = true; return }
        guard let name = ask("New vault", detail: "A separate list with its own encryption key. Other devices open it only with its code.", value: "") else { return }
        Task {
            do {
                let (id, code) = try await vaults.create(name)
                openVault(id)
                showCode(code, title: "\(name) vault code",
                         detail: "Save it in 1Password. Paste it on another device to open this vault there. It unlocks this vault and nothing else, and Circle can't recover it.")
            } catch { alert("Couldn't create the vault", error.localizedDescription) }
        }
    }

    func unlockVault(_ id: String?) {
        guard account.session != nil else { accountOpen = true; return }
        let label = id.map { vaults.name($0) } ?? "a vault"
        guard let code = ask("Unlock \(label)", detail: "Paste the vault code (CV1-…).", value: "") else { return }
        Task {
            do { openVault(try await vaults.unlock(code: code, expecting: id)) }
            catch { alert("Couldn't unlock", error.localizedDescription) }
        }
    }

    func showVaultCode() {
        guard let code = vaults.code(store.vault) else { return }
        showCode(code, title: "\(vaultName) vault code", detail: "Paste it on another device to open this vault there.")
    }

    func renameVault() {
        let id = store.vault
        guard !id.isEmpty, let name = ask("Rename vault", detail: nil, value: vaultName) else { return }
        Task { await vaults.rename(id, to: name) }
    }

    func lockVault() {
        let id = store.vault
        if id.isEmpty { lockPersonal(); return }
        guard !id.isEmpty, confirm("Lock \(vaultName) on this Mac?",
                                   "Its key and local copy leave this Mac. Other devices keep it; you'll need the vault code to open it here again.",
                                   button: "Lock") else { return }
        leaveVault(id) { self.vaults.lock(id) }
    }

    /// Personal off on this Mac: needs another vault to switch to, and nothing waiting to sync.
    private func lockPersonal() {
        guard let next = vaults.unlocked.first(where: { !$0.id.isEmpty })?.id else {
            alert("Open another vault first", "Create or unlock a vault on this Mac before locking Personal, so Circle has something to show.")
            return
        }
        guard confirm("Lock Personal on this Mac?",
                      "Personal's key and local copy leave this Mac. Your other Macs and your phone keep it. To open it here again, use your recovery key (Sync & Account).",
                      button: "Lock Personal") else { return }
        store.pendingRows { [weak self] rows in
            guard let self else { return }
            guard rows.isEmpty else {
                self.alert("Still syncing", "Personal has changes that haven't reached the server yet. Try again in a moment.")
                return
            }
            self.openVault(next)
            self.account.lockPersonal()
            let db = Paths.database(vault: "").path
            for f in [db, db + "-wal", db + "-shm"] { try? FileManager.default.removeItem(atPath: f) }
            self.vaults.reload()
        }
    }

    func deleteVault() {
        let id = store.vault
        guard !id.isEmpty, confirm("Delete \(vaultName)?",
                                   "It disappears from your vault list on every device, and this Mac forgets its key.",
                                   button: "Delete") else { return }
        leaveVault(id) { Task { await self.vaults.delete(id) } }
    }

    private func leaveVault(_ id: String, then: @escaping () -> Void) {
        let fallback = vaults.unlocked.first { $0.id != id }?.id
        if let fallback { openVault(fallback) }
        then()
        if fallback == nil { sync.reload() }
    }

    private func showCode(_ code: String, title: String, detail: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = detail + "\n\n" + code
        a.addButton(withTitle: "Copy Code"); a.addButton(withTitle: "Done")
        if a.runModal() == .alertFirstButtonReturn {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            say("vault code copied")
        }
    }

    private func confirm(_ title: String, _ detail: String, button: String) -> Bool {
        let a = NSAlert()
        a.messageText = title; a.informativeText = detail
        a.addButton(withTitle: button); a.addButton(withTitle: "Cancel")
        return a.runModal() == .alertFirstButtonReturn
    }

    private func alert(_ title: String, _ detail: String) {
        let a = NSAlert(); a.messageText = title; a.informativeText = detail; a.runModal()
    }

    private func ask(_ title: String, detail: String?, value: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        if let detail { a.informativeText = detail }
        let f = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        f.stringValue = value
        f.placeholderString = "Name"
        a.accessoryView = f
        a.addButton(withTitle: "OK"); a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let v = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return v.isEmpty ? nil : v
    }

    /// Starts a new top-level section: "# " in the input, ↩ adds it.
    /// A new "# " line at the bottom of the buffer, caret after the marker.
    func newSection() {
        if compact { panelOpen = false }
        let last = store.ordered.last(where: { store.depth[$0.id] ?? 0 == 0 })?.id
        let t = store.insertLine(after: last, title: "# ", firstChildIfOpen: false)
        if last == nil, let first = store.ordered.first, first.id != t.id { store.moveToEnd(t.id) }
        moveCaret(to: t.id, column: 2)
    }

    /// A new blank line (top of the list, or under the current one) with the caret on it.
    func focusInput(top: Bool) {
        if compact { panelOpen = false }
        // Already on a blank line: that line is the new todo, just type.
        if !top, let s = store.selection, let cur = store.todo(s), !cur.isSection, Store.isBlank(cur.title) {
            store.setKind(s, .mine)   // "New Todo" on an empty note line makes it a todo
            moveCaret(to: s, column: 0); return
        }
        let t = store.insertLine(after: top ? nil : store.selection, title: "", firstChildIfOpen: !top, intoSection: !top)
        moveCaret(to: t.id, column: 0)
    }

    func moveCaret(to id: String, column: Int?) {
        store.selection = id
        caretRequest = (id, column)
        caretToken &+= 1
        focusList()
    }

    func focusList() { listFocusToken &+= 1 }

    /// esc: close what is open, one layer at a time.
    func escape() {
        if helpOpen { helpOpen = false }
        else if paletteOpen { paletteOpen = false }
        else if panelOpen { panelOpen = false; focusList() }
        else if store.logbook { store.logbook = false }
        else if store.filter != nil { store.filter = nil }
    }

    /// ↩ at the end of a line: a trailing "!fri 9am" sets a reminder, "@claude" hands it off.
    /// Returns the title with those stripped.
    @discardableResult
    func applyLineCommands(_ id: String, _ raw: String) -> String {
        var words = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var agent: AgentDef?
        var mention = false
        if let last = words.last, last.hasPrefix("@"), words.count > 1 {
            let name = last.dropFirst().lowercased()
            if name.isEmpty || name == "agent" { mention = true; agent = registry.current }
            else if let a = registry.available.first(where: { $0.id == name }) { mention = true; agent = a }
            if mention { words.removeLast() }
        }
        var title = mention ? words.joined(separator: " ") : raw
        var when: When.Parsed?
        if let bang = title.range(of: " !", options: .backwards) {
            let spec = String(title[bang.upperBound...])
            if let p = When.parse(spec, defaultHour: settings.reminderHour) {
                when = p
                title = String(title[..<bang.lowerBound])
            }
        }
        guard mention || when != nil else { return raw }
        store.setTitle(id, title)
        if let w = when {
            store.setReminder(id, at: Int64(w.date.timeIntervalSince1970 * 1000), rule: w.rule)
            say("remind " + When.long(Int64(w.date.timeIntervalSince1970 * 1000), rule: w.rule))
        }
        if let a = agent {
            if a.id != registry.agentID { registry.choose(a, model: registry.models(for: a).first ?? "default") }
            handToAgent(id)
        } else if mention {
            say("no agent CLIs found on PATH")
        }
        return title
    }

    func summon() {
        if NSApp.isActive, let w = mainWindow, w.isVisible, w.isKeyWindow {
            NSApp.hide(nil)
            return
        }
        NSApp.activate(ignoringOtherApps: true)
        if let w = mainWindow { w.makeKeyAndOrderFront(nil) } else { openWindow?(id: "main") }
        focusInput(top: true)
    }

    var mainWindow: NSWindow? {
        NSApp.windows.first { $0.identifier?.rawValue.hasPrefix("main") == true && $0.canBecomeKey }
            ?? NSApp.windows.first { $0.canBecomeKey && !($0 is NSPanel) }
    }

    func runSelected() {
        guard let id = store.selection else { return }
        handToAgent(id)
    }

    /// Turns the todo into a triangle and starts the current agent on it.
    func handToAgent(_ id: String) {
        guard registry.current != nil else {
            say(registry.scanned ? "no agent CLIs found on PATH" : "still looking for agents…"); return
        }
        guard let t0 = store.todo(id), !t0.isSection else { return }
        store.setKind(id, .agent)
        guard let t = store.todo(id) else { return }
        if runner.start(t) != nil { panelOpen = true }
    }

    /// Adds a todo from the input line. A trailing `@claude`, `@codex` (any detected
    /// agent) or plain `@` hands it straight to that agent.
    @discardableResult
    func submit(_ raw: String, after anchor: String?) -> Todo? {
        var words = raw.split(separator: " ", omittingEmptySubsequences: true).map(String.init)
        var agent: AgentDef?
        var mention = false
        if let last = words.last, last.hasPrefix("@") {
            let name = last.dropFirst().lowercased()
            if name.isEmpty || name == "agent" { mention = true; agent = registry.current }
            else if let a = registry.available.first(where: { $0.id == name }) { mention = true; agent = a }
            if mention { words.removeLast() }
        }
        var title = words.joined(separator: " ")
        // "call dentist !fri 2pm" / "pay rent !1st every month"
        var when: When.Parsed?
        if let bang = title.range(of: " !", options: .backwards) ?? (title.hasPrefix("!") ? title.range(of: "!") : nil) {
            let spec = String(title[bang.upperBound...])
            if let p = When.parse(spec, defaultHour: settings.reminderHour) {
                when = p
                title = String(title[..<bang.lowerBound]).trimmingCharacters(in: .whitespaces)
            } else {
                say("couldn't read “\(spec)” as a time")
            }
        }
        let isSection = title.hasPrefix("# ")
        guard let t = store.add(title, kind: mention ? .agent : .mine, after: isSection ? nil : anchor) else { return nil }
        // New sections go to the bottom so they don't visually adopt the todos below them.
        if isSection { store.moveToEnd(t.id) }
        if let w = when {
            store.setReminder(t.id, at: Int64(w.date.timeIntervalSince1970 * 1000), rule: w.rule)
            say("remind " + When.long(Int64(w.date.timeIntervalSince1970 * 1000), rule: w.rule))
        }
        if let a = agent {
            if a.id != registry.agentID { registry.choose(a, model: registry.models(for: a).first ?? "default") }
            handToAgent(t.id)
        } else if mention {
            say("no agent CLIs found on PATH")
        }
        return t
    }

    /// Runs a keymap action against the current selection.
    func perform(_ a: Action) {
        let s = store
        let sel = s.selection
        switch a {
        case .down: s.select(1)
        case .up: s.select(-1)
        case .top: s.selection = s.ordered.first?.id
        case .bottom: s.selection = s.ordered.last?.id
        case .moveDown: if let id = sel { s.move(id, 1) }
        case .moveUp: if let id = sel { s.move(id, -1) }
        case .indent: if let id = sel { s.indent(id) }
        case .outdent: if let id = sel { s.outdent(id) }
        case .collapse: s.left()
        case .expand: s.right()
        case .toggle: if let id = sel { s.toggle(id) }
        case .edit:
            guard let id = sel else { return }
            moveCaret(to: id, column: nil)
        case .delete: if let id = sel { s.delete(id) }
        case .undo: s.undo()
        case .addTop: focusInput(top: true)
        case .addBelow: focusInput(top: false)
        case .run, .shapeAgent: runSelected()
        case .cancel: if let id = sel { runner.cancel(id) }
        case .details:
            guard sel != nil else { return }
            if panelOpen { panelOpen = false; focusList() } else { panelOpen = true }
        case .remind: if sel != nil, s.todo(sel)?.isSection == false { panelOpen = true; remindEditing = true; focusRequest = .remind }
        case .notes: if sel != nil { panelOpen = true; focusRequest = .notes }
        case .shapeMine: if let id = sel { s.setKind(id, .mine) }
        case .shapeWaiting: if let id = sel { s.setKind(id, .waiting) }
        case .cycleShape: if let id = sel, let t = s.todo(id) { s.setKind(id, t.kind.next) }
        case .filterMine: s.filter = s.filter == .mine ? nil : .mine
        case .filterAgent: s.filter = s.filter == .agent ? nil : .agent
        case .filterWaiting: s.filter = s.filter == .waiting ? nil : .waiting
        case .filterAll: s.filter = nil; s.logbook = false
        case .followLink:
            guard let t = s.todo(sel) else { return }
            let names = Links.names(in: t.title) + Links.names(in: t.notes)
            guard let first = names.first else { say("no [[links]] in this todo"); return }
            openLink(named: first)
        case .back:
            guard let id = history.popLast(), s.todo(id) != nil else { return }
            reveal(id)
        case .hideDone: s.hideDone.toggle(); say(s.hideDone ? "hiding completed" : "showing completed")
        case .logbook: s.logbook.toggle(); say(s.logbook ? "logbook · space restores · esc back" : "")
        case .newSection: newSection()
        case .palette: paletteOpen.toggle()
        case .help: helpOpen.toggle()
        case .toggleType:
            if let id = sel, let t = s.todo(id), !t.isSection { s.setKind(id, t.kind.isTask ? .note : .mine) }
        case .sketch: break   // handled by the list
        }
    }

    /// Keyboard entry point for the list (and the details panel in compact mode).
    func handleKey(_ k: KeyPress) -> KeyPress.Result {
        let s = store
        if k.key == .escape { escape(); return .handled }
        // Compact details: ↑↓ step through todos while the list is hidden.
        if k.key == .downArrow { s.select(1); return .handled }
        if k.key == .upArrow { s.select(-1); return .handled }
        // While details are open, ← (and h) means back, before it means collapse.
        // Arrow keys arrive with .numericPad/.function set; only real modifiers count.
        let held = k.modifiers.contains(.command) || k.modifiers.contains(.option)
            || k.modifiers.contains(.control) || k.modifiers.contains(.shift)
        let isLeft = k.key == .leftArrow || k.characters == "h" || k.characters == "\u{F702}"
        if panelOpen && !held && isLeft {
            panelOpen = false; focusRequest = .list
            return .handled
        }
        guard let a = keymap.action(for: k) else { return .ignored }
        perform(a)
        return .handled
    }

    /// Opens the todo a [[link]] points at, creating it if it doesn't exist yet.
    func openLink(named name: String) {
        if let from = store.selection { history.append(from); if history.count > 50 { history.removeFirst() } }
        if let target = store.resolve(name) { reveal(target.id); return }
        if let t = store.add(name) { reveal(t.id); say("created [[\(name)]]") }
    }

    /// Selects a todo, expanding its ancestors and leaving filters/logbook so it is visible.
    func reveal(_ id: String) {
        store.reveal(id)
        panelOpen = true
        moveCaret(to: id, column: nil)
    }

    func reloadKeymap() {
        keymap.reload()
        AppDelegate.shared?.registerHotkey()
        say(keymap.error ?? "keymap reloaded")
    }

    func dragMoved(_ id: String, to p: CGPoint) {
        guard !store.logbook else { return }
        if draggingID != id { draggingID = id; store.selection = id }
        dragPoint = p
        let h = dropTarget(at: p)
        if dropHint != h { dropHint = h }
    }

    func dragEnded(at p: CGPoint) {
        defer { draggingID = nil; dropHint = nil }
        guard let id = draggingID, let h = dropTarget(at: p) else { return }
        if h.id == Self.endDropID { store.moveToEnd(id) }
        else if h.nest { store.nest(id, under: h.id) }
        else if let a = h.anchor { store.place(id, relativeTo: a, after: true, asSibling: true) }
        else { store.place(id, relativeTo: h.id, after: h.after) }
    }

    /// Which row (and which half of it) the cursor is over, in list coordinates.
    private func dropTarget(at p: CGPoint) -> DropHint? {
        guard let dragged = draggingID else { return nil }
        for t in store.ordered {
            guard let f = rowFrames[t.id], p.y >= f.minY, p.y < f.maxY else { continue }
            if t.id == dragged { return nil }
            let after = p.y > f.midY
            let level = store.filter == nil ? (store.depth[t.id] ?? 0) : 0
            guard after, store.filter == nil else { return DropHint(id: t.id, after: after, nest: false, depth: level) }
            let titleStart = 8 + CGFloat(level) * 22 + 34
            if p.x > titleStart + 60 { return DropHint(id: t.id, after: true, nest: true, depth: level + 1) }
            // Below a row, the cursor's x picks the level: anywhere from the row's own level
            // out to the level of the next row, so the end of a group can be un-nested.
            let next = nextRow(after: t.id, skipping: dragged)
            let minDepth = next.map { store.depth[$0.id] ?? 0 } ?? 0
            if minDepth > level { return DropHint(id: t.id, after: true, nest: false, depth: level + 1) } // first child
            let draggedIsSection = store.todo(dragged)?.isSection == true
            let fromX = Int(((p.x - 8 - 14) / 22).rounded(.down))
            let d = draggedIsSection ? minDepth : min(max(fromX, minDepth), level)
            let anchor = d == level ? nil : store.ancestor(of: t.id, atDepth: d)
            return DropHint(id: t.id, after: true, nest: false, depth: d, anchor: anchor)
        }
        if let last = store.ordered.last, let f = rowFrames[last.id], p.y >= f.maxY, last.id != dragged {
            return DropHint(id: Self.endDropID, after: false, nest: false)
        }
        return nil
    }

    /// The next visible row below `id`, ignoring the dragged item and everything under it.
    private func nextRow(after id: String, skipping dragged: String) -> Todo? {
        guard let i = store.ordered.firstIndex(where: { $0.id == id }) else { return nil }
        return store.ordered[(i + 1)...].first { $0.id != dragged && !store.isInside($0.id, dragged) }
    }

    func say(_ s: String) {
        flash = s
        flashWork?.cancel()
        let w = DispatchWorkItem { [weak self] in self?.flash = nil }
        flashWork = w
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: w)
    }
}

/// Carbon global hotkey. Fires on the main thread.
final class HotKey {
    private var ref: EventHotKeyRef?
    private static var action: (() -> Void)?
    private static var handlerInstalled = false

    init(keyCode: UInt32, modifiers: UInt32, action: @escaping () -> Void) {
        HotKey.action = action
        if !HotKey.handlerInstalled {
            HotKey.handlerInstalled = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
                HotKey.action?()
                return noErr
            }, 1, &spec, nil, nil)
        }
        let id = EventHotKeyID(signature: OSType(0x424C4E4B), id: 1)
        RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &ref)
    }

    deinit { if let ref { UnregisterEventHotKey(ref) } }
}
