# Agent 插件与通用 skill

> 各客户端共享同一份 skill；CLI 与 skill 分别升级。安装、模型实际加载及真机任务需分别验证。


[公开网站](https://iphone-use.com) → [安装 CLI](install.md) → 安装本页插件 → [选择模式并连接](first-task.md#connect-in-standard-mode) → 首个真机任务。完整英文路径见 [First task](first-task.md)。

插件包含操作 iPhone 的 skill，调用 Mac 上单独安装的 CLI。Codex 使用插件自带的本地 MCP 工具执行点击、输入、主动观察等动作，每次返回 CLI 回执及对应截图。预检和兼容路径仍使用终端。其他客户端分别使用 Claude Code 的 Bash、TaskOutput 和 Read，以及 DeepSeek Harness 的 bash、job_output 和 read_image。安装插件不会创建开发签名或自动连接手机。Codex 工具通过 Mac 上的 `/usr/bin/python3`（Xcode 环境）启动，无需另行部署服务。

Codex 将普通 `observe` 作为工具执行记录展示。Agent 在同一次调用中收到原始 PNG 和完整 Compact AX。

## 插件与包名

iPhone-use 的 CLI、客户端插件和通用 skill 安装器使用以下名称：

| 名称 | 用途 |
| --- | --- |
| `iphone-use` | 在 Mac 上运行的 CLI，通过 Homebrew 或 GitHub Release 安装。 |
| `iphone-use@iphone-use` | 本仓库 marketplace 中的 Codex／Claude Code 插件身份。 |
| `dsh-iphone-use` | 本项目的 DeepSeek Harness 插件包，复用同一份设备 skill。 |
| `iphone-use-skill` | 本项目面向 Cursor／OpenCode 的通用 skill 安装器。 |

客户端可能将截图和文字发送给所选模型；使用个人 App 前请查看[隐私与数据流](privacy.zh-CN.md)。

## 先检查环境

从[最新稳定版](https://github.com/hughlee824/iphone-use/releases/latest)下载 CLI 时，Runner 已包含在安装包中。插件 ZIP 是单独的附件，文件名中的版本号对应插件。插件和通用 skill 共用版本号，独立于 CLI 更新。

所需的最低 CLI 稳定版本见插件或通用 skill 附带的 `SKILL.md`。安装和升级步骤见[安装指南](install.md)。

```sh
brew install hughlee824/tap/iphone-use
command -v iphone-use
iphone-use --version
```

正式版及开发工作流的环境以 [first-task](first-task.md) 为准。标准模式已验收 Apple Silicon / macOS 27、Xcode 27、iOS 27。需要设备信任、Developer Mode 和解锁。**只有 Runner 模式需要开发签名与 setup**。

在已安装的 `iphone-use` 技能目录下运行 `sh scripts/preflight.sh`。这项只读检查会核对 CLI 版本、Xcode 和输出能力。若显示 `Managed modes: standard and runner`，两种模式都支持[自动打开预览窗口](#默认实时预览)。同一会话内可复用检查结果。

本地候选包不在 PATH 时，通过 `IPHONE_USE_CLI=/absolute/path/to/bin/iphone-use sh /absolute/path/to/skill/scripts/preflight.sh --candidate` 检查；源码 `development` 版本使用 `--source`。设备调用继续使用同一个可执行文件。不要为了通过版本检查切到另一个已安装版本。这些开发选项不会改变正式分发的最低版本要求；实际能力仍以所用 CLI 的帮助和会话返回值为准。

当前会话可以直接使用预检报告的 CLI 路径。若通过 curl 安装后运行的是较旧的插件，可给预检传入 `IPHONE_USE_CLI="$HOME/.local/bin/iphone-use"`。新安装的插件或技能何时加载取决于客户端，见下方对应说明。免费 Personal Team 和全新 Mac 配置仍未验收；详见[前置条件和签名](first-task.md#before-you-start)。

## Codex 安装

在终端运行 `codex plugin --help`，确认有 `marketplace` 和 `add` 子命令。

```sh
codex plugin marketplace add hughlee824/iphone-use
codex plugin add iphone-use@iphone-use
codex plugin list --marketplace iphone-use --json
```

确认插件已启用，在 Codex 桌面插件入口选择 iPhone-use 并开始新任务，或在新任务中调用 **`$iphone-use:iphone-use`**。如果桌面列表未刷新，重启客户端。如果 CLI 没有 `plugin add`，使用兼容版本或通过已添加 marketplace 的桌面插件目录安装；不要套用 Claude 的 `plugin install` 命令。

仓库索引位于 `.agents/plugins/marketplace.json`，`source.path` 相对仓库根目录解析到 `./plugins/iphone-use`。插件身份由 `.codex-plugin/plugin.json` 定义。[官方格式与安装说明](https://developers.openai.com/plugins/build/plugins)及[客户端命令参考](https://learn.chatgpt.com/docs/developer-commands#codex-plugin-marketplace)。

## Claude Code 安装

在终端运行 `claude plugin --help`，确认有 `marketplace` 和 `install` 子命令。

```sh
claude plugin marketplace add hughlee824/iphone-use
claude plugin install iphone-use@iphone-use
claude plugin list --json
```

开始新的 Claude Code 会话，调用 **`/iphone-use:iphone-use`**。交互模式中也可使用 `/plugin marketplace add hughlee824/iphone-use` 和 `/plugin install iphone-use@iphone-use`；若安装结果要求 reload，按提示执行。

仓库索引位于 `.claude-plugin/marketplace.json`，插件同样从 `./plugins/iphone-use` 安装，读取自己的 `.claude-plugin/plugin.json`。两份清单共用一套内置 skill，不会引用维护者 checkout。[官方插件说明](https://code.claude.com/docs/en/plugins)与[marketplace 说明](https://code.claude.com/docs/en/plugin-marketplaces)。

添加 marketplace 时使用整个 Git 仓库或本地根目录，不使用 GitHub raw JSON 地址：单独下载索引不会携带相对路径下的插件文件。

## DeepSeek Harness 安装

使用官方 [bundle 打包与安装机制](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/user/develop/basic/publish.md)：`package.json` 声明 `dsh.bundle.patch`，`cordis.patch.yml` 插入 skill 插件，插件通过 `ctx.skills.register` 注册共用的 `iphone-use`。包内 JavaScript 可直接运行，无 npm 依赖、构建步骤或安装脚本。官方 [skill 接口](https://github.com/deepseek-ai/deepseek-harness/blob/master/docs/subsystems/skills.md)提供资源根路径和卸载生命周期。

DeepSeek Harness 的兼容范围见[插件清单](../package.json)中的 `engines.dsh`，范围内的版本并非都已实测。先安装 CLI，并确认 Harness 的 shell 与图片读取工具都运行在连接 iPhone 的 Mac 上。

在 **Add plugin** 输入框填写以下任意一项，两种来源安装的是同名插件，选一种即可：

| 安装来源 | 输入内容 |
| --- | --- |
| Package name（选择 Official npm registry） | `dsh-iphone-use` |
| GitHub repository address | `https://github.com/hughlee824/iphone-use` |

终端对应命令如下。桌面应用使用 `desktop` profile，Web 用户换成自己的 `web` profile：

```sh
# npm 包名
dsh plugin --profile desktop add dsh-iphone-use

# 或直接使用 GitHub 仓库地址
dsh plugin --profile desktop add https://github.com/hughlee824/iphone-use

dsh --profile desktop --dump-config
```

若桌面安装尚未将 `dsh` 加入 PATH，可将上面的 `dsh` 替换为 `"/Applications/DeepSeek Harness.app/Contents/Resources/runtime/cli/bin/dsh"`。使用当前桌面 runtime 附带的 CLI，避免另一个版本的 `npx` 命令管理同一 profile。

仓库根目录的 `package.json` 直接暴露现有 `plugins/iphone-use` bundle，无需子目录参数、额外仓库、安装脚本或本地构建。根清单由 `scripts/plugin/sync-plugin.py` 从插件清单生成，发布的 npm 包只包含公开插件文件。Git 来源跟随仓库默认分支；需要固定版本时可指定已经存在的提交 SHA。npm 来源可用 `dsh-iphone-use@VERSION` 固定版本。

重启 Harness 并开始新会话，要求“使用 iphone-use skill 打开我的 iPhone 设置，进入通用，读图验证并断开”。注册名称为 `iphone-use`，不使用 Codex/Claude 的冒号命名空间。模型通过 `skill` 工具加载指引，截图使用 **read_image**，文本参考文件使用 **read**。完整差异见 [DeepSeek adapter](../skills/iphone-use/references/deepseek-harness.md)。

本地开发仍可安装 `./plugins/iphone-use`，该方式链接到 checkout，须保留目录；独立 ZIP 解压后的 `iphone-use` 目录也可安装。npm 发布仅通过下述 CI 工作流执行；本机可以打包与验收，不执行 `npm publish`。

### DeepSeek Harness npm 发布

维护者在功能分支修改，经 PR 与必需 CI 合入 main，再等待同一 main 提交的推送 CI 成功。若有检查被跳过，确认同一提交已通过[手动全量 CI](testing.md#ci-before-publication)。在 GitHub Actions 手动运行 **Publish DeepSeek Harness plugin**（`publish-dsh.yml`），输入根 `package.json` 的新版本。该流程独立于通用 skill 的 npm 发布，不重新发布 `iphone-use-skill`。

Trusted Publisher 配置为 npm 包 `dsh-iphone-use`、仓库 `hughlee824/iphone-use`、工作流 `publish-dsh.yml`、环境 `npm`，允许 publish。GitHub 的 `npm` 环境仅允许 main，job 使用 `id-token: write`，无需 npm 写入 token。配置方法见 [npm 官方文档](https://docs.npmjs.com/trusted-publishers/)。

CI 校验版本与未发布状态、同步插件，测试并打包根目录的 npm 包，再安装和测试同一个 tgz，通过 OIDC 发布并附带 provenance。`dsh-plugin-package` artifact 保存 tgz 和 `dsh-pack.json`。随后以全新 npm cache 从公开 registry 安装固定版本，核对 integrity、注册、资源和释放，再卸载。云端注册检查使用测试 registry；真实 Harness CLI/profile 和 Cordis/SkillRegistry 安装验收需在本机另行完成，不能据此声称真机操作通过。

npm 接受发布后若验证失败，不可重发同版本。先检查公开包；可勾选 **verify_only** 重新运行工作流，仍需 main CI 成功及重建归档 integrity 与公开包一致，但跳过发布。脚本 `python3 scripts/plugin/dsh-release.py verify /path/to/dsh-pack.json` 也只验证和临时安装，不发布。版本详情与安装索引可能分批可见，安装仅对 npm `E404`/`ETARGET` 有限重试；其他错误立即失败并输出原始错误。

更新第三方插件时，先在 Plugin Manager 卸载，再通过原来源重装；或使用 `dsh plugin --profile desktop remove dsh-iphone-use` 后执行对应安装命令，再重启 Harness。这些操作只管理插件，不卸载 CLI。

npm 发布命令成功返回后，仍须确认公开 registry 的 `latest` 和 tarball 已可用再执行包名安装验收。发布前扫描期间可能暂时出现 `0.0.0-stage` 占位版本；该版本不是可用插件，不能据此认定发布验收通过。

## 通用 skill（Cursor / OpenCode）

通用 skill 与三个插件使用同一个 `skills/iphone-use` 源。`iphone-use-skill` 是独立的 npm 安装器，`dsh-iphone-use` 仍是 DeepSeek Harness bundle；它们不互相替代。Node.js 20+：

```sh
npx iphone-use-skill install --agent cursor
npx iphone-use-skill check --agent cursor
npx iphone-use-skill update --agent cursor
npx iphone-use-skill uninstall --agent cursor
```

OpenCode 使用 `--agent opencode`。默认安装到当前项目 `.cursor/skills/iphone-use` 或 `.opencode/skills/iphone-use`；可指定 `--project /absolute/project/path`。加 `--global` 才写入用户专用目录 `~/.cursor/skills/iphone-use` 或 `$XDG_CONFIG_HOME/opencode/skills/iphone-use`（XDG 默认 `~/.config`）。即使全局安装，也应从实际工作项目运行检查，以覆盖项目副本。安装器不会写共享的 `.agents/skills`，不会修改插件清单、配置或缓存。

相同内容重复安装直接返回 `already-installed`；不同内容要求显式 `update`，禁止降级。扫描目标客户端的已知用户级、祖先项目级和嵌套项目级 skill 目录，发现同名 `iphone-use` 时打印路径并拒绝安装/更新。嵌套分类目录、已知兼容目录和符号链接别名也参与检查。未管理目录、本地改动/新增文件和链接目标不会被覆盖或卸载；没有强制覆盖参数。`check` 发现冲突或本地改动退出 2，扫描/操作异常退出 1，完成且无冲突退出 0。

指定 Codex、Claude Code、DeepSeek Harness 作为安装目标会被拒绝并提示使用现有插件，避免同一个客户端增加第二份 skill。这些插件可以与独立安装在 Cursor/OpenCode 专用目录中的 skill 共存。安装器无法枚举组织下发、远程、自定义目录或显式加载的插件；在新会话检查实际 skill 列表，保留一个启用来源。扫描失败不会被视为无冲突。迁移必须显式处理已有来源，安装器不自动卸载或禁用其他工具管理的内容。

不建议用第三方 `npx skills add ...` 替代上述命令：它不会运行我们的冲突检查，且目标 agent 参数不一定阻止共享目录被其他客户端扫描。通用 adapter 要求本机 shell、完整命令状态及真实 PNG 读图工具；云端 agent 或只有多模态模型但没有文件读图工具的客户端不满足真机操作条件。配套 CLI 默认管理[原生预览窗口](#默认实时预览)。

安装器源码在 `packages/iphone-use-skill`，发布包通过 `python3 scripts/plugin/build-skill-package.py NEW_OUTPUT_DIRECTORY` 从共享源生成，再在输出目录执行 `npm pack --ignore-scripts`。不要直接发布缺少 skill 资源的源码子目录。自动化测试覆盖打包后的 npm exec、重复安装、兼容目录冲突、更新、卸载和文件保留。安装成功、agent 实际加载成功、真机任务成功须分别验收；不能把一个客户端的结果视为全部客户端的真机兼容承诺。

## 首个任务

先按[设备准备](first-task.md#before-you-start)完成信任和解锁，在新会话调用上述 skill。标准模式直接发现设备并连接；Runner 才按提示 setup。可发送：

> 打开我的 iPhone 设置，进入“通用”，读取截图确认页面，然后断开会话。不要修改任何设置。

验收须包括发现设备、连接、发现/打开 App、读取实际 PNG、至少一次导航点击、读取新截图验证结果和正常断开。若本来就在“通用”，先返回再进入即可。手机界面语言可以不同；引用必须来自实际观察，不能照抄示例 `oN:eN`。

测试失败时，区分 `not_dispatched` 与可能已生效的 `unknown`；优先读取已经附带的有效观察，仅在缺失时重新截图；不能重复输入来补读输出。路径字符串和截图文件存在均不等于 agent 已读取图片。`--observe` 的 `action` 与 `observation` 分别判断，观察失败不覆盖动作事实。

## 默认实时预览

当前工作流在 CLI 支持时默认使用 `connect --device UDID --reuse`。新聊天可发现同一设备的健康连接，无需 handoff 或手工 session ID；已有预览保持原 URL，短任务结束后保留借用的连接。准备阶段需明确保留连接与预览，两次任务顺序执行，并使用相同的 `IPHONE_USE_STATE_DIR`（或默认状态目录）。模式冲突、多个候选、未完成的剪贴板事务或不可用连接会拒绝复用，可用 `sessions --device UDID` 诊断；不会自动关闭旧连接或延长其空闲超时。

配套客户端默认请求新建的 Standard 和 Runner 会话后台预热预览，包括文字任务和 Runner 授权。配套 CLI 自动管理[原生窗口](local-preview.md#会话原生窗口)。Agent 连接后直接观察，使用返回的 PNG 和当前引用操作。支持原生窗口的 CLI 即使开窗失败也可照常操作，不自动改开浏览器。明确说“不要窗口”会传 `viewer=false`，保留后台预热。“不要预览”会传 `prewarm=false`，跳过预热和开窗。两者都只影响本次任务新建的连接。断开时核对会话清理回执，保留借用的连接及独立预览。

预检显示 `Managed modes: standard and runner` 时，Claude Code、DeepSeek Harness 和通用客户端在每次连接和重连前使用 `IPHONE_USE_CODEX_INTERACTIVE=1 IPHONE_USE_MANAGED_VIEWER=1`。只隐藏窗口时用 1 和 0，拒绝预览时用 0 和 0。旧版 CLI 缺少双模式支持时，非 Codex 客户端仍用 0 和 0 禁用自动启动，并根据用户选择保留浏览器流程。旧版 Codex 标准模式保持直接观察，Runner 沿用浏览器流程。

以下规则适用于旧版浏览器流程和用户明确要求的浏览器预览。

用户指定浏览器或内嵌面板时，Codex 用 `viewer=false` 跳过原生窗口，优先从 CLI 只读状态获取预热流的地址。需要显式启动时用 `preview --no-open`，只向指定目标交付同一链接。目标不可用或开页结果不确定时，在聊天里发链接。未指定时，Codex 的浏览器流程优先用内置浏览器。Claude Code 和 DeepSeek Harness 执行 `preview`，由 CLI 打开 Mac 默认浏览器。

- 明确说“不要预览”“不要打开浏览器”即可跳过服务启动和开页，该选择在本任务重连后仍有效；不会写入全局偏好。
- 按 session ID 记录启动尝试和 URL，后台命令只续读、不重跑。复用会话时若已有预览，直接复用；后续操作或新一轮对话不再次开页。用户关闭页面后也不自动重开。
- 预检仅用 `preview --help` 检测能力。通过版本预检后，若该可执行文件未提供预览能力则跳过；这不表示支持低于最低版本的 CLI。启动失败只检查一次状态，必要时提供 URL，不反复重试、不自动升级或切模式。浏览器开页由 Agent 按技能指引处理。
- 未指定浏览器且 Codex 内置浏览器明确不可用时，用 Mac 默认浏览器打开同一预览链接一次。开页超时、结果不确定，或系统浏览器打开失败时，立即在聊天里发链接供手动打开。用户指定浏览器或关闭预览的选择优先。
- 浏览器页面只用于观看。Agent 读取观察返回的 PNG，使用当前引用操作。若原观察绑定的预览已停止，先重新观察。
- 任务结束或取消时断开自己新建的会话，核对预览、媒体与控制资源清理；复用已有连接时保留连接和预览，除非用户明确要求断开。有准确的任务自建标签句柄时可关闭该标签；没有浏览器工具时，失效页面可能留在浏览器中。关闭标签不等于停止服务，也不应退出整个浏览器。

示例：“用 runner 打开设置并进入通用，让我在电脑上看操作过程”；或“打开设置并进入通用，不要预览”。默认预览无需再问一次偏好，但仍遵守客户端命令权限。

安装和冲突处理见上方通用 skill 说明；设备任务的验收方法见[测试指南](testing.md)。
维护者通过 [CI 发布流程](skill-release.md)发布新的 npm skill 版本，本机仅用于验收。

## 升级生效与卸载

插件身份为 `iphone-use@iphone-use`。避免同时启用多份操作同一设备的 skill；插件与独立安装的 skill 应按各自安装方式管理。CLI 与插件版本号独立。只升级 Homebrew 不会更新插件。各端更新插件后需开始新会话，核对安装缓存中的 manifest 与 SKILL.md 工作流版本是否对应所选发布版本。旧会话不会自动替换已加载的 skill；不要修改已发布版本的附件。

先断开活跃设备会话。官网安装的 CLI 用 `iphone-use upgrade`，Homebrew 安装的用 `brew upgrade iphone-use`。旧版 CLI 的升级步骤见[安装指南](install.md#升级和卸载)。插件另外更新：

```sh
# Codex：更新仓库快照后重新安装插件。
codex plugin marketplace upgrade iphone-use
codex plugin add iphone-use@iphone-use

# Claude Code：更新仓库快照后更新插件。
claude plugin marketplace update iphone-use
claude plugin update iphone-use@iphone-use
```

以上命令更新 Git 来源当前跟踪的分支或标签。如果曾固定旧标签并希望跟随默认分支，先按客户端切换来源，再执行上面的更新命令。

- **Codex CLI**：先执行 `codex plugin marketplace remove iphone-use`，再执行 `codex plugin marketplace add hughlee824/iphone-use`。移除 marketplace 会保留已安装的插件。
- **Claude Code**：直接重新添加可能因 `extraKnownMarketplaces` 中的固定来源而失败。备份声明该来源的设置文件（用户级默认为 `~/.claude/settings.json`），仅移除 `extraKnownMarketplaces.iphone-use.source` 下固定旧标签的 `ref` 字段，保留其余设置，再执行 `claude plugin marketplace add hughlee824/iphone-use`。如果来源由组织管理，请联系管理员。

重开客户端会话，核对安装缓存中 SKILL.md 的 workflow version，而非只看开发目录。发布方修改 skill/adapter 时必须同步三份客户端清单版本，再运行同步脚本更新仓库根清单；Claude 的版本缓存尤其需要版本号变化。正式包的 Runner 变化或签名过期时按 CLI 提示重新 setup。

卸载插件：`codex plugin remove iphone-use@iphone-use` / `claude plugin uninstall iphone-use@iphone-use`。若不再使用项目 marketplace，再分别 `codex plugin marketplace remove iphone-use` / `claude plugin marketplace remove iphone-use`。这些操作不卸载 CLI、不删除签名资料。

## 维护者本地验证

canonical skill 位于 `skills/iphone-use/`；已提交的自包含副本位于 `plugins/iphone-use/skills/iphone-use/`。先按[统一测试环境准备步骤](testing.md#shared-engineering-checks)创建并激活 `.build/test-venv`、安装固定的测试依赖；新终端需要重新激活。修改源文件后，在该环境中执行：

```sh
python3 scripts/plugin/sync-plugin.py
python3 scripts/plugin/sync-plugin.py --check
python3 -m unittest discover -s scripts/tests -v
node --test scripts/tests/test_dsh_plugin.mjs scripts/tests/test_agent_templates.mjs
```

`--check` 在副本有遗漏或漂移时失败。Codex 的本地动作工具使用 Xcode 环境中的 Python 3 标准库；Claude Code 的 Git 插件安装不需要额外的 Python 或 Node；DeepSeek 使用 Harness 自带的 JavaScript runtime。生成独立 ZIP 和校验文件：

```sh
python3 scripts/plugin/sync-plugin.py --archive .build/plugins
```

Codex/Claude 本地 marketplace 安装使用**仓库根目录**：`codex plugin marketplace add /absolute/path/to/iphone-use` 或 `claude plugin marketplace add /absolute/path/to/iphone-use`，随后执行对应安装命令。Claude 也支持 `claude --plugin-dir /absolute/path/to/iphone-use/plugins/iphone-use` 或解压后的自包含目录。DeepSeek 安装的是 `plugins/iphone-use` 包目录。

`test_dsh_plugin.mjs` 默认执行不依赖 Harness 的单元与 npm 打包检查。可用 `DSH_RUNTIME_MODULES` 指向 Harness 的 `node_modules`，额外运行真实 registry 集成测试；桌面包位于 ASAR 内，需要它自己的 Electron runtime 读取：

```sh
ELECTRON_RUN_AS_NODE=1 \
DSH_RUNTIME_MODULES='/Applications/DeepSeek Harness.app/Contents/Resources/app.asar/dsh/node_modules' \
'/Applications/DeepSeek Harness.app/Contents/MacOS/DeepSeek Harness' \
  --test scripts/tests/test_dsh_plugin.mjs
```

该测试使用临时插件副本，不连接设备或启动模型，也不修改用户 profile。

对通过公开渠道安装的包，使用同一个真实 runtime 运行 `scripts/plugin/verify-dsh-install.mjs /absolute/path/to/profile/node_modules/dsh-iphone-use`，验证已安装文件而非 checkout。分别为 npm 与 GitHub 来源创建隔离的 `DSH_HOME`/profile，安装后用 `--dump-config` 核对 bundle 层，再执行该脚本，最后通过 CLI 卸载并确认配置层与包目录消失。若安装时指定了 `--store-dir`，卸载时也传入同一个目录。

独立 ZIP 包含 Codex/Claude 清单、Codex 本地动作服务、DeepSeek 的 package.json、patch、注册入口与中英文显示元数据、README、MIT LICENSE 和完整 skill。不要将插件目录外的共享文件或软链接当成已打包依赖。正式发布验收必须覆盖各客户端的实际分发渠道、任务和升级，不能用本地加载成功代替公开分发验收。

本阶段使用项目自有公开 Git marketplace；没有宣称已进入 Codex 或 Claude 官方目录。目录提交是另外的发布事项。
