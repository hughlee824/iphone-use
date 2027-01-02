"""Codex stdio tools. The installed iPhone-use CLI owns all device operations."""
import base64
import json
import math
import os
from pathlib import Path
import re
import runpy
import select
import signal
import stat
import subprocess
import sys
import tempfile
import threading


# Names double as CLI option names (underscores become hyphens).
NUMBERS = set("x y from_x from_y to_x to_y velocity press_duration hold_duration duration "
              "from_distance to_distance max_screen_change max_region_change".split())
GUARDS = "max_screen_change max_region_change protect ignore_rect dynamic_target dynamic_anchor"
FIELD = "field_rect caret_rect ignore_rect"
TOOLS = {}
START = runpy.run_path(str(Path(__file__).resolve().parents[1] / "skills/iphone-use/scripts/start.py"))
PREVIEW_LINK = START["PREVIEW_LINK"]
ELEMENT = {"type": "string", "pattern": "^e[1-9][0-9]*$"}
NONEMPTY = {"type": "string", "minLength": 1}
NUMBER = {"type": "number"}
STANDARD_FIELDS = {
    "type": {"text": {"type": "string"}, "mode": {"type": "string", "enum": ["insert", "replace", "append"]}},
    "press": {"key": {"type": "string", "enum": ["return", "backspace", "left", "right", "up", "down",
                                                "tab", "shift-tab", "escape"]}},
    "double-tap": {"x": NUMBER, "y": NUMBER},
    "long-press": {"x": NUMBER, "y": NUMBER, "duration": NUMBER},
    "swipe": dict.fromkeys("fromX fromY toX toY velocity pressDuration holdDuration".split(), NUMBER),
    "pinch": dict.fromkeys("x y fromDistance toDistance duration".split(), NUMBER),
}
BATCH_FIELDS = (
    ("tap", {"target": ELEMENT, "until": NONEMPTY}),
    ("tap", {"x": NUMBER, "y": NUMBER, "until": NONEMPTY}),
    *STANDARD_FIELDS.items(),
    ("observe", {}),
    ("wait", {"label": NONEMPTY}),
    ("find", {"container": ELEMENT, "label": NONEMPTY}),
)
BATCH_OPTIONAL = {"until", "mode", "duration", "velocity", "pressDuration", "holdDuration"}


TASK_KEYS = {"app", "goal", "steps", "provider", "allow_codex", "timeout_seconds"}
LOCAL_LISTS = ("route", "queries", "qualifiers", "terms", "require")
LOCAL_SCHEMA = {key: {"type": "array", "items": NONEMPTY} for key in LOCAL_LISTS}
LOCAL_SCHEMA.update({
    "keep_open": {"type": "boolean", "description": "Keep this owned session after a successful partial route for further work."},
    "from_home": {"type": "boolean", "description": "Require current Home screen evidence before opening the app."},
    "idle_search": {"type": "boolean", "description": "Reject active searches. A keyboard blocks plans. Inspection alone allows a verified empty non-search editor."},
    "scope_title": {"type": "string", "description": "Required visible header in the opened app. Compared to AX and pixels."},
    "first": {"type": "boolean", "description": "Allow the first matching title in reading order."},
    "live": {"type": "boolean", "description": "Live filter. Do not submit a key."},
    "reading": {"type": "string", "enum": ["screen", "document", "gallery"]},
    "limit": {"type": "integer", "minimum": 1,
              "description": "Optional positive swipe cap. Omit for normal reading."},
    "minimum": {"type": "integer", "minimum": 1},
    "section": {"type": "boolean", "description": "Stop on any single matching section heading."},
    "replace": {"type": "string", "enum": ["first", "all", "insert"]},
    "effort": {"type": "string", "enum": ["low", "medium", "high"]},
})
LOCAL_KEYS = {
    "run_local": {"app", "goal", "timeout_seconds", "target", "before", "first", "live", "reading", "limit", "minimum", "section", *LOCAL_LISTS},
    "resume_local": {"ticket", "steps", "replace", "timeout_seconds"},
    "delegate_codex": {"app", "goal", "require", "model", "effort", "bounds", "timeout_seconds"},
}
START_CHECKS = {"from_home": "fromHome", "scope_title": "scopeTitle", "idle_search": "idleSearch"}
LOCAL_KEYS["start_local"] = LOCAL_KEYS["run_local"] | START_CHECKS.keys()
PLAN_TOOLS = {"batch", "task", *LOCAL_KEYS}
TASK_FIELDS = {
    "navigate": ("text", ""),
    "query": ("text", "before submit"),
    "choose": ("text", "terms first"),
    "read": ("", "terms limit direction"),
    "find": ("text", "limit direction"),
    "gallery": ("", "terms limit"),
}
TASK_TYPES = {
    "before": {"type": "string"},
    "limit": {"type": "integer", "minimum": 1},
    "direction": {"type": "string", "enum": ["up", "down"]},
    "submit": {"type": "boolean"}, "first": {"type": "boolean"},
    "terms": {"type": "array", "items": NONEMPTY},
}


def step_fields(op, resume):
    required, optional = TASK_FIELDS[op]
    if resume and op == "read":
        optional += " minimum section"
    return required.split(), optional.split()


def task_schema(*, resume=False):
    variants = operation_variants(STANDARD_FIELDS.items())
    for op in TASK_FIELDS:
        needed, optional = step_fields(op, resume)
        fields = {key: LOCAL_SCHEMA[key] if resume and key in ("limit", "minimum", "section")
                  else TASK_TYPES.get(key, NONEMPTY) for key in needed + optional}
        fields["op"] = {"type": "string", "enum": [op]}
        variants.append({"type": "object", "properties": fields, "required": ["op", *needed],
                         "additionalProperties": False})
    schema = {"type": "array", "items": {"anyOf": variants}}
    variants.append({"type": "object", "additionalProperties": False, "required": ["op", "text"],
                     "properties": {"op": {"type": "string", "enum": ["select"]},
                                    "text": {"type": "string", "pattern": r"^o[1-9][0-9]*:e[1-9][0-9]*$"}}})
    variants.append({"type": "object", "additionalProperties": False, "required": ["op", "x", "y"],
                     "properties": {"op": {"type": "string", "enum": ["point"]}, "text": {"type": "string"},
                                    "x": {"type": "number"}, "y": {"type": "number"}}})
    variants.append({"type": "object", "additionalProperties": False, "required": ["op"],
                     "properties": {"op": {"type": "string", "enum": ["refresh"]}}})
    if resume:
        schema["minItems"] = 1
    return schema


def operation_variants(operations):
    variants = []
    for op, fields in operations:
        properties = {"op": {"type": "string", "enum": [op]}, **fields}
        variants.append({"type": "object", "properties": properties,
                         "required": [key for key in properties if key not in BATCH_OPTIONAL],
                         "additionalProperties": False})
    return variants


def batch_schema():
    return {"type": "array", "minItems": 1, "items": {"anyOf": operation_variants(BATCH_FIELDS)}}


def tool(name, title, required="", optional="", *, positional=None, after=False, description=None):
    fields = required.split() if name in ("start", "start_local") else [
        "cli_path", "device" if name == "connect" else "session", *required.split()]
    properties = {}
    for key in fields + optional.split() + ["evidence_dir"]:
        if name in LOCAL_KEYS and key in LOCAL_SCHEMA:
            schema = LOCAL_SCHEMA[key]
        elif key == "timeout_seconds":
            schema = {"type": "number", "exclusiveMinimum": 0,
                      "description": "Overall task timeout in seconds. Includes model waits. Cancel via MCP cancellation."}
        elif key in NUMBERS:
            schema = {"type": "number"}
        elif key == "actions":
            schema = batch_schema()
        elif key == "steps":
            schema = task_schema(resume=name == "resume_local")
        elif key == "provider":
            schema = {"type": "string", "enum": ["auto", "agent", "codex"]}
        elif key == "allow_codex":
            schema = {"type": "boolean", "description": "Auto only. Opt into sending evidence to Codex on handoff."}
        elif key == "prewarm":
            schema = {"type": "boolean", "description": "Defaults to true, including for text input. Set false only when the user declines preview."}
        elif key == "viewer":
            schema = {"type": "boolean", "description": "Omit for CLI defaults. Set false when the user wants background preview without a window."}
        elif key == "protect":
            schema = {"type": "array", "items": {"type": "string"}, "maxItems": 3}
        else:
            schema = {"type": "string"}
        properties[key] = schema
    properties["cli_path"]["description"] = "Absolute CLI path from this task's preflight."
    if name in ("start", "start_local"):
        properties["cli_path"]["description"] = "Optional absolute path. Must match the server's configured CLI."
        properties["device"]["description"] = "Exact authorized iPhone UDID. Omit only for an unambiguous USB target."
    properties["evidence_dir"]["description"] = "Absolute private archive directory, only when requested."
    if name in PLAN_TOOLS and name != "start_local":
        properties["reference"] = {"type": "string", "pattern": "^o[1-9][0-9]*$",
                                   "description": "Current observation ID. Every element belongs to this observation."}
    elif name == "home":
        properties["reference"]["description"] = (
            "Current observation ID (oN) from this session. Home can leave a different app if the screen "
            "changed. Check the returned observation before continuing.")
    elif "reference" in properties:
        properties["reference"]["description"] = "Current oN or oN:eN from this session's observation."
    if name in ("type", "press"):
        properties["reference"]["description"] = (
            "Standard uses oN only. Send directly to the system keyboard even without AX. "
            "To change focus use an explicit tap first. Runner requires a focused oN:eN.")
    if name == "type":
        properties["reference"]["description"] += " Touch-paste uses oN in either mode."
        properties["mode"]["description"] = (
            "Standard supports insert, replace and append. Before replace, verify the contents and permission "
            'to overwrite the entire field. To clear it, prefer mode="replace" with text="" in one call. '
            "Runner and touch-paste support insert only.")
        properties["text"]["description"] = (
            'Literal text. Only Standard replace accepts the empty string. Pass text="" explicitly to clear '
            'the whole field, then verify it is empty in the returned observation.')
        properties["field_rect"]["description"] = (
            "Optional Standard image comparison with oN. Supply x,y,width,height in screen points. "
            "Omit to send directly, including in landscape. Unavailable with touch-paste.")
        properties["caret_rect"]["description"] = (
            "Only with field_rect. Exclude a confirmed blinking caret at x,y,width,height in screen points.")
    definition = {"name": name, "title": title, "description": description or title + ". Follow the iPhone-use skill.",
                  "inputSchema": {"type": "object", "properties": properties, "required": fields,
                                  "additionalProperties": False},
                  "annotations": {"title": title, "readOnlyHint": name == "observe",
                                  "idempotentHint": False}}
    TOOLS[name] = definition, positional, after


tool("start", "Connect and observe iPhone", optional="cli_path device prewarm viewer",
     description="Check the installed CLI, discover a unique paired USB iPhone, connect with reuse and read its "
                 "screen once. Returns cli_path, connection ownership, AX and PNG. Requires progress delivery. "
                 "Use separate commands if the task requires individual steps. Never repeat a pending start.")
tool("start_local", "Start a local iPhone goal", "app goal",
     "cli_path device viewer prewarm from_home idle_search scope_title keep_open require route queries live before "
     "target qualifiers first reading terms minimum section limit timeout_seconds",
     description="First choice for a new authorized Standard app route unless separate startup calls are required. "
                 "Create a fresh session, check the device, observe, open one exact app name or ID and run the "
                 "known steps locally. No model. Use route for menu labels, queries for ordered literal searches, "
                 "target for a result title and reading=document or gallery with terms. Set from_home if required. "
                 "Use keep_open for further decisions, or pass only app and goal to inspect the app before input. "
                 "A completed route can auto-close. Check connection and disconnect. When open use session and current "
                 "observation. Resolve need_decision with resume_local. Never repeat a pending start.")
tool("run_local", "Run a local iPhone goal", "reference goal",
     "app require route queries live before target qualifiers first reading terms minimum section limit timeout_seconds",
     positional="reference", after=True,
     description="Default Standard tool for multi-action read-only work. Give the whole known route in one call. "
                 "app is an exact name or ID. require checks initial context. route lists menu titles to open. "
                 "queries lists literal searches or refinements in order. Empty before inserts, nonempty replaces. "
                 "target opens a matching result title with optional qualifiers. reading=document scans vertically, "
                 "gallery moves horizontally, terms are evidence to collect. Use limit to cap swipes. For one document "
                 "term use minimum for N distinct matching rows. Review earlier images as evidence only. No model calls. "
                 "Review the returned evidence. For need_decision use resume_local on that observation.")
tool("resume_local", "Continue a paused iPhone goal", "reference ticket steps", "replace timeout_seconds",
     positional="reference", after=True,
     description="Use the current need_decision reply's ticket and oN once. Provide one or more corrected steps. "
                 "Replace the blocked first step (default), insert before it or replace all remaining steps. "
                 "Use select with text oN:eN for current elements, point with x,y in screen points and an "
                 "optional caption for visual targets, or refresh for a fresh view. Steps run in order. "
                 "Never replay unresolved input.")
tool("delegate_codex", "Delegate one iPhone goal to Codex", "reference goal", "app require bounds model effort timeout_seconds",
     positional="reference", after=True,
     description="Only for explicit Codex delegation in Standard. Sends the goal, progress, AX and authorized "
                 "screenshots to an ephemeral Codex thread using the existing ChatGPT login. No API key. "
                 "app is an exact name or ID. require checks initial context. bounds restricts scope. "
                 "Review plannerNote and evidence.")
tool("task", "Navigate and read on iPhone", "reference goal", "app steps provider allow_codex timeout_seconds",
     positional="reference", after=True,
     description="Standard compatibility tool for explicit step plans. Prefer run_local for multi-step goals. "
                 "Use point, type and press directly for search, even without AX. Or navigate by label, "
                 "query text (before for rewrite, submit=false for "
                 "live filters), choose title with optional terms, find a label, read or gallery up to limit swipes. "
                 "Default auto uses your steps with no model calls. Explicit codex or allow_codex sends AX, PNG and "
                 "progress via the user's Codex login. Review evidence and any remaining steps. Never replay input.")
tool("batch", "Run ordered steps on iPhone", "reference actions", positional="reference", after=True,
     description="Standard only. Tap a target eN or x,y, then type with the active keyboard in one call. "
                 'Example actions [{"op":"tap","target":"e3"},{"op":"type","text":"Apple"}]. '
                 "Type alone never taps an app control. Mode defaults to insert. Use replace or append explicitly. "
                 "Wait for an exact label with wait or tap's until, or find a label by scrolling a list downward. "
                 "Use press with key return for authorized search submission. Omit for live filters. "
                 "No sends, deletions or authorization. "
                 "Inspect steps, stopReason and final observation. Never replay a partial or uncertain batch.")
tool("observe", "Observe iPhone screen",
     description="Capture a fresh screenshot and Compact AX for this session. This read-only observation "
                 "sends no touch or keyboard input and never repeats the preceding action.")
tool("open", "Open iPhone app", "bundle_id", positional="bundle_id", after=True)
for name, title in [("tap", "Tap iPhone screen"), ("double_tap", "Double-tap iPhone screen"),
                    ("long_press", "Long-press iPhone screen")]:
    options = "x y " + GUARDS
    if name == "long_press":
        options += " duration"
    tool(name, title, "reference", options, positional="reference", after=True)
tool("swipe", "Swipe iPhone screen", "reference",
     "direction from_x from_y to_x to_y velocity press_duration hold_duration " + GUARDS,
     positional="reference", after=True)
tool("pinch", "Pinch iPhone screen", "reference x y from_distance to_distance",
     "duration " + GUARDS, positional="reference", after=True)
tool("home", "Go to iPhone Home Screen", "reference", positional="reference", after=True)
tool("type", "Type text on iPhone", "reference text", "mode method " + FIELD, positional="reference", after=True,
     description="Standard types on the active keyboard without tapping a field. Keyboard preparation is automatic. "
                 "Use batch for explicit tap then type in one call. "
                 "Inspect the returned screen. Never replay uncertain input. "
                 'To clear the entire field after verifying contents and permission use mode="replace" with text="". '
                 "Runner insert requires a focused oN:eN.")
tool("press", "Press iPhone key", "reference key", FIELD, positional="reference", after=True,
     description="Send one key without a tap. Standard uses the current observation oN. "
                 "Runner requires a focused oN:eN. Return may submit or accept a composition.")
tool("focus", "Focus iPhone field", "reference", positional="reference", after=True,
     description="Runner only. In Standard use tap to change focus, or batch to tap then type in one call.")
tool("clear", "Clear selected iPhone text", "reference", positional="reference", after=True,
     description="Runner only. Delete a visually confirmed selection once. For a whole field in Standard, "
                 'verify contents and permission, then prefer type with mode="replace" and text="".')
tool("text_prepare", "Prepare iPhone keyboard", optional="field_rect ignore_rect",
     description="Optionally prepare the keyboard and observe its layout. Standard can type directly.")
tool("text_finish", "Finish verified iPhone paste", "reference transaction", positional="reference")
tool("connect", "Connect to iPhone", optional="prewarm viewer")
tool("disconnect", "Disconnect from iPhone")
tool("record_start", "Start iPhone recording", optional="duration")
tool("record_stop", "Stop iPhone recording", "recording_id", positional="recording_id")


class NotDispatched(ValueError):
    """No connection, action or observation was dispatched."""


def valid_number(value):
    try:
        return type(value) in (int, float) and math.isfinite(value)
    except OverflowError:
        return False


def encode_plan(data, too_large):
    payload = json.dumps(data, ensure_ascii=False, separators=(",", ":")).encode("utf-8")
    if len(payload) > 65536:
        raise NotDispatched(too_large)
    return payload


def operation_payload(step):
    op = step.get("op") if isinstance(step, dict) else None
    spec = next((fields for name, fields in BATCH_FIELDS if op == name
                 and fields.keys() - BATCH_OPTIONAL <= step.keys() <= fields.keys() | {"op"}), None)
    if spec is None:
        raise NotDispatched("Unknown operation or fields")
    for key, rule in spec.items():
        if key not in step:
            continue
        value = step[key]
        if rule["type"] == "number":
            valid = valid_number(value)
        else:
            valid = (isinstance(value, str) and "\0" not in value and len(value) >= rule.get("minLength", 0)
                     and ("enum" not in rule or value in rule["enum"])
                     and ("pattern" not in rule or re.fullmatch(rule["pattern"], value)))
        if not valid or (key in ("until", "label") and not value.strip()):
            raise NotDispatched(f"Invalid operation {key}")


def batch_payload(actions):
    for step in actions:
        operation_payload(step)
    return encode_plan(actions, "Batch exceeds 65536 UTF-8 bytes")


def task_text(value, maximum=4096):
    return (isinstance(value, str) and value.strip() and len(value.encode("utf-8")) <= maximum
            and not re.search(r"[\x00-\x1f\x7f-\x9f\u2028\u2029\uf700-\uf8ff]", value))


def apply_task_timeout(data):
    if "timeout_seconds" in data:
        seconds = data.pop("timeout_seconds")
        if not valid_number(seconds) or seconds <= 0:
            raise NotDispatched("Specify a positive timeout_seconds")
        data["timeoutSeconds"] = seconds


def task_payload(args):
    data = {key: args[key] for key in TASK_KEYS if key in args}
    apply_task_timeout(data)
    provider = data.get("provider", "auto")
    if provider not in ("auto", "agent", "codex") or not task_text(data["goal"], 4096):
        raise NotDispatched("Invalid task goal or provider")
    if "app" in data and not task_text(data["app"], 255):
        raise NotDispatched("Specify one exact app name or bundle ID")
    if "allow_codex" in data:
        if provider != "auto" or type(data["allow_codex"]) is not bool:
            raise NotDispatched("allow_codex applies to auto only")
        data["allowCodex"] = data.pop("allow_codex")
    if not data.get("steps") and provider != "codex" and not data.get("allowCodex"):
        raise NotDispatched("Provide a local plan unless Codex delegation was explicitly chosen")
    validate_steps(data.get("steps", []), reference=args["reference"], resume=False)
    return encode_plan(data, "Task plan exceeds 65536 bytes")


def validate_steps(steps, *, reference, resume):
    for step in steps:
        op = step.get("op") if isinstance(step, dict) else None
        if isinstance(op, str) and op in STANDARD_FIELDS:
            operation_payload(step)
            continue
        if op == "select":
            if (step.keys() != {"op", "text"} or not isinstance(step["text"], str)
                    or not re.fullmatch(reference + r":e[1-9][0-9]*", step["text"])):
                raise NotDispatched("Select an element from this observation")
            continue
        if op == "point":
            if (not {"op", "x", "y"} <= step.keys() <= {"op", "x", "y", "text"}
                    or not isinstance(step.get("text", ""), str)
                    or not all(valid_number(step[k]) for k in ("x", "y"))):
                raise NotDispatched("Provide two finite coordinates and an optional caption")
            continue
        if step == {"op": "refresh"}:
            continue
        if not isinstance(op, str) or op not in TASK_FIELDS:
            raise NotDispatched("Unknown task operation")
        required, optional = step_fields(step["op"], resume)
        if not set(required) <= step.keys() <= {"op", *required, *optional}:
            raise NotDispatched("Unexpected or missing task step fields")
        for key, value in step.items():
            if key in ("first", "submit", "section"):
                valid = type(value) is bool
            elif key == "terms":
                valid = isinstance(value, list) and all(task_text(term) for term in value)
            elif key == "limit":
                valid = type(value) is int and value > 0
            elif key == "minimum":
                valid = type(value) is int and value > 0
            elif key == "direction":
                valid = value in ("up", "down")
            elif key == "before" and value == "":
                valid = True
            else:
                valid = task_text(value)
            if not valid:
                raise NotDispatched("Invalid task step " + key)
        if ((step.get("minimum", 1) > 1 and len(step.get("terms", [])) != 1)
                or (step.get("section") and (not step.get("terms") or step.get("minimum", 1) > 1))):
            raise NotDispatched("Specify one term for distinct rows or at least one heading for a section")


def local_payload(name, args):
    data = {key: args[key] for key in LOCAL_KEYS[name] if key in args}
    apply_task_timeout(data)
    if name == "resume_local":
        if not re.fullmatch(r"[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}", data["ticket"]):
            raise NotDispatched("Use the ticket returned with need_decision")
        if not data["steps"]:
            raise NotDispatched("Provide at least one correction step")
        validate_steps(data["steps"], reference=args["reference"], resume=True)
    else:
        for key in ("goal", "bounds"):
            if key in data and not task_text(re.sub(r"[\t\n\r]", " ", data[key]), 4096):
                raise NotDispatched("Invalid " + key)
        for key, size in (("app", 255), ("target", 4096), ("before", 4096)):
            if key in data and not (key == "before" and data[key] == "") and not task_text(data[key], size):
                raise NotDispatched("Invalid " + key)
        document = data.get("reading", "document") == "document"
        if data.get("section") and (not document or not data.get("terms") or data.get("minimum", 1) != 1):
            raise NotDispatched("Section requires document headings in terms")
        if data.get("minimum", 1) > 1 and (len(data.get("terms", [])) != 1 or not document):
            raise NotDispatched("Use minimum with a single document term")
        if ("before" in data or data.get("live")) and not data.get("queries"):
            raise NotDispatched("Only use before or live with queries")
        if (data.get("qualifiers") or data.get("first")) and not data.get("target"):
            raise NotDispatched("Only use qualifiers or first with target")
        if "model" in data and not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,79}", data["model"]):
            raise NotDispatched("Invalid model")
    if name == "start_local":
        if "scope_title" in data and not task_text(data["scope_title"]):
            raise NotDispatched("Invalid scope title")
        data = {START_CHECKS.get(key, key): value for key, value in data.items()}
    return encode_plan(data, "Task exceeds 65536 bytes")


def validate(name, args):
    schema = TOOLS[name][0]["inputSchema"]
    if not isinstance(args, dict) or not set(schema["required"]) <= args.keys() <= schema["properties"].keys():
        if name == "swipe" and isinstance(args, dict) and "duration" in args:
            raise NotDispatched("Swipe accepts velocity, hold_duration or press_duration instead of duration")
        raise NotDispatched("Missing or unexpected tool arguments")
    for key, value in args.items():
        kind = schema["properties"][key]["type"]
        if kind == "boolean":
            valid = type(value) is bool
        elif kind == "number":
            valid = valid_number(value)
        elif name in LOCAL_KEYS and key in LOCAL_LISTS:
            valid = isinstance(value, list) and all(task_text(v) for v in value)
        elif kind == "integer":
            valid = type(value) is int and value > 0
        elif key == "actions":
            valid = isinstance(value, list) and bool(value)
        elif key == "steps":
            valid = isinstance(value, list)
        elif kind == "array":
            valid = isinstance(value, list) and len(value) <= 3 and all(
                isinstance(ref, str) and re.fullmatch(r"o[0-9]+:e[0-9]+", ref) for ref in value)
        else:
            valid = isinstance(value, str) and "\0" not in value
        if not valid or value not in schema["properties"][key].get("enum", [value]):
            raise NotDispatched(f"Invalid {key}")
    for key, pattern in (("session", r"s[0-9a-f]{32}"), ("reference", r"o[1-9][0-9]*(?::e[0-9]+)?"),
                         ("bundle_id", r"[A-Za-z0-9][A-Za-z0-9.-]*"), ("recording_id", r"[A-Za-z0-9-]+")):
        if key in args and not re.fullmatch(pattern, args[key]):
            raise NotDispatched(f"Invalid {key}")
    if "evidence_dir" in args and not os.path.isabs(args["evidence_dir"]):
        raise NotDispatched("evidence_dir must be absolute")
    if (name in PLAN_TOOLS and name != "start_local"
            and not re.fullmatch(schema["properties"]["reference"]["pattern"], args["reference"])):
        raise NotDispatched(name.title() + " requires the current observation ID")
    if args.get("viewer") is True and args.get("prewarm") is False:
        raise NotDispatched("A viewer requires preview prewarming")
    try:
        return START["resolve_cli"](args.get("cli_path"))
    except ValueError as error:
        raise NotDispatched(str(error)) from error


def command(name, args, cli):
    _, positional, after = TOOLS[name]
    operation = name.replace("_", "-")
    argv = [cli, operation]
    if positional:
        argv.append(args[positional])
    for key, value in args.items():
        if (name == "task" and key in TASK_KEYS) or key in LOCAL_KEYS.get(name, ()):
            continue
        if key in ("text", "actions", "cli_path", "prewarm", "viewer", "keep_open", positional):
            continue
        for item in value if isinstance(value, list) else [value]:
            argv.append(f"--{key.replace('_', '-')}={item}")
    if name == "type" or name in PLAN_TOOLS:
        argv.append("--stdin")
    if name in ("start_local", "run_local", "resume_local"):
        argv.append("--include-history")
    if name == "start_local":
        argv.append("--agent-output")
        if args.get("prewarm") is False:
            argv.append("--no-prewarm-preview")
    if name == "connect":
        argv.extend(["--reuse", "--progress"])
    if after:
        argv.append("--observe")
    if after or name in ("text_prepare", "text_finish"):
        # The skill checks CLI capabilities before choosing this adapter.
        argv.append("--agent-output")
    return argv


def content(text, *, runner=False):
    return {"type": "text", "text": text if runner else PREVIEW_LINK.sub("[local preview]", text)}


def cached_bytes(session, observation, filename, expected_size=None):
    # Only open the CLI's session-owned cache entry, never paths in AX text/tool arguments.
    root = Path(os.getenv("IPHONE_USE_STATE_DIR") or f"/private/tmp/iphone-use-{os.getuid()}")
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    directory = os.open(root, flags)
    try:
        for component in (session, "observations", observation):
            child = os.open(component, flags, dir_fd=directory)
            os.close(directory)
            directory = child
        fd = os.open(filename, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=directory)
        with os.fdopen(fd, "rb") as stream:
            meta = os.fstat(fd)
            if not stat.S_ISREG(meta.st_mode):
                raise ValueError("Invalid observation cache file")
            if expected_size is not None and meta.st_size != expected_size:
                raise ValueError("Cached AX byte count changed")
            data = stream.read()
            if expected_size is not None and len(data) != expected_size:
                raise ValueError("Incomplete AX cache file")
            return data
    finally:
        os.close(directory)


def deferred_ax(session, observed, details, stdout):
    if details is not None:
        if details.get("outputDeferred") is not True:
            return None
        token, size = details.get("outputID"), details.get("totalBytes")
    else:
        # Only the CLI's deferred-output envelope carries a cache token. Ignore AX
        # labels and the printed file path; derive the filename within this observation.
        lines = stdout.rstrip("\n").split("\n")
        offset = 2 if lines[1:2] == ["source_missing=true"] else 1
        if (not lines[0].startswith("observation=") or len(lines) <= offset
                or not lines[offset].startswith("output_deferred=true ")):
            return None
        header = re.match(r"output_deferred=true total_bytes=(\d+)\b", lines[offset])
        more = re.fullmatch(rf"more: inspect {observed} --output (t[1-9][0-9]*) --byte-offset 0 \(same cached snapshot\)", lines[-1])
        if not header or not more:
            raise ValueError("Missing matching AX continuation")
        token, size = more[1], int(header[1])
    if not isinstance(token, str) or not re.fullmatch(r"t[1-9][0-9]*", token) or type(size) is not int or size < 0:
        raise ValueError("Invalid AX cache identity or size")
    return cached_bytes(session, observed, f"ax-output-{token}.txt", size).decode("utf-8")


def legacy_runner_preview(args, reply):
    # A reused Runner can have no managed window and still report an independent
    # stream. The presence of the marker, even false, identifies the newer CLI.
    # Explicit browser requests use the CLI directly, outside this adapter.
    if not args.get("prewarm", True) or not args.get("viewer", True) or "viewerManaged" in reply:
        return False
    result = reply.get("result", {})
    if not isinstance(result, dict):
        return False
    connection = result.get("connection", {})
    return isinstance(connection, dict) and "viewerManaged" not in connection


def earlier_images(reply, session, observed):
    """Only verified inline task images. Never follow file paths in a result."""
    if reply.get("session") != session or not isinstance(observed, str) or not re.fullmatch(r"o[1-9][0-9]*", observed):
        return []
    images, history = reply.get("earlierScreens"), reply.get("evidence")
    if not isinstance(images, list) or len(images) > 4 or not isinstance(history, list):
        return []
    known = {item.get("observation") for item in history if isinstance(item, dict)
             and isinstance(item.get("observation"), str)}
    blocks, total, previous = [], 0, 0
    for item in images:
        if not isinstance(item, dict):
            return []
        ref, data = item.get("observation"), item.get("png")
        if (not isinstance(ref, str) or not re.fullmatch(r"o[1-9][0-9]{0,17}", ref) or ref not in known
                or not previous < int(ref[1:]) < int(observed[1:]) or not isinstance(data, str)
                or len(data) > 6 << 20):
            return []
        try:
            png = base64.b64decode(data, validate=True)
        except ValueError:
            return []
        total += len(png)
        if total > 6 << 20 or not png.startswith(b"\x89PNG\r\n\x1a\n"):
            return []
        previous = int(ref[1:])
        blocks.append(content(f"Earlier {ref}, read-only evidence. No live targets."))
        blocks.append({"type": "image", "mimeType": "image/png", "data": data})
    return blocks + [content(f"Current observation {observed}")] if blocks else []


def result_for(name, args, code, stdout, stderr):
    try:
        reply = json.loads(stdout)
    except ValueError:
        reply = None
    browser = (name == "connect" and code == 0 and isinstance(reply, dict) and reply.get("ok") is True
               and reply.get("mode") == "runner" and legacy_runner_preview(args, reply))
    history = name in ("start_local", "run_local", "resume_local") and isinstance(reply, dict) and "earlierScreens" in reply
    if history:
        stdout = json.dumps({k: v for k, v in reply.items() if k != "earlierScreens"}, ensure_ascii=False)
    blocks = [content(stdout, runner=browser)] if stdout else []
    if stderr:
        blocks.append(content(stderr))
    observed = None
    details = None
    expects_image = name == "observe" and code == 0
    if isinstance(reply, dict) and "session" in args:
        observation = reply.get("observation", reply if name == "observe" else {})
        if isinstance(observation, dict) and observation.get("ok") is True:
            expects_image = True
            details = observation.get("result", {})
            session = args["session"]
            if (isinstance(details, dict) and reply.get("session", session) == session
                    and observation.get("session", session) == session):
                observed = details.get("observation")
    elif name == "observe" and code == 0:
        # Plain observe prints compact AX. Only trust its anchored identity header.
        match = re.match(r"(?:obs|observation)=(o[1-9][0-9]*)\b", stdout)
        if match:
            observed = match[1]
    failed = code != 0
    if name in PLAN_TOOLS and isinstance(reply, dict):
        failed |= reply.get("ok") is not True
        if reply.get("session") != args["session"]:
            observed = None
            failed = True
            blocks.append(content(f"Missing matching {name} session. Inspect the receipt. Never replay the {name}."))
        if reply.get("ok") is True:
            expects_image = True
    if code != 0:
        blocks.append(content(f"CLI exit status: {code}. Inspect the receipt before deciding the next action."))
    if isinstance(observed, str) and re.fullmatch(r"o[1-9][0-9]*", observed) and "session" in args:
        try:
            if history:
                blocks.extend(earlier_images(reply, args["session"], observed))
            ax = deferred_ax(args["session"], observed, details, stdout)
            if ax is not None:
                blocks.append(content(ax))
        except (ValueError, OSError) as error:
            failed = True
            blocks.append(content(f"Compact AX delivery failed: {error}. Inspect the same cached observation."))
        try:
            png = cached_bytes(args["session"], observed, "screen.png")
            if not png.startswith(b"\x89PNG\r\n\x1a\n"):
                raise ValueError("Invalid PNG")
            blocks.append({"type": "image", "mimeType": "image/png", "data": base64.b64encode(png).decode("ascii")})
        except (ValueError, OSError) as error:
            failed = True
            blocks.append(content(f"Image delivery failed: {error}. Read the existing image; do not recapture or replay input."))
    elif expects_image:
        failed = True
        blocks.append(content("Missing matching observation identity. Inspect the existing receipt; never repeat input."))
    if name != "observe" and (not isinstance(reply, dict) or type(reply.get("ok")) is not bool):
        failed = True
        blocks.append(content("No complete CLI receipt. Execution is uncertain. Never replay the operation."))
    return {"content": blocks, "isError": failed}


def not_dispatched(name, args, error):
    message = f"Not dispatched: {error}"
    session = args.get("session") if isinstance(args, dict) else None
    result = {"content": [content(message)], "isError": True}
    if isinstance(session, str) and re.fullmatch(r"s[0-9a-f]{32}", session):
        facts = {"session": session, "ok": False, "outcome": "not_dispatched", "automaticReplayAllowed": False,
                 "error": {"code": "invalid_arguments", "message": message}}
        result["structuredContent"] = facts
        if isinstance(name, str) and name in LOCAL_KEYS:
            result["content"] = [content(json.dumps(facts))]
    return result


def command_input(name, args):
    # Encode once before launch. EOF after an encoding failure would clear a field in replace mode.
    if name == "type":
        return args["text"].encode("utf-8")
    if name == "batch":
        return batch_payload(args["actions"])
    if name == "task":
        return task_payload(args)
    if name in LOCAL_KEYS:
        return local_payload(name, args)
    return b""


def invoke(name, args, cli, progress, token, launch, *, prepared=None, managed=False):
    argv = command(name, args, cli)
    if name != "connect":
        try:
            payload = command_input(name, args) if prepared is None else prepared
        except UnicodeEncodeError:
            raise NotDispatched("Text must be valid UTF-8") from None
        environment = START["connection_environment"](args) if name == "start_local" else None
        with launch(argv, batch=name in PLAN_TOOLS, env=environment, stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                    stderr=subprocess.PIPE) as process:
            stdout, stderr = process.communicate(payload)
            return process.returncode, stdout.decode(errors="replace"), stderr.decode(errors="replace")
    if token is None:
        raise NotDispatched("Connect needs progress delivery. Use the skill's streaming shell connection.")
    # Older CLIs understand only the prewarm marker. Keep their argv unchanged.
    env = START["connection_environment"](args)

    def report(count, event, _line):
        message = json.dumps(event, ensure_ascii=False)
        # Legacy progress may omit the mode before Runner authentication.
        runner = event.get("mode") == "runner" or (
            "mode" not in event and "authorization" in event and
            (str(event.get("reason")).startswith("runner_") or
             event.get("reason") == "ui_automation_authorization_required"))
        if managed or not runner or not legacy_runner_preview(args, event):
            message = PREVIEW_LINK.sub("[local preview]", message)
        progress(token, count, message)

    # Forward authorization prompts while connect is pending. Keep stderr out of the JSON stream.
    with tempfile.TemporaryFile() as errors, launch(
            argv, env=env, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=errors) as process:
        code, output = START["read_connection"](process, report)
        errors.seek(0)
        return code, output.decode(errors="replace"), errors.read().decode(errors="replace")


def initial_observation(info, args, raw, launch):
    # Keep the connect receipt independently deliverable even if observe cannot start.
    result = result_for("start", args, *raw)
    result["content"].insert(0, content(json.dumps(info, ensure_ascii=False)))
    if raw[0]:
        return result
    try:
        session = START["verified_connection"](json.loads(raw[1]), info["device"])["session"]
        fields = {"session": session}
        if "evidence_dir" in args:
            fields["evidence_dir"] = args["evidence_dir"]
        observation = invoke("observe", fields, info["cli_path"], None, None, launch)
        picture = result_for("observe", fields, *observation)
        result["content"].extend(picture["content"])
        result["isError"] |= picture["isError"]
    except Exception as error:
        result["isError"] = True
        result["content"].append(content(f"Initial observation unavailable: {error}. Check the connection receipt. "
                                         "Do not repeat start."))
    return result


def local_connection(reply, device):
    """A task failure can still have created a live session. Only the embedded connection proves that."""
    if not isinstance(reply, dict):
        raise ValueError("Missing task result")
    connection = START["verified_connection"](reply.get("connection"), device)
    status = connection.get("result")
    if (connection["reused"] or connection["mode"] != "standard" or connection["session"] != reply.get("session")
            or not isinstance(status, dict) or status.get("deviceID") != device
            or status.get("backend") != "apple-native" or status.get("controlAvailable") is not True
            or status.get("runnerStarted") is not False or not status.get("sessionGeneration")):
        raise ValueError("Missing matching created Standard connection")
    return connection


def local_result(info, args, raw):
    code, stdout, stderr = raw
    try:
        reply = json.loads(stdout)
        connection = local_connection(reply, info["device"])
    except (ValueError, TypeError) as error:
        # Never fetch pixels based on a tool argument or a damaged receipt.
        try:
            value = json.loads(stdout)
            if isinstance(value, dict):
                value.pop("earlierScreens", None)
                stdout = json.dumps(value, ensure_ascii=False)
        except ValueError:
            stdout = ""
        return {"content": [content(stdout), content(stderr),
                            content(f"{error}. Verify ownership before continuing. Never repeat the start.")],
                "isError": True}, None
    reply["cli_path"] = info["cli_path"]
    reply["cliVersion"] = info["version"]
    session = connection["session"]
    tool = result_for("start_local", {**args, "session": session}, code,
                      json.dumps(reply, ensure_ascii=False), stderr)
    # Read images while the creating connection still owns the observation cache.
    if (tool["isError"] or args.get("keep_open") or reply.get("disconnect") is not None
            or reply.get("cleanupUnconfirmed") or reply.get("inputUnresolved") is not False
            or reply.get("next") != "review_evidence" or reply.get("remaining") != []
            or reply.get("ticket") or reply.get("archiveErrors") or reply.get("agentOutputError")
            or not reply.get("completed") or reply.get("execution") != "start-local"
            or reply.get("provider") != "agent" or reply.get("plannerTurns") != 0):
        return tool, None
    return tool, session


def finish_local(result, cli, session, args):
    """Called once after the last frame has been delivered to memory. Never retry an uncertain disconnect."""
    packet = json.loads(result["content"][0]["text"])
    command_args = {"session": session}
    if "evidence_dir" in args:
        command_args["evidence_dir"] = args["evidence_dir"]
    try:
        child = subprocess.run(command("disconnect", command_args, cli), stdin=subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        ack = json.loads(child.stdout)
        if not isinstance(ack, dict) or ack.get("session") != session:
            raise ValueError("Missing matching disconnect receipt")
        packet["disconnect"] = ack
        cleanup = (ack.get("result") or {}).get("cleanup") or {}
        if (child.returncode or ack.get("ok") is not True or cleanup.get("shutdownAcknowledged") is not True
                or cleanup.get("connectionsClosed") is not True or cleanup.get("releaseUncertain") is not False
                or cleanup.get("pasteboardRestoreAcknowledged") is False):
            raise ValueError("Release unconfirmed")
        if ack.get("archiveErrors"):
            result["isError"] = True
    except (ValueError, OSError, AttributeError) as error:
        packet["cleanupUnconfirmed"] = True
        result["isError"] = True
        result["content"].append(content(f"{error}. Inspect cleanup. Do not repeat the start or disconnect."))
    result["content"][0] = content(json.dumps(packet, ensure_ascii=False))


def release_cancelled_start(cli, name, args, code, stdout):
    if name == "start_local":
        reply = json.loads(stdout)
        if isinstance(reply, dict) and ("disconnect" in reply or reply.get("cleanupUnconfirmed")):
            return
        confirmed = local_connection(reply, args["device"])
        return release_cancelled_start(cli, "connect", args, 0, json.dumps(confirmed))
    if name not in ("connect", "record_start"):
        return
    # Only the final successful start receipt establishes ownership. A progress
    # event, an error carrying status, or a later device inventory cannot do so.
    receipt = json.loads(stdout)
    if code or not isinstance(receipt, dict) or receipt.get("ok") is not True:
        raise ValueError("Start did not return a confirmed successful receipt")
    session = receipt.get("session")
    if not isinstance(session, str) or not re.fullmatch(r"s[0-9a-f]{32}", session):
        raise ValueError("Missing session identity")
    if name == "connect":
        lifecycle = receipt.get("lifecycle")
        if receipt.get("reused") is True:
            return
        if (receipt.get("device") != args["device"] or receipt.get("reused") is not False
                or not isinstance(lifecycle, dict) or lifecycle.get("ownership") != "created"
                or lifecycle.get("disconnectOnFinish") is not True):
            raise ValueError("Missing matching created-session receipt")
        cleanup = [cli, "disconnect", "--session", session]
    else:
        facts = receipt.get("result")
        recording = facts.get("recordingID") if isinstance(facts, dict) else None
        if (session != args["session"] or not isinstance(recording, str)
                or not re.fullmatch(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}", recording)):
            raise ValueError("Missing matching recording identity")
        cleanup = [cli, "record-stop", recording, "--session", session]
    released = subprocess.run(cleanup, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    try:
        ack = json.loads(released.stdout)
        confirmed = isinstance(ack, dict) and ack.get("session") == session and ack.get("ok") is True
        if confirmed and name == "record_start":
            facts = ack.get("result")
            confirmed = isinstance(facts, dict) and facts.get("recordingID") == recording
    except ValueError:
        confirmed = False
    if released.returncode or not confirmed:
        raise ValueError(f"Cleanup unconfirmed for {cleanup[1:]}")


def request_lines(stopping):
    # A supervisor may signal only this PID while keeping stdin open. A signal
    # wakeup pipe interrupts even a partial JSON line without raising inside a
    # lock or relying on a second thread to close the transport.
    source = sys.stdin.fileno()
    reader, writer = os.pipe()
    os.set_blocking(writer, False)
    previous = signal.set_wakeup_fd(writer)
    try:
        pending = bytearray()
        while not stopping():
            ready, _, _ = select.select([source, reader], [], [])
            if reader in ready:
                os.read(reader, 4096)
                continue
            chunk = os.read(source, 65536)
            if not chunk:
                if pending and not stopping():
                    yield pending
                return
            lines = chunk.split(b"\n")
            pending.extend(lines[0])
            if len(lines) > 1:
                yield pending
                for line in lines[1:-1]:
                    if stopping():
                        return
                    yield line
                pending = bytearray(lines[-1])
    finally:
        signal.set_wakeup_fd(previous)
        os.close(reader)
        os.close(writer)


def serve():
    output_lock = threading.Lock()
    dispatch_lock = threading.Lock()
    active_id = None
    active_batch = None
    cancelled = False
    stopping = False
    worker = None

    def stop(_signum, _frame):
        nonlocal stopping
        stopping = True

    def send(message):
        with output_lock:
            print(json.dumps({"jsonrpc": "2.0", **message}, ensure_ascii=True), flush=True)

    def progress(token, count, message):
        nonlocal cancelled
        with dispatch_lock:
            if not cancelled and not stopping:
                try:
                    send({"method": "notifications/progress", "params": {"progressToken": token, "progress": count,
                                                                         "message": message}})
                except BrokenPipeError:
                    cancelled = True

    def launch(argv, *, batch=False, **streams):
        nonlocal active_batch
        with dispatch_lock:
            if cancelled or stopping:
                raise NotDispatched("Request cancelled before CLI startup")
            try:
                process = subprocess.Popen(argv, **streams)
            except OSError as error:
                raise NotDispatched(str(error)) from error
            if batch:
                active_batch = process
            return process

    def cancel_locked():
        nonlocal cancelled
        if cancelled:
            return
        cancelled = True
        # Plan commands can have more actions to prevent. The CLI handles SIGTERM
        # between steps. Drain any in-flight command before admitting new input.
        if active_batch is not None:
            try:
                active_batch.terminate()
            except OSError as error:
                print(f"Batch cancellation unconfirmed: {error}. Never replay.", file=sys.stderr, flush=True)

    def execute(request_id, params):
        nonlocal active_id, active_batch
        raw = None
        closing = False
        args = None
        try:
            name = params.get("name")
            if not isinstance(name, str) or name not in TOOLS:
                raise NotDispatched("Unknown iPhone-use tool")
            token = params.get("_meta", {}).get("progressToken")
            args = params.get("arguments", {})
            try:
                cli = validate(name, args)
            except UnicodeEncodeError:
                raise NotDispatched("Text must be valid UTF-8") from None
            info = None
            prepared = None
            if name == "start_local":
                try:
                    # Build the same stdin before discovery. Only the device argument is resolved later.
                    prepared = command_input(name, args)
                    info = START["prepare"](cli, args, launch, local=True)
                except ValueError as error:
                    raise NotDispatched(str(error)) from error
                args = {**args, "device": info["device"]}
            elif name == "start":
                if token is None:
                    raise NotDispatched("Start needs progress delivery. Use the skill's streaming connection.")
                try:
                    info = START["prepare"](cli, args, launch)
                except ValueError as error:
                    raise NotDispatched(str(error)) from error
                # On cancellation (including during observe), only the original connection
                # receipt can prove this call created a session that needs cleanup.
                name, args = "connect", {**args, "device": info["device"]}
            raw = invoke(name, args, cli, progress, token, launch, prepared=prepared, managed=info is not None)
            if name == "start_local":
                result, close = local_result(info, args, raw)
                if close is not None:
                    closing = True
                    finish_local(result, cli, close, args)
            else:
                result = initial_observation(info, args, raw, launch) if info else result_for(name, args, *raw)
        except NotDispatched as error:
            result = not_dispatched(name, args, error)
        except Exception as error:
            result = {"content": [content(f"Execution uncertain: {error}. Never replay the operation.")], "isError": True}
        with dispatch_lock:
            active_batch = None
            if not cancelled and not stopping:
                try:
                    send({"id": request_id, "result": result})
                    active_id = None
                    return
                except BrokenPipeError:
                    pass
        # Keep admission closed while cleanup is outstanding, without blocking
        # the reader from handling cancellations or rejecting overlapping input.
        try:
            if raw is not None and not closing:
                release_cancelled_start(cli, name, args, raw[0], raw[1])
        except (ValueError, OSError) as error:
            print(f"Cancelled {name}: {error}. Cleanup was not confirmed; no retry.", file=sys.stderr, flush=True)
        finally:
            with dispatch_lock:
                active_id = None

    handlers = {sig: signal.signal(sig, stop) for sig in (signal.SIGTERM, signal.SIGINT)}
    try:
        for line in request_lines(lambda: stopping):
            if stopping:
                break
            try:
                request = json.loads(line)
            except ValueError:
                send({"id": None, "error": {"code": -32700, "message": "Invalid JSON"}})
                continue
            if not isinstance(request, dict):
                send({"id": None, "error": {"code": -32600, "message": "Invalid request"}})
                continue
            method, params, request_id = request.get("method"), request.get("params", {}), request.get("id")
            if request_id is None:
                if method == "notifications/cancelled" and isinstance(params, dict):
                    with dispatch_lock:
                        if active_id is not None and active_id == params.get("requestId"):
                            cancel_locked()
                continue
            if not isinstance(params, dict):
                send({"id": request_id, "error": {"code": -32602, "message": "Expected object parameters"}})
                continue
            if method == "initialize":
                version = params.get("protocolVersion")
                if version not in ("2024-11-05", "2025-03-26", "2025-06-18", "2025-11-25"):
                    version = "2025-11-25"
                result = {"protocolVersion": version, "capabilities": {"tools": {}},
                          "serverInfo": {"name": "iphone-use", "version": "1"},
                          "instructions": "For a new authorized Standard app route, use start_local first unless "
                                          "separate startup steps are required. In an open Standard session, use "
                                          "run_local as the first action after required checks. Include all known "
                                          "navigation, searches and reading in one route. Use resume_local for a "
                                          "need_decision ticket. Use delegate_codex only on explicit request."}
            elif method == "ping":
                result = {}
            elif method == "tools/list":
                result = {"tools": [entry[0] for entry in TOOLS.values()]}
            elif method == "tools/call":
                # Never queue a second action behind unresolved input (including cancellation).
                with dispatch_lock:
                    if active_id is None:
                        active_id = request_id
                        cancelled = False
                        worker = threading.Thread(target=execute, args=(request_id, params))
                        worker.start()
                        continue
                result = {"content": [content("Not dispatched: another iPhone tool is still running.")], "isError": True}
            else:
                send({"id": request_id, "error": {"code": -32601, "message": "Unknown method"}})
                continue
            send({"id": request_id, "result": result})
    finally:
        with dispatch_lock:
            cancel_locked()
        if worker is not None:
            worker.join()
        for sig, handler in handlers.items():
            signal.signal(sig, handler)


if __name__ == "__main__":
    serve()
