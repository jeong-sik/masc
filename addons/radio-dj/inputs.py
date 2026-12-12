"""Validation shared by the player and its listener inbox."""

from protocol import InvalidInput, object_value


class Refusal(InvalidInput):
    def __init__(self, code: str, message: str):
        super().__init__(message)
        self.code = code


def fields(value, required, optional=()):
    value = object_value(value, "fields")
    if not set(required) <= value.keys() or value.keys() - set(required) - set(optional):
        raise InvalidInput(f"Required fields: {', '.join(required)}. Optional: {', '.join(optional)}.")
    return value


def text(value, name, limit=None):
    if not isinstance(value, str) or not value.strip() or "\x00" in value:
        raise InvalidInput(f"{name} must contain text")
    if limit is not None and len(value.encode("utf-8")) > limit:
        raise InvalidInput(f"{name} exceeds {limit} UTF-8 bytes")
    return value
