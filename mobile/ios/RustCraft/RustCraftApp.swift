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
    static var resourcesReady = false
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
        SuiteMic.shared.prepare()
        EngineLaunch.resourcesReady = Disk.hasClientResources
        if EngineLaunch.resourcesReady && EngineLaunch.begin() {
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
            if launcher { SuiteMic.shared.suspend(); rc_client_input(6, 0, 0, 0) }
        }
    }
    @Published var rotationError = false
    @Published private(set) var rotating = false
    private(set) var requested = false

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
        SuiteMic.shared.activate()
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
        let attaching = host?.parent !== parent
        if let existing = host, !attaching {
            controller = existing
        } else {
            host?.willMove(toParent: nil)
            host?.view.removeFromSuperview()
            host?.removeFromParent()
            controller = UIHostingController(rootView: ClientRoot())
            parent.addChild(controller)
            controller.view.backgroundColor = .clear
            controller.view.isOpaque = false
            controller.view.translatesAutoresizingMaskIntoConstraints = false
            host = controller
        }
        // Follow the actual container across picker presentation and rotation.
        if controller.view.superview !== view {
            view.addSubview(controller.view)
            NSLayoutConstraint.activate([
                controller.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
                controller.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
                controller.view.topAnchor.constraint(equalTo: view.topAnchor),
                controller.view.bottomAnchor.constraint(equalTo: view.bottomAnchor)
            ])
            if attaching { controller.didMove(toParent: parent) }
        }
        // Metal installs its layer after the launcher. Keep the transparent
        // controls above it even when a resource reload replaces that layer.
        controller.view.layer.zPosition = 100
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
                      let type = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt else { return }
                if type == AVAudioSession.InterruptionType.began.rawValue {
                    SuiteMic.shared.suspend()
                    return
                }
                guard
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
        .onReceive(NotificationCenter.default.publisher(for: AVAudioSession.routeChangeNotification)
            .receive(on: RunLoop.main)) { _ in
                if !client.launcher { SuiteMic.shared.updateRoute() }
            }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            if !client.launcher { client.activateAudio() }
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
            SuiteMic.shared.suspend()
            rc_client_input(3, 0, 0, 0)
        }
    }
}

extension Color {
    static let flame = Color(red: 1, green: 0.535, blue: 0.27)
    static let night = Color(red: 0.071, green: 0.086, blue: 0.114)
    static let surface = Color(red: 0.13, green: 0.15, blue: 0.19)
    static let ember = Color(red: 1, green: 0.39, blue: 0.115)
    static let ink = Color(red: 0.062, green: 0.064, blue: 0.105)
}

struct Glass: ViewModifier {
    var radius: CGFloat
    func body(content: Content) -> some View {
        content.background(Color.surface, in: RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private struct PixelHills: View {
    var body: some View {
        Canvas { context, size in
            let step = size.width / 24
            let unit = size.height / 9
            let sun = min(size.width * 0.11, size.height * 0.55)
            context.fill(Path(CGRect(x: size.width * 0.72, y: 0, width: sun, height: sun)), with: .color(.flame))
            func ridge(_ heights: [Int], _ color: Color) {
                var path = Path()
                for (x, height) in heights.enumerated() {
                    let h = CGFloat(height) * unit
                    path.addRect(CGRect(x: CGFloat(x) * step, y: size.height - h, width: step + 0.25, height: h))
                }
                context.fill(path, with: .color(color))
            }
            ridge([1,2,3,3,5,6,6,5,4,3,2,2,3,4,5,5,4,3,2,2,3,3,4,4], Color(red: 0.28, green: 0.36, blue: 0.45))
            ridge([1,2,2,3,3,3,2,2,1,1,1,2,2,2,3,3,3,3,4,4,4,3,3,3], Color(red: 0.4, green: 0.52, blue: 0.55))
            let pine = Color(red: 0.09, green: 0.16, blue: 0.21)
            ridge([4,4,3,3,2,2,2,1,1,1,1,1,1,2,2,2,2,2,2,3,3,3,4,4], pine)
            for x in [2, 20, 22] {
                let height = CGFloat(x == 22 ? 8 : 6)
                for i in 0..<3 {
                    let width = unit * CGFloat(i + 1)
                    context.fill(Path(CGRect(x: CGFloat(x)*step - width/2, y: (9 - height + CGFloat(i))*unit,
                                             width: width, height: 2*unit)), with: .color(pine))
                }
            }
        }.clipped()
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
    case home = "Home", library = "Library", worlds = "Worlds", servers = "Servers", settings = "Settings"
    var icon: String {
        switch self {
        case .home: return "house.fill"
        case .worlds: return "globe.americas.fill"
        case .servers: return "server.rack"
        case .settings: return "slider.horizontal.3"
        case .library: return "square.stack.3d.up.fill"
        }
    }
}

enum Panel: String, Identifiable {
    case profile, settings, performance, server
    var id: String { rawValue }
}

extension ImportSource {
    var contentTypes: [UTType] {
        switch self {
        case .png: return [.png]
        case .zip: return [.zip]
        case .folder: return [.folder]
        case .modArchive:
            // Some Files providers report custom archives as generic data.
            // Disk.copy checks the extension and Horizon validates the manifest.
            return [UTType(importedAs: "org.horizon-rust.hmod"), .zip, .data]
        }
    }
}

// Use a SwiftUI list for the shared Imports folder. This path never presents
// a document picker or needs an iCloud document provider.
struct LocalRequest: Identifiable {
    let id = UUID()
    let title: String
    let sources: [ImportSource]
    let multiple: Bool
    let receive: ([ImportFile]) -> Void
}

private struct LocalImportList: View {
    let request: LocalRequest
    @Environment(\.dismiss) private var dismiss
    @State private var items: [ImportFile] = []
    @State private var checked = Set<URL>()
    @State private var scanning = true
    @State private var error: String?

    private func reload() async {
        scanning = true
        defer { scanning = false }
        do {
            let sources = request.sources
            items = try await Task.detached(priority: .userInitiated) {
                try LocalImports.scan(sources)
            }.value
            checked.formIntersection(items.map(\.url))
            error = nil
        } catch {
            items = []
            checked.removeAll()
            self.error = error.localizedDescription
        }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("In Files, copy your downloaded items to On My iPhone → RustCraft → Imports. Come back here and tap Refresh.")
                        .font(.subheadline)
                    Button("Refresh") { Task { await reload() } }.disabled(scanning)
                }
                Section(request.title) {
                    if scanning { ProgressView("Checking Imports…") }
                    else if let error { Text(error) }
                    else if items.isEmpty { Text("No matching items in Imports.").foregroundStyle(.secondary) }
                    else {
                        ForEach(items, id: \.url) { item in
                            Button {
                                if !checked.insert(item.url).inserted { checked.remove(item.url) }
                                else if !request.multiple { checked = [item.url] }
                            } label: {
                                HStack {
                                    Label(item.url.lastPathComponent, systemImage: item.source == .folder ? "folder" : "doc")
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    Image(systemName: checked.contains(item.url) ? "checkmark.circle.fill" : "circle")
                                }.contentShape(Rectangle())
                            }
                        }
                    }
                }
            }
            .navigationTitle("Local Imports").navigationBarTitleDisplayMode(.inline)
            .task { await reload() }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(checked.count > 1 ? "Import (\(checked.count))" : "Import") {
                        let selection = items.filter { checked.contains($0.url) }
                        checked.removeAll()
                        dismiss()
                        if !selection.isEmpty { request.receive(selection) }
                    }.disabled(scanning || checked.isEmpty)
                }
            }
        }
    }
}

// Keep one delegate for the launcher's lifetime. UIKit owns dismissal. Start
// reading in the delegate even if the transition is interrupted or cancelled.
@MainActor
final class FilesPicker: NSObject, ObservableObject, UIDocumentPickerDelegate, UIAdaptivePresentationControllerDelegate {
    @Published var local: LocalRequest?
    weak var anchor: UIView?
    private weak var active: UIDocumentPickerViewController?
    private var receive: (([URL]) -> Void)?

    func open(_ source: ImportSource, store: LibraryStore, multiple: Bool = false,
              receive: @escaping ([ImportFile]) -> Void) {
        func present(_ retries: Int) {
            guard let root = anchor?.window?.rootViewController else {
                store.importResult = "Could not open Files. Try Local Imports."
                return
            }
            // Wait for the setup dialog or menu to leave the presentation stack.
            guard root.presentedViewController == nil else {
                guard retries > 0 else { store.importResult = "Close the dialog and try again."; return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { present(retries - 1) }
                return
            }
            store.importResult = nil
            let picker = UIDocumentPickerViewController(forOpeningContentTypes: source.contentTypes, asCopy: source.asCopy)
            picker.allowsMultipleSelection = multiple
            picker.delegate = self
            picker.presentationController?.delegate = self
            self.receive = { urls in
                guard !urls.isEmpty else { store.importResult = "Files returned no items. Try Local Imports."; return }
                receive(urls.map { ImportFile(picked: $0, source: source) })
            }
            active = picker
            root.present(picker, animated: true)
        }
        DispatchQueue.main.async { present(10) }
    }

    func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
        guard controller === active else { return }
        let callback = receive
        receive = nil
        active = nil
        callback?(urls)
    }

    func documentPickerWasCancelled(_ controller: UIDocumentPickerViewController) {
        guard controller === active else { return }
        receive = nil
        active = nil
    }

    func presentationControllerDidDismiss(_ presentationController: UIPresentationController) {
        if let picker = presentationController.presentedViewController as? UIDocumentPickerViewController {
            documentPickerWasCancelled(picker)
        }
    }
}

struct PickerAnchor: UIViewRepresentable {
    let files: FilesPicker
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        files.anchor = view
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { files.anchor = view }
}

struct Launcher: View {
    @ObservedObject private var client = ClientOverlay.shared
    @State private var chooseResources = false
    @StateObject private var files = FilesPicker()

    private func selectResources(_ source: ImportSource) {
        files.open(source, store: store, receive: importSelection)
    }

    @MainActor private func importSelection(_ selection: [ImportFile]) {
        guard let file = selection.first else { store.importResult = "Choose one ZIP or folder."; return }
        guard !importing, !store.busy else { store.importResult = "Another import is in progress."; return }
        store.importResult = nil
        let url = file.url
        let idle = UIApplication.shared.isIdleTimerDisabled
        UIApplication.shared.isIdleTimerDisabled = true
        let progress = Progress(totalUnitCount: 3)
        stage = progress
        startedAt = Date()
        importing = true
        preparationText = "Opening \(url.lastPathComponent)…"
        Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = idle
                importing = false
                preparationText = ""
            }
            do {
                try await Task.detached(priority: .userInitiated) {
                    try Disk.installResources(file, progress: progress)
                    guard Disk.hasClientResources else {
                        throw ImportFailure("The installed resources failed verification.")
                    }
                }.value
                ready = true
                scheduleLaunch()
            } catch {
                store.importResult = "Could not import \(url.lastPathComponent). \(error.localizedDescription)"
            }
        }
    }
    @State private var importing = false
    @State private var stage = Progress(totalUnitCount: 3)
    @State private var startedAt = Date()
    @State private var preparationText = ""
    @State private var ready = EngineLaunch.resourcesReady
    @State private var needsReopen = false
    private var canPlay: Bool { client.linked && ready && !needsReopen }
    @MainActor private func scheduleLaunch() {
        do {
            EngineLaunch.resourcesReady = true
            needsReopen = true
            try EngineLaunch.request()
            store.importResult = "Resources ready. Close RustCraft from the app switcher and reopen it once. Choose Start Game or Controls when you’re ready."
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
            try await Task.detached(priority: .userInitiated) {
                try Preparation.install(index, progress: progress)
                guard Disk.hasClientResources else { throw ImportFailure("Resource verification failed.") }
            }.value
            ready = true
            scheduleLaunch()
        } catch { store.problem = error.localizedDescription }
    }
    @EnvironmentObject private var store: LibraryStore
    @AppStorage("player") private var player = "Player"
    @State private var page: Page = .home
    @State private var panel: Panel?
    @State private var practice = false
    @Environment(\.dynamicTypeSize) private var textSize
    @AppStorage("phoneOverrides") private var overrides = false
    @AppStorage("phoneProfile") private var savedProfile = Data()
    @AppStorage("interactionMode") private var touch: InteractionMode = .hybrid
    @State private var checking = false

    private var graphics: String {
        guard overrides else { return "Managed by Horizon" }
        let preset = (try? JSONDecoder().decode(PhoneProfile.self, from: savedProfile)) ?? .horizon
        if preset == .saver { return "Saver" }
        if preset == .performance { return "Performance" }
        if preset == .quality { return "Quality" }
        return preset.scale == 0 ? "Default" : "Custom"
    }

    private var primaryTitle: String {
        if store.busy { return "Library busy…" }
        if checking { return "Checking files…" }
        if importing { return "Preparing…" }
        if client.rotating { return "Rotating…" }
        if canPlay { return "Start Game" }
        return ready ? "Reopen app" : "Prepare resources"
    }

    @MainActor private func play() {
        guard !checking, !store.busy, !importing, !client.rotating else { return }
        if ready {
            checking = true
            Task {
                defer { checking = false }
                let valid = await Task.detached(priority: .userInitiated) { Disk.hasClientResources }.value
                guard valid else {
                    EngineLaunch.resourcesReady = false
                    ready = false
                    store.problem = "The 26.4 resources are incomplete. Prepare them again before playing."
                    return
                }
                guard !store.busy, page == .home, panel == nil, !practice else { return }
                if canPlay { client.start() } else { scheduleLaunch() }
            }
        } else if Preparation.pack != nil {
            Task { await prepare() }
        } else { chooseResources = true }
    }

    private func row(_ title: String, _ value: String, _ destination: Panel) -> some View {
        Button { panel = destination } label: {
            let layout = textSize.isAccessibilitySize
                ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
                : AnyLayout(HStackLayout(spacing: 10))
            layout {
                Text(title).font(.body.weight(.semibold))
                if !textSize.isAccessibilitySize { Spacer(minLength: 0) }
                Text(value).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.trailing)
                if !textSize.isAccessibilitySize { Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.secondary) }
            }.padding(.vertical, 8).frame(maxWidth: .infinity, minHeight: 54, alignment: .leading).contentShape(Rectangle())
        }
    }

    private var setup: some View {
        VStack(spacing: 0) {
            row(page == .home ? "Graphics" : "Performance", graphics, .performance)
            Divider()
            row(page == .home ? "Touch mode" : "Controls & engine", touch.rawValue.capitalized, .settings)
            if page == .settings {
                Divider()
                row("Player profile", player, .profile)
                if !client.requested {
                    Divider()
                    Button("Import game resources") { chooseResources = true }
                        .frame(maxWidth: .infinity, minHeight: 54, alignment: .leading)
                        .disabled(store.busy)
                }
            }
        }.padding(.horizontal, 18).glass(16)
    }

    private var home: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text("Play").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 6) {
                    Text("HORIZON  /  26.4").font(.caption.bold()).tracking(1.6).foregroundStyle(Color.flame)
                    Text(canPlay ? "Ready to play" : ready ? "Resources ready" : "Set up Horizon")
                        .font(.title2.bold()).padding(.top, 8)
                    Text(canPlay ? "Resources prepared" : ready ? "Reopen RustCraft to finish setup" : "Prepare your 26.4 resources to play")
                        .font(.subheadline).foregroundStyle(.secondary)
                    PixelHills().frame(height: 64).accessibilityHidden(true)
                }.padding(.horizontal, 16).padding(.top, 20).padding(.bottom, 10)
                    .background(Color(red: 0.14, green: 0.18, blue: 0.23), in: RoundedRectangle(cornerRadius: 18))
                Button(action: play) {
                    Label(primaryTitle, systemImage: canPlay ? "play.fill" : "arrow.down.circle.fill")
                        .font(.headline).foregroundStyle(Color.night)
                        .frame(maxWidth: .infinity, minHeight: 60)
                        .background(Color.flame, in: RoundedRectangle(cornerRadius: 15))
                }.disabled(importing || checking || store.busy || client.rotating)
                Button { practice = true } label: {
                    Text("Controls").font(.headline).frame(maxWidth: .infinity, minHeight: 52).glass(14)
                }
                Text("SETUP").font(.caption.bold()).tracking(1.4).foregroundStyle(.secondary).padding(.top, 12)
                setup
            }.padding(.vertical, 12)
        }
    }

    @ViewBuilder private var section: some View {
        switch page {
        case .home: home
        case .settings:
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Settings").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
                    setup
                }.padding(.vertical, 12)
            }
        case .servers:
            if store.serversReady { ServersPage { panel = .server } }
            else { loadState(servers: true) }
        case .worlds, .library:
            if store.itemsReady { FilesPage(worlds: page == .worlds).id(page) }
            else { loadState(servers: false) }
        }
    }

    private func loadState(servers: Bool) -> some View {
        Group {
            if let error = servers ? store.serverError : store.libraryError {
                VStack { Text(error); Button("Retry") { Task { await store.load(servers: servers) } }.frame(minHeight: 44) }
            } else { ProgressView("Loading…") }
        }.task(id: servers) {
            if (servers ? store.serverError : store.libraryError) == nil {
                await store.load(servers: servers)
            }
        }
    }

    private var tabs: some View {
        HStack(spacing: 0) {
            ForEach(Page.allCases, id: \.self) { item in
                Button { page = item } label: {
                    VStack(spacing: 5) {
                        Image(systemName: item.icon).font(.system(size: 19, weight: .medium))
                        Text(item.rawValue).font(.caption2.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    }.dynamicTypeSize(...DynamicTypeSize.xLarge)
                        .foregroundStyle(item == page ? Color.flame : Color.secondary)
                        .frame(maxWidth: .infinity, minHeight: 56).contentShape(Rectangle())
                }.accessibilityLabel(item.rawValue)
                    .accessibilityAddTraits(page == item ? .isSelected : [])
            }
        }.overlay(alignment: .top) { Divider() }
    }

    var body: some View {
        VStack(spacing: 6) {
            HStack(spacing: 10) {
                Brand().frame(width: 36, height: 36).accessibilityHidden(true)
                Text("RustCraft").font(.title3.bold())
                Spacer()
                Button { panel = .profile } label: {
                    Avatar().frame(width: 30, height: 30).frame(width: 44, height: 44).glass(22)
                }.accessibilityLabel("Player profile, \(player)")
            }
            if let message = store.importResult {
                HStack(spacing: 8) {
                    Button { store.problem = message } label: {
                        Text(message).font(.subheadline).multilineTextAlignment(.leading)
                            .lineLimit(3).frame(maxWidth: .infinity, alignment: .leading)
                    }
                    Button { store.importResult = nil } label: {
                        Image(systemName: "xmark").frame(width: 44, height: 44)
                    }.accessibilityLabel("Dismiss import result")
                }.padding(.leading, 12).padding(.vertical, 6).glass(12)
            }
            section.frame(maxWidth: .infinity, maxHeight: .infinity)
            if !store.batchProgress.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text(store.batchProgress).font(.footnote).lineLimit(2)
                    ProgressView(value: store.batchFraction == 0 ? nil : store.batchFraction).tint(.flame)
                }.padding(.vertical, 6)
            }
            tabs
        }.padding(.horizontal, 18).frame(maxWidth: 760)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.night.ignoresSafeArea())
        .ignoresSafeArea(.keyboard, edges: .bottom)
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .statusBarHidden()
        .disabled(importing || checking || client.rotating)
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
        .background(PickerAnchor(files: files))
        .environmentObject(files)
        .task {
            // Make the shared folder visible in Files before initial setup.
            do { try await Task.detached(priority: .utility) { try LocalImports.prepare() }.value }
            catch { store.importResult = "Could not create Imports. " + error.localizedDescription }
        }
        .sheet(item: $files.local) { request in LocalImportList(request: request) }
        .sheet(item: $panel) { item in
            switch item {
            case .settings: Preferences()
            case .performance:
                NavigationStack {
                    PerformancePage().navigationTitle("Performance").navigationBarTitleDisplayMode(.inline)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { panel = nil } } }
                }
            case .profile:
                if store.itemsReady { Profile() }
                else { loadState(servers: false) }
            case .server: AddServer()
            }
        }
        .fullScreenCover(isPresented: $practice) { Practice() }
        .confirmationDialog("Set up Horizon 26.4", isPresented: $chooseResources, titleVisibility: .visible) {
            Button("Import ZIP") { selectResources(.zip) }
            Button("Open folder") { selectResources(.folder) }
            Button("Local Imports") {
                files.local = LocalRequest(title: "Game resources", sources: [.zip, .folder], multiple: false,
                                           receive: importSelection)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text(ready ? "Replace installed resources with a verified 26.4 ZIP or prepared folder. If Files won’t open it, use Local Imports." : "Choose the 26.4 ZIP or prepared folder. If Files won’t open it, use Local Imports.")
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
