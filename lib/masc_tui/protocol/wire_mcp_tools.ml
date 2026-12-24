open Json_decode_fields
open Wire_common
open Result.Syntax

let mcp_rpc_path = "/mcp"
let mcp_protocol_version = Mcp_transport_protocol.protocol_version_2026_07_28

let mcp_headers ~method_ ?tool_name () =
  let base =
    [
      ("Accept", "application/json, text/event-stream");
      ("MCP-Protocol-Version", mcp_protocol_version);
      ("Mcp-Method", String.trim method_);
    ]
  in
  match tool_name with
  | Some name when not (String.equal (String.trim name) "") ->
      base @ [ ("Mcp-Name", Mcp_transport_protocol.encode_header_value (String.trim name)) ]
  | Some _ | None -> base

let mcp_request_meta_json () =
  `Assoc
    [
      ("io.modelcontextprotocol/protocolVersion", `String mcp_protocol_version);
      ("io.modelcontextprotocol/clientCapabilities", `Assoc []);
    ]

let encode_mcp_tools_list_body ~id =
  `Assoc
    [
      ("jsonrpc", `String "2.0");
      ("id", `Int id);
      ("method", `String "tools/list");
      ("params", `Assoc [ ("_meta", mcp_request_meta_json ()) ]);
    ]

let encode_mcp_tools_call_body ~id ~tool_name ~arguments =
  `Assoc
    [
      ("jsonrpc", `String "2.0");
      ("id", (id :> Yojson.Safe.t));
      ("method", `String "tools/call");
      ( "params",
        `Assoc
          [
            ("name", `String (String.trim tool_name));
            ("arguments", arguments);
            ("_meta", mcp_request_meta_json ());
          ] );
    ]

type mcp_tool_schema_entry = {
  name : string;
  description : string option;
  input_schema : Yojson.Safe.t;
  required_params : string list;
  param_names : string list;
}

let decode_mcp_tool_schema_entry json =
  let* name = required_nonblank_string json "name" in
  let* description = optional_nonblank_string json "description" in
  let input_schema =
    if has_field json "inputSchema" then member "inputSchema" json
    else `Assoc []
  in
  let* required_params =
    match input_schema with
    | `Assoc _ -> optional_string_list input_schema "required"
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        Ok []
  in
  let param_names =
    match input_schema with
    | `Assoc _ -> (
        match member "properties" input_schema with
        | `Assoc props -> List.map fst props
        | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _
          ->
            [])
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        []
  in
  Ok { name; description; input_schema; required_params; param_names }

let extract_jsonrpc_error_opt json =
  match optional_object_field json "error" with
  | Ok (Some err_obj) ->
      let code =
        match optional_int_field err_obj "code" with
        | Ok (Some c) -> Printf.sprintf "[%d] " c
        | Ok None | Error _ -> ""
      in
      let msg =
        match optional_nonblank_string err_obj "message" with
        | Ok (Some m) -> m
        | Ok None | Error _ -> Yojson.Safe.to_string err_obj
      in
      Some (code ^ msg)
  | Ok None | Error _ -> None

let decode_mcp_tools_list json =
  match extract_jsonrpc_error_opt json with
  | Some err -> Error ("MCP tools/list error: " ^ err)
  | None ->
      let* res = required_object_field json "result" in
      let* items = required_list_field res "tools" in
      decode_list "tools" decode_mcp_tool_schema_entry items

type mcp_tool_call_result = {
  tool_name : string;
  is_error : bool;
  content_texts : string list;
  structured_json : Yojson.Safe.t option;
  raw_error : string option;
}

let decode_mcp_tools_call_result ~tool_name json =
  match extract_jsonrpc_error_opt json with
  | Some err ->
      Ok
        {
          tool_name;
          is_error = true;
          content_texts = [];
          structured_json = None;
          raw_error = Some err;
        }
  | None ->
      let* res = required_object_field json "result" in
      let is_error =
        match optional_bool_field res "isError" with
        | Ok (Some b) -> b
        | Ok None | Error _ -> false
      in
      let* content_items = optional_list_field res "content" in
      let content_texts =
        List.filter_map
          (function
            | `Assoc _ as c -> (
                match optional_string_field c "text" with
                | Ok (Some t) -> Some t
                | Ok None | Error _ -> Some (Yojson.Safe.to_string c))
            | `String s -> Some s
            | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `List _ -> None)
          content_items
      in
      let structured_json =
        if has_field res "structuredContent" then
          match member "structuredContent" res with
          | `Null -> None
          | v -> Some v
        else None
      in
      Ok
        {
          tool_name;
          is_error;
          content_texts;
          structured_json;
          raw_error = None;
        }
