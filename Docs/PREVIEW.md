- Shelf 与资料库各自保留筛选和搜索，固定板内可再按类型筛选。资料库支持批量操作，详情按类型显示内容。
- 录屏结束页可在胶片条上裁剪，导出时可选帧率、去除音频和 2× 尺寸并预估大小。截图工具条进入录屏沿用当前选区。
- 标注文字直接在画布上输入，撤销不再切换工具。截图翻译按 Return 只复制译文，输入翻译保留输入框。
- 翻译服务设置更顺手，显示发送去向、缺少密钥等状态。设置新增「关于」页和忽略应用列表，系统权限提示支持中文。
- 应用图标改为石墨色底、米白取景框和陶土色圆点，更安静。
- 预览版可在应用内下载更新，显示下载进度，校验签名证书与版本后替换并重启。新增每日自动检查更新，可跳过某个版本。

支持 macOS 15 及以上版本，兼容 Apple 芯片和 Intel Mac。此测试版使用项目自签证书，未经 Apple 公证，不含 iCloud 权限。首次安装时，Apple 芯片的 Mac 下载 `-apple-silicon.dmg`，Intel Mac 下载 `-intel.dmg`，双击打开后把 Stash 拖进「应用程序」。可将安装包与 SHA256SUMS-dmg 放在同一目录后运行 `shasum -a 256 -c --ignore-missing SHA256SUMS-dmg` 校验。ZIP 与 SHA256SUMS 供应用内更新和 Homebrew 使用。无需安装证书。安装此版本后，后续预览版可在「检查更新…」中直接安装。

[安装](https://github.com/hedeqiang/stash#安装) · [使用指南](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md)
