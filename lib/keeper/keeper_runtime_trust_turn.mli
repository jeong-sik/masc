(** Reconcile independently appended decision and receipt rows. A pair
    shares one turn only when both trace and Keeper turn numbers agree.
    The caller retains the unfiltered rows for inspection. *)

type issue =
  | Invalid_receipt_disposition
  | Invalid_decision_terminal
  | Conflicting_effect_review

val issue_to_wire : issue -> string

val effect_review :
  Keeper_turn_terminal.t -> Keeper_terminal_reason.effect_review_reason option

val next_action :
  disposition:(Keeper_execution_receipt.operator_disposition_kind
               * Keeper_execution_receipt.operator_disposition_reason) option ->
  terminal:Keeper_turn_terminal.t option ->
  string option

type t = private
  { decision : Yojson.Safe.t option
  ; receipt : Keeper_execution_receipt.observed_row option
  ; disposition :
      (Keeper_execution_receipt.operator_disposition_kind
       * Keeper_execution_receipt.operator_disposition_reason) option
  ; turn_id : int option
  ; selected_model : string option
  ; issue : issue option
  ; terminal : Keeper_turn_terminal.t option
  ; next_action : string option
  ; terminal_event : Yojson.Safe.t option
  }

val belongs_to_trace : trace_id:string -> Yojson.Safe.t -> bool
(** Accept the current trace or a legacy row without a trace field.
    Reject empty, malformed and repeated fields. *)

val select :
  trace_id:string ->
  decision:Yojson.Safe.t option ->
  receipt:Keeper_execution_receipt.observed_row option ->
  t
