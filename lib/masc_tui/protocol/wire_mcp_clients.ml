open Json_decode_fields
open Wire_common
open Result.Syntax

let mcp_clients_path = Mcp_clients_graphql_query.get_path

type mcp_client_row = {
  name : string;
  agent_type : string;
  keeper_name : string option;
  keeper_id : string option;
  status : string;
  current_task : string option;
  session_bound_at_unix : float option;
  last_seen_unix : float option;
  capabilities : string list;
}

type mcp_clients_snapshot = {
  clients : mcp_client_row list;
  read_failures : string list;
}

let require_nonblank_client_field field s =
  let trimmed = String.trim s in
  if String.equal trimmed "" then
    Error (Printf.sprintf "mcp_client.%s must not be blank" field)
  else Ok trimmed

let map_graphql_agent_status : Mcp_clients_graphql_t.agent_status -> string =
  function
  | Mcp_clients_graphql_t.ACTIVE -> "active"
  | Mcp_clients_graphql_t.BUSY -> "busy"
  | Mcp_clients_graphql_t.LISTENING -> "listening"
  | Mcp_clients_graphql_t.INACTIVE -> "inactive"

let parse_optional_client_timestamp field = function
  | None -> Ok None
  | Some s ->
      let trimmed = String.trim s in
      if String.equal trimmed "" then
        Error (Printf.sprintf "mcp_client.%s must not be blank" field)
      else
        let* ts = parse_rfc3339_unix trimmed in
        Ok (Some ts)

let map_graphql_mcp_client (row : Mcp_clients_graphql_t.mcp_client) =
  let* name = require_nonblank_client_field "name" row.name in
  let* agent_type = require_nonblank_client_field "agentType" row.agent_type in
  let* session_bound_at_unix =
    parse_optional_client_timestamp "sessionBoundAt" row.session_bound_at
  in
  let* last_seen_unix =
    parse_optional_client_timestamp "lastSeen" row.last_seen
  in
  Ok
    {
      name;
      agent_type;
      keeper_name = nonblank_opt_str row.keeper_name;
      keeper_id = nonblank_opt_str row.keeper_id;
      status = map_graphql_agent_status row.status;
      current_task = nonblank_opt_str row.current_task;
      session_bound_at_unix;
      last_seen_unix;
      capabilities = row.capabilities;
    }

let decode_mcp_clients json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Mcp_clients_graphql_t.query_root) =
    try
      Ok
        (Mcp_clients_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("mcpClients GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("mcpClients GraphQL JSON error: " ^ msg)
  in
  let snap = root.Mcp_clients_graphql_t.mcp_clients in
  let read_failures =
    List.filter_map
      (fun raw ->
        let trimmed = String.trim raw in
        if String.equal trimmed "" then None else Some trimmed)
      snap.Mcp_clients_graphql_t.read_failures
  in
  let* clients =
    decode_list "mcpClients.clients" map_graphql_mcp_client
      snap.Mcp_clients_graphql_t.clients
  in
  Ok { clients; read_failures }
