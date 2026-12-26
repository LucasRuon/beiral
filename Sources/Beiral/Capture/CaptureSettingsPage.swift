import AVFoundation
import SwiftUI

/// Ajustes > Captura.
struct CaptureSettingsPage: View {
    @AppStorage(Pref.captureArea) private var area = true
    @AppStorage(Pref.captureQuickAccess) private var quickAccess = true
    @AppStorage(Pref.captureSave) private var save = true
    @AppStorage(Pref.captureCopy) private var copy = false
    @AppStorage(Pref.captureCopyFile) private var copyFile = false
    @AppStorage(Pref.captureToTray) private var toTray = true
    @AppStorage(Pref.captureAnnotate) private var annotate = false
    @AppStorage(Pref.captureInverseArrow) private var inverseArrow = false
    @AppStorage(Pref.captureObjectShadow) private var objectShadow = true
    @AppStorage(Pref.captureExpandCanvas) private var expandCanvas = false
    @AppStorage(Pref.captureFormat) private var format = CaptureFormat.png.rawValue
    @AppStorage(Pref.captureFolder) private var folder = ""
    @AppStorage(Pref.captureNamePattern) private var pattern = CaptureOutput.defaultPattern
    @AppStorage(Pref.captureAskName) private var askName = false
    @AppStorage(Pref.captureRetinaSuffix) private var suffix = false
    @AppStorage(Pref.captureOneX) private var oneX = false
    @AppStorage(Pref.captureSRGB) private var sRGB = true
    @AppStorage(Pref.captureBorder) private var border = false
    @AppStorage(Pref.captureFreeze) private var freeze = true
    @AppStorage(Pref.captureShowCursor) private var cursor = false
    @AppStorage(Pref.captureTimerSeconds) private var timer = 5
    @AppStorage(Pref.captureWindowBackground) private var background = WindowBackground.transparent.rawValue
    @AppStorage(Pref.captureWindowPadding) private var padding = 48.0
    @AppStorage(Pref.captureWindowShadow) private var shadow = true
    @AppStorage(Pref.captureHideIcons) private var hideIcons = false
    @AppStorage(Pref.captureTextLanguage) private var language = CaptureTextLanguage.auto.rawValue
    @AppStorage(Pref.captureTextLineBreaks) private var lineBreaks = true
    @AppStorage(Pref.captureSound) private var sound = true
    @AppStorage(Pref.captureShutter) private var shutter = CaptureShutter.system.rawValue
    @AppStorage(Pref.captureQASide) private var side = QuickAccessSide.left.rawValue
    @AppStorage(Pref.captureQASize) private var size = 1.0
    @AppStorage(Pref.captureQATimeout) private var timeout = QuickAccessTimeout.never.rawValue
    @AppStorage(Pref.captureQASeconds) private var seconds = 30.0
    @AppStorage(Pref.captureQACloseAfterDrag) private var closeAfterDrag = true
    @AppStorage(Pref.recordPrepBar) private var prepBar = true
    @AppStorage(Pref.recordCountdown) private var countdown = true
    @AppStorage(Pref.recordFPS) private var fps = 30
    @AppStorage(Pref.recordResolution) private var resolution = RecordingResolution.original.rawValue
    @AppStorage(Pref.recordCursor) private var recordCursor = true
    @AppStorage(Pref.recordClicks) private var clicks = true
    @AppStorage(Pref.recordStudio) private var studio = true
    @AppStorage(Pref.recordKeys) private var keys = KeystrokeMode.off.rawValue
    @AppStorage(Pref.recordSystemAudio) private var systemAudio = false
    @AppStorage(Pref.recordMicrophone) private var microphone = false
    @AppStorage(Pref.recordMicrophoneID) private var microphoneID = ""
    @AppStorage(Pref.recordCamera) private var camera = false
    @AppStorage(Pref.recordCameraID) private var cameraID = ""
    @AppStorage(Pref.recordGIFFPS) private var gifFPS = 15
    @AppStorage(Pref.recordGIFWidth) private var gifWidth = 800
    @AppStorage(Pref.recordCopy) private var recordCopy = false
    @AppStorage(Pref.recordToTray) private var recordToTray = false

    var body: some View {
        Section("Área do notch") {
            Toggle("Área Captura no menu", isOn: $area)
            SettingsText("Os atalhos ficam em Ajustes > Atalhos. A permissão de Gravação de Tela é pedida na primeira captura.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Depois de capturar") {
            Toggle("Mostrar a miniatura de acesso rápido", isOn: $quickAccess)
            Toggle("Salvar na pasta de capturas", isOn: $save)
            Toggle("Copiar a imagem", isOn: $copy)
            Toggle("Ao copiar uma captura salva, levar também o arquivo", isOn: $copyFile)
            Toggle("Guardar na Bandeja", isOn: $toTray)
            Toggle("Abrir no editor, no lugar da miniatura", isOn: $annotate)
        }
        Section("Editor de imagem") {
            Toggle("Seta apontando para onde o arrasto começou (⌥ inverte)", isOn: $inverseArrow)
            Toggle("Sombra nos objetos", isOn: $objectShadow)
            Toggle("A tela cresce para caber o que passa da borda", isOn: $expandCanvas)
        }
        Section("Arquivo") {
            LabeledContent("Pasta") {
                HStack {
                    Text((folder.isEmpty ? CaptureFolders.standard.path : folder) as String)
                        .lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                    Button("Escolher…", action: choose)
                    if !folder.isEmpty { Button("Padrão") { folder = "" } }
                }
            }
            options("Formato", CaptureFormat.self, $format)
            TextField("Nome", text: $pattern)
            Text("{data}, {hora} e {app} são trocados. Exemplo: \(CaptureOutput.baseName(pattern: pattern, app: "Safari"))")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Perguntar o nome ao salvar", isOn: $askName)
            Toggle("Terminar o nome com @2x em telas Retina", isOn: $suffix)
            Toggle("Reduzir telas Retina para 1x", isOn: $oneX)
            Toggle("Converter as cores para sRGB", isOn: $sRGB)
            Toggle("Contorno fino na imagem", isOn: $border)
        }
        Section("Na hora de capturar") {
            Toggle("Congelar a tela enquanto escolho", isOn: $freeze)
            Toggle("Incluir o ponteiro (tela inteira)", isOn: $cursor)
            Toggle("Esconder os ícones da mesa", isOn: $hideIcons)
            Stepper("Timer: \(timer) s", value: $timer, in: 1...60)
            Toggle("Som", isOn: $sound)
            options("Qual som", CaptureShutter.self, $shutter)
                .disabled(!sound)
                .onChange(of: shutter) { _, raw in CaptureShutter(rawValue: raw)?.play() }
        }
        Section("Gravação de tela") {
            Toggle("Mostrar a barra de opções antes de gravar", isOn: $prepBar)
            Toggle("Contar 3 segundos antes", isOn: $countdown)
            Picker("Quadros por segundo", selection: $fps) {
                Text("30").tag(30)
                Text("60").tag(60)
            }
            options("Resolução", RecordingResolution.self, $resolution)
            Toggle("Mostrar o ponteiro", isOn: $recordCursor)
            Toggle("Destacar os cliques", isOn: $clicks)
            options("Teclas no vídeo", KeystrokeMode.self, $keys)
                .onChange(of: keys) { _, raw in
                    // Pedida só quando você liga.
                    if raw != KeystrokeMode.off.rawValue, !CaptureSource.isFake, !KeyTap.hasPermission { CGRequestListenEventAccess() }
                }
            Text("Mostrar teclas pede a permissão de Monitoramento de Entrada. O que aparece fica gravado no vídeo.")
                .font(.callout).foregroundStyle(.secondary)
            Toggle("Anotar cliques para o zoom automático", isOn: $studio)
            Text("Guarda só neste Mac onde o ponteiro esteve e quando houve cliques e teclas (nunca quais teclas), para o editor de vídeo aproximar sozinho.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Som e câmera da gravação") {
            Toggle("Áudio do sistema", isOn: $systemAudio)
            Toggle("Microfone", isOn: $microphone)
            if microphone { devices("Qual microfone", CaptureDevices.microphones, $microphoneID) }
            Toggle("Câmera", isOn: $camera)
            if camera { devices("Qual câmera", MirrorSession.cameras(), $cameraID) }
            Text("GIF não tem som.").font(.callout).foregroundStyle(.secondary)
        }
        Section("Depois de gravar") {
            Text("A gravação é sempre salva na pasta de capturas.").font(.callout).foregroundStyle(.secondary)
            Toggle("Copiar o arquivo", isOn: $recordCopy)
            Toggle("Guardar uma cópia na Bandeja", isOn: $recordToTray)
            Picker("Quadros por segundo do GIF", selection: $gifFPS) {
                ForEach([10, 15, 20, 30], id: \.self) { Text("\($0)").tag($0) }
            }
            Picker("Largura máxima do GIF", selection: $gifWidth) {
                ForEach([480, 640, 800, 960, 1280], id: \.self) { Text("\($0) px").tag($0) }
            }
        }
        Section("Texto e código QR") {
            options("Idioma", CaptureTextLanguage.self, $language)
            Toggle("Manter as quebras de linha", isOn: $lineBreaks)
            Text("A leitura é feita neste Mac; o resultado vai para a área de transferência.")
                .font(.callout).foregroundStyle(.secondary)
        }
        Section("Captura de janela") {
            options("Fundo", WindowBackground.self, $background)
            LabeledContent("Margem") {
                Slider(value: $padding, in: 0...120, step: 4) { Text("Margem") }.labelsHidden()
            }
            .disabled(background == WindowBackground.transparent.rawValue)
            Toggle("Sombra da janela", isOn: $shadow)
            Text("⇧ ao clicar na janela captura sem o fundo.").font(.callout).foregroundStyle(.secondary)
        }
        Section("Miniatura de acesso rápido") {
            options("Lado", QuickAccessSide.self, $side)
            LabeledContent("Tamanho") {
                Slider(value: $size, in: 0.6...1.6, step: 0.1) { Text("Tamanho") }.labelsHidden()
            }
            options("Sem uso", QuickAccessTimeout.self, $timeout)
            if timeout != QuickAccessTimeout.never.rawValue {
                Stepper("Depois de \(Int(seconds)) s", value: $seconds, in: 5...300, step: 5)
            }
            Toggle("Fechar depois de arrastar para fora (⌥ mantém)", isOn: $closeAfterDrag)
        }
    }

    private func options<T: CaptureOption>(_ title: String, _: T.Type, _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            ForEach(T.allCases) { Text($0.title).tag($0.rawValue) }
        }
    }

    private func devices(_ title: String, _ list: [AVCaptureDevice], _ value: Binding<String>) -> some View {
        Picker(title, selection: value) {
            Text("Padrão do sistema").tag("")
            ForEach(list, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
        }
    }

    private func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Usar esta pasta"
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }
}
