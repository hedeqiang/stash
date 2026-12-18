# 实施与验证计划

2026-12-18 启动。Stash 使用 SwiftPM 工程和系统框架，目标为 macOS 15+ 的 Apple 芯片和 Intel Mac。主线负责集成，截图与录屏、标注、翻译三个模块可独立开发。每个可验收步骤单独测试、提交、推送。合并功能后再由独立体验者走查。

|阶段|交付内容|验收方法|
|---|---|---|
|M0|MIT、工程、打包、CI、权限边界|干净检出后编译测试，启动菜单栏应用|
|M1|剪贴板、SQLite、Shelf、固定板、队列、快捷键|六类输入、敏感标记、去重、万条检索、粘贴与降级|
|M2|屏幕、窗口、区域与延时截图|多显示器像素与缩放、快捷面板、保存和拖放|
|M3|图层标注、取字、悬浮固定、首次引导|合成图导出再编辑、不可逆打码、拒绝权限后继续使用|
|M4|录屏与滚动截图|音画同步、暂停、裁剪、GIF、长图接缝与失败恢复|
|M5|系统翻译和可选模型服务|三种入口、隐私确认、流式响应、失败回退、历史检索|
|M6|资料库和设置|批量管理、搜索、清理、键盘和中英文走查|
|M7|回归、文档、签名、公证、分发|真机兼容性、性能、稳定性与安装升级验证|
|1.1|私有云同步、限时分享、更多格式及翻译扩展|双机冲突、过期访问、可选服务隔离|

## 验收边界

Alpha 需要剪贴板、截图、标注日常流程实测通过，Beta 还需录屏、滚动截图、翻译和资料库实测。正式版需在支持的系统与架构完成回归，测试崩溃率并验证签名、公证和升级。单元测试只证明自己覆盖的行为。外部账号、物理设备与真实用户样本相关项目须记录实际结果。

## 2026-12-18 实施记录

下表跟踪仓库中可定位的代码和复测入口。实际测试范围与未通过的发布条件统一维护在[验收矩阵](QA.md)，阶段编号不代表已经发版。

|阶段|实现入口|下一项验收|
|---|---|---|
|M0|[Xcode 工程](../Stash.xcodeproj)、[SwiftPM](../Package.swift)、[构建检查](../.github/workflows/check.yml)、[更新验证](../Sources/Stash/Update.swift)|用同一 Developer ID 验证旧版升级与签名错误拦截|
|M1|[剪贴板](../Sources/Stash/Clipboard.swift)、[历史索引](../Sources/Stash/History.swift)、[Shelf](../Sources/Stash/Shelf.swift)、[键盘回归](../Tests/StashTests/KeyboardTests.swift)|检查真实应用焦点、读取授权、输入法与粘贴恢复|
|M2|[捕获入口](../Sources/StashCapture/CaptureController.swift)、[选区](../Sources/StashCapture/Selection.swift)、[快捷面板](../Sources/Stash/Panels.swift)|在混合缩放和全屏空间测遮罩延时和像素坐标|
|M3|[编辑器](../Sources/StashEditor)、[编辑器测试](../Tests/StashEditorTests)、[识别基准](../Tests/StashCaptureTests/CaptureTests.swift)|真机跑通截图、编辑、保存、重开与权限恢复，完成 Alpha 验收|
|M4|[录制与写入](../Sources/StashCapture/LiveRecording.swift)、[长截图](../Sources/StashCapture/ScrollCapture.swift)、[录制测试](../Tests/StashCaptureTests/RecordingTests.swift)|真机长录、音画同步、低磁盘空间和动态网页|
|M5|[翻译模块](../Sources/StashTranslation)、[协议与取消测试](../Tests/StashTranslationTests)、[插件指南](PLUGINS.md)|验证语言包、实际划词与用户配置的兼容模型服务|
|M6|[资料库](../Sources/Stash/Library.swift)、[设置](../Sources/Stash/Settings.swift)、[诊断](../Sources/Stash/Diagnostics.swift)|中英文全键盘与 VoiceOver 实测，完成 Beta 验收|
|M7|[演示](Media/Stash.mp4)、[更新日志](../CHANGELOG.md)、[发布工作流](../.github/workflows/release.yml)、[问题分级](../CONTRIBUTING.md)|收集授权内测样本，完成系统版本、Intel、稳定性、签名、公证、升级与安装回归|
|1.1|[私有同步](../Sources/StashSync)、[临时分享](../Sources/StashShare)、[应用集成](../Sources/Stash/Cloud.swift)|验证实际 CloudKit 双端、私有存储与过期清理。待 1.0 发布数据积累后复盘|

当前采用 Stash 工作名称，最低支持 macOS 15。默认使用本机系统翻译，未捆绑额外模型。公开分发路线选用 GitHub Releases 和可选 Homebrew Cask，未申请 App Store 上架。云分享使用用户自己的私有存储。开发阶段没有开启数据上报或邀请外部测试人员。
