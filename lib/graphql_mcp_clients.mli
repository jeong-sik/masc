(** The MCP clients signed in to the workspace. *)

type mcp_clients_snapshot = {
  mcp_generated_at : string;
  mcp_clients : (Masc_domain.agent * Workspace.agent_source) list;
  mcp_read_failures : string list;
}

val mcp_client_node :
  (Graphql_request_context.live_ctx, string, Masc_domain.agent * Workspace.agent_source) Graphql_nodes.node_entry

val mcp_clients_snapshot_typ :
  (Graphql_request_context.ctx, mcp_clients_snapshot option) Gql_field_error.Schema.typ
