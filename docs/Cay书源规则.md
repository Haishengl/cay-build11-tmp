# Cay 书源规则（Cay Source v1）

> 本文对应 Cay 1.3 (build 6)。所有语法都来自 `Sources/Core/RuleEngine.swift`、`Template.swift`、`SourceRunner.swift`、`Models.swift` 的实际实现，写文档时逐条核对过，不是推测。

---

## 架构说明（当前版本）

Cay 2.x 的工程结构：

- **底座 UI = Cay 完整源码**（`Cay/ReadMain/Views`）：原生 iOS 26 玻璃 dock（`TabView(.sidebarAdaptable)` + `.tabBarMinimizeBehavior(.onScrollDown)`）、漫画阅读器、音频播放器、背景混音器、九宫格背景编辑器等交互全部保留。
- **规则引擎 = Cay 自研纯 Swift 引擎**（`Cay/ReadMain/Core/CayEngine`）：`RuleEngine` / `SourceRunner` / `JSRuntime` / `CayModels`，**不含任何 JVM**。
- **书源模型 = Cay 格式**：`cay: 1` / `name` / `baseUrl` / `search` / `detail` / `toc` / `explore` / `content` / `mediaType`，与 `.cay` 文件一一对应。
- **命名规范 = cay 短名**：JS 桥一律 `cay.get` / `cay.md5` / `cay.cookie.*` / `cay.json.*`；不存在 `cay.http.get` / `cay.crypto.md5` / `cay.cookies.*` 这类长名。
- **五套规则体系**（互不通用，各有文件头魔数）：书源 `.cay`（`CAYENC1`）、朗读 `.cav`（`CAYTTS1`）、自动高亮 `.cau`（`highlight-rules/1`）、目录规范化（`chapter-rules/1`）、替换净化（`replace-rules/1`）。

---

## 0. 一句话区别

**Cay 书源 ≠ Cay 书源。两者不能直接互导。**

| | Cay（阅读） | Cay |
|---|---|---|
| 顶层字段 | `bookSourceName` / `bookSourceUrl` / `ruleSearch` … | `name` / `baseUrl` / `search` … |
| 规则容器 | 一个 `ruleSearch` 对象里塞 bookList / name / author | `search.list` + `search.fields` 拆开 |
| 选择器 | CSS + **XPath** + JSONPath + 正则 | CSS + **XPath** + JSONPath + 正则 |
| 正则替换 | 内嵌在同一字符串 `##正则##替换###` | 独立 `replace: [[模式, 替换]]` |
| 复杂逻辑 | `@js:` 可与 CSS 混排、任意位置 | `@js:` 必须是整个规则的**开头**，或者用 `call`/`parse` 直接调函数 |
| 宿主能力 | Java 类（`java.ajax`、`source.*`、`book.*`） | JS 沙箱 + `cay.*` 白名单，无 Java 反射 |
| 正文分页 | `nextContentUrl` 拼接下一页 | 无此字段，正文只取一次 |
| 网页登录 | WebView 手动登录 | **支持**：`cay.webview.open` 打开登录页，等登录完成返回 `{url, cookies, html}` 并同步 Cookie（含最终页面 DOM，见 6.2） |

结论：**Cay 源要迁移，得按下面第 8 节的对照表逐字段改写，不能只改字段名。**

---

## 1. 文件与导入

- 扩展名 `.cay`（UTType 为 `io.github.qimooo.cay.source`，本质是 JSON），也接受 `.json`。
- 根节点可以是：**数组** `[ {...}, {...} ]`、**单个对象** `{...}`、或包一层 `{"sources": [...]}`（也认 `bookSources` / `book_sources` / `data` / `items` / `list` / `sourceList`）。
- 允许 UTF-8 BOM。
- Cay **不预置任何书源模板**。新装 App 书源列表是空的，必须自己导入。
- **只收 Cay Source v1**。导入时会做最小校验，任何一条不通过整份文件都会被拒：
  1. 不能带 `bookSourceName` / `bookSourceUrl` / `searchUrl` / `exploreUrl` / `ruleSearch` / `ruleToc` / `ruleContent` / `jsLib` 等其它阅读器的旧字段——命中即判定为「别的 App 的书源」，直接拒绝；
  2. `cay` 若写了必须是 `1`；
  3. `name` 不能为空、不能是「未命名书源」；
  4. `search` / `explore` / `detail` / `toc` / `content` 至少有一个，空壳书源会被拒；
  5. 除全 `call` 脚本化书源外，`baseUrl` 必填。
- 换句话说：Cay 的 JSON 不能直接导入，必须按第 8 节的对照表改写。

---

## 2. 顶层结构

```jsonc
[
  {
    "cay": 1,                      // 格式版本，固定 1
    "id": "example",               // 唯一标识，必填，建议反向域名式
    "name": "示例书源",             // 书架/搜索里显示的名字
    "baseUrl": "https://a.com",    // 所有相对路径的基准，必填
    "group": "本地解析",            // 分组
    "version": "1.0.0",
    "author": "你的名字",
    "comment": "备注，会在详情里显示",
    "icon": "https://a.com/i.png",
    "enabled": true,
    "mediaType": "comic",          // 媒体类型：text / video / comic / audio（等价 Cay bookSourceType 0/1/2/3）
    "headers": { "User-Agent": "Mozilla/5.0 ..." },  // 全源默认请求头，可被操作级覆盖
    "timeout": 12,                 // 秒
    "error": "@css:.error@text",   // 全源错误识别规则，命中非空即报错
    "script": "function sign(t){return cay.md5(t)}",  // 书源级 JS，初始化时执行一次

    "search":  { ... },            // 搜索：Operation
    "detail":  { ... },            // 详情：Operation（可省略）
    "toc":     { ... },            // 目录：Operation（必填）
    "explore": [ { ... } ],        // 发现分类：数组
    "content": { ... },            // 正文：ContentOperation（必填）
    "login":   { ... },            // 登录表单
    "options": [ ... ],            // 用户可配置项
    "comments": { ... }            // 段评 6 项（已接入引擎与阅读器段评页）
  }
]
```

必填只有三样：`id`、`name`、`baseUrl`；功能上 `search` 或 `explore` 至少有一个，`toc` 与 `content` 必有（缺了会抛「书源未定义 toc 操作」）。

### 2.1 媒体类型（漫画 / 视频 / 音频）

书源可用 `mediaType` 声明书籍类型，cay 按类型路由到对应阅读器：

| `mediaType` | Cay `bookSourceType` | 阅读器 |
|---|---|---|
| `text` | 0 | 文本阅读器（默认） |
| `video` | 1 | 视频播放器（AVPlayer） |
| `comic` | 2 | 漫画阅读器（分页 / 条漫 / 双页） |
| `audio` | 3 | 音频播放器（倍速 / 定时） |

- 兼容 Cay 数字字段：cay 书源里写 `"bookSourceType": 2` 等价于 `"mediaType": "comic"`，二者同时存在时以 `mediaType` 为准。
- 书籍搜索/详情结果里也可返回 `mediaType` 或 `bookSourceType` 覆盖书源默认值。
- 漫画的图片从 `content` 正文规则提取：段落的 `image` 字段或正文中以 `http` 开头的行都会被当作漫画页，按目录顺序加载。
- 视频 / 音频的播放地址从 `content` 正文里提取第一个以 `http` 开头的字符串。

---

## 3. Rule 的五种写法

Rule 可以是一个**字符串**，也可以是一个**对象**。

```jsonc
"name": "@css:.book-title@text"                                  // 字符串
"name": { "rule": "@css:.book-title@text", "replace": [["\\s+",""]] }  // 对象
```

对象形式支持的后处理键：

| 键 | 作用 |
|---|---|
| `rule` | 基础规则字符串 |
| `replace` | 正则替换，`[["模式","替换"]]`，也接受单组 `["模式","替换"]` |
| `join` | 结果变成数组时，用该字符串拼接 |
| `js` | 对结果再做一次 JS 表达式（入参 `value` / `ctx` / `cay`） |
| `prefix` / `suffix` | 结果前后拼接固定文字 |

**执行顺序固定为**：`rule` → `replace` → `join` → `js` → `prefix`/`suffix`。

### 3.1 前缀语法

| 前缀 | 含义 | 例子 |
|---|---|---|
| `@css:` | CSS 选择器 | `@css:.list li@text` |
| `@json:` | JSONPath | `@json:$.data.list[*]` |
| `$` | 同上（省略 `@json:`） | `$.data.list[*]` |
| `@regex:` | 正则，取第 1 个捕获组；有多个匹配返回数组 | `@regex:<title>(.*?)</title>` |
| `@js:` | JS 表达式，入参 `value, ctx, cay` | `@js:value.replace('连载','')` |
| `{{ ... }}` | 模板字符串 | `{{baseUrl}}/search?q={{key\|url}}&p={{page}}` |
| 其它 | 当作**字面量**原样返回（不会去解析 HTML） | `"玄幻"` |

`@js:` 的求值方式：代码里出现 `return` 就当函数体执行，否则自动包成 `return ( 代码 )`。所以下面两种等价：

```
@js:value.trim()
@js:return value.trim()
```

### 3.2 `||` 与 `&&` 组合

- `A || B`：A 结果为空就往后退，用 B（"非空回退"，最适合多选择器兼容）。
- `A && B`：两个结果合并成一个数组（多字段拼列表用）。

```
@css:.price@text || @css:.cost@text || "0"
```

分隔符解析会跳过 `{{}}`、引号和括号内部；此外**以 `@js:` 开头的规则整条按脚本执行，不参与 `||` / `&&` 切分**——所以下面这种写法是安全的，`||` 就是 JS 的「或」：

```
@js:
const name = meta.title || meta.name || "";
return name;
```

但链式规则里的 JS 仍会被切开（`@css:.a@text || @js: x || y` 会切成三段），所以 **JS 里带 `||` / `&&` 时，把整条规则写成 `@js:` 开头**，别在链尾拼 JS。

### 3.3 CSS 取值后缀

`@css:` 内最后一个 `@` 之后是取值方法：

| 方法 | 结果 |
|---|---|
| `@text`（默认） | 元素全文 |
| `@ownText` | 只取直接文本节点 |
| `@html` | 内部 HTML |
| `@outerHtml` | 含自身的 HTML |
| `@textNodes` | 所有文本子节点拼接 |
| `@href` / `@src` / `@任意属性` | 属性值；`href`/`src` 会自动补成绝对地址 |

> 注意：选择器里不能出现 `@`（比如属性选择器 `a[href$="@x"]`），因为实现是「取最后一个 @ 切分」。真要匹配带 @ 的属性，改用 `@js:` 或 `@regex:`。

---

## 4. 模板变量与过滤器

`{{ }}` 里可用：

| 变量 | 说明 |
|---|---|
| `{{baseUrl}}` | 书源 baseUrl |
| `{{source.id}}` / `{{source.name}}` | 书源信息 |
| `{{key}}` | 搜索关键词（原样，未编码） |
| `{{page}}` | 页码，**从 1 开始** |
| `{{pageIndex}}` | 页码，**从 0 开始**（= `page - 1`，发现与搜索模式一致） |
| `{{entry.xxx}}` | 发现分类的 `vars` |
| `{{book.id}}` `{{book.name}}` `{{book.url}}` `{{book.author}}` … | 当前书籍字段 |
| `{{book.vars.xxx}}` | 搜索/详情阶段塞进 vars 的自定义字段 |
| `{{chapter.id}}` `{{chapter.title}}` `{{chapter.url}}` | 当前章节 |
| `{{chapter.vars.xxx}}` | 目录阶段塞进章节 vars 的字段 |
| `{{login.xxx}}` | 登录后保存的值 |
| `{{options.xxx}}` | 用户在「书源设置」里填的值 |
| `{{store.xxx}}` | `cay.store` 持久化变量 |
| `{{cursor}}` | 协议预留，当前恒为空 |

过滤器用 `|` 串联：

| 过滤器 | 作用 |
|---|---|
| `\|url` | URL 编码（UTF-8 百分号编码，等同 JS `encodeURIComponent`） |
| `\|json` | 加 JSON 双引号并转义（拼 JSON body 用） |
| `\|trim` | 去首尾空白 |
| `\|lower` / `\|upper` | 大小写 |
| `\|base64` | Base64 编码 |
| `\|default:值` | 空值时用默认值 |
| `\|mul:20` / `\|add:1` | 数字乘/加 |

```
"request": "{{baseUrl}}/api/search?q={{key|url}}&offset={{pageIndex|mul:20}}"
```

模板内部还能塞 `$` JSONPath 和 `@css:`，用于取当前节点：

```
"intro": "{{$.data.summary}}"
```

> 只有包含 `{{` 和 `}}` 的规则才走模板；否则原样当字符返回。

---

## 5. 五个操作

### 5.1 Operation（search / detail / toc / explore 通用）

```jsonc
{
  "call": "parseSearch",                  // ① 调 JS 函数，优先级最高
  "request": "/search?q={{key}}",         // ② 或者发请求（字符串 = GET 该 URL）
  "parse": "parseSearchJSON",             // ③ 拿到响应后调 JS 函数解析
  "list": "@css:.book-item",              // ④ 或者用 CSS/JSONPath 框出列表
  "fields": { "name": "@css:.title@text" },
  "meta": "...",                          // 协议预留，当前版本不参与执行
  "error": "@css:.no-result@text"         // 命中非空 → 抛错
}
```

执行优先级：`call` > `request` + (`parse` 或 `list`/`fields`)。

**request 完整写法**：

```jsonc
"request": {
  "url": "{{baseUrl}}/api/search",
  "method": "POST",
  "headers": { "Content-Type": "application/json", "Referer": "{{baseUrl}}/" },
  "body": "{\"kw\":{{key|json}},\"page\":{{page}}}",
  "charset": "gbk"          // 省略则按响应头猜，再不行 UTF-8
}
```

`url` / `body` / `headers` 里都可以用 `{{}}` 模板。相对 URL 会按 `baseUrl` 补全。

**list 的三种形态**：

1. `@css:` → 每个匹配元素保留 `outerHtml` 作为独立节点，`fields` 在该节点**内部**再选（要写相对选择器）。
2. JSONPath（如 `$.data.list[*]`）→ 数组每项作为节点，`fields` 里用 `$.字段名`。
3. **省略 list** → 整个响应当一条：若给了 `fields` 就直接对整页取值（详情页常用）；若是 JSON 数组则直接展开成多条。

**fields 的键名**（映射到程序的模型，其余键会进 `vars`）：

- 书籍：`id`（缺省时用 `url` 顶）、`name`、`author`、`cover`、`intro`、`kind`、`wordCount`、`lastChapter`、`status`、`url`、`vars`
- 章节：`id`（缺省时用 `url` 顶）、`title`、`isVolume`、`isVip`、`info`、`vars`

> 关键约定：**`id` 必须稳定唯一**。它是书架排序与阅读进度的主键。用详情页 URL 当 id 最稳。
> `name` 与 `id` 任一为空，这条结果会被丢弃（`toc` 里是 `title` + `id`）。

### 5.2 发现 explore

`explore` 是数组，每一项直接内联 Operation 字段：

```jsonc
"explore": [
  {
    "title": "玄幻",
    "group": "类型",
    "vars": { "cat": "xuanhuan" },
    "request": "{{baseUrl}}/api/list?cat={{entry.cat}}&page={{page}}",
    "list": "@css:.item",
    "fields": { "name": "@css:h3@text", "author": "@css:.author@text", "url": "@css:a@href" }
  }
]
```

`vars` 通过 `{{entry.xxx}}` 读取，同套规则可以复用到多个分类，不用复制粘贴。

**发现分类从哪来**：Cay 的发现分类就是 `explore[]` 条目本身——`title` 是分类名、`group` 是分组、`request` 是该分类的请求地址、`vars` 是该分类的参数。App 直接读书源模型得到分类列表，不需要运行时去解析网页。所以：

- `explore[]` 为空 → 该书源不出现在发现页（书源管理页的「启用发现」开关只控制是否允许出现）。
- `explore[]` 存在但每项 `request` 为空 → 同样不显示（没有可执行的请求地址）。
- `explore[]` 存在、`request` 非空，且该条目具备 `list` / `parse` / `call` / `fields` 任一 → 正常显示。

### 5.3 正文 ContentOperation

```jsonc
"content": {
  "request": "{{chapter.url}}",         // 或 {{book.url}}{{chapter.id}}
  "text": "@css:#content@html",         // 也可以 call/parse
  "format": "html",                     // "text"（默认）或 "html"
  "paragraphBase": 1,                   // 段落起始序号
  "skipEmpty": true,                    // 丢空段（默认 true）
  "replace": [["\\(本章完\\)",""], ["&nbsp;"," "]],
  "title": "@css:h1@text",              // 可选，覆盖章节标题
  "authorNote": "@css:.author-note@text" // 可选，作者说
}
```

- `format: "html"`：按 `p` / `div` / `br` 等块级节点自动分段，`<img>` 会转成图片段落。
- `format: "text"`（默认）：按换行分段。
- 也可以让脚本返回对象：`{ "title": ..., "authorNote": ..., "text": ... }` 或 `{ "paragraphs": [ "段1", {"image":"https://..."} ] }`。
- Cay 会**自动跳过与章节标题完全相同的首段**（很多站会把标题再输出一遍）。

`format`、`paragraphBase`、`skipEmpty`、`replace` 对正文与 `parse` 返回的 HTML 都生效。

### 5.4 登录与可配置项

```jsonc
"login": {
  "fields": [
    { "key": "account", "label": "账号", "type": "text", "placeholder": "手机号/邮箱" },
    { "key": "password", "label": "密码", "type": "password" }
  ],
  "actions": [ { "label": "登录", "call": "doLogin" } ],   // 调书源 script 里的函数
  "check": "@json:$.isLogin"                              // 判断是否已登录
},
"options": [
  { "key": "site", "label": "站点线路", "type": "select",
    "default": "https://a.com",
    "choices": [ { "label": "主站", "value": "https://a.com" },
                 { "label": "镜像", "value": "https://b.com" } ] }
]
```

登录值在 JS 里用 `cay.login.xxx` 读、模板里用 `{{login.xxx}}`；可配置项同理 `cay.options.xxx` / `{{options.xxx}}`。

**何时算「这个书源有登录」**（决定书源菜单里是否出现「登录」入口）：

| 判定项 | 说明 |
|---|---|
| `login.fields` 非空 | 表单登录：动态渲染输入行 |
| `login.actions` 非空 | 动作登录：调 `script` 里的函数（可 `await cay.webview.open`） |
| `login.check` 非空 | 只声明校验规则也算有登录能力 |
| `loginUrl` 非空 | 网页登录（兼容入口，等价 `login.actions` 调 `cay.webview.open`） |
| `loginUi` 非空 | 动态表单（兼容入口） |

三者任一满足即视为具备登录能力，App 会显示「登录」入口。登录表单支持字段级 `action`（输入防抖回调）与 `longClick`（长按动作），均为 Cay 命名。

---

## 6. JS 能力（`cay.*`）

### 命名空间规范（`cay.*`）

所有暴露给书源 JS 的方法一律收在 `cay.*` 命名空间下，**不提供** `java.*`、`org.*`、`Packages.*` 等其它调用名，也**不接受裸调用名**。宿主桥接内部调用名同样以 `cay.` 开头，传入非 `cay.` 前缀的名字会直接抛错。

**命名规则：只把 `java.` 换成 `cay.`，后面的函数名、参数顺序、返回值语义都不改。** 完整 72 个函数签名与实现边界见《Cay-JS-API-协议清单.md》。

顶层 `script` 会在书源初始化时执行一次，里面定义的函数可以被 `call` / `parse` / `login.actions[].call` 直接按名字调用。

高频 API 分组：

| 分组 | API |
|---|---|
| 网络 | `cay.get/post/head/put`、`cay.ajax/ajaxAll/ajaxTestAll/connect` |
| 页面解析 | `cay.getString/getStringList/getElement/getElements/setContent` |
| WebView | `cay.webView/webViewGetOverrideUrl/showBrowser/startBrowser/startBrowserAwait` |
| 编码摘要 | `cay.base64Encode/base64Decode/base64DecodeToByteArray/strToBytes/bytesToStr/hexEncodeToString/hexDecodeToString/hexDecodeToByteArray/md5Encode/md5Encode16/digestHex/digestBase64Str/HMacHex/HMacBase64` |
| 加密对象 | `cay.createSymmetricCrypto/createAsymmetricCrypto/createSign` |
| 文件缓存 | `cay.cacheFile/importScript/downloadFile/getStringContent/getByteArrayContent/unArchiveFile/unzipFile` |
| UI/控制 | `cay.toast/longToast/log/logType/copyText/open/openUrl/openVideoPlayer/showPhoto/getVerificationCode/refreshXxx` |
| TTS | `cay.clearTtsCache/getResponse/initUrl/setResponseBase64/getHeaderMap/webSocket` |

`cay.log(...)` / `console.log(...)` 参数不限，对象自动 JSON 化；同时写进「运行日志」和「配置测试 → 调试日志」。`console.warn/error/debug` 带级别。详见 7.1。

`parse` 函数签名约定：宿主把响应包成对象传进去，可直接用 `res.body` / `res.status`。返回数组即多条，返回对象即单条。

## 6.2 网页登录：`cay.showBrowser()` / `cay.startBrowserAwait()`

用来做「站点必须走浏览器才能登录」的场景：打开登录页 → 用户手动登录 → 同步 Cookie → 继续用 HTTP 请求。

```js
// 非阻塞：打开浏览器后立刻返回
cay.showBrowser('https://a.com/login', null, null, null);

// 阻塞：等用户操作完，拿最终页面源码
var res = cay.startBrowserAwait('https://a.com/login', '登录', false, null);
var html = res.body();
```

| API | 签名 | 返回 |
|---|---|---|
| `cay.showBrowser` | `(url, html, preloadJs, config)` | 无（fire-and-forget） |
| `cay.startBrowserAwait` | `(url, title, refetchAfterSuccess, html)` | `{body, code, url}` 包装对象，用 `body()` 取源码 |
| `cay.webView` | `(html, url, js, cacheFirst)` | `String`，后台 WKWebView 取内容 |
| `cay.webViewGetOverrideUrl` | `(html, url, js, regex, cacheFirst, delayTime)` | `String`，跳转后的 URL |

- 浏览器结果里的 Cookie 会写入共享 Cookie 罐，后续 HTTP 请求自动带上。
- 无 UI 宿主（命令行校验 / 后台任务）时 `startBrowserAwait` 返回空 body，不报错。
- ⚠️ 这些是同步阻塞调用，**不能写在 `@js:` 规则里**，只能写在书源顶层 `script` 的函数中，再通过 `login.actions[].call` / `call` / `parse` 调用。

---

## 7. 调试（不必猜规则）

「我的 → 书源 → 选中 → 配置测试」四步走：**搜索 / 书籍详情 / 目录列表 / 正文内容**。

- 右上 `⋯` → **响应源码**：看最近一次真实响应体（抓规则时靠它）。
- `⋯` → **规则追踪**：总步骤 / 总耗时 / 请求次数 + 时间线，看哪一步空转。
- `⋯` → **运行日志**：完整日志，含 `list 命中 N 个节点`、`字段 xxx 在 3/20 个节点上取值为空` 这类定位信息。
- 结果列表里点某一本，会从这本继续跑详情 → 目录 → 正文，不用重新搜。
- **打印**：见下面的 7.1，`cay.log()` 在任何 JS 里都能用。
- **命令行验证**：同一套规则引擎也打成了独立工具 `caycheck`（见 `tools/caycheck`）。`caycheck run 书源.cay --key 关键词` 会真的发请求、跑完搜索/详情/目录/正文四段，逐段给 OK/FAIL 和失败原因，退出码 0/1 可直接接 CI。写完书源先过它，再丢进 App。

### 7.1 `cay.log()` 打印中间结果

写规则最怕「取不到值又不知道为什么」。`cay.log()` 就是为此准备的：**只要在 JS 里，任何位置都能调用**，参数个数不限。

```js
const regex = /"([^"]+)"\s*,\s*"([^"]+)"/;
const match = html.match(regex);
cay.log('match =', match);          // 先看正则到底匹配上没有
if (match) {
  const first  = match[1].replace(/\\/g, '');
  const second = match[2];
  const r = d(first, second);
  cay.log('拼出来的结果 =', r);      // 再看加工后的值
  return r;
}
cay.log('没匹配到，返回空');         // 分支里也要留痕
return '';
```

**能写在哪**

| 位置 | 写法 | 什么时候执行 |
|---|---|---|
| 源级 `script` 的顶层 | `cay.log('初始化')` | 书源加载时执行一次 |
| 源级 `script` 里定义的函数 | 函数体内任意位置 | 被 `call` / `parse` / 字段 `js` 调用时 |
| 字段规则对象的 `js` | `{"rule":"@css:.author@text","js":"cay.log(value); return value;"}` | 取完 CSS 后立刻 |
| 规则字符串 `@js:` | `"@css:.title@text@js:..."` ❌ 不支持拼接，必须写成 `"@js:..."` 或对象的 `js` | 同上 |

**输出长什么样**

- 多个参数用空格拼成一行：`cay.log('a =', 1, {x:2})` → `a = 1 {"x":2}`
- 对象/数组自动 `JSON.stringify`；`Error` 打印成 `Name: message`；`null` 就是 `null`
- 打印值一律用 `console.log` 同款格式化，`console.warn/error/debug` 也能用，级别会带到日志里

**落到哪两个地方**

1. **书源调试 → 调试日志**：实时逐条插入，和「搜索 / 详情 / 目录 / 正文」四步链路按时间混排（`{}` 图标那几行）。
2. **运行日志 / `cay.log` 文件**：带 `[script]` 标签长期留存，退出 App 后仍能翻。

所以平时正常读书时随手加的 `cay.log` 也不会白写——`我的 → 书源 → 运行日志` 里能看到，命令行 `caycheck run` 也会把它们原样打出来（`规则日志（最后 N 条）` 那一段）。

> 一句话：**先在 JS 里 `cay.log()` 把值打出来，再决定 `return` 什么**。比来回改选择器猜快得多。

### 7.2 分步轨迹：哪一段 JS 断了、断在第几行

调试页跑一遍，每段 JS 都会自动留三行痕迹，**不用你手写 `cay.log`**：

```
[js] ▸#1 4 行 · const meta = {};              ← 开始执行这一段，共 4 行
[js] ✘#1 第 3/4 行：undefined is not an object (evaluating 'meta.foo.bar') ｜ 源码：const bad = meta.foo.bar;
[js] ▸#2 2 行 · return "";                     ← 另一段
[js] ✔#2 → 空字符串 ""                          ← 跑完了，但什么都没返回
```

三行分别对应三件事：

| 痕迹 | 含义 | 该看什么 |
|---|---|---|
| `▸#n 行数 · 首行` | 这段 JS 开始执行 | 行数对不对，是不是你以为的那一段 |
| `✔#n → 结果` | 执行完了 | 结果是 `空字符串` / `空（null）` / `空数组` 就是「跑了但没取到」 |
| `✘#n 第 k/n 行：错误 ｜ 源码` | 抛异常中断 | 直接照 `k` 行去改，源码就在后面 |

**判断「断在哪」只用看序号顺序**：`▸#5` 出现后如果没有对应的 `✔#5` 或 `✘#5`，就是卡在第 5 段（超时、死循环、或者根本没返回）。

行号是**用户视角**的（`@js:` 之后的第一行记为第 1 行），和你在书源文件里数的一致，可以直接跳过去改。

**字段级也会亮**，每条规则取到什么都会写一行：

```
[rule] ▸ 搜索·list ← @css:.book ⇒ 12 个节点
[rule] ▸ 搜索·name ← @css:a.title@text ⇒ "长安十二时辰"（6 字）
[rule] ▸ 搜索·cover ← @css:img@src ⇒ 空（null / undefined）
[rule] ✘ 详情·intro ← @js: const meta = {}; … ⇒ 第 3/4 行：…
```

- `⇒ 空（null / undefined）`：规则没匹配到，看选择器 / JSON 路径
- `⇒ 空字符串 ""`：匹配到了但值是空的，或者 JS 走了 `return ''` 那条分支
- **整条规则连一行 `▸` 都没有**：说明它压根没被执行——通常是前一条 `||` 已经返回了非空值，或者 `list` 一个节点都没命中

命令行同款：`caycheck run 书源.cay --key 关键词 --trace`（`-t`）。

> **一个老坑，已修**：以前 `@js:` 后面的整段脚本会被 `||` / `&&` 当成「规则回退」切开，写 `const x = a || b;` 会被拆成两半，前半段语法错误、后半段当纯文本返回——表现就是「这段 JS 没生效」。现在**以 `@js:` 开头的规则整条都是脚本，不做切分**；要在多条规则之间回退，请把 `@js:` 放在链尾或改用 `?:`。


---

## 8. Cay → Cay 迁移对照

### 8.1 字段映射

| Cay | Cay |
|---|---|
| `bookSourceName` | `name` |
| `bookSourceUrl` | `baseUrl` |
| `bookSourceGroup` | `group` |
| `bookSourceComment` | `comment` |
| `bookSourceType` | `mediaType`（数字映射：0=text / 1=video / 2=comic / 3=audio；也可直接写字符串 `mediaType: "comic"`） |
| `enabled` | `enabled` |
| `header` | `headers` |
| `searchUrl` | `search.request` |
| `ruleSearch.bookList` | `search.list` |
| `ruleSearch.name` | `search.fields.name` |
| `ruleSearch.author` | `search.fields.author` |
| `ruleSearch.bookUrl` | `search.fields.url`（或 `id`） |
| `ruleSearch.coverUrl` | `search.fields.cover` |
| `ruleSearch.intro` | `search.fields.intro` |
| `ruleSearch.kind` | `search.fields.kind` |
| `ruleSearch.lastChapter` | `search.fields.lastChapter` |
| `ruleSearch.wordCount` | `search.fields.wordCount` |
| `ruleBookInfo.name/author/…` | `detail.fields.同名`（无 list） |
| `ruleToc.chapterList` | `toc.list` |
| `ruleToc.chapterName` | `toc.fields.title` |
| `ruleToc.chapterUrl` | `toc.fields.id`（或 `url`） |
| `ruleContent.content` | `content.text` |
| `ruleContent.nextContentUrl` | **无对应字段**，正文只取一页 |
| `ruleExplore` | `explore[]`（每项一个分类，带 `vars`） |
| `loginUrl` / `loginUi` | `login` + 书源 `script` |

### 8.2 规则写法差异

**① 正则替换**

```
Cay： @css:.title@text##\\s+##  ##
Cay   ： "@css:.title@text"  配  "replace": [["\\s+", ""]]
```

**② XPath 已支持**

```
Cay： //div[@id='list']/li/a
Cay   ： //div[@id='list']/li/a     （直接照抄，无需改写）
```
`@xpath:` 前缀、`/` 与 `//` 开头自动识别（大小写不敏感）。支持常用轴与谓词：
`child` / `descendant-or-self` / `attribute` / `self` / `parent`，
`[n]` / `[last()]` / `[@attr]` / `[@attr='v']` / `[contains(@attr,'v')]` / `text()`。
列表规则以 `//` 开头时自动走 XPath 列表节点提取。

**③ 混排 JS 不支持**

```
Cay： @css:.price@text@js:result.replace('元','')
Cay   ： { "rule": "@css:.price@text", "js": "value.replace('元','')" }
```
Cay 里 `@js:` 必须是规则开头；要「CSS 取完再跑 JS」，用对象形式的 `js` 键。

**④ 内联模板函数不支持**

```
旧写法： {{java.encodeURI(key)}} / {{java.ajax(url)}}
Cay   ： {{key|url}} / 用 call / parse 调顶层 script 里的 async 函数（**@js: 里不能 await**）
```

**⑤ 正文多页**

Cay 的 `nextContentUrl` 在 Cay 没有实现。遇到分页正文的站，只能：
- 优先找「全本单页」接口；
- 或在 `parse` 里自己循环 `cay.get` 拼完再返回字符串。

**⑥ 发现分类**

Cay 用 `ruleExplore.url` + `@js` 拼；Cay 用 `explore[]` 每项独立 `vars`，模板用 `{{entry.cat}}`。

**⑦ 变量存储**

```
Cay： @put:{k:"v"} / @get:{k} / source.putVariable()
Cay   ： cay.store.set("k","v") / cay.store.get("k")，模板用 {{store.k}}
```

**⑧ 登录**

Cay 会拉 WebView 让用户手动登录、抓 Cookie。Cay 用 `cay.webview.open` 做同一件事（见 6.2）：
- 打开 **WKWebView 登录宿主**（`CayWebViewLoginHost`，独立 `UIWindow`）→ 用户手动登录 → 满足 `until.cookie.names` 或用户点「完成」→ 返回 `{url, cookies, html}`；
- 等待条件由前台**定时轮询检测**（`Timer` 每 0.5s 检查 Cookie，iOS 16/17 行为一致），超时 180s；
- Cookie 自动写进**共享 Cookie 罐**（`CookieJar.shared` / `HTTPCookieStorage.shared`），之后 `cay.get` / `cay.post` 等请求自动带上；
- `html` 为关闭时 `document.documentElement.outerHTML` 的 DOM 快照；不提供任意 `evaluateJavascript` 注入接口；
- 命令行 `caycheck` 没有 UI 宿主，这条会明确报「不支持网页登录」。

---

## 9. 最小可用示例

### 9.1 HTML 站点

```json
[
  {
    "cay": 1,
    "id": "demo-html",
    "name": "示例 HTML 站",
    "baseUrl": "https://demo.example.com",
    "group": "示例",
    "headers": { "User-Agent": "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15" },

    "search": {
      "request": "/search?q={{key|url}}&page={{page}}",
      "list": "@css:.book-list > li",
      "fields": {
        "name": "@css:.title@text",
        "author": "@css:.author@text",
        "url": "@css:a@href",
        "cover": "@css:img@src",
        "lastChapter": "@css:.last@text"
      }
    },

    "detail": {
      "request": "{{book.url}}",
      "fields": {
        "intro": { "rule": "@css:.intro@text", "replace": [["\\s+", "\n"]] },
        "kind": "@css:.tags span@text",
        "cover": "@css:.cover img@src",
        "status": "@css:.status@text"
      }
    },

    "toc": {
      "request": "{{baseUrl}}/book/{{book.id}}/",
      "list": "@css:#chapter-list > li > a",
      "fields": {
        "title": "@css:@text",
        "id": "@css:@href"
      }
    },

    "content": {
      "request": "{{chapter.id}}",
      "text": "@css:#content@html",
      "format": "html",
      "replace": [["\\(本章完\\)", ""]]
    }
  }
]
```

### 9.2 JSON API 站

```json
[
  {
    "cay": 1,
    "id": "demo-json",
    "name": "示例 JSON 站",
    "baseUrl": "https://api.example.com",

    "search": {
      "request": { "url": "/v1/search", "method": "GET", "headers": { "Accept": "application/json" } },
      "list": "$.data.list[*]",
      "fields": {
        "id": "$.bookId",
        "name": "$.title",
        "author": "$.authorName",
        "cover": "$.coverUrl",
        "intro": "$.summary",
        "lastChapter": "$.latestChapter"
      }
    },

    "toc": {
      "request": "{{baseUrl}}/v1/book/{{book.id}}/chapters",
      "list": "$.data[*]",
      "fields": { "id": "$.cid", "title": "$.cname", "isVip": "$.vip" }
    },

    "content": {
      "request": "{{baseUrl}}/v1/chapter/{{chapter.id}}",
      "parse": "parseChapter"
    },

    "script": "function parseChapter(res){var j=JSON.parse(res.body);return {text:j.data.content.replace(/　/g,''), title:j.data.cname};}"
  }
]
```

JSONPath 支持：`$`、`.key`、`['key']`、`[n]`、`[-n]`、`[*]`、`.*`、`..key`、`[a,b]`、`[start:end]` 与过滤谓词 `[?(@.x==1)]`、`!=`、`>`、`<`、`>=`、`<=`、`contains`。规则变量：`@put:名=表达式` 保存、`@get:名` 读取，可接 `##正则##替换###` 内联替换。

---

## 10. 常见坑清单

1. **`id` 用了临时值**（如搜索序号）→ 书架重复、进度错乱。用详情页 URL。
2. **字段规则写成绝对选择器** → 在 CSS 列表节点内取不到。`fields` 是相对节点内部选，写 `.title` 不要写 `body .list .title`。
3. **`@css:` 里带了 `@`** → 会被当取值方法切坏。
4. **`||` 两边都空却以为命中** → `||` 只在「空」时回退，取到 `" "` 空格不会回退，加 `|trim` 或 `replace`。
5. **正文加了 `format: "html"` 但规则取的是 `@text`** → 分段会退化，取 HTML 就该配 `@html`。
6. **省略 `list` 又想出多条** → 只有响应是 JSON 数组时才会自动展开；HTML 必须给 `list`。
7. **详情页规则直接拿去搜** → `detail` 可以省略，省了就用搜索结果；但 `toc` 与 `content` 不能省。
8. **分页**：`{{page}}` 从 1 开始，`{{pageIndex}}` 从 0 开始（= `page - 1`），搜索与发现都可用。
9. **写 JS 时用了 `java.xxx`** → Cay 没有 Java 桥，只有 `cay.*`。
10. **以为登录只能走 HTTP** → 站点需要浏览器登录时可用 `cay.webview.open`（见 6.2）：打开 WKWebView、返回 `{url, cookies, html}`（含 DOM 快照）、Cookie 同步进共享罐；命令行 `caycheck` 无 UI 宿主会报「不支持网页登录」。纯表单登录仍用 `cay.post` + `cay.cookie.set`。

---

## 11. 版本与兼容

- `cay: 1` 是当前唯一格式版本，解析器会忽略未知字段（所以加自定义字段不会让导入失败，但也不会被读取）。
- 模型里 `meta` / `cursor` / `comments` 属于协议预留，当前版本不参与执行。
- 书源文件里出现任何解析失败的 Rule 都会被降级成空值而非整体失败，调试时以 cay.log 里的「字段在 N/M 个节点上取值为空」为准。
