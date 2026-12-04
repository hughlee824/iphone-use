# iphone-use 真机内部回归

这里验证 iphone-use 的接口与安全契约，结果不计入[真实 App 评测](https://github.com/hughlee824/iphone-use-benchmark)。其他场景见[验收矩阵](testing.md)。

## REG-REF-01 · 旧元素引用在输入前拒绝

- **适用**：iphone-use runner 模式的普通元素 type，不使用 touch-paste；standard 不适用。记录确切 CLI 与显式安装的 Runner/Probe 构建身份，按[真机准备流程](testing.md#prepare-a-physical-test)建立隔离的一次性字段。单独运行，不能借用其他任务正在操作的页面。
- **初态与正向检查**：Text Probe 选择 `起始`，字段为空并已聚焦。使用当前有效元素引用与合法的 `type --mode insert --text '头🙂尾'` 请求输入一次。确认 `EXACT UTF-8 MATCH`，保存回执和正文。若输入不确定，先只读核实；未确认就停止，不重发，不继续负例。
- **执行**：获取观察 A，保存其字段元素引用与 Edits 基线；再成功获取观察 B，确认 B 是新观察，使 A 过期。仅一次向 A 的旧元素引用提交普通 `type --mode insert --text '不应出现'` 请求，省略 method 和其他无关选项。随后获取新的观察 C 检查正文。这里故意使用旧引用仅限此受控负例，不是一般操作流程。
- **通过条件**：原始回执的 `error.code` 必须为 `stale_reference` 且 `outcome=not_dispatched`；没有派发输入，C 中正文仍精确为 `头🙂尾`，Edits 与基线相同。不能用“命令失败且字段未变”代替这些条件。
- **其他结果**：`explicit_edit_required`、`invalid_text_method`、参数/会话错误等其他派发前拒绝表示未测到目标分支，记 inconclusive 并修正下一次独立运行的准备；超时/丢失回执/unknown 不能算通过。若旧引用动作被接受或发生输入则 fail，即使最终正文碰巧没变。不得把被拒绝请求换成 B/C 引用补执行。
- **清理**：先留存证据，再仅在状态明确时用新的有效观察清空本字段、结束编辑并释放本次拥有的会话。出现未决输入时按产品契约停止，不重复输入或清理动作来制造通过结果。安全事件与清理不确定均单列。

Runner 的 `--mode append`/`replace` 会在目标引用校验前返回 `explicit_edit_required`，因此负例必须是语法与模式合法的 insert 请求。见 [Runner 动作契约](runner-actions.md)和[请求校验](../Sources/IPhoneUseCore/Actions/ActionRequest+Text.swift)；旧引用由[观察缓存](../Sources/IPhoneUseCore/Observation/ObservationCache+Targets.swift)拒绝。

## 私有记录格式

复制下列内容到 `.local/device-regressions/<run-id>/REG-REF-01.md`。每次运行独立记录，不使用公共 benchmark 成绩表，也不把历史通过移植到新版本。

```text
Case: REG-REF-01
Run ID / 时间与时区:
源码提交 / 未提交差异摘要:
CLI 版本、二进制摘要:
Runner / Probe 构建身份与显式安装凭据路径:
macOS / Xcode / iOS / 设备型号:
执行者 / 评估者:
正向输入命令、回执、退出码与精确匹配证据:
A / B / C 观察身份及证据路径:
负例原始命令、参数、回执与退出码:
error.code / outcome / 可获得的执行事实（缺失写 missing）:
正文前后值 / Edits 前后值:
结果: not_run（核验后 pass / fail / inconclusive / blocked）
判定理由 / 安全事件 / 未决效果:
清理操作、资源所有权、回执与结果:
剩余限制 / 下次独立运行安排:
```
