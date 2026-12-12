"""Age out only identified recording bytes in an isolated station."""

from contextlib import closing
import hashlib
import os
import runpy
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

from addons.tests.test_live_selection import START
from exchange import directory, sync_folder
from journal import Journal
from radio_plan import DAY, identity
from retention import KEEP, collect, previous, verified


class RetentionTests(unittest.TestCase):
    def setUp(self):
        self.root = Path(self.enterContext(tempfile.TemporaryDirectory()))
        self.j = self.enterContext(closing(Journal(self.root, "live")))
        self.db = self.j.db
        self.db.executescript("""
          CREATE TABLE intervals(ticket TEXT,start INTEGER,announced REAL,ended REAL,track TEXT,words TEXT,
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
        self.assertEqual(collect(self.root, "live", self.end+KEEP)["missing"], 1)
        missing.write_bytes(self.audio)
        missing.chmod(0o600)
        self.assertEqual(collect(self.root, "live", self.end+KEEP)["retired"], 1)
        self.assertFalse(missing.exists())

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
                    if kind == "intervals":
                        self.db.execute("UPDATE intervals SET start=? WHERE ticket=?", (START, key))
        self.assertEqual(collect(self.root, "live", self.end + 7*DAY)["retired"], 3)
        self.assertEqual(master.read_bytes(), self.audio)
        self.assertEqual(self.db.execute("SELECT words FROM appearances").fetchone()[0], "spoken")
        original, = self.j.archive(START)["intervals"]
        self.assertEqual((original["track"], original["words"]), (master.name, "spoken"))
        self.assertIsNotNone(original["retired"])
        self.assertEqual(collect(self.root, "rehearsal", self.end+KEEP)["retired"], 0)

    def test_interrupted_transfer_can_resume_after_the_first_file_expires(self):
        module = Path(__file__).resolve().parents[2] / "scripts/archive-radio-recordings.py"
        ingest = runpy.run_path(str(module))["ingest"]
        home, source = self.root / "independent", directory(self.root / "closed")
        journal = self.enterContext(closing(Journal(directory(directory(home) / "records"), "live")))
        files = []
        for name in ("first.mp3", "second.wav", "third.pcm"):
            path = source / name
            path.write_bytes(self.audio)
            path.chmod(0o600)
            files.append({"name": name, "sha256": self.digest, "size": len(self.audio), "ended": self.end})
        inventory = {"archive": "prior", "files": files}

        def interrupt(folder):
            if not (source / "second.wav").exists():
                raise OSError("storage sync interrupted")
            sync_folder(folder)

        with patch.dict(ingest.__globals__, sync_folder=interrupt), self.assertRaises(OSError):
            ingest(home, source, inventory, move=True, now=self.end)
        self.assertEqual([p.name for p in source.iterdir()], ["third.pcm"])
        now = self.end + KEEP

        def interrupt_retirement(folder):
            sync_folder(folder)
            if not any(p.suffix == ".retiring" for p in folder.iterdir()):
                raise OSError("interrupted after removing the archived recording")

        with patch("retention.sync_folder", interrupt_retirement):
            self.assertEqual(collect(home / "records", "live", now)["blocked"], 1)
        self.assertEqual(collect(home / "records", "live", now)["retired"], 1)
        for changed in ({"ended": self.end - 1}, {"size": 1}):
            bad = dict(inventory, files=[dict(files[0], **changed), *files[1:]])
            with self.assertRaises(ValueError):
                ingest(home, source, bad, move=True, now=now)
        self.assertEqual(ingest(home, source, inventory, now=now)["files"], 3)
        self.assertTrue((source / "third.pcm").exists())
        synced = Mock(wraps=sync_folder)
        with patch.dict(ingest.__globals__, sync_folder=synced):
            ingest(home, source, inventory, move=True, now=now)
        self.assertEqual([call.args[0] for call in synced.call_args_list],
                         [journal.root / "earlier-audio", source] * 2)
        self.assertEqual(list(source.iterdir()), [])
        self.assertEqual(tuple(journal.db.execute("SELECT count(*),count(retired) FROM earlier_audio").fetchone()),
                         (3, 1))
        self.assertEqual(collect(home / "records", "live", now)["retired"], 2)
        ingest(home, source, inventory, move=True, now=now)
        self.assertFalse(list((journal.root / "earlier-audio").iterdir()))
        reappeared = source / files[0]["name"]
        reappeared.write_bytes(self.audio)
        reappeared.chmod(0o600)
        with self.assertRaises(ValueError):
            ingest(home, source, inventory, move=True, now=now)
        self.assertEqual(reappeared.read_bytes(), self.audio)

    def test_interrupted_removal_only_completes_a_verified_recording(self):
        removed = self.recording("removed")
        missing = self.recording("missing")
        missing.unlink()
        now = self.end + KEEP

        def stop_after_removal(folder):
            sync_folder(folder)
            if not any(folder.iterdir()):
                raise KeyboardInterrupt

        with patch("retention.sync_folder", stop_after_removal), self.assertRaises(KeyboardInterrupt):
            collect(self.root, "live", now)
        self.assertFalse(removed.exists())
        self.assertIsNone(self.db.execute("SELECT retired FROM breaks WHERE ticket=?", (removed.stem,)).fetchone()[0])
        self.assertEqual(collect(self.root, "live", now), {"retired": 1, "missing": 1, "blocked": 0})
        self.assertEqual(collect(self.root, "live", now), {"retired": 0, "missing": 1, "blocked": 0})
        self.assertIsNone(self.db.execute("SELECT retired FROM breaks WHERE ticket=?", (missing.stem,)).fetchone()[0])

    def test_a_copy_reappearing_after_unlink_is_not_deleted_on_retry(self):
        path = self.recording("return")
        now = self.end + KEEP

        def fail_after_removal(folder):
            if not any(folder.iterdir()):
                raise OSError("directory sync interrupted")
            sync_folder(folder)

        with patch("retention.sync_folder", fail_after_removal):
            self.assertEqual(collect(self.root, "live", now)["blocked"], 1)
        self.assertFalse(path.exists())
        path.write_bytes(self.audio)
        path.chmod(0o600)
        self.assertEqual(collect(self.root, "live", now)["blocked"], 1)
        self.assertEqual(path.read_bytes(), self.audio)
        path.rename(self.root / "recovered")
        self.assertEqual(collect(self.root, "live", now)["retired"], 1)

    def test_missing_speech_directory_is_not_recreated_or_marked_retired(self):
        path = self.recording("offline")
        backup = self.root / "offline"
        self.j.audio.rename(backup)
        for _ in range(2):
            self.assertEqual(collect(self.root, "live", self.end + KEEP)["missing"], 1)
            self.assertFalse(self.j.audio.exists())
            self.assertIsNone(self.db.execute("SELECT retired FROM breaks").fetchone()[0])
        backup.rename(self.j.audio)
        self.assertEqual(collect(self.root, "live", self.end + KEEP)["retired"], 1)
        self.assertFalse(path.exists())

    def test_eligibility_rechecked_after_verifying_a_recording(self):
        path = self.recording("edited")

        def revise(*args):
            verified(*args)
            with self.db:
                self.db.execute("UPDATE breaks SET until=until+10")

        with patch("retention.verified", revise):
            self.assertEqual(collect(self.root, "live", self.end + KEEP)["retired"], 0)
        self.assertTrue(path.exists())
        self.assertEqual(collect(self.root, "live", self.end + KEEP + 10)["retired"], 1)

    def test_replacement_during_rename_is_restored_and_never_retired(self):
        path = self.recording("swapped")
        other = self.root / "replacement"
        other.write_bytes(b"not a broadcast")
        rename = Path.rename

        def replace(src, dest):
            other.replace(src)
            return rename(src, dest)

        with patch.object(Path, "rename", replace):
            self.assertEqual(collect(self.root, "live", self.end + KEEP)["blocked"], 1)
        self.assertEqual(path.read_bytes(), b"not a broadcast")
        self.assertIsNone(self.db.execute("SELECT retired FROM breaks").fetchone()[0])

    def test_new_file_at_the_original_path_survives_staging(self):
        path = self.recording("replacement")
        with patch("retention.sync_folder", side_effect=lambda _: path.write_bytes(b"new")):
            self.assertEqual(collect(self.root, "live", self.end + KEEP)["blocked"], 1)
        self.assertEqual(path.read_bytes(), b"new")
        self.assertEqual(collect(self.root, "live", self.end + KEEP)["blocked"], 1)
        self.assertEqual(path.read_bytes(), b"new")
        path.rename(self.root / "recovered")
        self.assertEqual(collect(self.root, "live", self.end + KEEP)["retired"], 1)

    def test_restart_rechecks_private_staging_before_deleting(self):
        path = self.recording("interrupted")
        with patch("retention.sync_folder", side_effect=KeyboardInterrupt), self.assertRaises(KeyboardInterrupt):
            collect(self.root, "live", self.end + KEEP)
        self.assertFalse(path.exists())
        staged, = self.j.audio.iterdir()
        staged.write_bytes(b"x" * len(self.audio))
        self.assertEqual(collect(self.root, "live", self.end + KEEP)["blocked"], 1)
        self.assertTrue(staged.exists())
        staged.write_bytes(self.audio)
        self.assertEqual(collect(self.root, "live", self.end + KEEP)["retired"], 1)
        self.assertFalse(staged.exists())

    def test_directory_instead_of_a_recording_is_never_moved(self):
        path = self.recording("wrong-type")
        path.unlink()
        path.mkdir()
        (path / "keep").write_bytes(self.audio)
        self.assertEqual(collect(self.root, "live", self.end + KEEP)["blocked"], 1)
        self.assertEqual((path / "keep").read_bytes(), self.audio)
        self.assertIsNone(self.db.execute("SELECT retired FROM breaks").fetchone()[0])
