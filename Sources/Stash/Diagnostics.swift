import MetricKit
import SwiftUI

/// The only representation allowed into an export or a network request.
struct DiagnosticTotals: Codable, Equatable, Sendable {
    var launches = 0
    var captures = 0
    var recordings = 0
    var translations = 0
    var pastes = 0
    var crashes = 0

    func data() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }
}

@MainActor
final class Diagnostics: NSObject, ObservableObject, MXMetricManagerSubscriber {
    enum Event { case launch, capture, recording, translation, paste }

    static let shared = Diagnostics(defaults: .standard, subscribe: true)
    static func record(_ event: Event) { shared.count(event) }

    private let defaults: UserDefaults
    private let subscribe: Bool
    private let enabledKey = "diagnostics.enabled"
    private let totalsKey = "diagnostics.totals"
    // Local watermark only. Never include timestamps in the exported counters.
    private let watermarkKey = "diagnostics.since"
    @Published private(set) var enabled: Bool
    @Published private(set) var totals = DiagnosticTotals()

    init(defaults: UserDefaults, subscribe: Bool) {
        self.defaults = defaults
        self.subscribe = subscribe
        enabled = defaults.bool(forKey: enabledKey)
        super.init()
        if enabled {
            if let data = defaults.data(forKey: totalsKey),
               let saved = try? JSONDecoder().decode(DiagnosticTotals.self, from: data) {
                totals = saved
            }
            if defaults.object(forKey: watermarkKey) == nil { defaults.set(Date(), forKey: watermarkKey) }
            if subscribe { MXMetricManager.shared.add(self) }
        }
    }

    func setEnabled(_ value: Bool) {
        guard value != enabled else { return }
        enabled = value
        defaults.set(value, forKey: enabledKey)
        clear()
        if subscribe {
            if value { MXMetricManager.shared.add(self) }
            else { MXMetricManager.shared.remove(self) }
        }
    }

    func clear() {
        totals = DiagnosticTotals()
        defaults.removeObject(forKey: totalsKey)
        if enabled { defaults.set(Date(), forKey: watermarkKey) }
        else { defaults.removeObject(forKey: watermarkKey) }
    }

    func count(_ event: Event) {
        guard enabled else { return }
        switch event {
        case .launch: totals.launches += 1
        case .capture: totals.captures += 1
        case .recording: totals.recordings += 1
        case .translation: totals.translations += 1
        case .paste: totals.pastes += 1
        }
        persist()
    }

    private func persist() {
        if let data = try? totals.data() { defaults.set(data, forKey: totalsKey) }
    }

    nonisolated func didReceive(_ payloads: [MXDiagnosticPayload]) {
        // Only the number of crashes and the coverage window leave this callback.
        // Never serialize a diagnostic, inspect its stack or query historic reports.
        let batches = payloads.map { ($0.timeStampBegin, $0.timeStampEnd, $0.crashDiagnostics?.count ?? 0) }
        Task { @MainActor [weak self] in
            for batch in batches.sorted(by: { $0.1 < $1.1 }) {
                self?.addCrashes(batch.2, from: batch.0, to: batch.1)
            }
        }
    }

    func addCrashes(_ count: Int, from start: Date, to end: Date) {
        guard enabled, count > 0,
              let watermark = defaults.object(forKey: watermarkKey) as? Date,
              start >= watermark, end > watermark, end >= start else { return }
        totals.crashes += count
        defaults.set(end, forKey: watermarkKey)
        persist()
    }
}

private final class DiagnosticDestinationOnly: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

enum DiagnosticDelivery {
    static func destination(_ raw: String) -> URL? {
        guard let components = URLComponents(string: raw, encodingInvalidCharacters: false),
              components.scheme?.lowercased() == "https", let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil,
              components.fragment == nil, (1...65535).contains(components.port ?? 443)
        else { return nil }
        return components.url
    }

    static func send(_ report: DiagnosticTotals, to url: URL,
                     configuration: URLSessionConfiguration = .ephemeral) async throws {
        guard destination(url.absoluteString) == url else { throw URLError(.badURL) }
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        let session = URLSession(configuration: configuration, delegate: DiagnosticDestinationOnly(),
                                 delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Stash", forHTTPHeaderField: "User-Agent")
        request.httpBody = try report.data()
        try Task.checkCancellation()
        let (_, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode)
        else { throw URLError(.badServerResponse) }
    }
}

private typealias DiagnosticState<Value> = State<Value>

struct DiagnosticsView: View {
    @ObservedObject private var store = Diagnostics.shared
    @DiagnosticState private var preview = false
    @DiagnosticState private var report = DiagnosticTotals()

    var body: some View {
        Section {
            Toggle(L("Count actions and crashes on this Mac", "在本机统计操作和崩溃次数"),
                   isOn: Binding(get: { store.enabled }, set: store.setEnabled))
            if store.enabled {
                LabeledContent(L("Counts", "计数")) {
                    Button(L("Review…", "查看…")) {
                        report = store.totals
                        preview = true
                    }
                    Button(L("Reset", "清空"), action: store.clear)
                }
            }
        } header: {
            Text(L("Diagnostics", "诊断"))
        } footer: {
            Text(L("Totals only, never uploaded. Turning this off clears them.", "只记汇总次数，不会上传。关闭即清空。"))
                .font(Ink.detailFont).foregroundStyle(Ink.muted)
        }
        .sheet(isPresented: $preview) {
            DiagnosticPreview(report: report)
        }
    }
}

struct DiagnosticPreview: View {
    let report: DiagnosticTotals
    @Environment(\.dismiss) private var dismiss
    @DiagnosticState private var endpoint = ""
    @DiagnosticState private var confirmation = false
    @DiagnosticState private var status = ""
    @DiagnosticState private var sending: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(L("Local diagnostic totals", "本机诊断汇总")).font(Ink.titleFont)
            Text(L("Counts of launches, captures, recordings, translations, pastes and crashes.",
                   "启动、截图、录屏、翻译、粘贴和崩溃的次数。"))
                .fixedSize(horizontal: false, vertical: true)
            if let data = try? report.data() {
                Text(String(decoding: data, as: UTF8.self))
                    .font(Ink.codeFont).textSelection(.enabled)
                    .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                    .background(Ink.card, in: RoundedRectangle(cornerRadius: Ink.controlRadius))
            }
            Text(L("To report a problem, export the counts and attach the file to a GitHub issue.",
                   "如需反馈问题，请导出计数并将文件附加到 GitHub 议题中。"))
                .font(Ink.detailFont).foregroundStyle(Ink.muted)
                .fixedSize(horizontal: false, vertical: true)
            DisclosureGroup(L("Send to your own server", "发送到自己的服务器")) {
                VStack(alignment: .leading, spacing: 8) {
                    TextField(L("HTTPS endpoint", "HTTPS 接收地址"), text: $endpoint)
                        .textFieldStyle(.roundedBorder)
                        .disabled(sending != nil)
                    Text(L("Only send to a server you trust. The server sees your network address. No credentials, query or fragment are allowed.",
                           "只向可信服务发送，对方可见你的网络地址。网址不能附带凭据、查询参数或片段。"))
                        .font(Ink.detailFont).foregroundStyle(Ink.muted)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button(L("Send…", "发送…")) { confirmation = true }
                            .disabled(DiagnosticDelivery.destination(endpoint) == nil || sending != nil)
                        if sending != nil { ProgressView().controlSize(.small) }
                    }
                }.padding(.top, 6)
            }
            if !status.isEmpty { Text(status) }
            HStack {
                Button(L("Export JSON…", "导出 JSON…"), action: export)
                Link(L("Report a problem", "反馈问题"),
                     destination: URL(string: "https://github.com/hedeqiang/stash/issues/new/choose")!)
                Spacer()
                Button(L("Done", "完成")) { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .font(Ink.bodyFont).foregroundStyle(Ink.text)
        .frame(width: 475).padding(24).background(Ink.base).tint(Ink.accent)
        .alert(L("Send these counts once?", "确认单次发送这些计数？"), isPresented: $confirmation) {
            Button(L("Cancel", "取消"), role: .cancel) {}
            Button(L("Send once", "发送一次"), action: send)
        } message: { Text(verbatim: endpoint) }
        .onDisappear { sending?.cancel() }
    }

    private func export() {
        let dialog = NSSavePanel()
        dialog.allowedContentTypes = [.json]
        dialog.nameFieldStringValue = "Stash-counts.json"
        guard dialog.runModal() == .OK, let url = dialog.url else { return }
        do {
            try report.data().write(to: url, options: .atomic)
            status = L("Report exported.", "报告已导出。")
        } catch { status = L("Export failed.", "导出失败。") }
    }

    private func send() {
        guard Diagnostics.shared.enabled, sending == nil, let url = DiagnosticDelivery.destination(endpoint) else { return }
        sending = Task {
            defer { sending = nil }
            do {
                try await DiagnosticDelivery.send(report, to: url)
                status = L("Report sent.", "报告已发送。")
            } catch { status = L("Could not send report.", "发送失败。") }
        }
    }
}
