module S = Mcp_protocol.Mcp_types

let text_result ?structured ~is_error text : S.tool_result =
  { content = [ S.TextContent { type_ = "text"; text; annotations = None } ];
    is_error = Some is_error; structured_content = structured; _meta = None }

let listing requests =
  text_result ~structured:(`Assoc [ "requests", `List requests ]) ~is_error:false
    (Printf.sprintf "%d host requests" (List.length requests))

(* The largest JSON-RPC id the host sends, so a measured reply is an upper bound. *)
let widest_id = `Intlit "9007199254740992"

let bytes result =
  let line = `Assoc [ "jsonrpc", `String "2.0"; "id", widest_id; "result", S.tool_result_to_yojson result ] in
  String.length (Yojson.Safe.to_string line) + 1
