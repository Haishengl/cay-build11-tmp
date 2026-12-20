# GitHub 私有仓库 + 云端编译 操作指南

> 适用版本：Cay 2.3-22（原生液态玻璃版，部署目标 iOS 26）  
> 目标：在你的 Mac 升不了 Xcode 26 的前提下，用 GitHub 的 macOS 26 runner 编译出带原生 `.glassEffect` 的 IPA。

---

## 0. 先看结论：你要做 3 件事

我这边已经全部准备完毕：

| 准备项           | 状态                                        |
| ------------- | ----------------------------------------- |
| 原生玻璃改造代码      | ✅ 已改（`Sources/UI/CayGlass.swift` 等 6 个文件） |
| 部署目标升 iOS 26  | ✅ 已改（`build.sh` + `Resources/Info.plist`） |
| 云端编译 workflow | ✅ 已写（`.github/workflows/build.yml`）       |
| 本地 git 仓库     | ✅ 已初始化（main 分支、2 次提交、239 个文件、7.7 MB）      |
| 一键推送脚本        | ✅ 已写（`tools/push_to_github.sh`）           |

**剩下需要你做的**：注册 GitHub → 建私有仓库 → 拿 Token → 跑一条命令。

---

## 1. 第一步：注册 / 登录 GitHub

打开 <https://github.com/join> 注册（免费账号即可）。

> 已有账号直接登录 <https://github.com> ，跳到第 2 步。

---

## 2. 第二步：创建私有仓库（网页操作）

1. 打开 <https://github.com/new>
2. **Owner**：选你自己的账号
3. **Repository name**：`cay-build`（名字随意）
4. ⚠️ **Visibility 选 `Private`（私有）** —— 这一步非常关键，见第 8 节
5. 下面三个勾选项**全部不要勾**：
   - ❌ Add a README file
   - ❌ Add .gitignore
   - ❌ Choose a license
6. 点 **Create repository**

> 为什么不勾 README：本地已经有 README 内容时再初始化远端会冲突。  
> 为什么不勾 .gitignore：仓库根目录已经有我写好的 `.gitignore`，会冲突。

建好后 GitHub 会给你一个空仓库页面，正常。

---

## 3. 第三步：生成访问 Token

1. 打开 <https://github.com/settings/tokens/new>  
   （或：右上角头像 → Settings → 最下面 Developer settings → Personal access tokens → Tokens (classic) → Generate new token (classic)）
2. **Note**：随便填，比如 `cay-build`
3. **Expiration**：选 30 days 或 90 days（用完可以再生成）
4. **勾选这两个 scope（必须）**：
   - ✅ `repo` —— 读写私有仓库
   - ✅ `workflow` —— **推 `.github/workflows/` 文件时必须勾**，不勾会在 push 阶段被 GitHub 直接拒绝：  
     `refusing to allow a GitHub App to create or update workflow ... without \`workflows\` permission\`
5. 点 **Generate token**
6. 复制那串 `ghp_xxxxxxxx`（**只显示一次，关掉页面就再也看不到了**）

> ⚠️ 别把这个 Token 存在会同步的笔记 /

这台机器上查到两个历史账号：`FactorCitrus`（4 个公开仓库，主要是 Juyue/Android）和 `Aminark`（55 个公开仓库，`cay-ios` 今天还在更新，还有 Aidoku / SwiftUIX / SwiftFormat 等 Swift 项目）。Cay 是 Swift 写的阅读 app，**你的账号极可能是 `Aminark`**。但别猜——下面的脚本会自动联网核验。

### 大写 C 的问题：不用管

你的仓库叫 `Cay-build`（大写 C）。**GitHub 的仓库路由不区分大小写**，你写 `Cay-build` 或 `cay-build` 都能命中同一个仓库。脚本会用 GitHub 返回的规范名（canonical `full_name`）去推，所以**你按地址栏里显示的原始大小写写就行**。

### 执行

打开终端，粘贴执行（把用户名换成你的）：

```bash
cd /Users/huangchun/WorkBuddy/2026-11-16-15-54-06
chmod +x tools/push_to_github.sh
tools/push_to_github.sh https://github.com/你的用户名/Cay-build
```

回车后会提示 `粘贴 GitHub Token（输入不回显）:`，把第 3 步复制的 `ghp_...` 粘进去，回车。

**脚本会先联网预检**，输出大概是这样：

```
==> 解析结果
    用户名 (owner) : Aminark
    仓库名 (repo)  : Cay-build
==> 联网预检仓库状态…
    ✓ 仓库确认存在：Aminark/Cay-build
    可见性：Private（私有）
    推送权限：有
==> 推送 main 分支到 https://github.com/Aminark/Cay-build
```

预检这一步会当场告诉你三件事：**用户名对不对、仓库是不是私有、你有没有推送权限**。如果报「找不到仓库」，会直接列出三种常见原因，你不用再去猜。

看到 `✔ 推送完成` 就成功了。

> **Token 安全说明**：脚本通过临时的 askpass 传给 git，**不会写进 `.git/config`、不会进系统钥匙串、推送完临时文件立即删除**。你也可以直接在命令行传：
>
> ```bash
> tools/push_to_github.sh https://github.com/Aminark/Cay-build ghp_你的Token
> ```
>
> （这种写法 Token 会留在 shell 历史里，不如交互式安全）

### 如果推送报错

| 报错                                                   | 原因                        | 解决                                       |
| ---------------------------------------------------- | ------------------------- | ---------------------------------------- |
| `refusing to allow ... without workflows permission` | Token 没勾 `workflow` scope | 回第 3 步重新生成，勾上 `workflow`                 |
| `Authentication failed` / `403`                      | Token 贴错、过期或复制时带了空格       | 重新生成 Token，注意首尾别带空格                      |
| `remote origin already exists`                       | 之前连过别的仓库                  | 脚本会自动 `remote remove`，重跑即可               |
| `does not appear to be a git repository`             | 仓库地址写错或没建                 | 核对地址是 `https://github.com/用户名/cay-build` |

---

## 5. 第五步：看编译结果

1. 打开 <https://github.com/你的用户名/cay-build/actions>
2. 页面上会出现一个任务 **「Cay iOS 26 原生玻璃构建」**，黄色转圈就是在编译
3. **首次编译约 15~25 分钟**（要现编 SwiftSoup 静态库 + 整个 App 的 `-O -whole-module-optimization`）
4. 编译完：
   - ✅ 绿色对勾 → 成功
   - ❌ 红色叉 → 编译失败，看下一节

### 下载 IPA

任务页面**最底部** → **Artifacts** → 点击 **`Cay-iOS26-glass-IPA`** → 自动下载一个 ZIP。

解压后就是 `Cay-2.3-22.ipa`（以及 `build-info.txt`，里面有编译器版本信息）。

安装方式跟你之前一样：用自签工具装到真机。因为是 ad-hoc 签名，**必须自签**，不能直接用 Apple 签名。

> 备注：Actions 上传产物默认保留 90 天，到期自动清掉，重新 push 一次就又有。

---

## 6. 编译失败了怎么办

点进失败的任务 → 点红色的那一步（大概率是「编译真机 IPA」）→ 展开日志 → 把**红色报错整段**复制发我。

同时页面底部还有 `Cay-build-logs` 这个 Artifact，里面有完整的 `build-ipa.log` 和 `verify.log`，可以下载后整份发我。

我预判最可能出的错是 `.glassEffect` 的 API 签名细节（因为本机 Xcode 15.2 编不了 iOS 26 API，我一行都没验证过）。这类错误通常是小修，日志一发我就能改，改完再 push 一次就重新编译。

---

## 7. 额度与费用

- 私有仓库的 GitHub Actions 免费额度：**每月 2000 分钟**
- **macOS runner 按 10 倍计费**（免费账号私有仓库），所以一次 macOS 编译约 15 分钟 ≈ 扣 150 分钟
- 即：免费账号一个月大约能编 **13 次**，够用
- 额度用完可以等下个月重置，或者升级 GitHub Pro（学生可申请免费 Pro，能拿到更高额度）

---

## 8. 安全须知（务必看）

**这个仓库里有什么？** Cay 的完整源码，包括你的规则引擎实现（`Sources/Core/RuleEngine.swift`、`CayHighlightRules.swift`、`CayReadingRules.swift`）和高亮规则逻辑。

**因此：**

1. **仓库必须选 Private。** 如果不小心建成了 Public，点 Settings → Danger Zone → Change visibility → Change to private，并且立刻去 <https://github.com/settings/tokens> 吊销那个 Token（否则任何人搜到仓库名就能 clone 你的规则源码）。
2. **推送完成后可以去吊销 Token。** 编译是一次性动作，编完这个 Token 就没用了，吊销掉更安全。想再编译就重新生成一个。
3. 顺手也删掉这个仓库的 Actions 日志/产物：Settings → Actions → General → 勾 "Automatically delete all log files and artifacts"。
4. **`.gitignore` 已经排除了** `build/`、`ipa/`、`.workbuddy/`、`Frameworks/`（64MB 的 JVM 引擎遗留死重量，Cay 已改纯原生引擎用不到），推上去的是干净源码。

---

## 9. 不想上传源码的替代方案

如果你的规则代码不想出本机，另一条路是**借一台装了 Xcode 26 的 Mac**：

- 把 `cay-2.3-22-native-glass-source.zip` 拷过去
- 解压后 `cd Cay && ./build.sh ipa`
- 十几分钟出 IPA，源码全程不离开那台机器

M 系列 Mac 或 2020 年后的 Intel Mac 都可以（Xcode 26 要求 macOS 15+）。

---

## 附：本地仓库现状

```
分支：main
提交：f2eb61a  新增 GitHub 私有仓库推送脚本与操作指南；workflow 加固 Xcode 探测与产物兜底
     47efcd6  Cay 2.3-22：原生液态玻璃改造 + GitHub Actions 云端编译（iOS 26）
文件：239 个
体积：7.7 MB
```

仓库里包含：

```
.github/workflows/build.yml   ← 云端编译流水线（macos-26 runner，自动探测 Xcode 26.x）
Sources/UI/CayGlass.swift     ← 原生玻璃基础层（Cay 三态开关）
Sources/Core/AppTheme.swift   ← 主题新增 4 个玻璃开关字段
build.sh / verify_ipa.sh      ← 构建与自检脚本（已在 workflow 中串好）
tools/push_to_github.sh       ← 一键推送脚本
docs/                         ← 历次改动说明文档
```

规则核心 9 文件一个没动。
