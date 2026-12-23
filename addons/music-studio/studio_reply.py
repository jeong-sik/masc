"""Receipts shared by the Studio operator port and Keeper exports."""
from keeper_access import page_window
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

    def page(self, result):
        """Fit independent cursors in the same confirmation, preserving progress on each."""
        full = confirmed(result)
        if self.fits(full):
            return full

        windows = []

        def minimum(value):
            if not isinstance(value, dict):
                return value
            if value.keys() == {"items", "offset", "next_offset", "total"}:
                items, offset, total = value["items"], value["offset"], value["total"]
                if (isinstance(items, list) and type(offset) is int and type(total) is int
                        and len(items) > 1 and value == page_window(items, offset, total)):
                    window = page_window(items[:1], offset, total)
                    windows.append((window, value))
                    return window
                return value
            return {key: minimum(child) for key, child in value.items()}

        answer = confirmed(minimum(result))
        if not windows or not self.fits(answer):
            return refused("invalid", "The next item does not fit this Lane reply frame")
        for window, original in windows:
            window.update(original)
            if self.fits(answer):
                continue
            # The final null can cost fewer bytes than a numeric cursor.
            # Every shorter prefix has a numeric cursor and grows monotonically.
            items, offset, total = original["items"], original["offset"], original["total"]
            lo, hi = 1, len(items) - 1
            while lo < hi:
                size = (lo + hi + 1) // 2
                window.update(page_window(items[:size], offset, total))
                if self.fits(answer):
                    lo = size
                else:
                    hi = size - 1
            window.update(page_window(items[:lo], offset, total))
        return answer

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
