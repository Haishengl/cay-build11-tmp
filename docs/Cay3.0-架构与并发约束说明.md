# Cay 3.0(2) 架构说明：Cay 底座 + Cay 引擎

> 本文档记录 Cay 3.0(2) 的最终架构决策、边界划分与关键实现约束，供后续维护参考。

## 一、总体架构

```
Cay（App）
├── UI / 交互底座：Cay 完整源码
│   ├── 原生玻璃 dock（TabView(.sidebarAdaptable) + .tabBarMinimizeBehavior(.onScrollDown)）
│   ├── 漫画阅读、听书朗读、背景混音、九宫格背景、章节标题设计
│   ├── 自动高亮、MCP 服务、启动图与图标
│   └── 51 处 .glassEffect / 26 处 .ultraThinMaterial
│
├── 规则 / 命名规范 / 规则引擎：Cay 纯 Swift 引擎
│   ├── 书源模型：cay:1 / id / name / group / baseUrl / search / detail / toc / content / explore / mediaType
│   ├── 规则前缀：@css: / @json: / @regex: / @js:
│   ├── 引擎：RuleEngine → SourceRunner → CayEngineHost
│   └── JS 沙箱：JSRuntime（JavaScriptCore）
│
└── 第三方库：SwiftSoup（独立 SPM 包）
    └── 独立模块 → 自身 nonisolated 隔离域
```

**已彻底移除**：`CayCoreEngine.xcframework`（OpenJDK + cay-core，165 文件 JVM 引擎）、
`cay-core` JVM 运行时、cay 规则命名。全链路为 Cay 纯 Swift 实现。

## 二、SwiftSoup 为什么必须独立成包（关键决策）

### 问题现象

切换到 Cay 底座后首次编译，**855 个错误**，其中 99% 集中在 `Vendor/SwiftSoup/`，
并连带污染 Cay 原生文件：

```
Vendor/SwiftSoup/Attribute.swift:37:51: error:
  call to main actor-isolated instance method 'trim()' in a synchronous nonisolated context
Core/CommentBubbleStyle.swift:298:38: error:
  main actor-isolated property 'isWhitespace' can not be referenced from a nonisolated autoclosure
```

### 根因

主 target 开启了 `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor`（SE-0466，Swift 6.2）。
该设置是**模块级**的，vendored 进主模块的第三方库会被整体推断为 `@MainActor` 隔离：

- SwiftSoup 是纯同步的 HTML/CSS 解析库，本就该在任意隔离域调用；
- 它的 `extension ByteSlice { func trim() }` 等成员被推断成 MainActor，
  导致 Cay 引擎（nonisolated）调用时报"跨隔离域"错误；
- SwiftSoup 内部 `extension Character { var isWhitespace }` 遮蔽了 Foundation 的同名属性，
  且因被隔离而使 Cay 原生代码（`CommentBubbleStyle` / `ImageCacheService` /
  `CookiePersistenceService` / `CommentPresentationClassifier`）一并报错。

### 方案对比

| 方案 | 结果 |
|---|---|
| A. 逐个给 SwiftSoup 声明加 `nonisolated` | 需改 60 文件 / 数千声明；extension 成员、`override`、`init` 均有坑（`override` 不能标 `nonisolated`，否则与父类隔离不匹配） |
| B. **拆成独立 SPM 包** ✅ | 独立模块天然处于 nonisolated 隔离域，一行标注都不用加；Cay 原生代码零改动 |

采用方案 B。

### 具体实现

```
Vendor/SwiftSoup/
├── Package.swift                    # swift-tools-version: 5.9，语言模式保持 v5
└── Sources/SwiftSoup/               # 60 个 .swift
```

`Cay.xcodeproj/project.pbxproj` 新增：

```
XCLocalSwiftPackageReference "Vendor/SwiftSoup"   (relativePath = Vendor/SwiftSoup)
XCSwiftPackageProductDependency SwiftSoup
PBXBuildFile: SwiftSoup in Frameworks
```

调用侧改为 `import SwiftSoup` + `SwiftSoup.` 前缀（仅 3 个引擎文件）：
`Core/CayEngine/{ContentParser, JSRuntime, RuleEngine}.swift`。

### 拆包后的连带修正

独立模块改变了名字解析规则，需修正两处嵌套类型遮蔽：

| 位置 | 问题 | 修法 |
|---|---|---|
| `Token.swift` | `Token` 内嵌 `class Tag`，遮蔽模块顶层 `Tag` | 显式写 `SwiftSoup.Tag` |
| `Attributes.swift` | `Attributes.Element` 关联类型遮蔽 `Element` | 显式写 `SwiftSoup.Element` |
| `XmlTreeBuilder.swift` | `parse` 歧义（实例方法 vs 全局函数） | 显式写 `SwiftSoup.parse` |

## 三、Cay 规则规范

### 书源顶层字段（与 `.cay` 文件一一对应）

```jsonc
{
  "cay": 1,
  "id": "com.deqixss.source",
  "name": "H-得奇小说",
  "baseUrl": "https://www.deqixss.com",
  "group": "H",
  "version": "1.0.0",
  "author": "...",
  "comment": "...",
  "search":   { "request": "...", "list": "@css:.bookinfo", "fields": { ... } },
  "detail":   { "request": "...", "fields": { ... } },
  "toc":      { "request": "...", "list": "@css:#list-chapterAll dd", "fields": { ... } },
  "content":  { "request": "...", "parse": "...", "format": "..." },
  "explore":  [ { "title": "玄幻", "group": "类型", "vars": {...}, "request": "...", "list": "...", "fields": {...} } ],
  "mediaType": "text"        // text / video / comic / audio
}
```

### `fields` 值的多态

`fields` 的每个值可以是**字符串**，也可以是**对象**（带 `rule` / `replace` / `js` / `join` /
`prefix` / `suffix`）：

```jsonc
"author": "@css:.bookname + .author@text || @css:.booktag a@text"     // 简写
"author": {                                                          // 完整形式
  "rule": "@css:.bookname + .author@text || @css:.booktag a@text",
  "replace": [["^作者[：:]\\s*", ""], ["\\s+$", ""]]
},
"url": {
  "rule": "@css:.bookname a@href || @css:.bookchapter@href",
  "js": "return String(value).replace(/\\/\\d+\\.html(\\?.*)?$/, '/')"
}
```

模型层对应 `CayRule` 枚举（`.text(String)` / `.object(CayRuleObject)`）。

### 规则前缀

| 前缀 | 语义 |
|---|---|
| `@css:` | CSS 选择器取值（支持 `\|\|` 回退链） |
| `@json:` | JSONPath 取值 |
| `@regex:` | 正则提取 |
| `@js:` | JavaScript 表达式（`value` / `baseUrl` / `result` / `java` 等变量） |

## 四、Swift 6 并发约束（踩坑记录）

### 1. `SWIFT_DEFAULT_ACTOR_ISOLATION = MainActor` 的影响面

主 target 的 UI 层依赖这个设置（SwiftUI 视图默认主 actor）。因此：

- Cay 引擎目录（`Core/CayEngine/`）全部类型显式标 `nonisolated`；
- 协议 `JSEvaluating` / `WebViewHost` 标 `nonisolated`；
- `actor CayChallengeSolver` 不能标 `nonisolated`（actor 的同步初始化器非法）。

### 2. struct extension 的 mutating 陷阱

`CayOperation` / `CayContentOperation` 是 struct，字段读写扩展必须 `mutating`：

```swift
private mutating func set(_ key: String, _ value: String?) { ... }
mutating func setField(_ key: String, _ value: String?) { ... }
```

但 `source[keyPath: rulePath]?.setField(...)` 这种**可选链上调用 mutating 方法非法**。
解法是提供返回新值的非 mutating 版本：

```swift
func applyingField(_ key: String, _ value: String?) -> CayOperation {
    var copy = self
    copy.setField(key, value)
    return copy
}
```

Binding 闭包里用它：`source[keyPath: rulePath] = base.applyingField(field, newValue)`。

### 3. 自定义 `init(from:)` 会压制成员初始化器

`CayContentOperation` 实现了 `init(from decoder:)`，Swift 就不再合成 `init()`。
必须在**结构体体内**显式补 `init() {}`（写在 extension 里会与合成版本冲突报
"invalid redeclaration of synthesized 'init()'"）。

### 4. keyPath 不支持可选链

`\BookSource.detail?.request?.urlString` 编译不过（Swift 的 keyPath 无可选链语法）。
改用闭包式绑定：

```swift
private func chainBinding(
    _ read: @escaping (BookSource) -> String?,
    _ write: @escaping (inout BookSource, String?) -> Void
) -> Binding<String> { ... }
```

### 5. 跨隔离域传结果要用锁

`awaitRunner` 把 async 结果从 detached Task 带回同步线程，
裸 `var result` 触发 "sending value of non-Sendable type risks causing data races"。
解法：`CayResultBox<T>`（`@unchecked Sendable` + `NSLock`）。

注意：**泛型函数内不能嵌套泛型类型**，所以 `CayResultBox` 必须提到文件级。

### 6. SwiftUI 泛型推断的级联失败

`SectionToggle` 的 `Content: View` 泛型一旦某个子视图字段缺失，
编译器会退到 `TableColumnBuilder` 路径，报出看似无关的错误：

```
generic parameter 'R' could not be inferred
cannot convert value of type 'RuleTextField' to expected argument type 'TableColumn<R, C, Content, Label>'
```

真正原因：`BookInfoRuleBindings` 少了 `canReName` / `downloadUrls` 两个字段。
**排查这类错误要从"字段是否齐全"入手，而不是从泛型入手。**

## 五、构建与交付

- **云端编译**：GitHub Actions（`macos-15` runner + Xcode 26 / iOS 26 SDK）
  - 原生 `.glassEffect` 需要 iOS 26 SDK
  - `concurrency` 组自动取消旧任务
- **版本**：`3.0(2)`（`MARKETING_VERSION = 3.0`，`CURRENT_PROJECT_VERSION = 2`）
- **软件名**：Cay；**图标 / 启动图**：沿用 Cay
- **产物**：`Cay-3.0(2).ipa`（ad-hoc 签名，可直接安装）

## 六、目录速查

| 路径 | 内容 |
|---|---|
| `Cay/ReadMain/Views/` | Cay UI 底座（含 MainTabView 原生玻璃 dock） |
| `Cay/ReadMain/Core/CayEngine/` | Cay 引擎（RuleEngine / SourceRunner / JSRuntime / CayEngineHost） |
| `Cay/ReadMain/Models/CayRules.swift` | Cay 书源模型与字段读写入口 |
| `Cay/ReadMain/Core/SourceParser/CayCoreEngineCompat.swift` | 替代 JVM 的兼容入口（`CayEngine` 同名同签名） |
| `Vendor/SwiftSoup/` | 独立 SPM 包（HTML/CSS 解析） |
| `docs/Cay书源规则.md` | Cay 书源规则完整文档 |
| `docs/Cay-规则语法全集.md` | 规则语法全集（`@css:` / `@json:` / `@regex:` / `@js:`） |
