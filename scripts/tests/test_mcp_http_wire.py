"""MCP evidence must name the response to the request a harness sent."""
import io
import json
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / "lib"))
from mcp_http_wire import response_for, sse_data


class ByteStream(io.BytesIO):
    def read1(self, _size):
        return super().read1(1)


class McpHttpResponseTest(unittest.TestCase):
    def test_selects_matching_multiline_reply_with_interleaved_messages(self):
        stream = ByteStream((
            '\ufeff: ping\r\nid: 1\ndata:\r\r'
            'data: malformed\r\r'
            'data: {"jsonrpc":"2.0","id":8,"id":7,"result":{}}\r\r'
            'data: {"jsonrpc":"2.0","method":"notifications/progress"}\r\n\r\n'
            'data: {"jsonrpc":"2.0","id":"7","result":{}}\n\n'
            'data: {"jsonrpc":"2.0",\rdata: "id":7,"result":{"name":"한글"}}\r\r'
        ).encode())
        self.assertEqual(response_for(stream, [('Content-Type', 'Text/Event-Stream; charset=utf-8')], 7)['result'], {'name': '한글'})

    def test_end_of_file_does_not_complete_a_reply(self):
        with self.assertRaisesRegex(ValueError, "missing"):
            response_for(b'data: {"jsonrpc":"2.0","id":7,"result":{}}\n', [('Content-Type', 'text/event-stream')], 7)

    def test_two_complete_replies_cannot_confirm_one_request(self):
        frame = b'data: {"jsonrpc":"2.0","id":7,"result":{}}\n\n'
        with self.assertRaisesRegex(ValueError, "multiple MCP responses"):
            response_for(frame + frame, [('Content-Type', 'text/event-stream')], 7)

    def test_unrelated_json_cannot_confirm_a_call(self):
        for document in [{'id': 7, 'result': {}}, {'jsonrpc': '2.0', 'id': 8, 'result': {}},
                         {'jsonrpc': '2.0', 'id': 7, 'method': 'ping'}]:
            with self.subTest(document=document), self.assertRaisesRegex(ValueError, "missing"):
                response_for(json.dumps(document).encode(), [('Content-Type', 'application/json')], 7)
        with self.assertRaisesRegex(ValueError, "media type"):
            response_for(b'data: {}\n\n', [('Content-Type', 'text/plain')], 7)

    def test_rejects_ambiguous_response_type(self):
        with self.assertRaisesRegex(ValueError, "one Content-Type"):
            response_for(b'{}', [('Content-Type', 'application/json'), ('content-type', 'text/event-stream')], 7)

    def test_watch_receives_last_complete_event_before_reporting_truncation(self):
        for suffix in (b'data: cut', b'data: cut\n'):
            events = sse_data(ByteStream(b'data: good\n\n' + suffix), require_complete=True)
            self.assertEqual(next(events), 'good')
            with self.assertRaisesRegex(ValueError, "middle of an SSE frame"):
                next(events)

    def test_keeps_one_leading_space_and_incomplete_payloads_out_of_chat(self):
        stream = ByteStream(b'event: chat\r\ndata:  first\rdata: second\r\rdata: cut')
        self.assertEqual(list(sse_data(stream)), [' first\nsecond'])


if __name__ == "__main__":
    unittest.main()
