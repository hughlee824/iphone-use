---
name: iphone-use
description: Operate apps on a connected physical iPhone using the iPhone-use CLI. Use when the user asks to use iPhone-use or perform an iPhone UI task. Does not cover desktop or browser automation, or development of iPhone-use itself.
---

# iPhone-use

Choose actions from current phone evidence and verify the task on screen. Workflow version: **0.6.0**. Requires CLI **0.4.0+**.

## Start

Honor client approvals and `IPHONE_USE_CLI`. If Runner may start, tell the user to keep the iPhone unlocked and complete Enable UI Automation **if it appears**. Stream progress. Relay `requiresUserAction=true` promptly, identifying authorization only from accompanying evidence. Keep waiting on the original handle. Read [connection progress](references/connection-progress.md) for authorization trouble, setup or early preview.

**New Standard app task in Codex** — Prefer `start_local` as the first phone call when available and allowed. Include the exact `app`, `goal` and the whole known read-only route below. It creates a fresh connection, observes, opens the app and executes locally. Pass the authorized `device` and pinned `cli_path` when specified. Use `from_home:true` for a required Home start, `idle_search:true` to reject active searches, `scope_title` for an exact visible header and `require` for required text. If the destination needs your judgment, pass just the app and goal with the required checks. Continue on the returned screen.

Check both `connection` and `disconnect`. A completed nonempty route can close automatically after collecting evidence. Use `keep_open:true` when more work is expected. For an open session, finish or hand back safely and follow the normal disconnect rules. Never repeat an uncertain start. See [local execution](references/task.md).

For a new Standard app task in other clients, use `start-local --device UDID --stdin --agent-output` after preflight and device selection when **Standard local start: available**. Follow the [same contract](references/task.md) and disconnect the created session yourself.

For observation alone, reuse, Runner or a CLI without local start, combine preflight, device discovery, connection with reuse and the first observation when supported. Supply the exact authorized UDID when specified. Automatic selection requires one unambiguous connected, paired USB iPhone.

- **Codex** — Call the plugin's `start` once with progress delivery. Use `viewer=false` for no window or `prewarm=false` for no preview. Forward every returned block inside the same call using `image(block)` for PNG and `text(block.text)` for text. Use the returned `cli_path` and `session` with subsequent named tools.
- **Claude Code** — Run `/usr/bin/python3 -I -B /ABSOLUTE/SKILL/scripts/start.py` in Bash. Options include `--device UDID`, `--no-viewer` and `--no-prewarm-preview`. Use **Read** for each PNG and the returned CLI path and session for subsequent commands. See [Claude Code](references/claude-code.md) for quoting and continuation.

**Use separate steps** if required by the user, protocol or approvals, including a standalone `observe` after `connect`. Also use them for unsupported clients, older CLIs, custom setup, browser requests or missing progress delivery. Run `sh scripts/preflight.sh` from this skill's directory (`--candidate` for prereleases or `--source` for development builds). Read the matching adapter for [Codex](references/codex-calls.md), [Claude Code](references/claude-code.md), [DeepSeek Harness](references/deepseek-harness.md) or [other clients](references/generic-agent.md). Run `devices`, then `connect --device DEVICE_ID --reuse --progress` with the physical UDID, supported flags and adapter environment. With **Managed modes: standard and runner**, go directly to observe even when the window is unavailable. For older clients or explicit viewing requests follow [live preview](references/live-preview.md).

Keep the same executable, context and saved control mode. Connection includes status. Check `session`, `mode`, `modeSource`, `reused`, `lifecycle` and control availability. If only observation failed, keep the connection. Never use another task's session ID, kill a conflicting host, repeat a pending or uncertain connection, change modes automatically or switch tools after denial.

## Observe, choose, verify

When checking for a duplicate, compare the complete requested name and identifying fields. Similar labels alone leave the match unresolved. Use an authorized read-only search if needed. Stop on a conflict or if identity remains unclear.

### Default Standard execution

In an open session with `continuous=true` or **Standard continuous: available**, use `run_local` for multi-step read-only work. After mandatory initial checks, make it the **first action** for the whole known route. Keep required separate observations or approval boundaries. Do not split known navigation, searches or scrolling into individual calls. This uses the current Agent and no additional model.

- Codex calls `run_local` with `cli_path`, `session`, current `reference` (`oN`), `goal` and applicable fields below. Include `evidence_dir` when requested. Other clients pass the goal and fields as JSON on stdin to `run-local oN --session SESSION --stdin --observe --agent-output`.
- Include the app launch in that call when allowed. If you must inspect the destination first, use the screenshot and AX attached to `open`. When they establish the required state, pass that same observation directly to `run_local`. Observe again only for missing or unstable evidence or a required separate check.
- Supply `app` to open one authorized app by exact name or ID. `route` lists menu labels in order, including offscreen rows. `queries` lists exact searches and refinements. Use `live:true` for a live filter. `target` opens a result matching that title and optional `qualifiers`. `first:true` allows the first match. Use `reading:"document"` to scroll or `reading:"gallery"` to page through images, plus optional `terms` to collect across screens. Example `{"goal":"Check trail access","route":["Guides"],"queries":["Lake trail"],"target":"Lake trail","reading":"document","terms":["Access"]}`.
- Omit `limit` for normal reading. If needed, use 1–12 swipes. For a section, use `section:true` and put the heading in `terms`. Inspect the returned evidence before requesting more scrolling.
- Use the full label for a scoped search. If the executor returns `searchControls`, check the labels and positions. Correct only the scope and keep the pending query.
- Review the returned evidence, final AX and PNG together. For `next=need_decision`, issue `resume_local` on that exact `oN` with `ticket` and corrected `steps`. By default this replaces the first blocked step and continues the rest. For details see [local execution](references/task.md). Never restart a partial plan or replay uncertain input.
- Use `delegate_codex` only when explicitly requested. For explicit step plans or older CLIs with `task=true` or **Standard task: available**, use `task`. Use individual tools for single actions, state changes and unsupported operations.

Discover unknown bundle IDs with `apps --query NAME` using the installed display name. Try an alternate localized name if needed. Use returned IDs. Commands below follow `--session SESSION`.

| Intent | Command |
| --- | --- |
| Open and observe | `open BUNDLE_ID --observe --agent-output` |
| Tap a Runner element | `tap oN:eN --observe --agent-output` |
| Tap a screenshot target | `tap oN --x X --y Y --observe --agent-output` |
| Capture without input | `observe` |
| Search cached AX | `inspect oN --query TEXT` |
| Release an owned session | `disconnect` |

In Standard with `batch=true` or **Standard batch: available**, use [checked steps](references/batch.md) to fill distinct native fields, wait for labels, navigate with an expected label or find a row. Every step must be known and authorized up front. Group fields when only a completed form screenshot is needed. End the batch at each required screenshot, decision or separate approval. Never batch submissions, sends, purchases, deletions or authorization.

For a newly created empty draft or a user-confirmed empty field, use `before=""`. An unfocused placeholder alone cannot establish emptiness. The host checks live `textState=empty` after focus before any text input. For existing text, supply its exact value and confirm permission to replace it.

Use `--agent-output` only where supported. Read action and observation outcomes separately. **Inspect the attached PNG and AX before the next decision**, including after nonzero exits. Verify the action from that observation. Call read-only `observe` once for each explicitly requested fresh capture. Retry only the image read if delivery failed. `inspect` cannot revive stale references.

- `completed` means execution completed or verified no-op. Check the actual UI result.
- `prepared` means the clipboard is staged without insertion. If `controlAvailable=false`, stop and follow recovery. Otherwise continue the returned touch-paste workflow.
- `unknown` means input may have occurred. Inspect without replay.
- `not_dispatched` means no input sent. Correct the evidenced cause. A current attached observation satisfies `requiresObservation`.

Resume pending or partial output on the same handle. Keep execution facts even if observation failed. Never replay uncertain input. After partial or uncertain text, establish actual contents before any further input.

### Read the screen

AX and PNG share an ID but can differ in time. Use AX for labels, structure and known states, PNG for layout, overlays and missing content. Missing enabled or focus attributes mean unknown. `[e12?]` marks unknown AX visibility. `inspect oN:e12` shows original attributes and hierarchy. Distinguish controls with identical names.

Use screenshot-bound coordinates in Standard. Map displayed image pixels to `screen_points`. AX `@x,y,w,h` gives left, top, width and height in absolute screen points even for nested nodes. `clip=` gives exposed rectangles separated by a vertical bar. Confirm visibility and target on the PNG. Reselect after navigation, scrolling or layout changes.

Keep default guards. For `screen_changed`, `stale_observation`, continuous animation or dynamic taps read [screen guards](references/screen-guards.md). On `stable=false`, inspect the image. `stable_outside_before_ax_pt` and `changed_bounds_pt` describe motion before and during AX acquisition in screen points. `preview_evidence=insufficient` signals missing frame continuity. Observe again when motion or conflicting evidence obscures the target, position or result. Ignore harmless clock animations.

For `outputDeferred=true` follow `nextRead` using `inspect oN --output tN --byte-offset N` on the same snapshot. Concatenate `content` fields for exact text. Use current `refs` only. Archived data never authorizes actions. `outputError` signals a delivery failure.

## Text

**Runner** — Prefer `type CURRENT --text TEXT --observe --agent-output` without `--method` when the exact field has current `keyboard_focus=true`. Otherwise `focus CURRENT --observe`, inspect, then type with the new reference. A visible keyboard alone cannot confirm focus. The backend rechecks identity and focus.

Read [Runner editing](references/runner-actions.md) for replace, append, clear, selection or keys. Runner has no implicit replace or append. `textMethods: ["touch-paste"]` lists an optional method. Use [touch paste](references/touch-paste.md) only when explicitly requested or direct input is incompatible or lacks a usable AX target. Language, emoji and length alone do not justify fallback.

**Standard** — Read [native text](references/native-text.md) before typing. In portrait with `focused_native_editor`, complete AX and one confirmed focused editor, prefer `type oN` without rectangles or keyboard preparation. Before `replace`, verify contents and permission to overwrite the entire field. Neither focus nor visual checks guarantee unchanged text.

To focus and type in one call in portrait, use `type oN:eN` without rectangles when the session supports `native_editor_reference`, AX is complete and confirms the intended native editor is visible, and the PNG shows the entire field unobstructed. The host checks the target, taps if needed and confirms focus before typing. Inspect the returned observation.

With `ax=partial` and `focused_insert=eN` in the current header, confirm the intended focused field is visible and unobstructed in the PNG. For nonempty `insert` only, use `type oN` without rectangles or keyboard preparation. The node stays inspect-only. Otherwise, for AX-based edits, observe again on `ax=partial`, `ax=unavailable`, `refs=inspect_only` or `truncated=true`. `keyboard_focus_at_capture` alone never enables input.

To clear a whole Standard field after those checks, prefer one `type` call with `mode="replace"` and `text=""`. Verify the field is empty in the returned observation. Preserve other text for partial edits. Read [wheels](references/wheels.md) only for picker wheels.

## Evidence and finish

Archive only when requested, to the specified private directory. Pass `evidence_dir` to Codex tools including `start_local` and `start`, or `--evidence-dir DIR` to the Claude helper and native evidence CLI commands. Use returned `artifacts` paths. Older CLIs can use the Codex adapter's fixed output helper. Avoid custom wrappers. Preserve receipt, snapshot and PNG before the next action. The cache retains two observations and disconnect clears it.

Verify requested fields and the resulting saved or sent UI. For feed cutoffs establish the actual date boundary. Continue authorized work without unnecessary reopening or extra cleanup.

Disconnect a still-open **created** session and check its cleanup acknowledgement. Skip this step when the receipt already confirms release. Investigate only missing or failed cleanup. Keep a **borrowed** session running unless explicitly asked to disconnect. Release only owned recording and preview resources. Independent previews need an explicit stop. Report unresolved execution or cleanup.

Read [access recovery](references/access-recovery.md) only for setup or access failures.
