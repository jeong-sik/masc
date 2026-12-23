"""The tools the worker advertises, and what each takes.

Every object in an action schema is closed: the host's checker refuses one
without `additionalProperties`, so a member another kind uses is refused
before the worker sees it. The worker checks what reaches it by the same
schemas (problem_of), so a field is named here and nowhere else.

A person fills the action in a form the host draws from this schema, so its
titles and descriptions are the words of that form. A Keeper that sends an
action through the host reads the same words. The tools a Keeper plays with
are the exports, which have schemas of their own."""
from __future__ import annotations

from enum import StrEnum
from types import MappingProxyType
from typing import Iterable, Mapping, cast

from endings import Then
from exports import (ABILITY, GOAL, INTENT, LANGUAGE, OPTION, PICTURES, PREMISE, PROPOSAL, RULESET, TEXT, THEME, THEN,
                     TOOLS as EXPORTED)
from protocol import OUTPUT_SCHEMA
from rulesets import DEFAULT_NAME as DEFAULT_RULESET
from themes import DEFAULT_THEME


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


def asked(schema: Mapping[str, object], title: str, description: str | None = None,
          names: Mapping[str, str] = MappingProxyType({})) -> dict[str, object]:
    """[schema] as the form asks for it: under [title], with [description] below. [names] says each value of
    an enum in words; a value without one is an error when the worker starts."""
    kept = {key: value for key, value in schema.items() if key not in ("title", "description", "enum")}
    worded: dict[str, object] = {**kept, "title": title}
    if description is not None:
        worded["description"] = description
    if "enum" in schema:
        worded["oneOf"] = [{"type": "string", "const": value, "title": names[value]}
                           for value in cast(list[str], schema["enum"])]
    return worded


CONTEXT: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["instance_id", "incarnation"],
    "properties": {"instance_id": TEXT, "incarnation": TEXT}}
# A score for each ability of the ruleset, each once. The ruleset names the abilities, so an object
# keyed by them could not be closed here; the table checks each is named once and in range (flow).
SCORE: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["ability", "score"],
    "properties": {"ability": ABILITY, "score": {"type": "integer"}}}
ABILITIES: dict[str, object] = {
    "type": "array", "items": SCORE, "title": "능력치",
    "description": "규칙에 있는 능력마다 ID와 점수를 한 번씩 입력하세요."}
NOTHING: dict[str, object] = {"type": "array", "maxItems": 0,
                              "items": {"type": "object", "additionalProperties": False, "properties": {}}}
EMPTY_BINDING: dict[str, object] = {
    "type": "object", "additionalProperties": False, "required": ["sources"], "properties": {"sources": NOTHING}}
# The host builds these two: the Keeper's arguments, and who the host knows is calling.
OBJECT: dict[str, object] = {"type": "object", "additionalProperties": True}


def action_kind(kind: Action, title: str, description: str, members: dict[str, object],
                required: list[str]) -> dict[str, object]:
    """One alternative of the action: a closed object whose kind is fixed."""
    return {"type": "object", "title": title, "description": description,
            "additionalProperties": False, "required": ["kind", *required],
            "properties": {"kind": {"type": "string", "const": kind.value}, **members}}


THEME_NAMES: Mapping[str, str] = MappingProxyType(
    {"classic": "클래식", "dungeon": "던전", "sea": "바다", "space": "우주"})
RULESET_NAMES: Mapping[str, str] = MappingProxyType({"basic": "기본"})
THEN_NAMES: Mapping[str, str] = MappingProxyType(
    {Then.NEXT: "다음 캠페인 시작", Then.DESIGN: "새 시나리오로 시작", Then.STOP: "종료"})
SEAT = asked(TEXT, "자리 ID")
NAME = asked(TEXT, "이름")
BY_DESIGN = f"'{THEN_NAMES[Then.DESIGN]}'은 디자이너가 낸 시나리오 제안으로 다음 캠페인을 엽니다."
PARTY_MEMBER: dict[str, object] = {
    "type": "object", "title": "참가자", "additionalProperties": False,
    "required": ["seat", "name", "operator", "abilities"],
    "properties": {"seat": SEAT, "name": NAME, "operator": {"type": "boolean", "title": "운영자 자리"},
                   "abilities": ABILITIES}}
ACTIONS: Mapping[Action, dict[str, object]] = MappingProxyType({
    Action.OPEN: action_kind(
        Action.OPEN, "캠페인 시작",
        "진행 중인 캠페인이 없을 때 다음 캠페인을 열고 첫 장면을 요청합니다. 이야기의 배경과 목표를 직접 적거나, "
        "그 둘과 규칙이 담긴 시나리오 제안을 고르세요.",
        {"premise": asked(PREMISE, "이야기의 배경", "캠페인의 배경을 한 문단으로 적으세요."),
         "goal": asked(GOAL, "목표", "참가자들이 무엇을 해내야 하는지 한 줄로 적으세요."),
         "design": asked(PROPOSAL, "시나리오 제안 ID", "제안 목록에서 고른 ID를 입력하세요. 예를 들어 4-2입니다."),
         "then": asked(THEN, "캠페인이 끝나면", f"{BY_DESIGN} 고르지 않으면 '{THEN_NAMES[Then.STOP]}'입니다.", THEN_NAMES),
         "language": asked(LANGUAGE, "진행 언어", "한국어로 진행하려면 ko를 입력하세요."),
         "theme": asked(THEME, "화면 테마", f"고르지 않으면 '{THEME_NAMES[DEFAULT_THEME]}'입니다.", THEME_NAMES),
         "ruleset": asked(RULESET, "규칙", f"고르지 않으면 '{RULESET_NAMES[DEFAULT_RULESET]}'입니다.", RULESET_NAMES),
         "pictures": asked(PICTURES, "장면 그림", "운영자가 정한 그림 모델로 장면마다 그림을 그립니다. "
                                             "고르지 않으면 그리지 않습니다."),
         "party": {"type": "array", "items": PARTY_MEMBER, "title": "참가자 목록",
                   "description": "자리, 이름, 운영자 여부와 능력치를 담은 배열을 입력하세요. 운영자 자리는 하나까지입니다. "
                                  "[]를 입력하면 먼저 행동을 고른 사람이 자리를 얻습니다."}},
        ["language", "party"]),
    Action.DECLARE: action_kind(
        Action.DECLARE, "행동 선택", "참가자 한 명이 이번 라운드에 할 행동을 고릅니다. 주사위는 테이블이 굴립니다.",
        {"seat": SEAT, "option": asked(OPTION, "선택지 번호", "장면의 선택지 목록에서 몇 번째인지 적으세요. 첫 번째 선택지는 1입니다."),
         "intent": asked(INTENT, "행동 의도", "이 행동을 어떻게 할지 적으세요.")}, ["seat", "option", "intent"]),
    Action.RESOLVE: action_kind(
        Action.RESOLVE, "라운드 마감", "현재 라운드의 선택을 확정하고 다음 장면을 요청합니다.",
        {"round": {"type": "integer", "minimum": 0, "title": "라운드 번호",
                   "description": "마감할 라운드입니다. 이미 다음 라운드로 넘어갔다면 요청이 거절됩니다."}}, []),
    Action.SIT: action_kind(
        Action.SIT, "참가자 등록", "운영자 자리 없이 열린 테이블에 운영자가 앉습니다.",
        {"seat": SEAT, "name": NAME, "abilities": ABILITIES}, ["seat", "name", "abilities"]),
    Action.THEN: action_kind(
        Action.THEN, "종료 후 진행 설정", "지금 캠페인이 끝나면 이어서 진행할지 정합니다.",
        {"then": asked(THEN, "캠페인이 끝나면", BY_DESIGN, THEN_NAMES)}, ["then"]),
    Action.END: action_kind(
        Action.END, "캠페인 종료", "테이블이 답을 기다리는 질문이 없을 때 현재 캠페인을 끝냅니다. "
                              "설정한 다음 단계가 시작될 수 있습니다.", {}, []),
    Action.EXPORT: action_kind(
        Action.EXPORT, "플레이 기록 가져오기", "캠페인 하나의 진행 기록 전체를 요청합니다.",
        {"campaign": {"type": "integer", "minimum": 1, "title": "캠페인 번호",
                      "description": "비워 두면 마지막에 연 캠페인입니다."}},
        [])})
# What a cable into in.act:resolve sends: the action by its id, and pointers, never words. The host
# checks it against this schema as it checks any other action, so it is one alternative of it.
CABLED: dict[str, object] = {
    "type": "object", "title": "연결 이벤트로 라운드 마감",
    "description": "Patchbay에서 전달받은 이벤트로 라운드를 마감합니다.",
    "additionalProperties": False,
    "required": ["action_id", "refs", "subject_key", "source_event_id", "patch_id", "cable_id"],
    "properties": {"action_id": {"type": "string", "const": Action.RESOLVE.value},
                   "refs": {"type": "array", "title": "참조 목록", "items": {
                       "type": "object", "additionalProperties": False,
                       "required": ["kind", "id", "revision_digest"],
                       "properties": {"kind": TEXT, "id": TEXT, "revision_digest": TEXT}}},
                   "subject_key": asked(TEXT, "대상 키"), "source_event_id": asked(TEXT, "원본 이벤트 ID"),
                   "patch_id": asked(TEXT, "패치 ID"), "cable_id": asked(TEXT, "연결 ID")}}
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
