// Beige Box Launcher: snapshots of a machine, to go back to later.
//
// A snapshot is a folder in the machine's own, Snapshots/<number>, with copies of
// its settings, its PRAM and the disks it can change. On an APFS disk a copy takes
// no time and no space until the original changes. Info.json says what's what.

import Foundation

struct Snapshot {
    struct SavedDisk: Codable {
        var path: String            // Where the disk image was, and goes back to
        var file: String            // Its copy in the snapshot's folder
    }
    struct Info: Codable {
        var name: String
        var date: Date
        var disks: [SavedDisk]
    }

    let folder: String
    var info: Info

    private static let infoFile = "Info.json"
    private static let memories = ["xpram", "nvram"]        // PRAM, of a 68K Mac and of a Power Mac
    private func file(_ name: String) -> String { (folder as NSString).appendingPathComponent(name) }

    static func folder(of m: Machine) -> String { (m.folder as NSString).appendingPathComponent("Snapshots") }

    // Oldest first
    static func all(of m: Machine) -> [Snapshot] {
        let top = folder(of: m) as NSString
        let names = (try? FileManager.default.contentsOfDirectory(atPath: top as String)) ?? []
        return names.filter { !$0.hasPrefix(".") }.compactMap { n -> Snapshot? in
            let f = top.appendingPathComponent(n)
            guard let d = FileManager.default.contents(atPath: (f as NSString).appendingPathComponent(infoFile)),
                  let i = try? JSONDecoder().decode(Info.self, from: d) else { return nil }
            return Snapshot(folder: f, info: i)
        }.sorted { $0.info.date < $1.info.date }
    }

    // The disk images a machine can change. Read-only ones and real drives aren't saved.
    static func disks(of m: Machine) -> [String] {
        var out: [String] = []
        for d in m.prefs.values("disk") where !d.hasPrefix("*") {
            let path = (d as NSString).resolvingSymlinksInPath
            var s = stat()
            if stat(path, &s) == 0, s.st_mode & S_IFMT != S_IFREG { continue }
            if !out.contains(path) { out.append(path) }
        }
        return out
    }

    // Other machines that use any of these disks
    static func others(than m: Machine, using disks: [String]) -> [Machine] {
        Machine.all().filter { $0.name != m.name && !Set(Snapshot.disks(of: $0)).isDisjoint(with: disks) }
    }

    // MARK: Taking one

    static func take(of m: Machine, named name: String) throws -> Snapshot {
        try checkNotRunning(m)
        let paths = disks(of: m)
        if let gone = paths.first(where: { !FileManager.default.fileExists(atPath: $0) }) {
            throw HFSError(message: "The disk \u{201C}\((gone as NSString).lastPathComponent)\u{201D} can\u{2019}t be found. "
                + "Remove it in \(m.name)\u{2019}s settings, or put it back.")
        }
        return try withLocks(on: paths) {
            let fm = FileManager.default
            let top = folder(of: m) as NSString
            try fm.createDirectory(atPath: top as String, withIntermediateDirectories: true)
            try checkSpace(for: paths, in: top as String)

            // Put it together out of sight, so that there's never half a snapshot
            let work = top.appendingPathComponent(".new-\(UUID().uuidString)")
            try fm.createDirectory(atPath: work, withIntermediateDirectories: false)
            do {
                var saved: [SavedDisk] = []
                for (i, p) in paths.enumerated() {
                    let file = "\(i + 1) \((p as NSString).lastPathComponent)"
                    try fm.copyItem(atPath: p, toPath: (work as NSString).appendingPathComponent(file))
                    saved.append(SavedDisk(path: p, file: file))
                }
                for f in ["prefs"] + Snapshot.memories {
                    let from = (m.folder as NSString).appendingPathComponent(f)
                    if fm.fileExists(atPath: from) {
                        try fm.copyItem(atPath: from, toPath: (work as NSString).appendingPathComponent(f))
                    }
                }
                var s = Snapshot(folder: work, info: Info(name: name, date: Date(), disks: saved))
                try s.saveInfo()
                var n = 1
                while fm.fileExists(atPath: top.appendingPathComponent("\(n)")) { n += 1 }
                try fm.moveItem(atPath: work, toPath: top.appendingPathComponent("\(n)"))
                s = Snapshot(folder: top.appendingPathComponent("\(n)"), info: s.info)
                return s
            } catch {
                try? fm.removeItem(atPath: work)
                throw error
            }
        }
    }

    // MARK: Going back

    // The disks, settings and PRAM as they were. Either all of it happens or nothing.
    func restore(to m: Machine) throws {
        try Snapshot.checkNotRunning(m)
        let fm = FileManager.default
        for d in info.disks {
            let name = (d.path as NSString).lastPathComponent
            guard fm.fileExists(atPath: file(d.file)) else {
                throw HFSError(message: "This snapshot\u{2019}s copy of \u{201C}\(name)\u{201D} is missing.")
            }
            let parent = (d.path as NSString).deletingLastPathComponent
            guard fm.fileExists(atPath: parent) else {
                throw HFSError(message: "\u{201C}\(name)\u{201D} goes in the folder \(parent), which can\u{2019}t be found.")
            }
        }
        // Settings are kept under the machine's present name
        var prefs = PrefsFile(path: file("prefs"))
        guard !prefs.lines.isEmpty else { throw HFSError(message: "This snapshot\u{2019}s settings are missing.") }
        prefs.set([("title", [m.name])])

        try Snapshot.withLocks(on: info.disks.map { $0.path }.filter { fm.fileExists(atPath: $0) }) {
            let id = UUID().uuidString
            var swaps: [(new: String, place: String, old: String)] = []
            var done = 0
            func prepare(_ place: String, _ make: (String) throws -> Void) throws {
                let p = place as NSString
                let hidden = (p.deletingLastPathComponent as NSString).appendingPathComponent(".\(p.lastPathComponent).\(id)")
                swaps.append((hidden + ".new", place, hidden + ".old"))
                try make(hidden + ".new")
            }
            do {
                // First copies of everything, next to where they go
                for d in info.disks {
                    try Snapshot.checkSpace(for: [file(d.file)], in: (d.path as NSString).deletingLastPathComponent)
                    try prepare(d.path) { try fm.copyItem(atPath: file(d.file), toPath: $0) }
                }
                try prepare(m.prefsPath) { try prefs.write(to: $0) }
                for f in Snapshot.memories where fm.fileExists(atPath: file(f)) {
                    try prepare((m.folder as NSString).appendingPathComponent(f)) {
                        try fm.copyItem(atPath: file(f), toPath: $0)
                    }
                }
                // Then change places
                for s in swaps {
                    if fm.fileExists(atPath: s.place) { try fm.moveItem(atPath: s.place, toPath: s.old) }
                    done += 1
                    try fm.moveItem(atPath: s.new, toPath: s.place)
                }
            } catch {
                for s in swaps.prefix(done).reversed() where fm.fileExists(atPath: s.old) {
                    try? fm.removeItem(atPath: s.place)
                    try? fm.moveItem(atPath: s.old, toPath: s.place)
                }
                for s in swaps { try? fm.removeItem(atPath: s.new) }
                throw error
            }
            for s in swaps { try? fm.removeItem(atPath: s.old) }
        }
    }

    // MARK: The rest

    mutating func rename(to name: String) throws {
        let before = info.name
        info.name = name
        do { try saveInfo() } catch { info.name = before; throw error }
    }

    func delete() throws { try FileManager.default.removeItem(atPath: folder) }

    private func saveInfo() throws {
        try JSONEncoder().encode(info).write(to: URL(fileURLWithPath: file(Snapshot.infoFile)), options: .atomic)
    }

    // What deleting it would free: the parts of its copies that nothing else shares
    var space: Int64 {
        let shares = Snapshot.clones(folder)
        return info.disks.reduce(0) { sum, d in
            var s = stat()
            if !shares { return sum + (stat(file(d.file), &s) == 0 ? Int64(s.st_blocks) * 512 : 0) }
            var list = attrlist()
            list.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
            list.forkattr = attrgroup_t(bitPattern: ATTR_CMNEXT_PRIVATESIZE)
            var out = [UInt8](repeating: 0, count: 64)
            guard getattrlist(file(d.file), &list, &out, out.count, UInt32(FSOPT_ATTR_CMN_EXTENDED)) == 0 else { return sum }
            return sum + out.withUnsafeBytes { $0.loadUnaligned(fromByteOffset: 4, as: Int64.self) }
        }
    }

    private static func checkNotRunning(_ m: Machine) throws {
        if Machine.runningProcesses()[m.prefsPath] != nil {
            throw HFSError(message: "\(m.name) is running. Shut it down first.")
        }
    }

    // A running Beige Box holds a lock on its disks. Holding them ourselves also keeps
    // one from starting halfway.
    private static func withLocks<T>(on paths: [String], _ work: () throws -> T) throws -> T {
        var held: [Int32] = []
        defer { for fd in held { close(fd) } }
        for p in paths {
            let fd = open(p, O_RDONLY | O_NONBLOCK | O_EXLOCK)
            if fd >= 0 { held.append(fd); continue }
            if errno == ENOTSUP || errno == EOPNOTSUPP { continue }     // Not every file system has locks
            let name = (p as NSString).lastPathComponent
            throw HFSError(message: errno == EWOULDBLOCK
                ? "\u{201C}\(name)\u{201D} is in use. Shut down the Mac that\u{2019}s using it first."
                : "\u{201C}\(name)\u{201D} can\u{2019}t be opened: \(String(cString: strerror(errno))).")
        }
        return try work()
    }

    // Can this drive make instant copies?
    private static func clones(_ folder: String) -> Bool {
        (try? URL(fileURLWithPath: folder).resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning ?? false
    }

    // Only copies that aren't instant need room
    private static func checkSpace(for files: [String], in folder: String) throws {
        var to = stat()
        guard stat(folder, &to) == 0 else { return }
        let dest = URL(fileURLWithPath: folder)
        let clones = clones(folder)
        var need: Int64 = 0
        for f in files {
            var s = stat()
            if stat(f, &s) == 0, !clones || s.st_dev != to.st_dev { need += Int64(s.st_blocks) * 512 }
        }
        // The first counts what macOS can clear away, but is only there for APFS
        let v = try? dest.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey, .volumeAvailableCapacityKey])
        let free = max(v?.volumeAvailableCapacityForImportantUsage ?? 0, Int64(v?.volumeAvailableCapacity ?? 0))
        guard need > 0, v != nil else { return }
        if need > free {
            let f = ByteCountFormatter()
            throw HFSError(message: "This needs \(f.string(fromByteCount: need)), and only \(f.string(fromByteCount: free)) is free.")
        }
    }
}
