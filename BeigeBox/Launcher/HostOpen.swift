// Beige Box Launcher: old Mac disk images opened in this Mac's own Finder.
//
// macOS opens .img and .iso files with DiskImageMounter, which can't read an old Mac's
// disk and says nothing. Such files get a mark that says to open them with this launcher,
// as "Open with" in the Finder's Get Info window does for one file. Other images, and
// files that already open with something else, stay as they are.

import AppKit

enum HostOpen {
    // MARK: Marking files

    private static let extensions: Set<String> = ["img", "image", "dsk", "hfv", "iso", "toast", "cdr", "dc42"]
    private static let choice = "com.apple.LaunchServices.OpenWith"        // Where the Finder keeps it

    // Paths of images, or of folders to look through
    static func mark(_ paths: [String]) {
        let fm = FileManager.default
        for path in paths {
            var isFolder: ObjCBool = false
            guard fm.fileExists(atPath: path, isDirectory: &isFolder) else { continue }
            guard isFolder.boolValue else { markFile(URL(fileURLWithPath: path)); continue }
            let files = fm.enumerator(at: URL(fileURLWithPath: path), includingPropertiesForKeys: [.isRegularFileKey],
                                      options: [.skipsHiddenFiles, .skipsPackageDescendants])
            var seen = 0
            while seen < 20000, let f = files?.nextObject() as? URL {
                seen += 1
                if (try? f.resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true { markFile(f) }
            }
        }
    }

    private static func markFile(_ file: URL) {
        guard #available(macOS 12, *), extensions.contains(file.pathExtension.lowercased()),
              getxattr(file.path, choice, nil, 0, 0, 0) < 0 else { return }
        // Only what macOS would try itself
        if let app = NSWorkspace.shared.urlForApplication(toOpen: file),
           Bundle(url: app)?.bundleIdentifier != "com.apple.DiskImageMounter" { return }
        guard DiskCopy.isOldDisk(file.path) else { return }
        let done = DispatchSemaphore(value: 0)
        NSWorkspace.shared.setDefaultApplication(at: Bundle.main.bundleURL, toOpenFileAt: file) { _ in done.signal() }
        _ = done.wait(timeout: .now() + 5)
    }

    // MARK: Mounting them in a running Mac

    // See listen_for_images() in beigebox_ui.mm
    static func mount(_ paths: [String], prefs: String, pid: pid_t) {
        NSRunningApplication(processIdentifier: pid)?.activate()
        DistributedNotificationCenter.default().postNotificationName(
            .init("io.github.brianpeat.beigebox.mount"), object: prefs, userInfo: ["paths": paths], deliverImmediately: true)
    }

    // A launcher that was only opened for a disk image has nothing more to do
    static func quitIfDone() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            if !NSApp.windows.contains(where: { $0.isVisible || $0.isMiniaturized }) { NSApp.terminate(nil) }
        }
    }
}

extension LauncherController {
    func openImages(_ paths: [String]) {
        reload()
        // Explicitly opened with Beige Box: next time a double-click will do
        DispatchQueue.global(qos: .utility).sync { HostOpen.mark(paths) }
        var images: [String] = []
        for p in paths {
            // A disk that belongs to a Mac opens in the disk browser, and all do if none is running
            if running.isEmpty || machineUsing(p) != nil { browse(p, offerStart: running.isEmpty) } else { images.append(p) }
        }
        if !images.isEmpty {
            let macs = machines.filter { running[$0.prefsPath] != nil }
            let what = images.count == 1 ? (images[0] as NSString).lastPathComponent : "these \(images.count) disk images"
            // One that isn't in the launcher's list, started with its own prefs file
            if macs.isEmpty, let (prefs, pid) = running.first {
                HostOpen.mount(images, prefs: prefs, pid: pid)
            } else if let m = macs.count == 1 ? macs[0]
                        : chooseMac(macs, "Which Mac should open \(what)?", "", button: "Open"),
                      let pid = running[m.prefsPath] {
                HostOpen.mount(images, prefs: m.prefsPath, pid: pid)
            }
        }
        HostOpen.quitIfDone()
    }

    // nil: cancelled
    func chooseMac(_ macs: [Machine], _ title: String, _ text: String, button: String) -> Machine? {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 230, height: 26))
        for m in macs { popup.menu?.addItem(withTitle: m.name, action: nil, keyEquivalent: "") }
        if let i = macs.firstIndex(where: { $0.name == selectedName }) { popup.selectItem(at: i) }
        a.accessoryView = popup
        a.addButton(withTitle: button)
        a.addButton(withTitle: "Cancel")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return nil }
        return macs[popup.indexOfSelectedItem]
    }
}
