# Cay — 云端构建仓库

这是 Cay 阅读器的**构建仓库**，用于在 GitHub Actions 上编译 iOS 版本。

- 源码主体在 `Sources/Core`（引擎）与 `Sources/UI`（界面）
- 构建脚本：`build.sh`（`sim` / `device` / `ipa` / `pack` 四个模式）
- 产物自检：`verify_ipa.sh`（架构、@rpath、嵌套签名、平台键、iCloud 残留等）
- 云端流水线：`.github/workflows/build.yml`

## 为什么需要云端构建

本版本使用 **iOS 26 原生 `.glassEffect`（液态玻璃）**，需要 iOS 26 SDK 与部署目标。
编译机的 Xcode 版本低于 26 时无法本地编译，因此走 GitHub 的 `macos-26` runner。

## 触发方式

- 推送到 `main` 自动触发
- 或在 Actions 页手动点 **Cay iOS 26 原生玻璃构建 → Run workflow**

首次编译约 15~25 分钟（要现编 SwiftSoup 静态库 + 整个 App 的 `-O -whole-module-optimization`）。

## 产物

任务成功后，在任务页底部 **Artifacts → Cay-iOS26-glass-IPA** 下载 ZIP，
解压得到 ad-hoc 签名的 `.ipa`，需用自签工具安装到真机。

同时会产出 `Cay-build-logs`（`build-ipa.log` + `verify.log`），编译失败时看这个。

## 本地编译

```bash
./build.sh ipa        # 真机 IPA（arm64 / iOS 26）
./build.sh sim        # 模拟器包
./verify_ipa.sh       # 对产出的 IPA 做静态自检
```

需要 Xcode 26+。
