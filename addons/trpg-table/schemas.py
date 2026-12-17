"""The tools the worker advertises, and what each takes.

Every object in an action schema is closed: the host's checker refuses one
without `additionalProperties`, so a member another kind uses is refused
before the worker sees it."""
from __future__ import annotations

from protocol import OUTPUT_SCHEMA
from rules import ABILITY_MAX, ABILITY_MIN, Ability
from themes import THEMES
import exports

TEXT: dict[str, object] = {"type": "string", "minLength": 1}
CONTEXT: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["instance_id", "incarnation"],
    "properties": {"instance_id": TEXT, "incarnation": TEXT}}
ABILITIES: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": [ability.value for ability in Ability],
    "properties": {ability.value: {"type": "integer", "minimum": ABILITY_MIN, "maximum": ABILITY_MAX}
                   for ability in Ability}}
NOTHING: dict[str, object] = {"type": "array", "maxItems": 0,
                              "items": {"type": "object", "additionalProperties": False, "properties": {}}}
EMPTY_BINDING: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["sources"], "properties": {"sources": NOTHING}}
# The host builds these two: the Keeper's arguments, and who the host knows is calling.
OBJECT: dict[str, object] = {"type": "object", "additionalProperties": True}


def action_kind(title: str, kind: str, description: str, members: dict[str, object],
                required: list[str]) -> dict[str, object]:
    """One alternative of the action: a closed object whose kind is fixed."""
    return {"type": "object", "title": title, "description": description, "additionalProperties": False,
            "required": ["kind", *required],
            "properties": {"kind": {"type": "string", "const": kind}, **members}}


ACTION: dict[str, object] = {"type": "object", "oneOf": [
    action_kind("Open", "open", "Open a campaign and ask for its first scene. A party that names no character "
                              "leaves the seats to whoever declares first. One operator's seat at most",
                {"premise": {**TEXT, "description": "The campaign in a paragraph"},
                 "language": {**TEXT, "description": "The language every scene is written in, such as ko"},
                 "theme": {"type": "string", "enum": list(THEMES),
                           "description": "The look the screen takes. classic when left out"},
                 "party": {"type": "array", "items": {
                     "type": "object", "title": "Party member", "additionalProperties": False,
                     "required": ["seat", "name", "operator", "abilities"],
                     "properties": {"seat": TEXT, "name": TEXT, "operator": {"type": "boolean"},
                                    "abilities": ABILITIES}}}},
                ["premise", "language", "party"]),
    action_kind("Declare", "declare", "What one seat sets out to do this round; the table rolls the die",
                {"seat": TEXT, "intent": TEXT,
                 "ability": {"type": "string", "enum": [ability.value for ability in Ability]}},
                ["seat", "intent", "ability"]),
    action_kind("Resolve", "resolve", "Close the round and ask for the next scene. A round named is the round closed",
                {"round": {"type": "integer", "minimum": 0,
                           "description": "The round the caller means to close: refused once the table has moved on"}},
                []),
    action_kind("Sit", "sit", "The operator takes a seat at a table opened without one",
                {"seat": TEXT, "name": TEXT, "abilities": ABILITIES}, ["seat", "name", "abilities"]),
    action_kind("Export", "export", "Return the whole log", {}, []),
    # What a cable into in.act:resolve sends. The host checks it against this
    # schema as it checks any other action, so it is one alternative of it.
    {"type": "object", "title": "Cabled close",
     "description": "What a cable into in.act:resolve sends: the action by its id, and pointers, never words",
     "additionalProperties": False,
     "required": ["action_id", "refs", "subject_key", "source_event_id", "patch_id", "cable_id"],
     "properties": {"action_id": {"type": "string", "const": "resolve"},
                    "refs": {"type": "array", "items": {
                        "type": "object", "additionalProperties": False,
                        "required": ["kind", "id", "revision_digest"],
                        "properties": {"kind": TEXT, "id": TEXT, "revision_digest": TEXT}}},
                    "subject_key": TEXT, "source_event_id": TEXT, "patch_id": TEXT, "cable_id": TEXT}}]}
ACTION_SCHEMA: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["context", "request_id", "action"],
    "properties": {"context": CONTEXT, "request_id": TEXT, "action": ACTION}}
OBSERVE_SCHEMA: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["context", "binding", "sources"],
    "properties": {"context": CONTEXT, "binding": EMPTY_BINDING, "sources": NOTHING}}
EMPTY_SCHEMA: dict[str, object] = {"type": "object", "additionalProperties": False, "properties": {}}
RESULT_SCHEMA: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["request_id", "result"],
    "properties": {"request_id": TEXT, "result": {"type": "object"}}}
CALL_SCHEMA: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["tool", "arguments", "caller"],
    "properties": {"tool": TEXT, "arguments": OBJECT, "caller": OBJECT, "webhook_event_id": TEXT}}
# The host reads this tool only from a schema that carries the marker, and then asks it once.
EFFECTS_SCHEMA: dict[str, object] = {
    "type": "object", "additionalProperties": False, "properties": {},
    "x-io.github.jeong-sik/masc.observation-effects": {"version": 1}}
READ_ONLY = {"readOnlyHint": True, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False}
WRITES = {"readOnlyHint": False, "destructiveHint": False, "idempotentHint": True, "openWorldHint": False}

TOOLS = [
    {"name": "lane_observe", "description": "Publish the table: its scenes, its characters and every declaration.",
     "inputSchema": OBSERVE_SCHEMA, "outputSchema": OUTPUT_SCHEMA, "annotations": WRITES},
    {"name": "lane_act",
     "description": "open: open a campaign and ask for the first scene; declare: what one seat sets out to do this "
                    "round, the table rolls the die; resolve: close the round; sit: the operator takes a seat; "
                    "export: return the whole log.",
     "inputSchema": ACTION_SCHEMA, "annotations": WRITES},
    {"name": "lane_host_requests", "description": "The host requests this package waits for.", "inputSchema": EMPTY_SCHEMA,
     "annotations": READ_ONLY},
    {"name": "lane_host_result", "description": "Consume one delivered host request result.", "inputSchema": RESULT_SCHEMA,
     "annotations": WRITES},
    {"name": "lane_call", "description": "One of the table's tools, called by a Keeper.", "inputSchema": CALL_SCHEMA,
     "annotations": WRITES},
    {"name": "lane_tool_effects", "description": "What each exported tool leaves in the worker's last observation.",
     "inputSchema": EFFECTS_SCHEMA, "annotations": READ_ONLY},
    *exports.TOOLS,
]
