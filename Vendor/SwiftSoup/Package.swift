// swift-tools-version: 5.9
import PackageDescription

// SwiftSoup 以独立 SPM 包引入。
//
// 关键原因：Cay 主 target 开启了 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`（SE-0466），
// 同模块内的第三方库会被整体推断为 MainActor 隔离，导致纯同步的 HTML/CSS 解析代码
// 在 nonisolated 引擎上下文里无法调用（"main actor-isolated … in a synchronous
// nonisolated context"）。独立成包后，SwiftSoup 处于自己的 nonisolated 隔离域，
// 既不需要逐个加 nonisolated 标注，也不会污染 Cay 原生代码的隔离推断。
//
// 语言模式保持 Swift 5：本库是第三方 vendored 代码，不做 Swift 6 严格并发迁移，
// 以免引入与功能无关的并发改造。
let package = Package(
    name: "SwiftSoup",
    platforms: [.iOS(.v16)],
    products: [
        .library(name: "SwiftSoup", targets: ["SwiftSoup"])
    ],
    targets: [
        .target(
            name: "SwiftSoup",
            path: "Sources/SwiftSoup"
        )
    ]
)
