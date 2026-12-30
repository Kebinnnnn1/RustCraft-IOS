import Combine
import SwiftUI
import UIKit
import AVFoundation
import Darwin
import UniformTypeIdentifiers
import CryptoKit

// Piston supplies the exact index used by the PC build. The private IPA also
// carries the results of the PC's Java exporters, which cannot run under UIKit.
private enum Preparation {
    static let versionHash = "75b80faa89ef27c85ce7516cfadfd6d5b2c66c0bf06f5194307ec390090ebb0c"
    static let indexHash = "9bdf82a289ca963817d7391d7f5cfb55500f542a3eb839670313c86815c8ab1a"
    static let versionURL = "https://piston-meta.mojang.com/v1/packages/f28593f100192e4ff35c66734d29aad86fc7afd8/26.4.json"
    static let pack = Bundle.main.url(forResource: "Horizon26", withExtension: "zip")
    static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    static func verified(_ address: String, hash: String, fallback: String) async throws -> Data {
        if let url = URL(string: address), url.scheme == "https", url.host == "piston-meta.mojang.com" {
            do {
                let request = URLRequest(url: url, timeoutInterval: 12)
                let (data, response) = try await URLSession.shared.data(for: request)
                if (response as? HTTPURLResponse)?.statusCode == 200, digest(data) == hash { return data }
            } catch { try Task.checkCancellation() }
        }
        guard let url = Bundle.main.url(forResource: fallback, withExtension: "json"),
              let data = try? Data(contentsOf: url), digest(data) == hash else {
            throw ImportFailure("Could not verify 26.4. Check your connection and try again.")
        }
        return data
    }
    static func index() async throws -> Data {
        struct Manifest: Decodable {
            struct Index: Decodable { let url: String }
            let id: String
            let assetIndex: Index
        }
        let data = try await verified(versionURL, hash: versionHash, fallback: "PistonVersion")
        let version = try JSONDecoder().decode(Manifest.self, from: data)
        guard version.id == "26.4" else { throw ImportFailure("Unexpected Piston release.") }
        return try await verified(version.assetIndex.url, hash: indexHash, fallback: "PistonIndex")
    }
    static func install(_ index: Data, progress: Progress) throws {
        guard let pack else { throw ImportFailure("This build needs the private 26.4 resource pack.") }
        let fm = FileManager.default
        try fm.createDirectory(at: Disk.root, withIntermediateDirectories: true)
        let tmp = Disk.root.appendingPathComponent(".prepare-" + UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: tmp) }
        guard rc_unpack_resources(pack.path, tmp.path) else {
            throw ImportFailure("Extraction failed. Free at least 1 GB and try again.")
        }
        progress.completedUnitCount = 2
        try index.write(to: tmp.appendingPathComponent("asset-index.json"), options: .atomic)
        let manifest = try Data(contentsOf: tmp.appendingPathComponent("horizon-resources.json"))
        guard digest(manifest) == "697affec3ac1ea6639cae26b13849d57dd0461748753973ab1e758a52a4d6b7b",
              ["data", "assets", "worldgen", "horizon-data.bin", "gameplay-facts.json",
               "facts.json", "block-tags.json", "cached-collision.nbt"].allSatisfy({
                  fm.fileExists(atPath: tmp.appendingPathComponent($0).path)
              }) else { throw ImportFailure("The bundled resources do not match Horizon 26.4.") }
        if fm.fileExists(atPath: Disk.resources.path) {
            _ = try fm.replaceItemAt(Disk.resources, withItemAt: tmp)
        } else {
            try fm.moveItem(at: tmp, to: Disk.resources)
        }
    }
}

// A leftover startup log signals an interrupted launch. A one-shot retry
// overrides recovery, and a successful title frame clears the marker.
@MainActor
private enum EngineLaunch {
    static let ticket = Disk.root.appendingPathComponent(".launch-once")
    static let log = Disk.root.appendingPathComponent("window-startup.log")
    static var banner: UIStackView?
    static var presented = false

    static func showLoading(in window: UIWindow) {
        guard !presented, banner == nil else { return }
        let spinner = UIActivityIndicatorView(style: .medium)
        spinner.color = .white
        spinner.startAnimating()
        let label = UILabel()
        label.text = "Preparing graphics…"
        label.textColor = .white
        label.font = .preferredFont(forTextStyle: .headline)
        let stack = UIStackView(arrangedSubviews: [spinner, label])
        stack.layer.zPosition = 200
        stack.isUserInteractionEnabled = false
        stack.spacing = 12
        stack.isLayoutMarginsRelativeArrangement = true
        stack.layoutMargins = UIEdgeInsets(top: 14, left: 18, bottom: 14, right: 18)
        stack.backgroundColor = .black.withAlphaComponent(0.8)
        stack.layer.cornerRadius = 18
        stack.translatesAutoresizingMaskIntoConstraints = false
        window.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: window.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: window.centerYAnchor)
        ])
        banner = stack
    }

    static func loadingResources() {
        (banner?.arrangedSubviews.last as? UILabel)?.text = "Loading game resources…"
    }

    static func firstFrame() {
        presented = true
        banner?.removeFromSuperview()
        banner = nil
    }

    static var savedError: Int32 = -1
    static var notice: String?

    static func request() throws {
        try Data().write(to: ticket, options: .atomic)
    }

    static func begin() -> Bool {
        let requested = FileManager.default.fileExists(atPath: ticket.path)
        if !requested && FileManager.default.fileExists(atPath: log.path) {
            notice = "The launcher did not finish opening. Your files are still here."
            if let file = try? FileHandle(forReadingFrom: log) {
                defer { try? file.close() }
                if let end = try? file.seekToEnd() {
                    try? file.seek(toOffset: end > 900 ? end - 900 : 0)
                    if let bytes = try? file.read(upToCount: 900), !bytes.isEmpty {
                        notice = (notice ?? "") + "\n\n" + String(decoding: bytes, as: UTF8.self)
                    }
                }
            }
            return false
        }
        do { if requested { try FileManager.default.removeItem(at: ticket) } }
        catch { notice = error.localizedDescription; return false }
        let fd = open(log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        if fd >= 0 {
            savedError = dup(STDERR_FILENO)
            if savedError >= 0 { _ = dup2(fd, STDERR_FILENO) }
            close(fd)
        }
        return true
    }

    static func restoreError() {
        if savedError >= 0 {
            _ = dup2(savedError, STDERR_FILENO)
            close(savedError)
            savedError = -1
        }
    }

    static func started() {
        firstFrame()
        restoreError()
        // Reaching the title or game overlay confirms startup, even on a short session.
        try? FileManager.default.removeItem(at: log)
    }
}

@main
@MainActor
enum RustCraftApp {
    static func main() {
        let player = UserDefaults.standard.string(forKey: "player") ?? "Player"
        InteractionMode.migrate()
        ModReport.beginLaunch()
        do { try Disk.applyModChanges() }
        catch { EngineLaunch.notice = "Could not apply pending mod changes. " + error.localizedDescription }
        if Disk.hasClientResources && EngineLaunch.begin() {
            // winit calls UIApplicationMain. No SwiftUI App or second run loop.
            let status = rc_run_client(Disk.root.path, Disk.resources.path, player) { view, phase in
                MainActor.assumeIsolated {
                    guard let view else {
                        switch phase {
                        case 4: EngineLaunch.loadingResources()
                        case 5: EngineLaunch.started()
                        case 9, 10: ClientOverlay.shared.interact = phase == 9
                        case 8: ClientOverlay.shared.launcher = true
                        case 6, 7: ClientOverlay.shared.rotate(landscape: phase == 6)
                        default: break
                        }
                        return
                    }
                    let parent = Unmanaged<UIView>.fromOpaque(view).takeUnretainedValue()
                    ClientOverlay.shared.attach(parent, phase: phase)
                }
            }
            EngineLaunch.restoreError()
            EngineLaunch.notice = "Horizon returned before opening its window (code \(status)). Check the 26.4 resources."
        }
        UIApplicationMain(CommandLine.argc, CommandLine.unsafeArgv, nil,
                          NSStringFromClass(LauncherDelegate.self))
    }
}

@MainActor
private final class LauncherDelegate: UIResponder, UIApplicationDelegate {
    var window: UIWindow?
    func application(_ application: UIApplication,
                     didFinishLaunchingWithOptions options: [UIApplication.LaunchOptionsKey: Any]?) -> Bool {
        let window = UIWindow(frame: UIScreen.main.bounds)
        window.rootViewController = UIHostingController(rootView: ClientRoot())
        self.window = window
        window.makeKeyAndVisible()
        return true
    }
}

@MainActor
private final class ClientOverlay: ObservableObject {
    static let shared = ClientOverlay()
    @Published var playing = false
    @Published var interact = false
    @Published var flying = false
    @Published var loading = false
    @Published var launcher = true {
        didSet {
            guard linked, launcher != oldValue else { return }
            if launcher { rc_client_input(6, 0, 0, 0) }
        }
    }
    @Published var rotationError = false
    @Published private(set) var rotating = false
    private var requested = false

    func start() {
        guard linked, launcher, !rotating else { return }
        rotating = true
        rc_client_input(6, 1, 0, 0)
    }

    func rotate(landscape: Bool) {
        guard let window = host?.view.window else { return }
        window.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
        let mask: UIInterfaceOrientationMask = landscape ? .landscape : .allButUpsideDown
        window.windowScene?.requestGeometryUpdate(.iOS(interfaceOrientations: mask))
        guard landscape, rotating else { return }
        // Yield to UIKit before allowing Metal to allocate its first drawable.
        Task { @MainActor in
            for _ in 0..<60 {
                try? await Task.sleep(nanoseconds: 50_000_000)
                guard rotating else { return }
                let size = window.bounds.size
                if size.width > size.height && (host?.view.bounds.width ?? 0) > size.height {
                    rotating = false
                    beginGame(in: window)
                    return
                }
            }
            rotating = false
            rc_client_input(6, 0, 0, 0)
            rotationError = true
        }
    }

    func activateAudio() {
        do {
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            NSLog("RustCraft audio session: %@", error.localizedDescription)
        }
    }

    private func beginGame(in window: UIWindow) {
        activateAudio()
        if requested {
            launcher = false
            return
        }
        rc_device_memory(UInt32(clamping: ProcessInfo.processInfo.physicalMemory / 1048576))
        if UserDefaults.standard.bool(forKey: "phoneOverrides") {
            PhoneProfile.saved.apply()
        }
        requested = true
        loading = true
        launcher = false
        host?.view.isUserInteractionEnabled = false
        EngineLaunch.showLoading(in: window)
        rc_client_input(5, 0, 0, 0)
    }
    @Published var linked = false
    private weak var host: UIHostingController<ClientRoot>?
    func attach(_ view: UIView, phase: UInt8) {
        guard let parent = view.window?.rootViewController else { return }
        if phase == 3 {
            EngineLaunch.restoreError()
            try? FileManager.default.removeItem(at: EngineLaunch.log)
        } else {
            EngineLaunch.started()
            playing = phase == 1 || phase == 2
            flying = phase == 2
            loading = false
        }
        linked = true
        let controller: UIHostingController<ClientRoot>
        if let existing = host, existing.parent === parent {
            controller = existing
        } else {
            host?.willMove(toParent: nil)
            host?.view.removeFromSuperview()
            host?.removeFromParent()
            controller = UIHostingController(rootView: ClientRoot())
            parent.addChild(controller)
            controller.view.backgroundColor = .clear
            controller.view.isOpaque = false
            controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            view.addSubview(controller.view)
            controller.didMove(toParent: parent)
            host = controller
        }
        // Metal installs its layer after the launcher. Keep the transparent
        // controls above it even when a resource reload replaces that layer.
        if controller.view.superview !== view { view.addSubview(controller.view) }
        controller.view.layer.zPosition = 100
        controller.view.frame = view.bounds
        controller.view.isUserInteractionEnabled = true
        view.bringSubviewToFront(controller.view)
        controller.view.setNeedsLayout()
    }
}

private struct ClientRoot: View {
    @AppStorage("adaptiveThermal") private var adaptive = false
    @State private var heat = ProcessInfo.processInfo.thermalState

    private func updateHeat() {
        heat = ProcessInfo.processInfo.thermalState
        rc_thermal(adaptive ? UInt32(heat.rawValue) : 4)
    }
    @StateObject private var store = LibraryStore()
    @ObservedObject private var client = ClientOverlay.shared
    var body: some View {
        Group {
            if client.launcher {
                Launcher().environmentObject(store).task {
                    store.load()
                    if let message = EngineLaunch.notice {
                        EngineLaunch.notice = nil
                        store.problem = message
                    }
                }
            } else if client.loading {
                Color.clear.allowsHitTesting(false)
            } else if client.playing {
                Practice(contextual: client.interact, live: true, flying: client.flying)
            } else {
                HorizonMenu {
                    rc_client_input(3, 0, 0, 0)
                    client.launcher = true
                }
            }
        }
        .preferredColorScheme(.dark).tint(.ember)
        .onAppear { updateHeat() }
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.interruptionNotification)
            .receive(on: RunLoop.main)) { note in
                guard !client.launcher,
                      let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                      type == AVAudioSession.InterruptionType.ended.rawValue,
                      let options = note.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt,
                      AVAudioSession.InterruptionOptions(rawValue: options).contains(.shouldResume)
                else { return }
                client.activateAudio()
            }
        .onChange(of: adaptive) { _, _ in updateHeat() }
        .onReceive(NotificationCenter.default.publisher(for: ProcessInfo.thermalStateDidChangeNotification)
            .receive(on: RunLoop.main)) { _ in updateHeat() }
        .overlay(alignment: .bottom) {
            if adaptive && heat == .critical && !client.launcher {
                Text("Device too hot · Pause and let it cool")
                    .font(.caption.bold()).padding(6).background(.black.opacity(0.8))
                    .allowsHitTesting(false)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            rc_client_input(3, 0, 0, 0)
        }
    }
}

extension Color {
    static let ember = Color(red: 1, green: 0.39, blue: 0.115)
    static let ink = Color(red: 0.062, green: 0.064, blue: 0.105)
}

struct Glass: ViewModifier {
    var radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduce
    func body(content: Content) -> some View {
        let border = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(reduce ? Color.ink : Color.ink.opacity(0.36), in: border)
            .background(.ultraThinMaterial, in: border)
            .overlay(border.stroke(LinearGradient(colors: [.white.opacity(0.32), .white.opacity(0.08)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing), lineWidth: 0.8)
                .allowsHitTesting(false))
            .shadow(color: .black.opacity(0.14), radius: 14, y: 6)
    }
}

extension View {
    func glass(_ radius: CGFloat = 22) -> some View { modifier(Glass(radius: radius)) }
}

struct Brand: View {
    var body: some View {
        Canvas { context, size in
            let k = size.width / 1024
            func face(_ points: [(CGFloat, CGFloat)], _ tint: Color) {
                var path = Path()
                path.addLines(points.map { CGPoint(x: $0.0 * k, y: $0.1 * k) })
                path.closeSubpath()
                context.fill(path, with: .color(tint))
            }
            face([(512,123),(880,330),(512,535),(144,330)], Color(red: 1, green: 0.68, blue: 0.32))
            face([(144,398),(481,587),(481,918),(144,727)], .ember)
            face([(880,398),(543,587),(543,918),(880,727)], Color(red: 0.84, green: 0.23, blue: 0.07))
            face([(512,255),(646,330),(512,406),(378,330)], .ink)
        }.aspectRatio(1, contentMode: .fit)
    }
}

struct SceneArt: View {
    var body: some View {
        GeometryReader { proxy in
            Image("Sunset").resizable().scaledToFill()
                .frame(width: proxy.size.width, height: proxy.size.height)
                .clipped()
                .overlay(LinearGradient(colors: [.black.opacity(0.16), .clear, .black.opacity(0.25)],
                                        startPoint: .top, endPoint: .bottom))
        }
        .ignoresSafeArea().accessibilityHidden(true)
    }
}

enum Page: String, CaseIterable {
    case home = "Home", worlds = "Worlds", servers = "Servers", library = "Library", performance = "Performance"
    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .worlds: return "globe.americas.fill"
        case .servers: return "server.rack"
        case .performance: return "speedometer"
        case .library: return "square.stack.3d.up.fill"
        }
    }
}

enum Panel: String, Identifiable {
    case profile, settings, server
    var id: String { rawValue }
}

enum ImportSource: String, Identifiable {
    case zip, folder, modArchive

    var contentTypes: [UTType] {
        switch self {
        case .zip: return [.zip]
        case .folder: return [.folder]
        case .modArchive:
            // Some Files providers report custom archives as generic data.
            // Disk.copy checks the extension and Horizon validates the manifest.
            return [UTType(importedAs: "org.horizon-rust.hmod"), .zip, .data]
        }
    }
    var id: String { rawValue }
}

// A reference shared by the delegate and onDismiss avoids reading a stale
// SwiftUI selection when Files delivers a result during dismissal.
@MainActor
final class PendingImport {
    private var selection: (url: URL, source: ImportSource, scoped: Bool)?

    func receive(_ url: URL, source: ImportSource) {
        guard selection == nil else { return }
        let scoped = source == .folder && url.startAccessingSecurityScopedResource()
        selection = (url, source, scoped)
    }

    func take() -> (url: URL, source: ImportSource, scoped: Bool)? {
        defer { selection = nil }
        return selection
    }
}

struct ResourcePicker: UIViewControllerRepresentable {
    let source: ImportSource
    let finish: (URL?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(finish) }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        // Files delivers a local copy for archives. Directories must open in place.
        let picker = UIDocumentPickerViewController(
            forOpeningContentTypes: source.contentTypes,
            asCopy: source != .folder)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        var finish: ((URL?) -> Void)?
        init(_ finish: @escaping (URL?) -> Void) { self.finish = finish }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            finish?(urls.first)
            finish = nil
        }

        func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
            finish?(nil)
            finish = nil
        }
    }
}

struct Launcher: View {
    @ObservedObject private var client = ClientOverlay.shared
    @State private var chooseResources = false
    @State private var picker: ImportSource?
    @State private var pendingImport = PendingImport()

    @MainActor private func importSelection() {
        guard let (url, source, scoped) = pendingImport.take() else { return }
        let archive = source == .zip
        let idle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let progress = Progress(totalUnitCount: 3)
        stage = progress
        startedAt = Date()
        importing = true
        preparationText = "Opening \(url.lastPathComponent)…"
        Task {
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                UIApplication.shared.isIdleTimerDisabled = idle
                importing = false
                preparationText = ""
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    // Delete only the temporary archive provided by asCopy.
                    defer { if archive { try? FileManager.default.removeItem(at: url) } }
                    try Disk.installResources(url, zipped: archive, progress: progress)
                    guard Disk.hasClientResources else {
                        throw ImportFailure("The installed resources failed verification.")
                    }
                }.value
                ready = true
                scheduleLaunch()
            } catch {
                store.problem = "Could not import \(url.lastPathComponent). \(error.localizedDescription)"
            }
        }
    }
    @State private var importing = false
    @State private var stage = Progress(totalUnitCount: 3)
    @State private var startedAt = Date()
    @State private var preparationText = ""
    @State private var ready = Disk.hasClientResources
    @MainActor private func scheduleLaunch() {
        do {
            try EngineLaunch.request()
            store.problem = "Resources ready. Close RustCraft from the app switcher and reopen it once. Choose Start Game or Controls when you’re ready."
        } catch { store.problem = error.localizedDescription }
    }
    @MainActor private func prepare() async {
        guard !importing else { return }
        let progress = Progress(totalUnitCount: 3)
        stage = progress
        startedAt = Date()
        importing = true
        UIApplication.shared.isIdleTimerDisabled = true
        defer {
            UIApplication.shared.isIdleTimerDisabled = false
            importing = false
            preparationText = ""
        }
        do {
            preparationText = "Checking Piston for 26.4…"
            let index = try await Preparation.index()
            progress.completedUnitCount = 1
            try await Task.detached(priority: .userInitiated) { try Preparation.install(index, progress: progress) }.value
            guard Disk.hasClientResources else { throw ImportFailure("Resource verification failed.") }
            ready = true
            scheduleLaunch()
        } catch { store.problem = error.localizedDescription }
    }
    @EnvironmentObject private var store: LibraryStore
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @AppStorage("player") private var player = "Player"
    @State private var page: Page = .home
    @State private var panel: Panel?
    @State private var practice = false
    @Namespace private var navigation

    var body: some View {
        GeometryReader { proxy in
            let compact = proxy.size.height < 365
            let narrow = proxy.size.width < 740
            let portrait = proxy.size.height > proxy.size.width
            ZStack {
                SceneArt()
                if page != .home { Color.ink.opacity(0.46).ignoresSafeArea() }
                VStack(spacing: compact ? 6 : 12) {
                    HStack(spacing: 10) {
                        Brand().frame(width: 42, height: 42).accessibilityHidden(true)
                        Text(page == .home ? "MOBILE" : page.rawValue.uppercased())
                            .font(.system(size: 13, weight: .heavy, design: .rounded)).tracking(2.3)
                        Spacer()
                        Button { panel = .profile } label: {
                            HStack(spacing: 9) {
                                Avatar().frame(width: 29, height: 29)
                                if !narrow {
                                    Text(player).font(.subheadline.bold()).lineLimit(1)
                                        .truncationMode(.tail).fixedSize(horizontal: true, vertical: false)
                                }
                            }.padding(.leading, 8).padding(.trailing, narrow ? 8 : 16)
                                .frame(height: 44).glass(24)
                        }.accessibilityLabel("Player profile, \(player)")
                        Button { panel = .settings } label: {
                            Image(systemName: "gearshape.fill").frame(width: 44, height: 44).glass(24)
                        }.accessibilityLabel("Settings")
                    }
                    Group {
                        switch page {
                        case .home:
                            HStack {
                                VStack(alignment: portrait ? .center : .leading, spacing: compact ? 9 : 15) {
                                    HStack(spacing: 9) {
                                        Capsule().fill(Color.ember).frame(width: 24, height: 3)
                                        Text("HORIZON  26.4").tracking(2.6).font(.system(size: 12, weight: .bold))
                                    }
                                    Text("RustCraft").tracking(-3)
                                        .font(.system(size: min(99, proxy.size.height * 0.19, proxy.size.width * 0.18), weight: .black, design: .rounded))
                                        .minimumScaleFactor(0.6).lineLimit(1)
                                        .shadow(color: .black.opacity(0.18), radius: 10, y: 6)
                                    let actions = portrait ? AnyLayout(VStackLayout(spacing: 12)) : AnyLayout(HStackLayout(spacing: 12))
                                    actions {
                                        Button {
                                            if client.linked { client.start() }
                                            else if ready {
                                                scheduleLaunch()
                                            } else if Preparation.pack != nil {
                                                Task { await prepare() }
                                            } else { chooseResources = true }
                                        } label: {
                                            Label(client.linked ? (client.rotating ? "Rotating…" : "Start Game") : importing ? "Preparing…" : ready ? "Reopen app" : "Prepare resources",
                                                  systemImage: client.linked ? "play.fill" : "arrow.down.circle.fill")
                                                .padding(.horizontal, narrow ? 16 : 25).frame(minWidth: portrait ? 224 : nil).frame(height: compact ? 46 : 54)
                                                .background(LinearGradient(colors: [.ember, Color(red: 0.91, green: 0.255, blue: 0.035)],
                                                                           startPoint: .top, endPoint: .bottom), in: Capsule())
                                                .overlay(Capsule().stroke(.white.opacity(0.24)))
                                                .shadow(color: .ember.opacity(0.23), radius: 15, y: 6)
                                        }
                                        .disabled(importing || client.rotating)
                                        Button { practice = true } label: {
                                            Label("Controls", systemImage: "gamecontroller.fill")
                                                .padding(.horizontal, narrow ? 14 : 21).frame(minWidth: portrait ? 224 : nil).frame(height: compact ? 46 : 54).glass(30)
                                        }
                                    }.font(.system(size: narrow ? 14 : 16, weight: .bold, design: .rounded))
                                }.padding(.leading, narrow ? 3 : 18)
                                if !portrait { Spacer(minLength: 0) }
                            }
                        case .worlds: FilesPage(worlds: true)
                        case .servers: ServersPage { panel = .server }
                        case .library: FilesPage(worlds: false)
                        case .performance: PerformancePage()
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity).id(page)
                    HStack(spacing: 3) {
                        ForEach(Page.allCases, id: \.self) { item in
                            Button { page = item } label: {
                                HStack(spacing: 7) {
                                    Image(systemName: item.icon).foregroundStyle(item == page ? Color.ember : Color.white.opacity(0.8))
                                    if !narrow || page == item { Text(item.rawValue) }
                                }.font(.system(size: 14, weight: .semibold, design: .rounded))
                                    .padding(.horizontal, narrow ? 10 : 14).frame(height: 44)
                                    .background {
                                        if page == item {
                                            Capsule().fill(.white.opacity(0.14))
                                                .matchedGeometryEffect(id: "selected", in: navigation)
                                        }
                                    }.contentShape(Rectangle())
                            }.accessibilityLabel(item.rawValue)
                                .accessibilityAddTraits(page == item ? .isSelected : [])
                        }
                    }.padding(5).glass(28)
                }
                .padding(.horizontal, narrow ? 12 : 24)
                .padding(.vertical, compact ? 6 : 13)
                .frame(maxWidth: 1250)
            }
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.22), value: page)
        }
        .buttonStyle(.plain)
        .statusBarHidden()
        .foregroundStyle(.white)
        .overlay {
            if importing {
                ZStack {
                    Color.black.opacity(0.55).ignoresSafeArea()
                    TimelineView(.periodic(from: startedAt, by: 0.3)) { time in
                        let percent = rc_unpack_percent()
                        let step = stage.completedUnitCount
                        VStack(spacing: 12) {
                            Text("HORIZON 26.4").font(.caption.bold()).tracking(2).foregroundStyle(Color.ember)
                            Text(percent >= 0 ? "Extracting ZIP entries" : step == 2 ? "Verifying resources…" : step == 1 ? "Installing game files…" : preparationText)
                                .multilineTextAlignment(.center).font(.headline)
                            if percent >= 0 {
                                ProgressView(value: Double(percent), total: 100).tint(.ember)
                                Text("\(percent)% of entries").monospacedDigit()
                            } else {
                                ProgressView().tint(.white)
                            }
                            Text("Keep RustCraft open · \(Int(max(0, time.date.timeIntervalSince(startedAt))))s")
                                .font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
                        }.padding(22).frame(maxWidth: 340).glass().padding()
                    }
                }
            }
        }
        .sheet(item: $panel) { item in
            switch item {
            case .settings: Preferences()
            case .profile: Profile()
            case .server: AddServer()
            }
        }
        .fullScreenCover(isPresented: $practice) { Practice() }
        .confirmationDialog("Set up Horizon 26.4", isPresented: $chooseResources, titleVisibility: .visible) {
            Button("Import ZIP") { picker = .zip }
            Button("Open folder") { picker = .folder }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Select the 26.4 resources ZIP, or go inside the 26.4 folder and tap Open without selecting a file.")
        }
        .fullScreenCover(item: $picker, onDismiss: importSelection) { source in
            ResourcePicker(source: source) { url in
                if let url { pendingImport.receive(url, source: source) }
                picker = nil
            }
            .ignoresSafeArea()
        }
        .onChange(of: client.rotationError) { _, failed in
            if failed {
                client.rotationError = false
                store.problem = "Rotate your iPhone sideways and tap Start Game again."
            }
        }
        .alert("RustCraft", isPresented: Binding(get: { store.problem != nil },
                                               set: { if !$0 { store.problem = nil } })) {
            Button("OK", role: .cancel) { store.problem = nil }
        } message: { Text(store.problem ?? "") }
    }
}
