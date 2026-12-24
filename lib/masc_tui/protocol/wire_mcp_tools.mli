(** MCP request wire codecs: listing the server's tools and calling one. *)

val mcp_rpc_path : string

val mcp_headers :
  method_:string -> ?tool_name:string -> unit -> (string * string) list
(** Required HTTP headers for stateless MCP [2026-07-28] [POST /mcp], including
    [Accept], [MCP-Protocol-Version], [Mcp-Method], and optional [Mcp-Name]. *)

val encode_mcp_tools_list_body : id:int -> Yojson.Safe.t

val encode_mcp_tools_call_body :
  id:[ `Int of int | `String of string ] -> tool_name:string ->
  arguments:Yojson.Safe.t -> Yojson.Safe.t

type mcp_tool_schema_entry = {
  name : string;
  description : string option;
  input_schema : Yojson.Safe.t;
  required_params : string list;
  param_names : string list;
}

val decode_mcp_tools_list :
  Yojson.Safe.t -> (mcp_tool_schema_entry list, string) result

type mcp_tool_call_result = {
  tool_name : string;
  is_error : bool;
  content_texts : string list;
  structured_json : Yojson.Safe.t option;
  raw_error : string option;
}

val decode_mcp_tools_call_result :
  tool_name:string -> Yojson.Safe.t -> (mcp_tool_call_result, string) result
