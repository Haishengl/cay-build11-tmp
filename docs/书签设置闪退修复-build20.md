# build 20：书签设置页闪退修复（iOS 27）

## 崩溃证据（真机 iOS 27.0.1，build 19）

- 类型：`EXC_BAD_ACCESS` / `SIGSEGV`，`KERN_PROTECTION_FAILURE`，触发于 `Stack Guard`
- 栈顶：`swift::Demangle::TypeDecoder::decodeGenericArgs` → `decodeMangledType` → `swift_getTypeByMangledName` → `__swift_instantiateConcreteTypeFromMangledName`
- 应用帧：`closure #1 in closure #1 in closure #1 in ExploreSettingsView.body.getter` → `List<>.init(content:)`
- SwiftUI 帧：`partial apply for closure #1 in ScrollViewReader.body.getter`
- 结论：SwiftUI 在构建 `ExploreSettingsView.body` 时，需要 demangle 一个嵌套极深的不透明返回类型，递归把栈写爆触发保护页。模拟器 iOS 17 不会触发，只有 iOS 26/27 真机复现。

## 根因（build 19 玻璃改造引入）

对照 Cay 官方 `ExploreSettingsSheet.swift` 与 `ReaderSharedViews.swift`：

| 维度 | Cay（不崩） | Cay build 19（崩） |
|---|---|---|
| body 结构 | 4 段扁平组合，`List { home / layout / launch / feed / cache }` | `NavigationStack > ScrollViewReader > List` 三层闭包 |
| Section 标识 | 无 `.id()` | 9 处 `.id("...")` |
| 玻璃修饰器 | `@ViewBuilder func glassListMultiRowSection()`，零泛型参数，主题走 `AppThemeManager.shared` 单例 | `modifier(ExploreGlassSectionModifier(theme:))`，把整个 `AppTheme`（含大量嵌套 token 的大 struct）塞进泛型参数 |

三者叠加使 `List` content 的不透明返回类型 mangled name 指数级膨胀，iOS 27 的 Swift runtime demangle 递归超限。

## 修复（严格照 Cay 结构）

1. `ExploreGlassSectionModifier` 改为零参数 `ViewModifier`，主题用 `@Environment(\.appTheme)` 读取——`AppTheme` 不再进入泛型参数。
2. `ExploreSettingsView.body` 删除 `ScrollViewReader` 与全部 `.id()`，改为 Cay 式 5 段扁平组合；榜单相关分组抽成 `@ViewBuilder feedSections`，对应 Cay `feedSettingsSections`。
3. 11 个 Section 各自在内部挂 `.exploreGlassSection()`（Cay 是在每个 Section 函数内部挂 `.glassListMultiRowSection()`）。
4. 视觉层级不变：每行独立圆角胶囊、header/footer 在胶囊外、分隔线隐藏、图标文案全部保留。

E2E 的 `CAY_E2E_EXPLORE_SETTINGS_SCROLL` 滚动定位依赖 `ScrollViewReader`，本版移除，不影响正常功能。

## 验证

- `./build.sh device`：通过，零错误
- `./build.sh sim`：通过，零错误
- 模拟器截图 `/tmp/cay_crashfix_settings.png`：书签设置页视觉与 build 19 一致
- 真机 iOS 27 需用户复验：进入发现页左上角设置不再闪退
