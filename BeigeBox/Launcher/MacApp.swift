// A Mac app for a program on the old Mac's disk: it has the program's icon and can be kept
// in the Dock. Opening it starts the machine if needed, and opens the program there.

import AppKit
import ImageIO

// MARK: - Icons

// The resources of a classic Mac file, by type and ID
struct Resources {
    private let data: Data
    private var places: [String: [Int: (Int, Int)]] = [:]     // Type -> ID -> offset, length

    init?(_ d: Data) {
        data = Data(d)
        func u16(_ p: Int) -> Int? { p >= 0 && p + 2 <= d.count ? Int(d[d.startIndex + p]) << 8 | Int(d[d.startIndex + p + 1]) : nil }
        func u32(_ p: Int) -> Int? { u16(p).flatMap { h in u16(p + 2).map { h << 16 | $0 } } }
        guard let start = u32(0), let map = u32(4), let typeOffset = u16(map + 24), let n = u16(map + typeOffset) else { return nil }
        let types = map + typeOffset
        for i in 0..<((n + 1) & 0xffff) {
            let p = types + 2 + i * 8
            guard let hi = u16(p), let lo = u16(p + 2), let count = u16(p + 4), let list = u16(p + 6) else { return nil }
            let name = String(data: Data([UInt8(hi >> 8), UInt8(hi & 255), UInt8(lo >> 8), UInt8(lo & 255)]), encoding: .macOSRoman) ?? ""
            for j in 0...count {
                let q = types + list + j * 12
                guard let id = u16(q), let at = u32(q + 4) else { return nil }
                let place = start + (at & 0xffffff)
                guard let length = u32(place), place + 4 + length <= d.count else { continue }
                places[name, default: [:]][Int(Int16(truncatingIfNeeded: id))] = (place + 4, length)
            }
        }
    }

    subscript(type: String, id: Int) -> Data? {
        places[type]?[id].map { data.subdata(in: $0.0..<($0.0 + $0.1)) }
    }
    func ids(_ type: String) -> [Int] { (places[type]?.keys).map { $0.sorted() } ?? [] }
}

// The system's 256 colors: a cube without black, then ramps of red, green, blue and gray
private let macColors: [(UInt8, UInt8, UInt8)] = {
    var c: [(UInt8, UInt8, UInt8)] = []
    let steps: [UInt8] = [255, 204, 153, 102, 51, 0]
    for r in steps { for g in steps { for b in steps { c.append((r, g, b)) } } }
    c.removeLast()
    let ramp: [UInt8] = [238, 221, 187, 170, 136, 119, 85, 68, 34, 17]
    for v in ramp { c.append((v, 0, 0)) }
    for v in ramp { c.append((0, v, 0)) }
    for v in ramp { c.append((0, 0, v)) }
    for v in ramp { c.append((v, v, v)) }
    c.append((0, 0, 0))
    return c
}()

private let mac16Colors: [(UInt8, UInt8, UInt8)] = [
    (255, 255, 255), (252, 243, 5), (255, 100, 2), (221, 8, 6), (242, 8, 132), (70, 0, 165), (0, 0, 212), (2, 171, 234),
    (31, 183, 20), (0, 100, 17), (86, 44, 5), (144, 113, 58), (192, 192, 192), (128, 128, 128), (64, 64, 64), (0, 0, 0)]

// The program's own 32 x 32 icon: from its bundle, or whichever there is
func classicIcon(_ r: Resources) -> CGImage? {
    var candidates: [Int] = [-16455]                             // A custom icon
    for b in r.ids("BNDL") {
        guard let d = r["BNDL", b], d.count >= 8 else { continue }
        let u = { (p: Int) -> Int in p + 2 <= d.count ? Int(d[p]) << 8 | Int(d[p + 1]) : 0 }
        var icons: [Int: Int] = [:], files: [Int] = []           // Local ID -> resource ID
        var p = 8
        for _ in 0...u(6) where p + 6 <= d.count {
            let type = String(decoding: d[p..<(p + 4)], as: UTF8.self), n = u(p + 4)
            p += 6
            for _ in 0...n where p + 4 <= d.count {
                let id = Int(Int16(truncatingIfNeeded: u(p + 2)))
                if type == "ICN#" { icons[u(p)] = id }
                if type == "FREF" { files.append(id) }
                p += 4
            }
        }
        for f in files {
            if let x = r["FREF", f], x.count >= 6, x.prefix(4) == Data("APPL".utf8), let id = icons[Int(x[4]) << 8 | Int(x[5])] {
                candidates.append(id)
            }
        }
    }
    candidates += [128] + r.ids("ICN#")
    guard let id = candidates.first(where: { (r["ICN#", $0]?.count ?? 0) >= 256 }), let bw = r["ICN#", id] else { return nil }
    return iconImage(bw, r["icl4", id], r["icl8", id])
}

// Some programs, like Apple's own SimpleText, have their icons compressed. The old Finder keeps a
// copy of them in the disk's desktop database: a B-tree ("Desktop DB") with a key for each creator,
// file type and size of icon, and where its pixels are in "Desktop DF"
func desktopIcon(creator: String, db: Data, df: Data) -> CGImage? {
    let db = Data(db), df = Data(df)
    func u16(_ p: Int) -> Int { p + 2 <= db.count ? Int(db[p]) << 8 | Int(db[p + 1]) : 0 }
    func u32(_ p: Int) -> Int { u16(p) << 16 | u16(p + 2) }
    let size = u16(32), want = macRoman(creator) + Data("APPL".utf8)
    guard size >= 512, want.count == 8 else { return nil }
    var found: [Int: Data] = [:]                                 // 1 = ICN#, 2 = icl4, 3 = icl8
    var node = u32(24), left = db.count / size                   // The first of the leaves
    while node > 0, left > 0, (node + 1) * size <= db.count {
        let start = node * size
        for i in 0..<min(u16(start + 10), size / 2 - 8) {
            let record = u16(start + size - 2 * (i + 1)), key = start + record
            guard record + 22 <= size, db[key] == 11, db[key + 1] == 1, db.subdata(in: (key + 2)..<(key + 10)) == want else { continue }
            let at = u32(key + 16), length = u16(key + 20)
            if at + length <= df.count { found[Int(db[key + 10])] = df.subdata(in: at..<(at + length)) }
        }
        node = u32(start)
        left -= 1
    }
    guard let bw = found[1], bw.count >= 256 else { return nil }
    return iconImage(bw, found[2], found[3])
}

// From an ICN#, an icl4 and an icl8
private func iconImage(_ bw: Data, _ c4: Data?, _ c8: Data?) -> CGImage? {
    var pixels = [UInt8](repeating: 0, count: 32 * 32 * 4)
    for i in 0..<1024 {
        guard bw[128 + i / 8] >> (7 - i % 8) & 1 == 1 else { continue }     // The mask
        var c: (UInt8, UInt8, UInt8)
        if let c8 = c8, c8.count >= 1024 { c = macColors[Int(c8[i])] }
        else if let c4 = c4, c4.count >= 512 { c = mac16Colors[Int(c4[i / 2] >> (i % 2 == 0 ? 4 : 0) & 15)] }
        else { c = bw[i / 8] >> (7 - i % 8) & 1 == 1 ? (0, 0, 0) : (255, 255, 255) }
        pixels.replaceSubrange(i * 4..<(i * 4 + 4), with: [c.0, c.1, c.2, 255])
    }
    guard let provider = CGDataProvider(data: Data(pixels) as CFData) else { return nil }
    return CGImage(width: 32, height: 32, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 128,
                   space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                   provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent)
}

// The old icon, pixels and all, on a beige tile in the shape of today's icons
private func writeIcon(_ icon: CGImage?, to url: URL) throws {
    guard let dest = CGImageDestinationCreateWithURL(url as CFURL, "com.apple.icns" as CFString, 6, nil) else {
        throw HFSError(message: "Could not make the icon")
    }
    for size in [16, 32, 128, 256, 512, 1024] {
        let s = CGFloat(size)
        guard let c = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        else { throw HFSError(message: "Could not make the icon") }
        let tile = CGRect(x: 0, y: 0, width: s, height: s).insetBy(dx: s * 0.098, dy: s * 0.098)
        c.addPath(CGPath(roundedRect: tile, cornerWidth: tile.width * 0.225, cornerHeight: tile.width * 0.225, transform: nil))
        c.clip()
        let colors = [CGColor(srgbRed: 0.97, green: 0.95, blue: 0.90, alpha: 1), CGColor(srgbRed: 0.86, green: 0.82, blue: 0.73, alpha: 1)]
        c.drawLinearGradient(CGGradient(colorsSpace: nil, colors: colors as CFArray, locations: nil)!,
                             start: CGPoint(x: 0, y: tile.maxY), end: CGPoint(x: 0, y: tile.minY), options: [])
        if let icon = icon {      // Otherwise it's just the tile
            // Whole pixels where there's room for them
            let side = size >= 128 ? CGFloat(max(1, Int(tile.width * 0.72) / 32) * 32) : tile.width * 0.86
            c.interpolationQuality = size >= 128 ? .none : .high
            c.draw(icon, in: CGRect(x: ((s - side) / 2).rounded(), y: ((s - side) / 2).rounded(), width: side, height: side))
        }
        guard let image = c.makeImage() else { throw HFSError(message: "Could not make the icon") }
        CGImageDestinationAddImage(dest, image, nil)
    }
    if !CGImageDestinationFinalize(dest) { throw HFSError(message: "Could not write the icon") }
}

// MARK: - The app

private func shellQuoted(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

func sameFile(_ a: String, _ b: String) -> Bool {
    (a as NSString).resolvingSymlinksInPath == (b as NSString).resolvingSymlinksInPath
}

func makeMacApp(for e: HFSEntry, in dir: [Data], on volume: HFSVolume, machine: Machine, image: String,
                into folder: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")) throws -> URL {
    let fm = FileManager.default
    let temp = fm.temporaryDirectory.appendingPathComponent("Beige Box App \(UUID().uuidString)")
    try fm.createDirectory(at: temp, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: temp) }

    let program = temp.appendingPathComponent("program")
    try volume.copyOut(e, in: dir, to: program)
    let fork = (try? Data(contentsOf: program.appendingPathComponent("..namedfork/rsrc"))) ?? Data()

    var icon = Resources(fork).flatMap(classicIcon)
    if icon == nil {
        let parts = ["Desktop DB", "Desktop DF"].map { n -> Data in
            let file = temp.appendingPathComponent(n)
            try? volume.copyOut(HFSEntry(id: 0, isFolder: false, type: "", creator: "", rsrcSize: 0, dataSize: 0, items: 0,
                                         date: "", rawName: macRoman(n)), in: [], to: file)
            return (try? Data(contentsOf: file)) ?? Data()
        }
        icon = desktopIcon(creator: e.creator, db: parts[0], df: parts[1])
    }

    let name = hostName(fromHFS: e.name)
    let app = temp.appendingPathComponent("app"), contents = app.appendingPathComponent("Contents")
    try fm.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
    try fm.createDirectory(at: contents.appendingPathComponent("Resources"), withIntermediateDirectories: true)
    try writeIcon(icon, to: contents.appendingPathComponent("Resources/Icon.icns"))

    let path = ([volume.name] + dir.map { String(data: $0, encoding: .macOSRoman) ?? "" } + [e.name]).joined(separator: ":")
    var hash: UInt64 = 14695981039346656037                       // The same program always gets the same ID
    for b in (machine.folder + "|" + path).utf8 { hash = (hash ^ UInt64(b)) &* 1099511628211 }
    let info: [String: Any] = [
        "CFBundleName": name, "CFBundleDisplayName": name, "CFBundleExecutable": "open", "CFBundleIconFile": "Icon",
        "CFBundleIdentifier": "io.github.brianpeat.beigebox.program." + String(hash, radix: 16),
        "CFBundlePackageType": "APPL", "CFBundleShortVersionString": "1.0", "CFBundleVersion": "1",
        "LSMinimumSystemVersion": "11.0", "LSUIElement": true,
        "LSArchitecturePriority": ["arm64", "x86_64"]]          // Or macOS may ask for Rosetta to run a script
    try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        .write(to: contents.appendingPathComponent("Info.plist"))

    let args = "--args --machine \(shellQuoted(machine.folder)) --open \(shellQuoted(path)) --disk \(shellQuoted(image))"
    let script = """
        #!/bin/sh
        # Opens \(name.filter { !$0.isNewline }) in Beige Box
        app=\(shellQuoted(Paths.beigeBoxApp ?? ""))
        if [ -d "$app" ]; then exec /usr/bin/open -n -a "$app" \(args); fi
        exec /usr/bin/open -n -b io.github.brianpeat.beigebox \(args)

        """
    let exe = contents.appendingPathComponent("MacOS/open")
    try Data(script.utf8).write(to: exe)
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)

    try fm.createDirectory(at: folder, withIntermediateDirectories: true)
    let dest = uniqueHostURL(folder.appendingPathComponent(name + ".app"))
    try fm.moveItem(at: app, to: dest)
    return dest
}
