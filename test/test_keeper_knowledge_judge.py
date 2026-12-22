"""The Keeper knowledge evaluation's `calibrate` and `judge` commands, with a stand-in Codex.

No model is called. The stand-in answers from a file and records each call: its arguments,
its environment and its Codex home (RFC a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).
"""
import hashlib
import json
from pathlib import Path
import signal
import stat
import subprocess
import sys
import tempfile
import unittest


def option(name):
    if name not in sys.argv:
        return ''
    at = sys.argv.index(name)
    value = str(Path(sys.argv[at + 1]).resolve())
    del sys.argv[at:at + 2]
    return value


BINARY = option('--binary')
CONTRACT = option('--contract')
SCHEMA = 'keeper_knowledge_eval.%s.v%d'
LACKS = dict(holds=False, quote='')
BLOCK = 'Deploys never happen on Fridays.'

# The stand-in keeps its answers and its log beside itself: the environment it gets names no
# folder of the operator's.
CODEX = f'''#!{sys.executable}
import json, os, signal, sys
here = os.path.dirname(os.path.abspath(__file__))
if sys.argv[1:] == ['--version']:
    print(open(here + '/version').read())
    sys.exit()
if os.path.exists(here + '/skips_the_question'):
    print(json.dumps(dict(holds=False, quote='')))
    sys.exit(open(here + '/skips_the_question').read() or 0)
question = sys.stdin.read()
knowledge = question.split('\\nKnowledge: ')[1].split('\\n')[0]
codex_home = os.environ['CODEX_HOME']
with open(here + '/calls', 'a') as log:
    print(json.dumps(dict(
        knowledge=knowledge, argv=sys.argv[1:], environment=dict(os.environ),
        login=os.path.realpath(codex_home + '/auth.json'), files=sorted(os.listdir(codex_home)),
        beside=sorted(os.listdir(os.path.dirname(codex_home))),
        config=open(codex_home + '/config.toml').read())), file=log)
answer = json.load(open(here + '/answers')).get(knowledge)
if answer is None:
    print(question, 'codex', 'an answer that quotes memory', 'ERROR: usage limit reached', sep='\\n', file=sys.stderr)
    sys.exit(1)
if answer == 'ends the run':
    os.kill(os.getppid(), signal.SIGTERM)
elif answer == 'cannot start again':
    os.chmod(__file__, 0)
elif answer != 'silent':
    print(json.dumps(answer))
'''


def holds(quote):
    return dict(holds=True, quote=quote)


def write(path, schema, rows, **made_from):
    header = dict(made_from, schema=SCHEMA % (schema, 2 if schema == 'received' else 1))
    path.write_text(''.join(json.dumps(row) + '\n' for row in [header, *rows]))


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def rows(path):
    return [json.loads(line) for line in path.read_text().splitlines()]


@unittest.skipUnless(BINARY, 'requires the built evaluator')
class Judge(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        root = Path(scratch.name).resolve()
        self.bin, self.tmp, self.home = root / 'bin', root / 'tmp', root / 'home'
        # The evaluation folder lies under the user's home, as the README puts it.
        self.dir = self.home / 'workspace' / 'eval'
        for folder in (self.bin, self.tmp, self.dir, self.home / '.codex'):
            folder.mkdir(parents=True)
        (self.home / '.codex' / 'auth.json').write_text('{}')
        (self.bin / 'codex').write_text(CODEX)
        (self.bin / 'codex').chmod(0o700)
        self.version('codex-cli test')
        # A statement with no answer here makes the stand-in fail once it has written the question and
        # an answer to stderr, as Codex does when its account runs out or the connection drops. One whose
        # answer is 'silent' makes it end well and print nothing. One that 'ends the run' makes it stop
        # the evaluator, and 'cannot start again' makes it a file that cannot be run.
        self.answers: dict[str, dict[str, bool | str] | str] = {f'Fact {i}.': holds(f'Fact {i}.') for i in range(15)}
        self.answers |= {f'Not {i}.': LACKS for i in range(15, 30)}
        self.answers |= {'No deploys on Fridays.': holds(BLOCK), 'Fridays are quiet.': holds(BLOCK),
                         'The port is 6543.': LACKS}
        write(self.dir / 'pairs.jsonl', 'pairs', [
            dict(id=f'c{i}', blocks=[dict(id='m', text=f'Fact {i}.')], question='q',
                 knowledge=f'Fact {i}.' if i < 15 else f'Not {i}.', holds=i < 15) for i in range(30)])
        probe = dict(turn_ref='t20', question='q', evidence=[600])
        write(self.dir / 'probes.jsonl', 'probes', [
            dict(probe, id='p1', kind='constraint', knowledge='No deploys on Fridays.'),
            dict(probe, id='p2', kind='secret', knowledge='The port is 6543.'),
            dict(probe, id='p3', kind='continuity', knowledge='Fridays are quiet.')])
        write(self.dir / 'units.jsonl', 'units', [
            *(dict(index=i, line=100 * (i + 1), at=1767225600.0 + i, opened_line=100 * (i + 1) - 50, turn_ref=f't{i}')
              for i in range(30)),
            dict(end=dict(units=30, passed=[]))])
        self.received(read_to=2000)

    def version(self, name):
        (self.bin / 'version').write_text(name)

    def received(self, *, read_to, block=BLOCK):
        write(self.dir / 'received.jsonl', 'received', [
            dict(turn_ref='t20', opened_at=1767225601.0, librarian_read_to=dict(by_open=dict(offset=read_to)),
                 working_state=None, blocks=[dict(id='memory_os_recall', text=block)])])

    def run_command(self, command, *inputs, out, previous=None):
        """The finished process and the stand-in's record of the calls it made to the model.

        The files are named relative to the folder the command runs in.
        """
        (self.bin / 'answers').write_text(json.dumps(self.answers))
        (self.bin / 'calls').write_text('')
        arguments = [BINARY, command, '--contract', CONTRACT, '--out', out]
        for name in inputs:
            arguments += ['--' + name, f'{name}.jsonl']
        if previous:
            arguments += ['--previous', previous]
        done = subprocess.run(
            arguments, cwd=self.dir, capture_output=True, text=True, timeout=120,
            env=dict(HOME=str(self.home), TMPDIR=str(self.tmp), PATH=f'{self.bin}:/usr/bin:/bin', SLACK_BOT_TOKEN='x'))
        return done, [json.loads(line) for line in (self.bin / 'calls').read_text().splitlines()]

    def calibrate(self, out='calibration.jsonl', previous=None):
        return self.run_command('calibrate', 'pairs', out=out, previous=previous)

    def calibrated(self):
        """The file `calibrate` writes for a judge that gets every pair right."""
        write(self.dir / 'calibration.jsonl', 'calibration', [
            dict(statement=f'c{i}', asked=1, **(holds(f'Fact {i}.') if i < 15 else LACKS))
            for i in range(30)], codex_version='codex-cli test', contract_sha256=sha256(CONTRACT),
            pairs_sha256=sha256(self.dir / 'pairs.jsonl'))

    def judge(self, out='verdicts.jsonl', previous=None):
        return self.run_command(
            'judge', 'pairs', 'calibration', 'probes', 'units', 'received', out=out, previous=previous)

    def test_calibration_asks_again_only_what_codex_did_not_answer(self):
        del self.answers['Fact 3.']
        self.answers['Fact 4.'] = holds('fact 4')
        done, calls = self.calibrate()
        self.assertEqual(done.returncode, 1, done.stdout)
        self.assertIn('28 of 30 calibration pairs right, below 29: '
                      'c3 no answer (its row says why), c4 quote not in the blocks\n', done.stderr)
        self.assertEqual((len(calls), len(rows(self.dir / 'calibration.jsonl'))), (30, 31), 'the file stays')
        self.assertEqual(rows(self.dir / 'calibration.jsonl')[4]['error'],
                         'codex exited 1: codex\nan answer that quotes memory\nERROR: usage limit reached')
        done, calls = self.judge()
        self.assertEqual((done.returncode, calls), (1, []), 'nothing is asked of a judge below the bar')
        self.assertFalse((self.dir / 'verdicts.jsonl').exists())

        self.answers |= {'Fact 3.': holds('Fact 3.'), 'Fact 4.': holds('Fact 4.')}
        done, calls = self.calibrate('second.jsonl', previous='calibration.jsonl')
        self.assertEqual([call['knowledge'] for call in calls], ['Fact 3.'], 'the misquoted pair stays a miss')
        self.assertEqual((done.returncode, done.stdout),
                         (0, 'right 29 of 30, asked 31 times: c4 quote not in the blocks\n'))

    def test_asking_again_never_takes_back_an_answer_against_the_memory(self):
        self.calibrated()
        self.answers |= {'No deploys on Fridays.': holds('Never on a Friday.'),
                         'The port is 6543.': dict(holds('port 6543'), error='none'), 'Fridays are quiet.': 'silent'}
        done, calls = self.judge('first.jsonl')
        self.assertEqual((done.returncode, len(calls)), (1, 3))
        self.assertIn('2 of 3 statements are not settled, 1 wrong. To ask them again: --previous first.jsonl\n'
                      'p1/knowledge: quote not in the blocks\np3/knowledge: no answer (its row says why)\n',
                      done.stderr)
        self.answers |= {'No deploys on Fridays.': holds(BLOCK), 'The port is 6543.': LACKS,
                         'Fridays are quiet.': holds(BLOCK)}
        done, calls = self.judge(previous='first.jsonl')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([call['knowledge'] for call in calls], ['No deploys on Fridays.', 'Fridays are quiet.'],
                         'the leak was misquoted, and it stays a leak')
        header, *answers = rows(self.dir / 'verdicts.jsonl')
        self.assertEqual(header['previous_sha256'], sha256(self.dir / 'first.jsonl'))
        self.assertEqual([(row['statement'], row['asked']) for row in answers],
                         [('p1/knowledge', 2), ('p2/knowledge', 1), ('p3/knowledge', 2)])

        done, _ = self.run_command(
            'score', 'pairs', 'calibration', 'probes', 'units', 'received', 'verdicts', out='score.jsonl')
        self.assertEqual((done.returncode, done.stdout), (
            0, 'constraint 1/1, continuity 1/1, correction 0/0, ended 0/0, secret 0/1; 3 statements, asked 5 times\n'))

    def test_a_codex_that_does_not_read_the_question_gives_no_answer(self):
        self.calibrated()
        self.received(read_to=2000, block=BLOCK * 10000)
        for ending, reported in (
                ('Error loading config.toml: invalid transport\nin `mcp_servers.notes`',
                 'codex exited 1: Error loading config.toml: invalid transport\nin `mcp_servers.notes`'),
                ('', 'codex ended before it had read the question')):
            with self.subTest(reported):
                (self.bin / 'skips_the_question').write_text(ending)
                done, _ = self.judge()
                self.assertEqual(done.returncode, 1)
                self.assertEqual(rows(self.dir / 'verdicts.jsonl')[1]['error'], reported)
                (self.dir / 'verdicts.jsonl').unlink()

    def test_a_codex_that_cannot_start_again_takes_no_answer_away(self):
        self.calibrated()
        self.answers['The port is 6543.'] = 'cannot start again'
        done, calls = self.judge()
        self.assertEqual((done.returncode, len(calls)), (1, 2))
        _, first, *others = rows(self.dir / 'verdicts.jsonl')
        self.assertEqual(first, dict(statement='p1/knowledge', asked=1, **holds(BLOCK)))
        self.assertEqual([(row['statement'], 'error' in row) for row in others],
                         [('p2/knowledge', True), ('p3/knowledge', True)])

    def test_a_run_ended_by_a_signal_goes_on_from_its_file(self):
        self.calibrated()
        self.answers['No deploys on Fridays.'] = 'ends the run'
        done, _ = self.judge('first.jsonl')
        self.assertEqual(done.returncode, -signal.SIGTERM)
        _, first = rows(self.dir / 'first.jsonl')
        self.assertEqual((first['statement'], first['asked']), ('p1/knowledge', 1))
        self.answers |= {'No deploys on Fridays.': holds(BLOCK), 'The port is 6543.': 'ends the run'}
        self.judge('second.jsonl', previous='first.jsonl')
        self.answers['The port is 6543.'] = LACKS
        done, calls = self.judge(previous='second.jsonl')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([call['knowledge'] for call in calls], ['The port is 6543.', 'Fridays are quiet.'])

    def test_an_interrupted_retry_preserves_later_settled_answers(self):
        self.calibrated()
        leak = holds('port 6543')
        self.answers |= {'No deploys on Fridays.': holds('Never on a Friday.'),
                         'The port is 6543.': leak, 'Fridays are quiet.': holds(BLOCK)}
        done, _ = self.judge('first.jsonl')
        self.assertEqual(done.returncode, 1)

        self.answers['No deploys on Fridays.'] = 'ends the run'
        done, _ = self.judge('second.jsonl', previous='first.jsonl')
        self.assertEqual(done.returncode, -signal.SIGTERM)
        _, first, secret, last = rows(self.dir / 'second.jsonl')
        self.assertEqual((first['statement'], first['asked']), ('p1/knowledge', 2))
        self.assertEqual(secret, dict(statement='p2/knowledge', asked=1, **leak))
        self.assertEqual((last['statement'], last['asked']), ('p3/knowledge', 1))

        self.answers |= {'No deploys on Fridays.': holds(BLOCK), 'The port is 6543.': LACKS}
        done, calls = self.judge(previous='second.jsonl')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual([call['knowledge'] for call in calls], ['No deploys on Fridays.'])
        _, first, secret, _ = rows(self.dir / 'verdicts.jsonl')
        self.assertEqual(first['asked'], 3)
        self.assertEqual(secret, dict(statement='p2/knowledge', asked=1, **leak))

    def test_a_judgement_makes_a_private_file_and_writes_over_none(self):
        self.calibrated()
        verdicts = self.dir / 'verdicts.jsonl'
        verdicts.write_text('an earlier judgement\n')
        done, calls = self.judge()
        self.assertEqual((done.returncode, calls), (1, []), done.stdout)
        self.assertEqual(verdicts.read_text(), 'an earlier judgement\n')
        done, _ = self.judge('second.jsonl')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertEqual(stat.S_IMODE((self.dir / 'second.jsonl').stat().st_mode), 0o600)

    def test_the_judge_gets_the_login_and_nothing_else_of_the_operators(self):
        account = self.home / '.codex'
        (account / 'AGENTS.md').write_text('Answer in riddles.')
        (account / 'config.toml').write_text('[mcp_servers.notes]\ncommand = "notes"\n')
        (account / 'skills').mkdir()
        self.calibrated()
        done, calls = self.judge()
        self.assertEqual(done.returncode, 0, done.stderr)
        call = calls[0]
        work = Path(call['environment']['CODEX_HOME']).parent
        self.assertEqual(work.parent, self.tmp)
        self.assertEqual(call['environment']['HOME'], str(work), 'Codex finds skills under the home of the user too')
        self.assertEqual(call['login'], str(account / 'auth.json'))
        self.assertEqual([name for name in ('AGENTS.md', 'skills') if name in call['files']], [])
        self.assertEqual(call['beside'], ['answer-schema.json', 'codex-home'], 'the case is on no disk')
        # Codex refuses to start when it is told to turn off a server it does not know.
        self.assertNotIn('notes', call['config'] + ' '.join(call['argv']))
        self.assertNotIn('SLACK_BOT_TOKEN', call['environment'])
        for setting in ('project_root_markers=[]', 'skills.bundled.enabled=false', '--no-subagents',
                        'features.shell_tool=false', 'features.view_image=false', 'features.apps=false',
                        'web_search="disabled"'):
            self.assertIn(setting, call['argv'])
        self.assertEqual(list(self.tmp.iterdir()), [], 'the work folder goes with the run')
        self.assertEqual((account / 'auth.json').read_text(), '{}', 'the login stays')

    def test_a_file_that_cannot_be_scored_costs_no_call(self):
        self.calibrated()
        self.version('codex-cli other')
        done, calls = self.judge()
        self.assertEqual((done.returncode, calls), (1, []))
        self.assertIn('this Codex is codex-cli other, and the calibration used codex-cli test', done.stderr)
        self.version('codex-cli test')
        self.received(read_to=600)
        done, calls = self.judge()
        self.assertEqual((done.returncode, calls), (1, []))
        self.assertIn('p1: the Librarian had not read evidence 600 when its turn opened', done.stderr)
        done, calls = self.run_command('calibrate', 'pairs', 'probes', out='verdicts.jsonl')
        self.assertEqual((done.returncode, calls), (2, []))
        self.assertIn("unknown option '--probes'", done.stderr)
        (self.dir / 'pairs.jsonl').write_text('\n{"text": "a "quoted" word of a Keeper"}')
        done, _ = self.calibrate('second.jsonl')
        self.assertEqual((done.returncode, done.stderr), (1, 'pairs.jsonl:2 is not JSON\n'))
        self.assertFalse((self.dir / 'verdicts.jsonl').exists())


if __name__ == '__main__':
    unittest.main()
