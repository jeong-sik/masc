"""The tools the worker advertises, and what each takes.

Every object in an action schema is closed: the host's checker refuses one
without `additionalProperties`, so a member another kind uses is refused
before the worker sees it. The worker checks what reaches it by the same
schemas (problem_of), so a field is named here and nowhere else."""
from __future__ import annotations

from enum import StrEnum
from types import MappingProxyType
from typing import Iterable, Mapping, cast

from exports import (ABILITY, GOAL, INTENT, LANGUAGE, OPTION, PICTURES, PREMISE, PROPOSAL, RULESET, TEXT, THEME, THEN,
                     TOOLS as EXPORTED)
from protocol import OUTPUT_SCHEMA


class Tool(StrEnum):
    """The tools the host calls, by the names its protocol has for them."""

    OBSERVE = "lane_observe"
    ACT = "lane_act"
    HOST_REQUESTS = "lane_host_requests"
    HOST_RESULT = "lane_host_result"
    CALL = "lane_call"
    TOOL_EFFECTS = "lane_tool_effects"


class Action(StrEnum):
    """What an action asks of the table, by the kind it names."""

    OPEN = "open"
    DECLARE = "declare"
    RESOLVE = "resolve"
    SIT = "sit"
    THEN = "then"
    END = "end"
    EXPORT = "export"


def problem_of(schema: Mapping[str, object], given: Iterable[str]) -> str | None:
    """Why an object that holds the fields [given] is not one of the closed
    [schema], or None when it is."""
    names = set(given)
    wrong = {"missing fields": set(cast(list[str], schema.get("required", []))) - names,
             "no such fields": names - set(cast(dict[str, object], schema["properties"]))}
    return "; ".join(f"{how}: {', '.join(sorted(which))}" for how, which in wrong.items() if which) or None


CONTEXT: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["instance_id", "incarnation"],
    "properties": {"instance_id": TEXT, "incarnation": TEXT}}
# A score for each ability of the ruleset, each once. The ruleset names the abilities, so an object
# keyed by them could not be closed here; the table checks each is named once and in range (flow).
SCORE: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["ability", "score"],
    "properties": {"ability": ABILITY, "score": {"type": "integer"}}}
ABILITIES: dict[str, object] = {
    "type": "array", "items": SCORE, "description": "A score for each ability of the table's ruleset, each once"}
NOTHING: dict[str, object] = {"type": "array", "maxItems": 0,
                              "items": {"type": "object", "additionalProperties": False, "properties": {}}}
EMPTY_BINDING: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["sources"], "properties": {"sources": NOTHING}}
# The host builds these two: the Keeper's arguments, and who the host knows is calling.
OBJECT: dict[str, object] = {"type": "object", "additionalProperties": True}


def action_kind(kind: Action, description: str, members: dict[str, object],
                required: list[str]) -> dict[str, object]:
    """One alternative of the action: a closed object whose kind is fixed."""
    return {"type": "object", "title": kind.value.capitalize(), "description": description,
            "additionalProperties": False, "required": ["kind", *required],
            "properties": {"kind": {"type": "string", "const": kind.value}, **members}}


PARTY_MEMBER: dict[str, object] = {
    "type": "object", "title": "Party member", "additionalProperties": False,
    "required": ["seat", "name", "operator", "abilities"],
    "properties": {"seat": TEXT, "name": TEXT, "operator": {"type": "boolean"}, "abilities": ABILITIES}}
ACTIONS: Mapping[Action, dict[str, object]] = MappingProxyType({
    Action.OPEN: action_kind(
        Action.OPEN, "Open the next campaign and ask for its first scene, once none is being played: directly "
                     "with a premise and a goal, or from a scenario designer's proposal by its id, which holds them "
                     "and the ruleset. A party that names no character leaves the seats to whoever declares first. "
                     "One operator's seat at most",
        {"premise": PREMISE, "goal": GOAL, "design": PROPOSAL, "then": THEN, "language": LANGUAGE, "theme": THEME,
         "ruleset": RULESET, "pictures": PICTURES, "party": {"type": "array", "items": PARTY_MEMBER}},
        ["language", "party"]),
    Action.DECLARE: action_kind(
        Action.DECLARE, "One seat takes one of the scene's options this round; the table rolls the dice",
        {"seat": TEXT, "option": OPTION, "intent": INTENT}, ["seat", "option", "intent"]),
    Action.RESOLVE: action_kind(
        Action.RESOLVE, "Close the round and ask for the next scene. A round named is the round closed",
        {"round": {"type": "integer", "minimum": 0,
                   "description": "The round the caller means to close: refused once the table has moved on"}}, []),
    Action.SIT: action_kind(
        Action.SIT, "The operator takes a seat at a table opened without one",
        {"seat": TEXT, "name": TEXT, "abilities": ABILITIES}, ["seat", "name", "abilities"]),
    Action.THEN: action_kind(
        Action.THEN, "Change what follows the campaign being played once it ends",
        {"then": {**THEN, "description": "next opens the next campaign once this one ends, design opens it from a "
                                         "scenario designer's proposal, stop stops"}}, ["then"]),
    Action.END: action_kind(Action.END, "End the campaign being played, once no question of the table is open",
                            {}, []),
    Action.EXPORT: action_kind(
        Action.EXPORT, "Return the whole log of a campaign: the one opened last unless campaign names another",
        {"campaign": {"type": "integer", "minimum": 1, "description": "The number of the campaign whose log is returned"}},
        [])})
# What a cable into in.act:resolve sends: the action by its id, and pointers, never words. The host
# checks it against this schema as it checks any other action, so it is one alternative of it.
CABLED: dict[str, object] = {
    "type": "object", "title": "Cabled close",
    "description": f"What a cable into in.act:{Action.RESOLVE} sends: the action by its id, and pointers, never words",
    "additionalProperties": False,
    "required": ["action_id", "refs", "subject_key", "source_event_id", "patch_id", "cable_id"],
    "properties": {"action_id": {"type": "string", "const": Action.RESOLVE.value},
                   "refs": {"type": "array", "items": {
                       "type": "object", "additionalProperties": False,
                       "required": ["kind", "id", "revision_digest"],
                       "properties": {"kind": TEXT, "id": TEXT, "revision_digest": TEXT}}},
                   "subject_key": TEXT, "source_event_id": TEXT, "patch_id": TEXT, "cable_id": TEXT}}
ACTION: dict[str, object] = {"type": "object", "oneOf": [*ACTIONS.values(), CABLED]}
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

TOOLS: list[dict[str, object]] = [
    {"name": Tool.OBSERVE.value, "description": "Publish the table: its scenes, its characters and every declaration.",
     "inputSchema": OBSERVE_SCHEMA, "outputSchema": OUTPUT_SCHEMA, "annotations": WRITES},
    {"name": Tool.ACT.value,
     "description": "open: open a campaign and ask for the first scene; declare: one seat takes one of the scene's "
                    "options, the table rolls the dice; resolve: close the round; sit: the operator takes a seat; "
                    "export: return the whole log.",
     "inputSchema": ACTION_SCHEMA, "annotations": WRITES},
    {"name": Tool.HOST_REQUESTS.value, "description": "The host requests this package waits for.",
     "inputSchema": EMPTY_SCHEMA, "annotations": READ_ONLY},
    {"name": Tool.HOST_RESULT.value, "description": "Consume one delivered host request result.",
     "inputSchema": RESULT_SCHEMA, "annotations": WRITES},
    {"name": Tool.CALL.value, "description": "One of the table's tools, called by a Keeper.",
     "inputSchema": CALL_SCHEMA, "annotations": WRITES},
    {"name": Tool.TOOL_EFFECTS.value, "description": "What each exported tool leaves in the worker's last observation.",
     "inputSchema": EFFECTS_SCHEMA, "annotations": READ_ONLY},
    *EXPORTED,
]
# What each of these tools takes.
INPUTS: Mapping[str, Mapping[str, object]] = MappingProxyType(
    {cast(str, tool["name"]): cast(dict[str, object], tool["inputSchema"]) for tool in TOOLS})
