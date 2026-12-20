import Foundation
import CryptoKit
#if canImport(UIKit)
import UIKit
#endif

/// Converts and persists a stable Android-compatible 16-hex device ID so Cay `BaseSource.putLoginInfo` / `getLoginInfo`
/// AES keys never drift across concurrent background bootstrap races or backup restores.
nonisolated enum JSBridgeDeviceIdentifier {
    private static let cached = LockedState<String?>(nil)

    private static var persistedFileURL: URL {
        CayStoragePaths.stateDirectory.appendingPathComponent(".android_id")
    }

    private static func loadPersistedLocked() -> String? {
        guard let raw = try? String(contentsOf: persistedFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
            raw.count >= 16 else { return nil }
        return raw
    }

    private static func persistLocked(_ id: String) {
        try? id.write(to: persistedFileURL, atomically: true, encoding: .utf8)
    }

    @MainActor static func prepare() {
        #if canImport(UIKit)
        let vendorId = UIDevice.current.identifierForVendor
        #else
        let vendorId: UUID? = nil
        #endif
        cached.withValue { state in
            if state != nil { return }
            if let disk = loadPersistedLocked() {
                state = disk
                return
            }
            let id = androidID(from: vendorId) ?? androidID(from: UUID())!
            state = id
            persistLocked(id)
        }
    }

    static var value: String? {
        if let existing = cached.withValue({ state -> String? in
            if let hit = state { return hit }
            if let disk = loadPersistedLocked() {
                state = disk
                return disk
            }
            return nil
        }) {
            return existing
        }

        if Thread.isMainThread {
            MainActor.assumeIsolated { prepare() }
            return cached.value
        }

        return cached.withValue { state -> String in
            if let hit = state { return hit }
            if let disk = loadPersistedLocked() {
                state = disk
                return disk
            }
            let generated = androidID(from: UUID())!
            state = generated
            persistLocked(generated)
            return generated
        }
    }

    static func androidID(from vendorID: UUID?) -> String? {
        guard let vendorID else { return nil }
        return vendorID.uuidString.lowercased().sha256Hex(prefixBytes: 8)
    }
}
