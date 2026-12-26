// Beige Box Launcher: the settings window for one machine (a Basilisk II prefs file).
//
// Opened from the launcher (with a machine: has a Name field, closes when done)
// or on its own from a running Beige Box (quits when done).
//
// It has three tabs: Machine, ROM and Communication. Lines in the file that the
// window does not manage are kept as they are.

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
    var loadedPorts: [String: [String]] = [:]

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 640),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let tabs = NSTabView()
    let romPopup = NSPopUpButton()
    let romSpecs = NSTextField(wrappingLabelWithString: "")
    let romStatus = NSTextField(wrappingLabelWithString: "")
    let cpuPopup = NSPopUpButton()
    let fpuCheck = NSButton(checkboxWithTitle: "Floating-point unit (FPU)", target: nil, action: nil)
    let modelPopup = NSPopUpButton()
    var rom = ""                   // Path of the chosen ROM
    let soundPopup = NSPopUpButton()
    let delayPopup = NSPopUpButton()
    let swapCheck = NSButton(checkboxWithTitle: "Swap the Option and Command keys", target: nil, action: nil)
    let cdCheck = NSButton(checkboxWithTitle: "Use a CD drive connected to this computer", target: nil, action: nil)
    let forwardField = NSTextField()
    let sharedField = NSTextField()
    let diskTable = NSTableView()
    let ramPopup = NSPopUpButton()
    let lowCheck = NSButton(checkboxWithTitle: "Keep older programs below 16 MB", target: nil, action: nil)
    var lowRows: [NSGridRow] = []
    var rows68K: [NSGridRow] = []  // What a Power Mac doesn't have
    var isPowerPC = false          // Decided by the ROM
    var guide: InternetGuide?
    let limitsNote = NSTextField(wrappingLabelWithString: "")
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

    let ramSizes = [4, 8, 12, 14, 16, 24, 32, 64, 128, 256, 512]
    let screenSizes = ["512x384", "640x480", "800x600", "832x624", "1024x768", "1152x870",
                       "1280x960", "1280x1024", "1440x900", "1600x1200", "1920x1080"]
    let processors = [("68020", 2), ("68030", 3), ("68040", 4)]
    let models = [("Quadra 900 (for System 7.5 to Mac OS 8.1)", 14), ("Mac IIci (for System 7.0 to 7.6.1)", 5)]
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
        l.preferredMaxLayoutWidth = 440
        return l
    }

    // Labels on the left, controls on the right
    func grid(_ rows: [[NSView]]) -> NSGridView {
        let g = NSGridView(views: rows)
        g.rowSpacing = 9
        g.columnSpacing = 10
        g.column(at: 0).xPlacement = .trailing
        g.rowAlignment = .none
        g.yPlacement = .center
        return g
    }

    func build() {
        window.title = machine.map { isNew ? "New Machine" : "\($0.name) Settings" } ?? "Beige Box Settings"
        window.delegate = self
        window.isReleasedWhenClosed = false

        sharedField.placeholderString = "None"
        sharedField.isEditable = false
        sharedField.lineBreakMode = .byTruncatingMiddle
        sharedField.widthAnchor.constraint(equalToConstant: 300).isActive = true

        // Disks table
        let nameCol = NSTableColumn(identifier: .init("name"))
        nameCol.title = "Drive"
        nameCol.width = 160
        let fileCol = NSTableColumn(identifier: .init("file"))
        fileCol.title = "Disk image"
        fileCol.width = 180
        let roCol = NSTableColumn(identifier: .init("ro"))
        roCol.title = "Read-only"
        roCol.width = 80
        diskTable.addTableColumn(nameCol)
        diskTable.addTableColumn(fileCol)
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

        for mb in ramSizes { ramPopup.addItem(withTitle: mb == 14 ? "14 MB (standard)" : mb == 64 ? "64 MB (best for browsing)" : "\(mb) MB") }
        ramPopup.target = self
        ramPopup.action = #selector(ramChanged)

        sizePopup.addItems(withTitles: screenSizes.map { $0.replacingOccurrences(of: "x", with: " × ") })
        modePopup.addItems(withTitles: ["Window", "Full Screen"])
        depthPopup.addItems(withTitles: depths.map { $0.0 })
        wheelPopup.addItems(withTitles: ["Move the scroll bar", "Arrow keys (3 lines)", "Page Up and Page Down", "Off"])

        for (p, n, def) in [(modemPopup, modemName, "Midi Mac Modem Port"),
                            (printerPopup, printerName, "Midi Mac Printer Port")] {
            p.target = self
            p.action = #selector(portChanged)
            p.widthAnchor.constraint(lessThanOrEqualToConstant: 280).isActive = true
            // Show an adapter that was plugged in after the window opened
            NotificationCenter.default.addObserver(self, selector: #selector(portMenuOpens(_:)),
                                                   name: NSPopUpButton.willPopUpNotification, object: p)
            n.placeholderString = def
            n.widthAnchor.constraint(equalToConstant: 220).isActive = true
        }

        for (popup, titles) in [(cpuPopup, processors.map { $0.0 }), (modelPopup, models.map { $0.0 }),
                                (delayPopup, ["Normal", "Short", "Shortest (may crackle)"])] {
            popup.addItems(withTitles: titles)
        }
        romPopup.target = self
        romPopup.action = #selector(romChanged)
        romPopup.widthAnchor.constraint(equalToConstant: 400).isActive = true
        cpuPopup.target = self
        cpuPopup.action = #selector(cpuChanged)
        romSpecs.preferredMaxLayoutWidth = 400
        romStatus.preferredMaxLayoutWidth = 400
        soundPopup.widthAnchor.constraint(equalToConstant: 300).isActive = true
        forwardField.placeholderString = "For example 8080:80, 2121:21"
        forwardField.widthAnchor.constraint(equalToConstant: 300).isActive = true

        nameField.stringValue = machine?.name ?? ""
        nameField.widthAnchor.constraint(equalToConstant: 300).isActive = true
        let empty = NSGridCell.emptyContentView
        let lowNote = note("Programs that aren't \u{201C}32-bit clean\u{201D}, such as Deluxe Music, freeze above that. The others can use all of the memory.")
        let machineTab = grid((machine != nil ? [[label("VM Name:"), nameField]] : []) + [
            [label("Disks:"), scroll],
            [empty, diskButtons],
            [empty, note("The first disk in the list with a System Folder starts the Mac.")],
            [empty, cdCheck],
            [label("Shared folder:"), row([sharedField, button("Choose\u{2026}", #selector(chooseShared)),
                                           button("None", #selector(clearShared))])],
            [empty, note("Shows up as a disk called Shared. Needs System 7.6 or later.")],
            [label("Memory:"), ramPopup],
            [empty, lowCheck],
            [empty, lowNote],
            [label("Screen:"), row([sizePopup, modePopup])],
            [label("Colors:"), depthPopup],
            [label("Sound output:"), soundPopup],
            [label("Sound delay:"), delayPopup],
            [label("Scroll wheel:"), wheelPopup],
            [empty, note("Try a key setting if a program doesn't respond to the first one.")],
            [label("Keyboard:"), swapCheck],
        ])
        machineTab.cell(for: scroll)?.row?.cell(at: 0).yPlacement = .top
        lowRows = [lowCheck, lowNote].compactMap { machineTab.cell(for: $0)?.row }

        let modelNote = note("Mac OS 8 needs the 68040 and the Quadra 900. The old Mac calls itself by this model, whatever the ROM.")
        limitsNote.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        limitsNote.textColor = .secondaryLabelColor
        limitsNote.preferredMaxLayoutWidth = 440
        let romTab = grid([
            [label("ROM:"), romPopup],
            [empty, row([button("Add ROM\u{2026}", #selector(addROM)), button("Open ROMs Folder", #selector(openROMs))])],
            [empty, romStatus],
            [label("Made for:"), romSpecs],
            [label("Processor:"), cpuPopup],
            [empty, fpuCheck],
            [label("Mac model:"), modelPopup],
            [empty, modelNote],
            [label("Speed:"), note("As fast as this computer can go. There is no clock speed to set.")],
            [label("Limits:"), limitsNote],
        ])
        rows68K = [cpuPopup, fpuCheck, modelPopup, modelNote].compactMap { romTab.cell(for: $0)?.row }
            + [depthPopup].compactMap { machineTab.cell(for: $0)?.row }
        for v in [romSpecs] { romTab.cell(for: v)?.row?.cell(at: 0).yPlacement = .top }

        let communicationTab = grid([
            [label("Modem port:"), row([modemPopup, modemName])],
            [label("Printer port:"), row([printerPopup, printerName])],
            [empty, note("A MIDI port appears in your Mac's MIDI apps under the name shown here. To connect it straight to a synthesizer or keyboard, use the MIDI menu while the old Mac is running, where you can also change what a port is. A USB serial adapter connects to a serial port instead, such as the one on some synthesizers or a modem. Plug it straight into your Mac: some lose data through a dock or hub.")],
            [label("Network:"), networkCheck],
            [empty, proxyCheck],
            [empty, note("Lets Netscape, Internet Explorer and other old browsers open today's sites.")],
            [empty, button("Internet Setup Guide\u{2026}", #selector(showGuide))],
            [label("Forward ports:"), forwardField],
            [empty, note("For a web or FTP server on the old Mac: the port on this computer, then the port on the old Mac. Other computers on your network can connect to it too.")],
        ])
        for (title, g) in [("Machine", machineTab), ("ROM", romTab), ("Communication", communicationTab)] {
            let item = NSTabViewItem(identifier: title)
            item.label = title
            let v = NSView()
            v.addSubview(g)
            g.translatesAutoresizingMaskIntoConstraints = false
            NSLayoutConstraint.activate([
                g.topAnchor.constraint(equalTo: v.topAnchor, constant: 16),
                g.leadingAnchor.constraint(equalTo: v.leadingAnchor, constant: 16),
                g.trailingAnchor.constraint(lessThanOrEqualTo: v.trailingAnchor, constant: -16),
                g.bottomAnchor.constraint(lessThanOrEqualTo: v.bottomAnchor, constant: -16),
            ])
            item.view = v
            tabs.addTabViewItem(item)
        }

        let cancel = button("Cancel", #selector(cancel))
        cancel.keyEquivalent = "\u{1b}"
        let save = button(startApp != nil ? "Save and Start" : (isNew ? "Create" : "Save"), #selector(save))
        save.keyEquivalent = "\r"
        var bottom: [NSView] = []
        if running {
            bottom.append(note("This Mac is running. Changes to its ports take effect right away, others the next time it starts."))
        }
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = row(bottom + [spacer, cancel, save])

        let main = NSStackView(views: [tabs, buttons])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 16
        main.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 20, right: 20)
        for v in [tabs, buttons] { v.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -40).isActive = true }
        window.contentView = main
        // Room for the largest tab
        let sizes = [machineTab, romTab, communicationTab].map { $0.fittingSize }
        tabs.widthAnchor.constraint(equalToConstant: sizes.map { $0.width }.max()! + 52).isActive = true
        tabs.heightAnchor.constraint(equalToConstant: sizes.map { $0.height }.max()! + 80).isActive = true
        window.setContentSize(main.fittingSize)
    }

    // MARK: Load and save

    func load() {
        rom = prefs.value("rom") ?? ""
        if rom.isEmpty { rom = ROMFolder.all(and: []).first { $0.works && $0.intact }?.path ?? "" }
        let cpu = min(max(Int(prefs.value("cpu") ?? "") ?? 3, 2), 4)
        cpuPopup.selectItem(at: processors.firstIndex { $0.1 == cpu }!)
        fpuCheck.state = prefs.value("fpu") == "true" ? .on : .off
        let model = Int(prefs.value("modelid") ?? "") ?? 5
        if let i = models.firstIndex(where: { $0.1 == model }) {
            modelPopup.selectItem(at: i)
        } else {
            modelPopup.addItem(withTitle: "Other (\(model))")
            modelPopup.selectItem(at: models.count)
        }
        cpuChanged()

        soundPopup.addItem(withTitle: "Same as in Beige Box Preferences")
        soundPopup.addItem(withTitle: "Same as this Mac")
        soundPopup.lastItem?.representedObject = "system"
        soundPopup.addItem(withTitle: "Off")
        let sound = prefs.value("soundoutput")
        addSoundOutputs(to: soundPopup, selected: sound == "system" ? nil : sound)
        if sound == "system" { soundPopup.selectItem(at: 1) }
        if prefs.value("nosound") == "true" { soundPopup.selectItem(at: 2) }
        delayPopup.selectItem(at: min(max(Int(prefs.value("sound_buffer") ?? "") ?? 0, 0), 2))
        swapCheck.state = prefs.value("swap_opt_cmd") == "true" ? .on : .off
        cdCheck.state = prefs.value("nocdrom") == "true" ? .off : .on
        forwardField.stringValue = prefs.values("redir").map(shortRedir).joined(separator: ", ")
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
        loadedPorts = ["seriala": portValue(modemPopup, modemName), "serialb": portValue(printerPopup, printerName)]
        networkCheck.state = (prefs.value("ether") ?? "") == "slirp" ? .on : .off
        proxyCheck.state = (prefs.value("webproxy") ?? "true") == "false" ? .off : .on
        lowCheck.state = prefs.value("nolowlaunch") == "true" ? .off : .on
        portChanged()
        fillROMs()
        showKind()
    }

    // A 68K Mac or a Power Mac: show only what it has
    func showKind() {
        isPowerPC = ROMInfo.isPowerPC(rom)
        for r in rows68K { r.isHidden = isPowerPC }
        for (i, mb) in ramSizes.enumerated() { ramPopup.item(at: i)?.isHidden = isPowerPC ? mb < 32 : mb > 256 }
        if ramPopup.selectedItem?.isHidden == true { ramPopup.selectItem(at: ramSizes.firstIndex(of: isPowerPC ? 128 : 64)!) }
        wheelPopup.item(at: 0)?.isHidden = isPowerPC            // That's done with 68K code
        if isPowerPC, wheelPopup.indexOfSelectedItem == 0 { wheelPopup.selectItem(at: 1) }
        limitsNote.stringValue = isPowerPC
            ? "\(ROMInfo(path: rom)?.systems ?? "System 7.6 to Mac OS 9.0.4"). OS X windows, old menus in the Mac\u{2019}s menu bar and Mac apps for old programs only work with a 68K Mac."
            : "System 7.0 to Mac OS 8.1. For programs that need a PowerPC processor, use a Power Mac\u{2019}s ROM (in a machine of its own)."
        ramChanged()
    }

    // "tcp:8080::80" in the file is "8080:80" in the window. Anything else is shown as it is.
    func shortRedir(_ s: String) -> String {
        let p = s.components(separatedBy: ":")
        return p.count == 4 && p[0] == "tcp" && p[2].isEmpty ? "\(p[1]):\(p[3])" : s
    }

    // nil if it isn't right
    func redirs() -> [String]? {
        var out: [String] = []
        for part in forwardField.stringValue.split(whereSeparator: { $0 == "," || $0 == " " }) {
            let p = part.components(separatedBy: ":")
            let ports = p.count == 2 ? p : (p.count == 4 && ["tcp", "udp"].contains(p[0]) ? [p[1], p[3]] : [])
            guard ports.count == 2, ports.allSatisfy({ (1...65535).contains(Int($0) ?? 0) }) else { return nil }
            out.append(p.count == 2 ? "tcp:\(p[0])::\(p[1])" : String(part))
        }
        return out
    }

    func loadPort(_ v: String?, _ popup: NSPopUpButton, _ name: NSTextField) {
        fillPortMenu(popup, selected: v)
        if let v = v, v.hasPrefix("midi:") { name.stringValue = String(v.dropFirst(5)) }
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
        if rom.isEmpty {
            tabs.selectTabViewItem(withIdentifier: "ROM")
            alert("Add a ROM file", "Beige Box needs a Macintosh ROM file to start. A Quadra 650 ROM is recommended.")
            return
        }
        if FileManager.default.fileExists(atPath: rom), ROMInfo(path: rom)?.works != true {
            tabs.selectTabViewItem(withIdentifier: "ROM")
            alert("This ROM won\u{2019}t start", "Choose another one. A Quadra 650 ROM is recommended.")
            return
        }
        if disks.isEmpty {
            tabs.selectTabViewItem(withIdentifier: "Machine")
            alert("Add a startup disk", "Add a disk image with a system installed.")
            return
        }
        guard let forwards = redirs() else {
            tabs.selectTabViewItem(withIdentifier: "Communication")
            alert("Check the ports to forward", "Write each one as two numbers, such as 8080:80, with commas between them.")
            return
        }
        // Changed in the old Mac's MIDI menu while this window was open, but not here? Then that counts.
        let saved = PrefsFile(path: prefsPath)
        func port(_ key: String, _ popup: NSPopUpButton, _ name: NSTextField) -> [String] {
            let v = portValue(popup, name)
            return v == loadedPorts[key] && !saved.lines.isEmpty ? saved.values(key) : v
        }
        let modem = port("seriala", modemPopup, modemName), printer = port("serialb", printerPopup, printerName)
        if modem == printer, let port = modem.first, port.hasPrefix("/dev/") || port.hasPrefix("keyspan:") {
            tabs.selectTabViewItem(withIdentifier: "Communication")
            alert("Choose two different adapters", "The modem port and the printer port can\u{2019}t share one adapter. Turn one of them off, or choose MIDI for it.")
            return
        }
        let size = sizePopup.titleOfSelectedItem!.replacingOccurrences(of: " × ", with: "/")
        // Renaming a machine renames its folder
        var target = machine
        if let m = machine {
            let newName = Machine.cleanName(nameField.stringValue)
            if newName != m.name {
                if running || Machine.runningProcesses()[m.prefsPath] != nil {
                    alert("Can't rename a running Mac", "Shut down \(m.name) first, then rename it.")
                    return
                }
                let dest = Machine(name: newName)
                let onlyCase = newName.lowercased() == m.name.lowercased()
                if !onlyCase && FileManager.default.fileExists(atPath: dest.folder) {
                    alert("That name is taken", "Another machine is already called \(newName).")
                    return
                }
                do {
                    if rename(m.folder, dest.folder) != 0 { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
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
            ("rom", [rom]),
            ("cpu", ["\(processors[cpuPopup.indexOfSelectedItem].1)"]),
            ("fpu", [fpuCheck.state == .on ? "true" : "false"]),
            ("nosound", soundPopup.indexOfSelectedItem == 2 ? ["true"] : []),
            ("soundoutput", [soundPopup.selectedItem?.representedObject as? String].compactMap { $0 }),
            ("sound_buffer", delayPopup.indexOfSelectedItem > 0 ? ["\(delayPopup.indexOfSelectedItem)"] : []),
            ("swap_opt_cmd", swapCheck.state == .on ? ["true"] : []),
            ("nocdrom", [cdCheck.state == .on ? "false" : "true"]),
            ("redir", forwards),
            ("disk", disks.map { ($0.readOnly ? "*" : "") + $0.path }),
            ("extfs", sharedField.stringValue.isEmpty ? [] : [sharedField.stringValue]),
            ("ramsize", ["\(ramSizes[ramPopup.indexOfSelectedItem] << 20)"]),
            ("nolowlaunch", lowCheck.state == .on ? [] : ["true"]),
            ("screen", ["\(modePopup.indexOfSelectedItem == 1 ? "dga" : "win")/\(size)"]),
            ("displaycolordepth", ["\(depths[depthPopup.indexOfSelectedItem].1)"]),
            ("mousewheelmode", [["3", "1", "0", "2"][max(wheelPopup.indexOfSelectedItem, 0)]]),
            ("seriala", modem),
            ("serialb", printer),
            ("ether", networkCheck.state == .on ? ["slirp"] : []),
            ("webproxy", [proxyCheck.state == .on ? "true" : "false"]),
        ])
        if modelPopup.indexOfSelectedItem < models.count {
            prefs.set([("modelid", ["\(models[modelPopup.indexOfSelectedItem].1)"])])
        }
        do {
            try prefs.write(to: target?.prefsPath ?? prefsPath)
        } catch {
            alert("Could not save settings", error.localizedDescription)
            return
        }
        // The old Mac connects its ports as they are now, if it's running (see beigebox_ui.mm)
        DistributedNotificationCenter.default().postNotificationName(
            Notification.Name("io.github.brianpeat.beigebox.ports"), object: target?.prefsPath ?? prefsPath,
            userInfo: nil, deliverImmediately: true)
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

    // Steps for getting this Mac online. What it turns on, it turns on here, to be saved with the rest.
    @objc func showGuide() {
        if let g = guide { g.window.makeKeyAndOrderFront(nil); return }
        let g = InternetGuide(name: machine?.name ?? prefs.value("title") ?? "the Old Mac", prefsPath: prefsPath,
                              running: { [running] in running }, current: { [weak self] in self?.internet ?? .init(network: true, proxy: true) },
                              turnOn: { [weak self] in self?.internet = $0; return nil })
        g.onClose = { [weak self] in self?.guide = nil }
        guide = g
        g.window.center()
        g.window.makeKeyAndOrderFront(nil)
    }

    var internet: InternetGuide.Setup {
        get { .init(network: networkCheck.state == .on, proxy: proxyCheck.state == .on) }
        set {
            networkCheck.state = newValue.network ? .on : .off
            proxyCheck.state = newValue.proxy ? .on : .off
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
        guide?.window.close()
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

    func chooseFolder(start: String) -> String? {
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.allowsMultipleSelection = false
        if !start.isEmpty { p.directoryURL = URL(fileURLWithPath: (start as NSString).deletingLastPathComponent) }
        return p.runModal() == .OK ? p.url?.path : nil
    }

    // The ROMs folder's contents, and ROMs that are used from elsewhere
    func fillROMs() {
        let all = ROMFolder.all(and: [rom])
        romPopup.removeAllItems()
        if rom.isEmpty {
            romPopup.addItem(withTitle: all.isEmpty ? "No ROMs yet" : "Choose a ROM")
        } else if !all.contains(where: { $0.path == rom }) {
            let missing = !FileManager.default.fileExists(atPath: rom)
            romPopup.addItem(withTitle: (rom as NSString).lastPathComponent + (missing ? " (missing)" : " (not a Mac ROM)"))
            romPopup.lastItem?.representedObject = rom
        }
        for r in all {
            // Not addItem(withTitle:), which removes another item with the same title
            let item = NSMenuItem(title: r.title, action: nil, keyEquivalent: "")
            item.representedObject = r.path
            item.toolTip = r.path
            romPopup.menu?.addItem(item)
            if r.path == rom { romPopup.select(item) }
        }
        showROM()
    }

    func showROM() {
        romStatus.textColor = .labelColor
        guard let r = ROMInfo(path: rom) else {
            romSpecs.stringValue = "\u{2013}"
            romStatus.stringValue = rom.isEmpty
                ? "Add a Mac ROM file, or put it in the ROMs folder. A Quadra 650 ROM is recommended."
                : "Beige Box can\u{2019}t use this file."
            return
        }
        romStatus.stringValue = r.status
        if !r.works { romStatus.textColor = .systemRed } else if !r.intact { romStatus.textColor = .systemOrange }
        romSpecs.stringValue = [r.model?.macs ?? "Unknown Mac", r.model.map { "\($0.processor) processor" },
                                "\(r.size >> 10) KB, " + String(format: "checksum %08X", r.checksum)]
            .compactMap { $0 }.joined(separator: "\n")
    }

    @objc func romChanged() {
        rom = romPopup.selectedItem?.representedObject as? String ?? rom
        fillROMs()
        showKind()
    }

    // A 68040 always has an FPU
    @objc func cpuChanged() {
        let is68040 = processors[cpuPopup.indexOfSelectedItem].1 == 4
        if is68040 { fpuCheck.state = .on }
        fpuCheck.isEnabled = !is68040
    }

    @objc func addROM() {
        let p = NSOpenPanel()
        p.message = "Choose a Mac ROM file."
        guard p.runModal() == .OK, let file = p.url?.path else { return }
        guard ROMInfo(path: file) != nil else {
            alert("This isn\u{2019}t a Mac ROM file", ROMInfo.wrongFile)
            return
        }
        if file.hasPrefix(ROMFolder.path + "/") {
            rom = file
            fillROMs()
            showKind()
            return
        }
        let a = NSAlert()
        a.messageText = "Copy this ROM to the ROMs folder?"
        a.informativeText = "A copy keeps working if you move or delete the original."
        a.addButton(withTitle: "Copy to ROMs Folder")
        a.addButton(withTitle: "Use It Where It Is")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { answer in
            if answer == .alertThirdButtonReturn { return }
            do {
                self.rom = answer == .alertFirstButtonReturn ? try ROMFolder.add(file) : file
                self.fillROMs()
                self.showKind()
            } catch {
                DispatchQueue.main.async { self.alert("Could not copy the ROM", error.localizedDescription) }
            }
        }
    }

    @objc func openROMs() {
        ROMFolder.create()
        NSWorkspace.shared.open(URL(fileURLWithPath: ROMFolder.path))
    }

    // Back from the Finder, maybe with new files in the ROMs folder
    func windowDidBecomeKey(_ notification: Notification) { fillROMs() }

    @objc func chooseShared() { if let p = chooseFolder(start: sharedField.stringValue) { sharedField.stringValue = p } }
    @objc func clearShared() { sharedField.stringValue = "" }

    @objc func addDisk() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.message = "Choose disk images (.dsk, .img, .hfv, .iso, .toast). CD images are best added read-only. Disk Copy images are converted first."
        if let last = disks.last { p.directoryURL = URL(fileURLWithPath: (last.path as NSString).deletingLastPathComponent) }
        guard p.runModal() == .OK else { return }
        for u in p.urls {
            if DiskCopy.isPacked(u.path) {
                do {
                    disks.append(Disk(path: try DiskCopy.convert(u.path), readOnly: true))
                } catch {
                    let a = NSAlert()
                    a.messageText = "Could not add \(u.lastPathComponent)"
                    a.informativeText = error.localizedDescription
                    a.runModal()
                }
                continue
            }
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
        for r in lowRows { r.isHidden = mb <= 16 || isPowerPC }     // Then there's nothing to choose
    }

    @objc func portMenuOpens(_ n: Notification) {
        guard let popup = n.object as? NSPopUpButton else { return }
        fillPortMenu(popup, selected: portValue(popup, popup === modemPopup ? modemName : printerName).first)
    }

    @objc func portChanged() {
        modemName.isHidden = modemPopup.indexOfSelectedItem != 0
        printerName.isHidden = printerPopup.indexOfSelectedItem != 0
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
        let exists = FileManager.default.fileExists(atPath: d.path)
        let isFile = col?.identifier.rawValue == "file"
        let t = NSTextField(labelWithString: isFile ? (d.path as NSString).lastPathComponent
            : (exists ? driveName(inImage: d.path) ?? "Not readable" : "Missing"))
        t.toolTip = d.path
        t.lineBreakMode = .byTruncatingMiddle
        if !exists {
            t.textColor = .systemRed
        } else if isFile || driveName(inImage: d.path) == nil {
            t.textColor = .secondaryLabelColor
        }
        return t
    }
}
