# Ordered steps in Standard mode

Use `batch` with a current Standard observation. Plan authorized steps up to the next decision. Each `field` or `container` refers to the starting observation. After input the host follows the same AX object on the same connection. A different object with a reused number cannot stand in for it.

Text follows the normal automatic keyboard path. Unsupported characters or layouts may use the clipboard and replace its contents. Inspect the final result.

Combine any of the following operations in an ordered JSON array of up to 65,536 UTF-8 bytes. Repeated operations execute separately.

- `{"op":"type","field":"e3","before":"","text":"Ada"}` inserts the exact text. A nonempty `before` selects whole-field replacement, even when the value already matches. Use empty `text` with replacement to clear.
- `{"op":"wait","label":"General"}` waits for that visible label.
- `{"op":"tap","x":145,"y":265}` taps once. Add `"until":"About"` to wait for a label after the tap.
- `{"op":"find","container":"e4","label":"General"}` scrolls within a list to find a label. It leaves the row unopened.

On Codex pass `cli_path`, `session`, `reference` and the JSON array as `actions` to the named tool. On Claude Code use Bash with a literal, quoted here-document. Replace the example path, session, observation, fields and content with current verified values. Choose a delimiter absent from the payload.

```sh
'/ABSOLUTE/CLI' --session SESSION batch oN --stdin --observe --agent-output <<'ACTIONS'
[{"op":"type","field":"e3","before":"","text":"Ada"},{"op":"type","field":"e5","before":"","text":"Lovelace"}]
ACTIONS
```

Inspect `completed`, `steps`, `stopReason`, errors and the final observation even on failure. Verify actual field values, navigation or matches against AX and PNG. A partial or cancelled batch may already have changed the screen. Never replay the batch, infer untouched fields from a missing receipt, or repeat uncertain input. If a clipboard transaction remains pending, follow [native text](native-text.md) before further edits. A missing or unreadable image needs observation recovery only.
