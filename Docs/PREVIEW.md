Stash 是一款 macOS 菜单栏工具。打开右上角取景框即可截图、录屏或翻译。按 ⇧⌘V 搜索剪贴板和截图，按 Return 粘贴回原应用。

**模型选择与辅助功能**

- 四个预设使用各自的品牌图标。粘贴密钥到原厂云端地址，或在本机 Ollama 点「选择模型」，即可从服务提供的列表中搜索。变更密钥后，旧候选项会立即清除。[配置方法](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md#选择模型)
- 「启用粘贴」和划词浮窗里的「允许辅助功能…」会直接请求系统授权。每次拖放后都会显示结果并重新检查。如果列表里已有 Stash，直接打开开关。如未接收拖放，点「＋」选择「应用程序」中的 Stash。

**链接卡片和智能筛选**

- [资料库](https://github.com/hedeqiang/stash/blob/main/Docs/Media/LinkList.png)的链接列表显示网页封面、双行标题和域名，选中后可直接阅读和复制摘要。选中链接按 ⌘R 加载网页预览，空格看大图。[自动联网默认关闭](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md#链接卡片)。
- 在「智能筛选」旁点加号，例如把 Safari 的收藏链接存为「稍后阅读」。筛选仅保存在本机，删除规则会保留历史。旧版来源筛选会自动迁移。切换筛选或搜索词后，即使首条结果没变，也会滚回开头。
- [长文翻译](https://github.com/hedeqiang/stash/blob/main/Docs/Media/TranslationLong.png)按选区附近的空间展开，超过可见区域时可滚动。短文保持紧凑。
- 修复删除队首后可能误贴其他内容、再次复制原图时得到标注版、长路径文件定位失败，以及重复列表滚动截图错位的问题。

如果仍在使用 beta.7 或更早版本，建议升级。旧版恢复录屏后可能写入暂停期间迟到的音视频，分享旧录像前请先检查暂停和恢复附近的内容。

**权限拖拽指引**

在首次引导或「设置 → 隐私」中点「打开系统设置」，将置顶小窗里的 Stash.app 拖到屏幕录制或辅助功能列表，手动打开开关。系统不接受拖放时可用「＋」添加。麦克风与摄像头仍按需弹窗，拒绝后可关闭相应选项继续录制。

**这是公开测试版，使用 Stash 项目自行生成的证书签名，未经 Apple 公证。** 支持 macOS 15 及以上版本，含 Apple 芯片和 Intel 两种架构。首次打开可能被 Gatekeeper 拦截。请先核对来源和文件，按 [Apple 的安全说明](https://support.apple.com/zh-cn/102445) 判断是否允许。无需安装或信任随附的证书。

从本页下载 ZIP 与 SHA256SUMS，在同一目录中运行 `shasum -a 256 -c SHA256SUMS`，解压后将 Stash.app 拖入「应用程序」。签名证书的 SHA-256 指纹为 `ab687820a9728dc1f820516ee0502639f2e10f7a736633968c886b48b6875aca`。使用 Homebrew 的安装方式见[项目主页](https://github.com/hedeqiang/stash#开始使用)。

历史默认只保存在本机。首次启动可以选择是否记录剪贴板，截图和模拟粘贴分别需要系统授权。模型翻译、分享和诊断默认关闭。此版本不含 iCloud 授权，更新需手动下载或使用 Homebrew。录制性能受系统负载影响，真实设备录制与跨应用兼容性仍在验证。请先用无敏感内容的示例试用。

[快捷键与隐私说明](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md) · [验收记录](https://github.com/hedeqiang/stash/blob/main/Docs/QA.md) · [反馈问题](https://github.com/hedeqiang/stash/issues/new/choose)
