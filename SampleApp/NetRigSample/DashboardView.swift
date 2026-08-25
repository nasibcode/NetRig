import SwiftUI
import NetRig

struct DashboardView: View {
    var body: some View {
        TabView {
            TryItView()
                .tabItem { Label("Try it", systemImage: "paperplane") }
            GuidesView()
                .tabItem { Label("Guides", systemImage: "list.bullet.rectangle") }
            TrafficLogView()
                .tabItem { Label("Traffic", systemImage: "waveform.path.ecg") }
        }
    }
}

struct TrafficLogView: View {
    @Environment(AppModel.self) private var model
    @State private var phase: NetworkEventPhase?
    @State private var copied = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Phase", selection: $phase) {
                        Text("All").tag(Optional<NetworkEventPhase>.none)
                        Text("Started").tag(Optional.some(NetworkEventPhase.started))
                        Text("Succeeded").tag(Optional.some(NetworkEventPhase.succeeded))
                        Text("Failed").tag(Optional.some(NetworkEventPhase.failed))
                        Text("Retried").tag(Optional.some(NetworkEventPhase.retried))
                        Text("Cancelled").tag(Optional.some(NetworkEventPhase.cancelled))
                        Text("Mocked").tag(Optional.some(NetworkEventPhase.mocked))
                        Text("Pinning failed").tag(Optional.some(NetworkEventPhase.pinningFailed))
                    }
                    Button("Copy JSON dump") {
                        #if os(iOS)
                        UIPasteboard.general.string = (try? model.log.jsonDump()) ?? "[]"
                        #endif
                        copied = true
                    }
                    Button("Clear", role: .destructive) {
                        model.log.clear()
                    }
                    if copied {
                        Text("Copied to clipboard.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Section("Events (newest first)") {
                    let events = model.log.filtered(phase: phase, endpoint: nil)
                    if events.isEmpty {
                        Text("Send something from Try it or Guides. OSLog also records the same events under subsystem NetRig.Sample.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(events) { event in
                        EventRow(event: event)
                    }
                }
            }
            .navigationTitle("Traffic")
        }
    }
}

struct EventRow: View {
    var event: NetworkEvent

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(event.phase.rawValue)  \(event.method.rawValue)  \(event.endpointID.rawValue)")
                .font(.headline)
            if let url = event.url {
                Text(url.absoluteString)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Text("status \(event.statusCode.map(String.init) ?? "—")  ·  attempt \(event.attempt)")
                .font(.caption)
            if let preview = event.bodyPreview {
                Text(preview)
                    .font(.system(.caption2, design: .monospaced))
            }
        }
    }
}
