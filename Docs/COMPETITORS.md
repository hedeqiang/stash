# macOS 同类工具核对

2026-12-18 查阅各产品官网、美国区 Mac App Store 与项目仓库。下列金额为美元标价，个人方案按实际付费周期列出。地区、税费和折扣可能影响结账价格。表中只记录公开资料可核实的功能，未对竞品开展速度或识别率实测。

| 产品 | 价格与渠道 | 公开功能和对 Stash 验收的影响 |
| --- | --- | --- |
| CleanShot X | [Basic 一次付费 $35，含一年更新，续更 $19/年。Pro 年付折合 $10/人/月](https://cleanshot.com/pricing) | [滚动截图、标注、录屏和 Studio Mode](https://cleanshot.com/) 已覆盖多种图像处理场景。测试 Stash 应包含长图接缝、快捷面板、重复编辑和导出使用体验。 |
| Paste | [个人版 $3.99/月、$29.99/年或 $89.99 买断，试用 7 天](https://pasteapp.io/pricing) | [可检索的剪贴板历史、固定板、设备间同步、团队共享与本机 AI 工具连接](https://pasteapp.io/)。测试跨类型搜索、固定板和通过键盘回贴的完成成本。 |
| Maccy | [MIT 开源，官网提供免费途径](https://maccy.app/)。[美国区商店 $9.99](https://apps.apple.com/us/app/maccy/id1527619437?mt=12) | 专注键盘检索、本机存储、密码管理器过滤和快捷指令。将忽略应用复制后快速切换前台应用列为隐私回归用例。 |
| Raycast | [个人基础版免费。Pro $10/月或 $96/年，Plus $20/月或 $192/年，Max $50/月或 $480/年](https://www.raycast.com/pricing) | [剪贴板历史支持文字、图片、颜色、链接和固定条目](https://www.raycast.com/core-features/clipboard-history)。价格页另列免费版三个月历史、付费版不限时及翻译能力。检查 Stash 的跨类型检索和独立离线使用。 |
| macOS | 系统内置，无单独购买费用 | [区域、窗口、全屏截图，可直接复制](https://support.apple.com/en-us/102646)。[录屏](https://support.apple.com/en-us/102618) 在 26 起可选择窗口，27 起可选择系统声音。[Spotlight 也能检索剪贴板历史](https://support.apple.com/en-hk/guide/mac-help/mchl40d5b86b/mac)。需在 macOS 15 和较新系统分别验证系统快捷键冲突。 |
| Bob | [美国区免费下载，Bob Pro 内购 $8.99](https://apps.apple.com/us/app/bob-%E7%BF%BB%E8%AF%91%E5%92%8C-ocr-%E5%B7%A5%E5%85%B7/id1630034110?mt=12)。[官方仓库说明软件未开源](https://github.com/ripperhe/Bob) | [划词、截图和输入翻译、翻译历史与收藏、多个服务并行、离线识别和朗读](https://bobtranslate.com/guide/)。原需求调研对翻译历史的判断已过时。应验证 Stash 在同一时间线检索截图、原文和译文的体验。 |
| Easydict | [GitHub 项目可直接下载，GPL-3.0](https://github.com/tisfeng/Easydict)。未查明是否存在额外付费分发渠道 | 项目说明列出多服务对照、系统翻译、Ollama、截图识别和语音等能力，所列 20 多种服务还包括词典、本机模型及命令行工具。Stash 独立实现引擎和界面。 |

## 核对边界

没有实付购买、验证续费条件或核对每个地区的商店内购。未核实第三方翻译服务的按量费用、各产品对所有密码管理器的覆盖范围，以及竞品中相同端到端流程的实操按键数。以上资料不支持“唯一具备此功能”之类的结论。

Stash 的对照任务是截取包含外文的界面，在本机识别和翻译，按原文或译文找回条目，完成打码并将结果粘贴回原应用。各步骤的实测状态见[验收矩阵](QA.md)。
