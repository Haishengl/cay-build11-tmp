# Cay JS 桥参数清单与测试覆盖

> ⚠️ **历史存档文档（Cay 1.3 / build 9）**：本文第一列的 JS 调用名是**旧长名**
> （`cay.http.get` / `cay.crypto.md5` / `cay.cookies.*` / `cay.encoding.*` / `cay.html.select`），
> 当前引擎（2.3）**只认 cay 短名**，照本文写规则会报「未实现的宿主调用」。
>
> **写规则请以《Cay书源规则.md》第 6 节为准**，正确短名对照见《Cay-规则语法全集.md》7.1 与
> 《Cay规则支持对照总表.md》第 3 节。两组高频映射：
> `cay.http.get/post/request/json` → `cay.get/post/request/getJson`；
> `cay.crypto.md5/hmac` → `cay.md5/hmac`；`cay.cookies.*` → `cay.cookie.*`；
> `cay.encoding.base64Encode/Decode` → `cay.base64.encode/decode`；`cay.html.select` → `cay.select`。
> 本文保留仅作 host 内部桥接名与测试方法论参考，不代表当前可用 API。
>
> 本文档描述 Cay「采集能力」（JS 书源引擎）对外暴露的全部参数面。
> 所有取值、默认值、校验逻辑均来自源码逐行核对，标注了文件与行号；未经验证的内容一律标注「未核」。
>
> 生成时间：2026-11-13 01:40
> 对应版本：**Cay 1.3（CFBundleVersion 9）**

---

## 一、当前版本与更新记录

### 版本

| 项 | 值 | 来源 |
|---|---|---|
| 版本号 | 1.3 | `Resources/Info.plist:46-47` |
| 构建号 | 9 | `Resources/Info.plist:59-60` |
| Bundle ID | `io.github.qimooo.cay` | `Resources/Info.plist` |
| 采集核心 | `JSRuntime.swift` 942 行 / `SourceRunner.swift` 633 行 / `RuleEngine.swift` 330 行 / `HTTPClient.swift` 242 行 | 实测 `wc -l` |

### 更新记录

**必须说明：项目里没有 CHANGELOG，也没有 git 仓库（`git status` 返回 not a git repository）。**
1.3 之前的历史版本变更没有可靠来源，我不编造。

以下仅记录有据可查的本轮变更（2026-11-12 ~ 11-13）：

| 日期 | 变更 | 涉及文件 |
|---|---|---|
| 11-12 | 搜索聚合：`mergeSearchResults` 从「丢重复」改为「并来源」，新增 `sourceIds` / `sourceBooks` | `Models.swift`、`SearchView.swift` |
| 11-12 | 详情页换源（来源抽屉）、删「共 N 章」与源标签、补分组/类型/更新信息条 | `BookDetailView.swift` |
| 11-12 | 搜索页：模糊/精确内置到放大镜按钮、删统计行 | `SearchView.swift` |
| 11-12 | 修复 `最新：最新：` 双前缀 | `Models.swift` + 三处展示 |
| 11-13 | `cay.toast` 移除（该 API 从未真正弹窗，`toastHandler` 全项目 0 个赋值点） | `JSRuntime.swift`、`SourceRunner.swift` |
| 11-13 | **修复 `cay.json.text(对象)` 返回 null**：prelude 里直接 `String(o)` 得到 `[object Object]` → 改为先 `JSON.stringify` | `JSRuntime.swift:688-695` |
| 11-13 | 性能：结果列表改 `LazyVStack`、匹配关键词归一化提到循环外、过滤结果缓存 | `SearchView.swift` |
| 11-13 | 新增 E2E 钩子 `CAY_E2E_TOAST_SECONDS`（默认 2.4 秒） | `E2E.swift`、`CayApp.swift` |

---

## 二、对外暴露的 JavaScript 参数清单

### 2.1 分发入口与总览

所有 JS→原生调用走单一入口 `__cayHost(name, JSON.stringify(args))`：

- 名字必须以 `cay.` 开头，否则 prelude 直接抛错（`JSRuntime.swift:615-617`）
- 未命中的名字抛「未实现的宿主调用」（`JSRuntime.swift:276-277`）
- 共 **29 个 host case**，JS 层可见方法约 45 个（同一 host 被多个 JS 方法复用）

风险等级定义：
- **高** — 可影响网络出口、持久化或凭据
- **中** — 可执行外部计算，或参数错误会导致采集中断
- **低** — 纯数据转换，无副作用

### 2.2 HTTP 类（风险：高）

| JS 方法 | host | 参数 | 类型 | 取值 / 默认 | 校验与真实行为 |
|---|---|---|---|---|---|
| `cay.http.request(opts)` | `cay.http.request` | `url` | string | 必填 | 空则抛 `HTTPError.invalidURL`；相对路径由 `HTTPClient.resolve(rawURL, baseUrl:)` 拼 `baseUrl`（`JSRuntime.swift:327-329`） |
| | | `method` | string | 默认 `GET`，自动大写 | **无白名单**，任意字符串透传给 `URLRequest.httpMethod` |
| | | `headers` | object | `{k: v}` | 值统一转 text；随后注入书源 `headers`（仅当脚本没传同名键、且值不含 `{{`）（`:337-340`） |
| | | `body` | string | 可选 | JS 层非字符串会先 `JSON.stringify`（`:630-632`）；**`method == "GET"` 时 body 被静默丢弃**（`HTTPClient.swift:151`） |
| | | `charset` | string | 可选 | 透传 `HTTPClient.perform`，用于 GBK 等非 UTF-8 站点 |
| | | `timeout` | number | 秒 | ⚠️ **只影响等待窗口**（`semaphore.wait(.now() + timeout + 5)`，`:357`）；真正请求超时用的是全局 `RuntimeConfig.timeout`（`HTTPClient.swift:150`），脚本传的值**不会**改变它 |
| `cay.http.get(url, opts)` | 同上 | `url` + 合并 opts，method 强置 GET | | 包装（`:635`） |
| `cay.http.post(url, body, opts)` | 同上 | 同上，method 强置 POST | | 包装（`:636`） |
| `cay.http.json(url, opts)` | 同上 | 同上 | | 包装，并对 body 做 `JSON.parse`；body 非 JSON 时抛 JS 异常（`:637-640`） |

返回对象固定为 `{status:number, url:string, headers:object, body:string}`（`:361-366`）。

**风险点**
1. 可请求任意 URL，包括 `http://127.0.0.1:*` 与内网地址，**没有域名白名单或 SSRF 防护**。
2. 响应体**无大小上限**（`HTTPClient.swift` 只对日志做 120/160 字符截断，正文全量读入内存）。
3. 共享 `CookieJar` 会自动附带 Cookie，脚本无需显式读取即可借用在其他书源登录得到的同域凭据。
4. `method` 无白名单，可发 `PUT/DELETE/PATCH` 等。

### 2.3 持久化与凭据类（风险：高）

| JS 方法 | host | 参数 | 取值 / 默认 | 校验与真实行为 / 风险 |
|---|---|---|---|---|
| `cay.store.get(k)` | `cay.store.get` | `key` | string | 无长度限制；`SourceStore(sourceId: source.id)` → **按书源隔离**（`SourceRunner.swift:34`），不同源同名 key 不冲突 |
| `cay.store.set(k, v)` | `cay.store.set` | `key`, `value` | 任意 JSONValue | ⚠️ 每次写入**同步全量落盘**（atomic 写临时文件再改名）并持锁（`SourceStore.swift:24`）。脚本连续写几十次 = 几十次整文件重写 |
| `cay.store.remove(k)` | `cay.store.remove` | `key` | string | 同上 |
| `cay.cookies.get(u)` | `cay.cookie.get` | `url` | string | 经 `CookieJar.normalize` 归一；**CookieJar 是全局共享**，非按书源隔离 |
| `cay.cookies.set(u, c)` | `cay.cookie.set` | `url`, `cookie` | string | 整串写入，**未校验 Domain/Path/Secure/HttpOnly 属性** |
| `cay.cookies.remove(u)` | `cay.cookie.remove` | `url` | string | — |

> 命名不一致：JS 侧是 `cay.cookies`（复数），host 名是 `cay.cookie.*`（单数）。

### 2.4 加解密类（风险：中）

| JS 方法 | host | 参数 | 取值 | 校验与真实行为 |
|---|---|---|---|---|
| `cay.crypto.md5/sha1/sha224/sha256/sha384/sha512(t)` | `cay.crypto.digest` | `algo`, `text` | algo ∈ {md5, sha1, sha224, sha256, sha384, sha512} | 其他值抛「不支持的摘要算法」（`:833-835`） |
| `cay.crypto.hmac(algo, key, text)` | `cay.crypto.hmac` | `algo`, `key`, `text` | algo ∈ {md5, sha1, sha256, sha512} | ⚠️ **不支持 sha224 / sha384**，与 digest 的能力不一致（`:843-849`） |
| `cay.crypto.aesEncrypt(opts)` | `cay.crypto.aes` | `input` | string | **必填，参数名是 `input` 不是 `text`**，缺失抛「AES 缺少 key 或 input」（`:862-864`） |
| | | `key` | string | 必填；按 `keyEncoding` 解码后长度必须为 **16/24/32 字节**，否则抛错（`:873-875`） |
| | | `mode` | string | 默认 `cbc`；`ecb` 支持；**`gcm` 明确拒绝**（`:860-861`） |
| | | `iv` | string | 可选；解码后 **不足 16 字节静默补零**，不报错（`:876-879`）→ 容易生成错误的密文而无人察觉 |
| | | `keyEncoding` / `ivEncoding` | string | 默认 `utf8`；可 `base64` / `hex` |
| | | `inputEncoding` | string | 加密默认 `utf8`，解密默认 `base64` |
| | | `outputEncoding` | string | 加密默认 `base64`，解密默认 `utf8`；可 `hex` |
| | | `ivPrefix` | bool | `true` 且 `mode=cbc` 且 `op=decrypt` 时，取密文前 16 字节当 IV（`:883-887`） |
| `cay.crypto.aesDecrypt(opts)` | 同上 | 同上 | | 同一实现，`op=decrypt` |

### 2.5 编码 / 转换类（风险：低）

| JS 方法 | host | 参数 | 取值 / 默认 | 备注 |
|---|---|---|---|---|
| `cay.encoding.base64Encode(t)` / `cay.base64.encode(t)` | `cay.encoding.base64Encode` | `text` | string | 输出标准 Base64 |
| `cay.encoding.base64Decode(t)` / `cay.base64.decode(t)` | `cay.encoding.base64Decode` | `text` | string | 支持 URL-safe（`-`→`+`、`_`→`/`）并自动补 `=`；解不出 UTF-8 抛错 |
| `cay.base64.toBytes(s)` | `cay.encoding.base64DecodeToBytes` | `text` | string | 返回字节数组；失败返回 `null`（不抛错） |
| `cay.encoding.hexEncode(t)` | `cay.encoding.hexEncode` | `text` | string | 小写十六进制 |
| `cay.encoding.hexDecode(t)` | `cay.encoding.hexDecode` | `text` | string | 非法字符抛错；奇数长度末位被丢弃 |
| `cay.encoding.urlEncode(t)` | **无 host** | `text` | string | 纯 JS `encodeURIComponent`，不经原生 |
| `cay.str.bytes(s)` | `cay.bytes.fromString` | `text` | string | UTF-8 字节数组 |
| `cay.str.text(b, code)` | `cay.bytes.toString` | `bytes`, `code` | code 默认 `utf-8`；支持 `gbk`/`gb2312`/`gb18030` | 越界数字被 `compactMap` 丢弃；解码失败返回 `null` |
| `cay.unicode.enc(s)` / `decode(s)` | `cay.unicode.enc` / `decode` | `text` | string | `\uXXXX` 互转；非法转义原样保留 |
| `cay.string.toGBK(s)` | `cay.string.toGBK` | `text` | string | 输出**大写**十六进制（注意与 hexEncode 的小写不同）；编码失败返回 `null` |
| `cay.string.toUTF8(hex)` | `cay.string.toUTF8` | `hex` | string | 十六进制 GBK → 文字 |
| `cay.isJson(s)` | `cay.json.isJson` | `text` | string | 用 `JSONSerialization` + `.fragmentsAllowed`，`"123"`、`"null"` 都算合法 |
| `cay.json.text(o)` | `cay.json.text` | `text` 或对象 | 任意 | 对象先 `JSON.stringify` 再交给原生；非法返回 `null`；输出**按键排序**（`.sortedKeys`） |
| `cay.json.parse(s)` | `cay.json.parse` | `text` | string | 非法返回 `null`（不抛错） |
| `cay.time(unix, format)` | `cay.time.format` | `unix`, `format` | 秒或毫秒；format 默认 `yyyy-MM-dd HH:mm:ss` | `> 1e10` 视为毫秒自动除 1000；**固定 `Asia/Shanghai` 时区**；非法输入返回空串 |

### 2.6 HTML / 规则类（风险：中）

| JS 方法 | host | 参数 | 取值 / 默认 | 校验与真实行为 |
|---|---|---|---|---|
| `cay.html.select(html, selector, attr)` | `cay.html.select` | `html` | string | 含 `<html` 走完整解析，否则按 body 片段解析 |
| | | `selector` | string | CSS 选择器，交给 SwiftSoup；非法选择器抛「CSS 选择失败」 |
| | | `attr` | string | 默认 `text`；支持 `text`/`html`/`href`/`src` 等，由 `RuleEngine.extractValue` 解释 |
| | | — | — | `href`/`src` 用 `source.baseUrl` 做绝对化 |
| `cay.rule(input, rule)` | `cay.rule.eval` | `input` | 任意 JSONValue | — |
| | | `rule` | string | 规则字符串 | **固定 `allowJS: false`、`ctx` 为空**（`:112-114`）→ `@js:` 无法执行 |

> ⚠️ `cay.rule(x, "@json")`（裸写，无冒号）**不报错，返回字面量 `"@json"`**。因为 `RuleEngine` 对不匹配任何前缀的规则当作常量文本（`RuleEngine.swift:132`）。属设计使然，但极易误用且无提示。

### 2.7 UI / 日志类（风险：低，但有契约缺口）

| JS 方法 | host | 参数 | 取值 / 默认 | 真实行为 |
|---|---|---|---|---|
| `cay.log(...)` / `console.log/info/warn/error/debug(...)` | `cay.log` | `level`, `message` | level ∈ {warn, error, debug}，其他落 info | 多参被 prelude 用空格拼接；对象 `JSON.stringify`；同时写 `CayLog` 文件与调试页内联出口 |
| `cay.webview.open(opts)` | `cay.webview.open` | `url` | 必填，string 或对象 | 缺 `url` 抛错（`WebViewHost.swift:47-49`） |
| | | `title` | 可选 string | 登录页标题 |
| | | `until.cookie.names` | string[] | 非空时才启用等待条件 |
| | | `until.cookie.url` | 可选 string | 缺省用登录页自身地址 |
| | | — | — | 返回 `{url, cookies, html}`（`html` = 最终页面 DOM）；无 UI 宿主（命令行 caycheck）时抛「当前环境不支持网页登录」；无任意 evaluateJavascript 注入接口 |

### 2.8 只读上下文（风险：低）

| JS 属性 | host | 返回 |
|---|---|---|
| `cay.source` | `cay.source.info` | `{id, name, baseUrl}` |
| `cay.login` | `cay.source.login` | 登录表单填写的值（对象） |
| `cay.options` | `cay.source.options` | 用户在书源设置里填的配置（对象） |

---

## 三、传入 JS 的上下文变量（外部可影响）

脚本函数签名是 `fn(ctx)`，`ctx` 由 `RunContext.flattened()`（`Models.swift:617-657`）构造：

| 字段 | 类型 | 来源 | 说明 |
|---|---|---|---|
| `baseUrl` | string | 书源配置 | 相对 URL 的基准 |
| `source` | `{id, name}` | 书源配置 | — |
| `key` | string | **用户搜索词 / 深链参数** | 用户完全可控，最长无限制 |
| `page` | int | 分页调用方 | 从 1 起 |
| `pageIndex` | int | 分页调用方 | 从 0 起 |
| `entry` | object | 探索入口字段 | 来自书源 `explore` 配置 |
| `login` | object | 用户填写 | — |
| `options` | object | 用户填写 | — |
| `store` | object | 本源的持久化快照 | 按书源隔离 |
| `book` | object | 上游结果 | `{id, name, vars, author?, cover?, intro?, kind?, wordCount?, lastChapter?, status?, url?}` |
| `chapter` | object | 上游结果 | `{id, title, isVolume, isVip, vars, info?}` |
| `paragraph` | int | 段评调用方 | 可选 |
| `paragraphKey` | string | 段评调用方 | 可选 |
| `cursor` | string | 段评分页 | 默认空串 |
| `comment` | object | 回复调用方 | 只保证 id / user / 自定义字段 / vars |

**风险**：`key` 直接来自用户输入或 `cay://search?key=` 深链，没有任何转义或长度限制就进入脚本上下文，脚本若直接拼进 URL 就是注入面（这是书源作者的责任，但 App 侧没有强制约束）。

---

## 四、书源 JSON 配置项（导入即生效，外部可传入）

`BookSource`（`Models.swift:247-272`）共 23 个字段：

| 字段 | 类型 | 作用 | 风险 |
|---|---|---|---|
| `cay` | int | 格式版本 | 低 |
| `id` / `name` | string | 标识与显示名 | 缺 id 时按 baseUrl host 生成 |
| `baseUrl` | string | 相对 URL 基准 | **中** — 决定所有请求落到哪台服务器 |
| `group` / `version` / `author` / `comment` / `icon` | string | 元信息 | 低 |
| `enabled` | bool | 是否启用 | 低 |
| `headers` | `[String:String]` | **注入所有脚本请求的公共头** | **高** — 可伪造 UA/Referer，值含 `{{` 时跳过展开 |
| `timeout` | double | 源级超时 | **中** — 无上限校验 |
| `error` | Rule | 错误页识别规则 | 低 |
| `script` | string | **任意 JS 代码，注入执行** | **高** — 导入书源 = 执行代码，这是产品设计前提，但也意味着书源必须可信 |
| `login` | LoginSpec | 登录表单定义 | 中 |
| `options` | `[FormField]` | 用户可配置项 | 中 |
| `search` / `detail` / `toc` / `explore` / `content` | Operation | 五个采集操作（支持 `request` / `list` / `fields` / `parse` / `call` 等） | 中 |
| `comments` | CommentSpec | 段评/本章说配置 | 低 |

---

## 五、测试覆盖情况（实测，非推断）

### 5.1 测试方法

1. **探针书源法**：写 `tests/ApiProbe*.cay.json`，在 `search()` 里逐个调用 `cay.*`，把结果写进日志并作为搜索条目返回。
2. **权威期望值**：哈希/编码的期望值用系统工具独立算出，不靠记忆——
   `md5 -q`、`shasum -a 1/224/256/384/512`、`openssl dgst -sha256 -hmac`、`base64`、`xxd -p`。
3. **执行器**：`tools/caycheck/caycheck search <源文件> --key <词> -v`（与 App 共用同一份 `JSRuntime` / `RuleEngine`）。
4. **UI 侧**：iOS 模拟器真跑 + `simctl io screenshot` 截图取证。

### 5.2 实测结果

| 轮次 | 结果 | 发现 |
|---|---|---|
| 探针 v1 | **43 PASS / 2 FAIL** | `crypto.aes` 参数名是 `input` 而非 `text`（契约只存在于 Swift 实现，文档没写）；两处 FAIL 为探针自身写错 |
| 探针 v2 | 43+ PASS / 1 FAIL | 剩余 FAIL 确认为引擎设计（`@json` 裸写当常量），**不是 bug** |
| 探针 v3 | 查出 1 个真 bug | `cay.json.text(对象)` 返回 `null` → 已修复 |
| toast 端到端 | — | `cay.toast` 已移除，不再作为验收项 |

### 5.3 已覆盖（✅ 通过 / ⚠️ 通过但有缺陷 / ❌ 未测）

| 接口 | 状态 | 覆盖内容 |
|---|---|---|
| `crypto.digest` 全 6 种 | ✅ | md5/sha1/sha224/sha256/sha384/sha512 与 openssl 逐一比对 |
| `crypto.hmac` sha256 | ✅ | 与 `openssl dgst -sha256 -hmac` 比对 |
| `crypto.hmac` md5/sha1/sha512 | ❌ | 未测 |
| `crypto.aes` cbc / ecb 往返 | ✅ | 16 字节 key，加解密互逆 |
| `crypto.aes` gcm 拒绝 | ✅ | 明确抛「不支持 GCM」 |
| `crypto.aes` key 长度校验 | ✅ | 非法长度抛「16/24/32」 |
| `crypto.aes` `ivPrefix` / 各 Encoding 组合 | ❌ | 未测 |
| `encoding.*` / `base64.*` | ✅ | 编码、解码、URL-safe、`toBytes` |
| `unicode.*` / `string.toGBK`→`toUTF8` | ✅ | 往返一致 |
| `bytes.toString` gbk | ✅ | GBK 字节 → 中文正常 |
| `json.isJson` / `parse` / `toString` | ⚠️ | 对象入参曾返回 null，**已修复**；`"null"`/`"123"` 边界已测 |
| `time.format` | ✅ | 秒、毫秒、字符串数字、非法输入 |
| `html.select` | ✅ | 数量、text、href 相对→绝对、外部绝对链接不变、`html` 取内层 |
| `rule.eval` | ⚠️ | JSONPath / `@css` / 管道 / `@json` 裸写的行为已摸清；`@js` 被拒符合设计 |
| `store` | ✅ | set/get/remove 往返、对象值、非 ASCII 键 |
| `store` 超长值 / 并发写 / 磁盘满 | ❌ | 未测 |
| `cookies` | ✅ | set→get 含目标串、remove 后不含 |
| `cookies` 跨域隔离 / 属性解析 | ❌ | 未测 |
| `http.get` | ✅ | 200、body、绝对化后的 `url`、`headers` 对象 |
| `http.post` | ✅ | 200、对象体被序列化 |
| `http.request` | ✅ | 200、带 headers、带 timeout |
| `http.json` | ✅ | 解析出 `data.list` |
| `http` 404 | ✅ | 返回 `status=404` 不抛异常 |
| `http` 空 URL | ✅ | 明确抛错 |
| `http` GET 携带 body 被丢弃 | ❌ | 代码已确认（`HTTPClient.swift:151`），未写探针验证 |
| `http` PUT/DELETE、charset、重定向、超大响应、真实超时、并发 | ❌ | 未测 |
| `webview.open` | ⚠️ | 仅验证「无宿主时明确报错」；**真实 UI 登录链路未测** |
| `toast` | ⚠️ | 端到端已通（截图），但 `type` 参数被忽略，未测 |
| `log` / `console.*` | ✅ | 多参拼接、对象、Error、五种级别 |
| `source` / `login` / `options` | ✅ | 字段值与预期一致 |
| 非法宿主名 | ✅ | `typeof cay.nope` 为 undefined；非 `cay.` 前缀抛错 |
| 传入 `ctx` 各字段 | ⚠️ | 仅间接验证（`ctx.key`、`book.id` 在真实搜索/详情中被读取）；`paragraph`/`cursor`/`comment` 等段评字段未测 |
| 书源 `headers` 注入 | ⚠️ | 代码已读（`JSRuntime.swift:337-340`），未做「注入后服务端是否真的收到」的验证 |
| 书源 `timeout` 生效 | ❌ | 且已发现代码层面 `opts.timeout` 不影响真实请求超时 |

### 5.4 覆盖率估算

- **方法数**：JS 可见约 45 个，已实测约 33 个 → **约 73%**
- **参数维度**：约 60 个参数位，已逐项验证约 38 个 → **约 63%**
- 高风险面（HTTP / store / cookies）只覆盖了正向路径，**异常与边界几乎空白**

---

## 六、已确证的缺陷清单

| # | 缺陷 | 证据 | 影响 | 状态 |
|---|---|---|---|---|
| 1 | `cay.toast` 是哑弹（`toastHandler` 无赋值点） | 全项目 grep 仅 1 处声明 | 脚本提示完全不可见 | **已移除该 API** |
| 2 | `cay.json.text(对象)` 返回 `null` | prelude `String(o)` → `[object Object]` | 常见用法静默失败 | **已修复** |
| 3 | `crypto.aes` 明文参数名是 `input`，文档未写 | `JSRuntime.swift:862` | 按 `text` 传必失败 | 待补文档 |
| 4 | `opts.timeout` 不影响真实请求超时 | `JSRuntime.swift:357` vs `HTTPClient.swift:150` | 脚本以为设了超时，实际仍是全局 20s | **待修** |
| 5 | GET 请求的 body 被静默丢弃 | `HTTPClient.swift:151` | 部分站点需 GET+body，静默失败 | **待修/待确认** |
| 6 | `toast` 的 `type` 参数被忽略 | `JSRuntime.swift:104-107` | 无法区分成功/错误提示 | **待修** |
| 7 | `hmac` 不支持 sha224/sha384，digest 支持 | `:843-849` vs `:821-832` | 能力不一致 | 待确认 |
| 8 | `aes` 的 `iv` 不足 16 字节静默补零 | `:876-879` | 生成错误密文而无提示 | 待确认 |
| 9 | 响应体无大小上限 | `HTTPClient.swift` 无截断逻辑 | 超大响应可能 OOM | **待修** |
| 10 | `store.set` 每次同步全量落盘 | `SourceStore.swift:24` | 连续写卡顿 | 待你拍板 |
| 11 | 无 SSRF 防护 | 无域名白名单 | 书源可打内网 | 设计层面，待评估 |

---

## 七、尚未测试的参数与后续测试计划

### 7.1 未测清单（按优先级）

**P0（高风险，会影响真实站点采集）**
1. `http.request` 的 `charset`（GBK 站点）
2. `http.request` 的 `method`：PUT / DELETE / PATCH
3. `http` 响应大小上限缺失的实际后果（构造 50MB 响应）
4. `http` 真实超时触发（服务端 hang 住）
5. `http` 重定向链（301/302 循环）
6. `headers` 注入是否真的到达服务端（用 `/api/echo` 回显校验）
7. 书源 `timeout` 字段是否生效

**P1（凭据与持久化）**
8. `cookies` 跨域隔离（A 源能否读到 B 源同域 cookie）
9. `cookies` 属性解析（Domain / Path / Expires / Secure / HttpOnly）
10. `store` 超长值（1MB）、并发写、键冲突
11. `webview.open` 真实 UI 登录链路（含 `until.cookie` 等待条件）

**P2（加解密边界）**
12. `hmac` 的 md5 / sha1 / sha512
13. `aes` 的 `ivPrefix` 全流程
14. `aes` 的 `keyEncoding`/`ivEncoding`/`inputEncoding`/`outputEncoding` 各种组合
15. `aes` key 为 24 / 32 字节（AES-192 / AES-256）
16. `aes` IV 不足 16 字节时补零的实际输出与标准实现是否一致

**P3（上下文与边缘）**
17. `ctx.paragraph` / `paragraphKey` / `cursor` / `comment` 在段评链路中的真实取值
18. `key` 含特殊字符（`&`、`#`、`%`、超长 10KB）时的行为
19. `html.select` 非法选择器、超大 HTML（10MB）
20. `time.format` 的 format 非法模式串

### 7.2 执行计划

| 阶段 | 内容 | 产出 |
|---|---|---|
| 第 1 步 | 扩 `mock_server.py`：新增 `/api/echo`（回显 headers/body/method）、`/api/slow`（可控延迟）、`/api/big?size=`（可控大小）、`/api/redirect?n=`（重定向链）、GBK 响应端点 | 可编排的测试服务 |
| 第 2 步 | P0 全部写成 `ApiProbe4.cay.json`，每项一条断言 | 机器可判定的 PASS/FAIL 报告 |
| 第 3 步 | P1 中 cookie 隔离与 store 压力，单独一版探针 | 同上 |
| 第 4 步 | P2 加解密边界，期望值继续用 openssl 独立算 | 同上 |
| 第 5 步 | 缺陷 #4/#5/#6/#9 的修复与回归 | 代码改动 + 回归通过 |
| 第 6 步 | `webview.open` 真实链路（模拟器 + 需人工完成登录） | 截图 |

原则：**每个参数至少一条正向 + 一条边界或异常断言**，结果只认实测输出，不认「看着实现对了」。
