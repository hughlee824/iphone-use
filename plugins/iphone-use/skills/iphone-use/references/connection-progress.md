# Connection progress and system authentication

When preflight reports support, use `connect --progress`. It streams newline-delimited JSON progress records while pending and ends with the ordinary success/error JSON. It does not change authorization, retry launch, or switch modes. Without this flag the CLI retains its single-result JSON contract.

Before Runner launch, tell the user to keep the iPhone unlocked and complete **Enable UI Automation** on the phone if it appears. Never request a passcode in chat. Do not claim the prompt exists just because startup is slow.

While the command is pending, read each new complete JSON line (retain incomplete lines until the next chunk). For `event=connection_progress`:

- `reason=ui_automation_authorization_required`, `requiresUserAction=true`, `authorization=required`, `evidence=device_log_exact_runner_pid`: Apple's live log matched an authentication request to the exact Runner process launched by this session. Immediately tell the user to complete authentication on the phone. Continue waiting on this execution handle; do not reconnect or launch Runner again.
- `phase=starting`, no confirmed authorization: relay the conditional check-phone guidance. An unavailable monitor means no reliable authorization evidence, not that permission was denied or granted.
- Authentication completion is distinct from command readiness. Only the final `ok:true` proves connection succeeded. A failed attempt may have already exited even if the user subsequently authorized; verify cleanup and changed state before a user-requested retry.

Do not wait for command exit before relaying a human-action event. Use short execution yields (about one second at launch, no more than five seconds while authorization is pending) so a system authentication timeout does not expire while the agent remains silent. Preserve progress separately from the final result; parse the final non-progress JSON as the connection response. Older CLI adapters that assume one JSON document must not be used unchanged with `--progress`.

## Early Runner preview

When preflight reports **Managed modes: standard and runner**, use ordinary `connect --progress` with the adapter's preview preference. The CLI handles the authorization-stage window. If `viewerManaged=true`, leave the window and its URL alone and continue streaming human-action events. Screen activity alone cannot establish authorization or connection readiness.

Only for an explicitly requested early browser or legacy Runner browser flow, use `connect --progress --preview` with Runner mode selected. A task-specific `--port PORT` can override the configured port. On current CLIs this explicitly starts an independent preview that survives disconnect. Stop it only if this task started it and continued viewing was not requested. Never add `--preview` on opt-out or change the saved control mode.

For these browser flows only, a progress record's `previewURL` is an early page URL. Wait for the final connection result before any device action. Open it once using the shared [browser selection rules](live-preview.md#choose-the-preview-browser) and record the session, URL and opening attempt. Reuse that page after readiness: do not issue another preview start or reopen it when the final connection result includes the same URL. With healthy video, authorization updates the status indicator without covering the real phone feed. Without usable video, the page shows conditional startup or confirmed-authorization guidance. Media failure does not establish authorization failure, and does not authorize a reconnect or another preview attempt.

An optional preview error can coexist with successful control startup. Keep waiting on the same command. Never reconnect to recover a window or stop another listener. If an older CLI failed the entire connection, check owned cleanup and require a new user decision before retrying.

The device log monitor is best effort and read-only; it does not modify system permissions, collect passcodes, save raw device logs, or infer authorization from image stalls. Confirmed messages require a single-client association with the launched Runner PID. Unsupported log formats or lost monitoring fall back to conditional guidance. A normal connection/media error has a separate visible message and must not be presented as an authorization request.

This monitor covers Runner **UI Automation authentication only**, during startup or while connected. It is not a detector for all permission prompts. Camera, Photos, location, notifications, and app-specific prompts should remain visible in the live phone feed; do not replace them with “Enable UI Automation” guidance. Identify those prompts from the actual device observation and follow the task’s authorization rules. A generic `requiresUserAction` flag alone does not identify a permission type.

## Setup verification

For authorized setup with **Managed modes: standard and runner**, use `IPHONE_USE_CODEX_INTERACTIVE=1 IPHONE_USE_MANAGED_VIEWER=1 iphone-use setup --device DEVICE_ID --progress` with the exact resolved CLI path. For no window use `IPHONE_USE_MANAGED_VIEWER=0`. For no preview pass `--no-preview` and set both variables to zero. For an explicitly requested browser or legacy setup with preview support, use `setup --device DEVICE_ID --progress --preview` or `--progress --no-preview` on opt-out. Keep the same task port if selected. Older CLIs without these flags use plain setup and phone-side authorization.

Setup emits `setup_progress` for checking, signing, installing, verifying, observing, disconnecting and completion, plus unchanged `connection_progress` events from its verification connection. Stream both kinds while pending, relay confirmed authentication immediately and handle `previewURL` only for requested or legacy browser flows. Use the same short polling and no-relaunch rules as connect. Preview errors are separate `previewError` diagnostics; report them and let the user view the phone, without retrying setup or restarting video automatically.

The verification session belongs to setup. Do not send it app actions or an extra disconnect. Check the final observation and cleanup result, including whether a prior independent preview was preserved. For browser flows only, reuse the exact original tab for that device, navigating only when the URL changes. On failure check cleanup and user readiness before a new authorization attempt. Never treat setup progress or connection readiness as proof of a saved app result.
