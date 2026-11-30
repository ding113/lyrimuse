# Fork 身份：Cantilena

> 本机已经装着上游的 Lyrimuse。这个 Fork 改名之后，可以和它并排安装、并排运行，互不干扰。
>
> 名字取自意大利语 *cantilena*，意思是"如歌的、连绵的旋律线"，对应这次重写的方向：像 Apple Music 那样流动的歌词，加上按音频逐字对齐的时间轴。

## 1. 一整套名字

所有名字只在一处定义：`lyrimuse/Sources/LyrimuseCore/Util/LyrimuseIdentity.swift`。`build.sh` 和 `package.sh` 里的同名变量必须逐字一致。

| 项 | 上游 | Fork |
|---|---|---|
| 显示名 / .app 名 | Lyrimuse | **Cantilena** |
| Bundle ID（同时是 App 自己的 LaunchAgent label、UserDefaults 域） | `me.yudaotor.lyrimuse` | **`io.github.ding113.cantilena`** |
| 引擎的 launchd label | `com.lyrimuse.collector` | `io.github.ding113.cantilena.engine` |
| 引擎进程名（≤16 字节） | `lyrimuse-engine` | `cantilena-engine` |
| 数据目录 | `~/Library/Application Support/me.yudaotor.lyrimuse` | `~/Library/Application Support/io.github.ding113.cantilena` |
| 缓存目录 | `~/Library/Caches/me.yudaotor.lyrimuse` | `~/Library/Caches/io.github.ding113.cantilena` |
| 日志 | `~/Library/Logs/Lyrimuse/lyrimuse.log` | `~/Library/Logs/Cantilena/cantilena.log` |
| URL scheme | `lyrimuse://` | **`cantilena://`**（调试深链也改用它） |
| 安装位置 | `/Applications/Lyrimuse.app` | `/Applications/Cantilena.app` |

Go 引擎通过 App 传来的环境变量拿到同一套值：`LYRIMUSE_APP_BUNDLE_ID`、`LYRIMUSE_CONFIG_DIR`、`LYRIMUSE_CACHE_DIR`、`LYRIMUSE_LOG_FILE`。命令行单独运行引擎时的默认值也改成了 Fork 的，见 `lyrimuse-engine/paths.go`。

**没改的部分**：

- 数据目录里的文件名，比如 `lyrimuse-enrich-cache.json`；
- 日志子系统名、DispatchQueue 标签、Touch Bar 条目 ID，共 170 多处字面量；
- 界面文案里的 "Lyrimuse"。

这些都不影响和上游并存，等渲染重写合并后再统一替换。

## 2. 签名

**签名身份按顺序选**（`build.sh` 开头）：

1. 显式指定的 `LYRIMUSE_SIGN_ID`；
2. 团队 `BHQTZC28AQ` 的 Developer ID Application 证书。本机目前没有；
3. 同团队的 **Apple Development: Haobin Ding**。本机有，现在用的是它，有效期到 2026-12-24；
4. 旧的自签名证书 "Lyrimuse Dev Signing"；
5. ad-hoc。

所有证书都按 SHA-1 选取，因为同一张证书出现在两个钥匙串里时，按名字选会报 ambiguous。

**指定要求（designated requirement）绑定到团队，而不是某一张证书**：

```
identifier "io.github.ding113.cantilena" and anchor apple generic and certificate leaf[subject.OU] = "BHQTZC28AQ"
```

TCC 的授权（自动化、仅系统录音、屏幕录制、辅助功能）记的就是这条要求。所以以后换成 Developer ID 证书、或者开发证书续期，都不用重新授权。

**DMG** 用和 `.app` 同一张证书签名（`package.sh`）。

## 3. 更新与遥测

- **Sparkle**：
  - 更新源和测试版渠道都指向 `ding113/lyrimuse`（`UpdateChannel.repository`），目前那里没有发布版；
  - 自动检查和自动安装都关掉了；
  - 上游的版本不会把 Cantilena 覆盖掉。
  - 以后要发布自己的版本：先生成自己的 EdDSA 密钥，换掉 `SUPublicEDKey`，再把这两个开关打开。
- **遥测**：默认关闭（`np:telemetryEnabled` 默认 false）。上游的统计端点 `telemetry.yudaotor.me` 不该收到改了名的 Fork 的数据。在设置里可以手动打开。

## 4. 数据迁移（2026-11-29 已做）

都是**复制**，不移动，上游 App 的数据原样保留：

- **数据目录**：`rsync` 复制，锁文件不复制，约 21MB。包括 enrich 缓存、歌词正文、导出的歌词、Apple Music 令牌，以及新管线的候选语料 `lyrimuse-lyrics-candidates/`。
- **缓存目录**：约 111MB。
- **偏好设置**：`defaults export me.yudaotor.lyrimuse | defaults import io.github.ding113.cantilena`，共 168 项。另外给 Fork 单独设了 `debug:deepLinks = true`、`np:telemetryEnabled = false`。

存在钥匙串里的凭据不跟着走，钥匙串条目按服务名区分。如果有这类凭据，需要在 Fork 里重新登录一次。

## 5. 第一次启动会弹的系统授权

新的 Bundle ID 对 TCC 来说是一个新 App，下面这些权限都要重新授一次：

- 控制 Music、Spotify 等播放器的"自动化"权限；
- 灵动岛音浪和实时音频偏移校正要用的"仅系统录音"；
- 自适应可读性和截图对比要用的"屏幕录制"；
- 个别功能要用的"辅助功能"。

因为指定要求绑定了团队，授一次之后，以后重装、更新都不会再弹。

## 6. 以后升级到 Developer ID 和公证（可选）

只在本机用的话，Apple Development 签名就够了：本机构建的 DMG 不带隔离属性，Gatekeeper 不拦。要发给别的 Mac 用，需要：

1. **申请 Developer ID Application 证书**，需要团队 Account Holder 操作：
   - 生成私钥和 CSR，例如 `openssl req -new -newkey rsa:2048 -nodes -keyout cantilena-devid.key -out cantilena-devid.csr -subj "/emailAddress=…/CN=Haobin Ding/C=CN"`；
   - 在 developer.apple.com → Certificates → + → Developer ID Application 上传 CSR，下载 .cer；
   - 把私钥和证书导入登录钥匙串。

   导入后，`build.sh` 和 `package.sh` 会自动选用这张证书。
2. **存公证凭据**：`xcrun notarytool store-credentials cantilena-notary --apple-id <Apple ID> --team-id BHQTZC28AQ`，需要 App 专用密码。打包时带上 `LYRIMUSE_NOTARY_PROFILE=cantilena-notary`。
3. **打开 hardened runtime**：给包里所有可执行文件加 `--options runtime --timestamp`，外层 .app 带上 `com.apple.security.automation.apple-events` 权利。这一步 `build.sh` 还没做，做的时候要逐一验证 Sparkle、media-control、nowplaying 动态库能否正常加载。

## 7. 构建与安装

**工具链**：本机的 Command Line Tools 带的是 macOS 27.2 SDK，编不了这个 App。这版 SDK 里，SwiftUI 的 `@State` 变成了宏，实现插件 `SwiftUIMacros` 只随 Xcode 提供，所以会报：

```
external macro implementation type 'SwiftUIMacros.StateMacro' could not be found
```

本机装着 Xcode-beta（27.0），构建时用 `DEVELOPER_DIR` 临时指向它就行，不用改 `xcode-select`，也不需要 sudo：

```sh
export DEVELOPER_DIR=/Applications/Xcode-beta.app/Contents/Developer
# 只出 arm64 包,产物在 lyrimuse/dist/Cantilena-v<版本>-macos.{dmg,zip,tar.xz}
cd lyrimuse && LYRIMUSE_PACKAGE_VARIANTS=arm ./package.sh
# 本机迭代:直接装进 /Applications/Cantilena.app 并重启
cd lyrimuse && ./build.sh
```

Go 引擎不受影响。

## 8. 当前状态（2026-11-29）

**产物**：`lyrimuse/dist/Cantilena-v1.14.0-macos.dmg`，23MB，arm64。另有同名的 .zip、.tar.xz 和符号包。

**签名验证结果**：

- App、引擎、DMG 都由 **Apple Development: Haobin Ding（团队 BHQTZC28AQ）** 签名；
- `codesign --verify --deep --strict` 通过；
- 指定要求为 `identifier "io.github.ding113.cantilena" and anchor apple generic and certificate leaf[subject.OU] = BHQTZC28AQ`；
- `spctl` 评估为 accepted。

**安装与运行**：

- 已装到 `/Applications/Cantilena.app` 并启动；
- 引擎服务 `io.github.ding113.cantilena.engine` 在运行，从自己的数据目录加载了 163 条缓存；
- 上游的 Lyrimuse 照常运行，没有受到影响。

**内容**：这次装的是"上游 1.14.0 + 改名 + 新聚合引擎的命令行"，是干净工作区里的快照。新的歌词引擎（Core Animation 文字和 Metal 背景）做完后，再用同一套流程更新。

**打包时踩过、已修好的坑**：

1. **CLT 编不了 SwiftUI 宏**：改用 `DEVELOPER_DIR` 指向 Xcode-beta，见 §7。
2. **签名悄悄退回 ad-hoc**：`set -o pipefail` 下，证书挑选函数里的 `grep -q` / `awk … exit` 会让上游命令吃 SIGPIPE，整条管道判为失败。已改成先把输出收进变量再判断，`package.sh` 里的签名稳定性检查也一并修了。
3. **检查脚本写死了旧名字**：`scripts/check-release-binaries.sh` 里的引擎名改成 `cantilena-engine`。
