(** What runtime.toml sets and how it resolves: defaults, runtimes, lanes, assignments, parameters, and the TUI's preferences. *)

val runtime_config_raw_typ :
  (Graphql_request_context.ctx, Runtime_config_projection.config_observation option) Gql_field_error.Schema.typ

val runtime_credential_state_typ :
  (Graphql_request_context.ctx, Runtime_credential_state.t option) Gql_field_error.Schema.typ

val runtime_standing_typ :
  (Graphql_request_context.ctx, Runtime_standing.standing option) Gql_field_error.Schema.typ

val model_types : Graphql_request_context.ctx Graphql_models.types

type runtime_resolved_snapshot =
  { rr_generated_at : string
  ; rr_view : Runtime_resolved_view.t
  }

val runtime_resolved_typ :
  (Graphql_request_context.ctx, runtime_resolved_snapshot option) Gql_field_error.Schema.typ

type runtime_param_row =
  string * Yojson.Safe.t * Yojson.Safe.t * bool * Runtime_params.param_meta option

val runtime_param_typ :
  (Graphql_request_context.ctx, runtime_param_row option) Gql_field_error.Schema.typ

val tui_preferences_typ :
  (Graphql_request_context.ctx, Tui_preference.settings option) Gql_field_error.Schema.typ
