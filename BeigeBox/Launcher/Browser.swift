// Beige Box Launcher: the disk browser. Shows what's on a classic Mac disk image,
// whether or not Beige Box is running and whatever system the disk holds.
// Drag files out to the Finder or in from it; resource forks and Mac file types
// come along.

import AppKit
import UniformTypeIdentifiers

final class HFSNode: NSObject {
    let entry: HFSEntry?           // nil: the volume's root
    let path: [Data]               // Path of this item on the disk (names from the root)
    weak var parent: HFSNode?
    var children: [HFSNode]? = nil // Loaded when first shown

    init(entry: HFSEntry?, path: [Data], parent: HFSNode?) {
        self.entry = entry
        self.path = path
        self.parent = parent
    }

    var isFolder: Bool { entry?.isFolder ?? true }
    var parentPath: [Data] { Array(path.dropLast()) }
}

final class DiskBrowser: NSObject, NSWindowDelegate, NSOutlineViewDataSource, NSOutlineViewDelegate,
                         NSFilePromiseProviderDelegate, NSMenuItemValidation {
    let volume: HFSVolume
    let inUseBy: String?
    var onClose: (() -> Void)?
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 480),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    let outline = NSOutlineView()
    let status = NSTextField(labelWithString: "")
    let spinner = NSProgressIndicator()
    var root: HFSNode!
    let queue = OperationQueue()
    var buttons: [NSButton] = []
    var busy = false { didSet { updateState() } }

    var openedFrom: String? = nil      // The machine that was selected in the launcher

    let macs: [Machine]                // Offer to start one of these with the disk
    var onStart: ((Machine) -> Void)?

    init(volume: HFSVolume, inUseBy: String?, macs: [Machine] = []) {
        self.volume = volume
        self.macs = macs
        self.inUseBy = inUseBy
        queue.maxConcurrentOperationCount = 1
        super.init()
        root = HFSNode(entry: nil, path: [], parent: nil)
        build()
        reloadAll()
    }

    // MARK: Layout

    func build() {
        window.title = volume.name
        window.representedURL = URL(fileURLWithPath: volume.originalPath)
        window.subtitle = (volume.originalPath as NSString).lastPathComponent
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 520, height: 300)

        let cols: [(String, String, CGFloat)] = [("name", "Name", 300), ("kind", "Type / Creator", 110),
                                                 ("size", "Size", 80), ("date", "Modified", 120)]
        for (id, title, w) in cols {
            let c = NSTableColumn(identifier: .init(id))
            c.title = title
            c.width = w
            if id == "size" { c.headerCell.alignment = .right }
            outline.addTableColumn(c)
            if id == "name" { outline.outlineTableColumn = c }
        }
        outline.dataSource = self
        outline.delegate = self
        outline.rowHeight = 20
        outline.usesAlternatingRowBackgroundColors = true
        outline.allowsMultipleSelection = true
        outline.autosaveExpandedItems = false
        outline.doubleAction = #selector(doubleClick)
        outline.target = self
        outline.registerForDraggedTypes([.fileURL])
        outline.setDraggingSourceOperationMask(.copy, forLocal: false)
        outline.menu = contextMenu()
        let scroll = NSScrollView()
        scroll.documentView = outline
        scroll.hasVerticalScroller = true
        scroll.borderType = .noBorder

        var top: [NSView] = []
        if volume.isSnapshot {
            let text = inUseBy != nil
                ? "\(inUseBy!) is running and using this disk, so this is a read-only copy of it as it was when you opened it. Shut down \(inUseBy!) to make changes."
                : (volume.isDiskCopy
                    ? "This is a Disk Copy image, so it opens read-only."
                    : "A running Mac is using this disk, so this is a read-only copy of it as it was when you opened it.")
            let banner = NSTextField(wrappingLabelWithString: text)
            banner.font = .systemFont(ofSize: 12)
            let icon = NSImageView(image: NSImage(systemSymbolName: "lock.fill", accessibilityDescription: "Read-only")!)
            icon.contentTintColor = .systemOrange
            let b = NSStackView(views: [icon, banner])
            b.orientation = .horizontal
            b.alignment = .top
            b.spacing = 8
            b.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
            b.wantsLayer = true
            b.layer?.backgroundColor = NSColor.systemOrange.withAlphaComponent(0.12).cgColor
            top.append(b)
        }

        if !macs.isEmpty {
            let text = NSTextField(wrappingLabelWithString: "No old Mac is running. You can look at the disk here, or start one with this disk mounted.")
            text.font = .systemFont(ofSize: 12)
            text.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            text.setContentHuggingPriority(.defaultLow, for: .horizontal)
            let start: NSButton
            if macs.count == 1 {
                start = NSButton(title: "Start \(macs[0].name)", target: self, action: #selector(startMac(_:)))
                start.bezelStyle = .rounded
            } else {
                let p = NSPopUpButton(frame: .zero, pullsDown: true)
                p.addItem(withTitle: "Start")
                for (i, m) in macs.enumerated() {
                    let item = NSMenuItem(title: m.name, action: #selector(startMac(_:)), keyEquivalent: "")
                    item.target = self
                    item.tag = i
                    p.menu?.addItem(item)
                }
                start = p
            }
            start.setContentCompressionResistancePriority(.required, for: .horizontal)
            let b = NSStackView(views: [text, start])
            b.orientation = .horizontal
            b.spacing = 12
            b.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
            b.wantsLayer = true
            b.layer?.backgroundColor = NSColor.controlAccentColor.withAlphaComponent(0.1).cgColor
            top.append(b)
        }

        func button(_ title: String, _ symbol: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: nil)!,
                             target: self, action: action)
            b.bezelStyle = .rounded
            b.imagePosition = .imageLeading
            buttons.append(b)
            return b
        }
        let add = button("Add Files…", "plus", #selector(addFiles))
        let folder = button("New Folder", "folder.badge.plus", #selector(newFolder))
        let rename = button("Rename…", "pencil", #selector(renameSelected))
        let del = button("Delete", "trash", #selector(deleteSelected))
        let out = button("Copy to Mac…", "square.and.arrow.down", #selector(copyToMac))
        spinner.style = .spinning
        spinner.controlSize = .small
        spinner.isDisplayedWhenStopped = false
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let bar = NSStackView(views: [add, folder, rename, del, spacer, out])
        bar.orientation = .horizontal
        bar.spacing = 8
        bar.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 6, right: 14)
        let statusRow = NSStackView(views: [spinner, status])
        statusRow.orientation = .horizontal
        statusRow.spacing = 6
        statusRow.edgeInsets = NSEdgeInsets(top: 0, left: 14, bottom: 10, right: 14)

        let line = NSBox()
        line.boxType = .separator
        let main = NSStackView(views: top + [scroll, line, bar, statusRow])
        main.orientation = .vertical
        main.spacing = 0
        for v in main.arrangedSubviews {
            v.leadingAnchor.constraint(equalTo: main.leadingAnchor).isActive = true
            v.trailingAnchor.constraint(equalTo: main.trailingAnchor).isActive = true
        }
        window.contentView = main
        window.center()
        updateState()
    }

    @objc func startMac(_ sender: AnyObject) {
        let i = (sender as? NSMenuItem)?.tag ?? 0
        if macs.indices.contains(i) { onStart?(macs[i]) }
    }

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(withTitle: "Copy to Mac…", action: #selector(copyToMac), keyEquivalent: "")
        m.addItem(withTitle: "Open on This Mac", action: #selector(openOnHost), keyEquivalent: "")
        m.addItem(withTitle: "Make Mac App", action: #selector(makeMacApps), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "Rename…", action: #selector(renameSelected), keyEquivalent: "")
        m.addItem(withTitle: "Delete", action: #selector(deleteSelected), keyEquivalent: "")
        m.addItem(.separator())
        m.addItem(withTitle: "New Folder", action: #selector(newFolder), keyEquivalent: "")
        for i in m.items { i.target = self }
        return m
    }

    func updateState() {
        let ro = volume.readOnly
        let sel = !selectedNodes().isEmpty
        for b in buttons {
            switch b.action {
            case #selector(addFiles), #selector(newFolder): b.isEnabled = !ro && !busy
            case #selector(renameSelected): b.isEnabled = !ro && !busy && selectedNodes().count == 1
            case #selector(deleteSelected): b.isEnabled = !ro && !busy && sel
            case #selector(copyToMac): b.isEnabled = !busy && sel
            default: break
            }
        }
        if busy { spinner.startAnimation(nil) } else { spinner.stopAnimation(nil) }
        if !busy {
            status.stringValue = "\(volume.name) · \(bytes(volume.freeBytes)) free" + (ro ? " · read-only" : "")
                + " · Drag files in or out"
        }
    }

    func bytes(_ n: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: n, countStyle: .file)
    }

    // MARK: Data

    func load(_ node: HFSNode) throws {
        // Leave out the housekeeping files the Finder hides at the top of a disk
        let hidden: Set<String> = ["Desktop DB", "Desktop DF", "Temporary Items", "VM Storage", "TheVolumeSettingsFolder",
                                   "TheFindByContentFolder", "Network Trash Folder", "Cleanup At Startup", "Icon\r"]
        let entries = try volume.list(node.path).filter { node.entry != nil || !hidden.contains($0.name) }
        node.children = entries.map { HFSNode(entry: $0, path: node.path + [$0.rawName], parent: node) }
    }

    func reloadAll() {
        // Keep what was open and selected
        var expanded: Set<[Data]> = []
        for r in 0..<outline.numberOfRows {
            if let n = outline.item(atRow: r) as? HFSNode, outline.isItemExpanded(n) { expanded.insert(n.path) }
        }
        let selected = Set(selectedNodes().map { $0.path })
        root = HFSNode(entry: nil, path: [], parent: nil)
        do { try load(root) } catch { show(error) }
        outline.reloadData()
        var r = 0
        var sel = IndexSet()
        while r < outline.numberOfRows {
            if let n = outline.item(atRow: r) as? HFSNode {
                if expanded.contains(n.path) { outline.expandItem(n) }
                if selected.contains(n.path) { sel.insert(r) }
            }
            r += 1
        }
        outline.selectRowIndexes(sel, byExtendingSelection: false)
        try? volume.refreshInfo()
        updateState()
    }

    func outlineView(_ ov: NSOutlineView, numberOfChildrenOfItem item: Any?) -> Int {
        let n = (item as? HFSNode) ?? root!
        if n.children == nil { try? load(n) }
        return n.children?.count ?? 0
    }

    func outlineView(_ ov: NSOutlineView, child index: Int, ofItem item: Any?) -> Any {
        ((item as? HFSNode) ?? root!).children![index]
    }

    func outlineView(_ ov: NSOutlineView, isItemExpandable item: Any) -> Bool {
        guard let n = item as? HFSNode else { return false }
        return n.isFolder && (n.entry?.items ?? 1) > 0
    }

    func outlineView(_ ov: NSOutlineView, viewFor col: NSTableColumn?, item: Any) -> NSView? {
        guard let n = item as? HFSNode, let e = n.entry, let id = col?.identifier.rawValue else { return nil }
        switch id {
        case "name":
            let cell = NSTableCellView()
            let img = NSImageView(image: icon(for: e))
            let t = NSTextField(labelWithString: e.name)
            t.lineBreakMode = .byTruncatingMiddle
            cell.imageView = img
            cell.textField = t
            for v in [img, t] { v.translatesAutoresizingMaskIntoConstraints = false; cell.addSubview(v) }
            NSLayoutConstraint.activate([
                img.leadingAnchor.constraint(equalTo: cell.leadingAnchor),
                img.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
                img.widthAnchor.constraint(equalToConstant: 16), img.heightAnchor.constraint(equalToConstant: 16),
                t.leadingAnchor.constraint(equalTo: img.trailingAnchor, constant: 5),
                t.trailingAnchor.constraint(equalTo: cell.trailingAnchor),
                t.centerYAnchor.constraint(equalTo: cell.centerYAnchor),
            ])
            return cell
        case "kind":
            let t = NSTextField(labelWithString: e.isFolder ? "Folder" : "\(e.type) / \(e.creator)")
            t.font = e.isFolder ? .systemFont(ofSize: 12) : .monospacedSystemFont(ofSize: 11, weight: .regular)
            t.textColor = .secondaryLabelColor
            return t
        case "size":
            let t = NSTextField(labelWithString: e.isFolder ? (e.items == 1 ? "1 item" : "\(e.items) items") : bytes(e.size))
            t.alignment = .right
            t.textColor = .secondaryLabelColor
            return t
        default:
            let t = NSTextField(labelWithString: e.date)
            t.textColor = .secondaryLabelColor
            return t
        }
    }

    func icon(for e: HFSEntry) -> NSImage {
        if e.isFolder { return NSWorkspace.shared.icon(for: .folder) }
        let utt: UTType
        switch e.type {
        case "APPL", "appe", "APPC", "APPD": utt = .application
        case "TEXT", "ttro": utt = .plainText
        case "PICT": utt = UTType("com.apple.pict") ?? .image
        case "JPEG": utt = .jpeg
        case "GIFf": utt = .gif
        case "PDF ": utt = .pdf
        case "Midi": utt = .midi
        case "AIFF", "AIFC": utt = .aiff
        case "SIT!", "SITD", "SIT5": utt = UTType("com.stuffit.archive.sit") ?? .archive
        case "INIT", "cdev", "extn", "zsys", "FFIL", "tfil", "ifil", "sfil", "gbly", "rsrc", "RDEV", "PRER":
            utt = UTType("com.apple.resource-file") ?? .data
        default: utt = .data
        }
        return NSWorkspace.shared.icon(for: utt)
    }

    func outlineViewSelectionDidChange(_ notification: Notification) { updateState() }

    func selectedNodes() -> [HFSNode] {
        outline.selectedRowIndexes.compactMap { outline.item(atRow: $0) as? HFSNode }
    }

    // Selected items, leaving out any inside another selected folder
    func topSelectedNodes() -> [HFSNode] {
        let sel = selectedNodes()
        let paths = Set(sel.map { $0.path })
        return sel.filter { n in
            var p = n.parent
            while let x = p { if paths.contains(x.path) && x.entry != nil { return false }; p = x.parent }
            return true
        }
    }

    // Folder for new things: the selected folder, or the folder of the selected file
    func targetFolder() -> HFSNode {
        guard let n = selectedNodes().first else { return root }
        return n.isFolder ? n : (n.parent ?? root)
    }

    // MARK: Running operations

    func run(_ what: String, _ work: @escaping () throws -> Void) {
        busy = true
        status.stringValue = what
        queue.addOperation {
            var failure: Error? = nil
            do { try work() } catch { failure = error }
            DispatchQueue.main.async {
                self.busy = false
                self.reloadAll()
                if let e = failure { self.show(e) }
            }
        }
    }

    func show(_ error: Error) {
        let a = NSAlert()
        a.messageText = "That didn't work"
        a.informativeText = error.localizedDescription
        a.beginSheetModal(for: window)
    }

    // MARK: Actions

    @objc func doubleClick() {
        let r = outline.clickedRow
        guard r >= 0, let n = outline.item(atRow: r) as? HFSNode else { return }
        if n.isFolder {
            outline.isItemExpanded(n) ? outline.collapseItem(n) : outline.expandItem(n)
        } else {
            openOnHost()
        }
    }

    @objc func addFiles() {
        let p = NSOpenPanel()
        p.canChooseFiles = true
        p.canChooseDirectories = true
        p.allowsMultipleSelection = true
        p.message = "Choose files or folders to copy onto \(volume.name)."
        p.beginSheetModal(for: window) { r in
            guard r == .OK else { return }
            self.copyIn(p.urls, to: self.targetFolder())
        }
    }

    func copyIn(_ urls: [URL], to folder: HFSNode) {
        run("Copying \(urls.count == 1 ? urls[0].lastPathComponent : "\(urls.count) items") to \(self.volume.name)…") {
            for u in urls { try self.volume.copyIn(u, to: folder.path) }
        }
    }

    @objc func newFolder() {
        let folder = targetFolder()
        guard let name = ask("New folder", "Name:", "untitled folder", "Create") else { return }
        run("Making \(name)…") {
            try self.volume.makeFolder(try self.volume.uniqueName(hfsName(fromHost: name), in: folder.path), in: folder.path)
        }
    }

    @objc func renameSelected() {
        guard let n = selectedNodes().first, let e = n.entry else { return }
        guard let name = ask("Rename \(e.name)", "New name:", e.name, "Rename"), name != e.name else { return }
        run("Renaming…") { try self.volume.rename(e, in: n.parentPath, to: name) }
    }

    @objc func deleteSelected() {
        let nodes = topSelectedNodes()
        guard !nodes.isEmpty else { return }
        let a = NSAlert()
        a.messageText = nodes.count == 1 ? "Delete \(nodes[0].entry!.name)?" : "Delete \(nodes.count) items?"
        a.informativeText = "They're removed from the disk image for good. There's no Trash here."
        a.addButton(withTitle: "Delete")
        a.addButton(withTitle: "Cancel")
        a.buttons[0].hasDestructiveAction = true
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            self.run("Deleting…") {
                for n in nodes { try self.volume.delete(n.entry!, in: n.parentPath) }
            }
        }
    }

    @objc func copyToMac() {
        let nodes = topSelectedNodes()
        guard !nodes.isEmpty else { return }
        let p = NSOpenPanel()
        p.canChooseFiles = false
        p.canChooseDirectories = true
        p.canCreateDirectories = true
        p.prompt = "Copy Here"
        p.message = "Choose where to copy \(nodes.count == 1 ? nodes[0].entry!.name : "\(nodes.count) items")."
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let dir = p.url else { return }
            self.run("Copying to \(dir.lastPathComponent)…") {
                var made: [URL] = []
                for n in nodes {
                    let dest = uniqueHostURL(dir.appendingPathComponent(hostName(fromHFS: n.entry!.name)))
                    try self.volume.copyOut(n.entry!, in: n.parentPath, to: dest)
                    made.append(dest)
                }
                DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting(made) }
            }
        }
    }

    // Copy to a temporary folder and open with the Mac's own apps (text, pictures, MIDI...)
    @objc func openOnHost() {
        let nodes = topSelectedNodes().filter { !$0.isFolder }
        guard !nodes.isEmpty else { return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Beige Box Open/\(UUID().uuidString)")
        run("Opening…") {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            var made: [URL] = []
            for n in nodes {
                var dest = dir.appendingPathComponent(hostName(fromHFS: n.entry!.name))
                if dest.pathExtension.isEmpty, let ext = extensionFor(type: n.entry!.type) {
                    dest = dest.appendingPathExtension(ext)
                }
                try self.volume.copyOut(n.entry!, in: n.parentPath, to: dest)
                made.append(dest)
            }
            DispatchQueue.main.async { for u in made { NSWorkspace.shared.open(u) } }
        }
    }

    // Apps for the Dock that open a program in the old Mac
    @objc func makeMacApps() {
        let nodes = topSelectedNodes().filter { $0.entry?.type == "APPL" }
        let mine = volume.originalPath
        // Several machines can have the disk: the one that's running, or the one it was opened from
        let users = Machine.all().filter { m in
            m.prefs.values("disk").contains { sameFile($0.hasPrefix("*") ? String($0.dropFirst()) : $0, mine) }
        }
        let running = Machine.runningProcesses()
        guard !nodes.isEmpty, let m = users.first(where: { running[$0.prefsPath] != nil })
                ?? users.first(where: { $0.name == openedFrom }) ?? users.first else {
            let a = NSAlert()
            a.messageText = "This disk doesn\u{2019}t belong to a machine"
            a.informativeText = "Add it to one in the launcher first."
            a.beginSheetModal(for: window)
            return
        }
        if m.isPowerPC {
            let a = NSAlert()
            a.messageText = "\(m.name) is a Power Mac"
            a.informativeText = "Mac apps for old programs only work with a 68K Mac for now."
            a.beginSheetModal(for: window)
            return
        }
        run("Making Mac apps…") {
            var made: [URL] = []
            for n in nodes { made.append(try makeMacApp(for: n.entry!, in: n.parentPath, on: self.volume, machine: m, image: mine)) }
            DispatchQueue.main.async { NSWorkspace.shared.activateFileViewerSelecting(made) }
        }
    }

    func ask(_ title: String, _ label: String, _ value: String, _ ok: String) -> String? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = "Mac names can be up to 31 characters and can't contain colons."
        let f = NSTextField(string: value)
        f.frame = NSRect(x: 0, y: 0, width: 260, height: 22)
        a.accessoryView = f
        a.addButton(withTitle: ok)
        a.addButton(withTitle: "Cancel")
        a.window.initialFirstResponder = f
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        let s = f.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        return s.isEmpty ? nil : s
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        let ro = volume.readOnly
        let clicked = outline.clickedRow
        if clicked >= 0 && !outline.selectedRowIndexes.contains(clicked) {
            outline.selectRowIndexes([clicked], byExtendingSelection: false)
        }
        switch item.action {
        case #selector(copyToMac): return !busy && !selectedNodes().isEmpty
        case #selector(openOnHost): return !busy && selectedNodes().contains { !$0.isFolder }
        case #selector(makeMacApps): return !busy && selectedNodes().contains { $0.entry?.type == "APPL" }
        case #selector(renameSelected): return !ro && !busy && selectedNodes().count == 1
        case #selector(deleteSelected): return !ro && !busy && !selectedNodes().isEmpty
        case #selector(newFolder): return !ro && !busy
        default: return true
        }
    }

    // MARK: Drag out (file promises: the Finder asks for the files where they're dropped)

    func outlineView(_ ov: NSOutlineView, pasteboardWriterForItem item: Any) -> NSPasteboardWriting? {
        guard let n = item as? HFSNode, n.entry != nil, !busy else { return nil }
        let type = n.isFolder ? UTType.folder : UTType.data
        let p = NSFilePromiseProvider(fileType: type.identifier, delegate: self)
        p.userInfo = n
        return p
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        hostName(fromHFS: (p.userInfo as! HFSNode).entry!.name)
    }

    func filePromiseProvider(_ p: NSFilePromiseProvider, writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        let n = p.userInfo as! HFSNode
        do {
            try volume.copyOut(n.entry!, in: n.parentPath, to: url)
            completionHandler(nil)
        } catch {
            completionHandler(error)
        }
    }

    func operationQueue(for p: NSFilePromiseProvider) -> OperationQueue { queue }

    // MARK: Drag in

    func outlineView(_ ov: NSOutlineView, validateDrop info: NSDraggingInfo, proposedItem item: Any?,
                     proposedChildIndex index: Int) -> NSDragOperation {
        guard !volume.readOnly, !busy, info.draggingSource as? NSOutlineView !== outline else { return [] }
        // Drop into folders; a drop on a file goes to its folder
        if let n = item as? HFSNode, !n.isFolder {
            ov.setDropItem(n.parent === root ? nil : n.parent, dropChildIndex: NSOutlineViewDropOnItemIndex)
        } else if index != NSOutlineViewDropOnItemIndex {
            ov.setDropItem(item, dropChildIndex: NSOutlineViewDropOnItemIndex)
        }
        return .copy
    }

    func outlineView(_ ov: NSOutlineView, acceptDrop info: NSDraggingInfo, item: Any?, childIndex index: Int) -> Bool {
        guard let urls = info.draggingPasteboard.readObjects(forClasses: [NSURL.self],
                                                             options: [.urlReadingFileURLsOnly: true]) as? [URL],
              !urls.isEmpty else { return false }
        var folder = (item as? HFSNode) ?? root!
        if !folder.isFolder { folder = folder.parent ?? root }
        copyIn(urls, to: folder)
        return true
    }

    func windowWillClose(_ notification: Notification) {
        queue.waitUntilAllOperationsAreFinished()
        volume.close()
        onClose?()
    }
}

func uniqueHostURL(_ url: URL) -> URL {
    var u = url
    var i = 2
    let ext = url.pathExtension
    let base = url.deletingPathExtension().lastPathComponent
    while FileManager.default.fileExists(atPath: u.path) {
        u = url.deletingLastPathComponent().appendingPathComponent(ext.isEmpty ? "\(base) \(i)" : "\(base) \(i).\(ext)")
        i += 1
    }
    return u
}

// So this Mac's apps know what an old Mac file is
func extensionFor(type: String) -> String? {
    switch type {
    case "TEXT", "ttro": return "txt"
    case "PICT": return "pict"
    case "JPEG": return "jpg"
    case "GIFf": return "gif"
    case "PDF ": return "pdf"
    case "Midi": return "mid"
    case "AIFF": return "aiff"
    case "AIFC": return "aifc"
    case "MooV": return "mov"
    case "SIT!", "SITD", "SIT5": return "sit"
    default: return nil
    }
}
