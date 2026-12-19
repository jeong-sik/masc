(** Per-Turn Keeper Context Inspector & Tool Calls wire codecs.

    Reuses LIVE {!Turn_record.of_json} and {!Keeper_cache_outcome_reading.of_json}
    from [masc.masc_types] directly and strictly decodes all 8 live Keeper
    context/tool-call routes verified against [origin/main]. *)

open Masc_tui_core

(** {1 Endpoint Builders} *)

val keeper_turn_records_path :
  keeper:string -> ?limit:int -> ?turn_ref:string -> unit -> string

val keeper_provider_input_path : keeper:string -> turn_ref:string -> string

val keeper_provider_input_part_path :
  keeper:string -> turn_ref:string -> index:int -> string

val keeper_cache_outcome_path : keeper:string -> turn_ref:string -> string
val keeper_next_request_path : keeper:string -> string
val keeper_prompt_captures_path : keeper:string -> limit:int -> string
val keeper_prompt_capture_path : keeper:string -> turn_ref:string -> string
val keeper_prompt_diff_path :
  keeper:string -> from_ref:string -> to_ref:string -> string
val keeper_turn_transcript_path : keeper:string -> turn_ref:string -> string
val keeper_tool_stats_path : keeper:string -> ?window_hours:int -> unit -> string

val keeper_tool_calls_path :
  keeper:string ->
  ?limit:int ->
  ?execution_ids:string list ->
  unit ->
  string

val keeper_tool_result_path :
  keeper:string ->
  execution_id:string ->
  ?offset:int ->
  ?max_bytes:int ->
  ?source_id:string ->
  unit ->
  string

val keeper_metrics_path : keeper:string -> string
(** GET of GraphQL [Query.keeperMetrics]: the Keeper's name travels as the
    [keeper] variable. *)
val keeper_sandbox_logs_path : keeper:string -> ?tail:int -> unit -> string
val keeper_turn_flow_path :
  keeper:string -> trace_id:string -> turn_id:int -> ?cursor:string -> ?limit:int -> unit -> string
val keeper_checkpoints_path : keeper:string -> string
(** The route a checkpoint purge or delete POSTs to. *)

val keeper_checkpoints_read_path : keeper:string -> string
(** The GraphQL read of one Keeper's checkpoints. *)
val keeper_operator_note_path : keeper:string -> string
val keeper_boot_path : keeper:string -> string
val keeper_up_path : keeper:string -> string
val keeper_shutdown_path : keeper:string -> string
val keeper_reset_path : keeper:string -> string
val keeper_clear_path : keeper:string -> string
val keeper_directive_path : keeper:string -> string
val keeper_run_next_path : string
val oauth_providers_path : string
val oauth_attached_tools_path : keeper:string -> string
val oauth_attempt_status_path :
  keeper:string -> provider:string -> attempt_id:string -> string
val oauth_login_path : keeper:string -> string
val oauth_identity_refresh_path : keeper:string -> string
val oauth_identity_switch_path : keeper:string -> string
val oauth_disconnect_path : string
val github_identity_path : keeper:string -> string
val github_login_path : keeper:string -> string
val github_token_path : keeper:string -> string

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
  part_sha256 : string;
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

val decode_provider_input_manifest :
  Yojson.Safe.t -> (provider_input_manifest, string) result

val decode_provider_input_part :
  Yojson.Safe.t -> (provider_input_part_content, string) result

(** {1 Cache Outcome ([/cache-outcome])} *)

val decode_cache_outcome :
  Yojson.Safe.t -> (Keeper_cache_outcome_reading.reading, string) result

(** {1 Next-Request Forecast ([/next-request])} *)

type forecast_rest =
  | Forecast_serving
  | Forecast_resting of { release_at_unix : float; release_basis : string }

type forecast_place = {
  walks_at : int;
  declared_at : int option;
  rest : forecast_rest;
}

type forecast_lane =
  | Forecast_agent_core
  | Forecast_not_applicable of string

type forecast_measured_parts = {
  reserved_measured_on_turn : int;
  reserved_bytes : int;
  instructions_bytes : int;
  schemas_bytes : int;
  pinned_measured_on_turn : int;
  pinned_measured_on_runtime : string;
  pinned_bytes : int;
  pinned_blocks : (string * int) list;
}

type forecast_parts =
  | Forecast_parts_ok of forecast_measured_parts
  | Forecast_parts_error of string

type forecast_carried = {
  first_atom : int;
  kept_atoms : int;
  transmitted_bytes : int;
  preamble_bytes : int option;
  origin_label : string;
  counted_tokens : int option;
}

type forecast_slot =
  | Slot_system_prompt of { bytes : int }
  | Slot_tools of { bytes : int }
  | Slot_preamble of { bytes : int }
  | Slot_history of { atoms : int; of_atoms : int; bytes : int }
  | Slot_wake_line of { bytes : int }
  | Slot_system_context of { bytes : int; blocks : (string * int) list }

type forecast_candidate = {
  runtime_id : string;
  lane : forecast_lane;
  parts : forecast_parts;
  history_atoms : int;
  carried : forecast_carried option;
  assembly : forecast_slot list option;
  place : forecast_place;
}

type forecast_walk =
  | Walk_order of { lane_id : string; declared : string list }
  | Walk_refused of string

type next_request_forecast = {
  keeper : string;
  trace_id : string;
  checkpoint_messages : int;
  wake_line_bytes : int;
  walk : forecast_walk;
  candidates : forecast_candidate list;
}

val decode_next_request_forecast :
  Yojson.Safe.t -> (next_request_forecast, string) result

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

(** {1 Per-Keeper Tool Stats, Tool Calls & Tool Result} *)

type keeper_tool_stat_row = {
  name : string;
  call_count : int;
  success_count : int;
  failure_count : int;
  avg_duration_ms : int;
  p95_duration_ms : int;
  max_duration_ms : int;
  last_used_at : string;
}

type keeper_tool_hourly_bucket = {
  hour : string;
  call_count : int;
  error_count : int;
}

type keeper_tool_stats = {
  keeper : string;
  window_hours : int;
  total_entries : int;
  health : string option;
  stale_reason : string option;
  tools : keeper_tool_stat_row list;
  timeline : keeper_tool_hourly_bucket list;
}

type tool_file_target = {
  path : string;  (** Relative to the Keeper's workspace root. *)
  lines : (int * int) option;  (** Touched lines, 1-based inclusive. *)
}

(** How a recorded call ended: its execution disposition when the record has
    one, its wire outcome otherwise. The server decides; the TUI does not
    classify a string. [Unsettled] is a record with no outcome yet and
    [Malformed] one whose outcome the server could not read. *)
type tool_call_outcome =
  | Succeeded
  | Deferred
  | Failed
  | Unsettled
  | Malformed

type tool_failure_class =
  | Dependency_unavailable
  | Policy_rejection
  | Runtime_failure
  | Workflow_rejection
  | Operator_cancelled

type tool_execution_mode =
  | Concurrent
  | Serial

val tool_call_outcome_label : tool_call_outcome -> string
(** [completed], [deferred], [failed], [unsettled] or [malformed]. *)

val tool_failure_class_label : tool_failure_class -> string
val tool_execution_mode_label : tool_execution_mode -> string

type tool_call_entry = {
  ts_unix : float;
  tool : string;
  execution_id : string option;
  tool_use_id : string option;
  turn_kind : string option;
  duration_ms : float option;
  outcome : tool_call_outcome;
  failure_class : tool_failure_class option;
  execution_mode : tool_execution_mode option;
  batch_index : int option;
  batch_size : int option;
  definition_source : string option;
  input : Yojson.Safe.t;
  output : string;
  original_bytes : int option;
  truncated_to : int option;
  file_target : tool_file_target option;
      (** The file a filesystem tool resolved when it ran; [None] for other
          tools. *)
}

type keeper_tool_calls_page = {
  keeper : string;
  count : int;
  health : string option;
  stale_reason : string option;
  entries : tool_call_entry list;
}
(** [health] and [stale_reason] are [None] on a lookup by execution id, which
    answers calls and nothing about the Keeper's source. *)

(** Why a finished call has no original to read. Each reason is final: asking
    again gives the same answer. *)
type tool_result_unavailable =
  | Turn_untraced  (** The call's turn ended without a raw trace. *)
  | Original_not_retained  (** The store no longer holds the original. *)

val tool_result_unavailable_say : tool_result_unavailable -> Say.t

type tool_result_response =
  | Tool_result_pending
  | Tool_result_unavailable of tool_result_unavailable
  | Tool_result_page of {
      keeper : string;
      execution_id : string;
      source_id : string;
      body_sha256 : string;
      recorded_bytes : int;
      is_error : bool;
      offset : int;
      next_offset : int;
      total_bytes : int;
      eof : bool;
      content : string;
      encoding : string;
    }

val decode_keeper_tool_stats : Yojson.Safe.t -> (keeper_tool_stats, string) result
val decode_keeper_tool_calls : Yojson.Safe.t -> (keeper_tool_calls_page, string) result

val decode_keeper_tool_call_lookup :
  keeper:string -> Yojson.Safe.t -> (keeper_tool_calls_page, string) result
(** The calls of the execution ids {!tool_call_lookup_ids} asked for. *)

val tool_call_lookup_ids : string list option -> string list option
(** The ids a lookup reads: trimmed, non-blank, distinct. [None] when none are
    left, which reads the Keeper's recent calls instead. The path and the
    decoder both follow this one answer. *)
val decode_tool_result : Yojson.Safe.t -> (tool_result_response, string) result

val unfold_json_strings : Yojson.Safe.t -> Yojson.Safe.t
(** Recursively unfold JSON-in-string fields ([{...}] or [[...]]) so nested
    tool call payloads render cleanly in {!Masc_tui_ui.Json_tree}. *)

(** {1 Wave 3: Keeper Logs/Metrics & OAuth/GitHub Identity} *)

type keeper_metrics_point = {
  ts_unix : float;
  trace_id : string;
  channel : string;
  latency_ms : int;
  cost_usd : float option;
  work_kind : string;
  tool_call_count : int;
  tools_used : string list;
  message_count : int option;
}

type keeper_metrics_snapshot = {
  keeper : string;
  sample_points : int;
  turn_points : int;
  heartbeat_points : int;
  proactive_points : int;
  tool_call_count : int;
  scanned_rows : int;
  skipped_rows : int;
  top_tools : (string * int) list;
  series : keeper_metrics_point list;
}

type sandbox_log_instance = {
  instance_id : string;
  instance_name : string;
  running : bool option;
  stdout : string;
  stderr : string;
  error : string option;
}

type keeper_sandbox_logs = {
  keeper : string;
  backend : string option;
  state : string;
  reason : string option;
  tail : int;
  instances : sandbox_log_instance list;
}

type oauth_provider_row = {
  id : string;
  label : string;
  app_state_kind : string;
  problem : string option;
  callback_url : string option;
}

type oauth_providers_snapshot = {
  providers : oauth_provider_row list;
  callback_url : string option;
  callback_problem : string option;
}

(** One account of a service a Keeper holds a catalog for. *)
type oauth_attached_account =
  | Account_held of { account : string; tool_count : int }
  | Account_unreadable of { account : string; problem : string }

(** A service's accounts, or why its account folders could not be listed: an
    unlisted service may hold accounts besides [default]. *)
type oauth_attached_accounts =
  | Accounts_listed of oauth_attached_account list
  | Accounts_unlisted of string

type oauth_attached_provider = {
  provider : string;
  provider_label : string;
  attached : bool;
      (** Whether the [default] account is attached; [tools] are its. *)
  accounts : oauth_attached_accounts;
      (** Every account holding a catalog, [default] first. A row of a
          service that keeps one login lists none. *)
  app_state_kind : string;
  enabled : bool option;
  switch_problem : string option;
  also_on : string list;
  discovered_at : float option;
  tools : string list;
  problem : string option;
}

type oauth_attached_tools_snapshot = {
  keeper : string;
  providers : oauth_attached_provider list;
}

type oauth_attempt_state =
  | Oauth_completed
  | Oauth_active
  | Oauth_settled_other
  | Oauth_other of string

val classify_oauth_attempt_kind : string -> oauth_attempt_state

type oauth_attempt_status = {
  kind : string;
  expires_in : float option;
      (** Seconds of consent left when the server answered; only an attempt
          awaiting consent carries them. *)
  detail : string option;
}

type oauth_login_result =
  | Oauth_login_exchange of {
      provider : string;
      provider_label : string;
      authorize_url : string;
      attempt_id : string;
      expires_in : float option;
          (** Length of the consent window in seconds. *)
    }
  | Oauth_login_direct of {
      provider : string;
      provider_label : string;
      tool_count : int;
      message : string;
    }

type github_auth_probe = {
  authenticated : bool;
  login : string option;
  scopes : string list;
  error : string option;
}

type github_identity_observation = {
  keeper : string;
  hostname : string;
  config_dir : string;
  projected_token_env_names : string list;
  stored : github_auth_probe;
  effective : github_auth_probe;
  effective_probe_scope : string;
  checked_at_unix : float;
}

val decode_keeper_metrics :
  Yojson.Safe.t -> (keeper_metrics_snapshot, string) result
(** The answer of {!keeper_metrics_path}. A point's channel reads as the
    string the metrics screen shows: [turn] or [scheduled_autonomous]. *)
val decode_keeper_sandbox_logs :
  Yojson.Safe.t -> (keeper_sandbox_logs, string) result
val decode_oauth_providers :
  Yojson.Safe.t -> (oauth_providers_snapshot, string) result
val decode_oauth_attached_tools :
  Yojson.Safe.t -> (oauth_attached_tools_snapshot, string) result
val decode_oauth_attempt_status :
  Yojson.Safe.t -> (oauth_attempt_status, string) result
val decode_oauth_login_result :
  Yojson.Safe.t -> (oauth_login_result, string) result
val decode_github_identity :
  Yojson.Safe.t -> (github_identity_observation, string) result

val default_account : string
(** The account a request names by leaving [account] out. *)

val oauth_account_name : oauth_attached_account -> string

val accounts_apart : oauth_attached_accounts -> oauth_attached_account list
(** The accounts worth a row each: all of a listed service's accounts when one
    is not {!default_account} or one does not read, so its trouble shows and it
    can be refreshed or detached by name. Empty otherwise. *)

val account_scoped : provider:string -> account:string -> string
(** [provider], with [account] after it unless it is {!default_account}. *)

val encode_oauth_provider_body : provider:string -> account:string -> Yojson.Safe.t
(** [account] is left out of the body for {!default_account}. *)
val encode_oauth_switch_body : provider:string -> enabled:bool -> Yojson.Safe.t
val encode_oauth_disconnect_body :
  keeper:string -> provider:string -> account:string -> Yojson.Safe.t
val encode_github_token_body :
  token:string -> ?hostname:string -> unit -> Yojson.Safe.t

(** {1 Wave 4 Layer 1: Per-Turn Flow, Checkpoints, Operator Note & Lifecycle Control} *)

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

type checkpoint_summary = {
  snapshot_id : string;
  source_kind : string;
  is_current : bool;
  status : string;
  created_at : float option;
  message_count : int option;
  system_prompt_present : bool option;
  latest_preview : string option;
  size_bytes : int option;
  error_kind : string option;
  error_detail : string option;
}

type keeper_checkpoints_inventory = {
  keeper : string;
  trace_id : string;
  current_status : string;
  current : checkpoint_summary option;
  current_error_kind : string option;
  current_error_detail : string option;
  history : checkpoint_summary list;
  history_errors : checkpoint_summary list;
}

type checkpoint_purge_report = {
  messages_before : int;
  messages_after : int;
  bytes_before : int;
  bytes_after : int;
  bytes_removed : int;
  reasoning_blocks_stripped : int;
  tool_results_cleared : int;
  messages_dropped_at_structural_break : int;
}

type checkpoint_purge_result = {
  action : string;
  keeper : string;
  trace_id : string;
  apply_allowed : bool;
  applied : bool;
  backup_path : string option;
  report : checkpoint_purge_report;
  warnings : string list;
  inventory : keeper_checkpoints_inventory option;
}

type checkpoint_delete_result = {
  deleted : string list;
  missing : string list;
  refused : string list;
  failed : string list;
  inventory : keeper_checkpoints_inventory option;
}

type keeper_operator_note = {
  keeper : string;
  pending : bool;
  text : string;
  created_at : float;
  created_by : string;
  consumed_at : float option;
  consumed_turn : int option;
}

type keeper_directive =
  | Directive_pause
  | Directive_wakeup
  | Directive_resume of { operator_operation_id : string }

val decode_keeper_checkpoints_inventory :
  Yojson.Safe.t -> (keeper_checkpoints_inventory, string) result
(** The inventory a purge or delete answer carries. *)

val decode_keeper_checkpoints :
  Yojson.Safe.t -> (keeper_checkpoints_inventory, string) result
(** The answer to {!keeper_checkpoints_read_path}. *)
val decode_checkpoint_purge_result :
  Yojson.Safe.t -> (checkpoint_purge_result, string) result
val decode_checkpoint_delete_result :
  Yojson.Safe.t -> (checkpoint_delete_result, string) result
val decode_keeper_operator_note :
  keeper:string -> Yojson.Safe.t -> (keeper_operator_note, string) result

val encode_keeper_up_body :
  ?expected_workspace:Wire_work.expected_workspace -> unit -> Yojson.Safe.t
val encode_keeper_clear_body :
  reason:string -> preserve_system_prompt:bool -> Yojson.Safe.t
val encode_keeper_directive_body :
  expected_workspace:Wire_work.expected_workspace ->
  keeper_directive ->
  Yojson.Safe.t
val encode_checkpoint_purge_body : apply:bool -> Yojson.Safe.t
val encode_checkpoint_delete_history_body :
  snapshot_ids:string list -> Yojson.Safe.t
val encode_operator_note_body : text:string -> Yojson.Safe.t
val encode_keeper_run_next_body :
  keeper:string ->
  request_id:string ->
  ?interrupt_token:string ->
  unit ->
  Yojson.Safe.t


(** {1 Multi-Turn Prompt & Context Captures ([/prompt-captures], [/prompt-capture], [/prompt-diff])} *)

type prompt_block_destination =
  | Dest_system_prompt
  | Dest_extra_context

val equal_prompt_block_destination :
  prompt_block_destination -> prompt_block_destination -> bool

type prompt_index_block = {
  pib_id : Prompt_block_id.t;
  pib_bytes : int;
  pib_sha256 : string;
  pib_destination : prompt_block_destination;
}

type prompt_index_entry = {
  pie_turn_ref : string;
  pie_trace_id : string;
  pie_absolute_turn : int;
  pie_captured_at_unix : float;
  pie_total_block_bytes : int;
  pie_assembled_bytes : int;
  pie_has_assembled : bool;
  pie_system_prompt_bytes : int;
  pie_has_system_prompt : bool;
  pie_ordinary_memory_ids : string list option;
  pie_blocks : prompt_index_block list;
}

type prompt_capture_index = {
  pci_keeper : string;
  pci_skipped_rows : int;
  pci_entries : prompt_index_entry list;  (** Distinct [turn_ref]s, newest first. *)
}

type prompt_captured_block = {
  pcb_id : Prompt_block_id.t;
  pcb_bytes : int;
  pcb_sha256 : string;
  pcb_destination : prompt_block_destination;
  pcb_text : string;
}

type prompt_capture = {
  pc_keeper : string;
  pc_turn_ref : string;
  pc_trace_id : string;
  pc_absolute_turn : int;
  pc_captured_at_unix : float;
  pc_blocks : prompt_captured_block list;  (** Assembly order. *)
  pc_assembled : string option;
  pc_assembled_bytes : int;
  pc_system_prompt : string option;
  pc_system_prompt_partition : Yojson.Safe.t option;
}

type prompt_diff_line =
  | Diff_context of { old_line : int; new_line : int; text : string }
  | Diff_removed of { old_line : int; text : string }
  | Diff_added of { new_line : int; text : string }

type prompt_diff_hunk = {
  pdh_old_start : int;
  pdh_old_count : int;
  pdh_new_start : int;
  pdh_new_count : int;
  pdh_lines : prompt_diff_line list;
}

type prompt_block_diff =
  | Block_diff_added of {
      id : Prompt_block_id.t;
      to_bytes : int;
      to_sha256 : string;
      to_destination : prompt_block_destination;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_removed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      from_sha256 : string;
      from_destination : prompt_block_destination;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_changed of {
      id : Prompt_block_id.t;
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : string;
      to_sha256 : string;
      from_destination : prompt_block_destination;
      to_destination : prompt_block_destination;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Block_diff_unchanged of {
      id : Prompt_block_id.t;
      bytes : int;
      sha256 : string;
      destination : prompt_block_destination;
    }

type prompt_carrier_diff =
  | Carrier_both_absent
  | Carrier_same of { bytes : int; sha256 : string }
  | Carrier_added of {
      to_bytes : int;
      to_sha256 : string;
      added_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_removed of {
      from_bytes : int;
      from_sha256 : string;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }
  | Carrier_changed of {
      from_bytes : int;
      to_bytes : int;
      delta_bytes : int;
      from_sha256 : string;
      to_sha256 : string;
      added_lines : int;
      removed_lines : int;
      hunks : prompt_diff_hunk list;
    }

type prompt_diff_summary = {
  pds_from_total_bytes : int;
  pds_to_total_bytes : int;
  pds_delta_bytes : int;
  pds_blocks_added : int;
  pds_blocks_removed : int;
  pds_blocks_changed : int;
  pds_blocks_unchanged : int;
}

type prompt_diff = {
  pd_keeper : string;
  pd_from_turn_ref : string;
  pd_to_turn_ref : string;
  pd_from_captured_at_unix : float;
  pd_to_captured_at_unix : float;
  pd_summary : prompt_diff_summary;
  pd_blocks : prompt_block_diff list;
  pd_system_prompt : prompt_carrier_diff;
  pd_assembled : prompt_carrier_diff;
}

val decode_prompt_capture_index :
  Yojson.Safe.t -> (prompt_capture_index, string) result
(** Strictly decode [masc.prompt-capture-index.v1]. Refuses unknown schema,
    unknown block ids/destinations, invalid SHA-256 digests, or mismatched counts. *)

val decode_prompt_capture : Yojson.Safe.t -> (prompt_capture, string) result
(** Strictly decode [masc.prompt-capture.v1]. Verifies block [bytes] and
    [sha256] against [text], [assembled_bytes] against [assembled], and atomic
    [system_prompt]/[system_prompt_partition] presence. *)

val decode_prompt_diff : Yojson.Safe.t -> (prompt_diff, string) result
(** Strictly decode [masc.prompt-diff.v1]. Refuses unknown schema, diff status,
    hunk line kind, or inconsistent byte/block summary counts. *)
