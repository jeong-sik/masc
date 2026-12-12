"""Age out only identified recording bytes in an isolated station."""

from contextlib import closing
import hashlib
import os
import runpy
from pathlib import Path
import tempfile
import unittest

from addons.tests.test_live_selection import START
from exchange import directory
from journal import Journal
from radio_plan import DAY, identity
from retention import KEEP, collect, previous


class RetentionTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.j = self.enterContext(closing(Journal(self.root, "live")))
        self.db = self.j.db
        self.db.executescript("""
          CREATE TABLE intervals(ticket TEXT,announced REAL,ended REAL,track TEXT,words TEXT,
                                recording TEXT,size INTEGER,retired INTEGER);
          CREATE TABLE appearances(ticket TEXT,start INTEGER,ended REAL,status TEXT,words TEXT,
                                  recording TEXT,size INTEGER,retired INTEGER,voiced REAL);
        """)
        previous(self.db)
        self.end = START + 90
        self.audio = b"recorded" * 1000
        self.digest = hashlib.sha256(self.audio).hexdigest()

    def recording(self, label, *, end=None, status="finished"):
        key = identity(label)
        path = self.j.audio / (key + ".mp3")
        path.write_bytes(self.audio)
        path.chmod(0o600)
        with self.db:
            self.db.execute("""INSERT INTO breaks(ticket,start,issued,host,programme,status,words,until,recording,size)
                       VALUES(?,?,?,'radio-dj','{}',?,'discussion text',?,?,?)""",
                       (key, START, START+10, status, end or self.end, self.digest, len(self.audio)))
        return path

    def test_move_requires_known_digest_and_keeps_sheet_and_masters(self):
        module = Path(__file__).resolve().parents[2] / "scripts/archive-radio-recordings.py"
        ingest = runpy.run_path(str(module))["ingest"]
        home = self.root / "independent"
        with closing(Journal(directory(directory(home) / "records"), "live")):
            pass
        source = self.root / "closed"
        source.mkdir()
        audio = source / (self.digest + ".mp3")
        audio.write_bytes(self.audio)
        audio.chmod(0o600)
        (source / "sheet.json").write_text("{}")
        (source / "master.wav").write_bytes(self.audio)
        file = {"name": audio.name, "sha256": self.digest, "size": len(self.audio), "ended": self.end}
        index = {"archive": "earlier", "files": [file]}
        for bad in ({"name": "../escape.mp3"}, {"sha256": identity("wrong")}, {"ended": self.end+1000}):
            with self.assertRaises(ValueError):
                ingest(home, source, dict(index, files=[dict(file, **bad)]), now=self.end)
        self.assertEqual(ingest(home, source, index, now=self.end)["files"], 1)
        self.assertTrue(audio.exists())
        for _ in range(2):
            self.assertEqual(ingest(home, source, index, now=self.end, move=True)["files"], 1)
        self.assertFalse(audio.exists())
        self.assertEqual(collect(home / "records", "live", self.end+KEEP)["retired"], 1)
        self.assertTrue((source / "sheet.json").exists())
        self.assertTrue((source / "master.wav").exists())

    def test_exact_age_preserves_text_song_selection_votes_and_current_show(self):
        old = self.recording("old")
        fresh = self.recording("new", end=self.end+2)
        active = self.recording("still-speaking", status="speaking")
        self.j.vote(START+2, identity("listener"), "talk")
        with self.db:
            self.db.execute("INSERT INTO music(ticket,start,placed,until,video,artist,title) VALUES(?,?,?,?,?,?,?)",
                            (old.stem, START, self.end, self.end+60, "id", "artist", "title"))
        self.assertEqual(collect(self.root, "live", self.end+KEEP-1)["retired"], 0)
        self.assertEqual(collect(self.root, "live", self.end+KEEP)["retired"], 1)
        self.assertFalse(old.exists())
        self.assertTrue(fresh.exists() and active.exists())
        self.assertEqual(self.j.archive(START)["breaks"][0]["words"], "discussion text")
        self.assertEqual(self.j.playlist()["tracks"][0]["title"], "title")
        self.assertEqual(self.j.votes(START + 80), {"talk": 1})
        self.assertEqual(collect(self.root, "live", self.end+KEEP)["retired"], 0)

    def test_unknown_links_substituted_data_and_public_permissions_are_untouched(self):
        sym, hard, changed, exposed, missing = [self.recording(label)
                                              for label in ("sym", "hard", "changed", "exposed", "missing")]
        other = self.j.audio / "original.mp3"
        other.write_bytes(self.audio)
        sym.unlink()
        sym.symlink_to(other)
        os.link(hard, self.root / "other-recording")
        changed.write_bytes(b"x" * len(self.audio))
        exposed.chmod(0o644)
        missing.unlink()
        self.assertEqual(collect(self.root, "live", self.end+KEEP), {"retired": 0, "missing": 1, "blocked": 4})
        for path in (sym, hard, changed, exposed, other):
            self.assertTrue(path.exists())
        self.assertEqual(collect(self.root, "live", self.end+KEEP)["missing"], 0)

    def test_earlier_panel_and_ident_are_retired_and_station_compositions_survive(self):
        master = self.root / "master.mp3"
        master.write_bytes(self.audio)
        folder = directory(self.j.root / "earlier-audio")
        for kind in ("intervals", "earlier_audio", "appearances"):
            key = identity(kind)
            path = (folder / (key + ".pcm") if kind == "earlier_audio" else self.j.audio / (key + ".mp3"))
            path.write_bytes(self.audio)
            path.chmod(0o600)
            with self.db:
                if kind == "earlier_audio":
                    self.db.execute("INSERT INTO earlier_audio VALUES(?,'.pcm',?,?,?,NULL)",
                                    (key, self.digest, len(self.audio), self.end))
                else:
                    fields = "ticket,start,ended,status,words,recording,size" if kind == "appearances" else "ticket,announced,ended,track,words,recording,size"
                    self.db.execute(f"INSERT INTO {kind}({fields}) VALUES(?,?,?,?,?,?,?)",
                                    (key, self.end - 1, self.end, "cut" if kind == "appearances" else master.name,
                                     "spoken", self.digest, len(self.audio)))
        self.assertEqual(collect(self.root, "live", self.end + 7*DAY)["retired"], 3)
        self.assertEqual(master.read_bytes(), self.audio)
        self.assertEqual(self.db.execute("SELECT words FROM appearances").fetchone()[0], "spoken")
        self.assertEqual(self.db.execute("SELECT track FROM intervals").fetchone()[0], master.name)
        self.assertEqual(collect(self.root, "rehearsal", self.end+KEEP)["retired"], 0)
