"""Shared constants, sibling loader, and checked GraphQL transport for review scripts."""
from __future__ import annotations

import importlib.util
import json
from pathlib import Path
import subprocess

REQUIRED_APPROVALS = 1  # Operator decision 2026-11-18 (c2 on ask894f7f704c77e60a):
# follow the main ruleset's required_approving_review_count, which is 1.
# Exit status of a worker run that ended at a quota during admission. The sweep
# reads it to stop: every later candidate would meet the same quota.
QUOTA_EXIT = 75
GH_TIMEOUT_SECONDS = 120
# GitHub names the refusal at the start of its message and ends it with
# boilerplate, so the record keeps the start.
ERROR_CHARACTERS = 300


def sibling(name: str):
    """Load a sibling helper module from scripts/review/<name>.py."""
    spec = importlib.util.spec_from_file_location(name, Path(__file__).with_name(name + '.py'))
    if spec is None or spec.loader is None:
        raise ImportError(f'cannot load review helper {name}')
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


def gh(arguments: list[str], *, timeout: int = GH_TIMEOUT_SECONDS):
    """Run gh and return its JSON answer; every failure is a ValueError."""
    try:
        operation = subprocess.run(['gh', *arguments], capture_output=True, text=True,
                                   check=False, timeout=timeout)
    except (OSError, subprocess.SubprocessError) as error:
        raise ValueError(f'{type(error).__name__}: {error}') from error
    if operation.returncode:
        raise ValueError((operation.stderr or operation.stdout).strip()[:ERROR_CHARACTERS] or
                         f'gh exited {operation.returncode}')
    try:
        return json.loads(operation.stdout)
    except ValueError as error:
        raise ValueError(f'invalid JSON from gh: {error}') from error


def graphql_with(runner, document: str, **variables):
    """Run one GraphQL document through `runner` and return its data.

    Every failure is a ValueError: a process that cannot start or outlives the
    timeout, a refused call, malformed JSON, an answer that carries errors, and
    an answer missing its `data` field.
    """
    arguments = ['api', 'graphql', '-f', f'query={document}']
    for key, value in variables.items():
        arguments += ['-f', f'{key}={value}']
    answer = runner(arguments)
    if not isinstance(answer, dict):
        raise ValueError('GraphQL answer is not a JSON object')
    if answer.get('errors'):
        raise ValueError(json.dumps(answer['errors'])[:ERROR_CHARACTERS])
    if 'data' not in answer:
        raise ValueError('GraphQL answer omitted data')
    return answer['data']


def graphql(document: str, **variables):
    """Run one GraphQL document through gh and return its data."""
    return graphql_with(gh, document, **variables)
