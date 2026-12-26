// Beige Box Launcher: the internet setup guide.
//
// Steps for getting an old Mac online, for how this one is set up: whether its network
// and the web proxy are on, which control panels its system has, and its browser.

import AppKit

final class InternetGuide: NSObject, NSWindowDelegate {
    // What the old Mac sets its network up with
    enum Panels: Int, CaseIterable {
        case internet, tcpip, mactcp
        var title: String {
            switch self {
            case .internet: return "Mac OS 8.5 to 9.0.4"
            case .tcpip: return "System 7.5.3 to Mac OS 8.1"
            case .mactcp: return "Older, with the MacTCP control panel"
            }
        }
    }
    enum Browser: Int, CaseIterable {
        case explorer, netscape4, netscape3, icab, cyberdog, other, none
        var title: String {
            switch self {
            case .explorer: return "Internet Explorer 4 or 5"
            case .netscape4: return "Netscape Communicator 4"
            case .netscape3: return "Netscape Navigator 2 or 3"
            case .icab: return "iCab"
            case .cyberdog: return "Cyberdog"
            case .other: return "Another browser"
            case .none: return "None (e-mail, FTP and so on)"
            }
        }
    }
    struct Step {
        var title: String
        var text: String
        var button: (title: String, action: () -> Void)? = nil
    }

    // How the machine is set up now, and a way to change it. Its Settings window may be
    // open with changes that aren't saved yet, so whoever opens the guide says.
    struct Setup { var network: Bool; var proxy: Bool }
    static let host = "10.0.2.2", port = "8765", script = "http://10.0.2.2:8765/proxy.pac"

    let prefsPath: String
    let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 580, height: 620),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
    var onClose: (() -> Void)?
    private let current: () -> Setup
    private let turnOn: (Setup) -> String?          // What went wrong, or nil
    private let running: () -> Bool
    private var changed = false                     // Turned something on while the old Mac runs
    private var choseSystem = false, choseBrowser = false
    private let systemPopup = NSPopUpButton(), browserPopup = NSPopUpButton()
    private let list = NSStackView()
    private(set) var steps: [Step] = []

    init(name: String, prefsPath: String, running: @escaping () -> Bool, current: @escaping () -> Setup,
         turnOn: @escaping (Setup) -> String?) {
        self.prefsPath = prefsPath
        self.running = running
        self.current = current
        self.turnOn = turnOn
        super.init()
        build(name)
        let prefs = PrefsFile(path: prefsPath)
        let ppc = ROMInfo.isPowerPC(prefs.value("rom") ?? "")
        choose(ppc ? .internet : .tcpip)
        update()
        // A look at the startup disk tells what it really has
        let disks = prefs.values("disk").map { $0.hasPrefix("*") ? String($0.dropFirst()) : $0 }
        DispatchQueue.global().async { [weak self] in
            guard let p = InternetGuide.panels(onFirstOf: disks) else { return }
            DispatchQueue.main.async {
                guard let self = self, !self.choseSystem else { return }
                self.choose(p)
                self.update()
            }
        }
    }

    // For a machine whose settings aren't open: its prefs file
    static func setup(from path: String) -> Setup {
        let p = PrefsFile(path: path)
        return Setup(network: p.value("ether") == "slirp", proxy: (p.value("webproxy") ?? "true") != "false")
    }
    static func save(_ s: Setup, to path: String) -> String? {
        var p = PrefsFile(path: path)
        p.set([("ether", s.network ? ["slirp"] : []), ("webproxy", [s.proxy ? "true" : "false"])])
        do { try p.write(to: path); return nil } catch { return error.localizedDescription }
    }

    // The control panels on the disk that starts the Mac, from a copy that takes no space,
    // so the disk itself is never touched. nil if they can't be read.
    static func panels(onFirstOf disks: [String]) -> Panels? {
        guard let disk = disks.first(where: { hasSystem(inImage: $0) }), !DiskCopy.isPacked(disk) else { return nil }
        let copy = (NSTemporaryDirectory() as NSString).appendingPathComponent("beigebox-guide-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(atPath: copy) }
        guard copyfile(disk, copy, nil, copyfile_flags_t(COPYFILE_CLONE_FORCE)) == 0,
              let v = try? HFSVolume(path: copy, allowSnapshot: false) else { return nil }
        defer { v.close() }
        guard let found = try? v.list([macRoman("System Folder"), macRoman("Control Panels")]) else { return nil }
        let names = Set(found.map { $0.name })
        if names.contains("TCP/IP") { return names.contains("Internet") ? .internet : .tcpip }
        return names.contains("MacTCP") ? .mactcp : nil
    }

    // MARK: Window

    private func build(_ name: String) {
        window.title = "Internet Setup for \(name)"
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.minSize = NSSize(width: 580, height: 360)
        window.maxSize = NSSize(width: 580, height: 2000)

        systemPopup.addItems(withTitles: Panels.allCases.map { $0.title })
        browserPopup.addItems(withTitles: Browser.allCases.map { $0.title })
        for p in [systemPopup, browserPopup] { p.target = self }
        systemPopup.action = #selector(systemChosen)
        browserPopup.action = #selector(browserChosen)
        let top = NSGridView(views: [[NSTextField(labelWithString: "Old Mac\u{2019}s system:"), systemPopup],
                                     [NSTextField(labelWithString: "Web browser:"), browserPopup]])
        top.column(at: 0).xPlacement = .trailing
        top.rowAlignment = .firstBaseline
        top.rowSpacing = 8

        list.orientation = .vertical
        list.alignment = .leading
        list.spacing = 18
        list.edgeInsets = NSEdgeInsets(top: 16, left: 24, bottom: 24, right: 24)
        list.translatesAutoresizingMaskIntoConstraints = false
        let page = FlippedView()
        page.translatesAutoresizingMaskIntoConstraints = false
        page.addSubview(list)
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.documentView = page
        let line = NSBox()
        line.boxType = .separator

        let content = NSView()
        for v in [top, line, scroll] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 18),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: 24),
            line.topAnchor.constraint(equalTo: top.bottomAnchor, constant: 16),
            line.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            line.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.topAnchor.constraint(equalTo: line.bottomAnchor),
            scroll.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            scroll.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            scroll.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            page.topAnchor.constraint(equalTo: scroll.contentView.topAnchor),
            page.leadingAnchor.constraint(equalTo: scroll.contentView.leadingAnchor),
            page.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor),
            list.topAnchor.constraint(equalTo: page.topAnchor),
            list.leadingAnchor.constraint(equalTo: page.leadingAnchor),
            list.trailingAnchor.constraint(equalTo: page.trailingAnchor),
            list.bottomAnchor.constraint(equalTo: page.bottomAnchor),
        ])
        window.contentView = content
    }

    private func choose(_ p: Panels) {
        systemPopup.selectItem(at: p.rawValue)
        if !choseBrowser { browserPopup.selectItem(at: (p == .internet ? Browser.explorer : .icab).rawValue) }
    }

    @objc private func systemChosen() {
        choseSystem = true
        choose(Panels(rawValue: systemPopup.indexOfSelectedItem) ?? .tcpip)
        update()
    }

    @objc private func browserChosen() {
        choseBrowser = true
        update()
    }

    func windowDidBecomeKey(_ notification: Notification) { update() }      // Settings may have changed
    func windowWillClose(_ notification: Notification) { onClose?() }

    func update() {
        steps = InternetGuide.steps(current(), Panels(rawValue: systemPopup.indexOfSelectedItem) ?? .tcpip,
                                    Browser(rawValue: browserPopup.indexOfSelectedItem) ?? .other,
                                    restart: changed && running(), turnOn: { [weak self] in self?.apply($0) })
        for v in list.arrangedSubviews { v.removeFromSuperview() }
        for (i, s) in steps.enumerated() { list.addArrangedSubview(view(for: s, number: i + 1)) }
    }

    private func apply(_ s: Setup) {
        if let problem = turnOn(s) {
            let a = NSAlert()
            a.messageText = "Could not save settings"
            a.informativeText = problem
            a.beginSheetModal(for: window)
            return
        }
        changed = true
        update()
    }

    private func view(for s: Step, number: Int) -> NSView {
        let n = NSTextField(labelWithString: "\(number)")
        n.font = .systemFont(ofSize: 20, weight: .semibold)
        n.textColor = .controlAccentColor
        n.alignment = .right
        n.widthAnchor.constraint(equalToConstant: 26).isActive = true
        let title = NSTextField(wrappingLabelWithString: s.title)
        title.font = .systemFont(ofSize: 14, weight: .semibold)
        let text = NSTextField(wrappingLabelWithString: s.text)
        let column = NSStackView(views: [title, text])
        column.orientation = .vertical
        column.alignment = .leading
        column.spacing = 4
        for l in [title, text] { l.preferredMaxLayoutWidth = 470 }
        if let b = s.button {
            let button = ActionButton(title: b.title, target: nil, action: nil)
            button.bezelStyle = .rounded
            button.onClick = b.action
            column.addArrangedSubview(button)
            column.setCustomSpacing(8, after: text)
        }
        let row = NSStackView(views: [n, column])
        row.alignment = .firstBaseline
        row.spacing = 12
        return row
    }

    // MARK: Steps

    private static func copy(_ s: String) -> (title: String, action: () -> Void) {
        ("Copy \(s)", {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(s, forType: .string)
        })
    }

    static func steps(_ setup: Setup, _ panels: Panels, _ browser: Browser, restart: Bool,
                      turnOn: @escaping (Setup) -> Void) -> [Step] {
        var out: [Step] = []
        if !setup.network {
            return [Step(title: "Turn on this Mac\u{2019}s network",
                         text: "It\u{2019}s off in this Mac\u{2019}s settings, so it can\u{2019}t go online. The rest of the steps show up here once it\u{2019}s on.",
                         button: ("Turn On Network", { turnOn(Setup(network: true, proxy: true)) }))]
        }
        if restart {
            out.append(Step(title: "Restart the old Mac",
                            text: "The change you just made works the next time it starts. In the Finder, choose Special \u{203A} Shut Down, then start it again from Beige Box."))
        }

        switch panels {
        case .internet, .tcpip:
            out.append(Step(title: "Set up the connection",
                            text: "On the old Mac, choose Apple menu \u{203A} Control Panels \u{203A} TCP/IP. If it asks to make TCP/IP active, click Yes.\n\nConnect via: Ethernet\nConfigure: Using DHCP Server\n\nLeave everything else empty. Close the window, and click Save if it asks."))
        case .mactcp:
            out.append(Step(title: "Set up the connection",
                            text: "On the old Mac, choose Apple menu \u{203A} Control Panels \u{203A} MacTCP. Click Ethernet, then More\u{2026}, and fill in:\n\nObtain Address: Manually\nGateway Address: 10.0.2.2\nDomain Name Server: a period (.) for the domain, 10.0.2.3 for the address, and select Default\n\nClick OK, enter 10.0.2.15 as the IP address, close the window and restart the old Mac."))
        }

        if browser == .none {
            out.append(Step(title: "Try it",
                            text: "Mail, FTP and other programs connect directly and don\u{2019}t need the web proxy. Servers that insist on today\u{2019}s secure connections won\u{2019}t work with programs this old."))
            return out
        }
        if !setup.proxy {
            out.append(Step(title: "Turn on the web proxy",
                            text: "Old browsers can\u{2019}t open today\u{2019}s secure (https) sites. Beige Box\u{2019}s web proxy fetches them for the old Mac and makes them simple enough to show. It\u{2019}s off for this Mac.",
                            button: ("Turn On Web Proxy", { turnOn(Setup(network: true, proxy: true)) })))
            out.append(Step(title: "Or go without it",
                            text: "Then only sites that still work without https open, such as http://frogfind.com/. If the browser was set to use a proxy, turn that off in it."))
            return out
        }

        let paste = "\n\nThe button copies the address, so you can paste it on the old Mac with \u{2318}V."
        switch browser {
        case .explorer where panels == .internet:
            out.append(Step(title: "Show the proxy settings",
                            text: "Internet Explorer uses the old Mac\u{2019}s own Internet settings. Choose Apple menu \u{203A} Control Panels \u{203A} Internet, then Edit \u{203A} User Mode\u{2026}, select Advanced and click OK. A tab called Advanced appears."))
            out.append(Step(title: "Enter the web proxy",
                            text: "Click the Advanced tab, scroll down the list on the left and click Firewalls. Select Web Proxy and fill in:\n\nWeb Proxy: \(host)\nPort: \(port)\n\nClose the window and click Save." + paste,
                            button: copy(host)))
        case .explorer:
            out.append(Step(title: "Enter the web proxy",
                            text: "In Internet Explorer, choose Edit \u{203A} Preferences and click Proxies, under Network. Select Web Proxy and fill in:\n\nAddress: \(host)\nPort: \(port)" + paste,
                            button: copy(host)))
        case .netscape4:
            out.append(Step(title: "Enter the web proxy",
                            text: "In Netscape, choose Edit \u{203A} Preferences. Open Advanced in the list and click Proxies. Select Manual proxy configuration, click View\u{2026} and fill in:\n\nHTTP: \(host)\nPort: \(port)" + paste,
                            button: copy(host)))
        case .netscape3:
            out.append(Step(title: "Enter the web proxy",
                            text: "In Netscape, choose Options \u{203A} Network Preferences and click the Proxies tab. Select Manual Proxy Configuration, click View\u{2026} and fill in:\n\nHTTP Proxy: \(host)\nPort: \(port)" + paste,
                            button: copy(host)))
        case .icab:
            out.append(Step(title: "Enter the web proxy",
                            text: "In iCab, choose Edit \u{203A} Preferences, then Network \u{203A} Identity / Proxies. Choose Automatic proxy configuration and enter:\n\n\(script)" + paste + "\n\nThe first time it opens a page, iCab asks to go online: click OK.",
                            button: copy(script)))
        case .cyberdog:
            out.append(Step(title: "Enter the web proxy",
                            text: "In Cyberdog, choose Edit \u{203A} Cyberdog Preferences and click Firewalls. Under CERN Proxy Server, fill in:\n\nServer: \(host)\nPort: \(port)" + paste,
                            button: copy(host)))
        case .other, .none:
            out.append(Step(title: "Enter the web proxy",
                            text: "Look in the browser\u{2019}s preferences for Proxies, Network or Firewall, and fill in the HTTP (or Web) proxy:\n\nAddress: \(host)\nPort: \(port)\n\nIf it asks for an automatic proxy configuration instead, enter \(script)." + paste,
                            button: copy(host)))
        }
        out.append(Step(title: "Open the start page",
                        text: "Go to http://beigebox.local/ in the old Mac\u{2019}s browser. If the start page shows up without setup steps at the top, everything works: search from there, or type an address. With setup steps at the top, the browser isn\u{2019}t using the proxy yet.\n\nAlways type http://, even for sites that are https:// today. Pages that are built entirely with JavaScript stay empty."))
        return out
    }
}

final class ActionButton: NSButton {
    var onClick: (() -> Void)? { didSet { target = self; action = #selector(clicked) } }
    @objc private func clicked() { onClick?() }
}
