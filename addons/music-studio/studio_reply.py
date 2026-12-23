"""Receipts shared by the Studio operator port and Keeper exports."""
from studio_pages import page_window, project_pages
from protocol import Frame, InvalidInput, brief_failure, encode_output, wire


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


def widest_keeper_window(items, offset, total):
    """Select the largest one-row response, including its actual cursors.

    The enclosing record and RPC ID have constant byte cost. Each window
    contributes its own JSON and the escaped text copy. Maximizing these
    independently covers mixed note, event, timing and bar offsets.
    """
    def size(window):
        return len(wire(tool_reply("lane_call", confirmed(window))))

    largest = page_window([], total, total)
    budget = size(largest)
    for index, item in enumerate(items, offset):
        one = page_window([item], index, total)
        cost = size(one)
        if cost > budget:
            largest, budget = one, cost
    return largest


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
            items, offset, total = value["items"], value["offset"], value["total"]
            if (isinstance(items, list) and type(offset) is int and type(total) is int
                    and len(items) > 1 and value == page_window(items, offset, total)):
                window = page_window(items[:1], offset, total)
                windows.append((window, value))
                return window
            return value

        answer = confirmed(project_pages(result, minimum))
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
        # Observations carry rows and coverage, never a write disposition.
        if self.name == "lane_observe":
            return result
        if answer["status"] == "failed_before_effect" or self.frame.fits(result):
            return result
        if answer["status"] == "confirmed":
            fitted = self.page(answer["result"])
            if fitted["status"] == "confirmed" or self.overflow is None:
                return tool_reply(self.name, fitted)
        return self.overflow if self.overflow is not None else result
