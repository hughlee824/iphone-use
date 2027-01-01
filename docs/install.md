# iPhone-use 发布包安装

> CLI 与插件独立发布；可用版本及兼容性以 [GitHub Releases](https://github.com/HughLee824/iphone-use/releases) 和实际包内容为准。本文描述当前源码对应的安装流程，不改写旧包内的 README 或资产。


iPhone-use 为外部 agent 提供真实 iPhone 的观察和操作能力。本包同时提供标准模式（截图 + 原生 HID）与 Runner 模式（XCTest）。普通用户先用标准模式，无需 Runner 签名或 setup；配套预编译 iOS Runner 供选择 Runner 模式的开发者在本机重签，不编译源码。

本文也作为安装包内的独立 README；下方包含首次连接与观察步骤。延伸文档位于源码仓库的 `docs/`，未随安装包提供。外部 Agent 插件为可选接入，首次 CLI 操作不依赖插件；接入方法见源码仓库的 `docs/first-task.md` 和 `docs/plugins.md`。

## 前置条件

- 完整 Xcode，已选为当前开发工具链。
- USB 连接且已信任 Mac 的 iPhone，开启 Developer Mode 并保持解锁。
- **标准模式**：当前适配器要求 macOS 27 / iOS 27，已测 Apple Silicon、Xcode 27 和 iPhone 12 Pro；不需要开发签名。
- **仅 Runner 模式**：Keychain 中可用的 Apple Development 证书及对应私钥，以及授权该证书、iPhone 和 Runner bundle ID 的 iOS development profile。

Runner 当前验收范围见源码仓库的 `docs/testing.md`。免费 Personal Team 的首次配置与续签尚未验收。

## 手动安装：Release 安装包或候选包

从[最新稳定版](https://github.com/hughlee824/iphone-use/releases/latest)下载同一版本的 macOS 安装包 `.tar.gz` 和校验文件 `.tar.gz.sha256`。如需指定版本，请在 [GitHub Releases](https://github.com/hughlee824/iphone-use/releases) 中选择对应的发布记录。验收草稿或本地候选包时，从同一草稿或候选包提供者取得这两个文件。将它们放在新的空目录，把下方的 `VERSION_FROM_SUPPLIED_FILENAME` 替换为实际文件名中的版本号，再校验并解压。

```sh
IPHONE_USE_VERSION='VERSION_FROM_SUPPLIED_FILENAME'
IPHONE_USE_PACKAGE="iphone-use-${IPHONE_USE_VERSION}-macos-arm64"
(
  set -e
  test ! -e "$IPHONE_USE_PACKAGE"
  shasum -a 256 -c "${IPHONE_USE_PACKAGE}.tar.gz.sha256"
  tar -xzf "${IPHONE_USE_PACKAGE}.tar.gz"
)
```

仅在校验显示 `OK` 且解压成功后继续。校验失败时向提供者重新取得文件，不运行包中的文件。GitHub 自动生成的 Source code 压缩包是源码，不是这里的预编译安装包。

可以将解压后的完整目录放在任意位置，把其中的 `bin` 加入 PATH。下面使用用户目录，安装前确保目标版本目录尚不存在：

```sh
IPHONE_USE_DEST="$HOME/.local/share/iphone-use/releases/$IPHONE_USE_VERSION"
(
  set -e
  test ! -e "$IPHONE_USE_DEST"
  mkdir -p "$HOME/.local/share/iphone-use/releases" "$HOME/.local/bin"
  mv "$IPHONE_USE_PACKAGE" "$IPHONE_USE_DEST"
  ln -sfn "$IPHONE_USE_DEST/bin/iphone-use" "$HOME/.local/bin/iphone-use"
)
export PATH="$HOME/.local/bin:$PATH"
iphone-use --version
```

把 `export PATH="$HOME/.local/bin:$PATH"` 加到 shell 配置（zsh 通常为 `~/.zshrc`），以便新终端使用。切换 Homebrew 与手动安装时，用 `command -v iphone-use` 核对实际入口。必须保留整个包的 `bin` 与 `libexec` 相对位置，不能只复制一个可执行文件。

包内包含项目 MIT 许可证、Swift ArgumentParser 许可证及版本/源码提交信息。当前 Mac CLI 使用 ad-hoc 签名，未做 Developer ID 签名或公证。此前候选的验证记录不能代替当前包的验收；检查对应 Release 说明中的源码提交、包摘要，以及宿主检查与真机验证的实际范围。浏览器下载的系统隔离/首次运行仍未验收，不建议通过删除隔离标记或关闭系统保护绕过它。

源码开发者使用 Xcode 27，在 checkout 中运行 `swift build`，使用 `.build/debug/iphone-use`。标准模式不需要构建 Runner；源码 Runner 流程见源码仓库的 `docs/onboarding.md`“源码开发入口”。

## 连接前检查

```sh
command -v iphone-use
iphone-use --version
iphone-use connect --help
xcode-select -p
xcrun --find devicectl
iphone-use config get mode
iphone-use devices
```

确认当前 CLI 支持 `--mode standard|runner`。完整 Xcode 需完成首次安装并在 Settings → Locations 中选定；独立 Command Line Tools 不够。若当前 shell 设置了 `DEVELOPER_DIR`，它会覆盖默认工具链，需核对是否指向预期 Xcode。上面的查询不启动会话、Runner 或媒体流，`config get mode` 不创建配置。工具和设备列表查询成功也不等于设备已解锁、媒体空闲或控制就绪。

## 首次连接：标准模式

```sh
iphone-use devices
export IOS_UDID='DEVICE_ID_FROM_DEVICES'
iphone-use config get mode
iphone-use connect --device "$IOS_UDID" --mode standard
export SESSION='SESSION_FROM_CONNECT'
iphone-use --session "$SESSION" observe
# 打开返回的 PNG，选择可见按钮；按本次观察的 screen_points 将 PNG 选点换算成屏幕点，不能直接传像素。
iphone-use --session "$SESSION" tap OBSERVATION_ID --x POINT_X --y POINT_Y --observe
# 读取新 PNG，确认预期变化后断开。
iphone-use --session "$SESSION" disconnect
```

示例中的设备、会话、观察 ID 和坐标都必须替换为当前真实值。`--x/--y` 接收屏幕点：`x = screen.x + pixelX × screen.width / imageWidth`，y 同理，尺寸来自本次观察；不能固定除以 3，也不能直接传缩放预览坐标。新用户省略 `--mode` 时默认 standard；旧配置可能保留 runner。单次 `--mode` 不改默认值，需要持久选择时使用 `iphone-use config set mode standard`，保存在 `~/.iphone-use/config.json`。标准模式不安装或启动 Runner，不使用已有签名准备记录，也不隐式切换到 XCTest。

通过配套客户端或本机交互式终端新建 Standard 或 Runner 会话时，CLI 默认在后台预热预览。支持自动开窗的 CLI 默认在 Mac 本机桌面上为会话自己启动的预览打开只读窗口。关窗后采集继续。连接时加 `--no-viewer` 可只关闭窗口，加 `--no-prewarm-preview` 可同时跳过预热和开窗。借用已有连接或独立预览时保持原状。

如需浏览器预览，运行 `iphone-use --session "$SESSION" preview`。显式启动后预览独立于会话，原会话的自动窗口退出。看完用 `iphone-use --session "$SESSION" preview --stop` 停止自己启动的预览。详见源码仓库的 `docs/local-preview.md`。

标准模式在预览就绪时可以用全尺寸新帧观察，未就绪时直接请求原生截图。显式请求图像比较时才从原观察的图源重新取图。脚本可用 `connect --prewarm-preview` 显式启用预热。详见[本地预览](local-preview.md)和[动作前截图来源](screen-guard.md#标准模式的动作前截图来源)。

触控与键盘注册均无需视频流。预览或录屏时若遇到 `native_media_busy`，请检查 Device Hub 等客户端是否占用媒体流。释放自己占用的资源后，按返回的 `recovery` 处理；需要重连时只断开自己的会话，不关闭他人的全部媒体会话，也不自动重放原动作。解锁、信任和系统授权仍需用户在设备上完成。

连接返回 `ok:true` 仍需检查 `result.controlAvailable=true`；若为 false，读取 `controlErrorCode`、`controlError` 和 `recovery`，关闭本次会话后解决原因，再显式连接。不要通过运行 Runner setup 修复标准模式的媒体占用或设备授权问题。常见情况按下表处理；完整排错说明见源码仓库的 `docs/onboarding.md`。

| 返回结果 | 下一步 |
| --- | --- |
| `xcode_unavailable` / `xcode_license_required` | 选择完整 Xcode、检查 `DEVELOPER_DIR`，自行完成首次安装或许可提示，再查询 `devices`。 |
| `device_not_paired` / `developer_mode_disabled` / `device_locked` | 在 iPhone 完成对应信任、Developer Mode 或解锁步骤，再连接。 |
| `native_device_unavailable` | 检查设备 ID、USB 和授权提示；缺失设备信息不等于权限拒绝。 |
| `native_media_busy` | 自行结束其他客户端对该设备的控制或录屏会话，按返回的 `recovery` 恢复；重新观察后再选择动作，不自动重放。 |
| `runner_start_failed` | 查看返回的日志及手机上的实际 XCTest 授权提示，不能仅凭超时判断原因。 |
| 动作结果 `unknown` | 先观察并检查实际效果，不自动重复输入。 |

## 可选：Runner 签名与连接

```sh
iphone-use setup --device "$IOS_UDID"
iphone-use connect --device "$IOS_UDID" --mode runner
```

`setup` 不更改默认模式。需要默认使用 Runner 时运行 `iphone-use config set mode runner`。Runner 可使用截图及可用元素引用；更多参数见安装仓库的 `docs/onboarding.md` 和 `docs/actions.md`。

setup 自动发现 Xcode 缓存中的有效 development profile。有歧义时使用 `--team` 或 `--identity`（开发证书的 SHA-1）；外部 profile 可用 `--profile /path/to/development.mobileprovision`。默认手机 App bundle ID 为 `com.iphone-use.runner.xctrunner`；需要使用自己的标识时，添加 `--bundle-id com.example.iphone-use.xctrunner`，以后会保存复用。

profile 可按 Apple 的[开发 profile 流程](https://developer.apple.com/help/account/provisioning-profiles/create-a-development-provisioning-profile)准备。setup 不登录 Apple、不创建证书/profile，也不修改账号资源。

准备状态保存在 `~/Library/Application Support/iphone-use`，私钥仍在 Keychain。setup 返回 `compiled:false`，并在设备握手、截图采集与正常退出成功后才保存记录。截图验证不代表业务任务已经通过验收。

## 升级和卸载

升级前先结束录屏并断开活跃会话。CLI 与 Runner 随同一个完整发布包升级。

**官网脚本安装**：首次运行脚本会安装最新稳定版；重复运行时若发现新版，只显示当前版本、可用版本和升级命令。准备好切换版本时执行：

```sh
iphone-use upgrade
iphone-use --version
```

如果已安装的旧 CLI 没有 `upgrade` 子命令，使用官网脚本提示的一次性命令：

```sh
curl -fsSL https://iphone-use.com/install.sh | /bin/sh -s -- --upgrade
```

两种升级入口都使用官网安装器，校验新包后才切换命令入口，并保留旧版本目录。

**Homebrew 安装**：`iphone-use upgrade` 会提示使用 Homebrew。按 Tap 提供的版本升级：

```sh
brew update
brew upgrade iphone-use
iphone-use --version
```

手动安装用户按上述流程校验新版本、安装到新的版本目录，再切换软链接。保留旧版本目录可以回退；不要将新旧包文件混合。

### 升级时的连接处理

支持升级清理的官网安装器在切换入口前检查旧连接。Homebrew 和手动安装在新版首次 `connect`、启动预览或执行 `setup` 时补查。即使关闭预览，`setup` 也需要建立临时连接来验证安装。仅运行 `--version` 不会断开连接。自动检查只用于能核对发布包的正式版。

- 先检查所有可发现的会话、采集进程和预览服务，再依次关闭较旧且支持安全退出的进程。控制会话或预览将关闭时，终端会提示。升级后重新连接并获取新的观察。相同版本的连接保留。普通建连可以并行，升级清理与建连互斥。若提示忙碌，等待正在进行的操作结束后重试。复用时仍会核对进程版本。
- 遇到正在执行的动作，等它完成再重试。录屏先用 `record-stop` 收尾，待恢复的剪贴板先用 `text-finish` 处理。使用自定义状态目录时，在原目录下断开连接。不能确认归属或释放结果时停止升级，不强杀进程。已断开的会话不会自动恢复。
- 如果断开时进程异常退出，重试会核对同一次请求的退出记录。遇到 `upgrade_cleanup_unconfirmed` 时，先按错误提示检查对应的 `exit.json`。仅在人工确认旧进程已退出、相关连接已释放且剪贴板已恢复后，才可将提示中的 `upgrade-pending.json` 移到其他私有目录留存，再重试。
- 从缺少安全退出协议的旧版升级时，如仍有连接，按提示先用 `sessions` 找到会话并 `disconnect --session SESSION`，用 `preview --device UDID --stop` 停止独立预览。旧采集进程可能还需空闲约 10 分钟才退出。旧网页服务可用 `preview-service-stop --port PORT` 关闭。官网安装器检查失败会保留原入口，Homebrew 已切换的二进制不会回滚。

仅 Runner 模式：若 Runner 内容改变、profile 到期或文件被改动，connect 会明确要求重新 setup。在 Xcode 更新签名资料后重跑 setup；无需寻找 `.xctestrun`。不要将包含个人 provisioning profile 的本机准备目录上传到公开 issue。

卸载前断开会话。Homebrew 用户运行 `brew uninstall iphone-use`；手动安装用户删除自己创建的入口软链接及版本目录。卸载 CLI 会保留 `~/Library/Application Support/iphone-use` 中的设备准备状态和手机上的 Runner；需要完全移除时，再删除该状态目录并在 iPhone 上卸载 iPhone-use Runner。模式偏好单独位于 `~/.iphone-use/config.json`，卸载不会自动删除。标准模式没有 Runner 准备产物。不会删除 Keychain 证书或 Xcode 的签名资料。

## GitHub Releases、Homebrew 与插件

[GitHub Releases](https://github.com/HughLee824/iphone-use/releases) 的公开发布状态决定普通用户能否下载；草稿存在不代表已经发布。GitHub 自动生成的源码归档不包含预编译 CLI/Runner，不能替代本指南的安装包。

Homebrew 用户运行 `brew install HughLee824/tap/iphone-use`，升级时以 [Tap](https://github.com/HughLee824/homebrew-tap) 实际提供的稳定版为准。Homebrew 安装不编译源码、不执行 setup、不接触 iPhone。

### 插件渠道

CLI 安装包包含配套的 Runner。插件和通用 skill 共用版本号，独立于 CLI 发布。发布页上的 `iphone-use-plugin-<version>.zip` 文件名标明插件版本。安装或升级后，请按[环境检查说明](plugins.md#先检查环境)确认 CLI 兼容性。

Codex 和 Claude Code 从 Git marketplace 安装，DeepSeek Harness 可安装 `dsh-iphone-use`，Cursor 和 OpenCode 使用 `iphone-use-skill`。升级 CLI 不会自动更新插件或 skill。需要更新时，请按客户端的方式单独升级，再新开会话。新旧插件不要同时启用，避免同一手机任务匹配到两套操作说明。

二进制编译下限为 Apple Silicon / macOS 15，不能据此推断标准模式支持旧系统；标准模式当前仍要求上述 27 环境。发布流程见源码仓库的 `docs/release-setup.md`。
