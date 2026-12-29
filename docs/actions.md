# 设备动作与引用校验

当前提供点击、双击、长按、滑动/拖放、捏合、Home、应用生命周期、文字与编辑按键，以及原生媒体录屏。标准模式以当前截图和屏幕点操作，Runner 另支持已采集的元素引用；具体目标形式和文本差异以会话 support 及下文为准。用户或调用方决定任务范围并核对结果。标准模式还支持本地条件执行和显式选择的 Codex 委托。

## 标准模式的本地连续执行

标准模式下，现有 Agent 默认使用 [run-local](../skills/iphone-use/references/task.md) 完成多步只读导航、搜索和连续阅读。调用方给出已知的菜单顺序、搜索词和阅读目标，设备端依据当前画面选择控件。收到 `need_decision` 时，可用 `resume-local` 提交当前观察和一次性 `ticket`，只修正受阻的步骤。

```sh
iphone-use --session "$SESSION" run-local o1 --stdin --observe --agent-output <<'PLAN'
{"goal":"阅读手册，找到保修期","route":["使用手册"],"reading":"document","terms":["保修期"]}
PLAN
```

原有的 `task` 仍支持显式步骤。沿用当前连接和观察。调用方可以先给出目标和若干步骤，执行器在每个新页面重新找控件。只有搜索词和焦点都能确认的原生搜索框才可直接提交回车。翻页时可只读稳定视频帧，画面证据不足时再补查 AX。切换应用、弹窗、不同位置的同名候选或执行结果不明确时，先检查交回的现场和进度。

```sh
iphone-use --session "$SESSION" task o1 --stdin --observe --agent-output <<'PLAN'
{"goal":"阅读使用手册的维护章节","steps":[
  {"op":"find","text":"维护","limit":3},
  {"op":"navigate","text":"维护"},
  {"op":"read","limit":2}
]}
PLAN
```

默认由当前 Agent 规划，不额外调用模型。显式使用 `delegate-codex`、为 `task` 选择 `provider:"codex"`，或在 `auto` 下允许 `allowCodex:true`（MCP 为 `allow_codex`），才会使用本机 Codex 登录并向 Codex 传输任务证据。详见[隐私与数据流](privacy.zh-CN.md)。执行器返回计划进度、剩余目标、证据和当前画面。`ok` 代表计划正常结束，任务是否完成由调用方核实。遇到 `inputUnresolved` 时禁止重放。

独立的 `delegate-codex --device` 在本地通过管道输出结果时也会预热视频帧。可用 `--no-prewarm-preview` 关闭预热。接入已有会话时沿用该会话的预览策略。计划需要先检查页面时，设备会保留拟执行的步骤，待模型核实当前画面后再执行或修正。续接阅读可以沿用 1～12 次滑动上限、匹配行数和章节条件。

委托搜索时，原生搜索框和带明确搜索动作的自定义输入框优先用键盘输入。只有普通英文短语被输入法吞掉空格时，执行器才会尝试用拼写完整且带搜索图标的唯一建议纠正，并核实结果对应的查询词。限定范围、逐字输入和改写已有文字不走这条纠正路径。

标准模式的委托搜索能识别系统拼音键盘，在本机把简短汉字转成拼音，再用虚拟键盘按实际候选编号选词。若没有编号，可以用空格选中唯一高亮的目标候选。大写字母开头、末尾带数字的常见编号会先确认字母段，避免首个数字被输入法当成选词键。

拼音已经输入但候选不对时，执行器会保留这次输入。如果任务允许使用建议，普通首次搜索可以直接选应用内与目标文字完全一致的建议。出现歧义时，同一个 Codex 线程会看到输入进度、当前截图、AX 和候选，决定继续选词、查看新画面或改走别的路径。不会把拼音当作查询词提交，也不会重打已经发出的按键。

遇到键盘不支持的字符或布局，委托搜索可在发键前选择粘贴。默认会覆盖 iPhone 剪贴板并留下新文本，核对输入结果后可继续提交。如需保留原内容，启动新会话时设置 `IPHONE_USE_PRESERVE_CLIPBOARD=1`。不允许使用剪贴板时，请用单步工具明确指定按键输入。

委托搜索分开记录输入、提交和检索结果。输入框回显完整查询词后，原生搜索框优先按回车。自定义输入框的系统键盘明确标为搜索时也优先按回车，否则可使用当前工具栏的搜索按钮。实时筛选已经生效时无需提交。提交回执只说明按键或点击已经发出，最终答案仍须来自实际结果。画面丢失时只补读，不能重发未确认的输入。

同一次委托里，相同画面复用文字识别结果。模型已选中的标题移动时，执行器会用最新页面重新定位。同名结果可按附近的作者、副标题等线索排序。找不到控件、名称有歧义、刷新后仍是同一页时，执行器会把实际情况交回原线程。模型可以在本次任务的轮次预算内继续纠错，或引用已有证据作答。打开选择器和确认修改可能使用相同名称，模型对入口的判断只适用于当前这一步。

标准模式默认执行策略下，委托阅读的滑动和独立委托会话中基于当前画面的导航点击，只需核对设备、屏幕、方向和观察来源，无需再截图比对像素。回执中的 `validationScope` 分别为 `native_swipe_display`、`native_tap_display`。画面变化只提供阅读线索。单步工具、借用会话的点击、较旧观察上的点击和显式指定的画面限制沿用原行为。

### 预先确定的步骤

任务目标、可执行的操作和停下来的条件由调用者决定。对已授权且可以预先确定的步骤，用当前观察 `oN` 调用 `batch`。Codex 插件使用同名工具，其他客户端可通过 CLI 的标准输入传入 JSON 数组。一次最多 8 步、65,536 个 UTF-8 字节。先检查整份计划，再开始第一步。

```sh
iphone-use --session "$SESSION" batch o1 --stdin --observe --agent-output <<'PLAN'
[{"op":"type","field":"e3","before":"","text":"Ada"},
 {"op":"type","field":"e5","before":"Li","text":"Lee"}]
PLAN
```

一份计划只允许下列一种形式。

| 形式 | 本地执行与停止条件 |
| --- | --- |
| 一组不同字段的 `type` | 只接收可见原生编辑器。用初始 `eN` 指定字段，每步从新观察中重新匹配原控件。输入前核对实时焦点和原值。空 `before` 要求聚焦后确认内容为空，仅插入。非空 `before` 要求精确匹配并已获准替换。松键后若仍是原值，可以只补读一次。核对结果后继续下一项。仅在有待恢复的备份时执行 `text-finish`。 |
| `{"op":"wait","label":"通用"}` | 等待唯一可见标签，可连续等待。同角色、同位置的重复 AX 引用在等待时合并，不能据此选择点击或输入目标。每个标签最多追加 4 次只读观察，等待预算 3 秒。 |
| `{"op":"tap","x":140,"y":270,"until":"关于本机"}` | 只在第一步点击已检查的截图坐标一次，目标标签须为新出现。后续只允许等待。 |
| `{"op":"find","container":"e4","label":"通用"}` | 只在指定列表内查找。最多上滑 4 次，每次用新观察证明同一列表内多行同步上移并出现新行。命中后停下，由调用者看图选择下一步。 |

批量编辑限单行。自动输入优先使用虚拟键盘，支持当前系统拼音键盘上的中文选词和中英文数字混排。纯 ASCII 输入最多 64 个可打印字符，其他文本最多 4096 个 UTF-8 字节。使用单步命令处理需要另选输入方式、逐项审批或保留中间截图的操作。提交、发送、购买、删除和权限决定应单独处理。

计划总预算为 45 秒，已经发出的操作可能稍后才返回。取消或超时会阻止后续派发。读取 `completed`、`steps`、`stopReason` 和最后一份可用的观察。计划的 `ok` 表示达到了指定的局部条件。HID 仅确认排队时，步骤仍保留 `outcome=unknown`，后续不同操作须有新观察证明上一步的目标状态。禁止重放整批或结果不明的单步。若有未处理的剪贴板事务，先核对输入结果和事务归属。

## 实验性原生文字输入

标准模式下，首次使用键盘的 `type`、`press` 或显式 `text-prepare` 会通过已有的触控 HID 连接注册本会话的虚拟键盘。后续输入复用同一条 HID 连接。可以在打开编辑器前执行 `text-prepare`，再从返回的新截图确认布局和焦点。键盘准备完成后会报告 `keyboard.prepared=true` 和 `keyboard.serviceSource=rsd_registered`。状态中的 `keyboard.transport=shared_hid` 表示键盘和触控共用连接。`keyboard.requiresMediaStream=false` 表示键盘无需视频流，预览开关与键盘注册相互独立。

竖屏时，若 `connect` 回执的 `result.support.actionTargets.type` 包含 `focused_native_editor`，完整 AX 显示唯一获得焦点的原生编辑器，且截图确认目标至少部分可见，通常直接使用 `type oN`，无需单独准备键盘。确认当前内容且允许覆盖整个输入框后，可用 `type oN --mode replace --text TEXT --observe`，无需指定光标。焦点校验无法发现同一编辑器里的正文或选区变化。

竖屏时，若本次观察头部同时显示 `ax=partial` 和 `focused_insert=eN`，说明主机已将多条路径识别为同一个已聚焦的编辑器。用截图确认该输入框正是目标、可见且未被遮挡后，可以直接用 `type oN --mode insert --text TEXT --observe` 插入非空文本，无需再次观察、准备键盘或指定矩形。`eN` 仍仅供查看。这个标记不适用于切换输入框、追加到末尾、替换、清空或退格。

其他依赖 AX 识别编辑器的输入，若观察头部出现 `ax=partial`、`ax=unavailable`、`refs=inspect_only` 或 `truncated=true`，应重新观察一次。单独的 `keyboard_focus_at_capture=eN` 或 `keyboard_focus=true` 无法解除这一限制。若仍无法确认编辑器身份，停止依赖该身份的输入。单个 `[eN?]` 仅表示该节点的可见性未知。

需要比对可见内容时，用 `type oN --text TEXT --field-rect x,y,width,height --observe`。键盘就绪后，指定矩形会切换到图像校验，不再实时复核 AX 焦点。图像比较允许少量像素差异，也无法保护屏幕外的文字。若必须保证原文逐字未变才能覆盖，两种校验都无法提供这种保证，应停止覆盖。

首次使用视觉校验时，若键盘尚未就绪，且处于[横屏](#原生编辑按键与横屏文字)或可见区域无法匹配唯一、完整位于屏内的 AX 焦点框，先执行 `text-prepare`。在 `type` 中同时注册键盘并做视觉校验时，矩形须包含整个 AX 焦点框，宽、高各自多出不到 2 pt。准备后用新观察重新确认目标、焦点和内容，按截图量取完整可见输入区域。不要为通过校验而扩大矩形或照抄整屏 AX 边界。

如需在输入前单独准备键盘并观察指定区域，可使用 `text-prepare --field-rect x,y,width,height` 建立文字基准；画面中有视频时可同时给出位于字段外、至多占屏幕 25% 的 `--ignore-rect`。预热仍在启动时，键盘准备后的判稳最多等 500 ms。预览就绪时用全尺寸帧判稳，在读 AX 时再取更新的一帧，否则使用原生截图。先检查返回的新观察，确认字段及焦点后再输入。视觉校验沿用该观察的图源，不能中途切换。未提供字段的旧调用仍兼容。带字段的 type/press 及其 text-finish 后续观察保留字段选项；不需要每次输入前重复 prepare。

已识别的原生输入框通过实时 AX 复核前台应用、控件身份、可见范围和焦点，同时检查锁屏与显示状态。键盘就绪时，按键前检查一次，粘贴在准备剪贴板前和派发前分别检查。软键盘或编辑菜单收起后，AX 仍可能将当前输入框标为 `visible=false`。普通 `type oN --mode insert` 可以沿用完整 AX 中同一应用内唯一、仍在屏幕范围内的键盘焦点，无需再次找到软键盘按键。实时读取仍须指向同一编辑器。该例外不用于点击指定输入框、替换、追加或删除，也不能据此推断输入框为空。

对于已经聚焦、状态明确、没有指定原值的插入，可把注册后核对与准备剪贴板前的核对合并。直接按键还要求源画面和实时检查都确认是空框。跨框输入继续独立核对。焦点检查不取图。直接输入文字时，若最近一次 AX 焦点读取已超过 500 ms，主机可在同一连接、原有时限内补读一次。读取慢本身不会阻止文字输入。补读只更新证据，不重复点击或发键。独立按键和剪贴板快捷键仍要求 500 ms 内的焦点证据。用 `type oN:eN` 聚焦输入框时会校验框内画面和中心点的 AX 命中。首次激活保留整屏校验。从另一个已确认聚焦的输入框切换时，整屏变化只作诊断，点击前和发键前复核原有的[文本、标题和输入框](screen-guard.md#标准模式的跨框输入)。原有节点消失或内容变化会停止输入，仅新增内容不会。仍需确认正在编辑的联系人或文档。显式字段区域保留视觉校验。诊断中的 `preInputChecks` 列出各阶段，`previewFrameReads` 和 `previewFrameReadFailures` 只统计实际预览取帧及失败次数。焦点无法确认时停止，不自动重发。动作后的取图顺序见[动作后观察](#动作后观察)。

订阅委托在已聚焦且原值明确的搜索框粘贴时，可以合并键盘注册后和剪贴板暂存前的焦点检查。暂存后仍要复核。若复核通过但在发键前过期，宿主可在原时限内重新读取一次焦点和剪贴板归属。发键前输入框、显示、连接或事务改变时停止。补读不会再次写入剪贴板或重发按键。

已派发的输入只观察结果。若粘贴和松键已发出，随后 AX 重连，旧观察立即失效。仅当本次事务归属明确、应用和显示未变，且新观察中唯一的原生搜索框身份、位置、焦点和预期全文都匹配时，订阅委托才可用新观察确认回显。如需恢复剪贴板，恢复后仍须用同一条新 AX 连接上的新观察确认内容再提交。

作用域准备使用独立协议操作 `text-prepare-scoped`，旧宿主会拒绝而非忽略字段参数。取消和方向恢复继续遵循原有契约。输入前取图、最终设备检查及派发仍受下述输入预算约束。

`text-prepare` 的 `keyboardPrepared` 和 `inputReportsSent=0` 描述服务准备事实，`keyboardPreparationMs` 只计键盘准备，不含判稳和返回观察。这些字段不证明焦点；截图失败时命令返回非零并保留准备结果，需要另行 observe。发现失败不会发送按键或创建服务。仅适用于 apple-native，旧宿主拒绝未知命令。

原生 `press oN --key return --field-rect x,y,width,height --observe` 现支持向已确认焦点发送独立 Return。完整字段、当前 observationID、全屏保护、方向、请求受理后的验证预算及完整字段的新图校验与 type 相同；省略字段矩形时保护整个屏幕。不聚焦、不访问剪贴板、不自动完成待恢复的粘贴事务。调用方先核对输入结果，按需完成待处理的 `text-finish`，再决定是否发送 Return。Return 由 App 解释，可能搜索、完成、换行或提交；`keyReportQueued` 仅是本地发送事实，`keyEffectConfirmed=false`，结果仍为 unknown，必须检查新图。原生 `type` 的 `auto` 只在系统键盘明确提供换行键、没有发送或提交键的多行编辑器中用按键输入 LF。不会自动追加提交键。`paste` 保留正文中的 LF/CR，`keys` 不接受换行。XCTest 仍使用原有 `press oN:eN --key return`。

`apple-native` 使用 `type oN --mode insert|replace|append --text 'Ab7!?'`，绑定当前观察中唯一获得焦点的原生输入框。也可用 `type oN:eN --text TEXT` 指定原生输入框；需要入焦时内部先检查截图和点击位置实际命中的控件，点击一次，待键盘就绪后复核焦点。已聚焦的框可以部分滚出屏幕；需要点框时，整个输入框须在屏幕内。`insert` 使用当前光标或选区。`append` 发送 Command-Down 请求移动到全文末尾。`replace` 的目标是替换整个字段，通常先发送 Command-A。当已有选区或光标正好覆盖全部差异、原文完整可见且分词边界一致时，自动选词路径可以只输入差异，回执标记 `usedExistingSelection=true`。系统不会额外移动选区。ASCII 路径接受 1–64 个可打印字符，使用 US HID 映射。

默认的 `auto` 在原生编辑器中优先使用虚拟键盘。当前系统拼音键盘可用时，主机在本地分词，输入拼音，从系统候选栏选择目标词，再继续输入英文、数字或换行。不切换输入法，不点击应用的搜索建议来完成选词。`textInputMethod=ime-hid` 表示走了这条路径。`composition` 记录分段、选词和换行的次数，按键数不等于最终字数。优先读取同一 AX 连接中的系统候选浮窗和当前编辑器。精确匹配带编号的候选词时直接发对应数字键，否则补查完整 AX。`keyboardTiming` 分别记录局部读取、完整读取、发键和显示状态读取。选词中断时查看当前编辑器和候选栏，禁止重放整段输入。

当前布局或字符无法通过键盘完整表达时，`auto` 仍可在开始编辑前选择剪贴板。显式 `paste` 及这类回退最多支持 4096 个 UTF-8 字节，保留 LF/CR（包括 CRLF）。只有 `replace` 接受空文本，使用全选后 Delete，不读写剪贴板；即使显式指定 paste，空文本也不创建粘贴事务。

全选或末尾定位只在首段发送一次，每个组合键后释放，再发送下一步。`textMode` 记录意图，`editingShortcutQueued` 只证明本地发送队列完成，`editingEffectConfirmed=false` 不宣称设备完成了定位。取消或通道错误即使发生在定位之后、正文之前，也返回可能执行的不确定结果，不自动重放。默认校验前台输入框身份，光标闪烁或输入框移动不会单独阻止发键。显式传入 `--field-rect` 时仍校验字段图像。普通 UIKit 控件的验收不能代替网页、自定义编辑器或其他快捷键处理器的兼容验证。

显式准备会使旧观察失效；必须检查新图再决定动作。输入前校验设备、会话和显示上下文，并根据所选路径检查编辑器焦点或画面。当前观察作为比较基准，不因 Agent 思考超过 30 秒直接失效；从请求受理开始最多允许 30 秒进入输入，每个截图复核阶段最多 8 秒，最后的剪贴板所有权检查也必须在最后阶段的期限内结束。该预算限制是否能派发输入，不是底层阻塞调用必定返回的墙钟上限。每个字符后释放全部按键，Shift 先独立按下；取消或发送失败尝试释放且不重放文本。结果截图由外部 Agent 核对，`charactersQueued` 不代表已输入字符数，`outcome=unknown` 不自动升级为成功。若随附观察中同一焦点框的全文与要求逐字节一致，回执可标记 `observedEditorTextMatches=true`。这只表示屏幕上的编辑结果，保存或提交仍要看后续证据。

`textInputMethods` 下的 `asciiHID`、`imeHID` 和 `unicodePasteboard` 分别表示可以尝试按键、输入法选词和剪贴板输入。具体键盘布局以当前输入框为准。`capabilities.text` 表示当前可尝试原生输入，`keyboard.prepared` 表示会话的虚拟键盘已准备。注册成功不保证文字已写入，请核对输入后的画面和 AX。断开时先释放按键、移除已核实归属的键盘，再关闭共享 HID 连接。以下原有节点输入与 Runner 检查描述适用于 XCTest 后端。

默认 `pasteboard.policy=replace`。粘贴时只读原剪贴板的版本信息，直接写入新文本，核对新内容与版本后通过虚拟键盘发送一次 Command-V。旧内容会丢失，即使应用没有收到粘贴，新文本也可能已留在设备上。`restorePending=false` 时，键盘粘贴无需 `text-finish`，断开也不写回旧内容。`pasteShortcutQueued` 只表示快捷键已排队。出现系统粘贴提示时先处理提示并检查输入结果，不重发按键。

如需保留旧内容，在启动新宿主前设置 `IPHONE_USE_PRESERVE_CLIPBOARD=1`。复用连接沿用原宿主策略。`policy=preserve` 时先在宿主内存中完整备份，旧内容不可读会导致粘贴无法开始。委托搜索可在原剪贴板身份不变时补读一次。`restorePending=true` 时，先处理粘贴提示并核对结果，再用新观察和事务 ID 执行 `text-finish`。备份正文不写入诊断日志或磁盘。

保留模式下，收尾或有序关闭时仅在内容和版本仍匹配时尝试恢复，无法还原系统记录的写入来源。协议不提供原子恢复。宿主崩溃、断连或回包丢失可能导致无法恢复。`pasteboardRestoreAcknowledged` 表示没有未决的剪贴板清理，默认路径的 `pasteboardRestoreSkipped=not_requested` 表示没有执行恢复。写入结果不明时不重发，`pasteboardRestoreAcknowledged=false` 会使清理结果保持未确认。

原生 `type` 可指定 `--field-rect x,y,width,height`，由调用方在当前原始截图中选择完整输入框，以屏幕 points 表示。局部基准为零变化限制，全屏仍为 1% 变化限制；省略该参数时按原生输入框身份与实际焦点校验。矩形必须在该截图范围内，不自动聚焦、不自动识别输入框，不接受 XCTest/节点引用用法。显式指定字段时，文字与按键均使用下述完整字段的新图校验，不按光标颜色放行。Unicode 路径在剪贴板写入前后各采集一张新 PNG，每阶段最多 8 秒，始终比较原 observation 的指纹，且从请求受理到输入的总预算为 30 秒；最后阶段的期限同时约束后续所有权检查和输入派发；全屏超限立即拒绝。各阶段只做只读校验，不重试输入，也不刷新比较基准。不得缩小矩形去绕开正文或光标。

原生画面差异拒绝现在返回 `result.screenGuard` 的实际变化比例，并将触发拒绝的原图作为 `observation.phase=pre_input_rejection` 附带。`result.rejectedObservationID` 是该新观察，原引用失效；它不是动作后图，不提供 `afterObservationID`，动作仍为 `not_dispatched`。调用方先检查附图，再决定新动作；捕获失败/无差异比较结果的拒绝不保证带图。缓存仍只保留两个观察，关闭会话时移除，需及时保存证据。

## CLI 形式

Runner 的显式 focus/type/clear、编辑按键、元素手势、替换和追加流程见 [Runner actions](runner-actions.md)。每一步使用新观察中的实际引用，并检查截图。

```sh
iphone-use --session "$SESSION" focus o1:e8 --observe
iphone-use --session "$SESSION" type o2:e8 --text '北京' --observe
iphone-use --session "$SESSION" press o3:e8 --key return --observe
iphone-use --session "$SESSION" tap o4:e10 --observe
iphone-use --session "$SESSION" swipe o5:e18 --direction up --observe
iphone-use --session "$SESSION" tap o6 --x 100 --y 200 --observe
```

Runner 不再支持 `type --mode replace/append`，不隐式聚焦。标准模式的上述 HID 模式保持独立契约。坐标与元素形式不能混用；元素 swipe 也支持速度和按住时间，显式端点使用坐标形式。

## 动作后观察

`open/tap/swipe/type/press` 均接受可选 `--observe`，例如：

```sh
iphone-use --session "$SESSION" open com.example.app --observe
iphone-use --session "$SESSION" tap o1:e10 --observe
iphone-use --session "$SESSION" type o2:e8 --text '新内容' --observe
```

每条命令只执行一个已选择的动作。标准模式在宿主设备队列内按动作采集结果，`--observe` 复用其返回的观察；其他路径根据回执调用既有 `observe`。返回单行 JSON：

```json
{"session":"example-session","ok":true,"action":{"id":"action-request","session":"example-session","ok":true,"outcome":"completed","result":{}},"observation":{"id":"capture-request","session":"example-session","ok":true,"result":{"observation":"o2","refs":"current","screenshot":"/example/o2/screen.png","text":"observation=o2 refs=current…"}}}
```

- `action` 完整保留原动作回执，包括 `outcome`、错误及可用输入事实；`observation` 独立保留观察回执。CLI 退出码与顶层 `ok` 表示整组是否成功：动作和观察均成功才为 0 / true。
- standard 普通 `tap --observe` 走原生截图路径时，在点击派发后立即连续截图。在相同设备、会话和显示上下文内，相邻两张通过现有像素比较就选定后一张；有差异就用后一张和下一张再比。1.5 秒是停止发新截图的时间，无固定最短等待。到点仍未判稳时，等最后一张已发出的截图在原请求期限内返回：有效就选它，取图失败就退回同一有效上下文中的最近一张，标记 `stable=false`。上下文已失效或没有有效图时报告观察失败。选图后只读一次 AX，与选定的原图一同返回。完整耗时还包括输入前校验、派发、在途截图剩余时间和 AX 读取。
- Codex 连接工具默认在新建的 standard 会话后台预热预览，独立 observe 在预览就绪时并行读取 AX 和请求之后的全尺寸新帧，二者返回后复核预览归属。如果预览未就绪，立即走原生截图，不等待预热。已尝试预览但无法核实归属时，丢弃这次结果，重新获取原生图和 AX。坐标手势在派发前选用就绪的预览。预览未就绪就走各自动作的原生截图路径。需要视觉校验时按当前观察的截图来源复核。原生观察用新原生截图，预览观察通常用同一预览在本次校验请求后收到的全尺寸帧。坐标手势和针对编辑器的 `type` 聚焦点击可在[健康停帧](screen-guard.md#标准模式的动作前截图来源)时复用最后一帧做校验。无法核实来源时不派发，需重新观察。手动连接可用 `connect --prewarm-preview` 启用后台预热，或用 `--no-prewarm-preview` 禁用主动启动。已由用户打开的同设备预览可在后台绑定后供动作复用，借用不会取得媒体所有权。注册键盘时预览保持运行。断开时宿主只释放自己自动启动的预览，独立预览和录制各自保留所有权。
- 预览判稳适用于 `tap`、`double-tap`、`long-press`、`swipe`、`pinch`、`home`、`text-prepare` 和需要判稳的非编辑按键。手势从最后一次抬指后开始比较全尺寸解码帧。采集进程在新帧到达时对照固定候选帧，连续相似至少 100 ms 才判稳，超出容差或帧序号不连续时重新计时。`tap`、`double-tap`、`long-press` 和 `home` 还要求选中帧的首包在宿主记录最后一次抬指或松键后至少 400 ms 到达。前 400 ms 的帧参与判稳，但不能被选中。两项要求同时计时，无需在 400 ms 后再等 100 ms，也无需原生取图计时。常规纵向阅读滑动要求首包至少晚于抬指 320 ms。其余预览判稳动作没有 400 ms 下限。
- 两种模式的 `home oN` 都要求本会话当前有效的观察 ID，不接受元素引用。距上次观察多久、画面是否变化、预览是否停帧都不影响派发。期间若切换了 App，Home 会作用于执行时的前台界面。用 `--observe` 核对结果，结果不确定时不要重发。
- standard 的 `home` 在派发前释放旧 AX 连接，避免离开 App 后继续查询旧页面。即使退订没有收到确认，只要连接、隧道和工作进程已确认关闭，就可以继续派发。无法确认关闭时，当前会话禁用 Home，需重连并重新观察。再次尝试 Home 不影响新建的 AX 连接。即使释放后派发失败，回执也保留 `result.axReleaseBeforeHome`。预览和控制连接保持运行。
- `home --observe` 在松键事件送出后并行建立新 AX 连接和采样画面，到读树时才订阅 AX。使用预览时，以派发前取得的参考帧为基准，先看到超过全屏 1% 的像素变化，才开始累计稳定证据。选中帧和读 AX 时更新的画面也必须满足这一条件。若短暂变化后恢复原画面，采样期间会继续等待，到期或交付时仍不满足则回退。解码方向改变后即使转回原方向，也会回退。1.5 秒预算从采样开始算，首次变化不会重置期限。取不到参考帧、没有明显变化或无法核实预览归属时，改用原生观察。画面变化本身不能证明已返回主屏幕。
- 对于普通手势，如果完成连续判稳的全尺寸帧距今不足 100 ms，宿主可以并行读取 AX 和导出这一帧。导出时要核对原帧、指纹、预览归属、代次和显示上下文。这条路径只提供判稳时刻的证据，不额外推断读 AX 期间的画面变化。
- 其余情况在选帧后并行读取 AX 和获取同一预览中序号更大的最新帧。已有新帧就立即使用，否则最多等 100 ms。采集进程对照这两帧，只导出新帧的 PNG。宿主核验像素指纹、预览代次和显示方向。期间旋转（包括转回原方向）会作废该次预览观察。取不到有效新帧时走原生补观察，不会重发动作。正常分辨率下，预览判稳窗口默认 1.5 秒。常规纵向阅读滑动在窗口内拿到合格视频帧后，可以继续跟踪减速过程，最长共 2.1 秒。满足条件就结束采样。期限届满时有合格帧但未稳就标记 `stable=false`，没有合格帧则走原生观察。即使判稳，低对比度小字也可能仍在淡入。目标或结果看不清时再做只读观察。
- 转场有时会短暂降低视频帧的有效分辨率。显示归属和方向仍可核验时，判稳跳过这些帧，并丢弃降档前的整屏和局部稳定证据。从恢复后的全分辨率帧起，整屏需重新连续相似至少 100 ms，沿用同一截止时间。到期未满足条件时通常回退到原生观察。仅 `home` 在恢复后的全尺寸帧跨度达到 100 ms 且末帧距今不足 100 ms 时，可用末帧与读 AX 时取得的更新帧复核，仍标记 `stable=false`。选帧后到 AX 发布复核之间再次降档时，仍回退到原生观察。以上情况均不会重发动作。
- 预览就绪时，采集进程在后台用动作前的连续解码帧寻找持续变化的局部区域，无需手工画框。抬指后仅该区域持续变化、框外连续 100 ms 相似时，返回当前截图和新读的 AX。整屏的 `stable` 仍为 `false`。前段回执 `beforeAX.stableOutsideRegion=true` 和 `dynamicRegionPoints`（紧凑文本的 `stable_outside_before_ax_pt`）给出这个区域，坐标与 AX 同为绝对屏幕点。它不表示框内的控件可点，也不修改下一步的前置校验。
- 使用更新帧时，`axFrameChange` 独立比较两张完整截图。只有两张图相似或可定位的差异全部落在上述区域内，才保留顶层的局部判稳结果。若差异越过边界、画面变为全屏或显示上下文不可比较，先前证据只能描述较早的窗口。新内容可能影响目标时应做一次只读观察。预览缺帧或断流不算画面静止。缺少连续帧证据时回执可报告 `insufficient_capture_evidence`。若回退并取得原生观察，`previewFallback=true` 表示判稳结果来自原生路径。
- standard 动作在生成恢复建议时只读取当前控制通道、HID 和会话关闭状态。派发失败时，回执优先采用拒绝该动作时记录的控制状态。显式 `status` 仍返回录屏和预览信息。
- standard 的 `type` 完成按键、输入法选词、粘贴快捷键或清空快捷键，或 `press --key backspace` 发完退格键后（`action.result.transportStatus=sent`），默认先读 AX，再取一张新图（`ax_then_screenshot`）。对已确认聚焦的空框插入，AX 先行最多 280 ms，超过后可并行取图。首次观察仍显示同一空框时可以只补读一次。优先使用就绪的全尺寸预览帧，无法取得有效预览时使用原生截图。`text-finish` 和独立观察一样并行获取新图与 AX。单帧观察省略 `observation.stability`。直接核对目标输入框的内容；若结果尚看不清，可再执行一次只读 `observe`，避免重复输入。
- standard 收到打开应用的回执后直接用原生截图判稳，至少采样 400 ms。`swipe` 使用原生截图时至少采样 320 ms。两者都要求相似帧跨度至少 100 ms，1.5 秒后停止发起新截图。已发起的最后一张图若在采样开始后 2.1 秒内完成，仍可参加同样的相邻帧比较。若常规纵向阅读滑动到预览窗口结束时仍在移动，且没有局部判稳结论，会转到这一次原生采样，选帧后才查询 AX。超时仍未稳定时如实标记，不重复滑动。
- 标准模式使用常规原生截图判稳时（如未使用预览的 `press --key return`），采样预算为 15 秒，独立于派发前的 30/8 秒预算。通常至少观察 1.5 秒。在同一设备、会话、显示方向与尺寸下，以固定候选帧为基准，连续至少 3 帧相似（含候选帧）且跨度至少 0.4 秒，才能判稳。
- 若末帧与动作后第一张原生截图相比，超过全屏 1% 的像素发生变化，满足上述连续稳定条件后可提前结束采样，`postActionStability.settledAfterTransition=true`。画面没变、转场后回到首帧、显示上下文改变、指定了 `--ignore-rect` 或稳定窗口依赖局部容差时，仍保留 1.5 秒的观察要求。提前判稳不跳过后续 AX 复核。
- 常规比较容忍有限色差。另允许每帧至多全屏 0.1% 像素变化，但连续窗口累计差异包围框必须在 320 平方点、任一边 80 点内。此局部容差仅用于动作后就绪，不修改动作前校验或 Runner。返回最后一张原图，`observationID`、PNG、哈希及 `postActionStability` 元数据保持绑定。
- 原生截图判稳对视频等持续变化区域仅沿用本动作明确提供的 `--ignore-rect`；方向/坐标空间变化后禁用旧区域。动作后不会沿用输入前的光标位置，不会把整个输入框排除，也不识别光标颜色。小范围闪烁可满足上述就绪条件；采用常规判稳的动作遇到较大持续运动，在至少三个同几何样本和 1.5 秒观察后返回当前图，标记 `dynamic_or_transitioning`，不要求视频停止。
- 标准模式有判稳帧和 AX 阶段新截图可对照时，默认回执的 `observation.stability.beforeAX` 给出前段判稳结果及原因。`axFrameChange.status` 给出复核结果；有可定位的差异时，`changedBoundsPoints`（紧凑文本中的 `changed_bounds_pt`）用与 AX 控件相同的绝对屏幕点表示：从左上角起算的 x、y、宽、高。它是覆盖全部差异的最小矩形，内部可含未变像素。前段已稳且变化远离目标时可直接使用随附观察；变化可能影响目标位置或结果、或显示归属和尺寸不可比时，再做只读 `observe`。需要像素数和像素坐标时，可从随附的 `snapshot.json` 读取 `metadata.postActionStability.axFrameChange` 中的 `changedPixels`、`totalPixels` 和 `changedBoundsPixels`。预览判稳的变化框覆盖判稳帧至并行读取 AX 时所取的新帧。新帧可能早于 AX 读完，回执中的时间范围可供核对。原生普通 tap 只返回一张选中图，因此省略双帧字段。
- `observation.ok=true` 仅表示取得有效截图。采用连续采样时，读取 `observation.stability.stable`；若为 `false`，回执附上最后的有效截图和原因。采集失败时返回 `observation.ok=false`。两者均保留输入的已知/未知结果，绝不重放输入。视觉稳定也不等于业务动作成功，仍须 Agent 判断。
- 独立 `observe` 保留单次采集语义；`text-finish` 只结束粘贴事务并按需恢复备份，不新增动作后判稳。Runner 的动态观察完成条件见下方执行结果。有限采样不能保证未来不会出现延迟加载，下一次动作仍执行原有前置校验。
- `completed`、`unknown` 和需要刷新的拒绝均继续观察。`unknown` 即使观察成功也仍退出 1；观察不能追认动作完成。
- 会话匹配、`ok=false`、`outcome=not_dispatched` 且 `requiresObservation` 缺省或为 false 时，不刷新，返回 `observation={"skipped":"not_dispatched"}`。这保留了可纠正参数错误后的当前引用。
- 观察失败时，顶层 `ok=false`，原动作回执不变。依据观察错误恢复，再单独 `observe`；不能重放动作。只有成功的新观察提供新引用，动作自带截图没有 AX 引用。
- 不带 `--observe` 的正常输出保持原形状。语法或会话参数错误仍可在请求前失败；后台执行句柄必须续接到命令结束。若整个 CLI 的响应丢失，输入可能已经发生，应先观察，不能重跑原命令。

这个选项由当前 CLI 顺序调用两次既有宿主协议实现，无需宿主能力协商或 Runner 升级，也不会向旧宿主发送可被忽略的新动作字段。它不将动作与观察变成原子事务：其他已接纳请求、App 自发变化或会话关闭可能发生在两步之间。后续其他客户端也可使返回的新引用失效，原有校验仍生效。

已安装的旧 CLI 不支持新参数；先检查动作 `--help`，必要时使用分开的动作/观察或 skill 回退模板。不要把带 `--observe` 的动作再放入动作加观察的模板中，避免重复采集。

## 可控拖动

`swipe` 的起终点规定手指轨迹，不承诺内容滚动多少点或选中多少格。标准模式下，轨迹长度达到 120 屏幕点且以下三个参数全部省略时，按原始截图中的轨迹像素长度计算速度，目标移动时长为 0.4 秒，速度限制在 500–2500 pixels/s。轨迹很长时，移动仍可能超过 0.4 秒。

短距离微调、Runner 滑动或显式指定任一运动参数时，未指定的参数采用下表默认值。需要按原速度拖动时，显式传入 `--velocity 500`。

| 参数 | 含义 | 范围 | 默认值 |
| --- | --- | --- | --- |
| `--velocity` | 移动速度：XCTest 后端采用 XCTest pixels/s；apple-native 采用原始截图 pixels/s。起终点仍用屏幕 points | 大于 0、至多 10000 | 500 |
| `--press-duration` | 开始移动前按住的秒数；可用于先长按再拖动 | 0–5 | 0 |
| `--hold-duration` | 到达终点后、抬手前停留的秒数 | 0–5 | 0 |

例如以下轨迹只能在当前观察确实提供对应滚轮/事件位置时使用，引用和坐标必须替换为实测值：

```sh
# 滚轮微调：降低速度，到达终点后短暂停留，再抬手。
iphone-use --session "$SESSION" swipe o12 \
  --from-x 98 --from-y 385 --to-x 98 --to-y 337 \
  --velocity 100 --hold-duration 0.2
iphone-use --session "$SESSION" observe

# 已重新观察的事件块：先按住，再慢速移动。
iphone-use --session "$SESSION" swipe o13 \
  --from-x 110 --from-y 536 --to-x 110 --to-y 561 \
  --velocity 100 --press-duration 0.5 --hold-duration 0.2
iphone-use --session "$SESSION" observe
```

上述参数是试验起点，尚未证明能让任意 App 的滚轮恰好移动一格。到达目标附近时优先使用明确端点；方向形式移动可见区域的 60%，可能跨多格，降低速度不会缩短距离。例如可见高度 240 点、行距 48 点的滚轮，方向滑动的手指位移为 144 点，约三个行距。

先读当前选中值，按需 inspect 滚轮与子行的 frame，再根据目标差值和行距选择端点。可见且 enabled 的文字不保证支持点击选值；某次文字点击无效后，同类滚轮优先采用已验证的拖动方式。每步后重新 observe 核对实际值；连续无变化或反向过冲时重新检查选中的字段、几何信息及交互方式，不能只把距离越试越小。分钟回绕不保证小时进位，修改开始时间后也需重新核对结束时间。原生 `picker_wheel` 与自定义 `scroll_view` 不能混为同一种能力。

明确端点使用观察 ID，例如 `swipe o12 --from-x ... --from-y ... --to-x ... --to-y ...`。元素引用与端点混用会返回 `invalid_coordinates / not_dispatched`，错误提示指出冲突及修正形式。Runner 可按需追加 `--protect o12:e18` 将该元素作为额外保护区域。标准模式的坐标手势使用默认触点保护，附加 AX 引用会在派发前返回 `native_action_unsupported`。未派发且没有其他失效原因时原引用仍可用。

默认保留画面守卫阈值。`--max-screen-change` 比较的是输入前画面相对观察时的变化，不是动作预计造成的滚动或动画幅度；只有理解具体的守卫拒绝原因后才调整策略。

自动播放视频位于动作保护区域外时，可对当前坐标手势使用 `--ignore-rect x,y,width,height` 精确排除视频的全局比较，保留默认阈值；原生 type/press 同样支持，但必须同时指定完整 `--field-rect`，排除区域不得与字段重叠；不适用于 Runner 元素输入或 Home。范围、路径重叠限制及旧 Runner 兼容性见[动态页面保护](screen-guard.md#页面中的自动播放视频)。

宿主和 Runner 均校验参数及动作预算。以 `起始停留 + 路径屏幕点距离 × 截图倍率 / 速度 + 结束停留` 保守估算，超过 10 秒的请求在派发前返回 `swipe_duration_exceeded`，不消耗当前引用；应缩短路径/停留或加快速度。这个预算用于限制请求的运动过程，不是整个命令的硬超时；XCTest 前后等待及帧检测仍使用现有策略。

成功回执增加 `result.motion`，例如 `{"velocity":100,"pressDuration":0.5,"holdDuration":0.2}`。它表示 Runner 调用 XCTest 时采用的参数，不是从触摸硬件采样出的实测速度。宿主核对它与请求一致；缺失或不一致时保留输入事实及可用结果帧，返回 `unknown` / `missing_swipe_motion_facts`，不重放。`completed` 仍只表示输入结束且画面稳定，目标值必须由调用 agent 核验。

实验性 `apple-native` 后端使用当前截图 `oN` 的屏幕点轨迹，不读取 AX 或启动 Runner。对原生竖屏轴的显示器，支持当前画面为竖屏及左右横屏；两端坐标按本次观察方向映射，旋转后必须重新观察。它按原始截图比例换算速度，至少用一个 1/60 秒采样间隔完成移动，并返回 `motionVelocityUnit=original_screenshot_pixels_per_second`、计划移动时长及实际排队的 MOVE 数量。采样目标为 60 Hz，发送延迟时跳过过期点；速度是计划值，不是设备实测值。整个输入有 10 秒执行期限（释放清理另有最多 3 秒等待）。按住和末端停留沿用 `--press-duration`、`--hold-duration`；Probe 的长按菜单和拖放已完成竖屏及左右横屏验收，验收方法见[测试指南](testing.md)，不外推所有 App。

原生 CONTACT/MOVE/RELEASE 的发送完成不是设备执行确认，因此始终保留 `outcome=unknown`，附带新的截图供外部 Agent 判断滚动方向和目标状态。取消、媒体失活或发送异常时尝试在最后发送位置释放，撤销该会话后续输入能力，不补发 MOVE，不重放动作；需显式建立新会话并重新观察。

原生回执的 `result.recovery` 区分检查结果截图、重新观察、检查媒体状态和显式重连。`result.controlErrorCode` 给出具体不可用原因，原有顶层 `error.code` 与执行事实保持不变。`automaticReplayAllowed` 始终为 false。截图过期不会要求重连；HID 输入或释放已不确定时，即使结果截图可用也必须先处理旧会话清理，再新建会话观察。IPC 失联只要求检查原会话，不能据此认定宿主已退出。详见[原生恢复契约](apple-native-backend.md#control-diagnostics-and-recovery)。

## 宿主与 Runner 的职责

宿主管理引用生命周期和请求；Runner 验证当前作用域和执行目标，执行明确动作。Agent 负责页面理解、选区确认和业务结果。具体校验按动作区分，见 [显式动作契约](runner-actions.md)。

## 执行结果

- `completed`：动作或已验证的无操作完成；不等于业务成功。focus/clear 还要检查 `inputAction.verification`。
- `not_dispatched`：确认尚未进入事件发送。
- `unknown`：可能部分执行；先检查实际结果，不重发。

`execution.started`、`inputCompleted`、`inputAction` 与后续 `observationError` 分别描述事件、原语和观察。画面动态或采集失败不抹去已确认输入。`--observe` 的联合结果可因观察失败返回非零，但必须保留动作事实。

## 兼容性与验证边界

Runner 动作协议 13 要求匹配的 CLI/Runner；旧宿主拒绝新 CLI 的版本 2 动作请求。升级后断开旧会话并重新连接。`inspect` 是历史证据，不能代替新观察。最后一次校验至事件发送仍存在竞态，平台内部执行不能提供通用 exactly-once 保证。替换/追加不再是自动事务，升级步骤见 [Runner actions](runner-actions.md)。

## 原生文本方式与显式完成

仅 `apple-native` 支持 `type oN --mode insert|replace|append --method auto|keys|paste`。省略方式使用 auto；`keys` 为最多 64 个 ASCII 的 US 键码，结果受活动输入法影响；`paste` 允许最多 4096 UTF-8 字节的整段文本，包括纯 ASCII。`auto` 支持在提供换行键的多行原生编辑器中通过虚拟键盘输入 LF。CR、CRLF 或不支持的布局仍走整段粘贴。`keys` 拒绝换行。不会在方式失败后静默改用另一通道。此处 auto/keys/paste 和原生快捷键语义不适用于 Runner；Runner 的替换和追加由 agent 显式编排，见上文。

粘贴回执中的 `result.pasteboard.transactionID` 标识当前事务。触摸粘贴或有待恢复备份时，外部 Agent 确认结果后用 `text-finish oN --transaction ID` 结束事务，媒体和键盘连接继续保留。截图须来自同一设备和会话，且采集于输入尝试结束后。核对结果时长不受 30 秒派发预算限制。`caller_confirmed` 记录调用方确认，`completed` 表示收尾完成，原先未知的 HID 输入仍需根据画面判断。恢复结果不明时检查后关闭会话，不重复写入。

详细的原生事实字段、旧宿主兼容保护和限制见[原生后端](apple-native-backend.md#keyboard-and-clipboard)。

显式指定输入框的视觉校验使用 `field-bound-caret-exclusion-v3`。每个视觉校验阶段仅取一张与基准同源的新图，比较完整字段与整屏，不再等待 A–B–A 光标周期。剪贴板写入前后仍分别校验，两个阶段使用同一原观察；八秒阶段期限、三十秒请求派发期限、取消及未知结果不重放规则保留。

外部 Agent 可在 `type/press oN --field-rect ...` 上指定 `--caret-rect x,y,width,height`，确认原图中可见光标的固定窄区域。后端只检查完整字段包含关系、宽不超过 4 点、高 8–80 点、纵横比至少 3；按原图像素向外取整，在上下端各增加一个原生像素并裁剪到字段内，不横向扩张；回报确认范围 caretRect 和实际排除范围 caretExclusionRect。不识别颜色、背景、笔画或透明度。框只绑定当前 observationID 的本次动作，不自动移动、扩大或继承。框内像素直接排除，框外完整字段仍按原规则比较；整屏降采样前同样排除这些精确像素，不修改实际截图。Agent 错框覆盖的文字变化也可能被忽略，因此需准确确认光标及其抗锯齿边缘，不能用扩大区域消除失败。

缺少光标确认而遇到可疑竖线差异时，返回 `caret_confirmation_required` 和实际拒绝帧的新观察；其他原因区分 `text_field_changed`、`screen_changed`、`input_preflight_timeout`。不要循环重试原引用。`fieldPixelsMatch`、`fieldAppearanceMatch`、`fieldCaretMatch` 分别表示直接匹配、受限外观匹配、显式光标例外；回执附 `caretRect` 和 `caretObservationID`，不再输出时序匹配证据。

`type-with-caret` / `press-with-caret` 协议操作确保旧宿主拒绝未知功能；状态声明 `textCaretConfirmationSupported=true`。截图无法证明不可见焦点，也不能百分百分辨被 Agent 错认成光标的同形文字笔画。Runner 动作后的判稳算法保持原样。详见[光标处理](native-text-phase-matching.md)。

## 原生编辑按键与横屏文字

`apple-native` 的 `press oN --key KEY` 支持 `return`、`backspace`、`left`、`right`、`up`、`down`、`tab`、`shift-tab`、`escape`。默认退格会绑定当前观察中唯一获得焦点的原生编辑器，键盘就绪后再次核对其身份。原框被标记为不可见、完全移出屏幕或失去焦点时停止发键。仅在原观察缺少唯一焦点证据时使用全屏像素校验。其他按键使用截图校验，可通过 `--field-rect x,y,width,height` 保护完整输入框。每次只发送一个按键或明确的 Shift+Tab 组合，包含释放；没有重复次数、任意快捷键或自动补发。Runner 使用元素引用 `press oN:eN`，其实现和验收范围见 [Runner 编辑按键](runner-editing-keys.md)。走视觉校验的按键每阶段仅取一张新图，始终与原观察比较。方向准备和最多一次自有媒体恢复计入请求受理后 30 秒总预算，每个视觉校验阶段的 8 秒从该阶段的新图请求开始计时，方向变化立即拒绝，不循环截图或重发按键。

这些名称表示 HID 键盘操作，不承诺业务效果：Backspace 的删除单位、方向键的光标位置、Tab 的焦点切换、Escape 的取消行为均由前台 App/IME 决定。回执保留 `key`、`keyReportQueued`、`keyboardReleaseQueued`、`keyEffectConfirmed=false`；本地发送完成仍是 unknown，需检查结果截图。Shift+Tab 先单独按下 Shift，再按 Tab，最后释放全部按键；取消或失败沿用同通道释放和不重放契约。

原生 `type` 和 `press` 可用于原生竖屏显示器的竖屏及左右横屏。无需旋转按键 usage；坐标输入框使用当前截图的屏幕点。文字模式、剪贴板所有权与可选恢复、设备/会话/当前观察绑定、派发前复核预算、方向和截图保护保持不变。横屏 AX 无法验证输入框焦点。使用虚拟键盘输入时，若键盘尚未就绪，先用 `text-prepare` 准备键盘。在当前截图中确认焦点，再用 `type oN --text TEXT --field-rect x,y,width,height` 指定完整输入框。旋转后须重新观察。具体真机验收范围见[原生后端记录](apple-native-backend.md)。


## Runner 长按与拖放

`long-press oN --x X --y Y --duration 0.8 --observe` 先核对当前截图，再通过 XCTest 坐标 press 执行按住和释放；时长范围 0.5–5 秒。宿主核对回执中的 duration，缺失或不匹配视为 unknown。长按菜单是否出现须检查新图。

长按后拖动复用 `swipe oN --from-x X --from-y Y --to-x X2 --to-y Y2 --press-duration 0.5 --hold-duration 0.2 --observe`，整条轨迹属于同一动作；不要把 long-press 和 swipe 两次调用视为连续按住。

Runner 新手势均使用截图坐标，不增加元素引用形式；沿用触点/路径局部保护、全屏保护和动作后判稳。验证范围见 [Runner 手势](runner-gestures.md)。

## 双击

`iphone-use --session SESSION double-tap oN --x X --y Y --observe` 在当前截图的一点执行两次按下/释放，适用于 standard 和 runner。坐标为原 PNG 对应的屏幕点，支持竖屏和左右横屏；沿用 tap 的触点邻域、全屏检查及观察/设备/会话绑定。没有元素双击、任意连点次数或间隔配置。Runner 使用 XCTest 坐标 doubleTap，由 XCTest 控制双击节奏；下述毫秒时序和 HID 事实字段仅适用于原生后端。

整个序列属于一个动作，发送前做一次截图预检，两次点击之间不采集截图。每次按下后保持至少 60ms、第一次释放后等待至少 100ms；第二次按下必须在动作起始 300ms 内开始，整个序列受 600ms 执行期限约束。宿主调度和传输可能增加间隔；错过窗口就停止，不把迟到的第二次点击补发成独立点击。持续检查取消和媒体健康，失败时沿用同通道触点释放。

一旦尝试发送第一次触控，后续错误都可能已产生单击或双击效果，返回 unknown，不能自动重放。`contactsAttempted`、`tapPairsQueued`、`hostDownUptimes` 只表示宿主发送事实，不确认设备识别。成功排队也仍需视觉检查新截图。双击选词、缩放等语义由 App 决定。

## 双指缩放

```sh
iphone-use --session "$SESSION" pinch oN --x 195 --y 350 \
  --from-distance 80 --to-distance 200 --duration 0.5 --observe
```

`pinch` 使用 standard 或 runner 的当前截图引用。`x/y` 是截图屏幕 points 中的固定中心，两指沿该图的水平方向对称移动。`from-distance`、`to-distance` 是两指间的完整距离：终值较大表示张开，较小表示收拢；两者至少 20 points 且相差至少 1 point，运动时长为 0.1–5 秒，默认 0.5 秒。输入距离比不保证 App 实际缩放比例。示例坐标仅为格式说明，必须从当前原图选择。

两条轨迹的起终点均须在当前观察范围内；不裁剪越界触点，不添加旋转或双指平移。原生支持 native-portrait 显示器的竖屏及左右横屏，复用当前方向映射、设备/会话绑定、[当前观察与 8 秒动作前复核](screen-guard.md#标准模式的观察时间与动作前复核)、全屏检查，并分别保护两条轨迹及按下邻域。参数不合法在发送前拒绝。

原生执行时每帧包含两个固定身份触点，不串行执行两个 swipe。起始和末端各保持至少 60ms，运动按目标 60Hz 采样，慢发送时跳过过期采样；整个执行期限 6 秒。取消、媒体失活或发送失败时，尝试在原通道以最后尝试位置同时释放两指，释放失败保留不确定状态。任何可能已发送的动作都不自动重放。

`contactCount`、`moveReportsQueued`、`hidStart/hidEnd` 和时序仅表示发送事实，成功排队仍为 `outcome=unknown`。必须检查新图确认 App 是否缩放；`status.capabilities.pinch` 表示控制路径可用，不是效果保证。运行时边界见[原生后端](apple-native-backend.md)。


Runner 捏合使用自写 Objective-C 桥接 Apple XCTest 的事件合成对象，在一个事件中提交两条完整路径。方法签名在运行时核对；不兼容时输入前拒绝。事件标记 App 的 interfaceOrientation，路径在执行边界转换为原生竖屏坐标，不能使用手机 face-up 等物理朝向；此转换不适用于公开 XCTest 坐标点击 API。起末各保持 60ms，两指同时移动并释放；不把距离参数近似转换成元素 pinch 的比例。

Runner 收到完成回执后仍须通过动作后判稳，宿主核对 pinch 距离、时长和坐标单位。提交后异常或等待超时为 unknown，阻止该 Runner 会话后续动作输入；可以 observe 后关闭自己的会话，不补发手势。完整抬手事件交给 XCTest 执行，不通过原生 HID 或全局清理关闭其他客户端。断线期间是否执行完毕不能仅凭宿主回执推断。

## App 生命周期

```bash
iphone-use --session "$SESSION" terminate com.example.probe --observe
iphone-use --session "$SESSION" relaunch com.example.probe --observe
```

两种模式均支持，bundle ID 来自 `apps`；不是坐标动作，无需引用旧截图。操作串行执行，使先前观察失效。`--observe` 沿用动作与截图分开的响应，截图失败不丢失执行事实、不重放命令。现有 `open` 保留启动/激活语义。Runner 使用 XCTest terminate/launch，完成条件及真机范围见 [Runner 生命周期](runner-app-lifecycle.md)。

下述 PID、Apple CLI、取消与剪贴板行为仅适用于 `apple-native`；该模式成功或可能执行后，在同一设备工作队列内附加新截图。

`terminate` 将安装列表的精确 App 目录与进程可执行文件的直接父目录匹配；不按名称、子串匹配，不递归结束扩展或进程树。主进程候选必须唯一，PID/路径在发信号前再次核对。只发送一次 Apple 默认 SIGTERM，再有界查询确认旧进程消失；不升级 SIGKILL。已停止时返回 `alreadyStopped=true`、`terminationRequested=false`，不会发信号。未安装、身份不完整或匹配歧义在派发前拒绝。

`relaunch` 完成上述退出确认后，再核对无目标进程、安装目录未改变，调用一次 Apple `launch --activate`，随后要求进程列表出现与启动回执一致的新 PID。各阶段的 `terminationRequested`、`terminationAcknowledged`、`oldProcessAbsentConfirmed`、`launchRequested`、`launchAcknowledged`、`newProcessObserved`、`previousPID`、`newPID` 独立记录。`completed` 表示这些进程检查完成；`foregroundConfirmed=false`，仍由调用方看图判断是否前台就绪。冷启动不清除 App 磁盘数据，App 自己可能恢复持久化状态；未保存的内存状态可能丢失。

外部进程替换或 App 重装会中止后续步骤并要求新观察。超时、取消、读回失败或丢失回执发生在终止/启动尝试后，返回 unknown，保留部分事实，绝不自动重试或启动。读取使用短超时和整体期限；取消也传播到运行中的 Apple CLI 子进程。有待恢复的粘贴事务时，先看图并 `text-finish`，再执行生命周期命令；这里不会隐式恢复或丢弃剪贴板。

Apple 终止接口只接受 PID，进程列表没有进程出生令牌，因此最后一次核对与发信号之间不能提供原子身份保证。功能保留这一限制，不宣称完全排除 PID 复用竞态。验收方法见[测试指南](testing.md)。


## Runner Home

`home oN --observe` 通过 XCTest 激活一次 SpringBoard。当前观察为 `scope=unknown` 时也可使用 Home。回执中的 `homeNavigationCompleted=true` 只确认激活调用完成，`homeScreenConfirmed=false` 始终保留。Runner 不等待主屏幕静止，需由 Agent 核对返回的截图。

Home 后 Runner 清除当前 App 目标，观察可能为 `scope=unknown`、截图可用而 AX 不可用；用明确 bundle ID 的 open 恢复已知 App 目标。不会把主屏幕图标伪造成可操作引用。Home 的专用回执不改变其他 Runner 手势的动作后判稳。详见 [实现与验收](runner-app-lifecycle.md)。

## 两种模式的录屏

`record-start --duration 60` 与 `record-stop RECORDING_ID` 在两种模式中均使用自有原生媒体接收器和 Apple 视频写入框架。Runner 模式仅为显式录屏创建媒体连接，控制仍由 XCTest 执行；标准模式不会启动 Runner。开始/停止录屏会使旧观察失效，后续输入必须重新 observe。

视频帧不是 observation，文件解码成功不确认动作效果。正常手动/定时停止会在媒体健康且接收完整时保留最后一帧到停止时间的显示时长，原 RTP 时间戳不变；保持区间明确记录，不能作为持续收到新画面的证明。方向变化结束当前片段，不承诺连续旋转录制。详见[共享录屏契约](runner-recording.md)。


## Agent-facing output

Actions, `text-prepare` and `text-finish` accept optional `--agent-output`. Execution, guard thresholds, action outcome, exit status, clipboard ownership and observation references are unchanged. The CLI saves the full JSON response once in a unique private temporary directory (directory `0700`, file `0600`) and returns its absolute `receipt` path. Receipts survive session disconnect and may contain private UI text; retain only as long as the task needs them, then remove the task-owned receipt directory.

The printed response retains errors, recovery, clipboard transaction state and the attached observation, while repeated `preInputChecks` media diagnostics are replaced by one final summary per stage in `agentSummary`. `fieldMatch=pixels` means direct field comparison passed; `caret` means the observation-bound caret exception passed. A missing caret exception is not itself a failure. `mismatches` distinguishes global screen, field, and protected-region changes; deadline/context/transport errors remain separate facts. `nextStep=inspect_attached_observation` never claims visual task success. Do not capture again merely because `requiresObservation` is true when a current observation is already attached.

If saving the receipt fails, the CLI emits the original full response plus `agentOutputError`; it does not replace the execution outcome or retry the action. Without the flag, the existing JSON output is unchanged. See the [native text workflow](../skills/iphone-use/references/native-text.md) and [Codex call template](../skills/iphone-use/references/codex-calls.md).

## Native evidence archive

`connect` and session commands accept optional `--evidence-dir DIR`. The CLI writes its original final response to `receipt.json` and copies any successful returned observation's screenshot and snapshot into a unique `iphone-use-UUID` subdirectory. It returns absolute `artifacts.receipt`, `artifacts.screenshot` and `artifacts.snapshot` paths for the files actually saved. The full receipt retains the original capture paths; use `artifacts` for durable copies after disconnect. A command without a capture saves only its receipt. No extra observation or device call is performed, and progress events are still streamed rather than archived in the final receipt.

The created directory is `0700` and files are `0600`; existing parent directory permissions remain unchanged. Evidence may contain private screen contents. Archive only to a task-owned location and retain it only as needed. `observe` and `inspect` return JSON rather than compact text when this flag is present, so archive paths are visible.

With `--agent-output`, the same archived full receipt backs the concise response; no second temporary receipt is created. Partial archival failure returns the original full response, available artifact paths and `archiveErrors`. Archival failure does not change the device outcome or command exit status, trigger retries, or establish task success. Repair storage or copy surviving files without repeating input. Without `--evidence-dir`, existing output remains unchanged.

## 纯剪贴板与触摸粘贴（两种模式）

显式 `--method touch-paste` 可在 standard 和 runner 中使用；默认输入方式不变。它只通过 Apple 剪贴板服务暂存文本，默认会覆盖剪贴板，不调用 typeText、不创建键盘、不发送 Command-A/V 或 Return。后续长按与点击仍走所选后端的既有屏幕守卫。这个方式用于会因键盘切换或快捷键授权弹窗而关闭的编辑器；它不保证每个 App 都提供 Paste 菜单。

```sh
# 已观察目标编辑器；两种模式都使用截图 oN。
iphone-use --session "$SESSION" type oN --mode insert --method touch-paste --text '中文 English' --observe
# 若 controlAvailable=false，在此停止。由原会话所有者核对清理结果，重连后不要复用旧事务。
# 读取新图，在实际输入框位置长按；每一步使用实际返回的最新引用和坐标。
iphone-use --session "$SESSION" long-press oNEXT --x X --y Y --observe
# 读取菜单截图后，点击可见的 Paste/粘贴。
iphone-use --session "$SESSION" tap oMENU --x PASTE_X --y PASTE_Y --observe
# 核对正文完整且没有意外提交后，结束菜单操作。有备份时一并恢复。
iphone-use --session "$SESSION" text-finish oRESULT --transaction TRANSACTION_ID
```

此方式只接受 `--mode insert`、非空文本（最多 4096 UTF-8 字节，保留 LF/CR/CRLF）与当前截图 `oN`；不接受元素引用、field/caret/ignore 矩形或 replace/append。选区和插入位置由后续可见 UI 操作决定，不能把它当成自动全选或自动移到末尾。无需 `text-prepare`。

准备成功返回 `outcome=prepared`、`phase=awaiting_touch_paste`、`textInserted=false`、`inputReportsSent=0`，并在两种模式中附带新的观察。`ok=true` 只确认准备完成，不能当成输入成功。事务 ID 在 `result.pasteboard.transactionID`，也可从 `status.result.touchPaste` 查看。截图失败会保留已准备事实和事务，须 observe，不能再次 stage。丢失响应时先查询 status 与观察，不自动重放。

事务未完成时，禁止新的 type/press/text-prepare 与 open/terminate/relaunch，避免混合输入或意外粘贴；仍可进行受保护的触摸、观察与断开。触摸 tap/double-tap/long-press 前重新检查剪贴板所有权；外部改动后拒绝触摸，关闭时不会覆盖外部内容。`text-finish` 要求当前、准备之后的新观察，表示调用方已核验正文；它会释放待粘贴状态，不自动验证 UI。未能确认输入时应 disconnect 清理，不能虚假确认完成。仅在保留模式下尝试恢复。

disconnect、空闲回收与有序关闭会释放连接，默认留下本次剪贴板内容。只在保留模式下恢复仍归本事务所有的剪贴板。恢复不确定时不重试写入，清理回执的 `cleanup.touchPaste` 与顶层失败保留该事实。

当前源码新增此方式，不等于旧安装包已支持。新 CLI 对旧宿主使用显式 method 请求；旧宿主会拒绝未知方式，不会回退成普通键盘输入。无需修改手机 Runner 的协议或重装 Runner。

此输入路径不新增键盘事件；Runner 会话启动本身仍可能触发 XCTest 键盘接入。应在目标编辑器分别核对正文、是否意外提交和所选剪贴板策略的结果，不能把菜单点击完成视为文字提交证明。验收流程见[测试指南](testing.md)。
