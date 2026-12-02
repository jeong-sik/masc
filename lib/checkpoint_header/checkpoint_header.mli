(** O(1) Checkpoint Header, Torn-Write Body Reconciliation, Incremental Resume
    Delta Cursor, and Two-Phase SHA-256 Source Digest Gate. *)

val max_wire_bytes : int

val sha256_hex : string -> string

type wire_error =
  | Wire_exceeds_max_bytes of {
      actual_bytes : int;
      max_bytes : int;
    }
  | Malformed_wire_json of string
  | Unsupported_schema_version of int
  | Invalid_summary_field of string

val wire_error_to_string : wire_error -> string

type turn_head_summary = {
  schema_version : int;
  keeper_id : string;
  corporation_id : string option;
  turn_seq : int;
  checkpoint_sha256 : string;
  checkpoint_bytes : int;
  carried_message_count : int;
  estimated_prompt_tokens : int;
  context_window_tokens : int;
  tool_schema_bytes : int;
  memory_recall_bytes : int;
  resolved_model_id : string;
  tail_preview : string;
}

type body_reconciliation =
  | Header_verified_against_body
  | Header_body_mismatch_rescan_required of {
      expected_sha256 : string;
      actual_sha256 : string;
      expected_bytes : int;
      actual_bytes : int;
    }

val reconcile_head_with_body :
  turn_head_summary ->
  body_blob:string ->
  body_reconciliation

type pressure_source =
  | Tool_schema_pressure
  | Memory_recall_pressure
  | Transcript_history_pressure
  | Balanced_budget

type request_forecast = {
  utilization_bps : int;
  dominant_pressure : pressure_source;
  should_compact_before_turn : bool;
  headroom_tokens : int;
}

val build_head_summary :
  keeper_id:string ->
  corporation_id:string option ->
  turn_seq:int ->
  checkpoint_sha256:string ->
  checkpoint_bytes:int ->
  carried_message_count:int ->
  estimated_prompt_tokens:int ->
  context_window_tokens:int ->
  tool_schema_bytes:int ->
  memory_recall_bytes:int ->
  resolved_model_id:string ->
  raw_tail_preview:string ->
  (turn_head_summary, wire_error) result

val encode_head_summary_wire : turn_head_summary -> (string, wire_error) result
val decode_head_summary_wire : string -> (turn_head_summary, wire_error) result

val forecast_next_request :
  compaction_threshold_bps:int ->
  turn_head_summary ->
  request_forecast

type turn_frame = {
  seq : int;
  role : string;
  payload_bytes : int;
  frame_sha256 : string;
  content : string;
}

type delta_cursor = {
  session_id : string;
  acked_seq : int;
  rolling_chain_sha256 : string;
}

type delta_slice =
  | Incremental_append of {
      from_seq_exclusive : int;
      to_seq_inclusive : int;
      frames : turn_frame list;
      new_cursor : delta_cursor;
      wire_bytes_saved : int;
    }
  | Cursor_diverged_full_resync of {
      reason : string;
      frames : turn_frame list;
      reset_cursor : delta_cursor;
    }

val make_turn_frame : seq:int -> role:string -> content:string -> turn_frame

val slice_resume_delta :
  session_id:string ->
  cursor:delta_cursor option ->
  history:turn_frame list ->
  delta_slice

(** Two-phase source digest cursor obeying [failure_keeps_evidence]:
    [probe_source_payload] never marks an observation settled before delivery;
    only [commit_source_wake] advances [settled_sha256], while
    [record_source_delivery_failure] keeps [Pending_retry] so maintenance pulse
    wakes the consumer again even when the source file itself has not changed. *)
type source_delivery_state =
  | Settled
  | Pending_retry of { failed_reason : string }

type gate_entry = {
  source_id : string;
  last_sha256 : string;
  observed_seq : int;
  skipped_unchanged_count : int;
  delivery_state : source_delivery_state;
}

type pending_source_wake = {
  source_id : string;
  candidate_sha256 : string;
  observed_seq : int;
  prior_skipped_count : int;
}

type probe_decision =
  | Probe_wake_changed of {
      previous_sha256 : string option;
      pending : pending_source_wake;
    }
  | Probe_wake_retry_failed_delivery of {
      failed_reason : string;
      pending : pending_source_wake;
    }
  | Probe_skip_unchanged_settled of {
      current_sha256 : string;
      updated_entry : gate_entry;
    }

val probe_source_payload :
  entry:gate_entry option ->
  source_id:string ->
  observed_seq:int ->
  payload:string ->
  probe_decision

val commit_source_wake : pending_source_wake -> gate_entry

val record_source_delivery_failure :
  pending_source_wake ->
  failed_reason:string ->
  gate_entry

val turn_head_summary_to_yojson : turn_head_summary -> Yojson.Safe.t
val request_forecast_to_yojson : request_forecast -> Yojson.Safe.t
val delta_slice_to_yojson : delta_slice -> Yojson.Safe.t
val gate_entry_to_yojson : gate_entry -> Yojson.Safe.t
