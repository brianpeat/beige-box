// Beige Box Launcher: the window with a machine's snapshots.

import AppKit

final class SnapshotsController: NSObject, NSWindowDelegate, NSTableViewDataSource, NSTableViewDelegate,
                                 NSTextFieldDelegate {
    let machine: Machine
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 340),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    var onClose: (() -> Void)?
    var isBrowsing: ((String) -> Bool)?         // Is this disk open in the disk browser?
    var isInSettings: (() -> Bool)?             // Are this machine's settings open?
    private var snapshots: [Snapshot] = []      // Newest first
    private var spaces: [Int64] = []
    private let table = NSTableView()
    private let take = NSButton(title: "Take Snapshot\u{2026}", target: nil, action: nil)
    private let back = NSButton(title: "Go Back\u{2026}", target: nil, action: nil)
    private let remove = NSButton(title: "Delete\u{2026}", target: nil, action: nil)
    private let status = NSTextField(wrappingLabelWithString: "")
    private let spinner = NSProgressIndicator()
    private var busy = false

    init(machine: Machine) {
        self.machine = machine
        super.init()
        build()
        reload()
    }

    private func build() {
        window.title = "Snapshots of \(machine.name)"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 480, height: 260)

        for (id, title, width) in [("name", "Name", 260), ("date", "Taken", 160), ("space", "Space Used", 90)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = CGFloat(width)
            table.addTableColumn(c)
        }
        table.dataSource = self
        table.delegate = self
        table.usesAlternatingRowBackgroundColors = true
        table.columnAutoresizingStyle = .firstColumnOnlyAutoresizingStyle
        let scroll = NSScrollView()
        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.borderType = .bezelBorder

        status.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        status.textColor = .secondaryLabelColor
        status.preferredMaxLayoutWidth = 440
        take.action = #selector(takeSnapshot)
        back.action = #selector(goBack)
        remove.action = #selector(deleteSnapshot)
        for b in [take, back, remove] { b.target = self; b.bezelStyle = .rounded }
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let buttons = NSStackView(views: [take, spinner, spacer, remove, back])
        let main = NSStackView(views: [scroll, status, buttons])
        main.orientation = .vertical
        main.alignment = .leading
        main.spacing = 12
        main.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        for v in [scroll, buttons] as [NSView] {
            v.widthAnchor.constraint(equalTo: main.widthAnchor, constant: -40).isActive = true
        }
        window.contentView = main
        window.setContentSize(NSSize(width: 560, height: 340))
        window.center()
    }

    private func reload() {
        snapshots = Snapshot.all(of: machine).reversed()
        spaces = snapshots.map { $0.space }
        table.reloadData()
        let others = Snapshot.others(than: machine, using: Snapshot.disks(of: machine)).map { $0.name }
        status.stringValue = "A snapshot keeps \(machine.name)\u{2019}s disks and settings as they are now. "
            + "Read-only disks and the shared folder aren\u{2019}t included."
            + (others.isEmpty ? "" : " Some of these disks are also used by \(list(others)).")
        update()
    }

    private func list(_ names: [String]) -> String { ListFormatter.localizedString(byJoining: names) }

    private func update() {
        let one = snapshots.indices.contains(table.selectedRow)
        take.isEnabled = !busy
        back.isEnabled = !busy && one
        remove.isEnabled = !busy && one
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
    }

    private var selected: Snapshot? {
        snapshots.indices.contains(table.selectedRow) ? snapshots[table.selectedRow] : nil
    }

    // Copies are instant on the same APFS disk, but can take a while elsewhere
    private func work(_ failure: String, _ job: @escaping () throws -> Void) {
        window.makeFirstResponder(nil)
        busy = true
        update()
        DispatchQueue.global(qos: .userInitiated).async {
            let result = Result { try job() }
            DispatchQueue.main.async {
                self.busy = false
                self.reload()
                if case .failure(let e) = result { self.alert(failure, e.localizedDescription) }
            }
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        a.beginSheetModal(for: window)
    }

    @objc private func takeSnapshot() {
        let a = NSAlert()
        a.messageText = "Take a snapshot of \(machine.name)?"
        a.informativeText = "Give it a name that says what you\u{2019}re about to try, or what works."
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = "Snapshot \(snapshots.count + 1)"
        a.accessoryView = field
        a.addButton(withTitle: "Take Snapshot")
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = field
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
            let m = self.machine
            self.work("Couldn\u{2019}t take the snapshot") { _ = try Snapshot.take(of: m, named: name.isEmpty ? "Snapshot" : name) }
        }
    }

    @objc private func goBack() {
        guard let s = selected else { return }
        if let open = s.info.disks.first(where: { isBrowsing?($0.path) == true }) {
            alert("\u{201C}\((open.path as NSString).lastPathComponent)\u{201D} is open in the disk browser", "Close its window first.")
            return
        }
        if isInSettings?() == true {
            alert("\(machine.name)\u{2019}s settings are open", "Close them first.")
            return
        }
        let a = NSAlert()
        a.messageText = "Go back to \u{201C}\(s.info.name)\u{201D}?"
        let others = Snapshot.others(than: machine, using: s.info.disks.map { $0.path }).map { $0.name }
        a.informativeText = "\(machine.name)\u{2019}s disks and settings go back to how they were on \(date(s))."
            + (others.isEmpty ? "" : " Disks it shares with \(list(others)) go back for \(others.count == 1 ? "that Mac" : "those Macs") too.")
        a.showsSuppressionButton = true
        a.suppressionButton?.title = "Take a snapshot of how it is now first"
        a.suppressionButton?.state = .on
        a.addButton(withTitle: "Go Back")
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            let m = self.machine, first = a.suppressionButton?.state == .on
            self.work("Couldn\u{2019}t go back to \u{201C}\(s.info.name)\u{201D}") {
                if first { _ = try Snapshot.take(of: m, named: "Before going back to \(s.info.name)") }
                try s.restore(to: m)
            }
        }
    }

    @objc private func deleteSnapshot() {
        guard let s = selected else { return }
        let a = NSAlert()
        a.messageText = "Delete the snapshot \u{201C}\(s.info.name)\u{201D}?"
        a.informativeText = "You won\u{2019}t be able to go back to it. \(machine.name) itself stays as it is now."
        a.alertStyle = .warning
        a.addButton(withTitle: "Delete").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            self.work("Couldn\u{2019}t delete the snapshot") { try s.delete() }
        }
    }

    private func date(_ s: Snapshot) -> String {
        DateFormatter.localizedString(from: s.info.date, dateStyle: .medium, timeStyle: .short)
    }

    // MARK: Table

    func numberOfRows(in tableView: NSTableView) -> Int { snapshots.count }

    func tableView(_ tableView: NSTableView, viewFor col: NSTableColumn?, row: Int) -> NSView? {
        let s = snapshots[row], id = col?.identifier.rawValue
        let f = NSTextField(labelWithString: "")
        f.lineBreakMode = .byTruncatingTail
        switch id {
        case "name":
            f.stringValue = s.info.name
            f.isEditable = true
            f.delegate = self
            f.toolTip = s.info.disks.map { ($0.path as NSString).lastPathComponent }.joined(separator: "\n")
        case "date": f.stringValue = date(s)
        default: f.stringValue = ByteCountFormatter.string(fromByteCount: spaces[row], countStyle: .file)
        }
        let cell = NSTableCellView()
        cell.textField = f
        cell.addSubview(f)
        f.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([f.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: 2),
                                     f.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -2),
                                     f.centerYAnchor.constraint(equalTo: cell.centerYAnchor)])
        return cell
    }

    func tableViewSelectionDidChange(_ notification: Notification) { update() }

    func controlTextDidEndEditing(_ n: Notification) {
        guard let f = n.object as? NSTextField else { return }
        let row = table.row(for: f)
        guard snapshots.indices.contains(row) else { return }
        let name = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty, name != snapshots[row].info.name {
            do { try snapshots[row].rename(to: name) } catch { alert("Couldn\u{2019}t rename the snapshot", error.localizedDescription) }
        }
        f.stringValue = snapshots[row].info.name
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool { !busy }
    func windowWillClose(_ notification: Notification) { onClose?() }
}
