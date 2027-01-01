"""Run the compiled Keeper timeline test against a temporary Radio worker.

Pass the paths to the timeline test and the add-on worker. The station uses its normal
MCP decoder, desk and playout clock. Speech synthesis and the model are
test doubles. No running MASC installation or network service is needed.
"""

import argparse
import asyncio
import json
import os
from pathlib import Path
import sys
import tomllib
import unittest

from radio_fixture import station_plan
from radio_script_desk_case import EDITOR, ScriptDeskCase
import radio_mcp


class Station(ScriptDeskCase):
    timeline: Path
    companion: Path

    async def exercise(self, *, review=False, decline=False, withdraw=False, lose_ack=False,
                       consent=True, withdraw_after_preflight=False):
        guest = "guest-c"
        steer = review or decline
        wiring = station_plan(self.cfg.read_text(), program=self.companion, steer=steer)
        outputs, declarations, patch = wiring["outputs"], wiring["webhooks"], wiring["patch"]
        self.air.wired_outputs.update(tomllib.loads(outputs)["world"]["outputs"])
        self.store.configure_returns(self.cfg_live.station, self.air.wired_outputs)
        ask = await self.review_invitation(ad_lib=not review)
        signal, event = self.reserve_invitation(ask)
        source = self.store.db.execute(
            "SELECT binding,return_binding,kind,payload_json FROM signals WHERE id=?", (signal,)
        ).fetchone()
        self.assertEqual(bool(source["return_binding"]), steer)
        sent = source["return_binding"] or source["binding"]
        binding, = (row for row in tomllib.loads(declarations)["webhooks"] if row["id"] == sent)
        output = binding["output_id"]
        cable, = (row for row in tomllib.loads(patch)["cables"]
                  if row["from"] == f"addon:radio/radio.out.{output}")
        self.assertEqual(cable["to"], f"keeper:{guest}.in.inbox")
        self.assertEqual(cable["wake"], "steer" if steer else "now")
        private = json.loads(source["payload_json"])
        # The timeline receives the public invitation on this output. The
        # native sender's loopback test checks these bytes against the wire.
        self.assertEqual(source["kind"], "radio_panel_ask")
        body = json.dumps({"delivery_id": signal,
                           "payload": {"kind": "radio_panel_ask", "channel": private["channel"]}},
                          separators=(",", ":"))
        choice = ({"decision": "decline", "reason": "자료를 더 확인하겠습니다."} if decline else
                  {"decision": "accept", "text": "북소리가 잠깐 비는 순간이 달라요.", "consent": consent})
        if consent is None:
            del choice["consent"]
        message = {
            "event": event, "output": output,
            "binding": binding,
            "body": body,
            "lose_ack": lose_ack,
        }
        replies = []
        captured = False
        calls = 0
        before = len(self.voice.calls)
        process = await asyncio.create_subprocess_exec(
            str(self.timeline), "--station", stdin=asyncio.subprocess.PIPE, stdout=asyncio.subprocess.PIPE,
            env={**os.environ, "TMPDIR": str(self.root)},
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
                    if withdraw and calls == 2:
                        # The second inbox read is only possible once the runner
                        # has committed the first question to its journal.
                        self.assertEqual(frame["tool"], "radio_inbox")
                        await self.call("host-a", "radio_panel_withdraw", ask_id=ask["ask_id"])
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
                    if withdraw_after_preflight and calls == 2:
                        # The second read was open, but the host withdraws
                        # while the provider is still awaiting admission.
                        self.assertEqual(frame["tool"], "radio_inbox")
                        self.assertEqual(message["structuredContent"]["state"], "open")
                        await self.call("host-a", "radio_panel_withdraw", ask_id=ask["ask_id"])
                    if not captured:
                        self.assertEqual(frame["tool"], "radio_inbox")
                        self.assertEqual(message["structuredContent"]["ask_id"], ask["ask_id"])
                        self.store.mark_signal_delivered(signal, event, self.now)
                        captured = True
                    if frame["tool"] == "radio_panel_reply":
                        replies.append(message["structuredContent"])
                process.stdin.close()
                self.assertEqual(await process.wait(), 0)
        finally:
            if process.returncode is None:
                process.kill()
                await process.wait()

        self.assertTrue(captured)
        withdraw = withdraw or withdraw_after_preflight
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
        receipt = None
        if result["state"] == "applied":
            receipt = json.loads(result["receipt"])
            self.assertEqual(receipt["state"], "declined" if decline else "in_review" if review else "recorded")
            self.assertEqual((receipt["ask_id"], receipt["webhook_event_id"]), (ask["ask_id"], event))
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
            ref = {key: receipt[key] for key in ("script_id", "revision")}
            self.assertEqual(ref, {key: replies[0][key] for key in ref})
            self.assertEqual(current["reply_script"], {**ref, "state": "in_review"})
            await self.review(EDITOR, decision="approve", feedback="어떤 순간이 다른지 구체적입니다.", **ref)
            current = await self.call(guest, "radio_inbox", grant=event)
        self.assertEqual(current["state"], "answered")
        if not review:
            self.assertEqual(current["reply_segment_id"], replies[0]["segment"]["id"])
            if not lose_ack:
                self.assertEqual(current["reply_segment_id"], receipt["segment_id"])
        self.assertEqual(self.voice.calls[before:], [(guest, choice["text"])])
        self.assertIsNone(current["started_at"])
        self.assertEqual(self.store.get_segment(current["reply_segment_id"])["text"], choice["text"])
        # Recorded speech waits behind the song and the original question.
        playing = self.store.current_segment("main")
        self.assertEqual((playing["kind"], playing["track_id"]), ("track", self.track["id"]))
        original = self.store.get_panel_ask(ask["ask_id"])
        for speaker, segment_id, text in (
            ("host-a", original["ask_segment_id"], ask["host_text"]),
            (guest, current["reply_segment_id"], choice["text"]),
        ):
            self.now = playing["ends_at"]
            await self.air.tick()
            playing = self.store.current_segment("main")
            self.assertEqual((playing["kind"], playing["id"]), ("voice", segment_id))
            self.assertEqual((playing["speaker"], playing["text"]), (speaker, text))
        self.assertEqual((await self.call(guest, "radio_inbox", grant=event))["started_at"], self.now)

    async def test_recorded(self):
        await self.exercise()

    async def test_reviewed(self):
        await self.exercise(review=True)

    async def test_declined(self):
        await self.exercise(decline=True)

    async def test_withdrawn_after_capture(self):
        await self.exercise(withdraw=True)

    async def test_withdrawal_during_provider_wait(self):
        await self.exercise(withdraw_after_preflight=True)

    async def test_missing_consent(self):
        await self.exercise(consent=None)

    async def test_explicitly_denied_consent(self):
        await self.exercise(consent=False)

    async def test_station_ack_lost(self):
        await self.exercise(lose_ack=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("timeline", type=Path)
    parser.add_argument("companion", type=Path)
    options = parser.parse_args()
    Station.timeline = options.timeline.resolve(strict=True)
    Station.companion = options.companion.resolve(strict=True)
    suite = unittest.TestSuite(Station(name) for name in vars(Station) if name.startswith("test_"))
    result = unittest.TextTestRunner(verbosity=2).run(suite)
    sys.exit(not result.wasSuccessful())
