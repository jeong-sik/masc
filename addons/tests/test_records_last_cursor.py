"""records.last_cursor makes a session's reads only as far back as it needs
(#57291): a long history is not parsed again to find a cursor near its end."""
from __future__ import annotations

from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))  # records.py

import records  # noqa: E402

GRANT = records.Grant("board", "board", ())


def page(after: str | None, next_cursor: str) -> records.Read:
    result = records.Page("0" * 64, next_cursor, False, ())
    return records.Read({"kind": "read_records", "source_id": "board", "after": after, "request_id": "r"},
                        None, (), result, ("d",))


class LastCursorLazy(unittest.TestCase):
    def test_reads_are_made_from_the_last_session_back_and_stop_at_the_answer(self):
        made: list[int] = []

        def session(n: int, moves: bool, reads: list[records.Read]):
            def make() -> list[records.Read]:
                made.append(n)
                return reads
            return (moves, make)

        earlier = [session(0, True, [page(None, "c0")]),
                   session(1, True, [page("c0", "c1")]),
                   session(2, False, [page("c1", "c2")])]
        self.assertEqual(records.last_cursor(GRANT, earlier), "c1")
        self.assertEqual(made, [2, 1])  # session 0 is never made

    def test_a_list_of_reads_still_works(self):
        earlier = [(True, [page(None, "c0")]), (True, [page("c0", "c1")])]
        self.assertEqual(records.last_cursor(GRANT, earlier), "c1")


if __name__ == "__main__":
    unittest.main()
