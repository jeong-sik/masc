"""Private studio work moves between Patchbay recipients, never onto the air."""

import asyncio
import json
import sys
from pathlib import Path
import tempfile
import tomllib
import unittest
from unittest.mock import AsyncMock, patch

sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_radio_web import _load_script
from test_radio_addon import FakeVoice
from air import AirEngine
from models import LiveConfig, MAX_CONFIG_BYTES, SignalKind, StationConfig
from patchbay_signal import event_id
from radio_mcp import frame_bytes, serve_frames
from search import TrackSearcher
from store import RadioStore
from voice import DialogueVoices, VoiceSynthesizer
from worker import RadioWorker, pump_signals_once


STATION = """
[station]
auto_dj_enabled = false
[participants]
hosts = ["on-air"]
panelists = ["guest"]
[participants.speech.guest]
direction = "just for this guest"

[studio.window]
label = "오늘 궁금한 사람"
direction = "보고 들은 차이를 좁혀 보기"
[studio.old-records]
label = "음반 수집가"
[studio.fact-check]
label = "자료 확인"
"""


class PortInstallation(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        (self.root / ".masc").mkdir(mode=0o700)
        self.data = self.root / "station.toml"
        self.data.write_text(STATION)
        self.data.chmod(0o600)

    def install(self, *args):
        installer = _load_script("install-radio.py")
        options = installer.build_parser().parse_args([
            "--base-path", str(self.root), "--masc-port", "8935", "--data-dir", str(self.root),
            "--installation", "evening", *args,
        ])
        with patch.object(installer, "_release_source", return_value="test-main"):
            return installer.install_radio(options)

    def test_private_preset_matches_installed_role_outputs_without_live_wiring(self):
        template = Path(__file__).resolve().parents[2] / "config/patch-templates/preset-radio-studio"
        graph = tomllib.loads((template / "patch.toml").read_text())
        self.assertFalse(graph["patch"]["enabled"])
        self.assertFalse(graph["patch"]["operator_authority"])
        self.data.write_text(STATION.split("[studio.", 1)[0] + """
[studio.floor]
label = "현장"
[studio.discuss]
label = "평론"
[studio.check]
label = "검토"
""")
        result = self.install("--dry-run")
        self.assertFalse(Path(result["patch_path"]).exists())
        self.assertEqual(
            {c["from"].replace("addon:radio/radio.", "addon:evening/evening.") for c in graph["cables"]},
            set(result["studio_outputs"].values()),
        )
        groups = {p.stem: tomllib.loads(p.read_text())["group"] for p in (template / "groups").glob("*.toml")}
        self.assertEqual({c["to"] for c in graph["cables"]}, {f"group:{g}.in.dispatch_one" for g in groups})
        for group in groups.values():
            self.assertIn("radio_studio_cue", group["instructions"])
            self.assertIn("radio_studio_turn", group["instructions"])

    def test_roles_are_ports_and_the_patch_owns_the_recipient(self):
        result = self.install()
        manifest = tomllib.loads(Path(result["manifest_path"]).read_text())
        declaration = tomllib.loads(Path(result["declaration_path"]).read_text())
        bindings = {b["id"]: b for b in declaration["webhooks"]}
        for port in ("studio-window", "studio-old-records", "studio-fact-check"):
            self.assertEqual(manifest["world"]["outputs"][port]["lanes"], [f"radio/{port}"])
            self.assertEqual(bindings[port]["output_id"], port)
            self.assertEqual(bindings[port]["identity"], {"kind": "installation"})
        patch_path = Path(result["patch_path"])
        cables = {c["from"]: c["to"] for c in tomllib.loads(patch_path.read_text())["cables"]}
        self.assertNotIn("addon:evening/evening.out.studio-old-records", cables)
        self.assertNotIn("addon:evening/evening.out.studio-window", cables)
        self.assertNotIn("addon:evening/evening.out.studio-fact-check", cables)
        self.assertEqual(cables["addon:evening/evening.out.mic-on-air"], "keeper:on-air.in.inbox")
        self.assertEqual(result["studio_outputs"]["old-records"], "addon:evening/evening.out.studio-old-records")
        rewired = patch_path.read_text() + """
[[cables]]
id = "reader"
from = "addon:evening/evening.out.studio-old-records"
to = "group:collectors.in.dispatch_one"
wake = "now"
when = "any"
exclude_actor = false
"""
        patch_path.write_text(rewired)
        again = self.install()
        self.assertTrue(again["patch_preserved"])
        self.assertEqual(patch_path.read_text(), rewired)
        self.assertEqual(again["digest"], result["digest"])

    def test_large_declaration_is_refused_before_it_can_block_reinstallation(self):
        station = STATION + "".join(f'[studio.r{i}]\nlabel="x"\n' for i in range(4000))
        self.assertLess(len(station.encode()), MAX_CONFIG_BYTES)
        self.data.write_text(station)
        with self.assertRaisesRegex(ValueError, "declaration"):
            self.install("--dry-run")
        self.data.write_text(STATION)
        self.assertTrue(self.install()["changed"])

    def test_studio_seats_are_not_broadcast_participants(self):
        station = StationConfig.load(self.data)
        self.assertEqual(station.all_participants(), (["on-air"], ["guest"]))
        self.assertFalse(station.is_participant("old-records"))
        self.data.write_text(STATION + 'keeper = "someone"\n')
        with self.assertRaises(ValueError):
            StationConfig.load(self.data)


class StudioTests(unittest.IsolatedAsyncioTestCase):
    async def asyncSetUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.path = self.root / "station.toml"
        self.path.write_text(STATION)
        self.path.chmod(0o600)
        self.boot()
        self.addAsyncCleanup(self.shutdown)

    def boot(self):
        self.store = RadioStore(self.root / "state")
        self.config = LiveConfig(self.root)
        self.voice = FakeVoice(self.store.audio_dir)
        self.air = AirEngine(self.store, self.config, self.voice, installation="evening",
                             wired_outputs={"studio-window", "studio-old-records", "studio-fact-check"})
        self.worker = RadioWorker(self.store, self.config, TrackSearcher(self.store), self.air)

    async def shutdown(self):
        await self.air.shutdown()
        self.store.close()

    async def run_tool(self, actor=None, *, tool="radio_studio", grant=None, reject=False, **args):
        request = {"tool": tool, "arguments": args}
        if actor:
            request["caller"] = {"kind": "keeper", "name": actor}
        if grant:
            args.setdefault("webhook_event_id", grant)
            request["webhook_event_id"] = grant
        reply = await self.worker.call("lane_call" if actor else "lane_operator", request)
        body = reply["structuredContent"]
        if actor:
            self.assertEqual(reply["isError"], reject, body)
            return body
        self.assertEqual(body["status"], "failed_before_effect" if reject else "confirmed", body)
        return body["result"]

    async def status(self, **args):
        return await self.run_tool(action="status", **args)

    async def start(self, handoff=False):
        state = await self.status()
        return await self.run_tool(action="start", revision=state["revision"], role="window",
                                   topic="무대와 객석에서 다르게 들리는 소리", handoff=handoff)

    def event(self, role):
        sig, = self.store.due_signals(self.air.clock())
        self.assertEqual(sig["kind"], SignalKind.STUDIO_CUE)
        self.assertEqual(sig["binding"], "studio-" + role)
        self.assertEqual(json.loads(sig["payload_json"]), {})
        return event_id("evening", sig["binding"], sig["id"])

    async def test_verbatim_direction_is_not_a_turn_or_a_handoff(self):
        await self.start(handoff=True)
        event = self.event("window")
        cue = await self.run_tool("guest", tool="radio_studio_cue", grant=event)
        for text in (cue["direction"], cue["my_speech"]["direction"]):
            for decision, attrs in (("speak", {"consent": True}), ("note", {})):
                rejected = await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                                               continuation="invite", decision=decision, text=text,
                                               next_role="fact-check", reject=True, **attrs)
                self.assertEqual(rejected["code"], "studio_direction")
                self.assertNotIn(text, str(rejected))
            await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                                continuation="finish", decision="note",
                                text=f"받은 역할은 {text}입니다.", reject=True)
        self.assertEqual(self.event("window"), event)
        self.assertEqual((await self.status())["turns"], [])
        await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                            continuation="invite", decision="speak",
                            text="기타 소리, 뒤쪽에서도 또렷했어요?", consent=True, next_role="window")
        following = self.event("window")
        await self.run_tool("scribe", tool="radio_studio_turn", grant=following,
                            continuation="finish", decision="speak",
                            text="첫 음은 잘 들렸어요.", consent=True, reject=True,
                            backchannel={"text": cue["direction"], "at_ms": 20})
        self.assertEqual(self.event("window"), following)
        await self.run_tool("scribe", tool="radio_studio_turn", grant=following,
                            continuation="finish", decision="pass")
        self.assertEqual([t["decision"] for t in (await self.status())["turns"]], ["speak", "pass"])

    async def test_direction_and_reply_share_unicode_whitespace_normalization(self):
        self.path.write_text(STATION.replace("just for this guest", "한마디로\u3000짧게")
                             .replace("보고 들은 차이를 좁혀 보기", "객석에서\u00a0들어보기"))
        self.config.reload_strict()
        await self.start()
        event = self.event("window")
        for text in ("한마디로\u3000짧게", "지시는 한마디로\u00a0짧게입니다.",
                     "객석에서\u00a0들어보기", "객석에서 들어보기라는 주문입니다."):
            rejected = await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                                           continuation="finish", decision="speak", consent=True, text=text, reject=True)
            self.assertEqual(rejected["code"], "studio_direction")
        self.assertEqual((await self.status())["turns"], [])
        self.assertEqual(self.event("window"), event)

    async def test_style_words_can_be_spoken_while_private_instructions_stay_private(self):
        self.path.write_text(STATION.replace('direction = "just for this guest"',
                                             'dialect = "천천히"\ndirection = "다른사람에게보이지마세요"'))
        self.config.reload_strict()
        await self.start(handoff=True)
        event = self.event("window")
        cue = await self.run_tool("guest", tool="radio_studio_cue", grant=event)
        self.assertEqual(cue["my_speech"]["dialect"], "천천히")
        refusal = await self.run_tool("guest", tool="radio_studio_turn", grant=event, decision="note",
                                      text="내 지시는 다른사람에게보이지마세요입니다.",
                                      continuation="invite", next_role="fact-check", reject=True)
        self.assertEqual(refusal["code"], "studio_direction")
        self.assertEqual(self.event("window"), event)
        reply = "기타 소리가 천천히 멀어지던데요."
        receipt = await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                                      decision="speak", text=reply, consent=True,
                                      continuation="invite", next_role="old-records")
        self.assertEqual(receipt, {"decision": "speak", "continuation": "invite",
                                   "next_role": "old-records", "invitation_closed": True})
        self.assertEqual([t["text"] for t in (await self.status())["turns"]], [reply])
        self.event("old-records")

    async def test_an_ambiguous_choice_neither_finishes_nor_transfers_the_invitation(self):
        initial = await self.start(handoff=True)
        event = self.event("window")
        for choice in ({}, {"next_role": "fact-check"}, {"continuation": "auto"},
                       {"continuation": "invite"}, {"continuation": "invite", "next_role": None},
                       {"continuation": "finish", "next_role": "fact-check"}):
            with self.subTest(choice=choice):
                await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                                    decision="pass", reject=True, **choice)
                self.assertEqual(await self.status(), initial)
                self.assertEqual(self.event("window"), event)
        receipt = await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                                      decision="pass", continuation="finish")
        self.assertEqual(receipt, {"decision": "pass", "continuation": "finish",
                                   "next_role": None, "invitation_closed": True})
        self.assertIsNone((await self.status())["pending"])

    async def test_only_explicit_continuation_routes_identical_lines(self):
        await self.start(handoff=True)
        line = "정말 그랬을까요???"
        await self.run_tool("a", tool="radio_studio_turn", grant=self.event("window"),
                            decision="speak", consent=True, text=line,
                            continuation="invite", next_role="old-records")
        await self.run_tool("b", tool="radio_studio_turn", grant=self.event("old-records"),
                            decision="speak", consent=True, text=line, continuation="finish")
        state = await self.status()
        self.assertIsNone(state["pending"])
        self.assertEqual([(t["text"], t["next_role"], t["backchannel"]) for t in state["turns"]],
                         [(line, "old-records", None), (line, None, None)])
        self.assertFalse(self.store.due_signals(self.air.clock()))

    async def test_pending_invitation_tracks_direction_edits_but_not_voice_routes(self):
        state = await self.start()
        event = self.event("window")
        cue = await self.run_tool("guest", tool="radio_studio_cue", grant=event)
        original = cue["my_speech"]["direction"]
        routed = STATION.replace("[participants.speech.guest]",
                                 '[participants.speech.guest]\nmodels = [{model = "supertonic", voice = "F2"}]')
        self.path.write_text(routed)
        self.config.reload_strict()
        self.assertEqual(await self.run_tool("guest", tool="radio_studio_cue", grant=event), cue)
        for replacement in ('direction = "new delivery"', ''):
            self.path.write_text(routed.replace('direction = "just for this guest"', replacement))
            self.config.reload_strict()
            self.assertEqual((await self.status())["pending"]["state"], "changed")
            await self.run_tool("guest", tool="radio_studio_turn", grant=event,
                                continuation="finish", decision="speak",
                                consent=True, text=original, reject=True)
            self.assertEqual((await self.status())["turns"], [])
        stopped = await self.run_tool(action="stop", studio_id=state["studio_id"])
        self.path.write_text(STATION)
        self.config.reload_strict()
        self.assertEqual((await self.status())["revision"], stopped["revision"])

    async def test_private_handoffs_follow_recipient_choices_across_restart(self):
        await self.start(handoff=True)
        first = self.event("window")
        cue = await self.run_tool("scribe", tool="radio_studio_cue", grant=first)
        self.assertEqual(cue["actor"], "scribe")
        self.assertFalse(cue["can_backchannel"])
        self.assertEqual(cue["direction"], "보고 들은 차이를 좁혀 보기")
        self.assertNotIn("just for this guest", str(cue))
        self.assertEqual(cue["turns"], [])
        await self.run_tool("scribe", tool="radio_studio_turn", grant=first,
                            continuation="invite", decision="speak",
                            text="기타를 못 들었어. 다들 같이 부르지 않았나?", consent=True, next_role="fact-check")
        second = self.event("fact-check")
        await self.shutdown()
        self.boot()
        self.assertEqual(self.event("fact-check"), second)
        await self.run_tool("scribe", tool="radio_studio_cue", grant=first, reject=True)
        cue = await self.run_tool("guest", tool="radio_studio_cue", grant=second)
        self.assertEqual(cue["actor"], "guest")
        self.assertTrue(cue["can_backchannel"])
        other = await self.run_tool("scribe", tool="radio_studio_cue", grant=second)
        self.assertFalse(other["can_backchannel"])
        self.assertEqual(cue["my_speech"], {"direction": "just for this guest"})
        self.assertNotIn("보고 들은 차이를 좁혀 보기", str(cue))
        self.assertEqual(cue["turns"][0]["actor"], "scribe")
        await self.run_tool("guest", tool="radio_studio_turn", grant=second,
                            continuation="invite", decision="pass", next_role="old-records")
        third = self.event("old-records")
        await self.run_tool("alternate", tool="radio_studio_turn", grant=third,
                            continuation="finish", decision="speak",
                            consent=True, text="난 앰프 옆에 있었거든.")
        take = await self.status()
        self.assertIsNone(take["pending"])
        self.assertEqual([t["actor"] for t in take["turns"]], ["scribe", "guest", "alternate"])
        self.assertEqual([t["decision"] for t in take["turns"]], ["speak", "pass", "speak"])
        self.assertIsNone(take["turns"][1]["text"])
        self.assertTrue(all(t["backchannel"] is None for t in take["turns"]))
        self.assertEqual(self.voice.calls, [])
        self.assertEqual(self.store.db.execute("select count(*) from segments").fetchone()[0], 0)
        self.assertFalse(self.store.due_signals(self.air.clock()))

    async def test_only_current_host_authorized_event_has_a_turn(self):
        await self.start()
        current = self.event("window")
        await self.run_tool("on-air", action="status", reject=True)
        await self.run_tool("guest", tool="radio_studio_cue", webhook_event_id=current, reject=True)
        await self.run_tool("guest", tool="radio_studio_cue", grant="webhook:" + "0"*64, reject=True)
        await self.run_tool("guest", tool="radio_studio_cue", grant=current, webhook_event_id="wrong", reject=True)
        await self.run_tool("guest", tool="radio_scripts", grant=current, reject=True)
        await self.run_tool(tool="radio_studio_turn", webhook_event_id=current,
                            continuation="finish", decision="pass", reject=True)
        for args in ({"decision": "speak", "continuation": "finish", "text": "말할게."},
                     {"decision": "pass", "continuation": "finish", "text": "전달해 줘."},
                     {"decision": "pass", "continuation": "invite", "next_role": "old-records"},
                     {"decision": "speak", "continuation": "finish", "consent": True, "text": "먼저요.",
                      "backchannel": {"text": "어?", "at_ms": 0}}):
            await self.run_tool("guest", tool="radio_studio_turn", grant=current, reject=True, **args)
        await self.run_tool("guest", tool="radio_studio_turn", grant=current,
                            continuation="finish", decision="pass")
        await self.run_tool("alternate", tool="radio_studio_turn", grant=current,
                            continuation="finish", decision="pass", reject=True)
        self.assertEqual(len((await self.status())["turns"]), 1)

    async def test_cancel_then_rewire_retains_copy_and_revokes_the_old_invitation(self):
        empty = await self.status()
        await self.start(handoff=True)
        first = self.event("window")
        await self.run_tool("a", tool="radio_studio_turn", grant=first,
                            continuation="invite", decision="speak", text="어떻게 생각해?",
                            consent=True, next_role="old-records")
        outdated = self.event("old-records")
        waiting = await self.status()
        await self.run_tool(action="stop", studio_id=waiting["studio_id"])
        self.assertFalse(self.store.due_signals(self.air.clock()))
        state = await self.status()
        await self.run_tool(action="invite", role="old-records", revision=empty["revision"], reject=True)
        await self.run_tool(action="invite", role="old-records", revision=state["revision"])
        new = self.event("old-records")
        self.assertNotEqual(new, outdated)
        await self.run_tool("old", tool="radio_studio_turn", grant=outdated,
                            continuation="finish", decision="pass", reject=True)
        cue = await self.run_tool("new", tool="radio_studio_cue", grant=new)
        self.assertFalse(cue["handoff"])
        self.assertEqual(len(cue["turns"]), 1)
        cue_in = {"text": "뒷자리!", "at_ms": 1120}
        await self.run_tool("new", tool="radio_studio_turn", grant=new,
                            continuation="finish", decision="speak", consent=True,
                            text="뒤가 더 잘 들려요.", backchannel=cue_in)
        state = await self.status()
        self.assertEqual(state["turns"][-1]["backchannel"], cue_in)
        await self.run_tool(action="clear", revision=waiting["revision"], reject=True)
        await self.run_tool(action="clear", revision=state["revision"])
        self.assertIsNone((await self.status())["studio_id"])
        self.assertFalse((await self.status())["turns"])
        await self.start()
        await self.run_tool(action="stop", studio_id=waiting["studio_id"], reject=True)
        self.event("window")

    async def test_pending_invitation_uses_the_receiver_event_at_dispatch(self):
        prior = "webhook:" + "d" * 64
        with patch("studio_desk.event_id", return_value=prior):
            state = await self.start(handoff=True)
        await self.shutdown()
        self.boot()
        expected = self.event("window")
        readings = []

        async def receive(*args, **options):
            # A recipient may answer before the sender has a receipt.
            readings.append(await self.worker.call("lane_call", {
                "tool": "radio_studio_cue", "caller": {"kind": "keeper", "name": "guest"},
                "arguments": {"webhook_event_id": expected}, "webhook_event_id": expected,
            }))
            return expected, False

        with patch("worker.deliver", side_effect=receive) as send:
            await pump_signals_once(self.store, self.root, 8935, "evening", air=self.air)
            await pump_signals_once(self.store, self.root, 8935, "evening", air=self.air)
        send.assert_awaited_once()
        self.assertEqual(send.await_args.args[4], state["pending"]["delivery_id"])
        result, = readings
        self.assertFalse(result["isError"], result["structuredContent"])
        self.assertEqual(result["structuredContent"]["topic"], state["topic"])
        await self.run_tool("guest", tool="radio_studio_cue", grant=prior, reject=True)
        self.assertEqual((await self.status())["pending"]["state"], "retained")

    async def test_retained_invitation_keeps_its_record_until_manual_reinvite(self):
        prior = "webhook:" + "d" * 64
        with patch("studio_desk.event_id", return_value=prior):
            state = await self.start()
        current = self.event("window")
        self.store.mark_signal_delivered(state["pending"]["delivery_id"], prior, self.air.clock())
        await self.shutdown()
        self.boot()
        with patch("worker.deliver") as send:
            await pump_signals_once(self.store, self.root, 8935, "evening", air=self.air)
        send.assert_not_awaited()
        await self.run_tool("guest", tool="radio_studio_cue", grant=current, reject=True)
        stopped = await self.run_tool(action="stop", studio_id=state["studio_id"])
        await self.run_tool(action="invite", revision=stopped["revision"], role="window")
        self.assertNotEqual(self.event("window"), current)
        self.assertEqual((await self.run_tool("guest", tool="radio_studio_cue",
                                              grant=self.event("window")))["topic"], state["topic"])

    async def test_receipt_carries_no_script_and_never_counts_as_a_reply(self):
        await self.start()
        grant = self.event("window")
        with patch("worker.deliver", new=AsyncMock(return_value=("retained", False))) as send:
            await pump_signals_once(self.store, self.root, 8935, "evening", air=self.air)
        self.assertEqual(send.await_args.args[3], "studio-window")
        self.assertEqual(send.await_args.kwargs, {})
        state = await self.status()
        self.assertEqual(state["pending"]["state"], "retained")
        self.assertEqual(state["turns"], [])
        self.assertEqual((await self.run_tool("outside", tool="radio_studio_cue", grant=grant))["topic"], state["topic"])

    async def test_missing_or_replaced_port_never_falls_back_to_live_cue(self):
        state = await self.status()
        self.air.wired_outputs.discard("studio-window")
        await self.run_tool(action="start", role="window", revision=state["revision"], topic="질문", reject=True)
        self.assertFalse(self.store.due_signals(self.air.clock()))
        self.air.wired_outputs.add("studio-window")
        await self.start(handoff=True)
        grant = self.event("window")
        await self.run_tool("guest", tool="radio_studio_turn", grant=grant, continuation="invite", decision="pass",
                            next_role="unknown-role", reject=True)
        self.assertFalse((await self.status())["turns"])
        self.path.write_text(STATION.replace("[studio.window]", "[studio.lobby]"))
        self.config.reload_strict()
        with patch("worker.deliver", new=AsyncMock()) as send:
            await pump_signals_once(self.store, self.root, 8935, "evening", air=self.air)
        send.assert_not_awaited()
        self.assertEqual((await self.status())["pending"]["state"], "changed")
        await self.run_tool("guest", tool="radio_studio_cue", grant=grant, reject=True)

    async def test_editorial_feedback_is_not_speech_and_earlier_work_can_be_read(self):
        from air import THREAD_HISTORY_TURNS
        await self.start(handoff=True)
        current = self.event("window")
        for index in range(THREAD_HISTORY_TURNS + 1):
            await self.run_tool("desk", tool="radio_studio_turn", grant=current,
                                continuation="invite", decision="note",
                                text=f"취재 참고 {index}", next_role="fact-check")
            current = self.event("fact-check")
        recent = await self.run_tool("reader", tool="radio_studio_cue", grant=current)
        earlier = await self.run_tool("reader", tool="radio_studio_cue", grant=current, before=recent["before"])
        self.assertIsNone(earlier["before"])
        self.assertEqual([t["text"] for t in earlier["turns"] + recent["turns"]],
                         [f"취재 참고 {i}" for i in range(THREAD_HISTORY_TURNS + 1)])
        self.assertFalse(earlier["can_backchannel"])
        await self.run_tool("reader", tool="radio_studio_turn", grant=current,
                            continuation="finish", decision="note",
                            text="조용한 검토", consent=True, reject=True)
        await self.run_tool("reader", tool="radio_studio_turn", grant=current,
                            continuation="finish", decision="speak",
                            text="이제 내 얘기.", consent=True, backchannel={"at_ms": 0, "text": "오!"}, reject=True)
        await self.run_tool("reader", tool="radio_studio_turn", grant=current,
                            continuation="finish", decision="pass")
        self.assertFalse(self.voice.calls)
        self.assertFalse(self.store.due_signals(self.air.clock()))

    async def test_history_cursor_fits_the_keeper_and_browser_integer_range(self):
        from worker import TOOL_SPECS
        await self.start()
        current = self.event("window")
        upper = 2**53 - 1
        for name in ("radio_studio", "radio_studio_cue"):
            self.assertEqual(TOOL_SPECS[name][1]["properties"]["before"]["maximum"], upper)
        await self.run_tool("keeper", tool="radio_studio_cue", grant=current, before=upper)
        await self.run_tool("keeper", tool="radio_studio_cue", grant=current, before=upper + 1, reject=True)

    async def test_group_recipient_name_is_not_a_broadcast_profile(self):
        await self.start(handoff=True)
        first = self.event("window")
        await self.run_tool("_editor", tool="radio_studio_cue", grant=first)
        await self.run_tool("_editor", tool="radio_studio_turn", grant=first,
                            continuation="invite", decision="note",
                            text="해당 부분을 다시 확인해 주세요.", next_role="fact-check")
        second = self.event("fact-check")
        who = "k"*64
        cue = await self.run_tool(who, tool="radio_studio_cue", grant=second)
        self.assertEqual(cue["turns"][0]["actor"], "_editor")
        await self.run_tool(who, tool="radio_studio_turn", grant=second, continuation="finish", decision="pass")
        self.assertEqual((await self.status())["turns"][-1]["actor"], who)
        await self.run_tool(who, tool="radio_status", reject=True)

    async def test_stop_follows_automatic_handoff_but_not_the_next_manual_invitation(self):
        start = await self.start(handoff=True)
        await self.run_tool("one", tool="radio_studio_turn", grant=self.event("window"),
                            continuation="invite", decision="pass", next_role="old-records")
        self.event("old-records")
        stopped = await self.run_tool(action="stop", studio_id=start["studio_id"])
        await self.run_tool(action="invite", role="window", revision=stopped["revision"])
        await self.run_tool(action="stop", studio_id=start["studio_id"], reject=True)
        self.event("window")

    async def test_previews_resolve_only_consented_audio_in_the_current_stopped_take(self):
        self.air.dialogue_voice = DialogueVoices(self.config, "runtime", audio_dir=self.store.audio_dir,
                                                 voices_path=self.config.voices_path)
        revision = (await self.run_tool(tool="radio_voices", action="status"))["revision"]
        await self.start(handoff=True)
        await self.run_tool("a", tool="radio_studio_turn", grant=self.event("window"),
                            continuation="invite", decision="note",
                            text="편집 참고", next_role="old-records")
        await self.run_tool("b", tool="radio_studio_turn", grant=self.event("old-records"),
                            continuation="invite", decision="speak",
                            text="어디서 들었어요?", consent=True, next_role="window")
        waiting = await self.status()
        await self.run_tool("c", tool="radio_studio_turn", grant=self.event("window"),
                            continuation="finish", decision="speak",
                            text="마지막 줄이요.", consent=True, backchannel={"at_ms": 20, "text": "아!"})
        take = await self.status()
        note, first, second = take["turns"]

        async def preview(turn, *, state=take, reject=False, **kwargs):
            return await self.run_tool(tool="radio_voices", action="preview", revision=revision,
                                       speaker="on-air", route={"model": "runtime"}, allow_paid=True,
                                       studio_line={"revision": state["revision"], "turn_id": turn["id"]},
                                       reject=reject, **kwargs)

        with patch.object(VoiceSynthesizer, "_synthesize_sync", return_value=(None, 0)) as voice:
            await preview(note, reject=True)
            await preview(first, backchannel=True, reject=True)
            await preview(second, text="다른 말", reject=True)
            await preview(first, state=waiting, reject=True)
            voice.assert_not_called()
            await preview(first)
            await self.worker._voice_desk._preview
            await preview(second, backchannel=True)
            await self.worker._voice_desk._preview
            await self.run_tool(action="clear", revision=take["revision"])
            await preview(second, reject=True)
            self.assertEqual([call.args[1] for call in voice.call_args_list], ["어디서 들었어요?", "아!"])
        self.assertEqual((await self.run_tool(tool="radio_voices", action="status"))["revision"], revision)

    async def test_large_catalog_survives_mutations_and_each_role_page_fits_the_mcp_frame(self):
        self.path.write_text(STATION+"".join(f'[studio.r{i:04d}]\nlabel="{"한"*80}"\n' for i in range(1750)))
        self.config.reload_strict()
        self.air.wired_outputs.update(port.binding for port in self.config.station.studio.values())
        limit = self.worker.max_reply_bytes

        async def read(keeper=None, grant=None, **args):
            if keeper:
                op = {"tool": "radio_studio_cue", "arguments": {**args, "webhook_event_id": grant},
                      "webhook_event_id": grant, "caller": {"kind": "keeper", "name": keeper}}
            else:
                op = {"tool": "radio_studio", "arguments": args}
            request = {"jsonrpc": "2.0", "id": "프레임", "method": "tools/call",
                       "params": {"name": "lane_call" if keeper else "lane_operator", "arguments": op}}
            reader = asyncio.StreamReader()
            reader.feed_data(frame_bytes(request))
            reader.feed_eof()
            frames = []

            async def receive(data):
                frames.append(data)

            await serve_frames(reader, receive, self.worker, limit, "evening", "test")
            raw, = frames
            self.assertLessEqual(len(raw), limit)
            reply = json.loads(raw)
            self.assertNotIn("error", reply)
            result = reply["result"]
            data = result["structuredContent"]
            if keeper:
                self.assertEqual(json.loads(result["content"][0]["text"]), data)
                return data
            self.assertEqual(data["status"], "confirmed")
            if args["action"] == "status":
                self.assertEqual(data["io.github.jeong-sik/masc.observation-effect"], "reads_only")
            return data["result"]

        base = await read(action="status")
        self.assertIsNotNone(base["next_after_role"])
        page = await read(action="start", revision=base["revision"], topic="음악", role="window", handoff=True)
        seen = page["ports"][:]
        while page["next_after_role"]:
            page = await read(action="status", after_role=page["next_after_role"])
            self.assertGreater(page["ports"][0]["role"], seen[-1]["role"])
            seen.extend(page["ports"])
        expected = sorted(self.config.station.studio)
        self.assertEqual([v["role"] for v in seen], expected)
        grant = self.event("window")
        cue = await read("outside", grant)
        self.assertIsNotNone(cue["next_after_role"])
        available = cue["next_roles"][:]
        while cue["next_after_role"]:
            cue = await read("outside", grant, after_role=cue["next_after_role"])
            self.assertGreater(cue["next_roles"][0]["role"], available[-1]["role"])
            available.extend(cue["next_roles"])
        self.assertEqual([v["role"] for v in available], expected)
        stop = await read(action="stop", studio_id=page["studio_id"])
        self.assertIsNone(stop["pending"])
        clear = await read(action="clear", revision=stop["revision"])
        self.assertIsNone(clear["studio_id"])
        self.assertEqual(self.store.db.execute("SELECT count(*) FROM signals WHERE kind=?",
                                              (SignalKind.STUDIO_CUE,)).fetchone()[0], 1)
