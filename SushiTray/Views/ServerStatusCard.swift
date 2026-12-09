import SwiftUI

/// Live server summary and model controls hosted inside the native tray menu.
struct ServerStatusCard: View {
    static let width: CGFloat = 320
    static let height: CGFloat = 416
    private static let modelRowHeight: CGFloat = 34

    static func visibleModelRows(for modelCount: Int) -> Int {
        min(max(modelCount, 1), 4)
    }

    static func height(visibleModelRows: Int) -> CGFloat {
        height + CGFloat(visibleModelRows - 1) * modelRowHeight
    }

    @State private var copiedItem: CopyItem?
    @State private var copyFeedbackTask: Task<Void, Never>?

    private enum CopyItem: Equatable {
        case model(String)
        case apiAddress(String)

        var text: String {
            switch self {
            case .model(let name), .apiAddress(let name): return name
            }
        }
    }

    struct Snapshot {
        var running = false
        var starting = false
        var canControlServer = true
        var ready = false
        var modelState: ModelsClient.LoadState?
        var prefilling = false
        var prefillProgress: Double?
        var decoding = false
        var metricsError: String?
        var models: [SushiModel] = []
        var hasLiveModels = false
        var canChangeModels = false
        var modelAction: (id: String, kind: ModelsClient.Action)?
        var modelActionError: String?
        var apiURL: URL?
        var memoryMB: Double?
        var totalMemoryBytes = ProcessInfo.processInfo.physicalMemory
        var decode: Double?
        var prefill: Double?
        var gpuMHz: Double?
        var gpuPercent: Double?
        var history: [DecodePoint] = []
        var previousPrefill: Double?
        var gpuClockMaxMHz: Double?
        var context: SushiMetrics.ContextUsage?
        var stats: SushiMetrics.RequestStats?
        /// Saved web-settings badges by model ID.
        var modelBadges: [String: [String]] = [:]
        /// Set when the server is up with nothing loaded and the last used model is available.
        var lastModelToLoad: String?
        /// Pack download jobs by repo.
        var packDownloads: [String: ModelsClient.PackDownload] = [:]
        var packUpdateError: String?
    }

    let snapshot: Snapshot
    var visibleModelRows = 1
    var onModelAction: (String, ModelsClient.Action) -> Void = { _, _ in }
    var onStartServer: () -> Void = {}
    var onStopServer: () -> Void = {}
    var onLoadLastModel: () -> Void = {}
    var onPackUpdate: (String) -> Void = { _ in }

    private var status: String {
        if snapshot.modelState == .error { return "Load error" }
        if snapshot.running, snapshot.modelState == .loading { return "Loading model" }
        if snapshot.ready {
            if snapshot.decoding { return snapshot.prefilling ? "Decode + Prefill" : "Generating" }
            return snapshot.prefilling ? "Prefilling" : "Running"
        }
        return snapshot.running ? (snapshot.metricsError == nil ? "Starting" : "Connecting") : "Stopped"
    }

    private var statusColor: Color {
        if snapshot.modelState == .error { return .red }
        if snapshot.modelState == .loading { return .orange }
        if snapshot.ready { return snapshot.prefilling ? .orange : snapshot.decoding ? .blue : .green }
        return snapshot.running ? .orange : .secondary
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 6) {
                Group {
                    if let image = Self.cachedStatusBarImage {
                        Image(nsImage: image).resizable().scaledToFit()
                    } else {
                        Image(systemName: "fish.fill").resizable().scaledToFit()
                            .foregroundStyle(Color.accentColor)
                    }
                }
                .frame(width: 22, height: 22)
                .accessibilityHidden(true)
                Text("SushiTray").font(.system(size: 12, weight: .semibold))
                Text(UpdateChecker.appVersion)
                    .font(.system(size: 10)).foregroundStyle(.secondary)
                Spacer(minLength: 4)
                HStack(spacing: 4) {
                    Circle().fill(statusColor).frame(width: 5, height: 5)
                    Text(status).font(.system(size: 10, weight: .semibold))
                }
                .padding(.horizontal, 7).padding(.vertical, 3)
                .background(statusColor.opacity(0.14), in: Capsule())
            }

            VStack(alignment: .leading, spacing: 3) {
                modelsList

                let apiAddress = snapshot.apiURL?.absoluteString
                copyRow(
                    apiAddress ?? "API address unavailable",
                    item: apiAddress.map(CopyItem.apiAddress),
                    label: "Copy API address",
                    help: "Copy OpenAI-compatible API base URL",
                    color: .secondary
                )
                .font(.system(size: 11))

                if let error = snapshot.modelActionError ?? snapshot.packUpdateError {
                    Text(error)
                        .font(.system(size: 10))
                        .foregroundStyle(.red)
                        .lineLimit(1)
                        .help(error)
                }
            }

            HStack(alignment: .top, spacing: 0) {
                metric(snapshot.decode, label: "DECODE", detail: "tok/s", alignment: .leading,
                       trend: Trend(snapshot.decode, against: decodeAverage),
                       trendHelp: "Compared with the 5-minute average")
                metric(snapshot.prefill, label: "LAST PREFILL", detail: prefillDetail, alignment: .center,
                       trend: Trend(snapshot.prefill, against: snapshot.previousPrefill),
                       trendHelp: "Compared with the previous prefill")
                    .help("Last completed prefill speed; active progress is shown separately")
                metric(snapshot.gpuMHz, label: "GPU MHz",
                       detail: snapshot.gpuPercent.map { String(format: "%.0f%% util", $0) } ?? "—",
                       alignment: .trailing)
            }
            .frame(maxWidth: .infinity)

            VStack(spacing: 3) {
                DecodeSparkline(points: snapshot.history)
                    .frame(height: 30)
                HStack {
                    Text("DECODE · 5 MIN")
                    Spacer()
                    Text(decodePeak.map { String(format: "peak %.0f tok/s", $0) } ?? "tok/s")
                        .monospacedDigit()
                }
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
            }

            statsStrip

            VStack(spacing: 7) {
                resourceBar("GPU CLOCK", value: gpuClockSummary, fraction: gpuClockFraction, color: .blue)
                resourceBar("RAM", value: memorySummary, fraction: memoryFraction, color: .purple)
                resourceBar("CONTEXT", value: contextSummary, fraction: snapshot.context?.fraction, color: .teal)
                    .opacity(snapshot.context == nil ? 0.55 : 1)
                    .help("Context used by the single active request")
            }

            serverControls
        }
        .padding(14)
        .frame(width: Self.width, height: Self.height(visibleModelRows: visibleModelRows), alignment: .topLeading)
        .onDisappear {
            copyFeedbackTask?.cancel()
            copiedItem = nil
        }
        .help(snapshot.metricsError ?? "Live Sushi server metrics")
        .accessibilityElement(children: .contain)
    }

    private var serverControls: some View {
        HStack(spacing: 8) {
            if snapshot.running, let model = snapshot.lastModelToLoad {
                Button(action: onLoadLastModel) {
                    Label("Load Last Model", systemImage: "arrow.down.circle.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(.accentColor)
                .disabled(!snapshot.canChangeModels)
                .help("Load \(model)")
            } else {
                Button(action: onStartServer) {
                    Label(snapshot.starting ? "Starting…" : "Start Server", systemImage: "play.fill")
                        .frame(maxWidth: .infinity)
                }
                .tint(.green)
                .disabled(!snapshot.canControlServer || snapshot.running || snapshot.starting)
                .help("Start sushi serve")
            }

            Button(action: onStopServer) {
                Label("Stop Server", systemImage: "stop.fill")
                    .frame(maxWidth: .infinity)
            }
            .tint(.red)
            .disabled(!snapshot.canControlServer || !snapshot.running)
            .help("Stop the server SushiTray started")
        }
        .buttonStyle(.borderedProminent)
        .controlSize(.large)
        .font(.system(size: 12, weight: .semibold))
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private var modelsList: some View {
        if snapshot.models.isEmpty {
            Text(snapshot.running && !snapshot.ready ? "Waiting for models…" : "No models found")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .frame(height: Self.modelRowHeight)
        } else if snapshot.models.count > visibleModelRows {
            ScrollView {
                modelRows
                    .padding(.trailing, 8)
            }
            .frame(height: Self.modelRowHeight * CGFloat(visibleModelRows))
        } else {
            modelRows
        }
    }

    private var modelRows: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(snapshot.models) { model in
                modelRow(model)
            }
        }
    }

    private func modelRow(_ model: SushiModel) -> some View {
        let state = snapshot.hasLiveModels ? ModelsClient.state(of: model) : .unloaded
        let color: Color
        let status: String
        switch state {
        case .ready: (color, status) = (.green, "Loaded")
        case .unloaded: (color, status) = (.secondary, "Unloaded")
        case .loading: (color, status) = (.orange, "Loading…")
        case .evicting: (color, status) = (.orange, "Unloading…")
        case .error: (color, status) = (.red, "Load error")
        }

        return HStack(spacing: 7) {
            Circle()
                .fill(color)
                .frame(width: 5, height: 5)
                .help(status)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                copyRow(
                    model.displayName,
                    item: .model(model.id),
                    label: "Copy model name, \(status)",
                    help: "\(model.displayName) · \(status) · Click to copy",
                    color: state == .ready ? .green : .primary
                )
                .font(.system(size: 12, weight: .semibold))
                HStack(spacing: 4) {
                    packUpdateBadge(model)
                    badgeLine(snapshot.modelBadges[model.id] ?? [])
                }
            }
            Group {
                if let action = snapshot.modelAction, action.id == model.id {
                    Text(action.kind == .load ? "Loading…" : "Unloading…")
                        .foregroundStyle(.orange)
                } else if let action = state.action {
                    Button(action == .load ? "Load" : "Unload") {
                        onModelAction(model.id, action)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(!snapshot.canChangeModels)
                    .accessibilityLabel("\(action.rawValue.capitalized) \(model.displayName)")
                } else {
                    Text(status)
                        .foregroundStyle(color)
                }
            }
            .font(.system(size: 10))
            .frame(width: 65, alignment: .trailing)
        }
        .frame(height: Self.modelRowHeight)
    }

    @ViewBuilder
    private func packUpdateBadge(_ model: SushiModel) -> some View {
        if let update = model.packUpdate, !update.latest.isEmpty {
            let job = update.repo.flatMap { snapshot.packDownloads[$0] }
            let busy = job?.isActive == true
            let title = busy ? "↓ " + (job?.fraction.map { "\(Int($0 * 100))%" } ?? "…") : "Update \(update.latest)"
            Button {
                if let repo = update.repo { onPackUpdate(repo) }
            } label: {
                Text(title)
                    .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 4)
                    .padding(.vertical, 1)
                    .background(Color.accentColor, in: RoundedRectangle(cornerRadius: 3))
            }
            .buttonStyle(.plain)
            .disabled(busy || update.repo == nil || !snapshot.canChangeModels)
            .help(busy ? "Downloading \(update.latest)" : "Version \(update.latest) is available; you have \(update.current). Click to download it; a loaded model is unloaded first and reloaded afterwards.")
            .accessibilityLabel(busy ? "Updating \(model.displayName)" : "Update \(model.displayName) to \(update.latest)")
        }
    }

    private func badgeLine(_ badges: [String]) -> some View {
        HStack(spacing: 3) {
            if badges.isEmpty {
                Text("Default settings")
                    .font(.system(size: 9))
                    .foregroundStyle(.tertiary)
            } else {
                ForEach(badges, id: \.self) { badge in
                    Text(badge)
                        .font(.system(size: 8.5, weight: .semibold, design: .rounded))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(Color.secondary.opacity(0.13), in: RoundedRectangle(cornerRadius: 3))
                }
            }
        }
        .lineLimit(1)
        .help("Saved in Sushi’s web settings")
    }

    private var statsStrip: some View {
        let stats = snapshot.stats
        return HStack(spacing: 0) {
            stat("REQUESTS", stats.map { "\($0.succeeded)" } ?? "—",
                 detail: stats.map { $0.failed > 0 ? "\($0.failed) failed" : "no errors" },
                 detailColor: (stats?.failed ?? 0) > 0 ? .red : .secondary)
            stat("ACTIVE", stats.map { "\($0.running)" } ?? "—",
                 detail: stats.map { "\($0.waiting) waiting" },
                 detailColor: (stats?.waiting ?? 0) > 0 ? .orange : .secondary)
            stat("CACHE HIT", stats?.cacheHitFraction.map { String(format: "%.0f%%", $0 * 100) } ?? "—",
                 detail: "prompt tokens", detailColor: .secondary)
                .help("Prompt tokens restored from the prefix cache instead of prefilled")
            stat("TTFT", stats?.averageTTFTSeconds.map(Self.duration) ?? "—",
                 detail: "average", detailColor: .secondary)
                .help("Average time to first token since the server started")
        }
        .padding(.vertical, 6)
        .background(Color.secondary.opacity(0.08), in: RoundedRectangle(cornerRadius: 7))
    }

    private func stat(_ title: String, _ value: String, detail: String?, detailColor: Color) -> some View {
        VStack(spacing: 1) {
            Text(value)
                .font(.system(size: 12, weight: .semibold, design: .rounded))
                .monospacedDigit()
            Text(title)
                .font(.system(size: 8, weight: .semibold))
                .foregroundStyle(.secondary)
            Text(detail ?? " ")
                .font(.system(size: 8))
                .foregroundStyle(detailColor)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): \(value), \(detail ?? "")")
    }

    static func duration(_ seconds: Double) -> String {
        seconds < 1 ? String(format: "%.0f ms", seconds * 1000) : String(format: "%.2f s", seconds)
    }

    private var decodeAverage: Double? {
        let rates = snapshot.history.compactMap(\.tokensPerSecond).filter { $0 > 0 }
        guard rates.count >= 3 else { return nil }
        return rates.reduce(0, +) / Double(rates.count)
    }

    private var decodePeak: Double? {
        snapshot.history.compactMap(\.tokensPerSecond).filter { $0 > 0 }.max()
    }

    private var gpuClockFraction: Double? {
        guard let mhz = snapshot.gpuMHz, let maximum = snapshot.gpuClockMaxMHz else { return nil }
        return min(1, max(0, mhz / maximum))
    }

    private var gpuClockSummary: String {
        switch (snapshot.gpuMHz, snapshot.gpuClockMaxMHz) {
        case let (mhz?, maximum?): return String(format: "%.0f / %.0f MHz", mhz, maximum)
        case let (mhz?, nil): return String(format: "%.0f MHz", mhz)
        case let (nil, maximum?): return String(format: "idle · %.0f MHz max", maximum)
        default: return "—"
        }
    }

    private var contextSummary: String {
        guard let context = snapshot.context else { return "idle" }
        return String(format: "%@ / %@ · %.0f%%",
                      ModelSettings.contextLabel(Int(context.usedTokens)),
                      ModelSettings.contextLabel(Int(context.limitTokens)),
                      context.fraction * 100)
    }

    private var prefillDetail: String {
        guard snapshot.prefilling else { return "tok/s" }
        return snapshot.prefillProgress.map { String(format: "tok/s · %.0f%%", $0 * 100) } ?? "tok/s · active"
    }

    private var memoryFraction: Double? {
        guard let mb = snapshot.memoryMB, snapshot.totalMemoryBytes > 0 else { return nil }
        return min(1, max(0, mb * 1_048_576 / Double(snapshot.totalMemoryBytes)))
    }

    private var memorySummary: String {
        guard let mb = snapshot.memoryMB, let fraction = memoryFraction else { return "—" }
        return String(format: "%.0f%% · %.1f/%.0f GiB", fraction * 100, mb / 1024,
                      Double(snapshot.totalMemoryBytes) / 1_073_741_824)
    }

    private func copyRow(_ title: String, item: CopyItem?, label: String, help: String, color: Color) -> some View {
        let copied = item != nil && copiedItem == item
        return Button {
            guard let item else { return }
            copy(item)
        } label: {
            HStack(spacing: 5) {
                Text(title)
                    .lineLimit(1).truncationMode(.middle)
                Spacer(minLength: 0)
                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                if copied { Text("Copied") }
            }
            .foregroundStyle(copied ? Color.green : color)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(item == nil)
        .help(help)
        .accessibilityLabel(label)
        .accessibilityValue(copied ? "Copied to clipboard" : item?.text ?? "Unavailable")
    }

    private func copy(_ item: CopyItem) {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(item.text, forType: .string) else { return }
        copiedItem = item
        copyFeedbackTask?.cancel()
        copyFeedbackTask = Task { @MainActor in
            do { try await Task.sleep(nanoseconds: 2_000_000_000) } catch { return }
            copiedItem = nil
        }
    }

    private enum Trend {
        case up, down, flat

        /// Within ±5% of the reference counts as steady.
        init?(_ value: Double?, against reference: Double?) {
            guard let value, let reference, reference > 0 else { return nil }
            let change = (value - reference) / reference
            self = change > 0.05 ? .up : change < -0.05 ? .down : .flat
        }

        var symbol: String {
            switch self {
            case .up: return "arrow.up.right"
            case .down: return "arrow.down.right"
            case .flat: return "arrow.right"
            }
        }

        var color: Color {
            switch self {
            case .up: return .green
            case .down: return .orange
            case .flat: return .secondary
            }
        }
    }

    private func resourceBar(_ title: String, value: String, fraction: Double?, color: Color) -> some View {
        VStack(spacing: 4) {
            HStack {
                Text(title).fontWeight(.medium)
                Spacer()
                Text(value).monospacedDigit()
            }
            .font(.system(size: 10))
            .foregroundStyle(.secondary)
            GeometryReader { geometry in
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.secondary.opacity(0.16))
                    Capsule().fill(color)
                        .frame(width: geometry.size.width * min(1, max(0, fraction ?? 0)))
                }
            }
            .frame(height: 4)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(title)
        .accessibilityValue(value)
    }

    private func metric(
        _ value: Double?, label: String, detail: String, alignment: HorizontalAlignment,
        trend: Trend? = nil, trendHelp: String = ""
    ) -> some View {
        VStack(alignment: alignment, spacing: 3) {
            HStack(alignment: .firstTextBaseline, spacing: 3) {
                Text(value.map { String(format: "%.0f", $0) } ?? "—")
                    .font(.system(size: 19, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                if let trend {
                    Image(systemName: trend.symbol)
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(trend.color)
                        .help(trendHelp)
                }
            }
            Text(label).font(.system(size: 9, weight: .semibold)).foregroundStyle(.secondary)
            Text(detail).font(.system(size: 9)).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: Alignment(horizontal: alignment, vertical: .top))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label): \(value.map { String(format: "%.1f", $0) } ?? "unavailable") \(detail)")
    }
    /// Decoded once — never reload PNG from disk on each SwiftUI render.
    private static let cachedStatusBarImage: NSImage? = {
        let candidates: [String?] = [
            Bundle.main.path(forResource: "statusbar", ofType: "png"),
            Bundle.main.path(forResource: "statusbar@2x", ofType: "png"),
            Bundle.main.bundlePath
                + "/Contents/Resources/Assets.xcassets/StatusBarIcon.imageset/statusbar@2x.png",
            Bundle.main.bundlePath
                + "/Contents/Resources/Assets.xcassets/StatusBarIcon.imageset/statusbar.png",
        ]
        for path in candidates {
            guard let path, let image = NSImage(contentsOfFile: path) else { continue }
            image.isTemplate = false
            image.size = NSSize(width: 18, height: 18)
            return image
        }
        if let named = NSImage(named: "StatusBarIcon") {
            named.isTemplate = false
            return named
        }
        return nil
    }()
}

private struct DecodeSparkline: View {
    let points: [DecodePoint]

    /// Continuous runs of samples; an outage (nil rate) breaks the line.
    static func segments(points: [DecodePoint], end: TimeInterval, maximum: Double, size: CGSize) -> [[CGPoint]] {
        var segments: [[CGPoint]] = []
        var current: [CGPoint] = []
        for point in points {
            guard let rate = point.tokensPerSecond else {
                if !current.isEmpty { segments.append(current); current = [] }
                continue
            }
            let x = min(1, max(0, (point.time - end + 300) / 300)) * size.width
            let y = (1 - min(1, max(0, rate / maximum))) * (size.height - 2) + 1
            current.append(CGPoint(x: x, y: y))
        }
        if !current.isEmpty { segments.append(current) }
        return segments
    }

    var body: some View {
        GeometryReader { geometry in
            let end = points.last?.time ?? 0
            let maximum = max(1, points.compactMap(\.tokensPerSecond).max() ?? 1)
            let segments = Self.segments(points: points, end: end, maximum: maximum, size: geometry.size)
            ZStack(alignment: .bottom) {
                Rectangle().fill(Color.secondary.opacity(0.2)).frame(height: 1)
                Path { path in
                    for segment in segments where segment.count > 1 {
                        path.move(to: CGPoint(x: segment[0].x, y: geometry.size.height))
                        segment.forEach { path.addLine(to: $0) }
                        path.addLine(to: CGPoint(x: segment[segment.count - 1].x, y: geometry.size.height))
                        path.closeSubpath()
                    }
                }
                .fill(LinearGradient(
                    colors: [Color.accentColor.opacity(0.35), Color.accentColor.opacity(0.02)],
                    startPoint: .top, endPoint: .bottom
                ))
                Path { path in
                    for segment in segments {
                        guard let first = segment.first else { continue }
                        path.move(to: first)
                        segment.dropFirst().forEach { path.addLine(to: $0) }
                    }
                }
                .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
        }
        .accessibilityLabel("Decode speed over the last five minutes")
        .accessibilityValue(points.compactMap(\.tokensPerSecond).max().map { String(format: "Peak %.1f tokens per second", $0) } ?? "No samples")
    }
}
