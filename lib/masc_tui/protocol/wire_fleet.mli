(** Pulse, Fleet, Company grouping, 3-bucket Attention, Keeper Live Turns,
    Daily Achievement Scorecard, Fleet SSE deltas, and Keeper Chat wire codecs. *)

open Masc_tui_core

val dashboard_shell_path : string
(** [GET /graphql] path of [Query.dashboardShell]. *)
val dashboard_keepers_path : string
(** [GET /graphql] path of [Query.keepers(fresh: true)]. *)

val dashboard_keeper_row_path : keeper:string -> string
(** [GET /graphql] path of [Query.keepers(fresh: true, name: $keeper)]. *)
val keepers_turns_path : string
(** [GET /graphql] path of [Query.keeperTurns]. *)
val fleet_stream_path : string
val keeper_chat_stream_path : string
val keeper_turn_interrupt_path : string
val keeper_purge_path : string

type keeper_lifecycle_op =
  | Keeper_boot
  | Keeper_wakeup
  | Keeper_pause
  | Keeper_resume of { operator_operation_id : string }
  | Keeper_shutdown
  | Keeper_reset

val equal_keeper_lifecycle_op :
  keeper_lifecycle_op -> keeper_lifecycle_op -> bool

val keeper_lifecycle_path : keeper:string -> keeper_lifecycle_op -> string

val encode_keeper_lifecycle_body :
  ?expected_workspace:string * string -> keeper_lifecycle_op -> Yojson.Safe.t

val encode_keeper_purge :
  agent_name:string -> expected_workspace:string * string -> Yojson.Safe.t

val keeper_chat_history_page_path :
  keeper:string -> ?limit:int -> ?cursor:string -> unit -> string

(** {1 Keeper Roster & Company Grouping} *)

type activation_mode =
  | Activation_manual
  | Activation_on_demand
  | Activation_autonomous

type keeper_health =
  | Keeper_healthy
  | Keeper_working
  | Keeper_idle
  | Keeper_degraded
  | Keeper_recovering
  | Keeper_failing
  | Keeper_paused
  | Keeper_offline
  | Keeper_booting

type turn_lane =
  | Lane_chat
  | Lane_proactive
  | Lane_schedule
  | Lane_board
  | Lane_task
  | Lane_verification
  | Lane_maintenance
  | Lane_internal

type turn_preview_activity =
  | Preview_preparing
  | Preview_waiting
  | Preview_streaming
  | Preview_tool_observed
  | Preview_failed

type turn_response_channel =
  | Channel_none
  | Channel_prefill of { processed_tokens : int; total_tokens : int }
  | Channel_thinking
  | Channel_text

type turn_tool_stage = Tool_requested | Tool_executing

(** Where agent core planned a call: its batch within one model response
    (each response numbers its batches from 0), how many calls the batch
    holds, and whether they run at once. *)
type turn_tool_cohort = { batch_index : int; batch_size : int; concurrent : bool }

(** Where a call reaches: MASC's own state, the Keeper sandbox or host
    process, the network, or a model provider. *)
type turn_tool_reach =
  | Reach_masc_state
  | Reach_sandbox
  | Reach_network
  | Reach_model_provider

(** Work the server saw start in a running turn and did not see end. An
    activity carries when it began and when its channel or stage last
    changed. *)
type turn_open_activity =
  | Open_response of {
      channel : turn_response_channel;
      started_at_unix : float;
      since_unix : float;
    }
  | Open_tool of {
      tool_use_id : string option;
      name : string;
      stage : turn_tool_stage;
      started_at_unix : float;
      since_unix : float;
      cohort : turn_tool_cohort option;
          (** [None] from a server that does not report it, and for a call
              no batch plan named. *)
      reach : turn_tool_reach option;
          (** [None] from a server that does not report it, and when the
              server does not know. *)
    }

type turn_preparation_phase =
  | Prep_task
  | Prep_world
  | Prep_context
  | Prep_prompt
  | Prep_tools
  | Prep_skills
  | Prep_lane_inputs
  | Prep_workspace_memory
  | Prep_wiki

type turn_preparation_state =
  | Prep_active
  | Prep_prepared
  | Prep_rejected
  | Prep_raised
  | Prep_cancelled

type turn_preparation = {
  phase : turn_preparation_phase;
  state : turn_preparation_state;
  started_at_unix : float;
}

type start_reason =
  | Start_mention_pending
  | Start_board_event_pending
  | Start_scope_message_pending
  | Start_bootstrap_stimulus_pending
  | Start_never_started
  | Start_tool_result_ready_pending
  | Start_connector_attention_pending
  | Start_ask_answered_pending
  | Start_hitl_resolved_pending
  | Start_completion_authority_rejection_pending
  | Start_task_outcome_pending
  | Start_task_cancellation_pending
  | Start_workspace_message_pending
  | Start_work_event_pending
  | Start_deferred_runtime_lane_pending
  | Start_scheduled_autonomous_turn
  | Start_scheduled_automation_due
  | Start_task_backlog
  | Start_unknown of string

val start_reason_of_string : string -> start_reason
val start_reason_to_string : start_reason -> string
val equal_start_reason : start_reason -> start_reason -> bool

type turn_work_context = {
  task_id : string option;
  start_reasons : start_reason list;
}

type turn_preview = {
  status_text : string;
  activity : turn_preview_activity;
  text_tail : string;
  last_tool : string option;
  last_failure : string option;
  updated_at_unix : float;
  revision : int option;
  preparation : turn_preparation option;
  work_context : turn_work_context option;
  open_activities : turn_open_activity list option;
    (** [None] from a server that does not report the open work. *)
}

type turn_preview_update = {
  owner_key : string;
  preview : turn_preview;
}

type active_turn = {
  lane : turn_lane;
  turn_ref : string option;
  started_at_unix : float;
  interrupt_token : string;
  preview_observed_through : int option;
  (** The last revision observed for this Owner, including an absent preview. *)
  preview : turn_preview option;
}

type keeper_turn_state =
  | Turn_idle
  | Turn_active of active_turn
  | Turn_unavailable of string

type keeper_turn_row = {
  keeper_name : string;
  chat_control_token : string option;
  state : keeper_turn_state;
}

(** Why the server has no measured context ratio for a keeper's newest turn
    (the closed reason set of [context_metrics_unavailable_reason]). *)
type context_unavailable_reason =
  | Context_measurement_missing
  | Context_record_undecodable
  | Context_record_read_failed
  | Context_record_without_usage
  | Context_trace_mismatch
  | Context_cumulative_usage
  | Context_turn_total_usage
  | Context_usage_scope_unavailable
  | Context_tokens_exceed_window
  | Context_input_estimate
  | Context_input_provenance_unavailable

(** The server's context projection for a keeper's newest turn record.
    [Context_measured] is a dispatched request's provider-reported input;
    [ratio] is [None] when no window was reported. [Context_not_measured]
    carries the reason and, for an estimated input, the server's estimate. *)
type context_reading =
  | Context_measured of {
      ratio : float option;
      tokens : int;
      window : int option;
      absolute_turn : int option;
      measured_at_unix : float option;
    }
  | Context_not_measured of {
      reason : context_unavailable_reason;
      estimated_ratio : float option;
    }

type keeper_summary = {
  name : string;
  group : string option;
  company : string;
  health : keeper_health;
  paused : bool;
  keepalive_running : bool;
  activation_mode : activation_mode;
  runtime_id : string;
  model_id : string option;
  current_task_id : string option;
  context : context_reading Observed.t;
      (** [Unreported] when the row has no [context_provenance]. *)
  total_turns : int Observed.t;
  last_turn_at_unix : float option;
  active_turn : active_turn option;
}

(** A roster row whose effective meta did not read: the server sends only the
    name and [effective_meta_error.message]. *)
type unreadable_keeper = {
  name : string;
  reason : string;
}

(** What a Keeper declared in config and never started still needs before
    it can start (server [Keeper_declared_roster.requirement]). *)
type preparation_requirement =
  | Runtime_check_required
  | Sandbox_check_required
  | Declaration_invalid

(** A roster row for a Keeper declared in config that has never started:
    the server sends its name, [declaration_only = true] and
    [preparation_requirements], and no runtime, health or activation
    fields. *)
type declared_keeper = {
  name : string;
  requirements : preparation_requirement list;
}

type keepers_roster = {
  keepers : keeper_summary list;
  unreadable : unreadable_keeper list;
  declared : declared_keeper list;
}

type attention_bucket =
  | Bucket_asks
  | Bucket_approvals
  | Bucket_confirmations

type attention_item = {
  id : string;
  bucket : attention_bucket;
  kind : Health.attention_kind;
  title : string;
  summary : string;
  created_at_unix : float option;
  keeper : string option;
}

type keeper_sandbox_profile =
  | Profile_microvm
  | Profile_remote_ssh
  | Profile_docker
  | Profile_other of string

val sandbox_profile_label : keeper_sandbox_profile -> string

type candle_supply = {
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
}

(** The top-level [candle] object (Candle_observation): only a ready ledger
    carries a supply. *)
type candle_observation =
  | Candle_off
  | Candle_disabled of { reason : string }
  | Candle_ready of candle_supply

(** One half-hour slot of a keeper's turn pulse. Each turn is counted twice:
    by outcome ([ok] [rested] [failed]) and by what started it. *)
type turn_slot = {
  starts_at : int;  (** Unix seconds, a multiple of {!turn_slot_seconds}. *)
  ok : int;
  rested : int;
  failed : int;
  scheduled : int;
  reacted : int;
  chat : int;
  own : int;
  unknown : int;
}

type turn_pulse = {
  known_since : float;
      (** The server knows every turn that ended at or after this Unix time. *)
  slots : turn_slot list;  (** Oldest first; a slot with no turn is absent. *)
}

val turn_slot_seconds : int
(** 1800, the server's slot width. *)

val pulse_window_slots_24h : int
(** 48 half-hour slots covering the last 24 hours. *)

val sparkline_24h_of_pulse : now_unix:float -> turn_pulse -> float list
(** 48 half-hour slots ending at the slot holding [now_unix], oldest first.
    Each slot counts executed turns ([ok + failed]); quiet slots are [0.0],
    and slots older than 24h before [now_unix] are excluded. *)

val turns_24h_of_pulse : now_unix:float -> turn_pulse -> int
(** Sum of executed turns ([ok + failed]) in the 48 half-hour slots ending at
    the slot holding [now_unix], matching server
    [Keeper_turn_pulse.turns_in_window]. *)

val turn_outcome_breakdown_24h : now_unix:float -> turn_pulse -> int * int * int
(** [(ok, rested, failed)] sums across the 48 half-hour slots ending at
    [now_unix]. *)

type path_rest_status =
  | Path_rest_resting
  | Path_rest_other of string

val classify_path_rest_status : string -> path_rest_status

type keeper_phase_kind =
  | Phase_paused
  | Phase_stopped
  | Phase_offline
  | Phase_other of string

val classify_keeper_phase : string -> keeper_phase_kind

type runtime_path_rest = {
  status : string;
  runtime_id : string;
  release_at_unix : float option;
  release_basis : string option;
}

type lane_walk_failure = {
  attempt : int;
  runtime_id : string;
  dispatch : string;
  summary : string;
  api_candidate_fault : string option;
}

type operator_disposition =
  | Disp_pass
  | Disp_skipped
  | Disp_user_cancelled
  | Disp_actionable of string

val operator_disposition_of_string : string -> operator_disposition

type next_action_kind =
  | Action_none
  | Action_direct_message
  | Action_other of string

val next_action_of_string : string -> next_action_kind

type turn_failure_streak = { count : int; since_unix : float option }
(** The run of failed turns behind a failing keeper. The server's durable
    store keeps [count] and not the start, so [since_unix] is [None] for a
    streak restored when the keeper was registered again, after a server or
    keeper restart. [failing_since] is a different reading: it also takes a
    heartbeat failure's start. *)

type keeper_diagnostics = {
  phase : string option;
  failing_since_unix : float option;
  turn_failure_streak : turn_failure_streak option;
  next_action : next_action_kind option;
  last_failure_cause : string option;
  last_failure_at_unix : float option;
  runtime_blocker_summary : string option;
  runtime_blocker_signature : string option;
  runtime_path_rest : runtime_path_rest option;
  lane_failures : lane_walk_failure list;
  operator_disposition : operator_disposition option;
  operator_disposition_reason : string option;
}

val empty_keeper_diagnostics : keeper_diagnostics

type keeper_roster_extras = {
  sandbox_profiles : (string * keeper_sandbox_profile) list;
  candle_balances_milli : (string * int) list;
  candle_summary : candle_observation option;
  turn_pulses : (string * turn_pulse) list;
  diagnostics : (string * keeper_diagnostics) list;
  roster_total : int option;
  roster_truncated : bool;
}

type keeper_row_extras = {
  sandbox_profile : keeper_sandbox_profile option;
  balance_milli : int option;
  pulse : turn_pulse option;
  diagnostics : keeper_diagnostics option;
}

type named_roster_row =
  | Listed of keeper_summary * keeper_row_extras
  | Unreadable of unreadable_keeper
  | Declared_only of declared_keeper
  | Not_listed

type company_group = {
  company : string;
  keepers : keeper_summary list;
  running_count : int;
  working_count : int;
  failing_count : int;
  paused_count : int;
  attention_count : int;
  microvm_count : int;
  ssh_count : int;
  docker_count : int;
  turns_24h : int;
  cost_24h_usd : float;
  sparkline_24h : float list;
}

type daily_scorecard = {
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  tasks_claimed : int Observed.t;
  tasks_awaiting_verification : int Observed.t;
  tasks_todo : int Observed.t;
  tasks_cancelled : int Observed.t;
  goals_completed_24h : int Observed.t;
  verifications_passed_24h : int Observed.t;
  verifications_rejected_24h : int Observed.t;
  board_posts_24h : int Observed.t;
  turns_24h : int Observed.t;
  cost_24h_usd : float Observed.t;
}

type shell_counts = {
  agents : int;
  tasks : int;
  tasks_done_24h : int;
  keepers : int;
  persisted_keepers : int Observed.t;
  configured_keepers : int Observed.t;
  total_runtimes : int;
}

type shell_group = {
  group : string option;
  keeper_count : int;
  keepers : string list;
}

type dashboard_shell = {
  generated_at_unix : float option;
  project : string option;
  version : string option;
  counts : shell_counts;
  scorecard_24h : daily_scorecard;
  groups : shell_group list;
}

val classify_company_single : group:string option -> string -> string option
(** Deployment-neutral group resolver: honors trimmed explicit [group]
    metadata from [keeper.group] TOML, returning [None] when absent or blank so
    {!group_by_company} can fall back to shared dash-prefix families or
    ["Other"]. *)

val group_by_company :
  ?attention:attention_item list ->
  ?sandbox_profiles:(string * keeper_sandbox_profile) list ->
  ?keeper_costs_24h:(string * float) list ->
  ?now_unix:float ->
  ?turn_pulses:(string * turn_pulse) list ->
  keeper_summary list ->
  company_group list
(** Group Keepers by explicit [keeper.group] metadata (falling back to shared
    dash-prefix families when 2+ keepers share a prefix, otherwise ["Other"]),
    enriched with infra mix, 24h turn counts, 24h USD cost rollup, and
    aggregated 24h sparkline. Named groups sort alphabetically with ["Other"]
    last. *)

val count_companies : keeper_summary list -> int
(** Count distinct company groups produced by {!group_by_company} without
    sorting members or aggregating sparklines/costs. *)

val keeper_health_of_string : string -> keeper_health option
val activation_mode_of_string : string -> activation_mode option
val turn_lane_of_string : string -> turn_lane option
val turn_preview_activity_of_string : string -> turn_preview_activity option
val turn_preparation_phase_of_string : string -> turn_preparation_phase option
val turn_preparation_state_of_string : string -> turn_preparation_state option

val equal_turn_lane : turn_lane -> turn_lane -> bool
val equal_turn_preview_activity : turn_preview_activity -> turn_preview_activity -> bool
val equal_turn_preparation_phase : turn_preparation_phase -> turn_preparation_phase -> bool
val equal_turn_preparation_state : turn_preparation_state -> turn_preparation_state -> bool
val equal_turn_preparation : turn_preparation -> turn_preparation -> bool
val equal_turn_preview : turn_preview -> turn_preview -> bool

val decode_turn_preview_update :
  Yojson.Safe.t -> (turn_preview_update, string) result
val preview_update_belongs_to_turn : turn_preview_update -> active_turn -> bool
val equal_active_turn : active_turn -> active_turn -> bool

val decode_keepers_roster_snapshot :
  observed_at:Clock.Mono.t -> Yojson.Safe.t ->
  (keepers_roster * keeper_roster_extras option * string option, string) result
(** Parse the full response once for the roster, optional extras and observer
    identity. A failure in the companion metadata leaves the roster usable. *)

val decode_keepers_roster :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (keepers_roster, string) result
(** Decode [Query.keepers] GraphQL response: [KeeperRosterDeclared] decodes
    into [declared], [KeeperRosterUnreadable] into [unreadable], and
    [KeeperRosterReady] into [keepers]. *)

val decode_keepers_roster_extras :
  Yojson.Safe.t -> (keeper_roster_extras, string) result
(** Decode companion metadata ([meta.sandboxProfile] or an unreadable
    row's stored [persistedMeta.sandboxProfile], [candleBalanceMilli],
    diagnostics, [recentTurns] pulses, and top-level [candle] summary) from
    [Query.keepers]. *)

val roster_observer_instance_id : Yojson.Safe.t -> string option
(** Workspace owner of the captured gate roster. [None] leaves reads fleet-wide. *)

val decode_named_roster_row :
  keeper:string -> observer_instance_id:string -> observed_at:Clock.Mono.t -> Yojson.Safe.t ->
  (named_roster_row * candle_observation option, string) result
(** The requested row and the workspace-wide Candle observation on the same
    response. A missing Candle projection conveys no Gate balance access. *)

(** {1 Keeper Turn Records ([Query.keeperTurnRecords])} *)

type turn_usage_scope =
  | Usage_per_request
  | Usage_turn_total
  | Usage_conversation_cumulative
  | Usage_scope_unavailable

type turn_input_provenance =
  | Input_measured_request
  | Input_context_estimate
  | Input_agent_held_context

type turn_record_row = {
  absolute_turn : int;
  input_tokens : int option;
  usage_scope : turn_usage_scope;
  input_provenance : turn_input_provenance option;
  context_window : int option;
  provider_context_window : int option;
}

type keeper_turn_records = {
  keeper : string;
  skipped_rows : int;
  rows : turn_record_row list;  (** Oldest first, as the server sends them. *)
}

val keeper_turn_records_path : keeper:string -> limit:int -> string
(** [GET /graphql] with the generated query. The Keeper name is trimmed and
    [limit] is clamped to the server's [1..500]. *)

val decode_keeper_turn_records :
  Yojson.Safe.t -> (keeper_turn_records, string) result

val turn_record_context_fill : turn_record_row -> float option
(** The record's measured context fill (input / window), under the rule the
    server applies to a keeper's newest record: per-request usage, input
    provenance [measured_request] or [agent_held_context], the provider window else the configured
    one, and input not above that window. [None] for every other record. *)

val decode_keeper_turns : Yojson.Safe.t -> (keeper_turn_row list, string) result
(** Decode a GraphQL [Query.keeperTurns] response via
    {!Planning_graphql_normalize} and {!Keeper_turns_graphql_j}. *)

val keeper_turns_observer_instance_id : Yojson.Safe.t -> string option
(** Workspace observer instance ID from a GraphQL [Query.keeperTurns] response.
    [None] when the response is malformed or the field is blank. *)

val decode_daily_scorecard :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (daily_scorecard, string) result

val decode_dashboard_shell :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (dashboard_shell, string) result
(** Decode a GraphQL [Query.dashboardShell] response ([counts], [scorecard24h],
    [groups], [status]) via {!Planning_graphql_normalize} and
    {!Dashboard_shell_graphql_j}. *)

(** {1 Fleet SSE Stream Events ([/api/v1/stream/fleet])} *)

type fleet_stream_reading = {
  status : string;
  operator_action_required : bool;
  bootable_count : int;
  running_count : int;
  executable_count : int;
  failing_count : int;
  recovering_count : int;
  paused_count : int;
  proactive_interval_sec : int option;
}

type fleet_degradation = {
  since_unix : float;
  reason : string;
}

type fleet_stream_event =
  | Fleet_snapshot of {
      schema : int;
      revision : int;
      measured_at_unix : float;
      reading : fleet_stream_reading;
      degraded : fleet_degradation option;
    }
  | Fleet_changed of {
      revision : int;
      measured_at_unix : float;
      reading : fleet_stream_reading;
    }
  | Fleet_unavailable_snapshot of {
      schema : int;
      revision : int;
      degradation : fleet_degradation;
    }
  | Fleet_degraded of {
      revision : int;
      degradation : fleet_degradation;
    }

val decode_fleet_stream_event :
  Yojson.Safe.t -> (fleet_stream_event, string) result

(** {1 Keeper Chat Messages, Stream Chunks & Submit Requests} *)

(** Optional human-readable connector location names projected by the server
    from stored metadata or [Keeper_connector_names]. Each field is [None]
    when absent, null, or blank; non-string wire values fail decoding. *)
type connector_location = {
  server_name : string option;
  channel_name : string option;
}

(** The route a [user] row arrived by: the server's [surface.kind]. *)
type chat_surface =
  | Surface_dashboard
  | Surface_agent  (** [masc_keeper_msg] and workspace @mention delivery *)
  | Surface_broadcast  (** a fleet broadcast copied into every Keeper *)
  | Surface_discord of {
      reply_origin : Wire_discord_reply.origin option;
      location : connector_location;
    }
  | Surface_slack of connector_location
  | Surface_telegram of connector_location
  | Surface_webhook
  | Surface_gate of {
      label : string;
      location : connector_location;
    }  (** another gate channel label and optional location *)

(** Who wrote a [user] row the operator did not write. The server sets
    [speaker_authority] from the arrival route, never from the text. *)
type chat_peer =
  | Peer_keeper of string  (** ["keeper"]: [speaker_name], else [speaker_id] *)
  | Peer_external of string
      (** ["external"]: a connector author; [speaker_name], else [speaker_id] *)
  | Peer_agent_session of string
      (** ["agent_session"]: a tool caller that is not a Keeper's own turn,
          under the name it gave, which the server did not verify;
          [speaker_name], else [speaker_id] *)
  | Peer_unresolved of string option
      (** No [speaker_authority], or neither name nor id: the [speaker_id]
          when the server sent one. *)

type chat_role =
  | Role_user
      (** The operator wrote it: role ["operator"], or ["user"] with
          [speaker_authority] ["owner"]. *)
  | Role_peer of {
      peer : chat_peer;
      surface : chat_surface option;
    }
      (** Any other ["user"] row: a Keeper's message or broadcast, a connector
          author, an agent session, or an author the server did not record.
          The Keeper reads it as user input, but the operator did not write
          it. *)
  | Role_assistant
  | Role_system
  | Role_tool
  | Role_request_failure

type chat_origin =
  | Origin_bare
  | Origin_connector of string

type submit_mode =
  | Follow_up
  | Steer of {
      control_token : string;
      operation_id : string;
    }
  | Steer_autonomous_turn of {
      control_token : string;
      interrupt_token : string;
    }
(** [Follow_up] sends no [admission_intent]: the server queues the message
    behind whatever turn holds the Keeper. [Steer] cuts exactly
    [operation_id], an operation this client submitted. The server resolves
    that id against its operation store and cuts it only while it is the one
    running. [Steer_autonomous_turn] cuts the autonomous turn the Owner
    published with [interrupt_token] in [GET /api/v1/keepers/turns]. The
    Owner cuts it only while that token still names its running turn, and then
    gives the next slot to the chat queue, where this message keeps its queue
    position. Neither form names a chat request another client sent. *)

type chat_attachment = Wire_attachment.t

type chat_submit_request = {
  request_id : string;
  keeper_name : string;
  message : string;
  origin : chat_origin;
  mode : submit_mode;
  turn_instructions : string option;
  since_seq : int option;
  attachments : chat_attachment list;
}

type history_thinking =
  | Thinking_visible of string
  | Thinking_redacted
  | Thinking_partial of string

type retained_image = {
  media_path : string;
  caption : string option;
  mime_type : string option;
  attachment_id : string option;
  width : int option;
  height : int option;
  bytes : int option;
  filename : string option;
  kind : Wire_attachment.kind;
}

val retained_image_of_attachment :
  ?caption:string -> Wire_attachment.t -> retained_image

type trace_tool_status =
  | Trace_tool_pending
  | Trace_tool_ok
  | Trace_tool_err

type trace_tool_step = {
  name : string;
  tool_call_id : string option;
  execution_id : string option;
  status : trace_tool_status option;
  dur : string option;
  args : string option;
  result : string option;
}

type tool_step_meta = {
  status : trace_tool_status option;
  dur : string option;
  result : string option;
}

type chat_message = {
  id : string;
  role : chat_role;
  content : string;
  ts_unix : float;
  turn_ref : string option;
  model_used : string option;
  tool_call_id : string option;
  tool_call_name : string option;
  execution_id : string option;
  provenance : Keeper_chat_delivery_identity.delivery_provenance option;
  failure_kind : string option;
  thinking : history_thinking option;
  retained_images : retained_image list;
  tool_meta : tool_step_meta option;
  trace_tools : trace_tool_step list;
}

val reconcile_history_trace_tools : chat_message list -> chat_message list
(** Deduplicate [blocks[].trace[kind="tool"]] steps against sibling [Role_tool]
    rows sharing the same [execution_id] (enriching missing name/args/result/
    status/dur onto the [Role_tool] row) and collapse duplicate trace steps per
    [execution_id] so each execution renders once. *)

type chat_history_page = {
  messages : chat_message list;
  has_more : bool;
  next_cursor : string option;
}

type chat_operation = {
  id : Keeper_chat_operation.Operation_id.t;
  sequence : int64;
  state : Keeper_chat_operation.State_name.t;
  message : string option;
  failure_detail : string option;
  batch_execution_id : Keeper_chat_operation.Operation_id.t option;
}

val chat_queue_path : keeper:string -> after:int64 option -> string
val chat_operation_path : keeper:string -> operation_id:string -> string
val is_absent_operation_error : keeper:string -> operation_id:string -> status:int -> body:string -> bool
(** Only a scoped 404 from a successful exact owner lookup carries this evidence. *)

val decode_chat_operation : Yojson.Safe.t -> (chat_operation, string) result
val decode_chat_queue :
  after:int64 option -> Yojson.Safe.t -> (chat_operation list, string) result

type running_chat_batch = {
  execution_id : Keeper_chat_operation.Operation_id.t;
  member_count : int;
}

val decode_running_chat_batch :
  Yojson.Safe.t -> (running_chat_batch option, string) result
(** A server-observed running execution with at least two frozen inputs. *)

val accepted_input_operation : chat_message -> string option
val terminal_operation : chat_message -> string option
val tool_operation : chat_message -> string option
(** Operation identity from the persisted delivery key, slot and row role. *)

(** Why an applied Steer did not interrupt the turn it named
    (Keeper_chat_wire interrupt_skipped). *)
type interrupt_skipped =
  | Skipped_not_current
  | Skipped_settling
  | Skipped_maintenance_running
  | Skipped_held_by_autonomous_turn

(** What an applied Steer's interrupt target came to: the receipt's
    signalled, interruptError (its public message) and interruptSkipped. *)
type applied_interrupt =
  | Applied_nothing_named
  | Applied_signalled
  | Applied_interrupt_failed of string
  | Applied_skipped of interrupt_skipped

type interactive_outcome =
  | Interactive_applied of applied_interrupt
  | Interactive_stale_control
  | Interactive_paused
  | Interactive_replayed

type turn_interrupt_response = {
  signalled : bool;
  paused : bool;
  chat_control_token : string option;
  reason : string option;
}

type model_content_channel = Content_text | Content_thinking

type model_content_state = Content_observed | Content_ended

type model_content_activity = {
  owner : Wire_chat_journal.response_owner;
  block_index : int;
  channel : model_content_channel;
  content_state : model_content_state;
}

(* How a tool call's arguments text changes: TOOL_CALL_ARGS appends;
   masc.KEEPER_TOOL_CALL_ARGS_REPLACED replaces the whole text
   (RFC-agui-1-0-conformance Q5). *)
type tool_arguments =
  | Args_appended of string
  | Args_replaced of string

type chat_stream_chunk =
  | Chunk_accepted of {
      operation_id : string;
      queued_count : int;
      state : Keeper_chat_operation.State_name.t;
      interactive_outcome : interactive_outcome option;
      control_token : string option;
    }
  | Chunk_run_started of { operation_id : string option }
  | Chunk_runtime_attempt_started of {
      operation_id : string option;
      runtime_id : string option;
      attempt_index : int option;
    }
  | Chunk_provider_retry of {
      operation_id : string option;
      runtime_id : string option;
      attempt : int;
      max_retries : int;
      retry_delay_ms : int;
      error_status : int option;
    }
  | Chunk_continuation_checkpoint of {
      operation_id : string option;
      message : string;
      request_id : string option;
    }
  | Chunk_native_tool_progress of {
      operation_id : string option;
      tool_use_id : string;
      tool_name : string option;
      progress_label : string;
    }
  | Chunk_tool_approval_event of {
      operation_id : string option;
      tool_use_id : string;
      tool_name : string option;
      status_label : string;
      refresh_approvals : bool;
    }
  | Chunk_stream_protocol_error of {
      operation_id : string option;
      kind : string;
      reason : string option;
    }
  | Chunk_text_delta of {
      operation_id : string option;
      delta : string;
      owner : Wire_chat_journal.text_owner;
    }
  | Chunk_thinking_delta of {
      operation_id : string option;
      delta : string;
      owner : Wire_chat_journal.response_owner;
    }
  | Chunk_thinking_snapshot of {
      operation_id : string option;
      snapshot : string;
      owner : Wire_chat_journal.response_owner;
    }
  | Chunk_model_content of {
      operation_id : string option;
      activity : model_content_activity;
    }
  | Chunk_model_response_start of {
      operation_id : string option;
      content_generation : int;
      stream_scope : int;
    }
  | Chunk_model_response_stop of {
      operation_id : string option;
      owner : Wire_chat_journal.response_owner;
    }
  | Chunk_tool_start of {
      operation_id : string option;
      tool_use_id : string;
      provider_tool_call_id : string option;
      stream_scope : int option;
      tool_name : string;
      args_preview : string option;
    }
  | Chunk_tool_args of {
      operation_id : string option;
      tool_use_id : string;
      arguments : tool_arguments;
    }
  | Chunk_tool_block_end of { operation_id : string option; tool_use_id : string }
  | Chunk_tool_end of {
      operation_id : string option;
      tool_use_id : string;
      tool_name : string option;
      execution_id : string option;
      ok : bool option;
      output_preview : string option;
    }
  | Chunk_tool_quarantined of {
      operation_id : string option;
      tool_use_id : string;
      kind : string;
      reason : string option;
    }
  | Chunk_batch_bound of {
      operation_id : string;
      execution_id : string;
    }
  | Chunk_external_effect_completed of { operation_id : string option }
  | Chunk_attachment of {
      operation_id : string option;
      attachment : Wire_attachment.t;
      block_index : int option;
      tool_call_id : string option;
      role : string option;
    }
  | Chunk_media_delta of {
      operation_id : string option;
      mime_type : string;
      url : string option;
      attachment_id : string option;
      block_index : int option;
    }
  | Chunk_reply_details of {
      operation_id : string option;
      reply : string;
      turn_outcome : string option;
      turn_ref : string option;
    }
  | Chunk_turn_done of {
      operation_id : string option;
      turn_ref : string option;
      reply : string option;
    }
  | Chunk_run_cancelled of { operation_id : string option }
      (** [RUN_FINISHED] with outcome [cancelled]: the operation was cancelled
          while queued, before its first turn or between a continuation's
          turns. The cancel itself writes nothing. A running turn's cancel
          ends with [RUN_ERROR] instead. *)
  | Chunk_error of {
      operation_id : string option;
      code : string option;
      message : string;
    }
  | Chunk_ignored

val encode_chat_submit_request : chat_submit_request -> Yojson.Safe.t
(** Encode a strict allowlist request body for [POST /api/v1/keepers/chat/stream].
    Emits only server-declared keys ([request_id], [name], [message], optional
    [channel], [turn_instructions], [since_seq], [attachments], and structured
    [admission_intent] object for [Steer]). *)

val decode_chat_history : Yojson.Safe.t -> (chat_message list, string) result
(** Decode the bare JSON array returned by [GET /api/v1/keepers/:name/chat/history]. *)

val decode_chat_history_page : Yojson.Safe.t -> (chat_history_page, string) result
(** Decode the paginated envelope returned by
    [GET /api/v1/keepers/:name/chat/history/page]. *)

val decode_chat_stream_chunk : Yojson.Safe.t -> (chat_stream_chunk, string) result
(** Decode real server AG-UI SSE frames ([CUSTOM], [RUN_STARTED],
    [TEXT_MESSAGE_CONTENT], [TOOL_CALL_*], [RUN_FINISHED], [RUN_ERROR]) as well
    as legacy test aliases. Returns [Ok Chunk_ignored] for known non-visual
    AG-UI lifecycle/diagnostic frames and [Error] for unknown/malformed frames.
    A tool block can end before its tool result is observed. *)

val decode_turn_interrupt_response :
  Yojson.Safe.t -> (turn_interrupt_response, string) result
(** Decode [POST /api/v1/keepers/turn/interrupt] JSON response. *)

(** {1 Keeper Lifecycle Reply ([/boot], [/shutdown], [/directive], [/reset])} *)

type keeper_lifecycle_reply = {
  ok : bool;
  action : string option;
  name : string option;
  already_live : bool;
  already_absent : bool;
  committed : bool;
  error : string option;
}

val decode_keeper_lifecycle_reply :
  Yojson.Safe.t -> (keeper_lifecycle_reply, string) result
(** Decode JSON reply from [POST /api/v1/keepers/:name/{boot,shutdown,directive,reset}]
    (including HTTP 202 [committed = true, ok = false] partial resume replies). *)
