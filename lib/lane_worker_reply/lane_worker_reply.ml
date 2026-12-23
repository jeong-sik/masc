module S = Mcp_protocol.Mcp_types

let text ?structured ?meta ~is_error text : S.tool_result =
  { content = [ S.TextContent { type_ = "text"; text; annotations = None } ];
    is_error = Some is_error; structured_content = structured; _meta = meta }

(* Generic_client issues integer ids. The sign makes min_int the widest.
   Stdio_transport writes compact JSON followed by a newline. *)
let widest_host_id = min_int

let bytes ?(id = Mcp_protocol.Jsonrpc.Int widest_host_id) result =
  let line = Mcp_protocol.Jsonrpc.make_response_json
    ~id ~result:(S.tool_result_to_yojson result) in
  String.length (Yojson.Safe.to_string line) + 1

let structured_overhead =
  let payload = `Null in
  let result : S.tool_result =
    { content = []; is_error = Some false; structured_content = Some payload; _meta = None } in
  bytes result - String.length (Yojson.Safe.to_string payload)

let structured_payload_limit ~max_reply_bytes = max_reply_bytes - structured_overhead
