"""The rundown is written by the actual speakers, in reply order."""

from dataclasses import asdict
from enum import StrEnum
from urllib.parse import urlsplit

from inputs import Refusal, fields, text
from lineup import ROUNDS, names
from protocol import InvalidInput


class Step(StrEnum):
    SCHEDULE = "schedule"
    GRID = "grid"
    TOPIC = "topic"
    BOOK = "book"
    SCRIPT = "script"
    OPEN = "open"
    POSITION_A = "position_a"
    POSITION_B = "position_b"
    CHALLENGE = "challenge"
    REPLY_A = "reply_a"
    REPLY_B = "reply_b"
    CLOSE = "close"
    REVIEW = "review"


# Roles discover only the tools that belong to their stage. Both panels
# use the same forms, with independent turns and identities.
FORM = {
    Step.SCHEDULE: "station_schedule",
    Step.GRID: "station_assign_dj",
    Step.TOPIC: "station_topic",
    Step.BOOK: "station_book",
    Step.SCRIPT: "station_script",
    Step.OPEN: "station_open",
    Step.POSITION_A: "station_position",
    Step.POSITION_B: "station_position",
    Step.CHALLENGE: "station_challenge",
    Step.REPLY_A: "station_reply",
    Step.REPLY_B: "station_reply",
    Step.CLOSE: "station_close",
    Step.REVIEW: "station_approve",
}
OPTIONAL = {Step.GRID: ("absent_dj",), Step.BOOK: ("change_reason",)}

# One item per half-hour. Field names are also the submission contract
# returned to the currently assigned Keeper by station_desk.
SPOKEN = {
    Step.SCRIPT: "questions",
    Step.OPEN: "openings",
    Step.POSITION_A: "positions",
    Step.POSITION_B: "positions",
    Step.CHALLENGE: "challenges",
    Step.REPLY_A: "replies",
    Step.REPLY_B: "replies",
    Step.CLOSE: "recaps",
}
REQUEST = {
    Step.SCHEDULE: {"commission": "programme의 audience, topic, stance를 읽고 청취자의 오늘을 떠올리며 구체적인 편성 목적을 한 문장으로 직접 작성"},
    Step.GRID: {"dj": "brief.dj의 이름을 복사. 결원이 확인된 경우에만 대체 DJ 이름과 함께 absent_dj에 원래 DJ 이름을 추가",
                "reason": "배정 또는 결원 근거"},
    Step.TOPIC: {"topic": "이번 방송에서 서로 다른 입장으로 토론할 구체적인 질문",
                 "sources": "확인한 근거의 HTTP(S) 주소 배열. 가상 쟁점이면 빈 배열"},
    Step.BOOK: {"guests": "brief.panel의 두 이름을 배열로 복사. 변경이 필요할 때만 명단을 바꾸고 change_reason 추가",
                "reason": "두 입장을 섭외한 이유"},
    Step.SCRIPT: {"questions": "쟁점, 사례, 반례, 해법 순서로 네 코너의 질문"},
    Step.OPEN: {"openings": "네 코너의 도입 멘트. 질문을 직접 읽고 두 패널을 소개",
                "tracks": "선호 장르에서 고른 로컬 곡 ID 배열. 순서대로 순환"},
    Step.POSITION_A: {"positions": "각 질문에 대한 첫 패널의 네 발언. 근거와 사례를 포함"},
    Step.POSITION_B: {"positions": "첫 패널의 주장에 동의하거나 반박하는 둘째 패널의 네 발언"},
    Step.CHALLENGE: {"challenges": "양쪽의 구체적 차이를 짚고 반례를 묻는 네 진행 멘트"},
    Step.REPLY_A: {"replies": "상대 의견과 진행자의 반문에 대한 첫 패널의 네 재반론"},
    Step.REPLY_B: {"replies": "첫 패널의 재반론까지 고려한 둘째 패널의 네 답변"},
    Step.CLOSE: {"recaps": "각 코너를 닫는 네 멘트. 마지막은 방송 종료 인사 포함",
                 "agreement": "실제 합의점 또는 합의 없음", "disagreement": "남은 이견",
                 "follow_up": "후속 방송에서 확인할 일"},
    Step.REVIEW: {"decision": "approve", "note": "출처, 반론 기회, 방송 적합성을 직접 확인한 내용"},
}


def owner(lineup, step, draft):
    match step:
        case Step.SCHEDULE:
            return lineup.desks["scheduler"]
        case Step.GRID:
            return lineup.desks["programmer"]
        case Step.TOPIC:
            return lineup.desks["editor"]
        case Step.BOOK:
            return lineup.desks["booker"]
        case Step.SCRIPT:
            return lineup.desks["writer"]
        case Step.OPEN | Step.CHALLENGE | Step.CLOSE:
            return draft[Step.GRID]["dj"]
        case Step.POSITION_A | Step.REPLY_A:
            return draft[Step.BOOK]["guests"][0]
        case Step.POSITION_B | Step.REPLY_B:
            return draft[Step.BOOK]["guests"][1]
        case Step.REVIEW:
            return lineup.desks["director"]
    raise InvalidInput("Unknown desk")


def current(draft):
    return next((step for step in Step if step not in draft), None)


def voices(lineup, brief, draft):
    host = draft.get(Step.GRID, brief)["dj"]
    panel = draft[Step.BOOK]["guests"] if Step.BOOK in draft else brief["panel"]
    people = {p.name: p for p in (*lineup.hosts, *lineup.guests)}
    return [asdict(people[name]) for name in (host, *panel)]


def validate(lineup, brief, step, draft, data, library):
    fields(data, REQUEST[step].keys(), OPTIONAL.get(step, ()))
    for key, value in data.items():
        if key == SPOKEN.get(step):
            if not isinstance(value, list) or len(value) != ROUNDS:
                raise InvalidInput(f"Supply one {key} entry for each of {ROUNDS} rounds")
            for line in value:
                text(line, key)
        elif key == "sources":
            if not isinstance(value, list):
                raise InvalidInput("Use a list of source links")
            for source in value:
                try:
                    link = urlsplit(text(source, key))
                    valid = link.scheme in ("https", "http") and link.hostname and link.username is None
                except ValueError:
                    valid = False
                if not valid:
                    raise InvalidInput("Use an HTTP(S) source URL without credentials")
        elif key in ("guests", "tracks"):
            names(value, key)
        else:
            text(value, key)

    if step == Step.GRID:
        if data["dj"] not in {p.name for p in lineup.hosts}:
            raise Refusal("unknown_dj", "Choose a DJ in the rotation")
        if data["dj"] == brief["dj"]:
            if "absent_dj" in data:
                raise InvalidInput("The scheduled DJ cannot be both confirmed and absent")
        elif data.get("absent_dj") != brief["dj"]:
            raise Refusal("rotation_required", "Give the absent scheduled DJ in absent_dj and explain why in reason")
    if step == Step.BOOK:
        roster = {p.name: p.perspective for p in lineup.guests}
        if (len(data["guests"]) != 2 or not set(data["guests"]) <= roster.keys()
                or len({roster[k] for k in data["guests"]}) != 2):
            raise Refusal("invalid_panel", "Book two different panel perspectives from the roster")
        if data["guests"] != brief["panel"] and "change_reason" not in data:
            raise Refusal("panel_change", "Explain the change from the scheduled panel in change_reason")
    if step == Step.OPEN:
        by_id = {track["track_id"]: track for track in library}
        genres = next(p.genres for p in lineup.hosts if p.name == draft[Step.GRID]["dj"])
        for track in data["tracks"]:
            if track not in by_id or by_id[track]["genre"] not in genres:
                raise Refusal("unavailable_music", "Choose local tracks matching this DJ's genres")
    if step == Step.REVIEW and data["decision"] != "approve":
        raise Refusal("review_required", "Approve the programme or send it back using station_return")


def script(lineup, draft):
    """Emit signed-off speech in playout order. Editorial notes never go on air."""
    if current(draft) is not None:
        raise Refusal("not_approved", "The director has not signed off")
    for index in range(ROUNDS):
        yield [(step, owner(lineup, step, draft), draft[step][field][index])
               for step, field in SPOKEN.items() if step != Step.SCRIPT]
