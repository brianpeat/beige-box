// Beige Box Launcher: machines, prefs files and app paths.
//
// Each machine is a folder in ~/Library/Application Support/Beige Box/Machines,
// named after the machine, holding a prefs file called "prefs". Its ROM decides
// which emulator runs it: Basilisk II for a 68K Mac, SheepShaver for a Power Mac.

import AppKit

// MARK: - Prefs file model

struct PrefsFile {
    var lines: [(key: String, value: String)] = []   // key "" = comment or blank line (value holds it)

    init(path: String) {
        // Latin-1 can read anything: an odd file mustn't look empty, or saving would empty it
        self.init(text: (try? String(contentsOfFile: path, encoding: .utf8))
            ?? (try? String(contentsOfFile: path, encoding: .isoLatin1)) ?? "")
    }

    init(text: String) {
        for raw in text.components(separatedBy: "\n") {
            let line = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\r"))
            if line.isEmpty || line.hasPrefix("#") {
                lines.append(("", line))
                continue
            }
            if let sp = line.firstIndex(of: " ") {
                lines.append((String(line[..<sp]), String(line[line.index(after: sp)...])))
            } else {
                lines.append((line, ""))
            }
        }
        while let last = lines.last, last.key.isEmpty, last.value.isEmpty { lines.removeLast() }
    }

    func value(_ key: String) -> String? { lines.first { $0.key == key }?.value }
    func values(_ key: String) -> [String] { lines.filter { $0.key == key }.map { $0.value } }

    // Replace every line for these keys with the new values, keeping the rest in order.
    mutating func set(_ managed: [(String, [String])]) {
        let keys = Set(managed.map { $0.0 })
        let kept = lines.filter { !keys.contains($0.key) }
        var out: [(key: String, value: String)] = []
        for (k, vs) in managed { for v in vs { out.append((k, v)) } }
        lines = out + kept
    }

    func write(to path: String) throws {
        // Each setting is one line
        if let bad = lines.first(where: { $0.value.contains(where: { $0.isNewline }) }) {
            throw HFSError(message: "\u{201C}\(bad.value)\u{201D} has a line break in its name. Rename it first.")
        }
        let text = lines.map { $0.key.isEmpty ? $0.value : ($0.value.isEmpty ? $0.key : "\($0.key) \($0.value)") }
            .joined(separator: "\n") + "\n"
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent,
                                                withIntermediateDirectories: true)
        try text.write(toFile: path, atomically: true, encoding: .utf8)
    }
}

struct Disk { var path: String; var readOnly: Bool }

// MARK: - Paths

enum Paths {
    static let support = supportFolder()

    // Beige Box was called Midi Mac until December 2026. The first time it runs, take
    // over the old folder (machines, PRAM, settings) and the saved window positions.
    private static func supportFolder() -> String {
        let fm = FileManager.default
        let base = (NSHomeDirectory() as NSString).appendingPathComponent("Library/Application Support") as NSString
        let new = base.appendingPathComponent("Beige Box"), old = base.appendingPathComponent("Midi Mac")
        guard !fm.fileExists(atPath: new), fm.fileExists(atPath: old) else { return new }
        // Not under a running machine, which still saves to the old folder; next time
        if Machine.runningProcesses().keys.contains(where: { $0.hasPrefix(old + "/") }) { return old }
        guard (try? fm.moveItem(atPath: old, toPath: new)) != nil else { return old }

        let machines = new + "/Machines"
        let prefs = ((try? fm.contentsOfDirectory(atPath: machines)) ?? []).map { "\(machines)/\($0)/prefs" } + [new + "/prefs"]
        for p in prefs {
            guard let s = try? String(contentsOfFile: p, encoding: .utf8), s.contains(old + "/") else { continue }
            try? s.replacingOccurrences(of: old + "/", with: new + "/").write(toFile: p, atomically: true, encoding: .utf8)
        }
        let defaults = UserDefaults.standard
        for suffix in ["", ".launcher"] {
            let from = "io.github.brianpeat.midimac" + suffix, to = "io.github.brianpeat.beigebox" + suffix
            guard let d = defaults.persistentDomain(forName: from) else { continue }
            var out = defaults.persistentDomain(forName: to) ?? [:]
            for (k, v) in d {
                let key = k.replacingOccurrences(of: old + "/", with: new + "/")
                    .replacingOccurrences(of: "Midi Mac Launcher", with: "Beige Box Launcher")
                if out[key] == nil { out[key] = v }
            }
            defaults.setPersistentDomain(out, forName: to)
        }
        return new
    }

    static let machines = (support as NSString).appendingPathComponent("Machines")
    static let disks = (support as NSString).appendingPathComponent("Disks")       // Hard disks the setup assistant makes
    static let oldPrefs = (support as NSString).appendingPathComponent("prefs")
    static let launcherSettings = (support as NSString).appendingPathComponent("Launcher.json")

    // This app lives in Beige Box.app/Contents/Resources
    static var beigeBoxApp: String? {
        let p = ((((Bundle.main.bundlePath as NSString).deletingLastPathComponent as NSString)
            .deletingLastPathComponent as NSString).deletingLastPathComponent)
        return p.hasSuffix(".app") ? p : nil
    }

    static var prefsTemplate: String? {
        guard let app = beigeBoxApp else { return nil }
        return (app as NSString).appendingPathComponent("Contents/Resources/prefs.template")
    }

    static func tool(_ name: String) -> String {
        let bundled = (Bundle.main.resourcePath! as NSString).appendingPathComponent("hfsutils/\(name)")
        if FileManager.default.isExecutableFile(atPath: bundled) { return bundled }
        for dir in ["/opt/homebrew/bin", "/usr/local/bin"] {
            let p = (dir as NSString).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: p) { return p }
        }
        return bundled
    }
}

// MARK: - Launcher settings

struct LauncherSettings: Codable {
    var autoStart: String? = nil   // Machine to start when Beige Box opens; nil shows the launcher

    static func load() -> LauncherSettings {
        guard let d = FileManager.default.contents(atPath: Paths.launcherSettings),
              let s = try? JSONDecoder().decode(LauncherSettings.self, from: d) else { return LauncherSettings() }
        return s
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) {
            try? FileManager.default.createDirectory(atPath: Paths.support, withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: Paths.launcherSettings, contents: d)
        }
    }
}

// MARK: - Machines

struct Machine {
    let name: String
    var folder: String { (Paths.machines as NSString).appendingPathComponent(name) }
    var prefsPath: String { (folder as NSString).appendingPathComponent("prefs") }
    var prefs: PrefsFile { PrefsFile(path: prefsPath) }
    var isPowerPC: Bool { ROMInfo.isPowerPC(prefs.value("rom") ?? "") }

    static func all() -> [Machine] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: Paths.machines)) ?? []
        return names.filter { n in
            !n.hasPrefix(".") && FileManager.default.fileExists(atPath: (Paths.machines as NSString)
                .appendingPathComponent("\(n)/prefs"))
        }.sorted { $0.localizedStandardCompare($1) == .orderedAscending }.map { Machine(name: $0) }
    }

    static func uniqueName(_ base: String) -> String {
        var name = base
        var i = 2
        while FileManager.default.fileExists(atPath: (Paths.machines as NSString).appendingPathComponent(name)) {
            name = "\(base) \(i)"
            i += 1
        }
        return name
    }

    // Folder names can't hold "/" or start with "."
    static func cleanName(_ s: String) -> String {
        var n = s.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "/", with: "-")
        while n.hasPrefix(".") { n.removeFirst() }
        return n.isEmpty ? "Mac" : String(n.prefix(60))
    }

    // A new machine from the app's prefs template, with the ROM of another machine if there is one
    static func create(named base: String, like other: Machine? = nil) throws -> Machine {
        let m = Machine(name: uniqueName(cleanName(base)))
        var text = "rom \nramsize 14680064\nmodelid 14\ncpu 4\nfpu true\nscreen win/1024/768\n"
            + "displaycolordepth 8\nseriala midi\nserialb midi\nnocdrom true\nether slirp\nwebproxy true\n"
            + "scale_nearest true\nscale_integer true\n"
        if let t = Paths.prefsTemplate, let s = try? String(contentsOfFile: t, encoding: .utf8) {
            text = s.replacingOccurrences(of: "@SUPPORT@", with: Paths.support)
        }
        var prefs = PrefsFile(text: text)
        prefs.set([("title", [m.name])])
        if (prefs.value("rom") ?? "").isEmpty,
           let rom = ([other].compactMap { $0 } + all()).compactMap({ $0.prefs.value("rom") }).first(where: { !$0.isEmpty }) {
            prefs.set([("rom", [rom])])
        }
        try prefs.write(to: m.prefsPath)
        return m
    }

    // Before machines existed there was one prefs file; make it the first machine
    static func migrateOldPrefs() {
        let fm = FileManager.default
        guard all().isEmpty, fm.fileExists(atPath: Paths.oldPrefs) else { return }
        var prefs = PrefsFile(path: Paths.oldPrefs)
        var base = "My Mac"
        if let first = prefs.values("disk").first {
            let file = ((first.hasPrefix("*") ? String(first.dropFirst()) : first) as NSString).lastPathComponent
            base = (file as NSString).deletingPathExtension
        }
        let m = Machine(name: uniqueName(cleanName(base)))
        prefs.set([("title", [m.name])])
        do {
            try prefs.write(to: m.prefsPath)
            // Its PRAM (startup disk, sound and other control panel settings) comes along
            let oldPRAM = (NSHomeDirectory() as NSString).appendingPathComponent(".basilisk_ii_xpram")
            try? fm.copyItem(atPath: oldPRAM, toPath: (m.folder as NSString).appendingPathComponent("xpram"))
            try fm.moveItem(atPath: Paths.oldPrefs, toPath: Paths.oldPrefs + " (before machines)")
        } catch {}
    }

    // Is a Beige Box emulator running with this prefs file? Returns its process id.
    static func runningProcesses() -> [String: pid_t] {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/ps")
        p.arguments = ["-axww", "-o", "pid=,args="]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = FileHandle.nullDevice
        p.environment = ["LC_ALL": "en_US.UTF-8"]        // Or it garbles names like Café
        guard (try? p.run()) != nil else { return [:] }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        var out: [String: pid_t] = [:]
        for line in String(decoding: data, as: UTF8.self).split(separator: "\n") {
            let s = line.trimmingCharacters(in: .whitespaces)
            guard ["BasiliskII", "SheepShaver"].contains(where: { s.contains("/Contents/MacOS/\($0) --config ") }),
                  let sp = s.firstIndex(of: " "), let pid = pid_t(s[..<sp]),
                  let r = s.range(of: "--config ") else { continue }
            var path = String(s[r.upperBound...])
            if let more = path.range(of: "/prefs --") { path = String(path[..<more.lowerBound]) + "/prefs" }
            out[path] = pid
        }
        return out
    }

    // Wait for this machine's emulator to quit. If it doesn't, or right away with now, kill it
    static func waitForQuit(_ pid: pid_t, prefs: String, now: Bool = false) {
        let limit = Date().addingTimeInterval(now ? 0 : 4)
        while kill(pid, 0) == 0, Date() < limit { usleep(100_000) }
        guard kill(pid, 0) == 0, runningProcesses()[prefs] == pid else { return }     // Not some other program
        kill(pid, SIGKILL)
        for _ in 0..<30 where kill(pid, 0) == 0 { usleep(100_000) }
    }

    // Start this machine in a new Beige Box process
    // and mount a disk image in it once it's up
    func start(mounting image: String? = nil, completion: ((Error?) -> Void)? = nil) {
        guard let app = Paths.beigeBoxApp else { completion?(nil); return }
        let config = NSWorkspace.OpenConfiguration()
        config.createsNewApplicationInstance = true
        config.arguments = ["--machine", folder]
        if let i = image { config.environment = ["BEIGEBOX_MOUNT": i] }
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: app), configuration: config) { _, error in
            DispatchQueue.main.async { completion?(error) }
        }
    }
}
