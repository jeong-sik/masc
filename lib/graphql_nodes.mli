(** The Relay [Node] interface, and how a Goal, Task, Keeper, run, group or client is found by its id. *)

val loaded_of_option : 'a option -> 'a Graphql_node_ref.loaded
(** [Found], or [Hidden] for a domain id that names nothing. *)

val load_goal_node :
  Graphql_request_context.live_ctx -> Map.Make(String).key ->
  Goal_store.goal Graphql_node_ref.loaded

val load_keeper_node :
  Graphql_request_context.live_ctx -> Keeper_id.Keeper_name.t ->
  Graphql_keepers.keeper Graphql_node_ref.loaded

val load_mcp_client_node :
  Graphql_request_context.live_ctx -> string ->
  (Masc_domain.agent * Workspace.agent_source) Graphql_node_ref.loaded

val load_task_node :
  Graphql_request_context.live_ctx -> Map.Make(String).key ->
  Masc_domain.task Graphql_node_ref.loaded

val read_verification_runs :
  Graphql_request_context.live_ctx ->
  (Graphql_request_context.memoized_verification_runs, string) result

val read_keeper_groups :
  Graphql_request_context.live_ctx ->
  (Graphql_request_context.memoized_keeper_groups, string) result

val load_verification_run_node :
  Graphql_request_context.live_ctx -> Map.Make(String).key ->
  Verification_run_registry.run Graphql_node_ref.loaded

val load_keeper_group_node :
  Graphql_request_context.live_ctx -> Graphql_node_ref.Keeper_group_ref.t ->
  Graphql_request_context.keeper_group_row Graphql_node_ref.loaded

val load_goal_verification_review_run_node :
  Graphql_request_context.live_ctx -> Map.Make(String).key ->
  Goal_verification_run_registry.run Graphql_node_ref.loaded

val node_typ : (Graphql_request_context.ctx, [ `Node ]) Gql_field_error.Schema.abstract_typ

type ('reader, 'id, 'value) node_entry = {
  typ : (Graphql_request_context.ctx, 'value option) Gql_field_error.Schema.typ;
  as_node : 'value -> (Graphql_request_context.ctx, [ `Node ]) Gql_field_error.Schema.abstract_value;
  authorize : Graphql_request_context.ctx -> ('reader, Gql_field_error.t) result;
  load : 'reader -> 'id -> 'value Graphql_node_ref.loaded;
}

val make_node_entry :
  Graphql_node_ref.node_type ->
  load:(Graphql_request_context.live_ctx -> 'a -> 'b Graphql_node_ref.loaded) ->
  (Graphql_request_context.ctx, 'b option) Gql_field_error.Schema.typ ->
  (Graphql_request_context.live_ctx, 'a, 'b) node_entry
