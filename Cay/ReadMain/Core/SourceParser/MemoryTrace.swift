import Foundation
import Darwin

nonisolated enum MemoryTrace {
    static let prefix = "[MEM-TRACE]"

    static func currentProcessFootprintBytes() -> UInt64? {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.stride / MemoryLayout<natural_t>.stride)
        let result: kern_return_t = withUnsafeMutablePointer(to: &info) { infoPtr in
            infoPtr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { intPtr in
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), intPtr, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        return info.phys_footprint
    }

    static func megabytesString(_ bytes: UInt64?) -> String {
        guard let bytes else { return "n/a" }
        return String(format: "%.1fMB", Double(bytes) / 1_048_576)
    }

    static func deltaMegabytesString(from before: UInt64?, to after: UInt64?) -> String {
        guard let before, let after else { return "n/a" }
        let delta = Double(Int64(after) - Int64(before)) / 1_048_576
        return String(format: "%+.1fMB", delta)
    }

    @discardableResult
    static func requestAllocatorPressureRelief() -> Int {
        autoreleasepool {
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    static func compose(
        scope: String,
        event: String,
        residentBytes: UInt64? = nil,
        extraParts: [String] = []
    ) -> String {
        var parts: [String] = [
            prefix,
            "scope=\(scope)",
            "event=\(event)",
            "resident=\(megabytesString(residentBytes ?? currentProcessFootprintBytes()))"
        ]
        parts.append(contentsOf: extraParts.filter { !$0.isEmpty })
        return parts.joined(separator: " ")
    }
}

nonisolated enum SourceParserMemoryDebug {
    static let prefix = "[SourceParserMemDebug]"

    static func compose(component: String, event: String, extraParts: [String] = []) -> String {
        let captureSnapshot = DebugCapture.shared.snapshot()
        let logCaptureSnapshot = Logger.captureSnapshot()

        var parts: [String] = [
            prefix,
            "component=\(component)",
            "event=\(event)",
            "resident=\(MemoryTrace.megabytesString(MemoryTrace.currentProcessFootprintBytes()))",
            "ioThreads=\(CayIO.threadCount)"
        ]
        parts.append(contentsOf: captureSnapshot.extraParts())
        parts.append(contentsOf: logCaptureSnapshot.extraParts())
        parts.append(contentsOf: extraParts.filter { !$0.isEmpty })
        return parts.joined(separator: " ")
    }
}

nonisolated enum SourceParserMemoryReclaimer {
    @discardableResult
    static func relieveAllocator(reason: String) -> Int {
        let residentBefore = MemoryTrace.currentProcessFootprintBytes()
        let reliefResult = MemoryTrace.requestAllocatorPressureRelief()
        let residentAfter = MemoryTrace.currentProcessFootprintBytes()
        Logger.warning(
            SourceParserMemoryDebug.compose(
                component: "SourceParserMemoryReclaimer",
                event: "allocatorRelief",
                extraParts: [
                    "reason=\(reason)",
                    "mallocRelief=\(reliefResult)",
                    "residentBefore=\(MemoryTrace.megabytesString(residentBefore))",
                    "residentAfter=\(MemoryTrace.megabytesString(residentAfter))",
                    "residentDelta=\(MemoryTrace.deltaMegabytesString(from: residentBefore, to: residentAfter))"
                ]
            ),
            module: .sourceParser
        )
        return reliefResult
    }
}