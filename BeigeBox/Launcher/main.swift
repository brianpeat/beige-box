// Beige Box Launcher: the window that opens with Beige Box. Shows your machines;
// start one, change its settings, make a new one, or browse disk images.
//
// Usage: "Beige Box Launcher"                    show the launcher
//        "Beige Box Launcher" --auto             start the auto-start machine if
//                                               there is one (hold Option to skip)
//        "Beige Box Launcher" --browse <image>   just the disk browser, for one disk
//        "Beige Box Launcher" --mark <path>...   make the old Mac disk images there open
//                                               in Beige Box (HostOpen.swift), then quit
//        "Beige Box Launcher" <prefs> [--running] [--start <app>]
//                                               edit one prefs file, then quit

import AppKit

// MARK: - Machine tile

// A round button on a machine's tile
final class RoundButton: NSButton {
    let filled: Bool       // In the accent color
    private var hovering = false { didSet { needsDisplay = true } }

    static let diameter: CGFloat = 40

    init(filled: Bool) {
        self.filled = filled
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        title = ""
        contentTintColor = filled ? .white : .labelColor
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: RoundButton.diameter).isActive = true
        heightAnchor.constraint(equalToConstant: RoundButton.diameter).isActive = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError() }

    func show(symbol: String, label: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: label)?
            .withSymbolConfiguration(.init(pointSize: 17, weight: .medium))
        toolTip = label
        setAccessibilityLabel(label)
    }

    // Without this the symbol's own margins stretch the button
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsetsZero }

    override func mouseEntered(with event: NSEvent) { hovering = true }
    override func mouseExited(with event: NSEvent) { hovering = false }

    override func draw(_ dirtyRect: NSRect) {
        let circle = NSBezierPath(ovalIn: bounds)
        (filled ? NSColor.controlAccentColor : NSColor.labelColor.withAlphaComponent(0.1)).setFill()
        circle.fill()
        if isHighlighted || hovering {
            NSColor.black.withAlphaComponent(isHighlighted ? 0.2 : 0.08).setFill()
            circle.fill()
        }
        super.draw(dirtyRect)
    }

    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { NSBezierPath(ovalIn: bounds).fill() }
}

final class MachineTile: NSView {
    let machine: Machine?          // nil: the "New Machine" tile
    weak var owner: LauncherController?
    var selected = false {
        didSet {
            needsDisplay = true
            startButton.keyEquivalent = selected ? "\r" : ""     // Return starts the selected machine
        }
    }
    let icon = NSImageView()
    let nameLabel = NSTextField(labelWithString: "")
    let detailLabel = NSTextField(labelWithString: "")
    let startButton = RoundButton(filled: true)
    let settingsButton = RoundButton(filled: false)

    static let size = NSSize(width: 160, height: 190)

    init(machine: Machine?, owner: LauncherController) {
        self.machine = machine
        self.owner = owner
        super.init(frame: NSRect(origin: .zero, size: MachineTile.size))
        translatesAutoresizingMaskIntoConstraints = false
        widthAnchor.constraint(equalToConstant: MachineTile.size.width).isActive = true
        heightAnchor.constraint(equalToConstant: MachineTile.size.height).isActive = true

        if machine != nil {
            icon.image = NSImage(named: NSImage.computerName)
        } else {
            icon.image = NSImage(systemSymbolName: "plus.circle", accessibilityDescription: "New Machine")
            icon.symbolConfiguration = .init(pointSize: 40, weight: .light)
            icon.contentTintColor = .secondaryLabelColor
        }
        icon.imageScaling = .scaleProportionallyUpOrDown
        nameLabel.alignment = .center
        nameLabel.font = .systemFont(ofSize: 13, weight: .medium)
        nameLabel.lineBreakMode = .byTruncatingMiddle
        detailLabel.alignment = .center
        detailLabel.font = .systemFont(ofSize: 11)
        detailLabel.textColor = .secondaryLabelColor
        detailLabel.lineBreakMode = .byTruncatingTail
        detailLabel.maximumNumberOfLines = 2
        for v in [icon, nameLabel, detailLabel] {
            v.translatesAutoresizingMaskIntoConstraints = false
            addSubview(v)
        }
        NSLayoutConstraint.activate([
            machine != nil ? icon.topAnchor.constraint(equalTo: topAnchor, constant: 12)
                : icon.centerYAnchor.constraint(equalTo: centerYAnchor, constant: -12),
            icon.centerXAnchor.constraint(equalTo: centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 64),
            icon.heightAnchor.constraint(equalToConstant: 64),
            nameLabel.topAnchor.constraint(equalTo: icon.bottomAnchor, constant: 8),
            nameLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            nameLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
            detailLabel.topAnchor.constraint(equalTo: nameLabel.bottomAnchor, constant: 2),
            detailLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            detailLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -6),
        ])
        if let m = machine {
            settingsButton.show(symbol: "gearshape.fill", label: "Settings for \(m.name)")
            for (b, sel) in [(startButton, #selector(start)), (settingsButton, #selector(settings))] {
                b.target = self
                b.action = sel
                addSubview(b)
                b.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -14).isActive = true
            }
            startButton.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 16).isActive = true
            settingsButton.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -16).isActive = true
        }
        update(running: false)
    }

    required init?(coder: NSCoder) { fatalError() }

    func update(running: Bool) {
        guard let m = machine else {
            nameLabel.stringValue = "New Machine"
            nameLabel.textColor = .secondaryLabelColor
            detailLabel.stringValue = ""
            return
        }
        nameLabel.stringValue = m.name
        startButton.show(symbol: running ? "macwindow" : "play.fill",
                         label: running ? "Show \(m.name)" : "Start \(m.name)")
        let prefs = m.prefs
        var parts: [String] = []
        if running {
            parts.append("Running")
        } else if let first = prefs.values("disk").first {
            let p = first.hasPrefix("*") ? String(first.dropFirst()) : first
            parts.append(((p as NSString).lastPathComponent as NSString).deletingPathExtension)
        } else {
            parts.append("No disk")
        }
        let ram = (Int(prefs.value("ramsize") ?? "") ?? 0) >> 20
        if ram > 0 { parts.append("\(ram) MB") }
        if LauncherSettings.load().autoStart == m.name { parts.append("starts automatically") }
        detailLabel.stringValue = parts.joined(separator: " · ")
        detailLabel.textColor = running ? .systemGreen : .secondaryLabelColor
    }

    override func draw(_ dirtyRect: NSRect) {
        if selected {
            NSColor.selectedContentBackgroundColor.withAlphaComponent(0.18).setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 2, dy: 2), xRadius: 10, yRadius: 10).fill()
        }
        if machine == nil {
            let p = NSBezierPath(roundedRect: bounds.insetBy(dx: 8, dy: 8), xRadius: 10, yRadius: 10)
            p.setLineDash([5, 4], count: 2, phase: 0)
            NSColor.tertiaryLabelColor.setStroke()
            p.stroke()
        }
    }

    @objc func start() {
        owner?.select(self)
        owner?.startSelected()
    }

    @objc func settings() {
        owner?.select(self)
        owner?.settingsForSelected()
    }

    override func mouseDown(with event: NSEvent) {
        owner?.select(self)
        if event.clickCount == 2 { owner?.startSelected() }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        owner?.select(self)
        return owner?.contextMenu(for: self)
    }

    override var acceptsFirstResponder: Bool { true }
}

// MARK: - Launcher window

final class LauncherController: NSObject, NSWindowDelegate, NSMenuItemValidation {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 720, height: 460),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    var machines: [Machine] = []
    var tiles: [MachineTile] = []
    var selectedName: String?
    let grid = NSStackView()
    let disksButton = NSButton(title: "Browse Disks", target: nil, action: nil)
    let autoPopup = NSPopUpButton()
    let hint = NSTextField(labelWithString: "")
    var running: [String: pid_t] = [:]
    var timer: Timer?
    var settingsWindows: [SettingsController] = []
    var browsers: [DiskBrowser] = []
    var snapshotWindows: [SnapshotsController] = []
    var guides: [InternetGuide] = []
    var setup: SetupController?
    let columns = 4
    lazy var preferences = PreferencesController()

    override init() {
        super.init()
        build()
        reload()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in self?.refreshRunning() }
    }

    func build() {
        window.title = "Beige Box"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 720, height: 360)
        window.setFrameAutosaveName("Beige Box Launcher")

        grid.orientation = .vertical
        grid.alignment = .leading
        grid.spacing = 12
        grid.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        let flipped = FlippedView()
        flipped.translatesAutoresizingMaskIntoConstraints = false
        grid.translatesAutoresizingMaskIntoConstraints = false
        flipped.addSubview(grid)
        NSLayoutConstraint.activate([
            grid.topAnchor.constraint(equalTo: flipped.topAnchor),
            grid.leadingAnchor.constraint(equalTo: flipped.leadingAnchor),
            grid.bottomAnchor.constraint(equalTo: flipped.bottomAnchor),
        ])
        let scroll = NSScrollView()
        scroll.documentView = flipped
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        flipped.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        hint.textColor = .secondaryLabelColor
        hint.font = .systemFont(ofSize: 12)
        hint.lineBreakMode = .byWordWrapping
        hint.maximumNumberOfLines = 3
        hint.preferredMaxLayoutWidth = 660

        disksButton.bezelStyle = .rounded
        disksButton.target = self
        disksButton.action = #selector(showDisksMenu(_:))
        disksButton.image = NSImage(systemSymbolName: "chevron.down", accessibilityDescription: nil)
        disksButton.imagePosition = .imageTrailing
        autoPopup.target = self
        autoPopup.action = #selector(autoChanged)
        let autoLabel = NSTextField(labelWithString: "When Beige Box opens:")
        let prefsButton = NSButton(title: "Preferences\u{2026}", target: self, action: #selector(showPreferences))
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bottom = NSStackView(views: [autoLabel, autoPopup, spacer, disksButton, prefsButton])
        bottom.orientation = .horizontal
        bottom.spacing = 8
        bottom.edgeInsets = NSEdgeInsets(top: 12, left: 20, bottom: 16, right: 20)

        let line = NSBox()
        line.boxType = .separator
        let main = NSStackView(views: [scroll, hint, line, bottom])
        main.orientation = .vertical
        main.spacing = 0
        main.setHuggingPriority(.defaultLow, for: .vertical)
        main.setCustomSpacing(8, after: scroll)
        main.setCustomSpacing(8, after: hint)
        hint.leadingAnchor.constraint(equalTo: main.leadingAnchor, constant: 24).isActive = true
        for v in [scroll, line, bottom] as [NSView] {
            v.leadingAnchor.constraint(equalTo: main.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: main.trailingAnchor).isActive = true
        }
        window.contentView = main
    }

    func reload() {
        Machine.migrateOldPrefs()
        machines = Machine.all()
        running = Machine.runningProcesses()
        // Its Mac may have been renamed or deleted
        for c in snapshotWindows where !machines.contains(where: { $0.name == c.machine.name }) { c.window.close() }
        if selectedName == nil || !machines.contains(where: { $0.name == selectedName }) {
            selectedName = machines.first?.name
        }
        for v in grid.arrangedSubviews { grid.removeArrangedSubview(v); v.removeFromSuperview() }
        tiles = machines.map { MachineTile(machine: $0, owner: self) } + [MachineTile(machine: nil, owner: self)]
        var i = 0
        while i < tiles.count {
            let row = NSStackView(views: Array(tiles[i..<min(i + columns, tiles.count)]))
            row.orientation = .horizontal
            row.spacing = 12
            grid.addArrangedSubview(row)
            i += columns
        }
        for t in tiles {
            if let m = t.machine {
                t.update(running: running[m.prefsPath] != nil)
                t.selected = m.name == selectedName
            }
        }
        // When Beige Box opens
        let settings = LauncherSettings.load()
        autoPopup.removeAllItems()
        autoPopup.addItem(withTitle: "Show this window")
        for m in machines { autoPopup.addItem(withTitle: "Start \(m.name)") }
        if let a = settings.autoStart, let i = machines.firstIndex(where: { $0.name == a }) {
            autoPopup.selectItem(at: i + 1)
        } else {
            autoPopup.selectItem(at: 0)
        }
        hint.stringValue = machines.isEmpty
            ? "To get started, click New Machine. You\u{2019}ll need a Mac ROM file and a disk or CD image with System 7.5 to Mac OS 9.0.4."
            : (settings.autoStart != nil
                ? "Hold Option while opening Beige Box to see this window instead of starting \(settings.autoStart!)."
                : "Click a Mac\u{2019}s play button to start it, or its gear for settings. Each Mac is its own set of settings and disks.")
    }

    func refreshRunning() {
        let now = Machine.runningProcesses()
        guard now != running else { return }
        running = now
        showInDock(now.isEmpty)
        for t in tiles { if let m = t.machine { t.update(running: running[m.prefsPath] != nil) } }
    }

    var selectedMachine: Machine? { machines.first { $0.name == selectedName } }

    func select(_ tile: MachineTile) {
        window.makeFirstResponder(tile)
        if tile.machine == nil {
            newMachine()
            return
        }
        selectedName = tile.machine?.name
        for t in tiles { t.selected = t === tile }
    }

    // MARK: Actions

    @objc func showPreferences() { preferences.show() }

    @objc func startSelected() {
        if let m = selectedMachine { start(m) }
    }

    // done is called once it's on its way
    func start(_ m: Machine, mounting image: String? = nil, done: (() -> Void)? = nil) {
        running = Machine.runningProcesses()
        if let i = image, let pid = running[m.prefsPath] {
            HostOpen.mount([i], prefs: m.prefsPath, pid: pid)
            done?()
            return
        }
        if let pid = running[m.prefsPath], let app = NSRunningApplication(processIdentifier: pid) {
            app.activate()
            return
        }
        let p = m.prefs
        let rom = p.value("rom") ?? ""
        if rom.isEmpty || !FileManager.default.fileExists(atPath: rom) {
            alert("\(m.name) needs a ROM file", "Choose a Mac ROM file in its settings first.") { self.openSettings(m) }
            return
        }
        let disks = p.values("disk").map { $0.hasPrefix("*") ? String($0.dropFirst()) : $0 }
        if disks.isEmpty {
            alert("\(m.name) has no disks", "Add a startup disk in its settings first.") { self.openSettings(m) }
            return
        }
        m.start(mounting: image) { error in
            if let e = error { self.alert("Could not start \(m.name)", e.localizedDescription) } else { done?() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { self.refreshRunning() }
        }
    }

    @objc func forceShutDownSelected() { forceOff(restart: false) }
    @objc func forceRestartSelected() { forceOff(restart: true) }

    // Like the power switch: for when the old Mac is frozen
    func forceOff(restart: Bool) {
        guard let m = selectedMachine, let pid = Machine.runningProcesses()[m.prefsPath] else { return refreshRunning() }
        let a = NSAlert()
        a.messageText = restart ? "Force \(m.name) to restart?" : "Force \(m.name) to shut down?"
        a.informativeText = "It\u{2019}s like switching off its power: anything you haven\u{2019}t saved in the old Mac is lost, and Mac OS may check its disk the next time it starts. If the old Mac still responds, use Special \u{203A} Shut Down or Restart in it instead."
        a.addButton(withTitle: restart ? "Restart" : "Shut Down")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            Machine.waitForQuit(pid, prefs: m.prefsPath, now: true)
            self.refreshRunning()
            if restart { self.start(m) }
        }
    }

    @objc func settingsForSelected() {
        if let m = selectedMachine { openSettings(m) }
    }

    func openSettings(_ m: Machine, isNew: Bool = false) {
        if let open = settingsWindows.first(where: { $0.machine?.name == m.name }) {
            open.window.makeKeyAndOrderFront(nil)
            return
        }
        let c = SettingsController(prefsPath: m.prefsPath, running: running[m.prefsPath] != nil, startApp: nil,
                                   machine: m, isNew: isNew)
        c.onDone = { [weak self, weak c] saved in
            guard let self = self else { return }
            self.settingsWindows.removeAll { $0 === c }
            if let s = saved { self.selectedName = s.name }
            self.reload()
        }
        settingsWindows.append(c)
        c.window.center()
        c.window.makeKeyAndOrderFront(nil)
    }

    @objc func newMachine() {
        if let s = setup { s.window.makeKeyAndOrderFront(nil); return }
        let s = SetupController()
        setup = s
        s.onDone = { [weak self] made, start in
            guard let self = self else { return }
            self.setup = nil
            guard let m = made else { return }
            self.selectedName = m.name
            self.reload()
            if start { self.startSelected() }
        }
        s.onByHand = { [weak self] in
            self?.setup = nil
            self?.newMachineByHand()
        }
        s.window.center()
        s.window.makeKeyAndOrderFront(nil)
    }

    func newMachineByHand() {
        do {
            let m = try Machine.create(named: "New Mac", like: selectedMachine)
            openSettings(m, isNew: true)
        } catch {
            alert("Could not make a new machine", error.localizedDescription)
        }
    }

    @objc func snapshotsOfSelected() {
        guard let m = selectedMachine else { return }
        if let c = snapshotWindows.first(where: { $0.machine.name == m.name }) {
            c.window.makeKeyAndOrderFront(nil)
            return
        }
        let c = SnapshotsController(machine: m)
        c.onClose = { [weak self, weak c] in self?.snapshotWindows.removeAll { $0 === c } }
        c.isBrowsing = { [weak self] path in
            self?.browsers.contains { ($0.volume.originalPath as NSString).resolvingSymlinksInPath == path } ?? false
        }
        c.isInSettings = { [weak self] in self?.settingsWindows.contains { $0.machine?.name == m.name } ?? false }
        snapshotWindows.append(c)
        c.window.makeKeyAndOrderFront(nil)
    }

    @objc func internetGuideForSelected() {
        guard let m = selectedMachine else { return }
        // Its settings are open: what's on is what they say
        if let c = settingsWindows.first(where: { $0.machine?.name == m.name }) { c.showGuide(); return }
        if let g = guides.first(where: { $0.prefsPath == m.prefsPath }) { g.window.makeKeyAndOrderFront(nil); return }
        let g = InternetGuide(name: m.name, prefsPath: m.prefsPath,
                              running: { [weak self] in self?.running[m.prefsPath] != nil },
                              current: { InternetGuide.setup(from: m.prefsPath) },
                              turnOn: { InternetGuide.save($0, to: m.prefsPath) })
        g.onClose = { [weak self, weak g] in self?.guides.removeAll { $0 === g } }
        guides.append(g)
        g.window.center()
        g.window.makeKeyAndOrderFront(nil)
    }

    @objc func duplicateSelected() {
        guard let m = selectedMachine else { return }
        let copy = Machine(name: Machine.uniqueName("\(m.name) copy"))
        do {
            try FileManager.default.copyItem(atPath: m.folder, toPath: copy.folder)
            try? FileManager.default.removeItem(atPath: Snapshot.folder(of: copy))     // Those stay with the original
            var p = copy.prefs
            p.set([("title", [copy.name])])
            try p.write(to: copy.prefsPath)
            selectedName = copy.name
            reload()
            openSettings(copy)
        } catch {
            alert("Could not duplicate \(m.name)", error.localizedDescription)
        }
    }

    @objc func deleteSelected() {
        guard let m = selectedMachine else { return }
        if running[m.prefsPath] != nil {
            alert("\(m.name) is running", "Shut it down before deleting it.")
            return
        }
        let a = NSAlert()
        a.messageText = "Delete \(m.name)?"
        let snapshots = Snapshot.all(of: m).count
        a.informativeText = "Its settings\(snapshots == 0 ? "" : snapshots == 1 ? " and its snapshot" : " and its \(snapshots) snapshots") move to the Trash. "
            + "Its disk images aren't touched."
        a.addButton(withTitle: "Move to Trash")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            NSWorkspace.shared.recycle([URL(fileURLWithPath: m.folder)]) { _, error in
                if let e = error { self.alert("Could not delete \(m.name)", e.localizedDescription) }
                var s = LauncherSettings.load()
                if s.autoStart == m.name { s.autoStart = nil; s.save() }
                self.reload()
            }
        }
    }

    @objc func showSelectedInFinder() {
        if let m = selectedMachine { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: m.prefsPath)]) }
    }

    @objc func toggleAutoStart() {
        guard let m = selectedMachine else { return }
        var s = LauncherSettings.load()
        s.autoStart = s.autoStart == m.name ? nil : m.name
        s.save()
        reload()
    }

    @objc func autoChanged() {
        var s = LauncherSettings.load()
        let i = autoPopup.indexOfSelectedItem
        s.autoStart = i <= 0 ? nil : machines[i - 1].name
        s.save()
        reload()
    }

    func contextMenu(for tile: MachineTile) -> NSMenu? {
        guard let m = tile.machine else { return nil }
        let menu = NSMenu()
        menu.addItem(withTitle: running[m.prefsPath] != nil ? "Show" : "Start", action: #selector(startSelected), keyEquivalent: "")
        if running[m.prefsPath] != nil {
            menu.addItem(withTitle: "Force Restart…", action: #selector(forceRestartSelected), keyEquivalent: "")
            menu.addItem(withTitle: "Force Shut Down…", action: #selector(forceShutDownSelected), keyEquivalent: "")
            menu.addItem(.separator())
        }
        menu.addItem(withTitle: "Settings…", action: #selector(settingsForSelected), keyEquivalent: "")
        menu.addItem(.separator())
        for item in disksMenu(for: m).items {
            if item.isSeparatorItem { break }
            menu.addItem(item.copy() as! NSMenuItem)
        }
        menu.addItem(.separator())
        let auto = menu.addItem(withTitle: "Start Automatically", action: #selector(toggleAutoStart), keyEquivalent: "")
        auto.state = LauncherSettings.load().autoStart == m.name ? .on : .off
        menu.addItem(withTitle: "Internet Setup Guide…", action: #selector(internetGuideForSelected), keyEquivalent: "")
        menu.addItem(withTitle: "Snapshots…", action: #selector(snapshotsOfSelected), keyEquivalent: "")
        menu.addItem(withTitle: "Duplicate", action: #selector(duplicateSelected), keyEquivalent: "")
        menu.addItem(withTitle: "Show in Finder", action: #selector(showSelectedInFinder), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Delete…", action: #selector(deleteSelected), keyEquivalent: "")
        for i in menu.items where i.target == nil && i.action != nil { i.target = self }
        return menu
    }

    // The selected machine's disks, then other choices
    func disksMenu(for m: Machine?) -> NSMenu {
        let menu = NSMenu()
        if let m = m {
            for d in m.prefs.values("disk") {
                let path = d.hasPrefix("*") ? String(d.dropFirst()) : d
                let file = (path as NSString).lastPathComponent
                let item = NSMenuItem(title: "Browse " + (driveName(inImage: path).map { "\($0) (\(file))" } ?? file),
                                      action: #selector(browseDiskItem(_:)), keyEquivalent: "")
                item.representedObject = path
                item.target = self
                item.isEnabled = FileManager.default.fileExists(atPath: path)
                menu.addItem(item)
            }
            if menu.items.isEmpty {
                let none = NSMenuItem(title: "\(m.name) has no disks", action: nil, keyEquivalent: "")
                none.isEnabled = false
                menu.addItem(none)
            }
        }
        menu.addItem(.separator())
        menu.addItem(withTitle: "Open Disk Image…", action: #selector(openDiskImage), keyEquivalent: "").target = self
        menu.addItem(withTitle: "New Blank Disk Image…", action: #selector(newDiskImage), keyEquivalent: "").target = self
        return menu
    }

    @objc func showDisksMenu(_ sender: NSButton) {
        let menu = disksMenu(for: selectedMachine)
        menu.autoenablesItems = false
        menu.popUp(positioning: nil, at: NSPoint(x: 0, y: sender.bounds.height + 4), in: sender)
    }

    @objc func browseDiskItem(_ sender: NSMenuItem) {
        if let p = sender.representedObject as? String { browse(p) }
    }

    @objc func openDiskImage() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.message = "Choose an HFS (Mac OS Standard) disk image to browse: .dsk, .img, .hfv, .image, .iso, .toast"
        guard p.runModal() == .OK else { return }
        for u in p.urls { browse(u.path) }
    }

    // Which machine (running or not) uses this image
    func machineUsing(_ path: String) -> (Machine, Bool)? {
        let real = (path as NSString).resolvingSymlinksInPath
        var found: (Machine, Bool)? = nil
        for m in machines {
            for d in m.prefs.values("disk") {
                let p = ((d.hasPrefix("*") ? String(d.dropFirst()) : d) as NSString).resolvingSymlinksInPath
                if p == real {
                    let isRunning = running[m.prefsPath] != nil
                    if found == nil || isRunning { found = (m, isRunning) }
                }
            }
        }
        return found
    }

    // offerStart: with buttons to start a Mac that has this disk
    func browse(_ path: String, offerStart: Bool = false) {
        if let b = browsers.first(where: { $0.volume.originalPath == path }) {
            b.window.makeKeyAndOrderFront(nil)
            return
        }
        do {
            let v = try HFSVolume(path: path, allowSnapshot: true)
            let user = machineUsing(path)
            let b = DiskBrowser(volume: v, inUseBy: v.isSnapshot && user?.1 == true ? user?.0.name : nil,
                                macs: offerStart && user == nil ? machines : [])
            b.onStart = { [weak self, weak b] m in self?.start(m, mounting: path) { b?.window.close() } }
            b.openedFrom = selectedMachine?.name
            b.onClose = { [weak self, weak b] in self?.browsers.removeAll { $0 === b } }
            browsers.append(b)
            b.window.makeKeyAndOrderFront(nil)
        } catch {
            if offerStart, !machines.isEmpty, DiskCopy.isOldDisk(path) {
                // Such as a 400K disk: only the old Mac can read those
                if let m = chooseMac(machines, "No old Mac is running",
                                     "The disk browser can\u{2019}t show \((path as NSString).lastPathComponent), but an old Mac can open it.",
                                     button: "Start") {
                    start(m, mounting: path) { HostOpen.quitIfDone() }
                }
                return
            }
            alert("Can't open \((path as NSString).lastPathComponent)", error.localizedDescription)
        }
    }

    @objc func newDiskImage() {
        let p = NSSavePanel()
        p.nameFieldStringValue = "Untitled.dsk"
        p.message = "Make a new, empty disk image (Mac OS Standard)."
        let sizes: [(String, Int64)] = [("800 KB floppy", 819_200), ("1.4 MB floppy", 1_474_560), ("20 MB", 20 << 20),
                                        ("100 MB", 100 << 20), ("250 MB", 250 << 20), ("500 MB", 500 << 20),
                                        ("1 GB", 1 << 30), ("2 GB (the most for HFS)", (2 << 30) - (1 << 20))]
        let sizePopup = NSPopUpButton()
        sizePopup.addItems(withTitles: sizes.map { $0.0 })
        sizePopup.selectItem(at: 3)
        let addCheck = NSButton(checkboxWithTitle: "", target: nil, action: nil)
        let rows: NSStackView
        if let m = selectedMachine {
            addCheck.title = "Add it to \(m.name)"
            addCheck.state = .on
            rows = NSStackView(views: [NSTextField(labelWithString: "Size:"), sizePopup, addCheck])
        } else {
            rows = NSStackView(views: [NSTextField(labelWithString: "Size:"), sizePopup])
        }
        rows.orientation = .horizontal
        rows.spacing = 8
        rows.edgeInsets = NSEdgeInsets(top: 8, left: 8, bottom: 8, right: 8)
        rows.setFrameSize(rows.fittingSize)
        p.accessoryView = rows
        guard p.runModal() == .OK, let url = p.url else { return }
        let name = (url.lastPathComponent as NSString).deletingPathExtension
        do {
            try HFSVolume.createImage(at: url.path, name: name, bytes: sizes[sizePopup.indexOfSelectedItem].1)
        } catch {
            alert("Could not make the disk image", error.localizedDescription)
            return
        }
        if let m = selectedMachine, addCheck.state == .on {
            var prefs = m.prefs
            prefs.set([("disk", prefs.values("disk") + [url.path])])
            do { try prefs.write(to: m.prefsPath) } catch { alert("Could not add the disk", error.localizedDescription) }
            // Its settings may be open, and would leave the disk out when saved
            if let c = settingsWindows.first(where: { $0.machine?.name == m.name }) {
                c.disks.append(Disk(path: url.path, readOnly: false))
                c.diskTable.reloadData()
            }
            reload()
        }
        browse(url.path)
    }

    func alert(_ title: String, _ text: String, then: (() -> Void)? = nil) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        if window.isVisible {
            a.beginSheetModal(for: window) { _ in then?() }
        } else {
            a.runModal()
            then?()
        }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(startSelected), #selector(settingsForSelected), #selector(duplicateSelected),
             #selector(snapshotsOfSelected), #selector(internetGuideForSelected),
             #selector(deleteSelected), #selector(showSelectedInFinder), #selector(toggleAutoStart):
            return selectedMachine != nil
        case #selector(forceRestartSelected), #selector(forceShutDownSelected):
            return selectedMachine.map { running[$0.prefsPath] != nil } ?? false
        default:
            return true
        }
    }

    @objc func showWindow() {
        reload()
        window.makeKeyAndOrderFront(nil)
    }
}

final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

// MARK: - App

final class AppDelegate: NSObject, NSApplicationDelegate {
    var launcher: LauncherController?
    var standalone: NSObject?

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag || NSApp.activationPolicy() == .accessory { launcher?.showWindow() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // The launcher stays while it has browsers or settings open; once everything is closed, quit
        true
    }

    func application(_ sender: NSApplication, openFiles filenames: [String]) {
        sender.reply(toOpenOrPrint: .success)
        openedFiles = true
        guard let l = launcher else {
            // This copy of the launcher only shows one Mac's settings
            let config = NSWorkspace.OpenConfiguration()
            config.createsNewApplicationInstance = true
            NSWorkspace.shared.open(filenames.map { URL(fileURLWithPath: $0) }, withApplicationAt: Bundle.main.bundleURL,
                                    configuration: config)
            return
        }
        // Once the launcher has finished starting
        DispatchQueue.main.async { l.openImages(filenames) }
    }

    // Opened for a disk image, the launcher's own window stays away
    var showsWindow = false, openedFiles = false

    func applicationDidFinishLaunching(_ note: Notification) {
        guard showsWindow, !openedFiles, let l = launcher else { return }
        l.window.makeKeyAndOrderFront(nil)
        if l.machines.isEmpty { l.newMachine() }       // The first time: set one up
    }
}

func buildMenus(launcher: LauncherController?) {
    let menu = NSMenu()
    let appItem = NSMenuItem()
    menu.addItem(appItem)
    let appMenu = NSMenu()
    appMenu.addItem(withTitle: "About Beige Box", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
    appMenu.addItem(.separator())
    if let l = launcher {
        appMenu.addItem(withTitle: "Preferences\u{2026}", action: #selector(LauncherController.showPreferences), keyEquivalent: "").target = l
        appMenu.addItem(.separator())
    }
    appMenu.addItem(withTitle: "Hide Beige Box", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
    appMenu.addItem(withTitle: "Quit Beige Box Launcher", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
    appItem.submenu = appMenu

    if let l = launcher {
        let fileItem = NSMenuItem()
        menu.addItem(fileItem)
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "New Machine…", action: #selector(LauncherController.newMachine), keyEquivalent: "n").target = l
        file.addItem(withTitle: "New Blank Disk Image…", action: #selector(LauncherController.newDiskImage), keyEquivalent: "N").target = l
        file.addItem(withTitle: "Open Disk Image…", action: #selector(LauncherController.openDiskImage), keyEquivalent: "o").target = l
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        fileItem.submenu = file

        let machineItem = NSMenuItem()
        menu.addItem(machineItem)
        let mm = NSMenu(title: "Machine")
        mm.addItem(withTitle: "Start", action: #selector(LauncherController.startSelected), keyEquivalent: "r").target = l
        mm.addItem(withTitle: "Force Restart…", action: #selector(LauncherController.forceRestartSelected), keyEquivalent: "").target = l
        mm.addItem(withTitle: "Force Shut Down…", action: #selector(LauncherController.forceShutDownSelected), keyEquivalent: "").target = l
        mm.addItem(.separator())
        mm.addItem(withTitle: "Settings…", action: #selector(LauncherController.settingsForSelected), keyEquivalent: ",").target = l
        mm.addItem(withTitle: "Start Automatically", action: #selector(LauncherController.toggleAutoStart), keyEquivalent: "").target = l
        mm.addItem(withTitle: "Internet Setup Guide…", action: #selector(LauncherController.internetGuideForSelected), keyEquivalent: "").target = l
        mm.addItem(withTitle: "Snapshots…", action: #selector(LauncherController.snapshotsOfSelected), keyEquivalent: "").target = l
        mm.addItem(withTitle: "Duplicate", action: #selector(LauncherController.duplicateSelected), keyEquivalent: "d").target = l
        mm.addItem(withTitle: "Show in Finder", action: #selector(LauncherController.showSelectedInFinder), keyEquivalent: "").target = l
        mm.addItem(.separator())
        mm.addItem(withTitle: "Delete…", action: #selector(LauncherController.deleteSelected), keyEquivalent: "\u{8}").target = l
        machineItem.submenu = mm
    }

    let editItem = NSMenuItem()
    menu.addItem(editItem)
    let editMenu = NSMenu(title: "Edit")
    editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
    editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
    editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
    editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
    editItem.submenu = editMenu

    let windowItem = NSMenuItem()
    menu.addItem(windowItem)
    let windowMenu = NSMenu(title: "Window")
    windowMenu.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
    if let l = launcher {
        windowMenu.addItem(.separator())
        windowMenu.addItem(withTitle: "Beige Box Launcher", action: #selector(LauncherController.showWindow), keyEquivalent: "0").target = l
    }
    windowItem.submenu = windowMenu
    NSApp.windowsMenu = windowMenu
    NSApp.mainMenu = menu
}

// A running machine has the Dock icon; the launcher only needs its own when there is none.
// Without one its windows stay open, and Disks > Show Beige Box Launcher brings them back.
func showInDock(_ show: Bool) {
    let policy: NSApplication.ActivationPolicy = show ? .regular : .accessory
    guard NSApp.activationPolicy() != policy else { return }
    let active = NSApp.isActive
    NSApp.setActivationPolicy(policy)
    if active { NSApp.activate(ignoringOtherApps: true) }       // Or its windows go to the back
}

// MARK: - Main

let args = CommandLine.arguments
if args.count >= 2, args[1] == "--mark" { HostOpen.mark(Array(args.dropFirst(2))); exit(0) }
// Or AppKit also opens the paths in the arguments, as if they were dropped on the app
UserDefaults.standard.register(defaults: ["NSTreatUnknownArgumentsAsOpen": "NO"])
// After Force Restart or Force Shut Down in a running Beige Box, which is quitting
if args.count >= 4, ["--restart-after", "--list-after"].contains(args[1]), let pid = pid_t(args[2]), pid > 1 {
    Machine.waitForQuit(pid, prefs: args[3])
    func real(_ path: String) -> String { URL(fileURLWithPath: path).resolvingSymlinksInPath().path }
    if args[1] == "--restart-after", let m = Machine.all().first(where: { real($0.prefsPath) == real(args[3]) }) {
        m.start { _ in exit(0) }
        NSApplication.shared.run()
    }
    // Use the launcher that's already open, if there is one
    let me = NSRunningApplication.current
    if let id = Bundle.main.bundleIdentifier,
       NSRunningApplication.runningApplications(withBundleIdentifier: id).contains(where: {
           $0 != me && $0.bundleURL?.standardizedFileURL == me.bundleURL?.standardizedFileURL }) {
        let open = Process()
        open.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        open.arguments = [Bundle.main.bundlePath]
        try? open.run()
        open.waitUntilExit()
        exit(0)
    }
}
let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
if args.count >= 2, args[1] == "--print-job" {
    buildMenus(launcher: nil)
    app.finishLaunching()
    PrintJob.main(Array(args.dropFirst(2)))
}
if args.count >= 3, args[1] == "--internet" {
    // Just the internet setup guide (from a running Beige Box)
    showInDock(Machine.runningProcesses().isEmpty)
    buildMenus(launcher: nil)
    let path = args[2]
    let name = PrefsFile(path: path).value("title") ?? "the Old Mac"
    let g = InternetGuide(name: name, prefsPath: path, running: { true },
                          current: { InternetGuide.setup(from: path) }, turnOn: { InternetGuide.save($0, to: path) })
    g.onClose = { NSApp.terminate(nil) }
    delegate.standalone = g
    g.window.center()
    g.window.makeKeyAndOrderFront(nil)
} else if args.count >= 2, !args[1].hasPrefix("-") {
    // Edit one prefs file (from a running Beige Box's Settings… or first-run setup)
    showInDock(Machine.runningProcesses().isEmpty)
    var startApp: String? = nil
    if let i = args.firstIndex(of: "--start"), i + 1 < args.count { startApp = args[i + 1] }
    buildMenus(launcher: nil)
    let c = SettingsController(prefsPath: args[1], running: args.contains("--running"), startApp: startApp)
    delegate.standalone = c
    c.window.center()
    c.window.makeKeyAndOrderFront(nil)
} else {
    try? FileManager.default.createDirectory(atPath: (Paths.support as NSString).appendingPathComponent("Shared"),
                                             withIntermediateDirectories: true)
    ROMFolder.create()
    Machine.migrateOldPrefs()
    let settings = LauncherSettings.load()
    let option = NSEvent.modifierFlags.contains(.option)
    if args.contains("--auto"), !option, let name = settings.autoStart,
       let m = Machine.all().first(where: { $0.name == name }) {
        // Start the auto-start machine without showing the launcher
        if let pid = Machine.runningProcesses()[m.prefsPath], let a = NSRunningApplication(processIdentifier: pid) {
            a.activate()
            exit(0)
        }
        m.start { _ in exit(0) }
        app.run()
    }
    showInDock(Machine.runningProcesses().isEmpty)
    let launcher = LauncherController()
    delegate.launcher = launcher
    buildMenus(launcher: launcher)
    if UserDefaults.standard.string(forKey: "NSWindow Frame Beige Box Launcher") == nil { launcher.window.center() }
    if args.count >= 3, args[1] == "--browse" {
        // Just the disk browser (from a drive icon on the desktop)
        launcher.refreshRunning()
        launcher.browse(args[2])
        if launcher.browsers.isEmpty { exit(1) }
    } else {
        delegate.showsWindow = true
    }
}
app.activate(ignoringOtherApps: true)
app.run()
