import AppKit
import Carbon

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
    "yt": SearchEngine(id: "youtube", label: "YouTube", template: "https://www.youtube.com/results?search_query=%s")
]

struct ResolvedTarget {
    let url: String
    let title: String
    let isUrl: Bool
    let clipboardText: String?
}

struct HistoryEntry: Codable, Equatable {
    let input: String
    let url: String
    let title: String
    let isUrl: Bool
}

func resolveInput(_ raw: String, defaultEngineId: String) -> ResolvedTarget? {
    let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return nil }

    // Explicit scheme (https://, http://, chrome://, file://, etc.)
    if text.range(of: #"^[a-zA-Z][a-zA-Z0-9+.-]*://"#, options: .regularExpression) != nil {
        return ResolvedTarget(url: text, title: "打开 \(text)", isUrl: true, clipboardText: nil)
    }

    // Prefix search: exact-case first ("G " -> Gemini, "g " -> Google), then case-insensitive others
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
            let verb = isAiChat ? "问 \(eng.label)" : "使用 \(eng.label) 搜索"
            return ResolvedTarget(
                url: target,
                title: "\(verb)「\(query)」",
                isUrl: false,
                clipboardText: isAiChat ? query : nil
            )
        }
    }

    // Domain, localhost, or IPv4 without spaces
    if !text.contains(" ") {
        let isLocal = text.range(of: #"^localhost(:\d+)?(/.*)?$"#, options: [.regularExpression, .caseInsensitive]) != nil
        let isIp = text.range(of: #"^\d{1,3}(\.\d{1,3}){3}(:\d+)?(/.*)?$"#, options: .regularExpression) != nil
        let isDomain = text.range(of: #"^[a-zA-Z0-9-]+(\.[a-zA-Z0-9-]+)+(:\d+)?(/.*)?$"#, options: .regularExpression) != nil
        if isLocal || isIp || isDomain {
            let scheme = (isLocal || isIp) ? "http://" : "https://"
            return ResolvedTarget(url: scheme + text, title: "打开 \(text)", isUrl: true, clipboardText: nil)
        }
    }

    let engine = defaultEngines.first(where: { $0.id == defaultEngineId }) ?? defaultEngines[0]
    var allowed = CharacterSet.urlQueryAllowed
    allowed.remove(charactersIn: "&+=?#")
    let encoded = text.addingPercentEncoding(withAllowedCharacters: allowed) ?? text
    let target = engine.template.replacingOccurrences(of: "%s", with: encoded)
    return ResolvedTarget(url: target, title: "使用 \(engine.label) 搜索「\(text)」", isUrl: false, clipboardText: nil)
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

// MARK: - Chrome Launcher

func openInNewChromeWindow(_ urlString: String, appMode: Bool = false) {
    let chromeBin = "/Applications/Google Chrome.app/Contents/MacOS/Google Chrome"
    let chromeExists = FileManager.default.fileExists(atPath: chromeBin)

    if chromeExists {
        let runningChrome = NSRunningApplication.runningApplications(withBundleIdentifier: "com.google.Chrome")
        if runningChrome.first != nil {
            if !appMode {
                // Create the new window FIRST on the current Space, load URL, then activate
                // (prevents macOS from swooshing to an existing fullscreen Chrome Space)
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
                        // Fallback if Automation permission was denied (no premature activate!)
                        let fallbackTask = Process()
                        fallbackTask.executableURL = URL(fileURLWithPath: chromeBin)
                        fallbackTask.arguments = ["--new-window", urlString]
                        try? fallbackTask.run()
                    }
                }
                try? osa.run()
                return
            } else {
                // App mode (--app=): let Chrome create & focus its own new window without premature existing.activate()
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

// MARK: - Floating Spotlight Panel

final class FloatingSearchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

final class SuggestionRowView: NSView {
    let titleLabel = NSTextField(labelWithString: "")
    let subLabel = NSTextField(labelWithString: "")
    let badgeLabel = NSTextField(labelWithString: "")
    var onClick: (() -> Void)?

    var isSelected: Bool = false {
        didSet {
            wantsLayer = true
            if isSelected {
                layer?.backgroundColor = NSColor(calibratedRed: 52.0/255.0, green: 168.0/255.0, blue: 83.0/255.0, alpha: 0.20).cgColor
                layer?.borderColor = NSColor(calibratedRed: 52.0/255.0, green: 168.0/255.0, blue: 83.0/255.0, alpha: 0.55).cgColor
                layer?.borderWidth = 1
            } else {
                layer?.backgroundColor = NSColor.clear.cgColor
                layer?.borderWidth = 0
            }
        }
    }

    init(title: String, subtitle: String, badge: String) {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        translatesAutoresizingMaskIntoConstraints = false

        titleLabel.stringValue = title
        titleLabel.font = NSFont.systemFont(ofSize: 13, weight: .medium)
        titleLabel.textColor = NSColor.white
        titleLabel.lineBreakMode = .byTruncatingTail
        titleLabel.translatesAutoresizingMaskIntoConstraints = false

        subLabel.stringValue = subtitle
        subLabel.font = NSFont.systemFont(ofSize: 11, weight: .regular)
        subLabel.textColor = NSColor(white: 1.0, alpha: 0.48)
        subLabel.lineBreakMode = .byTruncatingTail
        subLabel.translatesAutoresizingMaskIntoConstraints = false

        badgeLabel.stringValue = badge
        badgeLabel.font = NSFont.systemFont(ofSize: 10, weight: .medium)
        badgeLabel.textColor = NSColor(calibratedRed: 129.0/255.0, green: 201.0/255.0, blue: 149.0/255.0, alpha: 0.96)
        badgeLabel.alignment = .center
        badgeLabel.wantsLayer = true
        badgeLabel.layer?.cornerRadius = 5
        badgeLabel.layer?.backgroundColor = NSColor(calibratedRed: 52.0/255.0, green: 168.0/255.0, blue: 83.0/255.0, alpha: 0.18).cgColor
        badgeLabel.translatesAutoresizingMaskIntoConstraints = false

        addSubview(titleLabel)
        addSubview(subLabel)
        addSubview(badgeLabel)

        NSLayoutConstraint.activate([
            heightAnchor.constraint(equalToConstant: 46),
            badgeLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            badgeLabel.centerYAnchor.constraint(equalTo: centerYAnchor),
            badgeLabel.widthAnchor.constraint(greaterThanOrEqualToConstant: 46),
            badgeLabel.heightAnchor.constraint(equalToConstant: 20),

            titleLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            titleLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgeLabel.leadingAnchor, constant: -10),
            titleLabel.topAnchor.constraint(equalTo: topAnchor, constant: 7),

            subLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 12),
            subLabel.trailingAnchor.constraint(lessThanOrEqualTo: badgeLabel.leadingAnchor, constant: -10),
            subLabel.topAnchor.constraint(equalTo: titleLabel.bottomAnchor, constant: 2)
        ])
    }

    required init?(coder: NSCoder) { fatalError() }

    override func mouseDown(with event: NSEvent) {
        onClick?()
    }
}

struct RowItem {
    let title: String
    let subtitle: String
    let badge: String
    let url: String
    let rawInput: String
    let isUrl: Bool
    let clipboardText: String?
}

// MARK: - Main App Controller

final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSTextFieldDelegate {
    private var statusItem: NSStatusItem!
    private var panel: FloatingSearchPanel!
    private var searchField: NSTextField!
    private var engineButton: NSButton!
    private var modeButton: NSButton!
    private var listStack: NSStackView!
    private var panelHeightConstraint: NSLayoutConstraint!
    private var hotKeyRef: EventHotKeyRef?
    private let historyStore = HistoryStore()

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

        let quitItem = NSMenuItem(title: "退出 MiniSearch", action: #selector(quitApp), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)

        statusItem.menu = menu
    }

    private func setupPanel() {
        let initialWidth: CGFloat = 620
        let initialHeight: CGFloat = 96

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

        let visual = NSVisualEffectView()
        visual.material = .hudWindow
        visual.blendingMode = .behindWindow
        visual.state = .active
        visual.appearance = NSAppearance(named: .darkAqua)
        visual.wantsLayer = true
        visual.layer?.cornerRadius = 16
        visual.layer?.masksToBounds = true
        visual.layer?.borderWidth = 1
        visual.layer?.borderColor = NSColor(white: 1.0, alpha: 0.16).cgColor
        visual.translatesAutoresizingMaskIntoConstraints = false

        let container = NSView(frame: NSRect(x: 0, y: 0, width: initialWidth, height: initialHeight))
        container.wantsLayer = true
        container.addSubview(visual)

        // Top input row
        let iconView = NSImageView()
        iconView.image = NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: nil)
        iconView.contentTintColor = NSColor(calibratedRed: 52.0/255.0, green: 168.0/255.0, blue: 83.0/255.0, alpha: 1.0)
        iconView.translatesAutoresizingMaskIntoConstraints = false

        searchField = NSTextField()
        searchField.placeholderString = "输入网址或搜索（G Gemini · ds DeepSeek · g Google · b 百度）"
        searchField.isBordered = false
        searchField.isBezeled = false
        searchField.drawsBackground = false
        searchField.focusRingType = .none
        searchField.font = NSFont.systemFont(ofSize: 17, weight: .regular)
        searchField.textColor = .white
        searchField.delegate = self
        searchField.translatesAutoresizingMaskIntoConstraints = false

        engineButton = NSButton(title: currentEngineLabel(), target: self, action: #selector(cycleEngine))
        engineButton.bezelStyle = .inline
        engineButton.isBordered = false
        engineButton.font = NSFont.systemFont(ofSize: 11.5, weight: .medium)
        engineButton.contentTintColor = NSColor(calibratedRed: 129.0/255.0, green: 201.0/255.0, blue: 149.0/255.0, alpha: 1.0)
        engineButton.wantsLayer = true
        engineButton.layer?.cornerRadius = 6
        engineButton.layer?.backgroundColor = NSColor(calibratedRed: 52.0/255.0, green: 168.0/255.0, blue: 83.0/255.0, alpha: 0.18).cgColor
        engineButton.translatesAutoresizingMaskIntoConstraints = false

        modeButton = NSButton(title: useAppWindowMode ? "极简窗" : "新窗口", target: self, action: #selector(toggleWindowMode))
        modeButton.bezelStyle = .inline
        modeButton.isBordered = false
        modeButton.font = NSFont.systemFont(ofSize: 11, weight: .medium)
        modeButton.contentTintColor = NSColor(white: 1.0, alpha: 0.82)
        modeButton.wantsLayer = true
        modeButton.layer?.cornerRadius = 6
        modeButton.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.1).cgColor
        modeButton.translatesAutoresizingMaskIntoConstraints = false

        let divider = NSView()
        divider.wantsLayer = true
        divider.layer?.backgroundColor = NSColor(white: 1.0, alpha: 0.1).cgColor
        divider.translatesAutoresizingMaskIntoConstraints = false

        listStack = NSStackView()
        listStack.orientation = .vertical
        listStack.alignment = .leading
        listStack.spacing = 4
        listStack.translatesAutoresizingMaskIntoConstraints = false

        let footerLabel = NSTextField(labelWithString: "Enter 新窗口  ·  ⌘Enter 极简窗  ·  Esc 关闭  ·  G Gemini / ds DeepSeek / g / b / gh / bi / zh / yt")
        footerLabel.font = NSFont.systemFont(ofSize: 10.5, weight: .regular)
        footerLabel.textColor = NSColor(white: 1.0, alpha: 0.42)
        footerLabel.translatesAutoresizingMaskIntoConstraints = false

        visual.addSubview(iconView)
        visual.addSubview(searchField)
        visual.addSubview(engineButton)
        visual.addSubview(modeButton)
        visual.addSubview(divider)
        visual.addSubview(listStack)
        visual.addSubview(footerLabel)

        panelHeightConstraint = visual.heightAnchor.constraint(equalToConstant: initialHeight)

        NSLayoutConstraint.activate([
            visual.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            visual.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            visual.topAnchor.constraint(equalTo: container.topAnchor),
            visual.bottomAnchor.constraint(equalTo: container.bottomAnchor),
            visual.widthAnchor.constraint(equalToConstant: initialWidth),
            panelHeightConstraint,

            iconView.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 16),
            iconView.topAnchor.constraint(equalTo: visual.topAnchor, constant: 18),
            iconView.widthAnchor.constraint(equalToConstant: 20),
            iconView.heightAnchor.constraint(equalToConstant: 20),

            modeButton.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -14),
            modeButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            modeButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            modeButton.heightAnchor.constraint(equalToConstant: 24),

            engineButton.trailingAnchor.constraint(equalTo: modeButton.leadingAnchor, constant: -6),
            engineButton.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),
            engineButton.widthAnchor.constraint(greaterThanOrEqualToConstant: 52),
            engineButton.heightAnchor.constraint(equalToConstant: 24),

            searchField.leadingAnchor.constraint(equalTo: iconView.trailingAnchor, constant: 10),
            searchField.trailingAnchor.constraint(equalTo: engineButton.leadingAnchor, constant: -10),
            searchField.centerYAnchor.constraint(equalTo: iconView.centerYAnchor),

            divider.leadingAnchor.constraint(equalTo: visual.leadingAnchor),
            divider.trailingAnchor.constraint(equalTo: visual.trailingAnchor),
            divider.topAnchor.constraint(equalTo: visual.topAnchor, constant: 56),
            divider.heightAnchor.constraint(equalToConstant: 1),

            listStack.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 8),
            listStack.trailingAnchor.constraint(equalTo: visual.trailingAnchor, constant: -8),
            listStack.topAnchor.constraint(equalTo: divider.bottomAnchor, constant: 6),

            footerLabel.leadingAnchor.constraint(equalTo: visual.leadingAnchor, constant: 14),
            footerLabel.bottomAnchor.constraint(equalTo: visual.bottomAnchor, constant: -9)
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

        let hotKeyID = EventHotKeyID(signature: OSType(0x4D535243), id: 1) // 'MSRC'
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
        refreshRows()

        // Position centered horizontally, upper-middle vertically on the screen with the mouse cursor
        let mouseLoc = NSEvent.mouseLocation
        let screen = NSScreen.screens.first(where: { NSMouseInRect(mouseLoc, $0.frame, false) }) ?? NSScreen.main ?? NSScreen.screens.first!
        let visibleFrame = screen.visibleFrame
        let panelSize = panel.frame.size
        let x = visibleFrame.midX - panelSize.width / 2
        let y = visibleFrame.maxY - panelSize.height - min(180, visibleFrame.height * 0.2)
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

        if let resolved = resolveInput(query, defaultEngineId: defaultEngineId) {
            let badgeText: String
            if resolved.isUrl {
                badgeText = "打开网址"
            } else if resolved.url.contains("gemini.google.com") {
                badgeText = "Gemini"
            } else if resolved.url.contains("chat.deepseek.com") {
                badgeText = "DeepSeek"
            } else {
                badgeText = "搜索"
            }
            newRows.append(RowItem(
                title: resolved.title,
                subtitle: resolved.url,
                badge: badgeText,
                url: resolved.url,
                rawInput: query,
                isUrl: resolved.isUrl,
                clipboardText: resolved.clipboardText
            ))
        }

        let hist = historyStore.search(query)
        for h in hist {
            if newRows.contains(where: { $0.url == h.url }) { continue }
            newRows.append(RowItem(
                title: h.input,
                subtitle: h.url,
                badge: "历史",
                url: h.url,
                rawInput: h.input,
                isUrl: h.isUrl,
                clipboardText: nil
            ))
            if newRows.count >= 7 { break }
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

        for (idx, item) in rows.enumerated() {
            let rowView = SuggestionRowView(title: item.title, subtitle: item.subtitle, badge: item.badge)
            rowView.isSelected = (idx == selectedIndex)
            rowView.onClick = { [weak self] in
                self?.selectedIndex = idx
                self?.executeSelected()
            }
            listStack.addArrangedSubview(rowView)
            rowView.widthAnchor.constraint(equalTo: listStack.widthAnchor).isActive = true
        }

        let listHeight: CGFloat = rows.isEmpty ? 0 : CGFloat(rows.count) * 46 + CGFloat(max(0, rows.count - 1)) * 4 + 12
        let targetHeight: CGFloat = 57 + listHeight + 28
        let oldFrame = panel.frame
        let deltaH = targetHeight - oldFrame.height
        panelHeightConstraint.constant = targetHeight
        if abs(deltaH) > 0.5 {
            panel.setFrame(NSRect(x: oldFrame.origin.x, y: oldFrame.origin.y - deltaH, width: oldFrame.width, height: targetHeight), display: true)
        }
    }

    private func updateSelectionHighlight() {
        for (idx, view) in listStack.arrangedSubviews.enumerated() {
            if let rowView = view as? SuggestionRowView {
                rowView.isSelected = (idx == selectedIndex)
            }
        }
    }

    private func executeSelected(invertAppMode: Bool = false) {
        let item: RowItem?
        if selectedIndex >= 0 && selectedIndex < rows.count {
            item = rows[selectedIndex]
        } else if let resolved = resolveInput(searchField.stringValue, defaultEngineId: defaultEngineId) {
            item = RowItem(title: resolved.title, subtitle: resolved.url, badge: "", url: resolved.url, rawInput: searchField.stringValue, isUrl: resolved.isUrl, clipboardText: resolved.clipboardText)
        } else {
            item = nil
        }

        guard let target = item else { return }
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
            if !rows.isEmpty {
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
