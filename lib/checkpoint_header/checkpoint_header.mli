(** O(1) Checkpoint Header, Incremental Resume Delta Cursor, and SHA-256
    Content-Digest Refresh Gate.

    Eliminates three empirical File I/O & wire bottlenecks observed in the live
    MASC fleet:
    1. TUI `next-request` forecast reading multi-megabyte (`83 MB`) checkpoints
       by projecting a strict `<= 4096`-byte `turn_head_summary`.
    2. Repeated full-history resume serialization (`23.9 GB/day` leak) by
       slicing only unacknowledged `turn_frame` deltas over a rolling SHA-256
       chain cursor.
    3. Redundant source refreshes (`28,029` `unchanged_source_refreshes`) via a
       deterministic SHA-256 `digest_gate`. *)

val max_wire_bytes : int

val sha256_hex : string -> string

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
  (turn_head_summary, string) result

val encode_head_summary_wire : turn_head_summary -> (string, string) result
val decode_head_summary_wire : string -> (turn_head_summary, string) result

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

type gate_entry = {
  source_id : string;
  last_sha256 : string;
  observed_seq : int;
  skipped_unchanged_count : int;
}

type gate_decision =
  | Changed_admit of {
      previous_sha256 : string option;
      current_sha256 : string;
      updated_entry : gate_entry;
    }
  | Unchanged_skip of {
      current_sha256 : string;
      updated_entry : gate_entry;
    }

val evaluate_source_payload :
  entry:gate_entry option ->
  source_id:string ->
  observed_seq:int ->
  payload:string ->
  gate_decision

val turn_head_summary_to_yojson : turn_head_summary -> Yojson.Safe.t
val request_forecast_to_yojson : request_forecast -> Yojson.Safe.t
val delta_slice_to_yojson : delta_slice -> Yojson.Safe.t
val gate_decision_to_yojson : gate_decision -> Yojson.Safe.t
