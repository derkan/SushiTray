import Foundation

enum WiredMemoryLimits {
    static func gpuLimitMB(physicalMemory: UInt64) -> UInt64 {
        // Match Sushi's dashboard: round physical GiB, reserve 4 GB, and use 1000 MB per GB.
        let memoryGB = Int64((Double(physicalMemory) / Double(1 << 30)).rounded())
        return UInt64(max(1, (memoryGB - 4) * 1_000))
    }

    static func assignments(physicalMemory: UInt64) -> [String] {
        let gpuMB = gpuLimitMB(physicalMemory: physicalMemory)
        let wireBytes = gpuMB * (1 << 20)
        return [
            "iogpu.wired_limit_mb=\(gpuMB)",
            "vm.global_user_wire_limit=\(wireBytes)",
            "vm.user_wire_limit=\(wireBytes)",
        ]
    }
}
