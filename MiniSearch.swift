import AppKit
import Carbon
import SQLite3

// MARK: - Search Engine & URL Resolution

struct SearchEngine {
    let id: String
    let label: String
    let template: String
}

let defaultEngines: [SearchEngine] = [
    SearchEngine(id: "google", label: "Google", template: "https://www.google.com/search?q=%s"),
    SearchEngine(id: "baidu", label: "百度", template: "https://www.baidu.com/s?wd=%s"),
    SearchEngine(id: "bing", label: "Bing", template: "https://www.bing.com/search?q=%s"),
    SearchEngine(id: "duckduckgo", label: "DDG", template: "https://duckduckgo.com/?q=%s")
]

let exactCasePrefixEngines: [String: SearchEngine] = [
    "G": SearchEngine(id: "gemini", label: "Gemini", template: "https://gemini.google.com/app?ms_prompt=%s"),
    "g": SearchEngine(id: "google", label: "Google", template: "https://www.google.com/search?q=%s")
]

let prefixEngines: [String: SearchEngine] = [
    "ds": SearchEngine(id: "deepseek", label: "DeepSeek", template: "https://chat.deepseek.com/?ms_prompt=%s"),
    "b": SearchEngine(id: "baidu", label: "百度", template: "https://www.baidu.com/s?wd=%s"),
    "bi": SearchEngine(id: "bilibili", label: "B站", template: "https://search.bilibili.com/all?keyword=%s"),
    "gh": SearchEngine(id: "github", label: "GitHub", template: "https://github.com/search?q=%s"),
    "zh": SearchEngine(id: "zhihu", label: "知乎", template: "https://www.zhihu.com/search?type=content&q=%s"),
    "yt": SearchEngine(id: "youtube", label: "YouTube", template: "https://www.youtube.com/results?search_query=%s"),
    "x": SearchEngine(id: "x", label: "X", template: "https://x.com/search?q=%s&src=typed_query")
]

// Official Google Logo Green (#34A853)
let googleGreen = NSColor(calibratedRed: 52.0/255.0, green: 168.0/255.0, blue: 83.0/255.0, alpha: 1.0)
let googleGreenSelect = NSColor(calibratedRed: 46.0/255.0, green: 156.0/255.0, blue: 76.0/255.0, alpha: 0.92)

struct ResolvedTarget {
    let url: String
    let title: String
    let isUrl: Bool
    let isPrefixCommand: Bool
    let iconSymbol: String
    let badge: String
    let clipboardText: String?
}

struct HistoryEntry: Codable, Equatable {
    let input: String
    let url: String
    let title: String
    let isUrl: Bool
}

// High-confidence TLDs that rarely collide with normal search terms, filenames, or code expressions
private let strongBareTLDs: Set<String> = [
    "com", "org", "net", "edu", "gov", "mil", "int",
    "cn", "hk", "tw", "jp", "kr", "uk", "de", "fr", "au", "ca", "sg", "eu", "ru",
    "nl", "ch", "es", "br", "se", "dk", "fi", "nz", "ie", "pt", "gr", "cz", "hu",
    "ro", "ua", "il", "za", "mx", "ar", "cl", "tr", "vn", "th", "my", "ph",
    "io", "ai", "dev", "app", "co", "tv", "cc", "gg", "xyz", "me", "fm", "vc",
    "im", "ly", "icu", "vip", "biz", "mobi", "wang", "ltd"
]

// Valid real/intranet TLDs that can collide with English words, file extensions, or code properties;
// accepted as URLs only when accompanied by www., a /path, :port, or a 2nd-level domain (e.g. .co.in)
private let contextualTLDs: Set<String> = [
    "so", "sh", "rs", "md", "to", "be", "in", "it", "is", "id", "at", "do", "no", "us",
    "by", "as", "am", "pl", "ml", "pm", "la", "gl", "st", "ee", "land", "build",
    "top", "pro", "info", "name", "site", "online", "store", "shop", "tech", "cloud",
    "blog", "news", "wiki", "live", "work", "run", "page", "link", "docs", "tools",
    "space", "club", "fun", "group", "team", "studio", "design", "agency", "digital",
    "media", "network", "systems", "solutions", "services", "software", "email", "chat",
    "social", "world", "today", "life", "zone", "one", "plus", "art",
    "local", "internal", "lan", "corp", "home"
]

private let intranetTLDs: Set<String> = ["local", "internal", "lan", "corp", "home"]
private let secondLevelDomainLabels: Set<String> = ["co", "com", "org", "net", "gov", "edu", "ac"]

// Popular bare domains on contextual TLDs that users frequently type directly without www. or /path
private let knownBareDomains: Set<String> = [
    "notion.so", "ray.so", "youtu.be", "linux.do", "brew.sh", "bun.sh", "cursor.sh",
    "deno.land", "docs.rs", "goo.gl", "linktr.ee", "neon.tech", "astro.build",
    "carbon.now.sh", "amazon.in", "google.it", "google.be", "google.at", "google.pl", "google.no"
]

private func isValidIPv4(_ host: String) -> Bool {
    let parts = host.split(separator: ".", omittingEmptySubsequences: false)
    guard parts.count == 4 else { return false }
    for part in parts {
        guard !part.isEmpty, part.count <= 3, part.allSatisfy({ $0.isASCII && $0.isNumber }),
              let val = Int(part), val >= 0 && val <= 255 else {
            return false
        }
    }
    return true
}

private func isValidDnsLabel(_ label: Substring) -> Bool {
    guard !label.isEmpty, label.count <= 63 else { return false }
    guard let first = label.first, let last = label.last else { return false }
    guard first.isASCII && (first.isLetter || first.isNumber),
          last.isASCII && (last.isLetter || last.isNumber) else {
        return false
    }
    return label.allSatisfy { ch in
        ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-")
    }
}

private func classifyUrlCandidate(_ text: String) -> String? {
    // URLs without explicit scheme cannot contain whitespace
    if text.rangeOfCharacter(from: .whitespacesAndNewlines) != nil {
        return nil
    }

    // 1. Explicit scheme (https://, http://, chrome://, file://, etc.)
    if text.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://\S+"#, options: .regularExpression) != nil {
        return text
    }
    if text.range(of: #"^about:[a-zA-Z0-9_-]+$"#, options: [.regularExpression, .caseInsensitive]) != nil {
        return text
    }

    // Bare email addresses (e.g. alice@gmail.com) should be searched, not opened as URLs
    if text.contains("@") {
        return nil
    }

    // Split authority (host[:port]) from optional path / query / fragment
    let splitIdx = text.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" })
    let authority = splitIdx.map { String(text[..<$0]) } ?? text
    let hasPathOrQuery = (splitIdx != nil)
    if authority.isEmpty { return nil }

    // 2. Bracketed IPv6 literal, e.g. [::1]:8000/api
    if authority.hasPrefix("[") {
        if let closeBracket = authority.firstIndex(of: "]") {
            let afterBracket = authority[authority.index(after: closeBracket)...]
            if afterBracket.isEmpty {
                return "http://" + text
            }
            if afterBracket.hasPrefix(":") {
                let portStr = afterBracket.dropFirst()
                if let port = Int(portStr), port >= 1 && port <= 65535 {
                    return "http://" + text
                }
            }
        }
        return nil
    }

    // Extract optional :port
    var host = authority
    var portNumber: Int? = nil
    if let colonIdx = authority.lastIndex(of: ":") {
        let hostPart = String(authority[..<colonIdx])
        let portPart = String(authority[authority.index(after: colonIdx)...])
        // Multiple colons outside IPv6 or invalid port -> not a URL (e.g. std::vector, 12:30, foo:bar)
        if hostPart.contains(":") { return nil }
        guard !portPart.isEmpty, portPart.allSatisfy({ $0.isASCII && $0.isNumber }),
              let port = Int(portPart), port >= 1 && port <= 65535 else {
            return nil
        }
        host = hostPart
        portNumber = port
    }

    let lowerHost = host.lowercased()
    if lowerHost.isEmpty || lowerHost.hasPrefix(".") || lowerHost.hasSuffix(".") || lowerHost.contains("..") {
        return nil
    }

    // 3. localhost or valid IPv4
    if lowerHost == "localhost" || isValidIPv4(lowerHost) {
        return "http://" + text
    }

    // 4. Validate DNS labels
    let labels = lowerHost.split(separator: ".", omittingEmptySubsequences: false)
    guard labels.allSatisfy(isValidDnsLabel) else {
        return nil
    }

    // Single-label intranet host only when explicit :port is provided (e.g. myserver:8080), never pure numbers
    if labels.count == 1 {
        if portNumber != nil, !labels[0].allSatisfy({ $0.isNumber }) {
            return "http://" + text
        }
        return nil
    }

    let tld = String(labels.last!)
    // TLD must be >= 2 ASCII letters (rejects versions like v1.2.3, decimals 3.14, single-letter a.b)
    guard tld.count >= 2, tld.allSatisfy({ $0.isASCII && $0.isLetter }) else {
        return nil
    }

    let isWww = (labels.first == "www" && labels.count >= 3)
    let hasSecondLevelDomain = (labels.count >= 3 && secondLevelDomainLabels.contains(String(labels[labels.count - 2])))
    let useHttp = intranetTLDs.contains(tld) || (portNumber != nil && portNumber != 443)
    let scheme = useHttp ? "http://" : "https://"

    // 5. High-confidence TLD or known bare domain
    if strongBareTLDs.contains(tld) || knownBareDomains.contains(lowerHost) {
        return scheme + text
    }

    // 6. Contextual TLD requires explicit URL context (www., /path, :port, or .co.xx style 2nd-level domain)
    if contextualTLDs.contains(tld) && (isWww || hasPathOrQuery || portNumber != nil || hasSecondLevelDomain) {
        return scheme + text
    }

    return nil
}

func resolveInput(_ raw: String, defaultEngineId: String) -> ResolvedTarget? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return nil }

    if let regex = try? NSRegularExpression(pattern: #"^([a-zA-Z]{1,2})\s+(.+)$"#),
       let match = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
       let keyRange = Range(match.range(at: 1), in: text),
       let queryRange = Range(match.range(at: 2), in: text) {
        let rawKey = String(text[keyRange])
        let query = text[queryRange].trimmingCharacters(in: .whitespacesAndNewlines)
        let matchedEngine = exactCasePrefixEngines[rawKey] ?? prefixEngines[rawKey.lowercased()]
        if let eng = matchedEngine, !query.isEmpty {
            var allowed = CharacterSet.urlQueryAllowed
            allowed.remove(charactersIn: "&+=?#")
            let encoded = query.addingPercentEncoding(withAllowedCharacters: allowed) ?? query
            let target = eng.template.replacingOccurrences(of: "%s", with: encoded)
            let isAiChat = (eng.id == "gemini" || eng.id == "deepseek")
            let verb = isAiChat ? "问 \(eng.label)" : "\(eng.label) 搜索"
            return ResolvedTarget(
                url: target,
                title: "\(verb)「\(query)」",
                isUrl: false,
                isPrefixCommand: true,
                iconSymbol: isAiChat ? "sparkles" : "magnifyingglass",
                badge: eng.label,
                clipboardText: isAiChat ? query : nil
            )
        }
    }

    if let resolvedUrl = classifyUrlCandidate(text) {
        let hasExplicitScheme = text.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil
        return ResolvedTarget(
            url: resolvedUrl,
            title: text,
            isUrl: true,
            isPrefixCommand: false,
            iconSymbol: "globe",
            badge: hasExplicitScheme ? "网址" : "打开网址",
            clipboardText: nil
        )
    }

    let engine = defaultEngines.first(where: { $0.id == defaultEngineId }) ?? defaultEngines[0]
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&+=?#")
    let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    let target = engine.template.replacingOccurrences(of: "%s", with: encoded)
    return ResolvedTarget(
        url: target,
        title: "\(engine.label) 搜索「\(text)」",
        isUrl: false,
        isPrefixCommand: false,
        iconSymbol: "magnifyingglass",
        badge: engine.label,
        clipboardText: nil
    )
}

// MARK: - Persistence

final class HistoryStore {
    private let fileURL: URL
    private(set) var entries: [HistoryEntry] = []

    init() {
        let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let appDir = supportDir.appendingPathComponent("MiniSearch", isDirectory: true)
        try? FileManager.default.createDirectory(at: appDir, withIntermediateDirectories: true)
        self.fileURL = appDir.appendingPathComponent("history.json")
        load()
    }

    private func load() {
        guard let data = try? Data(contentsOf: fileURL),
              let decoded = try? JSONDecoder().decode([HistoryEntry].self, from: data) else {
            return
        }
        entries = decoded
    }

    func record(_ entry: HistoryEntry) {
        entries.removeAll { $0.url == entry.url }
        entries.insert(entry, at: 0)
        if entries.count > 40 {
            entries = Array(entries.prefix(40))
        }
        if let data = try? JSONEncoder().encode(entries) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    func search(_ query: String) -> [HistoryEntry] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if q.isEmpty {
            return Array(entries.prefix(6))
        }
        return Array(entries.filter {
            $0.input.lowercased().contains(q) ||
            $0.url.lowercased().contains(q) ||
            $0.title.lowercased().contains(q)
        }.prefix(6))
    }
}

// MARK: - Chrome History & Bookmarks Reader

enum ChromeItemKind {
    case openTab
    case visit
    case search
    case bookmark
}

struct ChromeItem {
    let title: String
    let url: String
    let canonicalUrl: String
    let host: String
    let folderPath: String
    let folderLabel: String
    let searchBlob: String
    let kind: ChromeItemKind
    let isHidden: Bool
    let visitCount: Int
    let typedCount: Int
    let lastVisitTime: Int64 // WebKit microseconds since 1601-01-01 UTC
}

private func buildSearchBlob(title: String, url: String, extra: String = "") -> String {
    let lowerTitle = title.lowercased()
    let lowerUrl = url.lowercased()
    let lowerExtra = extra.lowercased()
    let compactTitle = lowerTitle.replacingOccurrences(of: " ", with: "")
    let compactExtra = lowerExtra.replacingOccurrences(of: " ", with: "")
    var parts = [lowerTitle]
    if compactTitle != lowerTitle { parts.append(compactTitle) }
    if !lowerExtra.isEmpty {
        parts.append(lowerExtra)
        if compactExtra != lowerExtra { parts.append(compactExtra) }
    }
    parts.append(lowerUrl)
    if let decoded = url.removingPercentEncoding?.lowercased(), decoded != lowerUrl {
        parts.append(decoded)
    }
    return parts.joined(separator: " ")
}

func canonicalizeUrl(_ raw: String) -> String {
    var s = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if s.hasSuffix("/") && s.count > 9 {
        s.removeLast()
    }
    return s
}

private func extractHost(_ rawUrl: String) -> String {
    guard let host = URL(string: rawUrl)?.host?.lowercased() else { return "" }
    return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
}

final class ChromeHistoryStore {
    private let queue = DispatchQueue(label: "com.local.minisearch.chrome-history", qos: .userInitiated)
    private let lock = NSLock()
    private var openTabs: [ChromeItem] = []
    private var recentItems: [ChromeItem] = []
    private var bookmarks: [ChromeItem] = []
    private var accessDenied: Bool = false
    private var lastRefreshDate: Date = .distantPast
    private var lastHistoryFingerprint: String = ""
    private var isRefreshing = false

    func statusSummary() -> (recent: Int, bookmarks: Int, openTabs: Int, denied: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (recentItems.count, bookmarks.count, openTabs.count, accessDenied)
    }

    func refreshAsync(force: Bool = false, minInterval: TimeInterval = 1.5, onUpdated: (() -> Void)? = nil) {
        queue.async { [weak self] in
            guard let self = self else { return }
            self.lock.lock()
            let now = Date()
            let wasDenied = self.accessDenied
            let shouldSkip = self.isRefreshing || (!force && !wasDenied && now.timeIntervalSince(self.lastRefreshDate) < minInterval)
            let prevFingerprint = self.lastHistoryFingerprint
            if !shouldSkip {
                self.isRefreshing = true
            }
            self.lock.unlock()
            if shouldSkip { return }

            // Always fetch currently open Chrome tabs (instant even before Chrome flushes History SQLite)
            let loadedOpenTabs = self.loadOpenChromeTabs()

            let currentFingerprint = self.computeHistoryFingerprint()
            let shouldReloadDisk = force || wasDenied || currentFingerprint.isEmpty || currentFingerprint != prevFingerprint

            var loadedRecent: [ChromeItem]? = nil
            var loadedBookmarks: [ChromeItem]? = nil
            var loadedDenied: Bool? = nil

            if shouldReloadDisk {
                let (r, b, d) = self.loadAllProfiles()
                loadedRecent = r
                loadedBookmarks = b
                loadedDenied = d
            }

            self.lock.lock()
            self.openTabs = loadedOpenTabs
            if let r = loadedRecent, let b = loadedBookmarks, let d = loadedDenied {
                self.recentItems = r
                self.bookmarks = b
                self.accessDenied = d
                // Only cache fingerprint when read succeeded so granting Full Disk Access takes effect immediately
                self.lastHistoryFingerprint = d ? "" : currentFingerprint
            }
            let statusPayload: [String: Any] = [
                "recent": self.recentItems.count,
                "bookmarks": self.bookmarks.count,
                "bookmarksInFolders": self.bookmarks.filter { !$0.folderLabel.isEmpty }.count,
                "openTabs": self.openTabs.count,
                "denied": self.accessDenied,
                "updatedAt": Int(Date().timeIntervalSince1970)
            ]
            self.lastRefreshDate = Date()
            self.isRefreshing = false
            self.lock.unlock()

            if let supportDir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first {
                let statusFile = supportDir.appendingPathComponent("MiniSearch/sync_status.json")
                if let data = try? JSONSerialization.data(withJSONObject: statusPayload, options: [.prettyPrinted]) {
                    try? data.write(to: statusFile, options: .atomic)
                }
            }

            if let onUpdated = onUpdated {
                DispatchQueue.main.async {
                    onUpdated()
                }
            }
        }
    }

    private func computeHistoryFingerprint() -> String {
        let fm = FileManager.default
        let (profileDirs, _) = discoverChromeProfileDirs()
        var parts: [String] = []
        for dir in profileDirs {
            for name in ["History", "History-wal", "History-journal", "Bookmarks"] {
                let p = dir.appendingPathComponent(name).path
                if let attrs = try? fm.attributesOfItem(atPath: p) {
                    let mtime = (attrs[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
                    let size = (attrs[.size] as? NSNumber)?.int64Value ?? 0
                    parts.append("\(dir.lastPathComponent)/\(name):\(Int64(mtime)):\(size)")
                }
            }
        }
        return parts.joined(separator: "|")
    }

    private func loadOpenChromeTabs() -> [ChromeItem] {
        guard !NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome").isEmpty else {
            return []
        }
        let script = """
        tell application "Google Chrome"
          set outLines to {}
          repeat with w in windows
            repeat with t in tabs of w
              set u to URL of t
              set tt to title of t
              set end of outLines to (u & "\t" & tt)
            end repeat
          end repeat
          set AppleScript's text item delimiters to "\n"
          return outLines as text
        end tell
        """
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        proc.arguments = ["-e", script]
        let pipe = Pipe()
        proc.standardOutput = pipe
        proc.standardError = FileHandle.nullDevice
        do {
            try proc.run()
        } catch {
            return []
        }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        proc.waitUntilExit()
        guard proc.terminationStatus == 0, let output = String(data: data, encoding: .utf8), !output.isEmpty else {
            return []
        }

        let nowWebKitUs = Int64((Date().timeIntervalSince1970 + 11644473600.0) * 1_000_000.0)
        var items: [ChromeItem] = []
        var seen = Set<String>()
        for line in output.split(separator: "\n") {
            let parts = line.split(separator: "\t", maxSplits: 1, omittingEmptySubsequences: false)
            guard !parts.isEmpty else { continue }
            let url = String(parts[0]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard url.hasPrefix("http://") || url.hasPrefix("https://") else { continue }
            let canonical = canonicalizeUrl(url)
            if seen.contains(canonical) { continue }
            seen.insert(canonical)
            let rawTitle = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespacesAndNewlines) : ""
            let host = extractHost(url)
            let displayTitle = rawTitle.isEmpty ? (host.isEmpty ? url : host) : rawTitle
            items.append(ChromeItem(
                title: displayTitle,
                url: url,
                canonicalUrl: canonical,
                host: host,
                folderPath: "",
                folderLabel: "",
                searchBlob: buildSearchBlob(title: displayTitle, url: url),
                kind: .openTab,
                isHidden: false,
                visitCount: 5,
                typedCount: 1,
                lastVisitTime: nowWebKitUs
            ))
        }
        return items
    }

    func search(_ query: String, limit: Int = 7) -> [ChromeItem] {
        lock.lock()
        let currentOpenTabs = openTabs
        let currentRecent = recentItems
        let currentBookmarks = bookmarks
        lock.unlock()

        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if trimmed.isEmpty {
            // Merge visible recent history + live open tabs
            var combined: [ChromeItem] = []
            var seen = Set<String>()
            for item in currentRecent where !item.isHidden {
                if item.kind != .search {
                    if seen.contains(item.canonicalUrl) { continue }
                    seen.insert(item.canonicalUrl)
                }
                combined.append(item)
                if combined.count >= limit { break }
            }
            if combined.count < limit {
                for tab in currentOpenTabs {
                    if seen.contains(tab.canonicalUrl) { continue }
                    seen.insert(tab.canonicalUrl)
                    combined.append(tab)
                    if combined.count >= limit { break }
                }
            }
            return combined
        }

        let tokens = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard !tokens.isEmpty else { return Array(currentRecent.prefix(limit)) }

        // WebKit epoch (1601-01-01) offset from Unix epoch (1970-01-01) in seconds
        let nowWebKitUs = Int64((Date().timeIntervalSince1970 + 11644473600.0) * 1_000_000.0)
        let dayUs: Int64 = 86_400 * 1_000_000

        var scored: [(item: ChromeItem, score: Int)] = []
        scored.reserveCapacity(64)

        func evaluate(_ item: ChromeItem) {
            for token in tokens {
                if !item.searchBlob.contains(token) { return }
            }
            var score = 0
            let lowerTitle = item.title.lowercased()
            let lowerFolder = item.folderPath.lowercased()
            if item.host == trimmed || lowerTitle == trimmed {
                score += 180
            } else if item.host.hasPrefix(trimmed) {
                score += 130
            } else if lowerTitle.hasPrefix(trimmed) {
                score += 110
            } else if !lowerFolder.isEmpty && (item.folderLabel.lowercased() == trimmed || lowerFolder.contains(trimmed)) {
                score += 120
            } else if item.host.contains(trimmed) {
                score += 75
            } else if lowerTitle.contains(trimmed) {
                score += 55
            } else if let firstTok = tokens.first, (item.host.hasPrefix(firstTok) || lowerTitle.hasPrefix(firstTok) || lowerFolder.contains(firstTok)) {
                score += 45
            }

            switch item.kind {
            case .bookmark:
                // Prioritize Chrome bookmarks & bookmark-folder webpages decisively over regular history
                score += item.folderLabel.isEmpty ? 220 : 245
            case .openTab:
                score += 135
            case .visit:
                score += item.isHidden ? 5 : 20
            case .search:
                score += 15
            }

            score += min(item.typedCount * 14, 70)
            score += min(item.visitCount * 2, 45)

            if item.lastVisitTime > 0 {
                let ageUs = max(0, nowWebKitUs - item.lastVisitTime)
                if ageUs < dayUs {
                    score += 65
                } else if ageUs < dayUs * 7 {
                    score += 40
                } else if ageUs < dayUs * 30 {
                    score += 18
                }
            }

            scored.append((item, score))
        }

        for item in currentOpenTabs { evaluate(item) }
        for item in currentBookmarks { evaluate(item) }
        for item in currentRecent { evaluate(item) }

        scored.sort {
            if $0.score != $1.score { return $0.score > $1.score }
            return $0.item.lastVisitTime > $1.item.lastVisitTime
        }

        var result: [ChromeItem] = []
        var seenUrls = Set<String>()
        var seenSearchTerms = Set<String>()
        for entry in scored {
            let item = entry.item
            if item.kind == .search {
                let termKey = item.title.lowercased()
                if seenSearchTerms.contains(termKey) { continue }
                seenSearchTerms.insert(termKey)
            } else {
                if seenUrls.contains(item.canonicalUrl) { continue }
                seenUrls.insert(item.canonicalUrl)
            }
            result.append(item)
            if result.count >= limit { break }
        }
        return result
    }

    private func discoverChromeProfileDirs() -> ([URL], Bool) {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        let chromeRoot = home.appendingPathComponent("Library/Application Support/Google/Chrome", isDirectory: true)
        guard fm.fileExists(atPath: chromeRoot.path) else {
            return ([], false)
        }

        var dirs: [URL] = []
        var sawPermissionError = false
        do {
            let children = try fm.contentsOfDirectory(
                at: chromeRoot,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            )
            for url in children {
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: url.path, isDirectory: &isDir), isDir.boolValue {
                    let hasHistory = fm.fileExists(atPath: url.appendingPathComponent("History").path)
                    let hasBookmarks = fm.fileExists(atPath: url.appendingPathComponent("Bookmarks").path)
                    if hasHistory || hasBookmarks {
                        dirs.append(url)
                    }
                }
            }
        } catch {
            sawPermissionError = true
            // Fall back to probing standard profile names directly (can trigger macOS App Data consent)
            for name in ["Default", "Profile 1", "Profile 2", "Profile 3", "Profile 4", "Profile 5"] {
                let candidate = chromeRoot.appendingPathComponent(name, isDirectory: true)
                var isDir: ObjCBool = false
                if fm.fileExists(atPath: candidate.path, isDirectory: &isDir), isDir.boolValue {
                    dirs.append(candidate)
                }
            }
        }

        // Prefer Default first
        dirs.sort { a, b in
            if a.lastPathComponent == "Default" { return true }
            if b.lastPathComponent == "Default" { return false }
            return a.lastPathComponent < b.lastPathComponent
        }
        return (dirs, sawPermissionError)
    }

    private func loadAllProfiles() -> ([ChromeItem], [ChromeItem], Bool) {
        let fm = FileManager.default
        let (profileDirs, dirPermissionDenied) = discoverChromeProfileDirs()
        var visitsByCanonical: [String: ChromeItem] = [:]
        var searchesByTerm: [String: ChromeItem] = [:]
        var searchUrls = Set<String>()
        var bookmarksByCanonical: [String: ChromeItem] = [:]
        var anyReadSucceeded = false
        var anyReadFailed = dirPermissionDenied

        for dir in profileDirs {
            // 1. Read History SQLite via temporary copy so Chrome's write lock never blocks us
            let historySrc = dir.appendingPathComponent("History")
            if fm.fileExists(atPath: historySrc.path) {
                let (profileSearches, profileVisits, profileSearchUrls, ok) = readHistorySQLite(at: historySrc)
                if ok {
                    anyReadSucceeded = true
                    for su in profileSearchUrls {
                        searchUrls.insert(su)
                    }
                    for item in profileSearches {
                        let key = item.title.lowercased()
                        if let existing = searchesByTerm[key], existing.lastVisitTime >= item.lastVisitTime {
                            continue
                        }
                        searchesByTerm[key] = item
                    }
                    for item in profileVisits {
                        if let existing = visitsByCanonical[item.canonicalUrl], existing.lastVisitTime >= item.lastVisitTime {
                            continue
                        }
                        visitsByCanonical[item.canonicalUrl] = item
                    }
                } else {
                    anyReadFailed = true
                }
            }

            // 2. Read Bookmarks JSON
            let bookmarksSrc = dir.appendingPathComponent("Bookmarks")
            if fm.fileExists(atPath: bookmarksSrc.path) {
                let (bms, ok) = readBookmarksJSON(at: bookmarksSrc)
                if ok {
                    anyReadSucceeded = true
                    for bm in bms {
                        if bookmarksByCanonical[bm.canonicalUrl] == nil {
                            bookmarksByCanonical[bm.canonicalUrl] = bm
                        }
                    }
                } else {
                    anyReadFailed = true
                }
            }
        }

        // Enrich bookmarks with real Chrome visit frequency & recency so popular folder pages rank highest
        var enrichedBookmarks: [ChromeItem] = []
        enrichedBookmarks.reserveCapacity(bookmarksByCanonical.count)
        for bm in bookmarksByCanonical.values {
            if let v = visitsByCanonical[bm.canonicalUrl] {
                enrichedBookmarks.append(ChromeItem(
                    title: bm.title,
                    url: bm.url,
                    canonicalUrl: bm.canonicalUrl,
                    host: bm.host,
                    folderPath: bm.folderPath,
                    folderLabel: bm.folderLabel,
                    searchBlob: bm.searchBlob,
                    kind: .bookmark,
                    isHidden: false,
                    visitCount: max(bm.visitCount, v.visitCount),
                    typedCount: max(bm.typedCount, v.typedCount),
                    lastVisitTime: v.lastVisitTime
                ))
            } else {
                enrichedBookmarks.append(bm)
            }
        }

        // Combine visits (excluding raw search-engine result URLs already covered by clean search terms) + searches
        var combinedRecent: [ChromeItem] = []
        combinedRecent.reserveCapacity(visitsByCanonical.count + searchesByTerm.count)
        for item in visitsByCanonical.values {
            if searchUrls.contains(item.canonicalUrl) { continue }
            combinedRecent.append(item)
        }
        combinedRecent.append(contentsOf: searchesByTerm.values)
        combinedRecent.sort { $0.lastVisitTime > $1.lastVisitTime }

        let denied = !anyReadSucceeded && anyReadFailed
        return (Array(combinedRecent.prefix(30000)), enrichedBookmarks, denied)
    }

    private func readHistorySQLite(at srcURL: URL) -> ([ChromeItem], [ChromeItem], Set<String>, Bool) {
        let fm = FileManager.default
        let tempDir = fm.temporaryDirectory.appendingPathComponent("minisearch-chrome-\(UUID().uuidString)", isDirectory: true)
        guard (try? fm.createDirectory(at: tempDir, withIntermediateDirectories: true)) != nil else {
            return ([], [], [], false)
        }
        defer { try? fm.removeItem(at: tempDir) }

        let dstDB = tempDir.appendingPathComponent("History")
        guard (try? fm.copyItem(at: srcURL, to: dstDB)) != nil else {
            return ([], [], [], false)
        }
        // Copy WAL/SHM/Journal sidecars so recent unflushed Chrome writes are included
        for suffix in ["-wal", "-shm", "-journal"] {
            let sidecarSrc = URL(fileURLWithPath: srcURL.path + suffix)
            let sidecarDst = URL(fileURLWithPath: dstDB.path + suffix)
            if fm.fileExists(atPath: sidecarSrc.path) {
                try? fm.copyItem(at: sidecarSrc, to: sidecarDst)
            }
        }

        var db: OpaquePointer?
        // Open temp copy READWRITE first so SQLite can replay copied WAL/journal cleanly without touching Chrome's real DB
        var openRC = sqlite3_open_v2(dstDB.path, &db, SQLITE_OPEN_READWRITE, nil)
        if openRC != SQLITE_OK {
            if db != nil { sqlite3_close(db); db = nil }
            openRC = sqlite3_open_v2(dstDB.path, &db, SQLITE_OPEN_READONLY, nil)
        }
        guard openRC == SQLITE_OK, let handle = db else {
            if db != nil { sqlite3_close(db) }
            return ([], [], [], false)
        }
        defer { sqlite3_close(handle) }

        var searches: [ChromeItem] = []
        var visits: [ChromeItem] = []
        var searchUrls = Set<String>()

        // Query 1: Chrome search queries from keyword_search_terms
        let searchSQL = """
            SELECT k.term, u.url, u.visit_count, u.last_visit_time
            FROM keyword_search_terms k
            JOIN urls u ON k.url_id = u.id
            WHERE k.term IS NOT NULL AND length(trim(k.term)) > 0
            ORDER BY u.last_visit_time DESC
            LIMIT 3000
            """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(handle, searchSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let termC = sqlite3_column_text(stmt, 0),
                      let urlC = sqlite3_column_text(stmt, 1) else { continue }
                let term = String(cString: termC).trimmingCharacters(in: .whitespacesAndNewlines)
                let url = String(cString: urlC)
                guard !term.isEmpty, url.hasPrefix("http://") || url.hasPrefix("https://") else { continue }
                let visitCount = Int(sqlite3_column_int(stmt, 2))
                let lastVisit = sqlite3_column_int64(stmt, 3)
                let canonical = canonicalizeUrl(url)
                searchUrls.insert(canonical)
                let host = extractHost(url)
                searches.append(ChromeItem(
                    title: term,
                    url: url,
                    canonicalUrl: canonical,
                    host: host,
                    folderPath: "",
                    folderLabel: "",
                    searchBlob: "\(term.lowercased()) \(host)",
                    kind: .search,
                    isHidden: false,
                    visitCount: visitCount,
                    typedCount: 1,
                    lastVisitTime: lastVisit
                ))
            }
        }
        sqlite3_finalize(stmt)

        // Query 2: All visited webpages from urls (including hidden redirects for searchability)
        let visitsSQL = """
            SELECT url, title, visit_count, typed_count, last_visit_time, hidden
            FROM urls
            WHERE url LIKE 'http://%' OR url LIKE 'https://%'
            ORDER BY last_visit_time DESC
            LIMIT 30000
            """
        stmt = nil
        if sqlite3_prepare_v2(handle, visitsSQL, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                guard let urlC = sqlite3_column_text(stmt, 0) else { continue }
                let url = String(cString: urlC)
                let rawTitle = sqlite3_column_text(stmt, 1).map { String(cString: $0) } ?? ""
                let title = rawTitle.trimmingCharacters(in: .whitespacesAndNewlines)
                let visitCount = Int(sqlite3_column_int(stmt, 2))
                let typedCount = Int(sqlite3_column_int(stmt, 3))
                let lastVisit = sqlite3_column_int64(stmt, 4)
                let isHidden = sqlite3_column_int(stmt, 5) != 0
                let canonical = canonicalizeUrl(url)
                let host = extractHost(url)
                let displayTitle = title.isEmpty ? (host.isEmpty ? url : host) : title
                visits.append(ChromeItem(
                    title: displayTitle,
                    url: url,
                    canonicalUrl: canonical,
                    host: host,
                    folderPath: "",
                    folderLabel: "",
                    searchBlob: buildSearchBlob(title: displayTitle, url: url),
                    kind: .visit,
                    isHidden: isHidden,
                    visitCount: visitCount,
                    typedCount: typedCount,
                    lastVisitTime: lastVisit
                ))
            }
        }
        sqlite3_finalize(stmt)

        return (searches, visits, searchUrls, true)
    }

    private func readBookmarksJSON(at srcURL: URL) -> ([ChromeItem], Bool) {
        guard let data = try? Data(contentsOf: srcURL),
              let rootObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let roots = rootObj["roots"] as? [String: Any] else {
            return ([], false)
        }

        var items: [ChromeItem] = []
        func walk(_ node: [String: Any], folderStack: [String], isRootContainer: Bool) {
            let type = node["type"] as? String ?? ""
            if type == "url",
               let url = node["url"] as? String,
               (url.hasPrefix("http://") || url.hasPrefix("https://")) {
                let rawName = (node["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                let host = extractHost(url)
                let title = rawName.isEmpty ? (host.isEmpty ? url : host) : rawName
                let folderPath = folderStack.joined(separator: " / ")
                let folderLabel = folderStack.last ?? ""
                items.append(ChromeItem(
                    title: title,
                    url: url,
                    canonicalUrl: canonicalizeUrl(url),
                    host: host,
                    folderPath: folderPath,
                    folderLabel: folderLabel,
                    searchBlob: buildSearchBlob(title: title, url: url, extra: folderPath),
                    kind: .bookmark,
                    isHidden: false,
                    visitCount: 1,
                    typedCount: 1,
                    lastVisitTime: 0
                ))
            } else if let children = node["children"] as? [[String: Any]] {
                var nextStack = folderStack
                if !isRootContainer {
                    let folderName = (node["name"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !folderName.isEmpty {
                        nextStack.append(folderName)
                    }
                }
                for child in children {
                    walk(child, folderStack: nextStack, isRootContainer: false)
                }
            }
        }

        for (_, value) in roots {
            if let dict = value as? [String: Any] {
                walk(dict, folderStack: [], isRootContainer: true)
            }
        }
        return (items, true)
    }
}

// MARK: - Chrome Launcher

func openInNewChromeWindow(_ urlString: String, appMode: Bool = false) {
    let chromeBin = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    let chromeExists = FileManager.default.fileExists(atPath: chromeBin)

    if chromeExists {
        let runningChrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
        if runningChrome.first != nil {
            if !appMode {
                let script = """
                on run argv
                  set targetUrl to item 1 of argv
                  tell application "Google Chrome"
                    set newWin to make new window
                    set URL of active tab of newWin to targetUrl
                    set index of newWin to 1
                    activate
                  end tell
                end run
                """
                let osa = Process()
                osa.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
                osa.arguments = ["-e", script, urlString]
                osa.terminationHandler = { proc in
                    if proc.terminationStatus != 0 {
                        let fallbackTask = Process()
                        fallbackTask.executableURL = URL(fileURLWithPath: chromeBin)
                        fallbackTask.arguments = ["--new-window", urlString]
                        try? fallbackTask.run()
                    }
                }
                try? osa.run()
                return
            } else {
                let task = Process()
                task.executableURL = URL(fileURLWithPath: chromeBin)
                task.arguments = ["--app=\(urlString)"]
                try? task.run()
                return
            }
        } else {
            let arg = appMode ? "--app=\(urlString)" : "--new-window"
            let task = Process()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            task.arguments = appMode
                ? ["-na", "Google Chrome", "--args", arg]
                : ["-na", "Google Chrome", "--args", arg, urlString]
            try? task.run()
            return
        }
    }

    let fallback = Process()
    fallback.executableURL = URL(fileURLWithPath: "/usr/bin/open")
    fallback.arguments = [urlString]
    try? fallback.run()
}

// MARK: - Spotlight-Style Panel & Rows

final class FloatingSearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class SpotlightRowView: NSView {
    private let iconBg = NSView()
    private let iconView = NSImageView()
    private let titleLabel = NSTextField(labelWithString: "")
    private let subLabel = NSTextField(labelWithString: "")
    private let badgeLabel = NSTextField(labelWithString: "")
    var onClick: (() -> Void)?

    var isSelected: Bool = false {
        didSet { updateColors() }
    }

    init(title: String, subtitle: String, badge: String, symbol: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 8
        translatesAutoresizingMaskIntoConstraints = false

        iconBg.wantsLayer = true
        iconBg.layer?.cornerRadius = 6
        iconBg.translatesAutoresizingMaskIntoConstraints = false

        let symbolCfg = NSImage.SymbolConfiguration(pointSize: 12.5, weight: .medium)
        iconView.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?.withSymbolConfiguration(symbolCfg)
        iconView.translatesAutoresizingMaskIntoConstraints = false
        iconBg.addSubview(iconView)

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 13.5, weight: .regular)
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subLabel.stringValue = subtitle
        subLabel.font = NSFont.systemFont(ofSize: 11.5, weight: .regular)
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.stringValue = badge
        badgeLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        badgeLabel.alignment = .right
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(iconBg)
        addSubview(titleLabel)
        addSubview(subLabel)
        addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 42),

            iconBg.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            iconBg.centerYAnchor.constraint(equalTo: centerYAnchor),
            iconBg.widthAnchor.constraint(equalToConstant: 24),
            iconBg.heightAnchor.constraint(equalToConstant: 24),

            iconView.centerXAnchor.constraint(equalTo: iconBg.centerXAnchor),
            iconView.centerYAnchor.constraint(equalTo: iconBg.centerYAnchor),

            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -12),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 42),

            titleLabel.leadingAnchor.constraint(equalTo: iconBg.trailingAnchor, constant: 10),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgeLabel.leadingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 5),

            subLabel.leadingAnchor.constraint(equalTo: titleLabel.leadingAnchor),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgeLabel.leadingAnchor, constant: -10),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 1)
        ])

        updateColors()
    }

    required init?(coder: NSCoder) { fatalError() }

    private func updateColors() {
        if isSelected {
            layer?.backgroundColor = googleGreenSelect.cgColor
            iconBg.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.22).cgColor
            iconView.contentTintColor = .white
            titleLabel.textColor = .white
            subLabel.textColor = NSColor(white: 1.0, alpha: 0.78)
            badgeLabel.textColor = NSColor(white: 1.0, alpha: 0.88)
        } else {
            layer?.backgroundColor = NSColor.clear.cgColor
            iconBg.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.14).cgColor
            iconView.contentTintColor = .secondaryLabelColor
            titleLabel.textColor = .labelColor
            subLabel.textColor = .secondaryLabelColor
            badgeLabel.textColor = .tertiaryLabelColor
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

struct RowItem {
    let title: String
    let subtitle: String
    let badge: String
    let symbol: String
    let url: String
    let rawInput: String
    let isUrl: Bool
    let clipboardText: String?
}

// MARK: - Main App Controller

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate {
    private var statusItem: NSStatusItem!
    private var chromeStatusMenuItem: NSMenuItem!
    private var grantChromeMenuItem: NSMenuItem!
    private var panel: FloatingSearchPanel!
    private var visualView: NSVisualEffectView!
    private var searchField: NSTextField!
    private var engineButton: NSButton!
    private var modeButton: NSButton!
    private var dividerView: NSView!
    private var listStack: NSStackView!
    private var footerLabel: NSTextField!
    private var panelHeightConstraint: NSLayoutConstraint!
    private var hotKeyRef: EventHotKeyRef?
    private let historyStore = HistoryStore()
    private let chromeHistoryStore = ChromeHistoryStore()

    private var rows: [RowItem] = []
    private var selectedIndex: Int = 0

    private var defaultEngineId: String {
        get { UserDefaults.standard.string(forKey: "defaultEngine") ?? "google" }
        set { UserDefaults.standard.set(newValue, forKey: "defaultEngine") }
    }

    private var useAppWindowMode: Bool {
        get { UserDefaults.standard.bool(forKey: "useAppWindowMode") }
        set { UserDefaults.standard.set(newValue, forKey: "useAppWindowMode") }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        setupMainMenu()
        setupStatusBar()
        setupPanel()
        registerGlobalHotKey()
        chromeHistoryStore.refreshAsync(force: true) { [weak self] in
            self?.updateChromeStatusMenu()
        }
    }

    private func setupMainMenu() {
        let mainMenu = NSMenu()
        let editMenuItem = NSMenuItem()
        let editMenu = NSMenu(title: "Edit")
        editMenu.addItem(withTitle: "Undo", action: Selector(("undo:")), keyEquivalent: "z")
        editMenu.addItem(withTitle: "Redo", action: Selector(("redo:")), keyEquivalent: "Z")
        editMenu.addItem(NSMenuItem.separator())
        editMenu.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        editMenu.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        editMenu.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        editMenu.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editMenuItem.submenu = editMenu
        mainMenu.addItem(editMenuItem)
        NSApp.mainMenu = mainMenu
    }

    private func setupStatusBar() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let btn = statusItem.button {
            btn.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "MiniSearch")
            btn.toolTip = "MiniSearch (⌥⌘N)"
        }

        let menu = NSMenu()
        let openItem = NSMenuItem(title: "打开搜索框 (⌥⌘N)", action: #selector(togglePanel), keyEquivalent: "")
        openItem.target = self
        menu.addItem(openItem)

        menu.addItem(NSMenuItem.separator())

        chromeStatusMenuItem = NSMenuItem(title: "Chrome 历史：同步中…", action: nil, keyEquivalent: "")
        chromeStatusMenuItem.isEnabled = false
        menu.addItem(chromeStatusMenuItem)

        let syncItem = NSMenuItem(title: "立即刷新 Chrome 历史与书签", action: #selector(syncChromeHistoryNow), keyEquivalent: "")
        syncItem.target = self
        menu.addItem(syncItem)

        grantChromeMenuItem = NSMenuItem(title: "授予 Chrome 历史读取权限…", action: #selector(openFullDiskAccessSettings), keyEquivalent: "")
        grantChromeMenuItem.target = self
        menu.addItem(grantChromeMenuItem)

        menu.addItem(NSMenuItem.separator())

        let quitItem = NSMenuItem(title: "退出 MiniSearch", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func updateChromeStatusMenu() {
        let info = chromeHistoryStore.statusSummary()
        if info.denied {
            chromeStatusMenuItem.title = "Chrome 历史：需要重新授权（已打开 \(info.openTabs) 页）"
            grantChromeMenuItem.isHidden = false
        } else {
            chromeStatusMenuItem.title = "Chrome：\(info.recent) 条历史 · \(info.bookmarks) 书签 · \(info.openTabs) 已打开"
            grantChromeMenuItem.isHidden = true
        }
    }

    @objc private func syncChromeHistoryNow() {
        chromeHistoryStore.refreshAsync(force: true) { [weak self] in
            self?.updateChromeStatusMenu()
            if self?.panel.isVisible == true {
                self?.refreshRows()
            }
        }
    }

    @objc private func openFullDiskAccessSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }

    private func stylePillButton(_ btn: NSButton) {
        btn.bezelStyle = .inline
        btn.isBordered = false
        btn.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        btn.contentTintColor = .secondaryLabelColor
        btn.wantsLayer = true
        btn.layer?.cornerRadius = 6
        btn.layer?.backgroundColor = NSColor.quaternaryLabelColor.withAlphaComponent(0.16).cgColor
        btn.translatesAutoresizingMaskIntoConstraints = false
    }

    private func setupPanel() {
        let initialWidth: CGFloat = 680
        let initialHeight: CGFloat = 64

        panel = FloatingSearchPanel(
            contentRect: NSRect(x: 0, y: 0, width: initialWidth, height: initialHeight),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.delegate = self

        // Native macOS Spotlight frosted material (automatically adapts to system Light / Dark mode)
        visualView = NSVisualEffectView()
        visualView.material = .hudWindow
        visualView.blendingMode = .behindWindow
        visualView.state = .active
        visualView.wantsLayer = true
        visualView.layer?.cornerRadius = 20
        visualView.layer?.masksToBounds = true
        visualView.layer?.borderWidth = 0.75
        visualView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        visualView.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: initialWidth, height: initialHeight))
        container.wantsLayer = true
        container.addSubview(visualView)

        // Native Spotlight magnifying glass icon (22pt, calm secondary tint)
        let iconView = NSImageView()
        let iconCfg = NSImage.SymbolConfiguration(pointSize: 20, weight: .medium)
        iconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)?.withSymbolConfiguration(iconCfg)
        iconView.contentTintColor = .secondaryLabelColor
        iconView.translatesAutoresizingMaskIntoConstraints = false

        // Classic Spotlight 24pt light/regular input bar
        searchField = NSTextField()
        searchField.placeholderString = "MiniSearch"
        searchField.isBordered = false
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NSFont.systemFont(ofSize: 23, weight: .light)
        searchField.textColor = .labelColor
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        engineButton = NSButton(title: currentEngineLabel(), target: self, action: #selector(cycleEngine))
        stylePillButton(engineButton)

        modeButton = NSButton(title: useAppWindowMode ? "极简窗" : "新窗口", target: self, action: #selector(toggleWindowMode))
        stylePillButton(modeButton)

        dividerView = NSView()
        dividerView.wantsLayer = true
        dividerView.layer?.backgroundColor = NSColor.separatorColor.withAlphaComponent(0.28).cgColor
        dividerView.translatesAutoresizingMaskIntoConstraints = false

        listStack = NSStackView()
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 2
        listStack.translatesAutoresizingMaskIntoConstraints = false

        footerLabel = NSTextField(labelWithString: "↵ 新窗口   ⌘↵ 极简窗   ·   G Gemini  ·  ds DeepSeek  ·  g Google  ·  b 百度  ·  x X  ·  gh GitHub")
        footerLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footerLabel.textColor = .tertiaryLabelColor
        footerLabel.translatesAutoresizingMaskIntoConstraints = false

        visualView.addSubview(iconView)
        visualView.addSubview(searchField)
        visualView.addSubview(engineButton)
        visualView.addSubview(modeButton)
        visualView.addSubview(dividerView)
        visualView.addSubview(listStack)
        visualView.addSubview(footerLabel)

        panelHeightConstraint = visualView.heightAnchor.constraint(equalToConstant: initialHeight)

        NSLayoutConstraint.activate([
            visualView.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            visualView.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            visualView.topAnchor.constraint(equalTo: container.topAnchor),
            visualView.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            visualView.widthAnchor.constraint(equalToConstant: initialWidth),
            panelHeightConstraint,

            iconView.leadingAnchor.constraint(equalTo: visualView.leadingAnchor, constant: 18),
            iconView.topAnchor.constraint(equalTo: visualView.topAnchor, constant: 19),
            iconView.widthAnchor.constraint(equalToConstant: 24),
            iconView.heightAnchor.constraint(equalToConstant: 24),

            modeButton.trailingAnchor.constraint(equalTo: visualView.trailingAnchor, constant: -16),
            modeButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            modeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 50),
            modeButton.heightAnchor.constraint(equalToConstant: 24),

            engineButton.trailingAnchor.constraint(equalTo: modeButton.leadingAnchor, constant: -6),
            engineButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            engineButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            engineButton.heightAnchor.constraint(equalToConstant: 24),

            searchField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 12),
            searchField.trailingAnchor.constraint(equalTo: engineButton.leadingAnchor, constant: -12),
            searchField.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            dividerView.leadingAnchor.constraint(equalTo: visualView.leadingAnchor),
            dividerView.trailingAnchor.constraint(equalTo: visualView.trailingAnchor),
            dividerView.topAnchor.constraint(equalTo: visualView.topAnchor, constant: 62),
            dividerView.heightAnchor.constraint(equalToConstant: 0.75),

            listStack.leadingAnchor.constraint(equalTo: visualView.leadingAnchor, constant: 8),
            listStack.trailingAnchor.constraint(equalTo: visualView.trailingAnchor, constant: -8),
            listStack.topAnchor.constraint(equalTo: dividerView.bottomAnchor, constant: 6),

            footerLabel.leadingAnchor.constraint(equalTo: visualView.leadingAnchor, constant: 16),
            footerLabel.bottomAnchor.constraint(equalTo: visualView.bottomAnchor, constant: -9)
        ])

        panel.contentView = container
    }

    private func currentEngineLabel() -> String {
        defaultEngines.first(where: { $0.id == defaultEngineId })?.label ?? "Google"
    }

    @objc private func cycleEngine() {
        let idx = defaultEngines.firstIndex(where: { $0.id == defaultEngineId }) ?? 0
        let next = defaultEngines[(idx + 1) % defaultEngines.count]
        defaultEngineId = next.id
        engineButton.title = next.label
        refreshRows()
        panel.makeFirstResponder(searchField)
    }

    @objc private func toggleWindowMode() {
        useAppWindowMode.toggle()
        modeButton.title = useAppWindowMode ? "极简窗" : "新窗口"
        panel.makeFirstResponder(searchField)
    }

    private func registerGlobalHotKey() {
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let selfPtr = Unmanaged.passUnretained(self).toOpaque()

        InstallEventHandler(
            GetApplicationEventTarget(),
            { _, _, userData -> OSStatus in
                guard let userData = userData else { return noErr }
                let delegate = Unmanaged<AppDelegate>.fromOpaque(userData).takeUnretainedValue()
                DispatchQueue.main.async {
                    delegate.togglePanel()
                }
                return noErr
            },
            1,
            &eventType,
            selfPtr,
            nil
        )

        let hotKeyID = EventHotKeyID(signature: OSType(0x4D535243), id: 1)
        RegisterEventHotKey(
            UInt32(kVK_ANSI_N),
            UInt32(optionKey | cmdKey),
            hotKeyID,
            GetApplicationEventTarget(),
            0,
            &hotKeyRef
        )
    }

    @objc func togglePanel() {
        if panel.isVisible {
            hidePanel()
        } else {
            showPanel()
        }
    }

    private func showPanel() {
        searchField.stringValue = ""
        engineButton.title = currentEngineLabel()
        modeButton.title = useAppWindowMode ? "极简窗" : "新窗口"
        visualView.layer?.borderColor = NSColor.separatorColor.withAlphaComponent(0.35).cgColor
        refreshRows()
        chromeHistoryStore.refreshAsync(minInterval: 1.5) { [weak self] in
            guard let self = self else { return }
            self.updateChromeStatusMenu()
            guard self.panel.isVisible, self.selectedIndex <= 0 else { return }
            self.refreshRows()
        }

        // Classic Spotlight placement: centered horizontally, ~21% down from top of active screen
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first!
        let visibleFrame = screen.visibleFrame
        let panelSize = panel.frame.size
        let x = visibleFrame.midX - panelSize.width / 2
        let y = visibleFrame.maxY - panelSize.height - min(200, visibleFrame.height * 0.21)
        panel.setFrameOrigin(NSPoint(x: x, y: y))

        NSApp.activate(ignoringOtherApps: true)
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(searchField)
    }

    private func hidePanel() {
        panel.orderOut(nil)
    }

    func windowDidResignKey(_ notification: Notification) {
        hidePanel()
    }

    private func refreshRows() {
        let query = searchField.stringValue.trimmingCharacters(in: .whitespacesAndNewlines)
        var newRows: [RowItem] = []
        var seenCanonicalUrls = Set<String>()
        var seenSearchTitles = Set<String>()

        let resolved = resolveInput(query, defaultEngineId: defaultEngineId)
        func appendResolvedRow() {
            guard let resolved = resolved else { return }
            newRows.append(RowItem(
                title: resolved.title,
                subtitle: resolved.url,
                badge: resolved.badge,
                symbol: resolved.iconSymbol,
                url: resolved.url,
                rawInput: query,
                isUrl: resolved.isUrl,
                clipboardText: resolved.clipboardText
            ))
            seenCanonicalUrls.insert(canonicalizeUrl(resolved.url))
        }

        func appendChromeItem(_ item: ChromeItem) {
            if newRows.count >= 7 { return }
            if item.kind == .search {
                let termKey = item.title.lowercased()
                if seenSearchTitles.contains(termKey) { return }
                seenSearchTitles.insert(termKey)
            } else {
                if seenCanonicalUrls.contains(item.canonicalUrl) { return }
                seenCanonicalUrls.insert(item.canonicalUrl)
            }

            let badge: String
            let symbol: String
            let isUrlItem: Bool
            switch item.kind {
            case .openTab:
                badge = "已打开"
                symbol = "macwindow"
                isUrlItem = true
            case .bookmark:
                if item.folderLabel.isEmpty {
                    badge = "书签"
                } else {
                    let shortFolder = item.folderLabel.count > 10
                        ? String(item.folderLabel.prefix(10)) + "…"
                        : item.folderLabel
                    badge = "📁 \(shortFolder)"
                }
                symbol = "star.fill"
                isUrlItem = true
            case .visit:
                badge = "Chrome"
                symbol = "globe"
                isUrlItem = true
            case .search:
                badge = "Chrome 搜索"
                symbol = "magnifyingglass"
                isUrlItem = false
            }

            newRows.append(RowItem(
                title: item.title,
                subtitle: item.url,
                badge: badge,
                symbol: symbol,
                url: item.url,
                rawInput: item.title,
                isUrl: isUrlItem,
                clipboardText: nil
            ))
        }

        func appendLocalHistory(_ limit: Int) {
            let hist = historyStore.search(query)
            var localAdded = 0
            for h in hist {
                if localAdded >= limit || newRows.count >= 7 { break }
                let canon = canonicalizeUrl(h.url)
                if seenCanonicalUrls.contains(canon) { continue }
                seenCanonicalUrls.insert(canon)
                if !h.isUrl {
                    seenSearchTitles.insert(h.input.lowercased())
                }
                newRows.append(RowItem(
                    title: h.input,
                    subtitle: h.url,
                    badge: "历史",
                    symbol: h.isUrl ? "globe" : "clock",
                    url: h.url,
                    rawInput: h.input,
                    isUrl: h.isUrl,
                    clipboardText: nil
                ))
                localAdded += 1
            }
        }

        if query.isEmpty {
            // Empty query: show MiniSearch recent + Chrome recent visits & open tabs
            appendLocalHistory(3)
            let chromeRecent = chromeHistoryStore.search("", limit: 10)
            for item in chromeRecent {
                appendChromeItem(item)
                if newRows.count >= 7 { break }
            }
        } else {
            let chromeMatches = chromeHistoryStore.search(query, limit: 16)
            let bookmarkMatches = chromeMatches.filter { $0.kind == .bookmark }
            let isPlainSearch = (resolved != nil && !resolved!.isUrl && !resolved!.isPrefixCommand)

            if isPlainSearch && !bookmarkMatches.isEmpty {
                // Promote matching Chrome Bookmarks / Bookmark-Folder pages directly to ROW 0
                // so typing e.g. "seedhub" + Enter opens your bookmarked official site immediately!
                for bm in bookmarkMatches.prefix(4) {
                    appendChromeItem(bm)
                }
                appendResolvedRow()
            } else {
                appendResolvedRow()
                for bm in bookmarkMatches {
                    appendChromeItem(bm)
                    if newRows.count >= 7 { break }
                }
            }

            for item in chromeMatches where item.kind == .openTab {
                appendChromeItem(item)
                if newRows.count >= 7 { break }
            }
            if newRows.count < 7 {
                appendLocalHistory(2)
            }
            if newRows.count < 7 {
                for item in chromeMatches where item.kind != .bookmark && item.kind != .openTab {
                    appendChromeItem(item)
                    if newRows.count >= 7 { break }
                }
            }
        }

        if chromeHistoryStore.statusSummary().denied && newRows.count < 7 {
            newRows.append(RowItem(
                title: "需重新授权读取 Chrome 完整历史（更新 App 后需重勾一次）",
                subtitle: "点此打开系统设置 → 完全磁盘访问权限，将 MiniSearch 关掉再重新打开",
                badge: "去授权",
                symbol: "lock.open",
                url: "minisearch://grant-chrome-history",
                rawInput: "",
                isUrl: false,
                clipboardText: nil
            ))
        }

        rows = newRows
        selectedIndex = rows.isEmpty ? -1 : 0
        rebuildListUI()
    }

    private func rebuildListUI() {
        for view in listStack.arrangedSubviews {
            listStack.removeArrangedSubview(view)
            view.removeFromSuperview()
        }

        let hasRows = !rows.isEmpty
        dividerView.isHidden = !hasRows
        footerLabel.isHidden = !hasRows

        for (idx, item) in rows.enumerated() {
            let rowView = SpotlightRowView(title: item.title, subtitle: item.subtitle, badge: item.badge, symbol: item.symbol)
            rowView.isSelected = (idx == selectedIndex)
            rowView.onClick = { [weak self] in
                self?.selectedIndex = idx
                self?.executeSelected()
            }
            listStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }

        // Exact Spotlight behavior: single compact 62px pill when empty; expands smoothly as you type!
        let targetHeight: CGFloat
        if hasRows {
            let listHeight = CGFloat(rows.count) * 42 + CGFloat(max(0, rows.count - 1)) * 2 + 12
            targetHeight = 63 + listHeight + 28
        } else {
            targetHeight = 62
        }

        let oldFrame = panel.frame
        let deltaH = targetHeight - oldFrame.height
        panelHeightConstraint.constant = targetHeight
        if abs(deltaH) > 0.5 {
            panel.setFrame(NSRect(x: oldFrame.origin.x, y: oldFrame.origin.y - deltaH, width: oldFrame.width, height: targetHeight), display: true)
        }
    }

    private func updateSelectionHighlight() {
        for (idx, view) in listStack.arrangedSubviews.enumerated() {
            if let rowView = view as? SpotlightRowView {
                rowView.isSelected = (idx == selectedIndex)
            }
        }
    }

    private func executeSelected(invertAppMode: Bool = false) {
        let item: RowItem?
        if selectedIndex >= 0 && selectedIndex < rows.count {
            item = rows[selectedIndex]
        } else if let resolved = resolveInput(searchField.stringValue, defaultEngineId: defaultEngineId) {
            item = RowItem(title: resolved.title, subtitle: resolved.url, badge: resolved.badge, symbol: resolved.iconSymbol, url: resolved.url, rawInput: searchField.stringValue, isUrl: resolved.isUrl, clipboardText: resolved.clipboardText)
        } else {
            item = nil
        }

        guard let target = item else { return }
        if target.url == "minisearch://grant-chrome-history" {
            hidePanel()
            openFullDiskAccessSettings()
            return
        }
        if let clip = target.clipboardText, !clip.isEmpty {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(clip, forType: .string)
        }
        let appMode = invertAppMode ? !useAppWindowMode : useAppWindowMode
        historyStore.record(HistoryEntry(input: target.rawInput, url: target.url, title: target.title, isUrl: target.isUrl))
        hidePanel()
        openInNewChromeWindow(target.url, appMode: appMode)
    }

    // MARK: - NSTextFieldDelegate

    func controlTextDidChange(_ obj: Notification) {
        refreshRows()
    }

    func control(_ control: NSControl, textView: NSTextView, doCommandBy commandSelector: Selector) -> Bool {
        if commandSelector == #selector(NSResponder.insertNewline(_:)) {
            let cmdHeld = NSEvent.modifierFlags.contains(.command)
            executeSelected(invertAppMode: cmdHeld)
            return true
        }
        if commandSelector == #selector(NSResponder.cancelOperation(_:)) {
            hidePanel()
            return true
        }
        if commandSelector == #selector(NSResponder.moveDown(_:)) {
            if rows.isEmpty {
                // Pressing Down arrow when empty reveals recent history on demand!
                let hist = historyStore.search("")
                if !hist.isEmpty {
                    rows = hist.map { h in
                        RowItem(title: h.input, subtitle: h.url, badge: "历史", symbol: h.isUrl ? "globe" : "clock", url: h.url, rawInput: h.input, isUrl: h.isUrl, clipboardText: nil)
                    }
                    selectedIndex = 0
                    rebuildListUI()
                }
            } else {
                selectedIndex = (selectedIndex + 1) % rows.count
                updateSelectionHighlight()
            }
            return true
        }
        if commandSelector == #selector(NSResponder.moveUp(_:)) {
            if !rows.isEmpty {
                selectedIndex = (selectedIndex - 1 + rows.count) % rows.count
                updateSelectionHighlight()
            }
            return true
        }
        return false
    }

    @objc private func quitApp() {
        NSApp.terminate(nil)
    }
}

// MARK: - Entry Point

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.run()
