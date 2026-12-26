// Beige Box Launcher: what's in a ROM file, the ROMs folder, the names of the
// drives in disk images, and the host's sound outputs.

import AppKit
import CoreAudio

private func be16(_ d: Data, _ o: Int) -> Int { Int(d[d.startIndex + o]) << 8 | Int(d[d.startIndex + o + 1]) }
private func be32(_ d: Data, _ o: Int) -> Int { be16(d, o) << 16 | be16(d, o + 2) }

// MARK: - ROM files

struct ROMInfo {
    let path: String
    let size: Int
    let checksum: UInt32        // Stored in its first four bytes; tells ROMs apart
    let version: Int
    let intact: Bool            // The stored checksum is that of the contents
    let family: String          // Of a Power Mac ROM: "TNT", "Gazelle"... "" = not one

    static let powerSize = 4096 << 10
    static let fileROM = "Mac OS ROM"       // The family of the file in later systems' System Folders
    // What SheepShaver can start. It has code for Gossamer too, but that didn't start here.
    static let powerFamilies = ["TNT", "Alchemy", "Zanzibar", "Gazelle", fileROM]

    // Does a machine with this ROM need the PowerPC emulator? Beige Box's main program
    // decides in the same way (is_power_mac() in Starter/main.c).
    static func isPowerPC(_ path: String) -> Bool {
        let real = (path as NSString).resolvingSymlinksInPath
        guard let a = try? FileManager.default.attributesOfItem(atPath: real), let size = a[.size] as? Int else { return false }
        if size == powerSize { return true }
        guard let f = FileHandle(forReadingAtPath: real) else { return false }
        defer { try? f.close() }
        return (try? f.read(upToCount: 11)) == Data("<CHRP-BOOT>".utf8)
    }

    // What's reported about a ROM's problems in Basilisk II (by its users; not tested here)
    struct Problems: OptionSet {
        let rawValue: Int
        static let noStart = Problems(rawValue: 1), needsFPU = Problems(rawValue: 2), noAppleTalk = Problems(rawValue: 4)
    }

    struct Model {
        let macs: String, processor: String, problems: Problems
        init(_ macs: String, _ processor: String, _ problems: Problems = []) {
            self.macs = macs
            self.processor = processor
            self.problems = problems
        }
    }

    // By checksum. From the community's ROM lists and MAME's drivers, which name the
    // Macs that came with each ROM; the processor is what those Macs had.
    static let known: [UInt32: Model] = [
        0x28BA61CE: Model("Macintosh 128K", "68000"),
        0x28BA4E50: Model("Macintosh 512K", "68000"),
        0x4D1EEEE1: Model("Macintosh Plus", "68000"),
        0x4D1EEAE1: Model("Macintosh Plus", "68000"),
        0x4D1F8172: Model("Macintosh Plus", "68000"),
        0xB2E362A8: Model("Macintosh SE", "68000"),
        0xB306E171: Model("Macintosh SE FDHD", "68000"),
        0xA49F9914: Model("Macintosh Classic", "68000"),
        0x97851DB6: Model("Macintosh II", "68020"),
        0x9779D2C4: Model("Macintosh II", "68020"),
        0x97221136: Model("Macintosh IIx, IIcx, SE/30", "68030"),
        0x368CADFE: Model("Macintosh IIci", "68030", [.needsFPU, .noAppleTalk]),
        0x36B7FB6C: Model("Macintosh IIsi", "68030", .noAppleTalk),
        0x4147DD77: Model("Macintosh IIfx", "68030", [.needsFPU, .noAppleTalk]),
        0x350EACF0: Model("Macintosh LC", "68020", .noAppleTalk),
        0x35C28F5F: Model("Macintosh LC II", "68030", .noAppleTalk),
        0x3193670E: Model("Macintosh Classic II", "68030", .noAppleTalk),
        0xECBBC41C: Model("Macintosh LC III", "68030"),
        0xEC904829: Model("Macintosh LC III", "68030"),
        0xECD99DC0: Model("Macintosh Color Classic", "68030"),
        0xEDE66CBD: Model("Macintosh LC 550, Color Classic II", "68030"),
        0x4957EB49: Model("Macintosh IIvi, IIvx", "68030"),
        0x420DBFF3: Model("Quadra 700, 900", "68040"),
        0x3DC27823: Model("Quadra 950", "68040", .noAppleTalk),
        0xF1A6F343: Model("Centris and Quadra 610, 650", "68040 or 68LC040"),
        0xF1ACAD13: Model("Quadra 610, 650, 800", "68040 or 68LC040"),
        0xFF7439EE: Model("Quadra 605, LC 475, LC 575", "68LC040"),
        0x5BF10FD1: Model("Quadra 660AV, 840AV", "68040"),
        0x06684214: Model("Quadra 630, LC 630", "68040 or 68LC040"),
        0x064DC91D: Model("Macintosh LC 580", "68LC040"),
        0xE33B2724: Model("PowerBook 160, 165, 180", "68030", .noStart),
        0xB6909089: Model("PowerBook 520, 540", "68LC040", .noStart),
        0x9FEB69B3: Model("Power Macintosh 6100, 7100, 8100", "PowerPC 601"),
        0x63ABFD3F: Model("Power Macintosh 5200, 5300, 6200, 6300", "PowerPC 603"),
        0x9630C68B: Model("Power Macintosh 7200, 7500, 8500, 9500", "PowerPC 601 or 604"),
        0x96CD923D: Model("Power Macintosh 7200, 7500, 8500, 9500", "PowerPC 601 or 604"),
        0x960E4BE9: Model("Power Macintosh 7300, 7600, 8600, 9600", "PowerPC 604e"),
        0x960FC647: Model("Power Macintosh 8600, 9600", "PowerPC 604e"),
        0x6F5724C0: Model("Performa 6400", "PowerPC 603e"),
        0x6E92FE08: Model("Power Macintosh 6500", "PowerPC 603e"),
        0x78F57389: Model("Power Macintosh G3", "PowerPC 750 (G3)"),
        0x79D68D63: Model("Power Macintosh G3", "PowerPC 750 (G3)"),
    ]
    static let recommended: UInt32 = 0xF1ACAD13
    static let wrongFile = "A ROM that Beige Box can use is exactly 512 KB, 1 MB or (a Power Mac\u{2019}s) 4 MB, "
        + "or it\u{2019}s the \u{201C}Mac OS ROM\u{201D} file from the System Folder of Mac OS 8.5 or later."

    static let sizes = [64, 128, 256, 512, 1024, 2048, 3072, 4096].map { $0 << 10 }

    // nil if the file can't be a Mac ROM
    init?(path: String) {
        let real = (path as NSString).resolvingSymlinksInPath
        guard let a = try? FileManager.default.attributesOfItem(atPath: real), let size = a[.size] as? Int,
              ROMInfo.sizes.contains(size) || ROMInfo.isPowerPC(real),
              let d = FileManager.default.contents(atPath: real), d.count == size
        else { return nil }
        self.path = path
        if size == ROMInfo.powerSize {      // The same places as in PatchROM() in SheepShaver's rom_patches.cpp
            let name = String(decoding: d[(d.startIndex + 0x30d064)...].prefix(16).prefix { $0 != 0 }, as: UTF8.self)
            family = name.hasPrefix("Boot ") ? String(name.dropFirst(5).prefix { $0.isLetter }) : "?"
        } else {
            family = ROMInfo.sizes.contains(size) ? "" : ROMInfo.fileROM
        }
        self.size = size
        checksum = UInt32(be32(d, 0))
        version = be16(d, 8)
        var sum: UInt32 = 0
        d.withUnsafeBytes { b in
            for i in stride(from: 4, to: size - 1, by: 2) { sum = sum &+ (UInt32(b[i]) << 8 | UInt32(b[i + 1])) }
        }
        // Later Power Mac ROMs keep other sums; the first one covers only a part of them
        intact = sum == checksum || !family.isEmpty
    }

    var model: Model? {
        if family == ROMInfo.fileROM { return Model("Mac OS ROM file, from a system CD", "PowerPC") }
        return ROMInfo.known[checksum]
    }
    var isPowerPC: Bool { !family.isEmpty }
    var fileName: String { (path as NSString).lastPathComponent }

    // The same test as CheckROM() in rom_patches.cpp
    var works: Bool { isPowerPC ? ROMInfo.powerFamilies.contains(family) : works68K }
    private var works68K: Bool { (size == 512 << 10 || size == 1024 << 10) && version == 0x067c }

    // "Quadra 610, 650, 800 (Quadra650.ROM)"
    var title: String {
        let folder = (path as NSString).deletingLastPathComponent
        let file = fileName + (folder == ROMFolder.path ? "" : " in \((folder as NSString).lastPathComponent)")
        return model.map { "\($0.macs) (\(file))" } ?? file
    }

    // Best first
    var rank: Int { !works ? 4 : !intact ? 3 : checksum == ROMInfo.recommended ? 0 : isPowerPC ? 2 : 1 }

    // The systems it can run
    var systems: String {
        !isPowerPC ? "System 7.0 to Mac OS 8.1"
            : family == ROMInfo.fileROM ? "Mac OS 8.5 to 9.0.4" : "System 7.6 to Mac OS 9.0.4"
    }

    var status: String {
        if !works {
            return isPowerPC
                ? "Won\u{2019}t start: Beige Box can\u{2019}t use the ROM of this Power Mac. One from a 7300 to 9600, 6400 or 6500 works."
                : "Won\u{2019}t start: Beige Box needs a \u{201C}32-bit clean\u{201D} ROM of 512 KB or 1 MB, or a Power Mac\u{2019}s, of 4 MB."
        }
        if family == ROMInfo.fileROM {
            return "Makes a Power Mac. Works with the system it came with, Mac OS 8.5 or later; tested with the one from Mac OS 8.6."
        }
        if isPowerPC { return "Makes a Power Mac. Tested with Mac OS 7.6.1 and 8.6." }
        if !intact { return "The file seems to be damaged or changed, so it may not start." }
        if let p = model?.problems, !p.isEmpty {
            let all = [p.contains(.noStart) ? "it doesn\u{2019}t start" : nil,
                       p.contains(.needsFPU) ? "it needs the FPU turned on" : nil,
                       p.contains(.noAppleTalk) ? "AppleTalk doesn\u{2019}t work" : nil].compactMap { $0 }
            return "Beige Box accepts this ROM, but others report that " + all.joined(separator: " and ") + "."
        }
        if checksum == ROMInfo.recommended { return "Works. This is the recommended ROM." }
        if model == nil { return "Should start, but Beige Box doesn\u{2019}t know this ROM." }
        return "Should start. Beige Box is tested with the Quadra 650 ROM."
    }
}

enum ROMFolder {
    static let path = (Paths.support as NSString).appendingPathComponent("ROMs")

    static func create() {
        try? FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
    }

    // The ROMs in the folder, then those that machines use from elsewhere
    static func all(and extra: [String]) -> [ROMInfo] {
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []).filter { !$0.hasPrefix(".") }
        var out = names.compactMap { ROMInfo(path: (path as NSString).appendingPathComponent($0)) }
            .sorted { ($0.rank, $0.title) < ($1.rank, $1.title) }
        for p in extra + Machine.all().compactMap({ $0.prefs.value("rom") })
            where !p.isEmpty && !out.contains(where: { $0.path == p }) {
            if let r = ROMInfo(path: p) { out.append(r) }
        }
        return out
    }

    // Copy a ROM into the folder, unless it's there already. Returns its path there.
    static func add(_ file: String) throws -> String {
        create()
        let fm = FileManager.default
        let name = (file as NSString).lastPathComponent as NSString
        var dest = (path as NSString).appendingPathComponent(name as String)
        var i = 2
        while fm.fileExists(atPath: dest) {
            if fm.contentsEqual(atPath: dest, andPath: file) { return dest }
            let next = "\(name.deletingPathExtension) \(i)" + (name.pathExtension.isEmpty ? "" : ".\(name.pathExtension)")
            dest = (path as NSString).appendingPathComponent(next)
            i += 1
        }
        try fm.copyItem(atPath: (file as NSString).resolvingSymlinksInPath, toPath: dest)
        return dest
    }
}

// MARK: - Drive names

// The names of the drives in a disk image, as the old Mac shows them. Only reads
// a few blocks, so it's safe while the old Mac is using the image.
func driveNames(inImage path: String) -> [String] { drives(inImage: path).map { $0.name } }

// Whether one of the drives has a System Folder that a Mac can start from
func hasSystem(inImage path: String) -> Bool { drives(inImage: path).contains { $0.starts } }

private func drives(inImage path: String) -> [(name: String, starts: Bool)] {
    guard let f = FileHandle(forReadingAtPath: path) else { return [] }
    defer { try? f.close() }
    func read(_ offset: Int, _ count: Int) -> Data? {
        guard (try? f.seek(toOffset: UInt64(offset))) != nil, let d = try? f.read(upToCount: count), d.count == count
        else { return nil }
        return d
    }
    // The volume's directory block: "BD" for HFS, D2D7 for MFS, with the name at 36 and,
    // for HFS, the System Folder's number at 92. A disk that starts a Mac also has boot blocks ("LK").
    func drive(_ start: Int) -> (name: String, starts: Bool)? {
        guard let d = read(start + 1024, 96), [0x4244, 0xd2d7].contains(be16(d, 0)) else { return nil }
        let length = Int(d[36])
        guard (1...27).contains(length) else { return nil }
        guard let name = String(data: d[37..<(37 + length)], encoding: .macOSRoman) else { return nil }
        let boot = read(start, 2).map { be16($0, 0) == 0x4c4b } ?? false
        return (name, boot && be16(d, 0) == 0x4244 && be32(d, 92) != 0)
    }
    if let n = drive(0) { return [n] }
    if let h = read(0, 84), be16(h, 82) == 0x0100, let n = drive(84) { return [n] }       // Disk Copy 4.2 image
    // A partition map ("PM"), as on hard disks and CDs
    var found: [(name: String, starts: Bool)] = []
    var i = 1, count = 1
    while i <= min(count, 64), let p = read(i * 512, 512), be16(p, 0) == 0x504d {
        count = be32(p, 4)
        let type = String(decoding: p[48..<80].prefix { $0 != 0 }, as: UTF8.self)
        if type == "Apple_HFS", let n = drive(be32(p, 8) * 512) { found.append(n) }
        i += 1
    }
    return found
}

// "Macintosh HD", or nil if the image has no readable drive
func driveName(inImage path: String) -> String? {
    let names = driveNames(inImage: path)
    return names.isEmpty ? nil : names.joined(separator: ", ")
}

// MARK: - Sound outputs

// The choice for all machines is kept in the emulator's own preferences, where
// audio_sdl.cpp reads it. A machine's "soundoutput" line takes its place.
enum SoundOutput {
    private static let defaults = UserDefaults(suiteName: "io.github.brianpeat.beigebox")
    static var forAll: String? {
        get { defaults?.string(forKey: "SoundOutput") }
        set { defaults?.set(newValue, forKey: "SoundOutput") }
    }

    static func devices() -> [String] {
        func property(_ selector: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope) -> AudioObjectPropertyAddress {
            AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
        }
        var a = property(kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal)
        let system = AudioObjectID(kAudioObjectSystemObject)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        var names: [String] = []
        for id in ids {
            var streams = property(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput)
            var bytes: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(id, &streams, 0, nil, &bytes) == noErr, bytes > 0 else { continue }
            var nameProperty = property(kAudioObjectPropertyName, kAudioObjectPropertyScopeGlobal)
            var name: Unmanaged<CFString>?
            var nameSize = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
            guard AudioObjectGetPropertyData(id, &nameProperty, 0, nil, &nameSize, &name) == noErr,
                  let s = name?.takeRetainedValue() as String? else { continue }
            let n = s.trimmingCharacters(in: .whitespaces)
            if !n.isEmpty, !names.contains(n) { names.append(n) }
        }
        return names
    }
}

// MARK: - Preferences for all machines

final class PreferencesController: NSObject {
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 120),
                          styleMask: [.titled, .closable], backing: .buffered, defer: false)
    let soundPopup = NSPopUpButton()

    override init() {
        super.init()
        window.title = "Beige Box Preferences"
        window.isReleasedWhenClosed = false
        soundPopup.target = self
        soundPopup.action = #selector(soundChanged)
        soundPopup.widthAnchor.constraint(equalToConstant: 260).isActive = true
        let note = NSTextField(wrappingLabelWithString:
            "Where your Macs play sound, unless one has its own choice in its settings. Used the next time a Mac starts.")
        note.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
        note.textColor = .secondaryLabelColor
        note.preferredMaxLayoutWidth = 300
        let grid = NSGridView(views: [[NSTextField(labelWithString: "Sound output:"), soundPopup],
                                      [NSGridCell.emptyContentView, note]])
        grid.rowSpacing = 8
        grid.columnSpacing = 10
        let main = NSStackView(views: [grid])
        main.edgeInsets = NSEdgeInsets(top: 20, left: 20, bottom: 20, right: 20)
        window.contentView = main
        window.setContentSize(main.fittingSize)
        window.center()
    }

    func show() {
        soundPopup.removeAllItems()
        soundPopup.addItem(withTitle: "Same as this Mac")
        addSoundOutputs(to: soundPopup, selected: SoundOutput.forAll)
        window.makeKeyAndOrderFront(nil)
    }

    @objc func soundChanged() { SoundOutput.forAll = soundPopup.selectedItem?.representedObject as? String }
}

// Add the host's sound outputs to a menu and select one, even if it's unplugged now
func addSoundOutputs(to popup: NSPopUpButton, selected: String?) {
    var names = SoundOutput.devices()
    let missing = selected.map { !$0.isEmpty && !names.contains($0) } ?? false
    if missing { names.append(selected!) }
    popup.menu?.addItem(.separator())
    for n in names {
        let item = NSMenuItem(title: missing && n == selected ? "\(n) (not connected)" : n, action: nil, keyEquivalent: "")
        item.representedObject = n
        popup.menu?.addItem(item)
        if n == selected { popup.select(item) }
    }
}
