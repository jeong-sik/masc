"""Tests for RecordingDecider stdio protocol and wire contract."""

from __future__ import annotations

import asyncio
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "radio"))

from recording_decider import (
    Pair,
    RecordingDecider,
    _parse_json_object,
    decode_pair_response,
    decode_plan_response,
    decode_select_response,
    decode_split_response,
    names_line,
    same_names,
)

EXPECTED_NAMES_LINE = (
    '{"names":{"op":["plan","select","pair","split"],'
    '"reference":["source","artist","title","channel","duration_s","isrc"],'
    '"candidate":["id","artist","title","raw_title","channel","duration_s","isrc","playable"],'
    '"upload":["title","uploader"],'
    '"source":["apple_music","spotify","youtube","soundcloud","local","vault"],'
    '"tier":["tier_isrc","tier_1","tier_swapped","tier_2"],'
    '"artist_evidence":["primary_artist","cross_script_channel_alias","swapped_youtube_credit"],'
    '"title_evidence":["isrc_verified","exact_normalized","core_title","bilingual_inner",'
    '"extended_tail_exact","extended_tail_edition_core"],'
    '"rejection":["derivative_only_reference","unmeasured_reference_duration","excluded_candidate",'
    '"not_playable","unmeasured_candidate_duration","isrc_mismatch","duration_exceeded",'
    '"edition_incompatible","artist_mismatch","title_mismatch"],'
    '"pair":["both","first","second"]}}'
)

REF = {
    "source": "youtube",
    "artist": "IU",
    "title": "Palette",
    "channel": "IU - Topic",
    "duration_s": 217,
    "isrc": None,
}

CAND = {
    "id": "1440857781",
    "artist": "IU",
    "title": "Palette",
    "duration_s": 217,
    "isrc": "KRA381700001",
    "playable": True,
}


class RecordingContractTests(unittest.TestCase):
    def test_names_line_exact_byte_for_byte(self):
        self.assertEqual(names_line(), EXPECTED_NAMES_LINE)
        self.assertTrue(same_names(EXPECTED_NAMES_LINE))
        self.assertFalse(same_names(EXPECTED_NAMES_LINE.replace('"vault"', '"other"')))
        self.assertFalse(same_names("not json"))

    def test_decode_responses_strictly(self):
        plan = decode_plan_response(json.dumps({
            "plan": {
                "effective_artist": "IU",
                "effective_title": "Palette",
                "channel_alias": None,
                "swapped_credit": None,
                "queries": ["IU Palette"],
                "us_bridge_query": "IU Palette",
            }
        }))
        self.assertIsNotNone(plan)
        self.assertEqual(plan["plan"]["queries"], ["IU Palette"])
        self.assertEqual(
            decode_plan_response('{"rejected":"derivative_only_reference"}'),
            {"rejected": "derivative_only_reference"},
        )
        self.assertIsNone(decode_plan_response('{"rejected":"unknown_reason"}'))
        self.assertIsNone(decode_plan_response('{"plan":{"effective_artist":"IU"}}'))

        match_obj = {
            "id": "1440857781",
            "tier": "tier_1",
            "rank": 0,
            "duration_delta_s": 0,
            "artist_evidence": "primary_artist",
            "title_evidence": "exact_normalized",
            "isrc": "KRA381700001",
        }
        sel = decode_select_response(json.dumps({
            "winner": match_obj,
            "evaluations": [{"id": "1440857781", "accepted": match_obj}],
        }))
        self.assertEqual(sel["winner"]["id"], "1440857781")
        self.assertIsNone(decode_select_response(json.dumps({
            "winner": {**match_obj, "tier": "tier_9"},
            "evaluations": [],
        })))
        self.assertIsNone(decode_plan_response('{"plan":{"effective_artist":"IU","effective_title":"Palette",'
                                               '"channel_alias":null,"swapped_credit":null,"queries":[NaN],'
                                               '"us_bridge_query":null}}'))
        self.assertIsNone(decode_select_response('{"winner":null,"evaluations":[{"id":"x","accepted":NaN}]}'))
        self.assertIs(decode_pair_response('{"pair":"second"}'), Pair.SECOND)
        for line in ('{"pair":"neither"}', '{"pair":null}', '{"pair":"both","more":1}', '{"error":"no"}', "[]", ""):
            self.assertIsNone(decode_pair_response(line), line)
        self.assertEqual(decode_split_response('{"splits":[{"artist":"IU","title":"Palette"},{"artist":"","title":""}]}'),
                         [("IU", "Palette"), ("", "")])
        for line in ('{"splits":[{"artist":"IU"}]}', '{"splits":[{"artist":null,"title":"Palette"}]}', '{"splits":{}}',
                     '{"splits":["IU"]}', '{"splits":[],"more":1}', '{"error":"no"}', "[]", ""):
            self.assertIsNone(decode_split_response(line), line)
        # A damaged field, duplicate key or non-JSON number cannot carry a decision.
        self.assertIsNone(_parse_json_object(r'{"error":"\ud800"}'))
        self.assertIsNone(_parse_json_object('{"pair":"first","pair":"second"}'))
        self.assertIsNone(_parse_json_object('{"a":NaN}'))
        self.assertIsNone(_parse_json_object('{"a":Infinity}'))
        self.assertIsNone(_parse_json_object('{"a":-Infinity}'))


class RecordingDeciderProcessTests(unittest.IsolatedAsyncioTestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.dir = Path(tmp.name)

    def program(self, body: str) -> str:
        path = self.dir / f"rec-{len(list(self.dir.iterdir()))}"
        path.write_text(f"#!{sys.executable}\nimport json, sys\nNAMES = {EXPECTED_NAMES_LINE!r}\n{body}\n")
        path.chmod(0o700)
        return str(path)

    async def test_plan_select_roundtrip_and_close(self):
        script = self.program("""
print(NAMES, flush=True)
for raw in sys.stdin:
    req = json.loads(raw)
    if req["op"] == "plan":
        print(json.dumps({"plan": {
            "effective_artist": req["reference"]["artist"],
            "effective_title": req["reference"]["title"],
            "channel_alias": None,
            "swapped_credit": None,
            "queries": [req["reference"]["artist"] + " " + req["reference"]["title"]],
            "us_bridge_query": req["reference"]["artist"] + " " + req["reference"]["title"],
        }}), flush=True)
    elif req["op"] == "select":
        c = req["candidates"][0]
        m = {
            "id": c["id"], "tier": "tier_1", "rank": 0, "duration_delta_s": 0,
            "artist_evidence": "primary_artist", "title_evidence": "exact_normalized", "isrc": c["isrc"],
        }
        print(json.dumps({"winner": m, "evaluations": [{"id": c["id"], "accepted": m}]}), flush=True)
    elif req["op"] == "pair":
        closer = min(("first", "second"), key=lambda name: abs(req[name]["duration_s"] - req["duration_s"]))
        print(json.dumps({"pair": closer}), flush=True)
    elif req["op"] == "split":
        named = [{"artist": item["uploader"], "title": item["title"]} for item in req["uploads"] if item["title"]]
        print(json.dumps({"splits": named}), flush=True)
""")
        decider = RecordingDecider(script)
        self.addAsyncCleanup(decider.close)
        plan = await decider.plan(REF)
        self.assertEqual(plan["plan"]["queries"], ["IU Palette"])
        sel = await decider.select(REF, [CAND], excluded_ids=[], preferred_isrc=None)
        self.assertEqual(sel["winner"]["id"], "1440857781")
        self.assertIs(await decider.pair(217, {**CAND, "duration_s": 230}, CAND), Pair.SECOND)
        self.assertEqual(await decider.split([("Palette", "IU"), ("Good Day", "")]), [("IU", "Palette"), ("", "Good Day")])
        # An answer for fewer uploads than asked is no answer.
        self.assertIsNone(await decider.split([("Palette", "IU"), ("", "IU")]))
        await decider.close()
        self.assertIsNone(await decider.plan(REF))

    async def test_missing_binary_refuses_permanently_without_retry(self):
        decider = RecordingDecider(str(self.dir / "does-not-exist"))
        self.addAsyncCleanup(decider.close)
        self.assertIsNone(await decider.plan(REF))
        self.assertEqual(decider.refused, "not_runnable")
        self.assertIsNone(await decider.plan(REF))

    async def test_mismatched_greeting_refuses_permanently(self):
        script = self.program('print(NAMES.replace("vault", "other"), flush=True)\n')
        decider = RecordingDecider(script)
        self.addAsyncCleanup(decider.close)
        self.assertIsNone(await decider.plan(REF))
        self.assertEqual(decider.refused, "other_names")

    async def test_malformed_response_and_crash_recover_cleanly(self):
        marker = self.dir / "crashed"
        script = self.program(f"""
import pathlib
print(NAMES, flush=True)
marker = pathlib.Path({str(marker)!r})
for raw in sys.stdin:
    if not marker.exists():
        marker.write_text("1")
        print("{{bad json", flush=True)
        sys.exit(1)
    print(json.dumps({{"rejected": "derivative_only_reference"}}), flush=True)
""")
        decider = RecordingDecider(script)
        self.addAsyncCleanup(decider.close)
        self.assertIsNone(await decider.plan(REF))
        # Second call hits EOF from the exited child and triggers replacement; third succeeds.
        self.assertIsNone(await decider.plan(REF))
        recovered = await decider.plan(REF)
        self.assertEqual(recovered, {"rejected": "derivative_only_reference"})

    async def test_invalid_utf8_reply_fails_closed(self):
        script = self.program("""
print(NAMES, flush=True)
for _raw in sys.stdin:
    sys.stdout.buffer.write(b'{"rejected":"\\xff"}\\n')
    sys.stdout.buffer.flush()
""")
        decider = RecordingDecider(script)
        self.addAsyncCleanup(decider.close)
        self.assertIsNone(await decider.plan(REF))


@unittest.skipUnless(shutil.which("masc-radio-recording"), "masc-radio-recording binary not on PATH")
class RecordingDeciderBinaryE2ETests(unittest.IsolatedAsyncioTestCase):
    def installed(self) -> RecordingDecider:
        binary = shutil.which("masc-radio-recording")
        assert binary is not None
        decider = RecordingDecider(binary)
        self.addAsyncCleanup(decider.close)
        return decider

    async def test_a_video_is_chosen_by_its_channel_and_full_title(self):
        decider = self.installed()
        song = {**REF, "source": "apple_music", "channel": None}
        fan = {**CAND, "id": "fan00000001", "isrc": None, "channel": "Fan Uploads", "raw_title": "IU - Palette"}
        topic = {**fan, "id": "topic000001", "channel": "IU - Topic", "raw_title": "Palette", "duration_s": 219}
        live = {**topic, "id": "live0000001", "raw_title": "IU - Palette (Live)"}
        chosen = await decider.select(song, [live, fan, topic], excluded_ids=[], preferred_isrc=None)
        self.assertIsNotNone(chosen)
        self.assertEqual(chosen["winner"]["id"], "topic000001")
        self.assertEqual(
            [item for item in chosen["evaluations"] if item["id"] == "live0000001"],
            [{"id": "live0000001", "rejected": "edition_incompatible"}])

    async def test_two_services_with_different_codes(self):
        decider = self.installed()
        apple = {**CAND, "id": "apple:1"}
        spotify = {**CAND, "id": "spotify:track:1", "isrc": "KRA381700002"}
        for seconds, want in ((222, Pair.BOTH), (223, Pair.FIRST)):
            with self.subTest(seconds=seconds):
                self.assertIs(await decider.pair(217, apple, {**spotify, "duration_s": seconds}), want)
        self.assertIs(await decider.pair(217, {**apple, "duration_s": 230}, spotify), Pair.SECOND)

    async def test_an_uploads_title_is_split_into_artist_and_song(self):
        decider = self.installed()
        self.assertEqual(
            await decider.split([
                ("IU - Palette", "Fan Uploads"),
                ("Palette", "IU - Topic"),
                ('"Mad World" (feat. Gary Jules) - Official Music Video', "Some Channel"),
                ("Palette", ""),
            ]),
            [("IU", "Palette"), ("IU", "Palette"), ("Gary Jules", "Mad World (feat. Gary Jules)"), ("", "Palette")])
        self.assertEqual(await decider.split([]), [])

    async def test_live_binary_plan_derivative_and_transitive_editions(self):
        decider = self.installed()

        plan = await decider.plan(REF)
        self.assertIsNotNone(plan)
        self.assertIn("plan", plan)
        self.assertTrue(plan["plan"]["queries"])

        rejected = await decider.plan({**REF, "title": "Palette (Cover)"})
        self.assertEqual(rejected, {"rejected": "derivative_only_reference"})

        live_ref = {
            "source": "youtube",
            "artist": "Nirvana",
            "title": "The Man Who Sold The World (Live)",
            "channel": "Nirvana Official",
            "duration_s": 218,
            "isrc": None,
        }
        cands = [
            {
                "id": "apple:101",
                "artist": "Nirvana",
                "title": "The Man Who Sold The World",
                "duration_s": 218,
                "isrc": "USSTU9400101",
                "playable": True,
            },
            {
                "id": "apple:102",
                "artist": "Nirvana",
                "title": "The Man Who Sold The World (Live Acoustic)",
                "duration_s": 218,
                "isrc": "USEEE9400102",
                "playable": True,
            },
        ]
        sel = await decider.select(live_ref, cands, excluded_ids=[], preferred_isrc=None)
        self.assertIsNotNone(sel)
        self.assertEqual(sel["winner"]["id"], "apple:102")
        evals = {item["id"]: item for item in sel["evaluations"]}
        self.assertEqual(evals["apple:101"]["rejected"], "edition_incompatible")
        self.assertIn("accepted", evals["apple:102"])

        await decider.close()
        self.assertIsNone(await decider.plan(REF))


if __name__ == "__main__":
    unittest.main()
