import SwiftUI

/// 听书播放器皮肤枚举
enum AudioPlayerSkin: String, CaseIterable, Identifiable {
    case classic   // 经典 — 浅色风格
    case apple     // 苹果 — Apple Music 深色风格

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .classic: "经典"
        case .apple:   "苹果"
        }
    }

    var icon: String {
        switch self {
        case .classic: "sun.max"
        case .apple:   "apple.logo"
        }
    }

    var next: AudioPlayerSkin {
        let all = Self.allCases
        let idx = all.firstIndex(of: self)!
        return all[(idx + 1) % all.count]
    }
}
