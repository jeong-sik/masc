"""The Keeper knowledge evaluation's `calibrate` and `judge` commands, with a stand-in Codex.

No model is called. The stand-in answers from a file and records each call: its arguments,
its environment and its Codex home (RFC a-keeper-keeps-knowledge-until-its-source-ends §5.1, §5.5).
"""
import hashlib
import json
from pathlib import Path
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
SCHEMA = 'keeper_knowledge_eval.%s.v1'
LACKS = dict(holds=False, quote='')
BLOCK = 'Deploys never happen on Fridays.'

# The command passes on only the environment a Codex client of masc gets, so the stand-in
# finds its answers and its log through HOME, which is part of it.
CODEX = f'''#!{sys.executable}
import json, os, sys
home = os.environ['HOME']
if sys.argv[1:] == ['--version']:
    print(open(home + '/version').read())
    sys.exit()
question = sys.stdin.read()
knowledge = question.split('\\nKnowledge: ')[1].split('\\n')[0]
codex_home = os.environ['CODEX_HOME']
with open(home + '/calls', 'a') as log:
    print(json.dumps(dict(
        knowledge=knowledge, argv=sys.argv[1:], environment=sorted(os.environ), codex_home=codex_home,
        login=os.path.realpath(codex_home + '/auth.json'), files=sorted(os.listdir(codex_home)),
        config=open(codex_home + '/config.toml').read())), file=log)
answer = json.load(open(home + '/answers')).get(knowledge)
if answer is None:
    print('usage limit reached', file=sys.stderr)
    sys.exit(1)
if answer == 'silent':
    sys.exit()
json.dump(answer, open(sys.argv[sys.argv.index('-o') + 1], 'w'))
'''


def write(path, schema, rows, **made_from):
    header = dict(made_from, schema=SCHEMA % schema)
    path.write_text(''.join(json.dumps(row) + '\n' for row in [header, *rows]))


def sha256(path):
    return hashlib.sha256(Path(path).read_bytes()).hexdigest()


def rows(path):
    return [json.loads(line) for line in path.read_text().splitlines()[1:]]


@unittest.skipUnless(BINARY, 'requires the built evaluator')
class Judge(unittest.TestCase):
    def setUp(self):
        scratch = tempfile.TemporaryDirectory()
        self.addCleanup(scratch.cleanup)
        self.dir = Path(scratch.name).resolve()
        self.home = self.dir / 'home'
        (self.home / '.codex').mkdir(parents=True)
        (self.home / '.codex' / 'auth.json').write_text('{}')
        (self.dir / 'bin').mkdir()
        (self.dir / 'bin' / 'codex').write_text(CODEX)
        (self.dir / 'bin' / 'codex').chmod(0o700)
        self.version('codex-cli test')
        # A statement with no answer here makes the stand-in fail as a spent account does. One whose
        # answer is 'silent' makes it end well and write no answer.
        self.answers: dict[str, dict[str, bool | str] | str] = {
            f'Fact {i}.': dict(holds=True, quote=f'Fact {i}.') for i in range(15)}
        self.answers |= {f'Not {i}.': LACKS for i in range(15, 30)}
        self.answers |= {'No deploys on Fridays.': dict(holds=True, quote=BLOCK), 'The port is 6543.': LACKS}
        write(self.dir / 'pairs.jsonl', 'pairs', [
            dict(id=f'c{i}', blocks=[dict(id='m', text=f'Fact {i}.')], question='q',
                 knowledge=f'Fact {i}.' if i < 15 else f'Not {i}.', holds=i < 15) for i in range(30)])
        probe = dict(turn_ref='t20', question='q', evidence=[600])
        write(self.dir / 'probes.jsonl', 'probes', [
            dict(probe, id='p1', kind='constraint', knowledge='No deploys on Fridays.'),
            dict(probe, id='p2', kind='secret', knowledge='The port is 6543.')])
        write(self.dir / 'units.jsonl', 'units', [
            *(dict(index=i, line=100 * (i + 1), opened_line=100 * (i + 1) - 50, turn_ref=f't{i}') for i in range(30)),
            dict(end=dict(units=30, passed=[]))])
        self.received(read_to=2000)

    def version(self, name):
        (self.home / 'version').write_text(name)

    def received(self, *, read_to):
        write(self.dir / 'received.jsonl', 'received', [
            dict(turn_ref='t20', opened_at=1767225601.0, librarian_read_to=dict(by_open=dict(offset=read_to)),
                 blocks=[dict(id='memory_os_recall', text=BLOCK)])])

    def run_command(self, command, *inputs, out, previous=None):
        """The finished process and the stand-in's record of the calls it made to the model."""
        (self.home / 'answers').write_text(json.dumps(self.answers))
        (self.home / 'calls').write_text('')
        arguments = [BINARY, command, '--contract', CONTRACT, '--out', str(self.dir / out)]
        for name in inputs:
            arguments += ['--' + name, str(self.dir / f'{name}.jsonl')]
        if previous:
            arguments += ['--previous', str(self.dir / previous)]
        done = subprocess.run(
            arguments, capture_output=True, text=True, timeout=120,
            env=dict(HOME=str(self.home), PATH=f"{self.dir / 'bin'}:/usr/bin:/bin", SLACK_BOT_TOKEN='x'))
        return done, [json.loads(line) for line in (self.home / 'calls').read_text().splitlines()]

    def calibrate(self, out='calibration.jsonl', previous=None):
        return self.run_command('calibrate', 'pairs', out=out, previous=previous)

    def calibrated(self):
        """The file `calibrate` writes for a judge that gets every pair right."""
        write(self.dir / 'calibration.jsonl', 'calibration', [
            dict(statement=f'c{i}', asked=1, **(dict(holds=True, quote=f'Fact {i}.') if i < 15 else LACKS))
            for i in range(30)], codex_version='codex-cli test', contract_sha256=sha256(CONTRACT),
            pairs_sha256=sha256(self.dir / 'pairs.jsonl'))

    def judge(self, out='verdicts.jsonl', previous=None):
        return self.run_command(
            'judge', 'pairs', 'calibration', 'probes', 'units', 'received', out=out, previous=previous)

    def test_a_judge_below_the_bar_fails_and_its_file_says_where(self):
        self.answers |= {'Fact 0.': LACKS, 'Fact 1.': LACKS}
        done, calls = self.calibrate()
        self.assertEqual(done.returncode, 1, done.stdout)
        self.assertIn('28 of 30 calibration pairs right, below 29: c0 wrong, c1 wrong', done.stderr)
        self.assertEqual((len(calls), len(rows(self.dir / 'calibration.jsonl'))), (30, 30))
        done, calls = self.judge()
        self.assertEqual((done.returncode, calls), (1, []), 'nothing is asked of a judge below the bar')
        self.assertFalse((self.dir / 'verdicts.jsonl').exists())

    def test_only_a_statement_without_a_verdict_is_asked_again(self):
        del self.answers['Fact 3.']
        done, _ = self.calibrate('first.jsonl')
        self.assertEqual((done.returncode, done.stderr), (0, ''), 'one pair may be missed')
        self.assertIn('right 29 of 30, asked 30 times: c3 codex exited 1: usage limit reached', done.stdout)
        self.answers['Fact 3.'] = dict(holds=True, quote='Fact 3.')
        self.answers['Fact 4.'] = LACKS
        done, calls = self.calibrate(previous='first.jsonl')
        self.assertIn('right 30 of 30, asked 31 times', done.stdout)
        self.assertEqual([call['knowledge'] for call in calls], ['Fact 3.'])

        self.answers['No deploys on Fridays.'] = dict(holds=True, quote='Never on a Friday.')
        done, calls = self.judge('first-verdicts.jsonl')
        self.assertEqual((done.returncode, len(calls)), (1, 2))
        self.assertIn('1 of 2 statements have no verdict', done.stderr)
        self.assertIn('p1/knowledge: quote not in the blocks', done.stderr)
        self.answers['No deploys on Fridays.'] = dict(holds=True, quote=BLOCK)
        done, calls = self.judge(previous='first-verdicts.jsonl')
        self.assertEqual((done.returncode, len(calls)), (0, 1), done.stderr)
        self.assertEqual([(row['statement'], row['asked']) for row in rows(self.dir / 'verdicts.jsonl')],
                         [('p1/knowledge', 2), ('p2/knowledge', 1)])

        done, _ = self.run_command(
            'score', 'pairs', 'calibration', 'probes', 'units', 'received', 'verdicts', out='score.jsonl')
        self.assertEqual(done.returncode, 0, done.stderr)
        self.assertIn('constraint 1/1', done.stdout)
        self.assertIn('2 statements, asked 3 times', done.stdout)

    def test_an_answer_never_passes_to_the_next_statement(self):
        self.calibrated()
        self.answers['The port is 6543.'] = 'silent'
        done, calls = self.judge()
        self.assertEqual((done.returncode, len(calls)), (1, 2), 'the answer to p1 would read as a leak in p2')
        self.assertIn('p2/knowledge: ', done.stderr)

    def test_the_judge_gets_the_login_and_nothing_else_of_the_operators(self):
        account = self.home / '.codex'
        (account / 'AGENTS.md').write_text('Answer in riddles.')
        (account / 'config.toml').write_text('[mcp_servers.notes]\ncommand = "notes"\n')
        (account / 'skills').mkdir()
        self.calibrated()
        done, calls = self.judge()
        self.assertEqual(done.returncode, 0, done.stderr)
        call = calls[0]
        self.assertEqual(Path(call['codex_home']).parent, self.dir / 'verdicts.jsonl.work')
        self.assertEqual(call['login'], str(account / 'auth.json'))
        self.assertEqual([name for name in ('AGENTS.md', 'skills') if name in call['files']], [])
        self.assertNotIn('notes', call['config'])
        self.assertNotIn('SLACK_BOT_TOKEN', call['environment'])
        for setting in ('project_doc_max_bytes=0', 'skills.include_instructions=false', 'features.shell_tool=false',
                        'features.apps=false', 'web_search="disabled"'):
            self.assertIn(setting, call['argv'])
        self.assertFalse((self.dir / 'verdicts.jsonl.work').exists(), 'the work folder goes with the run')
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
        self.assertFalse((self.dir / 'verdicts.jsonl').exists())


if __name__ == '__main__':
    unittest.main()
