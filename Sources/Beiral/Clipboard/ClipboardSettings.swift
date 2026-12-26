import AppKit
import SwiftUI
import UniformTypeIdentifiers

struct ClipboardSettings: View {
    @AppStorage(Pref.clipboardHistory) private var enabled = true
    @AppStorage(Pref.clipboardCapture) private var capture = true
    @AppStorage(Pref.clipboardSound) private var copySound = false
    @AppStorage(Pref.clipboardShortcut) private var shortcut = true
    @AppStorage(Pref.clipboardInNotch) private var inNotch = false
    @AppStorage(Pref.openWorkspace) private var openWorkspace = Workspace.nook.rawValue
    @AppStorage(Pref.clipboardPersist) private var persist = false
    @AppStorage(Pref.clipboardLimit) private var limit = 100
    @AppStorage(Pref.clipboardKeep) private var keep = ClipRetention.forever.rawValue
    @AppStorage(Pref.clipboardClearOnQuit) private var clearOnQuit = false
    @AppStorage(Pref.clipboardHideAfterCopy) private var hideAfterCopy = true
    @AppStorage(Pref.clipboardFocusSearch) private var focusSearch = false
    @AppStorage(Pref.clipboardCardSize) private var cardSize = ClipCardSize.medium.rawValue
    @AppStorage(Pref.clipboardShowFilters) private var filters = true
    @AppStorage(Pref.clipboardShowCategories) private var categories = true
    @AppStorage(Pref.clipboardShowIcons) private var icons = true
    @AppStorage(Pref.clipboardSensitive) private var sensitive = true
    @AppStorage(Pref.clipboardSensitiveAction) private var sensitiveAction = SensitiveAction.expire.rawValue
    @AppStorage(Pref.clipboardSensitiveSeconds) private var sensitiveSeconds = SensitiveAction.defaultSeconds
    @AppStorage(Pref.clipboardDetectPasswords) private var detectPasswords = true
    @AppStorage(Pref.clipboardDetectTokens) private var detectTokens = true
    @AppStorage(Pref.clipboardDetectCards) private var detectCards = true
    @AppStorage(Pref.clipboardDetectDocuments) private var detectDocuments = true
    @AppStorage(Pref.clipboardCleanLinks) private var cleanLinks = false
    @AppStorage(Pref.clipboardShowInSharing) private var showInSharing = false
    @AppStorage(Pref.clipboardPasteDirect) private var pasteDirect = true
    @AppStorage(Pref.clipboardPlainText) private var plainText = false
    @AppStorage(Pref.clipboardOCR) private var ocr = true
    @AppStorage(Pref.clipboardLinkPreviews) private var linkPreviews = false
    @AppStorage(Pref.clipboardLinkInteractive) private var linkInteractive: Bool?
    @AppStorage(Pref.clipboardImageQuality) private var imageQuality = ClipImageQuality.high.rawValue
    @AppStorage(Pref.clipboardKeepImages) private var keepImages = ClipImageRetention.history.rawValue
    @AppStorage(Pref.clipboardSpaceMB) private var spaceMB = ClipSpace.defaultMB
    @State private var confirmStartOver = false
    @State private var ignored: [String] = []
    @State private var confirmClear = false
    @ObservedObject private var history = ClipboardHistory.shared

    var body: some View {
        Section("Área de transferência") {
            Toggle("Guardar o histórico do que eu copiar", isOn: $enabled)
            Toggle("Capturar cópias novas", isOn: $capture).disabled(!enabled)
            Toggle("Som ao guardar uma cópia", isOn: $copySound).disabled(!enabled)
            if !enabled && persist {
                Text("Desligado, o histórico salvo fica no disco como estava; o prazo de retenção volta a valer quando você religar.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if enabled, let until = history.pausedUntil {
                LabeledContent("Captura pausada até \(until.formatted(date: .omitted, time: .shortened))") {
                    Button("Retomar") { history.unpause() }
                }
                .foregroundStyle(.orange)
            }
            Toggle("Abrir o histórico com \(ShortcutAction.clipboard.label)", isOn: $shortcut).disabled(!enabled)
            Picker("O atalho abre", selection: $inNotch) {
                Text("A prateleira").tag(false)
                Text("O notch").tag(true)
            }
            .pickerStyle(.segmented)
            .disabled(!enabled || !shortcut)
            if enabled, shortcut, WorkspaceHotKeys.shared.failed.contains(.clipboard) {
                Text("Outro app já usa \(ShortcutAction.clipboard.label): o atalho não foi registrado.").font(.callout).foregroundStyle(.orange)
            }
            // Só uma área é o ponto de partida: desmarcar volta ao Nook.
            Toggle("Abrir o notch na área de transferência", isOn: Binding(
                get: { openWorkspace == Pref.openClipboard },
                set: { on in
                    openWorkspace = on ? Pref.openClipboard : Workspace.nook.rawValue
                    // Fora da fileira do Nook, é o widget da área Widgets que mostra o histórico.
                    if on { UserDefaults.standard.set(true, forKey: WidgetKind.clipboard.prefKey) }
                }))
                .disabled(!enabled)
            Button("Abrir a prateleira agora") { ClipShelfController.shared.show() }.disabled(!enabled)
        }
        Section("Colar") {
            Toggle("Colar direto no app ao escolher um item", isOn: $pasteDirect).disabled(!enabled)
            Text(pasteDirect
                 ? "Clique, ↩ ou ⌘1–⌘9 colam no app em que você estava; com ⇧, sem formatação. ⌘C só copia. O histórico dentro do notch só copia."
                 : "Clique, ↩ ou ⌘1–⌘9 só copiam. \"Colar\" continua no botão direito.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Colar e arrastar sempre sem formatação", isOn: $plainText).disabled(!enabled)
            if pasteDirect, !HUDService.hasAccessibility {
                LabeledContent("Sem Acessibilidade, o item só é copiado") {
                    Button("Conceder…") { HUDService.requestAccessibility() }
                }
                .foregroundStyle(.orange)
            }
            LabeledContent("Pilha: cada ⌘V cola o próximo item (\(ShortcutAction.stack.label))") {
                Button("Ligar ou desligar") { ClipStackController.shared.toggle() }.disabled(!enabled)
            }
        }
        Section("Histórico") {
            Toggle("Salvar o histórico neste Mac", isOn: $persist)
            Text(persist
                 ? "Fica cifrado em Application Support, com a chave guardada nas Chaves do macOS, e fora do Time Machine. Desligar apaga o arquivo (um histórico trancado vai para a Lixeira)."
                 : "O histórico fica só na memória e é apagado ao sair do Beiral.")
                .font(.callout).foregroundStyle(.secondary)
            if let problem = history.locked {
                Text("\(problem.message) Nada do que está salvo foi alterado; enquanto isso, o histórico novo fica só na memória.")
                    .font(.callout).foregroundStyle(.orange)
                HStack {
                    Button("Tentar de novo") { history.retryUnlock() }
                    Spacer()
                    if problem.canStartOver {
                        Button("Começar um histórico novo…", role: .destructive) { confirmStartOver = true }
                    }
                }
            }
            Picker("Tamanho", selection: $limit) {
                ForEach([30, 50, 100, 200, 500, 1000], id: \.self) { Text("\($0) itens").tag($0) }
                Text("Sem limite").tag(0)
            }
            Picker("Manter itens por", selection: $keep) {
                ForEach(ClipRetention.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Limpar o histórico ao sair", isOn: $clearOnQuit)
            HStack {
                Text("\(history.entries.count) item(ns) guardados")
                Spacer()
                Button("Limpar histórico") { history.clearHistory() }
                Button("Limpar tudo…", role: .destructive) { confirmClear = true }
            }
            Text("Favoritos e itens de pinboards ficam, a menos que você limpe tudo.").font(.callout).foregroundStyle(.secondary)
        }
        .onChange(of: limit) { _, _ in history.prune() }
        .onChange(of: keepImages) { _, _ in history.sync(); history.prune() }
        .onChange(of: spaceMB) { _, _ in history.prune() }
        .onChange(of: keep) { _, _ in history.prune() }
        .alert("Limpar tudo?", isPresented: $confirmClear) {
            Button("Limpar tudo", role: .destructive) { history.clearAll() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("Favoritos, pinboards e os itens deles também são apagados.")
        }
        .alert("Começar um histórico novo?", isPresented: $confirmStartOver) {
            Button("Começar novo", role: .destructive) { history.startOver() }
            Button("Cancelar", role: .cancel) {}
        } message: {
            Text("O histórico salvo, que não pôde ser aberto, vai para a Lixeira.")
        }
        ClipBackupSettings()
        Section("Encontrar e ver") {
            Toggle("Ler o texto das imagens (OCR), para buscar", isOn: $ocr).disabled(!enabled)
            Text("A leitura das imagens copiadas é feita neste Mac, em segundo plano (arquivos copiados no Finder não são abertos). Se o texto tiver dado sensível, não é guardado. Desligar apaga os textos já lidos.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Buscar título e imagem dos links", isOn: $linkPreviews).disabled(!enabled)
            Text("Usa a internet: ao copiar um link, o Beiral abre a página, e o site vê seu endereço IP e o link (sem os parâmetros de rastreio conhecidos). Ficam de fora links sensíveis, da rede local e os que parecem de uso único.")
                .font(.callout).foregroundStyle(linkPreviews ? .orange : .secondary)
            Toggle("Prévia interativa na prévia grande", isOn: Binding(get: { linkInteractive == true }, set: { linkInteractive = $0 }))
                .disabled(!enabled || !linkPreviews)
            Text("Na busca valem app:, tipo: (texto, link, cor, imagem, arquivo, sensível) e data: (hoje, ontem, semana, mês ou dd/mm). Espaço abre a prévia grande.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Imagens") {
            Picker("Qualidade das imagens novas", selection: $imageQuality) {
                ForEach(ClipImageQuality.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Manter imagens por", selection: $keepImages) {
                ForEach(ClipImageRetention.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Picker("Limite de espaço", selection: $spaceMB) {
                ForEach(ClipSpace.choices, id: \.self) { Text(ClipSpace.title($0)).tag($0) }
            }
            Text("Em uso: \(history.storedBytes.formatted(.byteCount(style: .file))). Acima do limite saem as imagens mais antigas; favoritos e itens de pinboards ficam. Colar e arrastar saem sempre em PNG.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Privacidade") {
            Toggle("Reconhecer dados sensíveis", isOn: $sensitive)
            if sensitive {
                Picker("Ao copiar um deles", selection: $sensitiveAction) {
                    ForEach(SensitiveAction.allCases) { Text($0.title).tag($0.rawValue) }
                }
                if sensitiveAction == SensitiveAction.expire.rawValue {
                    Picker("Apagar depois de", selection: $sensitiveSeconds) {
                        Text("1 minuto").tag(60)
                        Text("5 minutos").tag(300)
                        Text("15 minutos").tag(900)
                        Text("1 hora").tag(3600)
                    }
                }
                Toggle("Senhas", isOn: $detectPasswords)
                Toggle("Chaves e tokens", isOn: $detectTokens)
                Toggle("Cartões", isOn: $detectCards)
                Toggle("CPF e CNPJ", isOn: $detectDocuments)
                Text("A detecção é por formato, neste Mac: pode deixar passar ou esconder demais. Senhas são só escondidas, sem prazo. Favoritos e itens de pinboards não se apagam.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Toggle("Limpar links de rastreio ao copiar", isOn: $cleanLinks).disabled(!enabled || !capture)
            Toggle("Mostrar a área de transferência ao compartilhar a tela", isOn: $showInSharing)
            Text("Desligado, a prateleira e o histórico no notch pedem ao macOS para não entrar em capturas. Alguns apps de chamada e gravação ignoram esse pedido.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Prateleira") {
            Picker("Tamanho dos cartões", selection: $cardSize) {
                ForEach(ClipCardSize.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Toggle("Ocultar depois de só copiar", isOn: $hideAfterCopy)
            Toggle("Focar na busca ao abrir", isOn: $focusSearch)
            Toggle("Mostrar filtros de tipo", isOn: $filters)
            Toggle("Mostrar pinboards", isOn: $categories)
            Toggle("Mostrar o ícone do app de origem", isOn: $icons)
        }
        Section("Apps ignorados") {
            ForEach(ignored, id: \.self) { id in
                HStack {
                    let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: id)
                    if let url { Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 20, height: 20) }
                    VStack(alignment: .leading) {
                        Text(url?.deletingPathExtension().lastPathComponent ?? id)
                        if url != nil { Text(id).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Button { save(ignored.filter { $0 != id }) } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless).help("Deixar de ignorar")
                }
            }
            HStack {
                Button("Adicionar app…", action: addApp)
                Spacer()
                Button("Restaurar padrão") {
                    UserDefaults.standard.removeObject(forKey: Pref.clipboardIgnored)
                    ignored = UserDefaults.standard.stringArray(forKey: Pref.clipboardIgnored) ?? []
                }
            }
            Text("O que você copia com um destes apps na frente nunca é guardado. Itens que gerenciadores de senha marcam como sensíveis são ignorados sempre.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear { ignored = UserDefaults.standard.stringArray(forKey: Pref.clipboardIgnored) ?? [] }
    }

    private func save(_ list: [String]) {
        ignored = list
        UserDefaults.standard.set(list, forKey: Pref.clipboardIgnored)
    }

    private func addApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.prompt = "Ignorar"
        guard panel.runModal() == .OK else { return }
        let new = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }.filter { !ignored.contains($0) }
        save(ignored + new)
    }
}

/// Exportar e importar o histórico num .zip.
private struct ClipBackupSettings: View {
    @ObservedObject private var history = ClipboardHistory.shared
    @AppStorage(Pref.clipboardHistory) private var enabled = true
    @AppStorage(Pref.clipboardPersist) private var persist = false
    @State private var includeSensitive = false
    @State private var progress: Double?
    @State private var result: (text: String, failed: Bool)?

    var body: some View {
        Section("Backup") {
            Toggle("Incluir itens sensíveis ao exportar", isOn: $includeSensitive)
            HStack {
                Button("Exportar .zip…", action: export).disabled(history.locked != nil || history.entries.isEmpty)
                Spacer()
                Button("Importar .zip…", action: load).disabled(!enabled || !persist || history.locked != nil)
            }
            .disabled(progress != nil)
            if let progress { ProgressView(value: progress) }
            if let result { Text(result.text).font(.callout).foregroundStyle(result.failed ? .orange : .secondary) }
            Text("Importa o backup exportado pela Prancheta (Ajustes dela > Backup) ou pelo Beiral; o banco da Prancheta não é lido nem alterado. O .zip não é cifrado: guarde-o em lugar seguro."
                 + (persist ? "" : " Para importar, ligue “Salvar o histórico neste Mac”."))
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.zip]
        panel.nameFieldStringValue = "Beiral-historico-\(Date().formatted(.iso8601.year().month().day())).zip"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run {
            let done = try await history.exportBackup(to: url, includeSensitive: includeSensitive)
            return "\(done.items) item(ns) exportados" + (done.skippedSensitive > 0 ? "; \(done.skippedSensitive) sensíveis ficaram de fora." : ".")
        }
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.zip]
        panel.prompt = "Importar"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run { try await history.importBackup(url) { progress = $0 }.text }
    }

    private func run(_ work: @escaping @MainActor () async throws -> String) {
        progress = 0
        result = nil
        Task { @MainActor in
            do { result = (try await work(), false) } catch { result = (error.localizedDescription, true) }
            progress = nil
        }
    }
}
