import AppKit
import LinkPresentation
import Network
import SwiftUI
import UniformTypeIdentifiers
import WebKit

/// Título e imagem de uma página (o mesmo recurso da prévia de links do app Mensagens). Portado da Prancheta.
enum LinkMetadata {
    struct Result: Sendable {
        var title: String?
        var image: Data?
    }

    static func fetch(_ url: URL) async -> Result {
        let provider = LPMetadataProvider()
        provider.timeout = 10
        provider.shouldFetchSubresources = true
        let metadata = try? await provider.startFetchingMetadata(for: url)
        let raw = await imageData(metadata?.imageProvider ?? metadata?.iconProvider)
        let image = await ClipOCR.offMain { raw.flatMap { ClipImage.thumbnail($0, maxPixels: 640) } }
        return Result(title: metadata?.title.map { String($0.prefix(300)) }, image: image)
    }

    private static func imageData(_ provider: NSItemProvider?) async -> Data? {
        guard let provider else { return nil }
        return await withCheckedContinuation { continuation in
            provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                continuation.resume(returning: data)
            }
        }
    }

    /// O endereço que pode ser visitado sozinho, sem os parâmetros de rastreio. `nil` = fica sem prévia.
    static func url(for item: ClipItem) -> URL? {
        guard item.kind == .link, item.sensitive == nil else { return nil }
        let text = item.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let original = URL(string: text), LinkSafety.shouldFetchPreview(original) else { return nil }
        guard let clean = LinkCleaner.clean(text).flatMap(URL.init(string:)) else { return original }
        return LinkSafety.shouldFetchPreview(clean) ? clean : nil
    }
}

/// A página dentro da prévia grande: sessão sem cookies, só pelo `PreviewNetwork` e só depois de você aceitar.
/// Portado da Prancheta.
@MainActor
final class InteractiveLinkPreview: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    static let timeout: Duration = .seconds(10)
    enum Phase: Equatable {
        case local, consent, loading, ready, failed(String)
    }

    @Published private(set) var phase = Phase.local
    @Published private(set) var page: WKWebView?
    @Published private(set) var displayedHost: String?
    private var work: Task<Void, Never>?
    private var deadline: Task<Void, Never>?
    private var network: PreviewNetwork?
    private var selected: UUID?
    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) { self.defaults = defaults }

    /// `nil` = ainda não escolheu. Sem a prévia de links ligada, é não.
    private var choice: Bool? {
        defaults.bool(forKey: Pref.clipboardLinkPreviews)
            ? defaults.object(forKey: Pref.clipboardLinkInteractive) as? Bool : false
    }

    /// O endereço que a prévia interativa abriria: só HTTPS.
    func eligible(_ item: ClipItem) -> URL? {
        guard defaults.bool(forKey: Pref.clipboardLinkPreviews), let url = LinkMetadata.url(for: item),
              var parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        if parts.scheme?.lowercased() == "http" {
            if parts.port == 80 { parts.port = nil }
            parts.scheme = "https"
        }
        guard let secure = parts.url, Self.allows(secure) else { return nil }
        return secure
    }

    func choose(_ allowed: Bool, for item: ClipItem) {
        defaults.set(allowed, forKey: Pref.clipboardLinkInteractive)
        selected = nil
        select(item)
    }

    /// Meio segundo parado no link antes de visitar: passar pelas setas não abre nada.
    func select(_ item: ClipItem) {
        guard selected != item.id else { return }
        stop()
        selected = item.id
        guard let url = eligible(item), choice != false else { return }
        guard choice == true else { phase = .consent; return }
        phase = .loading
        work = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            await self?.load(url)
        }
    }

    private func load(_ url: URL) async {
        deadline = Task { [weak self] in
            try? await Task.sleep(for: Self.timeout)
            if !Task.isCancelled, self?.phase == .loading { self?.fail(String(localized: "The page took too long.")) }
        }
        do {
            let filter = try PreviewNetwork()
            network = filter
            let proxy = try await filter.start()
            let rules = try await Self.rules()
            guard !Task.isCancelled, choice == true else { return }
            let view = WKWebView(frame: CGRect(x: 0, y: 0, width: 720, height: 400),
                                 configuration: Self.configuration(rules, proxy: proxy))
            view.navigationDelegate = self
            view.uiDelegate = self
            page = view
            view.load(URLRequest(url: url, timeoutInterval: 10))
        } catch {
            if !Task.isCancelled { fail(String(localized: "The preview couldn’t be prepared.")) }
        }
    }

    func stop() {
        selected = nil
        finish()
        phase = .local
    }

    private func finish() {
        work?.cancel(); work = nil
        deadline?.cancel(); deadline = nil
        if let page {
            page.navigationDelegate = nil
            page.uiDelegate = nil
            page.stopLoading()
            page.setAllMediaPlaybackSuspended(true, completionHandler: nil)
        }
        network?.stop()
        network = nil
        page = nil
        displayedHost = nil
    }

    private func fail(_ reason: String) {
        finish()
        phase = .failed(reason)
    }

    static func configuration(_ rules: WKContentRuleList, proxy: ProxyConfiguration) -> WKWebViewConfiguration {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.websiteDataStore.proxyConfigurations = [proxy]
        config.mediaTypesRequiringUserActionForPlayback = .all
        config.allowsAirPlayForMediaPlayback = false
        config.preferences.javaScriptCanOpenWindowsAutomatically = false
        config.userContentController.add(rules)
        config.userContentController.addUserScript(noRealtime)
        return config
    }

    /// WebRTC e WebTransport falam UDP, por fora do filtro (que é TCP): saem de todos os quadros da página.
    static var noRealtime: WKUserScript {
        let source = ["RTCPeerConnection", "webkitRTCPeerConnection", "RTCDataChannel", "WebTransport"]
            .map { "try { Object.defineProperty(window, '\($0)', { value: undefined, configurable: false }) } catch (e) {}" }
            .joined(separator: "\n")
        return WKUserScript(source: source, injectionTime: .atDocumentStart, forMainFrameOnly: false)
    }

    // Lista fixa: nenhum nome de site do histórico fica gravado nas regras.
    private static var compiled: WKContentRuleList?
    static func rules() async throws -> WKContentRuleList {
        if let compiled { return compiled }
        let filters = #"""
        [
          {"trigger":{"url-filter":".*"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https://[a-z0-9.-]+\\.[a-z][a-z0-9-]*/"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^https://[a-z0-9.-]+\\.localhost/"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^https://[a-z0-9.-]+\\.local/"},"action":{"type":"block"}},
          {"trigger":{"url-filter":"^data:"},"action":{"type":"ignore-previous-rules"}},
          {"trigger":{"url-filter":"^blob:"},"action":{"type":"ignore-previous-rules"}}
        ]
        """#
        guard let rules = try await WKContentRuleListStore.default().compileContentRuleList(
            forIdentifier: "Beiral-PreviaInterativa", encodedContentRuleList: filters
        ) else { throw URLError(.cannotLoadFromNetwork) }
        compiled = rules
        return rules
    }

    static func allows(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "https" && (url.port == nil || url.port == 443) && LinkSafety.shouldFetchPreview(url)
    }

    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard page === webView, let frame = action.targetFrame else { return .cancel }
        // Depois de carregada, a página não vai a outro lugar.
        if frame.isMainFrame, phase != .loading { return .cancel }
        guard let url = action.request.url, action.navigationType == .other, action.request.httpMethod == "GET",
              !action.shouldPerformDownload, Self.allows(url) else {
            if frame.isMainFrame { fail(String(localized: "This destination doesn’t allow previews.")) }
            return .cancel
        }
        return .allow
    }

    func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        guard page === webView else { return .cancel }
        let http = response.response as? HTTPURLResponse
        let attachment = http?.value(forHTTPHeaderField: "Content-Disposition")?
            .trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("attachment") == true
        guard let http, (200...299).contains(http.statusCode), let url = http.url, Self.allows(url),
              response.canShowMIMEType, !attachment else {
            if response.isForMainFrame { fail(String(localized: "The site doesn’t allow this content to be shown.")) }
            return .cancel
        }
        if response.isForMainFrame { displayedHost = url.host() }
        return .allow
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        guard page === webView else { return }
        deadline?.cancel()
        phase = .ready
    }

    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if page === webView { fail(String(localized: "The page couldn’t be loaded.")) }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        if page === webView { fail(String(localized: "The page couldn’t be loaded.")) }
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        if page === webView { fail(String(localized: "The page process ended.")) }
    }

    func webView(_ webView: WKWebView, didReceive challenge: URLAuthenticationChallenge) async
        -> (URLSession.AuthChallengeDisposition, URLCredential?) {
        challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? (.performDefaultHandling, nil) : (.cancelAuthenticationChallenge, nil)
    }

    func webView(_ webView: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin,
                 initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }

    func webView(_ webView: WKWebView, runOpenPanelWith parameters: WKOpenPanelParameters,
                 initiatedByFrame frame: WKFrameInfo) async -> [URL]? { nil }
}

/// A parte de um link na prévia grande.
struct LinkPreviewBody: View {
    let item: ClipItem
    @ObservedObject var links: InteractiveLinkPreview
    @AppStorage(Pref.clipboardLinkPreviews) private var enabled = false

    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text(links.displayedHost ?? URL(string: item.text)?.host() ?? "").font(.system(size: 12, weight: .semibold))
                    .lineLimit(1).truncationMode(.middle)
                Spacer()
                if links.eligible(item) != nil, links.phase != .consent {
                    let on = links.phase != .local
                    Button(on ? "Title and image only" : "Turn On Interactive Preview") { links.choose(!on, for: item) }
                }
                Button("Open in Browser") {
                    guard let url = URL(string: item.text.trimmingCharacters(in: .whitespacesAndNewlines)) else { return }
                    ClipShelfController.shared.hide()
                    NSWorkspace.shared.open(url)
                }
            }
            .controlSize(.small)
            ZStack {
                if let page = links.page {
                    WebContent(page: page).id(ObjectIdentifier(page)).allowsHitTesting(links.phase == .ready)
                }
                if links.phase != .ready { summary }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipShape(RoundedRectangle(cornerRadius: 8))
        }
        .padding(12)
        .onAppear { links.select(item) }
        // A seta para outro tipo de item tira esta view: a visita pendente e a página param junto.
        .onDisappear { links.stop() }
        .onChange(of: item.id) { _, _ in links.select(item) }
        .onChange(of: enabled) { _, _ in links.stop(); links.select(item) }
    }

    private var summary: some View {
        VStack(spacing: 8) {
            if links.phase != .consent, let image = ClipboardHistory.shared.linkImage(item) {
                Image(nsImage: image).resizable().scaledToFit().layoutPriority(-1)
            }
            if let title = item.linkTitle { Text(title).font(.headline).lineLimit(2) }
            Text(item.shownText).font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
            switch links.phase {
            case .consent:
                Text("The interactive preview opens the page right here: the site and its third parties may record the visit, including for the next links you stop on.")
                    .font(.system(size: 11)).multilineTextAlignment(.center).frame(maxWidth: 420)
                HStack {
                    Button("Title and image only") { links.choose(false, for: item) }
                    Button("Turn On Interactive Preview") { links.choose(true, for: item) }.buttonStyle(.borderedProminent)
                }
            case .failed(let reason): Text(reason).font(.system(size: 11)).foregroundStyle(.orange)
            case .loading: ProgressView().controlSize(.small)
            case .local, .ready: EmptyView()
            }
            if !enabled {
                Text("Link titles and images are off (Settings > Clipboard).")
                    .font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(white: 0.1))
    }
}

private struct WebContent: NSViewRepresentable {
    let page: WKWebView
    func makeNSView(context: Context) -> WKWebView { page }
    func updateNSView(_ nsView: WKWebView, context: Context) {}
}
