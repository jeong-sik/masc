"""Receipts shared by the Studio operator port and Keeper exports."""
from protocol import Frame, InvalidInput, brief_failure, encode_output


def confirmed(result):
    return {"status": "confirmed", "result": result}


def refused(code, message, status="failed_before_effect"):
    return {"status": status, "result": {"code": code, "message": message}}


def tool_reply(name, out):
    result = {"content": [], "structuredContent": out, "isError": False}
    if name == "lane_call":
        result["content"] = [{"type": "text", "text": encode_output(out)}]
        if out["status"] != "confirmed":
            known = out["status"] == "failed_before_effect"
            result["isError"] = True
            result["_meta"] = {"io.github.jeong-sik/masc.lane.failure": {
                "class": "runtime_failure" if out["result"]["code"] == "unavailable" else "workflow_rejection",
                "effect": "proven_pre_effect" if known else "effect_outcome_unknown"}}
    return result


class StudioReply:
    """The caller's actual UTF-8 envelope. Reserve before any project write."""

    def __init__(self, name: str, frame: Frame):
        self.name = name
        self.frame = frame
        self.overflow = None

    def fits(self, answer):
        return self.frame.fits(tool_reply(self.name, answer))

    def reserve(self, confirmation=None):
        unknown = tool_reply(self.name, refused("unavailable", "", "outcome_unknown"))
        # The Keeper port conveys the effect through MCP metadata. The
        # operator port requires a structured reply even on failure.
        minimum = brief_failure(unknown) if self.name == "lane_call" else unknown
        if not self.frame.fits(minimum) or (confirmation is not None and not self.fits(confirmation)):
            raise InvalidInput("The Studio write receipt does not fit this reply frame")
        self.overflow = minimum

    def finish(self, answer):
        result = tool_reply(self.name, answer)
        if self.overflow is None or answer["status"] == "failed_before_effect":
            return result
        if self.frame.fits(result):
            return result
        return self.overflow
