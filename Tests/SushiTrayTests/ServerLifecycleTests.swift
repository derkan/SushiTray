import Darwin
import XCTest
@testable import SushiTray

final class ServerLifecycleTests: XCTestCase {
    func testLegacyCommandKeepsOnlyFlagsSushiTrayManages() {
        let legacy = """
        sushi serve --model ~/.sushi/models/Qwen --mtp --kv-quant 8 \\
          --ctx-size 131072 --port 18801 --api-key-env SUSHI_KEY # tuned
        """
        XCTAssertEqual(
            ServeCommandParser.essentialCommand(from: legacy),
            "sushi serve --model ~/.sushi/models/Qwen --port 18801 --api-key-env SUSHI_KEY"
        )
        XCTAssertEqual(ServeCommandParser.essentialCommand(from: "/opt/bin/sushi serve --temp 1"), "/opt/bin/sushi serve")
    }

    func testDefaultPortComesFromWebSettings() {
        XCTAssertEqual(ServeCommandParser.settingsPort(json: Data(#"{"server":{"port":18801}}"#.utf8)), 18801)
        XCTAssertEqual(ServeCommandParser.settingsPort(json: Data(#"{"server":{"port":"9000"}}"#.utf8)), 9000)
        XCTAssertNil(ServeCommandParser.settingsPort(json: Data(#"{"server":{"hf_cache":true}}"#.utf8)))
        XCTAssertNil(ServeCommandParser.settingsPort(json: Data(#"{"server":{"port":0}}"#.utf8)))
    }

    func testWiredMemoryLimitsMatchDashboardDefaults() {
        let gib: UInt64 = 1 << 30
        XCTAssertEqual(WiredMemoryLimits.assignments(physicalMemory: 48 * gib), [
            "iogpu.wired_limit_mb=44000",
            "vm.global_user_wire_limit=46137344000",
            "vm.user_wire_limit=46137344000",
        ])
        XCTAssertEqual(WiredMemoryLimits.gpuLimitMB(physicalMemory: 64 * gib), 60_000)
        XCTAssertEqual(WiredMemoryLimits.gpuLimitMB(physicalMemory: 4 * gib), 1)
    }

    @MainActor
    func testStopWaitsForUnreadyServerThatIgnoresSIGTERM() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let pidFile = directory.appendingPathComponent("pid")
        let logFile = directory.appendingPathComponent("sushi.log")
        let server = ServerManager()
        defer { server.stopSynchronously() }

        let script = #"trap "" TERM; echo $$ > "$1"; exec /bin/sleep 30"#
        server.start(command: #"/bin/sh -c '\#(script)' sushi "\#(pidFile.path)" --log-file "\#(logFile.path)" --port 0"#)
        XCTAssertTrue(server.isRunning)
        XCTAssertFalse(server.isReady)

        var pid: pid_t?
        for _ in 0..<100 {
            if let data = try? String(contentsOf: pidFile, encoding: .utf8),
               let value = pid_t(data.trimmingCharacters(in: .whitespacesAndNewlines)) {
                pid = value
                break
            }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        let childPID = try XCTUnwrap(pid)
        let stopped = expectation(description: "The server process has exited")
        stopped.expectedFulfillmentCount = 2

        for _ in 0..<2 {
            server.stop {
                let result = kill(childPID, 0)
                let error = errno
                XCTAssertEqual(result, -1)
                XCTAssertEqual(error, ESRCH)
                stopped.fulfill()
            }
        }

        await fulfillment(of: [stopped], timeout: 6)
        XCTAssertFalse(server.isRunning)
    }
}
