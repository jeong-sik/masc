"""Review fresh station material without rerendering or publishing the live library."""

import asyncio
from contextlib import redirect_stdout
import hashlib
import io
import json
from pathlib import Path
import sys
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import _load_script


class Additions(unittest.TestCase):
    def setUp(self):
        self.build = _load_script("prepare-radio-breaks.py")
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.root = Path(directory.name)
        self.clips = self.build.directory(self.root / "station-breaks")
        cache = self.build.directory(self.clips / "announcements")
        (cache / "new.mp3").write_bytes(b"new")
        (self.root / "station.toml").write_text('[station]\nlanguage="ko"')
        self.active = self.root / "station-breaks.json"
        self.candidate = self.root / "station-breaks.next.json"
        self.candidate.write_bytes(b"last review")
        self.plan = self.root / "more.json"
        self.new = dict(kind="campaign", title="Winter", notice="Winter campaign",
                        starts_at="2026-12-01T00:00:00+09:00", ends_at="2027-03-01T00:00:00+09:00",
                        months=[12, 1, 2], channels=["main"], minute=0)
        self.plan.write_text(json.dumps([self.new]))
        self.previous = []
        for kind, offset in [("bumper", None), ("original", 1), ("ad", None)]:
            data = kind.encode()
            digest = hashlib.sha256(data).hexdigest()
            (self.clips / (digest + ".mp3")).write_bytes(data)
            row = dict(kind=kind, title=kind, notice="A " + kind, seconds=3, music_after=offset, sha256=digest)
            if kind == "ad":
                row.update(starts_at="2025-01-01T00:00:00Z", ends_at="2026-01-01T00:00:00Z", minute=30)
            self.previous.append(row)
        self.active.write_text(json.dumps(dict(version=2, clips=self.previous)))
        self.original = self.active.read_bytes()
        self.synth = self.enterContext(patch.object(self.build, "VoiceSynthesizer", autospec=True)).return_value
        self.synth.synthesize_spot.return_value = "new.mp3", 3
        self.enterContext(patch("station_breaks.probe_audio_duration", return_value=3))
        self.enterContext(patch.object(self.build, "duration", return_value=3))
        # Keep the native station reader on the real executable search path.
        tools = self.enterContext(patch.object(self.build, "shutil", autospec=True))
        tools.which.return_value = "ffmpeg"

    def stage(self):
        with patch.object(sys, "argv", ["prepare", "--data-dir", str(self.root), "--plan", str(self.plan),
                                       "--stage-additions"]), redirect_stdout(io.StringIO()):
            asyncio.run(self.build.main())

    def test_a_mix_is_made_beside_its_announcement(self):
        """A Keeper's commands may write in the temporary folder of the system."""
        intro = self.clips / "announcements" / "new.mp3"
        folders = []

        def mix(command, **_):
            output = Path(command[-1])
            folders.append(output.parent.parent)
            output.write_bytes(b"mix")

        with patch.object(self.build.subprocess, "run", mix):
            self.assertEqual(self.build.original_excerpt("ffmpeg", intro, b"song", 9), b"mix")
            self.assertEqual(self.build.announced_master("ffmpeg", intro, b"song"), b"mix")
        self.assertEqual(folders, [intro.parent, intro.parent])

    def test_append_only_new_audio_to_a_candidate(self):
        self.stage()
        self.assertEqual(self.active.read_bytes(), self.original)
        output = json.loads(self.candidate.read_bytes())
        self.assertEqual(output["version"], 2)
        self.assertEqual(output["clips"][:-1], self.previous)
        new = output["clips"][-1]
        self.assertEqual(new, dict(self.new, sha256=hashlib.sha256(b"new").hexdigest(), seconds=3, music_after=None))
        self.synth.synthesize_spot.assert_awaited_once()
        self.assertEqual(self.synth.synthesize_spot.await_args.args, ("station", self.new["notice"]))
        mix = self.synth.synthesize_spot.await_args.kwargs
        self.assertEqual((mix["kind"], mix["mood"], mix["language"]), ("promo", "jazz", "ko"))
        self.synth.synthesize.assert_not_awaited()
        self.assertEqual((self.clips / (new["sha256"] + ".mp3")).read_bytes(), b"new")

    def test_a_bad_later_mix_prevents_the_first_recording(self):
        from spot_mix import SpotFieldError

        wrong = dict(self.new, title="저녁 안내", mood="밝게", notice="Private script")
        self.plan.write_text(json.dumps([self.new, wrong]))
        with self.assertRaises(SpotFieldError) as failure:
            self.stage()
        self.assertEqual(failure.exception.origin, "'more.json' row 2 title='저녁 안내'")
        self.assertEqual(failure.exception.field, "mood")
        self.assertIn("밝게", str(failure.exception))
        self.assertNotIn(wrong["notice"], str(failure.exception))
        self.synth.synthesize_spot.assert_not_awaited()
        self.synth.synthesize.assert_not_awaited()
        self.assertEqual(self.active.read_bytes(), self.original)
        self.assertEqual(self.candidate.read_bytes(), b"last review")

    def test_the_calendar_and_the_rendered_mix_are_separate_choices(self):
        import spot_mix

        plan = {"kinds": {"campaign": "ad"}, "default_mood": "ambient"}
        with patch.object(spot_mix, "_BREAK_PLAN", plan):
            self.stage()
        mix = self.synth.synthesize_spot.await_args.kwargs
        self.assertEqual((mix["kind"], mix["mood"]), ("ad", "ambient"))
        self.assertEqual(json.loads(self.candidate.read_bytes())["clips"][-1]["kind"], "campaign")
        with patch.object(spot_mix, "_BREAK_PLAN", None):
            with self.assertRaises(ValueError):
                self.stage()
            self.assertEqual(spot_mix.spot_settings("cm"), ("ad", "funk"))
        self.synth.synthesize_spot.assert_awaited_once()

    def test_plain_spot_may_omit_the_music_offset(self):
        self.previous[0].pop("music_after")
        self.active.write_text(json.dumps(dict(version=2, clips=self.previous)))
        self.stage()
        self.assertEqual(json.loads(self.candidate.read_bytes())["clips"][:-1], self.previous)

    def test_missing_master_during_render_leaves_the_earlier_review_intact(self):
        async def remove_master(*_args, **_kwargs):
            (self.clips / (self.previous[1]["sha256"] + ".mp3")).unlink()
            return "new.mp3", 3

        self.synth.synthesize_spot.side_effect = remove_master
        with self.assertRaises(FileNotFoundError):
            self.stage()
        self.assertEqual(self.active.read_bytes(), self.original)
        self.assertEqual(self.candidate.read_bytes(), b"last review")

    def test_base_change_during_candidate_flush_does_not_replace_a_review(self):
        def publish(_fd):
            self.active.write_bytes(b"another publication")

        with patch.object(self.build.os, "fsync", side_effect=publish), self.assertRaises(ValueError):
            self.stage()
        self.assertEqual(self.active.read_bytes(), b"another publication")
        self.assertEqual(self.candidate.read_bytes(), b"last review")

    def test_damaged_master_blocks_new_synthesis(self):
        (self.clips / (self.previous[0]["sha256"] + ".mp3")).write_bytes(b"broken")
        with self.assertRaises(ValueError):
            self.stage()
        self.synth.synthesize_spot.assert_not_awaited()
        self.assertEqual(self.candidate.read_bytes(), b"last review")

    def test_edited_manifest_while_rendering_cannot_replace_a_review(self):
        async def update(*_args, **_kwargs):
            self.active.write_bytes(b"operator update")
            return "new.mp3", 3

        self.synth.synthesize_spot.side_effect = update
        with self.assertRaises(ValueError):
            self.stage()
        self.assertEqual(self.active.read_bytes(), b"operator update")
        self.assertEqual(self.candidate.read_bytes(), b"last review")

    def test_second_review_during_render_is_preserved(self):
        async def edit(*_args, **_kwargs):
            self.candidate.write_bytes(b"other editor's candidate")
            return "new.mp3", 3

        self.synth.synthesize_spot.side_effect = edit
        with self.assertRaises(ValueError):
            self.stage()
        self.assertEqual(self.candidate.read_bytes(), b"other editor's candidate")

    def test_legacy_base_and_empty_plan_do_not_touch_the_candidate(self):
        self.active.write_text(json.dumps({"version": 1, "clips": self.previous}))
        with self.assertRaises(ValueError):
            self.stage()
        self.active.write_bytes(self.original)
        self.plan.write_bytes(b"[]")
        with self.assertRaises(ValueError):
            self.stage()
        self.synth.synthesize_spot.assert_not_awaited()
        self.assertEqual(self.candidate.read_bytes(), b"last review")

    def test_worker_cannot_read_an_oversize_candidate(self):
        with patch.object(self.build, "MAX_CONFIG_BYTES", len(self.original)):
            with self.assertRaises(ValueError):
                self.stage()
        self.assertEqual(self.active.read_bytes(), self.original)
        self.assertEqual(self.candidate.read_bytes(), b"last review")

    def test_second_writer_cannot_publish_between_check_and_replace(self):
        real_replace = self.build.os.replace

        def competing_publish(src, dest):
            if Path(dest) != self.candidate:
                return real_replace(src, dest)
            with patch.object(self.build.os, "replace", real_replace):
                with self.assertRaises(ValueError):
                    self.build.publish_json(self.candidate, {"clips": []})
            self.assertEqual(self.candidate.read_bytes(), b"last review")
            real_replace(src, dest)

        with patch.object(self.build.os, "replace", side_effect=competing_publish):
            self.stage()
        self.assertEqual(json.loads(self.candidate.read_bytes())["clips"][:-1], self.previous)
        self.assertEqual(self.active.read_bytes(), self.original)

    def test_duplicate_cannot_replace_an_existing_recording(self):
        old = self.clips / (self.previous[0]["sha256"] + ".mp3")
        old.chmod(0o600)
        inode = old.stat().st_ino
        (self.clips / "announcements/new.mp3").write_bytes(old.read_bytes())
        with self.assertRaises(ValueError):
            self.stage()
        self.assertEqual(inode, old.stat().st_ino)
        self.assertEqual(self.active.read_bytes(), self.original)
        self.assertEqual(self.candidate.read_bytes(), b"last review")
