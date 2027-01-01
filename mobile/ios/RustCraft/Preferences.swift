import SwiftUI
import UIKit
import os

// Skin files are immutable and named by import UUID. Only cache the
// composited 8 x 8 face, never the complete source texture.
private actor FaceCache {
    static let shared = FaceCache()
    private let faces = NSCache<NSUUID, UIImage>()

    init() { faces.countLimit = 32 }

    func image(_ id: UUID) -> UIImage? {
        if let face = faces.object(forKey: id as NSUUID) { return face }
        let file = Disk.root.appendingPathComponent(id.uuidString).appendingPathComponent("skin.png")
        guard let source = UIImage(contentsOfFile: file.path)?.cgImage,
              let context = CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        for x in [8, 40] {
            guard let layer = source.cropping(to: CGRect(x: CGFloat(x), y: 8, width: 8, height: 8)) else { continue }
            context.draw(layer, in: CGRect(x: 0, y: 0, width: 8, height: 8))
        }
        guard let result = context.makeImage() else { return nil }
        let image = UIImage(cgImage: result)
        faces.setObject(image, forKey: id as NSUUID)
        return image
    }
}

struct Face: View {
    let id: UUID
    @State private var thumbnail: UIImage?
    init(item: LocalItem) { id = item.id }
    init(id: UUID) { self.id = id }
    var body: some View {
        Group {
            if let thumbnail {
                Image(uiImage: thumbnail).interpolation(.none).resizable()
            } else {
                Image(systemName: "person.crop.circle.fill").resizable().scaledToFit().foregroundStyle(Color.flame)
            }
        }.clipShape(RoundedRectangle(cornerRadius: 6))
            .task(id: id) {
                let image = await FaceCache.shared.image(id)
                if !Task.isCancelled { thumbnail = image }
            }
    }
}

struct Avatar: View {
    @EnvironmentObject private var store: LibraryStore
    var body: some View {
        if let id = UUID(uuidString: store.selectedSkin) {
            Face(id: id)
        } else {
            Image(systemName: "person.crop.circle.fill").resizable().scaledToFit()
                .symbolRenderingMode(.palette).foregroundStyle(.white, Color.ember)
        }
    }
}

struct Profile: View {
    @EnvironmentObject private var store: LibraryStore
    @FocusState private var field: String?
    @Environment(\.dismiss) private var dismiss
    @AppStorage("player") private var name = "Player"
    @State private var draft = ""
    @State private var skin = ""
    private var valid: Bool {
        !draft.isEmpty && draft.count <= 16 && draft.utf8.allSatisfy {
            (65...90).contains($0) || (97...122).contains($0) || (48...57).contains($0) || $0 == 95
        }
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Player name", text: $draft).focused($field, equals: "player").textInputAutocapitalization(.never).autocorrectionDisabled()
                } footer: { Text("Local profile • 1–16 letters, digits or underscores.") }
                Section("Avatar") {
                    Picker("Skin", selection: $skin) {
                        Text("Default").tag("")
                        ForEach(store.items.filter { $0.kind == .skin }) { item in
                            Text(item.name).tag(item.id.uuidString)
                        }
                    }
                    if let item = store.items.first(where: { $0.id.uuidString == skin && $0.kind == .skin }) {
                        Face(item: item).frame(width: 68, height: 68)
                    } else { Text("Import PNG skins in Library.").foregroundStyle(.secondary) }
                }
            }
            .navigationTitle("Player profile").navigationBarTitleDisplayMode(.inline)
            .scrollDismissesKeyboard(.interactively)
            .submitLabel(.done)
            .onSubmit { field = nil }
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { field = nil }
                }
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { name = draft; store.selectedSkin = skin; dismiss() }.disabled(!valid)
                }
            }
        }.onAppear { draft = name; skin = store.selectedSkin }
    }
}

struct Preferences: View {
    @AppStorage("player") private var player = "Player"
    @State private var clientStatus = "Checking Horizon…"
    @Environment(\.dismiss) private var dismiss
    @AppStorage("smoothLook") private var smoothLook = false
    @AppStorage("sensitivity") private var sensitivity = 1.0
    @AppStorage("opacity") private var opacity = 0.78
    @State private var editingLayout = false
    @AppStorage("controlLayout") private var layout = Data()
    @AppStorage("buttonScale") private var scale = 1.0
    @AppStorage("leftHand") private var leftHand = false
    @AppStorage("invertY") private var invert = false
    @AppStorage("directTarget") private var direct = false
    @AppStorage("useJoystick") private var joystick = false
    @AppStorage("interactionMode") private var interaction: InteractionMode = .hybrid
    var body: some View {
        NavigationStack {
            Form {
                VoicePreferences(layout: $layout)
                Section("Split controls") {
                    Button("Edit layout") { editingLayout = true }
                        .fullScreenCover(isPresented: $editingLayout) { LayoutEditor() }
                    Toggle("Left-handed layout", isOn: $leftHand)
                    Toggle("Invert vertical look", isOn: $invert)
                    Toggle("Smooth camera turns", isOn: $smoothLook)
                    Text("Spreads some motion over the next frame. Leave off for immediate response.")
                        .font(.footnote).foregroundStyle(.secondary)
                    Toggle("Joystick", isOn: $joystick)
                    InteractionPicker(mode: $interaction)
                    if interaction != .buttons {
                        Picker("Targeting", selection: $direct) {
                            Text("Crosshair").tag(false)
                            Text("Direct touch").tag(true)
                        }.pickerStyle(.segmented)
                        Text("Direct touch targets where you tap in first person. Buttons and projectile aim use the crosshair.").font(.caption)
                    }
                    Text(interaction.hint)
                    Text("In Edit layout, drag to move, pinch to resize, or tap a button for Normal or Toggle mode. Use + to add a hotkey. Sneak defaults to Toggle and Descend to Normal.")
                        .font(.footnote).foregroundStyle(.secondary)
                    slider("Sensitivity", value: $sensitivity, range: 0.25...2.5)
                    slider("Button size", value: $scale, range: 0.85...1.3)
                    slider("Button opacity", value: $opacity, range: 0.3...1)
                    Button("Restore defaults") {
                        smoothLook = false
                        layout = Data()
                        sensitivity = 1; opacity = 0.78; scale = 1
                        leftHand = false; invert = false; interaction = .hybrid; direct = false; joystick = false
                    }
                }
                Section("Engine") {
                    LabeledContent("Horizon", value: "26.4")
                    LabeledContent("Network protocol", value: String(rc_protocol_version()))
                    LabeledContent("World data version", value: String(rc_world_version()))
                    Text(clientStatus)
                        .font(.footnote).foregroundStyle(.secondary)
                        .task {
                            let resources = Disk.root.appendingPathComponent("resources")
                            switch rc_validate_client(Disk.root.path, resources.path, player, nil) {
                            case 1:
                                clientStatus = "26.4 client linked. Launch settings accepted."
                            case 0:
                                clientStatus = "Client linked. Check the prepared 26.4 resources and launch settings."
                            default:
                                clientStatus = "Launcher only. World imports and control checks are available."
                            }
                        }
                }
            }.navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
    private func slider(_ name: String, value: Binding<Double>, range: ClosedRange<Double>) -> some View {
        VStack {
            LabeledContent(name, value: value.wrappedValue.formatted(.percent.precision(.fractionLength(0))))
            Slider(value: value, in: range, step: 0.05).accessibilityLabel(name)
        }
    }
}

struct PhoneProfile: Codable, Equatable {
    var scale = 80
    var fps = 60
    var chunks = 8
    var textures = 128
    var particles = 1
    var dynamic = true

    static let saver = PhoneProfile(scale: 60, fps: 30, chunks: 5, textures: 64, particles: 2, dynamic: true)
    static let performance = PhoneProfile()
    static let horizon = PhoneProfile(scale: 0)
    static let quality = PhoneProfile(scale: 100, fps: 60, chunks: 10, textures: 256, particles: 0, dynamic: false)
    static var saved: PhoneProfile {
        guard let data = UserDefaults.standard.data(forKey: "phoneProfile"),
              let value = try? JSONDecoder().decode(Self.self, from: data),
              [0, 50, 60, 65, 75, 80, 85, 100].contains(value.scale),
              [30, 60, 120].contains(value.fps),
              (2...16).contains(value.chunks), [64, 128, 256].contains(value.textures),
              (0...2).contains(value.particles) else { return .horizon }
        return value
    }

    func apply() {
        rc_set_performance(UInt32(scale), UInt32(fps), UInt32(chunks),
                           UInt32(textures), UInt32(particles), dynamic)
    }
}

struct PerformancePage: View {
    private static let sessionID = String(UUID().uuidString.prefix(8))
    @State private var profile = PhoneProfile.saved
    @State private var saved = PhoneProfile.saved
    @State private var error: String?
    @AppStorage("adaptiveThermal") private var adaptive = false
    @AppStorage("phoneOverrides") private var enabled = false
    @AppStorage("frameOverlay") private var showStats = false

    private var thermal: String {
        switch ProcessInfo.processInfo.thermalState {
        case .nominal: return "Normal"
        case .fair: return "Warm"
        case .serious: return "Hot"
        case .critical: return "Critical"
        @unknown default: return "Unknown"
        }
    }

    private func choices(_ title: String, _ selection: Binding<Int>, _ options: [Int], suffix: String = "") -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.subheadline.weight(.semibold))
            Picker(title, selection: selection) {
                ForEach(options, id: \.self) { value in
                    Text("\(value)\(suffix)").tag(value)
                }
            }.pickerStyle(.segmented)
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                TimelineView(.periodic(from: .now, by: 2)) { _ in
                    let available = ByteCountFormatter.string(fromByteCount: Int64(os_proc_available_memory()), countStyle: .memory)
                    VStack(alignment: .leading, spacing: 5) {
                        Label("Memory available to app  \(available)", systemImage: "memorychip")
                        Label("Device temperature  \(thermal)", systemImage: "thermometer.medium")
                        if ProcessInfo.processInfo.isLowPowerModeEnabled || ProcessInfo.processInfo.thermalState.rawValue >= 2 {
                            Text(ProcessInfo.processInfo.thermalState == .critical ? "Pause and let your device cool." : "Try Saver to reduce heat and battery use.").foregroundStyle(Color.ember)
                        }
                    }.font(.footnote.monospacedDigit())
                }
                Toggle("Adapt to device temperature", isOn: $adaptive)
                Text("When warm, reduces chunk work and caps 3D resolution at 85%, or 75% if GPU demand stays high. Serious heat limits it to 70% and 30 FPS. Critical heat limits it to 55% and 20 FPS. Menus stay sharp. Quality returns in stages as you cool down.")
                    .font(.footnote).foregroundStyle(.secondary)
                Toggle("Show gameplay diagnostics", isOn: $showStats)
                if showStats { FrameReadout() }
                LabeledContent("App session", value: Self.sessionID)
                    .font(.footnote.monospacedDigit())
                Text("A new ID means RustCraft started fresh. Returning to the launcher keeps the same session.")
                    .font(.footnote).foregroundStyle(.secondary)
                Divider()
                Toggle("Use RustCraft performance settings", isOn: $enabled)
                    .onChange(of: enabled) { _, on in
                        profile = saved
                        if on { saved.apply() } else { rc_disable_profile() }
                    }
                if !enabled {
                    Text("Horizon controls graphics. Your saved presets stay inactive.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                    preset("Max Performance (Saver)", .saver)
                    preset("Performance", .performance)
                    preset("Default", .horizon)
                    preset("Quality", .quality)
                }
                if profile.scale == 0 {
                    Text("Uses Horizon’s default resolution, frame rate, render distance, particles and texture budget.")
                        .font(.footnote).foregroundStyle(.secondary)
                } else {
                    choices(profile.dynamic && profile.scale != 100 ? "Minimum world resolution" : "World resolution", $profile.scale, [50, 60, 65, 75, 80, 85, 100], suffix: "%")
                    Toggle("Dynamic resolution", isOn: $profile.dynamic)
                    Text(profile.dynamic ? "At 100%, Horizon adjusts the world from 70% to 100%. Lower choices set the minimum. Menus stay sharp." : "Lower values reduce the number of pixels drawn in the world.")
                        .font(.footnote).foregroundStyle(.secondary)
                    choices("Frame rate limit", $profile.fps, [30, 60] + (UIScreen.main.maximumFramesPerSecond >= 120 ? [120] : []), suffix: " FPS")
                    Stepper("Render distance · \(profile.chunks) chunks", value: $profile.chunks, in: 2...16)
                    Text("Particles").font(.subheadline.weight(.semibold))
                    Picker("Particles", selection: $profile.particles) {
                        Text("All").tag(0)
                        Text("Reduced").tag(1)
                        Text("Minimal").tag(2)
                    }.pickerStyle(.segmented)
                    choices("Block texture memory", $profile.textures, [64, 128, 256], suffix: " MiB")
                    Text("Texture changes take effect when resources next load. iOS manages total app memory. Shorter render distances also reduce memory use.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Button {
                    do {
                        UserDefaults.standard.set(try JSONEncoder().encode(profile), forKey: "phoneProfile")
                        profile.apply()
                        saved = profile
                        error = nil
                    } catch { self.error = error.localizedDescription }
                } label: {
                    Text(profile == saved ? "Preset saved" : "Apply changes")
                        .bold().frame(maxWidth: .infinity).padding(12)
                        .background(Color.ember.opacity(profile == saved ? 0.35 : 0.9), in: Capsule())
                }.disabled(profile == saved)
                if let error { Text(error).foregroundStyle(.red) }
                }
            }.padding(18)
        }.frame(maxWidth: 780).glass(24).tint(.ember)
    }

    private func preset(_ name: String, _ value: PhoneProfile) -> some View {
        Button { profile = value } label: {
            Text(name).font(.subheadline.bold()).minimumScaleFactor(0.85).lineLimit(2).multilineTextAlignment(.center)
                .padding(.horizontal, 8).frame(maxWidth: .infinity, minHeight: 48)
                .background(profile == value ? Color.ember : .white.opacity(0.12), in: Capsule())
        }
    }
}

// Keep gameplay updates inside a fixed UIKit view. Changing a digit must
// never resize the SwiftUI controls hosting the Metal overlay.
struct FrameReadout: View {
    var body: some View {
        DiagnosticsPanel()
            .frame(maxWidth: 320)
            .frame(height: 116)
            .allowsHitTesting(false)
    }
}

private struct DiagnosticsPanel: UIViewRepresentable {
    func makeUIView(context: Context) -> DiagnosticsView { DiagnosticsView(frame: .zero) }
    func updateUIView(_ view: DiagnosticsView, context: Context) {}
    static func dismantleUIView(_ view: DiagnosticsView, coordinator: ()) { view.stop() }
}

private final class DiagnosticsView: UIView {
    private let label = UILabel()
    private var sampling: Task<Void, Never>?

    override init(frame: CGRect) {
        super.init(frame: frame)
        isUserInteractionEnabled = false
        backgroundColor = UIColor.black.withAlphaComponent(0.68)
        layer.cornerRadius = 6
        label.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        label.textColor = .white
        label.numberOfLines = 8
        label.lineBreakMode = .byTruncatingTail
        addSubview(label)
    }

    required init?(coder: NSCoder) { fatalError("Use init(frame:)") }

    override func layoutSubviews() {
        super.layoutSubviews()
        label.frame = bounds.insetBy(dx: 6, dy: 4)
    }

    func stop() {
        sampling?.cancel()
        sampling = nil
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        stop()
        guard window != nil else { return }
        sampling = Task { @MainActor [weak self] in
            var memory = "Memory pending"
            var tick = 0
            while !Task.isCancelled {
                guard self?.window != nil else { return }
                if UIApplication.shared.applicationState == .active {
                    // The frame bridge reads thread-local state on the game thread.
                    self?.refresh(memory: memory)
                    if tick % 5 == 0 {
                        memory = await Task.detached(priority: .utility) {
                            DiagnosticsView.footprint()
                        }.value
                    }
                    tick += 1
                }
                do { try await Task.sleep(nanoseconds: 1_000_000_000) }
                catch { return }
            }
        }
    }

    private func refresh(memory: String) {
        let next = Self.snapshot(memory: memory)
        guard next != label.text else { return }
        UIView.performWithoutAnimation { self.label.text = next }
    }

    nonisolated private static func footprint() -> String {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
        let capacity = Int(count)
        let status = withUnsafeMutablePointer(to: &info) { pointer in
            pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        return status == KERN_SUCCESS ? "App \(info.phys_footprint / 1048576) MiB" : "Memory unavailable"
    }

    private static func snapshot(memory: String) -> String {
        var d = [Float](repeating: 0, count: 10)
        d.withUnsafeMutableBufferPointer { rc_frame_stats($0.baseAddress) }
        guard d[9] > 0, d.allSatisfy({ $0.isFinite }) else { return memory + " · Waiting for gameplay" }
        var audio = [Float](repeating: 0, count: 3)
        audio.withUnsafeMutableBufferPointer { rc_audio_stats($0.baseAddress) }
        let first = audio[1] > 0 ? String(format: "%.1f ms", audio[1]) : "—"
        let gpu = d[4] < 0 ? "—" : String(format: "%.1f", d[4])
        var timing = [Float](repeating: 0, count: 24)
        timing.withUnsafeMutableBufferPointer { rc_pacing_stats($0.baseAddress) }
        let rare = timing[0] > 0 ? String(format: "%.0f", timing[0]) : "—"
        let bars = Array(" ▁▂▃▄▅▆▇█")
        let trace = String(timing[5..<20].map { bars[Int(min(8, max(0, $0 / 5)).rounded())] })
        let low = d[9] < 100 ? "—" : String(format: "%.0f", d[2])
        let summary = String(format: "%.0f FPS · %.0f avg · 1%% low %@", d[0], d[1], low)
            + " · 0.1% low \(rare)"
            + String(format: "\n%@ · ≈%.0f missed", trace, timing[1])
            + (timing[4] > 0 ? String(format: " · Look %.1f ms", timing[4]) : "")
            + String(format: "\nSlowest frame · %.1f ms wait · %.0f queued", timing[3], timing[2])
        let metal = String(format: "\nMetal peak · acquire %.2f · present %.2f ms", timing[20], timing[21])
            + String(format: "\nMesh · %.0f reused · %.0f growth requests", timing[22], timing[23])
        return summary + metal
            + String(format: "\nCPU %.1f · GPU %@ ms · %.0f×%.0f", d[3], gpu, d[5], d[6])
            + String(format: "\n%.0f chunks · %.0f queued · %@", d[7], d[8], memory)
            + String(format: "\nAudio %.0f workers · first %@ · %.0f refused", audio[0], first, audio[2])
    }
}
