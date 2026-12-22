import AppKit
import IOKit
import IOKit.serial

// The USB serial adapters that are plugged in, for the modem and printer ports
struct SerialAdapter {
    static let any = "usbserial"      // In the prefs file: whichever adapter is there
    let path: String                  // /dev/cu.usbserial-XXXX
    let name: String                  // FT232R USB UART

    static func connected() -> [SerialAdapter] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(mach_port_t(MACH_PORT_NULL), IOServiceMatching(kIOSerialBSDServiceValue), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var found: [SerialAdapter] = []
        while case let port = IOIteratorNext(it), port != 0 {
            defer { IOObjectRelease(port) }
            func property(_ key: String, parents: Bool) -> Any? {
                let options = parents ? IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents) : 0
                return IORegistryEntrySearchCFProperty(port, kIOServicePlane, key as CFString, nil, options)
            }
            guard property("idVendor", parents: true) != nil,
                  let path = property(kIOCalloutDeviceKey, parents: false) as? String else { continue }
            let name = property("USB Product Name", parents: true) as? String
            found.append(SerialAdapter(path: path, name: name?.trimmingCharacters(in: .whitespaces) ?? "USB serial adapter"))
        }
        return found.sorted { $0.path < $1.path }
    }

    static func shortPath(_ path: String) -> String {
        path.replacingOccurrences(of: "/dev/cu.", with: "").replacingOccurrences(of: "/dev/", with: "")
    }
}

// Fill a port's menu: MIDI, Off, then the adapters. 'selected' is the value from the prefs file.
func fillPortMenu(_ popup: NSPopUpButton, selected: String?, adapters: [SerialAdapter] = SerialAdapter.connected()) {
    let value = selected ?? ""
    popup.removeAllItems()
    popup.addItems(withTitles: ["MIDI", "Off"])
    popup.menu?.addItem(.separator())
    func add(_ title: String, _ path: String) {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.representedObject = path
        popup.menu?.addItem(item)
        if path == value { popup.select(item) }
    }
    popup.selectItem(at: value == "midi" || value.hasPrefix("midi:") ? 0 : 1)
    add("Any USB serial adapter", SerialAdapter.any)
    for a in adapters { add("\(a.name) (\(SerialAdapter.shortPath(a.path)))", a.path) }
    // Keep a device that's unplugged now, or something typed into the file
    if popup.indexOfSelectedItem == 1 && !value.isEmpty {
        add(value.hasPrefix("/dev/") ? "\(SerialAdapter.shortPath(value)) (not connected)" : "Other: \(value)", value)
    }
}
