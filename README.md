# <img src="Docs/Media/Stash.png" width="42" alt=""> Stash

[![Build and test](https://github.com/hedeqiang/stash/actions/workflows/check.yml/badge.svg?branch=main)](https://github.com/hedeqiang/stash/actions/workflows/check.yml)
[![MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)

macOS 15+ 菜单栏工具，支持剪贴板历史、截图标注、录屏、OCR 和翻译。

[30 秒演示（MP4）](https://github.com/hedeqiang/stash/raw/refs/heads/main/Docs/Media/Stash.mp4) · [使用指南与快捷键](Docs/GUIDE.md) · [更新日志](CHANGELOG.md)

![Stash 剪贴板历史](Docs/Media/Shelf.png)

## 安装

```sh
brew tap hedeqiang/tap
brew install --cask hedeqiang/tap/stash
```

也可从 [GitHub Releases](https://github.com/hedeqiang/stash/releases) 下载 Apple 芯片或 Intel 版 DMG。测试版使用自签名，未经 Apple 公证，不支持 iCloud 同步。

## 使用

按 **⇧⌘V** 搜索历史，按 **Return** 粘贴。**⌥⌘L** 打开资料库，**⌥⌘I** 忽略下一次复制。

历史默认在本机保留 30 天。「设置 → 隐私」可排除应用或开启[验证码过滤](Docs/GUIDE.md#忽略疑似验证码)。此项默认关闭，开启后可能误判年份和订单号。

[构建与贡献](CONTRIBUTING.md) · [界面规范](Docs/UI-SPEC.md)
