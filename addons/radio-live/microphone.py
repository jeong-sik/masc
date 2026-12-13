"""One response, one active live break. Future episodes have no microphone."""

import json
import re

from exchange import current_call, publish, response_path, token
from radio_plan import canonical, exact, plain

PRIVATE = re.compile(r"(?i)(?:https?://|www\.|@|://|/Users/|/home/|(?:\d[ -]?){8}|[A-Za-z0-9_-]{40})")
PLAY = "play"
TALK = "talk"
CLOSE = "close"


def spoken(value, limit):
    phrase = plain(value, limit)
    if PRIVATE.search(phrase) or any(marker in phrase for marker in ("**", "<", ">", "[", "]")):
        raise ValueError("Use original spoken words without private details, URLs or directions")
    return phrase


def validate_break(call, content):
    """Recheck the form on both sides, including the current candidate set."""
    if not isinstance(content, dict) or content.get("consent") is not True:
        raise ValueError("Explicit consent is required for this microphone")
    kind = content.get("kind")
    if kind not in call["context"]["allow"]:
        raise ValueError("This break cannot use that format")
    if kind == PLAY:
        exact(content, ("kind", "story", "track", "listen_for", "consent"))
        song = next((t for t in call["context"]["songs"] if t["id"] == content["track"]), None)
        if not song:
            raise ValueError("Pick one current candidate, excluding recent plays")
        line = spoken(content["story"], 370)
        point = spoken(content["listen_for"], 175)
        if (line.count("{song}") != 1 or any(c in line.replace("{song}", "") + point for c in "{}")
                or len(line.replace("{song}", "").strip()) < 12 or len(point) < 8):
            raise ValueError("Link the conversation to {song} and say what to listen for")
        return {"kind": PLAY, "track": song["id"], "story": line, "listen_for": point, "consent": True}
    if kind not in (TALK, CLOSE):
        raise ValueError("Unknown kind of break")
    exact(content, ("kind", "story", "consent"))
    line = spoken(content["story"], 520)
    if "{" in line or "}" in line:
        raise ValueError("A spoken interlude cannot queue a song")
    return {"kind": kind, "story": line, "consent": True}


def as_heard(call, content):
    value = validate_break(call, content)
    if value["kind"] != PLAY:
        return value["story"], None
    song = next(row for row in call["context"]["songs"] if row["id"] == value["track"])
    label = f'{song["artist"]}의 {song["title"]}'
    return value["story"].replace("{song}", label) + " " + value["listen_for"], song


class Microphone:
    def __init__(self, office):
        self.office = office
        self.db = office.db
        self.folder = office.folder

    def active(self, now):
        return current_call(self.folder, self.office.plan, now, self.office.bookings())

    def answered(self, ticket):
        return self.db.execute("SELECT * FROM answers WHERE ticket=?", (ticket,)).fetchone()

    def desk(self, actor, now):
        if actor not in self.office.guests:
            raise ValueError("This Keeper has no microphone")
        assignments = self.office.pending(actor)
        result = {"invitations": assignments, "microphone": None, "motto": self.office.plan.motto}
        if assignments:
            result["programmes"] = self.office.grid(now)["rows"]
            result["invitation_terms"] = (
                "매일 한국 시각 두 시간씩 돌아오는 진행 섭외입니다. 수락한 시간에만 실제 방송 중에 새로 말합니다. "
                "별도의 공개 동의가 있는 멘트만 인터넷에서 AI 목소리로 재생됩니다. "
                "대본, 녹음, 선곡 순서를 미리 만들지 않습니다. 수락하거나 거절할 수 있으며 수락 뒤 철회할 수 있습니다.")
        call = self.active(now)
        if call and call["host"] == actor and not self.answered(call["ticket"]):
            start = call["start"]
            result["microphone"] = {
                "ticket": call["ticket"], "mode": call["mode"], "seconds_left": call["deadline"] - now,
                "programme": self.office.plan.brief(start), "focus": self.office.focus(start),
                "context": call["context"]}
        return result

    def answer(self, actor, ticket, content, now):
        key = token(ticket)
        saved = self.answered(key)
        if saved:
            if actor != saved["host"] or canonical(content) != canonical(json.loads(saved["content"])):
                raise ValueError("Different answer on a closed microphone")
            status = "recorded"
            if now < saved["deadline"]:
                call = self.active(now)
                if call and call["ticket"] == key:
                    self.forward(saved)
                    status = "submitted"
            return {"ticket": key, "state": status, "submitted": saved["submitted"]}
        call = self.active(now)
        if not call or actor != call["host"] or key != call["ticket"]:
            raise ValueError("Microphone closed or assigned to another presenter")
        form = validate_break(call, content)
        with self.db:
            self.db.execute("INSERT INTO answers VALUES(?,?,?,?,?,?,?,?)",
                            (key, actor, call["start"], call["mode"], call["issued"], call["deadline"],
                             now, canonical(form).decode()))
        self.forward(self.answered(key))
        return {"ticket": key, "state": "submitted", "submitted": now}

    def forward(self, row):
        body = dict(row)
        body["content"] = json.loads(body["content"])
        publish(response_path(self.folder, row["ticket"]), body)

    def pages(self, now):
        """One live request. The unbooked FM staff never get automatic pages."""
        self.office.export()
        call = self.active(now)
        db = self.db
        if call:
            reply = self.answered(call["ticket"])
            if reply:
                if not response_path(self.folder, call["ticket"]).is_file():
                    self.forward(reply)
            else:
                with db:
                    self.office.notify(call["host"], call["ticket"], "microphone", now)
        rows = db.execute("""SELECT * FROM notifications WHERE receipt IS NULL AND (tried IS NULL OR tried<=?)
                             ORDER BY issued DESC""", (now - 12,))
        for row in rows:
            if row["kind"] == "microphone":
                if not call or call["ticket"] != row["ticket"] or self.answered(row["ticket"]):
                    continue
            elif not any(x["ticket"] == row["ticket"] for x in self.office.pending(row["host"])):
                continue
            yield dict(row)
