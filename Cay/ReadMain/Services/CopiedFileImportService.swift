import Foundation

/// Owns a sandbox copy. Keep this object, rather than just its URL, across sheets or tasks.
nonisolated final class CopiedImportFile: Identifiable, Sendable {
    let id = UUID()
    let url: URL
    private let cleanupURL: URL

    fileprivate init(url: URL, directory: URL) {
        self.url = url
        self.cleanupURL = directory
    }

    /// UIKit has already copied this file into our sandbox in import mode.
    init(pickerCopy url: URL) {
        self.url = url
        self.cleanupURL = url
    }

    deinit {
        try? FileManager.default.removeItem(at: cleanupURL)
    }
}

/// Copies external open-URL inputs. Document picker inputs already arrive as sandbox copies.
nonisolated struct CopiedFileImportService: Sendable {
    static let shared = CopiedFileImportService()

    let stagingDirectory: URL
    private let startAccessing: @Sendable (URL) -> Bool
    private let stopAccessing: @Sendable (URL) -> Void

    init(
        stagingDirectory: URL = FileManager.default.temporaryDirectory
            .appendingPathComponent("CayImports", isDirectory: true),
        startAccessing: @escaping @Sendable (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stopAccessing: @escaping @Sendable (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    ) {
        self.stagingDirectory = stagingDirectory
        self.startAccessing = startAccessing
        self.stopAccessing = stopAccessing
    }

    /// Call once at app launch, before accepting imports, to remove copies left by termination.
    func removeAbandonedCopies() {
        try? FileManager.default.removeItem(at: stagingDirectory)
    }

    /// A failed batch releases every copy; duplicate filenames each get their own directory.
    func copyFiles(_ urls: [URL]) throws -> [CopiedImportFile] {
        var files: [CopiedImportFile] = []
        for url in urls {
            try Task.checkCancellation()
            files.append(try copyFile(url))
        }
        try Task.checkCancellation()
        return files
    }

    private func copyFile(_ source: URL) throws -> CopiedImportFile {
        guard source.isFileURL else { throw CocoaError(.fileReadUnsupportedScheme) }
        let accessing = startAccessing(source)
        defer { if accessing { stopAccessing(source) } }

        let directory = stagingDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        let destination = directory.appendingPathComponent(source.lastPathComponent)
        let fm = FileManager.default
        var copied = false
        var committed = false
        defer { if !committed { try? fm.removeItem(at: directory) } }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)

        var coordinationError: NSError?
        var copyError: Error?
        NSFileCoordinator().coordinate(readingItemAt: source, options: [], error: &coordinationError) { url in
            do {
                let values = try url.resourceValues(forKeys: [.isRegularFileKey])
                guard values.isRegularFile == true else { throw CocoaError(.fileReadUnsupportedScheme) }
                try fm.copyItem(at: url, to: destination)
                copied = true
            } catch {
                copyError = error
            }
        }
        if let coordinationError { throw coordinationError }
        if let copyError { throw copyError }
        guard copied else { throw CocoaError(.fileReadUnknown) }
        committed = true
        return CopiedImportFile(url: destination, directory: directory)
    }
}
