// Disk Copy 4.2 and Disk Copy 6 images: beigebox-image (BeigeBox/ImageTool) turns them into plain disks

import Foundation

enum DiskCopy {
    static let convertedFolder = (NSHomeDirectory() as NSString)
        .appendingPathComponent("Library/Application Support/Beige Box/Converted")

    // Needs converting before anything can read it
    static func isPacked(_ path: String) -> Bool {
        guard let kind = try? run(["kind", path]) else { return false }
        return kind == "convert" || kind == "damaged"
    }

    // Returns the plain disk's path; the same image always gives the same file
    static func convert(_ path: String, into folder: String = convertedFolder) throws -> String {
        try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        return try run(["convert", path, folder])
    }

    // An old Mac's disk that today's macOS can't read
    static func isOldDisk(_ path: String) -> Bool { (try? run(["old", path])) == "yes" }

    private static func run(_ args: [String]) throws -> String {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: (Bundle.main.resourcePath! as NSString).appendingPathComponent("beigebox-image"))
        p.arguments = args
        let out = Pipe(), err = Pipe()
        p.standardOutput = out
        p.standardError = err
        try p.run()
        let o = out.fileHandleForReading.readDataToEndOfFile(), e = err.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        guard p.terminationReason == .exit, p.terminationStatus == 0 else {
            let reason = String(decoding: e, as: UTF8.self)
            throw HFSError(message: reason.isEmpty ? "The image is damaged or incomplete." : reason)
        }
        return String(decoding: o, as: UTF8.self).trimmingCharacters(in: .newlines)
    }
}
