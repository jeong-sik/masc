; MCP subscriptions/listen over HTTP/1.1, on in-memory httpun
; connections: the acknowledgement comes first and notifications follow, and a
; client that stops reading holds up no other subscription and ends at the
; stall bound, a client that falls behind gets a cancellation, and a
; subscription the server ends gets its cancellation and completion result.

(test
 (name test_server_mcp_listen_stream)
 (modules test_server_mcp_listen_stream)
 (libraries masc masc_server masc.mcp_transport_protocol alcotest eio eio.mock httpun bigstringaf str))
