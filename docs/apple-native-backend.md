# Apple native backend

The `apple-native` backend implements standard mode using Apple CoreDevice services and the project's Swift/Objective-C adapters. It provides screenshots and HID input without starting XCTest. The current adapter is validated in the macOS/Xcode/iOS 27 environment; compilation deployment targets are not a compatibility guarantee. See [mode selection](control-modes.md) and [physical testing](testing.md).

## Transport and ownership

The default transport asks Apple's CoreDevice broker for named service sockets and retains its own paired-device tunnel assertion. It validates device identity and attaches Apple's RemoteXPC transport. It does not initiate pairing, alter system protections, or fall back to a different control backend.

The optional `--native-endpoint-inventory` is an explicit diagnostic route, not normal setup. It requires a recent Apple socket inventory and independently checks the service's device identity. Broker failure does not automatically select this route.

Device requests run serially in the session host. Connections, touch/key releases, and clipboard transactions are scoped to resources owned by that session. Preview media belongs to a separate capture process. Unconfirmed input or release remains uncertain; cleanup cannot retrospectively prove delivery.

## Screenshots and input

Standalone standard `observe` requests a full-resolution decoded frame from a ready preview. Its first packet must arrive after the image request. The host verifies the preview binding again after AX completes. Without a ready preview it immediately requests a native PNG. If preview verification fails, the host discards both results and reads a native image and AX together. Eligible single-screen portrait iPhones reuse an Instruments screenshot connection. Duo and unverified rotations retain devicectl display selection.

Standard input uses the current device, session, display and orientation. Preview coordinates also belong to a specific live preview generation. Only an explicitly requested [image comparison](screen-guard.md#标准模式的动作前截图来源) calls for another frame. That comparison stays on its original capture source. A lock or display change needs a fresh observation.

For preview-backed `tap`, `swipe`, `home`, `text-prepare` and non-editing key presses, the capture process compares decoded frames over a continuous 100 ms window. Both `tap` and `home` require the selected frame’s first packet to arrive at least 400 ms after host-side release. The two intervals overlap. For a delegated navigation tap, the host can switch to a fresh native capture after 900 ms without an eligible preview frame. If at least three eligible frames span 100 ms, the sampler can also stop waiting at 900 ms. Moving frames still carry an unstable result. The next step receives the observation and release facts. A fallback observation does not repeat the tap. See [post-action observation](actions.md#动作后观察) for the parallel AX read, refreshed PNG and recovery behavior. Coordinates use the observation’s screen-point rectangle and actual image dimensions.

Native `open` acknowledges launch separately from foreground readiness. `connect` can establish an observation-only session: require `result.controlAvailable=true` before input and inspect capabilities and recovery. [AXP observations](standard-ax.md) add read-only AX data through an isolated USB helper; ordinary observe requests AX and its selected image source concurrently, records both request intervals and publishes them as non-atomic evidence under one ID. AX failure leaves screenshot observations. During typing, the host can read the Emoji panel’s heading and return-key caption locally with Vision if the system keyboard hides the app’s AX tree.

Ordinary Agent tools and the Codex delegate share [direct dispatch](screen-guard.md). Explicit screen points retain their coordinates. A current reference addresses the captured geometry. Only a requested comparison can turn pixel differences into a refusal. A release queued on the transport does not establish how the application handled the command.

On devices advertising multiple built-in touchscreens, standard mode matches the HID service's `displayUUID` to the observed CoreDevice display identity. It rediscovers the matching surface before each coordinate gesture, then checks the target pixels, display identity, orientation and geometry before dispatch. Folding does not require reconnecting the control session. Ambiguous or missing matches reject input; inventory order and product names are not selection rules. Older inventories without display UUIDs retain the single-built-in-touchscreen requirement. Active or uncertain contacts must be released on their original surface before rebinding.

## Keyboard and clipboard

The first keyboard-backed `type` or `press` registers a session-owned keyboard over the shared HID connection. Standard `type oN` and `press oN` use the current responder, even when AX is missing or the software keyboard has closed. To change focus, send an explicit `tap`. A [batch](../skills/iphone-use/references/batch.md) can send both actions in one call without waiting for AX focus, visibility or value confirmation.

The caller can use `text-prepare` to prepare the keyboard separately. Optional `--field-rect` and `--caret-rect` request visual comparison. Clipboard preservation can require an additional read of an unresolved flavor before writing. Explicit paste never changes into a different input method on failure.
`text-prepare --rsd-keyboard` remains a compatibility alias. A connection used only for
observation or touch leaves the keyboard unregistered. After preparation, status
reports `keyboard.serviceSource=rsd_registered`, `prepared=true` and the assigned service ID.
`keyboard.used` tracks whether the current registration has sent a non-modifier key. Repeated
preparation reuses the registration. Replacing or closing the keyboard clears this state.

The keyboard reports `keyboard.transport=shared_hid` and `keyboard.requiresMediaStream=false`.
Registration requests service ID `0x100002001`. The host verifies the session's unique product name
or matches the assigned ID in the create reply to the sole new inventory entry.
For explicit paste or clipboard fallback, the host opens a separate pasteboard service on the paired tunnel.
All key reports use the shared HID connection. Disconnect releases pressed keys and removes
only the verified session keyboard before closing that connection. If the shared transport fails,
reconnect before attempting further touch or keyboard input.
A lost registration reply or unconfirmed removal is reported as uncertain.

The standalone Standard Codex delegate can replace a disconnected HID channel once under the original device lock and paired tunnel. Only the task that started observation can request replacement for the immediately affected receipt. The host retires the old reference before opening a new channel. It requires a matching touch surface and display. If the prior keyboard was registered, two new inventories must show that it is absent. Recovery sends no key, touch or removal reports. A later input can register a new keyboard. The receipt records the inventory checks separately from removal of the current keyboard.

Uncertain release, ambiguous registration, shutdown or unresolved clipboard ownership prevents replacement. A confirmed refusal permits resolving a fresh target. After queued input the delegate needs independent evidence of the effect before it can continue. An interrupted search submission requires the exact query and new result content. Closing the keyboard alone is insufficient. Existing sessions retain the explicit reconnect flow below.

Check the actual editor after dispatch. The device can accept the connection and reports
while the focused app receives no text.
The initial standard session and its observation checks still use the regular standard backend.

Standard `type` and continuous search prefer key reports. Auto can select a system Pinyin or US English layout, enter mixed text and request restoration of the starting keyboard. The `inputSource` receipt records the outcome when switching occurred. A native text view with a newline key supports LF. The `ime-hid` receipt counts completed segments, selections and line breaks. No clipboard service is used for these keyboard edits. Editing shortcuts request selection or caret movement; the host cannot prove their app-specific effect.

When a keyboard cannot enter the full text, `replace` can set the focused editor’s AX value and retype one selected original character with HID. The `ax-retype-hid` receipt reports `undoScope=replacement_character`. Undo may leave the whole new value in place. Use explicit `paste` for a single system paste edit. Insert and append retain selection semantics and never set the whole AX value.

Auto uses nearby character counters from the existing observation to estimate the space needed while the IME is composing. The estimate includes retained text, selected text when known, syllable spacing and explicitly marked UTF-16 units. An oversized spelling can use a whole edit through a connected insertion provider or paste. Counters never shorten or reject a request. Apps can still enforce hidden limits. When candidate selection ends with a partial spelling, `possibleClipping` reports progress counts. The next independent auto edit can prefer whole insertion while the same editor retains focus. No text is replayed.

For auto insertion requiring paste on an unused registration, the host can switch between available US English and Pinyin layouts and request restoration. It uses no extra selection, filler or deletion. A used keyboard, a prior layout change or the editing shortcut for append or replace already supplies a first keystroke. The host leaves explicit methods unchanged. iOS may still prompt for paste permission.

When a layout change is unresolved, a fresh view can identify a different keyboard, including an Emoji panel that hides the app tree. The host can correct the layout once per change before the next segment or on return. It records `inputSource.sourceCorrectionAttempted` and counts corrections before typing in `sourceCorrectionsBeforeTyping`. This never repeats text or submission. A `requested` return still lacks confirmation.

The system picker can dismiss itself while Control is held. After a second without a selector keystroke, the driver releases Control and uses the live layout. It can still use the reported keyboard inventory for planning. Late directional keys could otherwise move the insertion point in the editor.

Default paste reads only the previous generation, writes the new text and checks the staged value and ownership before Command-V. It leaves the text on the device. `policy=replace` and `restorePending=false` let keyboard paste finish without `text-finish`. Explicit touch-paste still uses `text-finish` to end the menu transaction. The cleanup receipt records `pasteboardRestoreSkipped=not_requested` when no restore was requested.

Set `IPHONE_USE_PRESERVE_CLIPBOARD=1` before launching a new host to opt into `policy=preserve`. Only this policy resolves the original items into memory and restores them at `text-finish` or orderly shutdown while ownership still matches. Process crashes, lost replies and concurrent clipboard writers limit restoration guarantees.

Each visual pre-input stage for text compares a fresh image from the original source against the original observation. A request-relative dispatch budget prevents stale in-flight work; it does not expire an unchanged baseline merely because the agent spent time reasoning. Explicit caret exclusions are narrow, bound to the original observation, and never inferred from later differences. See [text commands](actions.md#实验性原生文字输入) and the [native text guard](native-text-phase-matching.md).

Both modes support [touch-paste](actions.md#纯剪贴板与触摸粘贴两种模式). This stages text without keyboard events. Separate gestures do not check the clipboard. A menu tap can therefore paste whatever the clipboard contains at that moment. Restoration still checks ownership.

## Control diagnostics and recovery

Read `controlErrorCode`, `controlError`, `hidState`, `sessionClosing` and `recovery` independently of media health. A healthy video stream does not establish control readiness. An action rejected as `native_control_unavailable` may include a more specific cause in `result.controlErrorCode`.

| Cause | Expected response |
| --- | --- |
| `native_release_uncertain` / `native_input_uncertain` | Inspect the effect, close the owned session, then explicitly reconnect and observe; do not replay the old action. |
| `native_session_closing` | Let owned cleanup finish before reconnecting. |
| `native_contact_active` | Check the original pending operation; do not overlap input. |
| `native_hid_disconnected` | The shared touch and keyboard channel ended. Inspect any attached result, close the session if you own it, then explicitly reconnect and observe before choosing a new action. |
| Startup/service/HID failure | Resolve the reported prerequisite; repeated connection attempts alone are not a repair. |
| `native_media_unhealthy` / `native_connection_lost` | Inspect current status and cleanup requirements; do not classify transport loss as an orientation mismatch. |
| Screen/field mismatch | Inspect the exact rejection image and select a new action from the visible state. |

Recovery includes `automaticReplayAllowed=false`. Local IPC response loss does not establish host exit or non-dispatch; check the original session. Error summaries retain sanitized underlying Apple reasons rather than replacing them with guessed authorization failures.

Standard reads the existing RemoteXPC terminal event locally. A successful observation or
`text-finish` can still carry `controlAvailable=false` and `reconnect_and_observe`.
Keyboard paste checks for a known disconnect after the final clipboard identity read, before writing.
Explicit `touch-paste` uses a separate clipboard service. If staging succeeds but control is unavailable,
do not continue the paste or reuse its transaction. Check cleanup with the original session owner.
An interrupted touch-surface lookup (`native_hid_inventory_failed`) sends no input and returns
`not_dispatched`. Once a gesture or key may have been sent, keep the original `unknown`
outcome and release facts. A new connection cannot confirm delivery of a previous input.

### Home service setup

Standard Home requires the current observation ID for the device and session. It can leave
whichever app is in the foreground, regardless of observation age or screen changes.
If the live lock or display check fails, Home is not sent. Resolve the reported
condition and observe again before choosing a new action.
A preview frame can serve as a baseline for post-action observation. Without a usable
baseline, the host can still send Home and use a native screenshot for observation.
When a baseline request fails, `result.previewFrameFailureReason` records the reason.

Standard Home retires the old AX connection before dispatch. If closure cannot
be confirmed, Home stays unavailable for this session, even after a successful observation
on a new AX connection. A rejected Home leaves that new connection intact. Once retirement
has run, `result.axReleaseBeforeHome` records the outcome even if input later fails.

If the separate Home service fails to open, the request returns `not_dispatched` with
`result.phase=home_service_setup` and `result.inputReportsSent=0`. Check
`result.homeServiceErrorCode` and `result.recovery` for the cause and next step.
The first CoreDevice failure keeps the general `backend_error` code. Later Home requests
return `native_home_unavailable` without reopening the service.

Status shows `capabilities.home=false` and the Home-specific recovery under `systemButtons`.
Other controls can remain available. Resolve any reported prerequisite, close the session
you own, then explicitly reconnect and observe before deciding on a new Home action.
A send with an unknown outcome still requires inspection and must never be replayed automatically.

## Media and runtime limits

Explicit preview/recording starts an independently owned media connection, without depending on either control mode. Touch and keyboard control work independently of media. Visual input guards require pixels from the original source and validated display geometry. Lock state, backlight state and black pixels do not by themselves invalidate an observation. Both share streaming, decoding, recording and cleanup code; Runner input still uses XCTest. Ownership conflicts fail rather than stopping another client's stream. See [preview](local-preview.md) and [recording](runner-recording.md) for freshness recovery, orientation changes, validation and resource limits.

Apple runtime/service interfaces are checked at their adapter boundaries but are not a stable public SDK contract. Unsupported shapes or signatures fail explicitly. Last-check-to-event races, app-defined shortcut behavior and transport uncertainty remain limitations. Test affected device paths after toolchain changes; host fakes alone cannot establish compatibility.
