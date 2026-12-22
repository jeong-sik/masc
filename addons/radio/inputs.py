"""Strict input validation shared across the unified Radio Lane Add-on."""

from protocol import InvalidInput, object_value


class Refusal(InvalidInput):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


class SpeechUnavailable(Refusal):
    """No engine returned audio. The words, the turn and any approval are still good."""

    def __init__(self, message: str):
        super().__init__("speech_unavailable", message)


class NoAirtime(Refusal):
    """The turn cannot finish in the time its programme has left.

    `recorded` tells a finished recording that is too long from a queue that leaves no room yet.
    A skipped song can still shorten the queue.
    """

    def __init__(self, message: str, *, recorded: bool = True):
        super().__init__("no_airtime", message)
        self.recorded = recorded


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
