# build 21：书签设置页闪退修复（iOS 27，第二次）

## 背景

build 20 按 Cay 结构拍平了 body（去掉 ScrollViewReader、`.id()`、带 AppTheme 的泛型 modifier），真机 build 20 仍然崩溃。第二份日志（2026-12-16 17:51，iOS 27.0.1，build 20）栈顶：

```
EXC_BAD_ACCESS / SIGSEGV / KERN_PROTECTION_FAILURE
"Could not determine thread index for stack guard region"
decodeMangledType → decodeGenericArgs → swift_getTypeByMangledNameInContext
__swift_instantiateConcreteTypeFromMangledName
closure #1 in ExploreSettingsView.body.getter   ← 崩在这里
NavigationStack.init<>(root:)
```

说明 build 20 的结构修复**方向对但不够**：崩溃仍是 `ExploreSettingsView.body` 的 opaque 返回类型在 iOS 27 上 demangle 时递归爆栈。11 组 Section 里的自定义 View（`ExploreSettingsLabel`、`numberPickerRow`）让这棵类型树依旧超出 iOS 27 runtime 的栈预算。

## 为什么 Cay 不崩、照抄会崩

结构抄对了不等于类型系统一样：

1. Cay 是 iOS 26+ 工程，用原生 `.glassEffect`，行标签是系统组件；Cay 部署目标 iOS 16，走自绘兼容路径，有自定义泛型 View，类型嵌套更深。
2. Cay 的 `glassListMultiRowSection` 是零参数 extension func；build 19 我那个是带整个 `AppTheme` 大 struct 的 struct modifier，额外加深类型。
3. iOS 27 的 Swift demangler 栈预算比 iOS 17 收紧——模拟器（iOS 17.2）无法复现，只有 iOS 26/27 真机触发。
4. 无法证明 Cay 在 iOS 27 上一定不崩（录屏设备系统未知），但崩溃点是确定的。

## 修复（build 21）

**核心：类型擦除，把巨型 opaque mangled name 截断成定长符号。视觉、交互零改动。**

1. `ExploreSettingsView.body` 返回类型从 `some View` 改为 `AnyView`，整个 `NavigationStack` 用 `AnyView(...)` 包住。
2. List 里的 5 段各自 `AnyView(...)`——`List` 的 Content 泛型参数变成定长的 `AnyView`，不再携带整棵 view 树。
3. `feedSections` 同样改为 `AnyView`，内部 6 组 Section 的条件树也被擦除。

这样 SwiftUI 在 `body.getter` 里实例化的是定长 `AnyView` 符号，`decodeGenericArgs` 的递归深度不再随 view 树膨胀，栈保护页不会被写爆。

## 验证状态

- `./build.sh device`：编译通过（设备目标 iOS 16，AnyView 无 API 兼容问题）
- `./build.sh sim`：编译通过
- 模拟器 iOS 17.2 截图：书签设置页视觉与 build 19/20 完全一致
- **iOS 27 真机：无法本地复现**（本机只有 iOS 17.2 runtime），需用户装 build 21 复验

## 备注

- build 19 崩溃点：`closure #1 in closure #1 in closure #1 in ExploreSettingsView.body.getter`（三层闭包）
- build 20 崩溃点：`closure #1 in ExploreSettingsView.body.getter`（一层闭包，层数已减少但仍爆）
- build 21 预期：body 返回 AnyView，body.getter 不再是深泛型符号
