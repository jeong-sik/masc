(** What a Keeper has recorded: tool calls and their statistics, turn records, checkpoints, metrics, and failed turns. *)

val keeper_tool_stats_typ :
  (Graphql_request_context.ctx, Keeper_tool_stats.t option) Gql_field_error.Schema.typ

type keeper_turn_records =
  { keeper : string
  ; skipped_rows : int
  ; records : Turn_record.t list
  }

val keeper_turn_records_typ :
  (Graphql_request_context.ctx, keeper_turn_records option) Gql_field_error.Schema.typ

type keeper_checkpoints =
  { keeper : string
  ; inventory : Keeper_checkpoint_inventory.t
  }

val keeper_checkpoints_typ :
  (Graphql_request_context.ctx, keeper_checkpoints option) Gql_field_error.Schema.typ

type keeper_metrics =
  { keeper : string
  ; metrics : Keeper_metrics_window.read
  }

val keeper_metrics_typ :
  (Graphql_request_context.ctx, keeper_metrics option) Gql_field_error.Schema.typ

val keeper_tool_call_typ :
  (Graphql_request_context.ctx, Keeper_tool_call_view.row option) Gql_field_error.Schema.typ

val keeper_tool_calls_typ :
  (Graphql_request_context.ctx, Keeper_tool_call_view.page option) Gql_field_error.Schema.typ

val keeper_tool_call_window_typ :
  (Graphql_request_context.ctx, Keeper_tool_call_window.t option) Gql_field_error.Schema.typ

val keeper_turn_tool_calls_typ :
  (Graphql_request_context.ctx, Keeper_tool_call_window.turn option) Gql_field_error.Schema.typ

type keeper_failed_turns_answer = {
  failed_turns_window_start : float;
  failed_turns_rows : Keeper_failed_turns.row list;  (** Newest first. *)
  failed_turns_unreadable_rows : int;
  failed_turns_without_cause : int;
  failed_turns_pulse_failed : int;
  failed_turns_known_since : (string * float) list;
  failed_turns_hidden_keepers : int;
}

val keeper_failed_turns_typ :
  (Graphql_request_context.ctx, keeper_failed_turns_answer option) Gql_field_error.Schema.typ

val read_keeper_failed_turns :
  Graphql_request_context.live_ctx -> string list ->
  (keeper_failed_turns_answer, Gql_field_error.t) result
