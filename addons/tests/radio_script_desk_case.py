"""A station whose lines pass the script desk, and the calls its tests share."""

import json
from pathlib import Path
import tempfile
import unittest

from radio_fixture import FakeVoice, MULTI_CHANNEL_TOML, _kst_ts, attach_station_host, seed_request
from air import AirEngine
from models import (LiveConfig, SignalKind, TrackSource)
from patchbay_signal import event_id
from search import TrackSearcher
from station_breaks import Rotation, StationBreaks, StationClip
from store import RadioStore
from worker import RadioWorker


EDITOR = "copy-editor"
STATION = MULTI_CHANNEL_TOML.replace("[station]", '[station]\nscript_delivery = "scripted"')
WORDS = "이제 노래에 있어서는 주파수를 넘어가겠습니다. {song}."
REVISION = "편지를 다 썼는데, 보낼 데가 없더라고요. 오늘은 이 노래에 부칠게요. 하늘의 먼 바다."
NOTE = "첫 문장이 번역투예요. 편지를 쓰던 순간에서 곡 소개로 바로 이어 주세요."


class ScriptDeskCase(unittest.IsolatedAsyncioTestCase):
    # The Keeper timeline test supplies the companion built by Dune.
    companion: str | Path = "masc-addon-worker"

    async def asyncSetUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.cfg = self.root / "station.toml"
        self.cfg.write_text(STATION, encoding="utf-8")
        self.cfg.chmod(0o600)
        self.now = _kst_ts(16, 12)
        self.open_worker()
        self.track = self.store.upsert_track(
            track_id="ABCDEFGHIJK", source=TrackSource.YOUTUBE, artist="하늘", title="먼 바다", seconds=181,
        )
        self.speech = {"text": WORDS, "consent": True, "channel": "main", "track_id": self.track["id"]}

    def open_worker(self):
        self.store = RadioStore(self.root / "state")
        self.addCleanup(self.store.close)
        self.cfg_live = LiveConfig(self.root, schedule_provider=self.store.list_channel_slots,
                                   program=str(self.companion))
        self.voice = FakeVoice(self.store.audio_dir)
        self.air = AirEngine(self.store, self.cfg_live, self.voice, clock=lambda: self.now,
                             companion=str(self.companion),
                             wired_outputs={"script_review", "script-host-a", "script-host-b", "panel-guest-c"})
        self.addAsyncCleanup(self.air.shutdown)
        self.worker = RadioWorker(self.store, self.cfg_live, TrackSearcher(self.store), self.air)
        attach_station_host(self, self.worker)

    def event(self, ref):
        for signal in self.store.due_signals(self.now, limit=50):
            if signal["kind"] != SignalKind.SCRIPT_REVIEW:
                continue
            payload = json.loads(signal["payload_json"])
            if (payload["script_id"], payload["revision"]) == (ref["script_id"], ref["revision"]):
                return event_id("radio", signal["binding"], signal["id"])
        return None

    async def call(self, who, tool, *, rejected=False, grant=None, **args):
        envelope = {"tool": tool, "arguments": args}
        if grant:
            envelope["webhook_event_id"] = grant
            args.setdefault("webhook_event_id", grant)
        if who:
            envelope["caller"] = {"kind": "keeper", "name": who}
        response = await self.worker.call("lane_call" if who else "lane_operator", envelope)
        result = response["structuredContent"]
        if who:
            self.assertEqual(response["isError"], rejected, result)
            return result
        self.assertEqual(result["status"], "failed_before_effect" if rejected else "confirmed", result)
        return result["result"]

    async def review(self, who, *, decision, rejected=False, **ref):
        return await self.call(who, "radio_script_review", decision=decision, grant=self.event(ref),
                               rejected=rejected, **ref)

    async def draft(self, **kwargs):
        args = {**self.speech, **kwargs}
        if args["track_id"] is None:
            del args["track_id"]
        item = await self.call("host-a", "radio_speak", **args)
        return {"script_id": item["script_id"], "revision": item["revision"]}

    async def advance_failover(self):
        for _ in range(self.cfg_live.station.standby_failover_seconds // 5 + 1):
            await self.air.tick()
            self.now += 5

    async def aired_panel_pair(self, *, implicit=False, finish=True):
        words = "영화에서 어떤 소리가 더 오래 남았나요?"
        speech = dict(channel="main", consent=True, delivery="ad_lib", ask_guest="guest-c",
                      text=words if implicit else "먼저 한 장면만 떠올려 보세요. " + words)
        if not implicit:
            speech["question"] = words
        first = await self.call("host-a", "radio_speak", **speech)
        ask = first["panel_ask"]
        answer = "계단 밑에서 들리는 발소리가 오래 남았어요."
        reply = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"],
                                decision="accept", consent=True, text=answer)
        self.now += 7
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["id"], reply["segment"]["id"])
        if finish:
            self.now += 7
            await self.air.tick()
            self.assertEqual(self.store.get_segment(reply["segment"]["id"])["status"], "finished")
        return {**speech, "thread_id": ask["thread_id"]}, ask["ask_id"], answer

    async def host_lines(self, actor="host-a", channel="main", discussion=True):
        status = await self.call(actor, "radio_status", channel=channel, discussion=discussion)
        return status["channel"].get("recent_host_lines")

    async def intro_and_song(self, name="ABCDEFGHIJK"):
        if name != self.track["id"]:
            self.store.upsert_track(track_id=name, source=TrackSource.YOUTUBE,
                                    artist="다음", title="새 길", seconds=181)
        ref = await self.draft(track_id=name)
        await self.review(EDITOR, **ref, decision="approve")
        await self.air.tick()
        intro = self.store.current_segment()
        self.assertEqual(intro["kind"], "voice")
        self.assertNotIn("prepare_story", await self.story_break())
        self.now = intro["ends_at"]
        await self.air.tick()
        return self.store.current_segment()

    async def story_break(self, actor="host-a", **options):
        result = await self.call(actor, "radio_status", channel="main", **options)
        return result["channel"]["next_break"]

    def main_wakes(self):
        kinds = {SignalKind.BREAK_DUE, SignalKind.BREAK_REMINDER, SignalKind.STANDBY_OFFER}
        return [row["kind"] for row in self.store.due_signals(self.now, limit=50)
                if row["kind"] in kinds and json.loads(row["payload_json"]).get("channel") == "main"]

    def daily_rotation(self):
        self.cfg.write_text(STATION.replace(
            "[station]", "[station]\none_play_per_day = true\nauto_dj_enabled = false", 1))
        self.cfg_live.reload_strict()

    def daily_request_reel(self, *, continuous=False):
        self.daily_rotation()
        config = self.cfg.read_text()
        if continuous:
            config = config.split("[[channels.shows]]", 1)[0]
        source = "a" * 64
        local_id = "local:" + "c" * 64
        self.cfg.write_text(config + (
            f'\n[[recordings]]\ntracks = ["{local_id}", "{self.track["id"]}"]\n'
            f'local_sha256 = {{ "{local_id}" = "{source}" }}\n'
        ))
        self.cfg_live.reload_strict()
        clips = [
            StationClip("Notice", "Stay tuned", "station-notice.mp3", 8, None),
            StationClip("Theme", "Intro", "station-theme.mp3", 37, 6, Rotation("original"), source),
        ]
        for clip in clips:
            (self.store.audio_dir / clip.filename).write_bytes(b"ID3EXAMPLE")
        self.air.breaks = StationBreaks(self.store.audio_dir, clips)

    async def next_daily_item(self):
        self.now = self.store.current_segment("main")["ends_at"]
        await self.air.tick()
        return self.store.current_segment("main")

    def steer_presenter(self):
        self.air.wired_outputs.update({"mic-host-a", "return-host-a"})
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)

    def retain_review(self, ref):
        event = self.event(ref)
        request, = [s for s in self.store.due_signals(self.now, limit=50)
                    if s["kind"] == SignalKind.SCRIPT_REVIEW
                    and event_id("radio", s["binding"], s["id"]) == event]
        self.store.mark_signal_delivered(request["id"], event, self.now)
        return event, request["id"]

    async def panel_song_cue(self, who="host-a", *, discussion=True):
        status = await self.call(who, "radio_status", channel="main", discussion=discussion)
        return status["channel"]["next_break"].get("panel_song_intro")

    def request(self):
        return seed_request(self.store, listener_name="listener", query_text="바다",
                                               track_id=self.track["id"], now=self.now)["id"]

    def next_song_policy(self, *, daily=False):
        setting = "one_song_ahead = true"
        if daily:
            setting += "\none_play_per_day = true"
        self.cfg.write_text(STATION.replace("[station]", "[station]\n" + setting, 1))
        self.cfg_live.reload_strict()
        return self.store.upsert_track(track_id="KJIHGFEDCBA", source=TrackSource.YOUTUBE,
                                       artist="구름", title="아침", seconds=125)["id"]

    def enable_newsroom(self):
        self.cfg.write_text(STATION.replace("[participants]", '[participants]\nnewsroom = ["producer", "writer"]'))
        self.cfg_live.reload_strict()
        self.air.wired_outputs.update({"script-producer", "script-writer"})

    async def first_bulletin(self):
        self.enable_newsroom()
        item = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin", title="편성",
                               body="내일 한 시간 일찍 만나요.", channel="main", air_now=True, consent=True,
                               delivery="scripted")
        return {"script_id": item["script_id"], "revision": 1}

    def wire_story(self, ttl=600):
        self.enable_newsroom()
        (self.root / "news-feeds.json").write_text(json.dumps(
            {"version": 1, "channels": {"main": ["seoul", "seoul-culture"]}},
        ))
        return self.store.accept_lead("main", {
            "source_id": "seoul", "title": "공연 시간 변경", "publisher": "서울시",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + ttl,
        }, self.now)

    def _second_cinema_song(self):
        return self.store.upsert_track(track_id="ZYXWVUTSRQP", source=TrackSource.YOUTUBE,
                                       artist="Other", title="Song", seconds=186)["id"]

    async def review_invitation(self, *, ad_lib=False):
        self.cfg.write_text(STATION.replace("[station]", "[station]\nreview_prepared_replies = true"))
        self.cfg_live.reload_strict()
        self.air.prepare_panel = True
        self.air.wired_outputs.add("mic-host-a")
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        question = dict(text="저녁의 같은 북소리는 왜 다르게 들릴까요?", ask_guest="guest-c",
                        question="Private direction")
        if ad_lib:
            await self.call("host-a", "radio_speak", **question, consent=True, delivery="ad_lib")
        else:
            ref = await self.draft(track_id=None, **question)
            await self.review(EDITOR, decision="approve", feedback="같은 소리를 다르게 듣는 이유를 묻습니다.", **ref)
        ask, = (await self.call("guest-c", "radio_inbox"))["questions"]
        self.assertEqual(ask["reply_review_required"], not ad_lib)
        self.assertEqual(ask["phase"], "preparing")
        return ask

    def reserve_invitation(self, ask):
        signal, = [s for s in self.store.due_signals(self.now, limit=50, prepare_panel=True)
                   if s["kind"] == SignalKind.PANEL_ASK and json.loads(s["payload_json"])["ask_id"] == ask["ask_id"]]
        wire = signal["return_binding"] or signal["binding"]
        self.assertTrue(self.store.begin_signal_delivery(signal))
        return signal["id"], event_id("radio", wire, signal["id"])

    async def answer_draft(self, ask, text="피곤하니까요.", **extra):
        result = await self.call("guest-c", "radio_panel_reply", ask_id=ask["ask_id"], decision="accept",
                                 consent=True, submit_for_review=True, text=text, **extra)
        self.assertEqual(result["state"], "in_review")
        return {k: result[k] for k in ("script_id", "revision")}
