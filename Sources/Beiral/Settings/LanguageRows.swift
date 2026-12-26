import SwiftUI

/// Settings > General: the interface language. It applies on the next launch.
struct LanguageRows: View {
    @State private var choice = AppLanguage.saved()

    var body: some View {
        Picker("Language", selection: $choice) {
            Text("System").tag(AppLanguage.system)
            // Each language is named in itself.
            Text(verbatim: "English").tag(AppLanguage.english)
            Text(verbatim: "Português").tag(AppLanguage.portuguese)
        }
        .onChange(of: choice) { _, new in new.save() }
        if choice.requiresRelaunch(current: .current, system: AppLanguage.macLanguages()) {
            LabeledContent {
                Button("Relaunch Now") { Task { await Relaunch.now() } }
            } label: {
                Text("Relaunch Beiral to use the new language.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}
