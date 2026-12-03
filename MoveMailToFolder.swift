// MoveMailToFolder: Ctrl-Cmd-M in Apple Mail -> type to search a folder -> Enter moves the
// selected message(s) there. Build with ./build.sh.
import AppKit
import Carbon.HIToolbox

let mailBundleID = "com.apple.mail"
let localAccount = "On My Mac"  // display name for mailboxes that belong to no account
let hotKeyCode = UInt32(kVK_ANSI_M)
let hotKeyModifiers = UInt32(cmdKey | controlKey)
let hotKeyLabel = "⌃⌘M"
let maxRecents = 10
let iconSymbol = "tray.and.arrow.down"  // menu bar icon, also drawn into the app icon

// MARK: - Logic

struct Mailbox: Codable, Equatable {
    let account: String
    let path: String
    var fullPath: String { "\(account)/\(path)" }
    var name: String { path.split(separator: "/").last.map(String.init) ?? path }  // leaf, shown in bold
}

/// SF Symbol for a folder row, guessed from the leaf name (Mail does not report a folder's role).
func folderSymbol(_ name: String) -> String {
    switch name.lowercased() {
    case "inbox": return "tray"
    case "archive": return "archivebox"
    case "trash", "deleted items", "deleted messages": return "trash"
    case "sent", "sent items", "sent messages": return "paperplane"
    case "drafts": return "doc"
    case "junk", "junk email", "junk e-mail": return "xmark.bin"
    default: return "folder"
    }
}

/// True when every space-separated word of `query` occurs somewhere in `fullPath`.
func matches(_ fullPath: String, query: String) -> Bool {
    query.split(separator: " ").allSatisfy {
        fullPath.range(of: $0, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

/// Empty search shows the recents only; anything typed shows every match.
func visibleMailboxes(all: [Mailbox], recents: [Mailbox], query: String) -> [Mailbox] {
    query.allSatisfy(\.isWhitespace) ? recents : all.filter { matches($0.fullPath, query: query) }
}

func pushRecent(_ recents: [Mailbox], _ m: Mailbox) -> [Mailbox] {
    Array(([m] + recents.filter { $0 != m }).prefix(maxRecents))
}

func appleScriptLiteral(_ s: String) -> String {
    "\"" + s.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\""
}

func runSelfTest() {
    let a = Mailbox(account: "Work", path: "Invoices/2026")
    let b = Mailbox(account: "iCloud", path: "Invitations")
    let c = Mailbox(account: "Work", path: "Projects/Alpha")
    let ten = (0..<10).map { Mailbox(account: "A", path: "\($0)") }
    precondition(matches(a.fullPath, query: "inv"))
    precondition(matches(a.fullPath, query: "WORK 2026"))
    precondition(matches(a.fullPath, query: "work/inv"))
    precondition(!matches(c.fullPath, query: "inv"))
    precondition(visibleMailboxes(all: [a, b, c], recents: [c], query: "") == [c])
    precondition(visibleMailboxes(all: [a, b, c], recents: [c], query: "   ") == [c])
    precondition(visibleMailboxes(all: [a, b, c], recents: [c], query: "inv") == [a, b])
    precondition(pushRecent([a, b], b) == [b, a])
    precondition(pushRecent(ten, a).count == 10)
    precondition(pushRecent(ten, a).first == a)
    precondition(a.name == "2026")
    precondition(b.name == "Invitations")
    precondition(folderSymbol("INBOX") == "tray")
    precondition(folderSymbol("Deleted Items") == "trash")
    precondition(folderSymbol(a.name) == "folder")
    precondition(appleScriptLiteral("a\"b\\c") == "\"a\\\"b\\\\c\"")
    print("selftest ok")
}

// MARK: - Mail access (AppleScript)

enum MailError: Error { case noSelection, notPermitted, missingFolder, script(String) }
let missingFolderErrorNumber = 9001  // raised by our own script when the target mailbox is gone

func runAppleScript(_ source: String) throws -> NSAppleEventDescriptor {
    var error: NSDictionary?
    let result = NSAppleScript(source: source)?.executeAndReturnError(&error)
    if let error {
        let number = error[NSAppleScript.errorNumber] as? Int ?? 0
        if number == -1743 { throw MailError.notPermitted }
        if number == missingFolderErrorNumber { throw MailError.missingFolder }
        throw MailError.script(error[NSAppleScript.errorMessage] as? String ?? "AppleScript error \(number)")
    }
    guard let result else { throw MailError.script("Could not run AppleScript") }
    return result
}

/// Every mailbox of every account (nested ones as "Parent/Child"), plus the local ones.
func fetchMailboxes() throws -> [Mailbox] {
    // One Apple event per account instead of one per mailbox: keeps the picker fast.
    // `every mailbox of account` is flat: nested mailboxes are already in it.
    let list = try runAppleScript("""
        tell application "Mail"
            set out to {}
            repeat with a in accounts
                try
                    set end of out to {name of a, every mailbox of a}
                end try
            end repeat
            try
                set end of out to {\(appleScriptLiteral(localAccount)), every mailbox}
            end try
            return out
        end tell
        """)
    var out: [Mailbox] = []
    for i in stride(from: 1, through: list.numberOfItems, by: 1) {
        guard let pair = list.atIndex(i), let account = pair.atIndex(1)?.stringValue,
              let refs = pair.atIndex(2) else { continue }
        for j in stride(from: 1, through: refs.numberOfItems, by: 1) {
            // `name of mailbox` is only the leaf ("2026"); the reference Mail hands back carries the
            // full path ("Invoices/2026"), which is also what addressing the mailbox needs.
            if let path = refs.atIndex(j)?.forKeyword(AEKeyword(keyAEKeyData))?.stringValue {
                out.append(Mailbox(account: account, path: path))
            }
        }
    }
    return out.sorted { $0.fullPath.localizedCaseInsensitiveCompare($1.fullPath) == .orderedAscending }
}

func selectedMessageCount() throws -> Int {
    Int(try runAppleScript("""
        tell application "Mail"
            try
                return count of (get selection)
            on error number n
                if n is -1743 then error number -1743
                return 0
            end try
        end tell
        """).int32Value)
}

/// Moves Mail's selected messages to `m`; returns how many were moved.
func moveSelection(to m: Mailbox) throws -> Int {
    var target = "mailbox \(appleScriptLiteral(m.path))"
    if m.account != localAccount { target += " of account \(appleScriptLiteral(m.account))" }
    let moved = try runAppleScript("""
        tell application "Mail"
            try
                set sel to selection
            on error number n
                if n is -1743 then error number -1743
                return 0
            end try
            if sel is missing value then return 0
            if (count of sel) is 0 then return 0
            set target to \(target)
            if not (exists target) then error "Folder no longer exists" number \(missingFolderErrorNumber)
            repeat with m in sel
                move m to target
            end repeat
            return count of sel
        end tell
        """).int32Value
    if moved == 0 { throw MailError.noSelection }
    return Int(moved)
}

// MARK: - Hot key (registered only while Mail is frontmost, so other apps keep the shortcut)

var hotKeyRef: EventHotKeyRef?

func installHotKeyHandler() {
    var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
    InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
        DispatchQueue.main.async { appDelegate.showPicker() }
        return noErr
    }, 1, &spec, nil, nil)
}

func setHotKey(enabled: Bool) {
    if enabled, hotKeyRef == nil {
        let status = RegisterEventHotKey(hotKeyCode, hotKeyModifiers, EventHotKeyID(signature: 0x4D4D_5446, id: 1),
                                         GetApplicationEventTarget(), 0, &hotKeyRef)
        if status != noErr { NSLog("MoveMailToFolder: could not register \(hotKeyLabel) (error \(status))") }
    } else if !enabled, let ref = hotKeyRef {
        UnregisterEventHotKey(ref)
        hotKeyRef = nil
    }
}

// MARK: - Picker

/// Keeps the blue highlight although keyboard focus stays in the search field.
final class PickerRowView: NSTableRowView {
    override var isEmphasized: Bool { get { true } set {} }
}

/// Outlook-style row: icon, bold folder name, full path underneath.
final class PickerCell: NSTableCellView {
    private let icon = NSImageView()
    private let name = NSTextField(labelWithString: "")
    private let path = NSTextField(labelWithString: "")

    init() {
        super.init(frame: .zero)
        name.font = .boldSystemFont(ofSize: 14)
        name.lineBreakMode = .byTruncatingTail
        path.font = .systemFont(ofSize: 12)
        path.lineBreakMode = .byTruncatingMiddle
        for view in [icon, name, path] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        NSLayoutConstraint.activate([
            icon.centerXAnchor.constraint(equalTo: leadingAnchor, constant: 28),
            icon.centerYAnchor.constraint(equalTo: centerYAnchor),
            name.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 54),
            name.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            name.bottomAnchor.constraint(equalTo: centerYAnchor, constant: 1),
            path.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            path.trailingAnchor.constraint(equalTo: name.trailingAnchor),
            path.topAnchor.constraint(equalTo: centerYAnchor, constant: 1),
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ m: Mailbox) {
        icon.image = NSImage(systemSymbolName: folderSymbol(m.name), accessibilityDescription: nil)
        name.stringValue = m.name
        path.stringValue = m.fullPath
    }
}

final class PickerPanel: NSPanel, NSSearchFieldDelegate, NSTableViewDataSource, NSTableViewDelegate {
    private let field = NSSearchField()
    private let table = NSTableView()
    private var rows: [Mailbox] = []
    private var recents: [Mailbox] = []
    var all: [Mailbox] = []  // kept between openings so typing can filter before the refresh lands
    var onPick: ((Mailbox) -> Void)?

    override var canBecomeKey: Bool { true }

    init() {
        // Non-activating: Mail stays the active app, so focus is back in Mail when the panel closes.
        super.init(contentRect: NSRect(x: 0, y: 0, width: 460, height: 380),
                   styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        titleVisibility = .hidden
        titlebarAppearsTransparent = true
        isMovableByWindowBackground = true
        isFloatingPanel = true
        level = .floating
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]  // also over full-screen Mail

        field.placeholderString = "Search"
        field.controlSize = .large
        field.font = .systemFont(ofSize: 16)
        field.delegate = self

        let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier("folder"))
        column.resizingMask = .autoresizingMask
        table.addTableColumn(column)
        table.headerView = nil
        table.rowHeight = 47
        table.style = .fullWidth
        table.usesAlternatingRowBackgroundColors = true
        table.target = self
        table.doubleAction = #selector(pickSelected)
        table.refusesFirstResponder = true
        table.allowsEmptySelection = false
        table.dataSource = self
        table.delegate = self

        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true

        let separator = NSBox()
        separator.boxType = .separator
        let cancel = NSButton(title: "Cancel", target: self, action: #selector(NSWindow.close))
        let move = NSButton(title: "Move", target: self, action: #selector(pickSelected))
        move.keyEquivalent = "\r"  // only for the default-button look; Enter is handled by the search field
        for button in [cancel, move] {
            button.controlSize = .large
            button.widthAnchor.constraint(equalToConstant: 84).isActive = true
        }

        let content = NSView()
        for view in [field, scroll, separator, cancel, move] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            field.topAnchor.constraint(equalTo: content.topAnchor, constant: 12),
            field.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 20),
            field.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            scroll.topAnchor.constraint(equalTo: field.bottomAnchor, constant: 12),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            separator.topAnchor.constraint(equalTo: scroll.bottomAnchor),
            separator.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            move.topAnchor.constraint(equalTo: separator.bottomAnchor, constant: 12),
            move.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -20),
            move.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -14),
            cancel.trailingAnchor.constraint(equalTo: move.leadingAnchor, constant: -12),
            cancel.centerYAnchor.constraint(equalTo: move.centerYAnchor),
        ])
        contentView = content
    }

    func open(recents: [Mailbox]) {
        self.recents = recents
        field.stringValue = ""
        reload()
        if let screen = NSScreen.main?.visibleFrame {
            setFrameOrigin(NSPoint(x: screen.midX - frame.width / 2,
                                   y: screen.midY - frame.height / 2 + screen.height / 8))
        }
        orderFrontRegardless()
        makeKey()
        makeFirstResponder(field)
        displayIfNeeded()
    }

    /// Called when a fresh folder list arrives; leaves an untouched recents list (and its selection) alone.
    func refresh(all: [Mailbox]) {
        self.all = all
        if !field.stringValue.allSatisfy(\.isWhitespace) { reload() }
    }

    private func reload() {
        rows = visibleMailboxes(all: all, recents: recents, query: field.stringValue)
        table.reloadData()
        select(0)
    }

    @objc private func pickSelected() {
        if rows.indices.contains(table.selectedRow) { onPick?(rows[table.selectedRow]) }
    }

    private func select(_ row: Int) {
        guard !rows.isEmpty else { return }
        let row = min(max(row, 0), rows.count - 1)
        table.selectRowIndexes([row], byExtendingSelection: false)
        table.scrollRowToVisible(row)
    }

    // A menu-less background app has no Edit menu, so the usual text shortcuts must be routed by hand.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let actions: [String: Selector] = [
            "a": #selector(NSText.selectAll(_:)), "c": #selector(NSText.copy(_:)),
            "v": #selector(NSText.paste(_:)), "x": #selector(NSText.cut(_:)), "z": Selector(("undo:")),
        ]
        if event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
           let action = actions[event.charactersIgnoringModifiers ?? ""] {
            return NSApp.sendAction(action, to: nil, from: self)
        }
        return super.performKeyEquivalent(with: event)
    }

    override func resignKey() {
        super.resignKey()
        close()
    }

    // Search field: typing filters; arrows, Enter and Esc drive the list while focus stays here.
    func controlTextDidChange(_ notification: Notification) { reload() }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.moveDown(_:)): select(table.selectedRow + 1)
        case #selector(NSResponder.moveUp(_:)): select(table.selectedRow - 1)
        case #selector(NSResponder.insertNewline(_:)): pickSelected()
        case #selector(NSResponder.cancelOperation(_:)): close()
        default: return false
        }
        return true
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { PickerRowView() }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        let id = NSUserInterfaceItemIdentifier("cell")
        let cell = tableView.makeView(withIdentifier: id, owner: nil) as? PickerCell ?? PickerCell()
        cell.identifier = id
        cell.show(rows[row])
        return cell
    }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let defaults = UserDefaults.standard
    private let panel = PickerPanel()
    private var statusItem: NSStatusItem!
    private var settingsWindow: NSWindow?
    private lazy var hideCheckbox = NSButton(checkboxWithTitle: "Hide from menu bar", target: self,
                                             action: #selector(toggleHidden))

    private var recents: [Mailbox] {
        get { defaults.data(forKey: "recents").flatMap { try? JSONDecoder().decode([Mailbox].self, from: $0) } ?? [] }
        set { defaults.set(try? JSONEncoder().encode(newValue), forKey: "recents") }
    }

    private var hidden: Bool {
        get { defaults.bool(forKey: "hideFromMenuBar") }
        set {
            defaults.set(newValue, forKey: "hideFromMenuBar")
            statusItem.isVisible = !newValue
            hideCheckbox.state = newValue ? .on : .off
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        panel.onPick = { [unowned self] in pick($0) }

        installHotKeyHandler()
        let workspace = NSWorkspace.shared
        workspace.notificationCenter.addObserver(forName: NSWorkspace.didActivateApplicationNotification,
                                                 object: nil, queue: .main) { note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            setHotKey(enabled: app?.bundleIdentifier == mailBundleID)
        }
        setHotKey(enabled: workspace.frontmostApplication?.bundleIdentifier == mailBundleID)

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: iconSymbol,
                                           accessibilityDescription: "MoveMailToFolder")
        let menu = NSMenu()
        let move = menu.addItem(withTitle: "Move Mail to Folder…", action: #selector(showPicker), keyEquivalent: "m")
        move.keyEquivalentModifierMask = [.control, .command]  // shown as ⌃⌘M, same as the hot key
        move.target = self
        menu.addItem(.separator())
        menu.addItem(withTitle: "Hide from menu bar", action: #selector(toggleHidden), keyEquivalent: "").target = self
        menu.addItem(withTitle: "Quit", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(.separator())
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        menu.addItem(withTitle: "MoveMailToFolder \(version)", action: nil, keyEquivalent: "").isEnabled = false
        statusItem.menu = menu
        hidden = hidden  // apply the stored setting

        // Started by hand -> show the small window; started at login (--login) -> stay silent.
        if !CommandLine.arguments.contains("--login") { showSettings() }
    }

    /// Opening the app while it already runs: the way back once the menu bar icon is hidden.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        showSettings()
        return false
    }

    @objc private func toggleHidden() { hidden.toggle() }

    private func showSettings() {
        if settingsWindow == nil {
            let quit = NSButton(title: "Quit", target: NSApp, action: #selector(NSApplication.terminate(_:)))
            let stack = NSStackView(views: [NSTextField(labelWithString: "Shortcut in Mail: \(hotKeyLabel)"),
                                            hideCheckbox, quit])
            stack.orientation = .vertical
            stack.alignment = .leading
            stack.spacing = 12
            stack.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
            stack.widthAnchor.constraint(greaterThanOrEqualToConstant: 280).isActive = true
            let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
            window.title = "MoveMailToFolder"
            window.isReleasedWhenClosed = false
            window.contentView = stack
            window.setContentSize(stack.fittingSize)
            settingsWindow = window
        }
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow?.center()
        settingsWindow?.makeKeyAndOrderFront(nil)
    }

    @objc func showPicker() {
        if panel.isVisible { panel.makeKey(); return }
        // Nothing to move -> say so right away instead of offering folders.
        do { if try selectedMessageCount() == 0 { throw MailError.noSelection } } catch { report(error); return }
        panel.open(recents: recents)
        // ponytail: folder list is refetched on the main thread at every opening (typing queues
        // meanwhile); move the fetch off the main thread if it ever feels slow.
        // The short delay lets the panel get on screen before the fetch blocks.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [self] in
            do { panel.refresh(all: try fetchMailboxes()) } catch {
                panel.close()
                report(error)
            }
        }
    }

    private func pick(_ mailbox: Mailbox) {
        panel.close()
        do {
            _ = try moveSelection(to: mailbox)
            recents = pushRecent(recents, mailbox)
        } catch {
            // A folder that no longer exists (renamed, deleted) must not stay in the recents.
            if case MailError.missingFolder = error { recents = recents.filter { $0 != mailbox } }
            report(error)
        }
    }

    private func report(_ error: Error) {
        let alert = NSAlert()
        switch error {
        case MailError.noSelection:
            alert.messageText = "No message selected"
        case MailError.notPermitted:
            alert.messageText = "MoveMailToFolder may not control Mail"
            alert.informativeText = "Allow it in System Settings → Privacy & Security → Automation."
        case MailError.missingFolder:
            alert.messageText = "Folder no longer exists"
        case MailError.script(let message):
            alert.messageText = "Mail could not move the message"
            alert.informativeText = message
        default:
            alert.messageText = error.localizedDescription
        }
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
        NSRunningApplication.runningApplications(withBundleIdentifier: mailBundleID).first?.activate()
    }
}

// MARK: - App icon (used by build.sh)

func writeAppIcon(to path: String) throws {
    let side = 1024
    guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                        samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
          let context = NSGraphicsContext(bitmapImageRep: bitmap) else { throw CocoaError(.fileWriteUnknown) }
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = context
    NSColor.systemBlue.setFill()
    NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 185, yRadius: 185).fill()
    let config = NSImage.SymbolConfiguration(pointSize: 420, weight: .medium)
        .applying(NSImage.SymbolConfiguration(paletteColors: [.white]))
    if let symbol = NSImage(systemSymbolName: iconSymbol, accessibilityDescription: nil)?.withSymbolConfiguration(config) {
        let size = symbol.size
        symbol.draw(in: NSRect(x: (Double(side) - size.width) / 2, y: (Double(side) - size.height) / 2,
                               width: size.width, height: size.height))
    }
    NSGraphicsContext.restoreGraphicsState()
    guard let png = bitmap.representation(using: .png, properties: [:]) else { throw CocoaError(.fileWriteUnknown) }
    try png.write(to: URL(fileURLWithPath: path))
}

// MARK: - Main

if let i = CommandLine.arguments.firstIndex(of: "--makeicon"), CommandLine.arguments.count > i + 1 {
    do { try writeAppIcon(to: CommandLine.arguments[i + 1]) } catch { print(error); exit(1) }
    exit(0)
}

if CommandLine.arguments.contains("--selftest") {
    runSelfTest()
    exit(0)
}
if CommandLine.arguments.contains("--list") {  // debugging aid: print every folder Mail reports
    do { try fetchMailboxes().forEach { print($0.fullPath) } } catch { print(error); exit(1) }
    exit(0)
}

let appDelegate = AppDelegate()
NSApplication.shared.delegate = appDelegate
NSApp.setActivationPolicy(.accessory)
NSApp.run()
