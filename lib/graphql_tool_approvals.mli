(** Tool calls that wait for a person: held calls, late approvals, modes, the approval queue, and Gate tool events. *)

val keeper_tool_approval_typ :
  (Graphql_request_context.ctx, Keeper_tool_approval_registry.pending option) Gql_field_error.Schema.typ

type late_approval_unavailable_reason =
  | Laur_corrupt_journal
  | Laur_journal_unavailable
[@@deriving enumerate]

val keeper_late_approval_result_typ :
  (Graphql_request_context.ctx, [ `KeeperLateApprovalResult ]) Gql_field_error.Schema.abstract_typ

val late_approval_as_attempts :
  Keeper_late_approval.uncertain_attempt list ->
  (Graphql_request_context.ctx, [ `KeeperLateApprovalResult ]) Gql_field_error.Schema.abstract_value

val late_approval_as_unavailable :
  late_approval_unavailable_reason ->
  (Graphql_request_context.ctx, [ `KeeperLateApprovalResult ]) Gql_field_error.Schema.abstract_value

val visible_keeper_tool_approvals :
  Graphql_request_context.live_ctx ->
  (Keeper_tool_approval_registry.pending list, Gql_field_error.t) result

val keeper_tool_approval_node :
  (Graphql_request_context.live_ctx * (string -> bool), string, Keeper_tool_approval_registry.pending) Graphql_nodes.node_entry

type keeper_tool_approval_modes_snapshot = {
  approval_modes_overrides : (string * Keeper_tool_approval_mode.mode) list;
  approval_modes_restore_error : string option;
}

val keeper_tool_approval_modes_typ :
  (Graphql_request_context.ctx, keeper_tool_approval_modes_snapshot option) Gql_field_error.Schema.typ

val visible_keeper_tool_approval_modes :
  Graphql_request_context.live_ctx ->
  (keeper_tool_approval_modes_snapshot, Gql_field_error.t) result

val gate_tool_events_typ :
  (Graphql_request_context.ctx, Keeper_gate_tool_events.t option) Gql_field_error.Schema.typ

val gate_tool_events_window_minutes : int option -> int
