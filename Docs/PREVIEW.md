- 发布页新增 Apple 芯片与 Intel 各自的 DMG 安装包，双击打开后把 Stash 拖进「应用程序」即可，不用解压。
- Homebrew 中的 Stash 标记为可自行更新，应用内更新后 `brew upgrade` 不会重复安装。Tap 会在新版本发布后自动同步。
- 已安装 beta.12 的用户可在「检查更新…」中直接升级到此版本，无需重新下载。

支持 macOS 15 及以上版本，兼容 Apple 芯片和 Intel Mac。此测试版使用项目自签证书，未经 Apple 公证，不含 iCloud 权限。首次安装时，Apple 芯片的 Mac 下载 `-apple-silicon.dmg`，Intel Mac 下载 `-intel.dmg`，双击打开后把 Stash 拖进「应用程序」。可将安装包与 SHA256SUMS-dmg 放在同一目录后运行 `shasum -a 256 -c --ignore-missing SHA256SUMS-dmg` 校验。ZIP 与 SHA256SUMS 供应用内更新和 Homebrew 使用。无需安装证书。安装此版本后，后续预览版可在「检查更新…」中直接安装。

[安装](https://github.com/hedeqiang/stash#安装) · [使用指南](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md)
