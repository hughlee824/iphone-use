# Live preview lifecycle

The preview is for the person watching the task. It does not replace the agent's fresh `observe` / attached PNG, current references or screen guards. Use the same resolved CLI, execution permissions and configuration/state environment as connect for every command below. No client needs to inspect browser content to operate the phone.

## Managed sessions

Use this section for both modes when preflight reports **Managed modes: standard and runner**, and for Codex standard on older CLIs. For ordinary phone control, go straight to observe after connection. The CLI handles background capture and the native window. Reusing a session preserves the current window state, including a manual close. Disconnect only the session you created. No browser fallback is needed.

Only when preflight reports native viewing for the selected mode and the user requests showing or hiding the session window, use `--session SESSION viewer show` or `--session SESSION viewer hide`. Hiding preserves capture. For a requested browser or embedded panel, pass `viewer=false` at connect (shell clients use `IPHONE_USE_CODEX_INTERACTIVE=1 IPHONE_USE_MANAGED_VIEWER=0` for managed sessions) and get the exact URL from the CLI's read-only session `status` when available. A warmup may still be pending. Do not promote a session-owned stream to independent capture by running `preview` just to retrieve its URL. The MCP placeholder `[local preview]` is never a URL or evidence of an open tab. Use the selected CLI’s read-only `status` for an explicit browser request even on older CLIs with an existing preview. Treat the URL as a private read capability.

The browser instructions below apply to legacy browser flows and explicitly requested browser or independent previews.

## Choose the preview browser

When the user names a browser or asks for an embedded panel, open the exact returned URL once in that target. If explicit startup is needed, use `--no-open`. If Runner connect or setup already returned a preview URL, use it directly. If the selected target is unavailable, opening fails or its outcome is uncertain, send the clickable URL in the current chat and leave browser choice to the user.

When the user leaves the browser choice open, Codex follows the [Codex default opening rules](#open-the-preview-in-codex). Use `preview --no-open` only for explicit startup. Claude Code, DeepSeek Harness and portable clients use `preview` once so the CLI opens the Mac default browser.

## Independent capture in newer source builds

If the selected executable's `preview --help` supports `--device`, preview may start directly with `preview --device HARDWARE_UDID --no-open` in Codex, without `connect`, Runner or UI Automation authentication. Use the same browser/tab rules below. The existing session command is a compatibility entry to this independent capture service. Keep one preview record per device and URL across control sessions.

Disconnect or idle expiry releases the session’s own background preview. An independently started preview stays active. Finish an owned preview explicitly with `preview --device HARDWARE_UDID --stop`, unless the user requested continued viewing or the preview was borrowed. Do not stop a borrowed preview. An active recording retains media after preview stops; disconnect ends only that control owner's recording. These lifecycle rules override the session-owned cleanup descriptions below, which remain applicable to older releases. Lock-screen display uses system-provided video; automation's unlock requirement remains separate. Never ask for a passcode in chat.

## Start once per owned session

Without both managed modes, Runner and non-Codex clients default to browser preview after connection. A standard keyboard with `keyboard.requiresMediaStream=false` works with or without preview. For a text task on an older CLI reporting `keyboard.serviceSource=rsd_registered` without that flag or a background warmup, skip manual preview startup to leave media available for the keyboard. Do not ask an extra preference question. Honor an explicit request such as “no preview”, “don't open a browser”, or “只操作手机，不要预览” for the entire task, including reconnects, until the user changes it. Skip starting the service as well as opening the page. If the user later opts out, stop only a preview created by this task with `preview --stop` and obtain fresh references before further input.

Preflight reports **Live preview: available** only when the selected CLI supports `preview`, `--no-open` and `--stop`. If unavailable, continue the supported phone workflow and briefly explain that preview needs a CLI with these supported command forms. Do not automatically upgrade, switch binaries or modes, or repeatedly probe help.

Keep a small task record keyed by the returned device **session ID**: preview skipped, attempted/pending, active with returned URL, or failed. Preserve it across turn continuation/compaction. It is task bookkeeping, not a new persistent user setting. A new session gets a new connection record; also retain the device/URL/browser-tab association across reconnects. The user's opt-out still applies. Never start another connection just to open a preview.

1. For a new connection use its `result.preview`. For a borrowed session use the successful `connect --reuse` status response; it preserves the current preview URL and idle timeout. For an explicitly requested browser with an existing preview or managed warmup, use the [session URL](#managed-sessions) instead of starting another preview. Open it once in the requested browser when available. If the record says attempted/pending, active, failed or skipped, do not issue another automatic start or open another tab. Continue the original execution handle if pending.
2. For automatic browser flows, if a returned `result.preview.url` is an actual URL and its state is not `stopped`, reuse it, record it as active/already handled, and do **not** run `preview` again or separately open the URL. `waiting` is not proof of failure: a static phone screen can hold its last frame with healthy media. If state is unavailable/ambiguous, inspect status once if needed; do not guess that no page exists or restart an existing service.
3. For an unhandled session with no active preview, mark the automatic attempt **before** executing the client-specific command below. Collect completion using the actual client adapter and record the returned `result.url` plus whether opening was attempted. Use the [browser selection rules](#choose-the-preview-browser) for this opening. Subsequent phone actions, observations, task turns and reuse of the same session must not reopen it. If the user closes the page, do not reopen automatically; explicit “show/reopen preview” is a new user request.
4. After starting/stopping preview, obtain a fresh observation (or an app action with a fresh attached observation) before selecting device input. Never reuse pre-preview references, including when startup partially failed.

If preview startup fails or finishes with an uncertain outcome, inspect status once if needed. If an existing URL is found, share it in the chat for manual opening. Follow the bounded port-collision recovery below only for a confirmed collision.

### Open the preview in Codex

- When the user leaves the browser choice open, use the built-in browser (`iab`) for the exact loopback URL returned by the CLI. Record the opening attempt and retain any returned tab ID.
- If the host has no built-in browser capability, or the opener explicitly reports `Browser is not available: iab` before creating a tab, open the **same URL once** with the Mac default browser using `/usr/bin/open` and the URL as a single quoted argument. Record the attempt before dispatch. A successful opener exit confirms handoff to macOS; viewer connections or a visible page can confirm display.
- If opening times out, returns an ambiguous error, or might already have created a tab, immediately send the exact clickable preview URL to the user in the current chat. Do the same if the system opener fails or its outcome is unknown. Keep the existing preview and make no further automatic opening attempt. A pending call should be awaited on its existing handle.
- Respect browser restrictions and permission denials. Keep the same preview service across all opening attempts.

## Reconnect without opening another tab

For a device with an existing task-recorded tab, keep the tab ID and respect the task's preview opt-out.

- If the connection reports `tapPreviewWarmup`, reuse `result.preview.url` from read-only `status` when available. Do not run `preview --no-open` to fetch it, even while warming up. An explicit start makes the stream independent, preventing session cleanup from releasing it on disconnect.
- Otherwise reuse an active preview URL. Only if preview still needs explicit startup, use `preview --no-open` or Runner `connect --progress --preview`.

Do not call the system browser opener on reconnect. If the URL matches, leave the tab alone. It resumes automatically when the source returns. Only navigate the same tab if the URL changes, such as after an upgrade or explicit revocation. Do not open a replacement after an uncertain browser operation or reopen a user-closed tab without an explicit request.

Persistent capabilities survive disconnect and grant read access to future previews of the same device, including background warmups. `preview-revoke --device HARDWARE_UDID [--port PORT]` invalidates that URL and its active source lease; it does not disconnect control or stop a recording. Only revoke when requested. Explicitly stop/start preview to obtain the new URL. Service restart does not restore old sources; explicitly restart preview when its binding is lost. A different device keeps its own waiting page, never an automatic redirect.

## Fixed port and collision recovery

When preflight reports configurable preview ports, the default is `127.0.0.1:8765`. `config get preview-port` reads the effective default; `config set preview-port PORT` saves it in `~/.iphone-use/preview.json` (or `IPHONE_USE_CONFIG_DIR`). `preview --port PORT` overrides just this start. Valid ports are 1024–65535; 0 does not request random allocation. A running preview retains its URL when invoked without an explicit port, even if the saved default changed. A different explicit port returns `preview_already_running`; use the current URL, or stop and restart the owned preview only when changing its port is intended. Newer CLIs return persistent device-bound `/v/<token>/` URLs. Same-device reconnects on the same configured port retain this URL; another device never takes over the entry. Always use the returned URL, including with older CLIs.

Only after a completed `preview_port_in_use` response, the agent may select a different port and retry the selected preview command with `--port PORT`, retaining its browser choice and opening flags in the **same owned session**, without asking the user to choose a port. Record each attempt; allow at most two alternate ports per collision incident. Use a free port identified by read-only local listener inspection, or try a different candidate in range. Do not kill the occupying process, stop another session, reconnect the phone, change backend, or silently save a new default. A CLI-reported port collision has not started that preview's media; an existing recording remains owned and active. On success, open the returned URL once using the client-specific browser workflow. If all attempts collide, report the occupied ports and continue only supported phone work. Other errors, especially `native_media_busy`, are not port collisions and do not authorize this recovery. Older CLIs without `--port` keep their existing behavior.

## Finish

For `reused:true` / `lifecycle.ownership:borrowed`, keep the existing connection, media and preview running on task completion, cancellation or failure unless the user explicitly requests disconnect. Do not run `preview --stop`, close a pre-existing preview tab, or extend the idle timeout automatically. An opt-out in the new task skips opening a page; it does not stop a borrowed preview. Report that the connection remains available until idle expiry. A mode conflict is not permission to disconnect the other session.

For a session created by this task, on completion, cancellation or a terminal failure, disconnect and check the cleanup response unless the user requested keeping it running. Disconnect detaches its preview source and releases its owned media/control resources; the stable viewer service can remain available with a blank waiting page; a separate `preview --stop` before disconnect is unnecessary. Do not stop another task's session or recording.

If the user explicitly asks to keep the session running, stop this task's preview with `preview --stop` unless they also want to keep watching; report what remains active. Stopping preview preserves an active recording. Browser traffic does not renew the CLI session timeout. Do not change global timeout/configuration just to keep a page alive.

If browser tools provide the exact tab created by this task, close that tab when ending the preview. Do not close pre-existing/user tabs, quit the browser, or require desktop automation solely for cleanup. Without a tab handle, the inactive page may remain open after disconnect; report that if relevant. Merely closing the tab does not stop the service. Never claim cleanup succeeded if disconnect failed.
