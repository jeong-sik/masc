(** Turn record wire codecs: records, provider input, cache outcome, transcript, and flow. *)

(** {1 Endpoint Builders} *)

val keeper_turn_records_path :
  keeper:string -> ?limit:int -> ?turn_ref:string -> unit -> string

val keeper_provider_input_path : keeper:string -> turn_ref:string -> string

val keeper_provider_input_part_path :
  keeper:string -> turn_ref:string -> index:int -> string

val keeper_cache_outcome_path : keeper:string -> turn_ref:string -> string
val keeper_turn_transcript_path : keeper:string -> turn_ref:string -> string
val keeper_turn_flow_path :
  keeper:string -> trace_id:string -> turn_id:int -> ?cursor:string -> ?limit:int -> unit -> string

(** {1 Turn Records ([GET /api/v1/keepers/:name/turn-records])} *)

type turn_block_diff = {
  added : Turn_record.prompt_block list;
  removed : Turn_record.prompt_block list;
  changed : (Turn_record.prompt_block * Turn_record.prompt_block) list;
}

type turn_record_entry = {
  record : Turn_record.t;
  diff_vs_prev : turn_block_diff option;
}

type memory_os_fact_item = {
  memory_id : string;
  claim : string;
  category : string;
  first_seen : float;
  current : bool;
}

type memory_os_change = {
  added : memory_os_fact_item list;
  removed : memory_os_fact_item list;
  retained : int;
  invalidated_count : int;
}

type memory_os_turn_snapshot = {
  recall_enabled : bool;
  revision : int;
  updated_at : float option;
  update_source_kind : string option;
  update_source_trace_id : string option;
  facts_shown : int;
  facts_current : int;
  facts : memory_os_fact_item list;
  change : memory_os_change;
  read_errors : string list;
}

type turn_records_page = {
  keeper : string;
  count : int;
  skipped_rows : int;
  health : string option;
  stale_reason : string option;
  live_turn_in_progress : bool;
  memory_os : memory_os_turn_snapshot option;
  entries : turn_record_entry list; (** Newest-first after decoding. *)
}

val decode_turn_records : Yojson.Safe.t -> (turn_records_page, string) result

(** {1 Provider Input Snapshot ([/provider-input] & [/provider-input/part])} *)

type provider_part_kind =
  | Part_system_prompt
  | Part_message of { role : string }
  | Part_tool_schema of { name : string }

type provider_input_part = {
  part_index : int;
  part_kind : provider_part_kind;
  part_bytes : int;
  part_sha256 : Agent_core_sha256.t;
}

type provider_input_manifest = {
  keeper : string;
  trace_id : string;
  absolute_turn : int;
  turn_ref : string;
  runtime_profile : string;
  captured_at_unix : float;
  wire_body_bytes : int option;
  wire_endpoint : string option;
  wire_phase : string option;
  wire_capture_id : string option;
  wire_provider : string option;
  wire_model : string option;
  wire_http_codec : string option;
  wire_stream : bool option;
  wire_body_sha256 : string option;
  parts : provider_input_part list;
}

type provider_input_part_content = {
  keeper : string;
  turn_ref : string;
  part : provider_input_part;
  text : string;
}

val equal_provider_input_part : provider_input_part -> provider_input_part -> bool
(** A repeated preparation may reuse the same turn and part number. The role
    or schema name, length and digest must still describe the selected part. *)

val decode_provider_input_manifest :
  Yojson.Safe.t -> (provider_input_manifest, string) result

val decode_provider_input_part :
  Yojson.Safe.t -> (provider_input_part_content, string) result

type provider_input_manifest_read =
  | Provider_input_manifest_ready of provider_input_manifest
  | Provider_input_manifest_not_found of string
  | Provider_input_manifest_unavailable of string

val decode_provider_input_manifest_read :
  ?keeper:string ->
  ?turn_ref:string ->
  Yojson.Safe.t ->
  (provider_input_manifest_read, string) result

type provider_input_part_read =
  | Provider_input_part_ready of provider_input_part_content
  | Provider_input_part_invalid_index of string
  | Provider_input_part_not_found of string
  | Provider_input_part_unavailable of string

val decode_provider_input_part_read :
  ?keeper:string ->
  ?turn_ref:string ->
  Yojson.Safe.t ->
  (provider_input_part_read, string) result

(** {1 Cache Outcome ([/cache-outcome])} *)

val decode_cache_outcome :
  Yojson.Safe.t -> (Keeper_cache_outcome_reading.reading, string) result

type cache_outcome_error_code =
  | Cache_outcome_unknown_keeper
  | Cache_outcome_meta_unavailable
  | Cache_outcome_ledger_unreadable

type cache_outcome_read =
  | Cache_outcome_ready of Keeper_cache_outcome_reading.reading
  | Cache_outcome_error of {
      code : cache_outcome_error_code;
      message : string;
    }

val decode_cache_outcome_read :
  ?keeper:string ->
  ?turn_ref:string ->
  Yojson.Safe.t ->
  (cache_outcome_read, string) result

(** {1 Turn Transcript ([/turn-transcript])} *)

type transcript_line = {
  role : string;
  content : string;
  ts_unix : float;
}

type turn_transcript = {
  keeper : string;
  turn_ref : string;
  found : bool;
  user : transcript_line list;
  assistant : transcript_line list;
}

val decode_turn_transcript : Yojson.Safe.t -> (turn_transcript, string) result

type turn_transcript_read =
  | Turn_transcript_ready of turn_transcript
  | Turn_transcript_unavailable of string

val decode_turn_transcript_read :
  ?keeper:string ->
  ?turn_ref:string ->
  Yojson.Safe.t ->
  (turn_transcript_read, string) result

(** {1 The flow of one turn} *)

type turn_intake_source = {
  stimulus_id : string;
  source_kind : string option;
  snapshot_ref : string;
  admitted_revision : string;
  first_admitted_at : float option;
}

type turn_intake_state =
  | Intake_observed of {
      channel : string option;
      sources : turn_intake_source list;
    }
  | Intake_not_recorded of string
  | Intake_unavailable of string
  | Intake_ambiguous of int

type turn_source_receipt = {
  transition_id : string;
  event_id : string;
  applied_at : float;
  kind : string;
}

type turn_source_outcome = {
  stimulus_id : string;
  snapshot_ref : string;
  admitted_revision : string;
  receipts : turn_source_receipt list;
}

type turn_source_outcomes =
  | Outcomes_observed of {
      observed_at : float;
      coverage_state : string;
      rows_inspected : int;
      sources : turn_source_outcome list;
    }
  | Outcomes_unavailable of string

type turn_flow_status =
  | Flow_ok of string
  | Flow_failed of string
  | Flow_active of string

val turn_flow_status_of_string : string -> turn_flow_status
val turn_flow_status_to_string : turn_flow_status -> string

type turn_flow_event = {
  event : string;
  status : turn_flow_status;
  runtime_id : string option;
  routing_action : string option;
  routing_reason : string option;
}

type turn_flow = {
  keeper : string;
  trace_id : string;
  turn_id : int;
  intake : turn_intake_state;
  outcomes : turn_source_outcomes;
  older_cursor : string option;
  events : turn_flow_event list;
}

val decode_turn_flow :
  keeper:string ->
  trace_id:string ->
  turn_id:int ->
  Yojson.Safe.t ->
  (turn_flow, string) result
