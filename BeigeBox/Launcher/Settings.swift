// Beige Box Launcher: the settings window for one machine (a Basilisk II prefs file).
//
// Opened from the launcher (with a machine: has a Name field, closes when done)
// or on its own from a running Beige Box (quits when done).
//
// Lines the window does not manage are kept as they are.

import AppKit

// MARK: - Window controller

final class SettingsController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate {
    let prefsPath: String
    let running: Bool
    let startApp: String?
    let machine: Machine?          // nil: opened on its own, quit when done
    let isNew: Bool
    var onDone: ((Machine?) -> Void)? = nil
    var finished = false
    let nameField = NSTextField()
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
    let wheelPopup = NSPopUpButton()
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

    init(prefsPath: String, running: Bool, startApp: String?, machine: Machine? = nil, isNew: Bool = false) {
        self.prefsPath = machine?.prefsPath ?? prefsPath
        self.running = running
        self.startApp = startApp
        self.machine = machine
        self.isNew = isNew
        self.prefs = PrefsFile(path: machine?.prefsPath ?? prefsPath)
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
        window.title = machine.map { isNew ? "New Machine" : "\($0.name) Settings" } ?? "Beige Box Settings"
        window.delegate = self
        window.isReleasedWhenClosed = false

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
        wheelPopup.addItems(withTitles: ["Move the scroll bar", "Arrow keys (3 lines)", "Page Up and Page Down", "Off"])

        for (p, n, def) in [(modemPopup, modemName, "Midi Mac Modem Port"),
                            (printerPopup, printerName, "Midi Mac Printer Port")] {
            p.addItems(withTitles: ["MIDI", "Off"])
            p.target = self
            p.action = #selector(portChanged)
            n.placeholderString = def
            n.widthAnchor.constraint(equalToConstant: 220).isActive = true
        }

        nameField.stringValue = machine?.name ?? ""
        nameField.widthAnchor.constraint(equalToConstant: 330).isActive = true
        var rows: [[NSView]] = []
        if machine != nil { rows.append([label("Name:"), nameField]) }
        let grid = NSGridView(views: rows + [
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
            [label("Scroll wheel:"), wheelPopup],
            [NSGridCell.emptyContentView, note("Try a key setting if a program doesn't respond to the first one.")],
            [label("Modem port:"), row([modemPopup, modemName])],
            [label("Printer port:"), row([printerPopup, printerName])],
            [NSGridCell.emptyContentView, note("MIDI ports appear in your Mac's MIDI apps under these names.")],
            [label("Network:"), networkCheck],
            [NSGridCell.emptyContentView, proxyCheck],
            [NSGridCell.emptyContentView, note("Lets Netscape and other old browsers open today's sites. In the browser, set the HTTP proxy to 10.0.2.2, port 8765, then open http://beigebox/")],
        ])
        grid.rowSpacing = 10
        grid.columnSpacing = 10
        grid.column(at: 0).xPlacement = .trailing
        grid.rowAlignment = .none
        grid.yPlacement = .center
        let offset = rows.count
        grid.cell(atColumnIndex: 0, rowIndex: 1 + offset).yPlacement = .top
        ramWarningRow = grid.row(at: 6 + offset)

        let cancel = button("Cancel", #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let save = button(startApp != nil ? "Save and Start" : (isNew ? "Create" : "Save"), #selector(save))
        save.keyEquivalent = "\r"
        var bottom: [NSView] = []
        if running {
            bottom.append(note("This Mac is running. Changes take effect the next time it starts."))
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

        switch prefs.value("mousewheelmode") {
        case "1": wheelPopup.selectItem(at: 1)
        case "0": wheelPopup.selectItem(at: 2)
        case "2": wheelPopup.selectItem(at: 3)
        default: wheelPopup.selectItem(at: 0)
        }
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
            alert("Choose a ROM file", "Beige Box needs a Macintosh ROM file to start. A Quadra 650 ROM is recommended.")
            return
        }
        if disks.isEmpty {
            alert("Add a startup disk", "Add a disk image with System 7 (or Mac OS 8.1) installed.")
            return
        }
        let size = sizePopup.titleOfSelectedItem!.replacingOccurrences(of: " × ", with: "/")
        // Renaming a machine renames its folder
        var target = machine
        if let m = machine {
            let newName = Machine.cleanName(nameField.stringValue)
            if newName != m.name {
                if running {
                    alert("Can't rename a running Mac", "Shut down \(m.name) first, then rename it.")
                    return
                }
                let dest = Machine(name: newName)
                if FileManager.default.fileExists(atPath: dest.folder) {
                    alert("That name is taken", "Another machine is already called \(newName).")
                    return
                }
                do {
                    try FileManager.default.moveItem(atPath: m.folder, toPath: dest.folder)
                } catch {
                    alert("Could not rename", error.localizedDescription)
                    return
                }
                var s = LauncherSettings.load()
                if s.autoStart == m.name { s.autoStart = newName; s.save() }
                target = dest
            }
            prefs.set([("title", [target!.name])])
        }
        prefs.set([
            ("rom", [romField.stringValue]),
            ("disk", disks.map { ($0.readOnly ? "*" : "") + $0.path }),
            ("extfs", sharedField.stringValue.isEmpty ? [] : [sharedField.stringValue]),
            ("ramsize", ["\(ramSizes[ramPopup.indexOfSelectedItem] << 20)"]),
            ("screen", ["\(modePopup.indexOfSelectedItem == 1 ? "dga" : "win")/\(size)"]),
            ("displaycolordepth", ["\(depths[depthPopup.indexOfSelectedItem].1)"]),
            ("mousewheelmode", [["3", "1", "0", "2"][max(wheelPopup.indexOfSelectedItem, 0)]]),
            ("seriala", portValue(modemPopup, modemName)),
            ("serialb", portValue(printerPopup, printerName)),
            ("ether", networkCheck.state == .on ? ["slirp"] : []),
            ("webproxy", [proxyCheck.state == .on ? "true" : "false"]),
        ])
        do {
            try prefs.write(to: target?.prefsPath ?? prefsPath)
        } catch {
            alert("Could not save settings", error.localizedDescription)
            return
        }
        if machine != nil {
            finish(target)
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

    @objc func cancel() {
        if machine == nil { NSApp.terminate(nil); return }
        if isNew, let m = machine { try? FileManager.default.removeItem(atPath: m.folder) }
        finish(nil)
    }

    func finish(_ m: Machine?) {
        finished = true
        onDone?(m)
        window.close()
    }

    func windowWillClose(_ notification: Notification) {
        if machine == nil { NSApp.terminate(nil); return }
        if !finished {
            finished = true
            if isNew, let m = machine { try? FileManager.default.removeItem(atPath: m.folder) }
            onDone?(nil)
        }
    }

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

