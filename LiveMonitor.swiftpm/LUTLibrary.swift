import Foundation

/// Imported .cube files, copied into the app's Application Support folder.
final class LUTLibrary: ObservableObject {
    @Published private(set) var names: [String] = []
    let directory: URL

    struct ImportResult {
        var imported: [String] = []
        var failures: [String] = []
    }

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        directory = base.appendingPathComponent("LUTs", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        reload()
    }

    func reload() {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        names = files
            .filter { $0.pathExtension.lowercased() == "cube" }
            .map(\.lastPathComponent)
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    func fileURL(for name: String) -> URL {
        directory.appendingPathComponent(name)
    }

    static func displayName(_ name: String) -> String {
        (name as NSString).deletingPathExtension
    }

    /// Validates each file by parsing it, then copies it in. Files with the same name are replaced.
    func importFiles(_ sources: [URL]) -> ImportResult {
        var result = ImportResult()
        let fm = FileManager.default
        for source in sources {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            do {
                _ = try CubeLUT.load(from: source)
                let name = source.deletingPathExtension().lastPathComponent + ".cube"
                let destination = fileURL(for: name)
                if fm.fileExists(atPath: destination.path) { try fm.removeItem(at: destination) }
                try fm.copyItem(at: source, to: destination)
                result.imported.append(name)
            } catch {
                result.failures.append("\(source.lastPathComponent): \(error.localizedDescription)")
            }
        }
        reload()
        return result
    }

    func delete(_ name: String) {
        try? FileManager.default.removeItem(at: fileURL(for: name))
        reload()
    }
}
