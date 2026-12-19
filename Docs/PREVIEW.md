- 翻译卡片点击别处即关闭，可固定、可拖动，去掉了模式切换条和「已发送至…」状态行。
- Shelf 切换应用或桌面时收起，粘贴回到最近使用的应用，输入即搜索支持中文输入法。
- 录屏窗口不再置顶于所有应用，滚动截图可用快捷键完成、Esc 取消，屏幕取字松开鼠标即识别。
- 收藏不再被自动清理，删除固定板前会确认，权限引导和更新提示会自动收起。
- 已安装 beta.12 或 beta.13 的用户可在「检查更新…」中直接升级。

支持 macOS 15 及以上版本，兼容 Apple 芯片和 Intel Mac。此测试版使用项目自签证书，未经 Apple 公证，不含 iCloud 权限。首次安装时，Apple 芯片的 Mac 下载 `-apple-silicon.dmg`，Intel Mac 下载 `-intel.dmg`，双击打开后把 Stash 拖进「应用程序」。可将安装包与 SHA256SUMS-dmg 放在同一目录后运行 `shasum -a 256 -c --ignore-missing SHA256SUMS-dmg` 校验。ZIP 与 SHA256SUMS 供应用内更新和 Homebrew 使用。无需安装证书。安装此版本后，后续预览版可在「检查更新…」中直接安装。

[安装](https://github.com/hedeqiang/stash#安装) · [使用指南](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md)
