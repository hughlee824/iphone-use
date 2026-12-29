# Apple native backend

The `apple-native` backend implements standard mode using Apple CoreDevice services and the project's Swift/Objective-C adapters. It provides screenshots and HID input without starting XCTest. The current adapter is validated in the macOS/Xcode/iOS 27 environment; compilation deployment targets are not a compatibility guarantee. See [mode selection](control-modes.md) and [physical testing](testing.md).

## Transport and ownership

The default transport asks Apple's CoreDevice broker for named service sockets and retains its own paired-device tunnel assertion. It validates device identity and attaches Apple's RemoteXPC transport. It does not initiate pairing, alter system protections, or fall back to a different control backend.

The optional `--native-endpoint-inventory` is an explicit diagnostic route, not normal setup. It requires a recent Apple socket inventory and independently checks the service's device identity. Broker failure does not automatically select this route.

Device requests run serially in the session host. Connections, touch/key releases, and clipboard transactions are scoped to resources owned by that session. Preview media belongs to a separate capture process. Unconfirmed input or release remains uncertain; cleanup cannot retrospectively prove delivery.

## Screenshots and input

Standalone standard `observe` requests a full-resolution decoded frame from a ready preview. Its first packet must arrive after the image request. The host verifies the preview binding again after AX completes. Without a ready preview it immediately requests a native PNG. If preview verification fails, the host discards both results and reads a native image and AX together. Eligible single-screen portrait iPhones reuse an Instruments screenshot connection. Duo and unverified rotations retain devicectl display selection.

Visual input preflight keeps the image source of the original observation. A preview-backed visual check requires a full-resolution frame from the same device, session, preview generation and display geometry. Coordinate gestures and the focus tap for a targeted `type` can reuse the latest frame when video packets stop arriving. Editor focus and hit testing still require live AX evidence. The [screen guard](screen-guard.md#标准模式的动作前截图来源) rechecks bidirectional heartbeat activity, decoder readiness and frame identity before dispatch. Other visual checks require a new frame. The host reads the active display and lock state before fetching pixels and again before dispatch. If the screenshot worker supports live state queries at action admission, both checks use its DeviceInfo channel and paired USB Lockdown session. They require distinct requests on the same worker generation and an increasing read sequence on the same Lockdown session. Otherwise both checks use independent `devicectl` queries. The host never changes query paths during an action. Only a JSON boolean `false` for `passcodeRequired` confirms unlock. A missing, invalid or stale reply, a locked device, a dark backlight or a display mismatch blocks dispatch. Obtain a new observation and choose the target again. The guard cannot switch to a native screenshot and continue the same input.

For preview-backed `tap`, `swipe`, `home`, `text-prepare` and non-editing key presses, the capture process compares decoded frames over a continuous 100 ms window. Both `tap` and `home` require the selected frame’s first packet to arrive at least 400 ms after host-side release. The two intervals overlap. For a delegated navigation tap, the host can switch to a fresh native capture after 900 ms without an eligible preview frame. If at least three eligible frames span 100 ms, the sampler can also stop waiting at 900 ms. Moving frames still carry an unstable result. The delegate checks the destination before continuing. A fallback observation does not repeat the tap. See [post-action observation](actions.md#动作后观察) for the parallel AX read, refreshed PNG and recovery behavior. Coordinates use the observation’s screen-point rectangle and actual image dimensions.

Native `open` acknowledges launch separately from foreground readiness. `connect` can establish an observation-only session: require `result.controlAvailable=true` before input and inspect capabilities and recovery. [AXP observations](standard-ax.md) add read-only AX data through an isolated USB helper; ordinary observe requests AX and its selected image source concurrently, records both request intervals and publishes them as non-atomic evidence under one ID. AX failure leaves screenshot observations. There is no OCR, focus traversal or built-in planning model.

Touch gestures use current observation/context checks and the [screen guard](screen-guard.md). Native coordinate gestures treat whole-screen changes as diagnostic unless a global limit is explicitly supplied. Clicks retain local checks; swipes retain touch-down checks while corridor changes are diagnostic. This does not verify page or target semantics; the agent must inspect the current screenshot. HID send completion is a host fact, not a device effect acknowledgement, so a normally queued native input can return `unknown`. Inspect the attached image before deciding what to do next; never automatically replay.

On devices advertising multiple built-in touchscreens, standard mode matches the HID service's `displayUUID` to the observed CoreDevice display identity. It rediscovers the matching surface before each coordinate gesture, then checks the target pixels, display identity, orientation and geometry before dispatch. Folding does not require reconnecting the control session. Ambiguous or missing matches reject input; inventory order and product names are not selection rules. Older inventories without display UUIDs retain the single-built-in-touchscreen requirement. Active or uncertain contacts must be released on their original surface before rebinding.

## Keyboard and clipboard

In standard mode, the first keyboard-backed `type` or `press` registers a session-owned keyboard
on the existing touch HID connection. You can also run `text-prepare` before opening the editor, since
keyboard attachment can change the layout. Unscoped `type oN` binds the observed foreground
text responder. `type oN:eN` binds the specified native editor. If it needs focus, the host
checks that the original editor is fully onscreen, its frame and local image still match, and
the live AX hit at its center identifies that editor. First activation retains the whole-screen
limit. When switching from another confirmed editor, the host records the whole-screen change
and compares text and editor nodes from the original observation before tapping and at each
subsequent focus check. This includes visible custom headings and static text. A text candidate
with a label or value whose visibility query was inconclusive still participates in the comparison,
but cannot establish visibility. Missing or changed content stops input. New nodes alone do not block it. An app
can still switch records without exposing that change through AX. Once the keyboard is ready,
both commands verify the original foreground responder before key dispatch and on both sides of clipboard staging. These responder checks use live AX on the original reader lease and a live lock/display check. They acquire no images and do not require the preview to stay available. Direct text input uses 500 ms as a refresh interval. A slow but successful live read can be renewed once on the same editor and connection within the original deadlines, without repeating a tap or any keystrokes. The interval starts at the final live responder query. Standalone key presses and clipboard shortcuts retain the 500 ms dispatch limit, including time spent verifying clipboard ownership. Lazy keyboard registration can change focus. Normally the first input checks the responder twice after registration. For an already focused, unambiguous editor with known text state, an insertion can combine the registration check with the last live check before staging a paste. For direct keys this also requires an empty editor, confirmed again in the live read. The check after clipboard staging remains independent. Switching editors keeps the separate checks.

A delegated search paste can also combine keyboard registration and the pre-staging check when the original, already focused editor and its exact text are known. If a successful post-staging check ages past 500 ms before any keystroke, the host can renew the focus and ownership evidence once within the same deadlines. This requires the same editor, display, AX reader, input connection and staged transaction. It never restages the clipboard or replays input. An expired second check or a mismatch stops dispatch. The checks report focus age and time spent verifying ownership and control in `preInputChecks`.

With clipboard preservation enabled for a delegated search, a promised clipboard flavor can be read once more before any write if the clipboard identity is unchanged. If the original still cannot be resolved, an already focused, empty search editor can use printable ASCII keys after a fresh preflight. An incomplete backup never permits a clipboard write. A pending transaction, uncertain dispatch, explicit single-step paste or non-ASCII input cannot switch to this fallback.

A focused editor may move partly offscreen. After the keyboard or edit menu closes, AX can
still report `visible=false` for the keyboard recipient. Plain `type oN --mode insert` can
follow the same unique, local responder without software key labels. It must still intersect
the display and match the live focus. This does not establish an empty value, authorize a
focus tap, or relax replacement, append or Backspace. For landscape typing, prepare the keyboard with
`text-prepare`, visually confirm focus and supply the full field bounds with `--field-rect`. Explicit `--field-rect` on `type oN` retains visual checks. Subsequent actions reuse the prepared keyboard.
`text-prepare --rsd-keyboard` remains a compatibility alias. A connection used only for
observation or touch leaves the keyboard unregistered. After preparation, status
reports `keyboard.serviceSource=rsd_registered`, `prepared=true` and the assigned service ID.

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

Standard `type` prefers key reports. With a native editor and a known system Pinyin layout, auto can also compose Chinese, select literal English, and continue with digits. A native text view with a newline key supports LF. The `ime-hid` receipt counts completed segments, selections and line breaks. No clipboard service is used for these keyboard edits. Editing shortcuts request selection or caret movement; the host cannot prove their app-specific effect.

Default paste reads only the previous generation, writes the new text and checks the staged value and ownership before Command-V. It leaves the text on the device. `policy=replace` and `restorePending=false` let keyboard paste finish without `text-finish`. Explicit touch-paste still uses `text-finish` to end the menu transaction. The cleanup receipt records `pasteboardRestoreSkipped=not_requested` when no restore was requested.

Set `IPHONE_USE_PRESERVE_CLIPBOARD=1` before launching a new host to opt into `policy=preserve`. Only this policy resolves the original items into memory and restores them at `text-finish` or orderly shutdown while ownership still matches. Process crashes, lost replies and concurrent clipboard writers limit restoration guarantees.

Each visual pre-input stage for text compares a fresh image from the original source against the original observation. A request-relative dispatch budget prevents stale in-flight work; it does not expire an unchanged baseline merely because the agent spent time reasoning. Explicit caret exclusions are narrow, bound to the original observation, and never inferred from later differences. See [text commands](actions.md#实验性原生文字输入) and the [native text guard](native-text-phase-matching.md).

Both modes also support explicit touch-paste staging without keyboard events; its [prepared outcome and cleanup contract](actions.md#纯剪贴板与触摸粘贴两种模式) differ from ordinary typing.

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
`not_dispatched`. Once a gesture, focus tap or key may have been sent, keep the original `unknown`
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
