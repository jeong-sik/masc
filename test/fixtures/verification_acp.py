"""Loopback ACP fixture returning the real readiness tool result over stdio."""
import http.client
import json
import sys
import urllib.parse


def send(**fields):
    print(json.dumps(dict(jsonrpc="2.0", **fields)), flush=True)


def challenge(server):
    url = urllib.parse.urlsplit(server['url'])
    assert url.scheme == 'http' and url.hostname in ('127.0.0.1', '::1')
    headers = {h['name']: h['value'] for h in server['headers']}
    headers.update({'Accept': 'application/json, text/event-stream', 'Content-Type': 'application/json'})

    def post(method, params, **extra):
        message = dict(jsonrpc='2.0', method=method, params=params, **extra)
        connection = http.client.HTTPConnection(url.hostname, url.port)
        try:
            connection.request('POST', url.path, json.dumps(message), headers)
            response = connection.getresponse()
            body = response.read()
            if response.getheader('Mcp-Session-Id'):
                headers['Mcp-Session-Id'] = response.getheader('Mcp-Session-Id')
            return json.loads(body)['result'] if 'id' in extra else None
        finally:
            connection.close()

    started = post('initialize', dict(protocolVersion='2025-11-25', capabilities={},
                                       clientInfo=dict(name='probe', version='1')), id=1)
    headers['Mcp-Protocol-Version'] = started['protocolVersion']
    post('notifications/initialized', {})
    tool = post('tools/list', {}, id=2)['tools'][0]
    return post('tools/call', dict(name=tool['name'], arguments={}), id=3)['content'][0]['text']


def update(**fields):
    send(method='session/update', params=dict(sessionId='probe', update=fields))


scenario = sys.argv[1]
for line in sys.stdin:
    message = json.loads(line)
    if 'id' not in message or 'method' not in message:
        continue
    method = message['method']
    result = {}
    if method == 'initialize':
        result = dict(protocolVersion=1, agentCapabilities=dict(mcpCapabilities=dict(http=True)))
    elif method == 'session/new':
        server = message['params']['mcpServers'][0]
        choices = ['served', 'chosen']
        result = dict(sessionId='probe')
        if scenario in ('effort-changed', 'effort-kept', 'effort-after-selection', 'effort-withdrawn'):
            def options(model, effort):
                return [dict(id='model', category='model', currentValue=model,
                             options=[dict(value=name) for name in choices]),
                        dict(id='thinking', category='thinking', currentValue=effort,
                             options=[dict(value='low'), dict(value='high')])]
            current = 'served' if scenario == 'effort-after-selection' else 'chosen'
            result['configOptions'] = options(current, 'low')
        elif scenario == 'active-alias':
            result['models'] = dict(currentModelId='qualified')
            result['configOptions'] = [dict(id='model', category='model', currentValue='chosen')]
        elif scenario in ('options', 'empty', 'accepted', 'declined', 'revoked', 'refresh-after-ack'):
            result['configOptions'] = [dict(id='model', category='model', currentValue='served',
                                            options=[dict(value=name) for name in choices])]
        else:
            result['models'] = dict(currentModelId='served',
                                    availableModels=[dict(modelId=name) for name in choices])
    elif method == 'session/set_mode' and scenario in ('options', 'empty', 'effort-withdrawn', 'active-alias'):
        update(sessionUpdate='config_option_update',
               configOptions=[] if scenario == 'empty' else
               [dict(id='thinking', category='thinking', currentValue='off')])
    elif method == 'session/set_config_option' and scenario in ('accepted', 'declined', 'revoked'):
        assert message['params']['configId'] == 'model'
        assert message['params']['value'] == 'chosen'
        current = {'accepted': 'chosen', 'declined': 'served', 'revoked': ''}[scenario]
        update(sessionUpdate='config_option_update',
               configOptions=[dict(id='model', category='model', currentValue=current,
                                   options=[dict(value=name) for name in choices])])
        result = dict(configOptions=[])
    elif method == 'session/set_config_option' and scenario == 'refresh-after-ack':
        assert message['params']['configId'] == 'model'
        assert message['params']['value'] == 'chosen'
        def option(current):
            return [dict(id='model', category='model', currentValue=current,
                         options=[dict(value=name) for name in choices])]
        ack = dict(jsonrpc='2.0', id=message['id'], result=dict(configOptions=option('chosen')))
        changed = dict(jsonrpc='2.0', method='session/update',
                       params=dict(sessionId='probe',
                                   update=dict(sessionUpdate='config_option_update',
                                               configOptions=option('served'))))
        sys.stdout.write(json.dumps(ack) + '\n' + json.dumps(changed) + '\n')
        sys.stdout.flush()
        continue
    elif method == 'session/set_config_option' and scenario.startswith('effort-'):
        if message['params']['configId'] == 'model':
            assert message['params']['value'] == 'chosen'
            result = dict(configOptions=options('chosen', 'low'))
        else:
            assert message['params']['configId'] == 'thinking'
            assert message['params']['value'] == 'high'
            current = 'chosen' if scenario == 'effort-kept' else 'served'
            result = dict(configOptions=options(current, 'high'))
    elif method == 'session/prompt' and scenario == 'spent':
        spent = dict(error=dict(code='insufficient_quota', message='the plan is used up'))
        send(id=message['id'], error=dict(code=429, message='no more', data=spent))
        continue
    elif method == 'session/prompt':
        text = challenge(server)
        if scenario == 'alias':
            update(sessionUpdate='config_option_update',
                   configOptions=[dict(id='model', category='model', currentValue='wire-alias')])
        update(sessionUpdate='agent_message_chunk', content=dict(type='text', text=text))
        result = dict(stopReason='end_turn')
    send(id=message['id'], result=result)
