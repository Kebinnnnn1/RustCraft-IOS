import Foundation

// Run with the actual Foundation import code in the Mac build before linking
// Horizon. Only fixtures under a disposable temporary folder are touched.
@main
struct ImportTests {
    static func main() throws {
        precondition(ImportSource.zip.asCopy && ImportSource.modArchive.asCopy && ImportSource.png.asCopy)
        precondition(!ImportSource.folder.asCopy)
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try LocalImports.prepare(folder)
        defer { try? fm.removeItem(at: folder) }
        try LocalImports.prepare(folder)
        let data = Data("test".utf8)
        for name in ["skin.PNG", "example.HMOD", "one.zip", "two.ZIP", "notes.txt", ".partial.zip"] {
            try data.write(to: folder.appendingPathComponent(name))
        }
        let world = folder.appendingPathComponent("world", isDirectory: true)
        try fm.createDirectory(at: world, withIntermediateDirectories: true)
        try data.write(to: world.appendingPathComponent("level.dat"))
        try fm.createSymbolicLink(at: folder.appendingPathComponent("linked.zip"),
                                  withDestinationURL: folder.appendingPathComponent("one.zip"))

        func check(_ types: [ImportSource], _ expected: Set<String>) throws {
            let matches = try LocalImports.scan(types, in: folder)
            precondition(Set(matches.map { $0.url.lastPathComponent }) == expected)
            for item in matches {
                let bytes = try item.read { url in
                    try Data(contentsOf: item.source == .folder ? url.appendingPathComponent("level.dat") : url)
                }
                precondition(bytes == data)
            }
        }
        try check([.zip, .folder], ["one.zip", "two.ZIP", "world"])
        try check([.folder], ["world"])
        try check([.png], ["skin.PNG"])
        try check([.modArchive, .folder], ["example.HMOD", "one.zip", "two.ZIP", "world"])

        let copy = folder.appendingPathComponent("picker.zip")
        try data.write(to: copy)
        try autoreleasepool {
            let selected = ImportFile(picked: copy, source: .zip)
            let first = try selected.read { try Data(contentsOf: $0) }
            let retry = try selected.read { try Data(contentsOf: $0) }
            precondition(first == data && retry == data)
        }
        precondition(!fm.fileExists(atPath: copy.path))
        try check([.zip], ["one.zip", "two.ZIP"])
        print("Import sources, filtering, coordinated reads, retries and temporary copy cleanup passed.")
    }
}
