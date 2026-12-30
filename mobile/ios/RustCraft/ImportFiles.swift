import Foundation

struct ImportFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum ImportSource {
    case zip, folder, modArchive, png

    // UIDocumentPicker requires open-in-place for directory URLs. Request a
    // local copy for individual files, including every file in a batch.
    var asCopy: Bool { self != .folder }

    func accepts(_ url: URL, directory: Bool) -> Bool {
        if directory { return self == .folder }
        switch self {
        case .zip: return url.pathExtension.lowercased() == "zip"
        case .modArchive: return ["hmod", "zip"].contains(url.pathExtension.lowercased())
        case .png: return url.pathExtension.lowercased() == "png"
        case .folder: return false
        }
    }
}

// A selection lives through validation, installation and any pending pack retry.
// Files in the shared Imports folder always belong to the user.
final class ImportFile {
    let url: URL
    let source: ImportSource
    private let pickerCopy: Bool
    private let scoped: Bool

    init(picked url: URL, source: ImportSource) {
        self.url = url
        self.source = source
        pickerCopy = source.asCopy
        scoped = !source.asCopy && url.startAccessingSecurityScopedResource()
    }

    init(local url: URL, source: ImportSource) {
        self.url = url
        self.source = source
        pickerCopy = false
        scoped = false
    }

    deinit {
        if scoped { url.stopAccessingSecurityScopedResource() }
        // Never remove in-place selections, shared documents or provider URLs.
        if pickerCopy, url.isFileURL, !url.hasDirectoryPath,
           url.standardizedFileURL.pathComponents.starts(with: FileManager.default.temporaryDirectory.standardizedFileURL.pathComponents),
           (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true {
            try? FileManager.default.removeItem(at: url)
        }
    }

    func read<T>(_ body: @escaping (URL) throws -> T) throws -> T {
        defer { withExtendedLifetime(self) {} }
        // Files has already finished writing a private picker copy. Coordinating
        // that copy with the provider again can stall the first read.
        if pickerCopy { return try body(url) }
        var problem: NSError?
        var result: Result<T, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { source in
            result = Result {
                guard try source.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw ImportFailure("Linked files and folders cannot be imported.")
                }
                return try body(source)
            }
        }
        if let problem { throw problem }
        guard let result else {
            throw ImportFailure("Files could not read this item. Try a downloaded copy in Local Imports.")
        }
        return try result.get()
    }
}

enum LocalImports {
    static let directory = URL.documentsDirectory.appendingPathComponent("Imports", isDirectory: true)

    static func prepare(_ folder: URL = directory) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
            throw ImportFailure("Imports cannot be a linked folder.")
        }
    }

    static func scan(_ sources: [ImportSource], in folder: URL = directory) throws -> [ImportFile] {
        try prepare(folder)
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey, .isSymbolicLinkKey]
        let urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                               options: .skipsHiddenFiles)
        return urls.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
            .compactMap { url in
                guard let info = try? url.resourceValues(forKeys: keys), info.isSymbolicLink != true,
                      info.isRegularFile == true || info.isDirectory == true,
                      let source = sources.first(where: { $0.accepts(url, directory: info.isDirectory == true) })
                else { return nil }
                return ImportFile(local: url, source: source)
            }
    }
}
