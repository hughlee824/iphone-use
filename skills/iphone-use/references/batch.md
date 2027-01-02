# Ordered steps in Standard mode

Use `batch` with a current Standard observation. Plan authorized steps up to the next decision. Each `target` or `container` names an element in the starting observation. For later taps or list searches the host follows the same AX object on the same connection. A different object with a reused number cannot stand in for it.

Text goes to the active keyboard without a tap or a focus check. If a tap can open a different page or move the insertion point unexpectedly, end the batch at the tap and inspect the result. Unsupported characters or layouts may use the clipboard and replace its contents. Inspect the final result.

Combine any of the following operations in an ordered JSON array of up to 65,536 UTF-8 bytes. Repeated operations execute separately.

- `{"op":"tap","target":"e3"}` or `{"op":"tap","x":145,"y":265}` taps once. Add `"until":"About"` to wait for a label after the tap.
- `{"op":"type","text":"Ada"}` inserts at the current selection. Use `"mode":"append"` for the end of the document or `"mode":"replace"` for the whole field. Empty `text` with `replace` clears the field.
- `{"op":"press","key":"return"}` sends one key. Choices are `return`, `backspace`, `left`, `right`, `up`, `down`, `tab`, `shift-tab` and `escape`.
- `double-tap` and `long-press` use `x`, `y`. A long press accepts `duration`.
- `swipe` uses `fromX`, `fromY`, `toX`, `toY` and optional `velocity`, `pressDuration`, `holdDuration`.
- `pinch` uses `x`, `y`, `fromDistance`, `toDistance` and optional `duration`.
- `{"op":"observe"}` captures the current page without sending input.
- `{"op":"wait","label":"General"}` waits for that visible label.
- `{"op":"find","container":"e4","label":"General"}` scrolls within a list to find a label. It leaves the row unopened.

On Codex pass `cli_path`, `session`, `reference` and the JSON array as `actions` to the named tool. On Claude Code use Bash with a literal, quoted here-document. Replace the example path, session, observation, fields and content with current verified values. Choose a delimiter absent from the payload.

```sh
'/ABSOLUTE/CLI' --session SESSION batch oN --stdin --observe --agent-output <<'ACTIONS'
[{"op":"tap","target":"e3"},{"op":"type","text":"Ada"},
 {"op":"tap","target":"e5"},{"op":"type","mode":"replace","text":"Lovelace"}]
ACTIONS
```

Inspect `completed`, `steps`, `stopReason`, errors and the final observation even on failure. Verify actual field values, navigation or matches against AX and PNG. A partial or cancelled batch may already have changed the screen. Never replay the batch, infer untouched fields from a missing receipt, or repeat uncertain input. If a clipboard transaction remains pending, follow [native text](native-text.md) before further edits. A missing or unreadable image needs observation recovery only.
