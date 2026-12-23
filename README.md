<div align="center">
  <img src="Docs/Media/Stash.png" width="76" height="76" alt="Stash 图标">
  <h1>Stash</h1>
  <p><strong>本地优先的开源 macOS 原生菜单栏工具</strong></p>
  <p>将剪贴板历史、截图标注、滚动长图、录屏剪辑、屏幕取字（OCR）与多引擎翻译收进同一个工作台。</p>

  <p>
    <a href="https://github.com/hedeqiang/stash/actions/workflows/check.yml"><img src="https://github.com/hedeqiang/stash/actions/workflows/check.yml/badge.svg?branch=main" alt="Build and test"></a>
    <a href="https://github.com/hedeqiang/stash/releases"><img src="https://img.shields.io/github/v/release/hedeqiang/stash?include_prereleases&label=release" alt="Release"></a>
    <img src="https://img.shields.io/badge/macOS-15%2B-black?logo=apple&logoColor=white" alt="macOS 15+">
    <img src="https://img.shields.io/badge/Swift-6%20%C2%B7%20Zero%20Deps-F05138?logo=swift&logoColor=white" alt="Swift 6 Zero Dependencies">
    <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-blue.svg" alt="MIT License"></a>
  </p>

  <p>
    <a href="#安装">安装</a> ·
    <a href="Docs/GUIDE.md">使用指南与快捷键</a> ·
    <a href="CHANGELOG.md">更新日志</a> ·
    <a href="Docs/UI-SPEC.md">界面规范</a>
  </p>
</div>

https://github.com/user-attachments/assets/a3c65192-c699-4efe-849c-241566677d33

> 按下 **⇧⌘V** 呼出横向 Shelf，直接输入关键词（支持检索截图中的文字），按 **Return** 立即粘贴回原应用。

---

## 核心特性

### 剪贴板历史、Shelf 与资料库
- **全类型收纳**：自动记录文本、代码、链接、截图、录屏、颜色、文件与译文，按应用来源和类型分类。
- **即打即搜与 OCR 检索**：呼出 Shelf 后直接输入即可筛选，支持搜索图片内识别出的文字；支持 **⌘1–⌘9** 直贴、**空格**快速预览、**⌥Return** 纯文本粘贴。
- **固定板与粘贴队列**：将常用素材拖入固定板永久保留；开启队列模式后按顺序点选卡片，随时用 **⌥⌘V** 逐条依次粘贴。
- **离线链接卡片**默认使用本地标题和单色封面。按 **⌘R** 可联网获取网页封面与摘要，缓存仅存于内存。
- **三栏资料库（⌥⌘L）**：按日期归档、支持网格/列表视图、多选批量收藏/整理/入队，以及可组合条件的**智能筛选**。

### 截图、滚动长图与图层标注
- **多种捕获模式**：支持区域（**⇧⌘4**）、窗口（**⇧⌘5**）、全屏（**⇧⌘3**）与自动拼接的**滚动长截图（⇧⌘6）**，选区支持方向键像素微调。
- **即时动作与悬浮贴图**：捕获后可一键复制、保存、OCR 取字、**悬浮置顶（Pin）**或进入标注编辑器。
- **非破坏性图层标注（⌘E）**：支持文字、标注图形与隐私遮挡（含敏感内容遮挡提示），原图与图层保留在本机，支持 1× / 2× 导出。

### 屏幕录制与即时剪辑
- **沿用选区开录（⇧⌘7）**：可直接沿用当前截图选区，可选录制系统声音、麦克风、摄像头画中画与按键提示。
- **内置胶片条裁剪**：停止录制后直接拖动两端或用键盘精调起止点，支持导出 **MP4** 或 **GIF**、调整帧率、去除音轨、保留 2× 分辨率并实时预估文件大小。

### 屏幕取字（OCR）与多引擎翻译
- **本地 Vision OCR（⇧⌘2）**：框选屏幕任意区域，松手即完成文字识别。
- **三种翻译入口**：支持**划词翻译（⌥D）**、**截图翻译（⇧⌘T）**与**输入翻译（⌥⌘T）**，支持一键复制译文、替换选中文字或存入 Shelf。
- **本地与云端引擎自由切换**：默认使用离线运行的 **Apple 系统翻译**；也可按需配置本机 **Ollama**，或 **OpenAI**、**Anthropic**、**DeepSeek** 及任意兼容接口。API 密钥存放于系统钥匙串。

### 界面预览

<details>
<summary>展开查看资料库、截图、划词翻译、翻译与隐私设置截图</summary>

#### 资料库
![Stash 资料库](Docs/Media/Library.png)

#### 区域截图与工具条
![Stash 区域截图](Docs/Media/Capture.png)

#### 划词翻译浮窗
<img src="Docs/Media/Translation.png" width="560" alt="Stash 划词翻译">

#### 翻译与隐私设置
<table>
  <tr>
    <td><img src="Docs/Media/Settings.png" alt="翻译设置"></td>
    <td><img src="Docs/Media/Privacy.png" alt="隐私与权限设置"></td>
  </tr>
</table>

</details>

---

## 安装

需要 **macOS 15.0 或更高版本**，同时提供 Apple 芯片（Apple Silicon）与 Intel 版本。

### Homebrew（推荐）

```sh
brew tap hedeqiang/tap
brew install --cask hedeqiang/tap/stash
```

### 手动下载 DMG

前往 [GitHub Releases](https://github.com/hedeqiang/stash/releases) 下载对应芯片的安装包：
- Apple 芯片 Mac：下载 `*-apple-silicon.dmg`
- Intel Mac：下载 `*-intel.dmg`

双击打开后将 `Stash.app` 拖入「应用程序」文件夹即可。

> [!NOTE]
> 当前测试版使用项目自签证书，**未经 Apple 公证**，且**不支持 iCloud 同步**。首次启动如被系统拦截，请在核对发布页 SHA256 校验和后参考 [Apple 安全说明](https://support.apple.com/zh-cn/102445) 允许打开。安装后，后续预览版支持在应用内自动校验签名并更新（详见[预览版说明](Docs/PREVIEW.md)）。

---

## 快速上手

### 常用快捷键

在「设置 → 快捷键」可自定义组合。若默认截图或录屏快捷键已被占用，点击「使用建议键」可为冲突的默认组合加上 **⌥**。已自定义或停用的快捷键会保留。

| 快捷键 | 功能 |
| --- | --- |
| **⇧⌘V** | 打开或收起 Shelf |
| **⌥⌘V** | 粘贴队首，空队列时取当前预览或活动窗口的选中项 |
| **⌥⌘L** | 打开资料库 |
| **⌥⌘I** | 忽略下一次复制 |
| **⇧⌘4** / **⇧⌘5** / **⇧⌘3** | 区域 / 窗口 / 全屏截图 |
| **⇧⌘6** / **⇧⌘7** | 滚动截图 / 录屏 |
| **⇧⌘2** | 屏幕取字（OCR） |
| **⌥D** / **⇧⌘T** / **⌥⌘T** | 划词翻译 / 截图翻译 / 输入翻译 |

完整快捷键表、粘贴队列与 Shelf 操作技巧请参阅 [使用指南](Docs/GUIDE.md)。

### 系统权限

按需在「设置 → 隐私」中授予权限：
- **屏幕与系统录音**：用于截图、滚动截图、录屏和屏幕取字。
- **辅助功能**：用于自动粘贴回原应用、划词翻译和录屏按键提示（未授权时仍可一键复制后手动 **⌘V**）。
- **麦克风与摄像头**：仅在开启对应录屏选项时请求。

---

## 隐私与数据边界

Stash 默认以本机离线运行为前提设计：

- **本地存储**：历史与媒体文件保存在 `~/Library/Application Support/Stash/`，默认保留 30 天；固定板和收藏条目免于自动清理。
- **敏感内容保护**：自动跳过来源应用标记为保密、临时或自动生成的内容，并默认排除常见密码管理器（密码、钥匙串访问、1Password、Bitwarden、LastPass、Dashlane 等）。
- **随时掌控记录行为**：复制敏感内容前可按 **⌥⌘I** 忽略下一次记录，或在菜单栏暂停记录、在设置中切换为「仅在打开 Shelf 时读取剪贴板」及添加自定义忽略应用。
- **可选验证码过滤**：可在「设置 → 隐私 → 剪贴板历史」开启[忽略疑似验证码](Docs/GUIDE.md#忽略疑似验证码)（默认关闭，开启后会在本机跳过单独复制的 4–8 位数字及含验证提示的短消息，可能误判年份或订单号）。
- **默认零外发**：网页自动预览、第三方模型翻译、自有 S3/R2 私有桶分享与本机诊断计数默认全部关闭；仅「自动检查更新」默认开启（每天最多向 GitHub 查询一次，不附带账号或设备标识）。

详细说明请查阅 [数据与隐私](Docs/GUIDE.md#数据与隐私)。

---

## 开发与构建

Stash 使用纯原生 **Swift 6**、**SwiftUI** 和 **AppKit** 编写，基于系统框架（ScreenCaptureKit、AVFoundation、Vision、Translation、CloudKit、SQLite），**无第三方 Swift 包依赖**。

```text
Sources/
├── Stash/              # 主应用、剪贴板历史、Shelf、资料库、智能筛选与设置
├── StashCapture/       # 截图、滚动拼接、录屏与胶片条裁剪导出
├── StashEditor/        # 非破坏性图层标注编辑器与隐私遮挡
├── StashTranslation/   # Apple 系统翻译与本地/云端模型翻译引擎
├── StashShare/         # 自有 S3/R2 私有桶分享及可选 Cloudflare Worker 短链
├── StashSync/          # CloudKit 同步模块（需带相应权限的签名构建）
└── StashUI/            # 设计系统与深浅色主题组件
```

### 本地构建与测试

需要 Swift 6 工具链与 macOS 15+ SDK，也可直接打开 `Stash.xcodeproj`：

```sh
git clone https://github.com/hedeqiang/stash.git
cd stash

# 构建应用并打开
Scripts/build.sh
open dist/Stash.app

# 运行测试
Scripts/test.sh --no-parallel
node --test Sources/StashShare/Worker/worker.test.mjs
```

---

## 相关文档

- [使用指南与完整快捷键](Docs/GUIDE.md)
- [界面设计规范](Docs/UI-SPEC.md)
- [贡献指南](CONTRIBUTING.md)
- [翻译插件扩展接口](Docs/PLUGINS.md)
- [S3 / R2 私有分享与短链 Worker 部署](Sources/StashShare/Worker/README.md)
- [发布与签名流程](Docs/RELEASE.md)
- [更新日志](CHANGELOG.md)

## 许可证

本项目基于 [MIT License](LICENSE) 开源。
