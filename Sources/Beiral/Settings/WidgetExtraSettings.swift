import AVFoundation
import AppKit
import SwiftUI

/// Ajustes do Prompter, na página "Nook e widgets".
struct PrompterSettings: View {
    @AppStorage(Pref.prompterLanguage) private var language = "pt-BR"
    @AppStorage(Pref.prompterCountdown) private var countdown = true
    @AppStorage(Pref.prompterShowWords) private var showWords = false
    @State private var languages: [PrompterLanguages.Language] = []

    var body: some View {
        Section("Prompter") {
            LabeledContent("Roteiros") { Button("Abrir a janela…") { AppWindowController.showScripts() } }
            Toggle("Contagem de 3 segundos antes de rolar", isOn: $countdown)
            Picker("Idioma do modo Voz", selection: $language) {
                // O escolhido aparece mesmo antes de a lista chegar, ou se o modelo dele sumiu do Mac.
                if !languages.contains(where: { $0.id == language }) { Text(PrompterLanguages.name(language)).tag(language) }
                ForEach(languages) { Text($0.name).tag($0.id) }
            }
            Toggle("Mostrar as palavras reconhecidas", isOn: $showWords)
            ForEach(PrompterKey.help, id: \.keys) { item in
                LabeledContent(item.what) { Text(item.keys).monospaced() }
            }
            Text("A lista traz só os idiomas que este Mac reconhece sem enviar o áudio para fora; outros aparecem depois de baixados em Ajustes do Sistema > Teclado > Ditado. Os atalhos valem com o teclado no Prompter: clique nele antes.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .task { languages = await PrompterLanguages.onDevice() }
    }
}

struct TerminalOptionSettings: View {
    @AppStorage(Pref.terminalDirectory) private var directory = ""
    @AppStorage(Pref.terminalCursor) private var cursor = TerminalCursor.block.rawValue
    @AppStorage(Pref.terminalBlink) private var blink = true
    @AppStorage(Pref.terminalOptionMeta) private var meta = true
    @AppStorage(Pref.terminalKeepOpen) private var keepOpen = true
    @AppStorage(WidgetKind.terminal.prefKey) private var terminalOn = false
    @AppStorage(Pref.terminalInMenu) private var inMenu = false
    @AppStorage(Pref.widgetsRevision) private var revision = 0

    var body: some View {
        LabeledContent("Pasta inicial") {
            HStack {
                Text(directory.isEmpty ? "Pasta pessoal" : (directory as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle)
                Button("Escolher…") { choose() }
                if !directory.isEmpty { Button("Padrão") { directory = "" } }
            }
        }
        Picker("Cursor", selection: $cursor) {
            ForEach(TerminalCursor.allCases) { Text($0.title).tag($0.rawValue) }
        }
        Toggle("Cursor piscando", isOn: $blink)
        Toggle("Usar Option como Meta", isOn: $meta)
        Toggle("Manter o shell aberto ao fechar o notch", isOn: $keepOpen)
        Toggle("Mostrar o Terminal no menu de áreas", isOn: $inMenu)
            .onChange(of: inMenu) { _, _ in revision += 1 }
            .disabled(!terminalOn)
        if !terminalOn {
            Text("O widget Terminal está desligado em Widgets ligados, nesta página.").font(.callout).foregroundStyle(.orange)
        }
        Text("A pasta vale para a próxima sessão. Com Option como Meta, Option+letra envia Esc+letra (desligue para digitar os caracteres do Option). Sem manter aberto, fechar o notch encerra o que estiver rodando. No menu, o Terminal ganha área e atalho próprios.")
            .font(.callout).foregroundStyle(.secondary)
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.directoryURL = URL(fileURLWithPath: TerminalFolder.resolve(directory))
        if panel.runModal() == .OK, let url = panel.url { directory = url.path }
    }
}

struct MirrorSettings: View {
    @AppStorage(Pref.mirrorCamera) private var camera = ""
    @AppStorage(Pref.mirrorShape) private var shape = MirrorShape.wide.rawValue
    @AppStorage(Pref.mirrorAutoStart) private var autoStart = false
    /// (identificador, nome). Listar não liga a câmera nem pede permissão.
    @State private var cameras: [(id: String, name: String)] = []

    var body: some View {
        Section("Espelho") {
            Picker("Câmera", selection: $camera) {
                Text("A do sistema").tag("")
                if !camera.isEmpty && !cameras.contains(where: { $0.id == camera }) { Text("Desconectada").tag(camera) }
                ForEach(cameras, id: \.id) { Text($0.name).tag($0.id) }
            }
            Picker("Formato", selection: $shape) {
                ForEach(MirrorShape.allCases) { Text($0.title).tag($0.rawValue) }
            }
            Toggle("Ligar o espelho ao abrir o notch", isOn: $autoStart)
            Text("Ligando sozinho, a câmera (e a luz verde) acende sempre que o Espelho aparece, desde que a permissão já tenha sido dada.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .onAppear(perform: refresh)
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasConnectedNotification)) { _ in refresh() }
        .onReceive(NotificationCenter.default.publisher(for: AVCaptureDevice.wasDisconnectedNotification)) { _ in refresh() }
    }

    private func refresh() { cameras = MirrorSession.cameras().map { ($0.uniqueID, $0.localizedName) } }
}

struct PulseSettings: View {
    @AppStorage(Pref.pulseStyle) private var style = PulseStyle.cards.rawValue
    @AppStorage(Pref.pulseInterval) private var interval = 1
    @AppStorage(Pref.widgetsRevision) private var revision = 0

    var body: some View {
        Section("Pulse") {
            Picker("Aparência", selection: $style) {
                ForEach(PulseStyle.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Picker("Atualizar a cada", selection: $interval) {
                ForEach([1, 2, 5], id: \.self) { Text("\($0) s").tag($0) }
            }
            ForEach(PulseMetric.allCases.filter { $0 != .battery || SystemCounters.battery() != nil }) { metric in
                Toggle(isOn: Binding(
                    get: { _ = revision; return chosen.contains(metric) },
                    set: { on in
                        let new = PulseMetric.allCases.filter { $0 == metric ? on : chosen.contains($0) }
                        UserDefaults.standard.set(new.map(\.rawValue), forKey: Pref.pulseMetrics)
                        revision += 1
                    })) {
                    Label(metric.title, systemImage: metric.symbol)
                }
                // Sem nenhuma medida o widget ficaria vazio.
                .disabled(chosen == [metric])
            }
            Text("Na fileira do Nook, os cartões mostram as quatro primeiras; anéis e lista mostram todas. Intervalos menores reagem mais rápido e gastam um pouco mais de energia.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private var chosen: [PulseMetric] { PulseMetric.chosen(UserDefaults.standard.stringArray(forKey: Pref.pulseMetrics)) }
}

struct ActionSettings: View {
    @AppStorage(Pref.actionColumns) private var columns = 0

    var body: some View {
        Section("Atalhos") {
            LabeledContent("Atalhos e scripts") { Button("Abrir a janela…") { AppWindowController.showActions() } }
            Picker("Colunas", selection: $columns) {
                Text("Automático").tag(0)
                ForEach(1...4, id: \.self) { Text("\($0)").tag($0) }
            }
            Text("Na fileira do Nook cabem no máximo duas colunas.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct WeatherSettings: View {
    @ObservedObject private var service = WeatherService.shared
    @AppStorage(Pref.weatherSource) private var sourceRaw = ""
    @AppStorage(Pref.weatherCity) private var cityData = Data()
    @AppStorage(Pref.weatherUnit) private var unit = TemperatureUnit.celsius.rawValue
    @State private var query = ""
    @State private var results: [WeatherPlace] = []
    @State private var note = ""

    var body: some View {
        Section("Clima") {
            Picker("Previsão de", selection: Binding(
                get: { sourceRaw },
                set: {
                    let source = WeatherSource(rawValue: $0) ?? .none
                    // Com o widget desligado nada usaria a posição: o pedido fica para quando ele for aberto.
                    if source == .current && WidgetKind.weather.isEnabled { LocationProvider.shared.requestAuthorization() }
                    service.use(source)
                })) {
                Text("Nenhum lugar (desligado)").tag(WeatherSource.none.rawValue)
                Text("Onde o Mac está (aproximado)").tag(WeatherSource.current.rawValue)
                Text(service.city.map { "Cidade: \($0.name)" } ?? "Uma cidade (busque abaixo)").tag(WeatherSource.city.rawValue)
            }
            HStack {
                TextField("Buscar cidade", text: $query, prompt: Text("Nome da cidade"))
                    .onSubmit(search)
                Button("Buscar", action: search)
                    .disabled(query.trimmingCharacters(in: .whitespaces).count < 2)
            }
            ForEach(results) { place in
                Button {
                    service.choose(place)
                    results = []; query = ""
                } label: {
                    HStack {
                        Text(place.name)
                        Text(place.detail).font(.callout).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "checkmark.circle")
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            if !note.isEmpty { Text(note).font(.callout).foregroundStyle(.secondary) }
            Picker("Unidade", selection: $unit) {
                ForEach(TemperatureUnit.allCases) { Text($0.title).tag($0.rawValue) }
            }
            .pickerStyle(.segmented)
            Text("Ligue o widget Clima em \"Widgets ligados\". Só com ele ligado, um lugar escolhido e o widget à vista, as coordenadas (arredondadas, cerca de 1 km) vão ao Open-Meteo; a busca de cidade envia o que você digitar. Dados: Open-Meteo.com (CC BY 4.0) e CAMS para a qualidade do ar.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func search() {
        let name = query
        note = "Buscando…"
        Task {
            do {
                let found = try await service.search(name)
                guard name == query else { return }
                results = found
                note = found.isEmpty ? "Nenhuma cidade encontrada." : ""
            } catch {
                note = "Não deu para buscar. Confira a conexão."
            }
        }
    }
}
