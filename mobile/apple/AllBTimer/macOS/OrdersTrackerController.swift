#if os(macOS)
import AppKit
import Combine
import os
import WebKit

/// When the app bundles the React tracker in `OrdersTracker/`, setup opens
/// it in a WKWebView. It uses the same page as the Windows app
/// (`ui/src/app/OrdersWindow.tsx`).
///
/// Lightweight by construction: the window, its web view and every WebKit
/// helper process exist only while the window is open; closing it tears the
/// whole stack down (script handlers removed, web view released) so no
/// WebContent process stays resident. The page never reaches the network:
/// a scheme handler serves the bundled folder (nothing outside it), the
/// data store is non-persistent, navigation is confined to the scheme, and
/// the clock, boundaries, theme, locale and deck prefs come from the app
/// over one reply message handler.
///
/// The timeline shares the app's disciplined clock (``SharedRemoteClock``,
/// the time the floating overlay draws): `clock` answers the raw synced UTC
/// plus the manual calibration, activations are stamped on the raw clock
/// (as on Windows), and a clock re-discipline is pushed to the page at once
/// (`clockChanged`, from ``SharedRemoteClock/didRealign``).
@MainActor
final class OrdersTrackerController: NSObject, ObservableObject {
    static let shared = OrdersTrackerController()

    nonisolated static let scheme = "nanaho-orders"
    nonisolated static let resourceFolder = "OrdersTracker"
    nonisolated static let prefsKey = "orders-prefs.v1"

    /// Without a bundled tracker folder, setup hides the button.
    nonisolated static var bundleRoot: URL? {
        guard let root = Bundle.main.resourceURL?.appendingPathComponent(resourceFolder, isDirectory: true)
        else { return nil }
        let index = root.appendingPathComponent("index.html")
        return FileManager.default.fileExists(atPath: index.path) ? root : nil
    }

    nonisolated static var isAvailable: Bool { bundleRoot != nil }

    @Published private(set) var isOpen = false

    private var window: NSWindow?
    private var webView: WKWebView?
    private var subscriptions = Set<AnyCancellable>()
    private var battleTime = ""
    private var timeZoneId = TimeZone.current.identifier
    /// The running match as the page handed it over (`packages/shared/src/orders/snapshot.ts`),
    /// kept from one window to the next while the app runs. Only the page reads it.
    private var keptMatch = ""

    /// Number of bootstrap requests made by the page, and the
    /// bundle files the scheme handler served.
    private(set) var bootstrapCount = 0
    private(set) var servedPaths: [String] = []
    private var files: BundleSchemeHandler?
    /// Hold the last web view weakly so closing the window can release it.
    private(set) weak var lastWebView: WKWebView?

    // MARK: Lifecycle

    /// `activate: false` orders the window front without taking focus.
    func show(battleTime: String, timeZoneId: String, activate: Bool = true) {
        guard let root = Self.bundleRoot else { return }
        self.battleTime = battleTime
        self.timeZoneId = timeZoneId
        if let window {
            pushBoundaries()
            present(window, activate: activate)
            return
        }

        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let files = BundleSchemeHandler(root: root, owner: self)
        self.files = files
        configuration.setURLSchemeHandler(files, forURLScheme: Self.scheme)
        configuration.userContentController.addScriptMessageHandler(
            ReplyHandler(owner: self), contentWorld: .page, name: "nanaho",
        )
        let webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 1280, height: 800), configuration: configuration)
        webView.navigationDelegate = self
        webView.allowsMagnification = false
        // The unpainted WebKit backing store must never cover the window.
        webView.setValue(false, forKey: "drawsBackground")
        webView.underPageBackgroundColor = Self.pageBackground
        webView.alphaValue = 0

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1280, height: 800),
            styleMask: [.titled, .closable, .miniaturizable, .resizable],
            backing: .buffered,
            defer: false,
        )
        // The desktop tracker's minimum: below it the palettes collapse and
        // the timeline's labels overlap.
        window.contentMinSize = NSSize(width: 1020, height: 640)
        window.isReleasedWhenClosed = false
        window.backgroundColor = Self.pageBackground
        window.delegate = self
        window.title = LocalizationManager.shared.t("menu_order_tracker")
        window.contentView = webView
        // AppKit keeps the frame in the app's own defaults, not `AppDefaults.store`: the unit
        // tests' window must neither read nor write the user's saved frame.
        if AppDefaults.underTests {
            window.center()
        } else {
            window.setFrameAutosaveName("NanahoOrdersTracker")
            if !window.setFrameUsingName("NanahoOrdersTracker") { window.center() }
        }
        self.window = window
        self.webView = webView
        lastWebView = webView

        observeHost()
        webView.load(URLRequest(url: Self.entryURL(theme: ThemeManager.shared.mode, locale: LocalizationManager.shared.locale)))
        present(window, activate: activate)
        isOpen = true
    }

    /// The page colour (ui/src/styles/tokens.css `--bg`), following the
    /// app's appearance: what the window shows before the page paints.
    nonisolated static let pageBackground = NSColor(name: nil) { appearance in
        appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            ? NSColor(SetupPalette(isDark: true).bg)
            : NSColor(SetupPalette(isDark: false).bg)
    }

    /// The page reads both before it asks the asynchronous bridge for settings: the head script
    /// the theme ahead of any CSS, the page its language for the first draw.
    static func entryURL(theme: ThemeManager.Mode, locale: AppLocale) -> URL {
        URL(string: "\(scheme)://tracker/index.html?theme=\(theme.rawValue)&locale=\(locale.rawValue)")!
    }

    private func present(_ window: NSWindow, activate: Bool) {
        if activate {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
        } else {
            window.orderBack(nil)
        }
    }

    /// Battle time / zone edits on the setup screen while the tracker is open.
    func update(battleTime: String?, timeZoneId: String) {
        guard window != nil, let battleTime else { return }
        guard battleTime != self.battleTime || timeZoneId != self.timeZoneId else { return }
        self.battleTime = battleTime
        self.timeZoneId = timeZoneId
        pushSettings()
        pushBoundaries()
    }

    func close() {
        window?.close()
    }

    private func teardown() {
        subscriptions.removeAll()
        files?.close()
        files = nil
        if let webView {
            // The content controller retains its handlers (and through them
            // this controller); drop them so the web view can be released.
            webView.configuration.userContentController.removeAllScriptMessageHandlers()
            webView.navigationDelegate = nil
            webView.stopLoading()
            webView.removeFromSuperview()
        }
        window?.contentView = nil
        window?.delegate = nil
        webView = nil
        window = nil
        bootstrapCount = 0
        servedPaths = []
        if isOpen { isOpen = false }
    }

    private func observeHost() {
        NotificationCenter.default.publisher(for: SharedRemoteClock.didRealign)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.push("clockChanged", [String: Any]()) }
            .store(in: &subscriptions)
        LocalizationManager.shared.$locale
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.window?.title = LocalizationManager.shared.t("menu_order_tracker")
                self.pushSettings()
            }
            .store(in: &subscriptions)
        ThemeManager.shared.$mode
            .dropFirst()
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in self?.pushSettings() }
            .store(in: &subscriptions)
        NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)
            .receive(on: RunLoop.main)
            .sink { [weak self] _ in
                guard let self else { return }
                self.timeZoneId = TimeZone.current.identifier
                self.pushBoundaries()
            }
            .store(in: &subscriptions)
    }

    // MARK: Host facts

    static func rawUtcMs() -> Int64 {
        SharedRemoteClock.shared.utcNs() / 1_000_000
    }

    /// The page's `Boundaries` (ui/src/lib/timer.ts) for the current battle,
    /// from the app's own timeline (the core rollover rule). The battle is the
    /// calibrated clock's, the zone's offset the raw one's.
    static func boundariesPayload(
        battleTime: String, timeZoneId: String, rawUtcMs: Int64, calibrationMs: Int64
    ) -> [String: Any] {
        let nowUtcMs = rawUtcMs + calibrationMs
        let timeline = SessionTimeline.cached(battleTime: battleTime, timeZoneId: timeZoneId)
        var start = timeline.battleStartUtcMs(nowUtcMs: nowUtcMs)
        // No resolvable battle (a sentinel): park it a day out rather than
        // hand the page an instant at the end of time.
        if start == .min || start == .max { start = nowUtcMs + 86_400_000 }
        let zone = TimeZone(identifier: timeZoneId) ?? .current
        let date = Date(timeIntervalSince1970: Double(rawUtcMs) / 1000)
        return [
            "battleTime": battleTime,
            "prepStartUtcMs": Double(start - 180_000),
            "battleStartUtcMs": Double(start),
            "battleEndUtcMs": Double(start + 900_000),
            "computedAtUtcMs": Double(nowUtcMs),
            "tzLabel": zone.abbreviation(for: date) ?? zone.identifier,
            "tzIana": zone.identifier,
            "tzOffsetMinutes": zone.secondsFromGMT(for: date) / 60,
            "detectedRegion": "auto",
        ]
    }

    private func boundaries() -> [String: Any] {
        Self.boundariesPayload(
            battleTime: battleTime, timeZoneId: timeZoneId, rawUtcMs: Self.rawUtcMs(),
            calibrationMs: SharedRemoteClock.shared.calibrationLeadMs)
    }

    /// An order's stamp: the raw clock and the battle it falls in, one reading.
    private func stamp() -> [String: Any] {
        let rawUtcMs = Self.rawUtcMs()
        return [
            "rawUtcMs": Double(rawUtcMs),
            "schedule": Self.boundariesPayload(
                battleTime: battleTime, timeZoneId: timeZoneId, rawUtcMs: rawUtcMs, calibrationMs: 0),
        ]
    }

    private func settingsPayload() -> [String: Any] {
        [
            "locale": LocalizationManager.shared.locale.rawValue,
            "theme": ThemeManager.shared.mode.rawValue,
            "battleTime": battleTime,
            "calibrationMs": Double(SharedRemoteClock.shared.calibrationLeadMs),
        ]
    }

    private func syncPayload() -> [String: Any] {
        let s = SharedRemoteClock.shared.status
        return [
            "state": NanahoCore.stateName(s.state.rawValue),
            "uncertaintyMs": s.uncertaintyMs,
            "lastGoodSyncAgeMs": s.lastGoodSyncAgeMs,
            "acceptedServers": [String](),
            "providerFamily": "auto",
            "kind": "auto",
        ]
    }

    /// One request from the tracker page to the native bridge.
    fileprivate func handle(method: String, args: Any?) -> Any? {
        switch method {
        case "clock":
            return [
                "rawUtcMs": Double(Self.rawUtcMs()),
                "calibrationMs": Double(SharedRemoteClock.shared.calibrationLeadMs),
            ]
        case "boundaries":
            return boundaries()
        case "stamp":
            return stamp()
        case "bootstrap":
            bootstrapCount += 1
            var payload = settingsPayload()
            payload["boundaries"] = boundaries()
            payload["sync"] = syncPayload()
            payload["prefs"] = AppDefaults.store.string(forKey: Self.prefsKey) ?? ""
            payload["match"] = keptMatch
            return payload
        case "savePrefs":
            // Bounded: the blob is two id lists (deck + 32 recents per side).
            guard let text = args as? String, text.utf8.count < 64 * 1024 else { return false }
            AppDefaults.store.set(text, forKey: Self.prefsKey)
            return true
        case "keepMatch":
            // Bounded: 200 undo steps of about 25 orders are 100 KB.
            guard let text = args as? String, text.utf8.count < 1024 * 1024 else { return false }
            keptMatch = text
            return true
        case "openExternal":
            guard let text = args as? String, let url = Self.allowedExternalURL(text) else { return false }
            NSWorkspace.shared.open(url)
            return true
        default:
            return nil
        }
    }

    /// The only external links the tracker opens are the order wiki pages
    /// (`wikiUrl` in ordersModel.ts); anything else is refused. The whole text
    /// is matched, so no port, user, query, fragment or path trick gets past
    /// a URL parser (`order_page` in the desktop's commands.rs).
    nonisolated static func allowedExternalURL(_ text: String) -> URL? {
        guard text.wholeMatch(of: #/https://allbdb\.com/order_[1-9][0-9]{0,8}/?/#) != nil else { return nil }
        return URL(string: text)
    }

    // MARK: Pushes

    private func push(_ event: String, _ payload: Any) {
        guard let webView,
              let data = try? JSONSerialization.data(withJSONObject: ["e": event, "p": payload]),
              let json = String(data: data, encoding: .utf8)
        else { return }
        webView.evaluateJavaScript(
            "(function(m){window.__nanahoMac&&window.__nanahoMac.push(m.e,m.p)})(\(json))",
            completionHandler: nil,
        )
    }

    private func pushSettings() { push("settingsChanged", settingsPayload()) }
    private func pushBoundaries() { push("boundariesChanged", boundaries()) }

    fileprivate func noteServed(_ path: String) { servedPaths.append(path) }
}

extension OrdersTrackerController: NSWindowDelegate {
    func windowWillClose(_ notification: Notification) {
        teardown()
    }
}

extension OrdersTrackerController: WKNavigationDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void,
    ) {
        decisionHandler(navigationAction.request.url?.scheme == Self.scheme ? .allow : .cancel)
    }

    func webView(_ webView: WKWebView, didStartProvisionalNavigation navigation: WKNavigation!) {
        webView.alphaValue = 0
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        // Flush styles in the content process before revealing it. Occluded
        // windows can suspend rAF, so never gate this on an animation frame.
        webView.evaluateJavaScript("getComputedStyle(document.documentElement).backgroundColor") {
            [weak self, weak webView] _, _ in
            guard let webView, self?.webView === webView, !webView.isLoading else { return }
            webView.alphaValue = 1
        }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        // The page comes back to the match it last handed over.
        webView.alphaValue = 0
        webView.load(URLRequest(url: Self.entryURL(theme: ThemeManager.shared.mode, locale: LocalizationManager.shared.locale)))
    }
}

/// Weak proxy: `WKUserContentController` retains its handlers strongly.
private final class ReplyHandler: NSObject, WKScriptMessageHandlerWithReply {
    weak var owner: OrdersTrackerController?

    init(owner: OrdersTrackerController) { self.owner = owner }

    @MainActor
    func userContentController(
        _ userContentController: WKUserContentController,
        didReceive message: WKScriptMessage,
        replyHandler: @escaping @MainActor @Sendable (Any?, String?) -> Void,
    ) {
        guard let body = message.body as? [String: Any], let method = body["method"] as? String else {
            replyHandler(nil, "bad request")
            return
        }
        guard let owner else {
            replyHandler(nil, "closed")
            return
        }
        if let value = owner.handle(method: method, args: body["args"]) {
            replyHandler(value, nil)
        } else {
            replyHandler(nil, "unknown method")
        }
    }
}

/// Serves `nanaho-orders://tracker/<path>` from the bundled folder and
/// nothing else (no path may resolve outside the root). Files are read off the
/// main thread: WebKit asks for about a hundred at once while the window opens
/// and more while the palettes scroll, and the main thread carries the scroll.
@MainActor
final class BundleSchemeHandler: NSObject, WKURLSchemeHandler {
    private let root: URL
    private weak var owner: OrdersTrackerController?
    private nonisolated static let queue = DispatchQueue(label: "nanaho-orders-files", qos: .userInitiated)
    private let read: @Sendable (URL) -> Data?
    private var closed = false

    /// One request. It holds WebKit's task until answered or stopped (answering a stopped one is
    /// an exception), so no other request can take the task's address while its read is under way.
    private final class Request: @unchecked Sendable {
        /// Main thread only.
        var task: (any WKURLSchemeTask)?
        private let dropped = OSAllocatedUnfairLock(initialState: false)
        init(_ task: any WKURLSchemeTask) { self.task = task }
        var isDropped: Bool { dropped.withLock { $0 } }
        func drop() {
            task = nil
            dropped.withLock { $0 = true }
        }
    }
    private var waiting: [ObjectIdentifier: Request] = [:]

    init(root: URL, owner: OrdersTrackerController?, read: @escaping @Sendable (URL) -> Data? = { try? Data(contentsOf: $0) }) {
        self.root = root.standardizedFileURL
        self.owner = owner
        self.read = read
    }

    /// The window closed: nothing more is answered, and reads still queued never reach the disk
    /// (a tracker opened again at once does not wait behind them).
    func close() {
        closed = true
        waiting.values.forEach { $0.drop() }
        waiting = [:]
    }

    /// The file a request path maps to, or nil when it would leave the root.
    nonisolated static func resolve(root: URL, path: String) -> URL? {
        var rel = path.removingPercentEncoding ?? path
        while rel.hasPrefix("/") { rel.removeFirst() }
        if rel.isEmpty { rel = "index.html" }
        let base = root.standardizedFileURL
        let file = base.appendingPathComponent(rel).standardizedFileURL
        let basePath = base.path.hasSuffix("/") ? base.path : base.path + "/"
        guard file.path.hasPrefix(basePath) else { return nil }
        return file
    }

    nonisolated static func mimeType(for url: URL) -> String {
        switch url.pathExtension.lowercased() {
        case "html": return "text/html"
        case "js", "mjs": return "text/javascript"
        case "css": return "text/css"
        case "json": return "application/json"
        case "woff2": return "font/woff2"
        case "woff": return "font/woff"
        case "ttf": return "font/ttf"
        case "png": return "image/png"
        case "jpg", "jpeg": return "image/jpeg"
        case "svg": return "image/svg+xml"
        case "webp": return "image/webp"
        case "wasm": return "application/wasm"
        default: return "application/octet-stream"
        }
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard !closed else { return }
        let request = Request(urlSchemeTask)
        waiting[ObjectIdentifier(urlSchemeTask)] = request
        let url = urlSchemeTask.request.url ?? root
        let root = root, read = read
        Self.queue.async { [weak self] in
            guard !request.isDropped else { return }
            let file = Self.resolve(root: root, path: url.path)
            let data = file.flatMap(read)
            let headers = file.map { ["Content-Type": Self.mimeType(for: $0), "Content-Length": String(data?.count ?? 0), "Cache-Control": "no-store"] }
            DispatchQueue.main.async { self?.answer(request, url: url, data: data, headers: data == nil ? [:] : headers ?? [:]) }
        }
    }

    private func answer(_ request: Request, url: URL, data: Data?, headers: [String: String]) {
        guard let task = request.task else { return }
        waiting[ObjectIdentifier(task)] = nil
        request.task = nil
        let response = HTTPURLResponse(
            url: url, statusCode: data == nil ? 404 : 200, httpVersion: "HTTP/1.1", headerFields: headers,
        )!
        task.didReceive(response)
        task.didReceive(data ?? Data())
        task.didFinish()
        if data != nil { owner?.noteServed(url.path) }
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {
        waiting.removeValue(forKey: ObjectIdentifier(urlSchemeTask))?.drop()
    }
}
#endif
