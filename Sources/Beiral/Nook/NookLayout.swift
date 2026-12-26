import SwiftUI

/// O que pode entrar na fileira do Nook. Terminal e Prompter ficam na área Widgets: precisam do notch inteiro.
enum NookItem: String, CaseIterable, Identifiable {
    case media, calendar, notes, todos, pomodoro, timers, clipboard, mirror, pulse, shortcuts, tray, volume, usage, weather
    var id: String { rawValue }

    /// O widget correspondente (mídia e bandeja não são widgets que se liguem ou desliguem).
    var widget: WidgetKind? { WidgetKind(rawValue: rawValue) }

    init?(widget: WidgetKind) { self.init(rawValue: widget.rawValue) }

    var title: String {
        switch self {
        case .media: String(localized: "Now playing")
        case .tray: String(localized: "Shelf")
        default: widget?.title ?? rawValue
        }
    }
    var symbol: String {
        switch self {
        case .media: "music.note"
        case .tray: "tray.fill"
        default: widget?.symbol ?? "square"
        }
    }

    /// Largura em células.
    var cells: Int {
        switch self {
        case .mirror: 2
        case .pulse, .shortcuts, .tray, .usage: 4
        case .media, .calendar, .notes, .todos, .pomodoro, .timers, .clipboard, .volume, .weather: 5
        }
    }
    var width: CGFloat { CGFloat(cells) * NookLayout.cell }
}

/// Contas da fileira, sem estado.
enum NookLayout {
    static let cell: CGFloat = 54
    static let spacing: CGFloat = 12
    /// Margem lateral do conteúdo do notch aberto (os dois lados somados).
    static var margins: CGFloat { 2 * (Tunable.contentMargin.value() + 10) }
    /// Largura mínima do notch aberto: cabe o menu de áreas de um lado e os botões do outro.
    static let minNotchWidth: CGFloat = 640
    /// O Nook de fábrica, como no original.
    static let defaults: [NookItem] = [.media, .pulse, .pomodoro, .todos]
    /// O de fábrica até a versão 0.43: quem já usava o app sem ter mexido no Nook continua com ele.
    static let previousDefaults: [NookItem] = [.media, .calendar, .todos, .pomodoro]

    static func width(of items: [NookItem]) -> CGFloat {
        items.reduce(0) { $0 + $1.width } + spacing * CGFloat(max(items.count - 1, 0))
    }

    /// Até quanto a fileira encolhe para caber: menos que isto não se lê.
    static let minScale: CGFloat = 0.55

    /// Escala da fileira num espaço mais estreito que ela (1 quando cabe).
    static func scale(for items: [NookItem], available: CGFloat) -> CGFloat {
        let wanted = width(of: items)
        // A folga cobre a conta de volta da largura mínima.
        guard wanted > available + 0.5 else { return 1 }
        return max(available / wanted, minScale)
    }

    /// Nem no menor tamanho a fileira cabe: aí ela rola de lado.
    static func scrolls(_ items: [NookItem], available: CGFloat) -> Bool { width(of: items) * minScale > available + 0.5 }

    /// O menor notch em que a fileira cabe sem cortar nada.
    static func minWidth(for items: [NookItem]) -> CGFloat {
        max((width(of: items) * minScale + margins).rounded(.up), minNotchWidth)
    }

    /// Largura do notch aberto: a escolhida (`chosen`; a fileira encolhe para caber) ou, sem escolha, a da fileira.
    /// Nunca passa de `limit`. `headerFloor` é o que o cabeçalho precisa, com ou sem escolha.
    static func notchWidth(for items: [NookItem], limit: CGFloat, minimum: CGFloat = minNotchWidth,
                           chosen: CGFloat? = nil, headerFloor: CGFloat = 0) -> CGFloat {
        let wanted = chosen.map { max($0, minWidth(for: items)) } ?? max(width(of: items) + margins, minimum)
        return min(max(wanted, headerFloor, minNotchWidth), max(limit, minNotchWidth))
    }

    /// O que o controle de largura oferece: do menor em que a fileira cabe até o que cabe na tela. Se nem o menor
    /// cabe, as duas pontas são iguais e não há o que escolher.
    static func sliderRange(for items: [NookItem], limit: CGFloat, bounds: ClosedRange<Double>) -> ClosedRange<Double> {
        let high = min(Double(max(limit, minNotchWidth)), bounds.upperBound)
        return min(Double(minWidth(for: items)), high)...high
    }

    /// Arredonda ao passo, sem perder as pontas do intervalo quando elas não são múltiplas dele.
    static func snap(_ v: Double, to step: Double, in range: ClosedRange<Double>) -> Double {
        // Perto de uma ponta vale a mais próxima: num intervalo curto as duas tolerâncias se sobrepõem.
        let toLow = v - range.lowerBound, toHigh = range.upperBound - v
        if min(toLow, toHigh) <= step / 2 { return toHigh <= toLow ? range.upperBound : range.lowerBound }
        return min(max((v / step).rounded() * step, range.lowerBound), range.upperBound)
    }

    /// Largura das áreas fora do Nook. Tray e Música têm a sua, em células (`cells`); as outras usam a largura geral. `headerFloor` é o que o cabeçalho precisa para nada entrar sob a câmera.
    static func areaWidth(cells: Double?, general: CGFloat, headerFloor: CGFloat, limit: CGFloat) -> CGFloat {
        let wanted = cells.map { CGFloat($0) * cell + margins } ?? max(general, minNotchWidth)
        return min(max(wanted, headerFloor), max(limit, minNotchWidth))
    }

    /// Os dois lados do cabeçalho têm a mesma largura, para a câmera ficar no vão do meio: vale o mais cheio (`side`).
    static func headerFloor(side: CGFloat, notch: CGFloat) -> CGFloat {
        side > 0 ? 2 * (side + 24) + notch + 20 : 0
    }

    /// Quanto esticar cada widget quando a fileira é mais estreita que o notch.
    static func stretch(for items: [NookItem], available: CGFloat) -> CGFloat {
        let cells = items.reduce(0) { $0 + $1.width }
        guard cells > 0 else { return 1 }
        return max((available - (width(of: items) - cells)) / cells, 1)
    }

    /// Lê a ordem gravada: sem gravação vale o padrão; nomes desconhecidos e repetidos saem.
    static func parse(_ saved: [String]?) -> [NookItem] {
        guard let saved else { return defaults }
        var seen = Set<NookItem>()
        return saved.compactMap(NookItem.init(rawValue:)).filter { seen.insert($0).inserted }
    }

    /// A fileira enquanto se arrasta: o widget sai do lugar e reaparece onde cairia, se estiver sobre o notch.
    static func preview(_ items: [NookItem], drag: NookDrag?) -> [NookItem] {
        // Um cartão da galeria fora do notch não mexe na fileira, mesmo que o widget já esteja nela.
        guard let drag, drag.fromRow || drag.index != nil else { return items }
        var row = items.filter { $0 != drag.item }
        if let i = drag.index { row.insert(drag.item, at: min(max(i, 0), row.count)) }
        return row
    }

    /// Posição de entrada: depois de todos os quadros cujo meio ficou à esquerda do cursor.
    static func insertIndex(midXs: [CGFloat], x: CGFloat) -> Int { midXs.filter { $0 < x }.count }

    /// O cursor está sobre o notch (com uma folga), isto é, soltar ali põe o widget na fileira.
    static func isDropZone(_ point: CGPoint, notch: CGRect) -> Bool {
        !notch.isEmpty && notch.insetBy(dx: -40, dy: -30).contains(point)
    }

    /// Leva `item` para a posição `index` entre os visíveis, sem mexer no lugar dos escondidos.
    static func move(_ item: NookItem, to index: Int, in items: [NookItem], visible: (NookItem) -> Bool) -> [NookItem] {
        guard items.contains(item) else { return items }
        var rest = items.filter { $0 != item }
        let shown = rest.filter(visible)
        if index < shown.count, let at = rest.firstIndex(of: shown[max(index, 0)]) {
            rest.insert(item, at: at)
        } else if let last = shown.last, let at = rest.firstIndex(of: last) {
            rest.insert(item, at: at + 1)
        } else {
            rest.append(item)
        }
        return rest
    }
}

/// Um widget sendo arrastado no modo de edição.
struct NookDrag: Equatable {
    let item: NookItem
    /// Saiu da fileira (soltar fora tira) ou veio da galeria (soltar fora não faz nada).
    let fromRow: Bool
    /// Onde cairia; `nil` quando o cursor está fora do notch.
    var index: Int?

    /// O quadro de `item` na fileira é só o lugar onde o que está na mão cairia.
    func isPlaceholder(_ item: NookItem) -> Bool { item == self.item && (fromRow || index != nil) }
}

/// Quais widgets estão na fileira do Nook e em que ordem.
@MainActor
final class NookStore: ObservableObject {
    static let shared = NookStore()

    private let defaults: UserDefaults
    @Published private(set) var items: [NookItem]
    @Published var dividers: Bool { didSet { defaults.set(dividers, forKey: Pref.nookDividers) } }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        items = NookLayout.parse(defaults.stringArray(forKey: Pref.nookItems))
        dividers = defaults.object(forKey: Pref.nookDividers) as? Bool ?? true
    }

    private func isOn(_ item: NookItem) -> Bool {
        if let module = Self.module(of: item), !module.isOn(defaults) { return false }
        return item.widget.map { defaults.bool(forKey: $0.prefKey) } ?? true
    }

    /// O widget que some junto com o módulo dele (guardando o lugar na fileira).
    static func module(of item: NookItem) -> AppModule? {
        switch item {
        case .tray: .tray
        case .clipboard: .clipboard
        default: nil
        }
    }

    /// Ligar ou desligar um módulo muda a fileira sem mudar o que está gravado.
    func modulesChanged() { objectWillChange.send() }

    /// O que aparece: um widget desligado nos Ajustes guarda o lugar, mas não é mostrado.
    var visible: [NookItem] { items.filter(isOn) }
    /// O que ainda dá para adicionar.
    var missing: [NookItem] { NookItem.allCases.filter { !visible.contains($0) } }
    /// Widgets ligados que não estão na fileira: ficam na área Widgets.
    var outside: [WidgetKind] {
        WidgetKind.allCases.filter { k in
            defaults.bool(forKey: k.prefKey) && !(NookItem(widget: k).map(items.contains) ?? false)
                && !(k == .clipboard && !AppModule.clipboard.isOn(defaults))
                // No menu de áreas eles já têm lugar próprio.
                && !(k == .terminal && Workspace.terminal.isAvailable(defaults))
                && !(k == .calendar && Workspace.calendar.isAvailable(defaults))
        }
    }

    private func save(_ new: [NookItem]) {
        items = new
        defaults.set(new.map(\.rawValue), forKey: Pref.nookItems)
    }

    /// Põe no fim da fileira (e liga o widget, se estava desligado).
    func add(_ item: NookItem) {
        if let k = item.widget { defaults.set(true, forKey: k.prefKey) }
        save(items.filter { $0 != item } + [item])
    }
    /// Tira da fileira. O widget continua ligado e passa para a área Widgets.
    func remove(_ item: NookItem) { save(items.filter { $0 != item }) }
    func move(_ item: NookItem, to index: Int) { save(NookLayout.move(item, to: index, in: items, visible: isOn)) }
    /// Fim de um arrasto: entra (ou muda de lugar) onde foi solto; solto fora, o que veio da fileira sai.
    func drop(_ drag: NookDrag) {
        guard let index = drag.index else {
            if drag.fromRow { remove(drag.item) }
            return
        }
        if !visible.contains(drag.item) { add(drag.item) }
        move(drag.item, to: index)
    }
    func restoreDefaults() {
        for k in NookLayout.defaults.compactMap(\.widget) { defaults.set(true, forKey: k.prefKey) }
        save(NookLayout.defaults)
        dividers = true
    }
}
