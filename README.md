# <img src="Docs/Media/Stash.png" width="42" alt=""> Stash

[![Build and test](https://github.com/hedeqiang/stash/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/hedeqiang/stash/actions/workflows/check.yml)
[![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

macOS 菜单栏工具，集成剪贴板历史、截图标注、录屏、OCR 和翻译。按 **⇧⌘V** 搜索历史，按 **Return** 粘贴回原应用。

![Stash 剪贴板](Docs/Media/Shelf.png)

## 安装

支持 macOS 15 及以上版本，兼容 Apple 芯片和 Intel Mac。

```sh
brew tap hedeqiang/tap
brew install --cask hedeqiang/tap/stash
```

也可从 [GitHub Releases](https://github.com/hedeqiang/stash/releases) 下载安装包：Apple 芯片的 Mac 选 `-apple-silicon.dmg`，Intel Mac 选 `-intel.dmg`。双击打开后把 Stash 拖进「应用程序」即可，不用解压。不确定芯片类型时，可在苹果菜单 >「关于本机」中查看。测试版使用项目自签证书，未经 Apple 公证，不支持 iCloud 同步。首次启动可能被 macOS 拦截，请核对来源和校验和后参考 [Apple 的安全说明](https://support.apple.com/zh-cn/102445)。

## 使用

| 快捷键 | 功能 |
| --- | --- |
| ⇧⌘V | 剪贴板、链接预览、固定板与粘贴队列 |
| ⇧⌘4 / ⇧⌘6 / ⇧⌘7 | 区域截图、滚动截图、录屏 |
| ⇧⌘2 | 屏幕取字 |
| ⌥D / ⇧⌘T / ⌥⌘T | 划词、截图、输入翻译 |
| ⌥⌘L | 资料库 |

快捷键冲突可在「设置 → 快捷键」中修改。截图和录屏需要屏幕录制权限，自动粘贴和划词需要辅助功能权限。[权限设置与完整快捷键](Docs/GUIDE.md)

历史默认保存在本机。网页联网预览、第三方模型翻译和文件分享默认关闭。未标记为敏感内容的密码仍可能被记录，可在设置中排除来源应用。

## 构建

使用 Swift 6 和 macOS 15 或更新的 SDK，也可直接打开 `Stash.xcodeproj`。

```sh
git clone https://github.com/hedeqiang/stash.git
cd stash
Scripts/build.sh
open dist/Stash.app
```

[贡献指南](CONTRIBUTING.md) · [更新日志](CHANGELOG.md) · [MIT 许可证](LICENSE)
