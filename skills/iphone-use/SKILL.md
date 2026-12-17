---
name: iphone-use
description: Operate apps on a connected physical iPhone using the iPhone-use CLI. Use when the user asks to use iPhone-use or perform an iPhone UI task. Does not cover desktop or browser automation, or development of iPhone-use itself.
---

# iPhone-use

Use the local CLI to observe and act on the iPhone. The agent chooses actions and verifies results; execution receipts alone do not prove task success. Workflow version: **0.6.0**; requires CLI **0.4.0+**.

## Start

1. Run `sh scripts/preflight.sh` relative to this skill's absolute directory. Read the relevant adapter in the same tool invocation when possible: [Codex](references/codex-calls.md), [Claude Code](references/claude-code.md), [DeepSeek Harness](references/deepseek-harness.md), or [other clients](references/generic-agent.md). Preflight checks local capabilities, not phone readiness. Honor an explicitly supplied `IPHONE_USE_CLI`; use `--candidate` for prereleases or `--source` for development builds. Keep the same executable throughout.
2. On Codex, follow the [Codex adapter](references/codex-calls.md) to use the plugin’s named tools for actions and active observations. Read the returned action and PNG together. Outside Codex, apply the shell adapter’s environment prefix before connecting, including on reconnect or opt-out. Run `devices`, then `connect --device DEVICE_ID --reuse --progress` with the returned physical UDID and supported flags. A successful connection already includes status. Record `session`, `mode`, `modeSource`, `reused` and `lifecycle`. Never obtain a session ID from another task's files. A conflict needs diagnosis, not killing another host.
3. Keep the saved control mode. Do not add a mode override, change configuration, or automatically switch backends. Runner uses XCTest/AX; standard uses screenshots/HID with read-only AX when available. Standard supports `inspect` and targeted `type oN:eN` on a native editor when `actionTargets.type` includes `native_editor_reference`. Use screenshot-bound coordinates for taps.
4. When preflight reports **Managed modes: standard and runner**, the CLI handles viewing for both modes, including text input. After connection go directly to observe. Skip browser actions, viewer checks and fallback even if the window is unavailable. Codex standard also follows this rule on older CLIs. Pass `viewer=false` for no window or a specific browser, and `prewarm=false` for no preview in Codex tools. For older Runner and non-Codex clients without both managed modes, or for explicit viewing requests, follow [live preview](references/live-preview.md) unless the user declined preview. Preserve borrowed sessions and their media.

Before starting Runner, tell the user to keep the phone unlocked and complete Enable UI Automation **if it appears**. With `--progress`, stream messages using short tool yields. Relay `requiresUserAction=true` promptly, identifying authorization only from accompanying evidence; keep waiting on the original execution handle. Slowness alone does not establish a prompt. Read [connection progress](references/connection-progress.md) only for authorization trouble, setup or early preview.

## Observe, choose, verify

Discover unknown bundle IDs using `apps --query NAME`; use returned IDs, not guesses. Use the installed app's displayed name when known. A localized query with no matches may need the alternate displayed name; no match is not a connection diagnosis.

Commands below follow `--session SESSION`:

| Intent | Command |
| --- | --- |
| Open and observe | `open BUNDLE_ID --observe --agent-output` |
| Tap an observed Runner element | `tap oN:eN --observe --agent-output` |
| Tap a screenshot target | `tap oN --x X --y Y --observe --agent-output` |
| Capture without input | `observe` |
| Search the captured AX tree | `inspect oN --query TEXT` |
| Release an owned session | `disconnect` |

Use `--agent-output` only where preflight advertises it; it is not a global flag. `--observe` returns separate action and observation facts. **Read the attached PNG before selecting the next action**, including after a nonzero exit. Use a usable attached observation to verify the preceding action. If the user explicitly requested a fresh observation at this point, call read-only `observe` once for that step. An unsettled frame alone does not trigger a capture loop or an input retry. `inspect` searches cached data and cannot revive stale references.

An observation pairs AX and PNG under one ID; it is **not an atomic snapshot**. Standard requests AX and one screenshot in parallel; Runner currently collects them serially. Read both: use AX for labels, structure and known states, and the PNG for layout, overlays and content absent from AX. Acquisition times are request bounds, not device sampling instants; host and device clocks are distinct. Reobserve when conflicting evidence prevents identifying the current target, not for harmless clock or scanning animations. AX failure retains the screenshot. Standard still uses screenshot-bound coordinates; Runner's element actions retain their live checks.

Compact AX omits unknown enabled and keyboard-focus states. Missing state attributes mean unknown, never an implicit true/false or permission to act. Known enabled states appear as `enabled=true` or `disabled`; known focus appears as `keyboard_focus=true/false`. Indentation follows the nearest retained ancestor after redundant layout wrappers are folded; `inspect` preserves captured attributes and original hierarchy. Identical names can still refer to different controls.

Standard compact AX starts with `obs` and observation flags. Standalone compact text files add a coordinate legend on the second line. Its unnumbered `[app]` root gives the AX source app and screen bounds when known. Screenshot-only output omits this root. In `@x,y,w,h`, the four values are left, top, width, and height in screen points. For every node, including indented children, `x` is the distance right and `y` the distance down from the screen’s top-left corner. Pass the chosen tap point to `tap oN --x X --y Y` using the same absolute screen coordinates. `clip=` gives the geometrically exposed portion, with separate rectangles divided by a vertical bar. Neither box proves tappability; confirm the target on the attached PNG. In `[e12?]`, the suffix marks unknown AX visibility. Inspect that node with `oN:e12`.

Observe returns the full compact text; inspect pages contain complete attributes. Oversized results set `outputDeferred=true` and provide `fullText` plus `nextRead`. Follow `inspect oN --output tN --byte-offset N` against the same cached observation; concatenate `content` fields (not the annotated `text`) for exact UTF-8 reconstruction. Use each response's current `refs`, never infer action validity from an archived file. Output files are temporary; `--evidence-dir` archives them. `outputError` means presentation delivery failed, not that phone input should be replayed.

- `completed`: execution completed or verified no-op; inspect the actual UI result.
- `prepared` means the clipboard is staged and no text has been inserted. If `controlAvailable=false`, stop and follow recovery. Otherwise continue the returned touch-paste workflow.
- `unknown`: input may have occurred. Inspect without replaying it.
- `not_dispatched`: no input sent. Correct the evidenced cause; a current attached observation satisfies `requiresObservation`.

Partial output is pending: resume the same execution handle, never restart the command to recover its result. Observation/image-read failure cannot erase action facts. After uncertain or partial text, establish actual contents before any new input; never automatically resend the original text.

Screenshot dimensions are pixels; input uses `screen_points`. Map against the image dimensions actually displayed. After navigation, keyboard/layout changes or scrolling, reselect targets and geometry from the new image. Keep default guards. For `screen_changed`, `stale_observation`, continuous animation or dynamic taps, read [screen guards](references/screen-guards.md) before changing guard options. For `stable=false`, inspect the attached observation. `stable_before_ax` describes earlier sampling. If present, `stable_outside_before_ax_pt` bounds the area that continued changing, and `changed_bounds_pt` bounds later changes while acquiring AX. Both use AX screen points. A clear result outside the affected areas may be useful. `preview_evidence=insufficient` means the preview lacked continuous frames. Observe again if the target, its position, or the result is uncertain. Never replay uncertain input.

## Text

**Runner:** prefer `type CURRENT --text TEXT --observe --agent-output` without `--method`. A current `keyboard_focus=true` on the exact input establishes observed focus; the backend still checks live identity and focus before dispatch. If focus is not established, use `focus CURRENT --observe`, inspect, then type using the new reference. Never infer focus solely from a visible keyboard. `textMethods: ["touch-paste"]` lists an optional method, not the default element typing capability.

Read [Runner editing](references/runner-actions.md) for replace/append/clear/selection/keys. Runner has no implicit replace or append. Read [touch paste](references/touch-paste.md) only for an explicit request or concrete direct-input incompatibility/no usable AX target. Language, emoji and length alone do not justify fallback; uncertain input never justifies replay via another method.

**Standard** — Read [native text](references/native-text.md) before typing. In portrait with `focused_native_editor` support, complete AX and one confirmed focused editor, normally use `type oN` without rectangles or separate keyboard preparation. Before `replace`, check the contents and permission to overwrite the entire field. Neither focus nor visual checks guarantee unchanged text.

With `ax=partial` and `focused_insert=eN` in the current header, confirm the intended focused field is visible and unobstructed in the screenshot. For nonempty `insert` only, use `type oN` directly without rectangles or keyboard preparation. The node stays inspect-only. Otherwise, for AX-based edits, observe again on `ax=partial`, `ax=unavailable`, `refs=inspect_only` or `truncated=true`. `keyboard_focus_at_capture` alone never enables input.

**Clear a whole field in Standard.** After those checks, prefer one `type` call with `mode="replace"` and `text=""`. It selects all and deletes the contents. Skip the edit menu and verify the field is empty in the returned observation. For partial edits, preserve the rest of the text.

Read [wheels](references/wheels.md) only for picker-wheel work.

## Evidence and finish

When evidence is requested, preserve the returned screenshot, snapshot and receipt together before the next device action; the cache keeps only two observations and disconnect removes it. When preflight advertises native evidence, append `--evidence-dir DIR` to connect and session commands; use returned `artifacts` paths. Older CLIs can use the fixed output helper described in the Codex adapter. Use the selected client adapter; do not generate execution wrappers. Retain connection mode evidence from the existing receipt. Archive only to the requested private directory; ordinary tasks need no extra reports.

Verify requested fields and the resulting saved/sent UI. Continue authorized work; do not impose a fixed route, extra reopening step or cleanup the user did not request. For feed cutoffs, establish the actual date boundary; a relative label alone may be insufficient.

For a **created** session, disconnect and inspect its cleanup acknowledgement. A complete acknowledgement needs no extra status or process query; investigate only missing/failed cleanup. For a **borrowed** session, leave it running unless the user requests disconnect. Release only owned preview/recording resources; newer independent previews need their own explicit stop. Report unresolved execution or cleanup honestly.

For setup, missing CLI, discovery timeouts or other access failures, read [access recovery](references/access-recovery.md). Do not preload recovery references during normal execution.
