import AppKit
import SwiftUI
import XCTest
@testable import SushiTray

final class CardDataTests: XCTestCase {
    func testRequestStatsCacheHitAndTTFT() throws {
        let metrics = try SushiMetrics.decode(Data(#"""
        {"counters":{"prompt_tokens_total":1000,"prefix_cache_tokens_total":720,"requests_success_total":12,
         "requests_failed_total":1,"requests_rejected_total":2,"requests_cancelled_total":5},
         "gauges":{"requests_running":1,"requests_waiting":3,"gpu_clock_max_mhz":1620},
         "histograms":{"time_to_first_token_seconds":{"count":4,"sum":2,"bounds":[0.1],"bucket_counts":[0,4]}},
         "sessions":[]}
        """#.utf8))
        let stats = metrics.requestStats
        XCTAssertEqual(stats.running, 1)
        XCTAssertEqual(stats.waiting, 3)
        XCTAssertEqual(stats.succeeded, 12)
        XCTAssertEqual(stats.failed, 3)
        XCTAssertEqual(try XCTUnwrap(stats.cacheHitFraction), 0.72, accuracy: 0.0001)
        XCTAssertEqual(stats.averageTTFTSeconds, 0.5)
        XCTAssertEqual(metrics.gpuClockMaxMHz, 1620)

        let empty = try SushiMetrics.decode(Data(#"{"gauges":{}}"#.utf8)).requestStats
        XCTAssertNil(empty.cacheHitFraction)
        XCTAssertNil(empty.averageTTFTSeconds)
        XCTAssertEqual(ServerStatusCard.duration(0.42), "420 ms")
        XCTAssertEqual(ServerStatusCard.duration(1.5), "1.50 s")
    }

    func testPreviousPrefillTracksDistinctRequests() throws {
        func sample(_ t: Int, _ seconds: Double) throws -> SushiMetrics {
            try SushiMetrics.decode(Data(#"{"gauges":{},"requests":[{"t_ms":\#(t),"prompt_tokens":1000,"cached_tokens":0,"outcome":"ok","prefill_seconds":\#(seconds),"generated_tokens":0,"decode_seconds":0}]}"#.utf8))
        }
        var tracker = MetricsTracker()
        _ = tracker.observe(try sample(100, 1), at: 1)
        _ = tracker.observe(try sample(100, 1), at: 2)
        XCTAssertEqual(tracker.lastPrefill, 1000)
        XCTAssertNil(tracker.previousPrefill)
        _ = tracker.observe(try sample(200, 2), at: 3)
        XCTAssertEqual(tracker.lastPrefill, 500)
        XCTAssertEqual(tracker.previousPrefill, 1000)
    }

    func testModelSettingsBadgesMatchByPathSuffix() {
        let all = ModelSettings.parse(Data(#"""
        {"server":{"port":12345},
         "/Users/x/.sushi/models/beamster/Qwen4-35B":{"mtp":true,"kv_quant":"8","ctx_size":262144,"loop_depth":2,"max_concurrent":1},
         "/m/looped":{"loop":true,"loop_depth":3,"loop_cd_omega":0.15,"vision":false},
         "/m/off":{"loop":false,"loop_depth":2,"ctx_size":1048576}}
        """#.utf8))
        XCTAssertNil(all["server"])
        let qwen = ModelSettings.settings(forModelID: "beamster/Qwen4-35B", in: all)
        XCTAssertEqual(ModelSettings.badges(qwen ?? [:]), ["MTP", "KV8", "256k", "Loop T2"])
        XCTAssertNotNil(ModelSettings.settings(forModelID: "Qwen4-35B", in: all))
        XCTAssertNil(ModelSettings.settings(forModelID: "35B", in: all))
        XCTAssertEqual(ModelSettings.badges(all["/m/looped"]!), ["Loop T3 ω0.15", "No vision"])
        XCTAssertEqual(ModelSettings.badges(all["/m/off"]!), ["1M"])
    }

    /// Set SUSHITRAY_RENDER_DIR to write card previews for visual review.
    @MainActor
    func testRenderCardPreview() throws {
        guard let dir = ProcessInfo.processInfo.environment["SUSHITRAY_RENDER_DIR"] else { return }
        var snapshot = ServerStatusCard.Snapshot()
        snapshot.running = true
        snapshot.ready = true
        snapshot.decoding = true
        snapshot.hasLiveModels = true
        snapshot.canChangeModels = true
        snapshot.models = [
            SushiModel(id: "beamster/Qwen4-35B-A3B-Sushi-STQ-4bpw", loaded: true, state: "ready"),
            SushiModel(id: "beamster/Qwen3.8-Flash-Next-Sushi-2bpw", state: "unloaded"),
        ]
        snapshot.modelBadges = ["beamster/Qwen4-35B-A3B-Sushi-STQ-4bpw": ["MTP", "KV8", "256k", "Loop T2"]]
        snapshot.apiURL = URL(string: "http://127.0.0.1:12345/v1")
        snapshot.decode = 58
        snapshot.prefill = 1240
        snapshot.previousPrefill = 1500
        snapshot.gpuMHz = 1193
        snapshot.gpuClockMaxMHz = 1620
        snapshot.gpuPercent = 87
        snapshot.memoryMB = 30_000
        snapshot.totalMemoryBytes = 48 << 30
        snapshot.context = .init(usedTokens: 76_000, limitTokens: 262_144)
        snapshot.stats = .init(running: 1, waiting: 0, succeeded: 128, failed: 2, cacheHitFraction: 0.72, averageTTFTSeconds: 0.42)
        snapshot.history = (0..<300).map { i in
            DecodePoint(time: Double(i), tokensPerSecond: i < 40 ? 0 : 45 + 12 * sin(Double(i) / 18))
        }
        for (name, scheme) in [("card-light", NSAppearance.Name.aqua), ("card-dark", .darkAqua)] {
            try render(ServerStatusCard(snapshot: snapshot, visibleModelRows: 2), name: name, scheme: scheme, dir: dir,
                       size: NSSize(width: ServerStatusCard.width, height: ServerStatusCard.height(visibleModelRows: 2)))
        }

        let settings = SettingsView(config: .shared, serverManager: ServerManager())
        try render(settings, name: "settings", scheme: .aqua, dir: dir, size: nil)

        if let sample = ProcessInfo.processInfo.environment["SUSHITRAY_RENDER_LOG"] {
            let tailer = LogTailer(maxLines: 200)
            tailer.start(path: sample)
            RunLoop.main.run(until: Date().addingTimeInterval(0.5))
            try render(LogView(logTailer: tailer, config: .shared), name: "log", scheme: .aqua, dir: dir,
                       size: NSSize(width: 760, height: 420))
            tailer.stop()
        }
    }

    @MainActor
    private func render<V: View>(_ view: V, name: String, scheme: NSAppearance.Name, dir: String, size: NSSize?) throws {
        let hosting = NSHostingView(rootView: view
            .background(Color(nsColor: .windowBackgroundColor))
            // The test process is never the active app; draw controls as in a focused window.
            .environment(\.controlActiveState, .key)
            .toggleStyle(PreviewSwitchStyle()))
        hosting.appearance = NSAppearance(named: scheme)
        let frameSize = size ?? hosting.fittingSize
        hosting.frame = NSRect(origin: .zero, size: frameSize)
        let window = NSWindow(contentRect: hosting.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: scheme)
        window.contentView = hosting
        window.orderFrontRegardless()
        hosting.layoutSubtreeIfNeeded()
        RunLoop.main.run(until: Date().addingTimeInterval(0.5))
        let rep = try XCTUnwrap(hosting.bitmapImageRepForCachingDisplay(in: hosting.bounds))
        hosting.cacheDisplay(in: hosting.bounds, to: rep)
        try rep.representation(using: .png, properties: [:])?
            .write(to: URL(fileURLWithPath: dir).appendingPathComponent("\(name).png"))
        window.orderOut(nil)
    }
}

/// Offscreen renders draw AppKit switches as inactive (grey); this matches an active macOS switch.
private struct PreviewSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Capsule()
                .fill(configuration.isOn ? Color.accentColor : Color.secondary.opacity(0.25))
                .frame(width: 36, height: 16)
                .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                    Capsule().fill(.white)
                        .frame(width: 21, height: 14)
                        .shadow(color: .black.opacity(0.2), radius: 0.5, y: 0.5)
                        .padding(1)
                }
        }
    }
}
