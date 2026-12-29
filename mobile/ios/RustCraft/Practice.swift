import SwiftUI
import UIKit

private struct Pad {
    let move: CGPoint
    let action: CGPoint
    let spacing: CGFloat
    let mirrored: Bool
    let flying: Bool
    let buttons: Bool
    var sign: CGFloat { mirrored ? -1 : 1 }

    init(size: CGSize, scale: Double, leftHand: Bool, flying: Bool = false, buttons: Bool = false) {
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
    }

    func position(_ key: UInt32) -> CGPoint {
        switch key {
        case 1: return CGPoint(x: move.x, y: move.y - spacing)
        case 2: return CGPoint(x: move.x, y: move.y + spacing)
        case 4: return CGPoint(x: move.x - spacing, y: move.y)
        case 8: return CGPoint(x: move.x + spacing, y: move.y)
        case 16: return action
        case 32: return CGPoint(x: action.x, y: action.y - spacing)
        case 2048: return CGPoint(x: action.x - 1.12 * spacing * sign, y: action.y)
        case 128 where flying: return CGPoint(x: action.x, y: action.y + spacing)
        case 256: return CGPoint(x: action.x - 1.12 * spacing * sign, y: action.y - spacing)
        default: return move
        }
    }

    static let keys: [UInt32] = [1, 2, 4, 8, 16, 128, 256, 32, 2048]
    static let icons = ["chevron.up", "chevron.down", "chevron.left", "chevron.right",
                        "arrow.up.to.line", "arrow.down.to.line", "figure.run", "hammer.fill", "hand.tap.fill"]
    func hit(_ p: CGPoint) -> UInt32 {
        for key in Self.keys.dropFirst(4) {
            if key == 128 && !flying { continue }
            if !buttons && (key == 32 || key == 2048) { continue }
            let c = position(key)
            if hypot(p.x - c.x, p.y - c.y) <= spacing * 0.54 { return key }
        }
        let x = (p.x - move.x) / spacing
        let y = (p.y - move.y) / spacing
        guard abs(x) <= 1.55 && abs(y) <= 1.55 else { return 0 }
        if abs(x) <= 0.48 && abs(y) <= 0.48 { return flying ? 0 : 128 }
        var held: UInt32 = 0
        if x > 0.48 { held |= 8 }
        if x < -0.48 { held |= 4 }
        if y > 0.48 { held |= 2 }
        if y < -0.48 { held |= 1 }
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

struct Practice: View {
    var live = false
    var flying = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var phase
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
                let pad = Pad(size: proxy.size, scale: scale, leftHand: mirrored, flying: flying, buttons: actionButtons)
                ForEach(0..<(actionButtons ? Pad.keys.count : 7), id: \.self) { i in
                    let key = Pad.keys[i]
                    Image(systemName: flying && key == 128 ? "arrow.down" : Pad.icons[i]).font(.system(size: pad.spacing * 0.37, weight: .bold))
                        .frame(width: pad.spacing * 0.92, height: pad.spacing * 0.92)
                        .background(held & key != 0 ? Color.ember : Color.ink.opacity(opacity),
                                    in: RoundedRectangle(cornerRadius: pad.spacing * 0.26))
                        .overlay(RoundedRectangle(cornerRadius: pad.spacing * 0.26).stroke(.white.opacity(0.5)))
                        .position(pad.position(key)).allowsHitTesting(false)
                }
                MultiTouch(pad: pad) { mask, dx, dy, tap in
                    held = mask
                    if live {
                        // Horizon applies the game mouse sensitivity and draws its own crosshair.
                        rc_client_input(0, mask | (tap ? 64 : 0), Double(dx) * sensitivity,
                                        Double(invert ? -dy : dy) * sensitivity)
                        return
                    }
                    let frame = rc_split_input(mask, Float(dx), Float(invert ? -dy : dy), Float(sensitivity) * 0.004)

                    if tap || mask & 2048 != 0 { result = "Use / place" }
                    else if mask & 128 != 0 { result = flying ? "Descend" : "Sneaking" }
                    else if frame.actions & 32 != 0 { result = "Attack / mine" }
                    else if dx != 0 || dy != 0 { result = "Look" }
                    else if mask != 0 { result = "Movement input" }
                    else { result = "Released" }
                }.id(gestureID).frame(width: proxy.size.width, height: proxy.size.height)
            }
            VStack {
                HStack {
                    if live {
                        Button { rc_client_input(4, 0, 0, 1) } label: {
                            Image(systemName: "chevron.left").frame(width: 44, height: 44).glass(12)
                        }.accessibilityLabel("Previous hotbar slot")
                        Button { rc_client_input(4, 0, 0, -1) } label: {
                            Image(systemName: "chevron.right").frame(width: 44, height: 44).glass(12)
                        }.accessibilityLabel("Next hotbar slot")
                        Button { rc_client_input(2, 1024, 0, 0) } label: {
                            Image(systemName: "shippingbox.fill").frame(width: 44, height: 44).glass(12)
                        }.accessibilityLabel("Inventory")
                        Button { rc_client_input(2, 512, 0, 0) } label: {
                            Image(systemName: "pause.fill").frame(width: 44, height: 44).glass(12)
                        }.accessibilityLabel("Pause")
                    } else {
                        Button("Done") { dismiss() }.padding().glass()
                        Spacer()
                        Text("CONTROL TEST").font(.caption.bold()).padding().glass()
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
                Button(action: launcher) {
                    Image(systemName: "house.fill").frame(width: 44, height: 44)
                }.accessibilityLabel("Launcher")
            }.foregroundStyle(.white).glass(14).padding(8)
        }.statusBarHidden()
    }
    private func send(_ point: CGPoint, _ size: CGSize, _ down: UInt32) {
        guard size.width > 0, size.height > 0 else { return }
        rc_client_input(1, down, Double(point.x / size.width), Double(point.y / size.height))
    }
}
