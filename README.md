# <img src="Docs/Media/Stash.png" width="48" alt=""> Stash

[![Build and test](https://github.com/hedeqiang/stash/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/hedeqiang/stash/actions/workflows/check.yml)
[![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Stash 是一款开源的 macOS 菜单栏工具。截图、录屏、剪贴板历史和译文都能在同一个 Shelf 里找到。按 **⇧⌘V** 打开面板，输入图片里的文字搜索，选中卡片后按 **Return** 粘贴回原应用。

[24 秒界面演示](Docs/Media/Stash.mp4) · [使用指南与快捷键](Docs/GUIDE.md) · [更新日志](CHANGELOG.md) · [验收记录](Docs/QA.md)

![Shelf 展示截图、文本、译文、链接和录屏卡片](Docs/Media/Shelf.png)

## 开始使用

Stash 支持 macOS 15 及以上版本，包括 Apple 芯片和 Intel Mac。预览版使用项目自签证书，未经 Apple 公证，不包含 iCloud 权限。首次打开可能被系统拦截，请先核对签名和校验和，并阅读 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)。无需安装证书。

[下载 0.1.0-beta.8 通用版 ZIP](https://github.com/hedeqiang/stash/releases/download/v0.1.0-beta.8/Stash-0.1.0-beta.8.zip) · [发布页与校验和](https://github.com/hedeqiang/stash/releases/tag/v0.1.0-beta.8) · [预览版说明](Docs/PREVIEW.md)

### 使用 Homebrew

安装前可查看 [Cask 内容](https://github.com/hedeqiang/homebrew-tap/blob/main/Casks/stash.rb)。如果 Homebrew 要求信任非官方包，请在确认内容后，运行 `brew trust --cask hedeqiang/tap/stash`，只授权这个 Cask。

```sh
brew tap hedeqiang/tap
brew install --cask --require-sha hedeqiang/tap/stash
```

已安装的用户可运行 `brew update`，再运行 `brew upgrade --cask hedeqiang/tap/stash`。Homebrew 验证下载文件的 SHA-256。macOS 会另行检查应用的签名和公证状态。

### 从源码构建

在装有 Swift 6 和 macOS 15 或更新 SDK 的 Mac 上运行以下命令。

```sh
git clone https://github.com/hedeqiang/stash.git
cd stash
Scripts/build.sh
open dist/Stash.app
```

也可以用 Xcode 打开 `Stash.xcodeproj`，选择 Stash 方案。构建脚本默认生成当前架构的本机临时签名应用，使用 `UNIVERSAL=1 Scripts/build.sh` 可生成同时含 arm64 和 x86_64 的版本。

想先看示例，可在普通启动前运行 `dist/Stash.app/Contents/MacOS/Stash --demo`。演示使用临时资料库、独立剪贴板和内置翻译样例。取词、截图、录屏及服务设置在演示模式中停用。退出后正常打开应用即可进入首次引导。

## 从截屏到粘贴

1. 在右上角菜单栏点击取景框，选择「区域截图」。右键点击可打开完整操作列表。拖出选区，用方向键微调，按 Return 确认。常用截图组合键可能已由 macOS 占用，可在「设置 → 快捷键」更换。
2. 在截图快捷面板点铅笔标注。图层可重开修改。要分享包含敏感信息的截图，可用实色遮盖并检查最终导出图。
3. 返回目标窗口，按 ⇧⌘V 选中图片，再按 Return 粘贴。未授权辅助功能时，Stash 会复制内容，回到目标应用按 ⌘V 即可。
4. 多次复用的内容可以拖到固定板。要连续填写多个字段，可在 Shelf 打开队列，按顺序点选，再用 ⌥⌘V 逐条粘贴。

| 功能 | 可以做什么 |
| --- | --- |
| 截图和取字 | 区域、窗口、全屏、延时和滚动截图，悬浮固定图片。本机 Vision 识别出的文字可直接搜索。 |
| 标注和导出 | 箭头、形状、文字、编号、裁剪、打码和背景。支持 PNG、JPEG、HEIC、WebP。 |
| 录屏 | 选择画面范围和帧率，选录系统声音、麦克风、摄像头或按键提示。支持暂停、裁剪和 MP4、GIF 导出。 |
| 翻译 | 划词、截图、键入或从历史翻译。默认使用 Apple 翻译，可选兼容 OpenAI 或 Anthropic 协议的模型服务，支持对比和朗读。 |
| [链接卡片](Docs/GUIDE.md#链接卡片) | 显示网页标题、域名和封面。空格看大图与摘要，按 ⌘R 加载或刷新，断网时保留上次的卡片。可按缓存中的网页标题和摘要搜索。复制和粘贴保留原始网址。 |
| 资料库 | 按日期或固定板查找内容。把来源、类型、图片文字和收藏条件组合成[智能筛选](Docs/GUIDE.md#智能筛选)。支持网格、列表、Shift 连选和批量删除。 |

![链接卡片的网页封面和离线显示效果](Docs/Media/Links.png)

在「设置 → 通用 → 外观」切换深色、浅色或跟随系统。查看[浅色链接卡片](Docs/Media/LinksLight.png)、[翻译浮窗](Docs/Media/TranslationLight.png)和[标注窗口](Docs/Media/EditorLight.png)。

![Stash 图层标注编辑器](Docs/Media/Editor.png)

![划词翻译浮窗](Docs/Media/Translation.png)

[首次引导](Docs/Media/Onboarding.png) · [菜单栏](Docs/Media/Menu.png) · [区域截图](Docs/Media/Capture.png) · [截图快捷面板](Docs/Media/QuickActions.png) · [悬浮固定](Docs/Media/Pin.png) · [录屏](Docs/Media/Recording.png) · [资料库](Docs/Media/Library.png) · [翻译设置](Docs/Media/Settings-translate.png) · [双引擎对比](Docs/Media/TranslationCompare.png)

图片和视频来自原生界面的离屏渲染。示例内容、翻译结果和屏幕背景均为合成数据。

## 隐私与权限

- 初次启动可选择是否记录剪贴板。历史和媒体默认保存在 `~/Library/Application Support/Stash/`。默认保留 30 天，固定板条目免于到期清理。可按需读取、暂停、跳过下一次复制或忽略指定应用。
- Stash 跳过标为隐藏或临时的内容。来源应用未标记的密码和验证码仍可能进入历史。标注保留原图和图层，请只分发检查过的导出件。
- 屏幕截图和录制需屏幕录制权限。自动粘贴和划词依赖辅助功能。在首次引导或「设置 → 隐私」中，可将 Stash.app 拖入这两项的系统权限列表，再手动打开开关。[查看拖拽指引](Docs/GUIDE.md#设置系统权限)。麦克风、摄像头按需授权。系统翻译首次使用可能要下载语言包。
- 链接默认使用浏览器提供的标题和本地绘制的封面。手动加载或开启自动预览会访问网页和图片来源，网页摘要和图片仅在内存中缓存。
- 模型翻译、iCloud 同步、分享和诊断默认关闭。开启模型翻译后，原文会发送到你选定的接口。密钥存入钥匙串。iCloud 需要具有相应权限的签名版本。分享使用自己的 S3 或 R2 存储，链接过期后仍需按存储策略清理对象。

## 开发与反馈

原生 Swift、SwiftUI 和 AppKit 工程，使用 ScreenCaptureKit、AVFoundation、Vision、Translation、CloudKit 和 SQLite。应用没有第三方 Swift 包依赖。短链 Worker 是独立可选组件。

```sh
Scripts/test.sh
node --test Sources/StashShare/Worker/worker.test.mjs
Scripts/preview.sh
```

[报告问题](https://github.com/hedeqiang/stash/issues/new/choose)时请使用合成示例，移除真实剪贴板、个人截图、有效链接和凭据。

[贡献指南](CONTRIBUTING.md) · [实施阶段](Docs/ROADMAP.md) · [翻译插件](Docs/PLUGINS.md) · [短链部署](Sources/StashShare/Worker/README.md) · [发布手册](Docs/RELEASE.md) · [MIT 许可证](LICENSE)
