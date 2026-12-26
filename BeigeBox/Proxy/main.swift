// beigebox-proxy: a web proxy that lets classic Mac browsers (Netscape, iCab,
// Cyberdog, MacWeb) use today's web.
//
// The old browser talks plain HTTP/1.0 to this proxy. The proxy fetches the page
// over HTTPS with the host's networking, simplifies the HTML (no scripts, style
// sheets or modern markup), converts text to Latin-1, converts images the old
// browser can't show (PNG, WebP, AVIF, HEIC, oversized JPEGs) to plain JPEGs, and
// rewrites https:// links to http:// so they come back through the proxy.
// Downloads (StuffIt archives, disk images, ...) pass through unchanged.
//
// Inside Basilisk II with slirp networking the host is 10.0.2.2, so the old Mac's
// browser uses proxy 10.0.2.2, port 8765. http://beigebox.local/ is a start page.
//
// The HTML simplification rules and character table follow Macproxy Classic
// (https://github.com/rdmark/macproxy_classic, BSD 3-Clause License,
// Copyright (c) Tyler Hicks-Wright and contributors).
//
// Usage: beigebox-proxy [--port 8765] [--memory <MB>] [--watch-parent]

import AppKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

// MARK: - Settings

var port: UInt16 = 8765
var watchParent = false
var verbose = false
var memoryMB = 0                         // The old Mac's memory; 0 = not known
let maxImageWidth = 800
let maxImageHeight = 1600
let maxBufferedBytes = 8 * 1024 * 1024   // Larger responses are passed through untouched
let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/18.0 Safari/605.1.15"

do {
	var args = CommandLine.arguments.dropFirst().makeIterator()
	while let a = args.next() {
		switch a {
		case "--port": if let v = args.next(), let p = UInt16(v) { port = p }
		case "--memory": if let v = args.next(), let m = Int(v) { memoryMB = m }
		case "--watch-parent": watchParent = true
		case "--verbose": verbose = true
		default: break
		}
	}
}

func log(_ s: String) {
	if verbose { FileHandle.standardError.write(("beigebox-proxy: " + s + "\n").data(using: .utf8)!) }
}

// MARK: - Sockets

func sendAll(_ fd: Int32, _ data: Data) -> Bool {
	var ok = true
	data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
		guard var p = buf.baseAddress else { return }
		var left = buf.count
		while left > 0 {
			let n = send(fd, p, left, 0)
			if n < 0 {
				if errno == EINTR { continue }
				ok = false
				return
			}
			p += n
			left -= n
		}
	}
	return ok
}

struct ClientRequest {
	var method = ""
	var target = ""
	var headers: [(String, String)] = []
	var body = Data()

	func header(_ name: String) -> String? {
		headers.first { $0.0.caseInsensitiveCompare(name) == .orderedSame }?.1
	}
}

func readRequest(_ fd: Int32) -> ClientRequest? {
	var data = Data()
	var buf = [UInt8](repeating: 0, count: 16384)
	let end = Data("\r\n\r\n".utf8)
	let endLF = Data("\n\n".utf8)
	var headerEnd: Range<Data.Index>? = nil
	while headerEnd == nil {
		let n = recv(fd, &buf, buf.count, 0)
		if n <= 0 { return nil }
		data.append(buf, count: n)
		headerEnd = data.range(of: end) ?? data.range(of: endLF)
		if data.count > 256 * 1024 { return nil }
	}
	let head = String(decoding: data[..<headerEnd!.lowerBound], as: UTF8.self)
	var lines = head.components(separatedBy: "\n").map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "\r")) }
	let first = lines.removeFirst().split(separator: " ", omittingEmptySubsequences: true)
	guard first.count >= 2 else { return nil }
	var req = ClientRequest()
	req.method = String(first[0]).uppercased()
	req.target = String(first[1])
	for l in lines {
		guard let c = l.firstIndex(of: ":") else { continue }
		req.headers.append((String(l[..<c]).trimmingCharacters(in: .whitespaces),
							String(l[l.index(after: c)...]).trimmingCharacters(in: .whitespaces)))
	}
	req.body = Data(data[headerEnd!.upperBound...])
	if let len = req.header("Content-Length").flatMap({ Int($0) }), len > 0, len < 64 * 1024 * 1024 {
		while req.body.count < len {
			let n = recv(fd, &buf, min(buf.count, len - req.body.count), 0)
			if n <= 0 { break }
			req.body.append(buf, count: n)
		}
	}
	return req
}

let reasons: [Int: String] = [200: "OK", 201: "Created", 204: "No Content", 206: "Partial Content",
	301: "Moved Permanently", 302: "Found", 303: "See Other", 304: "Not Modified", 307: "Temporary Redirect",
	308: "Permanent Redirect", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found",
	405: "Method Not Allowed", 410: "Gone", 429: "Too Many Requests", 500: "Internal Server Error",
	501: "Not Implemented", 502: "Bad Gateway", 503: "Service Unavailable", 504: "Gateway Timeout"]

func responseHead(_ status: Int, _ headers: [(String, String)]) -> Data {
	var s = "HTTP/1.0 \(status) \(reasons[status] ?? "Status")\r\n"
	for (k, v) in headers { s += "\(k): \(v)\r\n" }
	s += "Connection: close\r\n\r\n"
	return Data(s.utf8)
}

func sendPage(_ fd: Int32, _ status: Int, _ html: String, extra: [(String, String)] = [], headOnly: Bool = false) {
	let body = latin1(html)
	_ = sendAll(fd, responseHead(status, [("Content-Type", "text/html; charset=iso-8859-1"),
										  ("Content-Length", "\(body.count)")] + extra))
	if !headOnly { _ = sendAll(fd, body) }
}

// MARK: - Text conversion

// Characters outside Latin-1 that old browsers can't show (after Macproxy's table)
let charTable: [Character: String] = [
	"\u{2018}": "'", "\u{2019}": "'", "\u{201A}": ",", "\u{201B}": "'", "\u{201C}": "\"", "\u{201D}": "\"",
	"\u{201E}": ",,", "\u{2032}": "'", "\u{2033}": "\"", "\u{2039}": "<", "\u{203A}": ">",
	"\u{2013}": "-", "\u{2014}": "--", "\u{2015}": "-", "\u{2212}": "-", "\u{2010}": "-", "\u{2011}": "-",
	"\u{2026}": "...", "\u{2022}": "*", "\u{2020}": "*", "\u{2021}": "**", "\u{2044}": "/",
	"\u{2122}": "(TM)", "\u{20AC}": "EUR", "\u{2248}": "~", "\u{2260}": "!=", "\u{2264}": "<=", "\u{2265}": ">=",
	"\u{2190}": "<-", "\u{2192}": "->", "\u{2191}": "^", "\u{2193}": "v", "\u{21D2}": "=>",
	"\u{2500}": "-", "\u{2502}": "|", "\u{250C}": "+", "\u{2510}": "+", "\u{2514}": "+", "\u{2518}": "+",
	"\u{251C}": "+", "\u{2524}": "+", "\u{252C}": "+", "\u{2534}": "+", "\u{253C}": "+", "\u{2588}": "#",
	"\u{25B2}": "^", "\u{25BC}": "v", "\u{25BE}": "v", "\u{25B8}": ">", "\u{25B6}": ">", "\u{25C0}": "<",
	"\u{2713}": "v", "\u{2714}": "v", "\u{2715}": "x", "\u{2716}": "x", "\u{2717}": "x", "\u{00D7}": "x",
	"\u{200B}": "", "\u{200C}": "", "\u{200D}": "", "\u{2060}": "", "\u{FEFF}": "", "\u{00AD}": "",
	"\u{2002}": " ", "\u{2003}": " ", "\u{2009}": " ", "\u{202F}": " ", "\u{2007}": " ", "\u{2008}": " ",
	"\u{2190}\u{FE0F}": "<-",
]

// Make text plain Latin-1: transliterate what old browsers can't show
func toLatin1Text(_ s: String) -> String {
	var out = ""
	out.reserveCapacity(s.utf8.count)
	for ch in s {
		if let sc = ch.unicodeScalars.first, ch.unicodeScalars.count == 1, sc.value < 0x100 {
			out.unicodeScalars.append(sc)
		} else if let r = charTable[ch] {
			out += r
		} else {
			// Accented letters: drop the accent; anything else (emoji, CJK, ...) is dropped
			let base = String(ch).decomposedStringWithCanonicalMapping.unicodeScalars.filter { $0.value < 0x100 }
			out.unicodeScalars.append(contentsOf: base)
		}
	}
	return out
}

func latin1(_ s: String) -> Data {
	toLatin1Text(s).data(using: .isoLatin1, allowLossyConversion: true) ?? Data(s.utf8)
}

let namedEntities: [String: String] = [
	"rsquo": "'", "lsquo": "'", "sbquo": ",", "ldquo": "\"", "rdquo": "\"", "bdquo": ",,", "ndash": "-",
	"mdash": "--", "hellip": "...", "bull": "*", "trade": "(TM)", "euro": "EUR", "dagger": "*", "Dagger": "**",
	"larr": "<-", "rarr": "->", "uarr": "^", "darr": "v", "harr": "<->", "rArr": "=>", "lArr": "<=",
	"lsaquo": "<", "rsaquo": ">", "prime": "'", "Prime": "\"", "minus": "-", "thinsp": " ", "ensp": " ",
	"emsp": " ", "zwj": "", "zwnj": "", "ZeroWidthSpace": "", "le": "<=", "ge": ">=", "ne": "!=",
	"asymp": "~", "infin": "infinity", "check": "v", "hyphen": "-", "dash": "-", "apos": "'",
]

// Turn entities old browsers don't know (&rsquo;, &#8217;, ...) into plain text
func fixEntities(_ s: String) -> String {
	let r = rx("&(#[0-9]+|#[xX][0-9a-fA-F]+|[A-Za-z][A-Za-z0-9]*);")
	return replaceMatches(s, r) { m in
		let name = String(m[1])
		var code: UInt32? = nil
		if name.hasPrefix("#x") || name.hasPrefix("#X") { code = UInt32(name.dropFirst(2), radix: 16) }
		else if name.hasPrefix("#") { code = UInt32(name.dropFirst()) }
		if let c = code {
			if c < 0x100 { return nil }
			guard let sc = Unicode.Scalar(c) else { return "" }
			return toLatin1Text(String(Character(sc)))
		}
		return namedEntities[name]
	}
}

// MARK: - Regular expressions

var rxCache: [String: NSRegularExpression] = [:]
let rxLock = NSLock()

func rx(_ pattern: String) -> NSRegularExpression {
	rxLock.lock()
	defer { rxLock.unlock() }
	if let r = rxCache[pattern] { return r }
	let r = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
	rxCache[pattern] = r
	return r
}

func replaceAll(_ s: String, _ pattern: String, _ template: String) -> String {
	let ns = s as NSString
	return rx(pattern).stringByReplacingMatches(in: s, range: NSRange(location: 0, length: ns.length), withTemplate: template)
}

// Replace each match with transform(groups); nil keeps the match as it is
func replaceMatches(_ s: String, _ r: NSRegularExpression, _ transform: ([Substring]) -> String?) -> String {
	let ns = s as NSString
	var out = ""
	var last = 0
	for m in r.matches(in: s, range: NSRange(location: 0, length: ns.length)) {
		var groups: [Substring] = []
		for i in 0..<m.numberOfRanges {
			let rg = m.range(at: i)
			groups.append(rg.location == NSNotFound ? "" : Substring(ns.substring(with: rg)))
		}
		guard let rep = transform(groups) else { continue }
		out += ns.substring(with: NSRange(location: last, length: m.range.location - last))
		out += rep
		last = m.range.location + m.range.length
	}
	out += ns.substring(from: last)
	return out
}

func attribute(_ tag: String, _ name: String) -> String? {
	let r = rx("\\s\(name)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))")
	let ns = tag as NSString
	guard let m = r.firstMatch(in: tag, range: NSRange(location: 0, length: ns.length)) else { return nil }
	for i in 2...4 where m.range(at: i).location != NSNotFound { return ns.substring(with: m.range(at: i)) }
	return nil
}

func removeAttribute(_ tag: String, _ name: String) -> String {
	replaceAll(tag, "\\s\(name)\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", "")
}

// MARK: - HTML simplification

func httpURL(_ s: String) -> String {
	s.hasPrefix("https://") ? "http://" + s.dropFirst(8) : s
}

// How many pictures a page may show. Each one takes some of the old Mac's free memory (not the
// browser's own share), and iCab crashes when it runs out: with 14 MB at 40 or 50 pictures on
// the page, while 32 MB is enough for 300.
var maxPictures: Int { memoryMB > 0 && memoryMB < 32 ? 24 : Int.max }
let maxRepeats = 3   // Of the same picture, on a Mac with such a limit

func simplifyHTML(_ input: String, baseURL: String?) -> String {
	var s = input

	// Remove what old browsers would show as text or can't use (Macproxy's TAGS_TO_STRIP and more)
	s = replaceAll(s, "<!--.*?-->", "")
	for t in ["script", "style", "svg", "template", "iframe", "object", "video", "audio", "canvas", "math", "noembed"] {
		s = replaceAll(s, "<\(t)\\b[^>]*>.*?</\(t)\\s*>", "")
	}
	s = replaceAll(s, "<(link|source|track|embed)\\b[^>]*>", "")
	s = replaceAll(s, "<meta\\b(?![^>]*http-equiv\\s*=\\s*[\"']?refresh)[^>]*>", "")
	// Keep the content of these, drop the tags (Macproxy's TAGS_TO_UNWRAP)
	s = replaceAll(s, "</?(noscript|picture)\\b[^>]*>", "")
	s = replaceAll(s, "<!DOCTYPE[^>]*>", "")

	// Images: use the real image of lazy-loaded pictures, drop inline data images
	var pictures = 0, uses: [String: Int] = [:]
	s = replaceMatches(s, rx("<img\\b[^>]*>")) { g in
		var tag = String(g[0])
		let src = attribute(tag, "src") ?? ""
		let lazy = attribute(tag, "data-src") ?? attribute(tag, "data-lazy-src") ?? attribute(tag, "data-original")
			?? attribute(tag, "data-srcset").map { String($0.split(separator: " ").first ?? "") }
		if let l = lazy, !l.isEmpty, src.isEmpty || src.hasPrefix("data:") {
			tag = removeAttribute(tag, "src")
			tag = tag.replacingOccurrences(of: "<img", with: "<img src=\"\(l)\"", options: [.caseInsensitive, .anchored])
		} else if src.hasPrefix("data:") {
			return attribute(tag, "alt").map { "[\($0)]" } ?? ""
		}
		if maxPictures != Int.max {
			let name = attribute(tag, "src") ?? ""
			let used = uses[name, default: 0]
			if used >= maxRepeats || pictures >= maxPictures {
				// Something to read, and to click on if the picture was a link
				let alt = attribute(tag, "alt") ?? ""
				return alt.isEmpty ? (used >= maxRepeats ? "" : "[picture]") : "[\(alt)]"
			}
			uses[name] = used + 1
			pictures += 1
		}
		return tag
	}

	// Attributes old browsers don't need (Macproxy's ATTRIBUTES_TO_STRIP, plus modern ones)
	let attrs = "style|class|srcset|data-srcset|sizes|loading|decoding|fetchpriority|integrity|crossorigin|nonce|referrerpolicy|role|tabindex|jsaction|jsname|jscontroller|aria-[a-z-]+|data-[a-z0-9_-]+|on[a-z]+"
	s = replaceMatches(s, rx("<[a-z][a-z0-9]*\\b[^>]*>")) { g in
		let tag = String(g[0])
		guard tag.count > 4 else { return nil }
		return replaceAll(tag, "\\s(\(attrs))\\s*=\\s*(\"[^\"]*\"|'[^']*'|[^\\s>]+)", "")
	}

	// Links back through the proxy
	s = s.replacingOccurrences(of: "https://", with: "http://")
	s = s.replacingOccurrences(of: "https:\\/\\/", with: "http:\\/\\/")
	s = replaceAll(s, "(\\s(?:href|src|action)\\s*=\\s*[\"']?)//", "$1http://")
	s = s.replacingOccurrences(of: "<br/>", with: "<br>").replacingOccurrences(of: "<hr/>", with: "<hr>")
	s = replaceAll(s, "<(br|hr|img|input)\\b([^>]*?)\\s*/>", "<$1$2>")

	// Less whitespace means less for the old Mac to parse
	s = replaceAll(s, "[ \\t]+\\n", "\n")
	s = replaceAll(s, "\\n\\s*\\n+", "\n")
	s = replaceAll(s, "[ \\t]{2,}", " ")

	s = fixEntities(s)

	// Relative links must resolve against the page we really fetched (after redirects)
	if let base = baseURL, s.range(of: "<base\\b", options: [.regularExpression, .caseInsensitive]) == nil {
		let tag = "<base href=\"\(httpURL(base))\">"
		if let r = s.range(of: "<head[^>]*>", options: [.regularExpression, .caseInsensitive]) {
			s.insert(contentsOf: tag, at: r.upperBound)
		} else {
			s = tag + s
		}
	}
	return s
}

// MARK: - Images

func isProgressiveJPEG(_ d: Data) -> Bool {
	var i = 2
	let b = [UInt8](d.prefix(256 * 1024))
	while i + 4 < b.count {
		if b[i] != 0xFF { i += 1; continue }
		let marker = b[i + 1]
		if marker == 0xC2 { return true }
		if marker == 0xC0 || marker == 0xC1 || marker == 0xDA { return false }
		if marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { i += 2; continue }
		let len = Int(b[i + 2]) << 8 | Int(b[i + 3])
		i += 2 + len
	}
	return false
}

// Returns a JPEG the old browser can show, or nil to send the original
func convertImage(_ data: Data, mime: String) -> Data? {
	var cg: CGImage? = nil, shrunk = false
	if let src = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(src) > 0 {
		if mime == "image/gif" { return nil }   // Old browsers show GIFs, animated ones too
		// Huge pictures are shrunk while they're read
		let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
		let w = p?[kCGImagePropertyPixelWidth] as? Int ?? 0, h = p?[kCGImagePropertyPixelHeight] as? Int ?? 0
		if w > maxImageWidth * 2 || h > maxImageHeight * 2 {
			shrunk = true
			let fit = min(1.0, Double(maxImageWidth) / Double(w), Double(maxImageHeight) / Double(h))
			cg = CGImageSourceCreateThumbnailAtIndex(src, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true,
				kCGImageSourceThumbnailMaxPixelSize: max(1, Int(Double(max(w, h)) * fit))] as CFDictionary)
		} else {
			cg = CGImageSourceCreateImageAtIndex(src, 0, nil)
		}
	} else if let img = NSImage(data: data) {   // SVG and other formats AppKit knows
		var rect = NSRect(origin: .zero, size: img.size)
		if rect.width < 1 || rect.height < 1 { return nil }
		if rect.width < 64 { rect.size = NSSize(width: rect.width * 2, height: rect.height * 2) }
		cg = img.cgImage(forProposedRect: &rect, context: nil, hints: nil)
	}
	guard let image = cg else { return nil }
	let w = image.width, h = image.height
	let isJPEG = mime == "image/jpeg" || mime == "image/jpg" || mime == "image/pjpeg"
	if isJPEG && !shrunk && w <= maxImageWidth && h <= maxImageHeight && !isProgressiveJPEG(data) {
		return nil
	}
	let scale = min(1.0, Double(maxImageWidth) / Double(w), Double(maxImageHeight) / Double(h))
	let nw = max(1, Int(Double(w) * scale)), nh = max(1, Int(Double(h) * scale))
	guard let ctx = CGContext(data: nil, width: nw, height: nh, bitsPerComponent: 8, bytesPerRow: 0,
							  space: CGColorSpaceCreateDeviceRGB(),
							  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
	ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
	ctx.fill(CGRect(x: 0, y: 0, width: nw, height: nh))
	ctx.interpolationQuality = .high
	ctx.draw(image, in: CGRect(x: 0, y: 0, width: nw, height: nh))
	guard let out = ctx.makeImage() else { return nil }
	let result = NSMutableData()
	guard let dest = CGImageDestinationCreateWithData(result, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
	CGImageDestinationAddImage(dest, out, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
	guard CGImageDestinationFinalize(dest) else { return nil }
	return result as Data
}

// MARK: - Start page

let startPage = """
<html><head><title>Beige Box Start Page</title></head>
<body bgcolor="#ffffff">
<center>
<h1>Beige Box</h1>
<p>Today's web, simplified for your classic Mac.</p>
<form action="http://lite.duckduckgo.com/lite/" method="get">
<b>Search:</b> <input type="text" name="q" size="40"> <input type="submit" value="Search">
</form>
<form action="http://beigebox.local/go" method="get">
<b>Go to:</b> <input type="text" name="url" size="40"> <input type="submit" value="Go">
</form>
</center>
<hr>
<table width="100%" cellpadding="6"><tr valign="top"><td width="50%">
<h3>Classic Mac software</h3>
<ul>
<li><a href="http://macintoshgarden.org/">Macintosh Garden</a>
<li><a href="http://www.macintoshrepository.org/">Macintosh Repository</a>
<li><a href="http://www.info-mac.org/">Info-Mac Archive</a>
<li><a href="http://68kmla.org/bb/">68kMLA forums</a>
<li><a href="http://web.archive.org/">Internet Archive Wayback Machine</a>
</ul>
</td><td width="50%">
<h3>Reads well on old browsers</h3>
<ul>
<li><a href="http://en.m.wikipedia.org/">Wikipedia</a>
<li><a href="http://text.npr.org/">NPR News (text)</a>
<li><a href="http://lite.cnn.com/">CNN Lite</a>
<li><a href="http://news.ycombinator.com/">Hacker News</a>
<li><a href="http://frogfind.com/">FrogFind (search for vintage computers)</a>
<li><a href="http://wiby.me/">Wiby (search for simple sites)</a>
</ul>
</td></tr></table>
<hr>
<p><font size="2">Type addresses with <b>http://</b>, even for secure sites: Beige Box
fetches the secure version for you. Pages that need JavaScript to show anything
won't work. Downloads such as StuffIt archives pass through unchanged.</font></p>
</body></html>
"""

let setupPage = """
<html><head><title>Beige Box Web Proxy</title></head><body>
<h1>Beige Box Web Proxy</h1>
<p>To browse through Beige Box, set your browser's HTTP proxy to
<b>10.0.2.2</b>, port <b>\(port)</b>. Then open <b>http://beigebox.local/</b> for the start page.</p>
<p>Or use the automatic proxy configuration script <b>http://10.0.2.2:\(port)/proxy.pac</b>
(iCab: Edit, Preferences, Network, Identity / Proxies).</p>
<p>In Netscape: Options, Network Preferences, Proxies, Manual Proxy Configuration.</p>
</body></html>
"""

// For browsers that open the start page without the proxy: MacSurf doesn't need it, as it
// makes its own secure connections
let directStartPage: String = {
	let note = "<p><font size=\"2\">MacSurf makes its own secure connections and doesn't use Beige Box's web proxy.\n"
		+ "If it can't open a site, try a browser that does use it, such as Internet Explorer.</font></p>"
	guard let from = startPage.range(of: "<p><font size=\"2\">Type addresses"),
		  let to = startPage.range(of: "</font></p>", range: from.upperBound..<startPage.endIndex) else { return startPage }
	return startPage.replacingCharacters(in: from.lowerBound..<to.upperBound, with: note)
}()

func handleLocal(_ fd: Int32, _ req: ClientRequest, path: String, viaProxy: Bool) {
	let comps = URLComponents(string: path)
	if comps?.path == "/proxy.pac" || comps?.path == "/wpad.dat" {
		// Automatic proxy configuration, for browsers set up with a script address
		let pac = Data("""
			function FindProxyForURL(url, host) {
			  if (host == "10.0.2.2" || host == "localhost" || host == "127.0.0.1") return "DIRECT";
			  return "PROXY 10.0.2.2:\(port)";
			}

			""".utf8)
		_ = sendAll(fd, responseHead(200, [("Content-Type", "application/x-ns-proxy-autoconfig"), ("Content-Length", "\(pac.count)")]))
		if req.method != "HEAD" { _ = sendAll(fd, pac) }
		return
	}
	if comps?.path == "/go", let u = comps?.queryItems?.first(where: { $0.name == "url" })?.value?
		.trimmingCharacters(in: .whitespaces), !u.isEmpty {
		let target = u.contains("://") ? httpURL(u) : "http://" + u
		guard !target.unicodeScalars.contains(where: { $0.value < 0x20 || $0.value == 0x7f }) else {
			sendPage(fd, 400, errorPage("", "The address is not valid."))
			return
		}
		sendPage(fd, 302, "<a href=\"\(escapeHTML(target))\">\(escapeHTML(target))</a>", extra: [("Location", target)])
		return
	}
	let macSurf = req.header("User-Agent")?.contains("MacSurf") ?? false
	sendPage(fd, 200, viaProxy ? startPage : macSurf ? directStartPage : setupPage + startPage, headOnly: req.method == "HEAD")
}

// MARK: - Fetching

// Hosts with no working HTTPS
final class HostSet {
	private var hosts = Set<String>()
	private let lock = NSLock()
	func contains(_ h: String) -> Bool { lock.lock(); defer { lock.unlock() }; return hosts.contains(h) }
	func add(_ h: String) { lock.lock(); hosts.insert(h); lock.unlock() }
}
let httpOnlyHosts = HostSet()

let session: URLSession = {
	let c = URLSessionConfiguration.default
	c.httpCookieStorage = HTTPCookieStorage.shared
	c.httpCookieAcceptPolicy = .always
	c.timeoutIntervalForRequest = 60
	c.urlCache = URLCache(memoryCapacity: 16 * 1024 * 1024, diskCapacity: 0)
	c.httpAdditionalHeaders = ["User-Agent": userAgent, "Accept-Language": "en-US,en;q=0.9"]
	return URLSession(configuration: c, delegate: Router.shared, delegateQueue: nil)
}()

final class Exchange {
	let fd: Int32
	let headOnly: Bool
	let requestedURL: String
	var buffering = false
	var buffer = Data()
	var response: HTTPURLResponse? = nil
	var error: Error? = nil
	var clientGone = false
	let done = DispatchSemaphore(value: 0)

	// What passes straight through is written here, not on the session's queue, which all
	// pages share: a browser that stops reading (with a Save dialog open, say) holds up only
	// its own download. That one waits when too much is queued.
	let writer = DispatchQueue(label: "beigebox-proxy.writer")
	private let lock = NSLock()
	private var queued = 0
	private var gone = false
	private var suspended = false
	private static let most = 1 << 20

	func pass(_ data: Data, _ task: URLSessionTask) {
		lock.lock()
		queued += data.count
		if queued > Exchange.most && !suspended && !gone { suspended = true; task.suspend() }
		lock.unlock()
		writer.async { [self] in
			lock.lock(); let skip = gone; lock.unlock()
			let failed = !skip && !sendAll(fd, data)
			lock.lock()
			queued -= data.count
			if failed { gone = true }
			let resume = suspended && (gone || queued <= Exchange.most / 2)
			if resume { suspended = false }
			lock.unlock()
			if failed { task.cancel() }
			if resume { task.resume() }
		}
	}

	func finish() {
		writer.async { [self] in
			lock.lock(); if gone { clientGone = true }; lock.unlock()
			done.signal()
		}
	}

	init(fd: Int32, headOnly: Bool, requestedURL: String) {
		self.fd = fd
		self.headOnly = headOnly
		self.requestedURL = requestedURL
	}
}

final class Router: NSObject, URLSessionDataDelegate {
	static let shared = Router()
	private var exchanges: [Int: Exchange] = [:]
	private let lock = NSLock()

	func add(_ task: URLSessionTask, _ ex: Exchange) {
		lock.lock(); exchanges[task.taskIdentifier] = ex; lock.unlock()
	}

	private func get(_ task: URLSessionTask) -> Exchange? {
		lock.lock(); defer { lock.unlock() }; return exchanges[task.taskIdentifier]
	}

	func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
					completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
		guard let ex = get(dataTask), let http = response as? HTTPURLResponse else {
			completionHandler(.cancel)
			return
		}
		ex.response = http
		let mime = (http.mimeType ?? "").lowercased()
		let length = http.expectedContentLength
		let small = length < 0 || length <= Int64(maxBufferedBytes)
		ex.buffering = small && (mime == "text/html" || mime == "application/xhtml+xml" || mime == "text/plain"
			|| (mime.hasPrefix("image/") && mime != "image/gif"))
		if !ex.buffering {
			// Pass through as it comes (downloads, GIFs, ...)
			var headers: [(String, String)] = [("Content-Type", http.value(forHTTPHeaderField: "Content-Type") ?? "application/octet-stream")]
			if length >= 0 && http.value(forHTTPHeaderField: "Content-Encoding") == nil { headers.append(("Content-Length", "\(length)")) }
			if let cd = http.value(forHTTPHeaderField: "Content-Disposition") { headers.append(("Content-Disposition", cd)) }
			if let lm = http.value(forHTTPHeaderField: "Last-Modified") { headers.append(("Last-Modified", lm)) }
			ex.pass(responseHead(http.statusCode, headers), dataTask)
		}
		completionHandler(ex.headOnly && !ex.buffering ? .cancel : .allow)
	}

	func urlSession(_ s: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
		guard let ex = get(dataTask) else { return }
		if ex.buffering {
			ex.buffer.append(data)
			if ex.buffer.count > maxBufferedBytes * 2 { ex.error = URLError(.dataLengthExceedsMaximum); dataTask.cancel() }
		} else {
			ex.pass(data, dataTask)
		}
	}

	func urlSession(_ s: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
		guard let ex = get(task) else { return }
		lock.lock(); exchanges[task.taskIdentifier] = nil; lock.unlock()
		if ex.error == nil { ex.error = error }
		ex.finish()
	}
}

func fetch(_ url: URL, _ req: ClientRequest, fd: Int32, requestedURL: String) -> Exchange {
	var r = URLRequest(url: url)
	r.httpMethod = req.method
	if req.method == "POST" || req.method == "PUT" {
		r.httpBody = req.body
		if let ct = req.header("Content-Type") { r.setValue(ct, forHTTPHeaderField: "Content-Type") }
	}
	if let ref = req.header("Referer") { r.setValue(ref, forHTTPHeaderField: "Referer") }
	let ex = Exchange(fd: fd, headOnly: req.method == "HEAD", requestedURL: requestedURL)
	let task = session.dataTask(with: r)
	Router.shared.add(task, ex)
	task.resume()
	ex.done.wait()
	return ex
}

func escapeHTML(_ s: String) -> String {
	s.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
		.replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
}

func errorPage(_ url: String, _ message: String) -> String {
	"""
	<html><head><title>Can't open page</title></head><body>
	<h2>Beige Box couldn't open this page</h2>
	<p><b>\(escapeHTML(url))</b></p><p>\(message)</p>
	<p><a href="http://beigebox.local/">Beige Box start page</a></p></body></html>
	"""
}

func handleProxy(_ fd: Int32, _ req: ClientRequest, _ url: URL) {
	guard let host = url.host?.lowercased() else {
		sendPage(fd, 400, errorPage(req.target, "The address is not valid."))
		return
	}
	// Try the secure version first unless the site only works without it
	var candidates: [URL] = []
	let isIP = host.allSatisfy { $0.isNumber || $0 == "." } || host == "localhost"
	if url.scheme == "http" && !isIP && !httpOnlyHosts.contains(host),
	   var c = URLComponents(url: url, resolvingAgainstBaseURL: false) {
		c.scheme = "https"
		if c.port == 80 { c.port = nil }
		if let u = c.url { candidates.append(u) }
	}
	candidates.append(url)

	var ex: Exchange! = nil
	for (i, u) in candidates.enumerated() {
		log("\(req.method) \(u.absoluteString)")
		ex = fetch(u, req, fd: fd, requestedURL: req.target)
		if ex.response != nil || ex.clientGone { break }
		if let e = ex.error as? URLError, i == 0, candidates.count > 1,
		   [.secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
			.serverCertificateNotYetValid, .serverCertificateHasUnknownRoot, .cannotConnectToHost,
			.clientCertificateRejected, .timedOut, .networkConnectionLost].contains(e.code) {
			// What's being sent (a form with a password, say) only goes the open way if the
			// secure one doesn't exist at all, and never twice
			if req.method != "GET" && req.method != "HEAD" && e.code != .cannotConnectToHost { break }
			if e.code != .timedOut && e.code != .networkConnectionLost { httpOnlyHosts.add(host) }
			continue
		}
		break
	}

	guard let resp = ex.response else {
		if !ex.clientGone {
			sendPage(fd, 502, errorPage(req.target, escapeHTML(ex.error?.localizedDescription ?? "No response.")))
		}
		return
	}
	guard ex.buffering, !ex.clientGone else { return }   // Already passed through
	if let e = ex.error, (e as? URLError)?.code != .cancelled {
		sendPage(fd, 502, errorPage(req.target, escapeHTML(e.localizedDescription)))
		return
	}

	let mime = (resp.mimeType ?? "").lowercased()
	var body = ex.buffer
	var type = resp.value(forHTTPHeaderField: "Content-Type") ?? mime
	if mime == "text/html" || mime == "application/xhtml+xml" || mime == "text/plain" {
		var enc = String.Encoding.utf8
		if let name = resp.textEncodingName {
			let cf = CFStringConvertIANACharSetNameToEncoding(name as CFString)
			if cf != kCFStringEncodingInvalidId { enc = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf)) }
		}
		var text = String(data: body, encoding: enc) ?? String(decoding: body, as: UTF8.self)
		if mime != "text/plain" {
			let final = resp.url.map { httpURL($0.absoluteString) }
			text = simplifyHTML(text, baseURL: final != nil && final != req.target ? final : nil)
			type = "text/html; charset=iso-8859-1"
		} else {
			type = "text/plain; charset=iso-8859-1"
		}
		body = latin1(text)
	} else if mime.hasPrefix("image/"), let jpeg = convertImage(body, mime: mime) {
		body = jpeg
		type = "image/jpeg"
	}
	var headers: [(String, String)] = [("Content-Type", type), ("Content-Length", "\(body.count)")]
	if let cd = resp.value(forHTTPHeaderField: "Content-Disposition") { headers.append(("Content-Disposition", cd)) }
	_ = sendAll(fd, responseHead(resp.statusCode, headers))
	if req.method != "HEAD" { _ = sendAll(fd, body) }
}

func handle(_ fd: Int32) {
	defer { close(fd) }
	var one: Int32 = 1
	setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, socklen_t(MemoryLayout<Int32>.size))
	var tv = timeval(tv_sec: 120, tv_usec: 0)
	setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
	guard let req = readRequest(fd) else { return }
	log("request: \(req.method) \(req.target)")

	if req.method == "CONNECT" {
		sendPage(fd, 501, errorPage(req.target, "Your browser asked for a secure connection, which it can't make "
			+ "with today's sites. Type the address with <b>http://</b> instead: Beige Box fetches the secure version for you."))
		return
	}
	if req.target.hasPrefix("/") {
		// Asked directly (not as a proxy): show the setup and start page
		handleLocal(fd, req, path: req.target, viaProxy: false)
		return
	}
	var target = req.target
	if !target.contains("://") { target = "http://" + target }
	guard let url = URL(string: target) ?? URL(string: target.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed) ?? ""),
		  let host = url.host?.lowercased() else {
		sendPage(fd, 400, errorPage(req.target, "The address is not valid."))
		return
	}
	// Internet Explorer turns a name without a dot, like beigebox, into www.beigebox.com
	if host == "beigebox" || host == "start" || host == "beigebox.local"
		|| host == "midimac" || host == "midimac.local" {	// its old name, for saved bookmarks
		var path = url.path.isEmpty ? "/" : url.path
		if let q = url.query { path += "?" + q }
		handleLocal(fd, req, path: path, viaProxy: true)
		return
	}
	handleProxy(fd, req, url)
}

// MARK: - Main

signal(SIGPIPE, SIG_IGN)

let listener = socket(AF_INET, SOCK_STREAM, 0)
guard listener >= 0 else { exit(1) }
var yes: Int32 = 1
setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
var addr = sockaddr_in()
addr.sin_family = sa_family_t(AF_INET)
addr.sin_port = port.bigEndian
addr.sin_addr.s_addr = inet_addr("127.0.0.1")
func bindListener() -> Int32 {
	withUnsafePointer(to: &addr) {
		$0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
	}
}
// After a forced restart, the old Mac's last proxy takes a moment to notice and quit
var bound = bindListener()
for _ in 0..<20 where bound != 0 && errno == EADDRINUSE {
	usleep(250_000)
	bound = bindListener()
}
guard bound == 0, listen(listener, 64) == 0 else {
	FileHandle.standardError.write("beigebox-proxy: port \(port) is in use; the web proxy is not running\n".data(using: .utf8)!)
	exit(0)
}
log("listening on 127.0.0.1:\(port)")

if watchParent {
	// Quit when Beige Box quits
	let parent = getppid()
	Thread.detachNewThread {
		while true {
			sleep(2)
			if getppid() != parent { exit(0) }
		}
	}
}

while true {
	let fd = accept(listener, nil, nil)
	if fd < 0 { continue }
	Thread.detachNewThread { handle(fd) }
}
