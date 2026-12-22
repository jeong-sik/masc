module S = Mcp_protocol.Mcp_types

(* Generic_client issues integer ids. The sign makes min_int the widest.
   Stdio_transport writes compact JSON followed by a newline. *)
let bytes ?(id = Mcp_protocol.Jsonrpc.Int min_int) result =
  let line = Mcp_protocol.Jsonrpc.make_response_json
    ~id ~result:(S.tool_result_to_yojson result) in
  String.length (Yojson.Safe.to_string line) + 1

let structured_overhead =
  let payload = `Null in
  let result : S.tool_result =
    { content = []; is_error = Some false; structured_content = Some payload; _meta = None } in
  bytes result - String.length (Yojson.Safe.to_string payload)

let structured_payload_limit ~max_reply_bytes = max_reply_bytes - structured_overhead
