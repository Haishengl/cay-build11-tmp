# 书签设置页 1:1 对齐 Cay（build 18）

> 基线：Cay 官方开源项目 `https://github.com/xekleey/Cay`（main 分支）
> 唯一准确基线：Cay 源码 `ExploreSettingsSheet.swift`（435 行全文）+ `ReadingSettings.swift` + `TextStyle.swift` + `ExploreFeed.swift` + `ExploreDetailView.swift`
> 辅助交叉验证：用户提供的录屏 `ScreenRecording_12-16-2026 01-52-49_1.mp4`（80.52 秒，抽帧 40+ 帧逐帧核对，含 1400px 裁剪放大）

---

## 一、build 17 的问题（用户指出「书签页你自己仔细看录屏 你改的对吗」）

build 17 虽然重写了设置页，但**没有与 Cay 对齐**，共 9 处差异：

| # | 问题 | Cay 正确做法 |
|---|---|---|
| 1 | 「书签页」行缺蓝色网格图标 | `AppThemeSettingsLabel("书签页网格布局", systemImage: "square.grid.2x2")`，图标用主题强调色 |
| 2 | 「书签页」footer 文案不符 | 「书签页站点和配置的展示方式。」 |
| 3 | 「网格列数」显示「3 列」而非裸数字，且缺图标 | `numberPickerRow` 用 `Text("\(value)")` 裸数字 + `rectangle.split.3x1` 图标 |
| 4 | 「布局」footer 不符 | 杂志→「杂志布局把配置的所有榜单平铺成一屏。」／列表→「列表布局是分类筛选 + 书卡片列表。」 |
| 5 | 「排列方式」footer 不随模式变化 | footer = `ExploreSectionRankingMode.description`（动态） |
| 6 | 「竖排榜单关键词」无条件显示 | 仅当排列方式 == `.keyword` 时显示 |
| 7 | **完全漏掉「循环数量」分组** | 仅当排列方式 == `.alternate` 时显示，含「竖排数量」「横滑数量」两行 |
| 8 | 缓存多出「10 分钟」档 | Cay `ExploreCacheTTLOption` 只有 7 档：不缓存/1小时/6小时/12小时/1天/3天/永久 |
| 9 | 首屏配置 picker 缺搜索/「配置（N）」/取消按钮/半屏 detent | `ExploreLaunchSourcePicker` 全套 |

---

## 二、build 18 的对齐内容

### 2.1 语义模型正交化

build 17 之前 Cay 用**一个** `ExploreLayout` 枚举混装了两件事（旧值：`按标题关键词 / 竖排与横滑循环 / 全部横滑 / 全部竖排 / 杂志布局`），Cay 则是**两个正交维度**：

```swift
// 维度一：书签布局
enum ExploreHomeLayout: String { case list = "list"; case feed = "feed" }
//   list → 分类筛选 + 书卡片网格（ExploreMagazineCell 两列）
//   feed → 所有榜单平铺一屏（ExploreSectionCard，按排列方式决定竖排/横滑）

// 维度二：榜单排列方式（仅 feed 布局生效）
enum ExploreRankingMode: String { case keyword / random / alternate }
```

对应 Cay：
- `ReadingSettings.exploreUsesFeedLayout`（Bool）→ `ExploreHomeLayout`
- `ReadingSettings.exploreSectionRankingMode`（枚举）→ `ExploreRankingMode`

### 2.2 设置页结构（严格按 Cay `ExploreSettingsSheet`）

```
书签设置
├── 书签页
│   ├── [Toggle] 书签页网格布局（square.grid.2x2）
│   └── （开启时）网格列数（rectangle.split.3x1，2...5，裸数字）
│   footer: 书签页站点和配置的展示方式。
├── 布局
│   └── Picker 书签布局（rectangle.3.group）→ 列表(list.bullet) / 杂志(square.grid.2x2)
│   footer: 杂志→杂志布局把配置的所有榜单平铺成一屏。／列表→列表布局是分类筛选 + 书卡片列表。
├── 首屏配置
│   └── Button 首屏配置（arrow.right.circle） + 右侧当前名 + chevron.right
│   footer: 设置后，打开书签时会直接进入该配置。
├── 榜单排列方式（仅杂志布局）
│   └── Picker 排列方式（arrow.up.arrow.down）→ 关键词排列/随机排列/循环顺序
│   footer: 随模式动态变化
├── 竖排榜单关键词（仅 .keyword）
│   ├── 关键词行（number 图标，可左滑删除）
│   ├── 添加关键词输入框（plus.circle）
│   ├── footer: 标题包含任一关键词的榜单用竖排序号样式，其余用横滑封面。左滑可删除。
│   └── 独立分组：恢复默认关键词（arrow.counterclockwise）
├── 循环数量（仅 .alternate）
│   ├── 竖排数量（list.number，1...10）
│   └── 横滑数量（rectangle.split.3x1，1...10）
│   footer: 每个周期先 N 个竖排榜单、再 M 个横滑榜单，如此循环。（动态数值）
├── 榜单展示数量
│   ├── 竖排展示数（list.number，2...10，默认 4）
│   └── 横滑展示数（rectangle.split.3x1，4...20，默认 8）
│   footer: 每个榜单展示的书籍数量。竖排序号榜单与横滑封面榜单可分别设置。
├── 预加载
│   └── 预加载数量（arrow.down.circle，2...10，默认 5）
│   footer: 滚动到某个榜单时，向后多加载几个榜单。数值越大滑动越不易看到加载占位，但同时发起的网络请求也越多。
├── 封面并发
│   └── 封面并发数（arrow.triangle.2.circlepath，2...12，默认 6）
│   footer: 同时下载的封面图片数量上限。数值越低滚动时越不易发热，但封面加载稍慢；分类多的配置建议调低。
└── 书签缓存
    └── Picker 缓存有效期（clock.arrow.circlepath）→ 7 档，默认 3 天
    footer: 缓存期内进出书签直接用本地数据，不重新加载；下拉刷新始终拉取最新。
```

### 2.3 首屏配置选择器（半屏）

对齐 Cay `ExploreLaunchSourcePicker`：
- `.presentationDetents([.medium, .large])` 半屏
- `.searchable(text:, prompt: "搜索配置")`
- Section header「配置（N）」
- 首行「不启用」（当前选中带 checkmark）
- 导航栏 `cancellationAction`「取消」

### 2.4 底层接线（每个开关都接真实功能底座，无假开关）

| 设置项 | 存储键 | 实际接线位置 |
|---|---|---|
| 书签页网格布局 | `cay.explore.homeGrid` | `allSourcesSheet` 网格/列表切换 |
| 网格列数 | `cay.explore.homeGridColumns` | `allSourcesSheet` 的 `LazyVGrid` 列数 |
| 书签布局 | `cay.explore.homeLayout` | `ExploreView.sectionList` 两种渲染分支 |
| 首屏配置 | `cay.explore.launchSource` | `ExploreView.currentSource` 首屏直接进入 |
| 排列方式 | `cay.explore.rankingMode` | `ExploreView.railStyle` 三分支 |
| 竖排榜单关键词 | `cay.explore.rankKeywords` | `railStyle` 的 `.keyword` 分支 |
| 循环数量 | `cay.explore.cycleRank` / `cycleRail` | `railStyle` 的 `.alternate` 分支 |
| 榜单展示数量 | `cay.explore.rankCount` / `railCount` | `ExploreSectionCard` 竖排/横滑条数 |
| 预加载数量 | `cay.explore.prefetch` | `ExploreSectionCard.upcoming` 预加载队列 |
| 封面并发数 | `cay.explore.concurrency` | `ExploreSectionStore.maxConcurrent` |
| 缓存有效期 | `cay.explore.cacheTTL` | `ExploreSectionStore.load` 的缓存命中判定 |

### 2.5 排列方式的三分支实现（对齐 Cay `ExploreFeed.shouldBeRanked`）

| 模式 | Cay | Cay |
|---|---|---|
| `keyword` | `keywords.contains { title.contains($0) }` | 同 |
| `random` | `Bool.random()` | `entry.title.hashValue % 2 == 0`（稳定随机，避免每次滚动跳变） |
| `alternate` | `(index % (ranked+cover)) < ranked` | 同 |

### 2.6 默认值（对齐 Cay `ReadingSettings`）

```
exploreHomeUsesGrid=false      cay.explore.homeGrid=false
exploreHomeGridColumns=3       cay.explore.homeGridColumns=3
exploreUsesFeedLayout=true     cay.explore.homeLayout=feed
exploreFeedRankCount=4         cay.explore.rankCount=4
exploreFeedTrackCount=8        cay.explore.railCount=8
exploreFeedPrefetchCount=5     cay.explore.prefetch=5
exploreCoverMaxConcurrent=6    cay.explore.concurrency=6
exploreAlternateRankedCount=1  cay.explore.cycleRank=1
exploreAlternateCoverCount=1   cay.explore.cycleRail=1
exploreCacheTTLOption=3天      cay.explore.cacheTTL=259200
defaultExploreRankKeywords=[榜,排行,热门,推荐,最热,畅销]
```

---

## 三、build 18 顺带修掉的真 bug

### 3.1 `ExplorePrefs.cacheTTL` 永远回落默认值（缓存功能实际失效）

```swift
// 错误：UserDefaults 取回的是 NSNumber，as? Int 在真机/模拟器上桥接失败
guard let v = UserDefaults.standard.object(forKey: cacheTTLKey) as? Int else {
    return TimeInterval(defaultCacheTTL)   // ← 永远走这里
}
```

改为先判存在再用 `integer(forKey:)` 取值，并处理 `Int.max`（永久档）→ `.greatestFiniteMagnitude`。

### 3.2 `ExploreHomeLayout` rawValue 从中文改为稳定英文 key

build 17 用了中文 rawValue（`"列表"` / `"杂志"`），会导致：
- `UserDefaults` 里存中文值，换版本易失效
- 无法与 Cay 的 `exploreUsesFeedLayout` 语义对齐

改为 `"list"` / `"feed"`，并加 `init?(stored:)` 容错解析兼容旧中文存档；旧 `cay.explore.layout` 键的迁移规则保持「旧『杂志布局』→ 列表，其余 → 杂志」。

### 3.3 `ExploreSettingsLabel` 参数标签

对齐 Cay `AppThemeSettingsLabel` 的 `init(_ title: String, systemImage: String)` 无标签签名（原实现用默认的 `title:` 有标签签名，7 处调用全部编译失败）。

---

## 四、模拟器验证（iPhone 15 / iOS 17.2）

| 场景 | 结果 |
|---|---|
| 书签设置第一屏 | 与录屏一致：蓝色网格图标、footer 文案、网格列数裸数字 + 图标 |
| 开启网格布局 | 条件行「网格列数」出现，值 3 |
| 切「循环顺序」 | 「循环数量」分组出现，footer 动态数值正确 |
| 滚动到底部 | 榜单展示数量 4/8、预加载 5、封面并发 6、缓存 3 天，图标全部一致 |
| 首屏配置 picker | 半屏 detent + 搜索框「搜索配置」+「不启用」首行带勾 +「配置（3）」+「取消」全部到位 |
| 发现页（杂志布局） | 关键词命中「榜单/排行」→ 竖排序号样式，其余横滑，正确 |
| 切「列表」布局 | 分类卡片两列网格，正确 |

---

## 五、新增 E2E 调试开关（仅环境变量触发，生产不生效）

| 变量 | 作用 |
|---|---|
| `CAY_E2E_EXPLORE_SETTINGS_SCROLL` | 书签设置页滚动到指定分组锚点（home/layout/launch/ranking/keyword/alternate/count/prefetch/concurrency/cache） |
| `CAY_E2E_OPEN_LAUNCH_PICKER` | 直接打开「首屏配置」半屏选择器 |
