import Combine
import SwiftUI

extension Entry {
    // Clipboard titles and HTML descriptions may echo a URL, including its
    // credentials or signed parameters. Never fall back to the raw address.
    static func safeLabel(_ value: String?) -> String? {
        guard let value else { return nil }
        let text = value.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let decoded = text.removingPercentEncoding ?? text
        guard !text.isEmpty, !decoded.contains("://"), !decoded.contains("@"),
              decoded.range(of: #"\?\S"#, options: .regularExpression) == nil else { return nil }
        return text
    }

    var webURL: URL? {
        guard kind == .link,
              let url = URL(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              ["https", "http"].contains(url.scheme?.lowercased()),
              let host = url.host, !host.isEmpty,
              host.rangeOfCharacter(from: CharacterSet(charactersIn: "@/?#\\%")
                .union(.whitespacesAndNewlines).union(.controlCharacters)) == nil else { return nil }
        return url
    }

    var previewAddress: String {
        guard let url = webURL, var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return "" }
        parts.user = nil
        parts.password = nil
        parts.query = nil
        parts.fragment = nil
        let truncated = url.query != nil || url.fragment != nil
        return (parts.string ?? url.host ?? "") + (truncated ? " …" : "")
    }

    // A last component such as "42" is ambiguous. Only expand known public
    // URL shapes, never arbitrary parent paths that may carry private tokens.
    static func repositoryReference(_ url: URL) -> String? {
        guard url.user == nil, url.password == nil,
              let host = url.host?.lowercased(), ["github.com", "www.github.com"].contains(host)
        else { return nil }
        let path = url.path(percentEncoded: true)
        guard path.hasPrefix("/") else { return nil }
        var parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false)
        if parts.last?.isEmpty == true { parts.removeLast() }
        guard parts.count == 2 || parts.count == 4,
              parts[0].wholeMatch(of: #/[A-Za-z0-9-]{1,39}/#) != nil,
              parts[1].wholeMatch(of: #/[A-Za-z0-9._-]{1,100}/#) != nil,
              parts[1] != ".", parts[1] != ".."
        else { return nil }
        let repo = "\(parts[0])/\(parts[1])"
        if parts.count == 2 { return repo }
        guard parts[3].wholeMatch(of: #/[1-9][0-9]{0,9}/#) != nil else { return nil }
        let kind: String
        switch parts[2] {
        case "issues": kind = "Issue"
        case "pull": kind = "PR"
        case "discussions": kind = L("Discussion", "讨论")
        default: return nil
        }
        return "\(repo) · \(kind) #\(parts[3])"
    }
}

/// One in-memory cache per history. Only the main app opts in to requests.
@MainActor
final class LinkPreviews: ObservableObject {
    enum State {
        case loading, loaded(LinkMetadata), failed
    }
    private struct Row {
        let url: URL
        let state: State
        let previous: LinkMetadata?

        var metadata: LinkMetadata? {
            if case .loaded(let page) = state { return page }
            return previous
        }
    }
    private struct Job {
        let id: UUID
        let url: URL
        let token = UUID()
        var viewers = Set<UUID>()
    }
    typealias Loader = @MainActor (URL) async throws -> LinkMetadata
    private static let preference = "automaticLinkPreviews"
    private var defaults: UserDefaults?
    private var loader: Loader?
    private var waiting = [Job]()
    private var running = [UUID: (token: UUID, task: Task<Void, Never>)]()
    private var completed = [UUID]()
    @Published private var rows = [UUID: Row]()
    @Published private(set) var automatic = false
    let searchChanged = PassthroughSubject<Void, Never>()
    private var labels = [UUID: String]()

    // Network metadata has the same lifetime as its preview. Only matching IDs
    // go to SQLite, keeping the page title and summary out of the history file.
    func matches(_ query: String) -> [UUID] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !term.isEmpty else { return [] }
        return labels.compactMap { $0.value.contains(term) ? $0.key : nil }
    }

    func connect(_ defaults: UserDefaults, loader: @escaping Loader = { try await LinkMetadataLoader.load($0) }) {
        self.defaults = defaults
        self.loader = loader
        automatic = defaults.bool(forKey: Self.preference)
    }

    func setAutomatic(_ value: Bool) {
        guard let defaults else { return }
        if !value { clear() }
        defaults.set(value, forKey: Self.preference)
        automatic = value
    }

    var connected: Bool { loader != nil }

    func canRequest(_ item: Entry) -> Bool {
        guard loader != nil, let url = item.webURL else { return false }
        return LinkMetadataLoader.canLoad(url)
    }

    func state(for item: Entry) -> State? {
        guard let row = rows[item.id], row.url == item.webURL else { return nil }
        return row.state
    }

    func metadata(for item: Entry) -> LinkMetadata? {
        guard let row = rows[item.id], row.url == item.webURL else { return nil }
        return row.metadata
    }

    func failureMessage(for item: Entry) -> String {
        metadata(for: item) == nil
            ? L("No preview available. You can still copy the link.", "未能获取预览，仍可复制链接。")
            : L("Refresh failed. Showing the previous preview.", "刷新失败，保留上次预览。")
    }

    func request(_ item: Entry, manual: Bool = false, viewer: UUID? = nil) {
        guard canRequest(item), let url = item.webURL else { return }
        if case .loading = state(for: item) { return }
        // Queries can contain invite links and signed parameters. Even with
        // automatic previews on, only visit these after an explicit click.
        if !manual {
            guard automatic, url.query == nil, url.fragment == nil,
                  state(for: item) == nil else { return }
            if let index = waiting.firstIndex(where: { $0.id == item.id && $0.url == url }) {
                if let viewer { waiting[index].viewers.insert(viewer) }
                return
            }
            guard waiting.count < 48 else { return }
        }
        // Keep the last successful result searchable while the same page
        // refreshes. A different address must never reuse its predecessor.
        let previous = metadata(for: item)
        if previous == nil { remove(item.id) }
        var job = Job(id: item.id, url: url)
        if manual {
            rows[item.id] = Row(url: url, state: .loading, previous: previous)
            waiting.insert(job, at: 0)
        } else {
            // Queue silently so an explicit request can take priority before loading starts.
            if let viewer { job.viewers.insert(viewer) }
            waiting.append(job)
        }
        drain()
    }

    func hide(_ id: UUID, viewer: UUID) {
        guard let index = waiting.firstIndex(where: { $0.id == id }),
              waiting[index].viewers.remove(viewer) != nil, waiting[index].viewers.isEmpty else { return }
        waiting.remove(at: index)
    }

    private func drain() {
        guard let loader else { return }
        while running.count < 3, !waiting.isEmpty {
            let job = waiting.removeFirst()
            if rows[job.id] == nil {
                rows[job.id] = Row(url: job.url, state: .loading, previous: nil)
            }
            let task = Task { [weak self] in
                guard !Task.isCancelled else { return }
                let result = try? await loader(job.url)
                guard let self, !Task.isCancelled, self.running[job.id]?.token == job.token else { return }
                self.running[job.id] = nil
                let page = result == LinkMetadata() ? nil : result
                let previous = page == nil ? self.rows[job.id]?.metadata : nil
                self.rows[job.id] = Row(url: job.url, state: page.map(State.loaded) ?? .failed,
                                        previous: previous)
                self.completed.removeAll { $0 == job.id }
                self.completed.append(job.id)
                if let page {
                    let text = [page.title, page.summary].compactMap(Entry.safeLabel)
                        .joined(separator: "\n").lowercased()
                    self.labels[job.id] = text.isEmpty ? nil : text
                }
                self.trimCache()
                self.searchChanged.send()
                self.drain()
            }
            running[job.id] = (job.token, task)
        }
    }

    private func trimCache() {
        var bytes = 0
        var retained = 0
        for id in completed.reversed() {
            if let value = rows[id]?.metadata {
                bytes += (value.image?.count ?? 0) + (value.icon?.count ?? 0)
            }
            if bytes > 12 * 1024 * 1024 || retained == 64 { break }
            retained += 1
        }
        for id in completed.prefix(completed.count - retained) {
            if let row = rows[id], case .loading = row.state {
                rows[id] = Row(url: row.url, state: .loading, previous: nil)
            } else {
                rows[id] = nil
            }
            labels[id] = nil
        }
        completed.removeFirst(completed.count - retained)
    }

    private func remove(_ id: UUID) {
        running.removeValue(forKey: id)?.task.cancel()
        waiting.removeAll { $0.id == id }
        completed.removeAll { $0 == id }
        if rows[id] != nil { rows[id] = nil }
        if labels.removeValue(forKey: id) != nil { searchChanged.send() }
    }

    func discard(_ ids: Set<UUID>) {
        waiting.removeAll { ids.contains($0.id) }
        for id in ids where rows[id] != nil { remove(id) }
        drain()
    }

    func clear() {
        for job in running.values { job.task.cancel() }
        running.removeAll()
        waiting.removeAll()
        completed.removeAll()
        rows.removeAll()
        labels.removeAll()
        searchChanged.send()
    }

    deinit { for job in running.values { job.task.cancel() } }
}

struct WebPreview: View {
    let item: Entry
    let layout: LinkCardLayout
    @ObservedObject var previews: LinkPreviews

    var body: some View {
        let loading = if case .loading = previews.state(for: item) { true } else { false }
        LinkCard(item: item, metadata: previews.metadata(for: item), layout: layout, loading: loading)
            .equatable()
            .background {
                if previews.automatic && previews.canRequest(item) {
                    VisibleLink(item: item, previews: previews).allowsHitTesting(false)
                }
            }
    }
}

// SwiftUI can keep both the Shelf and Library alive after orderOut. Do not
// visit a copied address just because a hidden window recomputes its body.
private struct VisibleLink: NSViewRepresentable {
    let item: Entry
    let previews: LinkPreviews
    func makeNSView(context: Context) -> Probe { Probe() }

    func updateNSView(_ view: Probe, context: Context) {
        guard view.item?.id != item.id || view.item?.text != item.text else { return }
        view.withdraw()
        view.previews = previews
        view.item = item
        view.schedule()
    }

    static func dismantleNSView(_ view: Probe, coordinator: ()) {
        view.withdraw()
        view.item = nil
    }

    final class Probe: NSView {
        private let viewer = UUID()
        weak var previews: LinkPreviews?
        var item: Entry?
        private var wasVisible = false
        private var scheduled = false

        func withdraw() {
            if wasVisible, let item { previews?.hide(item.id, viewer: viewer) }
            wasVisible = false
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            NotificationCenter.default.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
            withdraw()
            guard let window else { return }
            NotificationCenter.default.addObserver(self, selector: #selector(occlusionChanged(_:)),
                name: NSWindow.didChangeOcclusionStateNotification, object: window)
            schedule()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            schedule()
        }

        @objc private func occlusionChanged(_ notification: Notification) {
            if window?.occlusionState.contains(.visible) == true { schedule() }
            else { withdraw() }
        }

        func schedule() {
            guard !scheduled else { return }
            scheduled = true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                scheduled = false
                guard let window, window.isVisible, window.occlusionState.contains(.visible),
                      !isHiddenOrHasHiddenAncestor, !visibleRect.isEmpty, let item else { withdraw(); return }
                guard !wasVisible else { return }
                wasVisible = true
                previews?.request(item, viewer: viewer)
            }
        }
    }
}

struct LinkCaption {
    let host: String
    let title: String?
    var label: String { [title, host].compactMap { $0 }.joined(separator: " · ") }

    init(item: Entry, metadata: LinkMetadata?) {
        let raw = item.webURL?.host?.lowercased() ?? ""
        let domain = raw.hasPrefix("www.") ? String(raw.dropFirst(4)) : raw
        host = domain.isEmpty ? L("Website", "网页") : domain
        var name = Entry.safeLabel(metadata?.title) ?? Entry.safeLabel(item.displayTitle)
        // A verbatim repository title repeats the domain. Keep any description
        // the author added after the repository name.
        if name?.hasPrefix("GitHub - ") == true, let url = item.webURL,
           let repo = Entry.repositoryReference(url), name == "GitHub - \(repo)" {
            name = repo
        }
        title = name?.lowercased() == domain || name?.lowercased() == raw ? nil : name
    }
}

struct CardDescription: ViewModifier {
    let item: Entry
    @ObservedObject var previews: LinkPreviews
    var queueIndex: Int?

    var label: String {
        let title = item.kind == .link
            ? LinkCaption(item: item, metadata: previews.metadata(for: item)).label
            : item.displayTitle
        return "\(item.kind.title) · \(title) · \(item.source)"
    }

    var status: String {
        var parts = [String]()
        if item.favorite { parts.append(L("Favorite", "已收藏")) }
        if let queueIndex { parts.append(L("Queue position \(queueIndex + 1)", "队列第 \(queueIndex + 1) 项")) }
        let preview = previewStatus
        if !preview.isEmpty { parts.append(preview) }
        return parts.joined(separator: " · ")
    }

    private var previewStatus: String {
        guard item.kind == .link else { return "" }
        switch previews.state(for: item) {
        case .loading: return L("Loading preview", "正在加载预览")
        case .failed: return previews.failureMessage(for: item)
        default: return ""
        }
    }

    func body(content: Content) -> some View {
        content.accessibilityLabel(Text(verbatim: label)).accessibilityValue(Text(verbatim: status))
    }
}

struct WebTitle: View {
    let item: Entry
    @ObservedObject var previews: LinkPreviews
    var body: some View {
        let caption = LinkCaption(item: item, metadata: previews.metadata(for: item))
        let title = caption.title ?? caption.host
        Text(verbatim: title).help(title)
    }
}

struct WebPreviewButton: View {
    let item: Entry
    @ObservedObject var previews: LinkPreviews
    var inShelf = false

    @ViewBuilder var body: some View {
        if previews.canRequest(item) {
            let state = previews.state(for: item)
            let title = switch state {
            case .loaded: L("Refresh preview", "刷新预览")
            case .loading: L("Loading preview…", "正在加载预览…")
            case .failed: L("Retry preview", "重新加载预览")
            case nil: L("Load web preview", "联网加载预览")
            }
            let busy = if case .loading = state { true } else { false }
            Button { previews.request(item, manual: true) } label: {
                if inShelf {
                    HStack(spacing: 4) {
                        Text("⌘ R").fontWeight(.semibold).foregroundStyle(Ink.text)
                        Text(title).foregroundStyle(Ink.link)
                    }.fixedSize()
                } else { Text(title) }
            }
            .disabled(busy)
            .accessibilityLabel(title)
            .help(L("⌘R · Visit this page and its image hosts to get a title and cover.",
                    "⌘R · 访问该网页和图片来源，获取标题和封面。"))
        }
    }
}

struct WebActions: View {
    let item: Entry
    @ObservedObject var previews: LinkPreviews
    var inline = false

    @ViewBuilder var body: some View {
        if previews.connected, let url = item.webURL, url.user == nil, url.password == nil {
            if inline {
                HStack(spacing: 12) {
                    WebPreviewButton(item: item, previews: previews)
                    Button(L("Open in browser", "浏览器打开")) { NSWorkspace.shared.open(url) }
                }.buttonStyle(.link).foregroundStyle(Ink.link).font(.system(size: 12, weight: .medium))
                if case .failed = previews.state(for: item) {
                    Text(previews.failureMessage(for: item))
                        .font(.caption).foregroundStyle(.secondary)
                }
            } else {
                WebPreviewButton(item: item, previews: previews)
                Button(L("Open in browser", "浏览器打开")) { NSWorkspace.shared.open(url) }
            }
        }
    }
}

struct WebPreviewSettings: View {
    @ObservedObject var previews: LinkPreviews
    var body: some View {
        Section(L("Link previews", "链接预览")) {
            Toggle(L("Automatically load web previews", "自动联网加载网页预览"),
                   isOn: Binding(get: { previews.automatic }, set: previews.setAutomatic))
            Text(L("Off by default. Cards use local titles. When on, visible HTTPS links may contact websites and image hosts. Links with queries or fragments still require a click. Previews stay in memory only.",
                   "默认使用本地标题。开启后，显示 HTTPS 链接时会访问网页和图片来源。含查询参数或片段的链接仍需手动加载。预览仅保留在内存中。"))
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(L("Clear web previews", "清除网页预览")) { previews.clear() }
        }
    }
}
