// Beige Box Launcher: reading and writing classic Mac (HFS) disk images.
//
// Uses hfsutils (hmount, hls, hcopy, ...; GPL, by Robert Leslie), bundled in
// Resources/hfsutils. Files move between the image and the host as MacBinary,
// which keeps resource forks, type, creator and Finder flags; on the host side
// they become ordinary files with a resource fork and Finder info.
//
// Each open volume gets its own HOME folder, where hfsutils keeps its notion of
// the current volume (.hcwd), so several images can be open at once.

import Foundation

struct HFSError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct HFSEntry {
    let id: Int
    let isFolder: Bool
    let type: String
    let creator: String
    let rsrcSize: Int64
    let dataSize: Int64
    let items: Int
    let date: String
    let rawName: Data       // Mac Roman bytes, as on the disk
    var name: String { String(data: rawName, encoding: .macOSRoman) ?? "?" }
    var size: Int64 { rsrcSize + dataSize }
}

// MARK: - Text encoding

func macRoman(_ s: String) -> Data {
    s.data(using: .macOSRoman, allowLossyConversion: true) ?? Data(s.utf8)
}

// HFS names: at most 31 characters, no colons
func hfsName(fromHost name: String) -> String {
    var n = name.replacingOccurrences(of: ":", with: "/")   // A "/" in the Finder is ":" on disk
    if n.count > 31 {
        let ext = (n as NSString).pathExtension
        let base = (n as NSString).deletingPathExtension
        n = ext.isEmpty || ext.count > 8 ? String(n.prefix(31)) : String(base.prefix(30 - ext.count)) + "." + ext
    }
    return n
}

func hostName(fromHFS name: String) -> String {
    let n = name.replacingOccurrences(of: "/", with: ":").trimmingCharacters(in: CharacterSet(charactersIn: "\r\n"))
    return n.isEmpty || n == "." || n == ".." ? "untitled" : n
}

// MARK: - Running hfsutils

func runTool(_ tool: String, _ args: [Data], home: String) -> (status: Int32, out: Data, err: String) {
    let path = Paths.tool(tool)
    var cargs: [UnsafeMutablePointer<CChar>?] = []
    func cstr(_ d: Data) -> UnsafeMutablePointer<CChar> {
        let p = UnsafeMutablePointer<CChar>.allocate(capacity: d.count + 1)
        d.withUnsafeBytes { b in
            if let base = b.baseAddress { memcpy(p, base, d.count) }
        }
        p[d.count] = 0
        return p
    }
    cargs.append(cstr(Data(path.utf8)))
    for a in args { cargs.append(cstr(a)) }
    cargs.append(nil)
    var env: [UnsafeMutablePointer<CChar>?] = [cstr(Data("HOME=\(home)".utf8)), cstr(Data("PATH=/usr/bin:/bin".utf8)),
                                               cstr(Data("LANG=C".utf8)), nil]
    defer {
        for p in cargs { p?.deallocate() }
        for p in env { p?.deallocate() }
    }

    var outPipe: [Int32] = [0, 0], errPipe: [Int32] = [0, 0]
    pipe(&outPipe)
    pipe(&errPipe)
    var actions: posix_spawn_file_actions_t? = nil
    posix_spawn_file_actions_init(&actions)
    posix_spawn_file_actions_adddup2(&actions, outPipe[1], 1)
    posix_spawn_file_actions_adddup2(&actions, errPipe[1], 2)
    posix_spawn_file_actions_addclose(&actions, outPipe[0])
    posix_spawn_file_actions_addclose(&actions, errPipe[0])
    posix_spawn_file_actions_addopen(&actions, 0, "/dev/null", O_RDONLY, 0)
    var pid: pid_t = 0
    let rc = posix_spawn(&pid, path, &actions, nil, &cargs, &env)
    posix_spawn_file_actions_destroy(&actions)
    close(outPipe[1])
    close(errPipe[1])
    if rc != 0 {
        close(outPipe[0])
        close(errPipe[0])
        return (-1, Data(), "Could not run \(tool) (hfsutils missing?)")
    }
    var errData = Data()
    let done = DispatchSemaphore(value: 0)
    let errFD = errPipe[0]
    DispatchQueue.global().async {
        errData = FileHandle(fileDescriptor: errFD, closeOnDealloc: true).readDataToEndOfFile()
        done.signal()
    }
    let out = FileHandle(fileDescriptor: outPipe[0], closeOnDealloc: true).readDataToEndOfFile()
    done.wait()
    var status: Int32 = 0
    waitpid(pid, &status, 0)
    let code = (status & 0x7f) == 0 ? (status >> 8) & 0xff : -1
    return (code, out, String(data: errData, encoding: .macOSRoman) ?? "")
}

// MARK: - MacBinary II

private let macEpochOffset: TimeInterval = 2082844800   // 1904 to 1970

private func be32(_ d: Data, _ o: Int) -> UInt32 {
    let s = d.startIndex + o
    var v: UInt32 = 0
    for i in 0..<4 { v = (v << 8) | UInt32(d[s + i]) }
    return v
}

private func put32(_ d: inout Data, _ o: Int, _ v: UInt32) {
    d[o] = UInt8(v >> 24); d[o + 1] = UInt8((v >> 16) & 0xff); d[o + 2] = UInt8((v >> 8) & 0xff); d[o + 3] = UInt8(v & 0xff)
}

private func crc16(_ d: Data) -> UInt16 {
    var crc: UInt16 = 0
    for b in d {
        crc ^= UInt16(b) << 8
        for _ in 0..<8 { crc = (crc & 0x8000) != 0 ? (crc << 1) ^ 0x1021 : crc << 1 }
    }
    return crc
}

private func macTime(_ date: Date) -> UInt32 {
    let t = date.timeIntervalSince1970 + macEpochOffset + TimeInterval(TimeZone.current.secondsFromGMT(for: date))
    return UInt32(clamping: Int64(max(0, t)))
}

private func hostDate(_ mac: UInt32) -> Date? {
    guard mac != 0 else { return nil }
    let t = TimeInterval(mac) - macEpochOffset
    return Date(timeIntervalSince1970: t - TimeInterval(TimeZone.current.secondsFromGMT()))
}

private func pad128(_ n: Int) -> Int { (n + 127) / 128 * 128 }

// Type and creator for host files that have none
private func guessTypeCreator(_ name: String) -> (String, String) {
    switch (name as NSString).pathExtension.lowercased() {
    case "sit": return ("SIT!", "SIT!")
    case "sea": return ("APPL", "aust")
    case "hqx": return ("TEXT", "SITx")
    case "bin": return ("BINA", "SITx")
    case "cpt": return ("PACT", "CPCT")
    case "zip": return ("ZIP ", "SITx")
    case "txt", "text", "md", "readme": return ("TEXT", "ttxt")
    case "htm", "html": return ("TEXT", "iCAB")
    case "mid", "midi": return ("Midi", "TVOD")
    case "aif", "aiff": return ("AIFF", "TVOD")
    case "gif": return ("GIFf", "ttxt")
    case "jpg", "jpeg": return ("JPEG", "ttxt")
    case "pict", "pct": return ("PICT", "ttxt")
    case "pdf": return ("PDF ", "CARO")
    case "img", "image", "dsk", "dc42": return ("dImg", "dCpy")
    case "smi": return ("APPL", "oneb")
    default: return ("????", "????")
    }
}

// Host file -> MacBinary II
func macBinaryEncode(fileAt url: URL, macName: String) throws -> Data {
    let data = try Data(contentsOf: url)
    var rsrc = Data()
    let rsize = getxattr(url.path, "com.apple.ResourceFork", nil, 0, 0, 0)
    if rsize > 0 {
        rsrc = Data(count: rsize)
        _ = rsrc.withUnsafeMutableBytes { getxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, rsize, 0, 0) }
    }
    var finfo = Data(count: 32)
    let fsize = finfo.withUnsafeMutableBytes { getxattr(url.path, "com.apple.FinderInfo", $0.baseAddress, 32, 0, 0) }
    var type = "????", creator = "????"
    if fsize >= 8, finfo.prefix(8) != Data(count: 8) {
        type = String(data: finfo[0..<4], encoding: .macOSRoman) ?? type
        creator = String(data: finfo[4..<8], encoding: .macOSRoman) ?? creator
    } else {
        (type, creator) = guessTypeCreator(url.lastPathComponent)
        finfo = Data(count: 32)
    }
    let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
    let created = (attrs?[.creationDate] as? Date) ?? Date()
    let modified = (attrs?[.modificationDate] as? Date) ?? Date()

    var h = Data(count: 128)
    let nameBytes = macRoman(macName).prefix(31)
    h[1] = UInt8(nameBytes.count)
    h.replaceSubrange(2..<(2 + nameBytes.count), with: nameBytes)
    h.replaceSubrange(65..<69, with: macRoman(type).prefix(4) + Data(count: max(0, 4 - macRoman(type).count)))
    h.replaceSubrange(69..<73, with: macRoman(creator).prefix(4) + Data(count: max(0, 4 - macRoman(creator).count)))
    h[73] = finfo.count >= 10 ? finfo[8] & 0xfe : 0     // Finder flags, high byte (not "on desktop")
    h.replaceSubrange(75..<79, with: finfo.count >= 14 ? finfo[10..<14] : Data(count: 4))   // Icon position
    put32(&h, 83, UInt32(data.count))
    put32(&h, 87, UInt32(rsrc.count))
    put32(&h, 91, macTime(created))
    put32(&h, 95, macTime(modified))
    h[101] = finfo.count >= 10 ? finfo[9] : 0           // Finder flags, low byte
    h[122] = 129
    h[123] = 129
    let crc = crc16(h.prefix(124))
    h[124] = UInt8(crc >> 8)
    h[125] = UInt8(crc & 0xff)

    var out = h
    out.append(data)
    out.append(Data(count: pad128(data.count) - data.count))
    out.append(rsrc)
    out.append(Data(count: pad128(rsrc.count) - rsrc.count))
    return out
}

// MacBinary -> host file with resource fork and Finder info
func macBinaryDecode(_ mb: Data, to url: URL) throws {
    guard mb.count >= 128, mb[0] == 0 else { throw HFSError(message: "Not a MacBinary file") }
    let dlen = Int(be32(mb, 83)), rlen = Int(be32(mb, 87))
    let dstart = 128, rstart = 128 + pad128(dlen)
    guard mb.count >= rstart + rlen else { throw HFSError(message: "The copied file is incomplete") }
    try mb.subdata(in: dstart..<(dstart + dlen)).write(to: url)
    if rlen > 0 {
        let rsrc = mb.subdata(in: rstart..<(rstart + rlen))
        let rc = rsrc.withUnsafeBytes { setxattr(url.path, "com.apple.ResourceFork", $0.baseAddress, rlen, 0, 0) }
        if rc != 0 { throw HFSError(message: "Could not write the resource fork (\(String(cString: strerror(errno))))") }
    }
    var finfo = Data(count: 32)
    finfo.replaceSubrange(0..<8, with: mb[65..<73])
    finfo[8] = mb[73] & ~0x01      // Clear "on desktop"
    finfo[9] = mb[101] & ~0x04     // Clear "has been inited" so the Finder sets it up
    if finfo.prefix(8) != Data(repeating: 0, count: 8) {
        _ = finfo.withUnsafeBytes { setxattr(url.path, "com.apple.FinderInfo", $0.baseAddress, 32, 0, 0) }
    }
    // The disk may come from anywhere, so macOS checks what's on it like a download
    var out = url
    var values = URLResourceValues()
    values.quarantineProperties = [kLSQuarantineTypeKey as String: kLSQuarantineTypeOtherDownload as String,
                                   kLSQuarantineAgentNameKey as String: "Beige Box"]
    try? out.setResourceValues(values)
    var attrs: [FileAttributeKey: Any] = [:]
    if let c = hostDate(be32(mb, 91)) { attrs[.creationDate] = c }
    if let m = hostDate(be32(mb, 95)) { attrs[.modificationDate] = m }
    if !attrs.isEmpty { try? FileManager.default.setAttributes(attrs, ofItemAtPath: url.path) }
}

// MARK: - Volumes

final class HFSVolume {
    let originalPath: String
    private(set) var imagePath: String
    private(set) var readOnly: Bool
    private(set) var isSnapshot = false
    private(set) var isDiskCopy = false
    let home: String
    private(set) var name = ""
    private(set) var freeBytes: Int64 = 0
    let lock = NSLock()

    // Opens the image; if Beige Box has it open, offers a read-only snapshot through allowSnapshot
    init(path: String, allowSnapshot: Bool) throws {
        originalPath = path
        imagePath = path
        readOnly = !FileManager.default.isWritableFile(atPath: path)
        home = (NSTemporaryDirectory() as NSString).appendingPathComponent("beigebox-hfs-\(UUID().uuidString)")
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)

        // Disk Copy images: browse the disk inside, read-only
        if DiskCopy.isPacked(path) {
            do { imagePath = try DiskCopy.convert(path, into: home) } catch {
                try? FileManager.default.removeItem(atPath: home)
                throw error
            }
            isDiskCopy = true
            readOnly = true
            isSnapshot = true
        }

        var r = mount()
        if r.status != 0 && r.err.contains("lock") {
            guard allowSnapshot else { throw HFSError(message: "in use") }
            // Beige Box is using it: browse an instant copy (APFS clone) instead
            let snap = (home as NSString).appendingPathComponent("snapshot.dsk")
            if copyfile(imagePath, snap, nil, copyfile_flags_t(COPYFILE_CLONE)) != 0 {
                throw HFSError(message: "The disk image is in use and could not be copied.")
            }
            imagePath = snap
            readOnly = true
            isSnapshot = true
            r = mount()
        }
        if r.status != 0 {
            close()
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            throw HFSError(message: msg.contains("not a") || msg.contains("no HFS") || msg.contains("unknown")
                ? "This isn't a disk Beige Box can read. The disk browser reads HFS (Mac OS Standard) disk images."
                : msg)
        }
        try refreshInfo()
    }

    private func mount() -> (status: Int32, out: Data, err: String) {
        var r = runTool("hmount", [Data(imagePath.utf8)], home: home)
        if r.status != 0 && (r.err.contains("partition") || r.err.contains("not a")) {
            // Partitioned disk: try the first few partitions
            for n in 1...8 {
                let t = runTool("hmount", [Data(imagePath.utf8), Data("\(n)".utf8)], home: home)
                if t.status == 0 { r = t; break }
            }
        }
        return r
    }

    func refreshInfo() throws {
        let r = runTool("hvol", [], home: home)
        let text = String(data: r.out, encoding: .macOSRoman) ?? ""
        for line in text.split(separator: "\n") {
            if line.hasPrefix("Volume name is \""), line.hasSuffix("\"") {
                name = String(line.dropFirst(16).dropLast())
            } else if line.hasPrefix("Volume has "), let n = line.split(separator: " ").dropFirst(2).first {
                freeBytes = Int64(n) ?? 0
            }
        }
        if name.isEmpty { throw HFSError(message: "Could not read the disk's name.") }
    }

    func close() {
        _ = runTool("humount", [], home: home)
        try? FileManager.default.removeItem(atPath: home)
    }

    // Path on the volume: "Volume:Folder:Name". hfsutils takes * ? [ ] { } and \ in the
    // paths of existing items as patterns: without a backslash before them, deleting
    // "Read *" would delete everything that starts with "Read ". Only what it copies or
    // renames to is taken as it is (literal).
    func hpath(_ comps: [Data], trailingColon: Bool = false, literal: Bool = false) -> Data {
        func quoted(_ c: Data) -> Data {
            literal ? c : Data(c.flatMap { "*?[]{}\\".utf8.contains($0) ? [0x5c, $0] : [$0] })
        }
        var d = quoted(macRoman(name)) + Data([0x3a])
        for (i, c) in comps.enumerated() {
            if i > 0 { d.append(0x3a) }
            d.append(quoted(c))
        }
        if trailingColon && !comps.isEmpty { d.append(0x3a) }
        return d
    }

    private func check(_ r: (status: Int32, out: Data, err: String)) throws {
        if r.status != 0 {
            let msg = r.err.trimmingCharacters(in: .whitespacesAndNewlines)
            if msg.contains("lock") {
                throw HFSError(message: "A running Mac is using this disk. Shut it down, then try again.")
            }
            throw HFSError(message: msg.isEmpty ? "The disk image could not be changed." : msg)
        }
    }

    private static let fileRx = try! NSRegularExpression(
        pattern: "^\\s*(\\d+) ([a-zA-Z])\\S*\\s+(.{4})/(.{4})\\s+(\\d+)\\s+(\\d+) (\\w{3} [ \\d]\\d (?:\\d\\d:\\d\\d| \\d{4})) (.*)$",
        options: [.dotMatchesLineSeparators])
    private static let dirRx = try! NSRegularExpression(
        pattern: "^\\s*(\\d+) ([dD])\\S*\\s+(\\d+) items?\\s+(\\w{3} [ \\d]\\d (?:\\d\\d:\\d\\d| \\d{4})) (.*)$",
        options: [.dotMatchesLineSeparators])

    func list(_ dir: [Data]) throws -> [HFSEntry] {
        lock.lock(); defer { lock.unlock() }
        let r = runTool("hls", [Data("-l".utf8), Data("-i".utf8), Data("-N".utf8), Data("-U".utf8),
                                hpath(dir, trailingColon: true)], home: home)
        try check(r)
        var out: [HFSEntry] = []
        // Lines are Mac Roman; parse each as Latin-1 so byte offsets stay 1:1, then keep the raw name bytes
        for lineData in r.out.split(separator: 0x0a) {
            let line = String(data: Data(lineData), encoding: .isoLatin1) ?? ""
            let ns = line as NSString
            let range = NSRange(location: 0, length: ns.length)
            if let m = HFSVolume.dirRx.firstMatch(in: line, range: range) {
                let name = ns.substring(with: m.range(at: 5))
                out.append(HFSEntry(id: Int(ns.substring(with: m.range(at: 1))) ?? 0, isFolder: true, type: "", creator: "",
                                    rsrcSize: 0, dataSize: 0, items: Int(ns.substring(with: m.range(at: 3))) ?? 0,
                                    date: ns.substring(with: m.range(at: 4)), rawName: name.data(using: .isoLatin1)!))
            } else if let m = HFSVolume.fileRx.firstMatch(in: line, range: range) {
                let s = { (i: Int) in ns.substring(with: m.range(at: i)) }
                out.append(HFSEntry(id: Int(s(1)) ?? 0, isFolder: false,
                                    type: String(data: s(3).data(using: .isoLatin1)!, encoding: .macOSRoman) ?? s(3),
                                    creator: String(data: s(4).data(using: .isoLatin1)!, encoding: .macOSRoman) ?? s(4),
                                    rsrcSize: Int64(s(5)) ?? 0, dataSize: Int64(s(6)) ?? 0, items: 0, date: s(7),
                                    rawName: s(8).data(using: .isoLatin1)!))
            }
        }
        return out.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    private func writable() throws {
        if readOnly { throw HFSError(message: "This disk is open read-only.") }
    }

    // A name not yet used in this folder
    func uniqueName(_ name: String, in dir: [Data]) throws -> String {
        let existing = Set(try list(dir).map { $0.name.lowercased() })
        if !existing.contains(name.lowercased()) { return name }
        let ext = (name as NSString).pathExtension
        let base = ext.isEmpty ? name : (name as NSString).deletingPathExtension
        for i in 2...999 {
            let suffix = " \(i)" + (ext.isEmpty ? "" : ".\(ext)")
            let n = String(base.prefix(31 - suffix.count)) + suffix
            if !existing.contains(n.lowercased()) { return n }
        }
        throw HFSError(message: "Too many files called \(name).")
    }

    // Copy a host file or folder into a folder on the disk
    func copyIn(_ url: URL, to dir: [Data]) throws {
        try writable()
        var isDir: ObjCBool = false
        FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir)
        let name = try uniqueName(hfsName(fromHost: url.lastPathComponent), in: dir)
        if isDir.boolValue {
            lock.lock()
            let r = runTool("hmkdir", [hpath(dir + [macRoman(name)])], home: home)
            lock.unlock()
            try check(r)
            let kids = try FileManager.default.contentsOfDirectory(at: url, includingPropertiesForKeys: nil,
                                                                   options: [.skipsHiddenFiles])
            for k in kids { try copyIn(k, to: dir + [macRoman(name)]) }
        } else {
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
            if size > freeBytes {
                throw HFSError(message: "There isn\u{2019}t enough room on the disk for \(url.lastPathComponent).")
            }
            let mb = try macBinaryEncode(fileAt: url, macName: name)
            let tmp = (home as NSString).appendingPathComponent("in-\(UUID().uuidString).bin")
            try mb.write(to: URL(fileURLWithPath: tmp))
            defer { try? FileManager.default.removeItem(atPath: tmp) }
            lock.lock()
            let r = runTool("hcopy", [Data("-m".utf8), Data(tmp.utf8), hpath(dir, trailingColon: true, literal: true)], home: home)
            lock.unlock()
            try check(r)
        }
        try? refreshInfo()
    }

    // Copy an item on the disk to exactly this host path
    func copyOut(_ entry: HFSEntry, in dir: [Data], to dest: URL) throws {
        let path = dir + [entry.rawName]
        if entry.isFolder {
            try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
            for e in try list(path) {
                try copyOut(e, in: path, to: dest.appendingPathComponent(hostName(fromHFS: e.name)))
            }
        } else {
            let tmp = (home as NSString).appendingPathComponent("out-\(UUID().uuidString).bin")
            defer { try? FileManager.default.removeItem(atPath: tmp) }
            lock.lock()
            let r = runTool("hcopy", [Data("-m".utf8), hpath(path), Data(tmp.utf8)], home: home)
            lock.unlock()
            try check(r)
            try macBinaryDecode(try Data(contentsOf: URL(fileURLWithPath: tmp)), to: dest)
        }
    }

    func makeFolder(_ name: String, in dir: [Data]) throws {
        try writable()
        lock.lock(); defer { lock.unlock() }
        try check(runTool("hmkdir", [hpath(dir + [macRoman(hfsName(fromHost: name))])], home: home))
    }

    func rename(_ entry: HFSEntry, in dir: [Data], to newName: String) throws {
        try writable()
        lock.lock(); defer { lock.unlock() }
        try check(runTool("hrename", [hpath(dir + [entry.rawName]), hpath(dir + [macRoman(hfsName(fromHost: newName))], literal: true)],
                          home: home))
    }

    func delete(_ entry: HFSEntry, in dir: [Data]) throws {
        try writable()
        let path = dir + [entry.rawName]
        if entry.isFolder {
            for e in try list(path) { try delete(e, in: path) }
            lock.lock(); defer { lock.unlock() }
            try check(runTool("hrmdir", [hpath(path)], home: home))
        } else {
            lock.lock(); defer { lock.unlock() }
            try check(runTool("hdel", [hpath(path)], home: home))
        }
        try? refreshInfo()
    }

    // A new, empty HFS disk image
    static func createImage(at path: String, name: String, bytes: Int64) throws {
        let fm = FileManager.default
        if fm.fileExists(atPath: path) { try fm.removeItem(atPath: path) }
        guard fm.createFile(atPath: path, contents: nil),
              let h = FileHandle(forWritingAtPath: path) else {
            throw HFSError(message: "Could not create \(path).")
        }
        try h.truncate(atOffset: UInt64(bytes))   // Sparse: takes no space until used
        try h.close()
        let home = (NSTemporaryDirectory() as NSString).appendingPathComponent("beigebox-hfs-\(UUID().uuidString)")
        try fm.createDirectory(atPath: home, withIntermediateDirectories: true)
        defer { try? fm.removeItem(atPath: home) }
        let r = runTool("hformat", [Data("-l".utf8), macRoman(String(hfsName(fromHost: name).prefix(27))), Data(path.utf8)],
                        home: home)
        _ = runTool("humount", [], home: home)
        if r.status != 0 {
            try? fm.removeItem(atPath: path)
            throw HFSError(message: r.err.isEmpty ? "Could not format the disk." : r.err)
        }
    }
}
