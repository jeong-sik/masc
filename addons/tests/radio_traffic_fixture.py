"""Supply an offline TOPIS page to the same worker that reads live observations."""

from collections.abc import Callable
from email.utils import formatdate
import json
import subprocess
from unittest.mock import patch

from fed_program import run_fed


def response(**overrides) -> str:
    road = {"val1": "20.2", "val2": "14.2", "trfClsCd1": "2", "trfClsCd2": "3"}
    return json.dumps({"rows": [{**road, **overrides}]})


PAGE = response()


def observation(now: float, body: str = PAGE, date: str | None = None, age: str = "0") -> bytes:
    stamp = formatdate(now, usegmt=True) if date is None else date
    return (json.dumps(["observe", now, body, stamp, age], ensure_ascii=False, allow_nan=False) + "\n").encode()


def traffic_fetch(clock: Callable[[], float], *, body: str | None = PAGE, date: str | None = None,
                  age: str = "0", program: str = "masc-addon-worker"):
    """Only replace the command boundary. The desk still validates the worker's original reply."""
    def fetch(command, source, *, timeout):
        if (command, source, timeout) != ([program, "radio-traffic", "--fetch"], b"", 30):
            raise AssertionError("Unexpected traffic fetch command, input or deadline")
        if body is None:
            return subprocess.CompletedProcess(command, 1, b"", b"")
        return run_fed(["masc-addon-worker", "radio-traffic"], observation(clock(), body, date, age),
                       timeout=timeout)

    return patch("fed_program.run_fed", side_effect=fetch)
