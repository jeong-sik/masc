"""`masc runtime-serving-context`, the real executable against HTTP fixtures. No model answers here."""
import http.server
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import threading
import unittest

BINARY = ''
if len(sys.argv) > 2 and sys.argv[1] == '--binary':
    BINARY = str(Path(sys.argv.pop(2)).resolve())
    sys.argv.pop(1)


@unittest.skipUnless(BINARY, 'requires the CI-built native executable')
class ServingContext(unittest.TestCase):
    def setUp(self):
        self.home = tempfile.TemporaryDirectory()
        self.addCleanup(self.home.cleanup)
        self.calls = []
        self.posts = []
        owner = self

        class Handler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                owner.calls.append((self.path, {key.lower(): value for key, value in self.headers.items()}))
                reply = owner.respond(self.path)
                if reply is None:
                    self.close_connection = True
                    return
                code, headers, body = reply
                payload = body if isinstance(body, bytes) else json.dumps(body).encode()
                self.send_response(code)
                for key, value in headers.items():
                    self.send_header(key, value)
                self.send_header('Content-Length', str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

            def log_message(self, format: str, *args: object) -> None:
                pass

            def do_POST(self):
                body = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                owner.posts.append((self.path, {key.lower(): value for key, value in self.headers.items()}, body))
                code, payload = owner.respond_post(self.path, body)
                payload = payload if isinstance(payload, bytes) else json.dumps(payload).encode()
                self.send_response(code)
                self.send_header('Content-Length', str(len(payload)))
                self.end_headers()
                self.wfile.write(payload)

        self.server = http.server.ThreadingHTTPServer(('127.0.0.1', 0), Handler)
        thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        thread.start()
        self.addCleanup(self.server.server_close)
        self.addCleanup(self.server.shutdown)
        self.endpoint = 'http://127.0.0.1:' + str(self.server.server_port)
        self.respond = lambda path: (200, {}, {'data': []})
        self.respond_post = lambda path, body: (200, {})

    def observe(self, connection, model='selected-model', load=False):
        return subprocess.run([BINARY, 'runtime-serving-context', '--model', model] + (['--load'] if load else []),
                              input=connection, env=dict(HOME=self.home.name, PATH='/usr/bin:/bin'),
                              capture_output=True, text=True, timeout=30)

    def invoke(self, **fields):
        return self.observe(json.dumps(dict(choice='openai_compatible', endpoint=self.endpoint, **fields)))

    def test_malformed_credential_references_make_no_request(self):
        for fields in [dict(key=12), dict(key=''), dict(key=' a-key'), dict(key=None),
                       dict(api_key_env=12), dict(api_key_env=''), dict(api_key_env=None),
                       dict(key='a-key', api_key_env='A_KEY')]:
            with self.subTest(fields=fields):
                result = self.invoke(**fields)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.calls, [])

    def test_duplicate_credential_reference_is_refused(self):
        result = self.observe('{"choice":"openai_compatible","endpoint":' + json.dumps(self.endpoint)
                              + ',"api_key_env":"FIRST","api_key_env":"SECOND"}')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.calls, [])

    def test_missing_explicit_or_registry_credential_makes_no_request(self):
        for fields in [dict(api_key_env='MASC_DISCOVERY_MISSING_KEY'), dict(provider_id='openai-responses')]:
            with self.subTest(fields=fields):
                result = self.invoke(**fields)
                self.assertNotEqual(result.returncode, 0)
                self.assertIn("credential is unavailable", result.stderr)
                self.assertEqual(self.calls, [])

    def serving_context(self, choice, model='selected-model', load=False):
        return self.observe(json.dumps(dict(choice=choice, endpoint=self.endpoint, key='private-serving-key')),
                            model, load)

    def test_serving_context_distinguishes_anonymous_from_unknown_named_provider(self):
        self.respond = lambda path: (200, {}, dict(data=[dict(id='selected-model')])
                                     if path == '/models' else
                                     dict(default_generation_settings=dict(n_ctx=32768)))
        for provider in (None, 'unregistered-serving-fixture'):
            with self.subTest(provider=provider):
                self.calls.clear()
                fields = dict(choice='llama_cpp', endpoint=self.endpoint)
                if provider is not None:
                    fields['provider_id'] = provider
                result = self.observe(json.dumps(fields))
                if provider is None:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertEqual(json.loads(result.stdout)['context'], 32768)
                    self.assertEqual([path for path, _ in self.calls], ['/models', '/props'])
                    self.assertTrue(all('authorization' not in headers for _, headers in self.calls))
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertIn("credential is unavailable", result.stderr)
                    self.assertEqual(self.calls, [])

    def test_ollama_selected_model_uses_running_window_and_private_credential(self):
        self.respond_post = lambda path, body: (200, dict(
            capabilities=['completion', 'tools'], parameters='', model_info={'qwen.context_length': 999999})
            if path == '/api/show' else dict(done=True))
        self.respond = lambda path: (200, {}, dict(models=[dict(name='selected-model', context_length=16384)]))
        result = self.serving_context('ollama', load=True)
        self.assertEqual(result.returncode, 0, result.stderr)
        data = json.loads(result.stdout)
        self.assertEqual(data['context'], 16384)
        self.assertEqual(data['protocol'], 'ollama')
        self.assertEqual(data['context_source'], 'running_model')
        self.assertEqual([path for path, _, _ in self.posts], ['/api/show', '/api/generate'])
        for _, headers, body in self.posts:
            self.assertEqual(headers['authorization'], 'Bearer private-serving-key')
            self.assertEqual(body['model'], 'selected-model')
        self.assertEqual(self.calls[0][1]['authorization'], 'Bearer private-serving-key')
        self.assertNotIn('private-serving-key', result.stdout + result.stderr)

    def test_ollama_architecture_limit_is_not_a_serving_window(self):
        self.respond_post = lambda path, body: (200, dict(parameters='', model_info={'qwen.context_length': 999999}))
        self.respond = lambda path: (200, {}, dict(models=[]))
        result = self.serving_context('ollama')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(json.loads(result.stdout)['context'])
        self.assertEqual([path for path, _, _ in self.posts], ['/api/show'])

    def test_ollama_serving_context_preserves_declared_image_support(self):
        self.respond = lambda path: (200, {}, dict(models=[dict(name='selected-model', context_length=16384)]))
        for capabilities, expected in [(['completion', 'tools', 'vision'], True),
                                       (['completion', 'tools'], False), ([], False), (None, None)]:
            with self.subTest(capabilities=capabilities):
                self.respond_post = lambda path, body: (200, {} if capabilities is None else dict(capabilities=capabilities))
                result = self.serving_context('ollama')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIs(json.loads(result.stdout).get('supports_image_input'), expected)

    def test_ollama_serving_context_refuses_malformed_capabilities(self):
        for capabilities in ('vision', ['tools', True], [42], None):
            with self.subTest(capabilities=capabilities):
                self.respond_post = lambda path, body: (200, dict(capabilities=capabilities))
                result = self.serving_context('ollama')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')

    def test_ollama_invalid_running_metadata_does_not_fall_back_to_configured_window(self):
        self.respond_post = lambda path, body: (200, dict(parameters='num_ctx 8192'))
        responses = [dict(models=[dict(name='selected-model', context_length=value)])
                     for value in (None, 0, -1, '16384', True)]
        responses += [dict(models=[dict(name='selected-model', context_length=8192),
                                   dict(name='selected-model', context_length=16384)]),
                      dict(models=[dict(name='selected-model', context_length=8192)] * 2),
                      dict(models=[dict(name='selected-model', model='different', context_length=8192)]),
                      b'{"models":[{"name":"selected-model","context_length":8192,"context_length":16384}]}',
                      b'{"models":[],"models":[{"name":"selected-model","context_length":16384}]}']
        for response in responses:
            with self.subTest(response=response):
                self.respond = lambda path: (200, {}, response)
                result = self.serving_context('ollama')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')

    def test_ollama_only_absent_running_metadata_uses_explicit_configuration(self):
        self.respond_post = lambda path, body: (200, dict(parameters='num_ctx 8192'))
        for rows in ([], [dict(name='selected-model')]):
            self.respond = lambda path: (200, {}, dict(models=rows))
            result = self.serving_context('ollama')
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertEqual(json.loads(result.stdout)['context'], 8192)
            self.assertEqual(json.loads(result.stdout)['context_source'], 'configured_model')

    def test_llama_invalid_or_duplicate_props_are_not_missing_metadata(self):
        props = [dict(default_generation_settings=dict(n_ctx=value))
                 for value in (None, 0, -1, '32768', True)]
        props += [dict(default_generation_settings=None),
                  b'{"default_generation_settings":{"n_ctx":8192,"n_ctx":32768}}',
                  b'{"default_generation_settings":{},"default_generation_settings":{"n_ctx":32768}}']
        for response in props:
            with self.subTest(response=response):
                self.respond = lambda path: (200, {}, dict(data=[dict(id='selected-model')])
                                             if path == '/models' else response)
                result = self.serving_context('llama_cpp')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')
        self.respond = lambda path: (200, {}, dict(data=[dict(id='selected-model')])
                                     if path == '/models' else dict(default_generation_settings={}))
        result = self.serving_context('llama_cpp')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(json.loads(result.stdout)['context'])

    def test_a_server_without_props_does_not_say_its_window(self):
        for status, returned in ((404, 0), (500, 1)):
            with self.subTest(status=status):
                self.respond = lambda path: ((200, {}, dict(data=[dict(id='selected-model')]))
                                             if path == '/models' else (status, {}, {}))
                result = self.serving_context('openai_compatible')
                self.assertEqual(result.returncode, returned, result.stderr)
                self.assertEqual([json.loads(line)['context'] for line in result.stdout.splitlines()],
                                 [None] if returned == 0 else [])

    def test_the_optional_props_page_does_not_erase_a_valid_listing(self):
        for status in (401, 403, 405, 500):
            with self.subTest(status=status):
                models = dict(data=[dict(id='selected-model', context_length=8192)])
                self.respond = lambda path: ((200, {}, models) if path == '/models' else (status, {}, {}))
                result = self.serving_context('openai_compatible')
                self.assertEqual(result.returncode, 0, result.stderr)
                observed = json.loads(result.stdout)
                self.assertEqual(observed['props_http_status'], status)
                self.assertEqual(observed['listed_window'], 8192)
                self.assertEqual(observed['context_source'], 'props_unavailable')
                self.assertIsNone(observed['context'])
                self.assertIsNone(observed['tools'])

    def test_unavailable_or_unrelated_page_is_distinct_from_invalid_properties(self):
        for page, expected in [(b'<html>Sign in</html>', 'unexpected_page'), ([], 'unexpected_page'),
                               ({'error': 'not available'}, 'unexpected_page'), (None, 'no_response')]:
            for window in (8192, None):
                with self.subTest(page=page, window=window):
                    models = dict(data=[dict(id='selected-model', context_length=window)])
                    self.respond = lambda path: ((200, {}, models) if path == '/models'
                                                 else None if page is None else (200, {}, page))
                    result = self.serving_context('openai_compatible')
                    if window is None:
                        self.assertNotEqual(result.returncode, 0)
                        self.assertEqual(result.stdout, '')
                    else:
                        self.assertEqual(result.returncode, 0, result.stderr)
                        observed = json.loads(result.stdout)
                        self.assertEqual(observed['props_problem'], expected)
                        self.assertEqual(observed['listed_window'], window)
                        self.assertIsNone(observed['context'])
                        self.assertIsNone(observed['tools'])

    def test_invalid_capabilities_do_not_enable_a_listing_fallback(self):
        models = dict(data=[dict(id='selected-model', context_length=8192, supported_parameters=['tools'])])
        for props in [dict(chat_template_caps=dict(supports_tools='yes')),
                      dict(default_generation_settings=dict(n_ctx=-1)),
                      b'{"chat_template_caps":{},"chat_template_caps":{}}']:
            with self.subTest(props=props):
                self.respond = lambda path: (200, {}, models if path == '/models' else props)
                result = self.serving_context('openai_compatible')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')

    def test_llama_router_context_is_not_assigned_to_a_different_model(self):
        self.respond = lambda path: (200, {}, dict(data=[dict(id='one'), dict(id='two')]))
        result = self.serving_context('llama_cpp', model='one')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIsNone(json.loads(result.stdout)['context'])
        self.assertEqual([path for path, _ in self.calls], ['/models'])

    def test_router_reports_tools_only_for_the_unique_selected_model(self):
        for ids in ([], ['other'], ['one', 'one'], ['other', 'one']):
            with self.subTest(models=ids):
                self.calls.clear()
                rows = [dict(id=name, supported_parameters=['tools'] if name == 'one' else []) for name in ids]
                self.respond = lambda path: (200, {}, dict(data=rows))
                result = self.serving_context('openai_compatible', model='one')
                if ids.count('one') == 1:
                    self.assertEqual(result.returncode, 0, result.stderr)
                    self.assertIs(json.loads(result.stdout)['tools'], True)
                else:
                    self.assertNotEqual(result.returncode, 0)
                    self.assertEqual(result.stdout, '')
                self.assertEqual([path for path, _ in self.calls], ['/models'])

    def test_llama_single_served_model_reads_its_actual_n_ctx(self):
        self.respond = lambda path: (200, {}, dict(data=[dict(id='selected-model')]) if path == '/models'
                                     else dict(default_generation_settings=dict(n_ctx=32768)))
        result = self.serving_context('llama_cpp')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(json.loads(result.stdout)['context'], 32768)
        self.assertEqual([path for path, _ in self.calls], ['/models', '/props'])

    def test_tools_come_from_the_single_selected_model(self):
        for fields, expected in [({}, None), ({'supported_parameters': ['tools']}, True),
                                 ({'supported_parameters': ['temperature']}, False)]:
            with self.subTest(fields=fields):
                model = dict(id='selected-model', **fields)
                self.respond = lambda path: (200, {}, dict(data=[model]) if path == '/models'
                                             else dict(default_generation_settings=dict(n_ctx=32768)))
                result = self.serving_context('llama_cpp')
                self.assertEqual(result.returncode, 0, result.stderr)
                self.assertIs(json.loads(result.stdout)['tools'], expected)

    def test_template_support_cannot_prove_a_tool_call_but_can_rule_it_out(self):
        for declared, template, expected in [
            (None, True, None), (None, False, False), (['tools'], False, False),
            (['tools'], True, True), ([], True, False),
        ]:
            with self.subTest(declared=declared, template=template):
                model = dict(id='selected-model')
                if declared is not None:
                    model['supported_parameters'] = declared
                props = dict(chat_template_caps=dict(supports_tools=template))
                self.respond = lambda path: (200, {}, dict(data=[model]) if path == '/models' else props)
                result = self.serving_context('llama_cpp')
                self.assertEqual(result.returncode, 0, result.stderr)
                data = json.loads(result.stdout)
                self.assertEqual(data['protocol'], 'openai_compatible')
                self.assertIs(data['tools'], expected)
                self.assertIsNone(data['context'])

    def test_template_capabilities_must_be_unambiguous(self):
        for props in (dict(chat_template_caps=None), dict(chat_template_caps=dict(supports_tools=1)),
                      b'{"chat_template_caps":{"supports_tools":true,"supports_tools":false}}'):
            with self.subTest(props=props):
                self.respond = lambda path: (200, {}, dict(data=[dict(id='selected-model')])
                                             if path == '/models' else props)
                result = self.serving_context('llama_cpp')
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')

    def test_http_error_does_not_echo_provider_body(self):
        self.respond = lambda path: (401, {}, {'error': 'SECRET_PROVIDER_BODY'})
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('HTTP 401', result.stderr)
        self.assertNotIn('SECRET_PROVIDER_BODY', result.stdout + result.stderr)

    def test_redirect_is_not_followed(self):
        self.respond = lambda path: (302, {'Location': self.endpoint + '/redirected'}, {})
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(len(self.calls), 1)


if __name__ == '__main__':
    unittest.main()
