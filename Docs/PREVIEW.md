- 更新检查、下载进度和验证结果集中在「设置 → 通用」，不再弹窗。验证通过后点击「安装并重启」。从旧版升级到本版时仍使用旧版界面。
- 更新应用图标和菜单图标，统一 Shelf、资料库、截图标注、录屏、翻译与设置的字体、间距和深浅色外观。
- 在「设置 → 隐私」新增「忽略疑似验证码」，默认关闭。开启后，单独复制的 4–8 位数字和含验证码的短消息会跳过历史记录，仍可正常粘贴。年份和订单号也可能被跳过。
- 已安装 beta.12 及以后版本的用户可在「检查更新…」中直接升级。

支持 macOS 15 及以上版本，兼容 Apple 芯片和 Intel Mac。此测试版使用项目自签证书，未经 Apple 公证，不含 iCloud 权限。首次安装时，Apple 芯片的 Mac 下载 `-apple-silicon.dmg`，Intel Mac 下载 `-intel.dmg`，双击打开后把 Stash 拖进「应用程序」。可将安装包与 SHA256SUMS-dmg 放在同一目录后运行 `shasum -a 256 -c --ignore-missing SHA256SUMS-dmg` 校验。ZIP 与 SHA256SUMS 供应用内更新和 Homebrew 使用。无需安装证书。安装此版本后，后续预览版可在「检查更新…」中直接安装。

[安装](https://github.com/hedeqiang/stash#安装) · [使用指南](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md)
