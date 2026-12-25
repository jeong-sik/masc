(** The evaluation harness's health: verdicts, calibration, gate counts, and the cached read. *)

val invalidate_harness_health_cache : ?base_path:string -> unit -> unit
(** Drop cached domain harness-health snapshots for [base_path], or for every
    workspace when omitted. Called from
    [Server_runtime_bootstrap] via {!Eval_calibration.install_written_observer}
    when verdict or human-label records are appended. *)

type harness_rail_status =
  | Hrs_healthy
  | Hrs_warning
  | Hrs_stale
  | Hrs_idle
[@@deriving enumerate]

type harness_evaluation_gate =
  | Heg_structured_tool
  | Heg_invalid_verdict
  | Heg_evaluator_unavailable
[@@deriving enumerate]

val harness_evaluation_gate_of_stored_string :
  string -> (harness_evaluation_gate, string) result

type harness_verdict_decision =
  | Hvd_approve
  | Hvd_reject
[@@deriving enumerate]

val harness_evaluation_gate_typ :
  (Graphql_request_context.ctx, harness_evaluation_gate option) Gql_field_error.Schema.typ

type harness_model_identity_unobserved_causes = {
  hmi_producer : int;
  hmi_evaluator : int;
  hmi_both : int;
}

type harness_model_identity_observation = {
  hmio_observed_verdict_count : int;
  hmio_unobserved_verdict_count : int;
  hmio_same_model_identity_count : int;
  hmio_distinct_model_identity_count : int;
  hmio_distinct_model_identity_rate : float option;
  hmio_unobserved_causes : harness_model_identity_unobserved_causes;
}

type harness_gate_count = {
  hgc_gate : harness_evaluation_gate;
  hgc_count : int;
}

type harness_calibration_stats = {
  hcs_total_verdicts : int;
  hcs_approve_count : int;
  hcs_reject_count : int;
  hcs_gate_distribution : harness_gate_count list;
  hcs_labeled_count : int;
  hcs_false_positive_count : int;
  hcs_false_negative_count : int;
  hcs_agreement_rate : float option;
  hcs_fallback_count : int;
  hcs_verdicts_with_generator_runtime : int;
  hcs_distinct_runtime_count : int;
  hcs_distinct_runtime_rate : float option;
  hcs_model_identity_observation : harness_model_identity_observation;
  hcs_recent_fallback_reasons : string list;
  hcs_unreadable_record_count : int;
}

type harness_health_overview = {
  hho_evaluator_status : harness_rail_status;
  hho_last_signal_at : float option;
  hho_stale_at : float option;
  hho_fallback_ratio : float option;
}

type harness_verdict_row = {
  hvr_timestamp : float;
  hvr_task_id : string;
  hvr_task_title : string;
  hvr_agent_name : string;
  hvr_gate : harness_evaluation_gate;
  hvr_decision : harness_verdict_decision;
  hvr_reason : string;
  hvr_evaluator_runtime : string;
  hvr_fallback_reason : string option;
  hvr_notes_hash : Agent_core_sha256.t;
}

type harness_health_snapshot = {
  hhs_generated_at : float;
  hhs_scope_note : string;
  hhs_overview : harness_health_overview;
  hhs_calibration : harness_calibration_stats;
  hhs_recent_verdicts : harness_verdict_row list;
  hhs_recent_verdicts_unreadable_count : int;
}

module Harness_health_cache_key : sig
  type t = {
    base_path : string;
    since : string option;
    until : string option;
  }

  val compare : t -> t -> int
end

module HarnessHealthCacheMap : Map.S with type key = Harness_health_cache_key.t

type cached_harness_health_entry = {
  hh_cached_at : float;
  hh_entry_id : int;
  hh_snapshot : harness_health_snapshot;
}

type harness_health_cache_state = {
  hhc_gen : int;
  hhc_entries : cached_harness_health_entry HarnessHealthCacheMap.t;
}

val harness_health_cache : harness_health_cache_state Atomic.t

val atomic_update_harness_health_cache_committed :
  (harness_health_cache_state -> harness_health_cache_state option) -> bool

val is_harness_health_entry_live : now:float -> cached_harness_health_entry -> bool

val insert_bounded_harness_health_cache :
  now:float -> Harness_health_cache_key.t -> cached_harness_health_entry ->
  cached_harness_health_entry HarnessHealthCacheMap.t ->
  cached_harness_health_entry HarnessHealthCacheMap.t

val validate_harness_health_window :
  since:string option -> until:string option -> (string option * string option, string) result

val load_harness_health_snapshot :
  ?since:string -> ?until:string -> base_path:string -> unit -> harness_health_snapshot

val harness_health_snapshot_typ :
  (Graphql_request_context.ctx, harness_health_snapshot option) Gql_field_error.Schema.typ
