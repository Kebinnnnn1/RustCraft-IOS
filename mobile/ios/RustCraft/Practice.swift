import SwiftUI
import UIKit

enum InteractionMode: String, CaseIterable {
    case touch, buttons, hybrid

    static func migrate() {
        let defaults = UserDefaults.standard
        if defaults.object(forKey: "interactionMode") == nil,
           let buttons = defaults.object(forKey: "actionButtons") as? Bool {
            defaults.set((buttons ? InteractionMode.buttons : .touch).rawValue, forKey: "interactionMode")
        }
    }

    var hint: String {
        switch self {
        case .touch: return "Tap enemies to attack or blocks to use or place. Hold to charge, eat or mine based on the held item."
        case .buttons: return "Drag to aim. Press the hammer to attack or the hand to use."
        case .hybrid: return "Tap enemies to attack or blocks to use or place. Hold the screen to mine. Hold the hand button to use."
        }
    }
}

struct InteractionPicker: View {
    @Binding var mode: InteractionMode
    var body: some View {
        Picker("Attack and use", selection: $mode) {
            ForEach(InteractionMode.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
        }.pickerStyle(.segmented)
    }
}

private enum ButtonShape: String, Codable, CaseIterable {
    case rounded, square, circle
}

private enum ButtonFill: String, Codable, CaseIterable {
    case ink, black, blue, green, purple, clear

    var color: Color {
        switch self {
        case .ink: return .ink
        case .black: return .black
        case .blue: return .blue
        case .green: return .green
        case .purple: return .purple
        case .clear: return .clear
        }
    }
}

private struct Placement: Codable {
    var shape: ButtonShape?
    var fill: ButtonFill?
    var border: Double?
    var hidden: Bool?
    var opacity: Double?
    var toggle: Bool?
    var shortcut: String?
    var center: CGPoint?
    var scale: Double = 1
}

private typealias LayoutMap = [UInt32: Placement]

private func placements(_ data: Data) -> LayoutMap {
    (try? JSONDecoder().decode(LayoutMap.self, from: data)) ?? [:]
}

// Add only missing bindings, keeping the user's existing layout intact.
func addVoiceControls(_ data: Data) -> Data? {
    var layout = placements(data)
    for name in ["V", "Ins"] {
        if let slot = Pad.slots.first(where: { Pad.binding($0, layout) == name }) {
            layout[slot, default: Placement()].hidden = false
            layout[slot]?.toggle = false
            continue
        }
        guard let slot = Pad.slots.first(where: { Pad.binding($0, layout) == "Off" }) else { return nil }
        layout[slot] = Placement(toggle: false, shortcut: name)
    }
    return try? JSONEncoder().encode(layout)
}

private struct Pad {
    let size: CGSize
    let layout: LayoutMap
    let move: CGPoint
    let action: CGPoint
    var strideSize: CGFloat { spacing * 0.95 }
    let spacing: CGFloat
    let mirrored: Bool
    let flying: Bool
    let active: [UInt32]
    let joystick: Bool
    let interaction: InteractionMode
    var sign: CGFloat { mirrored ? -1 : 1 }

    init(size: CGSize, scale: Double, leftHand: Bool, flying: Bool = false, interaction: InteractionMode = .hybrid, joystick: Bool = false, contextual: Bool = false, layout: LayoutMap = [:]) {
        self.layout = layout
        self.size = size
        let step = min(54 * CGFloat(scale), size.height / 4.8, size.width / 10)
        let near = step * 1.7
        let far = size.width - near
        let y = size.height - near
        move = CGPoint(x: leftHand ? far : near, y: y)
        action = CGPoint(x: leftHand ? near : far, y: y)
        spacing = step
        mirrored = leftHand
        self.flying = flying
        self.interaction = interaction
        self.joystick = joystick
        let base = Self.keys.filter { key in
            if joystick && key < 16 { return false }
            if key == 32 { return interaction != .touch }
            if key == 2048 { return interaction != .touch || contextual }
            return true
        }.map { $0 == 128 && flying ? UInt32(4096) : $0 }
        let shortcuts = Self.slots.filter { Self.binding($0, layout) != "Off" }
        active = (base + shortcuts).filter { layout[$0]?.hidden != true }
    }

    private func standard(_ key: UInt32) -> CGPoint {
        let gap = min(48, size.width / 5)
        if key == Self.slots.first {
            return CGPoint(x: size.width / 2 + 2 * gap, y: 32)
        }
        if let index = Self.slots.firstIndex(of: key) {
            let i = index - 1
            let step = min(48, size.width / 10)
            return CGPoint(x: size.width / 2 + (CGFloat(i % 4) - 1.5) * step,
                           y: 58 + (CGFloat(i / 4) + 0.5) * step)
        }
        if let i = Self.utilities.firstIndex(of: key) {
            return CGPoint(x: size.width / 2 + (CGFloat(i) - 2) * gap, y: 32)
        }
        switch key {
        case 128 where joystick: return CGPoint(x: move.x + sign * spacing * 1.9, y: move.y)
        case 1: return CGPoint(x: move.x, y: move.y - strideSize)
        case 2: return CGPoint(x: move.x, y: move.y + strideSize)
        case 4: return CGPoint(x: move.x - strideSize, y: move.y)
        case 8: return CGPoint(x: move.x + strideSize, y: move.y)
        case 16: return action
        case 32: return CGPoint(x: action.x, y: action.y - spacing)
        case 2048: return CGPoint(x: action.x - 1.12 * spacing * sign, y: action.y)
        case 4096: return CGPoint(x: action.x, y: action.y + spacing)
        case 256: return CGPoint(x: action.x - 1.12 * spacing * sign, y: action.y - spacing)
        default: return move
        }
    }

    static let keys: [UInt32] = [1, 2, 4, 8, 16, 128, 256, 32, 2048]
    static let icons = ["chevron.up", "chevron.down", "chevron.left", "chevron.right",
                        "arrow.up.to.line", "arrow.down.to.line", "figure.run", "hammer.fill", "hand.tap.fill"]
    static let utilities: [UInt32] = [8192, 16384, 1024, 512]
    static let slots: [UInt32] = (16..<32).map { UInt32(1) << $0 }
    static let stick: UInt32 = 0
    static let stats: UInt32 = 32768
    static let all: [UInt32] = keys + [4096] + utilities + slots + [stats, stick]
    static let choices = ["Off", "Ins"] + (1...12).map { "F" + String($0) }
        + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".map { String($0) }

    static func binding(_ slot: UInt32, _ layout: LayoutMap) -> String {
        layout[slot]?.shortcut ?? (slot == slots.first ? "F3" : "Off")
    }

    func shortcutLabel(_ key: UInt32) -> String? {
        guard Self.slots.contains(key) else { return nil }
        let value = Self.binding(key, layout)
        return value == "Off" ? "+" : value
    }
    static let names: [String] = ["Forward", "Back", "Left", "Right", "Jump", "Sneak", "Sprint",
                        "Attack", "Use / place", "Descend", "Previous slot", "Next slot", "Inventory", "Pause"]
        + (1...16).map { "Hotkey " + String($0) } + ["Diagnostics", "Joystick"]
    static let symbols = icons + ["arrow.down", "chevron.left", "chevron.right", "shippingbox.fill", "pause.fill"]

    func stickDirection(_ point: CGPoint) -> UInt32 {
        let center = position(Self.stick)
        let x = point.x - center.x, y = point.y - center.y
        let length = hypot(x, y)
        guard length > side(Self.stick) * 0.1 else { return 0 }
        let threshold = length * 0.382683
        var bits: UInt32 = 0
        if abs(x) > threshold { bits |= x > 0 ? 8 : 4 }
        if abs(y) > threshold { bits |= y > 0 ? 2 : 1 }
        return bits
    }

    func side(_ key: UInt32) -> CGFloat {
        if key == Self.stick { return min(size.width, size.height, spacing * 2.5 * CGFloat(layout[key]?.scale ?? 1)) }
        if Self.slots.contains(key) {
            return min(size.height, min(44, size.width / 11) * CGFloat(layout[key]?.scale ?? 1))
        }
        let base = Self.utilities.contains(key) ? min(44, size.width / 5) : spacing * 0.92
        return min(size.width, size.height, base * CGFloat(layout[key]?.scale ?? 1))
    }

    // Fit the readout to the left of the five default toolbar buttons.
    var statsScale: CGFloat {
        let lane = size.width / 2 - 2 * min(48, size.width / 5) - 36
        let preferred = layout[Self.stats].map { CGFloat($0.scale) } ?? min(1, max(0.75, lane / 320))
        return max(0, min(preferred, size.width / 320, size.height / 116))
    }

    func position(_ key: UInt32) -> CGPoint {
        if key == Self.stats {
            let w = 160 * statsScale
            let h = 58 * statsScale
            let below = 2 * w + 12 > size.width / 2 - 2 * min(48, size.width / 5) - 22
            let saved = layout[key]?.center
            let x = saved.map { (mirrored ? 1 - $0.x : $0.x) * size.width } ?? (6 + w)
            let y = saved.map { $0.y * size.height } ?? ((below ? 62 : 6) + h)
            return CGPoint(x: min(max(w, x), size.width - w), y: min(max(h, y), size.height - h))
        }
        var p = standard(key)
        if let unit = layout[key]?.center {
            p = CGPoint(x: (mirrored ? 1 - unit.x : unit.x) * size.width, y: unit.y * size.height)
        }
        let r = side(key) / 2
        return CGPoint(x: min(max(r, p.x), size.width - r), y: min(max(r, p.y), size.height - r))
    }

    static func toggles(_ key: UInt32, in layout: LayoutMap) -> Bool {
        layout[key]?.toggle ?? (key == 128)
    }

    var toggleMask: UInt32 {
        active.reduce(UInt32(0)) { mask, key in
            Self.toggles(key, in: layout) ? mask | (key == 4096 ? 128 : key) : mask
        }
    }

    func hit(_ p: CGPoint) -> UInt32 {
        // Match the drawing order, including intentional overlaps.
        for key in active.reversed() {
            let c = position(key)
            if max(abs(p.x - c.x), abs(p.y - c.y)) <= side(key) / 2 {
                return key == 4096 ? 128 : key
            }
        }
        guard !joystick, spacing > 0 else { return 0 }
        let x = (p.x - move.x) / strideSize
        let y = (p.y - move.y) / strideSize
        guard abs(x) <= 1.55 && abs(y) <= 1.55 else { return 0 }
        if abs(x) <= 0.48 && abs(y) <= 0.48 { return flying || !active.contains(128) || layout[128]?.center != nil ? 0 : 128 }
        var held: UInt32 = 0
        if x > 0.48 { held |= 8 }
        if x < -0.48 { held |= 4 }
        if y > 0.48 { held |= 2 }
        if y < -0.48 { held |= 1 }
        // Keep the original diagonal zones only for directions still in place.
        for key in Self.keys.prefix(4) where layout[key]?.center != nil || !active.contains(key) { held &= ~key }
        return held
    }
}


// A finger stays with the control group where it began, even across button boundaries.
private final class TouchPlane: UIView {
    var pad = Pad(size: .zero, scale: 1, leftHand: false)
    var update: ((UInt32, CGFloat, CGFloat, Bool) -> Void)?
    private var held: [ObjectIdentifier: UInt32] = [:]
    var live = false
    var direct = false
    private var holding = false
    private var hotbarTouches = Set<ObjectIdentifier>()

    private func hotbarSlot(_ touch: UITouch) -> Int32 {
        guard live, let window, window.bounds.width > 0, window.bounds.height > 0 else { return -1 }
        let point = touch.location(in: window)
        return rc_hotbar_slot(Double(point.x / window.bounds.width), Double(point.y / window.bounds.height))
    }

    private var stickID: ObjectIdentifier?
    private var camera: ObjectIdentifier?
    private var origin = CGPoint.zero
    private var last = CGPoint.zero
    private var start: TimeInterval = 0
    private var distance: CGFloat = 0
    private var gesture: UInt32 = 0
    private var latched: UInt32 = 0
    private var timer: DispatchWorkItem?
    private var token = UUID()

    private func publish(_ dx: CGFloat = 0, _ dy: CGFloat = 0, tap: Bool = false) {
        var mask = held.values.reduce(UInt32(0), |) | latched
        if gesture == 2 && mask & 2048 == 0 {
            // 4096 is a contextual hold on the wire. Descend already maps to 128.
            mask |= pad.interaction == .touch ? 4096 : 32
        }
        let targeting = gesture == 2 && mask & 2048 == 0
        if live && (tap || targeting != holding) {
            let screen = convert(origin, to: window)
            let area = window?.bounds ?? bounds
            rc_client_input(tap ? 9 : 10, direct && (tap || targeting) ? 1 : 0,
                            Double(screen.x / max(1, area.width)), Double(screen.y / max(1, area.height)))
        }
        holding = targeting
        update?(mask, dx, dy, tap)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let key = pad.hit(touch.location(in: self))
            let id = ObjectIdentifier(touch)
            if key == 0 && pad.joystick && stickID == nil {
                let p = touch.location(in: self)
                let center = pad.position(Pad.stick)
                if hypot(p.x - center.x, p.y - center.y) <= pad.side(Pad.stick) / 2 {
                    stickID = id
                    held[id] = pad.stickDirection(p)
                    continue
                }
            }
            if key != 0 {
                // Toggle only on touch-down. Sliding or lifting never flips a latch.
                let toggles = pad.toggleMask
                latched ^= key & toggles
                let normal = key & ~toggles
                if normal != 0 { held[id] = normal }
                continue
            }
            // Custom buttons and joystick have first claim. A slot tap is
            // independent of an existing camera or movement finger.
            let slot = hotbarSlot(touch)
            if slot >= 0 {
                // Commit once before UIKit can cancel the bottom-edge touch.
                // Keep ownership until lift so drift cannot become an attack.
                hotbarTouches.insert(id)
                rc_client_input(12, UInt32(slot), 0, 0)
                continue
            }
            guard camera == nil else { continue }
            camera = id
            origin = touch.location(in: self)
            last = origin
            start = touch.timestamp
            distance = 0
            gesture = 0
            if pad.interaction == .buttons { continue }
            let token = UUID()
            self.token = token
            let work = DispatchWorkItem { [weak self] in
                guard let self, self.token == token, self.camera == id, self.gesture == 0 else { return }
                self.gesture = rc_gesture(0, 0.350, Float(self.distance), false, false)
                self.publish()
            }
            timer = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.350, execute: work)
        }
        publish()
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        var dx: CGFloat = 0
        var dy: CGFloat = 0
        for touch in touches {
            let id = ObjectIdentifier(touch)
            let p = touch.location(in: self)
            if hotbarTouches.contains(id) { continue }
            if id == stickID {
                held[id] = pad.stickDirection(p)
            } else if id == camera {
                distance = max(distance, hypot(p.x - origin.x, p.y - origin.y))
                gesture = pad.interaction == .buttons ? 1 : rc_gesture(gesture, Float(touch.timestamp - start), Float(distance), false, false)
                // Do not replay the pre-drag dead zone as one large turn.
                if gesture == 0 { last = p }
                if gesture != 0 {
                    dx = p.x - last.x
                    dy = p.y - last.y
                    last = p
                }
            } else if let original = held[id] {
                // Slide between D-pad directions, but do not turn a jump into a
                // camera gesture or cancel it because the thumb drifted.
                if original < 16 {
                    let key = pad.hit(p)
                    held[id] = key & 15 & ~pad.toggleMask
                }
            }
        }
        publish(dx, dy)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        var tap = false
        for touch in touches {
            let id = ObjectIdentifier(touch)
            if hotbarTouches.remove(id) != nil { continue }
            if stickID == id { stickID = nil }
            held[id] = nil
            if camera == id {
                timer?.cancel()
                timer = nil
                let p = touch.location(in: self)
                distance = max(distance, hypot(p.x - origin.x, p.y - origin.y))
                tap = pad.interaction != .buttons && rc_gesture(gesture, Float(touch.timestamp - start), Float(distance), true, cancelled) == 3
                camera = nil
                gesture = 0
            }
        }
        if cancelled { latched = 0 }
        publish(tap: tap)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: true) }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { timer?.cancel(); hotbarTouches.removeAll(); stickID = nil; camera = nil; held.removeAll(); gesture = 0; latched = 0 }
    }
}

private struct ThumbStick: View {
    let side: CGFloat
    let held: UInt32
    var selected = false
    var body: some View {
        let x = (held & 8 != 0 ? 1 : 0) - (held & 4 != 0 ? 1 : 0)
        let y = (held & 2 != 0 ? 1 : 0) - (held & 1 != 0 ? 1 : 0)
        let step = side * (x * y == 0 ? 0.28 : 0.20)
        Circle().fill(Color.ink)
            .overlay(Circle().stroke(selected ? Color.ember : .white))
            .overlay(Circle().fill(.white).frame(width: side * 0.38, height: side * 0.38)
                .offset(x: CGFloat(x) * step, y: CGFloat(y) * step))
            .frame(width: side, height: side)
    }
}

private struct MultiTouch: UIViewRepresentable {
    let live: Bool
    let direct: Bool
    let pad: Pad
    let update: (UInt32, CGFloat, CGFloat, Bool) -> Void
    func makeUIView(context: Context) -> TouchPlane {
        let view = TouchPlane()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: TouchPlane, context: Context) {
        view.live = live
        view.direct = direct
        view.pad = pad
        view.update = update
    }
}

private struct ControlIcon: View {
    let key: UInt32
    let side: CGFloat
    var shortcut: String? = nil
    var selected = false
    var opacity = 0.78
    var style: Placement?

    var body: some View {
        let index = Pad.all.firstIndex(of: key)!
        let radius: CGFloat = style?.shape == .square ? 0 : (style?.shape == .circle ? 0.5 : 0.26)
        let shape = RoundedRectangle(cornerRadius: side * radius)
        let background = (style?.fill ?? .ink).color
        Group {
            if let shortcut {
                Text(shortcut).font(.system(size: side * 0.34, weight: .bold, design: .rounded))
            } else {
                Image(systemName: Pad.symbols[index]).font(.system(size: side * 0.4, weight: .bold))
            }
        }
            .frame(width: side, height: side)
            .background(selected ? Color.ember : background.opacity(opacity), in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.65), lineWidth: CGFloat(style?.border ?? 1)))
            .contentShape(Rectangle())
            .accessibilityLabel(shortcut ?? Pad.names[index])
    }
}

private struct StatsTile: View {
    let scale: CGFloat
    var preview = false
    var selected = false

    var body: some View {
        Group {
            if preview {
                Label("Diagnostics · Drag to move", systemImage: "chart.bar")
                    .frame(width: 320, height: 116)
                    .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).stroke(selected ? Color.ember : Color.white, lineWidth: 2))
            } else {
                FrameReadout().frame(width: 320, height: 116)
            }
        }
        .scaleEffect(scale)
        .frame(width: 320 * scale, height: 116 * scale)
        .contentShape(Rectangle())
    }
}

struct LayoutEditor: View {
    @AppStorage("frameOverlay") private var showStats = false
    @Environment(\.dismiss) private var dismiss
    @AppStorage("controlLayout") private var saved = Data()
    @AppStorage("buttonScale") private var scale = 1.0
    @AppStorage("leftHand") private var mirrored = false
    @State private var draft: LayoutMap = [:]
    @State private var selected: UInt32 = 16
    @State private var start: CGPoint?
    @State private var forcedOverlap = false
    @State private var blocked = false
    @State private var initialScale: Double?

    @AppStorage("interactionMode") private var savedActions: InteractionMode = .hybrid
    @AppStorage("opacity") private var opacity = 0.78
    @AppStorage("useJoystick") private var savedStick = false
    @State private var joystick = false
    @State private var actions: InteractionMode = .hybrid
    @State private var flight = false
    @State private var dockTop = true
    @State private var showOptions = false

    private func styleValue<T>(_ path: WritableKeyPath<Placement, T?>, fallback: T) -> Binding<T> {
        Binding(get: { draft[selected]?[keyPath: path] ?? fallback },
                set: { draft[selected, default: Placement()][keyPath: path] = $0 })
    }

    private var appearanceOptions: some View {
        Section("Appearance") {
            Picker("Shape", selection: styleValue(\.shape, fallback: .rounded)) {
                ForEach(ButtonShape.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }.pickerStyle(.segmented)
            Picker("Background", selection: styleValue(\.fill, fallback: .ink)) {
                ForEach(ButtonFill.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
            }
            LabeledContent("Border", value: "\(Int(draft[selected]?.border ?? 1)) pt")
            Slider(value: styleValue(\.border, fallback: 1), in: 0...5, step: 1)
                .accessibilityLabel("Border width")
        }
    }

    private var mode: Binding<Bool> {
        Binding(get: { Pad.toggles(selected, in: draft) },
                set: { draft[selected, default: Placement()].toggle = $0 })
    }

    private var factor: Binding<Double> {
        Binding(get: { draft[selected]?.scale ?? 1 },
                set: { draft[selected, default: Placement()].scale = $0 })
    }

    private var freeSlot: UInt32? {
        Pad.slots.first { Pad.binding($0, draft) == "Off" }
    }

    private func select(_ key: UInt32) {
        selected = key
        if key < 16 { joystick = key == Pad.stick }
        if key == 4096 { flight = true }
        if key == 128 { flight = false }
    }

    private var toolbar: some View {
        HStack(spacing: 12) {
            Button("Cancel") { dismiss() }
            Spacer()
            Menu {
                ForEach(Pad.all.indices, id: \.self) { i in
                    Button(Pad.names[i]) { select(Pad.all[i]); showOptions = true }
                }
            } label: {
                Label(Pad.names[Pad.all.firstIndex(of: selected)!], systemImage: "chevron.up.chevron.down")
                    .lineLimit(1).minimumScaleFactor(0.65)
            }
            Button {
                if let slot = freeSlot { select(slot); showOptions = true }
            } label: { Image(systemName: "plus.circle") }
                .disabled(freeSlot == nil).accessibilityLabel("Add hotkey")
            Button { showOptions = true } label: { Image(systemName: "slider.horizontal.3") }
                .accessibilityLabel("Edit selected button")
            Button { dockTop.toggle() } label: { Image(systemName: "arrow.up.arrow.down") }
                .accessibilityLabel("Move toolbar")
            Spacer()
            Button("Save") {
                guard let data = try? JSONEncoder().encode(draft) else { return }
                saved = data
                savedActions = actions
                savedStick = joystick
                dismiss()
            }.bold()
        }.font(.subheadline).padding(12).background(.ultraThinMaterial, in: Capsule())
    }

    var body: some View {
        GeometryReader { proxy in
            let screen = UIScreen.main.bounds.size
            let wide = proxy.size.width > proxy.size.height
            let size = wide ? proxy.size : CGSize(width: screen.height, height: screen.width)
            let zoom = min(1, proxy.size.width / size.width, proxy.size.height / size.height)
            ZStack(alignment: dockTop ? .top : .bottom) {
                canvas(Pad(size: size, scale: scale, leftHand: mirrored, flying: flight,
                           interaction: actions, joystick: joystick, contextual: true, layout: draft))
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(zoom)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
                toolbar.frame(maxWidth: 580).padding(4)
            }
        }
        .foregroundStyle(.white).tint(Color.ember)
        .background(Color.ink.ignoresSafeArea())
        .statusBarHidden()
        .onAppear { draft = placements(saved); actions = savedActions; joystick = savedStick }
        .sheet(isPresented: $showOptions) { options }
    }

    private var options: some View {
        NavigationStack {
            Form {
                if selected == Pad.stats {
                    Section("Diagnostics") {
                        Text("Drag to move or pinch to resize. Enable gameplay diagnostics in Performance.")
                        Slider(value: factor, in: 0.5...2, step: 0.05).accessibilityLabel("Panel size")
                        Button("Restore automatic placement") { draft[Pad.stats] = nil }
                    }
                } else {
                    Section {
                        if Pad.slots.contains(selected) {
                            Picker("Key", selection: Binding(
                                get: { Pad.binding(selected, draft) },
                                set: { draft[selected, default: Placement()].shortcut = $0 }
                            )) {
                                ForEach(Pad.choices, id: \.self) { key in
                                    Text(key).tag(key).disabled(key != "Off" && Pad.slots.contains {
                                        $0 != selected && Pad.binding($0, draft) == key
                                    })
                                }
                            }.pickerStyle(.menu)
                        }
                        if selected != Pad.stick && !Pad.utilities.contains(selected) {
                            Picker("Behavior", selection: mode) {
                                Text("Normal").tag(false)
                                Text("Toggle").tag(true)
                            }.pickerStyle(.segmented)
                            Text(mode.wrappedValue ? "Tap to hold. Tap again to release." : "Hold to press. Lift to release.")
                                .font(.caption)
                        }
                        if selected != Pad.stick && !Pad.slots.contains(selected) {
                            Toggle("Show button", isOn: Binding(
                                get: { draft[selected]?.hidden != true },
                                set: { draft[selected, default: Placement()].hidden = !$0 }))
                        }
                        LabeledContent("Size", value: factor.wrappedValue.formatted(.percent))
                        Slider(value: factor, in: 0.35...3, step: 0.05).accessibilityLabel("Size")
                        LabeledContent("Opacity", value: (draft[selected]?.opacity ?? opacity).formatted(.percent))
                        Slider(value: Binding(get: { draft[selected]?.opacity ?? opacity },
                                              set: { draft[selected, default: Placement()].opacity = $0 }),
                               in: 0.1...1, step: 0.05).accessibilityLabel("Opacity")
                        Button("Reset button") { draft[selected] = nil }
                    }
                    if selected != Pad.stick { appearanceOptions }
                }
                Section("Layout") {
                    Toggle("Joystick", isOn: $joystick)
                    InteractionPicker(mode: $actions)
                    Text(actions.hint).font(.caption)
                    Toggle("Preview flying", isOn: $flight)
                    Button("Reset all", role: .destructive) { draft = [:]; selected = 16 }
                }
            }
            .navigationTitle(Pad.names[Pad.all.firstIndex(of: selected)!])
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { showOptions = false } }
        }.presentationDetents([.medium, .large])
    }

    // Match the square touch targets even when the artwork is circular.
    private func constrained(_ key: UInt32, _ target: CGPoint, in pad: Pad, dragging: Bool) -> CGPoint {
        guard key != Pad.stats else { return target }
        let r = pad.side(key) / 2
        let point = CGPoint(x: min(max(target.x, r), pad.size.width - r),
                            y: min(max(target.y, r), pad.size.height - r))
        if dragging && forcedOverlap { return point }
        var obstacles: [CGRect] = []
        for other in editorKeys(pad) where other != key && other != Pad.stats {
            let center = pad.position(other)
            let radius = pad.side(other) / 2 + r
            obstacles.append(CGRect(x: center.x - radius, y: center.y - radius,
                                    width: radius * 2, height: radius * 2))
        }
        func clear(_ p: CGPoint) -> Bool {
            p.x >= r && p.x <= pad.size.width - r && p.y >= r && p.y <= pad.size.height - r &&
            !obstacles.contains { p.x > $0.minX && p.x < $0.maxX && p.y > $0.minY && p.y < $0.maxY }
        }
        if clear(point) { blocked = false; return point }
        // Search obstacle edges and their intersections so a corner can't
        // snap the button into a second neighbour.
        let xs = [point.x] + obstacles.flatMap { [$0.minX, $0.maxX] }
        let ys = [point.y] + obstacles.flatMap { [$0.minY, $0.maxY] }
        var nearest = pad.position(key)
        var distance = CGFloat.infinity
        for x in xs where abs(x - point.x) < distance {
            for y in ys {
                let d = hypot(x - point.x, y - point.y)
                let candidate = CGPoint(x: x, y: y)
                if d < distance && clear(candidate) { distance = d; nearest = candidate }
            }
        }
        if dragging {
            let pressure = distance.isFinite ? distance : hypot(point.x - nearest.x, point.y - nearest.y)
            if pressure >= min(18, r * 0.8) {
                forcedOverlap = true
                blocked = false
                return point
            }
            blocked = true
        }
        return nearest
    }

    private func move(_ key: UInt32, to target: CGPoint, in pad: Pad, dragging: Bool = false) {
        let point = constrained(key, target, in: pad, dragging: dragging)
        if key == Pad.stats && draft[key] == nil {
            draft[key] = Placement(scale: Double(pad.statsScale))
        }
        let x = point.x / pad.size.width
        let y = point.y / pad.size.height
        draft[key, default: Placement()].center = CGPoint(
            x: min(1, max(0, mirrored ? 1 - x : x)), y: min(1, max(0, y)))
    }

    private func editorKeys(_ pad: Pad) -> [UInt32] {
        let utilities = Pad.utilities.filter { draft[$0]?.hidden != true }
        let stats = showStats || selected == Pad.stats ? [Pad.stats] : []
        return stats + pad.active + utilities + (pad.joystick ? [Pad.stick] : [])
    }

    @ViewBuilder private func editorItem(_ key: UInt32, pad: Pad) -> some View {
        if key == Pad.stats {
            StatsTile(scale: pad.statsScale, preview: true, selected: selected == key)
        } else if key == Pad.stick {
            ThumbStick(side: pad.side(key), held: 0, selected: selected == key).opacity(draft[key]?.opacity ?? opacity)
        } else {
            ControlIcon(key: key, side: pad.side(key), shortcut: pad.shortcutLabel(key),
                        selected: selected == key, opacity: draft[key]?.opacity ?? opacity, style: draft[key])
        }
    }

    private func canvas(_ pad: Pad) -> some View {
        ZStack {
            Color.white.opacity(0.12)
                .onTapGesture(coordinateSpace: .named("pad")) { point in
                    move(selected, to: point, in: pad)
                }
            Image(systemName: "plus").allowsHitTesting(false)
            ForEach(editorKeys(pad), id: \.self) { key in
                editorItem(key, pad: pad)
                    .onTapGesture { select(key); showOptions = true }
                    .simultaneousGesture(DragGesture(minimumDistance: 3, coordinateSpace: .named("pad"))
                        .onChanged { drag in
                            selected = key
                            let origin = start ?? pad.position(key)
                            start = origin
                            guard drag.translation != .zero else { return }
                            let point = CGPoint(x: origin.x + drag.translation.width,
                                                y: origin.y + drag.translation.height)
                            move(key, to: point, in: pad, dragging: true)
                        }
                        .onEnded { _ in start = nil; forcedOverlap = false; blocked = false })
                    .position(pad.position(key))
                    .zIndex(selected == key ? 1 : 0)
            }
            if blocked || forcedOverlap {
                Text(blocked ? "Keep pushing to overlap" : "Overlap allowed")
                    .font(.caption.bold()).padding(8).background(.black.opacity(0.8), in: Capsule())
                    .allowsHitTesting(false).zIndex(2)
            }
        }.coordinateSpace(name: "pad")
            .simultaneousGesture(MagnifyGesture()
                .onChanged { value in
                    let baseline = initialScale ?? factor.wrappedValue
                    initialScale = baseline
                    let scaled = baseline * Double(value.magnification)
                    factor.wrappedValue = selected == Pad.stats ? min(2, max(0.5, scaled)) : min(3, max(0.35, scaled))
                }
                .onEnded { _ in initialScale = nil })
    }
}

struct Practice: View {
    @AppStorage("frameOverlay") private var showStats = false
    @AppStorage("controlLayout") private var saved = Data()
    @State private var layout: LayoutMap = [:]
    @State private var editing = false
    @AppStorage("directTarget") private var direct = false
    @AppStorage("useJoystick") private var joystick = false
    var contextual = false
    var live = false
    var flying = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
    @AppStorage("smoothLook") private var smoothLook = false
    @AppStorage("sensitivity") private var sensitivity = 1.0
    @AppStorage("opacity") private var opacity = 0.78
    @AppStorage("buttonScale") private var scale = 1.0
    @AppStorage("leftHand") private var mirrored = false
    @AppStorage("invertY") private var invert = false
    @AppStorage("interactionMode") private var interaction: InteractionMode = .hybrid
    @State private var result = ""
    @State private var held: UInt32 = 0
    @State private var gestureID = UUID()

    var body: some View {
        ZStack {
            if !live {
                SceneArt()
                Color.ink.opacity(0.42).ignoresSafeArea()
                Image(systemName: "plus").font(.title.bold())
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .ignoresSafeArea().allowsHitTesting(false)
            }
            GeometryReader { proxy in
                let pad = Pad(size: proxy.size, scale: scale, leftHand: mirrored, flying: flying,
                              interaction: interaction, joystick: joystick, contextual: contextual || held & 2048 != 0, layout: layout)
                if live && showStats {
                    StatsTile(scale: pad.statsScale)
                        .position(pad.position(Pad.stats)).allowsHitTesting(false)
                }
                if pad.joystick {
                    ThumbStick(side: pad.side(Pad.stick), held: held)
                        .opacity(layout[Pad.stick]?.opacity ?? opacity)
                        .position(pad.position(Pad.stick)).allowsHitTesting(false)
                }
                ForEach(pad.active, id: \.self) { key in
                    ControlIcon(key: key, side: pad.side(key), shortcut: pad.shortcutLabel(key),
                                selected: held & (key == 4096 ? 128 : key) != 0, opacity: layout[key]?.opacity ?? opacity, style: layout[key])
                        .position(pad.position(key)).allowsHitTesting(false)
                }
                MultiTouch(live: live, direct: direct, pad: pad) { mask, dx, dy, tap in
                    if held != mask { held = mask }
                    if live {
                        // Horizon applies the game mouse sensitivity and draws its own crosshair.
                        rc_client_input(0, mask, Double(dx) * sensitivity,
                                        Double(invert ? -dy : dy) * sensitivity)
                        return
                    }
                    let frame = rc_split_input(mask, Float(dx), Float(invert ? -dy : dy), Float(sensitivity) * 0.004)

                    if let slot = Pad.slots.first(where: { mask & $0 != 0 }) {
                        result = "Hotkey " + Pad.binding(slot, pad.layout)
                    } else if tap { result = "Attack / use" } else if mask & 2048 != 0 { result = "Use / place" }
                    else if mask & 128 != 0 { result = flying ? "Descend" : "Sneaking" }
                    else if mask & 4096 != 0 { result = "Hold to use or mine" }
                    else if frame.actions & 32 != 0 { result = "Attack / mine" }
                    else if dx != 0 || dy != 0 { result = "Look" }
                    else if mask != 0 { result = "Movement input" }
                    else { result = "Released" }
                }.id(gestureID)
                    // Extend only the UIKit touch plane. Buttons keep their
                    // safe-area coordinates and the same top-left origin.
                    .frame(width: proxy.size.width,
                           height: proxy.size.height + (live ? proxy.safeAreaInsets.bottom : 0))
                if live {
                    ForEach(Pad.utilities.filter { layout[$0]?.hidden != true }, id: \.self) { key in
                        Button {
                            switch key {
                            case 8192: rc_client_input(4, 0, 0, 1)
                            case 16384: rc_client_input(4, 0, 0, -1)
                            default: rc_client_input(2, key, 0, 0)
                            }
                        } label: {
                            ControlIcon(key: key, side: pad.side(key), shortcut: pad.shortcutLabel(key), opacity: layout[key]?.opacity ?? opacity, style: layout[key])
                        }.position(pad.position(key))
                    }
                }
            }
            VStack {
                HStack {
                    if !live {
                        Button("Done") { dismiss() }.padding().glass()
                        Spacer()
                        Button("Edit layout") { editing = true }.padding().glass()
                    }
                }
                Spacer()
                if !live {
                    VStack {
                        InteractionPicker(mode: $interaction).frame(maxWidth: 300)
                        Text(result.isEmpty ? interaction.hint : result)
                            .font(.caption.bold()).allowsHitTesting(false)
                    }.padding(8).glass()
                }
            }.padding(10)
        }.buttonStyle(.plain).foregroundStyle(.white).statusBarHidden()
            .fullScreenCover(isPresented: $editing) { LayoutEditor() }
            .onChange(of: saved, initial: true) { _, data in
                held = 0
                gestureID = UUID()
                layout = placements(data)
                guard live else { return }
                rc_client_input(3, 0, 0, 0)
                for (index, slot) in Pad.slots.enumerated() {
                    let key = Pad.binding(slot, layout)
                    let code = key == "Ins" ? 13 : key.count == 1 ? Int(key.utf8.first ?? 0) : (Int(key.dropFirst()) ?? 0)
                    rc_client_input(8, UInt32(index), Double(code), smoothLook ? 1 : 0)
                }
            }
            .onChange(of: interaction, initial: true) { _, value in
                if live { rc_client_input(11, value == .touch ? 1 : 0, 0, 0) }
            }
            .onChange(of: interaction) { _, _ in
                held = 0
                result = ""
                gestureID = UUID()
                if live { rc_client_input(3, 0, 0, 0) }
            }
            .onChange(of: flying) { _, _ in
                if held & 128 != 0 {
                    held = 0
                    gestureID = UUID()
                    rc_client_input(3, 0, 0, 0)
                }
            }
            .onDisappear { if live { rc_client_input(3, 0, 0, 0) } }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willResignActiveNotification)) { _ in
                held = 0
                gestureID = UUID()
                if live { rc_client_input(3, 0, 0, 0) }
            }
            .onChange(of: phase) { _, value in
                if value != .active {
                    held = 0; gestureID = UUID(); result = "Released"
                    if live { rc_client_input(3, 0, 0, 0) }
                }
            }
    }
}

struct HorizonMenu: View {
    @State private var keyboardVisible = false
    let launcher: () -> Void
    var body: some View {
        ZStack(alignment: .top) {
            GeometryReader { proxy in
                Color.clear.contentShape(Rectangle()).gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { point in send(point.location, proxy.size, 1) }
                        .onEnded { point in send(point.location, proxy.size, 0) }
                )
            }.ignoresSafeArea()
            HStack {
                Button { rc_client_input(4, 0, 0, 1) } label: {
                    Image(systemName: "chevron.up").frame(width: 44, height: 44)
                }.accessibilityLabel("Scroll up")
                Button { rc_client_input(4, 0, 0, -1) } label: {
                    Image(systemName: "chevron.down").frame(width: 44, height: 44)
                }.accessibilityLabel("Scroll down")
                Button { rc_client_input(2, 512, 0, 0) } label: {
                    Image(systemName: "arrow.uturn.backward").frame(width: 44, height: 44)
                }.accessibilityLabel("Back")
                Button {
                    rc_client_input(7, keyboardVisible ? 0 : 1, 0, 0)
                } label: {
                    Image(systemName: keyboardVisible ? "keyboard.chevron.compact.down" : "keyboard")
                        .frame(width: 44, height: 44)
                }.accessibilityLabel(keyboardVisible ? "Hide keyboard" : "Show keyboard")
                Button(action: launcher) {
                    Image(systemName: "house.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("Launcher")
            }.foregroundStyle(.white).glass(14).padding(8)
        }.statusBarHidden()
            .ignoresSafeArea(.keyboard)
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillShowNotification)) { _ in
                keyboardVisible = true
            }
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardWillHideNotification)) { _ in
                keyboardVisible = false
            }
    }
    private func send(_ point: CGPoint, _ size: CGSize, _ down: UInt32) {
        guard size.width > 0, size.height > 0 else { return }
        rc_client_input(1, down, Double(point.x / size.width), Double(point.y / size.height))
    }
}
