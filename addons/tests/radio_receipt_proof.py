"""Use the existing loopback receiver and its own disposable SQLite database."""
import asyncio

from test_radio_web import MultiChannelWebReceiverTests


async def main():
    station = MultiChannelWebReceiverTests()
    await station.asyncSetUp()
    try:
        browser = await asyncio.create_subprocess_exec(
            "node", "dashboard/e2e/radio-receipt.mjs", station.origin,
        )
        code = await browser.wait()
        rows = station.store.db.execute(
            "SELECT channel, listener_name, query_text, note FROM listener_requests ORDER BY rowid"
        ).fetchall()
        saved = list(map(tuple, rows))
        print("Saved requests", saved, flush=True)
        if code:
            raise SystemExit(code)
        expected = [
            ("cinema", f"손님 {width}", query, "첫 줄 둘째 줄")
            for width in (1440, 390, 320) for query in ("처음 신청", "다른 신청")
        ]
        if saved != expected:
            raise AssertionError((saved, expected))
    finally:
        await station.asyncTearDown()


asyncio.run(main())
