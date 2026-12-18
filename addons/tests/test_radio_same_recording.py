"""A host names the same recording on another service when it picks a song (RFC #60543)."""

import json
from pathlib import Path
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_addon import FakeVoice, _kst_ts
from test_radio_script_desk import EDITOR, STATION
from air import AirEngine
from inputs import Refusal
from models import LiveConfig, SignalKind, StationConfig, TrackSource
from patchbay_signal import event_id
from same_recording import Refused, Take, check, parse_ids
from search import TrackSearcher
from store import RadioStore
from worker import RadioWorker

PICK = Take("ABCDEFGHIJK", TrackSource.YOUTUBE, 181)
APPLE = "apple:1440857781"
APPLE_FAR = "apple:1440857782"
SPOTIFY = "spotify:track:3333333333333333333333"
VIDEO = "ZZZZZZZZZZZ"
SONG_LINE: dict[str, object] = {"text": "하늘의 먼 바다 띄웁니다.", "consent": True, "channel": "main",
                                "delivery": "ad_lib", "track_id": PICK.id}


class CheckTests(unittest.TestCase):
    def test_one_copy_per_service_within_the_length_bound(self):
        catalog = {take.id: take for take in (
            Take(APPLE, TrackSource.APPLE_MUSIC, 182), Take(APPLE_FAR, TrackSource.APPLE_MUSIC, 183),
            Take(SPOTIFY, TrackSource.SPOTIFY, 181), Take(VIDEO, TrackSource.YOUTUBE, 181), PICK)}
        word = check(PICK, (APPLE_FAR, APPLE, "apple:1", SPOTIFY, VIDEO, PICK.id), catalog, 1)
        self.assertEqual(word.accepted, (APPLE,))
        self.assertEqual(dict(word.refused), {
            APPLE_FAR: Refused.LENGTH, "apple:1": Refused.NOT_IN_CATALOG, SPOTIFY: Refused.SOURCE,
            VIDEO: Refused.SECOND_OF_SOURCE, PICK.id: Refused.SAME_AS_PICK,
        })
        self.assertEqual(check(PICK, (APPLE_FAR, APPLE), catalog, 2).accepted, (APPLE_FAR,))
        self.assertEqual(dict(check(PICK, (APPLE_FAR, APPLE), catalog, 2).refused),
                         {APPLE: Refused.SECOND_OF_SOURCE})

    def test_the_host_list_holds_one_or_two_distinct_ids(self):
        self.assertEqual(parse_ids([APPLE]), (APPLE,))
        for value in ([], [APPLE, APPLE], [APPLE, VIDEO, SPOTIFY], APPLE, [7], [""]):
            with self.subTest(value=value), self.assertRaises(Refusal):
                parse_ids(value)

    def test_the_station_bound_defaults_to_one_second(self):
        plain = StationConfig._parse_station_doc({"station": {}})
        self.assertEqual(plain.same_recording_seconds, 1)
        self.assertEqual(StationConfig._parse_station_doc({"station": {"same_recording_seconds": 1}}).revision,
                         plain.revision)
        self.assertEqual(StationConfig._parse_station_doc({"station": {"same_recording_seconds": 0}})
                         .same_recording_seconds, 0)
        for value in (True, -1, 11, 1.5, "1"):
            with self.subTest(value=value), self.assertRaisesRegex(ValueError, "same_recording_seconds"):
                StationConfig._parse_station_doc({"station": {"same_recording_seconds": value}})


class PickTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cfg = self.root / "station.toml"
        self.cfg.write_text(STATION, encoding="utf-8")
        self.cfg.chmod(0o600)
        self.now = _kst_ts(16, 12)
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.live = LiveConfig(self.root, schedule_provider=self.store.list_channel_slots)
        self.air = AirEngine(self.store, self.live, FakeVoice(self.store.audio_dir), clock=lambda: self.now,
                             wired_outputs={"script_review", "script-host-a", "script-host-b"})
        self.addAsyncCleanup(self.air.shutdown)
        self.worker = RadioWorker(self.store, self.live, TrackSearcher(self.store), self.air)
        add = self.store.upsert_track
        self.pick = add(track_id=PICK.id, source=TrackSource.YOUTUBE, artist="하늘", title="먼 바다", seconds=181)
        add(track_id=APPLE, source=TrackSource.APPLE_MUSIC, artist="하늘", title="먼 바다", seconds=182)
        add(track_id=APPLE_FAR, source=TrackSource.APPLE_MUSIC, artist="하늘", title="먼 바다 (Live)", seconds=183)
        add(track_id=SPOTIFY, source=TrackSource.SPOTIFY, artist="하늘", title="먼 바다", seconds=181)
        self.other = add(track_id=VIDEO, source=TrackSource.YOUTUBE, artist="바람", title="등대", seconds=168)
        self.other_apple = "apple:1440857790"
        add(track_id=self.other_apple, source=TrackSource.APPLE_MUSIC, artist="바람", title="등대", seconds=168)

    async def call(self, tool: str, args: dict[str, object], *, who: str = "host-a", rejected: bool = False,
                   grant: str | None = None) -> dict:
        envelope = {"tool": tool, "arguments": args, "caller": {"kind": "keeper", "name": who}}
        if grant:
            envelope["webhook_event_id"] = args["webhook_event_id"] = grant
        response = await self.worker.call("lane_call", envelope)
        self.assertEqual(response["isError"], rejected, response["structuredContent"])
        return response["structuredContent"]

    def event(self, ref: dict[str, object]) -> str | None:
        for signal in self.store.due_signals(self.now, limit=50):
            payload = json.loads(signal["payload_json"])
            if (signal["kind"] == SignalKind.SCRIPT_REVIEW
                    and (payload["script_id"], payload["revision"]) == (ref["script_id"], ref["revision"])):
                return event_id("radio", signal["binding"], signal["id"])
        return None

    def served(self, segment_id: str, track: dict) -> list[str]:
        return [t["id"] for t, _ in self.store.other_recordings(
            track, self.live.recording_access, segment_id=segment_id)]

    async def test_an_ad_lib_pick_keeps_the_word_and_serves_the_apple_copy(self):
        said = await self.call("radio_speak", {**SONG_LINE, "same_recording": [APPLE, SPOTIFY]})
        self.assertEqual(said["same_recording"], {
            "accepted": [APPLE], "refused": [{"id": SPOTIFY, "reason": "source"}]})
        seg = said["track_segment"]["id"]
        self.assertEqual(self.served(seg, self.pick), [APPLE])
        # The word belongs to this pick only: another segment of the song has none.
        self.assertEqual(self.served("another-segment", self.pick), [])
        # A remeasured row no longer passes.
        self.store.upsert_track(track_id=APPLE, source=TrackSource.APPLE_MUSIC, artist="하늘", title="먼 바다",
                                seconds=185)
        self.assertEqual(self.served(seg, self.pick), [])
        self.store.upsert_track(track_id=APPLE, source=TrackSource.APPLE_MUSIC, artist="하늘", title="먼 바다",
                                seconds=182)
        # A station.toml that fails to load withdraws the word with [[recordings]].
        self.cfg.write_text(STATION + "\n[[recordings")
        self.assertEqual(self.served(seg, self.pick), [])

    async def test_every_pick_has_a_row_and_a_word_needs_a_song(self):
        no_song = {k: v for k, v in SONG_LINE.items() if k != "track_id"}
        await self.call("radio_speak", {**no_song, "same_recording": [APPLE]}, rejected=True)
        said = await self.call("radio_speak", dict(SONG_LINE))
        self.assertNotIn("same_recording", said)
        rows = self.store.db.execute("SELECT segment_id, track_id, accepted_json, refused_json FROM pick_recordings")
        self.assertEqual([tuple(r) for r in rows], [(said["track_segment"]["id"], PICK.id, "[]", "[]")])

    async def test_a_scripted_word_rides_its_copy_and_a_reselect_replaces_it(self):
        scripted = {k: v for k, v in SONG_LINE.items() if k != "delivery"}
        draft = await self.call("radio_speak", {**scripted, "same_recording": [APPLE]})
        self.assertEqual(draft["same_recording"]["accepted"], [APPLE])
        ref: dict[str, object] = {"script_id": draft["script_id"], "revision": draft["revision"]}
        await self.call("radio_script_review", {**ref, "decision": "reselect", "feedback": "오늘은 다른 곡이 어울려요."},
                        who=EDITOR, grant=self.event(ref))
        edit = {**ref, "text": "바람의 등대로 건너갑니다.", "consent": True, "break_note": "다른 곡으로 바꿉니다."}
        await self.call("radio_script_revise", {**edit, "same_recording": [APPLE]}, rejected=True)
        revised = await self.call("radio_script_revise",
                                  {**edit, "replacement_track_id": VIDEO, "same_recording": [self.other_apple]})
        self.assertEqual(revised["same_recording"]["accepted"], [self.other_apple])
        updated = {**ref, "revision": 2}
        queued = await self.call("radio_script_review", {**updated, "decision": "approve", "feedback": "좋아요."},
                                 who=EDITOR, grant=self.event(updated))
        seg = queued["track_segment_id"]
        self.assertEqual(self.store.declared_recordings(seg, VIDEO), (self.other_apple,))
        self.assertEqual(self.served(seg, self.other), [self.other_apple])


if __name__ == "__main__":
    unittest.main()
