(** Decisions from provider-reported limits. This module holds no account state. *)

open Runtime_provider_usage_types

val reset_for_routing : int option -> int option
val gates_model_calls : window -> bool
val window_is_spent : window -> bool

type scope_room =
  | No_gating_window
  | Groups_incomplete
  | Room_left
  | Spent_until of float
  | Spent_without_reset

type gate_coverage =
  | One_spent_window_refuses
  | Every_window_must_be_spent
  | Every_model_group_must_be_spent

val gate_coverage : source -> gate_coverage option
val scope_room : coverage:gate_coverage -> now:float -> recorded list -> scope_room
(** A refusal or room inferred from a complete report requires coverage of all
    alternatives. An unknown reset stays unknown. *)

val pool_reset :
  now:float -> usage:scope_state -> Runtime_schema.Antigravity_pool.t -> float option
(** The latest dated reset of a spent window of the selected model pool.
    A missing or undated window cannot erase another window's reset. *)

module Refusal : sig
  type t =
    | Spent_until of float
    | Spent_without_reset
    | No_window_spent

  val of_report : report -> t
  (** After a refusal that did not identify the limit, take the first
      reopening among spent limits only. The caller checks the resulting
      date against observation time. *)
end

val every_limit_has_room : report -> bool
(** Whether this one answer lists every limit of the account and none is
    spent. Only the Codex read is such an answer without a {!gate_coverage}. *)
