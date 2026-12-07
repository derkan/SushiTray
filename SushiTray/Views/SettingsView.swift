import SwiftUI
import AppKit

/// App preferences. Serving options (context, KV cache, MTP, loop, port, …) live in Sushi's web settings.
struct SettingsView: View {
    @ObservedObject var config: AppConfig
    @ObservedObject var serverManager: ServerManager
    var onShowLog: () -> Void = {}
    @State private var sushiMissing = false

    var body: some View {
        Form {
            Section {
                serverRow
                if sushiMissing { missingSushiNote }
                if let error = serverManager.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.callout)
                        .foregroundStyle(.red)
                        .textSelection(.enabled)
                }
            } header: {
                Text("Sushi Server")
            } footer: {
                Text("Model, context, KV cache, MTP and port settings are managed in Sushi’s web settings.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            Section("Startup") {
                Toggle("Start server when SushiTray launches", isOn: $config.autoStartServer)
                Toggle("Apply wired memory limits before starting", isOn: $config.applyWiredMemoryLimits)
                    .help("Uses the Sushi Dashboard default based on this Mac’s RAM. Requires administrator authorization.")
            }

            Section("Agents") {
                Picker("Terminal", selection: $config.preferredTerminal) {
                    ForEach(PreferredTerminal.allCases) { terminal in
                        Text(terminalLabel(terminal)).tag(terminal)
                    }
                }
            }

            Section("Updates") {
                Toggle("Check for updates automatically", isOn: $config.checkForUpdates)
            }
        }
        .formStyle(.grouped)
        .frame(width: 480)
        .fixedSize(horizontal: false, vertical: true)
        .onAppear {
            sushiMissing = !SushiBinary.isAvailable(command: config.serveCommand)
        }
    }

    private var serverRow: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(statusColor)
                .frame(width: 8, height: 8)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(statusTitle).fontWeight(.medium)
                Text(serverAddress)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }
            Spacer()
            Button("Server Log", action: onShowLog)
            Button {
                if let url = serverManager.pageURL(path: "/settings") {
                    NSWorkspace.shared.open(url)
                }
            } label: {
                Label("Server Settings", systemImage: "arrow.up.right.square")
            }
            .buttonStyle(.borderedProminent)
            .disabled(!serverManager.isReady)
            .help(serverManager.isReady
                ? "Open Sushi’s web settings in your browser"
                : "Start the server to open its web settings")
        }
        .padding(.vertical, 2)
    }

    private var missingSushiNote: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label("sushi was not found on this system.", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            HStack(spacing: 4) {
                Text("Install with")
                    .foregroundStyle(.secondary)
                Text("brew install beamivalice/tap/sushi")
                    .font(.system(.callout, design: .monospaced))
                    .textSelection(.enabled)
            }
        }
        .font(.callout)
    }

    private var statusTitle: String {
        if serverManager.isStarting { return "Starting…" }
        if serverManager.isReady { return "Running" }
        return serverManager.isRunning ? "Connecting…" : "Stopped"
    }

    private var statusColor: Color {
        if serverManager.errorMessage != nil { return .red }
        if serverManager.isReady { return .green }
        return serverManager.isRunning || serverManager.isStarting ? .orange : .secondary
    }

    private var serverAddress: String {
        (serverManager.connection ?? config.connection).url(path: "")?.absoluteString ?? "—"
    }

    private func terminalLabel(_ terminal: PreferredTerminal) -> String {
        terminal.isInstalled ? terminal.displayName : "\(terminal.displayName) (not installed)"
    }
}
