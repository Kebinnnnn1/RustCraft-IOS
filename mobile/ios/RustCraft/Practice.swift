import SwiftUI
import UIKit

private struct Placement: Codable {
    var shortcut: String?
    var center: CGPoint?
    var scale: Double = 1
}

private typealias LayoutMap = [UInt32: Placement]

private func placements(_ data: Data) -> LayoutMap {
    (try? JSONDecoder().decode(LayoutMap.self, from: data)) ?? [:]
}

private struct Pad {
    let size: CGSize
    let layout: LayoutMap
    let move: CGPoint
    let action: CGPoint
    let spacing: CGFloat
    let mirrored: Bool
    let flying: Bool
    let active: [UInt32]
    let buttons: Bool
    var sign: CGFloat { mirrored ? -1 : 1 }

    init(size: CGSize, scale: Double, leftHand: Bool, flying: Bool = false, buttons: Bool = false, layout: LayoutMap = [:]) {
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
        self.buttons = buttons
        let base = Self.keys.prefix(buttons ? 9 : 7).map { $0 == 128 && flying ? UInt32(4096) : $0 }
        active = base + Self.slots.filter { Self.binding($0, layout) != "Off" }
    }

    private func standard(_ key: UInt32) -> CGPoint {
        if let i = Self.slots.firstIndex(of: key) {
            let step = min(48, size.width / 10)
            return CGPoint(x: size.width / 2 + (CGFloat(i) - 1.5) * step, y: 58 + step / 2)
        }
        if let i = Self.utilities.firstIndex(of: key) {
            return CGPoint(x: size.width / 2 + (CGFloat(i) - 1.5) * min(52, size.width / 4), y: 32)
        }
        switch key {
        case 1: return CGPoint(x: move.x, y: move.y - spacing)
        case 2: return CGPoint(x: move.x, y: move.y + spacing)
        case 4: return CGPoint(x: move.x - spacing, y: move.y)
        case 8: return CGPoint(x: move.x + spacing, y: move.y)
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
    static let slots: [UInt32] = [65536, 131072, 262144, 524288]
    static let all = keys + [4096] + utilities + slots
    static let choices = ["Off"] + (1...12).map { "F" + String($0) }
        + "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789".map { String($0) }

    static func binding(_ slot: UInt32, _ layout: LayoutMap) -> String {
        layout[slot]?.shortcut ?? (slot == slots.first ? "F3" : "Off")
    }

    func shortcutLabel(_ key: UInt32) -> String? {
        guard Self.slots.contains(key) else { return nil }
        let value = Self.binding(key, layout)
        return value == "Off" ? "+" : value
    }
    static let names = ["Forward", "Back", "Left", "Right", "Jump", "Sneak", "Sprint",
                        "Attack", "Use / place", "Descend", "Previous slot", "Next slot", "Inventory", "Pause",
                        "Hotkey 1", "Hotkey 2", "Hotkey 3", "Hotkey 4"]
    static let symbols = icons + ["arrow.down", "chevron.left", "chevron.right", "shippingbox.fill", "pause.fill"]

    func side(_ key: UInt32) -> CGFloat {
        if Self.slots.contains(key) {
            return min(size.height, min(44, size.width / 11) * CGFloat(layout[key]?.scale ?? 1))
        }
        let base = Self.utilities.contains(key) ? min(44, size.width / 5) : spacing * 0.92
        return min(size.width, size.height, base * CGFloat(layout[key]?.scale ?? 1))
    }

    func position(_ key: UInt32) -> CGPoint {
        var p = standard(key)
        if let unit = layout[key]?.center {
            p = CGPoint(x: (mirrored ? 1 - unit.x : unit.x) * size.width, y: unit.y * size.height)
        }
        let r = side(key) / 2
        return CGPoint(x: min(max(r, p.x), size.width - r), y: min(max(r, p.y), size.height - r))
    }

    func hit(_ p: CGPoint) -> UInt32 {
        // Match the drawing order, including intentional overlaps.
        for key in active.reversed() {
            let c = position(key)
            if max(abs(p.x - c.x), abs(p.y - c.y)) <= side(key) / 2 {
                return key == 4096 ? 128 : key
            }
        }
        guard spacing > 0 else { return 0 }
        let x = (p.x - move.x) / spacing
        let y = (p.y - move.y) / spacing
        guard abs(x) <= 1.55 && abs(y) <= 1.55 else { return 0 }
        if abs(x) <= 0.48 && abs(y) <= 0.48 { return flying || layout[128] != nil ? 0 : 128 }
        var held: UInt32 = 0
        if x > 0.48 { held |= 8 }
        if x < -0.48 { held |= 4 }
        if y > 0.48 { held |= 2 }
        if y < -0.48 { held |= 1 }
        // Keep the original diagonal zones only for directions still in place.
        for key in Self.keys.prefix(4) where layout[key] != nil { held &= ~key }
        return held
    }
}


// A finger stays with the control group where it began, even across button boundaries.
private final class TouchPlane: UIView {
    var pad = Pad(size: .zero, scale: 1, leftHand: false)
    var update: ((UInt32, CGFloat, CGFloat, Bool) -> Void)?
    private var held: [ObjectIdentifier: UInt32] = [:]
    private var camera: ObjectIdentifier?
    private var origin = CGPoint.zero
    private var last = CGPoint.zero
    private var start: TimeInterval = 0
    private var distance: CGFloat = 0
    private var gesture: UInt32 = 0
    private var sneaking = false
    private var timer: DispatchWorkItem?
    private var token = UUID()

    private func publish(_ dx: CGFloat = 0, _ dy: CGFloat = 0, tap: Bool = false) {
        let mask = held.values.reduce(UInt32(0), |) | (gesture == 2 ? 32 : 0)
            | (sneaking && !pad.flying ? 128 : 0)
        update?(mask, dx, dy, tap)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            let key = pad.hit(touch.location(in: self))
            let id = ObjectIdentifier(touch)
            if key == 128 && !pad.flying {
                sneaking.toggle()
                continue
            }
            if key != 0 { held[id] = key; continue }
            guard camera == nil else { continue }
            camera = id
            origin = touch.location(in: self)
            last = origin
            start = touch.timestamp
            distance = 0
            gesture = 0
            if pad.buttons { continue }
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
            if id == camera {
                distance = max(distance, hypot(p.x - origin.x, p.y - origin.y))
                gesture = pad.buttons ? 1 : rc_gesture(gesture, Float(touch.timestamp - start), Float(distance), false, false)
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
                    held[id] = key & 15
                }
            }
        }
        publish(dx, dy)
    }

    private func finish(_ touches: Set<UITouch>, cancelled: Bool) {
        var tap = false
        for touch in touches {
            let id = ObjectIdentifier(touch)
            held[id] = nil
            if camera == id {
                timer?.cancel()
                timer = nil
                let p = touch.location(in: self)
                distance = max(distance, hypot(p.x - origin.x, p.y - origin.y))
                tap = !pad.buttons && rc_gesture(gesture, Float(touch.timestamp - start), Float(distance), true, cancelled) == 3
                camera = nil
                gesture = 0
            }
        }
        publish(tap: tap)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: false) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { finish(touches, cancelled: true) }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil { timer?.cancel(); camera = nil; held.removeAll(); gesture = 0 }
    }
}

private struct MultiTouch: UIViewRepresentable {
    let pad: Pad
    let update: (UInt32, CGFloat, CGFloat, Bool) -> Void
    func makeUIView(context: Context) -> TouchPlane {
        let view = TouchPlane()
        view.isMultipleTouchEnabled = true
        view.backgroundColor = .clear
        return view
    }
    func updateUIView(_ view: TouchPlane, context: Context) {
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

    var body: some View {
        let index = Pad.all.firstIndex(of: key)!
        let shape = RoundedRectangle(cornerRadius: side * 0.26)
        Group {
            if let shortcut {
                Text(shortcut).font(.system(size: side * 0.34, weight: .bold, design: .rounded))
            } else {
                Image(systemName: Pad.symbols[index]).font(.system(size: side * 0.4, weight: .bold))
            }
        }
            .frame(width: side, height: side)
            .background(selected ? Color.ember : Color.ink.opacity(opacity), in: shape)
            .overlay(shape.stroke(.white.opacity(0.6)))
            .contentShape(Rectangle())
            .accessibilityLabel(shortcut ?? Pad.names[index])
    }
}

struct LayoutEditor: View {
    @Environment(\.dismiss) private var dismiss
    @AppStorage("controlLayout") private var saved = Data()
    @AppStorage("buttonScale") private var scale = 1.0
    @AppStorage("leftHand") private var mirrored = false
    @State private var draft: LayoutMap = [:]
    @State private var selected: UInt32 = 16
    @State private var start: CGPoint?

    private var factor: Binding<Double> {
        Binding(get: { draft[selected]?.scale ?? 1 },
                set: { draft[selected, default: Placement()].scale = $0 })
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Button("Cancel") { dismiss() }
                Spacer()
                Button("Reset all") { draft = [:] }
                Spacer()
                Button("Save") {
                    guard let data = try? JSONEncoder().encode(draft) else { return }
                    saved = data
                    dismiss()
                }.bold()
            }
            Text(Pad.slots.contains(selected) ? "Choose a key below. Off hides this button during play." :
                 "Drag to move. Select a + to add a hotkey.")
                .font(.caption).multilineTextAlignment(.center)
            GeometryReader { proxy in
                let screen = UIScreen.main.bounds.size
                let size = CGSize(width: max(screen.width, screen.height), height: min(screen.width, screen.height))
                let zoom = min(proxy.size.width / size.width, proxy.size.height / size.height)
                canvas(Pad(size: size, scale: scale, leftHand: mirrored, layout: draft))
                    .frame(width: size.width, height: size.height)
                    .scaleEffect(zoom)
                    .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
            }
            HStack {
                Picker("Control", selection: $selected) {
                    ForEach(Pad.all.indices, id: \.self) { i in
                        Text(Pad.names[i]).tag(Pad.all[i])
                    }
                }.pickerStyle(.menu)
                Spacer()
                if Pad.slots.contains(selected) {
                    Picker("Key", selection: Binding(
                        get: { Pad.binding(selected, draft) },
                        set: { draft[selected, default: Placement()].shortcut = $0 }
                    )) {
                        ForEach(Pad.choices, id: \.self) { key in
                            Text(key).tag(key)
                                .disabled(key != "Off" && Pad.slots.contains {
                                    $0 != selected && Pad.binding($0, draft) == key
                                })
                        }
                    }.pickerStyle(.menu)
                }
                Button("Reset button") {
                    let binding = draft[selected]?.shortcut
                    draft[selected] = binding.map { Placement(shortcut: $0) }
                }
            }
            HStack {
                Slider(value: factor, in: 0.6...2, step: 0.05).accessibilityLabel("Button size")
                Text("\(Int((factor.wrappedValue * 100).rounded()))%").monospacedDigit()
            }
        }
        .padding(.horizontal).padding(.vertical, 6)
        .foregroundStyle(.white).tint(Color.ember)
        .background(Color.ink.ignoresSafeArea())
        .statusBarHidden()
        .onAppear { draft = placements(saved) }
    }

    private func move(_ key: UInt32, to point: CGPoint, in pad: Pad) {
        let x = point.x / pad.size.width
        let y = point.y / pad.size.height
        draft[key, default: Placement()].center = CGPoint(
            x: min(1, max(0, mirrored ? 1 - x : x)), y: min(1, max(0, y)))
    }

    private func canvas(_ pad: Pad) -> some View {
        ZStack {
            Color.white.opacity(0.12)
                .onTapGesture(coordinateSpace: .named("pad")) { point in
                    move(selected, to: point, in: pad)
                }
            Image(systemName: "plus").allowsHitTesting(false)
            ForEach(Pad.all, id: \.self) { key in
                ControlIcon(key: key, side: pad.side(key), shortcut: pad.shortcutLabel(key), selected: selected == key)
                    .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("pad"))
                        .onChanged { drag in
                            selected = key
                            let origin = start ?? pad.position(key)
                            start = origin
                            guard drag.translation != .zero else { return }
                            let point = CGPoint(x: origin.x + drag.translation.width,
                                                y: origin.y + drag.translation.height)
                            move(key, to: point, in: pad)
                        }
                        .onEnded { _ in start = nil })
                    .position(pad.position(key))
                    .zIndex(selected == key ? 1 : 0)
            }
        }.coordinateSpace(name: "pad")
    }
}

struct Practice: View {
    @AppStorage("controlLayout") private var saved = Data()
    @State private var layout: LayoutMap = [:]
    @State private var editing = false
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
    @AppStorage("actionButtons") private var actionButtons = false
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
                              buttons: actionButtons, layout: layout)
                ForEach(pad.active, id: \.self) { key in
                    ControlIcon(key: key, side: pad.side(key), shortcut: pad.shortcutLabel(key),
                                selected: held & (key == 4096 ? 128 : key) != 0, opacity: opacity)
                        .position(pad.position(key)).allowsHitTesting(false)
                }
                MultiTouch(pad: pad) { mask, dx, dy, tap in
                    if held != mask { held = mask }
                    if live {
                        // Horizon applies the game mouse sensitivity and draws its own crosshair.
                        rc_client_input(0, mask | (tap ? 64 : 0), Double(dx) * sensitivity,
                                        Double(invert ? -dy : dy) * sensitivity)
                        return
                    }
                    let frame = rc_split_input(mask, Float(dx), Float(invert ? -dy : dy), Float(sensitivity) * 0.004)

                    if let slot = Pad.slots.first(where: { mask & $0 != 0 }) {
                        result = "Hotkey " + Pad.binding(slot, pad.layout)
                    } else if tap || mask & 2048 != 0 { result = "Use / place" }
                    else if mask & 128 != 0 { result = flying ? "Descend" : "Sneaking" }
                    else if frame.actions & 32 != 0 { result = "Attack / mine" }
                    else if dx != 0 || dy != 0 { result = "Look" }
                    else if mask != 0 { result = "Movement input" }
                    else { result = "Released" }
                }.id(gestureID).frame(width: proxy.size.width, height: proxy.size.height)
                if live {
                    ForEach(Pad.utilities, id: \.self) { key in
                        Button {
                            switch key {
                            case 8192: rc_client_input(4, 0, 0, 1)
                            case 16384: rc_client_input(4, 0, 0, -1)
                            default: rc_client_input(2, key, 0, 0)
                            }
                        } label: {
                            ControlIcon(key: key, side: pad.side(key), shortcut: pad.shortcutLabel(key), opacity: opacity)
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
                        Picker("Actions", selection: $actionButtons) {
                            Text("Touch screen").tag(false)
                            Text("Buttons").tag(true)
                        }.pickerStyle(.segmented).frame(maxWidth: 230)
                        Text(result.isEmpty ? (actionButtons ? "Hammer to attack · Hand to use" : "Tap to use · Hold to mine") : result)
                            .font(.caption.bold()).allowsHitTesting(false)
                    }.padding(8).glass()
                }
            }.padding(10)
        }.buttonStyle(.plain).foregroundStyle(.white).statusBarHidden()
            .fullScreenCover(isPresented: $editing) { LayoutEditor() }
            .onChange(of: saved, initial: true) { _, data in
                layout = placements(data)
                guard live else { return }
                for (index, slot) in Pad.slots.enumerated() {
                    let key = Pad.binding(slot, layout)
                    let code = key.count == 1 ? Int(key.utf8.first ?? 0) : (Int(key.dropFirst()) ?? 0)
                    rc_client_input(8, UInt32(index), Double(code), smoothLook ? 1 : 0)
                }
            }
            .onChange(of: actionButtons) { _, _ in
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
            }
            .onChange(of: phase) { _, value in
                if value != .active { held = 0; gestureID = UUID(); result = "Released" }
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
