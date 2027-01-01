#!/usr/bin/env python3
"""The screens of `masc setup`: a workspace, its models, a sandbox, the Patchbay.

Python 3.8 stdlib only: a release carries this file inside the binary. It asks
and shows; what it reads and changes goes through commands of that binary.
"""
import argparse
import contextlib
from dataclasses import dataclass
from functools import partial
import getpass
import json
import os
from pathlib import Path
import select
import shutil
import sys
import subprocess
import tempfile
import termios
import time
import tty
from urllib.parse import urlsplit
import uuid


class SetupError(Exception):
    pass


class Refused(SetupError):
    """One choice could not be carried out, and the screen asks again.

    `refusals` is why, as `masc models` names it; there are none when the screen itself refuses.
    """
    def __init__(self, message, refusals=()):
        super().__init__(message)
        self.refusals = refusals

    def absent(self):
        """The variables and logins that were not where they were looked for."""
        return {row['missing'] for row in self.refusals if 'missing' in row}

    def connected(self):
        """The account that gets in the same way already, or None."""
        if len(self.refusals) != 1:
            return None
        row = self.refusals[0]
        if row.get('code') == 'already_connected' and nonblank(row.get('account')):
            return row['account']
        return None


class ModelLeftOut(Refused):
    """Leave this one out. Other choices can still be saved together."""


def color_enabled():
    # https://no-color.org: any non-empty NO_COLOR turns color off. Color is
    # only for a person at a terminal; logs and pipes get the same plain text.
    return sys.stderr.isatty() and os.environ.get('TERM') != 'dumb' and not os.environ.get('NO_COLOR')


# A small, fixed palette: state is told apart by more than one hue (bold,
# dim, a leading mark) so it still reads on a monochrome or low-contrast theme.
STYLES = {'title': '1', 'hint': '2', 'current': '1;36', 'ok': '32', 'fail': '1;31',
          'warn': '1;33', 'info': '36'}


def paint(value, style):
    if not style or not color_enabled():
        return value
    return '\x1b[{}m{}\x1b[0m'.format(STYLES[style], value)


# How much of a program's output is read at once.
PIPE_READ = 65536


def run_masc(argv, request='', waiting=None, on_line=None):
    """Run a command of `masc`. Its exit code, its lines, and the last thing it said of an error.

    The request goes in on a private pipe, since it can hold a key. `on_line`
    gets each line as soon as it is there. `waiting` says what is waited for,
    and a terminal shows it with a clock: without one a slow provider looks
    exactly like setup that hangs.
    """
    # NO_COLOR removes color, not the clock: the line is shown on any terminal
    # that can redraw it, and paint() alone decides on color.
    clock = waiting is not None and sys.stderr.isatty() and os.environ.get('TERM') != 'dumb'
    started, lines, rest, chunk = time.monotonic(), [], b'', None

    def erase():
        if clock:
            print('\r\x1b[2K', end='', file=sys.stderr, flush=True)

    with tempfile.TemporaryFile() as errors, subprocess.Popen(
            argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=errors) as process:
        try:
            # A command that stops before it reads says why on its own.
            with contextlib.suppress(BrokenPipeError), process.stdin:
                process.stdin.write(request.encode())
            output = process.stdout.fileno()
            while chunk != b'':
                if not select.select([output], [], [], 1)[0]:
                    if clock:
                        print('\r\x1b[2K' + paint('… ' + terminal_text(waiting()), 'info')
                              + paint('  {}s · Ctrl-C stops'.format(int(time.monotonic() - started)), 'hint'),
                              end='', file=sys.stderr, flush=True)
                    continue
                chunk = os.read(output, PIPE_READ)
                *whole, rest = (rest + (chunk or b'\n')).split(b'\n')
                for line in filter(None, whole):
                    erase()
                    lines.append(line.decode())
                    if on_line is not None:
                        on_line(lines[-1])
        except BaseException:
            process.kill()
            raise
        finally:
            erase()
        process.wait()
        errors.seek(0)
        said = errors.read().decode('utf-8', 'replace').split('\n')
    return process.returncode, lines, next((line for line in reversed(said) if line.strip()), '')


def positive_integer(value):
    return type(value) is int and value > 0


def terminal_text(value):
    # API/catalog labels are untrusted terminal input, not ANSI instructions.
    return ''.join(c if c.isprintable() else ' ' for c in str(value))


def ask_text(label):
    print('? ' + label + ': ', end='', file=sys.stderr, flush=True)
    answer = sys.stdin.readline()
    if not answer or answer.strip() == 'q':
        raise SetupError('setup cancelled; existing connections were preserved')
    return answer.strip()


def pick(title, labels, multiple=False, marked=(), actions=()):
    """TTY arrows/Space picker with type-to-filter; numbered input for accessible/scripted terminals.

    A multiple pick starts with the `marked` rows marked, and returns the marked
    rows. With none marked it returns the row under the cursor, because a caller
    that cannot act on "nothing" would otherwise get no answer. The rows of
    `actions` take no mark: choosing one returns it beside the marked rows.
    """
    if not labels:
        raise SetupError('there are no options to select')
    selected = set(marked)
    current = 0
    interactive = sys.stdin.isatty() and sys.stderr.isatty() and os.environ.get('TERM') != 'dumb'
    if not interactive:
        print('\n' + paint(terminal_text(title), 'title'), file=sys.stderr)
        for index, label in enumerate(labels):
            mark = '' if not multiple else '    ' if index in actions else '[x] ' if index in selected else '[ ] '
            print('  {}) {}{}'.format(index + 1, mark, terminal_text(label)), file=sys.stderr)
        while True:
            prompt = ('Number; Enter selects {}'.format(current + 1) if not multiple
                      else 'Numbers separated by commas; Enter takes ' + ('what is marked' if selected else 'option 1')
                      + '; q cancels')
            answer = ask_text(prompt)
            if not answer:
                return sorted(selected) or [current]
            parts = answer.split(',')
            if all(part.strip().isascii() and part.strip().isdigit() for part in parts):
                indexes = list(dict.fromkeys(int(part.strip()) - 1 for part in parts))
                if all(0 <= index < len(labels) for index in indexes) and (multiple or len(indexes) == 1):
                    return indexes
            print('Choose displayed numbers' + (' separated by commas.' if multiple else '.'), file=sys.stderr)
    fd = sys.stdin.fileno()
    original = termios.tcgetattr(fd)
    drawn = 0
    # The filter changes what is displayed, never the index space: selected
    # and current keep real indexes into labels, so a choice made under a
    # filter still names the same row after the filter is cleared.
    query = bytearray()
    try:
        tty.setcbreak(fd)
        while True:
            width, height = shutil.get_terminal_size()
            text_query = bytes(query).decode('utf-8', 'ignore')
            needle = text_query.strip().casefold()
            visible = [index for index, label in enumerate(labels)
                       if not needle or needle in terminal_text(label).casefold()]
            if visible and current not in visible:
                current = visible[0]
            position = visible.index(current) if current in visible else 0
            count = max(1, height - 6)
            start = min(max(0, position - count + 1), max(0, len(visible) - count))
            if drawn:
                print('\x1b[{}A'.format(drawn), end='', file=sys.stderr)
            hint = ('↑/↓ move · Space marks · Enter goes on · type to filter · Esc clears · Ctrl-C cancels' if multiple
                    else '↑/↓ move · Enter select · type to filter · Esc clears · Ctrl-C cancels')
            # Styles wrap whole rows, after truncation, so an escape sequence
            # is never cut and the row text stays one searchable run.
            lines = [(terminal_text(title), 'title'), (hint, 'hint'),
                     ('Filter: ' + text_query, None if text_query else 'hint')]
            for slot in range(start, min(len(visible), start + count)):
                index = visible[slot]
                marker = '   ' if index in actions else '[x]' if index in selected else '[ ]'
                style = 'current' if index == current else 'ok' if index in selected else None
                lines.append((('› ' if index == current else '  ') + (marker + ' ' if multiple else '') +
                              terminal_text(labels[index]), style))
            if not visible:
                footer = ('no matches', 'warn')
            elif multiple:
                footer = ('{} marked · {}/{} shown'.format(len(selected), len(visible), len(labels)), 'hint')
            else:
                footer = ('{}/{} shown'.format(len(visible), len(labels)), 'hint')
            lines.append(footer)
            # A narrower frame has fewer lines than the one before it. Pad
            # with cleared empties so exactly the previous frame's line count
            # is rewritten, or the rows that vanished stay on screen as ghost
            # rows (old markers, old footer and all).
            emitted = lines + [('', None)] * max(0, drawn - len(lines))
            for line, style in emitted:
                print('\r\x1b[2K' + paint(line[:max(1, width - 1)], style), file=sys.stderr)
            sys.stderr.flush()
            drawn = len(emitted)
            key = os.read(fd, 1)
            if not key:
                raise SetupError('terminal closed; existing connections were preserved')
            move = 0
            cancel = False
            if key == b'\x1b':
                # Escape sequences arrive separately on some terminals. Bound
                # only key decoding, never model execution or Keeper behavior.
                if select.select([fd], [], [], 0.1)[0]:
                    prefix = os.read(fd, 1)
                    if prefix == b'[' and select.select([fd], [], [], 0.1)[0]:
                        direction = os.read(fd, 1)
                        move = -1 if direction == b'A' else 1 if direction == b'B' else 0
                        key = b''
                    elif prefix:
                        # A byte arriving right after Esc is a keystroke of
                        # its own, not half of a sequence: clear the filter
                        # and process it instead of eating it.
                        del query[:]
                        key = prefix
                    else:
                        key = b''
                elif query:
                    del query[:]
                    key = b''
                else:
                    cancel = True
            # Every printable byte types into the query, q/j/k included: a
            # filter is ordinary text, and a model id can start with any
            # letter (qwen, kimi, janus). Movement is arrows only and cancel
            # is Ctrl-C/Ctrl-D, or Esc when nothing is typed.
            if cancel or key in (b'\x03', b'\x04'):
                raise SetupError('setup cancelled; existing connections were preserved')
            elif move:
                if len(visible) > 1:
                    current = visible[(position + move) % len(visible)]
            elif multiple and key == b' ':
                if current in visible and current not in actions:
                    selected.symmetric_difference_update([current])
            elif key in (b'\r', b'\n'):
                # An empty filter must not hand back a row the operator cannot
                # see; Enter waits for a match instead.
                if not visible:
                    continue
                if not multiple:
                    return [current]
                if current in actions:
                    return sorted(selected) + [current]
                return sorted(selected) or [current]
            elif key == b'\x7f':
                if query:
                    query.pop()
            elif len(key) == 1 and key >= b' ':
                # Space toggles in multiple mode, so a filter cannot contain a
                # space there; single mode types it. Bytes at 0x80 and above
                # are UTF-8 continuation bytes on their way into the query.
                query.extend(key)
    except KeyboardInterrupt:
        # cbreak keeps ISIG on, so a real terminal delivers Ctrl-C as SIGINT
        # and it lands here, never as the \x03 byte the key loop handles.
        # Cancel through the same path that byte would have taken.
        raise SetupError('setup cancelled; existing connections were preserved')
    finally:
        termios.tcsetattr(fd, termios.TCSADRAIN, original)


class SetupSessionFinished(Exception):
    """The selected group session finished; the old-group parent must exit."""


def docker_account_actions(binary):
    result = subprocess.run([str(binary), 'docker-account-access'],
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        catalog = json.loads(result.stdout)
        if (result.returncode or catalog.get('schema') != 'masc.docker_account_actions.v1'
                or not isinstance(catalog.get('actions'), list)):
            raise ValueError('invalid actions')
        return [dict(row, account_action=True) for row in catalog['actions']]
    except (TypeError, ValueError):
        raise SetupError('MASC could not inspect this account’s Docker access')


def docker_account_action(binary, base_path, port, action):
    # Native handoff redirects the child journey to the terminal; stdout remains
    # its own typed outcome, never mixed with the child's interactive output.
    result = subprocess.run([str(binary), 'docker-account-access', '--execute', action,
                             '--base-path', str(base_path), '--port', str(port)],
                            stdout=subprocess.PIPE, text=True)
    try:
        receipt = json.loads(result.stdout)
        if (receipt.get('schema') != 'masc.docker_account_action_result.v1'
                or receipt.get('readiness') != 'not_checked'):
            raise ValueError('invalid result')
        state = receipt['status']
        if state not in ('failed', 'recheck_required', 'session_finished', 'reauthentication_required'):
            raise ValueError('unknown result')
        if state == 'session_finished' and result.returncode == 0:
            raise SetupSessionFinished()
        if state == 'failed' or state == 'reauthentication_required' or result.returncode:
            reason = receipt.get('reason')
            print(terminal_text(reason) if isinstance(reason, str) and reason.strip()
                  else 'Docker account setup did not complete. Saved model choices are kept; retry when ready.', file=sys.stderr)
        else:
            print('Account access updated. Choose Continue saved setup to enter the new group session.', file=sys.stderr)
    except (KeyError, TypeError, ValueError):
        raise SetupError('Docker account setup did not return a valid result; recheck account access')
    return True


# The wire spells tool readiness with exactly these two words, for PDF tools
# and presentation tools alike.
# Naming them once is what keeps the call sites from each carrying their own
# copy of the literal, where a renamed or added word would change what the
# installer does without anything here failing.
TOOLS_AVAILABLE = 'tools_available'
TOOLS_UNAVAILABLE = 'unavailable'


# slots=True is absent on purpose: this script targets Python 3.8 (see the
# module docstring) and slots arrived in 3.10.
@dataclass(frozen=True)
class PdfToolCheck:
    """One command MASC probed, and what it found."""
    command: str
    status: str


@dataclass(frozen=True)
class PdfToolsReadiness:
    """MASC's answer about PDF inspection, already read. Callers ask
    [available] instead of re-reading the wire word themselves."""
    available: bool
    checks: tuple


def decode_pdf_tools_readiness(value):
    if (not isinstance(value, dict) or value.get('schema') != 'masc.pdf_tools_readiness.v1'
            or value.get('status') not in (TOOLS_AVAILABLE, TOOLS_UNAVAILABLE)
            or value.get('pdf_inspection') != 'not_run'
            or value.get('scope') != 'current_process_environment'):
        raise SetupError('MASC returned unreadable PDF tool readiness')
    checks = value.get('checks')
    if (not isinstance(checks, list) or len(checks) != 2
            or any(not isinstance(row, dict) or row.get('status') not in ('missing', 'started', 'failed')
                   or row.get('command') not in ('pdftotext', 'pdftoppm') for row in checks)
            or {row.get('command') for row in checks} != {'pdftotext', 'pdftoppm'}):
        raise SetupError('MASC did not check both PDF inspection tools')
    started = all(row['status'] == 'started' for row in checks)
    if started != (value['status'] == TOOLS_AVAILABLE):
        raise SetupError('MASC returned inconsistent PDF tool readiness')
    return PdfToolsReadiness(
        available=started,
        checks=tuple(PdfToolCheck(command=row['command'], status=row['status']) for row in checks))


@dataclass(frozen=True)
class PresentationToolsReadiness:
    available: bool
    checks: tuple
    pdf: PdfToolsReadiness


def decode_presentation_tools_readiness(value, base_path=None):
    if (not isinstance(value, dict) or value.get('schema') != 'masc.presentation_tools_readiness.v1'
            or value.get('status') not in ('tools_available', 'unavailable')
            or value.get('presentation_inspection') != 'not_run'
            or value.get('scope') != 'workspace_host_runtime'
            or not isinstance(value.get('base_path'), str) or not value['base_path']):
        raise SetupError('MASC returned unreadable presentation tool readiness')
    if base_path is not None and Path(value['base_path']).resolve() != Path(base_path).resolve():
        raise SetupError('MASC checked presentation tools for another workspace')
    checks = value.get('checks')
    if (not isinstance(checks, list) or len(checks) != 2
            or any(not isinstance(row, dict) or row.get('status') not in ('missing', 'started', 'failed')
                   or not isinstance(row.get('command'), str) for row in checks)
            or {row.get('component') for row in checks} != {'python_pptx', 'libreoffice'}):
        raise SetupError('MASC did not check both presentation dependencies')
    pdf = decode_pdf_tools_readiness(value.get('pdf_tools'))
    available = all(row['status'] == 'started' for row in checks) and pdf.available
    if available != (value['status'] == 'tools_available'):
        raise SetupError('MASC returned inconsistent presentation readiness')
    return PresentationToolsReadiness(available=available, checks=tuple(checks), pdf=pdf)


def show_presentation_readiness(readiness):
    print('Presentation tools are available on this workspace host; document inspection has not run.'
          if readiness.available else
          'Presentation tools are not ready on this workspace host. Install the missing dependencies and refresh detection.',
          file=sys.stderr)
    for row in readiness.pdf.checks:
        print(terminal_text(row.command) + ': ' + terminal_text(row.status), file=sys.stderr)
    for row in readiness.checks:
        print(terminal_text(row['component']) + ': ' + terminal_text(row['status'])
              + ' (' + terminal_text(row['command']) + ')', file=sys.stderr)
        detail = row.get('detail') or row.get('output')
        if detail:
            print(terminal_text(detail), file=sys.stderr)


def prerequisite_catalog(binary, dependency, workspace_args=()):
    result = subprocess.run([str(binary), 'prerequisite-actions', dependency] + list(workspace_args),
                            stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        catalog = json.loads(result.stdout)
        if (result.returncode or not isinstance(catalog, dict)
                or catalog.get('schema') != 'masc.prerequisite_actions.v1'
                or not isinstance(catalog.get('actions'), list)):
            raise ValueError('invalid actions')
    except (TypeError, ValueError):
        raise SetupError('MASC could not inspect installation actions for this computer')
    return catalog


def prerequisite_menu(binary, dependency, base_path=None, port=8945):
    if dependency == 'presentation-tools' and base_path is None:
        raise SetupError('Presentation setup requires the selected workspace')
    workspace_args = ['--base-path', str(base_path)] if dependency == 'presentation-tools' else []
    while True:
        catalog = prerequisite_catalog(binary, dependency, workspace_args)
        actions = catalog['actions']
        if dependency == 'pdf-tools':
            pdf = decode_pdf_tools_readiness(catalog.get('dependency_readiness'))
            if pdf.available:
                print('PDF inspection tools are available. Original PDF inspection runs when a document is read.', file=sys.stderr)
            else:
                print('PDF inspection is unavailable. Install the tools below, then refresh detection.', file=sys.stderr)
            for row in pdf.checks:
                print(terminal_text(row.command) + ': ' + terminal_text(row.status), file=sys.stderr)
            if pdf.available:
                return True
            if not actions:
                print('No automatic installation action is available on this host. Install Poppler through your operating system, then refresh detection.', file=sys.stderr)
        if dependency == 'presentation-tools':
            presentation = decode_presentation_tools_readiness(catalog.get('dependency_readiness'), base_path)
            show_presentation_readiness(presentation)
            if presentation.available:
                return True
            if not actions:
                print('No automatic presentation installation action is available on this host.', file=sys.stderr)
        if dependency == 'docker' and base_path is not None:
            account_actions = docker_account_actions(binary)
            for row in account_actions:
                print(terminal_text(row['detail']), file=sys.stderr)
            actions = account_actions + actions
        labels = [row['label'] + (' · administrator permission' if row['requires_admin'] else '') for row in actions]
        choice = pick('Install or start the selected prerequisite', labels + ['Refresh detection', 'Back to setup choices'])[0]
        if choice == len(actions) + 1:
            return False
        if choice == len(actions):
            if dependency in ('pdf-tools', 'presentation-tools'):
                continue
            return True
        selected = actions[choice]
        print(terminal_text(selected['detail']), file=sys.stderr)
        print('Source: ' + terminal_text(selected['source_url']), file=sys.stderr)
        if selected.get('account_action'):
            return docker_account_action(binary, base_path, port, selected['id'])
        execute_prerequisite(binary, dependency, selected['id'], workspace_args, base_path)
        return True


def execute_prerequisite(binary, dependency, action_id, workspace_args=(), base_path=None):
    """Run one native prerequisite action and report its receipt on screen.

    Returns the receipt status, with a non-zero exit read as `failed` whatever
    the receipt said, because that is how the screen already reports it.
    """
    # The selected native action owns commands and privilege boundaries. Child
    # password prompts and vendor output keep the terminal, not a hidden pipe.
    result = subprocess.run([str(binary), 'prerequisite-actions', dependency, '--execute', action_id] + list(workspace_args),
                            stdout=subprocess.PIPE, text=True)
    try:
        receipt = json.loads(result.stdout)
        if not isinstance(receipt, dict) or receipt.get('schema') != 'masc.prerequisite_action_result.v1':
            raise ValueError('invalid result')
        state = receipt['status']
        readiness = receipt.get('readiness')
        if dependency == 'pdf-tools' and readiness in (TOOLS_AVAILABLE, TOOLS_UNAVAILABLE):
            pdf = decode_pdf_tools_readiness(receipt.get('dependency_readiness'))
            if (readiness == TOOLS_AVAILABLE) != pdf.available:
                raise ValueError('inconsistent PDF recheck')
            if state == 'commands_completed' and not pdf.available:
                raise ValueError('PDF tools were not available after installation')
        elif dependency == 'presentation-tools':
            presentation = decode_presentation_tools_readiness(receipt.get('dependency_readiness'), base_path)
            if readiness not in (TOOLS_AVAILABLE, TOOLS_UNAVAILABLE) or (readiness == TOOLS_AVAILABLE) != presentation.available:
                raise ValueError('inconsistent presentation recheck')
            if state == 'commands_completed' and not presentation.available:
                raise ValueError('presentation installation was not ready')
        elif readiness != 'not_checked':
            raise ValueError('invalid readiness')
        if dependency == 'pdf-tools' and state == 'commands_completed' and readiness != TOOLS_AVAILABLE:
            raise ValueError('PDF installation was not rechecked')
    except (KeyError, TypeError, ValueError):
        raise SetupError('Installation action did not return a readable result; recheck the prerequisite')
    if dependency == 'presentation-tools':
        show_presentation_readiness(presentation)
    if state == 'failed' or result.returncode:
        reason = receipt.get('reason')
        if isinstance(reason, str) and reason.strip():
            print(terminal_text(reason), file=sys.stderr)
        else:
            print('The selected step did not finish. Check its terminal output and retry when ready.', file=sys.stderr)
        return 'failed'
    elif dependency == 'presentation-tools' and state == 'commands_completed':
        print('Both presentation dependencies started successfully. This does not assert a document inspection.', file=sys.stderr)
    elif dependency == 'presentation-tools' and state == 'commands_completed_recheck_required':
        print('The selected presentation component is ready. Install the remaining component shown above, then refresh detection.', file=sys.stderr)
    elif dependency == 'pdf-tools' and state == 'commands_completed':
        print('PDF tools installed and both commands started successfully. Original PDF inspection runs when a document is read.', file=sys.stderr)
    elif state == 'external_step_pending':
        print('Complete the vendor installation window, then choose Refresh detection.', file=sys.stderr)
    elif state == 'commands_completed_recheck_required':
        print('The installation step finished. Checking the service and account access next.', file=sys.stderr)
    else:
        raise SetupError('MASC returned an unknown installation state')
    return state


# Step 2. `masc models` finds the accounts of this computer, saves the ones that
# are chosen and asks them; the screens here only choose.
MODEL_STEP = '2 · Connect your models'

# The order that Keepers of a new workspace call.
FIRST_ORDER = 'main'

SOMETHING_ELSE, LATER = 'Connect something else…', 'Later, on the Models screen'

BILLING = {'SUBSCRIPTION': 'subscription', 'API_KEY': 'pay per use', 'LOCAL': 'your own hardware'}
WAY_IN = {'LOGIN': 'sign in here', 'TERMINAL': 'sign in here', 'KEY': 'paste an API key',
          'ADDRESS': 'type its address', 'OPEN': 'start it first'}
# What MASC does itself with the models that Keepers call.
JOBS = {
    'librarian_exact': 'note what a Keeper is doing',
    'librarian_memory': 'pick what a Keeper remembers',
    'workspace_memory_curator': 'tidy the memory every Keeper reads',
    'workspace_memory_reader': 'pick the shared memories that answer a Keeper',
    'verifier_exact': 'check that finished work is done',
    'hitl_auto_judge': 'decide whether a tool may be used',
    'board_attention_exact': 'pick which Keeper should see a new post',
    'candle_appraiser': 'set the reward for finished work',
}

# What mends an account that gave no answer, and which of them each way in takes.
SIGN_IN, NEW_KEY, INSTALL = 'sign in', 'new key', 'install'
MENDS = {'LOGIN': (INSTALL, SIGN_IN), 'TERMINAL': (INSTALL, SIGN_IN), 'KEY': (NEW_KEY,), 'ADDRESS': (), 'OPEN': ()}

NO_TOOLS = 'it answered without using the tool it was given, and a Keeper works with tools'
# The codes of `masc models check` that a person can do something about, or that
# read better here than in the words of the binary. Any other keeps those words.
NO_ANSWER = {
    'client_not_started': ('not installed, or it does not start', INSTALL),
    'client_not_authenticated': ('not signed in', SIGN_IN),
    'missing_credential': ('its key was not found', NEW_KEY),
    'invalid_credential': ('its key cannot be read', NEW_KEY),
    'key_refused': ('the key was refused', NEW_KEY),
    'provider_unreachable': ('it could not be reached', None),
    'timed_out': ('no answer in time', None),
    'tool_not_called': (NO_TOOLS, None),
    'tool_result_not_consumed': (NO_TOOLS, None),
}

# The names `masc runtime-account-login` takes the two clients by that keep
# several logins on one computer.
ACCOUNT_LOGIN_CLIENTS = {'claude-code': 'claude', 'codex': 'codex'}


@dataclass(frozen=True)
class Choice:
    """An account for Keepers to call, and the model it is called for."""
    service: str
    model: str
    effort: object = None
    # How `masc models connect` gets in. None when the workspace has the account.
    way: object = None
    account: object = None
    # The change that describes a model the catalog does not know.
    described: object = None

    def step(self):
        step = {'service': self.service, 'model': self.model}
        return dict(step, effort=self.effort) if self.effort else step

    def is_called_by(self, step):
        # A step that names its accounts calls no other. A service that Keepers
        # call already is not called for a second model, unless the person
        # picked that model by its name.
        return (step['service'] == self.service
                and ('accounts' not in step or self.account in step['accounts'])
                and (self.described is None or step['model'] == self.model))


@dataclass(frozen=True)
class Row:
    """What is on this computer, as one line of the screen. `take` gives its Choice."""
    cells: tuple
    marked: bool
    take: object


def columns(rows):
    """The rows as lines whose cells line up."""
    rows = [[terminal_text(cell) for cell in row] for row in rows]
    widths = [max(map(len, column)) for column in zip(*rows)]
    return ['   '.join(cell.ljust(width) for cell, width in zip(row, widths)).rstrip() for row in rows]


def with_tools(models):
    """The models a Keeper can work with. One that does not say is asked once it is loaded."""
    if not isinstance(models, list):
        raise SetupError('Could not read the list of models.')
    seen = set()
    for row in models:
        if (not isinstance(row, dict) or not nonblank(row.get('model')) or row['model'] in seen
                or 'window' not in row or 'takes_tools' not in row
                or (row['window'] is not None and not positive_integer(row['window']))
                or (row['takes_tools'] is not None and type(row['takes_tools']) is not bool)):
            raise SetupError('Could not identify each model and its capabilities.')
        seen.add(row['model'])
    return [model for model in models if model['takes_tools'] is not False]


def model_name(step):
    return ' '.join(filter(None, (step['model'], step.get('effort'))))


def ask_key(label):
    """A key, typed or pasted where it is not shown. It leaves here only on a pipe to `masc`."""
    if not sys.stdin.isatty():
        raise SetupError('A key is typed at a terminal, where it is not shown. Run masc setup in one.')
    try:
        return getpass.getpass('? ' + label + ': ', stream=sys.stderr).strip()
    except EOFError:
        raise SetupError('terminal closed; existing connections were preserved')


def host_and_port(address):
    """What a server is called by its address. One with a name or password in it goes no further."""
    try:
        parts = urlsplit(address)
        fits = parts.scheme in ('http', 'https') and parts.hostname and '@' not in parts.netloc
    except ValueError:
        fits = False
    if not fits:
        raise Refused('An address starts with http:// or https:// and holds no user name or password. '
                      'The key of a server is asked for by itself.')
    return parts.netloc


def client_program(binary, client):
    """Where the runtime finds an official client, and the arguments it signs in with."""
    code, lines, said = run_masc([str(binary), 'runtime-client-path', '--client', client])
    try:
        receipt = json.loads(''.join(lines))
        if code or receipt['schema'] != 'masc.runtime_client_path.v1':
            raise ValueError('invalid receipt')
        return receipt['path'], receipt['login_args']
    except (KeyError, TypeError, ValueError):
        raise SetupError('MASC could not look for ' + client + ': ' + said)


def serving_context(binary, kind, address, model, key=None):
    """How much text a model on a server of the person's own takes in one
    request, and whether it takes tools. None is what the server does not say."""
    connection = dict(choice=kind, endpoint=address)
    if key:
        connection['key'] = key
    code, lines, said = run_masc([str(binary), 'runtime-serving-context', '--model', model, '--load'],
                                 request=json.dumps(connection), waiting=lambda: 'Loading ' + model)
    if code:
        raise ModelLeftOut(model + ' could not be loaded. ' + said)
    try:
        observed = json.loads(''.join(lines), object_pairs_hook=model_object)
        context, tools = observed['context'], observed['tools']
        sources = {
            'openai_compatible': ('serving_endpoint',),
            'ollama': ('running_model', 'configured_model'),
        }[observed['protocol']]
        source = observed['context_source']
        listed = observed.get('listed_window')
        if (observed['model'] != model or 'error' in observed
                or (tools is not None and type(tools) is not bool)
                or (listed is not None and (not positive_integer(listed)
                                            or observed['protocol'] != 'openai_compatible'))
                or (context is None and source not in ('not_reported', 'props_unavailable'))
                or (context is not None and (not positive_integer(context) or source not in sources))):
            raise ValueError('unconfirmed model capabilities')
        reasons = observed.keys() & {'props_problem', 'props_http_status'}
        if source == 'props_unavailable':
            if listed is None or len(reasons) != 1:
                raise ValueError('missing listing or reason')
            if 'props_http_status' in reasons:
                status = observed['props_http_status']
                if type(status) is not int or not 300 <= status <= 599:
                    raise ValueError('invalid HTTP status')
                reason = f'returned HTTP {status}'
            else:
                reason = {'no_response': 'did not respond', 'unexpected_page': 'did not return properties'}[
                    observed['props_problem']]
            print(paint('! ', 'warn') + f'Optional /props {reason}. Using the listed window.', file=sys.stderr)
        elif reasons:
            raise ValueError('unexpected properties failure')
        return context if context is not None else listed, tools
    except (KeyError, TypeError, ValueError):
        raise SetupError('MASC could not confirm the selected model and its capabilities.')


def model_request_id():
    """One UUIDv7 per request, including on Python 3.8–3.13 used by the installer."""
    try:
        if hasattr(uuid, 'uuid7'):
            return str(uuid.uuid7())
        # RFC 9562 §5.7. Unix milliseconds, then random bits except for version and variant.
        raw = bytearray((time.time_ns() // 1_000_000).to_bytes(6, 'big') + os.urandom(10))
        raw[6] = 0x70 | (raw[6] & 0x0f)
        raw[8] = 0x80 | (raw[8] & 0x3f)
        return str(uuid.UUID(bytes=bytes(raw)))
    except (OSError, OverflowError, ValueError) as cause:
        raise SetupError('Could not create a model request ID. Nothing was sent.') from cause


def model_object(pairs):
    fields = dict(pairs)
    if len(fields) != len(pairs):
        raise ValueError('duplicate field in model reply')
    return fields


def nonblank(value):
    return isinstance(value, str) and bool(value.strip())


def confirmed_answer(answer, account, check_id, revision):
    """The CLI validates the provider result. Match its full verdict to this run of setup."""
    if answer.get('check_id') != check_id or answer.get('source_revision') != revision:
        return False
    common = {'check_id', 'source_revision', 'step', 'answered', 'account', 'usable'}
    if not common <= answer.keys() or type(answer['usable']) is not bool or type(answer['answered']) is not bool:
        return False
    shape = answer.keys() - common
    if answer['account'] is None:
        return (shape == {'refusals'} and not answer['answered'] and not answer['usable']
                and isinstance(answer['refusals'], list) and bool(answer['refusals'])
                and all(isinstance(row, dict) and nonblank(row.get('code')) for row in answer['refusals']))
    if answer['account'] != account:
        return False
    if answer['answered']:
        seconds = answer.get('seconds')
        return (shape == {'model', 'seconds'} and answer['usable']
                and (answer['model'] is None or nonblank(answer['model']))
                and type(seconds) in (int, float) and 0 <= seconds <= sys.float_info.max)
    return (shape == {'code', 'message', 'detail'} and nonblank(answer['code']) and nonblank(answer['message'])
            and (answer['detail'] is None or isinstance(answer['detail'], str))
            and answer['usable'] == (answer['code'] in ('rate_limited', 'quota_exhausted')))


class ModelStep:
    """The models of a workspace while step 2 connects them: what `masc models
    found` said last, and what each account has answered since."""

    def __init__(self, binary, base_path, port):
        self.binary = binary
        self.arguments = ['--base-path', str(base_path), '--port', str(port)]
        self.answers = {}
        # A described model may come after an older one on the same account.
        self.described_calls = set()
        # The variables and logins a save did not find where it looked.
        self.absent = set()
        # The services picked from the list, whose programs may need a sign-in.
        self.by_hand = set()

    def models(self, command, request=None, waiting=None, on_answer=None):
        answers = []

        def read(line):
            answer = json.loads(line, object_pairs_hook=model_object)
            if not isinstance(answer, dict):
                raise ValueError('missing model reply')
            answers.append(answer)
            # The last line of a command that stopped says why, and answers nothing.
            if on_answer is not None and 'error' not in answers[-1]:
                on_answer(answers[-1])

        try:
            code, _, said = run_masc([str(self.binary), 'models', command] + self.arguments,
                                     request=json.dumps(request) if request is not None else '',
                                     waiting=waiting, on_line=read)
        except ValueError:
            raise SetupError('masc models ' + command + ' did not answer with JSON')
        if code:
            answer = answers[-1] if answers else {}
            refusals = answer.get('refusals', [])
            if (not isinstance(refusals, list)
                    or not all(isinstance(row, dict) and nonblank(row.get('code')) for row in refusals)):
                raise SetupError('Could not read the reason masc models ' + command + ' stopped.')
            if command == 'connect' and (code != 1 or len(answers) != 1 or not nonblank(answer.get('error'))
                                         or 'revision' in answer or 'accounts' in answer or answer.get('ok') is True
                                         or (refusals and answer.get('code') != 'model_settings_refused')):
                raise SetupError('The connection may have been saved. Check the account list before trying again.')
            raise Refused(answer.get('error') or said or 'masc models ' + command + ' stopped',
                          refusals=refusals)
        return answers

    # --- What is here

    def look(self):
        reports = self.models('found', waiting=lambda: 'Looking for logins, keys and model servers')
        if len(reports) != 1 or not nonblank(reports[0].get('revision')):
            raise SetupError('Could not identify the model settings in this workspace.')
        found = reports[0]
        try:
            services = {row['service']: row for row in found['services']}
            accounts = {row['name']: row for row in found['accounts']}
            if (not isinstance(found['accounts'], list) or len(accounts) != len(found['accounts'])
                    or not all(map(nonblank, accounts))
                    or any(not nonblank(row.get('service')) or not nonblank(row.get('label'))
                           or type(row.get('enabled')) is not bool for row in accounts.values())):
                raise ValueError('ambiguous account')
        except (KeyError, TypeError, ValueError):
            raise SetupError('Could not identify the accounts in the model settings.')
        if getattr(self, 'found', {}).get('revision') != found['revision']:
            self.answers = {}
            self.described_calls.clear()
        self.found, self.services, self.accounts = found, services, accounts

    def looked(self):
        """Look, again as long as that fails and the reader asks for it. False when they leave it for later."""
        while True:
            try:
                self.look()
                return True
            except Refused as refused:
                print(paint('✗ ' + terminal_text(refused), 'fail'), file=sys.stderr)
            if pick('MASC could not look at the models of this workspace.', ['Look again', LATER])[0] == 1:
                return False

    def is_new(self):
        """Whether Keepers call nobody yet."""
        return self.found['default'] is None

    def default_calls(self):
        """The model and the one enabled account for each resolved step."""
        default = self.found.get('default')
        if default is None:
            return
        if not isinstance(default, dict) or not isinstance(default.get('calls'), list):
            raise SetupError('The default order does not identify its model calls.')
        for step in default['calls']:
            selected = step.get('accounts') if isinstance(step, dict) else None
            if (not isinstance(selected, list) or len(selected) != 1 or not nonblank(selected[0])
                    or self.accounts.get(selected[0], {}).get('enabled') is not True
                    or not nonblank(step.get('model')) or self.accounts[selected[0]]['service'] != step.get('service')):
                raise SetupError('The list of model calls does not identify one enabled account for each step.')
            yield selected[0], step

    def first_calls(self):
        """The first step that calls each account, in the order Keepers call them."""
        calls = {}
        for account, step in self.default_calls():
            calls.setdefault(account, step)
        return calls

    def checks(self):
        """Ask once per account, plus each model described in this save."""
        calls, seen = {}, set()
        for account, step in self.default_calls():
            key = account, step['model']
            if account not in seen or key in self.described_calls:
                calls.setdefault(key, step)
            seen.add(account)
        if not self.described_calls.issubset(calls):
            raise SetupError('Could not find each saved model on its account. Check the order on the Models screen.')
        return calls

    def names(self, accounts):
        return [self.accounts[account]['label'] for account in accounts]

    def account_of(self, service):
        """An account the workspace has of a service, one that is switched on before one that is not. Or None."""
        accounts = [row for row in self.found['accounts'] if row['service'] == service]
        return max(accounts, key=lambda row: row['enabled'])['name'] if accounts else None

    def rows(self):
        """What this computer has that Keepers do not call yet."""
        rows, is_new = [], self.is_new()
        called = set() if is_new else {(step['service'], step['model']) for step in self.found['default']['steps']}
        for row in self.found['found']:
            if row['source'] == 'LOCAL_SERVER':
                rows += [Row((row['label'], model['model'], 'on this computer'), False,
                             partial(self.local_model, row, model['model'], interactive=True))
                         for model in with_tools(row['models'])
                         if (row['service'], model['model']) not in called]
            elif row['account'] is None or is_new:
                rows.append(self.account_row(row))
        return rows

    def account_row(self, row):
        service, account = self.services[row['service']], row['account']
        price = BILLING[service['billing']]
        if row['source'] == 'ENVIRONMENT':
            way, known_by = {'variable': row['variable']}, row['variable']
        else:
            way = {'kept_login': row['keptLogin']} if row['keptLogin'] else {'own_login': True}
            if row['login']:
                known_by = 'signed in as ' + row['login']
            else:
                # It runs on a key, and the price of the service is that of a login.
                known_by, price = 'runs on ' + row['variable'] if row['variable'] else 'signed in', ''
        # Two accounts of one login or key share its limit, so a second one is not marked.
        shares = row['sameKeyAs'] or self.names(row['sameLoginAs'])
        if shares:
            known_by += ', like ' + ', '.join(shares)
        off = account is not None and not self.accounts[account]['enabled']
        if off:
            known_by += ', switched off'
        marked = not off and not shares and not self.absent & {row['variable'], row['keptLogin']}
        choice = self.suggested(service, None if account else way, account)
        return Row((row['label'], known_by, price), marked, lambda: choice)

    def suggested(self, service, way, account=None):
        return Choice(service['service'], service['suggested']['model'], service['suggested']['effort'],
                      way=way, account=account)

    # --- What a choice needs before it is saved

    def local_model(self, row, model, interactive=False):
        context, tools = serving_context(self.binary, row['service'], row['address'], model)
        return self.described(row['service'], model, context, tools,
                              way=None if row['account'] else {}, account=row['account'], interactive=interactive)

    def described(self, service, model, context, tools, way, account, interactive):
        if tools is False:
            raise ModelLeftOut(model + ' cannot use tools, and a Keeper works with tools.')
        if context is None:
            raise ModelLeftOut('The server does not say how much text ' + model + ' takes in one request. '
                          'Describe it on the Models screen.')
        if tools is None:
            if interactive and sys.stdin.isatty():
                tools = pick('The server did not say whether ' + model + ' supports tool calls.',
                             ['Leave this model out', 'I know this model supports tool calls'])[0] == 1
            if tools is not True:
                raise ModelLeftOut('Tool support is unknown for ' + model + '. '
                                   'Run masc setup in a terminal to declare support if you know it can call tools.')
        return Choice(service, model, way=way, account=account, described={
            'change': 'describe_model', 'service': service, 'model': model,
            'max_context': context, 'tools_support': tools})

    def selected_server(self, name, address):
        """Use the entered endpoint, allowing only the API suffix added by MASC."""
        account = self.accounts.get(name)
        base = address.rstrip('/')
        endpoints = [base] if base.endswith('/v1') else [base, base + '/v1']
        if (not account or not nonblank(account.get('address'))
                or account['address'].rstrip('/') not in endpoints):
            raise SetupError('The saved server does not match that address. Check the account list before continuing.')
        return account

    def listed(self, name, label):
        revision, listing_id = self.found['revision'], model_request_id()
        replies = self.models('listed', {
            'account': name, 'listing_id': listing_id, 'expected_revision': revision},
            waiting=lambda: 'Asking ' + label)
        if len(replies) == 1:
            answer = replies[0]
            if (answer.keys() == {'ok', 'account', 'listing_id', 'source_revision', 'models'}
                    and answer['ok'] is True and answer['account'] == name
                    and answer['listing_id'] == listing_id and answer['source_revision'] == revision):
                return answer['models']
        raise SetupError('Could not confirm the model list for this account. Read the settings again.')

    def own_server(self):
        address = ask_text('Address of the server, such as http://192.168.0.10:8000/v1')
        label = host_and_port(address)
        key = ask_key('Its key (not shown; Enter when it needs none)') or None
        try:
            [made] = self.connect([{'label': label, 'with': {'address': address, 'key': key}}], [])['accounts']
            name, models = made['account'], made['models']
        except Refused as refused:
            # Connected before, maybe by a visit that stopped at its models. This one goes on from there.
            name = refused.connected()
            if name is None:
                raise
            account = self.selected_server(name, address)
            models = self.listed(name, label)
        else:
            account = self.selected_server(name, address)
        models = with_tools(models)
        if not models:
            raise ModelLeftOut(account['label'] + ' is connected but lists no model that can use tools.')
        row = models[0] if len(models) == 1 else models[pick(
            'Which model of ' + account['label'] + ' do Keepers call?', [row['model'] for row in models])[0]]
        context, tools = row['window'], row['takes_tools']
        # A listing can advertise tools even when the active template cannot
        # take them. Read the serving endpoint for this model in either case.
        window, observed = serving_context(self.binary, 'openai_compatible', account['address'], row['model'], key)
        if window is not None:
            context = window
        if observed is not None:
            tools = observed
        return self.described(account['service'], row['model'], context, tools,
                              way=None, account=account['name'], interactive=True)

    def pasted_key(self, service):
        print('Its keys are made at ' + terminal_text(service['page']), file=sys.stderr)
        key = ask_key('API key of ' + service['label'] + ' (not shown)')
        if not key:
            raise Refused('No key was given for ' + service['label'] + '.')
        return {'key': key}

    def install(self, service):
        action = next(row for row in prerequisite_catalog(self.binary, service['client'])['actions']
                      if row['effect']['kind'] == 'official_cli_install')
        print(terminal_text(action['detail']), file=sys.stderr)
        if execute_prerequisite(self.binary, service['client'], action['id']) == 'failed':
            raise Refused(service['label'] + ' was not installed. Its own instructions are at ' + service['page'])

    def sign_in(self, account):
        """Run the sign-in of the account's own program in this terminal. Whether it finished."""
        label, home = self.accounts[account]['label'], self.accounts[account]['home']
        client = self.services[self.accounts[account]['service']]['client']
        path, arguments = client_program(self.binary, client)
        if path is None:
            raise Refused(label + ' is not installed.')
        command = [path] + arguments
        if home:
            # A login kept in its own folder: masc starts the program with the
            # environment that folder needs.
            command = [str(self.binary), 'runtime-account-login', '--client', ACCOUNT_LOGIN_CLIENTS[client],
                       '--cli-path', path, '--account-home', home]
        print('\nSigning in to ' + terminal_text(label) + '. Its own program asks; MASC does not see your password.',
              file=sys.stderr)
        finished = subprocess.run(command, stdout=sys.stderr).returncode == 0
        if not finished:
            print(paint('! ', 'warn') + 'The sign-in to ' + terminal_text(label) + ' did not finish.', file=sys.stderr)
        return finished

    # --- The screens

    def choose(self):
        """Let the reader choose, and save what they chose. False when they leave it for later."""
        self.by_hand.clear()
        mends, rows = self.mends(), self.rows()
        if not mends and not rows:
            choice = self.pick_service('Nothing here is signed in or has a key yet. What should Keepers call?', LATER)
            if choice is not None:
                self.save([choice])
            return choice is not None
        first, last = len(mends), len(mends) + len(rows)
        labels = [label for label, _ in mends] + columns([row.cells for row in rows]) + [SOMETHING_ELSE, LATER]
        marked = [first + index for index, row in enumerate(rows) if row.marked and self.is_new()]
        title, from_list = self.title(marked), []
        while True:
            picked = pick(title, labels, multiple=True, marked=marked, actions=[*range(first), last, last + 1])
            if last + 1 in picked:
                return False
            marked = [index for index in picked if first <= index < last]
            if last not in picked:
                break
            try:
                choice = self.pick_service('What should Keepers call?', 'Back')
            except ModelLeftOut as omitted:
                if not marked:
                    raise
                print(paint('! ', 'warn') + terminal_text(omitted), file=sys.stderr)
                break
            if choice is not None:
                from_list.append(choice)
                break
        for _, mend in (mends[index] for index in picked if index < first):
            mend()
        choices = []
        for index in marked:
            try:
                choices.append(rows[index - first].take())
            except Refused as refused:
                if not choices and not from_list and index == marked[-1]:
                    raise
                print(paint('! ', 'warn') + terminal_text(refused), file=sys.stderr)
        self.save(choices + from_list)
        return True

    def not_here(self, service):
        """Why an official client cannot answer with a login of this computer."""
        if service['installed'] is False:
            return service['label'] + ' is not installed here'
        return 'MASC found no login of ' + service['label'] + ' here'

    def title(self, marked):
        if self.answers:
            return 'No model has answered yet.'
        if self.is_new():
            return 'Found on this computer. ' + ('Enter connects what is marked.' if marked
                                                 else 'What should Keepers call?')
        return 'Keepers call ' + (', then '.join(self.names(self.first_calls())) or 'nobody') + '.'

    def mends(self):
        """The rows that come before anything new: what would make a connected account answer."""
        if self.is_new():
            return []
        if not self.answers:
            return [('Go on with these', lambda: None)] if self.first_calls() else []
        wording = {SIGN_IN: ('Sign in to {}', self.sign_in), INSTALL: ('Install {}', self.install_for),
                   NEW_KEY: ('Paste another key for {}', self.replace_key)}
        rows = []
        for account, step in self.first_calls().items():
            key = account, step['model']
            if key not in self.answers:
                continue
            _, mend = self.no_answer(key)
            if mend is not None:
                label, act = wording[mend]
                rows.append((label.format(self.accounts[account]['label']), partial(act, account)))
        return rows + [('Ask again', lambda: None)]

    def install_for(self, account):
        self.install(self.services[self.accounts[account]['service']])

    def replace_key(self, account):
        row = self.accounts[account]
        way = self.pasted_key(self.services[row['service']])
        self.connect([{'service': row['service'], 'label': row['label'], 'with': way}],
                     [{'change': 'disconnect_account', 'account': account, 'with_steps': []}])

    def pick_service(self, title, last):
        """What one service of the list needs, given. None for the `last` row."""
        answering = {row['service'] for row in self.found['found'] if row['source'] == 'LOCAL_SERVER'}
        services = [row for row in self.found['services'] if row['service'] not in answering]
        labels = columns([(row['label'], BILLING[row['billing']],
                           ('install it and ' if row['installed'] is False else '') + WAY_IN[row['by']])
                          for row in services])
        index = pick(title, labels + [last])[0]
        if index == len(services):
            return None
        service = services[index]
        if service['by'] == 'ADDRESS':
            return self.own_server()
        if service['by'] == 'KEY':
            return self.suggested(service, self.pasted_key(service))
        if service['by'] == 'OPEN':
            raise Refused(service['label'] + ' does not answer on this computer. Start it, then come back here.')
        if not service['installed']:
            self.install(service)
        self.by_hand.add(service['service'])
        account = self.account_of(service['service'])
        return self.suggested(service, None if account else {'own_login': True}, account)

    def at_hand(self, name):
        """A service by its name, with what this computer already has of it. It asks nothing."""
        service = self.services.get(name)
        if service is None:
            raise Refused('MASC has no service called ' + name + '. It has '
                          + ', '.join(filter(None, self.services)) + '.')
        if service['by'] == 'OPEN':
            models = [(row, model['model']) for row in self.found['found'] if row['service'] == name
                      for model in with_tools(row['models'])]
            if not models:
                raise Refused(service['label'] + ' does not answer on this computer, or has no model that uses tools.')
            if len(models) > 1:
                raise Refused(service['label'] + ' has several models. Choose one with masc setup in a terminal.')
            return self.local_model(*models[0])
        account = self.account_of(name)
        if service['by'] == 'KEY':
            return self.suggested(service, None if account else {'variable': service['variable']}, account)
        if account is None:
            # Nobody gave the service a login yet, so it takes the one of this computer.
            logins = [row for row in self.found['found'] if row['service'] == name]
            if logins:
                return self.account_row(logins[0]).take()
            if service['installed'] is False or service['signedIn'] is False:
                raise Refused(self.not_here(service)
                              + '. Sign in to it first, or choose it with masc setup in a terminal.')
        return self.suggested(service, None if account else {'own_login': True}, account)

    # --- Saving and asking

    def save(self, choices):
        """Put the choices behind what Keepers call, in one save."""
        default = self.found['default']
        name = default['order'] if default else FIRST_ORDER
        before = default['steps'] if default else []
        steps = list(before)
        for choice in choices:
            if not any(map(choice.is_called_by, steps)):
                steps.append(choice.step())
        changes = [choice.described for choice in choices if choice.described]
        # Somebody who picks an account that was switched off wants it called.
        changes += [{'change': 'set_account', 'account': choice.account, 'enabled': True}
                    for choice in choices if choice.account and not self.accounts[choice.account]['enabled']]
        if steps != before:
            changes.append({'change': 'set_order', 'order': name, 'steps': steps,
                            'max_context': default['contextLimit'] if default else None})
        if default is None:
            changes.append({'change': 'set_default', 'order': name})
        accounts, local = [], {}
        for choice in choices:
            if choice.way is None:
                continue
            # Several models of a newly found server share one connection.
            if choice.described is not None:
                if choice.service in local:
                    continue
                local[choice.service] = len(accounts)
            accounts.append({'service': choice.service, 'with': choice.way})
        if accounts or changes:
            made = self.connect(accounts, changes)['accounts']
            for choice in choices:
                if choice.described is not None:
                    account = choice.account if choice.way is None else made[local[choice.service]]['account']
                    self.described_calls.add((account, choice.model))

    def connect(self, accounts, changes):
        revision = self.found['revision']
        connection_id = model_request_id()
        try:
            replies = self.models('connect', waiting=lambda: 'Connecting', request={
                'expected_revision': revision, 'connection_id': connection_id,
                'accounts': accounts, 'changes': changes})
        except Refused as refused:
            if changes and refused.refusals and not refused.absent():
                # The settings are in the way, and this screen shows a part of them.
                raise Refused(str(refused) + '. The Models screen can change that.', refusals=refused.refusals)
            raise
        try:
            [answer] = replies
            made = answer['accounts']
            if (answer.get('ok') is not True or answer.get('connection_id') != connection_id
                    or answer.get('expected_revision') != revision or not nonblank(answer.get('revision'))
                    or 'error' in answer or 'refusals' in answer or 'code' in answer or 'account' in answer
                    or not isinstance(made, list) or len(made) != len(accounts)
                    or not all(isinstance(row, dict) and nonblank(row.get('account')) for row in made)
                    or len({row['account'] for row in made}) != len(made)
                    or (made and answer['revision'] == revision)
                    or any(not isinstance(answer[key], list) or not all(map(nonblank, answer[key]))
                           for key in ('keys_left', 'warnings'))):
                raise ValueError('unconfirmed connection')
            keys = ['The key of ' + label + ' is still on this computer. If nothing else uses it, revoke it where it was made.'
                    for label in answer['keys_left']]
            warnings = keys + answer['warnings']
        except (KeyError, TypeError, ValueError):
            # The command hands on what the running server says, and that can be another version.
            raise SetupError('MASC answered in a form setup does not know, so the accounts may be connected already. '
                             'If MASC was updated while its server was running, restart the server, then run masc setup again')
        for warning in warnings:
            print(paint('! ', 'warn') + terminal_text(warning), file=sys.stderr)
        self.look()
        if self.found['revision'] != answer['revision']:
            raise SetupError('Model settings changed after the save. Check the account list before continuing.')
        for wanted, receipt in zip(accounts, made):
            now = self.accounts.get(receipt['account'])
            if (not now or ('service' in wanted and now['service'] != wanted['service'])
                    or ('service' not in wanted and (now['label'] != wanted.get('label')
                                                     or not isinstance(receipt.get('models'), list)))):
                raise SetupError('The saved account did not match this connection. Check the account list.')
        return answer

    def ask(self):
        """Check the first call of each account and any other models just described."""
        self.answers = {}
        calls = self.checks()
        self.question(calls)
        # Picking a program from the list promised its sign-in.
        retry = {key: step for key, step in calls.items()
                 if self.accounts[key[0]]['service'] in self.by_hand
                 and self.no_answer(key)[1] == SIGN_IN and self.sign_in(key[0])}
        self.question(retry)

    def answered(self):
        """Ask, and say whom Keepers call now. Whether one of them can work."""
        self.ask()
        called = list(self.first_calls())
        usable = {account for (account, _), answer in self.answers.items() if answer['usable']}
        silent = [account for account in called if account not in usable]
        works = len(silent) < len(called)
        if works:
            print('Keepers call: ' + terminal_text(', then '.join(self.names(called))), file=sys.stderr)
            if silent:
                print(terminal_text(' and '.join(self.names(silent))) + (' is' if len(silent) == 1 else ' are')
                      + ' still in that order, without an answer yet.', file=sys.stderr)
            undone = [JOBS.get(job['name'], 'do ' + job['name']) for job in self.found['jobs']
                      if job['followsDefault'] and job['lacks'] == 'ABLE_ACCOUNT']
            if undone:
                print(terminal_text(' and '.join(self.names(self.first_calls())) + ' cannot ' + ', or '.join(undone)
                                    + '.'), file=sys.stderr)
            print('Change this any time on the Models screen.', file=sys.stderr)
        return works

    def question(self, calls):
        if not calls:
            return
        keys = list(calls)
        waiting = list(keys)
        named = {key: self.accounts[key[0]]['label'] for key in keys}
        called = {key: model_name(step) for key, step in calls.items()}
        wide, wide_model = max(map(len, named.values())), max(map(len, called.values()))

        revision, check_id = self.found['revision'], model_request_id()
        received = {}

        def heard(answer):
            index = answer.get('step')
            if type(index) is not int or not 0 <= index < len(keys):
                return
            key = keys[index]
            if key in waiting and confirmed_answer(answer, key[0], check_id, revision):
                waiting.remove(key)
                received[key] = answer

        print('\nAsking each one a short question…', file=sys.stderr)
        try:
            replies = self.models('check', request={
                'steps': list(calls.values()),
                'check_id': check_id, 'expected_revision': revision,
            }, on_answer=heard, waiting=lambda: 'Waiting for ' + ', '.join(
                named[key] + ' ' + called[key] for key in waiting))
            if waiting or len(replies) != len(keys):
                raise SetupError('Could not confirm every reply for this model check. Check the settings before retrying.')
        except SetupError:
            self.answers = {}
            raise
        # A later duplicate or a failed command can invalidate the whole batch.
        self.answers.update(received)
        for key in keys:
            self.say(named[key].ljust(wide), key, called[key].ljust(wide_model))

    def say(self, name, key, model):
        answer = self.answers[key]
        if answer['answered']:
            mark, style, said = '✓', 'ok', '{:.1f}s'.format(answer['seconds'])
        elif answer['usable']:
            mark, style, said = '!', 'warn', 'connected. Its limit is used up for now'
        else:
            mark, style, said = '✗', 'fail', self.no_answer(key)[0]
        print(' ' + paint(mark, style) + ' ' + terminal_text(name + '   ' + model + '   ' + said), file=sys.stderr)

    def no_answer(self, key):
        """Why this model on this account gave no answer, and what mends it."""
        account, model = key
        answer, service = self.answers[key], self.services.get(self.accounts[account]['service'])
        if answer['answered']:
            return '', None
        if 'refusals' in answer:
            return 'it could not be asked (' + ', '.join(row['code'] for row in answer['refusals']) + ')', None
        # A server of the person's own is not in the list; it was let in with its address.
        ways = MENDS[service['by'] if service else 'ADDRESS']
        if answer['code'] == 'provider_auth_refused':
            return NO_ANSWER['client_not_authenticated'] if SIGN_IN in ways else (
                'this account may not call ' + model, None)
        if answer['code'] == 'model_not_found':
            return 'this account has no ' + model, None
        why, mend = NO_ANSWER.get(answer['code'], (answer['message'], None))
        return why, mend if mend in ways else None


def connect_models(binary, base_path, port, ask_first=False):
    """Step 2, on one screen: connect what is chosen and ask each account.

    True once one of them answered, False when the reader leaves it for later.
    `ask_first` asks the accounts of a workspace whose model did not answer
    before anything is chosen, so that the screen opens with what mends them.
    """
    print('\n' + MODEL_STEP, file=sys.stderr)
    step = ModelStep(binary, base_path, port)
    if not step.looked():
        return False
    chosen = ask_first and not step.is_new()
    while True:
        try:
            if not chosen and not step.choose():
                return False
            chosen = False
            if step.answered():
                return True
        except Refused as refused:
            chosen = False
            step.absent |= refused.absent()
            print(paint('✗ ' + terminal_text(refused), 'fail'), file=sys.stderr)
            if not step.looked():
                return False


def connect_service(binary, base_path, port, name):
    """Connect one service without a screen, and ask it. The exit status of `masc setup --connect`."""
    step = ModelStep(binary, base_path, port)
    step.look()
    step.save([step.at_hand(name)])
    # Set for an installation that reaches no model.
    if os.environ.get('MASC_INSTALL_NO_PING') == '1' or step.answered():
        return 0
    return SETUP_MODEL_FAILED


def workspace_check(binary, base_path):
    base = Path(base_path).expanduser().resolve()
    while True:
        result = subprocess.run([str(binary), 'setup-preflight', '--base-path', str(base)],
                                stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
        try:
            receipt = json.loads(result.stdout)
        except ValueError:
            raise SetupError('workspace preflight did not return a readable result; existing data was preserved')
        if (result.returncode == 0 and receipt.get('status') == 'ready'
                and receipt.get('read_only') is True and receipt.get('scope') == 'keeper_goal_state_schema'):
            return dict(base_path=str(base), status='ready')
        if receipt.get('status') != 'needs_attention' or not isinstance(receipt.get('issues'), list):
            raise SetupError('workspace preflight failed; existing data was preserved')
        print('This workspace contains state that this version cannot open. This preflight check made no changes.', file=sys.stderr)
        for issue in receipt['issues']:
            print('  ' + terminal_text(issue['path']) + ': ' + terminal_text(issue['detail']), file=sys.stderr)
        if not sys.stdin.isatty():
            raise SetupError('choose a new unused workspace with --base-path, or keep the previous version for this workspace')
        suggestion = base.parent / (base.name + '-new')
        suffix = 2
        while suggestion.exists():
            suggestion = base.parent / (base.name + '-new-' + str(suffix))
            suffix += 1
        actions = ['Use new workspace: ' + str(suggestion),
                   'Choose another directory', 'Return without changing existing data']
        action = pick('Choose a workspace', actions)[0]
        if action == 2:
            raise SetupError('installation cancelled; existing workspace data was preserved')
        candidate = suggestion if action == 0 else Path(ask_text('New unused workspace directory')).expanduser().resolve()
        if candidate.exists():
            print('Choose an unused directory. Existing directories will not be cleared.', file=sys.stderr)
            continue
        base = candidate


# The document decides whether a Keeper's persisted conversation opens
# directly, whether a workspace with a model and no Keeper history goes
# straight to the Patchbay once its saved model passes a check, and whether
# the workspace is one the journey prepares at all; the journey never
# re-derives that from check condition strings.
ONBOARDING_OPENINGS = ('open_existing_history', 'verify_then_patchbay', 'needs_journey', 'refused_by_boot')


def onboarding_status(binary, base_path=None):
    argv = [str(binary), 'doctor', '--json']
    if base_path is not None:
        argv += ['--base-path', str(base_path)]
    response = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        state = json.loads(response.stdout)
    except ValueError:
        raise SetupError('MASC could not inspect this workspace. Run masc doctor for recovery details.')
    if (response.returncode != 0 or not isinstance(state, dict)
            or state.get('schema') != 'masc.onboarding_status.v1'
            or state.get('scope') != 'configuration_observation'
            or state.get('opening') not in ONBOARDING_OPENINGS
            or not isinstance(state.get('checks'), list)):
        raise SetupError('MASC returned an unsupported setup observation; reinstall the complete release.')
    return state


def open_workspace(binary, base_path, port):
    sibling = Path(binary).resolve().parent / 'masc-tui'
    tui = str(sibling) if os.access(str(sibling), os.X_OK) else shutil.which('masc-tui')
    if not tui:
        raise SetupError('The terminal UI is missing. Reinstall the complete MASC release, then run masc again.')
    return subprocess.run([tui, '--base-path', str(base_path), '--port', str(port)]).returncode


def workspace_port(binary, base_path, requested=None, save=False):
    argv = [str(binary), 'workspace-connection', '--base-path', str(base_path)]
    if requested is not None:
        argv += ['--port', str(requested)]
    if save:
        argv += ['--save']
    response = subprocess.run(argv, stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        observed = json.loads(response.stdout)
        if (response.returncode or observed.get('schema') != 'masc.workspace_connection.v1'
                or observed.get('readiness') != 'not_checked'
                or not positive_integer(observed.get('port')) or observed['port'] > 65535):
            raise ValueError('invalid connection')
        return observed['port']
    except (KeyError, TypeError, ValueError):
        # A refusal says which file and what is wrong with it.
        refusal = terminal_text(response.stderr.strip()) if response.returncode else ''
        raise SetupError(refusal or 'The workspace HTTP port could not be resolved or saved. '
                                    'Check connection.toml or supply --port.')


class ServerUnread(ValueError):
    """`masc setup-server` said why it could not read the owner of a workspace."""


# The text each status carries besides its name. The journey reads these
# fields and no others, so a document without one of them is not read at all.
SERVER_OBSERVATION_TEXT = {
    'same_workspace': ('installed_version',),
}

# The statuses that name the process the kernel shows as the holder of the
# workspace, by its pid.
SERVER_OBSERVATION_PID = ('same_workspace', 'same_workspace_on_another_port', 'owner_unannounced')
# The statuses that name the port a server announces.
SERVER_OBSERVATION_PORT = ('same_workspace_on_another_port',)
# The statuses that say whether that port answered, and with which version.
SERVER_OBSERVATION_ANSWER = ('same_workspace',)


def setup_server_observation(binary, base_path, port):
    """One read of `masc setup-server`. ValueError when the answer is not its document."""
    response = subprocess.run([str(binary), 'setup-server', '--base-path', str(base_path), '--port', str(port)],
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    observed = json.loads(response.stdout)
    if not isinstance(observed, dict):
        raise ValueError('invalid server observation')
    if (response.returncode and observed.get('schema') == 'masc.setup_server_unread.v1'
            and isinstance(observed.get('error'), str)):
        raise ServerUnread(observed['error'])
    if response.returncode or observed.get('schema') != 'masc.setup_server.v1' or observed.get('read_only') is not True:
        raise ValueError('invalid server observation')
    status = observed.get('status')
    if not isinstance(status, str):
        raise ValueError('invalid server observation')
    if not all(isinstance(observed.get(name), str) for name in SERVER_OBSERVATION_TEXT.get(status, ())):
        raise ValueError('invalid server observation')
    if status in SERVER_OBSERVATION_PID and not positive_integer(observed.get('server_pid')):
        raise ValueError('invalid server observation')
    if status in SERVER_OBSERVATION_PORT:
        announced = observed.get('server_port')
        if not positive_integer(announced) or announced > 65535:
            raise ValueError('invalid server observation')
    if status in SERVER_OBSERVATION_ANSWER:
        if (type(observed.get('server_answers')) is not bool
                or not isinstance(observed.get('server_version', ''), str)):
            raise ValueError('invalid server observation')
    return observed


def answered_version(observed):
    """The version the announced port answered, or None when it gave none."""
    return observed.get('server_version') if observed['server_answers'] else None


def owner_unannounced_line(observed):
    """What an `owner_unannounced` observation says of the process, and what to do."""
    pid = str(observed['server_pid'])
    return ('pid ' + pid + ' holds this workspace but announces no port that setup saw. It may be '
            'starting: wait and run setup again. It may be shutting down: run setup again once it has '
            'exited. It may announce another port, which the lock of another process hid from this '
            'read: run setup again with the --port it was started with. It may listen on an address '
            'that 127.0.0.1 does not reach, which its log says when it starts: setup cannot use it '
            'until it is started with --host 127.0.0.1 or --host 0.0.0.0. Or a MASC that announces no '
            'port started it: stop it with kill ' + pid + ' and run masc start.')


def refused_by_boot(state):
    """Say why no boot runs a server in this workspace, and stop.

    The config holds an account mode the boot does not know. Nothing is asked,
    initialized or started: the doctor's line is the sentence the boot stops
    with, and it names the file to correct.
    """
    base = state.get('base_path')
    if not isinstance(base, str):
        raise SetupError('MASC returned an unsupported setup observation; reinstall the complete release.')
    print('\n' + terminal_text(base), file=sys.stderr)
    for check in state['checks']:
        if check['condition'] != 'satisfied':
            print(check['id'] + ': ' + terminal_text(check['message']), file=sys.stderr)
    print('Nothing was initialized or started.\n'
          'To set up another workspace: masc setup --base-path DIRECTORY', file=sys.stderr)
    return 1


def journey_ends_at(binary, state, port):
    """The exit of the journey in a workspace it does not prepare, and None otherwise."""
    del binary, port
    if state['opening'] == 'refused_by_boot':
        return refused_by_boot(state)
    return None


def workspace_refused_at(binary, base, port):
    """The exit of the journey when `base` is not one it prepares, and None otherwise.

    For a directory that no doctor document read so far described: it is read
    before anything is offered, checked or initialized in it.
    """
    return journey_ends_at(binary, onboarding_status(binary, base), port)


# Why `masc setup-stop-previous-owner` sent no stop, as its receipt names it.
# `credential_refused`: the running server answered 401 or 403 to an operator
# credential this MASC accepts. `precondition_unmet`: another check of the
# stop failed, and the server did not refuse the credential.
STOP_REFUSALS = ('credential_refused', 'precondition_unmet')


def select_setup_server(binary, base_path, port, require_new_owner=False, resume_existing=False):
    termination_requested = False
    # The version of the server that refused the credential on this port.
    refused_by = None
    while True:
        try:
            observed = setup_server_observation(binary, base_path, port)
        except (TypeError, ValueError) as unread:
            if termination_requested:
                raise SetupError('Graceful shutdown was requested; the follow-up workspace inspection failed. Inspect it before restarting.')
            if isinstance(unread, ServerUnread):
                raise SetupError(terminal_text(str(unread)))
            raise SetupError('The setup port could not be inspected. Existing servers were preserved.')
        state = observed.get('status')
        if state == 'free':
            return port
        if termination_requested and state in ('same_workspace', 'owner_unannounced'):
            # The server that was asked to stop withdraws its announcement
            # before it lets go of the workspace, so both are the same server
            # on its way out.
            print('Graceful shutdown was requested, but its server still holds this workspace. No second shutdown request will be sent.', file=sys.stderr)
            if pick('Workspace shutdown', ['Check shutdown again', 'Finish later'])[0]:
                raise SetupError('Shutdown was requested; its completion remains unconfirmed. Inspect this workspace before restarting it.')
            continue
        if state == 'owner_unannounced':
            raise SetupError(owner_unannounced_line(observed))
        if state == 'same_workspace_on_another_port':
            announced = str(observed['server_port'])
            raise SetupError('The server of this workspace (pid ' + str(observed['server_pid']) + ') serves port '
                             + announced + ', not port ' + str(port) + '. Run setup again with --port '
                             + announced + '.')
        if state == 'same_workspace':
            server_version = answered_version(observed)
            if server_version is None:
                # The kernel names the server; without the version it answers
                # there is nothing to compare with the installed MASC, and the
                # stop is refused for a server that names none.
                pid = str(observed['server_pid'])
                raise SetupError('The server of this workspace (pid ' + pid + ') announces port ' + str(port)
                                 + ' and does not answer its version there. If it is starting, run setup again '
                                 'once it is ready. If it is stuck, stop it with kill ' + pid
                                 + ' and run setup again.')
            if resume_existing and not require_new_owner and server_version == observed['installed_version']:
                return port
            choices = [('use', 'Continue with this running workspace'),
                       ('stop', 'Stop this server gracefully and continue setup with the installed MASC'),
                       ('later', 'Finish later')]
            if require_new_owner:
                print('This terminal has refreshed Docker access. The existing server keeps its earlier account groups; restart it to prepare the sandbox in this session.', file=sys.stderr)
                choices = [('stop', 'Restart this workspace server with the refreshed Docker access'),
                           ('later', 'Finish later and keep the existing server')]
            elif refused_by == server_version:
                # The same server answers. The binary's reason is on screen
                # and names how to stop it by hand; only what still works
                # here is offered.
                choices = [choice for choice in choices if choice[0] != 'stop']
            elif server_version != observed['installed_version']:
                choices[0], choices[1] = choices[1], choices[0]
            selected = choices[pick('Workspace server ' + server_version + ' · installed MASC ' + observed['installed_version'],
                                    [label for _, label in choices])[0]][0]
            if selected == 'use':
                return port
            if selected == 'later':
                raise SetupError('setup paused; the existing workspace server was preserved')
            result = subprocess.run([str(binary), 'setup-stop-previous-owner', '--base-path', str(base_path),
                                     '--port', str(port), '--expected-version', server_version],
                                    stdout=subprocess.PIPE, text=True)
            try:
                receipt = json.loads(result.stdout)
                if not isinstance(receipt, dict):
                    raise ValueError('invalid receipt')
                if result.returncode:
                    if (receipt.get('schema') == 'masc.setup_server_error.v1'
                            and receipt.get('termination_requested') is False
                            and receipt.get('refusal') in STOP_REFUSALS
                            and isinstance(receipt.get('error'), str)):
                        print(terminal_text(receipt['error']), file=sys.stderr)
                        if receipt['refusal'] == 'precondition_unmet' or require_new_owner:
                            return None
                        # The server still serves this workspace: go back to
                        # the choice, without a stop for this server.
                        refused_by = server_version
                        continue
                    raise ValueError('invalid error')
                if (receipt.get('schema') != 'masc.setup_server_shutdown.v1'
                        or receipt.get('termination_requested') is not True
                        or receipt.get('readiness') not in ('owner_draining', 'port_busy', 'replacement_can_start', 'observation_failed')):
                    raise ValueError('invalid shutdown receipt')
                if (receipt['readiness'] == 'observation_failed'
                        and not isinstance(receipt.get('observation_error'), str)):
                    raise ValueError('missing shutdown observation error')
            except (TypeError, KeyError, ValueError):
                raise SetupError('The server shutdown result was not confirmed. Inspect the workspace before retrying.')
            termination_requested = True
            if receipt['readiness'] == 'replacement_can_start':
                return port
            if receipt['readiness'] == 'observation_failed':
                print('Graceful shutdown was requested. Its follow-up observation failed: '
                      + terminal_text(receipt['observation_error']) + ' Rechecking the workspace without sending another shutdown request.', file=sys.stderr)
            continue  # server or port might have changed during graceful drain
        if state != 'unknown_server':
            raise SetupError('MASC returned an unknown server observation')
        print('Another service is using port ' + str(port), file=sys.stderr)
        suggested = observed.get('suggested_port')
        if not positive_integer(suggested) or suggested > 65535:
            raise SetupError('MASC could not find an unused local port')
        if pick('Choose this workspace’s port', ['Use available port ' + str(suggested), 'Finish later'])[0]:
            if termination_requested:
                raise SetupError('Setup paused after graceful shutdown was requested. Its completion remains unconfirmed.')
            raise SetupError('setup paused; existing services were preserved')
        port = suggested
        termination_requested = False
        refused_by = None


SANDBOX_STEP = '3 · Prepare a sandbox'
SANDBOX_NAMES = {'workspace_pool': 'Firecracker workspace pool (offline, via Linux)',
                 'docker': 'Docker', 'apple_container': 'Apple Container', 'nerdctl_kata': 'Kata (nerdctl)',
                 'firecracker': 'Firecracker', 'microsandbox': 'microsandbox', 'remote_ssh': 'Remote SSH'}


def sandbox_catalog(binary, *, backend=None):
    """The sandbox backends of this computer, as `masc sandbox-catalog` reads them.

    The catalog reads no workspace: a sandbox is chosen when a Keeper is
    created, so this only says which backends could run one here.
    """
    argv = [str(binary), 'sandbox-catalog']
    if backend is not None:
        argv.extend(['--backend', backend])
    response = subprocess.run(argv,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
    try:
        catalog = json.loads(response.stdout)
    except (TypeError, ValueError):
        raise SetupError('Sandbox inspection failed. Run masc sandbox-catalog for details.')
    if response.returncode != 0 or not isinstance(catalog, dict) or catalog.get('schema') != 'masc.sandbox_readiness.v1':
        raise SetupError('MASC could not inspect sandbox prerequisites.')
    return catalog


def select_sandbox(binary, base_path, port=8945):
    advanced = False
    names = SANDBOX_NAMES
    document_tools = (('pdf-tools', 'PDF document inspection'), ('presentation-tools', 'Presentation tools'))
    catalog = sandbox_catalog(binary)
    while True:
        rows = [row for row in catalog['candidates'] if advanced or not row['advanced']]
        rows.sort(key=lambda row: not row['recommended'])
        labels = [names.get(row['id'], row['id']) + (' · recommended' if row['recommended'] else '')
                  + ' — ' + ('service found; guest still needs preparation' if row['state'] == 'service_ready' else row['reason'])
                  for row in rows]
        action = pick(SANDBOX_STEP, labels + [
            'Refresh after installing or starting a service',
            'Show common choices' if advanced else 'Advanced sandbox choices',
            *(label for _, label in document_tools), 'Later'])[0]
        if action == len(rows):
            catalog = sandbox_catalog(binary)
            continue
        if action == len(rows) + 1:
            advanced = not advanced
            continue
        document_choice = action - len(rows) - 2
        if 0 <= document_choice < len(document_tools):
            dependency, _ = document_tools[document_choice]
            try:
                prerequisite_menu(binary, dependency, base_path=base_path, port=port)
            except (SetupError, OSError, subprocess.SubprocessError) as error:
                print(terminal_text(str(error)), file=sys.stderr)
            continue
        if document_choice == len(document_tools):
            return None
        row = rows[action]
        if row['state'] != 'service_ready':
            print(terminal_text(row['reason']), file=sys.stderr)
            prerequisite_menu(binary, row['id'], base_path=base_path, port=port)
            catalog = sandbox_catalog(binary)
            continue
        return list(row['setup_args'])


# The order quick setup takes Apple Container's own actions in. Each runs at
# most once, so a service that never becomes ready ends in the step 3 screen
# instead of a loop. An installed client is started before it is reinstalled.
# The default kernel is set once the service is up: the kernel download goes
# through the running service, and every image build after it boots one.
QUICK_APPLE_INSTALLED_ORDER = ('apple_container_build_without_rosetta', 'apple_container_start',
                               'apple_container_kernel_set', 'apple_container_verified_install')
QUICK_APPLE_MISSING_ORDER = ('apple_container_build_without_rosetta', 'apple_container_verified_install',
                             'apple_container_start', 'apple_container_kernel_set')


def configured_pool(binary, base):
    if not base:
        return False
    try:
        status = subprocess.run([str(binary), 'setup', '--base-path', str(base), '--workspace-pool', 'status'],
                                stdin=subprocess.DEVNULL, capture_output=True, text=True)
        if status.returncode:
            return False
        result = json.loads(status.stdout)
        return isinstance(result, dict) and isinstance(result.get('default_endpoint'), str) and bool(result['default_endpoint'])
    except (OSError, ValueError):
        return False


def quick_plan(binary, base=None):
    """The sandbox quick setup would prepare here, or None when there is none to go straight to.

    Without one the journey opens at step 1. This only reads: `sandbox-catalog`
    changes nothing.
    """
    if configured_pool(binary, base):
        return dict(sandbox='workspace_pool', sandbox_ready=False)
    try:
        for backend in ('apple_container', 'docker'):
            catalog = sandbox_catalog(binary, backend=backend)
            row = next((row for row in catalog.get('candidates', [])
                        if isinstance(row, dict) and row.get('id') == backend), None)
            if row is None:
                continue
            state = row.get('state')
            ready = state == 'service_ready'
            if ready or (backend == 'apple_container' and state != 'unsupported_host'):
                return dict(sandbox=backend, sandbox_ready=ready)
    except (SetupError, OSError):
        pass
    return None


def quick_plan_text(plan, base_path):
    if plan['sandbox'] == 'workspace_pool':
        sandbox = SANDBOX_NAMES['workspace_pool'] + ' — configured, checked when a Keeper starts'
    elif plan['sandbox_ready']:
        sandbox = SANDBOX_NAMES[plan['sandbox']]
    else:
        sandbox = ('Apple Container: installs Apple’s signed package and starts it as needed, and builds\n'
                   '              without Rosetta if this Mac has none. The installer may ask for your password.')
    return ('\nQuick setup\n'
            '  Workspace   ' + terminal_text(base_path) + '\n'
            '  Sandbox     ' + sandbox)


def quick_sandbox(binary, backend):
    """Arguments for `masc setup`, preparing Apple Container on the way.

    None hands the choice back to the step 3 screen: the backend is not in the
    catalog, a step failed, or the actions ran out before the service was ready.
    """
    if backend == 'workspace_pool':
        return ['--sandbox-profile', 'remote_ssh']
    ran = set()
    while True:
        catalog = sandbox_catalog(binary, backend=backend)
        row = next((row for row in catalog['candidates'] if row['id'] == backend), None)
        if row is None:
            return None
        if row['state'] == 'service_ready':
            print('Sandbox: ' + SANDBOX_NAMES.get(backend, backend), file=sys.stderr)
            return list(row['setup_args'])
        if backend != 'apple_container':
            return None
        print(terminal_text(row['reason']), file=sys.stderr)
        offered = [action['id'] for action in prerequisite_catalog(binary, backend)['actions']]
        order = QUICK_APPLE_INSTALLED_ORDER if shutil.which('container') else QUICK_APPLE_MISSING_ORDER
        step = next((action for action in order if action in offered and action not in ran), None)
        if step is None:
            return None
        ran.add(step)
        if execute_prerequisite(binary, backend, step) not in ('commands_completed', 'commands_completed_recheck_required'):
            return None


# The exit status of `masc setup` when the workspace's model did not pass its
# check. The reason is already on screen. Any other failure exits 1.
# scripts/install.sh knows it as MASC_SETUP_NO_ANSWER.
SETUP_MODEL_FAILED = 3


def native_setup(binary, base, port, sandbox_args, models_later=False):
    """Run `masc setup` on the workspace and return its exit status.

    It checks the workspace's model, prepares the sandbox image when a backend
    is named, signs in and leaves the server running. With `models_later` it
    asks no model. --no-browser leaves the dashboard to open_dashboard, which
    runs only once setup has finished, and keeps setup from entering this
    journey again.
    """
    return subprocess.run([str(binary), 'setup', '--base-path', base, '--port', str(port), '--no-browser']
                          + (['--models-later'] if models_later else []) + list(sandbox_args),
                          stdout=sys.stderr).returncode


def open_dashboard(binary, base, port, page='patchbay'):
    """Open the dashboard on this page with a one-time sign-in link, and return the exit status."""
    return subprocess.run([str(binary), 'dashboard', '--base-path', base, '--port', str(port),
                           '--page', page], stdout=sys.stderr).returncode


def retry_setup():
    """Whether the reader runs setup again after it stopped. Nothing saved is undone either way."""
    return pick('Setup did not finish. Your workspace and model connection are saved.',
                ['Retry setup', 'Finish later'])[0] == 0


def confirmed_workspace(binary, base):
    """Ask whether to use a workspace that only the current folder led to.

    The workspace to open: `base`, which becomes the default, or a folder the
    reader types. None when they leave.
    """
    print('\nThe current folder has a workspace that is not your default: ' + terminal_text(base),
          file=sys.stderr)
    choice = pick('Use this workspace?', ['Use it and make it the default', 'Choose another workspace',
                                          'Finish later'])[0]
    if choice == 2:
        return None
    if choice == 0:
        # A record that could not be written does not close the workspace: the
        # command says why, and the next bare `masc` asks again.
        subprocess.run([str(binary), 'init', '--base-path', base, '--record-only'], stdout=sys.stderr)
        return base
    typed = ''
    while not typed:
        typed = ask_text('Workspace directory')
    return str(Path(typed).expanduser().resolve())


def journey(binary, base_path, port, resume=False, confirm=False):
    state = onboarding_status(binary, base_path)
    ended = journey_ends_at(binary, state, port)
    if ended is not None:
        return ended
    # `invalid` is not one condition. Step 2 repairs some of them by saving what
    # Keepers call, and stops at settings that cannot be read. Both read the
    # same here, so this names what is broken and leaves every way out the
    # journey has, including another workspace.
    for check in state['checks']:
        if check['condition'] == 'invalid':
            print('\n' + check['id'] + ': ' + terminal_text(check['message']), file=sys.stderr)
    # Persistence permits opening existing history, never a readiness badge.
    # The TUI observes/reconnects the server and reports current execution.
    # A workspace with a model and no Keeper history goes to the Patchbay
    # once its saved model passes a check made now: the doctor calls no
    # model, so the document cannot say the model answers.
    # Which invalid checks hold either way closed is decided by the binary
    # (Onboarding_status.opening); an advisory one such as a drifted browser
    # lane is printed above and does not send the operator back into setup.
    opening = state['opening']
    if resume and state.get('base_path') and opening in ('open_existing_history', 'verify_then_patchbay'):
        base = state['base_path']
        if confirm:
            confirmed = confirmed_workspace(binary, base)
            if confirmed is None:
                return 0
            if confirmed != base:
                # Named by the reader, as --base-path names one.
                return journey(binary, confirmed, port, resume=True)
        try:
            saved_port = workspace_port(binary, base, port)
        except SetupError as error:
            print(terminal_text(str(error)) + '\nChoose a workspace to continue.', file=sys.stderr)
        else:
            selected_port = select_setup_server(binary, base, saved_port, resume_existing=True)
            if selected_port is None:
                return 1
            if opening == 'open_existing_history':
                return open_workspace(binary, base, selected_port)
            return verify_then_patchbay(binary, base, selected_port)
    described = state.get('base_path')
    proposed = described or str(Path.home() / 'MASC')
    if described is None:
        # The first document described no workspace, so the default the
        # journey proposes has not been read. Before the welcome: where that
        # directory fails boot checks, no home is made in it.
        ended = workspace_refused_at(binary, proposed, port)
        if ended is not None:
            return ended
    print('\nWelcome. Setup makes a workspace, connects your models and prepares a sandbox.\n'
          'Then the Patchbay opens, where you create your first Keeper.\n'
          'Choose with arrows and Enter; Space marks a row.', file=sys.stderr)
    plan = quick_plan(binary, proposed)
    quick = False
    if plan is not None:
        print(quick_plan_text(plan, proposed), file=sys.stderr)
        choice = pick('Quick setup', ['Start quick setup', 'Choose each step', 'Finish later'])[0]
        if choice == 2:
            return 0
        quick = choice == 0
    if quick:
        base = proposed
    else:
        selection = pick('1 · Your workspace', ['Use ' + proposed, 'Choose another directory', 'Finish later'])[0]
        if selection == 2:
            return 0
        if selection == 0:
            base = proposed
        else:
            # Resolved as the check below resolves it, so the doctor reads the
            # directory the check would prepare.
            base = str(Path(ask_text('Workspace directory')).expanduser().resolve())
            # Before the check, which can move the journey to another directory.
            ended = workspace_refused_at(binary, base, port)
            if ended is not None:
                return ended
    base = workspace_check(binary, base)['base_path']
    port = workspace_port(binary, base, port)
    port = select_setup_server(binary, base, port)
    if port is None:
        return 1
    # The workspace was chosen on this screen, so it becomes the default the next
    # bare `masc` finds, including when the operator finishes later.
    if subprocess.run([str(binary), 'init', '--base-path', base, '--record-default'],
                      stdout=sys.stderr).returncode != 0:
        raise SetupError('Workspace initialization stopped. Existing files were preserved; run masc setup to resume.')
    workspace_port(binary, base, port, save=True)
    return model_step(binary, base, port, quick_backend=plan['sandbox'] if quick else None)


def model_step(binary, base, port, quick_backend=None, ask_first=False):
    """Step 2 and the steps after it, in a workspace that is initialized and has its port."""
    answered = connect_models(binary, base, port, ask_first=ask_first)
    return sandbox_journey(binary, base, port, quick_backend=quick_backend, models_later=not answered)


def verify_then_patchbay(binary, base, port):
    """Check the saved model of a workspace with no Keeper history, then open the Patchbay.

    Nothing is asked first. The check runs on every open, because a model
    that answered once may not answer now. A model that fails it sends the
    journey to step 2 in the same workspace.
    """
    print('\nChecking the saved model of ' + terminal_text(base) + ' before the Patchbay opens.',
          file=sys.stderr)
    while True:
        code = native_setup(binary, base, port, ())
        if code == 0:
            return open_dashboard(binary, base, port)
        if code == SETUP_MODEL_FAILED:
            return model_step(binary, base, port, ask_first=True)
        if not retry_setup():
            return code


def sandbox_step(binary, base, port):
    """The sandbox step of a journey that began in an earlier session."""
    ended = workspace_refused_at(binary, base, port)
    if ended is not None:
        return ended
    return sandbox_journey(binary, base, port, refresh_owner=True)


def sandbox_journey(binary, base, port, *, refresh_owner=False, quick_backend=None, models_later=False):
    """Prepare a sandbox, start the server and open the dashboard.

    Leaving the sandbox for later still opens the dashboard, except where
    another sandbox was all the reader came for (`refresh_owner`).
    """
    if port is None:
        port = workspace_port(binary, base)
    if refresh_owner:
        port = select_setup_server(binary, base, port, require_new_owner=True)
        if port is None:
            return 1
    sandbox_args = None
    if quick_backend is not None:
        print('\n' + SANDBOX_STEP, file=sys.stderr)
        sandbox_args = quick_sandbox(binary, quick_backend)
        if sandbox_args is None:
            print('Quick setup could not prepare ' + SANDBOX_NAMES.get(quick_backend, quick_backend)
                  + ' on its own. Choose how to continue.', file=sys.stderr)
    if sandbox_args is None:
        sandbox_args = select_sandbox(binary, base, port=port)
    if sandbox_args is None and refresh_owner:
        print('Your model connection is saved. Run masc to open the Patchbay; masc sandbox-catalog '
              'lists the masc setup flags that prepare a sandbox.', file=sys.stderr)
        return 0
    if sandbox_args is None:
        sandbox_args = ()
    while True:
        code = native_setup(binary, base, port, sandbox_args, models_later)
        if code == 0 and models_later:
            print('\n4 · Connect a model on the Models screen', file=sys.stderr)
            return open_dashboard(binary, base, port, 'models')
        if code == 0:
            print('\n4 · Open the Patchbay', file=sys.stderr)
            return open_dashboard(binary, base, port)
        if code == SETUP_MODEL_FAILED:
            # A session that began earlier (--sandbox-step) never checked the
            # model itself; a sign-in may have expired since.
            return model_step(binary, base, port, ask_first=True)
        if not retry_setup():
            return code


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--binary', required=True)
    parser.add_argument('--base-path')
    parser.add_argument('--journey', action='store_true')
    parser.add_argument('--sandbox-step', action='store_true', help='continue saved model setup at the sandbox step')
    parser.add_argument('--connect', metavar='SERVICE', help='connect one service without a screen')
    parser.add_argument('--resume', action='store_true')
    parser.add_argument('--confirm-workspace', action='store_true',
                        help='ask before resuming the workspace of the current folder')
    parser.add_argument('--port', type=int)
    parser.add_argument('--workspace-check', action='store_true')
    args = parser.parse_args()
    try:
        if sum((args.workspace_check, args.journey, args.sandbox_step, args.connect is not None)) != 1:
            raise SetupError('choose exactly one setup operation')
        if not args.journey and not args.base_path:
            raise SetupError('--base-path is required for this setup operation')
        if args.sandbox_step:
            raise SystemExit(sandbox_step(args.binary, args.base_path, args.port))
        if args.connect is not None:
            raise SystemExit(connect_service(args.binary, args.base_path, args.port, args.connect))
        if args.journey:
            raise SystemExit(journey(args.binary, args.base_path, args.port, args.resume,
                                     args.confirm_workspace))
        print(json.dumps(workspace_check(args.binary, args.base_path), ensure_ascii=False))
    except SetupSessionFinished:
        raise SystemExit(0)
    except KeyboardInterrupt:
        # A Ctrl-C outside pick()'s cbreak loop (a subprocess, a pause) still
        # exits as a cancelled setup, not as a traceback. pick() converts its
        # own interruption; this is the net for every other interruption point.
        raise SystemExit('runtime setup cancelled; existing connections were preserved')
    except (SetupError, OSError, ValueError, subprocess.SubprocessError) as error:
        raise SystemExit('runtime setup failed: ' + str(error))


if __name__ == '__main__':
    main()
