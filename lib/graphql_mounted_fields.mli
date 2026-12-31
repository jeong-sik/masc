(** Root fields and Nodes whose types live in a module of their own, given this API's request context and permission check. *)

(** {1 Request entry points} *)

val with_lane_cover_generator_for_test :
  is_available:(unit -> bool) ->
  generate:
    (base_path:string -> prompt:string -> (Agent_core_sha256.t * string, string) result) ->
  (unit -> 'a) ->
  'a
(** Temporarily override the Patchbay lane cover image generator for offline
    tests, restoring the previous override via [Fun.protect]. *)

val runtime_observables_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val board_hearth_typ :
  (Graphql_request_context.ctx, (string * int) option) Gql_field_error.Schema.typ

val read_board_hearths :
  Graphql_request_context.live_ctx -> ((string * int) list, Gql_field_error.t) result

val tool_series_types : Graphql_request_context.ctx Graphql_tool_series.types

val patchbay_mutation_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val patchbay_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val keeper_identity_connections_field :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val keeper_addon_subscriptions_field :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val dashboard_shell_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val host_disk_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val keeper_cleanup_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val shared_storage_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val storage_mutation_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val storage_candidate_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val web_push_mutation_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val web_push_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val global_search_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val turn_diagnostics_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val board_bundle : Graphql_request_context.ctx Graphql_board.bundle

val board_mutation_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val board_post_memories_field : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val gate_bundle : Graphql_request_context.ctx Graphql_gate.bundle

val published_artifacts_bundle : Graphql_request_context.ctx Graphql_published_artifacts.bundle

val dashboard_gate_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val keepers_query_fields : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val sandboxes_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val candle_query_fields : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val runtime_tools_usage_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val logs_and_keeper_memory_bundle :
  Graphql_request_context.ctx Graphql_logs_and_keeper_memory.bundle

val ops_core_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val goal_mutation_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val lane_addons_bundle : Graphql_request_context.ctx Graphql_lane_addons.bundle

val merged_activity_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val connector_turns_bundle : Graphql_request_context.ctx Graphql_connector_turns.bundle

val wiki_bundle : Graphql_request_context.ctx Graphql_wiki.bundle

val save_world_memory_review : (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val world_memory_and_skills_fields :
  Graphql_request_context.ctx Graphql_world_memory_and_skills.fields

val world_constitution_field :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val memory_diff_query_fields :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field list

val refetch_node :
  Graphql_request_context.ctx -> Graphql_node_ref.node_ref ->
  ((Graphql_request_context.ctx, [ `Node ]) Gql_field_error.Schema.abstract_value option, Gql_field_error.t) result

val models_metrics_query_field :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field

val runtime_resolved_query_field :
  (Graphql_request_context.ctx, unit) Gql_field_error.Schema.field
