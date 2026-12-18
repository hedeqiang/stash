Stash 是一款 macOS 菜单栏工具。打开右上角取景框即可截图、录屏或翻译。按 ⇧⌘V 搜索剪贴板和截图，按 Return 粘贴回原应用。

**建议使用录屏暂停功能的用户升级至 beta.8。** 旧版在恢复录制后可能写入暂停期间采集、延迟送达的少量音视频。新版在写入前核对采集时间。请在分享旧录像前检查暂停和恢复附近的内容。

**支持浅色界面和跟随系统。** 在「设置 → 通用 → 外观」切换。未设置过外观时保留深色。切换外观不改变标注图片的导出颜色。

- [链接卡片](https://github.com/hedeqiang/stash/blob/main/Docs/Media/LinksLight.png)在深浅界面都能看清站点图标。复制网址后按 ⇧⌘V，选中卡片按 ⌘R 加载网页封面，空格看大图和摘要。自动联网默认关闭。[使用方法和隐私说明](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md#链接卡片)
- 左键菜单增加全屏截图、截图翻译和输入翻译。菜单较高时可以滚动，也可以用方向键选择。
- 暂停记录后可直接在 Shelf 恢复，只记录新复制的内容。小窗口中的新建固定板按钮仍可用。
- 截图和录屏选区在等待画面时准备窗口。显示器布局发生变化时取消选区，避免截取错误的位置。
- 预览版的 iCloud 开关会显示为不可用。私有存储分享可以独立配置。

**权限拖拽指引**

在首次引导或「设置 → 隐私」中点「打开系统设置」，将置顶小窗里的 Stash.app 拖到屏幕录制或辅助功能列表，手动打开开关。系统不接受拖放时可用「＋」添加。麦克风与摄像头仍按需弹窗，拒绝后可关闭相应选项继续录制。

**这是公开测试版，使用 Stash 项目自行生成的证书签名，未经 Apple 公证。** 支持 macOS 15 及以上版本，含 Apple 芯片和 Intel 两种架构。首次打开可能被 Gatekeeper 拦截。请先核对来源和文件，按 [Apple 的安全说明](https://support.apple.com/zh-cn/102445) 判断是否允许。无需安装或信任随附的证书。

从本页下载 ZIP 与 SHA256SUMS，在同一目录中运行 `shasum -a 256 -c SHA256SUMS`，解压后将 Stash.app 拖入「应用程序」。签名证书的 SHA-256 指纹为 `ab687820a9728dc1f820516ee0502639f2e10f7a736633968c886b48b6875aca`。使用 Homebrew 的安装方式见[项目主页](https://github.com/hedeqiang/stash#开始使用)。

历史默认只保存在本机。首次启动可以选择是否记录剪贴板，截图和模拟粘贴分别需要系统授权。模型翻译、分享和诊断默认关闭。此版本不含 iCloud 授权，更新需手动下载或使用 Homebrew。录制性能受系统负载影响，真实设备录制与跨应用兼容性仍在验证。请先用无敏感内容的示例试用。

[快捷键与隐私说明](https://github.com/hedeqiang/stash/blob/main/Docs/GUIDE.md) · [验收记录](https://github.com/hedeqiang/stash/blob/main/Docs/QA.md) · [反馈问题](https://github.com/hedeqiang/stash/issues/new/choose)
