"""Report a channel that has a programme and nothing on the air.

This only observes. Playout never reads it, so it cannot change what airs.
"""

from __future__ import annotations

import logging

LOG = logging.getLogger("radio.air")

# Songs and lines follow each other within seconds. A gap this long is one a
# listener hears, so an operator is told of it once.
QUIET_REPORT_SECONDS = 60.0


class QuietAir:
    def __init__(self) -> None:
        self._since: dict[str, float] = {}
        self._reported: set[str] = set()

    def observe(self, channel: str, now: float, *, on_air: bool) -> None:
        if on_air:
            since = self._since.pop(channel, None)
            if channel in self._reported:
                self._reported.discard(channel)
                LOG.info("On the air again on %s after %.0f s", channel, now - since)
            return
        quiet = now - self._since.setdefault(channel, now)
        if quiet >= QUIET_REPORT_SECONDS and channel not in self._reported:
            self._reported.add(channel)
            LOG.warning("Nothing on the air on %s for %.0f s", channel, quiet)

    def forget(self, channel: str) -> None:
        """A channel with no programme owes the listener nothing."""
        self._since.pop(channel, None)
        self._reported.discard(channel)

    def keep(self, channels: set[str]) -> None:
        """Forget every channel outside `channels`: one that was closed or removed."""
        for channel in self._since.keys() - channels:
            self.forget(channel)

    def clear(self) -> None:
        self._since.clear()
        self._reported.clear()

    @property
    def reported(self) -> int:
        return len(self._reported)
