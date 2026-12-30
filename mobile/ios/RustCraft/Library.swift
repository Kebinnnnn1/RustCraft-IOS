import SwiftUI
import UniformTypeIdentifiers
import ImageIO

enum ContentKind: String, Codable, CaseIterable {
    case world = "World", pack = "Resource pack", shader = "Shader pack", skin = "Skin", mod = "Horizon mod"
    var packDirectory: URL? {
        switch self {
        case .pack: return Disk.root.appendingPathComponent("resourcepacks", isDirectory: true)
        case .shader: return Disk.root.appendingPathComponent("shaderpacks", isDirectory: true)
        default: return nil
        }
    }
    var symbol: String {
        switch self {
        case .world: return "mountain.2.fill"
        case .pack: return "shippingbox.fill"
        case .shader: return "sun.max.fill"
        case .skin: return "person.fill"
        case .mod: return "puzzlepiece.extension.fill"
        }
    }
}

struct LocalItem: Identifiable, Codable {
    let id: UUID
    let kind: ContentKind
    let name: String
    let bytes: Int64
    let chunks: Int
    let date: Date
    // Installed entries come from directory enumeration. Never trust a path
    // from a legacy item.json when removing a library item.
    var installed = false
    enum CodingKeys: String, CodingKey { case id, kind, name, bytes, chunks, date }
    var folder: URL {
        if installed, let dir = kind.packDirectory { return dir.appendingPathComponent(name, isDirectory: true) }
        if kind == .mod { return Disk.mods.appendingPathComponent(name + ".hmod") }
        return Disk.root.appendingPathComponent(id.uuidString, isDirectory: true)
    }
    var file: URL { folder.appendingPathComponent(kind == .skin ? "skin.png" : "content") }
    var subtitle: String {
        if installed { return kind.rawValue + "  ·  Installed" }
        if kind == .pack { return "Resource pack  ·  Library only" }
        let size = ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
        return kind == .world ? "\(chunks.formatted()) chunks  ·  \(size)" : "\(kind.rawValue)  ·  \(size)"
    }
}

struct SavedServer: Identifiable, Codable {
    var id = UUID()
    let name: String
    let host: String
    let port: UInt16
}

struct ImportFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum Disk {
    static let root = URL.applicationSupportDirectory.appendingPathComponent("RustCraft", isDirectory: true)
    static let servers = root.appendingPathComponent("servers.json")
    static let resources = root.appendingPathComponent("resources", isDirectory: true)
    private static func prepared(_ folder: URL) -> Bool {
        struct Manifest: Decodable {
            let minecraft: String
            let data_version: Int
            let schema: Int
        }
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("horizon-resources.json")),
              let manifest = try? JSONDecoder().decode(Manifest.self, from: data),
              manifest.minecraft == "26.4", manifest.data_version == Int(rc_world_version()),
              manifest.schema == 7 else { return false }
        return ["assets", "data", "worldgen", "asset-index.json", "block-tags.json"].allSatisfy {
            FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path)
        }
    }
    static var hasClientResources: Bool { prepared(resources) }

    static func installResources(_ folder: URL, zipped: Bool, progress: Progress) throws {
        // The picker holds the security scope until this coordinated read finishes.
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        let staging = root.appendingPathComponent(".resources-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        var problem: NSError?
        var copied: Result<Void, Error>?
        NSFileCoordinator().coordinate(readingItemAt: folder, options: [], error: &problem) { source in
            copied = Result {
                progress.completedUnitCount = 1
                if zipped {
                    guard rc_unpack_resources(source.path, staging.path) else {
                        throw ImportFailure("Could not extract the ZIP. Check that it’s downloaded, unencrypted, and you have enough free space.")
                    }
                    return
                }
                guard prepared(source) else {
                    throw ImportFailure("Open the prepared 26.4 folder containing horizon-resources.json, assets, data, worldgen, asset-index.json and block-tags.json. Make sure all files are downloaded.")
                }
                try fm.copyItem(at: source, to: staging)
            }
        }
        if let problem { throw problem }
        guard let copied else { throw ImportFailure("Could not read the resource folder.") }
        try copied.get()
        progress.completedUnitCount = 2
        var scanError: Error?
        guard let files = fm.enumerator(at: staging, includingPropertiesForKeys: [.isSymbolicLinkKey],
                                        errorHandler: { _, error in scanError = error; return false }) else {
            throw ImportFailure("Could not inspect the copied resources.")
        }
        for case let url as URL in files {
            if try url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == true {
                throw ImportFailure("Linked resources are unsupported.")
            }
        }
        if let scanError { throw scanError }
        let candidate: URL
        if prepared(staging) {
            candidate = staging
        } else {
            let children = try fm.contentsOfDirectory(at: staging, includingPropertiesForKeys: nil,
                                                      options: .skipsHiddenFiles).filter { prepared($0) }
            guard children.count == 1 else {
                throw ImportFailure("Choose a ZIP containing one complete 26.4 resource folder with horizon-resources.json.")
            }
            candidate = children[0]
        }
        if fm.fileExists(atPath: resources.path) {
            _ = try fm.replaceItemAt(resources, withItemAt: candidate)
        } else {
            try fm.moveItem(at: candidate, to: resources)
        }
    }

    // Publish a separate playable save only after copying every region. Never
    // overwrite a world that Horizon may have already opened or modified.
    static func installWorld(_ item: LocalItem) throws {
        guard item.kind == .world else { throw ImportFailure("Select a world folder.") }
        let fm = FileManager.default
        let saves = root.appendingPathComponent("saves", isDirectory: true)
        let destination = saves.appendingPathComponent(item.id.uuidString, isDirectory: true)
        try fm.createDirectory(at: saves, withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: destination.path) else {
            throw ImportFailure("This copy is already in Horizon’s singleplayer list.")
        }
        let staging = root.appendingPathComponent(".save-" + UUID().uuidString)
        defer { try? fm.removeItem(at: staging) }
        try fm.copyItem(at: item.file, to: staging)
        try fm.moveItem(at: staging, to: destination)
    }

    static let mods = root.appendingPathComponent("horizon-mods", isDirectory: true)

    // Horizon may save its in-memory settings until the process exits.
    // Stage launcher edits independently and merge before the next mod scan.
    private static let pending = root.appendingPathComponent("ios-mod-changes.json")
    private static let lock = NSLock()

    static func selectMod(_ id: String, enabled: Bool) throws {
        lock.lock()
        defer { lock.unlock() }
        guard !id.isEmpty, !id.contains(":"), !id.contains(where: { $0.isNewline }) else {
            throw ImportFailure("Invalid mod ID.")
        }
        var changes: [String: Bool] = [:]
        if FileManager.default.fileExists(atPath: pending.path) {
            changes = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: pending))
        }
        changes[id] = enabled
        try JSONEncoder().encode(changes).write(to: pending, options: .atomic)
    }

    static func applyModChanges() throws {
        guard FileManager.default.fileExists(atPath: pending.path) else { return }
        let changes = try JSONDecoder().decode([String: Bool].self, from: Data(contentsOf: pending))
        let file = root.appendingPathComponent("horizon-mods.txt")
        let text = FileManager.default.fileExists(atPath: file.path)
            ? try String(contentsOf: file, encoding: .utf8) : ""
        let keys = Set(changes.keys.map { "mod." + $0 })
        var lines = text.components(separatedBy: "\n").filter {
            let key = $0.prefix { $0 != ":" }.trimmingCharacters(in: .whitespaces)
            return !keys.contains(key)
        }
        if lines.last == "" { lines.removeLast() }
        for id in changes.keys.sorted() where changes[id] == true {
            if FileManager.default.fileExists(atPath: mods.appendingPathComponent(id + ".hmod").path) {
                lines.append("mod." + id + ":true")
            }
        }
        try (lines.joined(separator: "\n") + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: pending)
    }

    static func read() throws -> [LocalItem] {
        let fm = FileManager.default
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        try fm.createDirectory(at: mods, withIntermediateDirectories: true)
        var items = try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: .skipsHiddenFiles)
            .compactMap { url -> LocalItem? in
                guard UUID(uuidString: url.lastPathComponent) != nil else { return nil }
                let metadata = url.appendingPathComponent("item.json")
                guard let data = try? Data(contentsOf: metadata),
                      let item = try? JSONDecoder().decode(LocalItem.self, from: data),
                      url.lastPathComponent == item.id.uuidString else { return nil }
                return item
            }
        for url in try fm.contentsOfDirectory(at: mods, includingPropertiesForKeys: nil)
            where url.pathExtension == "hmod" {
            let info = try url.resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            items.append(LocalItem(id: UUID(), kind: .mod, name: url.deletingPathExtension().lastPathComponent,
                                   bytes: Int64(info.fileSize ?? 0), chunks: 0, date: info.creationDate ?? .distantPast))
        }
        for kind in [ContentKind.pack, .shader] {
            guard let parent = kind.packDirectory, fm.fileExists(atPath: parent.path) else { continue }
            guard try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { continue }
            let keys: Set<URLResourceKey> = [.isDirectoryKey, .isSymbolicLinkKey, .creationDateKey]
            for url in try fm.contentsOfDirectory(at: parent, includingPropertiesForKeys: Array(keys), options: .skipsHiddenFiles) {
                guard let info = try? url.resourceValues(forKeys: keys),
                      info.isDirectory == true, info.isSymbolicLink != true else { continue }
                items.append(LocalItem(id: UUID(), kind: kind, name: url.lastPathComponent,
                                       bytes: 0, chunks: 0, date: info.creationDate ?? .distantPast, installed: true))
            }
        }
        return items.sorted { $0.date > $1.date }
    }

    static func add(_ url: URL, kind: ContentKind) throws -> LocalItem {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var problem: NSError?
        var result: Result<LocalItem, Error>?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &problem) { source in
            result = Result { try copy(source, kind: kind) }
        }
        if let problem { throw problem }
        guard let result else { throw ImportFailure("The selected file is unavailable.") }
        return try result.get()
    }

    static func copy(_ source: URL, kind: ContentKind, storedName: String? = nil) throws -> LocalItem {
        let fm = FileManager.default
        let id = UUID()
        let staging = root.appendingPathComponent(".import-" + id.uuidString, isDirectory: true)
        try fm.createDirectory(at: staging, withIntermediateDirectories: true)
        defer { if fm.fileExists(atPath: staging.path) { try? fm.removeItem(at: staging) } }
        let destination = staging.appendingPathComponent(kind == .skin ? "skin.png" : "content")
        var size: Int64 = 0
        var chunks = 0
        func transfer(_ input: URL, _ output: URL, depth: Int) throws {
            let info = try input.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey, .isDirectoryKey, .fileSizeKey])
            guard depth < 64, info.isSymbolicLink != true else {
                throw ImportFailure("Linked files and deeply nested folders are unsupported.")
            }
            if info.isDirectory == true {
                try fm.createDirectory(at: output, withIntermediateDirectories: false)
                for child in try fm.contentsOfDirectory(at: input, includingPropertiesForKeys: nil) {
                    let name = child.lastPathComponent
                    if name == "session.lock" || name == ".DS_Store" { continue }
                    try transfer(child, output.appendingPathComponent(name), depth: depth + 1)
                }
            } else if info.isRegularFile == true {
                try fm.copyItem(at: input, to: output)
                size += Int64(info.fileSize ?? 0)
                if kind == .world && output.pathExtension.lowercased() == "mca" &&
                    output.deletingLastPathComponent().lastPathComponent == "region" {
                    let count = output.path.withCString { rc_region_chunks($0) }
                    guard count >= 0 else { throw ImportFailure("Unreadable region file \(input.lastPathComponent).") }
                    chunks += Int(count)
                }
            } else { throw ImportFailure("This file type cannot be imported.") }
        }
        if let parent = kind.packDirectory {
            let info = try source.resourceValues(forKeys: [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey])
            let directory = info.isDirectory == true
            guard info.isSymbolicLink != true, directory || (info.isRegularFile == true && source.pathExtension.lowercased() == "zip") else {
                throw ImportFailure("Choose a ZIP or a pack folder.")
            }
            let name = storedName ?? (directory ? source : source.deletingPathExtension()).lastPathComponent
            guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"),
                  !name.contains(where: { $0.isNewline }) else { throw ImportFailure("Rename this pack and try again.") }
            let item = LocalItem(id: id, kind: kind, name: name, bytes: 0, chunks: 0, date: Date(), installed: true)
            try fm.createDirectory(at: parent, withIntermediateDirectories: true)
            guard try parent.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                throw ImportFailure("Cannot install to a linked folder.")
            }
            guard !fm.fileExists(atPath: item.folder.path) else {
                throw ImportFailure("Already installed. Rename the new pack or remove the existing one first.")
            }
            if directory {
                try transfer(source, destination, depth: 0)
            } else if !rc_unpack_resources(source.path, destination.path) {
                throw ImportFailure("Cannot extract this ZIP. Check its format, size and available storage.")
            }
            let ready = staging.appendingPathComponent("ready", isDirectory: true)
            guard rc_stage_pack(destination.path, ready.path, kind == .shader) else {
                let marker = kind == .shader ? "a shaders folder" : "pack.mcmeta"
                throw ImportFailure("Choose one pack containing " + marker + " at its root or inside one wrapper folder.")
            }
            try fm.moveItem(at: ready, to: item.folder)
            return item
        }
        if kind == .mod {
            let info = try source.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
            guard info.isDirectory == true || (info.isRegularFile == true &&
                  ["hmod", "zip"].contains(source.pathExtension.lowercased())) else {
                throw ImportFailure("Choose a Horizon .hmod, ZIP or mod folder. Java .jar mods need a Horizon port.")
            }
            try transfer(source, destination, depth: 0)
            var output = [CChar](repeating: 0, count: 1024)
            let valid = rc_mod_id(destination.path, &output, 1024)
            let modID = String(cString: output)
            guard valid else { throw ImportFailure("Invalid Horizon mod. " + modID) }
            guard !modID.isEmpty, !modID.contains("/"), !modID.contains(":"),
                  !modID.contains(where: { $0.isNewline }) else { throw ImportFailure("Invalid mod ID.") }
            let item = LocalItem(id: id, kind: kind, name: modID, bytes: size, chunks: 0, date: Date())
            try fm.createDirectory(at: mods, withIntermediateDirectories: true)
            guard !fm.fileExists(atPath: item.folder.path) else {
                throw ImportFailure("\(modID) is installed. Remove it before importing a replacement.")
            }
            try fm.moveItem(at: destination, to: item.folder)
            do { try selectMod(modID, enabled: true) }
            catch { try? fm.removeItem(at: item.folder); throw error }
            return item
        }
        if kind == .skin {
            let attributes = try source.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
            guard attributes.isRegularFile == true, (attributes.fileSize ?? .max) <= 2_097_152,
                  let image = CGImageSourceCreateWithURL(source as CFURL, nil),
                  CGImageSourceGetType(image) as String? == UTType.png.identifier,
                  let props = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
                  props[kCGImagePropertyPixelWidth] as? Int == 64,
                  let height = props[kCGImagePropertyPixelHeight] as? Int, [32, 64].contains(height),
                  CGImageSourceCreateImageAtIndex(image, 0, nil) != nil else {
                throw ImportFailure("Choose a 64 × 64 or 64 × 32 PNG skin under 2 MB.")
            }
        } else {
            let marker = "level.dat"
            let file = source.appendingPathComponent(marker)
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  values.isRegularFile == true, (values.fileSize ?? 0) > 0 else {
                throw ImportFailure("Choose the folder containing \(marker).")
            }
        }
        try transfer(source, destination, depth: 0)
        let name = kind == .skin ? source.deletingPathExtension().lastPathComponent : source.lastPathComponent
        let item = LocalItem(id: id, kind: kind, name: name, bytes: size, chunks: chunks, date: Date())
        try JSONEncoder().encode(item).write(to: staging.appendingPathComponent("item.json"), options: .atomic)
        try fm.moveItem(at: staging, to: item.folder)
        return item
    }
}

private final class GameRows {
    struct Row {
        let name: String
        let detail: String
        let port: UInt16
    }
    var rows: [Row] = []

    static func read(servers: Bool) -> [Row] {
        let sink = GameRows()
        rc_game_entries(Disk.root.path, servers, Unmanaged.passUnretained(sink).toOpaque()) { raw, name, detail, port in
            guard let raw, let name, let detail else { return }
            let target = Unmanaged<GameRows>.fromOpaque(raw).takeUnretainedValue()
            target.rows.append(Row(name: String(cString: name), detail: String(cString: detail), port: port))
        }
        return sink.rows
    }
}

@MainActor
final class LibraryStore: ObservableObject {
    @Published private(set) var gameWorlds: [(name: String, folder: String)] = []
    @Published private(set) var gameServers: [SavedServer] = []

    func refreshGame(servers: Bool) async {
        let rows = await Task.detached(priority: .userInitiated) { GameRows.read(servers: servers) }.value
        guard !Task.isCancelled else { return }
        if servers {
            gameServers = rows.map { SavedServer(name: $0.name, host: $0.detail, port: $0.port) }
        } else {
            gameWorlds = rows.map { ($0.name, $0.detail) }
        }
    }

    @Published var items: [LocalItem] = []
    @Published var servers: [SavedServer] = []
    @Published var busy = false
    @Published var batchProgress = ""
    @Published private(set) var itemsReady = false
    @Published private(set) var serversReady = false
    @Published private(set) var libraryError: String?
    @Published private(set) var serverError: String?
    @Published private(set) var batchFraction = 0.0
    @Published private(set) var retryCount = 0
    private var retryBatch: (urls: [URL], kind: ContentKind, name: String?)?
    private var readingItems = false
    private var readingServers = false
    @Published var problem: String?
    @Published var selectedSkin = UserDefaults.standard.string(forKey: "skin") ?? "" {
        didSet { UserDefaults.standard.set(selectedSkin, forKey: "skin") }
    }
    func load(servers onlyServers: Bool) async {
        if onlyServers {
            guard !serversReady, !readingServers else { return }
            readingServers = true
            serverError = nil
            defer { readingServers = false }
            do {
                servers = try await Task.detached(priority: .userInitiated) { () throws -> [SavedServer] in
                    try FileManager.default.createDirectory(at: Disk.root, withIntermediateDirectories: true)
                    guard FileManager.default.fileExists(atPath: Disk.servers.path) else { return [] }
                    return try JSONDecoder().decode([SavedServer].self, from: Data(contentsOf: Disk.servers))
                }.value
                serversReady = true
            } catch { serverError = error.localizedDescription }
        } else {
            guard !itemsReady, !readingItems else { return }
            readingItems = true
            libraryError = nil
            defer { readingItems = false }
            do {
                items = try await Task.detached(priority: .userInitiated) { try Disk.read() }.value
                itemsReady = true
            } catch { libraryError = error.localizedDescription }
        }
    }

    func retryPacks() async {
        guard let batch = retryBatch else { return }
        await addPacks(batch.urls, kind: batch.kind, storedName: batch.name)
    }
    func clearRetry() {
        retryBatch = nil
        retryCount = 0
    }
    func save(_ list: [SavedServer]) {
        do {
            try JSONEncoder().encode(list).write(to: Disk.servers, options: .atomic)
            servers = list
        } catch { problem = error.localizedDescription }
    }
    func add(_ url: URL, kind: ContentKind) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let item = try await Task.detached(priority: .userInitiated) { try Disk.add(url, kind: kind) }.value
            items.insert(item, at: 0)
            if kind == .mod { problem = "Installed \(item.name). Close RustCraft and reopen it to load the mod." }
            if kind == .skin { selectedSkin = item.id.uuidString; problem = "Imported and selected " + item.name }
        } catch { problem = error.localizedDescription }
    }
    func addPacks(_ urls: [URL], kind: ContentKind, storedName: String? = nil) async {
        guard !busy, !urls.isEmpty, kind.packDirectory != nil else { return }
        busy = true
        clearRetry()
        batchFraction = 0
        defer { busy = false; batchProgress = "" }
        var failedURLs: [URL] = []
        var failures: [String] = []
        for (index, url) in urls.enumerated() {
            batchProgress = "\(kind.rawValue) · \(index + 1) of \(urls.count) · \(storedName ?? url.lastPathComponent)"
            do {
                let item = try await Task.detached(priority: .userInitiated) {
                    if let storedName { return try Disk.copy(url, kind: kind, storedName: storedName) }
                    return try Disk.add(url, kind: kind)
                }.value
                items.insert(item, at: 0)
            } catch {
                failedURLs.append(url)
                failures.append((storedName ?? url.lastPathComponent) + " · " + error.localizedDescription)
            }
            batchFraction = Double(index + 1) / Double(urls.count)
        }
        if !failedURLs.isEmpty {
            retryBatch = (failedURLs, kind, storedName)
            retryCount = failedURLs.count
        }
        let count = urls.count - failures.count
        let path = kind == .shader ? "Options → Horizon Settings → Shader Packs" : "Options → Resource Packs"
        var summary = "Installed \(count) of \(urls.count)."
        if count > 0 { summary += " Enable in " + path + "." }
        if !failures.isEmpty { summary += "\n\n" + failures.joined(separator: "\n") }
        problem = summary
    }

    func remove(_ item: LocalItem) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .userInitiated) {
                if item.kind == .mod { try Disk.selectMod(item.name, enabled: false) }
                try FileManager.default.removeItem(at: item.folder)
            }.value
            if item.kind == .mod { problem = "Reopen RustCraft to finish unloading the mod." }
            items.removeAll { $0.id == item.id }
            if selectedSkin == item.id.uuidString { selectedSkin = "" }
        } catch { problem = error.localizedDescription }
    }
    func install(_ item: LocalItem) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            try await Task.detached(priority: .userInitiated) { try Disk.installWorld(item) }.value
            await refreshGame(servers: false)
            problem = "Open Play → Singleplayer to find your world. Progress is saved separately from this import."
        } catch { problem = error.localizedDescription }
    }
}

struct FileList<Accessory: View, Rows: View>: View {
    let title: String
    let empty: Bool
    let message: String
    let icon: String
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var rows: () -> Rows
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(title).font(.title3.bold())
                Spacer()
                accessory().font(.subheadline.bold())
            }.padding(.horizontal, 18).frame(minHeight: 50)
            Divider()
            ScrollView {
                LazyVStack(spacing: 6) {
                    if empty {
                        HStack(spacing: 15) {
                            Image(systemName: icon).font(.title).foregroundStyle(Color.ember)
                            Text(message).font(.subheadline).fixedSize(horizontal: false, vertical: true)
                            Spacer()
                        }.padding(18)
                    } else { rows() }
                }.padding(8)
            }
        }.glass(24).frame(maxWidth: 850)
    }
}

struct ModReport {
    static let status = Disk.root.appendingPathComponent("ios-mod-status.json")
    static let join = Disk.root.appendingPathComponent("ios-mod-join.txt")
    var rows: [String: String] = [:]
    var connection = "No server configuration recorded this launch."

    static func beginLaunch() {
        for file in [status, join] { try? FileManager.default.removeItem(at: file) }
    }

    static func read() -> ModReport {
        var report = ModReport()
        if let data = try? Data(contentsOf: status),
           let rows = try? JSONDecoder().decode([String: String].self, from: data) {
            report.rows = rows
        }
        if let text = try? String(contentsOf: join, encoding: .utf8) {
            report.connection = text
        }
        return report
    }

    func details(_ items: [LocalItem]) -> String {
        var lines = ["RustCraft · Mod diagnostics", "Startup inventory · Both means shared with the server"]
        for id in rows.keys.sorted() { lines.append(id + " · " + (rows[id] ?? "")) }
        for item in items where item.kind == .mod && rows[item.name] == nil {
            lines.append(item.name + " · No startup result yet")
        }
        lines += ["", "Latest server configuration", connection]
        return lines.joined(separator: "\n")
            .replacingOccurrences(of: Disk.root.path, with: "<game>")
            .replacingOccurrences(of: NSHomeDirectory(), with: "<app>")
    }
}

struct FilesPage: View {
    @Environment(\.dynamicTypeSize) private var textSize
    @State private var expanded: ContentKind?
    @State private var report = ModReport()
    @State private var showingReport = false
    let worlds: Bool
    @EnvironmentObject private var store: LibraryStore
    @EnvironmentObject private var files: FilesPicker
    @State private var localFiles: [URL] = []
    @State private var removing: LocalItem?
    private var entries: [LocalItem] { store.items.filter { ($0.kind == .world) == worlds } }
    private func pick(_ type: ContentKind, _ source: ImportSource = .folder) {
        files.open(source, store: store, multiple: type.packDirectory != nil) { urls in
            importFiles(urls, type)
        }
    }

    private func importFiles(_ urls: [URL], _ type: ContentKind) {
        guard let first = urls.first else { store.problem = "Files returned no selection."; return }
        expanded = type
        Task {
            if type.packDirectory != nil { await store.addPacks(urls, kind: type) }
            else { await store.add(first, kind: type) }
        }
    }

    private func scanImports() async {
        do {
            localFiles = try await Task.detached(priority: .utility) {
                let folder = URL.documentsDirectory.appendingPathComponent("Imports", isDirectory: true)
                let fm = FileManager.default
                try fm.createDirectory(at: folder, withIntermediateDirectories: true)
                guard try folder.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else {
                    throw ImportFailure("Imports cannot be a linked folder.")
                }
                return try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isRegularFileKey],
                                                  options: .skipsHiddenFiles).filter {
                    let info = try $0.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
                    return info.isRegularFile == true && info.isSymbolicLink != true
                }.sorted { $0.lastPathComponent < $1.lastPathComponent }
            }.value
        } catch { store.problem = error.localizedDescription }
    }

    private var importBadge: some View {
        Label("Import", systemImage: "plus")
            .font(.subheadline.bold()).foregroundStyle(Color.flame)
            .padding(.horizontal, 12).frame(minHeight: 44)
            .background(Color(red: 0.23, green: 0.18, blue: 0.15), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private func importButton(_ type: ContentKind) -> some View {
        if type == .skin {
            Button { pick(.skin, .png) } label: { importBadge }
        } else {
            Menu {
                if type == .mod {
                    Button("Horizon mod (.hmod or ZIP)") { pick(.mod, .modArchive) }
                    Button("Horizon mod folder") { pick(.mod) }
                } else {
                    Button("Select ZIP files") { pick(type, .zip) }
                    Button("Choose folders") { pick(type, .folder) }
                }
            } label: { importBadge }
        }
    }

    @ViewBuilder private func category(_ title: String, _ type: ContentKind, _ hint: String) -> some View {
        let items = store.items.filter { $0.kind == type }
        let count = items.filter { $0.kind != .pack || $0.installed }.count
        let open = expanded == type
        let status = type == .skin ? "saved" : "installed"
        let formats = type == .skin ? "PNG" : type == .mod ? "Horizon mods" : "ZIP or folder"
        let layout = textSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 8))
            : AnyLayout(HStackLayout(spacing: 8))
        layout {
            Button { expanded = open ? nil : type } label: {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 6) {
                        Text(title).font(.headline)
                        Image(systemName: open ? "chevron.down" : "chevron.right")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Text("\(count) \(status) · \(formats)").font(.subheadline).foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                    .contentShape(Rectangle())
            }.accessibilityValue(open ? "Expanded" : "Collapsed")
            importButton(type).accessibilityLabel("Import " + title).disabled(store.busy)
        }.padding(14).glass(16)
        if open {
            Text(hint).font(.footnote).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 8)
            let extensions = type == .skin ? ["png"] : type == .mod ? ["hmod", "zip"] : ["zip"]
            let matches = localFiles.filter { extensions.contains($0.pathExtension.lowercased()) }
            Text("Files stuck? Copy files to On My iPhone → RustCraft → Imports, then scan below.")
                .font(.footnote).foregroundStyle(.secondary)
            Button("Scan local imports") { Task { await scanImports() } }
            if type.packDirectory != nil && matches.count > 1 {
                Button("Import all local ZIPs") { importFiles(matches, type) }.disabled(store.busy)
            }
            ForEach(matches, id: \.self) { url in
                Button("Import " + url.lastPathComponent) { importFiles([url], type) }.disabled(store.busy)
            }
            itemRows(items)
        }
    }

    private func itemRows(_ items: [LocalItem]) -> some View {
        ForEach(items) { item in
            HStack(spacing: 12) {
                if item.kind == .skin { Face(item: item).frame(width: 40, height: 40) }
                else { Image(systemName: item.kind.symbol).foregroundStyle(Color.ember).frame(width: 40) }
                VStack(alignment: .leading, spacing: 3) {
                    Text(item.name).bold().lineLimit(1)
                    Text(item.subtitle).font(.caption).foregroundStyle(.secondary)
                    if item.kind == .mod {
                        Text(report.rows[item.name] ?? "No startup result · reopen after import")
                            .font(.caption).lineLimit(2)
                    }
                }
                Spacer()
                if item.kind == .mod && report.rows[item.name]?.hasPrefix("Disabled") == true {
                    Button("Enable") {
                        do {
                            try Disk.selectMod(item.name, enabled: true)
                            store.problem = "Close and reopen RustCraft to enable " + item.name
                        } catch { store.problem = error.localizedDescription }
                    }.disabled(store.busy).frame(minHeight: 44)
                } else if item.kind == .pack && !item.installed {
                    Button("Install") {
                        Task { await store.addPacks([item.file], kind: .pack, storedName: item.name) }
                    }.disabled(store.busy).foregroundStyle(Color.ember).frame(minHeight: 44)
                } else if item.kind == .world {
                    Button("Add to game") { Task { await store.install(item) } }
                        .disabled(store.busy).foregroundStyle(Color.ember).frame(minHeight: 44)
                } else if item.kind == .skin {
                    Button(store.selectedSkin == item.id.uuidString ? "Selected" : "Use") {
                        store.selectedSkin = item.id.uuidString
                    }.foregroundStyle(Color.ember).frame(minHeight: 44)
                }
                Button { removing = item } label: {
                    Image(systemName: "trash").frame(width: 44, height: 44)
                }.disabled(store.busy).accessibilityLabel("Remove \(item.name)")
            }.padding(.horizontal, 8).padding(.vertical, 4)
                .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var library: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("Library").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    Spacer()
                    Button { showingReport = true } label: {
                        Image(systemName: "doc.text.magnifyingglass").frame(width: 44, height: 44)
                    }.accessibilityLabel("Mod diagnostics")
                }
                if store.retryCount > 0 {
                    HStack {
                        Button("Retry failed imports (\(store.retryCount))") {
                            Task { await store.retryPacks() }
                        }.foregroundStyle(Color.flame).disabled(store.busy)
                        Spacer()
                        Button { store.clearRetry() } label: {
                            Image(systemName: "xmark").frame(width: 44, height: 44)
                        }.accessibilityLabel("Dismiss retry")
                    }
                }
                category("Mods", .mod, "Import a Horizon mod. Reopen RustCraft to load newly installed mods.")
                category("Resource Packs", .pack, "Choose ZIPs or folders containing pack.mcmeta. Enable packs in Options → Resource Packs.")
                category("Shaders", .shader, "Choose ZIPs or folders containing shaders/. Enable them in Options → Horizon Settings → Shader Packs.")
                category("Skins", .skin, "Import a 64 × 64 or 64 × 32 PNG to use with your profile.")
            }.padding(.vertical, 12)
        }.task { await scanImports(); report = await Task.detached(priority: .utility) { ModReport.read() }.value }
    }

    var body: some View {
        Group {
            if worlds {
                FileList(title: "Local worlds", empty: entries.isEmpty && store.gameWorlds.isEmpty,
                         message: "Import a copy of a PC world folder containing level.dat. The original is unchanged.",
                         icon: "mountain.2") {
                    if store.busy { ProgressView() }
                    else {
                        Button { pick(.world) } label: {
                            Label("Import world", systemImage: "folder.badge.plus")
                        }.frame(minHeight: 44)
                    }
                } rows: {
                    ForEach(store.gameWorlds, id: \.folder) { world in
                        Label(world.name.isEmpty ? world.folder : world.name, systemImage: "globe")
                            .frame(maxWidth: .infinity, alignment: .leading).padding()
                            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
                    }
                    itemRows(entries.filter { item in
                        !store.gameWorlds.contains { $0.folder == item.id.uuidString }
                    })
                }.task { await store.refreshGame(servers: false) }
            } else { library }
        }
        .sheet(isPresented: $showingReport) {
            NavigationStack {
                ScrollView {
                    Text(report.details(entries)).font(.system(.footnote, design: .monospaced))
                        .textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading).padding()
                }
                .navigationTitle("Mod diagnostics")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showingReport = false }
                    }
                    ToolbarItemGroup(placement: .primaryAction) {
                        Button("Refresh") { Task { report = await Task.detached { ModReport.read() }.value } }
                        ShareLink(item: report.details(entries))
                    }
                }
            }
        }
        .alert("Remove local copy?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { item in
            Button("Remove", role: .destructive) { Task { await store.remove(item) } }
            Button("Cancel", role: .cancel) {}
        } message: { item in Text("Delete \(item.name) from RustCraft on this device? The original file stays in Files.") }
    }
}
