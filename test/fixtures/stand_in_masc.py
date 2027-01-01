#!/usr/bin/env python3
"""`masc` as the model screen of setup sees it, for tests that have no binary.

The workspace is the JSON file beside this program, and `masc models` answers
from it under the names of the real one. What a save does to a real file is
tested with the real executable (test_models_cli). Every call is written down
with what came on its standard input.
"""
import json
from pathlib import Path
import sys

HERE = Path(__file__).resolve().parent
WORKSPACE = HERE / 'workspace.json'


def say(answer):
    print(json.dumps(answer), flush=True)


def refuse(why, *refusals):
    say({'error': why, 'code': 'model_settings_refused', 'refusals': refusals})
    return 1


def found(workspace):
    if workspace['away'] and workspace['away'].pop(0):
        return refuse('the server is starting')
    default = workspace['default']
    if default is not None:
        default = dict(default, calls=[
            dict(step, accounts=[account['name']]) for step in default['steps'] for account in workspace['accounts']
            if account['enabled'] and account['service'] == step['service']
            and account['name'] in step.get('accounts', [account['name']])])
    here = {row['service'] for row in workspace['found'] if row['source'] == 'OWN_LOGIN'}
    services = [dict(row, signedIn=row.get('signedIn', row['service'] in here if row['installed'] else None))
                for row in workspace['services']]
    say(dict({key: workspace[key] for key in ('accounts', 'found', 'jobs')}, services=services,
             revision=workspace['revision'], default=default))
    return 0


def connect(workspace, request):
    if workspace['refusals']:
        return refuse('not saved', workspace['refusals'].pop(0))
    assert request['expected_revision'] == workspace['revision'], 'an old revision'
    made, keys_left = [], []
    for wanted in request['accounts']:
        way, service = wanted['with'], wanted.get('service')
        for account in workspace['accounts']:
            if account['address'] is not None and account['address'] == way.get('address'):
                return refuse('not saved', {'code': 'already_connected', 'account': account['name']})
        name = service or 'own-server'
        label = wanted.get('label') or next(row['label'] for row in workspace['services'] if row['service'] == service)
        if any(account['name'] == name for account in workspace['accounts']):
            name, label = name + '-2', wanted.get('label') or label + ' 2'
        workspace['accounts'].append({'name': name, 'label': label, 'service': service or name, 'home': None,
                                      'address': way.get('address'), 'enabled': True, 'has_key_file': 'key' in way})
        made.append({'account': name, 'orders': [], 'jobs': [], 'seats': [],
                     'models': workspace['served'] if 'address' in way else None})
        for row in workspace['found']:
            if row['service'] == service and 'key' not in way:
                row['account'] = name
    for change in request['changes']:
        if change['change'] == 'set_order':
            workspace['default'] = {'order': change['order'], 'contextLimit': change['max_context'],
                                    'steps': change['steps']}
        elif change['change'] == 'set_account':
            for account in workspace['accounts']:
                if account['name'] == change['account']:
                    account['enabled'] = change['enabled']
        elif change['change'] == 'disconnect_account':
            keys_left += [row['label'] for row in workspace['accounts']
                          if row['name'] == change['account'] and row.get('has_key_file')]
            workspace['accounts'] = [row for row in workspace['accounts'] if row['name'] != change['account']]
    workspace['revision'] += '+'
    say(dict({'ok': True, 'revision': workspace['revision'], 'undo': None, 'warnings': [], 'accounts': made,
              'expected_revision': request['expected_revision'], 'connection_id': request['connection_id']},
             **({} if workspace['is_earlier'] else {'keys_left': keys_left})))
    return 0


def check(workspace, request):
    assert request['expected_revision'] == workspace['revision'], 'checking a different file'
    steps = list(enumerate(request['steps']))
    heard = workspace['stops'].pop(0) if workspace['stops'] else len(steps)
    for index, step in steps[:-heard - 1:-1]:
        [account] = step['accounts']
        silent = workspace.get('silent_models', {}).get(step['model'], workspace['silent'].get(account))
        say(dict({'step': index, 'account': account, 'answered': silent is None,
                  'check_id': request['check_id'], 'source_revision': workspace['revision'],
                  'usable': silent is None or account in workspace['used_up']},
                 **({'model': step['model'], 'seconds': 1.8} if silent is None
                    else {'code': silent, 'message': 'the words of the binary', 'detail': None})))
    return 0 if heard == len(steps) else refuse('the server stopped')


def signed_in(workspace, key, value):
    for account in workspace['accounts']:
        if account[key] == value:
            workspace['silent'].pop(account['name'], None)


def main():
    asks_nothing = ('signed-in', 'runtime-account-login', 'prerequisite-actions')
    arguments, typed = sys.argv[1:], '' if sys.argv[1] in asks_nothing else sys.stdin.read()
    workspace = json.loads(WORKSPACE.read_text())
    workspace['calls'].append([arguments, typed])
    command, code = arguments[:2], 0
    if command == ['models', 'found']:
        code = found(workspace)
    elif command == ['models', 'connect']:
        code = connect(workspace, json.loads(typed))
    elif command == ['models', 'listed']:
        request = json.loads(typed)
        assert request['expected_revision'] == workspace['revision'], 'an old listing'
        say(dict(ok=True, listing_id=request['listing_id'], account=request['account'],
                 source_revision=workspace['revision'], models=workspace['served']))
    elif command == ['models', 'check']:
        code = check(workspace, json.loads(typed))
    elif command[0] == 'signed-in':
        signed_in(workspace, 'service', command[1])
    elif command[0] == 'runtime-account-login':
        signed_in(workspace, 'home', arguments[arguments.index('--account-home') + 1])
    elif command[0] == 'runtime-client-path':
        client = arguments[arguments.index('--client') + 1]
        say({'schema': 'masc.runtime_client_path.v1', 'client': client, 'command': client,
             'path': str(HERE / client), 'login_args': ['login']})
    elif command[0] == 'runtime-serving-context':
        source = ('serving_endpoint' if json.loads(typed)['choice'] == 'openai_compatible' else 'running_model')
        observation = dict(workspace['serving'])
        observation.setdefault('protocol', 'openai_compatible' if source == 'serving_endpoint' else 'ollama')
        observation.setdefault('model', arguments[arguments.index('--model') + 1])
        observation.setdefault('context_source', source if observation['context'] is not None else 'not_reported')
        say(observation)
    elif command[0] == 'prerequisite-actions' and '--execute' in arguments:
        say({'schema': 'masc.prerequisite_action_result.v1', 'readiness': 'not_checked',
             'status': 'commands_completed_recheck_required'})
    elif command[0] == 'prerequisite-actions':
        say({'schema': 'masc.prerequisite_actions.v1', 'actions': [
            {'id': 'native', 'detail': 'its official installer', 'effect': {'kind': 'official_cli_install'}}]})
    else:
        raise SystemExit('the stand-in has no ' + ' '.join(arguments))
    WORKSPACE.write_text(json.dumps(workspace))
    raise SystemExit(code)


if __name__ == '__main__':
    main()
