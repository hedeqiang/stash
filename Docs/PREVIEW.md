Stash 是一款 macOS 菜单栏工具。打开右上角取景框即可截图、录屏或翻译。按 ⇧⌘V 搜索剪贴板和截图，按 Return 粘贴回原应用。

**beta.6 可以直接从链接卡片加载预览。** 按 ⇧⌘V，选中链接后点击底栏的「联网加载预览」或按 ⌘R。按空格查看封面、标题和摘要。可搜索已加载的内容。刷新遇到网络故障时，原有卡片在缓存有效期内仍可用。自动联网默认关闭。[查看操作和隐私说明](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md#链接卡片)

- 粘贴前复核前台应用和剪贴板，避免长按按键重复粘贴。划词翻译不能确认原选区时仅复制译文。
- 区域截图按空格创建选区，用方向键微调，⌥ 方向键调整大小。按 Tab 切换候选窗口，按 ? 查看说明。
- 标注按 ⌘/ 查看快捷键，X 后按 Return 添加实心遮挡，T 后按 Return 添加文字。修复再次编辑文字时内容变空和缩放后标注落在视野外的问题。
- 在「设置 → 通用」可检查更新。确认后打开 GitHub 发布页。

**权限拖拽指引**

在首次引导或「设置 → 隐私」中点「打开系统设置」，将置顶小窗里的 Stash.app 拖到屏幕录制或辅助功能列表，手动打开开关。系统不接受拖放时可用「＋」添加。麦克风与摄像头仍按需弹窗，拒绝后可关闭相应选项继续录制。

**这是公开测试版，使用 Stash 项目自行生成的证书签名，未经 Apple 公证。** 支持 macOS 15 及以上版本，含 Apple 芯片和 Intel 两种架构。首次打开可能被 Gatekeeper 拦截。请先核对来源和文件，按 [Apple 的安全说明](https://support.apple.com/zh-cn/102445) 判断是否允许。无需安装或信任随附的证书。

从本页下载 ZIP 与 SHA256SUMS，在同一目录中运行 `shasum -a 256 -c SHA256SUMS`，解压后将 Stash.app 拖入「应用程序」。签名证书的 SHA-256 指纹为 `ab687820a9728dc1f820516ee0502639f2e10f7a736633968c886b48b6875aca`。使用 Homebrew 的安装方式见[项目主页](https://github.com/hedeqiang/stash#开始使用)。

历史默认只保存在本机。首次启动可以选择是否记录剪贴板，截图和模拟粘贴分别需要系统授权。模型翻译、分享和诊断默认关闭。此版本不含 iCloud 授权，更新需手动下载或使用 Homebrew。录制性能受系统负载影响，真实设备录制与跨应用兼容性仍在验证。请先用无敏感内容的示例试用。

[快捷键与隐私说明](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md) · [验收记录](https://github.com/hedeqiang/stash/blob/main/Docs/QA.md) · [反馈问题](https://github.com/hedeqiang/stash/issues/new/choose)
