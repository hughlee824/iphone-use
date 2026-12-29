# Standard-mode text

For approved single-line edits to known native fields, prefer [checked steps](batch.md) when available. They check the expected field value against live AX, verify the resulting value and finish a matching clipboard transaction locally. Inspect the final screenshot. The individual commands below apply when the next step needs a decision or a batch cannot establish the required evidence.

Read this once before native text input. Reuse the established executable, execution context, session, keyboard readiness, latest inspected observation and any pending clipboard transaction.

Standard mode registers its USB/RSD keyboard on the first keyboard-backed `type`, `press` or
`text-prepare`. With `keyboard.requiresMediaStream=false`, leave any preview running during
input. When preview is off, typing still works. Leave the input method on auto. The keyboard can
type printable ASCII, select Chinese and literal English from the active system Pinyin keyboard,
mix these with digits, and insert line breaks in a native multiline editor with a newline key.
Let the host choose candidates. App search suggestions can change and do not confirm text input.
Unsupported text or layouts can still use paste. By default this replaces the device clipboard and leaves the new text there, even if the app never accepts it. For preservation, set `IPHONE_USE_PRESERVE_CLIPBOARD=1` before launching a new host. Reuse keeps the active host's policy. Check the resulting field.

These instructions cover keyboard input. For [touch-paste](touch-paste.md) in either orientation, use `oN` with `insert` and omit all rectangles. Skip keyboard preparation for that method.

## Focused editor in portrait

Check `result.support.actionTargets.type` in the existing `connect` receipt. With `focused_native_editor`, use the latest `oN` directly in either case below. Omit `--field-rect` and `--caret-rect`. No separate `text-prepare` is needed.

- **Complete AX.** Exactly one native editor reports `keyboard_focus=true` and the screenshot confirms the intended field is at least partly visible. With the software keyboard open, AX can mark that editor as covered. The host follows its identity through keyboard registration and checks live focus before typing.
- **Partial AX with `focused_insert=eN` in the current header.** The host resolved repeated paths to one focused editor. Confirm that editor is the intended field, visible and unobstructed in the screenshot. Use `oN` for nonempty `insert` only, without another observation. The node stays inspect-only. This exception excludes switching fields, `append`, `replace`, clearing and Backspace.

For other AX-based edits, observe again on `ax=partial`, `ax=unavailable`, `refs=inspect_only` or `truncated=true`. Neither `keyboard_focus_at_capture` nor a row showing `keyboard_focus=true` alone enables input on a partial tree. Stop if the new observation still lacks the evidence required for the intended edit. A single `[eN?]` marks unknown visibility for that node only.

The host verifies the foreground editor's identity and focus before sending keys. For clipboard input it checks before and after staging. Focus alone cannot guarantee unchanged text or selection. Before replacing, check the current contents and confirm the task permits overwriting the entire field. If you must guarantee the original text has not changed, stop before overwriting it.

Commands follow `iphone-use --session SESSION`. Use `--observe` and `--agent-output` when supported. In Codex use the corresponding plugin tool with the same reference and mode.

| Intent | Command |
| --- | --- |
| Clear the entire field | `type oN --mode replace --text "" --observe --agent-output` |
| Replace the entire field | `type oN --mode replace --text TEXT --observe --agent-output` |
| Append at document end | `type oN --mode append --text TEXT --observe --agent-output` |
| Insert at the current caret or selection | `type oN --mode insert --text TEXT --observe --agent-output` |

To clear the whole field, prefer empty-string replacement. In Codex, pass `mode="replace"` and an explicit `text=""` to `type`. This selects all and deletes in one call, without a long press, a selection menu or a separate Backspace. Verify the field is empty in the returned observation. If already empty, no edit is needed.

Use `replace` only for whole-field edits. The host normally selects all. It can reuse an existing selection if typing just the changed part produces the requested whole value. `append` requests the end of the document. Verify the result on the returned observation.

## Other targets and visual checks

**Choose a different editor in portrait.** With complete AX and `native_editor_reference` support, use `type oN:eN --text TEXT --observe` without rectangles. If the host needs to tap for focus, AX must confirm visibility and the whole editor must fit on screen. The host checks the location against a fresh screenshot and AX hit test, taps once and confirms focus.

**Compare the visible field.** Use `type oN --text TEXT --field-rect X,Y,WIDTH,HEIGHT --observe` for landscape keyboard input, hosts offering only `visually_focused_input` for direct typing, or an explicit visual check. With a prepared keyboard, this replaces live AX focus checks with image comparison. The comparison uses pixel tolerance and cannot check offscreen content or guarantee unchanged text. Never switch paths to bypass a required check.

1. Reuse a prepared keyboard. If the keyboard is unprepared, run `text-prepare` first in landscape or when the visible field cannot be matched to a unique, fully onscreen focused AX frame. Direct registration during visual input requires the rectangle to contain that frame, with less than 2 pt extra in each dimension. Do not enlarge the rectangle to make it pass.
2. After preparation, use the new observation. Confirm the target, focus and contents visually before typing. Measure the complete visible field in screen points. A full-screen AX frame may include the status bar and unrelated controls. Even a scoped `text-prepare --field-rect` cannot pin the field through layout changes.
3. Only add `--caret-rect` to exclude a visually confirmed blinking caret from the field comparison. Neither rectangle establishes focus.

## Verify and finish

Inspect the returned PNG and AX even when the HID outcome is `unknown`. When `observedEditorTextMatches=true`, the same focused editor showed the exact requested value. Continue from that observation if the evidence is clear. Saving or submitting still needs its own evidence. The virtual keyboard sends Command-V for clipboard input. An app can also request clipboard access later, including after a requested restore. If a paste permission dialog appears, resolve it within the user's authorization and inspect the result. Permission approval alone cannot establish that text reached the field. If the editor closed or the text is hidden, use bounded UI recovery to reopen the same draft and verify it without typing again or submitting to test the result.

An `ime-hid` receipt describes keyboard composition. If it stops partway, inspect the current text and candidates before deciding what remains. Never replay uncertain input. Keyboard-only edits have no clipboard transaction.

Keyboard paste with `policy=replace` and `restorePending=false` needs no `text-finish`. Verify the actual field before continuing. When `action.result.pasteboard.restorePending=true` (under `result` without `--observe`), use `text-finish oN --transaction TRANSACTION_ID --agent-output` with the current observation and returned transaction ID **only after seeing the intended text**. This records caller verification and attempts to restore the backup. Inspect its new observation before submitting or editing again. If verification remains impossible, report the uncertainty and disconnect an owned session for pending clipboard cleanup.

Reuse the latest inspected observation. Do not repeat prepare, status or observe solely because another action follows or the observation is older than 30 seconds. Execution revalidates the target.

## Recover from evidence, once

Registering a hardware keyboard can hide an app's composer. If the editor disappears, inspect the new layout and re-establish focus before typing. If using visual checks, reselect the full field.

- `not_dispatched` means input was not sent. Inspect the attached `observation.phase=pre_input_rejection` frame under its new ID. If a new action needs focus evidence missing from this frame, observe once. Preserve any required visual check.
- `agentSummary.comparison.fieldMatch=pixels`, `appearance`, or `caret` means the field matched, not that the whole screen or deadline passed. Read `error`, `mismatches`, `preInputDeadlineExceeded` and stage summaries together. A direct pixel match needs no caret exception.
- If validation rejects input, inspect the attached current PNG when available. If no current image is attached, observe again before choosing a target. Do not assume that re-preparation will fix the rejection, replay unknown input, or raise tolerance to bypass it. Read the full receipt only for an unanswered diagnostic question.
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
