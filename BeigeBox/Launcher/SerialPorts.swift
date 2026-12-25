import AppKit
import IOKit
import IOKit.serial

// The USB serial adapters that are plugged in, for the modem and printer ports
struct SerialAdapter {
    static let any = "usbserial"      // In the prefs file: whichever adapter is there
    let path: String                  // /dev/cu.usbserial-XXXX, or keyspan:1
    let name: String                  // FT232R USB UART

    // One entry for each adapter. If two drivers made a port for the same one (Apple's and the
    // chip maker's), it's the port named after the adapter's serial number, unless the machine
    // uses the other ('keeping').
    static func connected(keeping: String = "") -> [SerialAdapter] {
        var it: io_iterator_t = 0
        guard IOServiceGetMatchingServices(mach_port_t(MACH_PORT_NULL), IOServiceMatching(kIOSerialBSDServiceValue), &it) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(it) }
        var found: [SerialAdapter] = []
        var places: [UInt64: Int] = [:]      // USB interface -> index in found
        while case let port = IOIteratorNext(it), port != 0 {
            defer { IOObjectRelease(port) }
            func property(_ key: String, parents: Bool) -> Any? {
                let options = parents ? IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents) : 0
                return IORegistryEntrySearchCFProperty(port, kIOServicePlane, key as CFString, nil, options)
            }
            guard property("idVendor", parents: true) != nil,
                  let path = property(kIOCalloutDeviceKey, parents: false) as? String else { continue }
            let name = property("USB Product Name", parents: true) as? String
            let adapter = SerialAdapter(path: path, name: name?.trimmingCharacters(in: .whitespaces) ?? "USB serial adapter")
            let id = usbInterface(port)
            if id != 0, let i = places[id] {
                let serial = property("USB Serial Number", parents: true) as? String ?? ""
                if path == keeping || (found[i].path != keeping && !serial.isEmpty && path.hasSuffix(serial)) { found[i] = adapter }
                continue
            }
            places[id] = found.count
            found.append(adapter)
        }
        return found.sorted { $0.path < $1.path } + (keyspanPresent ? ["1", "2"].map(keyspan) : [])
    }

    // Beige Box drives the Keyspan USA-28XG itself (keyspan_usb.cpp), so it has no /dev/cu.*
    static func keyspan(_ port: String) -> SerialAdapter {
        SerialAdapter(path: "keyspan:" + port, name: "Keyspan USA-28XG, Port " + port)
    }

    private static var keyspanPresent: Bool {
        let match = IOServiceMatching("IOUSBHostDevice") as NSMutableDictionary
        match["idVendor"] = 0x06cd
        match["idProduct"] = 0x0135
        let service = IOServiceGetMatchingService(mach_port_t(MACH_PORT_NULL), match)
        guard service != 0 else { return false }
        IOObjectRelease(service)
        return true
    }

    // What to call it in a menu
    var title: String { path.hasPrefix("/") ? "\(name) (\(SerialAdapter.shortPath(path)))" : name }

    // The part of the USB device that a port belongs to. Adapters with several ports have one each.
    private static func usbInterface(_ port: io_object_t) -> UInt64 {
        var entry = port, id: UInt64 = 0
        IOObjectRetain(entry)
        while IOObjectConformsTo(entry, "IOUSBHostInterface") == 0 {
            var parent: io_registry_entry_t = 0
            let ok = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent) == KERN_SUCCESS
            IOObjectRelease(entry)
            if !ok { return 0 }
            entry = parent
        }
        IORegistryEntryGetRegistryEntryID(entry, &id)
        IOObjectRelease(entry)
        return id
    }

    static func shortPath(_ path: String) -> String {
        path.replacingOccurrences(of: "/dev/cu.", with: "").replacingOccurrences(of: "/dev/", with: "")
    }
}

// Fill a port's menu: MIDI, Off, then the adapters. 'selected' is the value from the prefs file.
func fillPortMenu(_ popup: NSPopUpButton, selected: String?) {
    let value = selected ?? ""
    let adapters = SerialAdapter.connected(keeping: value)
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
    for a in adapters { add(a.title, a.path) }
    // Keep a device that's unplugged now, or something typed into the file
    if popup.indexOfSelectedItem == 1 && !value.isEmpty {
        if value.hasPrefix("keyspan:") {
            add(SerialAdapter.keyspan(String(value.dropFirst(8))).name + " (not connected)", value)
            return
        }
        add(value.hasPrefix("/dev/") ? "\(SerialAdapter.shortPath(value)) (not connected)" : "Other: \(value)", value)
    }
}
