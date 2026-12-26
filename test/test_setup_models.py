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
                 'variable': None, 'login': None, 'sameLoginAs': []}, **known)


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


def first_settings():
    """What a new workspace starts with: two accounts nobody chose."""
    return {'accounts': [account('claude-code'), account('codex')],
            'default': {'order': 'main', 'contextLimit': None, 'steps': [CLAUDE, CODEX],
                        'firstAccounts': ['claude-code', 'codex']}}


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
        (self.root / 'workspace.json').write_text(json.dumps(dict({
            'revision': 'first', 'services': SERVICES, 'found': [], 'jobs': [], 'silent': {}, 'used_up': [],
            'refusals': [], 'served': [], 'serving': {'context': 32768, 'tools': True}, 'calls': [],
            # How many answers each check gives before the server stops, and whether it is away at each look.
            'stops': [], 'away': [],
            # Whether the server that saves is of a version before `keys_left`.
            'is_earlier': False},
            **dict(first_settings(), **said))))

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


class OneStop(Screen):
    def test_enter_connects_everything_found_and_asks_each(self):
        self.workspace(found=[login('claude-code', 'claude-code'), login('codex', 'codex'), variable(),
                              ollama('tiny')])
        self.connect('')
        accounts, changes = self.saved()
        self.assertEqual(accounts, [{'service': 'openrouter', 'with': {'variable': 'OPENROUTER_API_KEY'}}])
        self.assertEqual(changes, {'set_order': [
            {'change': 'set_order', 'order': 'main', 'steps': [CLAUDE, CODEX, OPENROUTER], 'max_context': None}]})
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code'), (CODEX['model'], 'codex'),
                                         (OPENROUTER['model'], 'openrouter')]])

    def test_the_same_save_drops_a_first_account_that_nobody_chose_and_says_so(self):
        # Codex is not here, or it is here and its mark was taken away. Named once more than its row names it.
        for found, keys in ([login('claude-code', 'claude-code')], ''), (
                [login('claude-code', 'claude-code'), login('codex', 'codex')], '1'):
            with self.subTest(rows=len(found)):
                self.workspace(found=found)
                self.assertEqual(self.connect(keys).count('Codex'), len(found))
                accounts, changes = self.saved()
                self.assertEqual(accounts, [])
                self.assertEqual([change['steps'] for change in changes['set_order']], [[CLAUDE]])
                self.assertEqual([change['account'] for change in changes['disconnect_account']], ['codex'])
                self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code')]])

    def test_an_order_kept_as_it_came_was_chosen(self):
        both = [login('claude-code', 'claude-code'), login('codex', 'codex')]
        self.workspace(found=both)
        self.connect('')
        # Codex signed out since. A later visit asks who is connected, and takes nobody away.
        self.later(found=both[:1], silent={'codex': 'client_not_authenticated'})
        self.connect('')
        accounts, changes = self.saved()
        self.assertEqual((accounts, changes), ([], {'set_service': [
            {'change': 'set_service', 'service': name, 'accounts': [name], 'start': 'first'}
            for name in ('claude-code', 'codex')]}))
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code'), (CODEX['model'], 'codex')]] * 2)

    def test_an_account_that_was_switched_off_comes_on_only_when_it_is_chosen(self):
        off, on = dict(account('codex'), enabled=False), dict(account('codex'), name='codex-2')
        came = first_settings()['default']
        new = {'accounts': [account('claude-code'), off], 'default': dict(came, firstAccounts=['claude-code']),
               'found': [login('claude-code', 'claude-code'), login('codex', 'codex')]}
        made = {'accounts': [off, on], 'default': dict(came, steps=[CODEX], firstAccounts=[])}
        # The order stays as it came with it and without it, so each save says that it was chosen.
        for said, keys, kinds in ((new, [''], ['set_service']),
                                  (new, ['1,2'], ['set_account', 'set_service']),
                                  # "Connect something else…", then Codex: its other account is on.
                                  (made, ['2', '2'], [])):
            with self.subTest(keys):
                self.workspace(**said)
                self.connect(*keys)
                self.assertEqual([change['change'] for request in self.calls('models', 'connect')
                                  for change in request['changes']], kinds)

    def test_a_second_login_answers_beside_the_one_a_new_workspace_came_with(self):
        self.workspace(found=[login('claude-code', 'claude-code'), login('codex', 'codex'),
                              here('claude-code', 'KEPT_LOGIN', keptLogin='second', login='me@example.org')])
        self.connect('')
        # A change that said who answers would come after the connection and leave the new one out.
        self.assertEqual(self.saved(), ([{'service': 'claude-code', 'with': {'kept_login': 'second'}}], {}))
        self.assertEqual(len(self.asked()[0]), 3)

    def test_a_local_model_is_measured_and_described_in_the_same_save(self):
        self.workspace(found=[ollama('tiny')])
        self.connect('')
        accounts, changes = self.saved()
        self.assertEqual(accounts, [{'service': 'ollama', 'with': {}}])
        self.assertEqual(changes['describe_model'], [dict(
            TINY, change='describe_model', max_context=32768, tools_support=True)])
        self.assertEqual([change['steps'] for change in changes['set_order']], [[TINY]])

    def test_one_answer_or_a_used_up_limit_is_enough_to_go_on(self):
        for silent in ({'codex': 'key_refused'}, {'claude-code': 'quota_exhausted', 'codex': 'timed_out'}):
            with self.subTest(silent):
                self.workspace(found=[login('claude-code', 'claude-code'), login('codex', 'codex')], silent=silent,
                               used_up=['claude-code'])
                self.connect('')

    def test_a_job_that_nobody_connected_can_do_is_named(self):
        for follows, named in ((True, self.assertIn), (False, self.assertNotIn)):
            with self.subTest(follows=follows):
                self.workspace(accounts=[account('codex')], default=dict(
                    first_settings()['default'], steps=[CODEX], firstAccounts=[]), jobs=[
                        {'name': 'verifier_exact', 'followsDefault': follows, 'lacks': 'ABLE_ACCOUNT'}])
                named('cannot check that finished work is done', self.connect(''))

    def test_settings_a_person_made_are_asked_and_not_replaced(self):
        made = {'order': 'work', 'contextLimit': 200000, 'steps': [CLAUDE], 'firstAccounts': []}
        self.workspace(accounts=[account('claude-code')], default=made, found=[login('claude-code', 'claude-code')])
        self.connect('')
        self.assertEqual(self.calls('models', 'connect'), [])
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code')]])

    def test_a_service_from_the_list_goes_into_the_same_save_as_what_is_marked(self):
        self.workspace(found=[login('claude-code', 'claude-code'), login('codex', 'codex')])
        # Three stops: the marks with "Connect something else…", the service, its key.
        self.connect('1,2,3', '3', secrets=[KEY])
        accounts, changes = self.saved()
        self.assertEqual(accounts, [{'service': 'openrouter', 'with': {'key': KEY}}])
        self.assertEqual([change['steps'] for change in changes['set_order']], [[CLAUDE, CODEX, OPENROUTER]])

    def test_an_account_joins_behind_what_a_person_made(self):
        only = dict(CLAUDE, accounts=['claude-code'])
        made = {'order': 'work', 'contextLimit': 200000, 'steps': [only], 'firstAccounts': []}
        self.workspace(accounts=[account('claude-code')], default=made, found=[
            here('claude-code', 'KEPT_LOGIN', keptLogin='second', login='me@example.org'), login('codex')])
        self.connect('2,3')
        accounts, changes = self.saved()
        self.assertEqual([wanted['with'] for wanted in accounts], [{'kept_login': 'second'}, {'own_login': True}])
        self.assertEqual(changes, {'set_order': [{'change': 'set_order', 'order': 'work', 'max_context': 200000,
                                                  'steps': [only, CLAUDE, CODEX]}]})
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
        self.workspace(found=[login('claude-code', 'claude-code'), variable()],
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
        self.workspace(found=[login('claude-code', 'claude-code')], silent={'claude-code': 'timed_out'})
        # Ask again, connect something else, later; then OpenRouter.
        self.connect('', '2', '3', secrets=[KEY])
        self.assertEqual(self.calls('models', 'connect')[-1]['changes'], [
            {'change': 'set_order', 'order': 'main', 'steps': [CLAUDE, OPENROUTER], 'max_context': None}])

    def test_a_workspace_whose_model_stopped_answering_is_asked_first(self):
        made = {'order': 'main', 'contextLimit': None, 'steps': [CLAUDE], 'firstAccounts': []}
        self.workspace(accounts=[account('claude-code')], default=made,
                       silent={'claude-code': 'client_not_authenticated'})
        self.connect('', ask_first=True)
        self.assertEqual(len(self.calls('signed-in', 'claude-code')), 1)

    def test_a_login_in_a_folder_of_its_own_is_signed_in_to_there(self):
        for name, client, step in (('claude-code', 'claude', CLAUDE), ('codex', 'codex', CODEX)):
            with self.subTest(name):
                home = str(self.root / 'second')
                self.workspace(accounts=[dict(account(name), home=home)], silent={name: 'client_not_authenticated'},
                               default=dict(first_settings()['default'], steps=[step], firstAccounts=[]))
                self.connect('', ask_first=True)
                self.assertEqual(self.calls('signed-in'), [])
                self.assertEqual(self.calls('runtime-account-login'), [[
                    'runtime-account-login', '--client', client, '--cli-path', str(self.root / name),
                    '--account-home', home]])

    def test_a_server_that_is_away_brings_the_screen_back(self):
        self.workspace(found=[login('claude-code', 'claude-code'), login('codex', 'codex')],
                       stops=[1], away=[True, False, False, True])
        # Look again, connect what is marked, look again after the server stopped, go on with these.
        self.connect('', '', '', '')
        self.assertEqual(self.asked(), [[(CLAUDE['model'], 'claude-code'), (CODEX['model'], 'codex')]] * 2)
        self.assertEqual(len(self.calls('models', 'connect')), 1, 'the accounts were connected twice')

    def test_later_leaves_the_settings_as_they_are(self):
        self.workspace(found=[login('claude-code', 'claude-code')])
        self.connect('3', goes_on=False)
        self.assertEqual(self.calls('models', 'connect'), [])
        self.assertEqual(self.asked(), [])


class Refusals(Screen):
    def test_a_refused_save_is_said_and_its_variable_is_no_longer_marked(self):
        self.workspace(found=[login('claude-code', 'claude-code'), variable()],
                       refusals=[{'code': 'not_on_this_computer', 'missing': 'OPENROUTER_API_KEY'}])
        self.assertIn('not saved', self.connect('', ''))
        self.assertEqual([request['accounts'] for request in self.calls('models', 'connect')][-1], [])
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
                                ('claude-code', [], CLAUDE)):
            for silent, status in ({}, 0), ({name: 'timed_out'}, 3):
                with self.subTest(name, status=status):
                    self.workspace(silent=silent, found=[login('claude-code', 'claude-code')])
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
        self.assertEqual(self.calls('models', 'listed'), [{'account': 'own-server'}])
        order = self.calls('models', 'connect')[-1]
        self.assertEqual(order['accounts'], [])
        self.assertEqual([change['steps'] for change in order['changes'] if change['change'] == 'set_order'],
                         [[dict(TINY, service='own-server')]])

    def test_its_key_goes_to_masc_and_lies_in_no_file(self):
        self.workspace(served=[{'model': 'tiny', 'window': None, 'takes_tools': None}])
        self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[KEY])
        self.assertEqual(self.calls('runtime-serving-context'), [
            {'choice': 'openai_compatible', 'endpoint': 'http://127.0.0.1:8080/v1', 'key': KEY}])

    def test_its_model_is_described_once_the_server_is_connected(self):
        self.workspace(served=[{'model': 'embed', 'window': 512, 'takes_tools': False},
                               {'model': 'tiny', 'window': None, 'takes_tools': None}])
        self.connect('5', 'http://127.0.0.1:8080/v1', secrets=[''])
        server, order = self.calls('models', 'connect')
        self.assertEqual(server['accounts'], [
            {'label': '127.0.0.1:8080', 'with': {'address': 'http://127.0.0.1:8080/v1', 'key': None}}])
        tiny = dict(TINY, service='own-server')
        self.assertEqual(order['accounts'], [])
        self.assertEqual([change for change in order['changes'] if change['change'] != 'disconnect_account'], [
            dict(tiny, change='describe_model', max_context=32768, tools_support=True),
            {'change': 'set_order', 'order': 'main', 'steps': [tiny], 'max_context': None}])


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

    def test_enter_keeps_a_client_that_runs_on_a_key(self):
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

    def test_a_step_that_somebody_gave_to_another_account_stays(self):
        # As the Models screen leaves it: the Codex this workspace came with is off, and a second one is on.
        signed_in_client(self.root / 'bin/claude', self.home)
        settings = self.base / '.masc/config/runtime.toml'
        came = settings.read_text()
        start = came.index('[providers.codex]\n')
        table = came[start:came.index('\n\n', start)]
        second = table.replace('providers.codex', 'providers.codex-2').replace('"Codex"', '"Codex 2"')
        settings.write_text(came.replace(
            table, f'{table}\nenabled = false\n\n{second}\naccount-home = "{self.root / "second"}"'))
        self.assertEqual(self.connect(''), [CLAUDE, CODEX])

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
