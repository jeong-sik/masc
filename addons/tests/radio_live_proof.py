"""Run the local radio receiver with and without a test-only voice configuration."""
import asyncio
from unittest.mock import patch

from test_radio_web import MultiChannelWebReceiverTests, radio_web


async def main():
    enabled = MultiChannelWebReceiverTests()
    disabled = MultiChannelWebReceiverTests()
    await enabled.asyncSetUp()
    try:
        await disabled.asyncSetUp()
        try:
            enabled._enable_voice_calls()
            with patch.object(radio_web.live_voice, "exchange", side_effect=AssertionError("no provider")) as provider:
                node = await asyncio.create_subprocess_exec(
                    "node", "dashboard/e2e/radio-live-room.mjs", enabled.origin, disabled.origin,
                )
                code = await node.wait()
                provider.assert_not_called()
            for station, widths in ((disabled, []), (enabled, [1280, 390, 320])):
                rows = station.store.db.execute(
                    "SELECT channel, listener_name, query_text, note FROM listener_requests ORDER BY rowid"
                )
                saved = list(map(tuple, rows))
                print("Committed radio drafts", saved, flush=True)
                if not code:
                    station.assertEqual(saved, [
                        ("cinema", f"청취자 {width}", "연습 신청", "직접 보냅니다") for width in widths
                    ])
            if code:
                raise SystemExit(code)
        finally:
            await disabled.asyncTearDown()
    finally:
        await enabled.asyncTearDown()


asyncio.run(main())
