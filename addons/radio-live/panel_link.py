"""The station sees only this show's agreed words and returns playout receipts."""

import secrets
from time import monotonic_ns

from exchange import assignment, handle, packet, publish, roster, token
from microphone import spoken
from radio_plan import SLOT, exact, identity, slot

# A lost veto and a failed grant unlink must not authorize a full 15-minute
# answer window. Two renewal opportunities fit inside a panel-only lease.
PANEL_REFRESH = 2
PANEL_LEASE = 3 * PANEL_REFRESH

# One active studio per exchange. At the actual transition, allow two studio
# ticks to confirm this particular answer and microphone, independently of renewals.
START_WINDOW = .5
START_POLL = START_WINDOW / 4
START_REQUEST = "panel-start.json"
START_REPLY = "panel-start-reply.json"


def challenge(offer, call):
    return {"ask": offer["ask"], "ticket": offer["ticket"], "microphone": call["ticket"],
            "nonce": secrets.token_hex(32), "sent": monotonic_ns()}


def timely(request):
    return (isinstance(request, dict) and set(request) == {"ask", "ticket", "microphone", "nonce", "sent"}
            and type(request["sent"]) is int and 0 <= monotonic_ns() - request["sent"] < START_WINDOW * 1e9
            and all(token(request[k]) for k in ("ask", "ticket", "microphone", "nonce")))


def confirmation(request):
    return identity("panel-start-v1", request)


def placed_path(folder, key):
    return folder / ("placed-" + token(key) + ".json")


def panel_path(folder, start):
    if type(start) is not int or slot(start) != start:
        raise ValueError("Invalid panel slot")
    return folder / ("panel-" + str(start) + ".json")


def result_path(folder, key):
    return folder / ("appearance-" + token(key) + ".json")


def placed(folder, item, now):
    """Only a completed introduction may trigger a question about its actual words."""
    publish(placed_path(folder, item["ticket"]),
            {k: item[k] for k in ("ticket", "start", "host", "invitation", "words")} | {"at": now})


def appearance_id(agreement):
    return identity("peer-answer-v1", {k: v for k, v in agreement.items() if k not in ("ticket", "lease")})


def leased(agreement, now):
    # A single atomic exchange packet binds freshness to this exact decision.
    # Keep the immutable answer intact for equality checks during synthesis.
    return dict(agreement, lease={"ticket": agreement["ticket"], "issued": int(now), "mono": monotonic_ns()})


def lease_end(lease, agreement, now):
    if not isinstance(lease, dict) or set(lease) != {"ticket", "issued", "mono"}:
        return None
    issued, stamp = lease["issued"], lease["mono"]
    if (lease["ticket"] != agreement["ticket"] or type(issued) is not int or type(stamp) is not int
            or not agreement["accepted"] <= issued <= now < issued + PANEL_LEASE):
        return None
    # The desk, provider threads and listener run on the same machine. Wall
    # clock rollback must not extend a stale file's authority.
    ticks = monotonic_ns() - stamp
    if not 0 <= ticks < PANEL_LEASE * 1_000_000_000:
        return None
    return min(issued + PANEL_LEASE, now + PANEL_LEASE - ticks / 1_000_000_000)


def needs_renewal(packet_data, agreement, now):
    if not isinstance(packet_data, dict):
        return True
    lease = packet_data.get("lease")
    if packet_data != dict(agreement, lease=lease):
        return True
    end = lease_end(lease, agreement, now)
    return end is None or end - now <= PANEL_LEASE - PANEL_REFRESH


def current_panel(folder, plan, now):
    grant = panel_grant(folder, plan, now)
    return grant[0] if grant else None


def panel_grant(folder, plan, now):
    start = slot(now)
    data = packet(panel_path(folder, start))
    if not isinstance(data, dict) or "lease" not in data:
        return None
    lease = data.pop("lease")
    exact(data, ("ticket", "ask", "source", "start", "host", "guest", "invitation", "question",
                 "words", "consent", "terms", "accepted", "deadline", "format"))
    host = assignment(roster(folder, plan), start)
    if (not host or data["consent"] is not True or token(data["ticket"]) != appearance_id(data)
            or handle(data["host"]) != host["host"] or token(data["invitation"]) != host["invitation"]
            or handle(data["guest"]) == host["host"] or data["format"] != plan.revision
            or data["start"] != start or type(data["accepted"]) is not int or type(data["deadline"]) is not int
            or not start <= data["accepted"] <= now < data["deadline"] <= start + SLOT
            or data["words"] != spoken(data["words"], 320) or data["question"] != spoken(data["question"], 180)):
        return None
    result = result_path(folder, data["ticket"])
    for path in (result, result.with_suffix(".veto")):
        try:
            path.lstat()
        except FileNotFoundError:
            continue
        return None
    token(data["terms"])
    token(data["ask"])
    introduction = packet(placed_path(folder, data["source"]))
    if (not introduction or any(introduction[k] != data[k] for k in ("start", "host", "invitation"))
            or introduction["ticket"] != data["source"] or not start <= introduction["at"] <= data["accepted"] + 1
            or data["question"] not in introduction["words"]):
        return None
    expires = lease_end(lease, data, now)
    if expires is None or expires <= now:
        return None
    return data, min(expires, data["deadline"])
