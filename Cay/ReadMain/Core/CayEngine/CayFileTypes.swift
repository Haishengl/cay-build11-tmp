import Foundation
import UniformTypeIdentifiers

nonisolated extension UTType {
    static var caySource: UTType {
        UTType(exportedAs: "io.github.qimooo.cay.source", conformingTo: .data)
    }

    static var cayContext: UTType {
        UTType(exportedAs: "io.github.qimooo.cay.ctx", conformingTo: .data)
    }

    static var cayBackup: UTType {
        UTType(exportedAs: "io.github.qimooo.cay.backup", conformingTo: .data)
    }

    static var cayTts: UTType {
        UTType(exportedAs: "io.github.qimooo.cay.cav", conformingTo: .data)
    }

    static var cayMark: UTType {
        UTType(exportedAs: "io.github.qimooo.cay.ctm", conformingTo: .data)
    }

    static var font: UTType {
        UTType(filenameExtension: "ttf") ?? .data
    }
}

nonisolated enum CayImportFormat {
    static var sourceTypes: [UTType] {
        var types: [UTType] = [.caySource]
        if let strict = UTType(filenameExtension: "cay") { types.insert(strict, at: 0) }
        return types
    }

    static var themeTypes: [UTType] {
        var types: [UTType] = [.cayContext]
        if let strict = UTType(filenameExtension: "ctx") { types.insert(strict, at: 0) }
        return types
    }

    static var backupTypes: [UTType] {
        var types: [UTType] = [.cayBackup]
        if let legacy = UTType(filenameExtension: "caybak") { types.insert(legacy, at: 0) }
        return types
    }

    static var ttsTypes: [UTType] {
        var types: [UTType] = [.cayTts]
        if let strict = UTType(filenameExtension: "cav") { types.insert(strict, at: 0) }
        return types
    }

    static var highlightTypes: [UTType] {
        var types: [UTType] = [.cayMark]
        if let strict = UTType(filenameExtension: "ctm") { types.insert(strict, at: 0) }
        return types
    }

    static var fontTypes: [UTType] {
        var types: [UTType] = []
        for ext in ["ttf", "otf", "ttc", "otc", "zip"] {
            if let type = UTType(filenameExtension: ext) { types.append(type) }
        }
        if !types.contains(.data) { types.append(.data) }
        return types
    }

    static func isCayTtsPayload(_ data: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return false }
        let items: [[String: Any]]
        if let array = root as? [[String: Any]] {
            items = array
        } else if let dict = root as? [String: Any] {
            items = [dict]
        } else {
            return false
        }
        guard !items.isEmpty else { return false }
        return items.allSatisfy { item in
            guard let cay = item["cay"] as? Int, cay == 1 else { return false }
            guard let name = item["name"] as? String, !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return item["url"] is String
        }
    }
}
