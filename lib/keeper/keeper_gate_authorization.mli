(** Building blocks of a Gate decision: the workspace identity every public
    call shares, the one-shot cycle grant, the audit record of an allowed
    request, the pending approval a deferred request enqueues, and the
    refusal an observe run leaves on that row. [Keeper_gate] includes this
    module. *)

open Keeper_gate_types

val canonical_base_path : string -> (string, string) result

val auto_judge_resume_failure_code_to_string :
  auto_judge_resume_failure_code -> string

val completion_rejection_of_exact_attempt :
  Keeper_approval_queue_result.exact_attempt_rejection ->
  auto_judge_completion_rejection

val completion_rejection_operator_detail :
  auto_judge_completion_rejection -> string

val status_label : Unix.process_status -> string

val authorization_source_to_string :
  authorization_source -> string

val unavailable_reason_to_string :
  unavailable_reason -> string

val decision_to_yojson : decision -> Yojson.Safe.t

val authorization_metadata :
  ?producer_metadata:Yojson.Safe.t ->
  authorization -> Yojson.Safe.t

type cycle_grant_entry =
  { approval_id : string
  ; channel : Keeper_continuation_channel.t
  }

type carried_grant_entry =
  { carried_approval_id : string
  ; consumption_audit_receipt : Keeper_approval.Audit.receipt
  ; carried_base_path : string
  ; carried_keeper_name : string
  ; carried_operation : string
  ; carried_input_fingerprint : string
  }

type cycle_grant_state =
  | Cycle_grant_available of cycle_grant_entry
  | Cycle_grant_carried of carried_grant_entry
  | Cycle_grant_consumed

type cycle_grant =
  { mutex : Cross_context_mutex.t
  ; state : cycle_grant_state Atomic.t
  }

type cycle_grant_take_result =
  | Cycle_grant_authorized of string * Keeper_approval.Audit.receipt
  | Cycle_grant_not_applicable
  | Cycle_grant_temporarily_unavailable of string * unavailable_reason

val cycle_grant_of_resolution :
  Keeper_event_queue.hitl_resolution -> cycle_grant option

(** The grant of an approval that another process read. The Gate journal says
    whether it is still unspent, so making it twice authorizes nothing twice. *)
val cycle_grant_of_approval :
  approval_id:string -> channel:Keeper_continuation_channel.t -> cycle_grant

(** What {!cycle_grant_of_approval} takes. [None] when nothing of it is left to
    spend here, or when it was already spent for one run of this process. *)
val approval_of_cycle_grant :
  cycle_grant -> (string * Keeper_continuation_channel.t) option

val take_matching_cycle_grant : cycle_grant -> request -> cycle_grant_take_result

val start_exempt :
  ?cycle_grant:cycle_grant ->
  base_path:string ->
  unit ->
  (unit, unavailable_reason) result

val cycle_grant_covers :
  cycle_grant ->
  base_path:string ->
  keeper_name:string ->
  operation:string ->
  input:Yojson.Safe.t ->
  bool

val request_turn_id : request -> int option

val record_cycle_grant_unavailable :
  base_path:string ->
  keeper_name:string ->
  operation:string ->
  ?turn_id:int ->
  ?task_id:string ->
  approval_id:string ->
  unavailable_reason ->
  unit
(** Log, audit ([Gate_grant_unavailable]) and count a one-shot grant whose
    consumption could not be recorded. *)

type carried_grant_refusal =
  | Carried_grant_already_consumed
  | Carried_grant_not_matching
  | Carried_grant_unavailable of unavailable_reason

val carried_grant_refusal_to_string : carried_grant_refusal -> string

val carry_committed_cycle_grant :
  cycle_grant ->
  base_path:string ->
  keeper_name:string ->
  operation:string ->
  input:Yojson.Safe.t ->
  ?turn_id:int ->
  ?task_id:string ->
  unit ->
  (cycle_grant, carried_grant_refusal) result

val allow :
  request ->
  authorization_source ->
  Keeper_approval.Audit.receipt list -> decision

val observe_authorization_of_failed_result :
  authorization -> unit

val audit_allow :
  request ->
  ?rule_match:Keeper_approval_queue_rules_types.rule_match ->
  ?source_approval_id:string ->
  ?decision_source:Keeper_approval_queue_rules_types.decision_source ->
  authorization_source -> Keeper_approval.Audit.receipt

val open_request :
  request ->
  (Keeper_approval_queue_result.pending_submission option,
   Keeper_approval_queue_result.storage_error)
  result
(** The approval onto which {!submit} would fold this request. *)

val submit :
  ?observation:Keeper_approval_queue_rules_types.observed_refusal ->
  ?cable_handover:Keeper_approval_queue_rules_types.cable_handover ->
  request ->
  (Keeper_approval_queue_result.pending_submission,
   Keeper_approval_queue_result.storage_error)
  result

val observed_refusal :
  refusal_kind:Keeper_approval_queue_rules_types.observed_refusal_kind ->
  status:Unix.process_status ->
  stderr:string -> Keeper_approval_queue_rules_types.observed_refusal
