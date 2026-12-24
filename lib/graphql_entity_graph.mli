(** The Goal, Task, Keeper and verification run types, which point at each other. *)

type entity_graph_types = {
  eg_goal : (Graphql_request_context.live_ctx, string, Goal_store.goal) Graphql_nodes.node_entry;
  eg_task : (Graphql_request_context.live_ctx, string, Masc_domain.task) Graphql_nodes.node_entry;
  eg_task_connection_typ :
    (Graphql_request_context.ctx, Masc_domain.task Graphql_relay_connection.connection option) Gql_field_error.Schema.typ;
  eg_verification_run :
    (Graphql_request_context.live_ctx, string, Verification_run_registry.run) Graphql_nodes.node_entry;
  eg_goal_verification_review_run :
    (Graphql_request_context.live_ctx, string, Goal_verification_run_registry.run) Graphql_nodes.node_entry;
  eg_verification_run_result_typ :
    (Graphql_request_context.ctx, [ `VerificationRunResult ]) Gql_field_error.Schema.abstract_typ;
  wrap_verification_run_result :
    Verification_run_registry.run option ->
    (Graphql_request_context.ctx, [ `VerificationRunResult ]) Gql_field_error.Schema.abstract_value;
  eg_keeper_roster_page_typ : Graphql_request_context.ctx Graphql_keepers.roster_page_typ;
  eg_keeper :
    (Graphql_request_context.live_ctx, Keeper_id.Keeper_name.t, Graphql_keepers.keeper) Graphql_nodes.node_entry;
}

val entity_graph : entity_graph_types

val goal_typ : (Graphql_request_context.ctx, Goal_store.goal option) Gql_field_error.Schema.typ

val task_typ : (Graphql_request_context.ctx, Masc_domain.task option) Gql_field_error.Schema.typ

val task_connection_typ :
  (Graphql_request_context.ctx, Masc_domain.task Graphql_relay_connection.connection option) Gql_field_error.Schema.typ

val verification_run_typ :
  (Graphql_request_context.ctx, Verification_run_registry.run option) Gql_field_error.Schema.typ

val goal_verification_review_run_typ :
  (Graphql_request_context.ctx, Goal_verification_run_registry.run option) Gql_field_error.Schema.typ

val keeper_edge : (Graphql_request_context.ctx, Graphql_keepers.keeper) Graphql_node_ref.pointed
