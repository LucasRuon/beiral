import AppKit

/// Formatação das notas: negrito, itálico, sublinhado, riscado, título e listas. Tudo passa por aqui para a nota
/// ter sempre a mesma fonte e a mesma cor, venha o texto do arquivo ou de uma colagem.
enum NoteFormatting {
    static let bodySize: CGFloat = 13
    static let headingSize: CGFloat = 17

    static func font(heading: Bool, bold: Bool, italic: Bool) -> NSFont {
        let base = NSFont.systemFont(ofSize: heading ? headingSize : bodySize, weight: bold || heading ? .bold : .regular)
        guard italic else { return base }
        return NSFont(descriptor: base.fontDescriptor.withSymbolicTraits(base.fontDescriptor.symbolicTraits.union(.italic)), size: base.pointSize) ?? base
    }

    static var baseAttributes: [NSAttributedString.Key: Any] {
        [.font: font(heading: false, bold: false, italic: false), .foregroundColor: NSColor.white]
    }

    /// Só o título da própria nota (17 pt em negrito): texto colado em letra grande continua sendo texto.
    static func isHeading(_ f: NSFont?) -> Bool { abs((f?.pointSize ?? 0) - headingSize) < 0.5 && isBold(f) }
    static func isBold(_ f: NSFont?) -> Bool { f?.fontDescriptor.symbolicTraits.contains(.bold) ?? false }
    static func isItalic(_ f: NSFont?) -> Bool { f?.fontDescriptor.symbolicTraits.contains(.italic) ?? false }

    /// Mantém só o que a nota sabe mostrar; fontes, cores, fundos, links e anexos de fora são descartados.
    static func normalize(_ source: NSAttributedString) -> NSAttributedString {
        let out = NSMutableAttributedString()
        source.enumerateAttributes(in: NSRange(location: 0, length: source.length)) { attrs, range, _ in
            let text = (source.string as NSString).substring(with: range).replacingOccurrences(of: "\u{FFFC}", with: "")
            let old = attrs[.font] as? NSFont
            let heading = isHeading(old)
            var new: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.white]
            // Título já sai em negrito: só guarda o negrito pedido fora dele.
            new[.font] = font(heading: heading, bold: !heading && isBold(old), italic: isItalic(old))
            for key in [NSAttributedString.Key.underlineStyle, .strikethroughStyle] {
                if (attrs[key] as? Int ?? 0) != 0 { new[key] = NSUnderlineStyle.single.rawValue }
            }
            out.append(NSAttributedString(string: text, attributes: new))
        }
        return out
    }

    static func rtf(_ s: NSAttributedString) -> Data? {
        s.rtf(from: NSRange(location: 0, length: s.length), documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf])
    }

    /// O texto da nota pronto para o editor: do RTF, ou do texto puro (notas antigas).
    static func attributed(text: String, rtf: Data?) -> NSAttributedString {
        if let rtf, let s = NSAttributedString(rtf: rtf, documentAttributes: nil) { return normalize(s) }
        return NSAttributedString(string: text, attributes: baseAttributes)
    }

    // MARK: Listas

    enum ListKind: Equatable {
        case bullet, check
        var marker: String { self == .bullet ? "• " : "☐ " }
    }
    static let checked = "☑ "

    /// A lista a que a linha pertence, pelo marcador no começo.
    static func listKind(of line: String) -> ListKind? {
        if line.hasPrefix(ListKind.bullet.marker) { return .bullet }
        if line.hasPrefix(ListKind.check.marker) || line.hasPrefix(checked) { return .check }
        return nil
    }

    /// O que trocar no começo de cada linha ao apertar o botão de lista: se todas já são do tipo, tira;
    /// senão, todas passam a ser. Devolve, por linha, quantos caracteres sair e o que entra no lugar.
    static func toggle(_ kind: ListKind, lines: [String]) -> [(remove: Int, insert: String)] {
        let all = lines.allSatisfy { listKind(of: $0) == kind }
        return lines.map { line in
            let has = listKind(of: line)
            if all { return (2, "") }
            if has == kind { return (0, "") }
            return (has == nil ? 0 : 2, kind.marker)
        }
    }

    /// Título da nota: a primeira linha com texto, sem o marcador de lista.
    static func title(of text: String) -> String {
        for line in text.split(whereSeparator: \.isNewline) {
            var l = line.trimmingCharacters(in: .whitespaces)
            if NoteCode.isFence(l) { continue }
            for marker in [ListKind.bullet.marker, ListKind.check.marker, checked] where (l + " ").hasPrefix(marker) {
                l = String(l.dropFirst(min(marker.count, l.count))).trimmingCharacters(in: .whitespaces)
            }
            if !l.isEmpty { return l }
        }
        return String(localized: "New Note")
    }
}
