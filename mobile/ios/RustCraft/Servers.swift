import SwiftUI
import Network

struct AddServer: View {
    @EnvironmentObject private var store: LibraryStore
    @FocusState private var field: String?
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var host = ""
    @State private var port = "25565"
    private var clean: String { host.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var valid: Bool {
        !clean.isEmpty && clean.utf8.count <= 255 && !clean.contains(where: { $0.isWhitespace }) &&
        !clean.contains("/") && (UInt16(port) ?? 0) > 0
    }
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Server name (optional)", text: $name).focused($field, equals: "name")
                    TextField("Hostname or IP address", text: $host).textInputAutocapitalization(.never)
                        .autocorrectionDisabled().keyboardType(.URL).focused($field, equals: "host")
                    TextField("Port", text: $port).keyboardType(.numberPad).focused($field, equals: "port")
                } footer: { Text("Enter the port separately. You can check server status before joining is available.") }
            }.navigationTitle("Add server").navigationBarTitleDisplayMode(.inline)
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
                        Button("Save") {
                            guard valid, let port = UInt16(port) else { return }
                            let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
                            store.save(store.servers + [SavedServer(name: label.isEmpty ? clean : label, host: clean, port: port)])
                            dismiss()
                        }.disabled(!valid)
                    }
                }
        }
    }
}

struct ServersPage: View {
    @EnvironmentObject private var store: LibraryStore
    let add: () -> Void
    @State private var removing: SavedServer?
    var body: some View {
        FileList(title: "Saved servers", empty: store.gameServers.isEmpty && store.servers.isEmpty,
                 message: "Add a PC or LAN server to check its protocol and player count. Joining and LAN hosting are still in development.",
                 icon: "network") {
            Button(action: add) { Label("Add server", systemImage: "plus").frame(minHeight: 44) }
        } rows: {
            ForEach(store.gameServers) { server in ServerRow(server: server, remove: nil) }
            ForEach(store.servers.filter { bookmark in
                !store.gameServers.contains { $0.port == bookmark.port && $0.host.lowercased() == bookmark.host.lowercased() }
            }) { server in ServerRow(server: server) { removing = server } }
        }
        .task { await store.refreshGame(servers: true) }
        .alert("Remove server?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
               presenting: removing) { server in
            Button("Remove", role: .destructive) { store.save(store.servers.filter { $0.id != server.id }) }
            Button("Cancel", role: .cancel) {}
        } message: { server in Text("Remove \(server.name) from this device?") }
    }
}

struct ServerRow: View {
    let server: SavedServer
    let remove: (() -> Void)?
    @StateObject private var probe = ServerProbe()
    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "server.rack").foregroundStyle(Color.ember)
            VStack(alignment: .leading, spacing: 4) {
                Text(server.name).bold().lineLimit(1)
                Text("\(server.host):\(String(server.port))").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                if !probe.message.isEmpty { Text(probe.message).font(.caption.weight(.medium)) }
            }
            Spacer()
            Button { probe.check(server) } label: {
                Label(probe.running ? "Checking" : "Check", systemImage: "arrow.clockwise")
                    .font(.subheadline.bold()).frame(minHeight: 44)
            }.disabled(probe.running)
            if let remove {
                Button(action: remove) { Image(systemName: "trash").frame(width: 44, height: 44) }
                .accessibilityLabel("Remove \(server.name)")
            } else { Text("Horizon").font(.caption).padding(.trailing, 8) }
        }.padding(.leading, 12).padding(.vertical, 6)
            .background(.white.opacity(0.055), in: RoundedRectangle(cornerRadius: 14))
            .onDisappear { probe.cancel() }
    }
}

// One status handshake per explicit check. No login, discovery scan or listener.
final class ServerProbe: ObservableObject {
    @Published private(set) var message = ""
    @Published private(set) var running = false
    private var socket: NWConnection?
    private var buffer: [UInt8] = []
    private let limit = 128 * 1024

    func cancel() {
        socket?.stateUpdateHandler = nil
        socket?.cancel()
        socket = nil
        buffer.removeAll()
        running = false
    }

    private func finish(_ text: String) {
        cancel()
        message = text
    }

    func check(_ server: SavedServer) {
        guard let port = NWEndpoint.Port(rawValue: server.port), !running else { return }
        let connection = NWConnection(host: NWEndpoint.Host(server.host), port: port, using: .tcp)
        socket = connection
        running = true
        message = ""
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection, self.socket === connection else { return }
            switch state {
            case .ready:
                connection.send(content: Self.request(server), completion: .contentProcessed { [weak self, weak connection] error in
                    guard let self, let connection, self.socket === connection else { return }
                    if error != nil { self.finish("Could not send status request") }
                    else { self.receive(connection) }
                })
            case .failed: self.finish("Unreachable")
            default: break
            }
        }
        connection.start(queue: .main)
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self, weak connection] in
            guard let self, let connection, self.socket === connection else { return }
            self.finish("Timed out")
        }
    }

    private static func variable(_ n: Int) -> [UInt8] {
        var v = n
        var bytes = [UInt8]()
        repeat {
            let low = UInt8(v & 127)
            v >>= 7
            bytes.append(v == 0 ? low : low | 128)
        } while v > 0
        return bytes
    }

    private static func request(_ server: SavedServer) -> Data {
        let host = Array(server.host.utf8)
        var body: [UInt8] = [0]
        body += variable(Int(rc_protocol_version()))
        body += variable(host.count)
        body += host
        body += [UInt8(server.port >> 8), UInt8(server.port & 255), 1]
        return Data(variable(body.count) + body + [1, 0])
    }

    private func receive(_ connection: NWConnection) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self, weak connection] data, _, done, error in
            guard let self, let connection, self.socket === connection else { return }
            if let data { self.buffer.append(contentsOf: data) }
            let bytes = self.buffer
            let p = Array(bytes.prefix(3)) + [UInt8](repeating: 0, count: 3)
            let total = Int(rc_packet_size(p[0], p[1], p[2], UInt8(min(bytes.count, 3))))
            guard total >= 0, total <= self.limit else { self.finish("Invalid status response"); return }
            if total > 0 && bytes.count >= total {
                self.finish(Self.summary(Array(bytes.prefix(total))))
            } else if done || error != nil { self.finish("No status response") }
            else { self.receive(connection) }
        }
    }

    private static func summary(_ bytes: [UInt8]) -> String {
        var index = 0
        func next() -> Int? {
            var value = 0
            for shift in [0, 7, 14] {
                guard index < bytes.count else { return nil }
                let b = bytes[index]
                index += 1
                value |= Int(b & 127) << shift
                if b < 128 { return value }
            }
            return nil
        }
        guard next() != nil, next() == 0, let count = next(), count == bytes.count - index,
              let json = try? JSONSerialization.jsonObject(with: Data(bytes[index...])) as? [String: Any],
              let version = json["version"] as? [String: Any], let number = version["protocol"] as? Int
        else { return "Invalid server response" }
        let match = number == Int(rc_protocol_version()) ? "Protocol matches" : "Protocol \(number) differs"
        if let players = json["players"] as? [String: Any], let n = players["online"] as? Int,
           let max = players["max"] as? Int { return "\(match)  ·  \(n)/\(max) players" }
        return match
    }
}
