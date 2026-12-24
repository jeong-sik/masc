(** Connected MCP client wire codecs. *)

val mcp_clients_path : string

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

val decode_mcp_clients :
  Yojson.Safe.t -> (mcp_clients_snapshot, string) result
(** Decode a [GET /graphql?query=...] response for
    {!Mcp_clients_graphql_query.query} via the [atdgen] reader generated from
    [mcp_clients_graphql.atd], preserving trimmed non-blank [readFailures]
    entries alongside [clients]. Fails closed on GraphQL errors, blank
    [name]/[agentType], unknown [AgentStatus] values, or invalid non-null
    RFC 3339 timestamps. *)
