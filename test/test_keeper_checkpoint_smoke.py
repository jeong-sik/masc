#!/usr/bin/env python3
"""Tests for the first-turn smoke's operator transport and evidence."""
import copy
from email.message import Message
import importlib.util
from io import BytesIO, StringIO
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import tomllib
from types import SimpleNamespace
import unittest
from unittest import mock
from urllib.response import addinfourl


SCRIPT = Path(__file__).resolve().parents[1] / 'scripts/keeper-first-turn-smoke.py'
FRAMES = Path(__file__).resolve().parents[1] / 'apps/fixtures/keeper_chat/agui_frames.json'
SHIPPED_RUNTIME_TOML = Path(__file__).resolve().parents[1] / 'config/runtime.toml'
SPEC = importlib.util.spec_from_file_location('keeper_first_turn_smoke', SCRIPT)
smoke = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(smoke)


class OperatorTransportTest(unittest.TestCase):
    def test_http_ignores_ambient_proxies_and_rejects_redirects(self):
        url = 'http://127.0.0.1:8935/fixture'
        headers = Message()
        headers['Location'] = 'http://127.0.0.1:8935/another-fixture-route'
        with addinfourl(BytesIO(), headers, url, 302) as response:
            response.msg = 'Found'
            with (
                mock.patch.object(smoke.urllib.request, 'getproxies',
                                  side_effect=AssertionError('ambient proxy settings consulted')),
                mock.patch.object(smoke.urllib.request.HTTPHandler, 'http_open',
                                  autospec=True, return_value=response) as open_http,
                self.assertRaises(smoke.urllib.error.HTTPError) as rejected,
            ):
                smoke.request(url, {'Cookie': 'test=dummy'}, {'name': 'fixture'})
            with rejected.exception as error:
                self.assertEqual(error.code, 302)
        open_http.assert_called_once()
        self.assertEqual(open_http.call_args.args[1].full_url, url)

    def test_sse_curl_uses_direct_unbuffered_transport(self):
        url = 'http://127.0.0.1:8935/fixture'
        body = {'name': 'fixture', 'request_id': 'op-1'}
        raw_stream = b'data: {"type":"RUN_STARTED"}\n\n'

        def capture_stream(argv, **kwargs):
            kwargs['stdout'].write(raw_stream)
            return subprocess.CompletedProcess(argv, 0, stderr=b'')

        with (
            tempfile.TemporaryDirectory(prefix='operator-transport-') as tmp,
            mock.patch.object(smoke.subprocess, 'run', side_effect=capture_stream) as invoke,
            mock.patch.object(smoke, 'require_chat_completion') as require_completion,
        ):
            output = Path(tmp) / 'chat.sse'
            smoke.chat_request(url, {'Cookie': 'test=dummy'}, body, output, expected_reply='final')
            self.assertEqual(output.read_bytes(), raw_stream)
        argv, = invoke.call_args.args
        self.assertEqual(argv[:2], ['curl', '--disable'])
        self.assertEqual(argv[argv.index('--noproxy') + 1], '*')
        self.assertIn('--no-location', argv)
        self.assertIn('--no-buffer', argv)
        self.assertEqual(argv[-1], url)
        self.assertIn(b'header = "Cookie: test=dummy"\n', invoke.call_args.kwargs['input'])
        require_completion.assert_called_once_with(output, 'final', 'fixture', 'op-1')


class ArgumentTest(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        output = str(Path(directory.name) / 'evidence')
        self.ssh = ['--backend', 'remote_ssh', '--binary', 'masc', '--ssh-endpoint-config', 'endpoint.toml',
                    '--ssh-bootstrap', 'bootstrap', '--guest-shim', 'shim', '--output-dir', output]
        self.docker = ['--backend', 'docker', '--binary', 'masc', '--image', 'image', '--output-dir', output]

    def accepted(self, argv):
        with mock.patch.object(smoke, 'run') as run, mock.patch('sys.stdout', new_callable=StringIO):
            smoke.main(argv)
        args, _transition, _expected_guest = run.call_args.args
        return args

    def refused(self, argv):
        with (
            mock.patch.object(smoke, 'run') as run,
            mock.patch('sys.stderr', new_callable=StringIO) as stderr,
            self.assertRaises(SystemExit),
        ):
            smoke.main(argv)
        run.assert_not_called()
        return stderr.getvalue()

    def test_the_ssh_disk_reserve_is_an_ssh_argument_of_zero_or_more(self):
        # The server reads this reserve from runtime.toml only, so the
        # argument is the one way a run sets it.
        self.assertEqual(self.accepted(self.ssh + ['--ssh-disk-free-min-kib', '0']).ssh_disk_free_min_kib, 0)
        self.assertIsNone(self.accepted(self.ssh).ssh_disk_free_min_kib)
        self.assertIsNone(self.accepted(self.docker).ssh_disk_free_min_kib)
        self.assertIn('must be 0 or more', self.refused(self.ssh + ['--ssh-disk-free-min-kib', '-1']))
        self.assertIn('use no SSH fixture options', self.refused(self.docker + ['--ssh-disk-free-min-kib', '0']))

    def test_the_shared_ssh_entry_passes_the_disk_reserve_on(self):
        # The BoxLite and CubeSandbox harnesses reach the smoke through this entry.
        def argv(**reserve):
            with mock.patch.object(smoke, 'main', return_value=0) as main:
                smoke.run_ssh_workspace('masc', 'bootstrap', 'shim', 'endpoint.toml', 'evidence',
                                        transition=None, **reserve)
            return main.call_args.args[0]
        given = argv(ssh_disk_free_min_kib=4096)
        self.assertEqual(given[given.index('--ssh-disk-free-min-kib') + 1], '4096')
        self.assertNotIn('--ssh-disk-free-min-kib', argv())

    def test_the_disk_reserve_key_is_one_the_build_ships(self):
        # config set refuses a key the registry does not hold; every registry
        # key has its default in the runtime.toml the build carries.
        table, key = smoke.SSH_DISK_RESERVE_KEY.split('.')
        with SHIPPED_RUNTIME_TOML.open('rb') as source:
            shipped = tomllib.load(source)
        self.assertIsInstance(shipped[table][key], int)


class CheckpointProofTest(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(prefix='checkpoint-proof-')
        self.addCleanup(self.tmp.cleanup)
        self.base = Path(self.tmp.name)
        self.binary = self.base / 'masc'
        self.binary.write_bytes(b'pinned executable')
        proof = {'marker': 'marker', 'cwd': '/sandbox', 'hostname': 'guest', 'uid': 1000}
        self.fixture = SimpleNamespace(
            checkpoint_binary=str(self.binary), checkpoint_binary_sha256=smoke.file_sha256(self.binary),
            checkpoint_keeper='keeper', call_id='call', tool_name='Execute', final='final',
            marker='marker', proof=proof, checkpoint_env={'HOME': str(self.base)})
        self.path = self.base / '.masc/traces/trace/trace.json'
        self.messages = [
            {'role': 'assistant', 'content': [
                {'type': 'tool_use', 'id': 'call', 'name': 'Execute', 'input': {}}]},
            {'role': 'tool', 'content': [
                {'type': 'tool_result', 'tool_use_id': 'call', 'is_error': False,
                 'content': json.dumps(proof)}]},
            {'role': 'assistant', 'content': [{'type': 'text', 'text': 'final'}]},
        ]
        self.inspection = {
            'schema': 'masc.checkpoint-inspection.v1', 'status': 'available',
            'keeper': 'keeper', 'trace_id': 'trace', 'canonical_path': str(self.path),
            'reference': {'trace_id': 'trace', 'turn_count': 1, 'content_sha256': 'a' * 64},
            'history_boundary': {'closed_messages': 3, 'open_messages': 0},
            'checkpoint': {'session_id': 'trace', 'turn_count': 1, 'messages': self.messages},
        }

    def read(self, inspection=None, *, returncode=0, stderr=''):
        result = subprocess.CompletedProcess([], returncode, json.dumps(
            self.inspection if inspection is None else inspection), stderr)
        with mock.patch.object(smoke.subprocess, 'run', return_value=result) as invoke:
            answer = smoke.checkpoint_proof(self.base, self.fixture, 7.5)
        self.assertGreater(invoke.call_args.kwargs['timeout'], 0)
        self.assertLessEqual(invoke.call_args.kwargs['timeout'], 7.5)
        self.assertEqual(invoke.call_args.kwargs['env'], self.fixture.checkpoint_env)
        self.assertEqual(invoke.call_args.args[0][1], 'inspect-checkpoint')
        return answer

    def test_matching_call_result_and_final(self):
        path, data = self.read()
        self.assertEqual(path, self.path)
        self.assertEqual(data['reference']['content_sha256'], 'a' * 64)

    def test_final_must_be_closed_but_a_later_open_turn_is_allowed(self):
        open_final = copy.deepcopy(self.inspection)
        open_final['history_boundary'] = {'closed_messages': 2, 'open_messages': 1}
        self.assertIsNone(self.read(open_final))
        later_open = copy.deepcopy(self.inspection)
        later_open['checkpoint']['messages'].append({'role': 'user', 'content': [{'type': 'text', 'text': 'later'}]})
        later_open['history_boundary'] = {'closed_messages': 3, 'open_messages': 1}
        self.assertIsNotNone(self.read(later_open))
        invalid = copy.deepcopy(self.inspection)
        invalid['history_boundary'] = {'closed_messages': 3, 'open_messages': 1}
        with self.assertRaisesRegex(smoke.SmokeError, 'history boundary'):
            self.read(invalid)

    def test_wrong_order_or_result_is_not_evidence(self):
        variants = []
        wrong_id = copy.deepcopy(self.inspection)
        wrong_id['checkpoint']['messages'][1]['content'][0]['tool_use_id'] = 'another-call'
        variants.append(wrong_id)
        failed = copy.deepcopy(self.inspection)
        failed['checkpoint']['messages'][1]['content'][0]['is_error'] = True
        variants.append(failed)
        wrong_proof = copy.deepcopy(self.inspection)
        wrong_proof['checkpoint']['messages'][1]['content'][0]['content'] = json.dumps(
            dict(self.fixture.proof, hostname='other'))
        variants.append(wrong_proof)
        wrong_order = copy.deepcopy(self.inspection)
        wrong_order['checkpoint']['messages'][1:] = list(reversed(wrong_order['checkpoint']['messages'][1:]))
        variants.append(wrong_order)
        nested = copy.deepcopy(self.inspection)
        nested['checkpoint']['messages'][0]['content'][0] = {
            'type': 'tool_use', 'id': 'other', 'name': 'Other',
            'input': {'id': 'call', 'name': 'Execute'}}
        variants.append(nested)
        for variant in variants:
            with self.subTest(variant=variant):
                self.assertIsNone(self.read(variant))

    def test_missing_is_pending_but_invalid_inspection_fails(self):
        self.assertIsNone(self.read({'schema': self.inspection['schema'], 'keeper': 'keeper',
                                     'trace_id': 'trace', 'status': 'not_found'}))
        with self.assertRaisesRegex(smoke.SmokeError, 'inspection failed'):
            self.read(returncode=1, stderr='invalid checkpoint object')
        wrong_trace = copy.deepcopy(self.inspection)
        wrong_trace['reference']['trace_id'] = 'another-trace'
        with self.assertRaisesRegex(smoke.SmokeError, 'invalid reference'):
            self.read(wrong_trace)

    def test_changed_binary_is_rejected(self):
        self.binary.write_bytes(b'another executable')
        with self.assertRaisesRegex(smoke.SmokeError, 'changed before'):
            self.read()

    def test_unsupported_inspector_is_rejected_before_use(self):
        rejected = subprocess.CompletedProcess([], 124, '', 'unknown command')
        with mock.patch.object(smoke.subprocess, 'run', return_value=rejected) as invoke:
            with self.assertRaises(smoke.SmokeError):
                smoke.require_checkpoint_inspector(self.fixture)
        self.assertEqual(invoke.call_args.args[0][1:], ['inspect-checkpoint', '--help'])

    def test_inspector_capability_check_binds_the_pinned_binary(self):
        accepted = subprocess.CompletedProcess([], 0, '', '')
        with mock.patch.object(smoke.subprocess, 'run', return_value=accepted) as invoke:
            smoke.require_checkpoint_inspector(self.fixture)
        invoke.assert_called_once()

        self.binary.write_bytes(b'changed before help')
        with mock.patch.object(smoke.subprocess, 'run') as invoke:
            with self.assertRaisesRegex(smoke.SmokeError, 'before capability check'):
                smoke.require_checkpoint_inspector(self.fixture)
        invoke.assert_not_called()

        self.binary.write_bytes(b'pinned executable')
        def replace_during_help(*_args, **_kwargs):
            self.binary.write_bytes(b'changed during help')
            return accepted
        with mock.patch.object(smoke.subprocess, 'run', side_effect=replace_during_help):
            with self.assertRaisesRegex(smoke.SmokeError, 'during capability check'):
                smoke.require_checkpoint_inspector(self.fixture)

    def test_ssh_restart_uses_the_new_call_and_final(self):
        self.fixture.call_id = 'ssh-restart-call'
        self.fixture.final = 'restart-final'
        self.messages[0]['content'][0]['id'] = self.fixture.call_id
        self.messages[1]['content'][0]['tool_use_id'] = self.fixture.call_id
        self.messages[2]['content'][0]['text'] = self.fixture.final
        self.assertIsNotNone(self.read())

    def test_resume_keeps_the_first_turn_on_the_same_trace(self):
        initial = copy.copy(self.fixture)
        resumed = copy.copy(self.fixture)
        resumed.call_id, resumed.final = 'resumed-call', 'resumed-final'
        later = copy.deepcopy(self.messages)
        later[0]['content'][0]['id'] = resumed.call_id
        later[1]['content'][0]['tool_use_id'] = resumed.call_id
        later[2]['content'][0]['text'] = resumed.final
        data = copy.deepcopy(self.inspection)
        data['checkpoint']['messages'].extend(later)
        smoke.require_checkpoint_resume(data, 'trace', initial, resumed)
        for bad in (dict(data, trace_id='another-trace'),
                    dict(data, checkpoint=dict(data['checkpoint'], messages=later)),
                    dict(data, checkpoint=dict(data['checkpoint'], messages=later + self.messages))):
            with self.subTest(bad=bad), self.assertRaises(smoke.SmokeError):
                smoke.require_checkpoint_resume(bad, 'trace', initial, resumed)

    def test_chat_stream_requires_a_successful_matching_run(self):
        # The frames are the server encoder's (apps/fixtures/keeper_chat), so a
        # change to the wire shape reaches this test: keeper "imp", operation "op-1".
        stream = self.base / 'chat.sse'
        frames = {case['case']: case['frame'] for case in json.loads(FRAMES.read_text(encoding='utf-8'))}
        started, turn_started, details, turn_finished, finished, failed = (copy.deepcopy(frames[name]) for name in (
            'run_started, queued', 'projected masc.KEEPER_TURN_STARTED',
            'projected masc.KEEPER_REPLY_DETAILS', 'projected masc.KEEPER_TURN_FINISHED',
            'run_finished', 'run_error with code'))
        events = [started, turn_started, details, turn_finished, finished]
        def write(items):
            stream.write_text(''.join('data: ' + json.dumps(item) + '\n\n' for item in items))
        write(events)
        smoke.require_chat_completion(stream, 'final', 'imp', 'op-1')
        details_masc = details['metadata']['masc']
        acceptance = started['metadata']['masc']
        # The shape before AG-UI 1.0: the thread and run at the top of the CUSTOM.
        details_at_top = {key: value for key, value in details.items() if key != 'metadata'}
        details_at_top.update(threadId=details_masc['threadId'], runId=details_masc['runId'])
        variants = [events[:-1], events + [failed],
                    events[:4] + [dict(finished, runId='other')],
                    events[:4] + [dict(finished, outcome={'type': 'cancelled'})],
                    events[:2] + [dict(details, value={'reply': 'other', 'turn_outcome': 'visible_reply'})] + events[3:],
                    events[:2] + [dict(details, metadata={'masc': dict(details_masc, runId='other')})] + events[3:],
                    events[:2] + [details_at_top] + events[3:],
                    [dict(started, metadata={'masc': dict(acceptance, operationId='other')})] + events[1:],
                    [dict(started, threadId='keeper:other')] + events[1:],
                    events[:1] + events[2:],
                    events[:3] + events[4:]]
        for variant in variants:
            with self.subTest(variant=variant), self.assertRaises(smoke.SmokeError):
                write(variant)
                smoke.require_chat_completion(stream, 'final', 'imp', 'op-1')


def check_real_fixture(binary, root, *, expect_open=False):
    base = Path(root)
    fixture = SimpleNamespace(
        checkpoint_binary=binary, checkpoint_binary_sha256=smoke.file_sha256(binary),
        checkpoint_keeper='checkpoint-inspection-fixture', call_id='call', tool_name='Execute',
        final='finished', marker='marker',
        proof={'marker': 'marker', 'cwd': '/sandbox', 'hostname': 'guest', 'uid': 1000},
        checkpoint_env={'HOME': root, 'MASC_BASE_PATH': root, 'PATH': str(Path(sys.executable).parent)})
    answer = smoke.checkpoint_proof(base, fixture, 30)
    if expect_open:
        if answer is not None:
            raise AssertionError('an open final was accepted as a closed turn')
        return
    if answer is None:
        raise AssertionError('the real canonical checkpoint was not accepted')
    path, data = answer
    if not path.is_file() or data['reference']['turn_count'] < 1:
        raise AssertionError('the real canonical checkpoint reference is incorrect')


if __name__ == '__main__':
    if len(sys.argv) == 4 and sys.argv[1] in ('--real-fixture', '--expect-open-fixture'):
        check_real_fixture(sys.argv[2], sys.argv[3], expect_open=sys.argv[1] == '--expect-open-fixture')
    else:
        unittest.main()
