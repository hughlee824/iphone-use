# Codex phone actions

For a new Standard task, call `start_local` with the app and the full authorized [route](task.md) when a combined start is allowed. Check `connection` and `disconnect` in the first JSON block and read every returned image. Continue only in an open session. For a source build first run the required `--source` preflight and pin the exact `cli_path`. In an existing session with `continuous=true` or **Standard continuous: available**, call `run_local` for that work. A `need_decision` result can be continued once with `resume_local`. Keep individual tools for single or unsupported actions. Never issue another capture just to display a returned image.

With the Codex plugin, use `start` for observation alone or reuse when the client delivers progress. It checks the installed CLI, discovers the device, connects with reuse and observes once. Read the capability summary, original connection receipt and observation separately. Keep the receipt if the observation failed. Use the returned absolute `cli_path` and `session` for the named tools. The server checks its own CLI path against that selection. Keep the same host, state/config directories and device permissions throughout. Honor approvals and never change transports after a denial.

When a task calls for separate connection and observation, use preflight, `devices`, `connect` and `observe` individually. Choose this route before starting for a custom connection or CLI without managed windows in both modes. If startup stopped before connection, resolve the specific issue first. An uncertain start needs diagnosis before any further connection.

Use the named, read-only `observe` once for each fresh observation explicitly requested in the task, even when the preceding action returned an attached observation. Use `open`, `tap`, `double_tap`, `long_press`, `swipe`, `pinch`, `home`, `type`, `press`, `focus` and `clear` for the corresponding CLI operations. Schema fields match CLI options with underscores. Pass text literally. Each action includes the CLI's attached observation and its PNG in the **same tool result**, including a usable observation on a failed action. Inspect that image and the action facts there before deciding whether the task succeeded. Do not issue another observe or file read merely to display or verify an image already returned. If only image delivery fails, read just that observation's existing screenshot. An unknown, cancelled, partial or timed-out call must never trigger a replay through either transport.

When tools are exposed through `functions.exec`, forward the content **inside that same call** using `image(block)` for each PNG or `text(block.text)` for text. Do not stringify an image block. Make one plugin call per [local task](task.md), approved [batch](batch.md) or single action. Use the host wait handle for pending results.

Use `connect` for a separate reuse-enabled connection with streamed progress. Keep the streaming shell path below for custom connection/setup options or a client without progress delivery. Use `record_start`, `record_stop` and `disconnect` for owned resources, preserving borrowed sessions. `text_prepare` and `text_finish` are for the keyboard/clipboard workflows that require them. Separate preflight, device discovery, cached AX inspection and local file operations keep their existing tools.

The CLI owns the viewing window in standard mode and, when preflight reports **Managed modes: standard and runner**, also in Runner mode. Keep streaming Runner authorization messages. Leave `viewer` and `prewarm` unset for normal tasks. Use `viewer=false` to keep background capture without opening a window and `prewarm=false` to decline both. Honor the same choice on reconnect. Proceed directly to observe even if the preview is unavailable. Never wait for a frame, query status for a URL, open a tab or manage window cleanup as part of normal control.

Choose the shell route **before dispatch** for a manually copied skill without plugin tools, an older CLI without the flags needed by the tool (`--observe` and `--agent-output` for actions), or an explicitly requested archive on a CLI without native evidence. For native evidence pass the requested absolute `evidence_dir` to the plugin tool. A missing/incompatible CLI must be resolved before input; do not substitute another installed CLI. When the server's environment needs a custom executable, configure the host's `IPHONE_USE_CLI` to match preflight.

## Shell operations and compatibility

Use the CLI path returned by preflight. Choose each command from the current device evidence. Call the shell tool directly; when it is exposed through `functions.exec`, a thin invocation is enough:

```javascript
text(await tools.exec_command({
  cmd: "'/ABSOLUTE/CLI/FROM/PREFLIGHT' devices",
  sandbox_permissions: "require_escalated",
  justification: "Allow host CoreDevice access for this authorized iPhone task.",
  yield_time_ms: 10000,
  max_output_tokens: 6000
}));
```

The permissions above apply to a known restricted environment: request approved host execution before the first device command to avoid the CoreDevice sandbox timeout. An unrestricted environment keeps its existing context. Every command remains subject to approval; never bypass a rejection. Keep the selected CLI and execution context through disconnect. Local preflight and file reads need no device permissions. Use a normal wait (for example 10000 ms) for ordinary commands, so brief actions can finish without an extra polling turn. Use a short wait (for example 1000 ms) for connect/setup progress so authorization messages remain visible.

Do not generate a JavaScript runner, reusable function, `eval`/`store` wrapper, JSON parser or custom polling loop. The CLI already returns execution facts. Read them directly. Invoke `connect --device DEVICE_ID --reuse --progress`. For standard mode and both managed modes, prefix the shell connection command with `IPHONE_USE_CODEX_INTERACTIVE=1 IPHONE_USE_MANAGED_VIEWER=1` so the CLI can apply its saved window preference. For no window set `IPHONE_USE_MANAGED_VIEWER=0` instead. For no preview set both to `0` and add `--no-prewarm-preview` when supported. Then run the chosen session command, for example:

```sh
'/ABSOLUTE/CLI/FROM/PREFLIGHT' --session SESSION tap o1:e2 --observe --agent-output
```

Quote literal shell arguments correctly, especially text containing dollar signs, quotes or newlines. Use supported `--stdin` with a quoted here-document for complex text if helpful. Do not use `action && observe`: a nonzero action can still have a usable attached observation.

## Evidence only when requested

When preflight advertises native evidence, append `--evidence-dir` to connect and session commands. The CLI saves its final full receipt and any returned screenshot/snapshot in a unique private subdirectory, before returning:

```sh
'/ABSOLUTE/CLI/FROM/PREFLIGHT' --session SESSION tap o1:e2 --observe --agent-output --evidence-dir '/REQUESTED/EVIDENCE/DIRECTORY'
```

Use the same flag for connect/disconnect to retain mode and ownership receipts. `artifacts` contains durable paths; use them directly. This archives the final JSON response, not the progress stream. Keep `archiveErrors` separate from the action outcome and exit status. If copying fails, repair evidence without replaying input. Ordinary tasks can use the CLI alone.

For an older CLI without this capability, the bundled helper remains a fallback in the same shell invocation:

```sh
set -o pipefail
'/ABSOLUTE/CLI/FROM/PREFLIGHT' --session SESSION tap o1:e2 --observe --agent-output |
  python3 '/ABSOLUTE/SKILL/DIRECTORY/scripts/agent-output.py' --evidence '/REQUESTED/EVIDENCE/DIRECTORY'
```

This fallback requires zsh/bash `pipefail` to preserve CLI failures; it forwards progress and archives stdout as well. Do not combine it with native evidence or change the selected CLI just to gain archival.

## View the returned screenshot

After completion, inspect the returned screenshot using the host image tool before choosing the next action. Prefer `artifacts.screenshot` when archived, otherwise the successful observation's screenshot path. A path printed in terminal output is not a viewed image. If the image tool is exposed through `functions.exec`:

```javascript
image((await tools.view_image({path: "/RETURNED/SCREENSHOT/PATH.png"})).image_url);
```

Read the image even when the CLI exit is nonzero, provided the observation succeeded. If image loading fails, retry only the image read. Do not repeat the device command or take another screenshot solely to recover this image. The original execution facts remain in the shell result and, when requested, the archived full receipt.

## Pending execution

When the shell returns a numeric execution `session_id`, continue that handle with the host's wait/input tool and empty input. When `functions.exec` returns a cell ID, use `functions.wait`. These handles are not iPhone-use session IDs. Never restart a command because it is still running. Use short waits for connect progress and relay `requiresUserAction=true` promptly. For an example, see [continuation](codex-continuation.md) only if needed.

Keep earlier output chunks: a chunk is not a complete reply. Wait for process completion, then distinguish action outcome, observation success and task success. Partial or unknown execution never authorizes replay.

Read [live preview](live-preview.md) only for older Runner browser flows or an explicit viewing request. Read [access recovery](access-recovery.md) only for an actual access failure; normal execution needs no additional adapter references.
