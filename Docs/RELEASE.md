# Stash 发布手册

本地运行 `Scripts/build.sh` 默认使用临时签名。这个产物用于开发验证。main 分支和拉取请求的每次检查都会生成 Apple 芯片与 Intel 两个临时签名的 DMG，保留 14 天，可在对应 Actions 运行页直接下载，不需要解压。它们不能在应用内更新。正式版由 [release.yml](../.github/workflows/release.yml) 在 macOS 上生成。缺少签名或公证凭据时，流程会停止，不会发布开发版本。

## 自签预览版

[预览工作流](../.github/workflows/preview.yml) 在 GitHub 托管 Mac 上运行，只接受本仓库的 main 分支。GitHub Actions 的 preview 环境只允许 main 部署。两个加密 Secret 分别为 PREVIEW_P12_B64 和 PREVIEW_P12_PASSWORD。前者是加密 PKCS#12 的 Base64 编码，后者是独立生成的密码。仓库只包含 [公开证书](../Resources/PreviewSigning.pem)。更换证书时需同时更新两个 Secret 和公开证书。

先运行验证任务，确认测试、双架构构建、证书比对、签名、权限、压缩包、安装包和 Cask 校验均通过。每个预览版包含 Apple 芯片与 Intel 各一个 DMG 安装包（由 `Scripts/dmg.sh` 从通用应用瘦身后用同一证书重新签名，校验和在 SHA256SUMS-dmg），以及通用 ZIP。应用内更新和 Homebrew 只读取 ZIP 与 SHA256SUMS，后者必须只有一行，beta.12 起的应用依赖这个格式。发布时把 publish 改为 true。发布任务会确保 main 仍指向受测提交。已发布的标签不可复用。

```sh
gh workflow run preview.yml --ref main -f tag=v0.1.0-beta.13 -f publish=false
```

如果 GitHub 在分配 Apple 芯片托管机前就取消了任务，可在上述命令后加 `-f intel=true`，改用 GitHub 的 macOS 26 Intel 托管机。两种机器都先运行测试再构建 arm64 和 x86_64，签名与校验流程相同。重试发布前应确认原任务已结束且标签尚未创建。

GitHub 只在签名步骤将凭据传入临时钥匙串。自 beta.5 起，签名前写入的 PreviewVersion.txt 必须与发布标签去掉 v 后的版本号一致。回读归档时也会核对这个文件。预览包会标记为 prerelease，不占用 Latest。预览包没有 Apple 公证票据，不能用于确认 Developer ID、CloudKit、签名升级或 Gatekeeper 放行。自 beta.12 起，预览版可在应用内更新到更新的预览版：应用以自身签名叶证书的 SHA-1 作为唯一信任锚，校验 SHA256SUMS、签名、包标识、版本号和 PreviewVersion.txt 后原子替换并重启，不经过 Gatekeeper。信任锚从不取自发布信息或网络。更换预览证书后，旧预览版无法在应用内验证新证书签名的版本，用户需手动安装一次。预览版升级到正式版同理，只会打开发布页。分发说明见[预览版说明](PREVIEW.md)。

## 正式发布前

1. 用 `Scripts/test.sh` 和 `node --test Sources/StashShare/Worker/worker.test.mjs` 验证候选提交，检查真机权限、性能和升级结果。
2. 在 `Resources/Info.plist` 中设置三段数字形式的 `CFBundleShortVersionString`，递增 `CFBundleVersion`。标签包含前缀 `v`。预发布标签可以添加 `-alpha.1`、`-beta.1` 或 `-rc.1` 等后缀，数字部分须与应用版本匹配。
3. 新建 GitHub Actions 的 `release` 环境，限制可发布的分支和标签，并为签名环境设置审核。证书和密钥只存环境 Secrets。参阅 [GitHub 的 Apple 签名指南](https://docs.github.com/en/actions/how-tos/deploy/deploy-to-third-party-platforms/sign-xcode-applications)。

| 名称 | 类型 | 值 |
| --- | --- | --- |
| `APPLE_TEAM_ID` | Variable | Apple Developer 团队的十位 ID |
| `DEVELOPER_ID_P12_B64` | Secret | Developer ID Application 证书及私钥导出的加密 PKCS#12，Base64 编码 |
| `DEVELOPER_ID_P12_PASSWORD` | Secret | PKCS#12 导出密码 |
| `NOTARY_API_KEY_B64` | Secret | 可用于公证的 App Store Connect 团队 API 私钥文件，Base64 编码 |
| `NOTARY_KEY_ID` | Secret | 上述 API 密钥 ID |
| `NOTARY_ISSUER` | Secret | 上述团队 API 的签发者 UUID |
| `CLOUD_PROFILE_B64` | 可选 Secret | 允许使用生产 CloudKit 容器的 Developer ID 描述文件，Base64 编码 |
| `PUBLISH_HOMEBREW` | 可选 Variable | 值为 `true` 时，将最新稳定版的校验和与下载地址提交到默认分支的 `Casks/stash.rb` |

CloudKit 版还需为 `com.hedeqiang.stash` 启用 iCloud 与 CloudKit，关联 `iCloud.com.hedeqiang.stash`，将 CloudKit 架构部署至生产，并确认两台 Mac 使用同一账号时能同步。传入描述文件后，发布脚本会检查已打包的文件和容器 entitlement。省略该 Secret 时不应将构建标为已验证支持 iCloud。

## 构建与分发

`Scripts/release.sh preflight v0.1.0` 只做本地标签格式与版本核对，请将示例版本替换为候选版本。将通过验证的提交合入默认分支后，推送对应版本标签将触发正式发布流程。也可在 Actions 手动运行发布工作流并填入现有标签。手动运行不会创建标签。

测试通过后，签名任务在新的临时钥匙串中导入证书并匹配团队，构建 arm64 和 x86_64 通用应用。脚本检查签名、时间戳和加固运行时，使用 [Apple 公证服务](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution) 并将公证票据装订至应用。它重新解压最终 ZIP，检查架构、Gatekeeper 和票据，再次确认远端标签指向已测试提交，最后通过 GitHub CLI 发布。预发布版本会标记为 prerelease，不会成为 Latest 或更新稳定版 Cask。

每次发布包含 `Stash-<version>.zip`、`SHA256SUMS` 和 `stash.rb`。把前两个文件下载至同一目录后运行 `shasum -a 256 -c SHA256SUMS`。安装前检查解压出的应用，运行 `xcrun stapler validate Stash.app` 和 `spctl --assess --type execute --verbose Stash.app`。

如果公证被拒，使用输出的提交 ID 和对应团队身份查看 `xcrun notarytool log`。若发布上传失败，先检查 GitHub 草稿及已有资产。脚本不会覆盖已发布的同名版本。修正应用后应使用新版本和新标签。

## Homebrew

用户安装使用 [hedeqiang/homebrew-tap](https://github.com/hedeqiang/homebrew-tap)。Tap 中的「Sync Stash cask」工作流每 30 分钟检查一次本仓库最新发布的版本（含预览版），下载 ZIP 并按 SHA256SUMS 校验，自行计算校验和后生成并提交 `Casks/stash.rb`。它只使用 Tap 自己的 GITHUB_TOKEN，构建任务无需任何跨仓库写入凭据。发布后想立即同步，可在 Tap 中运行 `gh workflow run stash.yml -R hedeqiang/homebrew-tap`。Cask 内容由 Tap 中的 `.github/scripts/stash-cask.sh` 生成，修改 `Scripts/release.sh` 的 `render_cask` 时需同步修改。Cask 声明了 `auto_updates true`，应用内更新后 Homebrew 不会重复安装。正式版工作流中的可选变量 PUBLISH_HOMEBREW 只控制本源码仓库内的 Cask 副本，不能替代独立 Tap 的更新。

```sh
brew tap hedeqiang/tap
brew install --cask --require-sha hedeqiang/tap/stash
```

升级前先运行 `brew update`，然后执行 `brew upgrade --cask hedeqiang/tap/stash`。
