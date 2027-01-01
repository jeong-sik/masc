#!/usr/bin/env python3
"""Step 2 of `masc setup`: one screen connects the models of a computer.

A test types what a person types, a line for each time setup waits. The input
ends there, so a screen too many is an error. Without --binary a stand-in for
`masc` answers (fixtures/stand_in_masc.py); with it, the last class runs the
same screen against the real executable, in a scratch workspace and HOME.
"""
import contextlib
import importlib.util
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import tomllib
import unittest
import uuid
from unittest.mock import patch

from setup_cli_fixtures import ModelServer, signed_in_client

BINARY = None
if len(sys.argv) > 2 and sys.argv[1] == '--binary':
    BINARY = str(Path(sys.argv.pop(2)).resolve())
    sys.argv.pop(1)

HERE = Path(__file__).resolve().parent
MODULE = importlib.util.spec_from_file_location('setup', HERE.parent / 'scripts/install-runtime-setup.py')
assert MODULE is not None and MODULE.loader is not None
SETUP = importlib.util.module_from_spec(MODULE)
MODULE.loader.exec_module(SETUP)

PORT = 8945
KEY = 'not-a-real-key-of-a-test'
CLAUDE = {'service': 'claude-code', 'model': 'claude-opus-5-6', 'effort': 'high'}
CODEX = {'service': 'codex', 'model': 'gpt-6.2-sol', 'effort': 'medium'}
OPENROUTER = {'service': 'openrouter', 'model': 'deepseek/deepseek-v4-flash', 'effort': 'high'}
TINY = {'service': 'ollama', 'model': 'tiny'}


def service(name, label, by, step=None, client=None, installed=None):
    return {'service': name, 'label': label, 'by': by, 'client': client, 'installed': installed,
            'billing': 'LOCAL' if step is None else 'API_KEY' if by == 'KEY' else 'SUBSCRIPTION',
            'page': 'https://example.com/' + label, 'command': None, 'connected': 0,
            'variable': name.upper() + '_API_KEY' if by == 'KEY' else None,
            'suggested': None if step is None else {'model': step['model'], 'effort': step['effort']}}


SERVICES = [service('claude-code', 'Claude Code', 'LOGIN', CLAUDE, 'claude-code', True),
            service('codex', 'Codex', 'LOGIN', CODEX, 'codex', False),
            service('openrouter', 'OpenRouter', 'KEY', OPENROUTER),
            service('ollama', 'Ollama', 'OPEN'),
            service(None, 'A server of your own', 'ADDRESS')]


def here(name, source, account=None, **known):
    label = next(row['label'] for row in SERVICES if row['service'] == name)
    return dict({'service': name, 'label': label, 'source': source, 'account': account, 'keptLogin': None,
                 'variable': None, 'login': None, 'sameLoginAs': [], 'sameKeyAs': []}, **known)


def login(name, account=None):
    return here(name, 'OWN_LOGIN', account, login='me@example.com')


def variable():
    return here('openrouter', 'ENVIRONMENT', variable='OPENROUTER_API_KEY')


def ollama(*models):
    return here('ollama', 'LOCAL_SERVER', address='http://127.0.0.1:11434',
                models=[{'model': model, 'window': None, 'takes_tools': None} for model in models])


def account(name):
    return {'name': name, 'label': next(row['label'] for row in SERVICES if row['service'] == name),
            'service': name, 'home': None, 'address': None, 'enabled': True}


def calling(*steps, order='main', limit=None):
    """A workspace whose Keepers call these steps, with an account of each service."""
    return {'accounts': [account(step['service']) for step in steps],
            'default': {'order': order, 'contextLimit': limit, 'steps': list(steps)}}


def set_order(*steps, **said):
    return dict({'change': 'set_order', 'order': 'main', 'steps': list(steps), 'max_context': None}, **said)


SET_DEFAULT = {'change': 'set_default', 'order': 'main'}
OWN_LOGINS = [{'service': name, 'with': {'own_login': True}} for name in ('claude-code', 'codex')]


class Keyboard(io.StringIO):
    def isatty(self):
        return True


@contextlib.contextmanager
def typing(test, keys, secrets=()):
    """What a person types, each line and each secret at its own stop. Yields the screen."""
    keyboard = Keyboard(''.join(key + '\n' for key in keys))
    with tempfile.TemporaryFile('w+') as screen, patch.object(sys, 'stdin', keyboard), \
            contextlib.redirect_stderr(screen), \
            patch.object(SETUP.getpass, 'getpass', side_effect=list(secrets)) as hidden:
        yield screen
    test.assertEqual((keyboard.read(), hidden.call_count), ('', len(secrets)), 'setup did not wait for all of it')


class Screen(unittest.TestCase):
    def setUp(self):
        temporary = tempfile.TemporaryDirectory(prefix='masc-setup-models-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.masc = self.root / 'masc'
        shutil.copy(HERE / 'fixtures/stand_in_masc.py', self.masc)
        for name in ('claude-code', 'codex'):
            program = self.root / name
            program.write_text(f'#!/bin/sh\nexec "{self.masc}" signed-in {name}\n')
            program.chmod(0o700)
        self.masc.chmod(0o700)

    def workspace(self, **said):
        """A new workspace, but for what is said."""
        (self.root / 'workspace.json').write_text(json.dumps(dict({
            'revision': 'first', 'services': SERVICES, 'found': [], 'jobs': [], 'silent': {}, 'used_up': [],
            'refusals': [], 'served': [], 'serving': {'context': 32768, 'tools': True}, 'calls': [],
            # How many answers each check gives before the server stops, and whether it is away at each look.
            'stops': [], 'away': [],
            # Whether the server that saves is of a version before `keys_left`.
            'is_earlier': False, 'accounts': [], 'default': None}, **said)))

    def later(self, **said):
        """The same workspace, with this changed since."""
        workspace = self.root / 'workspace.json'
        workspace.write_text(json.dumps(dict(json.loads(workspace.read_text()), **said)))

    def connect(self, *keys, secrets=(), goes_on=True, **how):
        """Step 2 with these keys typed. What it showed."""
        with typing(self, keys, secrets) as screen:
            self.assertIs(SETUP.connect_models(self.masc, self.root, PORT, **how), goes_on)
            screen.seek(0)
            return screen.read()

    def calls(self, *command):
        """What was sent to each run of a command, in turn."""
        calls = json.loads((self.root / 'workspace.json').read_text())['calls']
        return [json.loads(typed) if typed else arguments
                for arguments, typed in calls if arguments[:len(command)] == list(command)]

    def saved(self):
        """The accounts of the one save, and the changes by their kind."""
        [request] = self.calls('models', 'connect')
        changes = {}
        for change in request['changes']:
            changes.setdefault(change['change'], []).append(change)
        return request['accounts'], changes

    def asked(self):
        return [[(step['model'], *step['accounts']) for step in request['steps']]
                for request in self.calls('models', 'check')]


class ModelReceipts(Screen):
    def test_setup_pins_the_file_and_uses_a_fresh_id_for_each_operation(self):
        self.workspace(found=[login('claude-code'), login('codex')])
        self.connect('')
        [save] = self.calls('models', 'connect')
        [check] = self.calls('models', 'check')
        self.assertEqual(save['expected_revision'], 'first')
        self.assertEqual(check['expected_revision'], 'first+')
        ids = {save['connection_id'], check['check_id']}
        self.assertEqual(len(ids), 2)
        self.assertTrue(all(uuid.UUID(value).version == 7 and str(uuid.UUID(value)) == value for value in ids))

    def test_an_unknown_or_incomplete_batch_cannot_leave_any_model_ready(self):
        self.workspace(**calling(CLAUDE, CODEX))
        setup = SETUP.ModelStep(self.masc, self.root, PORT)
        setup.look()

        def corrupted(argv, request, waiting, on_line):
            sent = json.loads(request)
            first = dict(step=0, account='claude-code', answered=True, usable=True,
                         model=None, seconds=0.5, check_id=sent['check_id'], source_revision=sent['expected_revision'])
            other = dict(first, step=1, account='codex')
            on_line(json.dumps(first))
            if problem == 'repeated field':
                on_line('{"step":1,' + json.dumps(other)[1:])
            elif problem == 'duplicate step':
                on_line(json.dumps(first))
                on_line(json.dumps(other))
            elif problem != 'stopped':
                on_line(json.dumps(dict(other, **problem)))
            return 0, [], ''

        for problem in [
            'stopped', 'repeated field', 'duplicate step', {'step': -1}, {'step': True}, {'step': 2},
            {'account': 'claude-code'}, {'account': None}, {'usable': False}, {'answered': 1},
            {'model': ' '}, {'code': 'timed_out'}, {'seconds': True}, {'seconds': -1}, {'seconds': float('inf')},
            {'check_id': 'unstated'}, {'source_revision': 'another file'},
        ]:
            with self.subTest(problem=problem), patch.object(SETUP, 'run_masc', corrupted), typing(self, (), ()):
                with self.assertRaises(SETUP.SetupError):
                    setup.answered()
                self.assertEqual(setup.answers, {})

    def test_replies_cannot_authorize_an_account_that_was_not_sent(self):
        self.workspace(found=[login('claude-code')])
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        step.look()
        run = SETUP.run_masc

        def corrupted(argv, request, waiting, on_line):
            if argv[2] != 'connect':
                return run(argv, request=request, waiting=waiting, on_line=on_line)
            sent = json.loads(request)
            receipt = dict(ok=True, connection_id=sent['connection_id'], expected_revision=sent['expected_revision'],
                           revision='second', accounts=[{'account': 'claude-code'}], undo=None,
                           keys_left=[], warnings=[])
            on_line(json.dumps(dict(receipt, **problem)))
            return 0, [], ''

        for problem in [
            {'ok': False}, {'connection_id': 'other'}, {'expected_revision': 'moved'},
            {'accounts': []}, {'accounts': [{'account': 'a'}, {'account': 'b'}]}, {'revision': 'first'},
            {'error': 'unknown'}, {},  # Even a plausible response needs a matching read.
        ]:
            with self.subTest(problem=problem), patch.object(SETUP, 'run_masc', corrupted), typing(self, (), ()):
                with self.assertRaises(SETUP.SetupError):
                    step.connect(OWN_LOGINS[:1], [])
        self.assertEqual(self.asked(), [])

    def test_an_ambiguous_account_list_cannot_initiate_a_call(self):
        self.workspace(**dict(calling(CLAUDE), accounts=[account('claude-code')] * 2))
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        with self.assertRaises(SETUP.SetupError):
            step.look()
        self.assertEqual(self.asked(), [])


class OneStop(Screen):
    def test_enter_connects_everything_found_and_asks_each(self):
        self.workspace(found=[login('claude-code'), login('codex'), variable(), ollama('tiny')])
        self.connect('')
        accounts, changes = self.saved()
        self.assertEqual(accounts, OWN_LOGINS + [
            {'service': 'openrouter', 'with': {'variable': 'OPENROUTER_API_KEY'}}])
        self.assertEqual(changes, {'set_order': [set_order(CLAUDE, CODEX, OPENROUTER)], 'set_default': [SET_DEFAULT]})
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code'), (CODEX['model'], 'codex'),
                                         (OPENROUTER['model'], 'openrouter')]])

    def test_what_nobody_marked_is_not_connected(self):
        its_key = here('openrouter', 'ENVIRONMENT', variable='OPENROUTER_API_KEY', sameKeyAs=['Claude Code'])
        # A mark that was taken away, and a key that would spend the limit of a client twice.
        for found, keys in ([login('claude-code'), login('codex')], '1'), ([login('claude-code'), its_key], ''):
            with self.subTest(keys):
                self.workspace(found=found)
                self.connect(keys)
                accounts, changes = self.saved()
                self.assertEqual(accounts, OWN_LOGINS[:1])
                self.assertEqual(changes['set_order'], [set_order(CLAUDE)])
                self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code')]])

    def test_an_account_that_was_switched_off_comes_on_when_it_is_chosen(self):
        off, on = dict(account('codex'), enabled=False), dict(account('codex'), name='codex-2')
        both = calling(CLAUDE)
        # "Connect something else…", then Codex. Where another account of it is on, that one answers already.
        for said, kinds in ((dict(both, accounts=both['accounts'] + [off]), ['set_account', 'set_order']),
                            (dict(calling(CODEX), accounts=[off, on]), [])):
            with self.subTest(kinds):
                self.workspace(**said)
                self.connect('2', '2')
                self.assertEqual([change['change'] for request in self.calls('models', 'connect')
                                  for change in request['changes']], kinds)

    def test_two_logins_of_a_service_answer_one_step(self):
        self.workspace(found=[login('claude-code'), login('codex'),
                              here('claude-code', 'KEPT_LOGIN', keptLogin='second', login='me@example.org')])
        self.connect('')
        accounts, changes = self.saved()
        self.assertEqual(accounts, OWN_LOGINS + [{'service': 'claude-code', 'with': {'kept_login': 'second'}}])
        self.assertEqual(changes['set_order'], [set_order(CLAUDE, CODEX)])
        self.assertEqual(len(self.asked()[0]), 3)

    def test_a_local_model_is_measured_and_described_in_the_same_save(self):
        self.workspace(found=[ollama('tiny')])
        self.connect('')
        accounts, changes = self.saved()
        self.assertEqual(accounts, [{'service': 'ollama', 'with': {}}])
        self.assertEqual(changes['describe_model'], [dict(
            TINY, change='describe_model', max_context=32768, tools_support=True)])
        self.assertEqual([change['steps'] for change in changes['set_order']], [[TINY]])

    def test_unknown_tool_support_is_left_out_unless_explicitly_declared(self):
        self.workspace(found=[ollama('tiny')], serving=dict(context=32768, tools=None))
        self.connect('', '', '3', goes_on=False)
        self.assertEqual(self.calls('models', 'connect'), [])
        self.assertEqual(self.asked(), [])
        self.connect('', '2')
        _, changes = self.saved()
        self.assertIs(changes['describe_model'][0]['tools_support'], True)
        self.assertEqual(self.asked(), [[('tiny', 'ollama')]])

    def test_skipping_one_local_model_keeps_both_marks_and_the_extra_key(self):
        self.workspace(found=[ollama('tiny'), login('claude-code')], serving=dict(context=32768, tools=None))
        self.connect('1,2,3', '3', '', secrets=[KEY])
        accounts, changes = self.saved()
        self.assertEqual(accounts, OWN_LOGINS[:1] + [{'service': 'openrouter', 'with': {'key': KEY}}])
        self.assertEqual(changes, {'set_order': [set_order(CLAUDE, OPENROUTER)], 'set_default': [SET_DEFAULT]})
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code'), (OPENROUTER['model'], 'openrouter')]])

    def test_a_new_model_is_checked_even_after_an_older_one_on_that_account(self):
        old = dict(TINY, model='older')
        self.workspace(**calling(old), found=[dict(ollama('tiny'), account='ollama')],
                       serving=dict(context=32768, tools=None), silent_models={'tiny': 'tool_not_called'})
        # The first model answers. The second is reached and fails its own tool check.
        shown = self.connect('2', '2')
        self.assertEqual(self.saved()[1]['set_order'], [set_order(old, TINY)])
        self.assertEqual(self.asked(), [[('older', 'ollama'), ('tiny', 'ollama')]])
        self.assertTrue(any('✓' in row and 'older' in row for row in shown.splitlines()))
        self.assertTrue(any('✗' in row and 'tiny' in row for row in shown.splitlines()))

    def test_one_connection_can_have_two_new_models_and_checks_in_reverse_order(self):
        self.workspace(found=[ollama('tiny', 'other')], silent_models={'tiny': 'tool_not_called'})
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        with typing(self, ['1,2']):
            step.look()
            self.assertTrue(step.choose())
            self.assertTrue(step.answered())
        accounts, changes = self.saved()
        self.assertEqual(accounts, [{'service': 'ollama', 'with': {}}])
        self.assertEqual(changes['set_order'], [set_order(TINY, dict(TINY, model='other'))])
        self.assertEqual(self.asked(), [[('tiny', 'ollama'), ('other', 'ollama')]])
        self.assertFalse(step.answers['ollama', 'tiny']['usable'])
        self.assertEqual(step.answers['ollama', 'other']['model'], 'other')
        self.later(revision='moved')
        step.look()
        self.assertEqual(step.answers, {})
        self.assertEqual(list(step.checks()), [('ollama', 'tiny')])

    def test_the_saved_model_must_still_be_callable_on_its_account(self):
        self.workspace(**calling(TINY), found=[dict(ollama('new'), account='ollama')])
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        with typing(self, ['2']):
            step.look()
            self.assertTrue(step.choose())
            self.later(**calling(TINY))
            step.look()
            with self.assertRaises(SETUP.SetupError):
                step.answered()
        self.assertEqual(self.asked(), [])

    def test_only_this_models_serving_observation_can_be_saved(self):
        for change in [dict(context=-1), dict(context=True), dict(context=0), dict(tools='yes'),
                       dict(model='another'), dict(context_source='serving_endpoint'),
                       dict(context_source='not_reported'), dict(protocol='another'), dict(protocol=None),
                       dict(error='missing')]:
            with self.subTest(change=change):
                self.workspace(found=[ollama('tiny')], serving=dict({'context': 32768, 'tools': True}, **change))
                with self.assertRaises(SETUP.SetupError):
                    self.connect('')
                self.assertEqual(self.calls('models', 'connect'), [])
                self.assertEqual(self.asked(), [])

    def test_one_answer_or_a_used_up_limit_is_enough_to_go_on(self):
        for silent in ({'codex': 'key_refused'}, {'claude-code': 'quota_exhausted', 'codex': 'timed_out'}):
            with self.subTest(silent):
                self.workspace(found=[login('claude-code'), login('codex')], silent=silent, used_up=['claude-code'])
                self.connect('')

    def test_a_job_that_nobody_connected_can_do_is_named(self):
        for follows, named in ((True, self.assertIn), (False, self.assertNotIn)):
            with self.subTest(follows=follows):
                self.workspace(**calling(CODEX), jobs=[
                    {'name': 'verifier_exact', 'followsDefault': follows, 'lacks': 'ABLE_ACCOUNT'}])
                named('cannot check that finished work is done', self.connect(''))

    def test_settings_a_person_made_are_asked_and_not_replaced(self):
        self.workspace(**calling(CLAUDE, order='work', limit=200000), found=[login('claude-code', 'claude-code')])
        self.connect('')
        self.assertEqual(self.calls('models', 'connect'), [])
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code')]])

    def test_a_service_from_the_list_goes_into_the_same_save_as_what_is_marked(self):
        self.workspace(found=[login('claude-code'), login('codex')])
        # Three stops: the marks with "Connect something else…", the service, its key.
        self.connect('1,2,3', '3', secrets=[KEY])
        accounts, changes = self.saved()
        self.assertEqual(accounts, OWN_LOGINS + [{'service': 'openrouter', 'with': {'key': KEY}}])
        self.assertEqual([change['steps'] for change in changes['set_order']], [[CLAUDE, CODEX, OPENROUTER]])

    def test_an_account_joins_behind_what_a_person_made(self):
        only = dict(CLAUDE, accounts=['claude-code'])
        self.workspace(**calling(only, order='work', limit=200000), found=[
            here('claude-code', 'KEPT_LOGIN', keptLogin='second', login='me@example.org'), login('codex')])
        self.connect('2,3')
        accounts, changes = self.saved()
        self.assertEqual([wanted['with'] for wanted in accounts], [{'kept_login': 'second'}, {'own_login': True}])
        self.assertEqual(changes, {'set_order': [set_order(only, CLAUDE, CODEX, order='work', max_context=200000)]})
        self.assertEqual(len(self.asked()[0]), 3)


class TwoStops(Screen):
    """Nothing on the computer: the service, then its login or its key."""

    def test_a_pasted_key_goes_to_the_save_alone(self):
        self.workspace()
        shown = self.connect('3', secrets=[KEY])
        accounts, changes = self.saved()
        self.assertEqual(accounts, [{'service': 'openrouter', 'with': {'key': KEY}}])
        self.assertEqual([change['steps'] for change in changes['set_order']], [[OPENROUTER]])
        self.assertNotIn(KEY, shown)
        self.assertNotIn(KEY, json.dumps([arguments for arguments, _ in json.loads(
            (self.root / 'workspace.json').read_text())['calls']]))

    def test_an_answer_of_an_earlier_server_ends_in_words(self):
        self.workspace(is_earlier=True)
        with self.assertRaisesRegex(SETUP.SetupError, 'may be connected already.*restart the server'):
            self.connect('3', secrets=[KEY])

    def test_a_missing_program_is_installed_signed_in_and_asked_again(self):
        self.workspace(silent={'codex': 'client_not_authenticated'})
        self.connect('2')
        self.assertEqual(len(self.calls('prerequisite-actions', 'codex', '--execute')), 1)
        self.assertEqual(len(self.calls('signed-in', 'codex')), 1)
        self.assertEqual(self.asked(), [[(CODEX['model'], 'codex')]] * 2)


class NoAnswer(Screen):
    """The screen stays, and starts with what would make the account answer."""

    def test_a_sign_in_to_what_is_called_first_is_the_first_row(self):
        self.workspace(found=[login('claude-code'), variable()],
                       silent={'claude-code': 'client_not_authenticated', 'openrouter': 'key_refused'})
        self.connect('', '')
        self.assertEqual(len(self.calls('signed-in', 'claude-code')), 1)
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code'), (OPENROUTER['model'], 'openrouter')]] * 2)
        self.assertEqual(len(self.calls('models', 'connect')), 1, 'the accounts were connected twice')

    def test_another_key_takes_the_place_of_the_refused_one_in_one_save(self):
        self.workspace(found=[variable()], silent={'openrouter': 'key_refused'})
        self.connect('', '', secrets=[KEY])
        _, replaced = self.calls('models', 'connect')
        self.assertEqual(replaced['accounts'],
                         [{'service': 'openrouter', 'label': 'OpenRouter', 'with': {'key': KEY}}])
        self.assertEqual(replaced['changes'],
                         [{'change': 'disconnect_account', 'account': 'openrouter', 'with_steps': []}])
        self.assertEqual(self.asked()[-1], [(OPENROUTER['model'], 'openrouter-2')])

    def test_the_file_of_a_key_that_was_replaced_is_said_to_stay(self):
        self.workspace(silent={'openrouter': 'key_refused'})
        shown = self.connect('3', '', secrets=[KEY, KEY])
        self.assertEqual(shown.count('The key of OpenRouter is still on this computer.'), 1)

    def test_a_service_added_then_keeps_the_account_that_was_silent(self):
        self.workspace(found=[login('claude-code')], silent={'claude-code': 'timed_out'})
        # Ask again, connect something else, later; then OpenRouter.
        self.connect('', '2', '3', secrets=[KEY])
        self.assertEqual(self.calls('models', 'connect')[-1]['changes'], [set_order(CLAUDE, OPENROUTER)])

    def test_a_workspace_whose_model_stopped_answering_is_asked_first(self):
        self.workspace(**calling(CLAUDE), silent={'claude-code': 'client_not_authenticated'})
        self.connect('', ask_first=True)
        self.assertEqual(len(self.calls('signed-in', 'claude-code')), 1)

    def test_a_login_in_a_folder_of_its_own_is_signed_in_to_there(self):
        for name, client, step in (('claude-code', 'claude', CLAUDE), ('codex', 'codex', CODEX)):
            with self.subTest(name):
                home = str(self.root / 'second')
                self.workspace(**dict(calling(step), accounts=[dict(account(name), home=home)]),
                               silent={name: 'client_not_authenticated'})
                self.connect('', ask_first=True)
                self.assertEqual(self.calls('signed-in'), [])
                self.assertEqual(self.calls('runtime-account-login'), [[
                    'runtime-account-login', '--client', client, '--cli-path', str(self.root / name),
                    '--account-home', home]])

    def test_a_server_that_is_away_brings_the_screen_back(self):
        self.workspace(found=[login('claude-code'), login('codex')], stops=[1], away=[True, False, False, True])
        # Look again, connect what is marked, look again after the server stopped, go on with these.
        self.connect('', '', '', '')
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code'), (CODEX['model'], 'codex')]] * 2)
        self.assertEqual(len(self.calls('models', 'connect')), 1, 'the accounts were connected twice')

    def test_later_leaves_the_settings_as_they_are(self):
        self.workspace(found=[login('claude-code')])
        self.connect('3', goes_on=False)
        self.assertEqual(self.calls('models', 'connect'), [])
        self.assertEqual(self.asked(), [])


class Refusals(Screen):
    def test_a_refused_save_is_said_and_its_variable_is_no_longer_marked(self):
        self.workspace(found=[login('claude-code'), variable()],
                       refusals=[{'code': 'not_on_this_computer', 'missing': 'OPENROUTER_API_KEY'}])
        self.assertIn('not saved', self.connect('', ''))
        self.assertEqual([request['accounts'] for request in self.calls('models', 'connect')][-1], OWN_LOGINS[:1])
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code')]])

    def test_a_local_model_keepers_cannot_work_with_is_not_connected(self):
        for serving in ({'context': 32768, 'tools': False}, {'context': None, 'tools': True}):
            with self.subTest(serving):
                self.workspace(found=[ollama('tiny')], serving=serving)
                self.connect('', '3', goes_on=False)
                self.assertEqual(self.calls('models', 'connect'), [])


class WithoutAScreen(Screen):
    """`masc setup --connect`, which the installer runs for --provider."""

    def connect_service(self, name):
        with typing(self, []):
            return SETUP.connect_service(self.masc, self.root, PORT, name)

    def test_a_service_gets_in_with_its_variable_or_login_and_is_asked(self):
        for name, way, step in (('openrouter', [{'variable': 'OPENROUTER_API_KEY'}], OPENROUTER),
                                ('claude-code', [{'own_login': True}], CLAUDE)):
            for silent, status in ({}, 0), ({name: 'timed_out'}, 3):
                with self.subTest(name, status=status):
                    self.workspace(silent=silent, found=[login('claude-code')])
                    self.assertEqual(self.connect_service(name), status)
                    accounts, changes = self.saved()
                    self.assertEqual([wanted['with'] for wanted in accounts], way)
                    self.assertEqual([change['steps'] for change in changes['set_order']], [[step]])
                    self.assertEqual(self.asked(), [[(step['model'], name)]])

    def test_an_installation_that_reaches_no_model_asks_none(self):
        self.workspace()
        with patch.dict(os.environ, MASC_INSTALL_NO_PING='1'):
            self.assertEqual(self.connect_service('openrouter'), 0)
        self.assertEqual((len(self.calls('models', 'connect')), self.asked()), (1, []))

    def test_connect_does_not_claim_support_that_was_not_reported(self):
        self.workspace(found=[ollama('tiny')], serving=dict(context=32768, tools=None))
        with self.assertRaises(SETUP.Refused):
            self.connect_service('ollama')
        self.assertEqual(self.calls('models', 'connect'), [])
        self.assertEqual(self.asked(), [])

    def test_what_a_person_has_to_choose_start_or_sign_in_to_is_not_connected(self):
        self.workspace(found=[ollama('tiny', 'other')])
        # Claude Code is signed out, and Codex is not installed.
        for name in ('ollama', 'nobody', 'claude-code', 'codex'):
            with self.subTest(name), self.assertRaises(SETUP.Refused):
                self.connect_service(name)
        self.assertEqual(self.calls('models', 'connect'), [])

    def test_a_login_somebody_made_or_connected_before_is_enough(self):
        kept = here('claude-code', 'KEPT_LOGIN', keptLogin='second', login='me@example.org')
        self.workspace(found=[kept])
        self.assertEqual(self.connect_service('claude-code'), 0)
        self.assertEqual(self.saved()[0], [{'service': 'claude-code', 'with': {'kept_login': 'second'}}])
        # Its account is there now, and this computer is still signed out.
        self.later(found=[], calls=[])
        self.assertEqual(self.connect_service('claude-code'), 0)
        self.assertEqual(self.calls('models', 'connect'), [])


class OwnServer(Screen):
    def test_an_address_with_a_password_in_it_goes_nowhere(self):
        self.workspace()
        # The address, then later: no key is asked for.
        self.connect('5', 'http://me:secret@127.0.0.1:8080/v1', '6', goes_on=False)
        self.assertNotIn('secret', json.dumps(self.calls()))

    def test_a_server_that_is_connected_already_is_gone_on_with(self):
        # The first visit stops at a model whose window nobody says.
        self.workspace(served=[{'model': 'tiny', 'window': None, 'takes_tools': None}],
                       serving={'context': None, 'tools': True})
        self.connect('5', 'http://127.0.0.1:8080/v1', '6', secrets=[''], goes_on=False)
        self.later(serving={'context': 32768, 'tools': True})
        self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[''])
        [listing] = self.calls('models', 'listed')
        self.assertEqual(listing['account'], 'own-server')
        self.assertEqual(listing['expected_revision'], 'first+')
        self.assertEqual(uuid.UUID(listing['listing_id']).version, 7)
        self.assertNotIn(listing['listing_id'], [save['connection_id'] for save in self.calls('models', 'connect')])
        order = self.calls('models', 'connect')[-1]
        self.assertEqual(order['accounts'], [])
        self.assertEqual([change['steps'] for change in order['changes'] if change['change'] == 'set_order'],
                         [[dict(TINY, service='own-server')]])

    def test_a_different_saved_address_cannot_use_the_entered_key(self):
        entered = 'https://example.invalid/api'
        account = dict(name='own', label='example.invalid', service='own', enabled=True, home=None)
        self.workspace(accounts=[dict(account, address='https://example.invalid/other/v1')],
                       refusals=[{'code': 'already_connected', 'account': 'own'}])
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        step.look()
        with typing(self, [entered], [KEY]), self.assertRaises(SETUP.SetupError):
            step.own_server()
        self.assertEqual(self.calls('models', 'listed'), [])
        self.assertEqual(self.calls('runtime-serving-context'), [])
        self.assertEqual(len(self.calls('models', 'connect')), 1)

        # The same check applies to the account read back after a successful save.
        self.workspace(served=[{'model': 'tiny', 'window': None, 'takes_tools': None}])
        step.look()
        look = step.look

        def replaced():
            look()
            step.accounts['own-server']['address'] = 'https://other.invalid/api/v1'

        with patch.object(step, 'look', replaced), typing(self, [entered], [KEY]), self.assertRaises(SETUP.SetupError):
            step.own_server()
        self.assertEqual(self.calls('runtime-serving-context'), [])
        self.assertEqual(len(self.calls('models', 'connect')), 1)

    def test_only_the_list_for_the_selected_file_can_lead_to_a_context_request(self):
        entered = 'https://example.invalid/api/'
        saved = 'https://example.invalid/api/v1'
        account = dict(name='own', label='Work', service='own', enabled=True, home=None, address=saved)
        row = dict(model='tiny', window=None, takes_tools=None)
        self.workspace(accounts=[account])
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        step.look()
        run = SETUP.run_masc

        def listing(argv, request, waiting, on_line):
            if argv[2] != 'listed':
                return run(argv, request=request, waiting=waiting, on_line=on_line)
            sent = json.loads(request)
            reply = dict(ok=True, account='own', source_revision='first', listing_id=sent['listing_id'], models=[row])
            for patch_fields in replies:
                on_line(json.dumps(dict(reply, **patch_fields)))
            return 0, [], ''

        refused = {'code': 'already_connected', 'account': 'own'}
        for replies in [[], [{}, {}], [{'account': 'wrong'}], [{'ok': 1}], [{'error': 'not ready'}],
                        [{'listing_id': 'other'}], [{'source_revision': 'second'}], [{'models': [row, row]}],
                        [{'models': [dict(row, window=True)]}], [{'models': [dict(row, takes_tools='yes')]}]]:
            self.later(refusals=[refused])
            with self.subTest(replies=replies), patch.object(SETUP, 'run_masc', listing), typing(self, [entered], [KEY]):
                with self.assertRaises(SETUP.SetupError):
                    step.own_server()
        self.assertEqual(self.calls('runtime-serving-context'), [])
        self.assertEqual(self.asked(), [])
        self.later(refusals=[refused], served=[row])
        with typing(self, [entered], [KEY]):
            self.assertEqual(step.own_server().model, 'tiny')
        self.assertEqual(self.calls('runtime-serving-context'), [
            {'choice': 'openai_compatible', 'endpoint': saved, 'key': KEY}])

    def test_its_key_goes_to_masc_and_lies_in_no_file(self):
        self.workspace(served=[{'model': 'tiny', 'window': None, 'takes_tools': None}])
        self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[KEY])
        self.assertEqual(self.calls('runtime-serving-context'), [
            {'choice': 'openai_compatible', 'endpoint': 'http://127.0.0.1:8080/v1', 'key': KEY}])

    def test_discovery_can_say_what_a_context_read_does_not(self):
        self.workspace(served=[dict(model='tiny', window=None, takes_tools=True)],
                       serving={'context': 32768, 'tools': None})
        self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[''])
        _, order = self.calls('models', 'connect')
        [model] = [change for change in order['changes'] if change['change'] == 'describe_model']
        self.assertIs(model['tools_support'], True)
        self.assertEqual(model['max_context'], 32768)

    def test_an_unknown_capability_in_a_listing_is_not_a_declaration(self):
        self.workspace(served=[dict(model='tiny', window=32768, takes_tools=None)],
                       serving={'context': None, 'tools': None})
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        step.look()
        with typing(self, ['http://127.0.0.1:8080/v1', ''], ['']), self.assertRaises(SETUP.Refused):
            step.own_server()
        [connection] = self.calls('models', 'connect')
        self.assertEqual(connection['changes'], [])
        self.assertEqual(len(self.calls('runtime-serving-context')), 1)
        self.assertEqual(self.asked(), [])

    def test_own_server_with_no_eligible_model_keeps_other_accounts(self):
        for listed in (None, True, False):
            with self.subTest(listed=listed):
                self.workspace(found=[login('claude-code')],
                               served=[dict(model='tiny', window=32768, takes_tools=listed)],
                               serving={'context': None, 'tools': False})
                self.connect('1,2', '5', 'http://127.0.0.1:8080/v1', secrets=[''])
                server, other = self.calls('models', 'connect')
                self.assertEqual(server['changes'], [])
                self.assertEqual(other['accounts'], OWN_LOGINS[:1])
                self.assertEqual(other['changes'], [set_order(CLAUDE), SET_DEFAULT])
                self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code')]])
                self.assertEqual(len(self.calls('runtime-serving-context')), 0 if listed is False else 1)

    def test_a_private_props_page_still_allows_a_manual_declaration(self):
        self.workspace(served=[dict(model='tiny', window=8192, takes_tools=None)],
                       serving=dict(context=None, listed_window=8192, tools=None,
                                    context_source='props_unavailable', props_http_status=401))
        shown = self.connect('5', 'http://127.0.0.1:8080/v1', '2', secrets=[''])
        self.assertIn('HTTP 401', shown)
        _, order = self.calls('models', 'connect')
        [saved] = [change for change in order['changes'] if change['change'] == 'describe_model']
        self.assertEqual(saved['max_context'], 8192)
        self.assertIs(saved['tools_support'], True)
        self.assertEqual(self.asked(), [[('tiny', 'own-server')]])

    def test_an_unrelated_props_page_preserves_only_the_observed_listing(self):
        for reason in ['no_response', 'unexpected_page']:
            with self.subTest(reason=reason):
                self.workspace(served=[dict(model='tiny', window=65536, takes_tools=True)],
                               serving=dict(context=None, listed_window=8192, tools=True,
                                            context_source='props_unavailable', props_problem=reason))
                self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[''])
                _, order = self.calls('models', 'connect')
                [saved] = [change for change in order['changes'] if change['change'] == 'describe_model']
                self.assertEqual(saved['max_context'], 8192)
                self.assertEqual(self.asked(), [[('tiny', 'own-server')]])

    def test_local_and_entered_servers_use_the_same_observation(self):
        self.workspace(found=[ollama('tiny')],
                       serving=dict(protocol='openai_compatible', context=None, listed_window=8192,
                                    tools=None, context_source='props_unavailable', props_problem='no_response'))
        step = SETUP.ModelStep(self.masc, self.root, PORT)
        step.look()
        row = dict(ollama('tiny'), service='llama_cpp')
        with typing(self, ['2']):
            model = step.local_model(row, 'tiny', interactive=True)
        self.assertEqual(model.described['max_context'], 8192)
        self.assertIs(model.described['tools_support'], True)
        self.later(serving=dict(protocol='ollama', context=None, listed_window=8192, tools=True,
                                context_source='not_reported'))
        with self.assertRaises(SETUP.SetupError):
            step.local_model(ollama('tiny'), 'tiny')

    def test_the_serving_window_takes_precedence_over_an_advertised_maximum(self):
        self.workspace(served=[dict(model='tiny', window=65536, takes_tools=True)],
                       serving={'context': 16384, 'tools': None})
        self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[''])
        _, order = self.calls('models', 'connect')
        [saved] = [change for change in order['changes'] if change['change'] == 'describe_model']
        self.assertIs(saved['tools_support'], True)
        self.assertEqual(saved['max_context'], 16384)

    def test_its_model_is_described_once_the_server_is_connected(self):
        self.workspace(served=[{'model': 'embed', 'window': 512, 'takes_tools': False},
                               {'model': 'tiny', 'window': None, 'takes_tools': None}])
        self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[''])
        server, order = self.calls('models', 'connect')
        self.assertEqual(server['accounts'], [
            {'label': '127.0.0.1:8080', 'with': {'address': 'http://127.0.0.1:8080/v1', 'key': None}}])
        tiny = dict(TINY, service='own-server')
        self.assertEqual(order['accounts'], [])
        self.assertEqual(order['changes'], [
            dict(tiny, change='describe_model', max_context=32768, tools_support=True),
            set_order(tiny), SET_DEFAULT])


@unittest.skipUnless(BINARY, '--binary names the executable')
class RealExecutable(unittest.TestCase):
    def setUp(self):
        assert BINARY is not None
        self.masc = BINARY
        temporary = tempfile.TemporaryDirectory(prefix='masc-setup-models-')
        self.addCleanup(temporary.cleanup)
        self.root = Path(temporary.name).resolve()
        self.base, self.home = self.root / 'workspace', self.root / 'home'
        self.home.mkdir()
        environment = patch.dict(os.environ, {
            'HOME': str(self.home), 'XDG_CONFIG_HOME': str(self.root / 'config'),
            'PATH': f'{self.root / "bin"}:/usr/bin:/bin'}, clear=True)
        environment.start()
        self.addCleanup(environment.stop)
        subprocess.run([self.masc, 'init', '--base-path', str(self.base)], check=True,
                       stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

    def connect(self, *keys, secrets=()):
        with typing(self, keys, secrets) as screen:
            goes_on = SETUP.connect_models(self.masc, self.base, PORT)
            screen.seek(0)
            self.assertIs(goes_on, True, screen.read())
        settings = tomllib.loads((self.base / '.masc/config/runtime.toml').read_text())['runtime']
        return settings['orders'][settings['default']]['steps']

    def test_enter_is_all_it_takes_with_a_signed_in_client(self):
        signed_in_client(self.root / 'bin/claude', self.home)
        self.assertEqual(self.connect(''), [CLAUDE])

    def test_enter_connects_a_client_that_runs_on_a_key_and_not_the_key_too(self):
        signed_in_client(self.root / 'bin/claude', self.home)
        os.environ['ANTHROPIC_API_KEY'] = KEY
        self.assertEqual(self.connect(''), [CLAUDE])

    def test_an_account_somebody_kept_stays_after_it_signs_out(self):
        for name in ('claude', 'codex'):
            signed_in_client(self.root / 'bin' / name, self.home)
        self.assertEqual(self.connect(''), [CLAUDE, CODEX])
        (self.home / '.codex/auth.json').unlink()
        self.assertEqual(self.connect(''), [CLAUDE, CODEX])

    def test_a_client_that_is_signed_out_takes_the_place_of_nobody(self):
        for name in ('claude', 'codex'):
            signed_in_client(self.root / 'bin' / name, self.home)
        (self.home / '.codex/auth.json').unlink()
        settings = self.base / '.masc/config/runtime.toml'
        came = settings.read_text()
        with typing(self, []), self.assertRaises(SETUP.Refused):
            SETUP.connect_service(self.masc, self.base, PORT, 'codex')
        self.assertEqual(settings.read_text(), came)

    def test_a_server_of_ones_own_answers_keepers(self):
        server = ModelServer()
        self.addCleanup(server.close)
        found = json.loads(subprocess.run(
            [self.masc, 'models', 'found', '--base-path', str(self.base), '--port', str(PORT)],
            check=True, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE).stdout)
        own = next(index for index, row in enumerate(found['services'], 1) if row['by'] == 'ADDRESS')
        [step] = self.connect(str(own), server.address, secrets=[''])
        self.assertEqual(step['model'], server.MODEL)


if __name__ == '__main__':
    unittest.main()
