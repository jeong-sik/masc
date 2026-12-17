"""The facts of one table, each one line of the log under the state directory.

A restarted worker reads the same log and so lists the same request with the
same body. A line the decoder does not know is an error, never a default."""
from __future__ import annotations

from dataclasses import dataclass
from typing import assert_never

from records import LogError
from rules import Ability, Abilities, Character, Check, Effect
from themes import THEMES
from strict import abilities_of, ability_of, array, boolean, integer, keys, obj, real, text


@dataclass(frozen=True, slots=True)
class CampaignOpened:
    campaign_id: str
    premise: str
    language: str
    seed: int
    characters: tuple[Character, ...]
    at: float


@dataclass(frozen=True, slots=True)
class NarrationRequested:
    """The worker asked the host for the scene that resolves `round_no`."""

    request_id: str
    round_no: int
    at: float


@dataclass(frozen=True, slots=True)
class SceneNarrated:
    """The scene numbered `round_no`, as the model wrote it. Its effects pay
    for the declarations of the round before it."""

    round_no: int
    narration: str
    situation: str
    dc: int
    prompt: str
    effects: tuple[Effect, ...]
    ended: bool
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
class Declared:
    """What one seat set out to do. A seat that held back has no roll."""

    round_no: int
    seat: str
    intent: str
    ability: Ability | None
    roll: Check | None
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
class ThemeChosen:
    """The look the campaign is played under. A log written before themes
    names none, and reads as the classic look."""
    theme: str
    at: float


@dataclass(frozen=True, slots=True)
class Ended:
    reason: str
    at: float


Event = (CampaignOpened | NarrationRequested | SceneNarrated | NarrationRefused | DecisionAsked
         | DecisionAnswered | Declared | OperatorAsked | OperatorAnswered | RoundClosed | SeatJoined
         | ThemeChosen | Ended)


def check_to_json(roll: Check | None) -> dict[str, object] | None:
    if roll is None:
        return None
    return {"die": roll.die, "modifier": roll.modifier, "dc": roll.dc}


def _check_of(value: object) -> Check | None:
    if value is None:
        return None
    fields = obj(value, "roll")
    keys(fields, ("die", "modifier", "dc"), "roll")
    return Check(die=integer(fields["die"], "roll.die"), modifier=integer(fields["modifier"], "roll.modifier"),
                 dc=integer(fields["dc"], "roll.dc"))


def effect_to_json(effect: Effect) -> dict[str, object]:
    return {"seat": effect.seat, "hp_delta": effect.hp_delta, "item": effect.item}


NO_LOSS = 0


def effect_of_json(value: object) -> Effect:
    """An effect names its seat and what the scene did to it: hit points lost,
    an item gained, both or neither, as schemas/narrate.json has it. A seat
    that lost none names no `hp_delta`, and a seat that gained none names no
    `item`: on a production table the model wrote an effect that way, and a
    schema that demanded the number refused the whole scene. The log writes
    all three fields, with a null `item` for none."""
    fields = obj(value, "effect")
    shape = set(fields)
    if shape == {"seat", "hp_delta", "item"}:
        item = fields["item"]
        if item is not None and not isinstance(item, str):
            raise LogError("effect.item must be a string or null")
        lost = integer(fields["hp_delta"], "effect.hp_delta")
    elif shape == {"seat", "hp_delta"}:
        item, lost = None, integer(fields["hp_delta"], "effect.hp_delta")
    elif shape == {"seat", "item"}:
        item, lost = text(fields["item"], "effect.item"), NO_LOSS
    elif shape == {"seat"}:
        item, lost = None, NO_LOSS
    else:
        raise LogError("effect fields must be exactly ['seat'], ['hp_delta', 'seat'], ['item', 'seat'] or "
                       "['hp_delta', 'item', 'seat']")
    return Effect(seat=text(fields["seat"], "effect.seat"), hp_delta=lost, item=item)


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
            return {"kind": "campaign_opened", "campaign_id": event.campaign_id, "premise": event.premise,
                    "language": event.language, "seed": event.seed, "at": event.at,
                    "characters": [character_to_json(member) for member in event.characters]}
        case NarrationRequested():
            return {"kind": "narration_requested", "request_id": event.request_id, "round_no": event.round_no,
                    "at": event.at}
        case SceneNarrated():
            return {"kind": "scene_narrated", "round_no": event.round_no, "narration": event.narration,
                    "situation": event.situation, "dc": event.dc, "prompt": event.prompt,
                    "effects": [effect_to_json(effect) for effect in event.effects], "ended": event.ended,
                    "at": event.at}
        case NarrationRefused():
            return {"kind": "narration_refused", "request_id": event.request_id, "round_no": event.round_no,
                    "reason": event.reason, "at": event.at}
        case DecisionAsked():
            return {"kind": "decision_asked", "ask_id": event.ask_id, "request_id": event.request_id, "at": event.at}
        case DecisionAnswered():
            return {"kind": "decision_answered", "ask_id": event.ask_id, "retry": event.retry,
                    "responder": event.responder, "answered_at": event.answered_at}
        case Declared():
            return {"kind": "declared", "round_no": event.round_no, "seat": event.seat, "intent": event.intent,
                    "ability": None if event.ability is None else event.ability.value,
                    "roll": check_to_json(event.roll), "at": event.at}
        case OperatorAsked():
            return {"kind": "operator_asked", "ask_id": event.ask_id, "round_no": event.round_no, "at": event.at}
        case OperatorAnswered():
            return {"kind": "operator_answered", "ask_id": event.ask_id, "skipped": event.skipped,
                    "responder": event.responder, "answered_at": event.answered_at}
        case RoundClosed():
            return {"kind": "round_closed", "round_no": event.round_no, "at": event.at}
        case SeatJoined():
            return {"kind": "seat_joined", "round_no": event.round_no, "seat": event.seat, "name": event.name,
                    "operator": event.operator, "abilities": event.abilities.to_json(), "at": event.at}
        case ThemeChosen():
            return {"kind": "theme_chosen", "theme": event.theme, "at": event.at}
        case Ended():
            return {"kind": "ended", "reason": event.reason, "at": event.at}
        case _:
            assert_never(event)


def event_of_json(value: object) -> Event:
    fields = obj(value, "event")
    match fields.get("kind"):
        case "campaign_opened":
            keys(fields, ("kind", "campaign_id", "premise", "language", "seed", "characters", "at"), "event")
            return CampaignOpened(text(fields["campaign_id"], "campaign_id"), text(fields["premise"], "premise"),
                                  text(fields["language"], "language"), integer(fields["seed"], "seed"),
                                  tuple(_character_of(member) for member in array(fields["characters"], "characters")),
                                  real(fields["at"], "at"))
        case "narration_requested":
            keys(fields, ("kind", "request_id", "round_no", "at"), "event")
            return NarrationRequested(text(fields["request_id"], "request_id"),
                                      integer(fields["round_no"], "round_no"), real(fields["at"], "at"))
        case "scene_narrated":
            keys(fields, ("kind", "round_no", "narration", "situation", "dc", "prompt", "effects", "ended", "at"),
                  "event")
            return SceneNarrated(integer(fields["round_no"], "round_no"), text(fields["narration"], "narration"),
                                 text(fields["situation"], "situation"), integer(fields["dc"], "dc"),
                                 text(fields["prompt"], "prompt"),
                                 tuple(effect_of_json(effect) for effect in array(fields["effects"], "effects")),
                                 boolean(fields["ended"], "ended"), real(fields["at"], "at"))
        case "narration_refused":
            keys(fields, ("kind", "request_id", "round_no", "reason", "at"), "event")
            return NarrationRefused(text(fields["request_id"], "request_id"),
                                    integer(fields["round_no"], "round_no"), text(fields["reason"], "reason"),
                                    real(fields["at"], "at"))
        case "decision_asked":
            keys(fields, ("kind", "ask_id", "request_id", "at"), "event")
            return DecisionAsked(text(fields["ask_id"], "ask_id"), text(fields["request_id"], "request_id"),
                                 real(fields["at"], "at"))
        case "decision_answered":
            keys(fields, ("kind", "ask_id", "retry", "responder", "answered_at"), "event")
            return DecisionAnswered(text(fields["ask_id"], "ask_id"), boolean(fields["retry"], "retry"),
                                    obj(fields["responder"], "responder"), real(fields["answered_at"], "answered_at"))
        case "declared":
            keys(fields, ("kind", "round_no", "seat", "intent", "ability", "roll", "at"), "event")
            ability = None if fields["ability"] is None else ability_of(fields["ability"])
            return Declared(integer(fields["round_no"], "round_no"), text(fields["seat"], "seat"),
                            text(fields["intent"], "intent"), ability, _check_of(fields["roll"]),
                            real(fields["at"], "at"))
        case "operator_asked":
            keys(fields, ("kind", "ask_id", "round_no", "at"), "event")
            return OperatorAsked(text(fields["ask_id"], "ask_id"), integer(fields["round_no"], "round_no"),
                                 real(fields["at"], "at"))
        case "operator_answered":
            keys(fields, ("kind", "ask_id", "skipped", "responder", "answered_at"), "event")
            return OperatorAnswered(text(fields["ask_id"], "ask_id"), boolean(fields["skipped"], "skipped"),
                                    obj(fields["responder"], "responder"),
                                    real(fields["answered_at"], "answered_at"))
        case "round_closed":
            keys(fields, ("kind", "round_no", "at"), "event")
            return RoundClosed(integer(fields["round_no"], "round_no"), real(fields["at"], "at"))
        case "seat_joined":
            keys(fields, ("kind", "round_no", "seat", "name", "operator", "abilities", "at"), "event")
            return SeatJoined(integer(fields["round_no"], "round_no"), text(fields["seat"], "seat"),
                              text(fields["name"], "name"), boolean(fields["operator"], "operator"),
                              abilities_of(fields["abilities"], "event.abilities"), real(fields["at"], "at"))
        case "theme_chosen":
            keys(fields, ("kind", "theme", "at"), "event")
            theme = text(fields["theme"], "theme")
            if theme not in THEMES:
                raise LogError(f"theme must be one of {', '.join(THEMES)}")
            return ThemeChosen(theme, real(fields["at"], "at"))
        case "ended":
            keys(fields, ("kind", "reason", "at"), "event")
            return Ended(text(fields["reason"], "reason"), real(fields["at"], "at"))
        case other:
            raise LogError(f"an event has no kind {other!r}")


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
