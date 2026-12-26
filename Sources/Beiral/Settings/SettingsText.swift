import SwiftUI

/// Texto em que cada "Ajustes > Página" é um link para ela.
struct SettingsText: View {
    let text: String
    init(_ text: String) { self.text = text }

    var body: some View {
        Text(Self.linked(text)).environment(\.openURL, OpenURLAction { url in
            guard let page = Self.page(url) else { return .systemAction }
            SettingsWindowController.shared.show(page: page)
            return .handled
        })
    }

    private static let scheme = "ajustes-do-beiral"
    static func page(_ url: URL) -> SettingsPage? {
        url.scheme == scheme ? url.host().flatMap(SettingsPage.init(rawValue:)) : nil
    }

    static func linked(_ text: String) -> AttributedString {
        var result = AttributedString(text)
        for page in SettingsPage.allCases {
            var from = result.startIndex
            while let r = result[from...].range(of: "Ajustes > " + page.title) {
                result[r].link = URL(string: "\(scheme)://\(page.rawValue)")
                from = r.upperBound
            }
        }
        return result
    }
}
