"""One response, one active live break. Future episodes have no microphone."""

import json
import re
import unicodedata

from exchange import current_call, packet, publish, publishing_committed_change, response_path, token
from radio_plan import canonical, exact, plain

PRIVATE = re.compile(r"(?i)(?:https?://|www\.|@|://|/Users/|/home/|(?:\d[ -]?){8}|[A-Za-z0-9_-]{40})")
PLAY = "play"
TALK = "talk"
CLOSE = "close"
UNAVAILABLE = (ValueError, OSError, KeyError, TypeError, RecursionError)


def spoken(value, limit):
    if isinstance(value, str):
        value = re.sub(r"[\r\n ]+", " ", value).strip()
    if isinstance(value, str) and len(value) > limit:
        raise ValueError(f"Shorten this spoken field from {len(value)} to at most {limit} characters")
    phrase = plain(value, limit)
    if PRIVATE.search(phrase) or any(marker in phrase for marker in ("**", "<", ">", "[", "]")):
        raise ValueError("Use original spoken words without private details, URLs or directions")
    return phrase


def normalized(content):
    if not isinstance(content, dict) or content.get("consent") is not True:
        raise ValueError("Explicit consent is required for this microphone")
    result = dict(content)
    playing = content.get("kind") == PLAY
    result["story"] = spoken(content.get("story"), 370 if playing else 520)
    if playing:
        result["listen_for"] = spoken(content.get("listen_for"), 175)
    return result


def validate_break(call, content):
    """Recheck the form on both sides, including the current candidate set."""
    content = normalized(content)
    kind = content.get("kind")
    if kind not in call["context"]["allow"]:
        raise ValueError("This break cannot use that format")
    if kind == PLAY:
        exact(content, ("kind", "story", "track", "listen_for", "consent"))
        song = next((t for t in call["context"]["songs"] if t["id"] == content["track"]), None)
        if not song:
            raise ValueError("Pick one current candidate, excluding recent plays")
        line, point = content["story"], content["listen_for"]
        if (line.count("{song}") != 1 or any(c in line.replace("{song}", "") + point for c in "{}")
                or len(line.replace("{song}", "").strip()) < 12 or len(point) < 8):
            raise ValueError("Link the conversation to {song} and say what to listen for")
        return {"kind": PLAY, "track": song["id"], "story": line, "listen_for": point, "consent": True}
    if kind not in (TALK, CLOSE):
        raise ValueError("Unknown kind of break")
    exact(content, ("kind", "story", "consent"))
    line = content["story"]
    if "{" in line or "}" in line:
        raise ValueError("A spoken interlude cannot queue a song")
    return {"kind": kind, "story": line, "consent": True}


def presentation(call, value):
    if value["kind"] != PLAY:
        return value["story"], None
    song = next(row for row in call["context"]["songs"] if row["id"] == value["track"])
    credit = f'{song["artist"]}의'
    before, _, after = value["story"].partition("{song}")
    # A DJ may already have said “Bon Iver의 {song}”. Complete only
    # the placeholder, leaving the submitted story and later mentions intact.
    prior, found, tail = before.rstrip().rpartition(credit)
    credited = found and not tail and (
        not prior or prior[-1].isspace() or unicodedata.category(prior[-1]) in ("Ps", "Pi")
        or prior[-1] in ('"', "'") and not prior[-2:-1].isalnum())
    label = " " + song["title"] if credited else f'{credit} {song["title"]}'
    line = before + label + after + " " + value["listen_for"]
    return spoken(line, 370 + 175 + len(label)), song


def as_heard(call, content):
    return presentation(call, validate_break(call, content))


class Microphone:
    def __init__(self, office, *, clock=None):
        self.office = office
        self.db = office.db
        self.folder = office.folder
        self.clock = clock

    def time(self, now):
        return max(now, self.clock()) if self.clock else now

    def closed(self, key):
        return self.db.execute("SELECT 1 FROM microphone_calls WHERE ticket=? AND closed IS NOT NULL",
                               (key,)).fetchone() is not None

    def peek(self, now):
        """Observation never claims a question or changes the call journal."""
        call = current_call(self.folder, self.office.plan, now, self.office.bookings())
        return call if call and not self.closed(call["ticket"]) else None

    def timely(self, call, now):
        if now < call["deadline"]:
            return True
        self.db.execute("UPDATE microphone_calls SET closed=? WHERE ticket=? AND closed IS NULL",
                        (now, call["ticket"]))
        return False

    def observe(self, now):
        """Inside the office write transaction, retire an expired or replaced call permanently."""
        raw = packet(self.folder / "microphone.json")
        if raw is None:
            self.db.execute("UPDATE microphone_calls SET closed=? WHERE closed IS NULL", (now,))
            return None
        if not isinstance(raw, dict) or type(raw.get("deadline")) is not int:
            raise ValueError("Invalid microphone request")
        # Even the very first observation can be at or after the deadline.
        # Verify the signed request at its last admissible second, then apply real time.
        call = current_call(self.folder, self.office.plan, min(now, raw["deadline"] - 1), self.office.bookings())
        if not call or call["ticket"] != raw.get("ticket"):
            return None
        key = call["ticket"]
        self.db.execute("INSERT OR IGNORE INTO microphone_calls(ticket,deadline) VALUES(?,?)",
                        (key, call["deadline"]))
        self.db.execute("UPDATE microphone_calls SET closed=? WHERE closed IS NULL AND ticket<>?", (now, key))
        return None if self.closed(key) or not self.timely(call, self.time(now)) else call

    def active(self, now):
        with self.office.writing():
            return self.observe(self.time(now))

    def answered(self, ticket):
        return self.db.execute("SELECT * FROM answers WHERE ticket=?", (ticket,)).fetchone()

    def panel_intro(self, key):
        return self.db.execute("SELECT 1 FROM panel_introductions WHERE ticket=?", (key,)).fetchone() is not None

    def desk(self, actor, now, *, panel_offer=None):
        if actor not in self.office.guests:
            raise ValueError("This Keeper has no microphone")
        assignments = self.office.pending(actor)
        tickets = dict.fromkeys(row["invitation"] for row in self.office.bookings().values() if row["host"] == actor)
        result = {"invitations": assignments, "bookings": [self.office.receipt(key) for key in tickets],
                  "microphone": None, "motto": self.office.plan.motto}
        if assignments:
            result["programmes"] = self.office.grid(now)["rows"]
            result["invitation_terms"] = (
                "매일 한국 시각 두 시간씩 돌아오는 진행 섭외입니다. 수락한 시간에만 실제 방송 중에 새로 말합니다. "
                "별도의 공개 동의가 있는 멘트만 인터넷에서 AI 목소리로 재생됩니다. "
                "대본, 녹음, 선곡 순서를 미리 만들지 않습니다. 수락하거나 거절할 수 있으며 수락 뒤 철회할 수 있습니다.")
        try:
            with self.office.writing():
                call = self.observe(self.time(now))
                if not call or call["host"] != actor or self.answered(call["ticket"]):
                    return result
                start, key = call["start"], call["ticket"]
                # A null first question is as final as a non-empty one.
                self.db.execute("""UPDATE microphone_calls SET presented=?,focus=?
                                   WHERE ticket=? AND presented IS NULL""", (now, self.office.focus(start), key))
                focus, = self.db.execute("SELECT focus FROM microphone_calls WHERE ticket=?", (key,)).fetchone()
                result["microphone"] = {
                    "ticket": key, "mode": call["mode"], "seconds_left": call["deadline"] - now,
                    "programme": self.office.plan.brief(start), "focus": focus, "context": call["context"]}
                allowed = call["context"]["allow"]
                if panel_offer and call["mode"] == "live" and PLAY in allowed:
                    offer = panel_offer(start, now)
                    if offer:
                        result["microphone"]["panel_offer"] = offer
                        if TALK in allowed:
                            # The guest receives the question only when the song starts.
                            # Preserve that requirement if the offer later expires.
                            self.db.execute("INSERT OR IGNORE INTO panel_introductions VALUES(?)", (key,))
                if TALK in allowed and self.panel_intro(key):
                    result["microphone"]["context"] = dict(call["context"], allow=[PLAY])
        except UNAVAILABLE:
            result["microphone_status"] = "unavailable"
        return result

    def answer(self, actor, ticket, content, now, *, propose=None):
        key = token(ticket)
        if actor not in self.office.guests:
            raise ValueError("This Keeper has no microphone")
        saved = self.answered(key)
        if not saved:
            call = self.active(now)
            if not call or actor != call["host"] or key != call["ticket"]:
                raise ValueError("Microphone closed or assigned to another presenter")
            form = validate_break(call, content)
            presentation(call, form)
            with self.office.writing():
                current = self.observe(self.time(now))
                if current and current["ticket"] == key:
                    submitted = self.time(now)
                    if self.timely(current, submitted):
                        if form["kind"] == TALK and self.panel_intro(key):
                            raise ValueError("A panel invitation needs a play introduction and a song")
                        self.db.execute("INSERT OR IGNORE INTO answers VALUES(?,?,?,?,?,?,?,?)",
                                        (key, actor, call["start"], call["mode"], call["issued"], call["deadline"],
                                         submitted, canonical(form).decode()))
                        if propose is not None:
                            propose(submitted)
            saved = self.answered(key)
        if not saved or actor != saved["host"]:
            raise ValueError("Microphone closed or assigned to another presenter")
        if canonical(normalized(content)) != canonical(json.loads(saved["content"])):
            raise ValueError("Different answer on a closed microphone")
        with publishing_committed_change():
            state = "submitted" if self.forward(saved, now) else "recorded"
        return {"ticket": key, "state": state, "submitted": saved["submitted"]}

    def forward(self, row, now):
        body = dict(row)
        body["content"] = json.loads(body["content"])
        path = response_path(self.folder, row["ticket"])
        try:
            matching = canonical(packet(path)) == canonical(body)
        except UNAVAILABLE:
            matching = False
        with self.office.writing():
            try:
                call = self.observe(self.time(now))
                if not call or call["ticket"] != row["ticket"]:
                    return False
                as_heard(call, body["content"])
            except UNAVAILABLE:
                return False
            now = self.time(now)
            if now < row["submitted"] or not self.timely(call, now):
                return False
            if not matching:
                publish(path, body)
            return True

    def pages(self, now):
        """One live request. The unbooked FM staff never get automatic pages."""
        self.office.export()
        db = self.db
        call = None
        try:
            call = self.active(now)
            if call:
                reply = self.answered(call["ticket"])
                if reply:
                    self.forward(reply, now)
                else:
                    with db:
                        self.office.notify(call["host"], call["ticket"], "microphone", now)
        except UNAVAILABLE:
            # Invitation delivery is independent of the microphone exchange.
            call = None
        rows = db.execute("""SELECT * FROM notifications WHERE receipt IS NULL AND (tried IS NULL OR tried<=?)
                             ORDER BY issued DESC""", (now - 12,))
        for row in rows:
            if row["kind"] in ("peer", "peer_reminder") or row["kind"].startswith("agreement_"):
                continue
            if row["kind"] == "microphone":
                if not call or call["ticket"] != row["ticket"] or self.answered(row["ticket"]):
                    continue
            elif not any(x["ticket"] == row["ticket"] for x in self.office.pending(row["host"])):
                continue
            yield dict(row)
