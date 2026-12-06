"""records.last_cursor makes a session's reads only as far back as it needs
(#57291): a long history is not parsed again to find a cursor near its end."""
from __future__ import annotations

from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest import mock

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


class FakeBlobs:
    def __init__(self, entries: dict[str, dict]):
        self.entries = entries
        self.read_digests: list[str] = []

    def read(self, digest: str) -> dict:
        self.read_digests.append(digest)
        return self.entries[digest]

    def peek_request(self, digest: str, limit: int = 8192) -> dict | None:
        return self.entries[digest]["request"]


class OnlyRecordPagesAreParsed(unittest.TestCase):
    """Finding the start cursor parses a session's record pages, never its
    file reads or the pieces of them (#57291 follow-up)."""

    def setUp(self):
        self.entries = {
            "a": {"request": {"kind": "read_file", "request_id": "f1", "source_id": "repo"}, "result": {}},
            "b": {"request": {"kind": "read_result", "request_id": "p1", "original_request_id": "f1",
                              "source_id": "repo"}, "result": {}},
            "c": {"request": {"kind": "read_records", "request_id": "r1", "source_id": "board",
                              "after": None}, "result": {}},
            "d": {"request": {"kind": "read_file", "request_id": "f2", "source_id": "repo"}, "result": {}},
        }
        self.parsed: list[str] = []

        def parse(request, result, grants):
            self.parsed.append(request["request_id"])
            return records.Page("0" * 64, "c9", False, ()), []

        patcher = mock.patch.object(records, "parse_result", parse)
        patcher.start()
        self.addCleanup(patcher.stop)
        self.pages = records.Pages(FakeBlobs(self.entries))

    def test_file_reads_and_their_pieces_are_not_parsed_or_kept(self):
        reads = self.pages.summaries(["a", "b", "c", "d"], (GRANT,), records.CURSOR_READS)
        self.assertEqual(self.parsed, ["r1"])
        self.assertEqual([r.request["request_id"] for r in reads], ["r1"])
        self.assertEqual(len(self.pages._kept), 1)

    def test_the_cursor_is_the_same_as_from_every_read(self):
        every = [r for r in self.pages.summaries(["c"], (GRANT,)) if r.request["kind"] == "read_records"]
        only = self.pages.summaries(["a", "b", "c", "d"], (GRANT,), records.CURSOR_READS)
        self.assertEqual(records.last_cursor(GRANT, [(True, every)]), records.last_cursor(GRANT, [(True, only)]))


class HeadPeek(unittest.TestCase):
    """A body's request is read from the head of its file alone, so a kinds
    filter never opens the whole body of another kind (#57291 follow-up)."""

    def setUp(self):
        self.directory = Path(tempfile.mkdtemp())
        self.addCleanup(shutil.rmtree, self.directory, True)
        self.blobs = records.Blobs(self.directory)
        self.whole_reads: list[str] = []
        original_read = self.blobs.read

        def counted(digest: str):
            self.whole_reads.append(digest)
            return original_read(digest)

        self.blobs.read = counted
        file_entry = {"request": {"kind": "read_file", "request_id": "f1", "source_id": "repo"},
                      "result": {"status": "file", "bytes": "x" * 200_000}}
        record_entry = {"request": {"kind": "read_records", "request_id": "r1", "source_id": "board",
                                    "after": None},
                        "result": {}}
        self.file_key = records.digest(file_entry)
        self.record_key = records.digest(record_entry)
        self.blobs.write(self.file_key, file_entry)
        self.blobs.write(self.record_key, record_entry)

    def test_peek_reads_the_request_from_the_head(self):
        self.assertEqual(self.blobs.peek_request(self.file_key),
                         {"kind": "read_file", "request_id": "f1", "source_id": "repo"})
        self.assertIsNone(self.blobs.peek_request(self.file_key, limit=10))
        with self.assertRaises(records.LogError):
            self.blobs.peek_request("f" * 64)

    def test_kinds_filter_reads_whole_only_the_wanted_bodies(self):
        pages = records.Pages(self.blobs)
        parsed = lambda request, result, grants: (records.Page("0" * 64, "c1", False, ()), [])
        with mock.patch.object(records, "parse_result", parsed):
            reads = pages.summaries([self.file_key, self.record_key], (GRANT,), records.CURSOR_READS)
        self.assertEqual([read.request["request_id"] for read in reads], ["r1"])
        self.assertEqual(self.whole_reads, [self.record_key])


if __name__ == "__main__":
    unittest.main()
