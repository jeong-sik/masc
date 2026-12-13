(** Strict operator command for recovering one owned Task to [Todo], or
    reconciling one repair-required verifier original of an
    [AwaitingVerification] Task so verification can continue cleanly.

    Both modes are explicit compare-and-set operations over the observed
    backlog version and persisted assignee (plus [expected_verification_id]
    for verification reconciliation). Neither performs liveness or elapsed-time
    inference. *)

val result_schema : string
val verification_reconciliation_result_schema : string

type mode =
  | Recover_owned_to_todo
  | Reconcile_verification of { expected_verification_id : string }

type t =
  { task_id : string
  ; expected_assignee : string
  ; expected_version : int
  ; reason : string
  ; mode : mode
  }

type execution_result =
  | Recovered_to_todo of Workspace.operator_task_recovery_result
  | Reconciled_verification of Completion_authority_agent.operator_reconciliation_result

type input_error =
  | Object_required of string
  | Duplicate_fields of string list
  | Unsupported_fields of string list
  | Missing_fields of string list
  | Invalid_field of
      { field : string
      ; expectation : string
      }

val input_error_to_string : input_error -> string
val input_error_to_json : input_error -> Yojson.Safe.t
val parse_tool_command : Yojson.Safe.t -> (t, input_error) result

val execute :
  Workspace.config ->
  actor:string ->
  t ->
  execution_result Masc_domain.masc_result

val audit :
  Workspace.config ->
  actor:string ->
  t ->
  outcome:Audit_log.outcome ->
  (unit, string) result

val audit_json : (unit, string) result -> Yojson.Safe.t

val success_json :
  audit:Yojson.Safe.t ->
  post_commit_errors:string list ->
  t ->
  execution_result ->
  Yojson.Safe.t

val mutation_error_json :
  audit:Yojson.Safe.t -> Masc_domain.masc_error -> Yojson.Safe.t
