"""Temporary loopback receiver, isolated browser and durable request observations."""
import asyncio
from contextlib import AsyncExitStack
from unittest.mock import patch

from test_radio_web import MultiChannelWebReceiverTests, radio_web
from models import TrackSource, SegmentKind


def play(receiver, identifier, artist, title):
    track = receiver.store.upsert_track(
        track_id=identifier, artist=artist, title=title, source=TrackSource.YOUTUBE,
        channel="샘플", seconds=60, added_by="host-b",
    )
    item = receiver.store.enqueue_segment(
        channel="cinema", kind=SegmentKind.TRACK,
        duration=60, track_id=track["id"], now=receiver.now,
    )
    receiver.store.start_segment(item["id"], receiver.now)
    return item["id"]


async def exercise():
    async with AsyncExitStack() as stack:
        sample = MultiChannelWebReceiverTests()
        enabled = MultiChannelWebReceiverTests()
        broken = MultiChannelWebReceiverTests()
        for station in (sample, enabled, broken):
            await station.asyncSetUp()
            stack.push_async_callback(station.asyncTearDown)
        enabled._enable_voice_calls()
        config, _ = broken._enable_voice_calls()
        config.write_text("invalid setting")
        first = play(sample, "example0123", "초록 찻집", "일요일의 창가")
        sample.now += 60
        sample.store.finish_segment(first, now=sample.now)
        play(sample, "example0456", "여름 정거장", "산책길의 작은 불빛")
        sample.store.enqueue_segment(channel="cinema", kind=SegmentKind.VOICE, duration=20,
            text="NOT_A_PUBLIC_SONG", title="NOT_AN_AI_TOPIC", now=sample.now)
        with patch.object(radio_web.live_voice, "exchange", side_effect=AssertionError("no provider")) as exchange:
            browser = await asyncio.create_subprocess_exec(
                "node", "dashboard/e2e/radio-preview.mjs", sample.origin, enabled.origin, broken.origin,
            )
            status = await browser.wait()
            exchange.assert_not_called()
        if status:
            raise SystemExit(status)
        for station in (sample, enabled, broken):
            rows = station.store.db.execute("SELECT channel, listener_name, query_text, note FROM listener_requests ORDER BY rowid")
            expected = ([("cinema", "연습 청취자", "여름 정거장 · 산책길의 작은 불빛", "테스트 신청입니다")]
                        if station is sample else [])
            station.assertEqual(list(map(tuple, rows)), expected)
            signals = station.store.db.execute("SELECT COUNT(*) FROM signals WHERE kind = 'radio_listener_request'")
            station.assertEqual(signals.fetchone()[0], len(expected))
        print("SQLite: one explicit request and one notification, no other submissions or provider calls")


asyncio.run(exercise())
