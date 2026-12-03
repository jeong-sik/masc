"""Check the machine-host fixture's operator HTTP requests without a server."""

from email.message import Message
import importlib.util
from io import BytesIO
from pathlib import Path
import tempfile
import unittest
from unittest import mock


HOST_SCRIPT = Path(__file__).resolve().parents[1] / 'verify-machine-host-lifecycle.py'
SPEC = importlib.util.spec_from_file_location('machine_host_lifecycle', HOST_SCRIPT)
machine_host = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(machine_host)


class MachineHostTransportTest(unittest.TestCase):
    def test_local_operator_session_and_host_rpc_use_direct_http(self):
        connection = mock.Mock()
        session_response = BytesIO(b'{"csrf_token":"fixture-csrf"}')
        session_response.status = 200
        rpc_response = BytesIO(b'data: {"jsonrpc":"2.0","id":1,"result":{"ready":true}}\n\n')
        rpc_response.status = 200
        rpc_response.headers = Message()
        rpc_response.headers['Content-Type'] = 'text/event-stream'
        rpc_response.headers['Mcp-Session-Id'] = 'fixture-mcp'
        connection.getresponse.side_effect = [session_response, rpc_response]

        with (
            tempfile.TemporaryDirectory(prefix='machine-host-operator-') as tmp,
            mock.patch.object(machine_host, 'command'),
            mock.patch.object(machine_host, 'HTTPConnection', return_value=connection) as connect,
        ):
            base = Path(tmp)
            auth = base / '.masc/auth'
            auth.mkdir(parents=True)
            (auth / 'local-operator.session').write_text('fixture-session')
            headers = machine_host.operator_session(Path('fixture-masc'), base, 8123, {})
            host = machine_host.Host(8123, headers, base)
            with host.journal:
                self.assertEqual(host.rpc('initialize', {}), {'ready': True})
            self.assertEqual(host.session, 'fixture-mcp')
            self.assertEqual(connect.call_args_list,
                             [mock.call('127.0.0.1', 8123, timeout=10),
                              mock.call('127.0.0.1', 8123, timeout=30)])

        first, second = connection.request.call_args_list
        self.assertEqual(first, mock.call('GET', '/auth/session',
                                         headers={'Cookie': '__Host-masc_session=fixture-session'}))
        self.assertEqual(second.args, ('POST', '/mcp'))
        self.assertEqual(second.kwargs['headers']['x-masc-csrf-token'], 'fixture-csrf')
        self.assertEqual(second.kwargs['headers']['Connection'], 'close')
        self.assertEqual(connection.close.call_count, 2)


if __name__ == '__main__':
    unittest.main()
