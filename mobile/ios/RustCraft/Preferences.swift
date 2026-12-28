import SwiftUI

struct Face: View {
    let item: LocalItem
    var body: some View {
        ZStack {
            if let png = UIImage(contentsOfFile: item.file.path)?.cgImage {
                ForEach([8, 40], id: \.self) { x in
                    if let layer = png.cropping(to: CGRect(x: CGFloat(x), y: 8, width: 8, height: 8)) {
                        Image(decorative: layer, scale: 1).interpolation(.none).resizable()
                    }
                }
            }
        }.clipShape(RoundedRectangle(cornerRadius: 6))
    }
}

struct Avatar: View {
    @EnvironmentObject private var store: LibraryStore
    var body: some View {
        if let skin = store.items.first(where: { $0.kind == .skin && $0.id.uuidString == store.selectedSkin }) {
            Face(item: skin)
        } else {
            Image(systemName: "person.crop.circle.fill").resizable().scaledToFit()
                .symbolRenderingMode(.palette).foregroundStyle(.white, Color.ember)
        }
    }
}

struct Profile: View {
    @EnvironmentObject private var store: LibraryStore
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
                    TextField("Player name", text: $draft).textInputAutocapitalization(.never).autocorrectionDisabled()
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
            .toolbar {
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
    @AppStorage("sensitivity") private var sensitivity = 1.0
    @AppStorage("opacity") private var opacity = 0.78
    @AppStorage("buttonScale") private var scale = 1.0
    @AppStorage("leftHand") private var leftHand = false
    @AppStorage("invertY") private var invert = false
    @AppStorage("haptics") private var haptics = true
    var body: some View {
        NavigationStack {
            Form {
                Section("Split controls") {
                    Toggle("Left-handed layout", isOn: $leftHand)
                    Toggle("Invert vertical look", isOn: $invert)
                    Toggle("Button haptics", isOn: $haptics)
                    slider("Sensitivity", value: $sensitivity, range: 0.25...2.5)
                    slider("Button size", value: $scale, range: 0.85...1.3)
                    slider("Button opacity", value: $opacity, range: 0.3...1)
                    Button("Restore defaults") {
                        sensitivity = 1; opacity = 0.78; scale = 1
                        leftHand = false; invert = false; haptics = true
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
