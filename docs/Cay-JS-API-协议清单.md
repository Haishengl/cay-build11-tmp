# Cay JS API 协议清单（cay.* 命名空间）

> 生成时间：2026-12-19
> 依据：内置 JS API 帮助文档与当前工程 `Cay/ReadMain/Core/CayEngine/JSRuntime.swift`、`CayTTS.swift`、`CayTtsSynthesizer.swift` 实读。
> 命名规则：**只把 `java.` 换成 `cay.`，后面函数名与参数不变**。不提供 `java.*`、`org.*`、`Packages.*`。
> 本清单覆盖官方 `jsHelp.md` 全部 72 个函数；朗读源专属 `ruleUrl` 为全局变量，见文末。

## 1. 函数总表

| 函数 | 签名（前缀已替换为 cay.） | 说明 |
|---|---|---|
| `cay.searchBook` | `cay.searchBook(key: String, searchScope: String? = null)` | 调用阅读搜索 |
| `cay.addBook` | `cay.addBook(bookUrl: String)` | 添加书架 |
| `cay.open` | `cay.open(name: String, url: String? = null, title: String? = null, origin: String? = null)` |  |
| `cay.showPhoto` | `cay.showPhoto(src: String)` | 展示图片 |
| `cay.showBrowser` | `cay.showBrowser(url: String, html: String, preloadJs: String? = null, config: String? = null)` |  |
| `cay.copyText` | `cay.copyText(text: String)` |  |
| `cay.upLoginData` | `cay.upLoginData(data: Map<String, String?>?)` |  |
| `cay.reLoginView` | `cay.reLoginView(deltaUp: Boolean = false)` |  |
| `cay.refreshBookInfo` | `cay.refreshBookInfo()` |  |
| `cay.refreshBookToc` | `cay.refreshBookToc()` |  |
| `cay.refreshContent` | `cay.refreshContent()` |  |
| `cay.clearTtsCache` | `cay.clearTtsCache()` |  |
| `cay.refreshExplore` | `cay.refreshExplore()` |  |
| `cay.getString` | `cay.getString(ruleStr: String?, mContent: Any? = null, isUrl: Boolean = false)` | 获取文本/文本列表 |
| `cay.getStringList` | `cay.getStringList(ruleStr: String?, mContent: Any? = null, isUrl: Boolean = false)` | 获取文本/文本列表 |
| `cay.setContent` | `cay.setContent(content: Any?, baseUrl: String? = null):` | 设置解析内容 |
| `cay.getElement` | `cay.getElement(ruleStr: String)` | 获取Element/Element列表 |
| `cay.getElements` | `cay.getElements(ruleStr: String)` | 获取Element/Element列表 |
| `cay.reGetBook` | `cay.reGetBook()` | 重新搜索书籍/重新获取目录url |
| `cay.refreshTocUrl` | `cay.refreshTocUrl()` | 重新搜索书籍/重新获取目录url |
| `cay.get` | `cay.get(key)` | 变量存取 |
| `cay.put` | `cay.put(key, value)` | 变量存取 |
| `cay.toURL` | `cay.toURL(url: String, baseUrl: String? = null): JsURL` | 链接解析链接解析工具 JsURL |
| `cay.getWebViewUA` | `cay.getWebViewUA(): String` | 获取SystemWebView User-Agent |
| `cay.ajax` | `cay.ajax(urlStr, callTimeout: Int? = null): String` | 网络请求 |
| `cay.ajaxAll` | `cay.ajaxAll(urlList: Array<String>, skipRateLimit: Boolean = false): Array<StrResponse>` | 并发访问网络 |
| `cay.ajaxTestAll` | `cay.ajaxTestAll(urlList: Array<String>, timeout: Int, skipRateLimit: Boolean = false): Array<StrResponse>` | 并发访问网络 |
| `cay.connect` | `cay.connect(urlStr, header = null, callTimeout: Int? = null): StrResponse` |  |
| `cay.post` | `cay.post(url: String, body: String, headerMap: Map<String, String>, timeout: Int? = null): Connection.Response` |  |
| `cay.head` | `cay.head(url: String, headerMap: Map<String, String>, timeout: Int? = null): Connection.Response` |  |
| `cay.webView` | `cay.webView(html: String?, url: String?, js: String?, cacheFirst: Boolean = false): String?` |  |
| `cay.webViewGetOverrideUrl` | `cay.webViewGetOverrideUrl(html: String?, url: String?, js: String?, overrideUrlRegex: String, cacheFirst: Boolean = false, delayTime: Long = 0): String?` | 使用webView获取跳转url |
| `cay.startBrowser` | `cay.startBrowser(url: String, title: String, html: String? = null)` | 使用内置浏览器打开链接，可用于获取验证码 手动验证网站防爬 |
| `cay.startBrowserAwait` | `cay.startBrowserAwait(url: String, title: String, refetchAfterSuccess: Boolean = false, html: String? = null): StrResponse` | 使用内置浏览器打开链接，并等待网页结果 .body()获取网页内容 |
| `cay.log` | `cay.log(msg)` | 调试 |
| `cay.logType` | `cay.logType(var)` | 调试 |
| `cay.getVerificationCode` | `cay.getVerificationCode(imageUrl)` | 获取用户输入的验证码 |
| `cay.longToast` | `cay.longToast(msg: Any?)` | 弹窗提示 |
| `cay.toast` | `cay.toast(msg: Any?)` | 弹窗提示 |
| `cay.getReadBookConfig` | `cay.getReadBookConfig(): String` | 获取用户阅读配置 |
| `cay.getReadBookConfigMap` | `cay.getReadBookConfigMap(): Map<String, Any>` | 获取用户阅读配置 |
| `cay.getThemeConfig` | `cay.getThemeConfig(): String` | 获取用户主题配置 |
| `cay.getThemeConfigMap` | `cay.getThemeConfigMap(): Map<String, Any?>` | 获取用户主题配置 |
| `cay.importScript` | `cay.importScript(url)` | 从网络(由cay.cacheFile实现)、本地读取JavaScript文件，导入上下文请手动`eval(String(...))` |
| `cay.cacheFile` | `cay.cacheFile(url)` | 缓存网络文件 |
| `cay.encodeURI` | `cay.encodeURI(str: String, enc: String = "UTF-8")` | URI编码 |
| `cay.base64Decode` | `cay.base64Decode(str: String)` | base64 |
| `cay.base64DecodeToByteArray` | `cay.base64DecodeToByteArray(str: String, flags: Int)` | base64 |
| `cay.base64Encode` | `cay.base64Encode(str: String, flags: Int)` | base64 |
| `cay.strToBytes` | `cay.strToBytes(str: String)` | ByteArray |
| `cay.bytesToStr` | `cay.bytesToStr(bytes: ByteArray)` | ByteArray |
| `cay.hexDecodeToByteArray` | `cay.hexDecodeToByteArray(hex: String)` | Hex |
| `cay.hexDecodeToString` | `cay.hexDecodeToString(hex: String)` | Hex |
| `cay.hexEncodeToString` | `cay.hexEncodeToString(utf8: String)` |  |
| `cay.randomUUID` | `cay.randomUUID()` | 标识id |
| `cay.androidId` | `cay.androidId()` | 标识id |
| `cay.t2s` | `cay.t2s(text: String): String` | 繁简转换 |
| `cay.s2t` | `cay.s2t(text: String): String` | 繁简转换 |
| `cay.timeFormatUTC` | `cay.timeFormatUTC(time: Long, format: String, sh: Int): String?` | 时间格式化 |
| `cay.timeFormat` | `cay.timeFormat(time: Long): String` | 时间格式化 |
| `cay.htmlFormat` | `cay.htmlFormat(str: String): String` | html格式化 |
| `cay.createSymmetricCrypto` | `cay.createSymmetricCrypto(transformation, key, iv)` | 对称加密 |
| `cay.createAsymmetricCrypto` | `cay.createAsymmetricCrypto(transformation)` | 非对称加密 |
| `cay.createSign` | `cay.createSign(algorithm)` | 签名 |
| `cay.digestHex` | `cay.digestHex(data: String, algorithm: String,): String?` | 摘要 |
| `cay.digestBase64Str` | `cay.digestBase64Str(data: String, algorithm: String,): String?` | 摘要 |
| `cay.md5Encode` | `cay.md5Encode(str: String)` | md5 |
| `cay.md5Encode16` | `cay.md5Encode16(str: String)` | md5 |
| `cay.HMacHex` | `cay.HMacHex(data: String, algorithm: String, key: String): String` | HMac |
| `cay.HMacBase64` | `cay.HMacBase64(data: String, algorithm: String, key: String): String` | HMac |
| `cay.openUrl` | `cay.openUrl(url: String, mimeType: String = null)` |  |
| `cay.openVideoPlayer` | `cay.openVideoPlayer(url: String, title: String, isFloat: Boolean = false)` |  |

## 2. 朗读源专属

| 名称 | 形态 | 生效位置 | 说明 |
|---|---|---|---|
| `cay.getResponse()` | 函数 | `loginCheckJs` / URL JS | 重新发起当前请求，返回带 `code()/body()/headers()` 的结果对象 |
| `cay.initUrl()` | 函数 | `loginCheckJs` | 登录信息变更后重新解析 URL |
| `cay.setResponseBase64(b64, contentType)` | 函数 | `loginCheckJs` | 把 base64 解码后替换音频响应体 |
| `cay.ajaxTestAll(urls, timeout, skipRateLimit)` | 函数 | `loginCheckJs` | 并发测速，按 `callTime()` 选最快线路 |
| `cay.webSocket(config)` | 函数 | `@js:` URL 规则 | 声明 WebSocket TTS 会话（配置：`url/headers/send/onMessage/connectTimeout/receiveTimeout/maxAudioBytes/contentType`） |
| `ruleUrl` | 全局变量 | `loginCheckJs` | 当前请求 URL 字符串 |

## 3. 实现边界（源码核对）

- `cay.webView` / `cay.webViewGetOverrideUrl`：走 `SyncWebViewBridge`，必须在非主线程调用；返回 `String`，与主项目既有后台 WebView 共用池。
- `cay.startBrowserAwait`：走 `SourceVerificationCoordinator.presentBrowserAwait`，UI 接管交互后同步恢复；无 UI 宿主返回空 body。
- `cay.searchBook` / `cay.addBook`：前者同步调用当前书源搜索；后者发 `JSBridge_addBook` 领域事件，由 UI 层落书架。
- `cay.createSymmetricCrypto` / `createAsymmetricCrypto` / `createSign`：返回 JS 对象，方法在调用时才发起宿主运算；对称支持 AES/DES/3DES（ECB/CBC + PKCS7），非对称与签名走 RSA/PKCS#1 v1.5。
- `cay.getStringContent` / `getByteArrayContent` / `unArchiveFile` / `unzipFile`：复用工程 `ZipUtility`，相对路径落在 `Application Support/CayState/files`。
- `cay.t2s` / `cay.s2t`：当前不携带转换词典，原样返回，**不臆造映射**。
- TTS `loginCheckJs` 环境与书源 JS 环境是两套独立上下文；两者函数名一致，语义以各自文档为准。
