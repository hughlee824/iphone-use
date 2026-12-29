# Checked steps in Standard mode

Use `batch` only with a current inspected observation, Standard mode and `batch=true` or **Standard batch: available**. Confirm the intended app, page and targets from that observation. Every step and its effect must already be authorized. Preserve client approvals. Group fields if only the completed form screenshot is needed. End a batch at each required screenshot and inspect it before continuing. Use individual calls for fresh decisions or separately required steps. Never batch submissions, sends, purchases, deletions or permission decisions.

For text, the automatic method prefers the virtual keyboard, including system Pinyin candidates for supported mixed text. Unsupported layouts or characters can require paste, which replaces the device clipboard by default. Use individual actions if the user selects another method. The local plan stops starting operations after 45 seconds. An outstanding operation can finish later.

Choose **one** of the following patterns. The request holds 1–8 steps, at most 65,536 bytes of UTF-8 JSON. Use the current `oN` for the request and that observation's `eN` identifiers inside it.

- **Fill a form.** Use one or more `{"op":"type","field":"e3","before":"","text":"Ada"}` steps for distinct native editors. Confirm complete AX, portrait orientation and fully visible unobstructed fields. Supply a changed, nonempty single line up to 4096 UTF-8 bytes. Use `before=""` for a newly created empty draft or user-confirmed empty field. An unfocused placeholder alone cannot establish emptiness. The host checks live `textState=empty` after focus before inserting. For existing text, supply the exact value and confirm permission to replace the whole field. A single step can also complete a verified clipboard transaction.
- **Wait for visible labels.** Use `{"op":"wait","label":"General"}` for each exact visible label. An already visible match can satisfy a wait.
- **Navigate once.** Start with `{"op":"tap","x":145,"y":265,"until":"About"}` for a safe navigation target. Choose screen points from the current PNG and an exact new label expected after navigation. Only waits may follow.
- **Find a list row.** Use `{"op":"find","container":"e4","label":"General"}` alone on a known unobstructed list. This can scroll down by up to four swipes. Inspect the final image before choosing a target.

On Codex pass `cli_path`, `session`, `reference` and the JSON array as `actions` to the named tool. On Claude Code use Bash with a literal, quoted here-document. Replace the example path, session, observation, fields and content with current verified values. Choose a delimiter absent from the payload.

```sh
'/ABSOLUTE/CLI' --session SESSION batch oN --stdin --observe --agent-output <<'ACTIONS'
[{"op":"type","field":"e3","before":"","text":"Ada"},{"op":"type","field":"e5","before":"","text":"Lovelace"}]
ACTIONS
```

Inspect `completed`, `steps`, `stopReason`, errors and the final observation even on failure. Verify actual field values, navigation or matches against AX and PNG. A partial or cancelled batch may already have changed the screen. Never replay the batch, infer untouched fields from a missing receipt, or repeat uncertain input. If a clipboard transaction remains pending, follow [native text](native-text.md) before further edits. A missing or unreadable image needs observation recovery only.
