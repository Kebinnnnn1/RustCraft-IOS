import AVFoundation
import CryptoKit
import SwiftUI
import UIKit

// The OS permission covers the app. The separate launcher grant covers only
// the installed Suite at startup, and the mod still asks per connection.
@MainActor
final class SuiteMic: ObservableObject {
    static let shared = SuiteMic()
    private let key = "suiteMicPackage"
    private var startup: Data?
    private var active = false
    @Published private(set) var enabled = false
    @Published private(set) var waiting = false
    @Published private(set) var message = ""
    @Published private(set) var denied = false

    private func digest() -> Data? {
        let file = Disk.mods.appendingPathComponent("rustcraft_suite.hmod")
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey]),
              values.isRegularFile == true, values.isSymbolicLink != true,
              let data = try? Data(contentsOf: file, options: .mappedIfSafe) else { return nil }
        return Data(SHA256.hash(data: data))
    }

    func prepare() {
        startup = digest()
        refresh()
    }

    func refresh() {
        denied = AVAudioApplication.shared.recordPermission == .denied
        enabled = startup != nil && startup == UserDefaults.standard.data(forKey: key)
            && AVAudioApplication.shared.recordPermission == .granted
        if !enabled { suspend() }
        if denied {
            message = "Allow microphone access in iOS Settings, then turn this switch on."
        } else if startup == nil {
            message = "Import RustCraft Suite in Library and reopen RustCraft."
        } else if enabled {
            message = "Use Ins → Voice Chat to test your mic. Speaker volume drops while talking. Hold V to talk."
        } else {
            message = "Grant access only to a trusted Suite. Approve it again after updates."
        }
    }

    func toggle(_ on: Bool) {
        if !on {
            UserDefaults.standard.removeObject(forKey: key)
            refresh()
            return
        }
        guard let startup, startup == digest() else {
            message = "Install the Suite and reopen RustCraft before enabling voice."
            return
        }
        waiting = true
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                self.waiting = false
                if granted && self.digest() == startup {
                    UserDefaults.standard.set(startup, forKey: self.key)
                }
                self.refresh()
            }
        }
    }

    func suspend() {
        active = false
        rc_microphone(nil, false)
    }

    func updateRoute() {
        guard active, enabled, AVAudioApplication.shared.recordPermission == .granted,
              UIApplication.shared.applicationState == .active else {
            rc_microphone(nil, false)
            return
        }
        // An empty name is an authorized session with no current input.
        let route = AVAudioSession.sharedInstance().currentRoute
        let speaker = route.outputs.contains { $0.portType == .builtInSpeaker }
        rc_microphone(route.inputs.first?.portName ?? "", speaker)
    }

    func activate() {
        suspend()
        refresh()
        let session = AVAudioSession.sharedInstance()
        if enabled, startup == digest() {
            do {
                try session.setCategory(.playAndRecord, mode: .default,
                                        options: [.defaultToSpeaker, .allowBluetooth])
                // Keep the game output in its normal mix. On supported routes
                // iOS subtracts the speaker reference from the recorded input.
                if #available(iOS 18.2, *), session.isEchoCancelledInputAvailable {
                    do {
                        try session.setPrefersEchoCancelledInput(true)
                    } catch {
                        NSLog("RustCraft echo cancellation unavailable: %@", error.localizedDescription)
                    }
                }
                try session.setActive(true)
                active = true
                updateRoute()
                return
            } catch {
                message = "Microphone unavailable. Check the connected input and try again."
            }
        }
        do {
            try session.setCategory(.playback, mode: .default)
            try session.setActive(true)
        } catch {
            NSLog("RustCraft audio session: %@", error.localizedDescription)
        }
    }
}

@MainActor
struct VoicePreferences: View {
    @Binding var layout: Data
    @ObservedObject private var mic = SuiteMic.shared
    @State private var controlsMessage = ""

    var body: some View {
        Section("Voice chat") {
            Toggle("RustCraft Suite microphone", isOn: Binding(
                get: { mic.enabled }, set: { mic.toggle($0) }
            )).disabled(mic.waiting)
            Text(mic.message).font(.footnote).foregroundStyle(.secondary)
            if mic.denied {
                Button("Open iOS Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
            }
            Button("Add V and Ins controls") {
                if let updated = addVoiceControls(layout) {
                    layout = updated
                    controlsMessage = "V and Ins are ready. Use Edit layout to move them."
                } else {
                    controlsMessage = "Free up two hotkeys in Edit layout, then try again."
                }
            }
            if !controlsMessage.isEmpty {
                Text(controlsMessage).font(.footnote)
            }
            Text("The server relays your voice to nearby players and can record it. The Suite asks before you talk on each connection.")
                .font(.footnote).foregroundStyle(.secondary)
        }
        .onAppear { mic.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in
            mic.refresh()
        }
    }
}
