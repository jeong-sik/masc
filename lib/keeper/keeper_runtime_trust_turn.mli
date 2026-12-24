(** Reconcile independently appended decision and receipt rows. A pair
    shares one turn only when both trace and Keeper turn numbers agree.
    The caller retains the unfiltered rows for inspection. *)

val latest_activity :
  config:Workspace.config -> keeper_name:string -> (float * int option) option
(** Time of the latest turn or tool call recorded by this Keeper.
    Only a turn can supply a Keeper turn ID. Shares the read that supplies
    {!latest_decision_json}. *)

val latest_decision_result :
  config:Workspace.config -> keeper_name:string ->
  (Yojson.Safe.t option, Keeper_memory_recall_exn_class.t) result
(** The newest turn decision within the last
    [Keeper_row_facts.decision_window_lines] lines and
    [Keeper_row_facts.decision_window_bytes] bytes of the Keeper's decision
    record, read from the file. [Ok None] when the window holds no such row
    or there is no file ([ENOENT]); an [Error] when the file could not be
    read. A row passed over (not JSON, or not an object) is reported as a
    read drop. Other event kinds do not represent completed turns and are skipped. *)

type decision_read = (Yojson.Safe.t option, Keeper_memory_recall_exn_class.t) result

val observe_decision : config:Workspace.config -> keeper_name:string -> decision_read
(** Kept read for the live projection. A failed read is distinct from an
    empty store and is never kept. *)

val latest_decision_json :
  config:Workspace.config -> keeper_name:string -> Yojson.Safe.t option
(** The decision row the trust snapshot shows: {!latest_decision_result}
    through the row kept in memory ([Keeper_row_facts.newest_decision]). In
    the process that writes the record the file is read once and the
    record's writer moves the kept row after that; any other process reads
    the file every time. A read that fails is reported and answers [None],
    and nothing is kept. *)

type issue =
  | Invalid_receipt_disposition
  | Invalid_decision_terminal
  | Conflicting_effect_review
  | Store_unreadable of [ `Decision | `Receipt | `Both ]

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
  ; terminal_event : (observed_at_unix:float -> Yojson.Safe.t) option
      (** The event of [terminal]. The caller says when it reads the turn, which
          dates the event if its row holds no readable time. *)
  }

val select :
  trace_id:string ->
  actions:Keeper_execution_receipt.operator_actions ->
  decision:decision_read ->
  receipt:Keeper_execution_receipt.latest_observation ->
  t

val supported_disposition :
  issue option ->
  Keeper_execution_receipt.operator_disposition option ->
  Keeper_execution_receipt.operator_disposition option
(** Retain independently verified interventions on an incomplete turn. *)

val select_actions :
  failure:Keeper_execution_receipt.failure_standing ->
  t -> Keeper_execution_receipt.operator_actions -> Keeper_execution_receipt.operator_actions
(** Apply exactly the selected rows to the roster, status and composite actions. *)
