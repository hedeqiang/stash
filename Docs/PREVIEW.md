Stash 是一款 macOS 菜单栏工具。打开右上角取景框即可截图、录屏或翻译。按 ⇧⌘V 搜索剪贴板和截图，按 Return 粘贴回原应用。

**beta.7 改进了窄屏和离线链接卡片。** 复制网址后按 ⇧⌘V，在选中链接时点击底栏「联网加载预览」或按 ⌘R。按空格看大图和摘要。自动联网默认关闭。[查看使用方法与隐私说明](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md#链接卡片)

- [窄屏和复制模式](https://github.com/hedeqiang/stash/blob/main/Docs/Media/LinkCompact.png)也能直接加载网页预览。即使刷新失败，仍可显示和搜索缓存中的内容。
- [同一网站的离线卡片](https://github.com/hedeqiang/stash/blob/main/Docs/Media/LinkRelated.png)保持相同配色，构图随条目变化。没有标题的 GitHub Issue、PR 和讨论会标明仓库、类型和编号。
- 卡片的辅助功能名称会随标题刷新，包含域名，加载和失败时有状态提示。
- 改进了历史库中较早的中文片段和无匹配项的搜索。在「设置 → 通用」中可以检查更新。

**权限拖拽指引**

在首次引导或「设置 → 隐私」中点「打开系统设置」，将置顶小窗里的 Stash.app 拖到屏幕录制或辅助功能列表，手动打开开关。系统不接受拖放时可用「＋」添加。麦克风与摄像头仍按需弹窗，拒绝后可关闭相应选项继续录制。

**这是公开测试版，使用 Stash 项目自行生成的证书签名，未经 Apple 公证。** 支持 macOS 15 及以上版本，含 Apple 芯片和 Intel 两种架构。首次打开可能被 Gatekeeper 拦截。请先核对来源和文件，按 [Apple 的安全说明](https://support.apple.com/zh-cn/102445) 判断是否允许。无需安装或信任随附的证书。

从本页下载 ZIP 与 SHA256SUMS，在同一目录中运行 `shasum -a 256 -c SHA256SUMS`，解压后将 Stash.app 拖入「应用程序」。签名证书的 SHA-256 指纹为 `ab687820a9728dc1f820516ee0502639f2e10f7a736633968c886b48b6875aca`。使用 Homebrew 的安装方式见[项目主页](https://github.com/hedeqiang/stash#开始使用)。

历史默认只保存在本机。首次启动可以选择是否记录剪贴板，截图和模拟粘贴分别需要系统授权。模型翻译、分享和诊断默认关闭。此版本不含 iCloud 授权，更新需手动下载或使用 Homebrew。录制性能受系统负载影响，真实设备录制与跨应用兼容性仍在验证。请先用无敏感内容的示例试用。

[快捷键与隐私说明](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md) · [验收记录](https://github.com/hedeqiang/stash/blob/main/Docs/QA.md) · [反馈问题](https://github.com/hedeqiang/stash/issues/new/choose)
