"""Private media view used by the local listener and the operator surface."""

import sqlite3

from inputs import Refusal, fields, text


class Playbar:
    def __init__(self, radio, request):
        self.radio = radio
        self.request = request

    def read(self, selection):
        fields(selection, (), ("message_id",))
        message_id = text(selection["message_id"], "message_id", 128) if "message_id" in selection else None
        radio = self.radio
        active = radio.active
        matching = active is not None and self.request in (None, active.request_id)
        view = {"protocol": "media_playbar_v1", "active": matching}
        try:
            status = radio.status(self.request)
        except (sqlite3.Error, Refusal):
            # Keep stop reachable even if the private ledger cannot be read.
            return {**view, "phase": "receipt_unavailable",
                    "request_id": active.request_id if matching else self.request}
        view["phase"] = status["phase"]
        if "request_id" not in status:
            return view
        request = status["request_id"]
        view.update({key: status[key] for key in (
            "request_id", "title", "played", "skipped", "segments_total", "segment_index", "pending_control", "error"
        ) if key in status})
        index = status.get("segment_index")
        if matching and index is not None:
            view["current"] = active.segments[index].cue()
            if index + 1 < len(active.segments):
                view["next"] = active.segments[index + 1].cue()
        try:
            view["mail"] = radio.mail.page(request, message_id, live=radio.live(request))
        except sqlite3.Error:
            # A mail read must never stop provider events or hide Stop.
            view["mail_error"] = "mail_unavailable"
        return view

    def message(self, body):
        return self.radio.submit(self.request, body)

    def control(self, body):
        fields(body, ("command",), ("segment_index",))
        status = self.radio.control({"request_id": self.request, **body})
        # Do not echo the episode capability on a control response.
        return {"phase": status["phase"], "pending_control": status.get("pending_control")}
