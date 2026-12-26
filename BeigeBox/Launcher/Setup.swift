// Beige Box Launcher: the assistant that sets up a new machine, step by step:
// the ROM, a startup disk (or an installer and a new hard disk), and a name.

import AppKit

// A box that takes one dropped file, with a button to choose it instead
final class DropBox: NSView {
    let label = NSTextField(wrappingLabelWithString: "")
    let button = NSButton(title: "Choose\u{2026}", target: nil, action: nil)
    let prompt: String
    var onFile: ((String) -> Void)?
    private var hovering = false { didSet { needsDisplay = true } }

    init(prompt: String) {
        self.prompt = prompt
        super.init(frame: .zero)
        registerForDraggedTypes([.fileURL])
        label.alignment = .center
        label.isSelectable = false
        button.target = self
        button.action = #selector(choose)
        let stack = NSStackView(views: [label, button])
        stack.orientation = .vertical
        stack.spacing = 8
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 92),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16),
        ])
        show(nil)
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(_ file: String?) {
        label.stringValue = file.map { ($0 as NSString).lastPathComponent } ?? prompt
        label.font = .systemFont(ofSize: 13, weight: file == nil ? .regular : .medium)
        label.textColor = file == nil ? .secondaryLabelColor : .labelColor
        button.title = file == nil ? "Choose\u{2026}" : "Choose Another\u{2026}"
    }

    override func draw(_ dirtyRect: NSRect) {
        let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
        p.setLineDash([6, 4], count: 2, phase: 0)
        p.lineWidth = hovering ? 2 : 1
        (hovering ? NSColor.controlAccentColor : NSColor.tertiaryLabelColor).setStroke()
        p.stroke()
    }

    @objc func choose() {
        let p = NSOpenPanel()
        p.message = prompt
        guard p.runModal() == .OK, let f = p.url?.path else { return }
        onFile?(f)
    }

    private func file(_ info: NSDraggingInfo) -> String? {
        let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL]
        guard urls?.count == 1, let path = urls?.first?.path else { return nil }
        var folder: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &folder) && !folder.boolValue ? path : nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        hovering = file(sender) != nil
        return hovering ? .copy : []
    }
    override func draggingExited(_ sender: NSDraggingInfo?) { hovering = false }
    override func draggingEnded(_ sender: NSDraggingInfo) { hovering = false }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let f = file(sender) else { return false }
        DispatchQueue.main.async { self.onFile?(f) }
        return true
    }
}

final class SetupController: NSObject, NSWindowDelegate {
    // The machine that was made and whether to start it, or nil if the window was closed
    var onDone: ((Machine?, Bool) -> Void)?
    var onByHand: (() -> Void)?

    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 460),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    private let titleLabel = NSTextField(labelWithString: "")
    private let page = NSStackView()
    private let backButton = NSButton(title: "Back", target: nil, action: nil)
    private let nextButton = NSButton(title: "Continue", target: nil, action: nil)
    private let handButton = NSButton(title: "Set Up by Hand\u{2026}", target: nil, action: nil)
    private var step = 0
    private var finished = false

    private var rom: ROMInfo?
    private let romBox = DropBox(prompt: "Drag a Mac ROM file here")
    private let romStatus = NSTextField(wrappingLabelWithString: "")

    private let haveDisk = NSButton(radioButtonWithTitle: "I have a disk image with a Mac system on it", target: nil, action: nil)
    private let install = NSButton(radioButtonWithTitle: "Install a system from a CD or installer image", target: nil, action: nil)
    private var disk: String?            // The startup disk or the installer
    private let diskBox = DropBox(prompt: "Drag a disk image here")
    private let diskStatus = NSTextField(wrappingLabelWithString: "")
    private let newDiskRow = NSStackView()
    private let newDiskName = NSTextField(string: "Macintosh HD")
    private let newDiskSize = NSPopUpButton()
    private let diskSizes = [250, 500, 1000, 2000]          // MB; 2 GB is the most for these disks

    private let nameField = NSTextField(string: "")
    private let ramPopup = NSPopUpButton()
    private var ramSizes: [Int] = []
    private let summary = NSTextField(wrappingLabelWithString: "")

    override init() {
        super.init()
        window.title = "New Machine"
        window.delegate = self
        window.isReleasedWhenClosed = false
        titleLabel.font = .systemFont(ofSize: 20, weight: .semibold)
        page.orientation = .vertical
        page.alignment = .leading
        page.spacing = 12

        backButton.target = self
        backButton.action = #selector(back)
        nextButton.target = self
        nextButton.action = #selector(next)
        nextButton.keyEquivalent = "\r"
        handButton.target = self
        handButton.action = #selector(byHand)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [handButton, spacer, backButton, nextButton])
        let fill = NSView()
        fill.setContentHuggingPriority(.init(1), for: .vertical)
        let main = NSStackView(views: [titleLabel, page, fill, buttons])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 14
        main.edgeInsets = NSEdgeInsets(top: 24, left: 28, bottom: 20, right: 28)
        for v in [page, buttons] as [NSView] {
            v.widthAnchor.constraint(equalToConstant: 504).isActive = true
        }
        window.contentView = main

        romBox.onFile = { [weak self] in self?.choseROM($0) }
        diskBox.onFile = { [weak self] in self?.choseDisk($0) }
        for b in [haveDisk, install] {
            b.target = self
            b.action = #selector(kindChanged)
        }
        haveDisk.state = .on
        newDiskSize.addItems(withTitles: diskSizes.map { $0 < 1000 ? "\($0) MB" : "\($0 / 1000) GB" })
        newDiskSize.selectItem(at: 1)
        newDiskName.widthAnchor.constraint(equalToConstant: 180).isActive = true
        for v in [NSTextField(labelWithString: "New hard disk:"), newDiskName, newDiskSize] { newDiskRow.addArrangedSubview(v) }
        nameField.stringValue = Machine.uniqueName("My Mac")
        nameField.widthAnchor.constraint(equalToConstant: 260).isActive = true
        // The best ROM there is already
        rom = ROMFolder.all(and: []).filter { $0.works }.min { $0.rank < $1.rank }
        fillMemory()
        show(0)
    }

    private var isPowerPC: Bool { rom?.isPowerPC == true }

    private func fillMemory() {
        ramSizes = isPowerPC ? [32, 64, 128, 256, 512] : [14, 32, 64, 128]
        ramPopup.removeAllItems()
        ramPopup.addItems(withTitles: ramSizes.map { "\($0) MB" })
        ramPopup.selectItem(at: isPowerPC ? 2 : 0)
    }

    private func text(_ s: String) -> NSTextField {
        let t = NSTextField(wrappingLabelWithString: s)
        t.isSelectable = false
        return t
    }

    private func show(_ n: Int) {
        step = n
        for v in page.arrangedSubviews { page.removeArrangedSubview(v); v.removeFromSuperview() }
        let views: [NSView]
        switch n {
        case 0:
            titleLabel.stringValue = "Add a Mac ROM"
            views = [text("Every Mac had a ROM chip with part of its system in it. Beige Box needs a copy of one, from a Mac you own. "
                          + "It can\u{2019}t come with one, because ROMs belong to Apple.\n\n"
                          + "The ROM decides which kind of Mac it is. For most older programs, a Quadra 610, 650 or 800 ROM works best (1 MB). "
                          + "For programs that need a Power Mac, use the ROM of a 7300, 7600, 8600, 9600, 6400 or 6500 (4 MB)."), romBox, romStatus]
        case 1:
            titleLabel.stringValue = "Choose a System"
            views = [text("Your Mac needs a disk to start from, with \(isPowerPC ? rom!.systems : "System 7.5 to Mac OS 8.1") on it."),
                     haveDisk, install, diskBox, diskStatus, newDiskRow]
        default:
            titleLabel.stringValue = "Name Your Mac"
            let grid = NSGridView(views: [[NSTextField(labelWithString: "Name:"), nameField],
                                          [NSTextField(labelWithString: "Memory:"), ramPopup]])
            grid.column(at: 0).xPlacement = .trailing
            grid.rowAlignment = .firstBaseline
            grid.column(at: 0).width = 60           // Or it may stretch
            views = [grid, text(isPowerPC ? "128 MB is plenty for most programs."
                                : "14 MB is the safest choice for music and other programs from the 1980s."), summary]
        }
        for v in views {
            page.addArrangedSubview(v)
            if v is DropBox || (v is NSTextField) { v.widthAnchor.constraint(equalTo: page.widthAnchor).isActive = true }
        }
        update()
    }

    private func update() {
        backButton.isHidden = step == 0
        nextButton.title = step == 2 ? "Create and Start" : "Continue"
        switch step {
        case 0:
            romBox.show(rom?.path)
            romStatus.stringValue = rom.map { "\($0.model.map { $0.macs + ". " } ?? "")\($0.status)" } ?? ""
            if let rom = rom, rom.works, !rom.path.hasPrefix(ROMFolder.path + "/") {      // See create()
                romStatus.stringValue += "\n\nBeige Box keeps its own copy, so you can move or delete the original."
            }
            nextButton.isEnabled = rom?.works == true
        case 1:
            let installing = install.state == .on
            diskBox.show(disk)
            newDiskRow.isHidden = !installing
            diskStatus.stringValue = disk.map(describe) ?? (installing
                ? "Use a CD image or a disk image of the installer."
                : "Beige Box uses the file where it is, and changes you make on the old Mac are saved in it.")
            nextButton.isEnabled = disk != nil
        default:
            nextButton.isEnabled = true
            let shared = "The Shared folder shows up on the old Mac\u{2019}s desktop, for moving files between the two."
            summary.stringValue = install.state == .on
                ? "Your Mac will start from the installer. Open the installer there and install onto \u{201C}\(newDiskName.stringValue)\u{201D}. "
                    + "Skip any step about hard disk drivers. When it\u{2019}s done, restart. After that you can take the installer out in this machine\u{2019}s settings.\n\n" + shared
                : shared
        }
    }

    private func describe(_ path: String) -> String {
        let names = driveNames(inImage: path)
        guard !names.isEmpty else {
            return "Beige Box can\u{2019}t find a Mac disk in this file. It may still work, but it\u{2019}s probably the wrong kind of file."
        }
        let name = names.map { "\u{201C}\($0)\u{201D}" }.joined(separator: ", ")
        if !hasSystem(inImage: path) { return "\(name) has no System Folder that can start a Mac." }
        let others = Machine.all().filter { m in
            m.prefs.values("disk").contains { ($0.hasPrefix("*") ? String($0.dropFirst()) : $0) == path }
        }
        if let m = others.first, install.state == .off {
            return "\(name) can start a Mac. \(m.name) uses it too, so don\u{2019}t run both at the same time."
        }
        return "\(name) can start a Mac."
    }

    // MARK: Actions

    private func choseROM(_ file: String) {
        guard let r = ROMInfo(path: file) else {
            alert("This isn\u{2019}t a Mac ROM file", ROMInfo.wrongFile)
            return
        }
        let kind = isPowerPC
        rom = r
        if isPowerPC != kind { fillMemory() }
        update()
    }

    private func choseDisk(_ file: String) {
        do {
            disk = DiskCopy.isPacked(file) ? try DiskCopy.convert(file) : file
        } catch {
            alert("Could not open \((file as NSString).lastPathComponent)", error.localizedDescription)
        }
        update()
    }

    @objc private func kindChanged() { update() }

    @objc private func back() { show(step - 1) }

    @objc private func byHand() {
        finished = true
        window.close()
        onByHand?()
    }

    @objc private func next() {
        window.makeFirstResponder(nil)           // Takes what's being typed
        if step < 2 { show(step + 1); return }
        do {
            let m = try create()
            finished = true
            window.close()
            onDone?(m, true)
        } catch {
            alert("Could not set up this Mac", error.localizedDescription)
        }
    }

    private func create() throws -> Machine {
        guard let rom = rom, let disk = disk else { throw HFSError(message: "Something is missing. Go back and check each step.") }
        let fm = FileManager.default
        let romPath = rom.path.hasPrefix(ROMFolder.path + "/") ? rom.path : try ROMFolder.add(rom.path)
        var disks = [disk], made: String?
        if install.state == .on {
            let name = newDiskName.stringValue.trimmingCharacters(in: .whitespaces)
            // Not in the machine's own folder, which goes to the Trash with the machine
            try fm.createDirectory(atPath: Paths.disks, withIntermediateDirectories: true)
            let base = Machine.cleanName(name.isEmpty ? "Macintosh HD" : name)
            var path = "\(Paths.disks)/\(base).dsk", i = 2
            while fm.fileExists(atPath: path) { path = "\(Paths.disks)/\(base) \(i).dsk"; i += 1 }
            let mb = Int64(diskSizes[newDiskSize.indexOfSelectedItem])
            try HFSVolume.createImage(at: path, name: base, bytes: min(mb << 20, (2 << 30) - (1 << 20)))
            made = path
            // The hard disk first, so the Mac starts from it once it has a system
            disks = [path, "*" + disk]
        }
        do {
            let m = try Machine.create(named: nameField.stringValue)
            var p = m.prefs
            p.set([("rom", [romPath]), ("disk", disks), ("ramsize", ["\(ramSizes[ramPopup.indexOfSelectedItem] << 20)"])])
            try p.write(to: m.prefsPath)
            return m
        } catch {
            if let path = made { try? fm.removeItem(atPath: path) }      // Still empty
            throw error
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.beginSheetModal(for: window)
    }

    func windowWillClose(_ notification: Notification) {
        if !finished { onDone?(nil, false) }
    }
}
