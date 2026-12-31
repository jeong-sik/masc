"""Exercise fresh-home and interrupted setup through the shipped journey."""
import contextlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import importlib.util
import io
import json
import os
import pty
import re
from pathlib import Path
import select
import shlex
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from unittest.mock import patch

BINARY = None
if len(sys.argv) > 2 and sys.argv[1] == '--binary':
    BINARY = str(Path(sys.argv.pop(2)).resolve())
    sys.argv.pop(1)
# The lease owner test/setup_stop_owner_fixture.ml builds, for the stop.
STOP_FIXTURE = None
if len(sys.argv) > 2 and sys.argv[1] == '--stop-fixture':
    STOP_FIXTURE = str(Path(sys.argv.pop(2)).resolve())
    sys.argv.pop(1)
ROOT = Path(__file__).resolve().parents[1]
SPEC = importlib.util.spec_from_file_location('setup', ROOT / 'scripts/install-runtime-setup.py')
SETUP = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(SETUP)


def observation(base=None, checks=(), opening='needs_journey'):
    # doctor always emits a message per check, so the fixture does too: the
    # journey reads it for any invalid condition. Each check is (id, condition)
    # or (id, condition, message). `opening` is decided by the binary from typed
    # checks (test_onboarding_status.ml pins that rule); a fixture names the
    # answer the journey must follow instead of re-deriving it here.
    rows = [dict(id=name, condition=condition, message=(rest[0] if rest else ''))
            for name, condition, *rest in checks]
    return dict(schema='masc.onboarding_status.v1', scope='configuration_observation',
                base_path=base, opening=opening, checks=rows)

def pdf_readiness(ready=False):
    """The wire shape MASC sends. Belongs anywhere a catalog or receipt is built."""
    return dict(schema='masc.pdf_tools_readiness.v1', status='tools_available' if ready else 'unavailable',
                pdf_inspection='not_run', scope='current_process_environment', checks=[dict(command=name, status='started' if ready else 'missing')
                    for name in ('pdftotext', 'pdftoppm')])


class StepByStep(unittest.TestCase):
    """Cases that walk the journey one screen at a time.

    quick_plan looks for a sandbox, so a developer's Mac and a CI runner
    would open these cases on different first screens. They are pinned to a
    computer that has no plan to offer; QuickSetup covers the plan.
    """

    def setUp(self):
        plan = patch.object(SETUP, 'quick_plan', return_value=None)
        plan.start()
        self.addCleanup(plan.stop)


class Journey(StepByStep):
    def test_group_session_restarts_old_owner_instead_of_reusing_its_groups(self):
        def receipt(schema, **values):
            return subprocess.CompletedProcess([], 0, json.dumps(dict(schema=schema, **values)))
        same = dict(status='same_workspace', server_pid=4242, server_answers=True, read_only=True, installed_version='0.35.5', server_version='0.35.5')
        replies = [receipt('masc.setup_server.v1', **same),
                   receipt('masc.setup_server_shutdown.v1', termination_requested=True, readiness='owner_draining'),
                   receipt('masc.setup_server.v1', status='free', read_only=True)]
        with patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                patch.object(SETUP, 'pick', return_value=[0]) as pick, contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.select_setup_server('/owned/masc', '/saved', 9123, require_new_owner=True), 9123)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner', 'setup-server'])
        self.assertEqual(run.call_args_list[1].args[0][-2:], ['--expected-version', '0.35.5'])
        self.assertEqual(len(pick.call_args.args[1]), 2)
        self.assertTrue(pick.call_args.args[1][0].startswith('Restart'))

    def test_group_session_restarts_reclaims_port_when_stop_reports_available(self):
        def receipt(schema, **values):
            return subprocess.CompletedProcess([], 0, json.dumps(dict(schema=schema, **values)))
        same = dict(status='same_workspace', server_pid=4242, server_answers=True, read_only=True, installed_version='0.35.5', server_version='0.35.5')
        replies = [receipt('masc.setup_server.v1', **same),
                   receipt('masc.setup_server_shutdown.v1', termination_requested=True, readiness='replacement_can_start')]
        with patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                patch.object(SETUP, 'pick', return_value=[0]) as pick, contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.select_setup_server('/owned/masc', '/saved', 9123, require_new_owner=True), 9123)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner'])

    def test_group_session_restarts_rechecks_port_when_stop_reports_busy(self):
        def receipt(schema, **values):
            return subprocess.CompletedProcess([], 0, json.dumps(dict(schema=schema, **values)))
        same = dict(status='same_workspace', server_pid=4242, server_answers=True, read_only=True, installed_version='0.35.5', server_version='0.35.5')
        replies = [receipt('masc.setup_server.v1', **same),
                   receipt('masc.setup_server_shutdown.v1', termination_requested=True, readiness='port_busy'),
                   receipt('masc.setup_server.v1', status='free', read_only=True)]
        with patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                patch.object(SETUP, 'pick', return_value=[0]) as pick, contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.select_setup_server('/owned/masc', '/saved', 9123, require_new_owner=True), 9123)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner', 'setup-server'])

    def test_shutdown_observation_failure_rechecks_without_resending_termination(self):
        def receipt(schema, **values):
            return subprocess.CompletedProcess([], 0, json.dumps(dict(schema=schema, **values)))
        replies = [receipt('masc.setup_server.v1', status='same_workspace', server_pid=4242, server_answers=True, read_only=True,
                           installed_version='fixture', server_version='fixture'),
                   receipt('masc.setup_server_shutdown.v1', termination_requested=True,
                           readiness='observation_failed', observation_error='Owner observation unavailable'),
                   receipt('masc.setup_server.v1', status='free', read_only=True)]
        with patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()) as output:
            self.assertEqual(SETUP.select_setup_server('/owned/masc', '/saved', 9123, require_new_owner=True), 9123)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner', 'setup-server'])
        self.assertIn('shutdown was requested', output.getvalue())

    def test_pending_shutdown_reinspection_never_sends_a_second_signal(self):
        def receipt(schema, **values):
            return subprocess.CompletedProcess([], 0, json.dumps(dict(schema=schema, **values)))
        same = receipt('masc.setup_server.v1', status='same_workspace', server_pid=4242, server_answers=True, read_only=True,
                       installed_version='fixture', server_version='fixture')
        replies = [same, receipt('masc.setup_server_shutdown.v1', termination_requested=True,
                                readiness='owner_draining'), same,
                   receipt('masc.setup_server.v1', status='free', read_only=True)]
        with patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                patch.object(SETUP, 'pick', side_effect=[[0], [0]]), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.select_setup_server('/owned/masc', '/saved', 9123, require_new_owner=True), 9123)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner', 'setup-server', 'setup-server'])

    def test_shutdown_reinspection_failure_keeps_the_confirmed_request(self):
        same = subprocess.CompletedProcess([], 0, json.dumps(dict(schema='masc.setup_server.v1',
            status='same_workspace', server_pid=4242, server_answers=True, read_only=True, installed_version='fixture', server_version='fixture')))
        requested = subprocess.CompletedProcess([], 0, json.dumps(dict(schema='masc.setup_server_shutdown.v1',
            termination_requested=True, readiness='observation_failed', observation_error='Unavailable')))
        with patch.object(SETUP.subprocess, 'run', side_effect=[same, requested, subprocess.CompletedProcess([], 1, '')]) as run, \
                patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaisesRegex(SETUP.SetupError, 'shutdown was requested'):
                SETUP.select_setup_server('/owned/masc', '/saved', 9123, require_new_owner=True)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner', 'setup-server'])

    def test_shutdown_requires_a_confirmed_request_and_closed_readiness(self):
        for fields in (dict(termination_requested=False, readiness='replacement_can_start'),
                       dict(termination_requested=True, readiness='unknown'),
                       dict(termination_requested=True, readiness='observation_failed')):
            with self.subTest(fields=fields):
                same = subprocess.CompletedProcess([], 0, json.dumps(dict(schema='masc.setup_server.v1',
                    status='same_workspace', server_pid=4242, server_answers=True, read_only=True, installed_version='fixture', server_version='fixture')))
                stopped = subprocess.CompletedProcess([], 0, json.dumps(dict(schema='masc.setup_server_shutdown.v1', **fields)))
                with patch.object(SETUP.subprocess, 'run', side_effect=[same, stopped]) as run, \
                        patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()):
                    with self.assertRaisesRegex(SETUP.SetupError, 'shutdown result was not confirmed'):
                        SETUP.select_setup_server('/owned/masc', '/saved', 9123, require_new_owner=True)
                self.assertEqual(run.call_count, 2)

    # The server answered 401 or 403 to a credential this MASC accepts
    # (#36877). The choice comes back without a stop for that server, and the
    # reason the binary gave is on screen.
    REFUSED = ('The running server refused (401 or 403) the operator credential that this MASC had just '
               'checked or written for the workspace. This MASC accepts that credential and the server '
               'does not; signing in again does not change this. No server was '
               'stopped. To replace it, stop pid 4242 yourself (send it SIGTERM and wait for it to exit), '
               'then run masc setup again.')

    @staticmethod
    def stop_refused(refusal, error=REFUSED):
        return subprocess.CompletedProcess([], 1, json.dumps(dict(
            schema='masc.setup_server_error.v1', termination_requested=False, refusal=refusal, error=error)))

    @staticmethod
    def running(server_version='0.35.17'):
        return subprocess.CompletedProcess([], 0, json.dumps(dict(schema='masc.setup_server.v1',
            status='same_workspace', server_pid=4242, server_answers=True, read_only=True,
            installed_version='0.35.19', server_version=server_version)))

    def test_a_refused_credential_offers_the_running_workspace_instead_of_another_stop(self):
        for second, outcome in ((0, 19400), (1, 'setup paused')):
            with self.subTest(second=second), \
                    patch.object(SETUP.subprocess, 'run',
                                 side_effect=[self.running(), self.stop_refused('credential_refused'),
                                              self.running()]) as run, \
                    patch.object(SETUP, 'pick', side_effect=[[0], [second]]) as pick, \
                    contextlib.redirect_stderr(io.StringIO()) as printed:
                if isinstance(outcome, int):
                    self.assertEqual(SETUP.select_setup_server('/bin/masc', '/workspace', 19400), outcome)
                else:
                    with self.assertRaisesRegex(SETUP.SetupError, outcome):
                        SETUP.select_setup_server('/bin/masc', '/workspace', 19400)
            self.assertEqual([call.args[0][1] for call in run.call_args_list],
                             ['setup-server', 'setup-stop-previous-owner', 'setup-server'])
            self.assertTrue(pick.call_args_list[0].args[1][0].startswith('Stop this server'))
            self.assertEqual(pick.call_args_list[1].args[1],
                             ['Continue with this running workspace', 'Finish later'])
            self.assertIn('stop pid 4242 yourself', printed.getvalue())

    def test_a_server_of_another_version_after_a_refusal_is_offered_the_stop_again(self):
        # Another version answers on the port, so it is not the server that
        # refused: it was restarted, and its answer is not known yet.
        with patch.object(SETUP.subprocess, 'run',
                          side_effect=[self.running(), self.stop_refused('credential_refused'),
                                       self.running('0.35.18')]), \
                patch.object(SETUP, 'pick', side_effect=[[0], [2]]) as pick, \
                contextlib.redirect_stderr(io.StringIO()), self.assertRaisesRegex(SETUP.SetupError, 'setup paused'):
            SETUP.select_setup_server('/bin/masc', '/workspace', 19400)
        self.assertTrue(pick.call_args_list[1].args[1][0].startswith('Stop this server'))

    def test_a_refused_credential_ends_a_restart_that_needs_a_new_owner(self):
        # Keeping the server would keep its earlier account groups, which is
        # what this restart is for; the binary's reason says how to stop it.
        with patch.object(SETUP.subprocess, 'run',
                          side_effect=[self.running('0.35.19'), self.stop_refused('credential_refused')]) as run, \
                patch.object(SETUP, 'pick', return_value=[0]) as pick, \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            self.assertIsNone(SETUP.select_setup_server('/bin/masc', '/workspace', 19400, require_new_owner=True))
        self.assertEqual([call.args[0][1] for call in run.call_args_list], ['setup-server', 'setup-stop-previous-owner'])
        self.assertEqual(pick.call_count, 1)
        self.assertIn('stop pid 4242 yourself', printed.getvalue())

    def test_a_stop_that_met_no_precondition_ends_with_the_reason_of_the_binary(self):
        reason = 'No process holds the lease this MASC reads for this workspace, so no server was signed in to or stopped.'
        with patch.object(SETUP.subprocess, 'run',
                          side_effect=[self.running(), self.stop_refused('precondition_unmet', reason)]) as run, \
                patch.object(SETUP, 'pick', return_value=[0]) as pick, \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            self.assertIsNone(SETUP.select_setup_server('/bin/masc', '/workspace', 19400))
        self.assertEqual(run.call_count, 2)
        self.assertEqual(pick.call_count, 1)
        self.assertIn(reason, printed.getvalue())

    def test_a_refusal_without_its_closed_reason_is_not_read(self):
        for receipt in (dict(schema='masc.setup_server_error.v1', termination_requested=False, error='x'),
                        dict(schema='masc.setup_server_error.v1', termination_requested=False,
                             refusal='admin_required', error='x'),
                        dict(schema='masc.setup_server_error.v1', termination_requested=False,
                             refusal='credential_refused'),
                        None, []):
            with self.subTest(receipt=receipt), \
                    patch.object(SETUP.subprocess, 'run',
                                 side_effect=[self.running(), subprocess.CompletedProcess([], 1, json.dumps(receipt))]), \
                    patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()), \
                    self.assertRaisesRegex(SETUP.SetupError, 'shutdown result was not confirmed'):
                SETUP.select_setup_server('/bin/masc', '/workspace', 19400)

    @unittest.skipUnless(BINARY and STOP_FIXTURE, 'requires the CI-built native executable and stop fixture')
    def test_the_binary_and_the_journey_read_the_same_refusal(self):
        # The real stop against an owner whose server answers the bearer with
        # 401, then with 500. The journey reads the receipt the binary writes
        # (a code it does not know would end in "not confirmed"), and the
        # owner is sent no signal either way.
        for status in ('401', '500'):
            with self.subTest(status=status), tempfile.TemporaryDirectory(prefix='masc-refused-') as home:
                base = Path(home, 'workspace')
                base.mkdir()
                run_dir = Path(home, 'run')
                run_dir.mkdir()
                base, run_dir = base.resolve(), run_dir.resolve()
                owner = subprocess.Popen([STOP_FIXTURE, str(base), str(run_dir), '0.0.0-fixture', status],
                                         stdout=subprocess.PIPE, text=True)
                try:
                    port, pid = map(int, owner.stdout.readline().split())
                    environment = {key: value for key, value in os.environ.items()
                                   if not key.startswith(('MASC_', 'AGENT_CORE_'))}
                    environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb',
                                       MASC_BASE_PATH_LEASE_DIR=str(run_dir))
                    with patch.dict(os.environ, environment, clear=True), \
                            patch.object(SETUP, 'pick', side_effect=[[0], [0]]) as pick, \
                            contextlib.redirect_stderr(io.StringIO()) as printed:
                        selected = SETUP.select_setup_server(BINARY, str(base), port)
                    self.assertIsNone(owner.poll(), 'the owner was stopped')
                finally:
                    owner.kill()
                    owner.wait()
                    owner.stdout.close()
                self.assertTrue(pick.call_args_list[0].args[1][0].startswith('Stop this server'))
                if status == '401':
                    self.assertEqual(selected, port)
                    self.assertEqual(pick.call_args_list[1].args[1],
                                     ['Continue with this running workspace', 'Finish later'])
                    self.assertIn('stop pid ' + str(pid) + ' yourself', printed.getvalue())
                else:
                    self.assertIsNone(selected)
                    self.assertEqual(pick.call_count, 1)
                    self.assertIn('did not answer the local operator access check', printed.getvalue())

    def test_group_session_owner_pause_never_prepares_or_reselects_models(self):
        with patch.object(SETUP, 'select_setup_server', return_value=None) as owner, \
                patch.object(SETUP, 'select_sandbox') as sandbox, patch.object(SETUP, 'connect_models') as models:
            self.assertEqual(SETUP.sandbox_journey('/owned/masc', '/saved', 9123, refresh_owner=True), 1)
        owner.assert_called_once_with('/owned/masc', '/saved', 9123, require_new_owner=True)
        sandbox.assert_not_called()
        models.assert_not_called()

    def test_saved_sandbox_step_never_reselects_models_or_workspace(self):
        with patch.object(SETUP, 'connect_models') as models, \
                patch.object(SETUP, 'workspace_check') as workspace, \
                patch.object(SETUP, 'select_sandbox', return_value=['--sandbox-profile', 'docker']) as sandbox, \
                patch.object(SETUP, 'open_workspace') as opened, \
                patch.object(SETUP.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)) as run, \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            self.assertEqual(SETUP.sandbox_journey('/owned/masc', '/saved workspace', 9123), 0)
        models.assert_not_called()
        workspace.assert_not_called()
        sandbox.assert_called_once_with('/owned/masc', '/saved workspace', port=9123)
        # Setup leaves the server running and opens no browser and no TUI; the
        # Patchbay opens only after it, through the dashboard's one-time link.
        self.assertEqual([call.args[0] for call in run.call_args_list], [
            ['/owned/masc', 'setup', '--base-path', '/saved workspace', '--port', '9123', '--no-browser',
             '--sandbox-profile', 'docker'],
            ['/owned/masc', 'dashboard', '--base-path', '/saved workspace', '--port', '9123', '--page', 'patchbay']])
        opened.assert_not_called()
        self.assertIn('4 · Open the Patchbay', printed.getvalue())

    def test_what_is_left_for_later_does_not_keep_the_dashboard_closed(self):
        prepare = ['/owned/masc', 'setup', '--base-path', '/saved', '--port', '9123', '--no-browser']
        opened = ['/owned/masc', 'dashboard', '--base-path', '/saved', '--port', '9123', '--page']
        for how, argvs in (
                (dict(models_later=True), [prepare + ['--models-later'], opened + ['models']]),
                (dict(), [prepare, opened + ['patchbay']]),
                # Another sandbox was all this one came for.
                (dict(refresh_owner=True), [])):
            with self.subTest(how=how), patch.object(SETUP, 'select_sandbox', return_value=None), \
                    patch.object(SETUP, 'select_setup_server', return_value=9123), \
                    patch.object(SETUP.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)) as run, \
                    contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(SETUP.sandbox_journey('/owned/masc', '/saved', 9123, **how), 0)
                self.assertEqual([call.args[0] for call in run.call_args_list], argvs)

    def test_a_failed_setup_offers_a_retry_and_opens_nothing(self):
        codes = iter((1, 1))
        with patch.object(SETUP, 'select_sandbox', return_value=['--sandbox-profile', 'docker']), \
                patch.object(SETUP, 'pick', side_effect=[[0], [1]]) as pick, \
                patch.object(SETUP, 'connect_models') as models, \
                patch.object(SETUP.subprocess, 'run',
                             side_effect=lambda *_, **__: subprocess.CompletedProcess([], next(codes))) as run, \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            self.assertEqual(SETUP.sandbox_journey('/owned/masc', '/saved', 9123), 1)
        self.assertEqual([call.args[0][1] for call in run.call_args_list], ['setup', 'setup'])
        self.assertEqual(pick.call_args.args[1], ['Retry setup', 'Finish later'])
        models.assert_not_called()
        self.assertNotIn('4 · Open the Patchbay', printed.getvalue())

    def test_a_failed_model_check_at_the_sandbox_step_goes_back_to_the_model(self):
        # The sandbox step of an earlier session (--sandbox-step) never checked
        # the model itself, so setup's own check is the first one.
        with patch.object(SETUP, 'select_sandbox', return_value=['--sandbox-profile', 'docker']), \
                patch.object(SETUP, 'pick') as pick, \
                patch.object(SETUP, 'model_step', return_value=0) as models, \
                patch.object(SETUP.subprocess, 'run',
                             return_value=subprocess.CompletedProcess([], SETUP.SETUP_MODEL_FAILED)) as run:
            self.assertEqual(SETUP.sandbox_journey('/owned/masc', '/saved', 9123), 0)
        self.assertEqual([call.args[0][1] for call in run.call_args_list], ['setup'])
        models.assert_called_once_with('/owned/masc', '/saved', 9123, ask_first=True)
        pick.assert_not_called()

    def test_finished_group_session_exits_old_parent_without_repreparation(self):
        result = subprocess.CompletedProcess([], 0, json.dumps(dict(
            schema='masc.docker_account_action_result.v1', status='session_finished', readiness='not_checked')))
        with patch.object(SETUP.subprocess, 'run', return_value=result) as run:
            with self.assertRaises(SETUP.SetupSessionFinished):
                SETUP.docker_account_action('/owned/masc', '/saved workspace', 9123, 'handoff')
        self.assertEqual(run.call_args.args[0][-4:], ['--base-path', '/saved workspace', '--port', '9123'])
        self.assertNotIn('stderr', run.call_args.kwargs)
        with patch.object(sys, 'argv', ['setup', '--binary', '/owned/masc', '--base-path', '/saved workspace', '--sandbox-step']), \
                patch.object(SETUP, 'onboarding_status', return_value=observation('/saved workspace')), \
                patch.object(SETUP, 'sandbox_journey', side_effect=SETUP.SetupSessionFinished), \
                patch.object(SETUP, 'journey') as initial:
            with self.assertRaises(SystemExit) as exited:
                SETUP.main()
        self.assertEqual(exited.exception.code, 0)
        initial.assert_not_called()

    def test_failed_group_session_preserves_saved_tail_and_never_claims_ready(self):
        result = subprocess.CompletedProcess([], 0, json.dumps(dict(
            schema='masc.docker_account_action_result.v1', status='reauthentication_required',
            reason='Retry this session', readiness='not_checked')))
        with patch.object(SETUP.subprocess, 'run', return_value=result), \
                contextlib.redirect_stderr(io.StringIO()) as output:
            self.assertTrue(SETUP.docker_account_action('/owned/masc', '/saved', 9123, 'handoff'))
        self.assertIn('Retry this session', output.getvalue())

    def test_docker_privilege_detail_precedes_selection_and_only_selected_action_runs(self):
        replies = [subprocess.CompletedProcess([], 0, json.dumps(dict(
            schema='masc.prerequisite_actions.v1', actions=[]))),
            subprocess.CompletedProcess([], 0, json.dumps(dict(schema='masc.docker_account_actions.v1',
                actions=[dict(id='grant', label='Allow Docker', detail='Grants root-level control through Docker.',
                              source_url='https://docs.docker.com/engine/install/linux-postinstall/', requires_admin=True)])))]
        with contextlib.redirect_stderr(io.StringIO()) as output:
            def choose(*_):
                self.assertIn('root-level control', output.getvalue())
                return [0]
            with patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                    patch.object(SETUP, 'pick', side_effect=choose), \
                    patch.object(SETUP, 'docker_account_action', return_value=True) as execute:
                self.assertTrue(SETUP.prerequisite_menu('/owned/masc', 'docker', base_path='/saved', port=9123))
        self.assertTrue(all('--execute' not in call.args[0] for call in run.call_args_list))
        execute.assert_called_once_with('/owned/masc', '/saved', 9123, 'grant')

    @unittest.skipUnless(BINARY, 'native binary supplied only by CI')
    def test_native_group_resume_rejects_root_identity_before_helper_or_docker(self):
        with tempfile.TemporaryDirectory() as home:
            env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, PATH='')
            result = subprocess.run([BINARY, 'docker-session-resume', '--base-path', home,
                                     '--port', '9123', '--expected-uid', '0'],
                                    env=env, capture_output=True, text=True)
            self.assertNotEqual(result.returncode, 0)
            self.assertNotIn('Welcome', result.stdout + result.stderr)
            self.assertFalse(Path(home, '.masc').exists())

    def test_final_workspace_owns_port_resolution_before_server_contact(self):
        events = []
        def check(*_):
            events.append('workspace'); return dict(base_path='/chosen-new')
        def port(binary, base, requested, save=False):
            self.assertEqual(base, '/chosen-new')
            events.append('save' if save else 'port'); return 19300
        def server(binary, base, selected):
            self.assertEqual((base, selected), ('/chosen-new', 19300))
            events.append('server'); return 19301
        with patch.object(SETUP, 'onboarding_status', return_value=observation('/old')), \
                patch.object(SETUP, 'pick', return_value=[0]), \
                patch.object(SETUP, 'workspace_check', side_effect=check), \
                patch.object(SETUP, 'workspace_port', side_effect=port) as connection, \
                patch.object(SETUP, 'select_setup_server', side_effect=server), \
                patch.object(SETUP, 'connect_models', return_value=False), \
                patch.object(SETUP, 'sandbox_journey', return_value=0), \
                patch.object(SETUP.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)), \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.journey('/owned/masc', None, None), 0)
        self.assertEqual(events, ['workspace', 'port', 'server', 'save'])
        self.assertEqual(connection.call_args.args, ('/owned/masc', '/chosen-new', 19301))
        self.assertTrue(connection.call_args.kwargs['save'])

    def test_current_owner_history_quick_open_still_observes_identity(self):
        result = subprocess.CompletedProcess([], 0, json.dumps(dict(schema='masc.setup_server.v1',
            read_only=True, status='same_workspace', server_pid=4242, server_answers=True, installed_version='0.35.5', server_version='0.35.5')))
        with patch.object(SETUP.subprocess, 'run', return_value=result) as run, patch.object(SETUP, 'pick') as pick:
            self.assertEqual(SETUP.select_setup_server('/owned/masc', '/saved', 19301, resume_existing=True), 19301)
        self.assertEqual(run.call_args.args[0], ['/owned/masc', 'setup-server', '--base-path', '/saved', '--port', '19301'])
        pick.assert_not_called()

    def test_sandbox_selection_uses_native_backend_arguments(self):
        catalog = dict(schema='masc.sandbox_readiness.v1', candidates=[dict(
            id='apple_container', state='service_ready', reason='service only', advanced=False,
            recommended=True, setup_args=['--sandbox-profile', 'microvm', '--microvm-backend', 'apple_container'])])
        response = subprocess.CompletedProcess([], 0, json.dumps(catalog), '')
        with patch.object(SETUP.subprocess, 'run', return_value=response) as run, \
                patch.object(SETUP, 'pick', return_value=[0]) as pick:
            self.assertEqual(SETUP.select_sandbox('/bin/masc', '/workspace'), [
                '--sandbox-profile', 'microvm', '--microvm-backend', 'apple_container'])
        # The catalog reads this computer, never a workspace.
        self.assertEqual(run.call_args.args[0], ['/bin/masc', 'sandbox-catalog'])
        self.assertEqual(pick.call_count, 1)
        self.assertEqual(pick.call_args.args[0], '3 · Prepare a sandbox')

    def test_advanced_selection_passes_the_firecracker_setup_arguments(self):
        args = ['--sandbox-profile', 'microvm', '--microvm-backend', 'firecracker']
        catalog = dict(schema='masc.sandbox_readiness.v1', candidates=[dict(
            id='firecracker', state='service_ready', reason='', advanced=True,
            recommended=False, setup_args=args)])
        with patch.object(SETUP, 'sandbox_catalog', return_value=catalog), \
                patch.object(SETUP, 'pick', side_effect=[[1], [0]]):
            self.assertEqual(SETUP.select_sandbox('/bin/masc', '/workspace'), args)

    def test_unavailable_sandbox_never_selects_host_or_another_backend(self):
        catalog = dict(schema='masc.sandbox_readiness.v1', candidates=[dict(
            id='docker', state='missing_prerequisite', reason='Docker is missing', advanced=False,
            recommended=False, setup_args=['--sandbox-profile', 'docker'])])
        response = subprocess.CompletedProcess([], 0, json.dumps(catalog), '')
        with patch.object(SETUP.subprocess, 'run', return_value=response), \
                patch.object(SETUP, 'prerequisite_menu', return_value=False) as prerequisites, \
                patch.object(SETUP, 'pick', side_effect=[[0], [5]]), contextlib.redirect_stderr(io.StringIO()):
            self.assertIsNone(SETUP.select_sandbox('/bin/masc', '/workspace'))
        prerequisites.assert_called_once_with('/bin/masc', 'docker', base_path='/workspace', port=8945)

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_sandbox_catalog_reads_this_computer_only(self):
        with tempfile.TemporaryDirectory() as home:
            empty_bin = Path(home, 'empty-bin')
            empty_bin.mkdir()
            env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home, PATH=str(empty_bin))
            result = subprocess.run([BINARY, 'sandbox-catalog'], env=env, capture_output=True, text=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stderr)
            catalog = json.loads(result.stdout)
            self.assertEqual(catalog['schema'], 'masc.sandbox_readiness.v1')
            self.assertNotIn('configured_selection', catalog)
            self.assertNotIn('configuration_error', catalog)
            for row in catalog['candidates']:
                self.assertNotIn('configured', row)
            # A workspace is not an input any more.
            refused = subprocess.run([BINARY, 'sandbox-catalog', '--base-path', home],
                                     env=env, capture_output=True, text=True, timeout=30)
            self.assertNotEqual(refused.returncode, 0)

    def test_only_the_selected_document_tools_run_and_return_to_the_sandbox(self):
        catalog = dict(schema='masc.sandbox_readiness.v1', candidates=[dict(
            id='docker', state='service_ready', reason='', advanced=False, recommended=True,
            setup_args=['--sandbox-profile', 'docker'])])
        response = subprocess.CompletedProcess([], 0, json.dumps(catalog), '')
        for label, dependency in (
            ('PDF document inspection', 'pdf-tools'), ('Presentation tools', 'presentation-tools'),
        ):
            choices = iter((label, 'Docker'))

            def choose(_, options):
                next_label = next(choices)
                return [next(i for i, option in enumerate(options) if option.startswith(next_label))]

            with self.subTest(dependency=dependency), \
                    patch.object(SETUP.subprocess, 'run', side_effect=[response]) as run, \
                    patch.object(SETUP, 'prerequisite_menu', return_value=True) as install, \
                    patch.object(SETUP, 'pick', side_effect=choose), \
                    contextlib.redirect_stderr(io.StringIO()):
                result = SETUP.select_sandbox('/owned/masc', '/workspace')
            install.assert_called_once_with('/owned/masc', dependency, base_path='/workspace', port=8945)
            self.assertEqual(run.call_args_list[0].args[0], ['/owned/masc', 'sandbox-catalog'])
            self.assertEqual(run.call_count, 1)
            self.assertEqual(result, ['--sandbox-profile', 'docker'])

    def test_readiness_is_parsed_into_a_closed_answer(self):
        self.assertTrue(SETUP.decode_pdf_tools_readiness(pdf_readiness(True)).available)
        parsed = SETUP.decode_pdf_tools_readiness(pdf_readiness())
        self.assertFalse(parsed.available)
        self.assertEqual([(row.command, row.status) for row in parsed.checks],
                         [('pdftotext', 'missing'), ('pdftoppm', 'missing')])
        # A word the wire never sends is refused here, rather than read as
        # "not available" by every caller that compares against a literal.
        for status in ('TOOLS_AVAILABLE', 'available', 'tools_available '):
            with self.subTest(status=status), self.assertRaises(SETUP.SetupError):
                SETUP.decode_pdf_tools_readiness(dict(pdf_readiness(True), status=status))

    def test_pdf_install_menu_requires_actual_recheck(self):
        action = dict(id='poppler_install', label='Install PDF tools', detail='Uses the selected package manager',
                      source_url='https://formulae.brew.sh/formula/poppler', requires_admin=False)
        catalog = dict(schema='masc.prerequisite_actions.v1', actions=[action], dependency_readiness=pdf_readiness())
        for ready in (False, True):
            receipt = dict(schema='masc.prerequisite_action_result.v1',
                status='commands_completed' if ready else 'failed',
                readiness='tools_available' if ready else 'unavailable',
                dependency_readiness=pdf_readiness(ready), reason='PDF tools could not start')
            replies = [subprocess.CompletedProcess([], 0, json.dumps(catalog)),
                       subprocess.CompletedProcess([], 0 if ready else 1, json.dumps(receipt))]
            with self.subTest(ready=ready), patch.object(SETUP.subprocess, 'run', side_effect=replies) as run, \
                    patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()) as output:
                self.assertTrue(SETUP.prerequisite_menu('/owned/masc', 'pdf-tools'))
            self.assertEqual(run.call_args_list[-1].args[0],
                ['/owned/masc', 'prerequisite-actions', 'pdf-tools', '--execute', 'poppler_install'])
            self.assertEqual('both commands started successfully' in output.getvalue(), ready)
        receipt.update(status='commands_completed', readiness='not_checked')
        with patch.object(SETUP.subprocess, 'run', side_effect=[subprocess.CompletedProcess([], 0, json.dumps(catalog)),
                subprocess.CompletedProcess([], 0, json.dumps(receipt))]), \
                patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()):
            with self.assertRaises(SETUP.SetupError):
                SETUP.prerequisite_menu('/owned/masc', 'pdf-tools')

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_native_pdf_install_rechecks_actual_command_start(self):
        import shlex
        for renderer in ('ready', 'missing', 'broken'):
            install_renderer = renderer != 'missing'
            ready = renderer == 'ready'
            with self.subTest(renderer=renderer), tempfile.TemporaryDirectory() as home:
                root = Path(home)
                tools = root / 'tools'
                tools.mkdir()
                def command(name, body):
                    path = tools / name
                    path.write_text('#!/bin/sh\n' + body + '\n')
                    path.chmod(0o700)
                command('uname', 'case "$1" in -m) echo arm64 ;; *) echo Darwin ;; esac')
                command('sw_vers', 'echo 26.0')
                marker = root / 'package-manager-called'
                calls = root / 'pdf-command-calls'
                payload = '#!/bin/sh\n[ "$1" = -v ] || exit 95\nprintf "%s\\n" "$0" >> ' + shlex.quote(str(calls)) + '\necho "fixture PDF command started"\n'
                installer = '[ "$1" = install ] && [ "$2" = poppler ] || exit 94\n: > ' + shlex.quote(str(marker)) + '\n'
                for name in ('pdftotext', 'pdftoppm') if install_renderer else ('pdftotext',):
                    target = shlex.quote(str(tools / name))
                    tool_payload = payload + ('exit 127\n' if name == 'pdftoppm' and renderer == 'broken' else '')
                    installer += 'printf %s ' + shlex.quote(tool_payload) + ' > ' + target + '\n/bin/chmod 700 ' + target + '\n'
                command('brew', installer)
                env = dict(os.environ, HOME=home, PATH=str(tools), XDG_CONFIG_HOME=home)
                def native(*tail):
                    return subprocess.run([BINARY, 'prerequisite-actions', 'pdf-tools', *tail],
                        env=env, capture_output=True, text=True, timeout=20)
                before = native()
                self.assertEqual(before.returncode, 0, before.stderr)
                self.assertFalse(marker.exists(), 'catalog inspection installed a package')
                self.assertEqual(json.loads(before.stdout)['dependency_readiness']['status'], 'unavailable')
                installed = native('--execute', 'poppler_install')
                receipt = json.loads(installed.stdout)
                self.assertTrue(marker.exists())
                self.assertEqual(installed.returncode, 0 if ready else 1, installed.stderr)
                self.assertEqual(receipt['readiness'], 'tools_available' if ready else 'unavailable')
                self.assertEqual(receipt['dependency_readiness']['pdf_inspection'], 'not_run')
                self.assertEqual(len(calls.read_text().splitlines()), 2 if install_renderer else 1)

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_native_whisper_model_comes_from_the_workspace_when_there_is_one(self):
        with tempfile.TemporaryDirectory() as home:
            env = {name: value for name, value in os.environ.items() if not name.startswith('MASC_')}
            env.update(HOME=home, XDG_CONFIG_HOME=home)

            def fetched(*workspace):
                result = subprocess.run([BINARY, 'prerequisite-actions', 'whisper', *workspace],
                    env=env, cwd=home, capture_output=True, text=True, timeout=20)
                self.assertEqual(result.returncode, 0, result.stderr)
                actions = json.loads(result.stdout)['actions']
                download = next(row for row in actions if row['id'] == 'whisper_model_download')
                return download['effect']['argv_steps'][0][-1]

            shipped = fetched()
            self.assertTrue(shipped.startswith('https://'), shipped)
            base = Path(home) / 'workspace'
            config = base / '.masc/config'
            config.mkdir(parents=True)
            settings = config / 'runtime.toml'
            settings.write_text('')
            self.assertEqual(fetched('--base-path', str(base)), shipped)
            own = 'https://models.example/ggml-small.bin'
            settings.write_text('[voice_bridge]\nwhisper_model_url = "' + own + '"\n')
            self.assertEqual(fetched('--base-path', str(base)), own)

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_native_official_client_install_rechecks_without_auth_or_model(self):
        import shlex
        import sys
        for dependency, client in [('codex', 'codex'), ('claude-code', 'claude'), ('antigravity', 'agy')]:
            with self.subTest(client=client), tempfile.TemporaryDirectory() as home:
                root = Path(home)
                tools = root / 'tools'
                tools.mkdir()
                downloaded = root / 'downloaded-path'
                target = root / '.local/bin' / client
                payload = '#!/bin/sh\n[ "$1" = --version ] || exit 77\necho fixture-client-version\n'
                script = '#!/bin/sh\nmkdir -p ' + shlex.quote(str(target.parent)) + '\nprintf %s ' + shlex.quote(payload) + ' > ' + shlex.quote(str(target)) + '\nchmod 700 ' + shlex.quote(str(target)) + '\n'
                curl = tools / 'curl'
                curl.write_text('#!' + sys.executable + '\nimport pathlib,sys\n'
                    'args=sys.argv[1:]\nassert args[args.index("--proto")+1]=="=https"\n'
                    'assert args[args.index("--proto-redir")+1]=="=https"\n'
                    'assert args[-1] in ["https://chatgpt.com/codex/install.sh","https://claude.ai/install.sh","https://antigravity.google/cli/install.sh"]\n'
                    'path=pathlib.Path(args[args.index("--output")+1])\npath.write_text(' + repr(script) + ')\n'
                    'pathlib.Path(' + repr(str(downloaded)) + ').write_text(str(path))\n')
                curl.chmod(0o700)
                env = dict(os.environ, HOME=home, CODEX_INSTALL_DIR=str(target.parent), PATH=str(tools)+':/usr/bin:/bin')
                result = subprocess.run([BINARY, 'prerequisite-actions', dependency, '--execute', client+'_native_install'],
                    env=env, cwd=home, capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stderr)
                receipt = json.loads(result.stdout)
                self.assertEqual(receipt['status'], 'commands_completed_recheck_required')
                self.assertEqual(receipt['readiness'], 'not_checked')
                self.assertTrue(target.is_file())
                self.assertFalse(Path(downloaded.read_text()).exists())
                self.assertNotIn('fixture-client-version', result.stdout)

    def test_prerequisite_runs_only_selected_action_with_terminal_prompts(self):
        catalog = dict(schema='masc.prerequisite_actions.v1', actions=[
            dict(id='vendor_guide', label='Official guide', requires_admin=False,
                 detail='Read the vendor steps', source_url='https://example.org/guide'),
            dict(id='install', label='Install selected dependency', requires_admin=True,
                 detail='Install then recheck', source_url='https://example.org/install')])
        for status, code in [('external_step_pending', 0),
                             ('commands_completed_recheck_required', 0), ('failed', 1)]:
            responses = [subprocess.CompletedProcess([], 0, json.dumps(catalog), ''),
                         subprocess.CompletedProcess([], code, json.dumps(dict(
                             schema='masc.prerequisite_action_result.v1', status=status,
                             readiness='not_checked')), '')]
            with self.subTest(status=status), patch.object(SETUP.subprocess, 'run', side_effect=responses) as run, \
                    patch.object(SETUP, 'pick', return_value=[1]), contextlib.redirect_stderr(io.StringIO()) as output:
                self.assertTrue(SETUP.prerequisite_menu('/owned/masc', 'docker'))
            self.assertEqual(run.call_args.args[0], ['/owned/masc', 'prerequisite-actions', 'docker', '--execute', 'install'])
            self.assertNotIn('stdin', run.call_args.kwargs)  # inherit the operator's terminal
            self.assertNotIn('stderr', run.call_args.kwargs)
            if status == 'external_step_pending':
                self.assertIn('Complete the vendor installation window', output.getvalue())
            elif status == 'failed':
                self.assertIn('did not finish', output.getvalue())

    def test_prerequisite_failure_keeps_safe_reason_visible(self):
        catalog = dict(schema='masc.prerequisite_actions.v1', actions=[dict(
            id='install', label='Install', requires_admin=True,
            detail='Verify package', source_url='https://example.org/install')])
        for reason, expected in [('Package publisher mismatch\x1b[2J', 'Package publisher mismatch'),
                                 (None, 'The selected step did not finish')]:
            receipt = dict(schema='masc.prerequisite_action_result.v1', status='failed',
                           readiness='not_checked', reason=reason)
            responses = [subprocess.CompletedProcess([], 0, json.dumps(catalog)),
                         subprocess.CompletedProcess([], 1, json.dumps(receipt))]
            with self.subTest(reason=reason), patch.object(SETUP.subprocess, 'run', side_effect=responses), \
                    patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()) as output:
                self.assertTrue(SETUP.prerequisite_menu('/owned/masc', 'apple_container'))
            self.assertIn(expected, output.getvalue())
            self.assertNotIn('\x1b', output.getvalue())

    def test_prerequisite_refresh_and_back_never_execute(self):
        catalog = dict(schema='masc.prerequisite_actions.v1', actions=[])
        response = subprocess.CompletedProcess([], 0, json.dumps(catalog), '')
        for choice, expected in [(0, True), (1, False)]:
            with self.subTest(choice=choice), patch.object(SETUP.subprocess, 'run', return_value=response) as run, \
                    patch.object(SETUP, 'pick', return_value=[choice]):
                self.assertEqual(SETUP.prerequisite_menu('/owned/masc', 'docker'), expected)
            self.assertEqual(run.call_count, 1)

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_prerequisite_listing_and_unknown_action_have_no_install_effect(self):
        with tempfile.TemporaryDirectory() as home:
            env = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home + '/config')
            listed = subprocess.run([BINARY, 'prerequisite-actions', 'codex'], env=env,
                                    capture_output=True, text=True, check=True)
            catalog = json.loads(listed.stdout)
            self.assertEqual(catalog['schema'], 'masc.prerequisite_actions.v1')
            self.assertTrue(catalog['actions'])
            rejected = subprocess.run([BINARY, 'prerequisite-actions', 'codex', '--execute', 'not-an-action'],
                                      env=env, capture_output=True, text=True)
            self.assertEqual(rejected.returncode, 1)
            self.assertEqual(list(Path(home).iterdir()), [])

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_setup_embeds_journey_and_new_home_cancels_without_writes(self):
        with tempfile.TemporaryDirectory() as home:
            pid, fd = pty.fork()
            if pid == 0:
                environment = dict(os.environ, HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='xterm')
                for key in list(environment):
                    if key.startswith('MASC_') or key.startswith('AGENT_CORE_'):
                        environment.pop(key)
                os.chdir(home)  # helper cannot depend on the source checkout
                os.execve(BINARY, [BINARY, 'setup'], environment)
            captured = b''
            exited = False
            try:
                deadline = time.monotonic() + 30
                while b'Finish later' not in captured and time.monotonic() < deadline:
                    if select.select([fd], [], [], 0.2)[0]:
                        try:
                            chunk = os.read(fd, 65536)
                        except OSError:
                            break
                        if not chunk:
                            break
                        captured += chunk
                self.assertIn(b'Finish later', captured, captured.decode(errors='replace'))
                # Esc, not q. Since the picker gained type-to-filter (#35206)
                # every printable byte types into the query -- a model id can
                # start with any letter -- and the picker's own hint line says
                # so: "type to filter · Esc clears · Ctrl-C cancels". Measured
                # on this build: q leaves the picker showing `Filter: q / no
                # matches`, Esc on an empty filter exits 1 writing nothing, and
                # Ctrl-C is taken by the terminal as SIGINT before the loop
                # sees it, so the process dies by signal rather than exiting.
                os.write(fd, b'\x1b')
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    waited, status = os.waitpid(pid, os.WNOHANG)
                    if waited == pid:
                        exited = True
                        self.assertTrue(os.WIFEXITED(status), captured.decode(errors='replace'))
                        self.assertEqual(os.WEXITSTATUS(status), 1, captured.decode(errors='replace'))
                        break
                    if select.select([fd], [], [], 0.1)[0]:
                        try:
                            captured += os.read(fd, 65536)
                        except OSError:
                            pass
                self.assertTrue(exited, 'q did not terminate setup naturally: ' + captured.decode(errors='replace'))
                self.assertFalse(Path(home, 'MASC').exists())
                self.assertFalse(Path(home, '.masc').exists())
            finally:
                os.close(fd)
                if not exited:
                    try:
                        os.kill(pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
                    os.waitpid(pid, 0)

    def test_cancel_fresh_home_does_not_initialize_or_select_models(self):
        with patch.object(SETUP, 'onboarding_status', return_value=observation()), \
                patch.object(SETUP, 'pick', return_value=[2]), \
                patch.object(SETUP, 'workspace_check') as preflight, \
                patch.object(SETUP, 'connect_models') as models, contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.journey('/bin/masc', None, 8945), 0)
        preflight.assert_not_called()
        models.assert_not_called()

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_setup_can_leave_remembered_workspace_with_invalid_port(self):
        with tempfile.TemporaryDirectory() as home:
            old = Path(home, 'old')
            config = old / '.masc/config/connection.toml'
            config.parent.mkdir(parents=True)
            invalid = '[server]\nhttp_port = "invalid"\n'
            config.write_text(invalid)
            record = Path(home, 'config/masc/default-base-path')
            record.parent.mkdir(parents=True)
            record.write_text(str(old) + '\n')
            chosen = Path(home, 'chosen')
            # A port of its own: the default port may serve a MASC on this
            # host, and setup would then ask about that server first.
            with socket.socket() as listener:
                listener.bind(('127.0.0.1', 0))
                port = str(listener.getsockname()[1])
            pid, fd = pty.fork()
            if pid == 0:
                environment = {key: value for key, value in os.environ.items()
                               if not key.startswith(('MASC_', 'AGENT_CORE_'))}
                environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')
                os.chdir(home)
                os.execve(BINARY, [BINARY, 'setup', '--port', port], environment)
            captured = b''
            exited = False

            def until(expected):
                nonlocal captured
                deadline = time.monotonic() + 30
                while expected not in captured and time.monotonic() < deadline:
                    if select.select([fd], [], [], 0.2)[0]:
                        try:
                            chunk = os.read(fd, 65536)
                        except OSError:
                            break
                        if not chunk:
                            break
                        captured += chunk
                self.assertIn(expected, captured, captured.decode(errors='replace'))

            try:
                until(b'Finish later')
                if b'Quick setup' in captured:
                    os.write(fd, b'2\n')
                    until(b'Your workspace')
                os.write(fd, b'2\n')
                until(b'Workspace directory')
                os.write(fd, str(chosen).encode() + b'\n')
                until(SETUP.MODEL_STEP.encode())
                os.write(fd, b'q\n')
                deadline = time.monotonic() + 10
                while time.monotonic() < deadline:
                    waited, status = os.waitpid(pid, os.WNOHANG)
                    if waited == pid:
                        exited = True
                        self.assertTrue(os.WIFEXITED(status))
                        self.assertEqual(os.WEXITSTATUS(status), 1, captured.decode(errors='replace'))
                        break
                    if select.select([fd], [], [], 0.1)[0]:
                        try:
                            captured += os.read(fd, 65536)
                        except OSError:
                            pass
                self.assertTrue(exited, captured.decode(errors='replace'))
                self.assertTrue((chosen / '.masc/config/connection.toml').is_file())
                self.assertEqual(config.read_text(), invalid)
            finally:
                os.close(fd)
                if not exited:
                    try:
                        os.kill(pid, signal.SIGTERM)
                    except ProcessLookupError:
                        pass
                    os.waitpid(pid, 0)

    def test_resume_invalid_saved_port_returns_to_workspace_selection(self):
        state = observation('/old', [('workspace', 'satisfied'), ('keeper_persistence', 'satisfied')],
                            opening='open_existing_history')
        with patch.object(SETUP, 'onboarding_status', return_value=state), \
                patch.object(SETUP, 'workspace_port', side_effect=SETUP.SetupError('Invalid saved port')), \
                patch.object(SETUP, 'pick', return_value=[2]) as picker, \
                patch.object(SETUP, 'select_setup_server') as owner, \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.journey('/bin/masc', None, None, resume=True), 0)
        picker.assert_called_once()
        owner.assert_not_called()

    def test_default_workspace_is_selected_without_path_typing_and_native_owns_preparation(self):
        with tempfile.TemporaryDirectory() as home:
            base = str(Path(home) / 'MASC')
            with patch.object(SETUP, 'onboarding_status', return_value=observation()), \
                    patch.object(SETUP.Path, 'home', return_value=Path(home)), \
                    patch.object(SETUP, 'pick', return_value=[0]) as picker, \
                    patch.object(SETUP, 'workspace_check', return_value=dict(base_path=base)) as preflight, \
                    patch.object(SETUP, 'select_setup_server', return_value=9876), \
                    patch.object(SETUP, 'workspace_port', return_value=9876), \
                    patch.object(SETUP, 'connect_models', return_value=True), \
                    patch.object(SETUP, 'select_sandbox', return_value=[]), \
                    patch.object(SETUP, 'open_workspace') as opened, \
                    patch.object(SETUP.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)) as run, \
                    contextlib.redirect_stderr(io.StringIO()) as printed:
                self.assertEqual(SETUP.journey('/bin/masc', None, 9876), 0)
            self.assertEqual(picker.call_args.args[1][0], 'Use ' + base)
            preflight.assert_called_once_with('/bin/masc', base)
            self.assertEqual([call.args[0] for call in run.call_args_list], [
                ['/bin/masc', 'init', '--base-path', base, '--record-default'],
                ['/bin/masc', 'setup', '--base-path', base, '--port', '9876', '--no-browser'],
                ['/bin/masc', 'dashboard', '--base-path', base, '--port', '9876', '--page', 'patchbay']])
            opened.assert_not_called()
            for step in ('1 · Your workspace', '4 · Open the Patchbay'):
                self.assertIn(step, picker.call_args_list[0].args[0] + printed.getvalue())
            self.assertFalse(Path(base).exists())  # renderer did not mutate workspace

    def test_persisted_history_resumes_without_model_reselection(self):
        state = observation('/workspace', [('workspace', 'satisfied'), ('keeper_persistence', 'satisfied')],
                            opening='open_existing_history')
        with patch.object(SETUP, 'onboarding_status', return_value=state), \
                patch.object(SETUP, 'workspace_port', return_value=8945), \
                patch.object(SETUP, 'select_setup_server', return_value=8945) as owner, \
                patch.object(SETUP, 'open_workspace', return_value=0) as opened, \
                patch.object(SETUP, 'pick') as picker:
            self.assertEqual(SETUP.journey('/bin/masc', None, 8945, resume=True), 0)
        opened.assert_once_with('/bin/masc', '/workspace', 8945) if hasattr(opened, 'assert_once_with') else opened.assert_called_once_with('/bin/masc', '/workspace', 8945)
        owner.assert_called_once_with('/bin/masc', '/workspace', 8945, resume_existing=True)
        picker.assert_not_called()

    @staticmethod
    def server_reply(code, **document):
        return subprocess.CompletedProcess([], code, json.dumps(document))

    @classmethod
    def server_observation(cls, **fields):
        return cls.server_reply(0, schema='masc.setup_server.v1', read_only=True, installed_version='0.36.0', **fields)

    @staticmethod
    def workspace_server(pid=4242, answers=True, **fields):
        return dict(status='same_workspace', server_pid=pid, server_answers=answers, **fields)

    def test_an_owner_that_cannot_be_read_is_said_in_the_words_of_the_binary(self):
        reason = 'The owner of /workspace could not be checked (the lease). No server was changed.'
        unread = self.server_reply(1, schema='masc.setup_server_unread.v1', read_only=True, error=reason)
        with patch.object(SETUP.subprocess, 'run', return_value=unread), \
                self.assertRaises(SETUP.SetupError) as preserved:
            SETUP.select_setup_server('/bin/masc', '/workspace', 19400)
        self.assertEqual(str(preserved.exception), reason)
        # After it asked one to stop, "No server was changed" would be false.
        same = self.server_observation(**self.workspace_server(server_version='0.36.0'))
        requested = self.server_reply(0, schema='masc.setup_server_shutdown.v1', termination_requested=True,
                                      readiness='owner_draining')
        with patch.object(SETUP.subprocess, 'run', side_effect=[same, requested, unread]) as run, \
                patch.object(SETUP, 'pick', return_value=[0]), contextlib.redirect_stderr(io.StringIO()), \
                self.assertRaises(SETUP.SetupError) as pending:
            SETUP.select_setup_server('/bin/masc', '/workspace', 19400, require_new_owner=True)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner', 'setup-server'])
        self.assertIn('shutdown was requested', str(pending.exception))
        self.assertNotIn('No server was changed', str(pending.exception))

    def test_a_chosen_directory_goes_on_to_its_check(self):
        documents = {None: observation('/old'), '/chosen': observation('/chosen')}
        with patch.object(SETUP, 'onboarding_status',
                          side_effect=lambda binary, base_path=None: documents[base_path]) as doctor, \
                patch.object(SETUP, 'pick', return_value=[1]), \
                patch.object(SETUP, 'ask_text', return_value='/chosen'), \
                patch.object(SETUP, 'workspace_check', return_value=dict(base_path='/chosen')) as preflight, \
                patch.object(SETUP, 'workspace_port', return_value=8945), \
                patch.object(SETUP, 'select_setup_server', return_value=None) as owner, \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.journey('/bin/masc', None, 8945), 1)
        self.assertEqual([call.args for call in doctor.call_args_list], [('/bin/masc', None), ('/bin/masc', '/chosen')])
        preflight.assert_called_once_with('/bin/masc', '/chosen')
        owner.assert_called_once_with('/bin/masc', '/chosen', 8945)

    def test_the_proposed_workspace_is_read_once(self):
        with patch.object(SETUP, 'onboarding_status', return_value=observation('/workspace')) as doctor, \
                patch.object(SETUP, 'pick', return_value=[0]), \
                patch.object(SETUP, 'workspace_check', return_value=dict(base_path='/workspace')), \
                patch.object(SETUP, 'workspace_port', return_value=8945), \
                patch.object(SETUP, 'select_setup_server', return_value=None), \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.journey('/bin/masc', None, 8945), 1)
        doctor.assert_called_once_with('/bin/masc', None)

    def test_a_default_no_document_described_is_read_before_it_is_offered(self):
        # A first run: the doctor describes no workspace and the journey
        # proposes ~/MASC. That directory is read before a plan, a screen or a
        # welcome offers it.
        default = str(Path.home() / 'MASC')
        refused = observation(default, [('workspace', 'satisfied', 'Workspace found.'),
                                        ('auth_config_refused', 'invalid', self.REFUSED_CONFIG)],
                              opening='refused_by_boot')
        documents = {None: observation(None), default: refused}
        with patch.object(SETUP, 'onboarding_status',
                          side_effect=lambda binary, base_path=None: documents[base_path]) as doctor, \
                patch.object(SETUP, 'quick_plan') as plan, \
                patch.object(SETUP, 'pick') as picker, \
                patch.object(SETUP, 'workspace_check') as preflight, \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            self.assertEqual(SETUP.journey('/bin/masc', None, None), 1)
        self.assertEqual([call.args for call in doctor.call_args_list], [('/bin/masc', None), ('/bin/masc', default)])
        for untouched in (plan, picker, preflight):
            untouched.assert_not_called()
        self.assertNotIn('Welcome', printed.getvalue())
        documents[default] = observation(default)
        with patch.object(SETUP, 'onboarding_status',
                          side_effect=lambda binary, base_path=None: documents[base_path]) as doctor, \
                patch.object(SETUP, 'quick_plan', return_value=None) as plan, \
                patch.object(SETUP, 'pick', return_value=[2]) as picker, \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            self.assertEqual(SETUP.journey('/bin/masc', None, None), 0)
        self.assertEqual([call.args for call in doctor.call_args_list], [('/bin/masc', None), ('/bin/masc', default)])
        plan.assert_called_once_with('/bin/masc', default)
        self.assertEqual(picker.call_args.args[1][0], 'Use ' + default)
        self.assertIn('Welcome', printed.getvalue())

    def test_a_holder_the_kernel_names_without_a_server_to_talk_to_ends_setup_by_its_pid(self):
        # The kernel names the process that holds the workspace. Setup signs
        # in to it and stops it only on the port it announces and answers on,
        # so each of these ends with the pid and what to do, and nothing is
        # asked to stop.
        rows = [(dict(status='owner_unannounced', server_pid=4242),
                 ('pid 4242', 'kill 4242')),
                (dict(status='same_workspace_on_another_port', server_pid=4242, server_port=19401),
                 ('(pid 4242) serves port 19401, not port 19400', '--port 19401')),
                (self.workspace_server(answers=False),
                 ('(pid 4242) announces port 19400 and does not answer its version there', 'kill 4242')),
                # A port that answered without a version names none to compare.
                (self.workspace_server(),
                 ('(pid 4242) announces port 19400 and does not answer its version there', 'kill 4242'))]
        for fields, said in rows:
            with self.subTest(fields=fields), \
                    patch.object(SETUP.subprocess, 'run', return_value=self.server_observation(**fields)) as run, \
                    patch.object(SETUP, 'pick') as picker, \
                    self.assertRaises(SETUP.SetupError) as refused:
                SETUP.select_setup_server('/bin/masc', '/workspace', 19400)
            for text in said:
                self.assertIn(text, str(refused.exception))
            self.assertEqual([call.args[0][1] for call in run.call_args_list], ['setup-server'])
            picker.assert_not_called()

    def test_a_server_asked_to_stop_that_withdrew_its_announcement_is_still_shutting_down(self):
        # The server withdraws its announcement before it lets go of the
        # workspace. That is the shutdown in progress, not a server that
        # never announced: no second request is sent, and setup goes on once
        # nothing holds the workspace.
        same = self.server_observation(**self.workspace_server(server_version='0.36.0'))
        requested = self.server_reply(0, schema='masc.setup_server_shutdown.v1', termination_requested=True,
                                      readiness='owner_draining')
        draining = self.server_observation(status='owner_unannounced', server_pid=4242)
        free = self.server_observation(status='free')
        with patch.object(SETUP.subprocess, 'run', side_effect=[same, requested, draining, free]) as run, \
                patch.object(SETUP, 'pick', side_effect=[[0], [0]]), \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            self.assertEqual(SETUP.select_setup_server('/bin/masc', '/workspace', 19400, require_new_owner=True),
                             19400)
        self.assertEqual([call.args[0][1] for call in run.call_args_list],
                         ['setup-server', 'setup-stop-previous-owner', 'setup-server', 'setup-server'])
        self.assertIn('No second shutdown request will be sent', printed.getvalue())

    def test_the_sandbox_step_of_an_earlier_session_reads_the_workspace_first(self):
        refused = observation('/broken', [('workspace', 'satisfied', 'Workspace found.'),
                                          ('auth_config_refused', 'invalid', self.REFUSED_CONFIG)],
                              opening='refused_by_boot')
        with patch.object(SETUP, 'onboarding_status', return_value=refused) as doctor, \
                patch.object(SETUP, 'sandbox_journey') as sandbox, \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.sandbox_step('/bin/masc', '/broken', 19400), 1)
        doctor.assert_called_once_with('/bin/masc', '/broken')
        sandbox.assert_not_called()
        with patch.object(SETUP, 'onboarding_status', return_value=observation('/saved')) as doctor, \
                patch.object(SETUP, 'sandbox_journey', return_value=7) as sandbox:
            self.assertEqual(SETUP.sandbox_step('/bin/masc', '/saved', 9123), 7)
        doctor.assert_called_once_with('/bin/masc', '/saved')
        sandbox.assert_called_once_with('/bin/masc', '/saved', 9123, refresh_owner=True)

    REFUSED_CONFIG = ('Multi_account needs a config.json that decodes: '
                      'auth_config_of_yojson fields mismatch '
                      '(unknown=[enabled, require_token, account_mode])')

    def test_a_config_the_boot_refuses_ends_the_journey_before_anything_is_run(self):
        # No boot runs a server on this workspace. The journey says why and
        # stops with an error: it asks nothing, checks nothing, initializes
        # nothing and reads no port, with bare `masc` and `masc setup` alike,
        # for the workspace named first and for one chosen on the way.
        refused = observation('/broken', [('workspace', 'satisfied', 'Workspace found.'),
                                          ('auth_config_refused', 'invalid', self.REFUSED_CONFIG)],
                              opening='refused_by_boot')
        for resume in (True, False):
            with self.subTest(resume=resume), \
                    patch.object(SETUP, 'onboarding_status', return_value=refused), \
                    patch.object(SETUP, 'workspace_port') as connection, \
                    patch.object(SETUP.subprocess, 'run') as run, \
                    patch.object(SETUP, 'pick') as picker, \
                    patch.object(SETUP, 'workspace_check') as preflight, \
                    patch.object(SETUP, 'connect_models') as models, \
                    patch.object(SETUP, 'open_workspace') as opened, \
                    contextlib.redirect_stderr(io.StringIO()) as printed:
                self.assertEqual(SETUP.journey('/bin/masc', '/broken', None, resume=resume), 1)
                for untouched in (connection, run, picker, preflight, models, opened):
                    untouched.assert_not_called()
                self.assertIn(self.REFUSED_CONFIG, printed.getvalue())
                self.assertNotIn('Welcome', printed.getvalue())
        with patch.object(SETUP, 'onboarding_status', return_value=refused), \
                patch.object(SETUP.subprocess, 'run') as run, \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.workspace_refused_at('/bin/masc', '/broken', None), 1)
            run.assert_not_called()

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_refused_config_is_refused_and_left_uninitialized(self):
        # The real doctor, the real setup-server and the shipped journey, on a
        # workspace whose config.json the boot does not decode: a file written
        # with the keys the account settings had before they were removed.
        with tempfile.TemporaryDirectory() as home:
            home = str(Path(home).resolve())
            unknown = '{"enabled":true,"require_token":true,"account_mode":"Multi_account"}'
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')
            with socket.socket() as listener:
                listener.bind(('127.0.0.1', 0))
                port = listener.getsockname()[1]
            for name, where in (('broken', ['--base-path']), ('MASC', None)):
                base = Path(home, name)
                config = base / '.masc/auth/config.json'
                config.parent.mkdir(parents=True)
                config.write_text(unknown)
                where = [] if where is None else where + [str(base)]
                doctor = subprocess.run([BINARY, 'doctor', '--json', '--base-path', str(base)], env=environment,
                                        capture_output=True, text=True, timeout=60, stdin=subprocess.DEVNULL)
                self.assertEqual(doctor.returncode, 0, doctor.stderr)
                document = json.loads(doctor.stdout)
                self.assertEqual(document['opening'], 'refused_by_boot')
                self.assertEqual([(check['id'], check['condition']) for check in document['checks']],
                                 [('workspace', 'satisfied'), ('auth_config_refused', 'invalid')])
                self.assertIn(self.REFUSED_CONFIG, document['checks'][1]['message'])
                server = subprocess.run([BINARY, 'setup-server', '--base-path', str(base), '--port', str(port)],
                                        env=environment, capture_output=True, text=True, timeout=60,
                                        stdin=subprocess.DEVNULL)
                self.assertEqual(server.returncode, 1, server.stderr)
                unread = json.loads(server.stdout)
                self.assertEqual(unread['schema'], 'masc.setup_server_unread.v1')
                self.assertNotIn('status', unread)
                self.assertIn(self.REFUSED_CONFIG, unread['error'])
                for arguments in (['--journey', '--resume'], ['--journey']):
                    with self.subTest(name=name, arguments=arguments):
                        journey = subprocess.run(
                            [sys.executable, '-B', str(ROOT / 'scripts/install-runtime-setup.py'), '--binary', BINARY,
                             *arguments, *where, '--port', str(port)],
                            env=environment, capture_output=True, text=True, timeout=120, stdin=subprocess.DEVNULL)
                        self.assertEqual(journey.returncode, 1, journey.stderr)
                        self.assertIn(self.REFUSED_CONFIG, journey.stderr)
                        self.assertNotIn('Welcome', journey.stderr)
                # Nothing was initialized, no port was saved and no lease was
                # made: the config is the one file under the directory.
                self.assertEqual(sorted(str(path.relative_to(base)) for path in base.rglob('*')),
                                 ['.masc', '.masc/auth', '.masc/auth/config.json'])
                self.assertEqual(config.read_text(), unknown)

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_auth_invite_reads_the_base_url_of_runtime_toml(self):
        # masc auth invite builds its link on the address a server on the base
        # path reads: [transport] http_base_url of the workspace's runtime.toml.
        # A value the server would refuse refuses the command before anything
        # is written.
        with tempfile.TemporaryDirectory() as home:
            home = str(Path(home).resolve())
            base = Path(home, 'accounts')
            (base / '.masc/auth').mkdir(parents=True)
            (base / '.masc/auth/config.json').write_text('{}')
            Path(home, 'external').mkdir()
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')

            def masc(*arguments, **extra):
                return subprocess.run([BINARY, *arguments, '--base-path', str(base)], env=dict(environment, **extra),
                                      capture_output=True, text=True, timeout=180, stdin=subprocess.DEVNULL)

            declared = base / '.masc/config/runtime.toml'
            declared.parent.mkdir(parents=True)
            shipped = (ROOT / 'config/runtime.toml').read_text()
            self.assertEqual(shipped.count('\n[transport]\n'), 1)

            def declare(value):
                declared.write_text(shipped.replace(
                    '\n[transport]\n', '\n[transport]\nhttp_base_url = "' + value + '"\n'))

            # Bootstrap reads the address before it writes anything, so the
            # file names it first. What bootstrap prints is not shown: it names
            # the first invitation.
            declare('http://127.0.0.1:8946')
            bootstrapped = masc('auth', 'bootstrap', '--external-store', home + '/external/external.jsonl')
            self.assertEqual(bootstrapped.returncode, 0, 'masc auth bootstrap did not activate the workspace')

            declare('https://masc-accounts.example.test')
            invited = masc('auth', 'invite')
            self.assertEqual(invited.returncode, 0, invited.stderr)
            # The link itself is not shown: it carries the token.
            self.assertTrue('https://masc-accounts.example.test/accounts/invite#' in invited.stdout,
                            'the link is not on the address of runtime.toml')
            declare('masc-accounts.example.test')
            refused = masc('auth', 'invite')
            self.assertEqual(refused.returncode, 1, refused.stderr)
            self.assertIn('do not load', refused.stderr)
            self.assertIn('transport.http_base_url', refused.stderr)
            self.assertNotIn('/accounts/invite#', refused.stdout)

    def declare_address(self, base, port):
        """Give a workspace the runtime.toml that this build ships, with the
        address of `port` and no TLS listener. The TLS port of the shipped file
        may be another server's on this host, and the server reads it from this
        file only."""
        turned_off, replaced = re.subn(r'(?m)^https_port = \d+$', 'https_port = 0',
                                       (ROOT / 'config/runtime.toml').read_text())
        self.assertEqual(replaced, 1)
        declared = base / '.masc/config/runtime.toml'
        declared.parent.mkdir(parents=True)
        declared.write_text(turned_off.replace(
            '\n[transport]\n', '\n[transport]\nhttp_base_url = "http://127.0.0.1:' + port + '"\n', 1))
        return declared

    @contextlib.contextmanager
    def native_server(self, environment, base, port, command=None):
        """The real server of a workspace, ready when the block begins and gone
        when it ends. `command` is a restart of it that names no port. Yields
        its pid and what `masc restart` said."""
        started = subprocess.run(command or [BINARY, 'restart', '--base-path', str(base), '--port', port,
                                             '--host', '127.0.0.1'],
                                 env=environment, capture_output=True, text=True, timeout=180,
                                 stdin=subprocess.DEVNULL)
        named = re.search(r'^Started pid (\d+)\.', started.stdout, re.MULTILINE)
        self.assertIsNotNone(named, started.stdout + started.stderr)
        server = int(named.group(1))
        try:
            self.assertEqual(started.returncode, 0, started.stdout + started.stderr)
            yield server, started.stdout
        finally:
            with contextlib.suppress(ProcessLookupError):
                os.kill(server, signal.SIGTERM)
                deadline = time.monotonic() + 30
                while time.monotonic() < deadline:
                    os.kill(server, 0)
                    time.sleep(0.1)
                os.kill(server, signal.SIGKILL)  # Started here, in a directory about to go.

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_unified_server_is_observed_by_setup_server(self):
        # The real bootstrap, the real unified server and setup-server:
        # the server is named as same_workspace on its announced port and
        # same_workspace_on_another_port when another port is asked about.
        with tempfile.TemporaryDirectory() as home:
            home = str(Path(home).resolve())
            base = Path(home, 'accounts')
            (base / '.masc/auth').mkdir(parents=True)
            (base / '.masc/auth/config.json').write_text('{}')
            Path(home, 'external').mkdir()
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')
            ports = []
            for _ in range(2):
                with socket.socket() as listener:
                    listener.bind(('127.0.0.1', 0))
                    ports.append(str(listener.getsockname()[1]))
            port, other = ports

            def masc(*arguments, **extra):
                return subprocess.run([BINARY, *arguments, '--base-path', str(base)], env=dict(environment, **extra),
                                      capture_output=True, text=True, timeout=180, stdin=subprocess.DEVNULL)

            # Bootstrap reads the address before it writes anything, so the
            # workspace's runtime.toml names it first.
            declared = self.declare_address(base, port)
            written = declared.read_text()
            # What bootstrap prints is not shown: it names the first invitation.
            bootstrapped = masc('auth', 'bootstrap', '--external-store', home + '/external/external.jsonl')
            self.assertEqual(bootstrapped.returncode, 0, 'masc auth bootstrap did not activate the workspace')
            # What people may connect is where the server reads it, in the
            # file bootstrap found and kept.
            self.assertEqual(declared.read_text(), written)
            with self.native_server(environment, base, port) as (server, said):
                self.assertIn(': masc ', said)
                observed = masc('setup-server', '--port', port)
                self.assertEqual(observed.returncode, 0, observed.stderr)
                document = json.loads(observed.stdout)
                self.assertEqual((document['status'], document['server_pid'], document['server_answers']),
                                 ('same_workspace', server, True))
                self.assertEqual(document['server_version'], document['installed_version'])
                self.assertNotIn('suggested_port', document)
                observed_other = masc('setup-server', '--port', other)
                self.assertEqual(observed_other.returncode, 0, observed_other.stderr)
                doc_other = json.loads(observed_other.stdout)
                self.assertEqual((doc_other['status'], doc_other['server_pid'], doc_other['server_port']),
                                 ('same_workspace_on_another_port', server, int(port)))
                os.kill(server, 0)  # It still runs.
            # A lease file nothing holds any more is free.
            self.assertEqual(json.loads(masc('setup-server', '--port', other).stdout)['status'], 'free')

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_server_starts_on_the_port_saved_before_the_installer_ran_again(self):
        # The installer prints the commands that open the workspace. With no
        # port chosen for this run, the server of such a command is on the port
        # that the workspace saved.
        definitions = (ROOT / 'scripts/install.sh').read_text().split('\nwhile [ $# -gt 0 ]; do', 1)[0]
        with tempfile.TemporaryDirectory() as home:
            home = str(Path(home).resolve())
            base, new, assets = (Path(home, name) for name in ('accounts', 'new', 'assets'))
            for folder in (base, new, assets):
                folder.mkdir()
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')
            with socket.socket() as listener:
                listener.bind(('127.0.0.1', 0))
                port = str(listener.getsockname()[1])

            def masc(*arguments):
                return subprocess.run([BINARY, *arguments, '--base-path', str(base)], env=environment,
                                      capture_output=True, text=True, timeout=180, stdin=subprocess.DEVNULL)

            def printed(workspace, *arguments, **chosen):
                shown = subprocess.run(
                    ['/bin/bash', '-c', definitions + '\nDEST=' + shlex.quote(BINARY)
                     + '\nDASHBOARD_ASSETS_DIR=' + shlex.quote(str(assets))
                     + '\nBASE_PATH=' + shlex.quote(str(workspace))
                     + '\nprint_workspace_command ' + shlex.join(arguments) + '\n'],
                    env=dict(environment, **chosen), capture_output=True, text=True, timeout=30,
                    stdin=subprocess.DEVNULL)
                self.assertEqual(shown.returncode, 0, shown.stderr)
                return ['/bin/bash', '-c', shown.stdout]

            def resolved(workspace, **chosen):
                answer = subprocess.run(printed(workspace, 'workspace-connection', **chosen), env=environment,
                                        capture_output=True, text=True, timeout=30, stdin=subprocess.DEVNULL)
                self.assertEqual(answer.returncode, 0, answer.stderr)
                return json.loads(answer.stdout)['port']

            self.declare_address(base, port)
            stored = masc('workspace-connection', '--port', port, '--save')
            self.assertEqual(stored.returncode, 0, stored.stderr)
            connection = base / '.masc/config/connection.toml'
            before = connection.read_bytes()
            with self.native_server(environment, base, port,
                                    command=printed(base, 'restart', '--host', '127.0.0.1')) as (server, _):
                observed = masc('setup-server', '--port', port)
                self.assertEqual(observed.returncode, 0, observed.stderr)
                document = json.loads(observed.stdout)
                self.assertEqual((document['status'], document['server_pid']), ('same_workspace', server))
            self.assertEqual(connection.read_bytes(), before)
            # A port chosen for the run comes first, and a new workspace gets
            # the one that masc ships.
            self.assertEqual(resolved(base, MASC_HTTP_PORT='9876'), 9876)
            self.assertEqual(resolved(new), 8935)

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_purged_workspace_starts_again_as_a_new_one(self):
        # The first start keeps an install record and a store of the workspace
        # outside it, named after its real path, and no server starts on a
        # workspace that lost its log beside them. The purge has to find them
        # under the names that this binary gave them. The path is a link, so
        # both have to follow it to the same folder.
        with tempfile.TemporaryDirectory() as home:
            home = str(Path(home).resolve())
            Path(home, 'disk/accounts').mkdir(parents=True)
            base = Path(home, 'accounts')
            base.symlink_to('disk/accounts', target_is_directory=True)
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')
            with socket.socket() as listener:
                listener.bind(('127.0.0.1', 0))
                port = str(listener.getsockname()[1])

            def administrator_of_a_new_workspace():
                self.declare_address(base, port)
                with self.native_server(environment, base, port):
                    return (base / '.masc/auth/local-operator.key').read_text()

            before = administrator_of_a_new_workspace()
            purged = subprocess.run(
                ['/bin/bash', str(ROOT / 'scripts/install.sh'), '--uninstall', '--purge-data',
                 '--base-path', str(base), '--prefix', home + '/bin'],
                env=environment, capture_output=True, text=True, timeout=180, stdin=subprocess.DEVNULL)
            self.assertEqual(purged.returncode, 0, purged.stdout + purged.stderr)
            self.assertFalse((base / '.masc').exists())
            # The keys are not shown.
            self.assertTrue(administrator_of_a_new_workspace() != before, 'the administrator of before is back')

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_bootstrap_reads_the_base_url_of_runtime_toml_first(self):
        # Bootstrap reads the address of the link from runtime.toml before it
        # writes anything: with no file it refuses, names the key and writes
        # nothing. Once the operator's file names the address, the same
        # command goes through and keeps the file as it is.
        with tempfile.TemporaryDirectory() as home:
            home = str(Path(home).resolve())
            base = Path(home, 'accounts')
            (base / '.masc/auth').mkdir(parents=True)
            (base / '.masc/auth/config.json').write_text('{}')
            Path(home, 'external').mkdir()
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')

            def bootstrap():
                # What bootstrap prints is not shown: it names the first invitation.
                return subprocess.run(
                    [BINARY, 'auth', 'bootstrap', '--external-store', home + '/external/external.jsonl',
                     '--base-path', str(base)],
                    env=environment, capture_output=True, text=True, timeout=180, stdin=subprocess.DEVNULL)

            config_root = base / '.masc/config'
            declared = config_root / 'runtime.toml'
            refused = bootstrap()
            self.assertNotEqual(refused.returncode, 0, 'bootstrap went on without a base URL')
            self.assertIn('transport.http_base_url', refused.stderr)
            self.assertFalse(config_root.exists(), 'the refused bootstrap made a config root')
            config_root.mkdir()
            operators = '# the operator wrote this\n[transport]\nhttp_base_url = "http://127.0.0.1:1"\n'
            declared.write_text(operators)
            self.assertEqual(bootstrap().returncode, 0, 'bootstrap refused the base URL of the file')
            self.assertEqual(declared.read_text(), operators)

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_bootstrap_that_a_check_refuses_leaves_runtime_toml_alone(self):
        # The checks of the activation run after the address is read and
        # before anything is written: the operator's runtime.toml stays as it
        # is and nothing joins it.
        refused = (('config.json holds a key the account settings no longer have',
                    '{"enabled":true,"require_token":true,"account_mode":"Single_user"}', 'outside'),
                   ('the external store is inside the base path', '{}', 'inside'))
        for why, config, store in refused:
            with self.subTest(why=why), tempfile.TemporaryDirectory() as home:
                home = str(Path(home).resolve())
                base = Path(home, 'accounts')
                (base / '.masc/auth').mkdir(parents=True)
                (base / '.masc/auth/config.json').write_text(config)
                Path(home, 'external').mkdir()
                store = {'outside': home + '/external/external.jsonl', 'inside': str(base / 'external.jsonl')}[store]
                declared = base / '.masc/config/runtime.toml'
                declared.parent.mkdir()
                operators = '[transport]\nhttp_base_url = "http://127.0.0.1:1"\n'
                declared.write_text(operators)
                environment = {key: value for key, value in os.environ.items()
                               if not key.startswith(('MASC_', 'AGENT_CORE_'))}
                environment.update(HOME=home, XDG_CONFIG_HOME=home + '/config', TERM='dumb')
                # What bootstrap prints is not shown: it can name an invitation.
                bootstrapped = subprocess.run(
                    [BINARY, 'auth', 'bootstrap', '--external-store', store, '--base-path', str(base)],
                    env=environment, capture_output=True, text=True, timeout=180, stdin=subprocess.DEVNULL)
                self.assertNotEqual(bootstrapped.returncode, 0, 'the bootstrap went through')
                self.assertNotIn('transport.http_base_url', bootstrapped.stderr, 'the address was refused, not the check')
                self.assertEqual([path.name for path in declared.parent.iterdir()], ['runtime.toml'])
                self.assertEqual(declared.read_text(), operators)

    def test_a_workspace_without_a_model_never_skips_first_preparation(self):
        state = observation('/workspace', [('workspace', 'satisfied'), ('runtime_configuration', 'needs_setup')])
        with patch.object(SETUP, 'onboarding_status', return_value=state), \
                patch.object(SETUP, 'pick', return_value=[2]) as picker, \
                patch.object(SETUP, 'workspace_port', return_value=8945), \
                patch.object(SETUP, 'native_setup') as setup, \
                patch.object(SETUP, 'open_workspace') as opened, contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.journey('/bin/masc', None, 8945, resume=True), 0)
        self.assertEqual(picker.call_args.args[0], '1 · Your workspace')
        setup.assert_not_called()
        opened.assert_not_called()

    def test_failed_preparation_does_not_open_tui_or_repeat_model_selection(self):
        with patch.object(SETUP, 'onboarding_status', return_value=observation('/workspace')), \
                patch.object(SETUP, 'pick', side_effect=[[0], [1]]), \
                patch.object(SETUP, 'workspace_check', return_value=dict(base_path='/workspace')), \
                patch.object(SETUP, 'workspace_port', return_value=8945), \
                patch.object(SETUP, 'select_setup_server', return_value=8945), \
                patch.object(SETUP, 'connect_models', return_value=True) as models, \
                patch.object(SETUP, 'select_sandbox', return_value=[]), \
                patch.object(SETUP, 'open_workspace') as opened, \
                patch.object(SETUP.subprocess, 'run', side_effect=[subprocess.CompletedProcess([], 0), subprocess.CompletedProcess([], 1)]) as run, \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.journey('/bin/masc', None, 8945), 1)
        models.assert_called_once()
        opened.assert_not_called()
        # init and setup ran; the dashboard did not.
        self.assertEqual([call.args[0][1] for call in run.call_args_list], ['init', 'setup'])

    def test_observation_without_an_opening_is_unsupported(self):
        document = dict(schema='masc.onboarding_status.v1', scope='configuration_observation',
                        base_path='/workspace', checks=[])
        for opening in (None, 'open', 'ready'):
            payload = dict(document) if opening is None else dict(document, opening=opening)
            response = subprocess.CompletedProcess([], 0, json.dumps(payload), '')
            with self.subTest(opening=opening), patch.object(SETUP.subprocess, 'run', return_value=response), \
                    self.assertRaises(SETUP.SetupError):
                SETUP.onboarding_status('/bin/masc')

    def test_unrecognized_status_never_becomes_ready(self):
        response = subprocess.CompletedProcess([], 0, json.dumps(dict(status='ready')), '')
        with patch.object(SETUP.subprocess, 'run', return_value=response):
            with self.assertRaises(SETUP.SetupError):
                SETUP.onboarding_status('/bin/masc')


def completed(stdout='', code=0):
    return subprocess.CompletedProcess([], code, stdout=stdout)


class VerifyThenPatchbay(unittest.TestCase):
    """A workspace with a model and no Keeper history, opened by bare `masc`.

    Nothing is asked: setup checks the saved model and the Patchbay opens.
    A model that fails the check sends the journey to step 2 in the same
    workspace, and any other failure offers a retry.
    """

    STATE = observation('/workspace', [('workspace', 'satisfied'), ('runtime_configuration', 'satisfied'),
                                       ('keeper_persistence', 'needs_setup')], opening='verify_then_patchbay')
    SETUP_ARGV = ['/bin/masc', 'setup', '--base-path', '/workspace', '--port', '8945', '--no-browser']
    PATCHBAY_ARGV = ['/bin/masc', 'dashboard', '--base-path', '/workspace', '--port', '8945', '--page', 'patchbay']

    def walk(self, codes, picks=(), connected=False):
        with patch.object(SETUP, 'onboarding_status', return_value=self.STATE), \
                patch.object(SETUP, 'workspace_port', return_value=8945) as connection, \
                patch.object(SETUP, 'select_setup_server', return_value=8945) as owner, \
                patch.object(SETUP, 'pick', side_effect=[[choice] for choice in picks]) as picker, \
                patch.object(SETUP, 'workspace_check') as preflight, \
                patch.object(SETUP, 'connect_models', return_value=connected) as models, \
                patch.object(SETUP, 'sandbox_journey', return_value=0) as sandbox, \
                patch.object(SETUP, 'open_workspace') as opened, \
                patch.object(SETUP.subprocess, 'run',
                             side_effect=[subprocess.CompletedProcess([], code) for code in codes]) as run, \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            code = SETUP.journey('/bin/masc', None, 8945, resume=True)
        connection.assert_called_once_with('/bin/masc', '/workspace', 8945)
        owner.assert_called_once_with('/bin/masc', '/workspace', 8945, resume_existing=True)
        preflight.assert_not_called()
        opened.assert_not_called()
        return dict(code=code, argvs=[call.args[0] for call in run.call_args_list], picker=picker,
                    models=models, sandbox=sandbox, printed=printed.getvalue())

    def test_nothing_is_asked_and_the_patchbay_opens_after_setup(self):
        walked = self.walk([0, 0])
        self.assertEqual(walked['code'], 0)
        self.assertEqual(walked['argvs'], [self.SETUP_ARGV, self.PATCHBAY_ARGV])
        walked['picker'].assert_not_called()
        walked['models'].assert_not_called()
        self.assertNotIn('Welcome', walked['printed'])

    def test_the_exit_status_is_the_dashboard_s(self):
        self.assertEqual(self.walk([0, 1])['code'], 1)

    def test_a_model_that_fails_its_check_goes_to_step_2_in_the_same_workspace(self):
        walked = self.walk([SETUP.SETUP_MODEL_FAILED])
        self.assertEqual(walked['code'], 0)
        self.assertEqual(walked['argvs'], [self.SETUP_ARGV])
        walked['picker'].assert_not_called()
        walked['models'].assert_called_once_with('/bin/masc', '/workspace', 8945, ask_first=True)
        # A model that answers there goes on to the sandbox.
        walked = self.walk([SETUP.SETUP_MODEL_FAILED], connected=True)
        walked['sandbox'].assert_called_once_with('/bin/masc', '/workspace', 8945, quick_backend=None, models_later=False)
        # So does somebody who leaves the model for later.
        walked = self.walk([SETUP.SETUP_MODEL_FAILED], connected=False)
        walked['sandbox'].assert_called_once_with('/bin/masc', '/workspace', 8945, quick_backend=None, models_later=True)

    def test_any_other_failure_offers_a_retry(self):
        walked = self.walk([1, 0, 0], picks=[0])
        self.assertEqual(walked['code'], 0)
        self.assertEqual(walked['argvs'], [self.SETUP_ARGV, self.SETUP_ARGV, self.PATCHBAY_ARGV])
        self.assertEqual(walked['picker'].call_args.args[1], ['Retry setup', 'Finish later'])
        walked['models'].assert_not_called()
        walked = self.walk([1], picks=[1])
        self.assertEqual(walked['code'], 1)
        self.assertEqual(walked['argvs'], [self.SETUP_ARGV])
        walked['models'].assert_not_called()

    def test_the_doctor_may_name_this_opening(self):
        response = subprocess.CompletedProcess([], 0, json.dumps(self.STATE), '')
        with patch.object(SETUP.subprocess, 'run', return_value=response):
            self.assertEqual(SETUP.onboarding_status('/bin/masc')['opening'], 'verify_then_patchbay')


class ConfirmWorkspace(StepByStep):
    """Bare `masc` in a workspace that only the current folder led to."""

    OPENINGS = ('open_existing_history', 'verify_then_patchbay')

    def walk(self, opening, picks, typed=()):
        """The journey from `/here`, where any other folder is ready to open."""
        def status(_, base=None):
            return observation(base or '/here', [('workspace', 'satisfied')], opening=opening)
        order = []
        def note(name, answer):
            return lambda *arguments, **_: order.append((name, *arguments[1:])) or answer
        def ran(argv, **_):
            order.append(('run', *argv[1:]))
            return subprocess.CompletedProcess(argv, 0)
        with patch.object(SETUP, 'onboarding_status', side_effect=status), \
                patch.object(SETUP, 'pick', side_effect=[[choice] for choice in picks]) as picker, \
                patch.object(SETUP, 'ask_text', side_effect=list(typed)), \
                patch.object(SETUP, 'workspace_port', return_value=8945), \
                patch.object(SETUP, 'select_setup_server', side_effect=note('server', 8945)), \
                patch.object(SETUP, 'open_workspace', side_effect=note('history', 0)), \
                patch.object(SETUP, 'verify_then_patchbay', side_effect=note('model', 0)), \
                patch.object(SETUP.subprocess, 'run', side_effect=ran), \
                contextlib.redirect_stderr(io.StringIO()) as printed:
            code = SETUP.journey('/bin/masc', None, None, resume=True, confirm=True)
        self.assertEqual(code, 0)
        self.assertIn('/here', printed.getvalue())
        self.assertEqual(picker.call_count, 1)
        return order

    def test_a_workspace_in_use_becomes_the_default_before_anything_runs(self):
        for opening, opened in zip(self.OPENINGS, ('history', 'model')):
            with self.subTest(opening):
                self.assertEqual(self.walk(opening, [0]), [
                    ('run', 'init', '--base-path', '/here', '--record-only'),
                    ('server', '/here', 8945), (opened, '/here', 8945)])

    def test_another_workspace_opens_as_a_named_one_does(self):
        for opening, opened in zip(self.OPENINGS, ('history', 'model')):
            with self.subTest(opening), tempfile.TemporaryDirectory() as other:
                other = str(Path(other).resolve())
                # An empty line names no folder: it would resolve to this one.
                self.assertEqual(self.walk(opening, [1], typed=['', other]),
                                 [('server', other, 8945), (opened, other, 8945)])

    def test_leaving_runs_nothing(self):
        for opening in self.OPENINGS:
            with self.subTest(opening):
                self.assertEqual(self.walk(opening, [2]), [])

    @unittest.skipUnless(BINARY, 'requires the CI-built native executable')
    def test_native_bare_masc_asks_until_the_workspace_is_recorded(self):
        asked = []

        class Other(BaseHTTPRequestHandler):
            """Another service on the port, so no server is started here."""

            def do_GET(self):
                asked.append(self.path)
                self.send_response(404)
                self.send_header('content-length', '0')
                self.end_headers()

            def log_message(self, *_):
                pass

        service = ThreadingHTTPServer(('127.0.0.1', 0), Other)
        self.addCleanup(service.server_close)
        self.addCleanup(service.shutdown)
        threading.Thread(target=service.serve_forever, daemon=True).start()
        with tempfile.TemporaryDirectory() as root:
            root = Path(root).resolve()
            started, programs = root / 'started', root / 'bin'
            programs.mkdir()
            for name, does in (('claude', f'echo started >> "{started}"'), ('masc-tui', 'exit 9')):
                (programs / name).write_text(f'#!/bin/sh\n{does}\n')
                (programs / name).chmod(0o700)
            base, empty = root / 'workspace', root / 'empty'
            empty.mkdir()
            config = base / '.masc/config'
            config.mkdir(parents=True)
            (config / 'runtime.toml').write_text(
                '[runtime]\ndefault = "main"\nmax-context = 400000\n\n'
                '[providers.claude-code]\nprotocol = "claude-code"\ncommand = "claude"\n\n'
                '[runtime.orders.main]\n'
                'steps = [{ service = "claude-code", model = "claude-opus-5-6", effort = "high" }]\n')
            record = root / 'config/masc/default-base-path'
            environment = {key: value for key, value in os.environ.items()
                           if not key.startswith(('MASC_', 'AGENT_CORE_'))}
            environment.update(HOME=str(root), XDG_CONFIG_HOME=str(root / 'config'), TERM='dumb',
                               PATH=f'{programs}:' + environment['PATH'])

            def bare(cwd, *steps, options=()):
                """Runs bare `masc` in a terminal, answers each prompt, and
                gives its exit status and all it said."""
                asked.clear()
                pid, fd = pty.fork()
                if pid == 0:
                    os.chdir(cwd)
                    os.execve(BINARY, [BINARY, '--port', str(service.server_port), *options], environment)
                said, status, unread = b'', None, 0
                steps = list(steps)
                deadline = time.monotonic() + 90
                try:
                    while status is None and time.monotonic() < deadline:
                        if select.select([fd], [], [], 0.2)[0]:
                            try:
                                said += os.read(fd, 65536)
                            except OSError:
                                pass
                        if steps and steps[0][0].encode() in said[unread:]:
                            unread = len(said)
                            os.write(fd, steps.pop(0)[1].encode() + b'\n')
                        waited, ended = os.waitpid(pid, os.WNOHANG)
                        status = ended if waited == pid else None
                finally:
                    os.close(fd)
                    if status is None:
                        os.kill(pid, signal.SIGKILL)
                        os.waitpid(pid, 0)
                said = said.decode(errors='replace')
                self.assertIsNotNone(status, said)
                self.assertEqual(steps, [], said)
                return os.waitstatus_to_exitcode(status), said

            question, menu = 'Use this workspace?', 'Number; Enter selects'
            port_taken = 'Another service is using port'
            before = {path: path.read_bytes() for path in base.rglob('*') if path.is_file()}
            code, said = bare(base, (menu, '3'))
            self.assertEqual(code, 0, said)
            self.assertIn(question, said)
            self.assertIn(str(base), said)
            self.assertFalse(record.exists())
            self.assertEqual(asked, [])
            code, said = bare(base, (menu, '2'), ('Workspace directory', str(base)), (menu, '2'))
            self.assertIn(port_taken, said)
            self.assertFalse(record.exists())
            _, said = bare(base, (menu, '2'), options=('--base-path', '.'))
            self.assertNotIn(question, said)
            self.assertFalse(record.exists())
            code, said = bare(base, (menu, '1'), (menu, '2'))
            self.assertIn(port_taken, said)
            self.assertEqual(record.read_text().strip(), str(base))
            for cwd in (base, empty):
                with self.subTest('recorded', cwd=cwd):
                    _, said = bare(cwd, (menu, '2'))
                    self.assertIn(port_taken, said)
                    self.assertNotIn(question, said)
            record.unlink()
            # No workspace leads here: the screens open as they did.
            code, said = bare(empty, (menu, 'q'))
            self.assertIn('Welcome', said)
            self.assertNotIn(question, said)
            # Without the TUI there are no screens to ask on, and no server starts.
            (programs / 'masc-tui').unlink()
            code, said = bare(base)
            self.assertEqual(code, 1, said)
            self.assertIn('--record-only', said)
            self.assertIn(str(base), said)
            self.assertEqual(asked, [])
            self.assertFalse(record.exists())
            self.assertFalse(started.exists())
            self.assertEqual({path: path.read_bytes() for path in before}, before)


class PickSeveral(unittest.TestCase):
    """`pick` with several rows allowed, the real one, in both of its input modes.

    Enter answers what is marked, and the row under the cursor when nothing
    is: no caller can act on "nothing". An action row is answered, not marked.
    """

    def test_a_typed_line_answers_the_marks_or_exactly_what_it_names(self):
        for typed, marked, chosen in (('', (), [0]), ('', (0, 1), [0, 1]), ('2', (0, 1), [1]), ('2,3', (0,), [1, 2])):
            with self.subTest(typed=typed, marked=marked), patch.object(sys, 'stdin', io.StringIO(typed + '\n')), \
                    contextlib.redirect_stderr(io.StringIO()):
                self.assertEqual(SETUP.pick('Title', ['first', 'second', 'third'], multiple=True,
                                            marked=marked, actions=(2,)), chosen)

    def terminal(self, keys, options=''):
        driver = ("import importlib.util, sys\n"
                  "spec = importlib.util.spec_from_file_location('setup', sys.argv[1])\n"
                  "module = importlib.util.module_from_spec(spec)\n"
                  "spec.loader.exec_module(module)\n"
                  "chosen = module.pick('Title', ['first', 'second', 'third'], multiple=True" + options + ")\n"
                  "print('RESULT', chosen, file=sys.stderr, flush=True)\n")
        pid, fd = pty.fork()
        if pid == 0:
            os.execve(sys.executable, [sys.executable, '-I', '-c', driver, str(ROOT / 'scripts/install-runtime-setup.py')],
                      {'PATH': os.environ.get('PATH', ''), 'TERM': 'xterm', 'HOME': tempfile.gettempdir()})
        captured = b''

        def until(expected):
            nonlocal captured
            deadline = time.monotonic() + 20
            while expected not in captured and time.monotonic() < deadline:
                if select.select([fd], [], [], 0.2)[0]:
                    try:
                        chunk = os.read(fd, 65536)
                    except OSError:
                        break
                    if not chunk:
                        break
                    captured += chunk
            self.assertIn(expected, captured, captured.decode(errors='replace'))
        try:
            until(b'first')
            for key in keys:
                os.write(fd, key)
                time.sleep(0.2)
            until(b'RESULT')
            time.sleep(0.2)
            try:
                captured += os.read(fd, 65536)
            except OSError:
                pass
        finally:
            os.kill(pid, signal.SIGKILL)
            os.waitpid(pid, 0)
            os.close(fd)
        found = re.findall(rb'RESULT (\[[^\]]*\])', captured)
        self.assertEqual(len(found), 1, captured.decode(errors='replace'))
        return found[0].decode()

    SPACE, DOWN, ENTER = b' ', b'\x1b[B', b'\r'

    def test_a_terminal_that_unmarks_every_row_gets_the_row_under_the_cursor(self):
        self.assertEqual(self.terminal([self.SPACE, self.SPACE, self.DOWN, self.ENTER]), '[1]')

    def test_enter_on_an_action_row_keeps_the_marks_and_space_does_not_mark_it(self):
        options = ', marked=(0,), actions=(2,)'
        self.assertEqual(self.terminal([self.ENTER], options), '[0]')
        self.assertEqual(self.terminal([self.DOWN, self.DOWN, self.SPACE, self.ENTER], options), '[0, 2]')


class InvalidWorkspaceDiagnostic(StepByStep):
    """An invalid check is named on screen, and every exit stays open.

    `invalid` is not one condition. A default that names nothing is repaired by
    saving what Keepers call, and settings that cannot be read are not. Both
    reach this journey as the same string, so blocking on it would strand the
    repairable ones and close the only way to leave a broken workspace.
    """

    def broken(self):
        return observation('/workspace', (
            ('workspace', 'satisfied', 'Workspace found.'),
            ('runtime_configuration', 'invalid', 'The workspace runtime.toml is unreadable.'),
            ('keeper_persistence', 'satisfied', 'Persisted Keeper history: imp.')))

    def test_invalid_check_is_named_with_its_reason(self):
        errors = io.StringIO()
        with patch.object(SETUP, 'onboarding_status', return_value=self.broken()), \
                patch.object(SETUP, 'pick', return_value=[2]), \
                contextlib.redirect_stderr(errors):
            SETUP.journey('masc', '/workspace', None, resume=True)
        self.assertIn('runtime_configuration', errors.getvalue())
        self.assertIn('unreadable', errors.getvalue())

    def test_invalid_check_still_offers_another_workspace(self):
        # Leaving a broken workspace behind is only possible through question 1,
        # which test_native_setup_can_leave_remembered_workspace_with_invalid_port
        # pins for the invalid-port path.
        with patch.object(SETUP, 'onboarding_status', return_value=self.broken()), \
                patch.object(SETUP, 'pick', return_value=[2]) as pick, \
                patch.object(SETUP, 'open_workspace') as open_workspace, \
                contextlib.redirect_stderr(io.StringIO()):
            code = SETUP.journey('masc', '/workspace', None, resume=True)
        self.assertEqual(code, 0)
        open_workspace.assert_not_called()
        self.assertEqual(pick.call_args[0][0], '1 \u00b7 Your workspace')
        self.assertIn('Choose another directory', pick.call_args[0][1])

    def test_readable_workspace_resumes_without_a_diagnostic(self):
        state = observation('/workspace', (
            ('workspace', 'satisfied'),
            ('model_connection', 'needs_verification'),
            ('sandbox', 'needs_verification'),
            ('keeper_persistence', 'satisfied')), opening='open_existing_history')
        errors = io.StringIO()
        with patch.object(SETUP, 'onboarding_status', return_value=state), \
                patch.object(SETUP, 'workspace_port', return_value=8935), \
                patch.object(SETUP, 'select_setup_server', return_value=8935), \
                patch.object(SETUP, 'open_workspace', return_value=0) as open_workspace, \
                patch.object(SETUP, 'pick') as pick, \
                contextlib.redirect_stderr(errors):
            code = SETUP.journey('masc', '/workspace', None, resume=True)
        self.assertEqual(code, 0)
        open_workspace.assert_called_once()
        pick.assert_not_called()
        self.assertEqual(errors.getvalue(), '')

    def test_advisory_invalid_check_is_named_and_history_still_opens(self):
        # Measured 2026-09-15: a browser lane launcher on 64850 against a
        # workspace connection on 61372 sent every bare `masc` back to question 1
        # although imp's history was readable. The binary now says the lane is
        # advisory; the journey prints it and opens the conversation.
        state = observation('/workspace', (
            ('workspace', 'satisfied'),
            ('keeper_persistence', 'satisfied'),
            ('browser_lane', 'invalid', 'The browser lane launcher targets port 64850 '
             'while the workspace connection port is 61372.')), opening='open_existing_history')
        errors = io.StringIO()
        with patch.object(SETUP, 'onboarding_status', return_value=state), \
                patch.object(SETUP, 'workspace_port', return_value=61372), \
                patch.object(SETUP, 'select_setup_server', return_value=61372), \
                patch.object(SETUP, 'open_workspace', return_value=0) as open_workspace, \
                patch.object(SETUP, 'pick') as pick, \
                contextlib.redirect_stderr(errors):
            code = SETUP.journey('masc', '/workspace', None, resume=True)
        self.assertEqual(code, 0)
        open_workspace.assert_called_once_with('masc', '/workspace', 61372)
        pick.assert_not_called()
        self.assertIn('browser_lane', errors.getvalue())
        self.assertIn('64850', errors.getvalue())

    def test_fresh_workspace_still_opens_the_wizard(self):
        state = observation(None, (
            ('workspace', 'needs_setup'),))
        with patch.object(SETUP, 'onboarding_status', return_value=state), \
                patch.object(SETUP, 'pick', return_value=[2]) as pick, \
                contextlib.redirect_stderr(io.StringIO()):
            code = SETUP.journey('masc', None, None, resume=True)
        self.assertEqual(code, 0)
        pick.assert_called_once()


APPLE_ARGS = ['--sandbox-profile', 'microvm', '--microvm-backend', 'apple_container']


def sandbox_row(backend, state, reason=''):
    return dict(id=backend, state=state, reason=reason,
                setup_args=APPLE_ARGS if backend == 'apple_container' else ['--sandbox-profile', 'docker'])


def sandbox_catalog_of(*rows):
    return dict(schema='masc.sandbox_readiness.v1', candidates=list(rows))


def actions_of(*ids):
    return dict(schema='masc.prerequisite_actions.v1', actions=[dict(id=value) for value in ids])


class OfficialClientLookup(unittest.TestCase):
    """Setup asks masc where a client runs from and how it signs in, and looks
    for none itself, so step 2 and the runtime use the same program (#37747).
    """

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_every_client_step_2_signs_in_has_a_program_and_a_way_to_sign_in(self):
        with tempfile.TemporaryDirectory() as home:
            tools = Path(home) / 'tools'
            tools.mkdir()
            for client, program, arguments in (
                    ('claude-code', 'claude', ['auth', 'login']), ('codex', 'codex', ['login', '--device-auth']),
                    ('mistral-vibe', 'vibe-acp', ['--setup']), ('kimi-code', 'kimi', ['login']),
                    ('antigravity', 'agy', [])):
                (tools / program).write_text('#!/bin/sh\nexit 1\n')
                (tools / program).chmod(0o700)
                with self.subTest(client=client), patch.dict(os.environ, HOME=home, PATH=str(tools) + ':/usr/bin:/bin'):
                    self.assertEqual(SETUP.client_program(BINARY, client), (str(tools / program), arguments))

    @unittest.skipUnless(BINARY, 'requires CI-built native executable')
    def test_masc_finds_the_client_the_shell_has_not_yet(self):
        """The issue's shape: the installer wrote ~/.local/bin/claude as a link,
        and the shell masc runs from has no ~/.local/bin on PATH."""
        with tempfile.TemporaryDirectory() as home:
            versions = Path(home, '.local/share/claude/versions/2.0.0')
            versions.mkdir(parents=True)
            real = versions / 'claude'
            real.write_text('#!/bin/sh\necho fixture\n')
            real.chmod(0o700)
            link = Path(home, '.local/bin/claude')
            link.parent.mkdir(parents=True)
            link.symlink_to(real)
            elsewhere = Path(home, 'elsewhere')
            elsewhere.mkdir()
            on_path = elsewhere / 'claude'
            on_path.write_text('#!/bin/sh\necho other\n')
            on_path.chmod(0o700)
            def ask(path, *arguments):
                env = dict(os.environ, HOME=home, PATH=path)
                result = subprocess.run([BINARY, 'runtime-client-path', '--client', 'claude-code'] + list(arguments),
                                        env=env, cwd=home, capture_output=True, text=True, timeout=30)
                self.assertEqual(result.returncode, 0, result.stderr)
                receipt = json.loads(result.stdout)
                self.assertEqual(receipt['schema'], 'masc.runtime_client_path.v1')
                self.assertEqual(receipt['login_args'], ['auth', 'login'])
                return receipt['path']
            self.assertEqual(ask('/usr/bin:/bin'), str(link), 'the vendor directory, and the link as the link')
            self.assertEqual(ask(str(elsewhere) + ':/usr/bin:/bin'), str(on_path), 'PATH first, as the shell finds it')
            self.assertIsNone(ask('/usr/bin:/bin', '--command', 'my-claude'),
                              'a custom name is not looked for in the vendor directory')


class QuickSetup(unittest.TestCase):
    """One screen for the workspace and the sandbox, then the models, then the Patchbay.

    A fresh Mac asked eleven questions before its first reply (2026-09-15).
    The plan is offered only where it has a sandbox to go to, and every step
    that cannot decide on its own hands back to the screen that step already has.
    """

    def test_an_installed_pool_skips_native_image_setup(self):
        response = completed(json.dumps(dict(default_endpoint='masc-firecracker', managed=True, guest_checked=False)))
        with patch.object(SETUP.subprocess, 'run', return_value=response) as run, \
                patch.object(SETUP, 'sandbox_catalog', side_effect=AssertionError('unexpected image preparation')):
            plan = SETUP.quick_plan('masc', '/workspace')
            self.assertEqual(plan['sandbox'], 'workspace_pool')
            self.assertEqual(SETUP.quick_sandbox('masc', plan['sandbox']), ['--sandbox-profile', 'remote_ssh'])
            run.assert_called_once()
            self.assertFalse(plan['sandbox_ready'])

    def test_a_disabled_pool_falls_through_to_the_catalog(self):
        response = completed(json.dumps(dict(default_endpoint=None, managed=True, guest_checked=False)))
        with patch.object(SETUP.subprocess, 'run', return_value=response), \
                patch.object(SETUP, 'sandbox_catalog', return_value=sandbox_catalog_of(
                    sandbox_row('apple_container', 'service_ready'))):
            self.assertEqual(SETUP.quick_plan('masc', '/workspace')['sandbox'], 'apple_container')

    def test_the_plan_goes_to_apple_container_wherever_the_host_supports_it(self):
        catalog = sandbox_catalog_of(sandbox_row('apple_container', 'missing_prerequisite'))
        with patch.object(SETUP.subprocess, 'run', return_value=completed(json.dumps(catalog))) as run:
            plan = SETUP.quick_plan('masc')
        run.assert_called_once()
        self.assertEqual(run.call_args.args[0], ['masc', 'sandbox-catalog', '--backend', 'apple_container'])
        self.assertEqual(plan, dict(sandbox='apple_container', sandbox_ready=False))

    def test_elsewhere_the_plan_takes_a_running_docker_and_there_is_none_without_it(self):
        unsupported = sandbox_row('apple_container', 'unsupported_host')
        for docker, expected in ((sandbox_row('docker', 'service_ready'), dict(sandbox='docker', sandbox_ready=True)),
                                 (sandbox_row('docker', 'probe_failed'), None)):
            with patch.object(SETUP, 'sandbox_catalog', side_effect=[
                    sandbox_catalog_of(unsupported), sandbox_catalog_of(docker)]) as catalog:
                self.assertEqual(SETUP.quick_plan('masc'), expected)
            self.assertEqual([call.kwargs['backend'] for call in catalog.call_args_list],
                             ['apple_container', 'docker'])

    def test_an_unreadable_sandbox_catalog_offers_no_plan(self):
        with patch.object(SETUP, 'sandbox_catalog', side_effect=SETUP.SetupError('unreadable')):
            self.assertIsNone(SETUP.quick_plan('masc'))

    def journey(self, choices, plan):
        with patch.object(SETUP, 'onboarding_status', return_value=observation()), \
                patch.object(SETUP, 'quick_plan', return_value=plan), \
                patch.object(SETUP, 'pick', side_effect=choices) as picker, \
                patch.object(SETUP, 'workspace_check', return_value=dict(base_path='/workspace')), \
                patch.object(SETUP, 'workspace_port', return_value=8945), \
                patch.object(SETUP, 'select_setup_server', return_value=8945), \
                patch.object(SETUP, 'connect_models', return_value=True) as models, \
                patch.object(SETUP, 'sandbox_journey', return_value=0) as sandbox, \
                patch.object(SETUP.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)), \
                contextlib.redirect_stderr(io.StringIO()):
            code = SETUP.journey('/bin/masc', None, 8945)
        return code, picker, models, sandbox

    PLAN = dict(sandbox='apple_container', sandbox_ready=False)

    def test_quick_setup_is_one_question_beside_the_models(self):
        code, picker, models, sandbox = self.journey([[0]], self.PLAN)
        self.assertEqual(code, 0)
        self.assertEqual([call.args[0] for call in picker.call_args_list], ['Quick setup'])
        models.assert_called_once_with('/bin/masc', '/workspace', 8945, ask_first=False)
        sandbox.assert_called_once_with('/bin/masc', '/workspace', 8945, quick_backend='apple_container', models_later=False)

    def test_choosing_each_step_is_the_journey_as_it_was(self):
        code, picker, models, sandbox = self.journey([[1], [0]], self.PLAN)
        self.assertEqual(code, 0)
        self.assertEqual([call.args[0] for call in picker.call_args_list], ['Quick setup', '1 \u00b7 Your workspace'])
        models.assert_called_once_with('/bin/masc', '/workspace', 8945, ask_first=False)
        sandbox.assert_called_once_with('/bin/masc', '/workspace', 8945, quick_backend=None, models_later=False)

    def test_finishing_later_from_the_plan_writes_nothing(self):
        code, _, models, sandbox = self.journey([[2]], self.PLAN)
        self.assertEqual(code, 0)
        models.assert_not_called()
        sandbox.assert_not_called()

    def quick_sandbox(self, catalogs, actions, which, outcome='commands_completed_recheck_required'):
        with patch.object(SETUP, 'sandbox_catalog', side_effect=catalogs) as catalog, \
                patch.object(SETUP, 'prerequisite_catalog', side_effect=actions), \
                patch.object(SETUP.shutil, 'which', side_effect=which), \
                patch.object(SETUP, 'execute_prerequisite', return_value=outcome) as execute, \
                contextlib.redirect_stderr(io.StringIO()):
            arguments = SETUP.quick_sandbox('/bin/masc', 'apple_container')
        self.assertTrue(catalog.call_args_list)
        for call in catalog.call_args_list:
            self.assertEqual(call.kwargs, {'backend': 'apple_container'})
        return arguments, [call.args[2] for call in execute.call_args_list]

    def test_a_fresh_mac_gets_apple_container_installed_started_and_building_without_rosetta(self):
        missing = actions_of('apple_container_verified_install', 'apple_container_official_install', 'apple_container_start')
        installed = iter([None, '/usr/local/bin/container', '/usr/local/bin/container'])
        arguments, steps = self.quick_sandbox(
            [sandbox_catalog_of(sandbox_row('apple_container', 'missing_prerequisite', 'container: executable missing')),
             sandbox_catalog_of(sandbox_row('apple_container', 'probe_failed', 'check failed')),
             sandbox_catalog_of(sandbox_row('apple_container', 'missing_prerequisite', 'Image builds use Rosetta')),
             sandbox_catalog_of(sandbox_row('apple_container', 'service_ready'))],
            [missing, missing, actions_of('apple_container_build_without_rosetta', 'rosetta_install')],
            lambda _name: next(installed))
        self.assertEqual(steps, ['apple_container_verified_install', 'apple_container_start',
                                 'apple_container_build_without_rosetta'])
        self.assertEqual(arguments, APPLE_ARGS)

    def test_a_failed_step_hands_the_sandbox_back_to_step_3(self):
        arguments, steps = self.quick_sandbox(
            [sandbox_catalog_of(sandbox_row('apple_container', 'missing_prerequisite'))],
            [actions_of('apple_container_verified_install', 'apple_container_start')],
            lambda _name: None, outcome='failed')
        self.assertIsNone(arguments)
        self.assertEqual(steps, ['apple_container_verified_install'])

    def test_each_action_runs_once_so_a_service_that_never_answers_ends_at_step_3(self):
        stuck = sandbox_catalog_of(sandbox_row('apple_container', 'probe_failed'))
        offered = actions_of('apple_container_verified_install', 'apple_container_start')
        arguments, steps = self.quick_sandbox([stuck] * 3, [offered] * 3, lambda _name: '/usr/local/bin/container')
        self.assertIsNone(arguments)
        self.assertEqual(steps, ['apple_container_start', 'apple_container_verified_install'])

    def test_a_ready_apple_container_is_taken_as_the_catalog_names_it(self):
        ready = sandbox_catalog_of(sandbox_row('apple_container', 'service_ready'))
        arguments, steps = self.quick_sandbox([ready], [], lambda _name: None)
        self.assertEqual(arguments, APPLE_ARGS)
        self.assertEqual(steps, [])

    def test_the_sandbox_screen_takes_over_when_quick_setup_cannot_finish(self):
        with patch.object(SETUP, 'quick_sandbox', return_value=None), \
                patch.object(SETUP, 'select_sandbox', return_value=None) as screen, \
                patch.object(SETUP.subprocess, 'run', return_value=subprocess.CompletedProcess([], 0)), \
                contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(SETUP.sandbox_journey('/bin/masc', '/workspace', 8945, quick_backend='apple_container'), 0)
        screen.assert_called_once_with('/bin/masc', '/workspace', port=8945)


if __name__ == '__main__':
    unittest.main()
