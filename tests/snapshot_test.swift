// Tests for the launcher's snapshots, on made-up machines in a temporary folder (see snapshot_test.sh)

import Foundation

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok    \(what)" : "FAIL  \(what)")
    if !ok { failures += 1 }
}
func fails(_ what: String, _ job: () throws -> Void) {
    do { try job(); check(false, what) } catch { check(true, "\(what): \(error.localizedDescription)") }
}

@main struct SnapshotTest {
    static func main() throws {
        setvbuf(stdout, nil, _IONBF, 0)
        let fm = FileManager.default
        let home = ProcessInfo.processInfo.environment["TEST_HOME"]!
        func real(_ p: String) -> String { String(cString: realpath(p, nil)) }
        guard real(NSHomeDirectory()) == real(home) else { fatalError("would use the real machines in \(NSHomeDirectory())") }
        let disks = home + "/My Disks"
        try fm.createDirectory(atPath: disks, withIntermediateDirectories: true)
        func put(_ s: String, _ p: String) { try! s.write(toFile: p, atomically: false, encoding: .utf8) }
        func get(_ p: String) -> String { (try? String(contentsOfFile: p, encoding: .utf8)) ?? "(none)" }
        func machine(_ name: String, _ lines: [String]) -> Machine {
            let m = Machine(name: name)
            try! PrefsFile(text: (["title \(name)"] + lines).joined(separator: "\n")).write(to: m.prefsPath)
            return m
        }
        let hd = disks + "/Café HD.dsk", data = disks + "/Data.dsk", cd = disks + "/CD.iso", link = disks + "/Link.dsk"
        put("hd 1", hd); put("data 1", data); put("cd", cd)
        try fm.createSymbolicLink(atPath: link, withDestinationPath: data)
        let a = machine("One", ["disk \(hd)", "disk \(link)", "disk *\(cd)", "disk /dev/null", "ramsize 1"])
        let b = machine("Two", ["disk \(data)"])
        let c = machine("Three", ["disk *\(cd)"])
        let xpram = a.folder + "/xpram"
        put("pram 1", xpram)
        func hidden() -> [String] {
            [disks, a.folder, Snapshot.folder(of: a)].flatMap { (try? fm.contentsOfDirectory(atPath: $0)) ?? [] }.filter { $0.hasPrefix(".") }
        }

        check(Snapshot.disks(of: a) == [hd, data].map { ($0 as NSString).resolvingSymlinksInPath }, "only writable disk images, links followed")
        check(Snapshot.others(than: a, using: Snapshot.disks(of: a)).map { $0.name } == ["Two"], "finds the Mac that shares a disk")
        check(Snapshot.others(than: c, using: Snapshot.disks(of: c)).isEmpty, "a shared read-only disk doesn't count")

        var s = try Snapshot.take(of: a, named: "First")
        put("hd 2", hd); put("data 2", data); put("pram 2", xpram)
        var p = a.prefs; p.set([("ramsize", ["2"])]); try p.write(to: a.prefsPath)
        let s2 = try Snapshot.take(of: a, named: "Second")
        check(Snapshot.all(of: a).map { $0.info.name } == ["First", "Second"], "lists them in order")

        try s.restore(to: a)
        check(get(hd) == "hd 1" && get(data) == "data 1", "disks go back")
        check(get(xpram) == "pram 1" && a.prefs.value("ramsize") == "1", "PRAM and settings go back")
        check((try? fm.destinationOfSymbolicLink(atPath: link)) == data, "a link stays a link")
        put("hd 3", hd)
        try s.restore(to: a)
        check(get(hd) == "hd 1", "a snapshot can be used again")
        try s2.restore(to: a)
        check(get(hd) == "hd 2" && a.prefs.value("ramsize") == "2", "and forward again")
        try fm.removeItem(atPath: hd)
        try s.restore(to: a)
        check(get(hd) == "hd 1", "brings back a deleted disk")

        let renamed = Machine(name: "One, renamed")
        try fm.moveItem(atPath: a.folder, toPath: renamed.folder)
        try Snapshot.all(of: renamed)[0].restore(to: renamed)
        check(renamed.prefs.value("title") == "One, renamed", "a renamed Mac keeps its name")
        try fm.moveItem(atPath: renamed.folder, toPath: a.folder)

        // In use: a running Beige Box holds a lock like this
        put("hd now", hd); put("data now", data)
        let fd = open(data, O_RDWR | O_EXLOCK | O_NONBLOCK)
        fails("won't go back with a disk in use") { try s.restore(to: a) }
        fails("won't take one with a disk in use") { _ = try Snapshot.take(of: a, named: "No") }
        close(fd)
        check(get(hd) == "hd now" && get(data) == "data now", "and leaves the disks alone")

        // Fails halfway: nothing may change
        let fakeXPRAM = s.folder + "/xpram"
        chmod(a.folder, 0o555)
        fails("fails when settings can't be written") { try s.restore(to: a) }
        chmod(a.folder, 0o755)
        check(get(hd) == "hd now" && get(data) == "data now" && a.prefs.value("ramsize") == "1", "nothing changed")
        check(fm.fileExists(atPath: fakeXPRAM), "the snapshot is still whole")
        try fm.removeItem(atPath: s2.folder + "/" + s2.info.disks[1].file)
        fails("notices a missing copy") { try s2.restore(to: a) }
        check(get(hd) == "hd now", "nothing changed")
        // The second disk can't be replaced: the first has already changed places
        chflags(data, UInt32(UF_IMMUTABLE))
        fails("fails at the second disk") { try s.restore(to: a) }
        chflags(data, 0)
        check(get(hd) == "hd now" && get(data) == "data now", "the first disk is put back")
        check(hidden().isEmpty, "no leftovers \(hidden())")

        try s.rename(to: "Better name")
        check(Snapshot.all(of: a)[0].info.name == "Better name", "renames")
        try s.delete()
        check(Snapshot.all(of: a).map { $0.info.name } == ["Second"], "deletes")
        let s3 = try Snapshot.take(of: a, named: "Third")
        check(Snapshot.all(of: a).map { $0.info.name } == ["Second", "Third"] && get(s3.folder + "/" + s3.info.disks[0].file) == "hd now",
              "a freed number is used again, still in order")
        try fm.removeItem(atPath: data)
        fails("won't take one with a disk missing") { _ = try Snapshot.take(of: b, named: "No") }

        // Instant and free on APFS; elsewhere it's all copied
        let clones = (try? URL(fileURLWithPath: disks).resourceValues(forKeys: [.volumeSupportsFileCloningKey]))?.volumeSupportsFileCloning ?? false
        let big = disks + "/Big.dsk"
        var block = Data(count: 1 << 20); block.withUnsafeMutableBytes { arc4random_buf($0.baseAddress!, $0.count) }
        fm.createFile(atPath: big, contents: nil)
        let h = FileHandle(forWritingAtPath: big)!
        for _ in 0..<64 { h.write(block) }
        h.synchronizeFile()
        let d = machine("Big", ["disk \(big)"])
        let start = Date(), sb = try Snapshot.take(of: d, named: "Big")
        if !clones { check(sb.space == 64 << 20, "a full copy says how big it is") } else {
        check(Date().timeIntervalSince(start) < 1 && sb.space < 1 << 20, "a 64 MB disk takes no time or space (\(sb.space) bytes)")
        h.seek(toFileOffset: 0)
        for _ in 0..<16 { h.write(block) }
        h.synchronizeFile()
        check(abs(sb.space - 16 << 20) < 1 << 20, "then only what changed (\(sb.space >> 20) MB)")
        }

        print(failures == 0 ? "All passed" : "\(failures) FAILED")
        exit(failures == 0 ? 0 : 1)
    }
}
