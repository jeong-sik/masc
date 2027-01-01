"""Strict input validation shared across the unified Radio Lane Add-on."""

from enum import StrEnum

from protocol import InvalidInput, object_value


class PermanentRefusalCode(StrEnum):
    """Closed set of refusal codes whose condition cannot clear on retake retry."""

    REVIEW_POLICY_CHANGED = "review_policy_changed"
    PREPARED_REPLY_UNWIRED = "prepared_reply_unwired"
    SPEECH_RENDERER_UNAVAILABLE = "speech_renderer_unavailable"
    INVALID_INPUT = "invalid_input"
    INVALID_FIELDS = "invalid_fields"


PERMANENT_RETAKE_REFUSAL_CODES: frozenset[str] = frozenset(PermanentRefusalCode)


class Refusal(InvalidInput):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


class GuestQuestionFields(Refusal):
    """Rules for a guest question without a track. Never echo private copy."""

    def __init__(self, *, report_required: bool):
        report = ("Supply panel_report with publisher, published_on (YYYY-MM-DD), url and fact. "
                  "Omit script_source. Check radio_newsroom leads." if report_required else "Omit panel_report too.")
        super().__init__("refused", "For this question without a song, omit break_note. " + report)
        self.question_fields = {"break_note": "omit", "panel_report": "required" if report_required else "omit"}
        if report_required:
            self.question_fields["script_source"] = "omit"


class PermanentRefusal(Refusal):
    """A refusal whose policy, wiring, or input-invariant condition cannot clear on retry."""

    def __init__(self, code: PermanentRefusalCode, message: str):
        super().__init__(PermanentRefusalCode(code).value, message)


class RetryableRefusal(Refusal):
    """A temporary refusal whose condition can clear without withdrawing an approval."""


class SpeechUnavailable(RetryableRefusal):
    """No engine returned audio. The words, the turn and any approval are still good."""

    def __init__(self, message: str):
        super().__init__("speech_unavailable", message)


class NoAirtime(Refusal):
    """The turn cannot finish in the time its programme has left.

    `too_long` says the finished recording does not fit even with nothing ahead of it.
    Otherwise a skipped song can still make room.
    """

    def __init__(self, message: str, *, too_long: bool = False):
        super().__init__("no_airtime", message)
        self.too_long = too_long


def fields(value, required=(), optional=()):
    value = object_value(value, "fields")
    missing = set(required) - value.keys()
    extra = value.keys() - set(required) - set(optional)
    if missing or extra:
        raise Refusal(
            "invalid_fields",
            f"Required fields: {', '.join(required) or 'none'}. "
            f"Optional: {', '.join(optional) or 'none'}.",
        )
    return value


def require_str(value, name: str, *, max_len: int | None = None) -> str:
    if not isinstance(value, str) or not value.strip() or "\x00" in value:
        raise Refusal("invalid_input", f"{name} must be a non-empty string")
    if max_len is not None and len(value) > max_len:
        raise Refusal("invalid_input", f"{name} exceeds {max_len} characters")
    return value


def require_bool(value, name: str) -> bool:
    if type(value) is not bool:
        raise Refusal("invalid_input", f"{name} must be a boolean")
    return value


def require_int(value, name: str, *, minimum: int | None = None, maximum: int | None = None) -> int:
    if type(value) is not int:
        raise Refusal("invalid_input", f"{name} must be an integer")
    if minimum is not None and value < minimum:
        raise Refusal("invalid_input", f"{name} must be >= {minimum}")
    if maximum is not None and value > maximum:
        raise Refusal("invalid_input", f"{name} must be <= {maximum}")
    return value


def require_enum(value, name: str, allowed) -> str:
    if not isinstance(value, str) or value not in allowed:
        raise Refusal("invalid_input", f"{name} must be one of: {', '.join(sorted(allowed))}")
    return value
