// PrintJob.swift - one document printed by the old Mac: saves it as a PDF, shows this
// Mac's print window, or sends it to a printer. The emulator (host_printing.mm) starts a
// copy of the launcher app for each document:
//
//   --print-job <pdf|window|printer> <printer> <title> <folder> <temporary folder> <files...>
//
// The files are PDFs (from PrintToPDF) or PostScript (from LaserWriter 8), in order. The
// temporary folder is removed when all is well.

import Cocoa
import PDFKit

struct PrintProblem: LocalizedError {
    let title: String, text: String
    var errorDescription: String? { title }
}

enum PrintJob {
    // Ghostscript makes PDFs from PostScript; macOS no longer can
    static func ghostscript() -> String? {
        let env = ProcessInfo.processInfo.environment
        let places = env["BEIGEBOX_GS"].map { [$0] }
            ?? ["/opt/homebrew/bin/gs", "/usr/local/bin/gs", "/opt/local/bin/gs", "/Applications/MAMP/Library/bin/gs"]
        return places.first { FileManager.default.isExecutableFile(atPath: $0) }
    }

    @discardableResult
    static func run(_ tool: String, _ args: [String]) throws -> String {
        let p = Process(), out = Pipe()
        p.executableURL = URL(fileURLWithPath: tool)
        p.arguments = args
        p.standardOutput = out
        p.standardError = out
        p.standardInput = FileHandle.nullDevice
        try p.run()
        let text = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        p.waitUntilExit()
        guard p.terminationStatus == 0 else {
            throw PrintProblem(title: "The document could not be printed", text: String(text.suffix(400)))
        }
        return text
    }

    static func convert(_ ps: String, with gs: String) throws -> String {
        let pdf = (ps as NSString).deletingPathExtension + "-converted.pdf"
        try run(gs, ["-q", "-dSAFER", "-dBATCH", "-dNOPAUSE", "-sDEVICE=pdfwrite", "-sOutputFile=\(pdf)", ps])
        return pdf
    }

    static func join(_ paths: [String]) throws -> PDFDocument {
        let all = PDFDocument()
        for p in paths {
            guard let d = PDFDocument(url: URL(fileURLWithPath: p)), d.pageCount > 0 else {
                throw PrintProblem(title: "The document could not be printed", text: "What the old Mac printed is damaged or empty.")
            }
            for i in 0..<d.pageCount { if let page = d.page(at: i) { all.insert(page, at: all.pageCount) } }
        }
        return all
    }

    // A name that is free, and fine for a file: "Title.pdf", "Title 2.pdf"...
    static func freePath(_ title: String, _ ext: String, in folder: String) -> String {
        var name = title.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters))
        while name.hasPrefix(".") { name.removeFirst() }
        if name.isEmpty { name = "Untitled" }
        name = String(name.prefix(100))
        var path = "\(folder)/\(name).\(ext)", n = 2
        while FileManager.default.fileExists(atPath: path) { path = "\(folder)/\(name) \(n).\(ext)"; n += 1 }
        return path
    }

    // The print system's own name for a printer, if it takes PostScript as it is
    static func postScriptQueue(_ name: String) -> String? {
        var list: Unmanaged<CFArray>?
        guard PMServerCreatePrinterList(nil, &list) == noErr, let printers = list?.takeRetainedValue() else { return nil }
        for i in 0..<CFArrayGetCount(printers) {
            let p = unsafeBitCast(CFArrayGetValueAtIndex(printers, i), to: PMPrinter.self)
            guard let n = PMPrinterGetName(p) as String?, n == name else { continue }
            return PMPrinterIsPostScriptCapable(p) ? PMPrinterGetID(p) as String? : nil
        }
        return nil
    }

    // Print a PDF. Without a printer, the print window asks for one. Returns false if cancelled
    static func send(_ doc: PDFDocument, title: String, printer: String?) throws -> Bool {
        let info = NSPrintInfo.shared.copy() as! NSPrintInfo
        if let printer = printer {
            guard let p = NSPrinter(name: printer) else {
                throw PrintProblem(title: "The printer \u{201C}\(printer)\u{201D} was not found",
                                   text: "Choose another one in Beige Box\u{2019}s Printing menu.")
            }
            info.printer = p
        }
        if let size = doc.page(at: 0)?.bounds(for: .mediaBox).size, size.width > 0, size.height > 0 {
            info.orientation = size.width > size.height ? .landscape : .portrait
            info.paperSize = size
        }
        // For tests: print into a file
        if let file = ProcessInfo.processInfo.environment["BEIGEBOX_PRINT_TO"] {
            info.jobDisposition = .save
            info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = URL(fileURLWithPath: file)
        }
        guard let op = doc.printOperation(for: info, scalingMode: .pageScaleDownToFit, autoRotate: true) else {
            throw PrintProblem(title: "The document could not be printed", text: "")
        }
        op.jobTitle = title
        op.showsPrintPanel = printer == nil
        op.showsProgressPanel = printer == nil
        return op.run()
    }

    static func perform(action: String, printer: String, title: String, folder: String, files: [String]) throws {
        let fm = FileManager.default
        try fm.createDirectory(atPath: folder, withIntermediateDirectories: true)
        let isPS = { (p: String) in (p as NSString).pathExtension == "ps" }

        // PostScript goes to a PostScript printer untouched
        if action == "printer", !files.isEmpty, files.allSatisfy(isPS), let queue = postScriptQueue(printer) {
            for f in files {
                try run(ProcessInfo.processInfo.environment["BEIGEBOX_LP"] ?? "/usr/bin/lp", ["-d", queue, "-t", title, "--", f])
                try fm.moveItem(atPath: f, toPath: freePath(title, "ps", in: folder))
            }
            return
        }

        var pdfs: [String] = []
        for f in files {
            guard isPS(f) else { pdfs.append(f); continue }
            guard let gs = ghostscript() else {
                var saved = ""
                for f in files {
                    saved = freePath(title, (f as NSString).pathExtension, in: folder)
                    try fm.moveItem(atPath: f, toPath: saved)
                }
                throw PrintProblem(title: "This Mac can\u{2019}t read PostScript yet",
                    text: "\u{201C}\(title)\u{201D} was printed as PostScript, and is saved in the Finished folder. To get a PDF, "
                        + "install the free program Ghostscript (with Homebrew: brew install ghostscript) and print again, "
                        + "print with PrintToPDF, or send it straight to a PostScript printer.")
            }
            pdfs.append(try convert(f, with: gs))
        }
        let saved = freePath(title, "pdf", in: folder)
        if pdfs.count == 1 {
            _ = try join(pdfs)          // Can it be read?
            try fm.copyItem(atPath: pdfs[0], toPath: saved)
        } else if !(try join(pdfs)).write(toFile: saved) {
            throw PrintProblem(title: "The document could not be saved", text: saved)
        }
        if action == "pdf" {
            if ProcessInfo.processInfo.environment["BEIGEBOX_PRINT_TO"] == nil {
                NSWorkspace.shared.open(URL(fileURLWithPath: saved))
            }
            return
        }
        guard let doc = PDFDocument(url: URL(fileURLWithPath: saved)) else { return }
        _ = try send(doc, title: title, printer: action == "printer" ? printer : nil)
    }

    static func main(_ a: [String]) -> Never {
        guard a.count >= 6 else { exit(2) }
        let (action, printer, title, folder, temp) = (a[0], a[1], a[2], a[3], a[4])
        do {
            if action == "window" { NSApp.activate(ignoringOtherApps: true) }
            try perform(action: action, printer: printer, title: title, folder: folder, files: Array(a[5...]))
            // Only a folder that the emulator made for this
            if (temp as NSString).lastPathComponent.hasPrefix("BeigeBoxPrint-") { try? FileManager.default.removeItem(atPath: temp) }
            exit(0)
        } catch {
            if ProcessInfo.processInfo.environment["BEIGEBOX_PRINT_TO"] != nil {
                FileHandle.standardError.write("\(error.localizedDescription)\n".data(using: .utf8)!)
                exit(1)
            }
            NSApp.activate(ignoringOtherApps: true)
            let alert = NSAlert()
            alert.messageText = error.localizedDescription
            alert.informativeText = (error as? PrintProblem)?.text ?? "The old Mac\u{2019}s files are in \(temp)."
            alert.runModal()
            exit(1)
        }
    }
}
