# 设置页玻璃胶囊层级 + 字号动态化 + 透明度修复（build 19）

> 基线：Cay 官方开源项目 `https://github.com/xekleey/Cay`（main 分支）
> 权威源码：`ReaderSharedViews.swift`（`glassSettingsListStyle` / `glassListMultiRowSection` / `SettingsListMetrics`）、`BackgroundMixerSettingsView.swift`（外观主题 + 透明度滑块）

---

## 一、设置页玻璃胶囊层级（全站）

用户反馈：「人家层级是椭圆形的，说明在椭圆形外，抄都抄不明白」。

### Cay 基线（ReaderSharedViews.swift）

```swift
enum SettingsListMetrics {
    static let rowSpacing: CGFloat = 6
    static let sectionSpacing: CGFloat = 22
    static let cardCornerRadius: CGFloat = 16
    static var cardShape: RoundedRectangle {
        RoundedRectangle(cornerRadius: cardCornerRadius, style: .continuous)
    }
}

func glassSettingsListStyle() -> some View {
    self.scrollContentBackground(.hidden)
        .background { ColorMixedBackground().ignoresSafeArea() }
        .appThemeText(.primary)
        .listRowSpacing(6)
        .listSectionSpacing(22)
}

func glassListMultiRowSection() -> some View {
    settingsGlassRowBackground()
        .listRowSpacing(6)
        .listSectionSpacing(22)
        .listRowSeparator(.hidden)
}
```

**关键机制**：每行用 `listRowBackground(RoundedRectangle(cornerRadius:16, .continuous))` 画独立胶囊 + 隐藏分隔线 + 行距 6 → Section 的 header/footer 自然落到胶囊外面。

### Cay 落地

| 位置 | 改动 |
|---|---|
| `ExploreView.swift` 书签设置页 | `List` 改 `.insetGrouped` + 每个 Section `.exploreGlassSection(theme)`（每行独立圆角胶囊、隐藏线、距 6/22） |
| `CayGroupLayout.swift` 公共组件 | 新增 `CaySettingsMetrics`（radius16/spacing6/22），6 个标准行组件的 `.cayRowLayout()` 改带 theme 重载，每行自带胶囊背景；`CayDetachedCard` 改成 6pt 间距容器 + 淡底色兜底（自定义 Slider 块仍有面）；`CayRowDivider` 变零高度（胶囊之间不再要线） |

效果：主设置页、书签设置页均已达成「每行独立胶囊 + 说明在胶囊外 + 无分隔线」。

---

## 二、字号动态化（Cay 对齐）

Cay 不是「写死某个 pt」，而是：
- 根视图 `.font(themeManager.defaultFont)`：有自定义字体 → `.custom(family, size:17)`；否则 nil（跟随系统 Dynamic Type）
- 文字颜色走三档 `appThemeText(.primary/.secondary/.tertiary)`
- 正文/副标题用系统语义字号（`.body` / `.footnote` / `.subheadline` / `.caption`），随系统字号设置缩放

### Cay 落地

| 位置 | 改动 |
|---|---|
| `AppTheme.swift` | 新增 `uiFont(customFontName:)`，对齐 `AppThemeManager.defaultFont` |
| `CayApp.swift` | 根视图 `.font(theme.uiFont(customFontName: state.settings.fontName))` |
| `CayGroupLayout.swift` | 公共行组件硬编码 pt 改语义字号：标题 16→`.body`、副标题 13→`.footnote`、值 15→`.subheadline`、分组头 17→`.headline`、徽标 12→`.caption` |

**阅读器字号完全没动**：`ReaderSettings.fontSize` 默认 20pt（范围 10–36，面板步长限制 13–34）、标题 `titleScale=1.18`，都是独立的正文排版参数。

### 「我的」页字号现状（查询结论）

页标题 17pt、分组头 17pt bold、行标题 16pt、行副标题 13pt、行值 15pt、徽标 12pt、统计数字 20pt bold——现已改为对应语义字号，跟随系统 Dynamic Type。

---

## 三、外观主题透明度滑块失效修复

用户反馈：「点进去点编辑后选了一张图片，再点透明度滑块就没反应」。

### 根因

`ThemeGalleryView` 里 6 处 `SettingsCard(theme: preview, opacityOverride: bgOpacity)`——**滑块的值同时控制承载它的卡片自身透明度**。拖动时 `bgOpacity` 变 → `preview` 重建 → 整张卡片重建 → 滑块手势被打断，表现为「没反应」。圆角滑块无此问题（改 `cornerRadius` 不影响卡片 opacity）。

### Cay 正确做法（BackgroundMixerSettingsView.swift）

```swift
Slider(value: Binding(
    get: { bg.backgroundImageOpacity },
    set: { val in updateBackgroundLocal { $0.backgroundImageOpacity = val } }
), in: 0.1...1.0, step: 0.05) { editing in
    if !editing { applyEdit() }   // 只在拖动结束时提交，拖动中不重建
}
```

### Cay 落地

- 6 处 `opacityOverride: bgOpacity` → `opacityOverride: 1`（卡片面不再随滑块重建）
- 背景图透明度滑块改 `Binding(get:set:)`，范围 `0.1...1.0`、step `0.05`（对齐 Cay）
- 透明度预览由卡片内 `liveSample` 承担

---

## 四、外观主题背景图支持相册 / 文件导入（Cay 对齐）

用户问：「背景图加了可从相册或者文件导入没有」——此前**没有**，只有内置图片横向列表。Cay 的 `ImageImportSourceMenu` 支持相册 + 文件两路导入，Cay 缺。

### Cay 落地（ThemeGalleryView.swift）

- 新增 `@State bgPhotoItem: PhotosPickerItem?` / `showBgFilePicker` / `bgImportMessage`
- 背景图片卡片顶部加两路按钮：「从相册选择」（PhotosPicker）＋「从文件选择」（cayFilePicker types `[.image]`）
- 导入后走 `AppThemeManager.processBackgroundImage` 等价的缩图（最大边 2000px + JPEG 0.85）→ `ThemeAssetStore.save` 落盘 → `draft.backgroundImage = name`
- 阅读器背景图（CayReaderSettingsView / ReaderSettingsPanel）此前已有 PhotosPicker，未动

### 注

Cay 外观主题是「主页设置列表 → 颜色与字体 / 页面背景 / 界面效果 / 卡片背景 / 书架 等多个二级页」；Cay 是「主题轮播 + 单页编辑弹窗」。按用户确认，本版**只做玻璃胶囊 + bug 修复 + 导入能力**，不重排整模块层级。

---

## 五、签名列表多条记录的结论（非包问题）

用户反馈自签安装后出现多条相同 Cay。

查证：`ipa/Cay-2.3-18.ipa` 内只有 29 个文件（主程序 + 资源 + `_CodeSignature`），**无 `__MACOSX`、无 embedded.mobileprovision、无旧签名、bundle id 固定 `io.github.qimooo.cay`**。截图里 4 条签名时间是 04:53 / 01:51 / 22:34 / 18:42，正好对应历次构建时间——是签名工具每次签名生成一条新记录，不是包里遗留。清理需在签名工具侧删除旧签名记录。
