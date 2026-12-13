"""The station sees only this show's agreed words and returns playout receipts."""

from exchange import assignment, handle, packet, publish, roster, token
from microphone import spoken
from radio_plan import SLOT, exact, identity, slot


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
    return identity("peer-answer-v1", {k: v for k, v in agreement.items() if k != "ticket"})


def current_panel(folder, plan, now):
    start = slot(now)
    data = packet(panel_path(folder, start))
    if data is None:
        return None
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
    return data
