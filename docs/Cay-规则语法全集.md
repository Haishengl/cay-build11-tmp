# Cay 规则语法全集（支持 + 不支持）

> 依据当前工程源码逐项核对：`RuleEngine.swift`、`Template.swift`、`SourceRunner.swift`、`Models.swift`、`JSRuntime.swift`、`CayReadingRules.swift`、`CayHighlightRules.swift`、`ReadAloud.swift`、`ImportSupport.swift`。
> 本文档对应 **Cay 2.2 build 2**。支持项全部有源码或实测依据；不支持项明确标注「拒收 / 预留 / 未实现 / 设计不提供」四种口径之一。

---

## 0. 规则体系总览

Cay 有 **5 套互相独立、不能混用** 的规则体系：

| 体系 | 文件扩展名 / 存储 | 文件头魔数 | 作用 | 入口 |
|---|---|---|---|---|
| 书源规则 | `.cay` | `CAYENC1` | 搜索/详情/目录/正文取文本 | 我的 → 书源 |
| 自动高亮规则 | `.cau` / `cau-highlight-rules.json` | `highlight-rules/1` | 给正文正则上色 | 我的 → 阅读与朗读 → 自动高亮 |
| 目录规范化规则 | `cay-chapter-rules.json` | `chapter-rules/1` | 章节标题清洗 | 我的 → 替换净化 → 目录规则 |
| 替换净化规则 | `cay-replace-rules.json` | `replace-rules/1` | 正文段落替换/删行 | 我的 → 替换净化 |
| 朗读规则 | `.cav` | `CAYTTS1` | 文本转语音请求 | 我的 → 朗读 |

另有主题包 `.cag`（`CAGTHM1`）和备份 `.caybak`（`CAYBAK1`），属于资源/容器格式，不是规则，本文档不展开。

**域隔离**：五套规则魔数各不相同，且各用不同加密种子。把书源当朗读源导入会在魔数检查阶段被明确拒绝。

---

## 1. 书源规则（Cay Source v1，`.cay`）

### 1.1 文件与导入

- 扩展名 `.cay`（UTType `io.github.qimooo.cay.source`，本质是 JSON），也接受 `.json`。
- 根节点：数组 `[...]`、单对象 `{...}`、或包一层 `{"sources":[...]}`（`bookSources`/`book_sources`/`data`/`items`/`list`/`sourceList` 也认）。
- 允许 UTF-8 BOM。Cay 不预置任何书源。
- **导入校验（任一不过整份拒收）**：
  1. 不得含 Cay 字段：`bookSourceName`、`bookSourceUrl`、`bookSourceGroup`、`ruleSearch`、`ruleExplore`、`ruleBookInfo`、`ruleToc`、`ruleContent`、`searchUrl`、`exploreUrl`、`bookUrlPattern`、`ruleReview`、`jsLib`、`nextContentUrl`（`bookSourceType` 已支持，按 0/1/2/3 映射为 text/video/comic/audio）；
  2. `cay` 若写了必须是 `1`；
  3. `name` 非空、不是「未命名书源」；
  4. `search`/`explore`/`detail`/`toc`/`content` 至少一个；
  5. 除全 `call` 脚本化书源外 `baseUrl` 必填。

### 1.2 顶层字段

| 字段 | 类型 | 说明 |
|---|---|---|
| `cay` | Int | 固定 1 |
| `id` | String | 唯一标识，建议反向域名式 |
| `name` | String | 显示名 |
| `baseUrl` | String | 相对 URL 基准 |
| `group` / `version` / `author` / `comment` / `icon` | String | 元信息 |
| `enabled` | Bool | 是否启用 |
| `headers` | [String:String] | 全源默认请求头 |
| `timeout` | Double | 秒 |
| `error` | Rule | 错误识别规则 |
| `script` | String | 书源级 JS，初始化执行一次 |
| `search` / `detail` / `toc` / `explore` / `content` | Operation | 五个采集操作 |
| `login` | LoginSpec | 登录表单 |
| `options` | [FormField] | 用户可配置项 |
| `comments` | CommentSpec | 段评协议（6 项操作已接入 `SourceRunner`，阅读器段评页已展示） |
| `meta` / `cursor` | — | 协议预留，当前不参与执行 |

### 1.3 Rule 的写法

规则可以是**字符串**或**对象**：

```jsonc
"name": "@css:.book-title@text"
"name": { "rule": "@css:.book-title@text", "replace": [["\\s+",""]] }
```

对象形式后处理键（**执行顺序固定**：`rule` → `replace` → `join` → `js` → `prefix`/`suffix`）：

| 键 | 作用 |
|---|---|
| `rule` | 基础规则字符串 |
| `replace` | 正则替换 `[["模式","替换"]]`，也接受单组 |
| `join` | 结果为数组时用该字符串拼接 |
| `js` | 对结果再做一次 JS（入参 `value`/`ctx`/`cay`） |
| `prefix` / `suffix` | 前后拼固定文字 |

### 1.4 规则前缀（6 种）

| 前缀 | 含义 | 例子 |
|---|---|---|
| `@css:` | CSS 选择器 | `@css:.list li@text` |
| `@json:` | JSONPath | `@json:$.data.list[*]` |
| `$` | 同上，省略写法 | `$.data.list[*]` |
| `@regex:` | 正则，取第 1 捕获组；多匹配返回数组 | `@regex:<title>(.*?)</title>` |
| `@js:` | JS 表达式，入参 `value, ctx, cay` | `@js:value.replace('连载','')` |
| `@xpath:` | XPath 表达式（也支持 `/` 开头） | `@xpath://div[@class='title']/text()` |
| `@put:名=表达式` | 把求值结果存入一次操作共享的变量表 | `@put:token=abc123` |
| `@get:名` | 取回变量表里的值 | `@get:token` |
| `{{ ... }}` | 模板字符串 | `{{baseUrl}}/search?q={{key\|url}}` |
| 其它 | 字面量原样返回，不解析 HTML | `"玄幻"` |

`@js:` 求值：代码含 `return` 就当函数体，否则自动包成 `return (代码)`。

**内联正则替换**：任意规则后可接 `##正则##替换###`（如 `@put:v=abc123##b##X##` → `aXc123`；`@get:token##\\d##N##`）。`@put`/`@get` 与内联替换可组合使用。

### 1.5 组合运算符

- `A || B`：A 为空才回退到 B（非空回退）。
- `A && B`：两结果合并成数组。
- 解析会跳过 `{{}}`、引号、括号内部。
- **以 `@js:` 开头的整条规则不参与 `||`/`&&` 切分**；链式规则里的 JS 仍会被切开，所以 JS 里带 `||`/`&&` 时必须把整条写成 `@js:` 开头。

### 1.6 CSS 取值后缀

`@css:` 内最后一个 `@` 之后是取值方法：

| 方法 | 结果 |
|---|---|
| `@text`（默认） | 元素全文 |
| `@ownText` | 只取直接文本节点 |
| `@html` | 内部 HTML |
| `@outerHtml` | 含自身 HTML |
| `@textNodes` | 所有文本子节点拼接 |
| `@href` / `@src` / `@任意属性` | 属性值；href/src 自动补绝对地址 |

> 限制：选择器里不能出现 `@`（实现按最后一个 `@` 切分），如 `a[href$="@x"]` 不生效，改用 `@js:` 或 `@regex:`。

### 1.7 模板变量与过滤器

变量：`{{baseUrl}}`、`{{source.id}}`、`{{source.name}}`、`{{key}}`、`{{page}}`（1 起）、`{{pageIndex}}`（0 起）、`{{entry.xxx}}`、`{{book.*}}`、`{{book.vars.xxx}}`、`{{chapter.*}}`、`{{chapter.vars.xxx}}`、`{{login.xxx}}`、`{{options.xxx}}`、`{{store.xxx}}`、`{{cursor}}`（当前恒空）。

过滤器（9 个，全部已实现）：

| 过滤器 | 作用 |
|---|---|
| `\|url` | URL 编码（等同 encodeURIComponent） |
| `\|json` | 加 JSON 双引号并转义 |
| `\|trim` | 去首尾空白 |
| `\|lower` / `\|upper` | 大小写 |
| `\|base64` | Base64 编码 |
| `\|default:值` | 空值用默认值 |
| `\|mul:20` / `\|add:1` | 数字乘/加 |

模板内可再嵌 `$` JSONPath 与 `@css:`，如 `{{$.data.summary}}`。只有同时含 `{{` 和 `}}` 才走模板。

### 1.8 五个操作

**Operation（search/detail/toc/explore 通用）** 字段：

```jsonc
{
  "call": "parseSearch",          // ① 调 JS 函数，优先级最高
  "request": "/search?q={{key}}", // ② 发请求（字符串=GET 该 URL）
  "parse": "parseSearchJSON",     // ③ 响应后调 JS 函数解析
  "list": "@css:.book-item",      // ④ 或用 CSS/JSONPath 框出列表
  "fields": { "name": "@css:.title@text" },
  "meta": "...",                  // 协议预留，不参与执行
  "error": "@css:.no-result@text" // 命中非空 → 抛错
}
```

优先级：`call` > `request` + (`parse` 或 `list`/`fields`)。

**request 完整写法**：`url` / `method` / `headers` / `body` / `charset`（url/body/headers 都可用 `{{}}`；相对 URL 按 baseUrl 补全）。

**list 三种形态**：`@css:`（每项保留 outerHtml，fields 内相对选择）、JSONPath（数组每项为节点）、省略（整响应当一条；JSON 数组自动展开）。

**fields 键名**：书籍 `id`/`name`/`author`/`cover`/`intro`/`kind`/`wordCount`/`lastChapter`/`status`/`url`/`vars`；章节 `id`/`title`/`isVolume`/`isVip`/`info`/`vars`。其余键进 `vars`。
> `id` 必须稳定唯一（书架与进度主键）；`name` 与 `id` 任一为空该条被丢弃。

**explore**：数组，每项内联 Operation 字段 + `title`/`group`/`vars`，`vars` 通过 `{{entry.xxx}}` 读取。

**ContentOperation** 字段：

| 字段 | 说明 |
|---|---|
| `request` | URL 规则 |
| `text` | 正文规则，也可以 `call`/`parse` |
| `format` | `"text"`（默认，按换行分段）/ `"html"`（按 p/div/br 分段，img 转图片段） |
| `paragraphBase` | 段落起始序号 |
| `skipEmpty` | 丢空段，默认 true |
| `replace` | 段落替换对 |
| `title` / `authorNote` | 可选，覆盖标题/作者说 |
| `nextUrl` | 正文多页下一页规则（模板或 `@json:`/`@css:`/`@regex:`）；非空时逐页求值、按当前页 URL 补全绝对地址、去重、最多 20 页并合并段落 |

脚本可返回 `{title, authorNote, text}` 或 `{paragraphs:[...]}`。自动跳过与章节标题完全相同的首段。

**comments（段评 6 项）**：每项都是标准 Operation，表达式里可用 `{{page}}`、`{{cursor}}`、`{{paragraph}}`、`{{paragraphKey}}`、`{{comment.id}}` / `{{comment.user}}` / `{{comment.content}}`。

| 字段 | 用途 | 解析结构 |
|---|---|---|
| `paragraphCounts` | 每段段评数 | `paragraph` / `count` / `hot` / `key` |
| `paragraphList` | 段评列表（分页） | `CommentPage`（`items` / `hasMore` / `cursor` / `total`） |
| `replies` | 单条评论回复列表 | `CommentPage`（`ctx.comment` 传入父评论） |
| `hot` | 热评 | `BookComment[]` |
| `chapter` | 本章说（分页） | `CommentPage` |
| `authorNote` | 作者说 | `AuthorNote`（`text` / `time` / `images`） |

`BookComment` 字段：`id`（必填）、`user`、`avatar`、`content`、`likes`、`replyCount`、`images`、`audio`、`audioDuration`、`time`、`badge`、`location`、`isAuthor`、`replyTo`、`paragraph`、`replies`；其余键进 `vars`。

**login / options**：

```jsonc
"login": {
  "fields": [ {"key":"account","label":"账号","type":"text"} ],
  "actions": [ {"label":"登录","call":"doLogin"} ],
  "check": "@json:$.isLogin"
},
"options": [
  {"key":"site","label":"站点线路","type":"select","default":"...","choices":[...]}
]
```

控件类型：`text` / `password` / `select` / `toggle` / `button`。读法：JS `cay.login.xxx`/`cay.options.xxx`，模板 `{{login.xxx}}`/`{{options.xxx}}`。

### 1.9 JSONPath 支持范围

支持：`$`、`.key`、`['key']`、`[n]`、`[-n]`、`[*]`、`.*`、`..key`、`[a,b]`、`[start:end]`，以及过滤谓词 `[?(@.x==1)]`、`!=`、`>`、`<`、`>=`、`<=`、`contains`（支持字符串/数字/布尔字面量，如 `$.items[?(@.id>1)].name`）。

---

## 2. 自动高亮规则（`.cau`）

| 项 | 约定 |
|---|---|
| 规则 id | 必须 `cau.` 开头 |
| 文件头 | `"cay": "highlight-rules/1"` |
| 规则集名称 | 顶层 `name`，导出时作文件名，如「人名高亮」→ `人名高亮.cau`；可省略 |
| 存储 | `cau-highlight-rules.json`（App 支持目录 `Cay/`） |
| UTType | `io.github.qimooo.cau` |

```jsonc
{
  "cay": "highlight-rules/1",
  "rules": [{
    "id": "cau.dialog",
    "name": "对话引号",
    "pattern": "“[^”\\n]{1,200}”",
    "flags": "",
    "styleId": "hl-yellow",
    "acrossParagraphs": false,
    "enabled": true,
    "note": "可省略"
  }]
}
```

- `flags` 只认 `i`（忽略大小写）、`m`（^$ 按行）、`s`（. 匹配换行）；其它字母直接拒绝。
- `styleId` 内置：`hl-yellow` / `hl-green` / `hl-red`。
- `pattern` 是 ICU 正则（NSRegularExpression），最长 **500** 字符；能匹配空文本的正则被拒绝。
- `acrossParagraphs: true`：整章拼起来匹配，命中按段拆开，换行不染色。
- 导入严格：文件头不对、任一 id 前缀错、正则编译失败、样式不存在 → **整份拒收**并逐条列因。
- 性能保护：单条规则单章超 **150ms** 自动停用（本次运行内）；单条单章最多 **3000** 处命中；按 `pattern+flags` 缓存编译结果。
- 叠加：自动规则按列表顺序绘制（后覆盖前），用户手动划线最后绘制。
- 生效：重新打开阅读页或重进章节才生效，不强制重排已排版章节。

---

## 3. 目录规范化规则（`cay.toc.*`）

每条规则：`id`（`cay.toc.` 开头）、`name`、`pattern`（正则）、`normalize`、`builtin`、`enabled`。

`normalize` 六种（**这是本套规则唯一的语法动作**）：

| 值 | 含义 | 匹配组要求 |
|---|---|---|
| `keep` | 原样保留 | — |
| `stripBracket` | 去书名号/方括号 | 需 ≥4 组，取第 2 组为标题 |
| `stripLeadingIndex` | 去序号前缀 | 需 ≥2 组，取第 1 组为序号 |
| `stripSeparator` | 去分隔符 | 命中即按内置规则去 `^=+`/`=+$`/`^-{2,}` 等 |
| `chineseToArabic` | 中文数字转阿拉伯 | 需 ≥2 组，取第 1 组 |
| `romanToArabic` | 罗马数字转阿拉伯 | 需 ≥2 组，取第 1 组，上限 500 |

**处理顺序固定**：`stripSeparator` → `stripBracket` → `stripLeadingIndex` → `chineseToArabic` → `romanToArabic`（每类内按列表顺序）。

**15 条内置规则**（id）：
`cay.toc.chapter`、`cay.toc.volume`、`cay.toc.volumeChapter`、`cay.toc.prologue`、`cay.toc.chapterEn`、`cay.toc.chapterEnUpper`、`cay.toc.roman`、`cay.toc.number`、`cay.toc.chineseNumber`、`cay.toc.bracketChapter`、`cay.toc.bracketTitle`、`cay.toc.chapterVolume`、`cay.toc.indexTitle`、`cay.toc.equalsSeparator`、`cay.toc.dashSeparator`。

内置规则只能禁用，不能删除（禁用状态存 `cay.chapterRuleDisabled`）；自定义规则可增删。

---

## 4. 替换净化规则（`cay.replace.*`）

每条规则：`id`（`cay.replace.` 开头）、`name`、`pattern`（正则）、`replacement`、`mode`、`builtin`、`enabled`。

`mode` 两种：

| 值 | 含义 |
|---|---|
| `replace` | 用 `replacement` 替换命中文本；`replacement` 必填 |
| `removeLine` | 命中即删除**整个段落** |

- 替换发生在**正文段落级**，逐段依次应用所有启用规则；`removeLine` 命中后该段直接丢弃。
- 替换后为空串的段落也丢弃。
- 正则按 id 缓存编译结果。
- 内置 5 条：`cay.replace.ad`（删广告行）、`cay.replace.footer`（删页眉页脚）、`cay.replace.site`（删站点水印）、`cay.replace.note`（删作者提示）、`cay.replace.space`（压缩多余空格）。
- 禁用状态存 `cay.replaceRuleDisabled`。

---

## 5. 朗读规则（Cay TTS v1，`.cav`）

### 5.1 文件与字段

- 扩展名 `.cav`，UTI `io.github.qimooo.cay.cav`，容器魔数 `CAYTTS1\0`（8 字节）。
- AES-256-GCM 加密，密钥 `SHA256(seed)`，AAD=魔数，版本字节第 9 字节=1。
- **明文 JSON 一律拒收**（改名成 `.cav` 也进不来）；剪贴板只认容器 base64。
- 顶层接受 `{"sources":[...]}` / 数组 / 单对象。

| 字段 | 类型 | 默认 | 说明 |
|---|---|---|---|
| `cay` | Int | — | 必填，必须 =1 |
| `name` | String | — | 必填，非空 |
| `url` | String | — | 必填，URL 规则 |
| `id` | String | `"tts-"+name` | 可省 |
| `contentType` | String | 无 | 响应 Content-Type 校验正则 |
| `concurrentRate` | Int | 无 | 限流毫秒 |
| `enabledCookieJar` | Bool | 无 | Cookie 持久化 |
| `header` | [String:String] | 空 | 请求头 |
| `loginCheckJs` | String | 无 | 响应后处理脚本 |
| `jsLib` | String | 无 | 公共 JS 函数库，所有 JS 前预加载 |
| `loginUi` | String | 无 | 配置界面定义（JSON 数组字符串） |
| `values` | [String:String] | 空 | 配置界面填的值 |
| `enabled` | Bool | true | 是否启用 |

### 5.2 URL 三种写法

1. **GET 模板**：`https://api.x.com/tts?text={{speakText}}&speed={{speakSpeed}}`
2. **POST 形式**：`https://api.x.com/tts,{"method":"POST","body":"…","headers":{…}}`
   - 分隔点取第一个能让后缀整体解析成 JSON 的逗号；逗号后可有空白。
   - `body` 字符串=原始文本；对象/数组=JSON body。有 body 自动变 POST。
   - 无 Content-Type 时自动补（JSON→application/json，文本→form-urlencoded）。
3. **JS 规则**：`@js:` 开头，最后一个表达式的值是 URL，也可返回 `url,{JSON}`。

### 5.3 模板变量

| 变量 | 在 URL 里 | 在 body 里 |
|---|---|---|
| `{{speakText}}` | 百分号编码 | JSON body 做 JSON 转义；文本 body 原样 |
| `{{speakSpeed}}` | 整数 | 整数 |
| `{{其它表达式}}` | JS 求值，**不再编码** | JS 求值 |

### 5.4 JS 环境

全局注入：`speakText`(String)、`speakSpeed`(Int)、`source`(配置键值对)、`cay`(对象)、`log(msg)`。

`cay` 对象（与书源统一命名空间，无 `java` 对象）：

| 成员 | 说明 |
|---|---|
| `cay.encodeURI(s)` | 保留 `A-Za-z0-9-._*`，空格转 `+` |
| `cay.encodeURIComponent(s)` | 保留 `A-Za-z0-9-._`，空格转 `%20` |
| `cay.base64Encode(s)` | UTF-8 → base64 |

JS 自带全局 `encodeURI`/`encodeURIComponent` 也在（标准语义）。

### 5.5 响应处理

1. 填了 `contentType` 必须正则匹配，否则报「响应类型不符」。
2. 直接是音频→直接用；JSON→按 `loginCheckJs` 处理，无脚本时在常见字段找 base64 音频。
3. `concurrentRate` 毫秒限流。

---

## 6. JS 桥函数全集（`cay.*`）

所有 JS→原生调用走单一入口 `__cayHost(name, JSON.stringify(args))`。宿主名仍以 `cay.` 开头、非 `cay.` 前缀直接抛错；未命中的名字抛「未实现的宿主调用」。源码 **33 条 host case**（内部桥接名，规则作者不直接接触）。从 2.2 build 3 起，规则里书写的 JS 层 API **全部改为短名**，风格对齐同类阅读器 `App.*`：顶层优先、动宾命名、一眼看懂用途。

> **注意：build 3 起旧长名不再可用，必须换成下表短名。** 内部 `host("cay.xxx")` 桥接名不变，不属于规则语法。

### 6.1 已实现（全部可用，短名）

| 分类 | API（build 3 短名） | 说明 |
|---|---|---|
| HTTP | `await cay.get(url,opts)` / `cay.post(url,body,opts)` / `cay.request({url,method,headers,body,charset})` / `cay.getJson(url,opts)` | 返回 `{status,url,headers,body}`；GET 时 body 被丢弃 |
| 持久化 | `cay.store.get/set/remove(k)` | 按书源隔离；每次 set 同步全量落盘 |
| Cookie | `cay.cookie.get/set/remove(url)` | 全局共享 Cookie 罐 |
| 摘要 | `cay.md5/sha1/sha224/sha256/sha384/sha512(t)` | 6 种摘要 |
| HMAC | `cay.hmac(algo,key,text)` | 仅 md5/sha1/sha256/sha512 |
| AES | `cay.aes.encrypt/decrypt({input,key,mode,...})` | mode `cbc`/`ecb`；参数名是 `input` |
| Base64 | `cay.base64.encode/decode/toBytes(t)` | 编码与字节版 |
| Hex | `cay.hex.encode/decode(t)` | 十六进制编解码 |
| URL 编码 | `cay.url.encode(t)` | 纯 JS encodeURIComponent |
| 字节 | `cay.str.bytes(s)` / `cay.str.text(bytes,code)` | GBK/GB2312/GB18030/UTF-8 |
| 字符串编码 | `cay.unicode.enc/decode` / `cay.string.toGBK/toUTF8` | 互转 |
| JSON | `cay.isJson(s)` / `cay.json.text(o)` / `cay.json.parse(s)` | 判定/序列化/解析 |
| 时间 | `cay.time(unix,format)` | 固定 Asia/Shanghai；>1e10 视为毫秒 |
| HTML | `cay.select(html,selector,attr)` | SwiftSoup CSS；attr 默认 text |
| 规则 | `cay.rule(input,rule)` | JSONPath/CSS/正则/字面量，**不执行 JS** |
| 日志 | `cay.log(...)` / `console.log/info/warn/error/debug(...)` | 多参空格拼接，对象 JSON 化 |
| WebView | `await cay.webview.open(opts)` | 登录弹窗 + 同步 Cookie，返回 `{url, cookies, html}`（含最终页面 DOM） |
| 上下文 | `cay.source` / `cay.login` / `cay.options` | 只读 |

### 6.1.1 旧长名 → 新短名对照（build 2 → build 3）

| 旧名（build 2，已废弃） | 新名（build 3） |
|---|---|
| `cay.get` | `cay.get` |
| `cay.http.post` | `cay.post` |
| `cay.request` | `cay.request` |
| `cay.http.json` | `cay.getJson` |
| `cay.cookies.get/set/remove` | `cay.cookie.get/set/remove` |
| `cay.crypto.md5/sha1/sha224/sha256/sha384/sha512` | `cay.md5/sha1/sha224/sha256/sha384/sha512` |
| `cay.crypto.hmac` | `cay.hmac` |
| `cay.crypto.aesEncrypt/aesDecrypt` | `cay.aes.encrypt/decrypt` |
| `cay.encoding.base64Encode/base64Decode` | `cay.base64.encode/decode` |
| `cay.encoding.hexEncode/hexDecode` | `cay.hex.encode/decode` |
| `cay.encoding.urlEncode` | `cay.url.encode` |
| `cay.html.select` | `cay.select` |
| `cay.tools` | 不支持 |

### 6.2 传入 JS 的上下文变量

`fn(ctx)` 的 ctx 由 `RunContext.flattened()` 构造：`baseUrl`、`source{id,name}`、`key`（用户搜索词，无长度限制）、`page`（1 起）、`pageIndex`（0 起）、`entry`、`login`、`options`、`store`、`book`、`chapter`、`paragraph`、`paragraphKey`、`cursor`、`comment`。

### 6.3 脚本超时

普通调用 30 秒（书源 `timeout` 可覆盖），登录动作 600 秒；`@js:` 规则跑在同步函数里**不能写 await**。

---

## 7. 不支持 / 未实现清单（重点）

以下全部是**明确不支持**，按口径分类。写规则时踩到会静默失效或报错。

### 7.0 已支持：XPath

`@xpath:` 前缀、`/` 与 `//` 开头自动识别（大小写不敏感）。支持轴 `child` / `descendant-or-self` / `attribute` / `self` / `parent`，谓词 `[n]` / `[last()]` / `[@attr]` / `[@attr='v']` / `[contains(@attr,'v')]` / `text()`。列表规则以 `//` 开头时自动走 XPath 列表节点提取。

### 7.1 设计上就不提供（不会实现，迁移必须改写）

| 不支持的语法 | 来自 | Cay 替代 |
|---|---|---|
| ~~XPath~~ **已支持**，见下方 7.0 | — | `@xpath:` / `//` 开头自动识别 |
| **内嵌正则替换** `##正则##替换###` | Cay | 对象 `replace: [["模式","替换"]]`；无兼容层，导入不自动转换 |
| **混排 `@js:`**（如 `@css:.a@text@js:xxx`） | Cay | `@js:` 必须整条开头；「CSS 取完再跑 JS」用对象 `js` 键 |
| **`java.*` / `org.jsoup.*` / `Packages.*` / 裸调用名** | Cay | 一律 `cay.*`；含朗读源在内无任何例外，非 `cay.` 前缀直接抛错 |
| **正文多页 `nextContentUrl`** | Cay | 无此字段，正文只取一次；找单页接口或在 `parse` 里自己循环 `cay.get` |
| **变量存储 `@put:` / `@get:` / `source.putVariable()`** | Cay | `cay.store.set/get`，模板 `{{store.xxx}}` |
| **内联模板函数** `{{java.encodeURI(key)}}`、`{{java.ajax(url)}}`（旧名，仅作对照） | Cay | 书源用过滤器 `{{key\|url}}`；请求用顶层 async 函数 + `call`/`parse`；朗读源用 `{{cay.encodeURI(key)}}` |
| **书源 `jsLib` 字段** | Cay | 被列为外来字段**拒收**；用顶层 `script` 定义公共函数（注意：朗读源 `.cav` 的 `jsLib` 是支持的，两者不同） |
| **媒体类型 `bookSourceType`** | Cay | 已支持：cay 书源用 `mediaType`（text/video/comic/audio），也接受 `bookSourceType` 数字 0/1/2/3；书籍结果可覆盖 |
| **JSONPath 过滤谓词** `$.list[?(@.x==1)]` | 通用 | 用 `@js:` 过滤 |

### 7.2 明确拒收 / 预留（协议有，当前不执行）

| 项 | 状态 | 说明 |
|---|---|---|
| Cay 字段（15 个，见 1.1） | ❌ 整份拒收 | 命中即判「别的 App 的书源」 |
| `meta` / `cursor`（书源顶层） | 🟡 协议预留 | 不参与执行；`comments` 已实现 6 项段评 |
| `cay.rule(x, "@js:...")` | ❌ 拒绝 | 固定 `allowJS:false`，抛「cay.rule 不执行 JavaScript」 |
| 明文 TTS JSON 导入 | ❌ 拒收 | 必须 `CAYTTS1` 加密容器 |
| `@js:` 里写 `await` | ❌ 不支持 | 只能在顶层 `script` 的 async 函数里 await |

### 7.3 宿主能力边界（调用会得到错误或空）

| 能力 | 状态 | 说明 |
|---|---|---|
| `cay.webview.open` 抓 DOM | ✅ 支持 | 返回 `{url, cookies, html}`，`html` 为 `document.documentElement.outerHTML`；不提供任意 `evaluateJavascript` 注入接口 |
| 无 UI 宿主（命令行 `caycheck`）用 `cay.webview.open` | ❌ 抛错 | 「当前环境不支持网页登录」 |
| `cay.hmac` 的 sha224 / sha384 | ✅ 支持 | md5/sha1/sha224/sha256/sha384/sha512 |
| `cay.aes` 的 GCM 模式 | ✅ 支持 | `mode:'gcm'`，加密输出 `nonce(12B)\|\|ciphertext\|\|tag`，解密支持 `ivPrefix:true` 或 12 字节 `iv` |
| `cay.request` 的 `opts.timeout` | ⚠️ 不生效 | 只影响等待窗口，真实请求超时走全局配置 |
| GET 请求带 body | ⚠️ 静默丢弃 | 部分站点需 GET+body 会失败 |
| `cay.rule(x, "@json")` 裸写（无冒号） | ⚠️ 返回字面量 | 不匹配前缀就当常量，不报错 |

### 7.4 其他未落地能力

| 能力 | 状态 | 说明 |
|---|---|---|
| 导出备份加密（#25） | ❌ 未做 | 备份是明文 JSON，无口令/密钥派生/文件头 |
| 评论 UI（#33） | ❌ 未做 | 只有数据模型与解析，无原生渲染与交互 |
| 无域名白名单 / SSRF 防护 | ⚠️ 设计待评估 | `cay.get`/`cay.post`/`cay.request` 可请求任意 URL（含内网） |
| 响应体大小上限 | ❌ 无 | 超大响应可能 OOM |

### 7.5 未测试的边界（不是"不支持"，但无保证）

`http` 的 PUT/DELETE、charset（GBK）、重定向、真实超时、并发；`crypto.aes` 的 `ivPrefix` 与各 Encoding 组合、24/32 字节 key；`cookies` 跨域隔离与属性解析；`store` 超长值/并发写/磁盘满；段评上下文 `paragraph`/`cursor`/`comment` 的真实取值。详见 `docs/JS桥参数清单与测试覆盖.md`。

---

## 8. 已知参数陷阱（速查）

1. `id` 用临时值 → 书架重复、进度错乱，用详情页 URL。
2. 字段规则写绝对选择器 → 在 list 节点内取不到，写相对选择器。
3. `@css:` 里带 `@` → 被当取值方法切坏。
4. `||` 只在「空」时回退，取到 `" "` 空格不回退，加 `|trim`。
5. `format:"html"` 配 `@text` → 分段退化，取 HTML 就该配 `@html`。
6. 省略 `list` 又想出多条 → 只有 JSON 数组会自动展开。
7. `@js:` 开头整条不参与 `||`/`&&` 切分，链尾拼 JS 会被切开。
8. `{{page}}` 从 1 起，`{{pageIndex}}` 从 0 起。
9. `crypto.aes` 参数名是 `input` 不是 `text`；IV 不足 16 字节静默补零。
10. `{{speakText}}` 在朗读 URL 里已编码，别再 `encodeURIComponent`。
11. 高亮规则 `flags` 只认 `i`/`m`/`s`，其它字母整份拒收。
12. 目录 `normalize` 的每组取值位置固定（见第 3 节表），自定义正则必须按组位写。

---

## 9. 版本与兼容

- 书源 `cay: 1`、朗读 `cay: 1` 是当前唯一协议号。
- 解析器忽略未知字段（加自定义字段不会导入失败，但不会被读取）。
- 规则文件绝不能跨体系混用（魔数 + 种子双重隔离）。
- 本文档随工程版本维护；当前对应 **Cay 2.2 build 2**。
