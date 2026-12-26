import Foundation
import UniformTypeIdentifiers

/// ZIP e renomear. O ZIP usa o `ditto` do sistema, o mesmo formato do "Comprimir" do Finder.
enum Archive {
    nonisolated static func zipName(for urls: [URL]) -> String {
        guard urls.count == 1, let u = urls.first else { return String(localized: "Files.zip") }
        let folder = (try? u.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        return (folder ? u.lastPathComponent : u.deletingPathExtension().lastPathComponent) + ".zip"
    }

    static func zip(_ urls: [URL], into directory: URL) async throws -> URL {
        guard !urls.isEmpty else { throw FileConverter.Failure.unsupported }
        let made = try await FileConverter.staged(into: directory) { work in
            let out = work.appendingPathComponent(zipName(for: urls))
            var arguments = ["-c", "-k", "--sequesterRsrc"]
            if urls.count == 1 {
                arguments += ["--keepParent", urls[0].path, out.path]
            } else {
                // O `ditto` só junta uma origem: os arquivos vão antes para uma pasta (no APFS a cópia é um clone).
                let bundle = work.appendingPathComponent("itens", isDirectory: true)
                try FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
                for u in urls {
                    let dst = TrayStore.freeURL(for: u.lastPathComponent, in: bundle)
                    try FileManager.default.copyItem(at: u, to: dst)
                }
                arguments += [bundle.path, out.path]
            }
            try await Tools.run(URL(fileURLWithPath: "/usr/bin/ditto"), arguments, failure: String(localized: "Couldn’t compress"))
            return [out]
        }
        return made[0]
    }

    enum RenameError: LocalizedError, Equatable {
        case invalid, taken
        var errorDescription: String? {
            switch self {
            case .invalid: String(localized: "Invalid name: no “/” or “:”, and no dot at the start")
            case .taken: String(localized: "A file with that name already exists")
            }
        }
    }

    /// Renomeia no lugar. Sem extensão no nome novo, fica a antiga; nunca sobrescreve.
    @discardableResult
    nonisolated static func rename(_ url: URL, to newName: String) throws -> URL {
        var name = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains(":") else { throw RenameError.invalid }
        let ext = url.pathExtension
        // "Relatório v1.2" não troca a extensão: o "2" não é um tipo conhecido.
        let typed = (name as NSString).pathExtension
        if !ext.isEmpty, typed.isEmpty || typed.lowercased() != ext.lowercased() && UTType(filenameExtension: typed)?.isDeclared != true {
            name += ".\(ext)"
        }
        guard name != url.lastPathComponent else { return url }
        let dst = url.deletingLastPathComponent().appendingPathComponent(name)
        // Trocar só maiúsculas é o mesmo arquivo no APFS comum.
        if name.lowercased() != url.lastPathComponent.lowercased(), FileManager.default.fileExists(atPath: dst.path) {
            throw RenameError.taken
        }
        try FileManager.default.moveItem(at: url, to: dst)
        return dst
    }
}
