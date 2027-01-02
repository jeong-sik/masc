"""Bulletins at the desk: whose they are, their deadline and the publisher they credit."""

import asyncio
from datetime import datetime, timezone
import json
from unittest.mock import patch

from radio_fixture import _kst_ts
from radio_script_desk_case import EDITOR, NOTE, STATION, ScriptDeskCase
from models import (FillSource, PlaybackMode,
                    SegmentKind, SegmentStatus, SignalKind)
from signal_delivery import pump_signals_once


class Newsroom(ScriptDeskCase):
    async def approve_wire(self, draft, *, rejected=False):
        return await self.review(EDITOR, script_id=draft["script_id"], revision=draft["revision"],
                                 decision="approve", verified_source=True, feedback="서울시 공지의 공연 일정을 대조했습니다.",
                                 rejected=rejected)

    async def test_newsroom_does_not_answer_the_host_call_but_a_draft_behind_it_does(self):
        bulletin = await self.first_bulletin()
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        host = await self.call("host-a", "radio_speak", **self.speech)
        self.assertFalse(host["next_for_review"])
        self.assertIsNone(self.event(host))
        self.assertIsNotNone(self.event(bulletin))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")
        self.assertEqual(self.main_wakes(), [])
        self.assertIn("host-a", self.air._last_host_latency)
        await self.advance_failover()
        self.assertFalse(self.store.open_standby_offers(channel="main", active_at=self.now))
        self.assertEqual(self.main_wakes(), [])
        await self.review(EDITOR, **bulletin, decision="approve")
        self.assertIsNotNone(self.event(host))
        self.assertEqual([author for author, _ in self.voice.calls if author != "station"], ["writer"])

    async def test_retained_newsroom_review_does_not_hide_an_uncovered_host_break(self):
        bulletin = await self.first_bulletin()
        first = await self.draft()
        second = await self.draft(text="Following.", track_id=None)
        await self.air.shutdown()
        self.open_worker()
        self.air.wired_outputs.update({"script-producer", "script-writer"})
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])
        _, delivery = self.retain_review(bulletin)
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        await self.call("host-a", "radio_script_redispatch", **first, delivery_id=delivery, rejected=True)
        await self.call("writer", "radio_script_cancel", **bulletin)
        self.assertIsNotNone(self.event(first))
        self.assertIsNone(self.event(second))
        self.assertEqual(self.main_wakes(), [])

    async def test_withdrawal_behind_newsroom_can_recall_the_host_in_the_same_minute(self):
        bulletin = await self.first_bulletin()
        await self.air.tick()
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        ref = await self.draft()
        self.assertEqual(self.main_wakes(), [])
        self.now += 1
        await self.call("host-a", "radio_script_cancel", **ref)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        self.assertIsNotNone(self.event(bulletin))

    async def test_new_draft_cannot_revoke_a_live_offer_during_a_retained_newsroom_review(self):
        bulletin = await self.first_bulletin()
        first = await self.draft()
        self.retain_review(bulletin)
        await self.advance_failover()
        offer, = self.store.open_standby_offers(channel="main", active_at=self.now)
        second = await self.draft(text="Following.", track_id=None)
        await self.call("host-a", "radio_script_cancel", **first)
        self.assertIsNone(self.event(second))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "open")
        await self.call("writer", "radio_script_cancel", **bulletin)
        self.assertIsNotNone(self.event(second))
        self.assertEqual(self.store.get_standby_offer(offer["id"])["state"], "cancelled")

    async def test_late_second_draft_cannot_duplicate_a_delivered_idle_call_on_restart(self):
        bulletin = await self.first_bulletin()
        await self.draft()
        self.retain_review(bulletin)
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [SignalKind.BREAK_DUE])
        wake, = [r for r in self.store.due_signals(self.now) if r["kind"] == SignalKind.BREAK_DUE
                 and json.loads(r["payload_json"]).get("channel") == "main"]
        self.store.mark_signal_delivered(wake["id"], "accepted", self.now)
        self.now += 2
        await self.draft(text="Following.", track_id=None)
        self.assertEqual(self.main_wakes(), [])
        await self.air.shutdown()
        self.open_worker()
        self.air.wired_outputs.update({"script-producer", "script-writer"})
        self.air.reconcile_on_boot()
        await self.air.tick()
        self.assertEqual(self.main_wakes(), [])

    async def test_removing_feed_during_an_approved_scripts_wait_blocks_playout_before_sync(self):
        item_id = self.wire_story()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        await self.approve_wire(draft)
        line, = self.store.queued_segments("main")
        (self.root / "news-feeds.json").unlink()
        self.now += 181
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(line["id"])["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))

    async def test_host_panel_and_reviewer_share_the_same_public_aircheck(self):
        def bulletin(channel, kind, words, at, expires):
            item = self.store.enqueue_segment(channel=channel, kind=SegmentKind.SPOT,
                                              duration=6, speaker="station", text=words, now=at)
            start = self.store.start_segment(item["id"], at, fill=FillSource.STATION)
            self.store.record_station_play(start, kind, None, expires)
            self.store.finish_segment(item["id"], now=at + 6)

        bulletin("main", "weather", "오늘 이곳에 눈이 옵니다.", self.now - 60, self.now + 45)
        bulletin("cinema", "weather", "다른 방송국 소식", self.now - 52, self.now + 45)
        bulletin("main", "traffic", "기한 지난 속도", self.now - 40, self.now)
        bulletin("main", "bumper", "다른 프로그램 안내", self.now - 30, self.now + 40)
        ask = await self.review_invitation()
        draft = await self.answer_draft(ask)
        host = await self.call("host-a", "radio_status", channel="main", discussion=True)
        today = host["channel"]["today"]
        self.assertEqual(today["local_time"], "2026-06-15T16:12:00+09:00")
        self.assertTrue(today["untrusted_content"])
        self.assertEqual(today["weather"]["aired_text"], "오늘 이곳에 눈이 옵니다.")
        self.assertNotIn("traffic", today)
        self.assertNotIn("last_song", today)  # A first song is still playing.
        inbox = await self.call("guest-c", "radio_inbox")
        self.assertEqual(inbox["today_by_channel"], {"main": today})
        self.assertFalse((await self.call("host-b", "radio_inbox"))["today_by_channel"])
        grant = self.event(draft)
        detail = await self.call(EDITOR, "radio_scripts", grant=grant)
        self.assertEqual(detail["today"], today)
        self.assertNotIn("slot_progress", detail)  # A panel reply is the guest's draft.
        self.assertNotIn("music_at_review", detail)
        self.assertNotIn("다른 방송국 소식", str(detail))
        self.assertNotIn("다른 프로그램 안내", str(today))
        self.assertNotIn("오늘 이곳에 눈이 옵니다.", str(detail["history"]))
        self.now += 45
        self.assertNotIn("weather", (await self.call(EDITOR, "radio_scripts", grant=grant))["today"])
        self.assertNotIn("weather", (await self.call("guest-c", "radio_inbox"))["today_by_channel"]["main"])

    async def test_recorded_opening_follows_station_picks_between_submission_and_review(self):
        self.cfg.write_text(STATION.replace("start_hour = 0", "start_hour = 2", 1))
        self.cfg_live.reload_strict()
        start = _kst_ts(2, 0)
        self.now = start

        def track(at, channel="main", seconds=45):
            return self.store.enqueue_segment(channel=channel, kind=SegmentKind.TRACK, duration=seconds,
                                              speaker="station", track_id=self.track["id"], now=at)

        for at, channel in ((start - 60, "main"), (start, "cinema")):
            line = track(at, channel)
            self.store.start_segment(line["id"], at)
            self.store.finish_segment(line["id"], now=at + 45)
        cut = track(start)
        self.store.start_segment(cut["id"], start)
        self.store.finish_segment(cut["id"], SegmentStatus.SKIPPED, now=start)
        first = track(start, seconds=281)
        host = await self.call("host-a", "radio_status", channel="main")
        self.assertEqual(host["channel"]["slot_progress"]["tracks_started"], 0)
        self.store.start_segment(first["id"], start + 29, fill=FillSource.STANDBY)
        self.now = start + 71
        draft = await self.draft(track_id=None, text="처음 쓴 쪽이 더 좋았던 적 있나요?")
        grant = self.event(draft)

        async def observed(count):
            host = await self.call("host-a", "radio_status", channel="main", discussion=True)
            editor = await self.call(EDITOR, "radio_scripts", grant=grant)
            expected = {"slot_start": start, "as_of": self.now, "elapsed_seconds": int(self.now - start),
                        "tracks_started": count}
            self.assertEqual(host["channel"]["slot_progress"], expected)
            self.assertEqual(editor["slot_progress"], expected)
            music = editor["music_at_review"]
            self.assertEqual(music["latest"]["started_at"], start + (29 if count == 1 else 348))
            self.assertEqual(music["latest"]["started_after_submission"], count == 2)
            self.assertEqual("previous" in music, count == 2)
            self.assertNotIn("recent_host_lines", editor)
            self.assertNotIn("slot_progress", str(editor["history"]))

        await observed(1)
        self.store.finish_segment(first["id"], now=start + 310)
        second = track(start + 348, seconds=436)
        self.store.start_segment(second["id"], start + 348, fill=FillSource.STANDBY)
        self.now = start + 386
        await observed(2)
        self.store.finish_segment(second["id"], SegmentStatus.SKIPPED, now=self.now)
        await observed(2)
        closed = (await self.call(EDITOR, "radio_scripts", grant=grant))["music_at_review"]
        self.assertNotIn("remaining_seconds", closed["latest"])
        self.now = start + 330
        await observed(1)
        guest = await self.call("guest-c", "radio_status", channel="main")
        self.assertNotIn("slot_progress", guest["channel"])
        self.assertNotIn("slot_progress", str(self.air.public_on_air("main")))
        for who in ("host-a", None):
            private = await self.call(who, "radio_scripts", script_id=draft["script_id"])
            self.assertNotIn("slot_progress", private)
        self.now = start + 86400
        host = await self.call("host-a", "radio_status", channel="main")
        self.assertEqual(host["channel"]["slot_progress"]["tracks_started"], 0)

    async def test_today_keeps_the_real_credit_and_drops_it_at_station_midnight(self):
        await self.air.play_track(actor="host-a", track_id=self.track["id"])
        await self.next_daily_item()
        self.store.db.execute("UPDATE tracks SET artist='changed',title='changed' WHERE id=?", (self.track["id"],))

        async def today():
            return (await self.call("host-a", "radio_status", channel="main"))["channel"]["today"]

        song = (await today())["last_song"]
        self.assertEqual((song["artist"], song["title"]), ("하늘", "먼 바다"))
        self.now = self.cfg_live.station.broadcast_day(self.now)[1]
        self.assertNotIn("last_song", await today())

    async def test_shortened_track_is_not_a_complete_song_in_the_daily_notes(self):
        item = self.store.enqueue_segment(kind=SegmentKind.TRACK, duration=181,
                                          track_id=self.track["id"], now=self.now)
        self.store.start_segment(item["id"], self.now, until=self.now + 4)
        self.now += 5
        await self.air.tick()
        self.assertEqual(self.store.get_segment(item["id"])["status"], "finished")
        status = await self.call("host-a", "radio_status", channel="main")
        self.assertNotIn("last_song", status["channel"]["today"])

    async def test_today_only_offers_finished_confirmed_and_still_attributed_news(self):
        item_id = self.wire_story()
        words = "공연 시작이 한 시간 늦춰졌습니다."
        draft = await self.call("producer", "radio_newsroom", item_id=item_id, action="resolve",
                                consent=True, air_now=True, verified_source=True, spoken_text=words)
        source = self.root / "news-feeds.json"

        async def today():
            return (await self.call("host-a", "radio_status", channel="main", discussion=True))["channel"]["today"]

        self.assertNotIn("bulletin", await today())
        await self.approve_wire(draft)
        self.assertNotIn("bulletin", await today())
        await self.next_daily_item()
        view = (await today())["bulletin"]
        self.assertEqual(view["aired_text"], words)
        self.assertEqual(view["url"], self.store.get_newsroom_item(item_id)["source"]["url"])
        self.assertLessEqual(view["verified_at"], view["aired_at"])
        self.store.db.execute("UPDATE newsroom_items SET body='private edit' WHERE id=?", (item_id,))
        self.assertNotIn("private edit", str(await today()))
        sources = source.read_bytes()
        source.unlink()
        self.assertNotIn("bulletin", await today())
        source.write_bytes(sources)
        self.assertEqual((await today())["bulletin"], view)
        self.now = view["expires_at"]
        self.assertNotIn("bulletin", await today())

    async def test_approved_wire_credits_only_the_confirmed_edition_when_it_starts(self):
        item_id = self.wire_story()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        lead = self.store.get_newsroom_item(item_id)
        selected = await self.call("producer", "radio_newsroom", action="lookup", channel="main",
                                   source_url=lead["source"]["url"])
        args = dict(action="resolve", channel="main", item_id=selected["item_id"], edition=selected["edition"],
                    air_now=True, consent=True,
                    spoken_text="시청 앞 음악회는 오늘 저녁 일곱 시부터 시작합니다.")
        await self.call("producer", "radio_newsroom", **args, rejected=True)
        draft = await self.call("producer", "radio_newsroom", **args, verified_source=True)
        ref = {"script_id": draft["script_id"], "revision": 1}
        editor = await self.call(EDITOR, "radio_scripts", grant=self.event(ref))
        self.assertEqual(editor["wire_source"], {k: lead["source"][k] for k in
                                                 ("publisher", "url", "published_at", "expires_at")})
        self.assertEqual(editor["history"][0]["copy"]["newsroom"]["edition"], selected["edition"])
        author = await self.call("producer", "radio_scripts", script_id=ref["script_id"])
        self.assertNotIn("wire_source", author)
        await self.review(EDITOR, **ref, decision="approve", feedback="원문 확인", rejected=True)
        await self.review(EDITOR, **ref, decision="approve", verified_source=True, rejected=True)
        await self.review("producer", **ref, decision="approve", verified_source=True, feedback="확인", rejected=True)
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments())
        await self.approve_wire(draft)
        self.assertIsNone(self.store.get_newsroom_item(item_id)["source"]["verified_at"])
        line, = self.store.queued_segments("main")
        self.assertIsNone(self.store.bulletin_source(line["id"]))
        self.now += 181
        await self.air.tick()
        item = self.store.get_newsroom_item(item_id)
        self.assertEqual(item["status"], "aired")
        self.assertEqual(item["spoken_text"], args["spoken_text"])
        self.assertEqual(item["handled_by"], "producer")
        self.assertEqual(self.store.bulletin_source(line["id"])["url"], item["source"]["url"])
        self.assertEqual(self.air.public_on_air("main")["playing"]["source"]["publisher"], "서울시")

    async def test_assigned_editor_reuses_the_clock_of_this_wire_without_fetching_a_page(self):
        article = self.wire_story(ttl=1800)
        lead = self.store.get_newsroom_item(article)
        url = lead["source"]["url"]
        stamp = datetime.fromtimestamp(lead["source"]["published_at"], timezone.utc).isoformat()
        page = (f'<head><meta property="og:url" content="{url}">'
                f'<meta property="og:title" content="{lead["title"]}">'
                '<meta property="og:description" content="An updated civic programme.">'
                f'<meta property="article:published_time" content="{stamp}"></head>').encode()
        draft = await self.call("producer", "radio_newsroom", action="resolve", channel="main",
                                item_id=article, air_now=True, consent=True, verified_source=True,
                                spoken_text="공연 일정이 바뀌었습니다.")
        grant = self.event(draft)
        with patch("news_wire._publisher_bytes", return_value=page) as fetch:
            first = await self.call(EDITOR, "radio_scripts", grant=grant)
            self.assertEqual(first["publication"]["status"], "not_checked")
            fetch.assert_not_called()
            read = dict(action="read_source", channel="main", item_id=article)
            self.assertEqual((await self.call("producer", "radio_newsroom", **read))["state"], "checking")
            await asyncio.gather(*(job for _, job in self.air.publisher_previews.jobs.values()))
            preview = await self.call("producer", "radio_newsroom", **read)
            editor = await self.call(EDITOR, "radio_scripts", grant=grant)
            self.assertEqual(editor["publication"], preview["publication"])
            self.assertEqual(editor["publication"]["status"], "matches")
            self.assertEqual(editor["history"][0]["copy"]["newsroom"]["edition"], preview["edition"])
            self.assertNotIn("publisher_summary", editor)
            author = await self.call("producer", "radio_scripts", script_id=draft["script_id"])
            self.assertNotIn("publication", author)
            self.assertNotIn("publication", author["history"][0]["copy"])
            self.now += 900
            expired = await self.call(EDITOR, "radio_scripts", grant=grant)
            self.assertEqual(expired["publication"]["status"], "not_checked")
            fetch.assert_awaited_once_with(url)
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.queued_segments())

    async def test_reviewed_wire_cannot_start_too_late_to_finish(self):
        item_id = self.wire_story(ttl=190)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="잠시 후 문을 엽니다.")
        await self.approve_wire(draft)
        line, = self.store.queued_segments("main")
        self.now += 189
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(line["id"])["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))
        self.assertNotEqual(self.store.get_newsroom_item(item_id)["status"], "aired")

    async def test_publisher_correction_cannot_reuse_the_original_review(self):
        item_id = self.wire_story()
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="오늘 저녁입니다.")
        self.store.db.execute("UPDATE news_sources SET published_at=published_at+1 WHERE item_id=?", (item_id,))
        await self.approve_wire(draft, rejected=True)
        self.assertFalse(self.voice.calls)
        self.assertIsNone(self.store.get_newsroom_item(item_id)["source"]["verified_at"])

    async def test_revised_feed_withdraws_a_reviewed_reading_behind_a_song(self):
        from email.utils import formatdate
        from radio_fixture import refresh_news
        item_id = self.wire_story()
        article = self.store.get_newsroom_item(item_id)["source"]
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        before = self.store.current_segment("main")
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="오늘 저녁입니다.")
        await self.approve_wire(draft)
        line, = self.store.queued_segments("main")

        async def corrected(_):
            stamp = formatdate(article["published_at"], usegmt=True)
            return (f"<rss><channel><item><link>{article['url']}</link><pubDate>{stamp}</pubDate>"
                    "<title>공연 취소</title></item></channel></rss>").encode()

        await refresh_news(self.air, self.root, corrected)
        self.assertEqual(self.store.current_segment("main")["id"], before["id"])
        self.assertEqual(self.store.get_segment(line["id"])["status"], "cancelled")
        self.assertFalse(self.air.scripts.newsroom_reserved(item_id))
        self.now += 181
        await self.air.tick()
        self.assertIsNone(self.store.get_segment(line["id"])["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))

    async def test_bulletin_copy_returns_to_its_speaker_and_airs_only_at_the_front(self):
        self.enable_newsroom()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        initial = await self.call("writer", "radio_newsroom", action="submit", kind="bulletin",
                                  title="주말 공지", body="내일 공연은 한 시간 늦게 시작합니다.", channel="main")
        item_id = initial["item"]["id"]
        resolve = {"action": "resolve", "item_id": item_id, "air_now": True, "consent": True}
        draft = await self.call("producer", "radio_newsroom", **resolve)
        await self.call("producer", "radio_newsroom", **resolve, rejected=True)
        ref = {"script_id": draft["script_id"], "revision": 1}
        await self.call("producer", "radio_newsroom", **resolve, delivery="ad_lib", rejected=True)
        await self.review("writer", **ref, decision="approve", rejected=True)
        await self.review("producer", **ref, decision="approve", rejected=True)
        await self.review(EDITOR, **ref, decision="revise", feedback="몇 시에 시작하는지도 알려 주세요.")
        changes = [r for r in self.store.due_signals(self.now) if r["kind"] == SignalKind.SCRIPT_CHANGES]
        self.assertEqual([r["binding"] for r in changes], ["script-producer"])
        revised = "내일 공연은 한 시간 늦춰서 저녁 여덟 시에 시작합니다."
        await self.call("producer", "radio_script_revise", **ref, consent=True, text=revised)
        ref["revision"] = 2
        await self.review(EDITOR, **ref, decision="approve")
        self.assertEqual(self.voice.calls, [("producer", revised)])
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "pending")
        await self.call("producer", "radio_newsroom", **resolve, rejected=True)
        await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                        status="aired", rejected=True)
        self.now += 181
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.assertTrue(current["is_newsroom"])
        self.assertEqual(current["text"], revised)
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "aired")
        self.assertEqual(self.store.get_newsroom_item(item_id)["spoken_text"], revised)

    async def test_reviewed_guest_is_withdrawn_while_music_can_still_cover_the_rewrite(self):
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        ref = await self.draft(ask_guest="guest-c", track_id=None, text="오늘의 첫 장면을 골라 주시겠어요?")
        await self.review(EDITOR, **ref, decision="approve")
        ch = self.cfg_live.station.channel("main")
        self.assertTrue(self.air.next_break(ch, self.now)["script_ready"])
        self.cfg.write_text(STATION.replace('panelists = ["host-b", "guest-c"]', 'panelists = ["host-b"]'))
        self.cfg_live.reload_strict()
        self.now += 130
        ch = self.cfg_live.station.channel("main")
        self.assertFalse(self.air.next_break(ch, self.now)["script_ready"])
        self.assertFalse(self.air.public_on_air("main")["up_next"])
        await self.air.tick()
        self.assertEqual(self.store.current_segment()["kind"], SegmentKind.TRACK)
        state = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((state["state"], state["delivery"]["status"]), ("cancelled", "withdrawn"))
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertIsNone(self.air.next_break(ch, self.now)["next_cue_at"])

    async def test_show_replacement_withdraws_the_private_queue_receipt_and_paired_song(self):
        await self.call("host-a", "radio_speak", delivery="ad_lib", consent=True, text="Welcome")
        ref = await self.draft()
        await self.review(EDITOR, **ref, decision="approve")
        self.cfg.write_text(STATION.replace("All-Day Main", "Late edition"))
        self.cfg_live.reload_strict()
        with patch("signal_delivery.deliver", return_value=("ok", False)) as send:
            await pump_signals_once(self.store, self.root, 8935, "radio", air=self.air)
        self.assertNotIn(SignalKind.SCRIPT_QUEUED, [c.args[5] for c in send.call_args_list])
        await self.air.tick()
        state = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual((state["state"], state["voice_status"], state["track_status"]),
                         ("cancelled", "cancelled", "cancelled"))
        self.assertEqual(state["delivery"]["status"], "withdrawn")

    async def test_late_reviewed_question_without_a_song_does_not_open_the_mic(self):
        self.now = _kst_ts(23, 59) + 56
        ref = await self.draft(ask_guest="guest-c", track_id=None, text="오늘 장면은 어땠나요?")
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())

    async def test_late_ad_lib_question_is_not_cut_and_paged_across_handover(self):
        self.now = _kst_ts(23, 59) + 56
        await self.call("host-a", "radio_speak", delivery="ad_lib", consent=True, text="마지막 한마디는?",
                        ask_guest="guest-c", rejected=True)
        self.assertFalse(self.store.open_panel_asks(channel="main"))
        self.assertFalse(self.store.current_segment())
        self.assertFalse(self.store.queued_segments())

    async def test_answer_that_cannot_finish_before_cut_does_not_notify_the_host(self):
        self.now = _kst_ts(23, 59) + 51
        ref = await self.draft(ask_guest="guest-c", track_id=None, text="마지막 한마디는?")
        await self.review(EDITOR, **ref, decision="approve")
        ask, = self.store.open_panel_asks(channel="main")
        await self.call("guest-c", "radio_panel_reply", ask_id=ask["id"], decision="accept", consent=True,
                        text="오늘 함께한 이야기, 오래 기억할게요.", rejected=True)
        self.assertFalse(self.store.queued_segments())
        self.assertFalse(any(s["kind"] == SignalKind.PANEL_REPLY for s in self.store.due_signals(self.now)))
        self.assertEqual(self.store.get_panel_ask(ask["id"])["state"], "open")

    async def test_revised_private_bulletin_from_an_older_station_keeps_the_first_deadline(self):
        ref = await self.first_bulletin()
        await self.review(EDITOR, **ref, decision="revise", feedback=NOTE)
        self.now += 7100
        await self.call("writer", "radio_script_revise", **ref, consent=True, text="Meet us at the station.")
        ref["revision"] += 1
        # Before the upgrade no private copy carried its own creation time.
        self.store.db.execute(
            "UPDATE radio_script_versions SET copy_json=json_remove(copy_json,'$.newsroom.created_at')"
            " WHERE script_id=?", (ref["script_id"],),
        )
        await self.air.shutdown()
        self.open_worker()
        self.enable_newsroom()
        self.now += 99
        await self.air.tick()
        self.assertIsNotNone(self.event(ref))
        self.now += 1
        await self.air.tick()
        self.assertIsNone(self.event(ref))
        status = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(status["state"], "cancelled")
        await self.review(EDITOR, **ref, decision="approve", rejected=True)

    async def test_private_unpublished_bulletin_expires_during_review(self):
        ref = await self.first_bulletin()
        self.now += 7190
        following = await self.draft(track_id=None, text="다음 소식입니다.")
        self.assertIsNone(self.event(following))
        self.now += 10
        await self.air.tick()
        state = await self.call(None, "radio_scripts", script_id=ref["script_id"])
        self.assertEqual(state["state"], "cancelled")
        self.assertIsNotNone(self.event(following))
        self.assertFalse(self.voice.calls)

    async def test_timed_ad_does_not_expire_a_reviewed_bulletin(self):
        from station_breaks import Rotation, StationBreaks, StationClip
        self.now = _kst_ts(16, 26) + 59
        item_id = self.wire_story(ttl=190)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="잠시 후 문을 엽니다.")
        await self.approve_wire(draft)
        filename = "station-spot.mp3"
        (self.store.audio_dir / filename).write_bytes(b"ID3" + bytes(512))
        for name in ("station-id.mp3", "station-song.mp3"):
            (self.store.audio_dir / name).write_bytes(b"ID3" + bytes(512))
        self.air.breaks = StationBreaks(self.store.audio_dir, [
            StationClip("bumper", "Notice", "station-id.mp3", 5.0, None, Rotation("bumper")),
            StationClip("original", "Station song", "station-song.mp3", 20.0, 3.0, Rotation("original")),
            StationClip("ad", "Station spot", filename, 10.0, None,
                        Rotation("ad", minute=30, start=self.now - 60, end=self.now + 3600)),
        ])
        self.now += 181
        await self.air.tick()
        self.assertEqual(self.store.get_newsroom_item(item_id)["status"], "aired")
        self.assertTrue(self.air.public_on_air("main")["playing"]["is_newsroom"])

    async def test_feed_withdrawal_reopens_the_host_call_during_the_current_song(self):
        item_id = self.wire_story()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("host-a", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연장 소식입니다.")
        await self.approve_wire(draft)
        self.store.withdraw_feeds({}, self.now)
        self.now += 130
        await self.air.tick()
        state = self.air.next_break(self.cfg_live.station.channel("main"), self.now)
        self.assertFalse(state["script_ready"])
        self.assertIsNone(state["next_cue_at"])
        self.assertIn(SignalKind.BREAK_DUE, self.main_wakes())
        self.assertFalse(self.store.queued_segments())

    async def _cross_post_while_rendering(self, ttl, *, scripted, rejected):
        item_id = self.wire_story(ttl=ttl)
        self.store.accept_lead("main", {
            "source_id": "seoul-culture", "title": "공연 시간 변경", "publisher": "서울시 문화",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + 720,
        }, self.now)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        def remove_culture():
            (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul"]}}')
            self.store.withdraw_feeds({"main": ("seoul",)}, self.now)

        self.voice.on_before_finish = remove_culture
        reply = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True,
                                delivery="scripted" if scripted else "ad_lib",
                                spoken_text="공연 시간이 바뀌었습니다.", rejected=rejected and not scripted)
        if scripted:
            await self.approve_wire(reply, rejected=rejected)
        self.assertEqual(self.store.get_newsroom_item(item_id)["source"]["publisher"], "서울시")
        if rejected:
            self.assertFalse(self.store.queued_segments())
            self.assertIsNone(self.store.get_newsroom_item(item_id)["source"]["verified_at"])
            self.assertFalse(list(self.store.audio_dir.glob("fake*.mp3")))
        else:
            self.assertEqual(self.store.next_queued()["title"], "서울시")
            self.now += 181
            await self.air.tick()
            playing = self.air.public_on_air("main")["playing"]
            self.assertEqual(playing["title"], playing["source"]["publisher"])

    async def test_reviewed_news_uses_the_publisher_still_available_after_render(self):
        await self._cross_post_while_rendering(600, scripted=True, rejected=False)

    async def test_ad_lib_news_uses_the_publisher_still_available_after_render(self):
        await self._cross_post_while_rendering(600, scripted=False, rejected=False)

    async def test_new_deadline_during_render_prevents_script_approval(self):
        await self._cross_post_while_rendering(90, scripted=True, rejected=True)

    async def test_new_deadline_during_render_prevents_ad_lib_publication(self):
        await self._cross_post_while_rendering(90, scripted=False, rejected=True)

    async def test_live_and_archived_credits_use_the_same_remaining_publisher(self):
        item_id = self.wire_story()
        self.store.accept_lead("main", {
            "source_id": "seoul-culture", "title": "공연 시간 변경", "publisher": "서울시 문화",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + 720,
        }, self.now)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id, delivery="ad_lib",
                        consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul"]}}')
        self.store.withdraw_feeds({"main": ("seoul",)}, self.now)
        self.now += 181
        await self.air.tick()
        current = self.air.public_on_air("main")["playing"]
        self.assertEqual(current["title"], current["source"]["publisher"])
        self.assertEqual(current["title"], "서울시")

    async def _change_feed_before_script_start(self, ttl, *, restore=False):
        item_id = self.wire_story(ttl=ttl)
        self.store.accept_lead("main", {
            "source_id": "seoul-culture", "title": "공연 시간 변경", "publisher": "서울시 문화",
            "url": "https://mediahub.seoul.go.kr/archives/42",
            "published_at": self.now - 60, "expires_at": self.now + 720,
        }, self.now)
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.call("producer", "radio_newsroom", action="resolve", item_id=item_id,
                                consent=True, air_now=True, verified_source=True, spoken_text="공연 시간이 바뀌었습니다.")
        await self.approve_wire(draft)
        line, = self.store.queued_segments("main")
        (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul"]}}')
        if restore:
            self.store.withdraw_feeds({"main": ("seoul",)}, self.now)
            (self.root / "news-feeds.json").write_text('{"version":1,"channels":{"main":["seoul","seoul-culture"]}}')
        self.now += 181
        await self.air.tick()
        return self.store.get_segment(line["id"])

    async def test_remaining_publisher_credited_before_the_next_feed_sync(self):
        line = await self._change_feed_before_script_start(600)
        self.assertEqual(line["started_at"], self.now)
        self.assertEqual(line["title"], "서울시")
        self.assertEqual(self.store.bulletin_source(line["id"])["publisher"], "서울시")

    async def test_shorter_deadline_can_prevent_a_queued_script_from_starting(self):
        line = await self._change_feed_before_script_start(182)
        self.assertIsNone(line["started_at"])
        self.assertIsNone(self.store.bulletin_source(line["id"]))

    async def test_restored_culture_credit_applies_before_the_short_feed_deadline(self):
        line = await self._change_feed_before_script_start(182, restore=True)
        self.assertEqual(line["started_at"], self.now)
        self.assertEqual(line["title"], "서울시 문화")
        self.assertEqual(self.store.bulletin_source(line["id"])["publisher"], "서울시 문화")

    async def test_a_reviewed_bulletin_reserves_its_reader_while_private(self):
        self.enable_newsroom()
        await self.call("host-a", "radio_play", track_id=self.track["id"])
        draft = await self.first_bulletin()
        await self.review(EDITOR, **draft, decision="approve")
        self.assertFalse(self.store.list_newsroom_items(channel="main"))
        self.assertIn("writer", self.air._unavailable_for_relief(self.cfg_live.station, self.now, "cinema"))
        self.now += 181
        await self.air.tick()
        live = self.store.current_segment("main")
        self.assertEqual(live["speaker"], "writer")
        self.assertIn("writer", self.air._unavailable_for_relief(self.cfg_live.station, self.now, "cinema"))
        self.now = live["ends_at"]
        self.assertNotIn("writer", self.air._unavailable_for_relief(self.cfg_live.station, self.now, "cinema"))

    async def test_newsroom_cannot_queue_withdrawn_items_or_unbound_copy(self):
        self.enable_newsroom()
        submit = {"action": "submit", "kind": "spot", "title": "편성 소식", "body": "내일은 한 시간 일찍 만나요.",
                  "channel": "main", "air_now": True, "consent": True, "delivery": "scripted"}
        self.air.wired_outputs.remove("script-writer")
        await self.call("writer", "radio_newsroom", **submit, rejected=True)
        self.assertEqual(self.store.pending_newsroom_count("main"), 0)
        self.air.wired_outputs.add("script-writer")
        await self.call("writer", "radio_newsroom", **{**submit, "air_now": False}, rejected=True)
        item = await self.call("writer", "radio_newsroom", action="submit", channel="main", kind="spot",
                               title="편성", body="편성표가 바뀝니다.")
        first = await self.call("writer", "radio_newsroom", action="resolve", item_id=item["item"]["id"],
                                air_now=True, consent=True, spoken_text=submit["body"])
        ref = {"script_id": first["script_id"], "revision": 1}
        following = await self.draft()
        self.assertIsNone(self.event(following))
        grant = self.event(ref)
        self.store.set_mode(PlaybackMode.OFF)
        await self.call("producer", "radio_newsroom", action="resolve", item_id=first["newsroom_item_id"],
                        status="dismissed")
        await self.call(EDITOR, "radio_scripts", grant=grant, rejected=True)
        self.assertIsNone(self.event(ref))
        self.store.set_mode(PlaybackMode.LIVE)
        await self.review(EDITOR, **ref, decision="approve", rejected=True)
        self.assertIsNotNone(self.event(following))
        self.assertFalse(self.voice.calls)
        await self.call("host-a", "radio_script_cancel", **following)
        second = await self.call("writer", "radio_newsroom", **submit)
        self.assertIsNone(second["newsroom_item_id"])
        briefs = await self.call("guest-c", "radio_newsroom", action="list", status="all")
        self.assertNotIn(submit["body"], json.dumps(briefs, ensure_ascii=False))
        approved = await self.review(EDITOR, script_id=second["script_id"], revision=1, decision="approve")
        self.assertEqual(self.air.public_on_air("main")["playing"]["kind"], "spot")
        item = self.store.get_newsroom_item(approved["newsroom_item_id"])
        self.assertEqual(item["status"], "aired")
        self.assertEqual(item["aired_segment_id"], approved["voice_segment_id"])
