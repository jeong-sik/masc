(** The Keeper group type and the snapshot of the groups. *)

val keeper_group_typ :
  (Graphql_request_context.ctx, Graphql_request_context.keeper_group_row option) Gql_field_error.Schema.typ

val keeper_group_node :
  (Graphql_request_context.live_ctx, Graphql_node_ref.Keeper_group_ref.t, Graphql_request_context.keeper_group_row) Graphql_nodes.node_entry

val keeper_groups_result_typ :
  (Graphql_request_context.ctx, [ `KeeperGroupsResult ]) Gql_field_error.Schema.abstract_typ

val keeper_groups_as_snapshot :
  Graphql_request_context.keeper_groups_snapshot ->
  (Graphql_request_context.ctx, [ `KeeperGroupsResult ]) Gql_field_error.Schema.abstract_value

val keeper_groups_as_unavailable :
  string ->
  (Graphql_request_context.ctx, [ `KeeperGroupsResult ]) Gql_field_error.Schema.abstract_value
