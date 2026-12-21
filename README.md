# <img src="Docs/Media/Stash.png" width="42" alt=""> Stash

[![Build and test](https://github.com/hedeqiang/stash/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/hedeqiang/stash/actions/workflows/check.yml)
[![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

Stash 是一款开源的 macOS 菜单栏工具。按 **⇧⌘V** 找回复制过的文字、链接、截图和译文，输入关键词搜索，按 **Return** 粘贴回原应用。

[**观看 30 秒中文演示**](Docs/Media/Stash.mp4) · [下载 MP4](https://github.com/hedeqiang/stash/raw/refs/heads/main/Docs/Media/Stash.mp4) · [使用指南](Docs/GUIDE.md) · [更新日志](CHANGELOG.md)

[![深色 Shelf 展示截图、文字、译文、颜色和链接。点按查看演示视频。](Docs/Media/Shelf.png)](Docs/Media/Stash.mp4)

视频从按顺序粘贴多条内容开始，接着展示资料库多选、截图标注、录屏和译文对比。从第 24 秒起，可以看到如何跳过一次复制和开启验证码过滤。画面使用 `main` 分支的原生界面与示例数据，已发布版本可能有所不同。

[浅色 Shelf](Docs/Media/Shelf-Light.png) · [资料库](Docs/Media/Library.png) · [菜单栏](Docs/Media/Menu.png) · [翻译](Docs/Media/Translation.png) · [隐私设置](Docs/Media/Privacy.png)

## 安装

支持 macOS 15 及以上版本，兼容 Apple 芯片和 Intel Mac。

```sh
brew tap hedeqiang/tap
brew install --cask hedeqiang/tap/stash
```

也可从 [GitHub Releases](https://github.com/hedeqiang/stash/releases) 下载安装包。Apple 芯片的 Mac 选 `-apple-silicon.dmg`，Intel Mac 选 `-intel.dmg`。双击打开后把 Stash 拖进「应用程序」即可，不用解压。不确定芯片类型时，可在苹果菜单 >「关于本机」中查看。测试版使用项目自签证书，未经 Apple 公证，不支持 iCloud 同步。首次启动可能被 macOS 拦截，请核对来源和校验和后参考 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)。

## 使用

| 快捷键 | 功能 |
| --- | --- |
| ⇧⌘V | 打开 Shelf，搜索文字、链接和图片中的文字 |
| ⌥⌘V | 按顺序粘贴队首 |
| ⌥⌘I | 忽略下一次复制 |
| ⇧⌘4 / ⇧⌘6 / ⇧⌘7 | 区域截图、滚动截图、录屏 |
| ⇧⌘2 | 屏幕取字 |
| ⌥D / ⇧⌘T / ⌥⌘T | 划词、截图、输入翻译 |
| ⌥⌘L | 资料库 |

快捷键冲突可在「设置 → 快捷键」中修改。截图和录屏需要屏幕录制权限，自动粘贴和划词需要辅助功能权限。[权限设置与完整快捷键](Docs/GUIDE.md) · [界面设计规范](Docs/UI-SPEC.md)

## 哪些内容会进入历史？

历史默认保存在本机，保留 30 天。Stash 跳过标记为保密、临时或自动生成的内容，并默认排除常见密码管理器。未标记的密码仍可能被记录。

- 复制前按 **⌥⌘I** 可跳过下一次记录，仍可用 **⌘V** 正常粘贴。
- 在「设置 → 隐私 → 剪贴板历史」中开启 **忽略疑似验证码**。此项默认关闭。开启后会跳过单独复制的 4–8 位数字和带验证码提示的短消息，年份和订单号也可能被跳过。
- 在「设置 → 隐私 → 忽略的应用」中添加来源应用，可排除该应用的复制记录。

这些规则不会清除已有历史。网页自动预览、第三方翻译和文件分享默认关闭。[查看识别范围与数据说明](Docs/GUIDE.md#数据与隐私)

## 构建

使用 Swift 6 和 macOS 15 或更新的 SDK，也可直接打开 `Stash.xcodeproj`。

```sh
git clone https://github.com/hedeqiang/stash.git
cd stash
Scripts/build.sh
open dist/Stash.app
```

运行 `Scripts/demo-video.sh` 可用本机生成的示例界面重新渲染演示视频，无需读取系统剪贴板或录制桌面。

[贡献指南](CONTRIBUTING.md) · [更新日志](CHANGELOG.md) · [MIT 许可证](LICENSE)
