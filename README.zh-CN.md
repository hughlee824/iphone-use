<h1>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="assets/brand/iphone-use-wordmark-dark.svg">
    <img src="assets/brand/iphone-use-wordmark.svg" alt="iPhone-use" width="420">
  </picture>
</h1>

**为操作真实 iPhone 的 AI agent 提供眼睛和手。**

[English](README.md) · **简体中文**

[![CI](https://github.com/hughlee824/iphone-use/actions/workflows/ci.yml/badge.svg)](https://github.com/hughlee824/iphone-use/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue.svg)](LICENSE)
[![Swift](https://img.shields.io/badge/Swift-6.0%2B-F05138.svg)](Package.swift)

iPhone-use 是让 Codex、Claude Code 等 AI Agent 操作真实 iPhone 的开源 macOS 命令行工具。它提供设备观察与操作，Agent 负责理解任务、规划动作并核对结果。

Agent 需要在 Mac 上执行本地命令并读取 PNG 图片。设备控制在本地执行；客户端仍可能将截图和界面文字发送给模型，详见[隐私与数据流](docs/privacy.zh-CN.md)。默认在本机短期保留关键截图和 AX，可[配置留存并在断开后导出诊断包](docs/diagnostics.md)。

[网站](https://iphone-use.com) · [首个 iPhone 任务](docs/first-task.md) · [客户端插件](docs/plugins.md) · [命令概览](#命令概览) · [文档导航](#文档导航)

本文档对应当前源码。请用 `iphone-use --version` 查看已安装的版本，结合命令的 `--help` 和[对应版本的发布说明](https://github.com/hughlee824/iphone-use/releases)确认支持范围。

## 控制模式

| | standard | runner |
| --- | --- | --- |
| 观察 | 截图；可用 [AX 观察](docs/standard-ax.md) | 截图与可用辅助功能元素 |
| 操作 | 原生 HID | XCTest Runner |
| Runner 安装与开发签名 | 不需要 | 需要 |

从 standard 开始，通过截图操作手机，无需准备 Runner。需要 XCTest 和可用元素引用时选择 runner。两种模式都需要完整 Xcode、设备信任、开发者模式和解锁；具体环境见下方快速开始及[模式配置](docs/control-modes.md)。

## 为什么选择 iPhone-use？

- **同时观察画面与界面结构。** 两种模式都返回截图；Runner 和 standard AXP 提供可用 AX 元素，可用 `inspect` 展开或搜索缓存快照。standard 连接时尝试启用设备级 AX 自动化暴露；清理时尝试显式关闭，并报告是否获确认。见[生命周期与清理边界](docs/standard-ax.md#session-owned-automation-enhancement)。
- **操作真实 App。** 发现已安装 App、切换前台、点击、滑动、拖动、编辑文本，以及发送 Return。
- **跨命令复用设备会话。** 独立 CLI 调用共享同一个 Mac 宿主及所选控制连接。`connect` 管理启动，`disconnect` 或空闲到期释放会话。
- **明确动作执行状态。** 区分 `completed`、`not_dispatched` 和 `unknown`。点击与滑动在派发前校验画面，输入动作在执行后检测帧稳定。
- **精简的原生技术栈。** 使用 Swift、自写原生桥接及 Apple 设备工具；选择 Runner 模式时运行薄 XCTest Runner。运行时控制及 standard AX 均无需 Python、Node.js、WebDriverAgent、`iproxy` 或 `pymobiledevice3`。

## 快速开始

在 Apple Silicon Mac 上任选一种安装方式。CLI 和 Agent 配置好后，直接跳到[安装后首次使用](#安装后首次使用)。

### 让 Agent 安装

把下面的提示词发给这台 Mac 上的 Agent：

```text
按 https://iphone-use.com/setup.md 安装并验证 iPhone-use。
```

### 手动安装

**1. 安装 CLI。** 在终端运行安装命令。如果安装器提示设置 PATH，先按提示操作，再检查 CLI 的路径和版本。

```sh
curl -fsSL https://iphone-use.com/install.sh | /bin/sh
```

```sh
command -v iphone-use
iphone-use --version
```

再次运行安装脚本时，如果有新版，脚本会显示升级命令。官网安装的 CLI 可在断开活跃会话后运行 `iphone-use upgrade`。旧版 CLI 可使用脚本提示的兼容命令。

也可以用 Homebrew 安装，或下载并校验[最新稳定版 CLI 安装包](https://github.com/hughlee824/iphone-use/releases/latest)。源码开发者可运行 `swift build` 并使用 `.build/debug/iphone-use`。使用本地候选包时，保留完整目录并将 `bin` 加入 PATH。详见[安装与升级说明](docs/install.md)。

**2. 配置 Agent。** 只用命令行时可以跳过这一步。插件和通用技能共用版本号，独立于 CLI 更新。请按[客户端接入说明](#agent-接入约定)安装，核对 [CLI 兼容性](docs/plugins.md#先检查环境)，更新后新开会话。

### 安装后首次使用

任选一种方式完成安装后，用 USB 连接 iPhone，在手机上信任这台 Mac，开启开发者模式并保持解锁。标准模式需要完整 Xcode，当前适配 macOS 27 / iOS 27，已在 Apple Silicon、Xcode 27 和 iPhone 12 Pro 上测试。只有 Runner 模式需要开发签名和 Runner setup。

**让 Agent 跑第一个任务。** 在客户端调用 iPhone-use 技能，然后发送：

> 请用标准模式打开我 iPhone 上的“设置”，进入“通用”。读取一张新截图，确认已经到达该页面，保持所有设置不变，然后断开你创建的会话。

如果更想在终端亲自操作 iPhone，可以直接使用下面的命令。

#### 1. 准备并连接

```sh
xcrun --find devicectl
iphone-use devices
export IOS_UDID="DEVICE_ID_FROM_DEVICES"
iphone-use connect --device "$IOS_UDID" --mode standard
```

`--mode standard` 只选择这次连接。新用户省略它时也默认 standard；已有偏好或有效旧 Runner 准备状态可能保留 runner。使用 `iphone-use config set mode standard` 保存默认值，后续可省略 `--mode`。

发送输入前必须确认 `result.controlAvailable=true`；只有 `ok:true` 可能只是观察会话。不可控时读取 `controlErrorCode`、`controlError` 和 `recovery`，关闭本次会话，解决原因后再显式连接。完整 Xcode 选择、设备授权和媒体占用的处理见[首次检查](docs/install.md)。标准模式的这些问题不需要 Runner setup。

#### 2. 观察、操作、验证

在手机上打开一个适合测试的无害页面，保存 connect 返回的会话：

```sh
export SESSION="SESSION_FROM_CONNECT"
iphone-use --session "$SESSION" observe
```

用读图工具打开返回的 PNG。标准模式会返回截图观察 ID（例如 `o1`）；如果观察结果中有 AX 引用，可用它们查看元素信息或指定操作目标。根据当前图片选择可见按钮，命令接收**屏幕点坐标**：将原 PNG 中的选点按本次观察的 `screen_points` 矩形换算。例如 `x = screen.x + pixelX × screen.width / imageWidth`，y 同理；不能直接传截图像素或缩放预览坐标，也不能固定除以 3。下方占位符必须替换：

```sh
iphone-use --session "$SESSION" tap OBSERVATION_ID --x POINT_X --y POINT_Y --observe
# 读取新截图，确认预期页面或计数变化。
iphone-use --session "$SESSION" disconnect
```

动作回执和截图路径不是成功证明。下一次动作使用新观察；结果 unknown 时先观察，禁止自动重放。开发验收使用普通 Probe，控制其他已安装 App 不要求安装 Probe。

#### 可选：使用 Runner

需要 XCTest 与可用元素引用的开发者可以选择 Runner。完整发布包使用已有 Apple Development 证书和匹配 profile 重签：

```sh
iphone-use setup --device "$IOS_UDID"
iphone-use connect --device "$IOS_UDID" --mode runner
```

`setup` 不改默认模式；需要持久使用 Runner 时运行 `iphone-use config set mode runner`。源码开发者按[签名入口](docs/onboarding.md#源码开发入口)运行 `build-runner`，显式安装返回的已签名 Runner App 后，再使用返回的 `.xctestrun` 连接。普通 connect 不会自动安装。Runner 观察可在支持的动作中使用 `oN:eN`；两种模式的操作及文字语义以支持字段和[动作契约](docs/actions.md)为准。

源码检查与真机验收范围见[测试指南](docs/testing.md)。

真实 App 评测任务和运行方法见 [iphone-use-benchmark](https://github.com/hughlee824/iphone-use-benchmark)。

## 命令概览

使用 `iphone-use --help` 或 `iphone-use <command> --help` 查看全部参数。会话命令采用 `iphone-use --session "$SESSION" <command>`。

| 命令 | 用途 |
| --- | --- |
| `devices` | 列出 CoreDevice 已知设备及其原生连接状态。 |
| `setup --device ID` | 为设备重签并验证发布包内的 Runner。 |
| `build-runner` | 从源码构建已签名 Runner，返回 `.xctestrun` 路径。 |
| `connect --device ID` | 启动会话，可用 `--idle-timeout 60m` 调整空闲时限。 |
| `status` | 检查会话健康状态和剩余空闲时间，不续期。 |
| `apps [--query TEXT]` | 按名称或 bundle ID 查找已安装 App，使用 `nextOffset` 继续分页。 |
| `open BUNDLE_ID` | 启动或激活已安装 App。 |
| `home oN [--observe]` | 使用当前观察 ID 请求返回主屏幕。画面变化不阻止派发，执行后需核对结果。 |
| `observe` | 采集 PNG 和紧凑 AX 文本，生成新引用。 |
| `inspect REF [--query TEXT]` | 读取或搜索缓存观察及其子树。 |
| `tap REF` | 点击元素；也可传观察 ID 并指定 `--x X --y Y`。 |
| `swipe REF --direction up` | 滑动元素，也支持明确端点、速度和按住时长。 |
| `type oN --text TEXT` / `press oN --key KEY` | 标准模式向当前焦点发送文字或按键。用 [batch](docs/actions.md#预先确定的步骤) 一次调用就能依次点击和输入。 |
| `focus REF` / `type REF --text TEXT` / `press REF --key KEY` | Runner 使用元素引用，显式聚焦后输入。详见[编辑流程](docs/runner-actions.md)和[支持的按键](docs/runner-editing-keys.md)。 |
| `disconnect` | 等待已接收命令完成并清理会话。 |

坐标单位为**屏幕点**，不是截图像素。滑动方向表示手指移动方向。文本输入不会自动提交，需要时单独调用 `press`。文本限制、拖动参数与示例见[动作接口](docs/actions.md)。

自动输入优先使用虚拟键盘，可在已有的美式英语和简体拼音之间切换。整框替换可能使用 [AX 写入并重打一个原字符](docs/actions.md)，此时撤销可能无法找回原文。遇到不支持的文字时可能改用粘贴。**粘贴默认会覆盖 iPhone 剪贴板。** 详见[剪贴板隐私与可选保留方式](docs/privacy.zh-CN.md)。

## 本地实时预览

Standard 和 Runner 均支持 Mac 只读窗口和浏览器预览，共用原生视频流，无需 Device Hub。

预览按 `productType` 精确匹配外观：保留 iPhone 11–16 系列 23 个机型的官方素材；已覆盖的 17 / Air、18 Pro / Pro Max 等机型使用独立绘制的参数化外框。缺失素材和未知机型使用自绘外框，已删除纯画面切换；保留横竖屏，已删除全屏按钮。Debug 构建在有官方素材时提供外观对比按钮，Release 构建隐藏该按钮；页面跟随系统明暗模式，切换外观时保持视频尺寸与中心不变。已支持的 33 个精确标识均有自绘开孔参数，按对应官方 PNG 或公开尺寸图校准，详见[逐机型校准清单](docs/preview-hardware-calibration.md)。Duo 使用独立绘制的内外屏外框及中轴开合过渡。新版受限 Apple 素材不随包分发。素材来源与独立许可见 [Product Bezels](assets/preview/README.md)。

在 Mac 本机桌面上，新建的 Standard 或 Runner 会话启动自己的后台预览时，默认打开只读窗口。这需要 CLI 支持自动开窗，并通过配套插件或交互式终端连接。关闭窗口后仍会继续采集。用 `connect --no-viewer` 跳过窗口，或用 `connect --no-prewarm-preview` 同时跳过预热和窗口。详见[原生窗口控制](docs/local-preview.md#会话原生窗口)。

显式执行 `preview` 会使预览独立于会话，原会话的自动窗口随之退出。独立 `iphone-use preview --device "$IOS_UDID" --no-open` 无需 Runner 或自动化会话。使用 `preview --device "$IOS_UDID" --stop` 显式停止。断开控制仅释放会话自己预热的预览。

```sh
iphone-use --session "$SESSION" preview            # 打开浏览器
iphone-use --session "$SESSION" preview --no-open  # 只返回本地 URL
iphone-use --session "$SESSION" record-start --duration 60
export RECORDING_ID="RECORDING_ID_FROM_RESULT"
# 保存返回的 recordingID；重新 observe 后再执行控制。
iphone-use --session "$SESSION" record-stop "$RECORDING_ID"
iphone-use --session "$SESSION" preview --stop
```

`connect --progress`：连接过程中逐行输出 `connection_progress` JSON，最后仍返回连接结果。Agent 应立即转达明确的授权提示，继续等待同一次连接；密码只在手机上输入。只有与本次 Runner PID 匹配的设备日志才会确认“需要授权”，普通超时、断流或日志不可用不会被当作授权请求。

需要独立的浏览器预览时，Runner 可用 `connect --device "$IOS_UDID" --mode runner --progress --preview` 在认证前启动预览页，`--port 9876` 可覆盖端口；工具返回 URL，不自动打开浏览器。页面先显示等待指引，确认授权请求后显示醒目提示，完成认证并连接后在同一网址显示实时画面。默认不加 `--progress` 的单份 JSON 输出保持兼容。专属引导只用于明确的 UI Automation 认证；Face ID 等 App 弹窗保留在真实画面中。详情见 [连接进度与授权](skills/iphone-use/references/connection-progress.md) 和 [测试流程](docs/testing.md)。

预览默认使用固定端口 **8765**。用 `iphone-use config get preview-port` 查看默认值，`iphone-use config set preview-port 9876` 保存下次启动使用的端口。单次指定 `iphone-use --session "$SESSION" preview --port 9877 --no-open` 优先级最高。端口占用会返回 `preview_port_in_use`，可在同一会话换端口重试；已运行的预览需先停止才能更换端口。

目标上限为 30 fps，分辨率按浏览器画面区域 × DPR 自适应，上限为实际收到的媒体源尺寸；稳定 30 fps 尚未通过验收，资源紧张时可能卡顿。旋转会结束录屏片段，方向恢复可能延迟；无音频和网页触控。关闭标签页不等于停止预览，浏览器请求也不续期会话。避免与 Device Hub 同时连接/预览同一手机。完整使用步骤、实现与限制见[本地实时预览](docs/local-preview.md)，验证方法见[测试指南](docs/testing.md)。

## Agent 接入约定

推荐从项目自有公开 Git marketplace 安装自包含 [iPhone-use 插件](plugins/iphone-use/README.md)：

```sh
# Codex CLI
codex plugin marketplace add hughlee824/iphone-use
codex plugin add iphone-use@iphone-use

# Claude Code
claude plugin marketplace add hughlee824/iphone-use
claude plugin install iphone-use@iphone-use
```

在新会话中分别调用 Codex 的 `$iphone-use:iphone-use` 或 Claude Code 的 `/iphone-use:iphone-use`。插件共用设备规则，包含只读前置检查、[Codex 本地 MCP 工具和终端兼容路径](skills/iphone-use/references/codex-calls.md)及 [Claude Code Bash/Read 指引](skills/iphone-use/references/claude-code.md)。它不安装 CLI 或准备签名。Xcode、setup 和验证步骤见[完整首次任务路径](docs/first-task.md)。[插件需独立于 CLI 升级](docs/plugins.md#升级生效与卸载)。自有 marketplace 分发不代表已进入官方目录。

DeepSeek Harness 可通过同目录中的 `dsh-iphone-use` bundle 接入，复用上述 skill。在 Add plugin 中填写 `dsh-iphone-use` 或 `https://github.com/hughlee824/iphone-use` 即可选择安装来源，验证范围见[DeepSeek Harness 安装](docs/plugins.md#deepseek-harness-安装)。

**通用 skill（Cursor / OpenCode）**

```sh
npx iphone-use-skill install --agent cursor
npx iphone-use-skill check --agent cursor
```

OpenCode 将 `cursor` 换成 `opencode`。默认安装到当前项目的客户端专用目录，重复安装及升级前会检查冲突。Codex、Claude Code 和 DeepSeek Harness 继续使用现有插件。详见[安装范围、更新与冲突处理](docs/plugins.md#通用-skillcursor--opencode)。

仍支持手动将完整 `skills/iphone-use` 复制到客户端 skill 目录（Codex 为 `$CODEX_HOME/skills`，未设置时为 `~/.codex/skills`），在新任务中调用 `$iphone-use`。同时安装了两种形式时，用插件的命名空间调用避免混淆。明确选择源码流程时，前置检查支持 `--source`，连接使用已提供的签名 `.xctestrun`。

在 `open/tap/swipe/type/press` 后添加 `--observe`，即可返回包含独立 `action` 与 `observation` 回执的单个 JSON。两者均成功才退出 0；观察失败不会覆盖动作结果或重放输入。明确未派发且无需刷新时跳过观察。客户端顺序调用既有协议，兼容旧宿主，但不在两次请求之间独占设备。读取 `observation.result.text` 和其中的 `screenshot` 后再选择下一动作。详见[契约与示例](docs/actions.md#动作后观察)。

先通过已安装命令的 `--help` 确认是否支持 `--observe`；版本预检通过后，若该能力不可用，可使用 skill 中保留的[动作与观察回退模板](skills/iphone-use/references/action-observation.md)。

`observe` 和 `inspect` 成功时输出多行文本；其他结果及运行时错误为单行 JSON。成功退出码为 `0`，运行失败为 `1`。参数语法错误输出到 stderr，并以非零状态退出。

调用 `open`、`tap`、`swipe`、`type` 和 `press` 时，除退出码外还要检查动作结果：

| 结果 | 含义 | 下一步 |
| --- | --- | --- |
| `completed` | 输入调用完成；tap/swipe/type/press 还通过了帧稳定检测。`open` 表示启动或激活完成。 | 再次观察，核对预期效果。 |
| `not_dispatched` | 在调用任何输入 API 前已拒绝请求。 | 阅读错误，修正请求或重新观察。 |
| `unknown` | 输入可能已生效，但无法确认完成状态。 | 先观察，不要盲目重复动作。 |

Runner 输入动作约每 200 ms 采样一次画面，通过允许小范围光标闪烁的帧比较判稳；具体窗口和判定事实随结果返回。5 秒检测预算内未稳定时，返回 `unknown` / `frame_stability_timeout`，并保留可获得的输入事实和最后一帧。该预算不是整条命令的硬超时。

调用 agent 应遵循以下约定：

- **动作后更新观察。** App 或设备动作完成、结果为 unknown 后，旧引用失效；检测到目标或上下文变化时也可能失效。动作结果截图不包含新 AX 引用，下一次按引用操作前需要 `observe`。
- **搜索已有快照。** `inspect --query` 先搜索全部已采集节点，再分页输出。它不会补采缺失数据，也不会恢复旧引用的有效性。
- **实际读取图片。** stdout 中的路径不会自动成为视觉输入，agent 必须通过自己的读图工具打开 PNG。
- **跟踪命令完成状态。** 如果命令工具返回后台任务 ID，须使用该工具的续读机制获取原命令的退出码和输出。这个 ID 与 iPhone-use 的设备 `session` 不同。
- **保留守卫默认值。** 画面变化阈值比较输入前画面与观察时画面，预计的滚动或动画幅度不是放宽理由。
- **结束后释放会话。** 默认空闲时限为 30 分钟，`status` 不续期，已接收或执行中的命令不会被空闲回收打断。断开或到期后删除 socket 和观察缓存。

详细行为见[观察契约](docs/observations.md)、[动作契约](docs/actions.md)和[动作前画面校验](docs/screen-guard.md)。

## 工作原理

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="assets/architecture/architecture-en-dark.svg">
  <img src="assets/architecture/architecture-en-light.svg" alt="iPhone-use 运行时架构：Agent、CLI、会话宿主、standard 与 runner 控制路线、观察缓存、只读预览和录屏。">
</picture>

只读预览和[录屏](docs/runner-recording.md)共用独立采集进程解码的画面。不开预览也能录屏。组件职责、共享模块和会话生命周期见[架构与仓库布局](docs/architecture.md)。

标准模式的观察可以使用 CoreDevice 截图或已就绪预览的全尺寸新帧。动作前校验使用与该次观察相同的图像来源。

`connect` 启动宿主并固定所选模式。标准模式连接 Apple 原生服务、持有 HID 连接；Runner 模式在后台启动已安装的 XCTest App，通过 USB 回环发送带认证的命令，部署由显式 `setup` 完成。宿主跨 CLI 调用保持连接、串行请求、缓存观察并管理清理，不自动切换控制路线。

会话文件默认位于 `/private/tmp/iphone-use-<uid>`，目录权限为 `0700`，可通过 `IPHONE_USE_STATE_DIR` 更换路径。发布包 Runner 的准备状态位于 `~/Library/Application Support/iphone-use`。签名私钥留在 Keychain，设备 token 仅保存在宿主内存和 XCTest 子进程环境中。

| 目录 | 职责 |
| --- | --- |
| [`Sources/IPhoneUse`](Sources/IPhoneUse) | CLI 命令与参数解析。 |
| [`Sources/IPhoneUseCore`](Sources/IPhoneUseCore) | 会话、通信、观察、动作、签名和设备发现。 |
| [`packages/runner-support`](packages/runner-support) | 宿主与 Runner 共用的 macOS/iOS 静态模块：AX、输入事务和画面校验。 |
| [`Runner`](Runner) | 薄 iOS XCTest Runner 与独立 Xcode 工程。 |
| [`Tests`](Tests) | 宿主行为与设备契约的 Swift 测试，以及脱敏测试数据。 |
| [`scripts`](scripts) / [`packaging`](packaging) | 发布打包、校验与 Homebrew 工具。 |
| [`docs`](docs) | 公开使用指南、架构说明和精选示例。 |

## 当前限制

iPhone-use 处于早期开发阶段。真机验收覆盖上述实测环境，不代表所有 Mac、Xcode、iOS 版本或 App 均受支持。

- Swift 包目标为 macOS 13+，发布 Runner 的 iOS 编译下限为 17。这些是构建下限，不是完整链路的支持承诺。二进制分发面向 Apple Silicon / macOS 15+。
- 两种模式都需要完整 Xcode；本机开发签名仅用于 Runner。全新 Mac 接入及免费 Personal Team 的首次 provisioning、续签尚未验收。Mac CLI 使用 ad-hoc 签名，当前发布流程未包含 Developer ID 签名和公证。
- 截图与 AX 分开采集，不构成原子快照。默认观察文本最多 60 行 / 8 KiB，源采集最多 200 个节点；`inspect` 不能恢复未采集节点。
- 画面守卫属于启发式校验，不能原子地阻止 App 在输入前自行变化。XCTest 运行时兼容性以已测试配置为限。
- 不保证宿主被强制终止、Mac 重启、拔线或设备锁屏后的自动恢复。结果未知的动作不会自动重放。

## 文档导航

[文档首页](docs/README.md)按使用指南、行为契约和维护流程组织全部公开文档。

完整首次任务和架构指南以英文提供；详细命令和签名指南以中文提供。中英文 README 覆盖相同的入门流程。

| 文档 | 内容 |
| --- | --- |
| [首个 iPhone 任务](docs/first-task.md) · [客户端插件](docs/plugins.md) | Codex / Claude Code 公开安装、设备准备、任务验证及升级。 |
| [安装说明](docs/install.md) | 发布包、Homebrew、升级与卸载。 |
| [首次接入与故障排查](docs/onboarding.md) | Xcode、签名、首次连接、续签和常见错误。 |
| [设备与 App 发现](docs/discovery.md) | 发现命令、分页与 CoreDevice 诊断。 |
| [观察契约](docs/observations.md) · [输出样例](docs/examples/observe/README.md) | 截图、AX 文本、缓存查询、引用及示例。 |
| [动作接口](docs/actions.md) · [画面校验](docs/screen-guard.md) | 输入语义、可控拖动、稳定检测与派发前检查。 |
| [本地实时预览](docs/local-preview.md) · [测试指南](docs/testing.md) | 两种模式的原生窗口与浏览器预览、录屏共存、性能与旋转限制。 |
| [架构与仓库布局](docs/architecture.md) | 模块职责、会话生命周期，以及公共文件与本地文件的边界。 |
| [发布流程](docs/release-setup.md) | CLI 与 Runner 的构建、校验及分发。 |

## 参与贡献

[贡献与 Git/PR 规范](CONTRIBUTING.md) · [安全问题报告](SECURITY.md)

欢迎提交 issue、聚焦的 pull request 和可复现的设备问题报告。较大改动建议先通过 [issue](https://github.com/hughlee824/iphone-use/issues) 讨论范围。

提交前运行与 [CI](.github/workflows/ci.yml) 一致的检查：

```sh
python3 -m venv .build/test-venv
. .build/test-venv/bin/activate
python3 -m pip install -r scripts/tests/requirements.txt
python3 scripts/tools/install-swiftlint.py
python3 scripts/tools/install-actionlint.py
python3 scripts/check.py
```

Python 3.9+ 用于发布工具和开发测试；运行时控制及 AX 观察不依赖 Python。检查入口需要完整 Xcode，以及固定版本的 SwiftLint 和 Actionlint，先构建 CLI，再把可执行文件路径显式传给集成测试；缺少 CLI 会报错。默认构建并发为两个任务。原生 AX 传输使用内置受限 IPv6/TCP 客户端，不依赖第三方网络栈；其资源归属和兼容范围见 [standard AX](docs/standard-ax.md)。唯一外部 Swift 包依赖为 [Swift ArgumentParser](https://github.com/apple/swift-argument-parser/tree/1.8.2)，锁定版本 `1.8.2`。该依赖要求 Swift 6+ 编译器；原生构建请使用受支持的完整 Xcode 27 工具链。Package.swift 的 tools version 不代表兼容 Swift 5.9 编译器，也不表示启用 Swift 6 语言模式。

CI 使用 Node.js 22+ 将文档中的调用模板用于受控工具响应；Node 仅为开发测试所需。修改 canonical skill 后运行 `python3 scripts/plugin/sync-plugin.py` 更新包内副本；发布变更前使用 `python3 scripts/plugin/set-plugin-version.py X.Y.Z` 同步更新所有共享分发版本。CI 还会无签名编译 Runner，并打包插件供审阅。官网源码、测试和 Cloudflare 部署独立维护于 [iphone-use-website](https://github.com/hughlee824/iphone-use-website)。具体命令和真机验收要求见[公开接入发布检查](docs/public-access-release.md)。

CI 没有真实 iPhone。涉及设备行为的改动还需重新构建 Runner，并在真机验证受影响流程。问题报告应包含 Mac/Xcode/iOS 版本、复现步骤、预期行为和相关错误。分享日志前移除私人画面内容、provisioning profile 和签名资料。修改公共使用说明时，请同步更新中英文 README。新增文件请遵循[目录约定](docs/architecture.md#repository-layout)，本地实验和设备记录不进入 Git。

## 许可证

[MIT](LICENSE) © iPhone-use contributors。
