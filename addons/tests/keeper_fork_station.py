"""Run the compiled Keeper timeline test against a temporary Radio worker.

Pass the path to test_keeper_fork_timeline.exe. The worker uses its normal
MCP decoder, desk and playout clock. Speech synthesis and the model are
test doubles. No running MASC installation or network service is needed.
"""

import argparse
import asyncio
import json
from pathlib import Path
import sys
import unittest

from test_radio_script_desk import CopyTests, EDITOR
from patchbay_signal import delivery_body
import radio_mcp


class Station(CopyTests):
    timeline: Path

    async def exercise(self, *, review=False, decline=False, withdraw=False, lose_ack=False,
                       consent=True):
        guest = "guest-c"
        if review or decline:
            self.air.wired_outputs.add("return-guest-c")
            self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        ask = await self.review_invitation(ad_lib=not review)
        signal, event = self.reserve_invitation(ask)
        source = self.store.db.execute(
            "SELECT binding,return_binding,kind,payload_json FROM signals WHERE id=?", (signal,)
        ).fetchone()
        output = source["return_binding"] or source["binding"]
        private = json.loads(source["payload_json"])
        context = None if private.get("kind_only") == 1 else {"channel": private["channel"]}
        body = delivery_body(signal, source["kind"], context=context, script_ref=None)
        self.assertNotIn(ask["ask_id"], body)
        self.assertNotIn(ask["host_text"], json.dumps(json.loads(body), ensure_ascii=False))
        self.assertLessEqual(set(json.loads(body)["payload"]), {"kind", "channel"})
        choice = ({"decision": "decline", "reason": "자료를 더 확인하겠습니다."} if decline else
                  {"decision": "accept", "text": "북소리가 잠깐 비는 순간이 달라요.", "consent": consent})
        message = {
            "event": event, "output": output,
            "body": body,
            "lose_ack": lose_ack,
        }
        replies = []
        captured = False
        calls = 0
        before = len(self.voice.calls)
        process = await asyncio.create_subprocess_exec(
            str(self.timeline), "--station", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE
        )
        try:
            async with asyncio.timeout(30):
                while True:
                    process.stdin.write(json.dumps(message, ensure_ascii=False).encode() + b"\n")
                    await process.stdin.drain()
                    line = await process.stdout.readline()
                    if not line:
                        self.fail(f"timeline exited before join ({await process.wait()})")
                    frame = json.loads(line)
                    if "pocket" in frame:
                        break
                    if "model_input" in frame:
                        question = frame["model_input"]
                        self.assertTrue(captured)
                        for key in ("ask_id", "guest", "thread_id", "host_text", "question"):
                            self.assertEqual(question[key], ask[key])
                        self.assertNotIn("private raw notes", json.dumps(question))
                        message = choice
                        continue
                    calls += 1
                    self.assertIn(frame["tool"], ("radio_inbox", "radio_panel_reply"))
                    self.assertEqual(frame["arguments"]["webhook_event_id"], event)
                    request = {
                        "jsonrpc": "2.0", "method": "tools/call", "id": calls,
                        "params": {"name": "lane_call", "arguments": {
                            **frame, "webhook_event_id": event, "caller": {"kind": "keeper", "name": guest},
                        }},
                    }
                    rpc = await radio_mcp.response(
                        self.worker, radio_mcp.frame_bytes(request), "radio", "test",
                        limit=self.worker.max_reply_bytes,
                    )
                    message = rpc["result"]
                    self.assertFalse(message["isError"], message)
                    if not captured:
                        self.assertEqual(frame["tool"], "radio_inbox")
                        self.assertEqual(message["structuredContent"]["ask_id"], ask["ask_id"])
                        self.store.mark_signal_delivered(signal, event, self.now)
                        captured = True
                        if withdraw:
                            await self.call("host-a", "radio_panel_withdraw", ask_id=ask["ask_id"])
                    if frame["tool"] == "radio_panel_reply":
                        replies.append(message["structuredContent"])
                process.stdin.close()
                self.assertEqual(await process.wait(), 0)
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()

        self.assertTrue(captured)
        self.assertEqual(frame["model_calls"], 0 if withdraw else 1)
        rejected = withdraw or not consent
        self.assertEqual(len(replies), 0 if rejected else 1)
        pocket = frame["pocket"]
        self.assertEqual(pocket["source"]["ask_id"], ask["ask_id"])
        self.assertEqual(pocket["source"]["webhook_event_id"], event)
        self.assertEqual(pocket["basis"], "historical")
        self.assertNotIn("context", pocket)
        self.assertNotIn("persona", pocket)
        self.assertNotIn("private raw notes", json.dumps(pocket))
        result = pocket["result"]
        self.assertEqual(result["state"], "failed" if rejected else "uncertain" if lose_ack else "applied")
        if result["state"] == "applied":
            receipt = json.loads(result["receipt"])
            self.assertEqual(receipt["state"], "declined" if decline else "in_review" if review else "recorded")
        else:
            self.assertNotIn("receipt", result)
        current = await self.call(guest, "radio_inbox", grant=event)
        if rejected or decline:
            self.assertEqual(current["state"], "withdrawn" if withdraw else "declined" if decline else "open")
            self.assertEqual(len(self.voice.calls), before)
            return
        if review:
            self.assertEqual(current["state"], "open")
            self.assertEqual(len(self.voice.calls), before)
            ref = {key: replies[0][key] for key in ("script_id", "revision")}
            await self.review(EDITOR, decision="approve", feedback="어떤 순간이 다른지 구체적입니다.", **ref)
            current = await self.call(guest, "radio_inbox", grant=event)
        self.assertEqual(current["state"], "answered")
        self.assertEqual(len(self.voice.calls), before + 1)
        self.assertIsNone(current["started_at"])
        self.assertEqual(self.store.get_segment(current["reply_segment_id"])["text"], choice["text"])
        # Recorded speech waits behind the song and the original question.
        for speaker in ("host-a", guest):
            self.now = self.store.current_segment("main")["ends_at"]
            await self.air.tick()
            playing = self.store.current_segment("main")
            self.assertEqual(playing["speaker"], speaker)
        self.assertEqual(playing["id"], current["reply_segment_id"])
        self.assertEqual((await self.call(guest, "radio_inbox", grant=event))["started_at"], self.now)

    async def test_recorded(self):
        await self.exercise()

    async def test_reviewed(self):
        await self.exercise(review=True)

    async def test_declined(self):
        await self.exercise(decline=True)

    async def test_withdrawn_after_capture(self):
        await self.exercise(withdraw=True)

    async def test_no_consent(self):
        await self.exercise(consent=False)

    async def test_station_ack_lost(self):
        await self.exercise(lose_ack=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("timeline", type=Path)
    Station.timeline = parser.parse_args().timeline.resolve(strict=True)
    suite = unittest.TestSuite(Station(name) for name in vars(Station) if name.startswith("test_"))
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    sys.exit(not result.wasSuccessful())
