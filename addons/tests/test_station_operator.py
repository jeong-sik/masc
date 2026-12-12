"""Validate the operator's interpretation of applied station routes and log pages."""

from contextlib import redirect_stderr
import importlib.util
import io
import json
from pathlib import Path
import tempfile
import unittest
from unittest.mock import Mock, patch

PATH = Path(__file__).resolve().parents[2] / "scripts/radio-station.py"
SPEC = importlib.util.spec_from_file_location("radio_station_cli", PATH)
cli = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(cli)


def snapshot(identifier="active", phase="attached"):
    owner = {"id": cli.INSTALLATION, "source_path": "station.toml", "revision": "bindings"}
    package = {"id": cli.INSTALLATION, "revision": "code", "outputs": {"air": {}, "page-alice": {}}}
    declaration = {"id": cli.INSTALLATION, "run_id": cli.INSTALLATION, "enabled": True,
                   "source_path": owner["source_path"], "desired_revision": "bindings", "applied_revision": "bindings",
                   "instance_id": identifier, "application": {"kind": "applied", "instance_id": identifier},
                   "package": package}
    worker = {"addon_id": cli.INSTALLATION, "run_id": cli.INSTALLATION, "revision": "code", "package": package,
              "instance_id": identifier, "incarnation": identifier, "runtime_presence": "live",
              "phase": {"kind": phase}, "configuration": owner}
    return {"configuration": {"complete": True, "declarations": [declaration]}, "instances": [worker]}


class TestLocalOperator(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.base = Path(directory.name).resolve()
        self.session = self.base / ".masc" / "auth" / "local-operator.session"
        self.session.parent.mkdir(parents=True)
        self.session.parent.chmod(0o700)
        self.session.parent.parent.chmod(0o700)
        self.cookie = "session.name:" + "id." + "a" * 64
        self.session.write_text(self.cookie + "\n")
        self.session.chmod(0o600)
        owner = patch.object(cli.subprocess, "check_output",
                             return_value=json.dumps({"status": "same_workspace", "server_answers": True}))
        self.owner = owner.start()
        self.addCleanup(owner.stop)

    def test_only_the_applied_declared_worker_receives_operator_calls(self):
        for phase in ("attached", "observing"):
            data = snapshot(phase=phase)
            live, = data["instances"]
            data["instances"].extend([
                {**live, "instance_id": "manual", "configuration": None},
                {**live, "instance_id": "other", "configuration": {**live["configuration"], "id": "other"}},
                {**live, "instance_id": "old", "runtime_presence": "retained"},
            ])
            with patch.object(cli.Operator, "http", side_effect=[
                    {"paths": {"effective_base_path": str(self.base)}}, {"csrf_token": "f" * 64}, data,
                    {"status": "confirmed", "result": {"ok": True}}]) as http:
                operator = cli.Operator(self.base, 1234)
                self.assertEqual(operator.call("station_status"), {"ok": True})
                params = http.call_args.args[1]
                self.assertEqual((params["instance_id"], params["expected_incarnation"]), ("active", "active"))

    def test_unapplied_or_wrong_worker_fails_closed(self):
        for key, value in (("enabled", False), ("instance_id", None), ("applied_revision", "old"),
                           ("application", {"kind": "cleaning"}),
                           ("application", {"kind": "applied", "instance_id": "different"})):
            data = snapshot()
            data["configuration"]["declarations"][0][key] = value
            with self.assertRaises(ValueError):
                cli.applied_instance(data)
        for key, value in (("phase", {"kind": "failed"}), ("configuration", None), ("incarnation", "old"),
                           ("revision", "old"), ("runtime_presence", "retained"), ("instance_id", "old"),
                           ("package", {"id": cli.INSTALLATION, "revision": "old"})):
            data = snapshot()
            data["instances"][0][key] = value
            with self.assertRaises(ValueError):
                cli.applied_instance(data)
        for key in ("id", "source_path", "revision"):
            data = snapshot()
            data["instances"][0]["configuration"][key] = "other"
            with self.assertRaises(ValueError):
                cli.applied_instance(data)

    def test_only_owner_controlled_session_files_are_accepted(self):
        self.assertEqual(cli.session_cookie(self.base), self.cookie)
        self.session.chmod(0o640)
        with self.assertRaises(ValueError):
            cli.session_cookie(self.base)
        self.session.chmod(0o600)
        original = self.session.rename(self.base / "other")
        self.session.symlink_to(original)
        with self.assertRaises(OSError):
            cli.session_cookie(self.base)

    def test_play_reports_changed_rejections_once_per_outage(self):
        # Exercise play's rediscovery callback and receive loop, with a
        # private test package and a single recovered frame between outages.
        addons = PATH.parent.parent / "addons"
        with patch.object(cli.sys, "path", [str(addons / "radio-station"), str(addons / "radio-dj"),
                                             str(addons), *cli.sys.path]):
            import receiver
        folder = self.base / ".masc/packages/radio-station/installed"
        folder.mkdir(parents=True)
        station = Mock(instance={"package": {"directory": str(folder)}})
        station.call.return_value = {"listener_url": "http://127.0.0.1:3101/#fixture"}
        login = cli.StationUnavailable("Use masc login to refresh the local operator session")
        port = cli.StationUnavailable("Select the port of the running workspace")
        attempts = [login, login, cli.HTTPException(self.cookie), ValueError(self.cookie),
                    login, port, station, port, station, port]

        def drain(listener, endpoint, launch):
            def next_attempt(seconds):
                if discover.call_count >= len(attempts):
                    listener.stop.set()

            with patch.object(listener.stop, "wait", side_effect=next_attempt):
                listener.receive(None)
            self.assertEqual(len(listener.frames), 1)

        output = io.StringIO()
        # Rediscovering the endpoint is not enough to clear a notice. The
        # listener must receive a frame before a fresh failure is reported.
        streams = [OSError(self.cookie), ((1, {}) for _ in range(1))]
        with (patch.object(cli.sys, "path", list(cli.sys.path)),
              patch.object(cli, "Operator", side_effect=attempts) as discover,
              patch.object(receiver, "reserve", return_value=(None, None)),
              patch.object(receiver, "Dial"),
              patch.object(receiver.Endpoint, "frames", side_effect=streams),
              patch.object(receiver.Receiver, "play", drain), redirect_stderr(output)):
            cli.play(station, self.base, 1234, print_url=True)
        self.assertEqual(output.getvalue().splitlines(), [str(login), str(port), str(port)])
        self.assertNotIn(self.cookie, output.getvalue())

    def test_missing_operator_session_suggests_login(self):
        self.session.unlink()
        with self.assertRaisesRegex(cli.StationUnavailable, "masc login"):
            cli.Operator(self.base, 1234)

    def test_unavailable_cli_and_unreadable_session_have_safe_instructions(self):
        self.owner.side_effect = FileNotFoundError(self.cookie)
        with self.assertRaisesRegex(cli.StationUnavailable, "masc") as missing:
            cli.Operator(self.base, 1234)
        self.assertNotIn(self.cookie, str(missing.exception))
        self.owner.side_effect = None
        with patch.object(cli, "session_cookie", side_effect=PermissionError(self.cookie)):
            with self.assertRaisesRegex(cli.StationUnavailable, "permission") as denied:
                cli.Operator(self.base, 1234)
            self.assertNotIn(self.cookie, str(denied.exception))

    def test_workspace_probe_timeout_has_an_operator_message(self):
        self.owner.side_effect = cli.subprocess.TimeoutExpired("masc", 10)
        with self.assertRaisesRegex(cli.StationUnavailable, "timed out"):
            cli.Operator(self.base, 1234)
        self.assertGreater(self.owner.call_args.kwargs["timeout"], 0)

    def test_no_secret_reaches_stderr_or_an_unconfirmed_server(self):
        def run():
            errors = io.StringIO()
            with patch.object(cli.sys, "argv", ["radio-station", "--base-path", str(self.base),
                                                "--port", "1234", "status"]), redirect_stderr(errors):
                self.assertEqual(cli.main(), 1)
            self.assertNotIn(self.cookie, errors.getvalue())

        with patch.object(cli.Operator, "http") as http:
            self.owner.return_value = json.dumps({"status": "same_workspace", "server_answers": False})
            with self.assertRaisesRegex(cli.StationUnavailable, "Waiting for MASC"):
                cli.Operator(self.base, 1234)
            run()
            self.owner.return_value = json.dumps({"status": "same_workspace", "server_answers": True})
            self.session.write_text("invalid\n" + self.cookie)
            run()
            http.assert_not_called()
            self.session.write_text(self.cookie)
            for exc in (ValueError, cli.HTTPException):
                http.side_effect = exc("Invalid header " + self.cookie)
                run()


class TestStationOperator(unittest.TestCase):
    def test_inspect_targets_and_immediate_wake(self):
        line = {"fromJack": "addon:radio-station/radio-station.out.page-alice", "toJack": "keeper:alice.in.inbox",
                "wake": "NOW", "whenFilter": "any", "gate": None, "fromJackProduced": True}
        outputs = ["air", "page-alice"]
        self.assertEqual(cli.routes(outputs, [line]), [])
        for cables in ([], [line, line], [{**line, "wake": "NEXT"}], [{**line, "gate": "review"}],
                      [{**line, "toJack": "keeper:bob.in.inbox"}], [{**line, "fromJackProduced": False}]):
            self.assertTrue(cli.routes(outputs, cables))
        self.assertTrue(cli.routes([*outputs, "page-bob"], [line]))
        self.assertIsNone(cli.skill_reference({"surfaces": [{"reference": {"identity": {
            "sourceId": "user-home", "packageId": "radio-station", "name": "radio-station"}}}]}))

    def check_fixture(self):
        operator = cli.Operator.__new__(cli.Operator)
        operator.instance = cli.applied_instance(snapshot())
        line = {"id": "alice", "fromJack": "addon:radio-station/radio-station.out.page-alice",
                "toJack": "keeper:alice.in.inbox", "wake": "NOW", "whenFilter": "any", "gate": None,
                "fromJackProduced": True}
        rack = {"configuredKeeperNames": ["alice"], "state": {"__typename": "PatchbayStateLoaded"},
                "patches": [{"id": cli.INSTALLATION, "enabled": True, "cables": [line]}],
                "availableAddons": [{"enabled": True, "installationId": cli.INSTALLATION,
                                     "runId": cli.INSTALLATION, "outputs": ["air", "page-alice"]}]}
        identity = {"sourceId": "lane-" + cli.hashlib.sha256(b"declaration\0radio-station").hexdigest(),
                    "packageId": cli.INSTALLATION, "name": cli.INSTALLATION}
        operator.graphql = Mock(return_value={"patchbay": rack, "skills": {
            "surfaces": [{"reference": {"identity": identity, "contentRevision": "text"}}]}})
        operator.latest_wakes = Mock(return_value={"alice": {"__typename": "PatchbayCableWakes", "newest": []}})
        operator.http = Mock(return_value=snapshot())
        operator.call = Mock(return_value={"fault": None, "outstanding_signals": 2})
        return operator, rack

    def test_check_separates_pending_receipts_from_wake_failures_and_missing_keepers(self):
        operator, rack = self.check_fixture()
        result = operator.check()
        self.assertEqual(result["signals_awaiting_receipt"], 2)
        self.assertEqual(result["problems"], [])
        for status in ("SCHEDULED", "DUE", "RUNNING", "SUCCEEDED", "FAILED", "EXPIRED", "CANCELLED"):
            operator.latest_wakes.return_value["alice"]["newest"] = [{"status": status}]
            self.assertEqual(bool(operator.check()["problems"]), status in ("FAILED", "EXPIRED", "CANCELLED"))
        operator.latest_wakes.return_value["alice"] = {"__typename": "PatchbayCableWakesUnreadable"}
        self.assertTrue(operator.check()["problems"])
        operator.latest_wakes.return_value = {}
        rack["configuredKeeperNames"] = []
        self.assertTrue(operator.check()["problems"])

    def test_check_refuses_to_mix_replaced_instances(self):
        operator, _ = self.check_fixture()
        operator.http.return_value = snapshot("replacement")
        with self.assertRaises(ValueError):
            operator.check()
        operator.call.assert_not_called()

    def test_revision_change_during_pagination_refuses_the_mixed_log(self):
        operator = cli.Operator.__new__(cli.Operator)
        operator.call = Mock(side_effect=[
            {"edition": {"revision": 2}, "history": [1], "pages": [], "next_cursor": {"history": 1, "pages": 0}},
            {"history": [2], "pages": []},
            {"edition": {"revision": 3}, "history": [1, 2], "pages": []},
        ])
        with self.assertRaises(ValueError):
            operator.log(123)

    def test_reassemble_script_and_reminders(self):
        operator = cli.Operator.__new__(cli.Operator)
        first = {"history": 0, "pages": 0, "draft": True}
        second = {"history": 3, "pages": 0}
        operator.call = Mock(side_effect=[
            {"edition": {"revision": 2}, "history": [], "pages": [], "next_cursor": first},
            {"draft": {"topic": "sample"}, "history": [1, 3], "pages": [], "next_cursor": second},
            {"history": [4], "pages": [10]},
            {"edition": {"revision": 2}, "history": [], "pages": [], "next_cursor": first,
             "coverage": {"emitted_seconds": 45}},
        ])
        self.assertEqual(operator.log(123), {"edition": {"revision": 2}, "history": [1, 3, 4],
                                             "draft": {"topic": "sample"}, "pages": [10],
                                             "coverage": {"emitted_seconds": 45}})
        operator.call.assert_any_call("station_log", start=123, cursor=second)
        operator.call.assert_called_with("station_log", start=123)

    def test_no_progress_from_authority_is_an_error(self):
        operator = cli.Operator.__new__(cli.Operator)
        page = {"history": [], "pages": [], "next_cursor": {"history": 1, "pages": 2}}
        operator.call = Mock(side_effect=[dict(page), dict(page)])
        with self.assertRaises(ValueError):
            operator.log(123)
