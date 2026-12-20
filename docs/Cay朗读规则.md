# Cay 朗读规则（Cay TTS v1）

> 本文档按 `Sources/Core/ReadAloud.swift` 的真实实现整理，与代码一一对应。
> 与书源规则（`docs/Cay书源规则.md`）同属 Cay 自有协议，但两者互不通用。

---

## 0. 一句话区别

- **书源**（`.cay`）负责「取文字」：搜索 / 详情 / 目录 / 正文。
- **朗读源**（`.cav`）负责「把文字变成声音」：拼请求 → 拿音频 → 播。

两者运行时互不依赖：书源里的正文文本，交给朗读源去念。

---

## 1. 文件与导入

| 项 | 值 |
|---|---|
| 扩展名 | **`.cav`**（不是 `.caytts`） |
| UTI | `io.github.qimooo.cay.cav` |
| 容器 | **纯密文，无明文文件头**（文件里不含任何可读标识） |
| 加密 | AES-256-GCM，密钥 = `SHA256(seed)`，AAD = 类型魔数 + 版本字节 |
| 密文结构 | `nonce(12B) + ciphertext + tag(16B)` |

**域隔离**：书源 / 朗读源 / 主题包 / 高亮规则**各用不同种子**派生的密钥。
把一份书源改名成 `.cav` 导入，AES-GCM 认证直接失败并被拒，
不会解出一段看似合法的内容再报含糊的错。

**导入是严格入口**：只认 Cay 加密容器，**明文 JSON 一律拒绝**（改名成 `.cav` 也进不来）。
剪贴板 / URL 是文本通道，无文件容器，走 `cay:1` 字段校验。

**顶层结构**（解封后的 JSON）三种都接受：

```jsonc
{ "sources": [ { ... }, { ... } ] }   // ① 带 sources 数组的对象
[ { ... }, { ... } ]                  // ② 直接是数组
{ ... }                               // ③ 单个源
```

---

## 2. 字段

### 2.1 必填

| 字段 | 类型 | 说明 |
|---|---|---|
| `cay` | Int | 协议号，**必须等于 1**。缺失或不等于 1 → 整条拒绝 |
| `name` | String | 显示名，不能为空 |
| `url` | String | TTS 请求地址规则，见 §3 |

> App 内导入一律要求 `cay: 1`。命令行校验真实源时可以放宽（`decodeList(_:requireProtocol:)`），
> 但那只是本地核对用的口子，App 里不认外来 JSON。

### 2.2 可选

| 字段 | 类型 | 默认 | 说明 |
|---|---|---|---|
| `id` | String | `"tts-" + name` | 为空时按名字生成 |
| `contentType` | String | 无 | 响应 Content-Type 校验正则，例如 `audio/(mpeg\|wav)`。不匹配 → 报「响应类型不符」 |
| `concurrentRate` | Int | 无 | 请求限流，单位毫秒 |
| `enabledCookieJar` | Bool | 无 | 是否启用 Cookie 持久化 |
| `header` | [String:String] | 空 | 自定义请求头 |
| `loginCheckJs` | String | 无 | **响应后处理脚本**：每次 HTTP 响应后执行，可把 JSON 响应换成 base64 音频 |
| `jsLib` | String | 无 | **公共 JS 函数库**，在所有 JS 执行前预加载 |
| `loginUi` | String | 无 | 配置界面定义（JSON 数组字符串），控件类型：`select` / `text` / `toggle` / `button` |
| `values` | [String:String] | 空 | 配置界面里用户填的值（对应 `loginInfo`） |
| `enabled` | Bool | `true` | 是否启用 |

### 2.3 最小可用示例

```json
{
  "cay": 1,
  "name": "示例 TTS",
  "url": "https://api.example.com/tts?text={{speakText}}&speed={{speakSpeed}}"
}
```

---

## 3. URL 规则：三种写法

### 3.1 GET 模板

```
https://api.x.com/tts?text={{speakText}}&speed={{speakSpeed}}
```

### 3.2 POST 形式（逗号 + JSON 配置）

```
https://api.x.com/tts,{"method":"POST","body":"…","headers":{…}}
```

- 逗号后允许有空白：真实源里有 `http://tts.baidu.com/text2audio ,{…}` 这种写法。
- 分隔点取**第一个**能让后缀整体解析成 JSON 对象的逗号（body 自身可能含逗号）。
- `body` 两种形态：
  - **字符串** → 原始文本（表单 / form-urlencoded）
  - **对象/数组** → JSON body
- 只要有 `body`，方法自动从 GET 变 POST。
- 没写 `Content-Type` 时自动补：JSON body → `application/json`；
  文本 body → `application/x-www-form-urlencoded`。

### 3.3 JS 规则

`url` 以 `@js:` 开头，脚本最后一个表达式的值就是最终 URL，
也可以返回 `url,{JSON}`（URL + 请求配置一起给）。

```
@js:return "https://api.x.com/tts?text=" + encodeURIComponent(speakText)
```

---

## 4. 模板变量与替换规则

| 变量 | 在 URL 里 | 在 body 里 |
|---|---|---|
| `{{speakText}}` | **百分号编码** | JSON body 做 **JSON 转义**；文本 body **原样替换** |
| `{{speakSpeed}}` | 整数 | 整数 |
| `{{其它表达式}}` | **JS 求值，结果不再编码** | JS 求值 |

**为什么 URL 里不再编码**：真实源写的是 `t={{encodeURIComponent(speakText)}}`，
如果 Cay 再编码一次就成了双重编码。同理文本 body 里是
`{{cay.encodeURI(cay.encodeURI(speakText))}}` —— 编码由规则自己负责。

**JSON body（对象/数组）**：递归替换每个字符串值，替换完交给 `JSONSerialization` 序列化，
引号 / 换行自动转义。

---

## 5. JS 环境

每次求值新建一个 `JSContext`，全局注入：

| 名字 | 类型 | 说明 |
|---|---|---|
| `speakText` | String | 待朗读文本 |
| `speakSpeed` | Int | 语速 |
| `source` | Object | `source.getLoginInfoMap()` → 配置界面填的键值对（`values`） |
| `cay` | Object | 见 5.1 |
| `java` | Object | 见 5.2（兼容旧源，语义与 `cay.*` 对应项一致） |
| `log(msg)` | Function | 写进 Cay 日志（`CayLog.info("tts", …)`） |

### 5.1 `cay` 对象

**唯一命名规则：与旧 `java.*` 一一对应，转换只需换前缀（`java.` → `cay.`）。**

| 成员 | 说明 | 旧 java 对应 |
|---|---|---|
| `cay.log(msg)` | 写 Cay 日志 | `java.log` |
| `cay.md5Encode(s)` | MD5，输出小写十六进制 | `java.md5Encode` |
| `cay.sha1Encode(s)` | SHA-1 | `java.sha1Encode` |
| `cay.sha256Encode(s)` | SHA-256 | `java.sha256Encode` |
| `cay.base64Encode(s)` | UTF-8 → base64 | `java.base64Encode` |
| `cay.encodeURI(s)` | 保留 `A-Za-z0-9-._*`，空格转 `+` | `java.encodeURI` |
| `cay.encodeURIComponent(s)` | 保留 `A-Za-z0-9-._`，空格转 `%20` | `java.encodeURIComponent` |

> **不再提供 `java` 对象** —— 旧源必须先按上表换成 `cay.*` 才能用。
> 函数名与语义保持不变，统一使用 `cay.*` 命名空间。
> JS 自带的全局 `encodeURI` / `encodeURIComponent` 仍在（标准语义）。

### 5.2 `jsLib` 与 `loginCheckJs`

- **`jsLib`**：在**所有** JS 执行之前预加载的公共函数库。执行失败 → 报「jsLib 执行失败：…」。
- **`loginCheckJs`**：每次 HTTP 响应后执行。用来把 JSON 响应（如 `{"data":"<base64>"}`）
  换成音频字节。

---

## 6. 响应处理

1. **Content-Type 校验**：填了 `contentType` 就必须匹配（正则），否则报「响应类型不符：期望 X，实际 Y」。
2. **取音频**：
   - 直接是音频 → 直接用；
   - 是 JSON → 按 `loginCheckJs` 处理；没有脚本时在常见字段里找 base64 音频。
3. **限流**：`concurrentRate` 毫秒。

---

## 7. 存储与导出

| 项 | 键 |
|---|---|
| 朗读源列表 | `cay.tts.sources.v1` |
| 当前选中 | `cay.tts.selected.v1` |

**导出**：每个源单独封成 `CAYTTS1` 容器，容器字节 **base64** 后复制到剪贴板，
一条一段，用换行 + `---` + 换行分隔（`"\n---\n"`）。
**剪贴板导入**：逐段 base64 → 必须能通过 `TtsExportCipher.isEncrypted` → 解封 → 严格解码。

---

## 8. 常见坑清单

| 坑 | 说明 |
|---|---|
| 明文 JSON 导入 | 不接受。必须用 Cay 导出的 `.cav`（或剪贴板里的容器 base64） |
| `cay` 字段缺失 | 整条拒绝，报「第 N 条不是 Cay TTS 源（缺少或不等于 cay: 1）」 |
| 双重编码 | `{{speakText}}` 在 URL 里已经编码过，别再自己 `encodeURIComponent` |
| JSON body 被撑破 | 用 JSON body 时 `{{speakText}}` 会自动转义；用文本 body 则原样替换，自己负责转义 |
| `contentType` 写太死 | 正则只写 `audio/` 会拒掉 `application/octet-stream` 这类返回 |
| `jsLib` 抛异常 | 整个源都用不了（jsLib 在所有 JS 执行前预加载） |

---

## 9. 与书源的关系

- 朗读源**不执行**搜索/详情/目录规则，只接收「一段纯文本」。
- 朗读源**不能**替换书源；两者是并列的两个独立插件。
- 朗读源的 JS 环境与书源完全不同：书源用 `cay.*` 命名空间（33 个宿主函数），
  朗读源用 `speakText` / `speakSpeed` / `source` / `java` / `log` 这套全局变量。

---

## 10. 版本与兼容

- 协议号 `cay: 1`。字段只增不删不换义；新增字段一律可选，老源继续能读。
- 容器魔数 `CAYTTS1` 与其他 Cay 格式域隔离，各自可独立演进。
