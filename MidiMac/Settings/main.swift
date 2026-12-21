// Midi Mac Settings: a native editor for Midi Mac's Basilisk II prefs file.
//
// Usage: "Midi Mac Settings" <prefs-file> [--running] [--start <Midi Mac.app>]
//   --running   Midi Mac is open; changes apply the next time it starts.
//   --start     After saving, open this app (first-run setup).
//
// Lines the panel does not manage are kept as they are.

import AppKit

// MARK: - Prefs file model

struct PrefsFile {
    var lines: [(key: String, value: String)] = []   // key "" = comment or blank line (value holds it)

    init(path: String) {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return }
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty || line.hasPrefix("#") {
                lines.append(("", line))
                continue
            }
            if let sp = line.firstIndex(of: " ") {
                lines.append((String(line[..<sp]), String(line[line.index(after: sp)...])))
            } else {
                lines.append((line, ""))
            }
        }
        while let last = lines.last, last.key.isEmpty, last.value.isEmpty { lines.removeLast() }
    }

    func value(_ key: String) -> String? { lines.first { $0.key == key }?.value }
    func values(_ key: String) -> [String] { lines.filter { $0.key == key }.map { $0.value } }

    // Replace every line for these keys with the new values, keeping the rest in order.
    mutating func set(_ managed: [(String, [String])]) {
        let keys = Set(managed.map { $0.0 })
        let kept = lines.filter { !keys.contains($0.key) }
        var out: [(key: String, value: String)] = []
        for (k, vs) in managed { for v in vs { out.append((k, v)) } }
        lines = out + kept
    }

    func write(to path: String) throws {
        let text = lines.map { $0.key.isEmpty ? $0.value : ($0.value.isEmpty ? $0.key : "\($0.key) \($0.value)") }
            .joined(separator: "\n") + "\n"
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

struct Disk { var path: String; var readOnly: Bool }

// MARK: - Window controller

final class SettingsController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let prefsPath: String
    let running: Bool
    let startApp: String?
    var prefs: PrefsFile
    var disks: [Disk] = []

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 640),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let romField = NSTextField()
    let sharedField = NSTextField()
    let diskTable = NSTableView()
    let ramPopup = NSPopUpButton()
    let ramWarning = NSTextField(labelWithString: "")
    var ramWarningRow: NSGridRow?
    let sizePopup = NSPopUpButton()
    let modePopup = NSPopUpButton()
    let depthPopup = NSPopUpButton()
    let modemPopup = NSPopUpButton()
    let modemName = NSTextField()
    let printerPopup = NSPopUpButton()
    let printerName = NSTextField()
    let networkCheck = NSButton(checkboxWithTitle: "Internet access for the emulated Mac", target: nil, action: nil)
    let proxyCheck = NSButton(checkboxWithTitle: "Web proxy for old browsers", target: nil, action: nil)

    let ramSizes = [4, 8, 12, 14, 16, 24, 32, 64, 128, 256]
    let screenSizes = ["512x384", "640x480", "800x600", "832x624", "1024x768", "1152x870",
                       "1280x960", "1280x1024", "1440x900", "1600x1200", "1920x1080"]
    let depths: [(String, Int)] = [("Black & White", 1), ("4 Grays", 2), ("16 Colors", 4),
                                   ("256 Colors", 8), ("Thousands", 16), ("Millions", 32)]

    init(prefsPath: String, running: Bool, startApp: String?) {
        self.prefsPath = prefsPath
        self.running = running
        self.startApp = startApp
        self.prefs = PrefsFile(path: prefsPath)
        super.init()
        build()
        load()
    }

    // MARK: Layout

    func label(_ s: String) -> NSTextField {
        let l = NSTextField(labelWithString: s)
        l.alignment = .right
        return l
    }

    func button(_ title: String, _ action: Selector) -> NSButton {
        let b = NSButton(title: title, target: self, action: action)
        b.bezelStyle = .rounded
        return b
    }

    func row(_ views: [NSView]) -> NSStackView {
        let s = NSStackView(views: views)
        s.orientation = .horizontal
        s.spacing = 8
        return s
    }

    func note(_ s: String) -> NSTextField {
        let l = NSTextField(wrappingLabelWithString: s)
        l.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        l.textColor = .secondaryLabelColor
        return l
    }

    func build() {
        window.title = "Midi Mac Settings"
        window.delegate = self

        romField.placeholderString = "Choose a Mac ROM file (Quadra 650 recommended)"
        sharedField.placeholderString = "None"
        for f in [romField, sharedField] {
            f.isEditable = false
            f.lineBreakMode = .byTruncatingMiddle
            f.widthAnchor.constraint(greaterThanOrEqualToConstant: 330).isActive = true
        }

        // Disks table
        let nameCol = NSTableColumn(identifier: .init("name"))
        nameCol.title = "Disk image (the first startup disk found is used)"
        nameCol.width = 360
        let roCol = NSTableColumn(identifier: .init("ro"))
        roCol.title = "Read-only"
        roCol.width = 70
        diskTable.addTableColumn(nameCol)
        diskTable.addTableColumn(roCol)
        diskTable.dataSource = self
        diskTable.delegate = self
        diskTable.rowHeight = 20
        diskTable.usesAlternatingRowBackgroundColors = true
        let scroll = NSScrollView()
        scroll.documentView = diskTable
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder
        scroll.heightAnchor.constraint(equalToConstant: 130).isActive = true
        scroll.widthAnchor.constraint(equalToConstant: 450).isActive = true
        let diskButtons = row([button("Add…", #selector(addDisk)), button("Remove", #selector(removeDisk)),
                               button("Move Up", #selector(moveUp)), button("Move Down", #selector(moveDown))])

        for mb in ramSizes { ramPopup.addItem(withTitle: mb == 14 ? "14 MB (recommended)" : "\(mb) MB") }
        ramPopup.target = self
        ramPopup.action = #selector(ramChanged)
        ramWarning.textColor = .systemOrange
        ramWarning.font = .systemFont(ofSize: NSFont.smallSystemFontSize)

        sizePopup.addItems(withTitles: screenSizes.map { $0.replacingOccurrences(of: "x", with: " × ") })
        modePopup.addItems(withTitles: ["Window", "Full Screen"])
        depthPopup.addItems(withTitles: depths.map { $0.0 })

        for (p, n, def) in [(modemPopup, modemName, "Midi Mac Modem Port"),
                            (printerPopup, printerName, "Midi Mac Printer Port")] {
            p.addItems(withTitles: ["MIDI", "Off"])
            p.target = self
            p.action = #selector(portChanged)
            n.placeholderString = def
            n.widthAnchor.constraint(equalToConstant: 220).isActive = true
        }

        let grid = NSGridView(views: [
            [label("ROM:"), row([romField, button("Choose…", #selector(chooseROM))])],
            [label("Disks:"), scroll],
            [NSGridCell.emptyContentView, diskButtons],
            [label("Shared folder:"), row([sharedField, button("Choose…", #selector(chooseShared)),
                                           button("None", #selector(clearShared))])],
            [NSGridCell.emptyContentView, note("Shows up as a disk called Shared. Needs System 7.6 or later.")],
            [label("Memory:"), ramPopup],
            [NSGridCell.emptyContentView, ramWarning],
            [label("Screen:"), row([sizePopup, modePopup])],
            [label("Colors:"), depthPopup],
            [label("Modem port:"), row([modemPopup, modemName])],
            [label("Printer port:"), row([printerPopup, printerName])],
            [NSGridCell.emptyContentView, note("MIDI ports appear in your Mac's MIDI apps under these names.")],
            [label("Network:"), networkCheck],
            [NSGridCell.emptyContentView, proxyCheck],
            [NSGridCell.emptyContentView, note("Lets Netscape and other old browsers open today's sites. In the browser, set the HTTP proxy to 10.0.2.2, port 8765, then open http://midimac/")],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .none
        grid.yPlacement = .center
        grid.cell(atColumnIndex: 0, rowIndex: 1).yPlacement = .top
        ramWarningRow = grid.row(at: 6)

        let cancel = button("Cancel", #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let save = button(startApp != nil ? "Save and Start" : "Save", #selector(save))
        save.keyEquivalent = "\r"
        var bottom: [NSView] = []
        if running {
            bottom.append(note("Midi Mac is running. Changes take effect the next time it starts."))
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = row(bottom + [spacer, cancel, save])

        let main = NSStackView(views: [grid, buttons])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 18
        main.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        buttons.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -40).isActive = true
        window.contentView = main
        window.setContentSize(main.fittingSize)
    }

    // MARK: Load and save

    func load() {
        romField.stringValue = prefs.value("rom") ?? ""
        sharedField.stringValue = prefs.value("extfs") ?? ""
        disks = prefs.values("disk").map { v in
            v.hasPrefix("*") ? Disk(path: String(v.dropFirst()), readOnly: true) : Disk(path: v, readOnly: false)
        }
        diskTable.reloadData()

        let ram = (Int(prefs.value("ramsize") ?? "") ?? 14 << 20) >> 20
        ramPopup.selectItem(at: ramSizes.firstIndex(of: ram) ?? ramSizes.firstIndex(of: 14)!)
        ramChanged()

        let screen = (prefs.value("screen") ?? "win/1024/768").split(separator: "/")
        modePopup.selectItem(at: screen.first == "dga" ? 1 : 0)
        if screen.count == 3, let i = screenSizes.firstIndex(of: "\(screen[1])x\(screen[2])") {
            sizePopup.selectItem(at: i)
        } else if screen.count == 3 {
            sizePopup.addItem(withTitle: "\(screen[1]) × \(screen[2])")
            sizePopup.selectItem(at: sizePopup.numberOfItems - 1)
        } else {
            sizePopup.selectItem(at: screenSizes.firstIndex(of: "1024x768")!)
        }

        let depth = Int(prefs.value("displaycolordepth") ?? "") ?? 8
        depthPopup.selectItem(at: depths.firstIndex { $0.1 == depth || ($0.1 == 16 && depth == 15) || ($0.1 == 32 && depth == 24) } ?? 3)

        loadPort(prefs.value("seriala"), modemPopup, modemName)
        loadPort(prefs.value("serialb"), printerPopup, printerName)
        networkCheck.state = (prefs.value("ether") ?? "") == "slirp" ? .on : .off
        proxyCheck.state = (prefs.value("webproxy") ?? "true") == "false" ? .off : .on
        portChanged()
    }

    func loadPort(_ v: String?, _ popup: NSPopUpButton, _ name: NSTextField) {
        guard let v = v, !v.isEmpty else { popup.selectItem(at: 1); return }
        if v == "midi" { popup.selectItem(at: 0); return }
        if v.hasPrefix("midi:") { popup.selectItem(at: 0); name.stringValue = String(v.dropFirst(5)); return }
        // Some other device (a host serial port): keep it as an extra choice
        popup.addItem(withTitle: "Other: \(v)")
        popup.lastItem?.representedObject = v
        popup.selectItem(at: popup.numberOfItems - 1)
    }

    func portValue(_ popup: NSPopUpButton, _ name: NSTextField) -> [String] {
        switch popup.indexOfSelectedItem {
        case 0:
            let n = name.stringValue.trimmingCharacters(in: .whitespaces)
            return [n.isEmpty ? "midi" : "midi:\(n)"]
        case 1: return []
        default: return [popup.selectedItem?.representedObject as? String ?? ""]
        }
    }

    @objc func save() {
        if romField.stringValue.isEmpty {
            alert("Choose a ROM file", "Midi Mac needs a Macintosh ROM file to start. A Quadra 650 ROM is recommended.")
            return
        }
        if disks.isEmpty {
            alert("Add a startup disk", "Add a disk image with System 7 (or Mac OS 8.1) installed.")
            return
        }
        let size = sizePopup.titleOfSelectedItem!.replacingOccurrences(of: " × ", with: "/")
        prefs.set([
            ("rom", [romField.stringValue]),
            ("disk", disks.map { ($0.readOnly ? "*" : "") + $0.path }),
            ("extfs", sharedField.stringValue.isEmpty ? [] : [sharedField.stringValue]),
            ("ramsize", ["\(ramSizes[ramPopup.indexOfSelectedItem] << 20)"]),
            ("screen", ["\(modePopup.indexOfSelectedItem == 1 ? "dga" : "win")/\(size)"]),
            ("displaycolordepth", ["\(depths[depthPopup.indexOfSelectedItem].1)"]),
            ("seriala", portValue(modemPopup, modemName)),
            ("serialb", portValue(printerPopup, printerName)),
            ("ether", networkCheck.state == .on ? ["slirp"] : []),
            ("webproxy", [proxyCheck.state == .on ? "true" : "false"]),
        ])
        do {
            try prefs.write(to: prefsPath)
        } catch {
            alert("Could not save settings", error.localizedDescription)
            return
        }
        if let app = startApp {
            NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app),
                                               configuration: NSWorkspace.OpenConfiguration()) { _, _ in
                DispatchQueue.main.async { NSApp.terminate(nil) }
            }
        } else {
            NSApp.terminate(nil)
        }
    }

    @objc func cancel() { NSApp.terminate(nil) }
    func windowWillClose(_ notification: Notification) { NSApp.terminate(nil) }

    func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.beginSheetModal(for: window)
    }

    // MARK: Actions

    func choose(files: Bool, start: String) -> String? {
        let p = NSOpenPanel()
        p.canChooseFiles = files
        p.canChooseDirectories = !files
        p.allowsMultipleSelection = false
        if !start.isEmpty { p.directoryURL = URL(fileURLWithPath: (start as NSString).deletingLastPathComponent) }
        return p.runModal() == .OK ? p.url?.path : nil
    }

    @objc func chooseROM() { if let p = choose(files: true, start: romField.stringValue) { romField.stringValue = p } }
    @objc func chooseShared() { if let p = choose(files: false, start: sharedField.stringValue) { sharedField.stringValue = p } }
    @objc func clearShared() { sharedField.stringValue = "" }

    @objc func addDisk() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.message = "Choose disk images (.dsk, .img, .hfv, .iso, .toast). CD images are best added read-only."
        if let last = disks.last { p.directoryURL = URL(fileURLWithPath: (last.path as NSString).deletingLastPathComponent) }
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            let ext = u.pathExtension.lowercased()
            disks.append(Disk(path: u.path, readOnly: ext == "iso" || ext == "toast" || ext == "cdr"))
        }
        diskTable.reloadData()
    }

    @objc func removeDisk() {
        let r = diskTable.selectedRow
        guard r >= 0 else { return }
        disks.remove(at: r)
        diskTable.reloadData()
    }

    @objc func moveUp() { move(-1) }
    @objc func moveDown() { move(1) }
    func move(_ d: Int) {
        let r = diskTable.selectedRow
        guard r >= 0, r + d >= 0, r + d < disks.count else { return }
        disks.swapAt(r, r + d)
        diskTable.reloadData()
        diskTable.selectRowIndexes([r + d], byExtendingSelection: false)
    }

    @objc func ramChanged() {
        let mb = ramSizes[max(ramPopup.indexOfSelectedItem, 0)]
        ramWarning.stringValue = mb > 14
            ? "Older programs such as Deluxe Music freeze with 16 MB or more."
            : ""
        ramWarningRow?.isHidden = mb <= 14
    }

    @objc func portChanged() {
        modemName.isEnabled = modemPopup.indexOfSelectedItem == 0
        printerName.isEnabled = printerPopup.indexOfSelectedItem == 0
    }

    @objc func toggleReadOnly(_ sender: NSButton) {
        let r = diskTable.row(for: sender)
        guard r >= 0 else { return }
        disks[r].readOnly = sender.state == .on
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { disks.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let d = disks[row]
        if col?.identifier.rawValue == "ro" {
            let b = NSButton(checkboxWithTitle: "", target: self, action: #selector(toggleReadOnly(_:)))
            b.state = d.readOnly ? .on : .off
            return b
        }
        let t = NSTextField(labelWithString: (d.path as NSString).lastPathComponent)
        t.toolTip = d.path
        t.lineBreakMode = .byTruncatingMiddle
        if !FileManager.default.fileExists(atPath: d.path) {
            t.stringValue += " (missing)"
            t.textColor = .systemRed
        }
        return t
    }
}

// MARK: - Main

let args = CommandLine.arguments
guard args.count >= 2 else {
    FileHandle.standardError.write("usage: \(args[0]) <prefs-file> [--running] [--start <app>]\n".data(using: .utf8)!)
    exit(2)
}
var startApp: String? = nil
if let i = args.firstIndex(of: "--start"), i + 1 < args.count { startApp = args[i + 1] }

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let menu = NSMenu()
let appItem = NSMenuItem()
menu.addItem(appItem)
let appMenu = NSMenu()
appMenu.addItem(withTitle: "Quit Midi Mac Settings", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
appItem.submenu = appMenu
let editItem = NSMenuItem()
menu.addItem(editItem)
let editMenu = NSMenu(title: "Edit")
editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
editItem.submenu = editMenu
app.mainMenu = menu

let controller = SettingsController(prefsPath: args[1], running: args.contains("--running"), startApp: startApp)
controller.window.center()
controller.window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
