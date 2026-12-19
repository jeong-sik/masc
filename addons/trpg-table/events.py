"""The facts of one table, each one line of the log under the state directory.

A restarted worker reads the same log and so lists the same request with the
same body. A line the decoder does not know is an error, never a default."""
from __future__ import annotations

from dataclasses import dataclass
from enum import StrEnum
from typing import TypeAlias, assert_never

from designs import ProposalId, proposal_id_of
from endings import Ending, Then, ending_of_json, ending_to_json, then_of
from pictures import Shape, logged_picture, picture_to_json
from records import LogError
from rules import Abilities, Character, Check, Ruleset
from rulesets import ruleset_of, ruleset_to_json
from scenes import BOUNDS, covered
from themes import THEMES
from strict import abilities_of, array, boolean, integer, keys, named, obj, real, text


@dataclass(frozen=True, slots=True)
class CampaignOpened:
    """A campaign opens with the ruleset it is played by, whole: the package's
    file of that name may change or go, and the campaign keeps its rules. It
    opens under a theme too, the look its screen takes, with a goal the
    scenes are told, and with what follows it once it ends."""

    campaign_id: str
    premise: str
    goal: str
    then: Then
    language: str
    seed: int
    ruleset: Ruleset
    theme: str
    characters: tuple[Character, ...]
    at: float


@dataclass(frozen=True, slots=True)
class NarrationRequested:
    """The worker asked the host for the scene that resolves `round_no`."""

    request_id: str
    round_no: int
    at: float


@dataclass(frozen=True, slots=True)
class Option:
    """One choice a scene offers: what a character does, the ability it
    rolls and how hard, how far a success moves the goal track, what a
    failure costs the seat that failed and moves the danger track, and the
    item a success finds, if any."""

    text: str
    ability: str
    dc: int
    gain: int
    hp_delta: int
    danger: int
    item: str | None


@dataclass(frozen=True, slots=True)
class SceneNarrated:
    """The scene numbered `round_no`, as the model wrote it: what the round
    before it came to, told as a story, and the choices the party has now.
    What the choices cost or gave is counted by the package (rounds.py), never
    written by the model, and the model never ends a campaign."""

    round_no: int
    narration: str
    situation: str
    options: tuple[Option, ...]
    at: float


@dataclass(frozen=True, slots=True)
class Epilogue:
    """The story of how the campaign ended, once the tracks or the party
    decided its end. `round_no` is the round it was asked for: the one after
    the round that decided the end."""

    round_no: int
    narration: str
    epilogue: str
    at: float


@dataclass(frozen=True, slots=True)
class NarrationRefused:
    """The model's answer could not be a scene. The operator decides what follows."""

    request_id: str
    round_no: int
    reason: str
    at: float


@dataclass(frozen=True, slots=True)
class DecisionAsked:
    ask_id: str
    request_id: str
    at: float


@dataclass(frozen=True, slots=True)
class DecisionAnswered:
    ask_id: str
    retry: bool
    responder: dict[str, object]
    answered_at: float


@dataclass(frozen=True, slots=True)
class DecisionWritten:
    """The operator answered the decision in words. They ask for the narration
    again and are told to the model with it."""

    ask_id: str
    words: str
    responder: dict[str, object]
    answered_at: float


@dataclass(frozen=True, slots=True)
class Chose:
    """A seat rolled on choice `option` of the scene, counted from 1."""

    option: int
    roll: Check


@dataclass(frozen=True, slots=True)
class HeldBack:
    """The operator's seat did nothing this round."""


# TypeAlias, not a type statement: the Rocq comparison tests import this module under the verifier
# image's Python 3.11 (proofs/verify.sh), which reads no type statement.
Taken: TypeAlias = Chose | HeldBack


@dataclass(frozen=True, slots=True)
class Declared:
    """What one seat set out to do: a choice it rolled on, or holding back."""

    round_no: int
    seat: str
    intent: str
    taken: Taken
    at: float


@dataclass(frozen=True, slots=True)
class OperatorAsked:
    ask_id: str
    round_no: int
    at: float


@dataclass(frozen=True, slots=True)
class OperatorAnswered:
    ask_id: str
    skipped: bool
    responder: dict[str, object]
    answered_at: float


@dataclass(frozen=True, slots=True)
class RoundClosed:
    """The round was closed to declarations. A table opened with its party
    closes a round once every seat has acted; any round also closes when a
    Keeper says so. The next scene is asked for once nothing is owed."""

    round_no: int
    at: float


@dataclass(frozen=True, slots=True)
class SeatJoined:
    """A seat that sat down after the open: a Keeper that declared at a table
    opened with no party, or the operator taking its seat. The table dealt a
    Keeper's scores, so the same campaign and seat always sit down as the
    same character."""

    round_no: int
    seat: str
    name: str
    operator: bool
    abilities: Abilities
    at: float


@dataclass(frozen=True, slots=True)
class DesignApplied:
    """The campaign opened from a scenario designer's proposal. It is the
    second event of the log's first line and nowhere else: the open writes it
    right after the campaign opens (designer RFC §4.4)."""

    proposal: ProposalId


@dataclass(frozen=True, slots=True)
class PicturesChosen:
    """The campaign draws a picture of each scene and of its epilogue. It is
    written with the open, after the campaign opens and the design it opened
    from, and nowhere else. A campaign without it draws nothing."""


@dataclass(frozen=True, slots=True)
class PictureRequested:
    """The worker asked the host for the picture of the scene of `round_no`,
    or of the epilogue told in that round. It is written with that scene."""

    request_id: str
    round_no: int
    at: float


@dataclass(frozen=True, slots=True)
class PictureDrawn:
    """The picture asked by `request_id`, as the model drew it. It answers
    the oldest picture still open, and may come after the campaign ended."""

    request_id: str
    round_no: int
    shapes: tuple[Shape, ...]
    at: float


@dataclass(frozen=True, slots=True)
class PictureRefused:
    """The picture asked by `request_id` was not drawn, and why: the host
    could not bring one, or the worker could not keep what came. It is never
    asked again."""

    request_id: str
    round_no: int
    reason: str
    at: float


@dataclass(frozen=True, slots=True)
class ThenSet:
    """The operator changed what follows the campaign once it ends."""

    then: Then
    at: float


@dataclass(frozen=True, slots=True)
class Ended:
    ending: Ending
    at: float


class Kind(StrEnum):
    """The events by the names the log gives them."""

    CAMPAIGN_OPENED = "campaign_opened"
    DESIGN_APPLIED = "design_applied"
    NARRATION_REQUESTED = "narration_requested"
    SCENE_NARRATED = "scene_narrated"
    EPILOGUE = "epilogue"
    NARRATION_REFUSED = "narration_refused"
    DECISION_ASKED = "decision_asked"
    DECISION_ANSWERED = "decision_answered"
    DECISION_WRITTEN = "decision_written"
    DECLARED = "declared"
    OPERATOR_ASKED = "operator_asked"
    OPERATOR_ANSWERED = "operator_answered"
    ROUND_CLOSED = "round_closed"
    SEAT_JOINED = "seat_joined"
    THEN_SET = "then_set"
    ENDED = "ended"
    PICTURES_CHOSEN = "pictures_chosen"
    PICTURE_REQUESTED = "picture_requested"
    PICTURE_DRAWN = "picture_drawn"
    PICTURE_REFUSED = "picture_refused"


Event = (CampaignOpened | DesignApplied | NarrationRequested | SceneNarrated | Epilogue | NarrationRefused | DecisionAsked
         | DecisionAnswered | DecisionWritten | Declared | OperatorAsked | OperatorAnswered | RoundClosed
         | SeatJoined | ThenSet | Ended | PicturesChosen | PictureRequested | PictureDrawn | PictureRefused)


def check_to_json(roll: Check) -> dict[str, object]:
    return {"dice": list(roll.dice), "modifier": roll.modifier, "dc": roll.dc}


def _check_of(value: object) -> Check:
    fields = obj(value, "roll")
    keys(fields, ("dice", "modifier", "dc"), "roll")
    dice = tuple(integer(die, f"roll.dice[{index}]") for index, die in enumerate(array(fields["dice"], "roll.dice")))
    return Check(dice=dice, modifier=integer(fields["modifier"], "roll.modifier"),
                 dc=integer(fields["dc"], "roll.dc"))


def option_to_json(option: Option) -> dict[str, object]:
    """A choice as the log holds it: every field, with a null `item` for none."""
    return {"text": option.text, "ability": option.ability, "dc": option.dc, "gain": option.gain,
            "hp_delta": option.hp_delta, "danger": option.danger, "item": option.item}


def _option_of(value: object, label: str) -> Option:
    fields = obj(value, label)
    keys(fields, ("text", "ability", "dc", "gain", "hp_delta", "danger", "item"), label)
    item = None if fields["item"] is None else text(fields["item"], f"{label}.item")
    return Option(text(fields["text"], f"{label}.text"), text(fields["ability"], f"{label}.ability"),
                  integer(fields["dc"], f"{label}.dc"), integer(fields["gain"], f"{label}.gain"),
                  integer(fields["hp_delta"], f"{label}.hp_delta"), integer(fields["danger"], f"{label}.danger"), item)


def taken_to_json(taken: Taken) -> dict[str, object]:
    match taken:
        case Chose(option, roll):
            return {"kind": "chose", "option": option, "roll": check_to_json(roll)}
        case HeldBack():
            return {"kind": "held_back"}
        case _:
            assert_never(taken)


def _taken_of(value: object) -> Taken:
    """A declaration's choice and roll, or holding back: a choice with no
    roll, or a roll with no choice, is not a declaration."""
    fields = obj(value, "taken")
    match fields.get("kind"):
        case "chose":
            keys(fields, ("kind", "option", "roll"), "taken")
            return Chose(integer(fields["option"], "taken.option"), _check_of(fields["roll"]))
        case "held_back":
            keys(fields, ("kind",), "taken")
            return HeldBack()
        case other:
            raise LogError(f"taken.kind must be chose or held_back, not {other!r}")


def character_to_json(member: Character) -> dict[str, object]:
    return {"seat": member.seat, "name": member.name, "operator": member.operator,
            "abilities": member.abilities.to_json(), "hp": member.hp, "items": list(member.items)}


def _character_of(value: object) -> Character:
    fields = obj(value, "character")
    keys(fields, ("seat", "name", "operator", "abilities", "hp", "items"), "character")
    return Character(seat=text(fields["seat"], "character.seat"), name=text(fields["name"], "character.name"),
                     operator=boolean(fields["operator"], "character.operator"),
                     abilities=abilities_of(fields["abilities"], "character.abilities"),
                     hp=integer(fields["hp"], "character.hp"),
                     items=tuple(text(item, "character.items[]") for item in array(fields["items"], "items")))


def event_to_json(event: Event) -> dict[str, object]:
    match event:
        case CampaignOpened():
            return {"kind": Kind.CAMPAIGN_OPENED.value, "campaign_id": event.campaign_id, "premise": event.premise,
                    "goal": event.goal, "then": event.then.value, "language": event.language, "seed": event.seed, "at": event.at,
                    "ruleset": {"name": event.ruleset.name, "file": ruleset_to_json(event.ruleset)},
                    "theme": event.theme,
                    "characters": [character_to_json(member) for member in event.characters]}
        case DesignApplied():
            return {"kind": Kind.DESIGN_APPLIED.value, "proposal": str(event.proposal)}
        case NarrationRequested():
            return {"kind": Kind.NARRATION_REQUESTED.value, "request_id": event.request_id, "round_no": event.round_no,
                    "at": event.at}
        case SceneNarrated():
            return {"kind": Kind.SCENE_NARRATED.value, "round_no": event.round_no, "narration": event.narration,
                    "situation": event.situation, "options": [option_to_json(option) for option in event.options],
                    "at": event.at}
        case Epilogue():
            return {"kind": Kind.EPILOGUE.value, "round_no": event.round_no, "narration": event.narration,
                    "epilogue": event.epilogue, "at": event.at}
        case NarrationRefused():
            return {"kind": Kind.NARRATION_REFUSED.value, "request_id": event.request_id, "round_no": event.round_no,
                    "reason": event.reason, "at": event.at}
        case DecisionAsked():
            return {"kind": Kind.DECISION_ASKED.value, "ask_id": event.ask_id, "request_id": event.request_id,
                    "at": event.at}
        case DecisionAnswered():
            return {"kind": Kind.DECISION_ANSWERED.value, "ask_id": event.ask_id, "retry": event.retry,
                    "responder": event.responder, "answered_at": event.answered_at}
        case DecisionWritten():
            return {"kind": Kind.DECISION_WRITTEN.value, "ask_id": event.ask_id, "words": event.words,
                    "responder": event.responder, "answered_at": event.answered_at}
        case Declared():
            return {"kind": Kind.DECLARED.value, "round_no": event.round_no, "seat": event.seat, "intent": event.intent,
                    "taken": taken_to_json(event.taken), "at": event.at}
        case OperatorAsked():
            return {"kind": Kind.OPERATOR_ASKED.value, "ask_id": event.ask_id, "round_no": event.round_no,
                    "at": event.at}
        case OperatorAnswered():
            return {"kind": Kind.OPERATOR_ANSWERED.value, "ask_id": event.ask_id, "skipped": event.skipped,
                    "responder": event.responder, "answered_at": event.answered_at}
        case RoundClosed():
            return {"kind": Kind.ROUND_CLOSED.value, "round_no": event.round_no, "at": event.at}
        case SeatJoined():
            return {"kind": Kind.SEAT_JOINED.value, "round_no": event.round_no, "seat": event.seat, "name": event.name,
                    "operator": event.operator, "abilities": event.abilities.to_json(), "at": event.at}
        case ThenSet():
            return {"kind": Kind.THEN_SET.value, "then": event.then.value, "at": event.at}
        case Ended():
            return {"kind": Kind.ENDED.value, **ending_to_json(event.ending), "at": event.at}
        case PicturesChosen():
            return {"kind": Kind.PICTURES_CHOSEN.value}
        case PictureRequested():
            return {"kind": Kind.PICTURE_REQUESTED.value, "request_id": event.request_id, "round_no": event.round_no,
                    "at": event.at}
        case PictureDrawn():
            return {"kind": Kind.PICTURE_DRAWN.value, "request_id": event.request_id, "round_no": event.round_no,
                    "picture": picture_to_json(event.shapes), "at": event.at}
        case PictureRefused():
            return {"kind": Kind.PICTURE_REFUSED.value, "request_id": event.request_id, "round_no": event.round_no,
                    "reason": event.reason, "at": event.at}
        case _:
            assert_never(event)


def _theme_of(value: object) -> str:
    theme = text(value, "theme")
    if theme not in THEMES:
        raise LogError(f"theme must be one of {', '.join(THEMES)}")
    return theme


def _ruleset_of(value: object) -> Ruleset:
    """The ruleset a campaign opened with, read by the same rules as a
    package file, ranges within narrate.json's included: a log cannot hold a
    ruleset the package would refuse."""
    fields = obj(value, "ruleset")
    keys(fields, ("name", "file"), "ruleset")
    ruleset = ruleset_of(text(fields["name"], "ruleset.name"), fields["file"])
    covered((ruleset,), BOUNDS)
    return ruleset


def event_of_json(value: object) -> Event:
    fields = obj(value, "event")
    kind = named(Kind, fields.get("kind"))
    match kind:
        case Kind.CAMPAIGN_OPENED:
            keys(fields, ("kind", "campaign_id", "premise", "goal", "then", "language", "seed", "ruleset", "theme",
                          "characters", "at"), kind.value)
            return CampaignOpened(text(fields["campaign_id"], "campaign_id"), text(fields["premise"], "premise"),
                                  text(fields["goal"], "goal"), then_of(fields["then"], "then"),
                                  text(fields["language"], "language"), integer(fields["seed"], "seed"),
                                  _ruleset_of(fields["ruleset"]), _theme_of(fields["theme"]),
                                  tuple(_character_of(member) for member in array(fields["characters"], "characters")),
                                  real(fields["at"], "at"))
        case Kind.DESIGN_APPLIED:
            keys(fields, ("kind", "proposal"), kind.value)
            return DesignApplied(proposal_id_of(fields["proposal"], "proposal"))
        case Kind.NARRATION_REQUESTED:
            keys(fields, ("kind", "request_id", "round_no", "at"), "event")
            return NarrationRequested(text(fields["request_id"], "request_id"),
                                      integer(fields["round_no"], "round_no"), real(fields["at"], "at"))
        case Kind.SCENE_NARRATED:
            keys(fields, ("kind", "round_no", "narration", "situation", "options", "at"), "event")
            return SceneNarrated(integer(fields["round_no"], "round_no"), text(fields["narration"], "narration"),
                                 text(fields["situation"], "situation"),
                                 tuple(_option_of(option, f"options[{index}]")
                                       for index, option in enumerate(array(fields["options"], "options"))),
                                 real(fields["at"], "at"))
        case Kind.EPILOGUE:
            keys(fields, ("kind", "round_no", "narration", "epilogue", "at"), "event")
            return Epilogue(integer(fields["round_no"], "round_no"), text(fields["narration"], "narration"),
                            text(fields["epilogue"], "epilogue"), real(fields["at"], "at"))
        case Kind.NARRATION_REFUSED:
            keys(fields, ("kind", "request_id", "round_no", "reason", "at"), "event")
            return NarrationRefused(text(fields["request_id"], "request_id"),
                                    integer(fields["round_no"], "round_no"), text(fields["reason"], "reason"),
                                    real(fields["at"], "at"))
        case Kind.DECISION_ASKED:
            keys(fields, ("kind", "ask_id", "request_id", "at"), "event")
            return DecisionAsked(text(fields["ask_id"], "ask_id"), text(fields["request_id"], "request_id"),
                                 real(fields["at"], "at"))
        case Kind.DECISION_ANSWERED:
            keys(fields, ("kind", "ask_id", "retry", "responder", "answered_at"), "event")
            return DecisionAnswered(text(fields["ask_id"], "ask_id"), boolean(fields["retry"], "retry"),
                                    obj(fields["responder"], "responder"), real(fields["answered_at"], "answered_at"))
        case Kind.DECISION_WRITTEN:
            keys(fields, ("kind", "ask_id", "words", "responder", "answered_at"), "event")
            return DecisionWritten(text(fields["ask_id"], "ask_id"), text(fields["words"], "words"),
                                   obj(fields["responder"], "responder"), real(fields["answered_at"], "answered_at"))
        case Kind.DECLARED:
            keys(fields, ("kind", "round_no", "seat", "intent", "taken", "at"), kind.value)
            return Declared(integer(fields["round_no"], "round_no"), text(fields["seat"], "seat"),
                            text(fields["intent"], "intent"), _taken_of(fields["taken"]), real(fields["at"], "at"))
        case Kind.OPERATOR_ASKED:
            keys(fields, ("kind", "ask_id", "round_no", "at"), "event")
            return OperatorAsked(text(fields["ask_id"], "ask_id"), integer(fields["round_no"], "round_no"),
                                 real(fields["at"], "at"))
        case Kind.OPERATOR_ANSWERED:
            keys(fields, ("kind", "ask_id", "skipped", "responder", "answered_at"), "event")
            return OperatorAnswered(text(fields["ask_id"], "ask_id"), boolean(fields["skipped"], "skipped"),
                                    obj(fields["responder"], "responder"),
                                    real(fields["answered_at"], "answered_at"))
        case Kind.ROUND_CLOSED:
            keys(fields, ("kind", "round_no", "at"), "event")
            return RoundClosed(integer(fields["round_no"], "round_no"), real(fields["at"], "at"))
        case Kind.SEAT_JOINED:
            keys(fields, ("kind", "round_no", "seat", "name", "operator", "abilities", "at"), "event")
            return SeatJoined(integer(fields["round_no"], "round_no"), text(fields["seat"], "seat"),
                              text(fields["name"], "name"), boolean(fields["operator"], "operator"),
                              abilities_of(fields["abilities"], "event.abilities"), real(fields["at"], "at"))
        case Kind.THEN_SET:
            keys(fields, ("kind", "then", "at"), "event")
            return ThenSet(then_of(fields["then"], "then"), real(fields["at"], "at"))
        case Kind.ENDED:
            return Ended(ending_of_json(fields, ("kind", "at"), kind.value), real(fields["at"], "at"))
        case Kind.PICTURES_CHOSEN:
            keys(fields, ("kind",), kind.value)
            return PicturesChosen()
        case Kind.PICTURE_REQUESTED:
            keys(fields, ("kind", "request_id", "round_no", "at"), kind.value)
            return PictureRequested(text(fields["request_id"], "request_id"), integer(fields["round_no"], "round_no"),
                                    real(fields["at"], "at"))
        case Kind.PICTURE_DRAWN:
            keys(fields, ("kind", "request_id", "round_no", "picture", "at"), kind.value)
            return PictureDrawn(text(fields["request_id"], "request_id"), integer(fields["round_no"], "round_no"),
                                logged_picture(fields["picture"]), real(fields["at"], "at"))
        case Kind.PICTURE_REFUSED:
            keys(fields, ("kind", "request_id", "round_no", "reason", "at"), kind.value)
            return PictureRefused(text(fields["request_id"], "request_id"), integer(fields["round_no"], "round_no"),
                                  text(fields["reason"], "reason"), real(fields["at"], "at"))
        case None:
            raise LogError(f"an event has no kind {fields.get('kind')!r}")
        case _:
            assert_never(kind)


# -- one line of the log -------------------------------------------------------

Step = tuple[Event, ...]


def step_to_json(step: Step) -> dict[str, object]:
    """The events of one write, in the order they were written."""
    return {"events": [event_to_json(event) for event in step]}


def step_of_json(value: object) -> Step:
    """The events of one write. A line that is not an object holding an array
    of events is not a line of this log."""
    fields = obj(value, "log line")
    if set(fields) != {"events"}:
        raise LogError("log line fields must be exactly ['events']")
    step = tuple(event_of_json(event) for event in array(fields["events"], "log line.events"))
    if not step:
        raise LogError("a line of the log holds at least one event")
    return step
