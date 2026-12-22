"""Claude Code or Codex, whichever its arguments ask for, as far as one check
goes: it is signed in, lists the tools it is given, calls the first and answers
with what the tool said. A program of that name runs this file.
"""
import json
import sys

args = sys.argv[1:]
if 'auth' in args and 'status' in args:
    print(json.dumps(dict(loggedIn=True, authMethod='claude.ai', apiProvider='firstParty',
                          subscriptionType='max')))
    sys.exit(0)


def read():
    return json.loads(sys.stdin.readline())


def emit(frame):
    print(json.dumps(frame), flush=True)


def codex():
    request = read()
    assert request['method'] == 'initialize'
    emit(dict(id=request['id'], result=dict(userAgent='fixture', codexHome='/tmp/codex',
                                            platformFamily='unix', platformOs='linux')))
    assert read()['method'] == 'initialized'
    request = read()
    assert request['method'] == 'account/read'
    account = dict(type='chatgpt', email='me@example.com', planType='pro')
    emit(dict(id=request['id'], result=dict(account=account, requiresOpenaiAuth=True)))
    request = read()
    if request['method'] == 'model/list':
        efforts = [dict(reasoningEffort=effort, description=effort)
                   for effort in ('low', 'medium', 'high', 'xhigh', 'max', 'ultra')]
        model = 'gpt-6.2-sol'
        emit(dict(id=request['id'], result=dict(nextCursor=None, data=[dict(
            id=model, model=model, displayName=model, isDefault=True,
            defaultReasoningEffort='medium', supportedReasoningEfforts=efforts)])))
        request = read()
    assert request['method'] == 'thread/start'
    model = request['params']['model']
    tool = request['params']['dynamicTools'][0]['name']
    emit(dict(id=request['id'], result=dict(thread=dict(id='thread'), model=model)))
    request = read()
    assert request['method'] == 'turn/start'
    emit(dict(id=request['id'], result=dict(turn=dict(id='turn'))))
    emit(dict(id='tool', method='item/tool/call', params=dict(
        threadId='thread', turnId='turn', callId='call', tool=tool, arguments={})))
    said = read()['result']
    assert said['success']
    item = dict(type='agentMessage', id='message', text=said['contentItems'][0]['text'],
                phase='final_answer')
    emit(dict(method='item/completed', params=dict(
        threadId='thread', turnId='turn', completedAtMs=1, item=item)))
    emit(dict(method='turn/completed', params=dict(
        threadId='thread', turn=dict(id='turn', items=[item], status='completed'))))


def claude():
    model = args[args.index('--model') + 1]
    session = next(arg.split('=', 1)[1] for arg in args if arg.startswith('--session-id='))
    request = read()
    emit(dict(type='control_response', response=dict(
        subtype='success', request_id=request['request_id'], response={})))
    assert read()['type'] == 'user'
    emit(dict(type='system', subtype='init', session_id=session))

    def mcp(method, params, rpc_id):
        message = dict(jsonrpc='2.0', method=method, params=params)
        if rpc_id is not None:
            message['id'] = rpc_id
        emit(dict(type='control_request', request_id='call-' + method, request=dict(
            subtype='mcp_message', server_name='masc', message=message)))
        return read()['response']['response'].get('mcp_response')

    mcp('initialize', dict(protocolVersion='2025-11-25', capabilities={},
                           clientInfo=dict(name='fixture', version='1')), 1)
    mcp('notifications/initialized', {}, None)
    tool = mcp('tools/list', {}, 2)['result']['tools'][0]['name']
    said = mcp('tools/call', dict(name=tool, arguments={}), 3)['result']['content'][0]['text']
    emit(dict(type='assistant', parent_tool_use_id=None, session_id=session, uuid='assistant',
              message=dict(role='assistant', model=model,
                           content=[dict(type='text', text=said)])))
    emit(dict(type='result', subtype='success', is_error=False, session_id=session,
              uuid='result', result=said, api_error_status=None))


codex() if 'app-server' in args else claude()
for line in sys.stdin:
    pass
