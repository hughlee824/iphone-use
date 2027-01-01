# Standard-mode text

Use [ordered steps](batch.md) for an explicit `tap` followed by `type` in one call. If you need to decide where to type after the tap, inspect its result first.

Read this once before native text input. Reuse the established executable, execution context, session, keyboard readiness, latest inspected observation and any pending clipboard transaction.

Standard mode registers its USB/RSD keyboard on the first keyboard-backed `type`, `press` or
`text-prepare`. With `keyboard.requiresMediaStream=false`, leave any preview running during
input. When preview is off, typing still works. Leave the input method on auto. The host can switch between available US English
and Pinyin keyboards, mix these with digits, and insert line breaks in multiline fields with a
newline key. It attempts to restore the starting keyboard. A requested restoration can still be
unconfirmed, especially with the Emoji panel.
Let the host choose candidates. App search suggestions can change and do not confirm text input.
Unsupported text, layouts or a spelling that may exceed a visible character limit can use paste. Auto may switch layouts for the first paste on a new keyboard and request restoration. By default paste replaces the device clipboard and leaves the new text there, even if the app never accepts it. For preservation, set `IPHONE_USE_PRESERVE_CLIPBOARD=1` before launching a new host. Reuse keeps the active host's policy. Check the resulting field.

These instructions cover keyboard input. For [touch-paste](touch-paste.md) in either orientation, use `oN` with `insert` and omit all rectangles. Skip keyboard preparation for that method.

## Direct keyboard input

A host reporting `system_keyboard` in `result.support.actionTargets.type` sends `type oN` and `press oN` to the active system keyboard in portrait and landscape. No separate `text-prepare` or AX focus reading by the caller is needed. The caller chooses the destination. Check it in the current picture or tree.

`ax=partial`, `ax=unavailable`, `truncated=true` and missing focus information can limit what you know. They do not prevent keyboard input. `keyboard_focus_at_capture` and `focused_insert=eN` describe the captured view. `[eN?]` means visibility is uncertain.

Commands follow `iphone-use --session SESSION`. Use `--observe` and `--agent-output` when supported. In Codex use the corresponding plugin tool with the same reference and mode.

| Intent | Command |
| --- | --- |
| Clear the entire field | `type oN --mode replace --text "" --observe --agent-output` |
| Replace the entire field | `type oN --mode replace --text TEXT --observe --agent-output` |
| Append at document end | `type oN --mode append --text TEXT --observe --agent-output` |
| Insert at the current caret or selection | `type oN --mode insert --text TEXT --observe --agent-output` |

To clear the whole field, prefer empty-string replacement. In Codex, pass `mode="replace"` and an explicit `text=""` to `type`. This selects all and deletes in one call, without a long press, a selection menu or a separate Backspace. Verify the field is empty in the returned observation. If already empty, no edit is needed.

Use `replace` only for whole-field edits. Auto may use `ax-retype-hid` to set the entire value and retype one selected original character. A single Undo may leave the replacement in place. Use explicit `paste` if you need the app to receive one system paste edit. `append` moves to document end. `insert` types at the current selection. Explicit `keys` sends printable US-mapped ASCII through the active layout. Explicit `paste` uses the clipboard.

## Changing focus and visual checks

Standard `type` and `press` take only the current `oN`. To change focus, request `tap oN:eN` or a coordinate tap. Use the new observation ID for the next command. No focus confirmation is required. `press` sends just the requested key. Return can accept a pending IME composition, submit a search or add a newline, depending on the current keyboard.

To request an image comparison use `type oN --text TEXT --field-rect X,Y,WIDTH,HEIGHT --observe`. This is optional in either orientation. Measure the complete visible field in screen points. Use `--caret-rect` only to exclude a visible blinking caret from that comparison. Pixel similarity cannot prove focus or unchanged text. If you choose to run `text-prepare` first, use its new observation.

## Verify and finish

Inspect the returned PNG and AX even when the HID outcome is `unknown`. When `observedEditorTextMatches=true`, the same focused editor showed the exact requested value. Continue from that observation if the evidence is clear. Saving or submitting still needs its own evidence. The virtual keyboard sends Command-V for clipboard input. An app can also request clipboard access later, including after a requested restore. If a paste permission dialog appears, resolve it within the user's authorization and inspect the result. Permission approval alone cannot establish that text reached the field. If the editor closed or the text is hidden, use bounded UI recovery to reopen the same draft and verify it without typing again or submitting to test the result.

An `ime-hid` receipt describes keyboard composition. If it stops partway, inspect the current text and candidates before deciding what remains. `possibleClipping` reports how much spelling appeared and how many requested characters remain. A new edit in the same focused field may use a whole insertion. Never replay uncertain input. Keyboard-only edits have no clipboard transaction.

Keyboard paste with `policy=replace` and `restorePending=false` needs no `text-finish`. Verify the actual field before continuing. When `action.result.pasteboard.restorePending=true` (under `result` without `--observe`), use `text-finish oN --transaction TRANSACTION_ID --agent-output` with the current observation and returned transaction ID **only after seeing the intended text**. This records caller verification and attempts to restore the backup. Inspect its new observation before submitting or editing again. If verification remains impossible, report the uncertainty and disconnect an owned session for pending clipboard cleanup.

Use the latest observation. Inspect the resulting text and keyboard. The executor does not verify that the app accepted the edit.

## Recover from evidence, once

Registering a hardware keyboard can hide an app's composer. If the editor disappears, inspect the new layout and re-establish focus before typing. If using visual checks, reselect the full field.

- `not_dispatched` means the operation did not send input. Review any attached observation and use its ID for the next decision. Treat a partial edit or uncertain delivery separately.
- `agentSummary.comparison.fieldMatch=pixels`, `appearance`, or `caret` means the field matched, not that the whole screen or deadline passed. Read `error`, `mismatches`, `preInputDeadlineExceeded` and stage summaries together. A direct pixel match needs no caret exception.
- If a requested image comparison fails, inspect the current PNG or obtain an observation before deciding how to proceed.
- For an identified video outside the field, supported preparation/input accepts one `--ignore-rect` in screen points, at most 25% of screen. It must exclude neither any part of the field nor adjacent static controls/task context. Do not expand it into a horizontal strip.
- A changed layout is new evidence, even when the preceding click returned `unknown`. Reassess the target on the current image. If using visual checks, reselect the complete field and any exclusions. A verified missing effect does not authorize replaying text or a submission. Stop when the effect remains uncertain and there is no safe, evidenced next action.
- If an image is unavailable or the result remains unclear, recover observation without replaying input. Do not call `text-finish` claiming visual verification before it occurred. If restoration is unconfirmed, preserve transaction facts and follow recovery; do not automatically repeat restoration.

Unchanged repeated failure needs new evidence, not a retry loop. On task completion, disconnect the owned session and check cleanup. Keep private receipts local; no separate report/archive is needed unless requested.

## Single-frame caret contract

Each visual pre-input check requests a fresh image from the original observation’s source. If the original preview is no longer available, inspect a fresh observation before selecting the next target. `--caret-rect` is bound to the action's current observation and original pixels, field and screen context; pixels inside that fixed narrow rectangle are excluded from field and screen comparison. The host checks geometry and binding only, not color, matching backgrounds, caret shape or opacity. In `field-bound-caret-exclusion-v3`, the native-pixel rectangle additionally includes one original pixel above and below its tips, clipped to the field; it never expands sideways. `caretRect` reports the confirmed bounds and `caretExclusionRect` the effective exclusion. Older builds exclude only the supplied bounds. Changes outside the effective rectangle retain the normal checks. No blink-cycle sampling or difference-driven mask expansion occurs. It is consumed with the action and never inherited by an edited observation. Re-evaluate the next screenshot and specify a new visible caret only when appropriate. The existing clipboard-before/after checks both remain; each uses the same original bound assertion.

- `caret_confirmation_required`: inspect the attached current image. Confirm a visible caret there for the next action, or explicitly observe once if it is hidden. Do not replay the old reference or loop on the same rejection. An ambiguous stroke requires visual judgment, not a wider rectangle.
- `invalid_caret_region`: correct invalid geometry or choose a suitable original observation.
- `text_field_changed` / `screen_changed`: inspect the actual change before planning again.
- `input_preflight_timeout`: evidence arrived too late; no input dispatched. It is independent of caret matching.

For an explicit visual check with a confirmed blinking caret, substitute the current observation ID and both measured rectangles.

```sh
iphone-use --session SESSION type oN --mode insert --text '中文' --field-rect X,Y,W,H --caret-rect CX,CY,CW,CH --observe --agent-output
```

Use a host reporting `textCaretConfirmationSupported=true`. Explicit caret calls use versioned wire operations so older hosts reject them rather than silently omitting this check. Any change wholly inside the confirmed box is unexamined, including text mistakenly covered by the Agent. This narrow, action-local exclusion is not proof of caret identity or keyboard focus. Include the actual caret tips but do not widen the box to hide adjacent text changes.

Map both corners from the image actually viewed; preserve fractional screen points rather than rounding each coordinate to the nearest integer. If the tiny caret boundary is ambiguous in a resized preview, inspect the original image or a local enlarged crop with a known crop origin. Include the antialiased tips. The one-pixel tip allowance handles small rounding errors, not a guessed focus location; even in v3, changes wholly inside its two extra rows are unexamined.
