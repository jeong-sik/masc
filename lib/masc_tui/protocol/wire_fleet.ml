open Masc_tui_core
open Json_decode_fields
open Wire_common

let ( let* ) = Result.bind

let dashboard_shell_path = Dashboard_shell_graphql_query.get_path
let dashboard_keepers_path = "/api/v1/gate/keepers?detailed=true&fresh=true"
let keepers_turns_path = Keeper_turns_graphql_query.get_path
let fleet_stream_path = "/api/v1/stream/fleet"
let keeper_chat_stream_path = "/api/v1/keepers/chat/stream"
let keeper_turn_interrupt_path = "/api/v1/keepers/turn/interrupt"
let keeper_purge_path = "/api/v1/dashboard/agents/purge"

type keeper_lifecycle_op =
  | Keeper_boot
  | Keeper_wakeup
  | Keeper_pause
  | Keeper_resume of { operator_operation_id : string }
  | Keeper_shutdown
  | Keeper_reset

let equal_keeper_lifecycle_op a b =
  match (a, b) with
  | Keeper_boot, Keeper_boot
  | Keeper_wakeup, Keeper_wakeup
  | Keeper_pause, Keeper_pause
  | Keeper_shutdown, Keeper_shutdown
  | Keeper_reset, Keeper_reset ->
      true
  | ( Keeper_resume { operator_operation_id = x }
    , Keeper_resume { operator_operation_id = y } ) ->
      String.equal x y
  | ( Keeper_boot
    , ( Keeper_wakeup
      | Keeper_pause
      | Keeper_resume _
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_wakeup
    , ( Keeper_boot
      | Keeper_pause
      | Keeper_resume _
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_pause
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_resume _
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_resume _
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_pause
      | Keeper_shutdown
      | Keeper_reset ) )
  | ( Keeper_shutdown
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_pause
      | Keeper_resume _
      | Keeper_reset ) )
  | ( Keeper_reset
    , ( Keeper_boot
      | Keeper_wakeup
      | Keeper_pause
      | Keeper_resume _
      | Keeper_shutdown ) ) ->
      false

let keeper_lifecycle_path ~keeper = function
  | Keeper_boot ->
      Printf.sprintf "/api/v1/keepers/%s/boot" (percent_encode keeper)
  | Keeper_wakeup | Keeper_pause | Keeper_resume _ ->
      Printf.sprintf "/api/v1/keepers/%s/directive" (percent_encode keeper)
  | Keeper_shutdown ->
      Printf.sprintf "/api/v1/keepers/%s/shutdown" (percent_encode keeper)
  | Keeper_reset ->
      Printf.sprintf "/api/v1/keepers/%s/reset" (percent_encode keeper)

let encode_ws_pair (base_path, masc_root) =
  Wire_work.encode_expected_workspace { Wire_work.base_path; masc_root }

let encode_keeper_lifecycle_body ?expected_workspace = function
  | Keeper_boot | Keeper_shutdown | Keeper_reset -> `Assoc []
  | Keeper_wakeup ->
      let ws_field =
        match expected_workspace with
        | Some ws -> [ ("expected_workspace", encode_ws_pair ws) ]
        | None -> []
      in
      `Assoc (("action", `String "wakeup") :: ws_field)
  | Keeper_pause ->
      let ws_field =
        match expected_workspace with
        | Some ws -> [ ("expected_workspace", encode_ws_pair ws) ]
        | None -> []
      in
      `Assoc (("action", `String "pause") :: ws_field)
  | Keeper_resume { operator_operation_id } ->
      let ws_field =
        match expected_workspace with
        | Some ws -> [ ("expected_workspace", encode_ws_pair ws) ]
        | None -> []
      in
      `Assoc
        (("action", `String "resume")
        :: ("operator_operation_id", `String operator_operation_id)
        :: ws_field)

let encode_keeper_purge ~agent_name ~expected_workspace =
  `Assoc
    [
      ("agent_name", `String (String.trim agent_name));
      ("expected_workspace", encode_ws_pair expected_workspace);
    ]

let keeper_chat_history_page_path ~keeper ?limit ?cursor () =
  let base =
    Printf.sprintf "/api/v1/keepers/%s/chat/history/page"
      (percent_encode keeper)
  in
  let params =
    (match limit with
    | None -> []
    | Some n -> [ Printf.sprintf "limit=%d" (max 1 n) ])
    @
    match cursor with
    | None -> []
    | Some c -> [ "cursor=" ^ percent_encode c ]
  in
  match params with
  | [] -> base
  | _ -> base ^ "?" ^ String.concat "&" params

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

(** Where agent core planned a call: its batch in the turn, how many calls
    the batch holds, and whether they run at once. *)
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
      reach : turn_tool_reach option;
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

let start_reason_of_string raw =
  match String.trim raw with
  | "mention_pending" -> Start_mention_pending
  | "board_event_pending" -> Start_board_event_pending
  | "scope_message_pending" -> Start_scope_message_pending
  | "bootstrap_stimulus_pending" -> Start_bootstrap_stimulus_pending
  | "never_started" -> Start_never_started
  | "tool_result_ready_pending" -> Start_tool_result_ready_pending
  | "connector_attention_pending" -> Start_connector_attention_pending
  | "ask_answered_pending" -> Start_ask_answered_pending
  | "hitl_resolved_pending" -> Start_hitl_resolved_pending
  | "completion_authority_rejection_pending" ->
      Start_completion_authority_rejection_pending
  | "task_outcome_pending" -> Start_task_outcome_pending
  | "task_cancellation_pending" -> Start_task_cancellation_pending
  | "workspace_message_pending" -> Start_workspace_message_pending
  | "work_event_pending" -> Start_work_event_pending
  | "deferred_runtime_lane_pending" -> Start_deferred_runtime_lane_pending
  | "scheduled_autonomous_turn" -> Start_scheduled_autonomous_turn
  | "scheduled_automation_due" -> Start_scheduled_automation_due
  | "task_backlog" -> Start_task_backlog
  | other -> Start_unknown other

let start_reason_to_string = function
  | Start_mention_pending -> "mention_pending"
  | Start_board_event_pending -> "board_event_pending"
  | Start_scope_message_pending -> "scope_message_pending"
  | Start_bootstrap_stimulus_pending -> "bootstrap_stimulus_pending"
  | Start_never_started -> "never_started"
  | Start_tool_result_ready_pending -> "tool_result_ready_pending"
  | Start_connector_attention_pending -> "connector_attention_pending"
  | Start_ask_answered_pending -> "ask_answered_pending"
  | Start_hitl_resolved_pending -> "hitl_resolved_pending"
  | Start_completion_authority_rejection_pending ->
      "completion_authority_rejection_pending"
  | Start_task_outcome_pending -> "task_outcome_pending"
  | Start_task_cancellation_pending -> "task_cancellation_pending"
  | Start_workspace_message_pending -> "workspace_message_pending"
  | Start_work_event_pending -> "work_event_pending"
  | Start_deferred_runtime_lane_pending -> "deferred_runtime_lane_pending"
  | Start_scheduled_autonomous_turn -> "scheduled_autonomous_turn"
  | Start_scheduled_automation_due -> "scheduled_automation_due"
  | Start_task_backlog -> "task_backlog"
  | Start_unknown s -> s

let equal_start_reason a b =
  String.equal (start_reason_to_string a) (start_reason_to_string b)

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
  total_turns : int Observed.t;
  last_turn_at_unix : float option;
  active_turn : active_turn option;
}

type unreadable_keeper = {
  name : string;
  reason : string;
}

type preparation_requirement =
  | Runtime_check_required
  | Sandbox_check_required
  | Declaration_invalid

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

type candle_supply = {
  issued_milli : string;
  burned_milli : string;
  circulating_milli : string;
}

type candle_observation =
  | Candle_off
  | Candle_disabled of { reason : string }
  | Candle_ready of candle_supply

type turn_slot = {
  starts_at : int;
  ok : int;
  rested : int;
  failed : int;
  scheduled : int;
  reacted : int;
  chat : int;
  own : int;
  unknown : int;
}

type turn_pulse = { known_since : float; slots : turn_slot list }

let turn_slot_seconds = 1800

type path_rest_status =
  | Path_rest_resting
  | Path_rest_other of string

let classify_path_rest_status s =
  match String.lowercase_ascii (String.trim s) with
  | "resting" -> Path_rest_resting
  | other -> Path_rest_other other

type keeper_phase_kind =
  | Phase_paused
  | Phase_stopped
  | Phase_offline
  | Phase_other of string

let classify_keeper_phase s =
  match String.lowercase_ascii (String.trim s) with
  | "paused" -> Phase_paused
  | "stopped" -> Phase_stopped
  | "offline" -> Phase_offline
  | other -> Phase_other other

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

let operator_disposition_of_string raw =
  let trimmed = String.trim raw in
  match String.lowercase_ascii trimmed with
  | "" | "pass" -> Disp_pass
  | "skipped" -> Disp_skipped
  | "user_cancelled" -> Disp_user_cancelled
  | _ -> Disp_actionable trimmed

type next_action_kind =
  | Action_none
  | Action_direct_message
  | Action_other of string

let next_action_of_string raw =
  let trimmed = String.trim raw in
  match String.lowercase_ascii trimmed with
  | "" | "none" -> Action_none
  | "direct_message" -> Action_direct_message
  | _ -> Action_other trimmed

type turn_failure_streak = { count : int; since_unix : float option }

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

let empty_keeper_diagnostics =
  {
    phase = None;
    failing_since_unix = None;
    turn_failure_streak = None;
    next_action = None;
    last_failure_cause = None;
    last_failure_at_unix = None;
    runtime_blocker_summary = None;
    runtime_blocker_signature = None;
    runtime_path_rest = None;
    lane_failures = [];
    operator_disposition = None;
    operator_disposition_reason = None;
  }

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

let keeper_health_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "healthy" | "ok" | "active" | "running" -> Some Keeper_healthy
  | "working" | "in_turn" | "busy" -> Some Keeper_working
  | "idle" | "ready" | "standby" -> Some Keeper_idle
  | "degraded" | "warning" -> Some Keeper_degraded
  | "recovering" -> Some Keeper_recovering
  | "failing" | "failed" | "error" | "unhealthy" | "crashed" ->
      Some Keeper_failing
  | "paused" -> Some Keeper_paused
  | "offline" | "stopped" | "inactive" | "down" -> Some Keeper_offline
  | "booting" | "starting" -> Some Keeper_booting
  | _ -> None

(* The Keeper row's one fault verdict ([attention.state]): whether a fault
   waits on a person or clears on the Keeper's next attempt. *)
type keeper_attention = Attention_clear | Attention_retrying | Attention_blocked

let keeper_attention_of_string = function
  | "clear" -> Some Attention_clear
  | "retrying" -> Some Attention_retrying
  | "blocked" -> Some Attention_blocked
  | _ -> None

let activation_mode_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "manual" -> Some Activation_manual
  | "on_demand" -> Some Activation_on_demand
  | "autonomous" -> Some Activation_autonomous
  | _ -> None

let turn_lane_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "chat" | "chat_operation" | "interactive" | "operator_chat" -> Some Lane_chat
  | "proactive" | "keepalive" | "autonomous" -> Some Lane_proactive
  | "schedule" | "scheduled" -> Some Lane_schedule
  | "board" | "board_attention" -> Some Lane_board
  | "task" -> Some Lane_task
  | "verification" | "verifier" -> Some Lane_verification
  | "maintenance" -> Some Lane_maintenance
  | "internal" | "librarian" -> Some Lane_internal
  | _ -> None

let turn_preview_activity_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "preparing" -> Some Preview_preparing
  | "waiting" -> Some Preview_waiting
  | "streaming" -> Some Preview_streaming
  | "tool" -> Some Preview_tool_observed
  | "failed" -> Some Preview_failed
  | _ -> None

let turn_response_channel_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "none" -> Some Channel_none
  | "thinking" -> Some Channel_thinking
  | "text" -> Some Channel_text
  | _ -> None

let turn_tool_reach_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "masc_state" -> Some Reach_masc_state
  | "sandbox" -> Some Reach_sandbox
  | "network" -> Some Reach_network
  | "model_provider" -> Some Reach_model_provider
  | _ -> None

let turn_tool_stage_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "requested" -> Some Tool_requested
  | "executing" -> Some Tool_executing
  | _ -> None

let turn_preparation_phase_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "task" -> Some Prep_task
  | "world" -> Some Prep_world
  | "context" -> Some Prep_context
  | "prompt" -> Some Prep_prompt
  | "tools" -> Some Prep_tools
  | "skills" -> Some Prep_skills
  | "lane_inputs" -> Some Prep_lane_inputs
  | "workspace_memory" -> Some Prep_workspace_memory
  | "wiki" -> Some Prep_wiki
  | _ -> None

let turn_preparation_state_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "active" -> Some Prep_active
  | "prepared" -> Some Prep_prepared
  | "rejected" -> Some Prep_rejected
  | "raised" -> Some Prep_raised
  | "cancelled" -> Some Prep_cancelled
  | _ -> None

let turn_lane_tag = function
  | Lane_chat -> 0
  | Lane_proactive -> 1
  | Lane_schedule -> 2
  | Lane_board -> 3
  | Lane_task -> 4
  | Lane_verification -> 5
  | Lane_maintenance -> 6
  | Lane_internal -> 7

let equal_turn_lane a b = Int.equal (turn_lane_tag a) (turn_lane_tag b)

let turn_preview_activity_tag = function
  | Preview_preparing -> 0
  | Preview_waiting -> 1
  | Preview_streaming -> 2
  | Preview_tool_observed -> 3
  | Preview_failed -> 4

let equal_turn_preview_activity a b =
  Int.equal (turn_preview_activity_tag a) (turn_preview_activity_tag b)

let turn_preparation_phase_tag = function
  | Prep_task -> 0
  | Prep_world -> 1
  | Prep_context -> 2
  | Prep_prompt -> 3
  | Prep_tools -> 4
  | Prep_skills -> 5
  | Prep_lane_inputs -> 6
  | Prep_workspace_memory -> 7
  | Prep_wiki -> 8

let equal_turn_preparation_phase a b =
  Int.equal (turn_preparation_phase_tag a) (turn_preparation_phase_tag b)

let turn_preparation_state_tag = function
  | Prep_active -> 0
  | Prep_prepared -> 1
  | Prep_rejected -> 2
  | Prep_raised -> 3
  | Prep_cancelled -> 4

let equal_turn_preparation_state a b =
  Int.equal (turn_preparation_state_tag a) (turn_preparation_state_tag b)

let equal_turn_preparation (a : turn_preparation) (b : turn_preparation) =
  equal_turn_preparation_phase a.phase b.phase
  && equal_turn_preparation_state a.state b.state
  && Float.equal a.started_at_unix b.started_at_unix

let equal_turn_response_channel a b =
  match a, b with
  | Channel_none, Channel_none
  | Channel_thinking, Channel_thinking
  | Channel_text, Channel_text -> true
  | Channel_prefill a, Channel_prefill b ->
      Int.equal a.processed_tokens b.processed_tokens && Int.equal a.total_tokens b.total_tokens
  | (Channel_none | Channel_prefill _ | Channel_thinking | Channel_text), _ -> false

let turn_tool_stage_tag = function
  | Tool_requested -> 0
  | Tool_executing -> 1

let equal_turn_tool_cohort (a : turn_tool_cohort) (b : turn_tool_cohort) =
  Int.equal a.batch_index b.batch_index
  && Int.equal a.batch_size b.batch_size
  && Bool.equal a.concurrent b.concurrent

let turn_tool_reach_tag = function
  | Reach_masc_state -> 0
  | Reach_sandbox -> 1
  | Reach_network -> 2
  | Reach_model_provider -> 3

let equal_turn_tool_reach a b = Int.equal (turn_tool_reach_tag a) (turn_tool_reach_tag b)

let equal_turn_open_activity (a : turn_open_activity) (b : turn_open_activity) =
  match a, b with
  | Open_response a, Open_response b ->
      equal_turn_response_channel a.channel b.channel
      && Float.equal a.started_at_unix b.started_at_unix
      && Float.equal a.since_unix b.since_unix
  | Open_tool a, Open_tool b ->
      Option.equal String.equal a.tool_use_id b.tool_use_id
      && String.equal a.name b.name
      && Int.equal (turn_tool_stage_tag a.stage) (turn_tool_stage_tag b.stage)
      && Float.equal a.started_at_unix b.started_at_unix
      && Float.equal a.since_unix b.since_unix
      && Option.equal equal_turn_tool_cohort a.cohort b.cohort
      && Option.equal equal_turn_tool_reach a.reach b.reach
  | Open_response _, Open_tool _ | Open_tool _, Open_response _ -> false

let equal_turn_preview (a : turn_preview) (b : turn_preview) =
  String.equal a.status_text b.status_text
  && equal_turn_preview_activity a.activity b.activity
  && String.equal a.text_tail b.text_tail
  && Option.equal String.equal a.last_tool b.last_tool
  && Float.equal a.updated_at_unix b.updated_at_unix
  && Option.equal Int.equal a.revision b.revision
  && Option.equal equal_turn_preparation a.preparation b.preparation
  && Option.equal
       (fun a b ->
         Option.equal String.equal a.task_id b.task_id
         && List.equal equal_start_reason a.start_reasons b.start_reasons)
       a.work_context b.work_context
  && Option.equal (List.equal equal_turn_open_activity) a.open_activities b.open_activities

let equal_active_turn (a : active_turn) (b : active_turn) =
  equal_turn_lane a.lane b.lane
  && Option.equal String.equal a.turn_ref b.turn_ref
  && Float.equal a.started_at_unix b.started_at_unix
  && String.equal a.interrupt_token b.interrupt_token
  && Option.equal Int.equal a.preview_observed_through b.preview_observed_through
  && Option.equal equal_turn_preview a.preview b.preview

let prefix_before_dash name =
  match String.index_opt name '-' with
  | Some idx when idx > 0 -> Some (String.sub name 0 idx)
  | Some _ | None -> None

let classify_company_single ~group _name =
  match group with
  | Some g when not (String.equal (String.trim g) "") -> Some (String.trim g)
  | Some _ | None -> None

let company_sort_rank = function
  | "Other" -> 1
  | _ -> 0

let pulse_window_slots_24h = 48

let slot_start_of_unix now_unix =
  Int.of_float (Float.floor (now_unix /. Float.of_int turn_slot_seconds))
  * turn_slot_seconds

let pulse_window_bounds ~now_unix =
  let current_slot = slot_start_of_unix now_unix in
  let window_start =
    current_slot - ((pulse_window_slots_24h - 1) * turn_slot_seconds)
  in
  (window_start, current_slot)

let aligned_24h_slot_counts ~now_unix { slots; known_since = _ } =
  let window_start, current_slot = pulse_window_bounds ~now_unix in
  let counts = Array.make pulse_window_slots_24h 0 in
  List.iter
    (fun (s : turn_slot) ->
      if s.starts_at >= window_start && s.starts_at <= current_slot then
        let delta = s.starts_at - window_start in
        if delta mod turn_slot_seconds = 0 then
          let idx = delta / turn_slot_seconds in
          if idx >= 0 && idx < pulse_window_slots_24h then
            Array.unsafe_set counts idx (s.ok + s.failed))
    slots;
  counts

let sparkline_24h_of_pulse ~now_unix pulse =
  Array.to_list
    (Array.map Float.of_int (aligned_24h_slot_counts ~now_unix pulse))

let turns_24h_of_pulse ~now_unix ({ slots; known_since = _ } as pulse) =
  let window_start, current_slot = pulse_window_bounds ~now_unix in
  let rec loop prev_start total = function
    | [] -> Some total
    | (s : turn_slot) :: rest ->
        if s.starts_at >= window_start && s.starts_at <= current_slot then
          let delta = s.starts_at - window_start in
          if delta mod turn_slot_seconds = 0 then
            if s.starts_at > prev_start then
              loop s.starts_at (total + s.ok + s.failed) rest
            else None
          else loop prev_start total rest
        else loop prev_start total rest
  in
  match loop min_int 0 slots with
  | Some total -> total
  | None -> Array.fold_left ( + ) 0 (aligned_24h_slot_counts ~now_unix pulse)

let turn_outcome_breakdown_24h ~now_unix { slots; known_since = _ } =
  let window_start, current_slot = pulse_window_bounds ~now_unix in
  List.fold_left
    (fun (ok_n, rest_n, fail_n) (s : turn_slot) ->
      if s.starts_at >= window_start && s.starts_at <= current_slot then
        (ok_n + s.ok, rest_n + s.rested, fail_n + s.failed)
      else (ok_n, rest_n, fail_n))
    (0, 0, 0) slots

let build_company_resolver (keepers : keeper_summary list) =
  let prefix_counts = ref None in
  List.iter
    (fun (k : keeper_summary) ->
      match classify_company_single ~group:k.group k.name with
      | Some _ -> ()
      | None -> (
          match prefix_before_dash k.name with
          | Some p ->
              let tbl =
                match !prefix_counts with
                | Some t -> t
                | None ->
                    let t = Hashtbl.create 16 in
                    prefix_counts := Some t;
                    t
              in
              let prev =
                match Hashtbl.find_opt tbl p with Some c -> c | None -> 0
              in
              Hashtbl.replace tbl p (prev + 1)
          | None -> ()))
    keepers;
  fun (k : keeper_summary) ->
    match classify_company_single ~group:k.group k.name with
    | Some c -> c
    | None -> (
        match (!prefix_counts, prefix_before_dash k.name) with
        | Some tbl, Some p -> (
            match Hashtbl.find_opt tbl p with
            | Some c when c >= 2 -> p
            | Some _ | None -> "Other")
        | _, _ -> "Other")

let count_companies (keepers : keeper_summary list) =
  match keepers with
  | [] -> 0
  | _ ->
      let resolve_company = build_company_resolver keepers in
      let seen : (string, unit) Hashtbl.t = Hashtbl.create 16 in
      List.iter
        (fun (k : keeper_summary) ->
          let comp = resolve_company k in
          if not (Hashtbl.mem seen comp) then Hashtbl.add seen comp ())
        keepers;
      Hashtbl.length seen

let group_by_company ?(attention = []) ?(sandbox_profiles = [])
    ?(keeper_costs_24h = []) ?now_unix ?(turn_pulses = []) keepers =
  let resolve_company = build_company_resolver keepers in
  let profile_tbl =
    if sandbox_profiles = [] then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length sandbox_profiles)) in
      List.iter (fun (n, p) -> Hashtbl.replace tbl n p) sandbox_profiles;
      Some tbl
    end
  in
  let cost_tbl =
    if keeper_costs_24h = [] then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length keeper_costs_24h)) in
      List.iter (fun (n, c) -> Hashtbl.replace tbl n c) keeper_costs_24h;
      Some tbl
    end
  in
  let pulse_tbl =
    if turn_pulses = [] || Option.is_none now_unix then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length turn_pulses)) in
      List.iter (fun (n, p) -> Hashtbl.replace tbl n p) turn_pulses;
      Some tbl
    end
  in
  let attn_tbl =
    if attention = [] then None
    else begin
      let tbl = Hashtbl.create (max 8 (List.length attention)) in
      List.iter
        (fun (item : attention_item) ->
          match item.keeper with
          | Some kn ->
              let prev = Option.value ~default:0 (Hashtbl.find_opt tbl kn) in
              Hashtbl.replace tbl kn (prev + 1)
          | None -> ())
        attention;
      Some tbl
    end
  in
  let buckets : (string, keeper_summary list) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (k : keeper_summary) ->
      let comp = resolve_company k in
      let k' = if String.equal k.company comp then k else { k with company = comp } in
      let prev =
        match Hashtbl.find_opt buckets comp with Some l -> l | None -> []
      in
      Hashtbl.replace buckets comp (k' :: prev))
    keepers;
  let groups =
    Hashtbl.fold
      (fun company rev_members acc ->
        let members =
          List.sort
            (fun (a : keeper_summary) (b : keeper_summary) ->
              String.compare a.name b.name)
            rev_members
        in
        let running_count = ref 0 in
        let working_count = ref 0 in
        let failing_count = ref 0 in
        let paused_count = ref 0 in
        let attention_count = ref 0 in
        let microvm_count = ref 0 in
        let ssh_count = ref 0 in
        let docker_count = ref 0 in
        let turns_24h = ref 0 in
        let cost_24h_usd = ref 0.0 in
        let spark_sums = ref None in
        List.iter
          (fun (k : keeper_summary) ->
            (match k.health with
            | Keeper_failing -> incr failing_count
            | Keeper_offline -> ()
            | Keeper_paused -> incr paused_count
            | Keeper_healthy | Keeper_working | Keeper_booting | Keeper_idle
            | Keeper_degraded | Keeper_recovering
              when k.paused ->
                incr paused_count
            | Keeper_working | Keeper_booting ->
                incr running_count;
                incr working_count
            | Keeper_healthy | Keeper_degraded | Keeper_recovering ->
                incr running_count
            | Keeper_idle ->
                if k.keepalive_running then incr running_count);
            (match attn_tbl with
            | None -> ()
            | Some tbl -> (
                match Hashtbl.find_opt tbl k.name with
                | Some n -> attention_count := !attention_count + n
                | None -> ()));
            (match profile_tbl with
            | None -> ()
            | Some tbl -> (
                match Hashtbl.find_opt tbl k.name with
                | Some Profile_microvm -> incr microvm_count
                | Some Profile_remote_ssh -> incr ssh_count
                | Some Profile_docker -> incr docker_count
                | Some (Profile_other _) | None -> ()));
            (match (now_unix, pulse_tbl) with
            | Some now, Some tbl -> (
                match Hashtbl.find_opt tbl k.name with
                | Some pulse ->
                    let counts = aligned_24h_slot_counts ~now_unix:now pulse in
                    let out =
                      match !spark_sums with
                      | Some arr -> arr
                      | None ->
                          let arr = Array.make pulse_window_slots_24h 0.0 in
                          spark_sums := Some arr;
                          arr
                    in
                    let member_turns = ref 0 in
                    for i = 0 to pulse_window_slots_24h - 1 do
                      let n = Array.unsafe_get counts i in
                      member_turns := !member_turns + n;
                      if n > 0 then
                        Array.unsafe_set out i
                          (Array.unsafe_get out i +. Float.of_int n)
                    done;
                    turns_24h := !turns_24h + !member_turns
                | None -> ())
            | Some _, None | None, (Some _ | None) -> ());
            (match cost_tbl with
            | None -> ()
            | Some tbl -> (
                match Hashtbl.find_opt tbl k.name with
                | Some c -> cost_24h_usd := !cost_24h_usd +. c
                | None -> ())))
          members;
        let sparkline_24h =
          match !spark_sums with
          | Some arr -> Array.to_list arr
          | None -> []
        in
        {
          company;
          keepers = members;
          running_count = !running_count;
          working_count = !working_count;
          failing_count = !failing_count;
          paused_count = !paused_count;
          attention_count = !attention_count;
          microvm_count = !microvm_count;
          ssh_count = !ssh_count;
          docker_count = !docker_count;
          turns_24h = !turns_24h;
          cost_24h_usd = !cost_24h_usd;
          sparkline_24h;
        }
        :: acc)
      buckets []
  in
  List.sort
    (fun (a : company_group) (b : company_group) ->
      let ra = company_sort_rank a.company in
      let rb = company_sort_rank b.company in
      if ra <> rb then Int.compare ra rb
      else String.compare a.company b.company)
    groups

let decode_turn_preparation json =
  let* phase =
    decode_enum ~field:"phase" turn_preparation_phase_of_string json
  in
  let* state =
    decode_enum ~field:"state" turn_preparation_state_of_string json
  in
  let* started_at_unix = required_finite_float json "started_at_unix" in
  Ok { phase; state; started_at_unix }

let decode_turn_work_context json =
  let* task_id = optional_nonblank_string json "task_id" in
  let* reasons = required_list_field json "start_reasons" in
  let* start_reasons =
    decode_list "start_reasons"
      (function
        | `String reason -> Ok (start_reason_of_string reason)
        | bad -> field_type_error "start_reasons" "a string reason" bad)
      reasons
  in
  Ok { task_id; start_reasons }

let decode_turn_open_activity json =
  let* kind = required_string_field json "kind" in
  let* started_at_unix = required_finite_float json "started_at_unix" in
  let* since_unix = required_finite_float json "since_unix" in
  match kind with
  | "response" ->
      let* channel =
        decode_enum ~field:"channel" turn_response_channel_of_string json
      in
      let* prefill = optional_object_field json "prefill" in
      let* channel =
        match channel, prefill with
        | Channel_none, Some progress ->
            let* processed_tokens = required_nonnegative_int_field progress "processed_tokens" in
            let* total_tokens = required_nonnegative_int_field progress "total_tokens" in
            if total_tokens > 0 && processed_tokens <= total_tokens
            then Ok (Channel_prefill { processed_tokens; total_tokens })
            else Error "invalid prompt prefill token counts"
        | (Channel_none | Channel_thinking | Channel_text), None -> Ok channel
        | (Channel_thinking | Channel_text), Some _
        | Channel_prefill _, _ -> Error "prompt prefill requires the waiting response channel"
      in
      Ok (Open_response { channel; started_at_unix; since_unix })
  | "tool" ->
      let* tool_use_id = optional_nonblank_string json "tool_use_id" in
      let* name = required_nonblank_string json "name" in
      let* stage = decode_enum ~field:"stage" turn_tool_stage_of_string json in
      let* cohort_obj = optional_object_field json "cohort" in
      let* cohort =
        match cohort_obj with
        | None -> Ok None
        | Some c ->
            let* batch_index = required_int_field c "batch_index" in
            let* batch_size = required_int_field c "batch_size" in
            let* concurrent = required_bool_field c "concurrent" in
            Ok (Some { batch_index; batch_size; concurrent })
      in
      let* reach = decode_optional_enum ~field:"reach" turn_tool_reach_of_string json in
      Ok
        (Open_tool
           { tool_use_id; name; stage; started_at_unix; since_unix; cohort; reach })
  | other -> Error (Printf.sprintf "unknown open activity kind %S" other)

let decode_turn_open_activities items =
  let rec loop before = function
    | [] -> Ok (List.rev before)
    | item :: rest ->
        let* activity = decode_turn_open_activity item in
        loop (activity :: before) rest
  in
  loop [] items

let decode_turn_preview json =
  let* status_text = required_string_field json "status_text" in
  let* activity =
    decode_enum ~field:"activity" turn_preview_activity_of_string json
  in
  let* text_tail = required_string_field json "text_tail" in
  let* last_tool = optional_nonblank_string json "last_tool" in
  let* last_failure = optional_nonblank_string json "last_failure" in
  let* updated_at_unix = required_finite_float json "updated_at_unix" in
  let* revision = optional_int_field json "revision" in
  let* () =
    match revision with
    | Some value when value < 1 -> Error "preview revision must be positive"
    | Some _ | None -> Ok ()
  in
  let* prep_obj = optional_object_field json "preparation" in
  let* preparation =
    match prep_obj with
    | None -> Ok None
    | Some pjson ->
        let* p = decode_turn_preparation pjson in
        Ok (Some p)
  in
  let* work_context = optional_object_field json "work_context" in
  let* work_context =
    match work_context with
    | None -> Ok None
    | Some json -> Result.map Option.some (decode_turn_work_context json)
  in
  (* A server that does not report the open work leaves the field out. *)
  let* open_activities =
    if not (has_field json "open_activities") then Ok None
    else
      Result.bind (optional_list_field json "open_activities")
        decode_turn_open_activities
      |> Result.map Option.some
  in
  Ok
    { status_text
    ; activity
    ; text_tail
    ; last_tool
    ; last_failure
    ; updated_at_unix
    ; revision
    ; preparation
    ; work_context
    ; open_activities
    }

let decode_turn_preview_update json =
  let* owner_key = required_nonblank_string json "owner_key" in
  let* owner_key =
    match Digest.BLAKE256.of_hex owner_key with
    | digest -> Ok (Digest.BLAKE256.to_hex digest)
    | exception Invalid_argument _ -> Error "invalid preview owner key"
  in
  let* json_preview = required_object_field json "preview" in
  let* preview = decode_turn_preview json_preview in
  match preview.revision with
  | None -> Error "preview update requires a revision"
  | Some _ -> Ok { owner_key; preview }

let preview_update_belongs_to_turn (update : turn_preview_update) (turn : active_turn) =
  String.equal update.owner_key
    (Sse_wire.keeper_turn_observation_key ~interrupt_token:turn.interrupt_token)

let decode_active_turn json =
  let* lane = decode_enum ~field:"lane" turn_lane_of_string json in
  let* turn_ref = optional_nonblank_string json "turn_ref" in
  let* started_at_unix = required_finite_float json "started_at_unix" in
  let* interrupt_token = required_string_field json "interrupt_token" in
  let* preview_observed_through = optional_int_field json "preview_observed_through" in
  let* prev_obj = optional_object_field json "preview" in
  let* preview =
    match prev_obj with
    | None -> Ok None
    | Some pjson ->
        let* p = decode_turn_preview pjson in
        Ok (Some p)
  in
  let preview_revision = Option.bind preview (fun preview -> preview.revision) in
  let* preview_observed_through =
    match preview_observed_through with
    | None -> Ok preview_revision
    | Some value when value >= 0
                      && Option.compare Int.compare preview_revision (Some value) <= 0 ->
        Ok (Some value)
    | Some _ -> Error "invalid preview observation revision"
  in
  Ok
    {
      lane;
      turn_ref;
      started_at_unix;
      interrupt_token;
      preview_observed_through;
      preview;
    }

let gql_nonblank_opt raw =
  let trimmed = String.trim raw in
  if String.equal trimmed "" then None else Some trimmed

let gql_require_nonblank ~field raw =
  match gql_nonblank_opt raw with
  | Some v -> Ok v
  | None -> Error (Printf.sprintf "field %S must not be blank" field)

let gql_require_finite_float ~field v =
  if Float.is_finite v then Ok v
  else Error (Printf.sprintf "field %S must be a finite number" field)

let turn_lane_of_gql = function
  | Keeper_turns_graphql_t.Lane_autonomous -> Lane_proactive
  | Keeper_turns_graphql_t.Lane_chat_operation -> Lane_chat
  | Keeper_turns_graphql_t.Lane_maintenance -> Lane_maintenance

let turn_activity_of_gql = function
  | Keeper_turns_graphql_t.Act_preparing -> Preview_preparing
  | Keeper_turns_graphql_t.Act_awaiting_response -> Preview_waiting
  | Keeper_turns_graphql_t.Act_receiving_response -> Preview_streaming
  | Keeper_turns_graphql_t.Act_tool_observed -> Preview_tool_observed
  | Keeper_turns_graphql_t.Act_failed -> Preview_failed

let turn_preparation_phase_of_gql = function
  | Keeper_turns_graphql_t.Phase_task -> Prep_task
  | Keeper_turns_graphql_t.Phase_world -> Prep_world
  | Keeper_turns_graphql_t.Phase_context -> Prep_context
  | Keeper_turns_graphql_t.Phase_prompt -> Prep_prompt
  | Keeper_turns_graphql_t.Phase_tools -> Prep_tools
  | Keeper_turns_graphql_t.Phase_skills -> Prep_skills
  | Keeper_turns_graphql_t.Phase_lane_inputs -> Prep_lane_inputs
  | Keeper_turns_graphql_t.Phase_workspace_memory -> Prep_workspace_memory
  | Keeper_turns_graphql_t.Phase_wiki -> Prep_wiki

let turn_preparation_state_of_gql = function
  | Keeper_turns_graphql_t.State_active -> Prep_active
  | Keeper_turns_graphql_t.State_prepared -> Prep_prepared
  | Keeper_turns_graphql_t.State_rejected -> Prep_rejected
  | Keeper_turns_graphql_t.State_raised -> Prep_raised
  | Keeper_turns_graphql_t.State_cancelled -> Prep_cancelled

let decode_gql_open_activity = function
  | Keeper_turns_graphql_t.KeeperTurnOpenResponse r ->
      let* started_at_unix =
        gql_require_finite_float ~field:"startedAtUnix" r.resp_started_at_unix
      in
      let* since_unix =
        gql_require_finite_float ~field:"sinceUnix" r.resp_since_unix
      in
      let* channel =
        match (r.resp_channel, r.resp_prefill) with
        | Keeper_turns_graphql_t.Chan_prefill, Some p ->
            if
              p.processed_tokens >= 0
              && p.total_tokens > 0
              && p.processed_tokens <= p.total_tokens
            then
              Ok
                (Channel_prefill
                   {
                     processed_tokens = p.processed_tokens;
                     total_tokens = p.total_tokens;
                   })
            else Error "invalid prompt prefill token counts"
        | Keeper_turns_graphql_t.Chan_prefill, None ->
            Error "prefill response channel requires prefill token counts"
        | Keeper_turns_graphql_t.Chan_no_content, None -> Ok Channel_none
        | Keeper_turns_graphql_t.Chan_thinking, None -> Ok Channel_thinking
        | Keeper_turns_graphql_t.Chan_text, None -> Ok Channel_text
        | ( ( Keeper_turns_graphql_t.Chan_no_content
            | Keeper_turns_graphql_t.Chan_thinking
            | Keeper_turns_graphql_t.Chan_text )
          , Some _ ) ->
            Error "prompt prefill requires the prefill response channel"
      in
      Ok (Open_response { channel; started_at_unix; since_unix })
  | Keeper_turns_graphql_t.KeeperTurnOpenTool t ->
      let* started_at_unix =
        gql_require_finite_float ~field:"startedAtUnix" t.tool_started_at_unix
      in
      let* since_unix =
        gql_require_finite_float ~field:"sinceUnix" t.tool_since_unix
      in
      let* name = gql_require_nonblank ~field:"name" t.tool_name in
      let tool_use_id = Option.bind t.tool_use_id gql_nonblank_opt in
      let stage =
        match t.tool_stage with
        | Keeper_turns_graphql_t.Stage_requested -> Tool_requested
        | Keeper_turns_graphql_t.Stage_executing -> Tool_executing
      in
      let cohort =
        Option.map
          (fun (c : Keeper_turns_graphql_t.keeper_turn_tool_cohort) ->
            {
              batch_index = c.batch_index;
              batch_size = c.batch_size;
              concurrent = c.concurrent;
            })
          t.tool_cohort
      in
      let* reach =
        match Option.bind t.tool_reach gql_nonblank_opt with
        | None -> Ok None
        | Some raw -> (
            match turn_tool_reach_of_string raw with
            | Some r -> Ok (Some r)
            | None -> Error (Printf.sprintf "unknown open activity reach %S" raw))
      in
      Ok
        (Open_tool
           { tool_use_id; name; stage; started_at_unix; since_unix; cohort; reach })

let decode_gql_turn_preview (p : Keeper_turns_graphql_t.keeper_turn_preview) =
  let* updated_at_unix =
    gql_require_finite_float ~field:"updatedAtUnix" p.updated_at_unix
  in
  let* () =
    if p.revision >= 1 then Ok ()
    else Error "preview revision must be positive"
  in
  let* preparation =
    match p.preparation with
    | None -> Ok None
    | Some prep ->
        let* started_at_unix =
          gql_require_finite_float ~field:"preparation.startedAtUnix"
            prep.prep_started_at_unix
        in
        Ok
          (Some
             {
               phase = turn_preparation_phase_of_gql prep.prep_phase;
               state = turn_preparation_state_of_gql prep.prep_state;
               started_at_unix;
             })
  in
  let work_context =
    Option.map
      (fun (w : Keeper_turns_graphql_t.keeper_turn_work_context) ->
        {
          task_id = Option.bind w.work_task_id gql_nonblank_opt;
          start_reasons = List.map start_reason_of_string w.start_reasons;
        })
      p.work_context
  in
  let* open_activities =
    decode_list "openActivities" decode_gql_open_activity p.open_activities
  in
  Ok
    {
      status_text = p.status_text;
      activity = turn_activity_of_gql p.activity;
      text_tail = p.text_tail;
      last_tool = Option.bind p.last_tool gql_nonblank_opt;
      last_failure = Option.bind p.last_failure gql_nonblank_opt;
      updated_at_unix;
      revision = Some p.revision;
      preparation;
      work_context;
      open_activities = Some open_activities;
    }

let decode_gql_active_turn (t : Keeper_turns_graphql_t.keeper_active_turn) =
  let* started_at_unix =
    gql_require_finite_float ~field:"startedAtUnix" t.started_at_unix
  in
  let* preview =
    match t.preview with
    | None -> Ok None
    | Some p ->
        let* decoded = decode_gql_turn_preview p in
        Ok (Some decoded)
  in
  let preview_revision = Option.bind preview (fun p -> p.revision) in
  let* preview_observed_through =
    if
      t.preview_observed_through >= 0
      && Option.compare Int.compare preview_revision
           (Some t.preview_observed_through)
         <= 0
    then Ok (Some t.preview_observed_through)
    else Error "invalid preview observation revision"
  in
  Ok
    {
      lane = turn_lane_of_gql t.lane;
      turn_ref = Option.bind t.turn_ref gql_nonblank_opt;
      started_at_unix;
      interrupt_token = t.interrupt_token;
      preview_observed_through;
      preview;
    }

let decode_gql_keeper_turn_entry = function
  | Keeper_turns_graphql_t.KeeperTurnReady row ->
      let* keeper_name =
        gql_require_nonblank ~field:"keeperName" row.ready_keeper_name
      in
      let chat_control_token = gql_nonblank_opt row.chat_control_token in
      let* state =
        match row.turn with
        | None -> Ok Turn_idle
        | Some t ->
            let* active = decode_gql_active_turn t in
            Ok (Turn_active active)
      in
      Ok { keeper_name; chat_control_token; state }
  | Keeper_turns_graphql_t.KeeperTurnUnavailable row ->
      let* keeper_name =
        gql_require_nonblank ~field:"keeperName" row.unavail_keeper_name
      in
      Ok
        {
          keeper_name;
          chat_control_token = None;
          state = Turn_unavailable row.detail;
        }

let decode_keeper_turns_root json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  try
    Ok
      (Keeper_turns_graphql_j.query_root_of_string
         (Yojson.Safe.to_string data))
  with
  | Atdgen_runtime.Oj_run.Error msg ->
      Error ("keeperTurns GraphQL decode failed: " ^ msg)
  | Yojson.Json_error msg ->
      Error ("keeperTurns GraphQL JSON error: " ^ msg)

let decode_keeper_turns json =
  let* root = decode_keeper_turns_root json in
  decode_list "keeperTurns.keepers" decode_gql_keeper_turn_entry
    root.Keeper_turns_graphql_t.keeper_turns.keepers

let keeper_turns_observer_instance_id json =
  match decode_keeper_turns_root json with
  | Ok root ->
      gql_nonblank_opt
        root.Keeper_turns_graphql_t.keeper_turns.observer_instance_id
  | Error _ -> None


let with_validated_turn_slot slot ~on_ok =
  let* starts_at = required_int_field slot "starts_at" in
  let count = required_nonnegative_int_field slot in
  let* ok = count "ok" in
  let* rested = count "rested" in
  let* failed = count "failed" in
  let* scheduled = count "scheduled" in
  let* reacted = count "reacted" in
  let* chat = count "chat" in
  let* own = count "own" in
  let* unknown = count "unknown" in
  if starts_at mod turn_slot_seconds <> 0 then
    Error
      (Printf.sprintf "recent_turns slot %d is not on a half-hour boundary"
         starts_at)
  else if scheduled + reacted + chat + own + unknown <> ok + rested + failed then
    Error
      (Printf.sprintf
         "recent_turns slot %d: causes do not add up to its outcomes" starts_at)
  else
    on_ok ~starts_at ~ok ~rested ~failed ~scheduled ~reacted ~chat ~own ~unknown

let decode_turn_slot slot =
  with_validated_turn_slot slot
    ~on_ok:(fun ~starts_at ~ok ~rested ~failed ~scheduled ~reacted ~chat ~own
                ~unknown ->
      Ok
        {
          starts_at;
          ok;
          rested;
          failed;
          scheduled;
          reacted;
          chat;
          own;
          unknown;
        })

let validate_turn_slot_starts_at slot =
  with_validated_turn_slot slot
    ~on_ok:(fun ~starts_at ~ok:_ ~rested:_ ~failed:_ ~scheduled:_ ~reacted:_
                ~chat:_ ~own:_ ~unknown:_ ->
      Ok starts_at)

let rec turn_slots_strictly_ascending prev = function
  | [] -> true
  | (s : turn_slot) :: rest ->
      s.starts_at > prev && turn_slots_strictly_ascending s.starts_at rest

let decode_turn_pulse json =
  match optional_object_field json "recent_turns" with
  | Error _ as err -> err
  | Ok None -> Ok None
  | Ok (Some rt) ->
      let* known_since = required_nonnegative_float rt "known_since" in
      let* raw_slots = optional_list_field rt "slots" in
      let* slots = decode_list "recent_turns.slots" decode_turn_slot raw_slots in
      if turn_slots_strictly_ascending min_int slots then
        Ok (Some { known_since; slots })
      else
        let oldest_first =
          List.sort (fun (a : turn_slot) b -> Int.compare a.starts_at b.starts_at) slots
        in
        let rec repeated = function
          | (a : turn_slot) :: (b :: _ as rest) ->
              if a.starts_at = b.starts_at then Some a.starts_at else repeated rest
          | [ _ ] | [] -> None
        in
        (match repeated oldest_first with
         | Some starts_at ->
             Error (Printf.sprintf "recent_turns holds slot %d twice" starts_at)
         | None -> Ok (Some { known_since; slots = oldest_first }))

(* Validate [recent_turns] without allocating [turn_slot] records or sorting
   when timestamps are already strictly ascending (common server output). *)
let validate_turn_pulse json =
  match optional_object_field json "recent_turns" with
  | Error _ as err -> err
  | Ok None -> Ok ()
  | Ok (Some rt) ->
      let* _known_since = required_nonnegative_float rt "known_since" in
      let* raw_slots = optional_list_field rt "slots" in
      let seen : (int, unit) Hashtbl.t option ref = ref None in
      let rec check prev idx = function
        | [] -> Ok ()
        | slot :: rest -> (
            match validate_turn_slot_starts_at slot with
            | Error msg ->
                Error (Printf.sprintf "recent_turns.slots[%d]: %s" idx msg)
            | Ok starts_at -> (
                match !seen with
                | Some tbl ->
                    if Hashtbl.mem tbl starts_at then
                      Error
                        (Printf.sprintf "recent_turns holds slot %d twice"
                           starts_at)
                    else begin
                      Hashtbl.add tbl starts_at ();
                      check starts_at (idx + 1) rest
                    end
                | None ->
                    if starts_at > prev then check starts_at (idx + 1) rest
                    else if starts_at = prev then
                      Error
                        (Printf.sprintf "recent_turns holds slot %d twice"
                           starts_at)
                    else begin
                      let tbl = Hashtbl.create (max 16 (idx + 8)) in
                      let rec seed n = function
                        | _ when n >= idx -> ()
                        | s :: tl -> (
                            match required_int_field s "starts_at" with
                            | Ok ts ->
                                Hashtbl.replace tbl ts ();
                                seed (n + 1) tl
                            | Error _ -> seed (n + 1) tl)
                        | [] -> ()
                      in
                      seed 0 raw_slots;
                      if Hashtbl.mem tbl starts_at then
                        Error
                          (Printf.sprintf "recent_turns holds slot %d twice"
                             starts_at)
                      else begin
                        Hashtbl.add tbl starts_at ();
                        seen := Some tbl;
                        check starts_at (idx + 1) rest
                      end
                    end))
      in
      check min_int 0 raw_slots

let decode_lane_turn_count ~observed_at json =
  match optional_object_field json "runtime_lane_observation" with
  | Error _ | Ok None -> Observed.unreported
  | Ok (Some obs) -> (
      match optional_object_field obs "turn" with
      | Error _ | Ok None -> Observed.unreported
      | Ok (Some turn_obj) -> (
          match optional_int_field turn_obj "turn_count" with
          | Ok (Some n) when n >= 0 -> Observed.known ~observed_at n
          | Ok (Some _) | Ok None | Error _ -> Observed.unreported))

let context_unavailable_reason_of_string = function
  | "context_measurement_missing" -> Some Context_measurement_missing
  | "turn_record_undecodable" -> Some Context_record_undecodable
  | "turn_record_read_failed" -> Some Context_record_read_failed
  | "turn_record_without_usage" -> Some Context_record_without_usage
  | "turn_record_trace_mismatch" -> Some Context_trace_mismatch
  | "conversation_cumulative_usage" -> Some Context_cumulative_usage
  | "turn_total_usage" -> Some Context_turn_total_usage
  | "usage_scope_unavailable" -> Some Context_usage_scope_unavailable
  | "context_tokens_exceed_window" -> Some Context_tokens_exceed_window
  | "context_input_estimate" -> Some Context_input_estimate
  | "input_provenance_unavailable" -> Some Context_input_provenance_unavailable
  | _ -> None

(* The row carries Keeper_context_observation_projection's fields.
   [context_provenance] says whether [context_ratio] measured a dispatched
   request; any other provenance names the reason in
   [context_metrics_unavailable_reason] and may carry an estimate. A row
   without [context_provenance] is a server that reported no context. *)
let decode_context_reading ~observed_at json =
  if not (has_field json "context_provenance") then Ok Observed.unreported
  else
    let* provenance = required_nonblank_string json "context_provenance" in
    match provenance with
    | "measured" ->
        let* tokens = required_int_field json "context_tokens" in
        let* window = required_nullable_int_field json "context_max" in
        let* ratio = optional_finite_float json "context_ratio" in
        let* context = optional_object_field json "context" in
        let* measured_at_unix, absolute_turn =
          match context with
          | None -> Ok (None, None)
          | Some ctx ->
              let* at = decode_optional_timestamp_unix ctx "observed_at" in
              let* turn = optional_int_field ctx "absolute_turn" in
              Ok (at, turn)
        in
        Ok
          (Observed.known ~observed_at
             (Context_measured
                { ratio; tokens; window; absolute_turn; measured_at_unix }))
    | "estimated" | "unavailable" ->
        let* reason =
          decode_enum ~field:"context_metrics_unavailable_reason"
            context_unavailable_reason_of_string json
        in
        let* estimated_ratio =
          optional_finite_float json "estimated_context_ratio"
        in
        Ok
          (Observed.known ~observed_at
             (Context_not_measured { reason; estimated_ratio }))
    | other ->
        Error (Printf.sprintf "unknown context_provenance value %S" other)

let decode_keeper_summary ~observed_at json =
  let* name = required_nonblank_string json "name" in
  let* group = optional_nonblank_string json "group" in
  let* health = decode_enum ~field:"health" keeper_health_of_string json in
  let* attention =
    let* attention_obj = optional_object_field json "attention" in
    match attention_obj with
    | None -> Ok None
    | Some obj ->
        let* state = decode_enum ~field:"state" keeper_attention_of_string obj in
        Ok (Some state)
  in
  (* A fault the Keeper's next attempt clears is its provider's, said where
     the provider is shown, so the fleet reads such a Keeper as recovering
     rather than failing. *)
  let health =
    match (health, attention) with
    | Keeper_failing, Some Attention_retrying -> Keeper_recovering
    | ( ( Keeper_healthy | Keeper_working | Keeper_idle | Keeper_degraded
        | Keeper_recovering | Keeper_failing | Keeper_paused | Keeper_offline
        | Keeper_booting ),
        (Some (Attention_clear | Attention_retrying | Attention_blocked) | None) ) ->
        health
  in
  let* paused = required_bool_field json "paused" in
  let* keepalive_running = required_bool_field json "keepalive_running" in
  let* activation_mode =
    decode_enum ~field:"activation_mode" activation_mode_of_string json
  in
  let* runtime_id = required_string_field json "runtime_id" in
  let* model_id = optional_nonblank_string json "model_id" in
  let* current_task_id = optional_nonblank_string json "current_task_id" in
  let* context = decode_context_reading ~observed_at json in
  let* total_turns_raw = observed_int ~observed_at json "total_turns" in
  let total_turns =
    match total_turns_raw with
    | Observed.Value _ -> total_turns_raw
    | Observed.Absent | Observed.Unreported | Observed.Loading _ | Observed.Failed _ -> (
        match decode_lane_turn_count ~observed_at json with
        | Observed.Value _ as v -> v
        | Observed.Absent | Observed.Unreported | Observed.Loading _ | Observed.Failed _ ->
            total_turns_raw)
  in
  let* last_turn_at_unix =
    decode_optional_timestamp_unix json "last_turn_at_unix"
  in
  let* active_turn =
    let* turn_obj = optional_object_field json "active_turn" in
    match turn_obj with
    | None -> Ok None
    | Some obj ->
        let* t = decode_active_turn obj in
        Ok (Some t)
  in
  (* Validate recent_turns strictly so a malformed pulse fails roster decode;
     actual 24h sparklines and sums are projected from [turn_pulses] against
     current wall time at render/selector time (Issue #54536). *)
  let* () = validate_turn_pulse json in
  let company =
    match classify_company_single ~group name with
    | Some c -> c
    | None -> "Other"
  in
  Ok
    {
      name;
      group;
      company;
      health;
      paused;
      keepalive_running;
      activation_mode;
      runtime_id;
      model_id;
      current_task_id;
      context;
      total_turns;
      last_turn_at_unix;
      active_turn;
    }

(* The gate roster lists a keeper whose effective meta did not read as a row
   with [name] and an [effective_meta_error] object but no health, runtime or
   activation fields (Keeper_tool_surface_ops.keeper_list_error_row_json).
   Such a row decodes apart from the summaries, so one broken keeper TOML
   does not fail the whole roster. A keeper declared in config that has never
   started is a row with [declaration_only = true] and the checks it still
   needs (Keeper_declared_roster.to_json); it has no runtime fields either. *)
type roster_row =
  | Roster_keeper of keeper_summary
  | Roster_unreadable of unreadable_keeper
  | Roster_declared of declared_keeper

let decode_preparation_requirement = function
  | `String "runtime_check_required" -> Ok Runtime_check_required
  | `String "sandbox_check_required" -> Ok Sandbox_check_required
  | `String "declaration_invalid" -> Ok Declaration_invalid
  | `String other ->
      Error (Printf.sprintf "unknown preparation_requirements value %S" other)
  | bad -> field_type_error "preparation_requirements" "a string" bad

let decode_roster_row ~observed_at json =
  let* declaration_only = optional_bool_field json "declaration_only" in
  match declaration_only with
  | Some true ->
      let* name = required_nonblank_string json "name" in
      let* codes = required_list_field json "preparation_requirements" in
      let* requirements =
        decode_list "preparation_requirements" decode_preparation_requirement
          codes
      in
      Ok (Roster_declared { name; requirements })
  | None | Some false -> (
      let* meta_error = optional_object_field json "effective_meta_error" in
      match meta_error with
      | Some err ->
          let* name = required_nonblank_string json "name" in
          let* reason = required_string_field err "message" in
          Ok (Roster_unreadable { name; reason })
      | None ->
          let* summary = decode_keeper_summary ~observed_at json in
          Ok (Roster_keeper summary))

let decode_keepers_roster ~observed_at json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "keepers" in
  let* rows = decode_list "keepers" (decode_roster_row ~observed_at) items in
  let keepers =
    List.filter_map
      (function
        | Roster_keeper k -> Some k
        | Roster_unreadable _ | Roster_declared _ -> None)
      rows
  in
  let unreadable =
    List.filter_map
      (function
        | Roster_unreadable u -> Some u
        | Roster_keeper _ | Roster_declared _ -> None)
      rows
  in
  let declared =
    List.filter_map
      (function
        | Roster_declared d -> Some d
        | Roster_keeper _ | Roster_unreadable _ -> None)
      rows
  in
  Ok ({ keepers; unreadable; declared } : keepers_roster)

let sandbox_profile_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "microvm" -> Profile_microvm
  | "remote_ssh" | "ssh" -> Profile_remote_ssh
  | "docker" -> Profile_docker
  | other -> Profile_other other

let decode_milli_string json key =
  match member key json with
  | `String s when not (String.equal (String.trim s) "") -> Ok (String.trim s)
  | `Int i when i >= 0 -> Ok (Int.to_string i)
  | bad -> field_type_error key "a non-negative milli string or integer" bad

(* [candle] is Candle_observation.to_json: [status] names the ledger state and
   only a ready ledger carries the supply amounts. *)
let decode_candle_observation_opt body =
  let* candle = optional_object_field body "candle" in
  match candle with
  | None -> Ok None
  | Some cobj -> (
      let* status = required_nonblank_string cobj "status" in
      match status with
      | "off" -> Ok (Some Candle_off)
      | "disabled" ->
          let* reason = required_string_field cobj "reason" in
          Ok (Some (Candle_disabled { reason }))
      | "ready" ->
          let* issued_milli = decode_milli_string cobj "issued_milli" in
          let* burned_milli = decode_milli_string cobj "burned_milli" in
          let* circulating_milli =
            decode_milli_string cobj "circulating_milli"
          in
          Ok
            (Some
               (Candle_ready { issued_milli; burned_milli; circulating_milli }))
      | other -> Error (Printf.sprintf "unknown candle status value %S" other))

let extract_sandbox_profile_opt obj =
  let direct =
    match optional_nonblank_string obj "sandbox_profile" with
    | Ok (Some s) -> Some (sandbox_profile_of_string s)
    | Ok None | Error _ -> None
  in
  match direct with
  | Some _ -> direct
  | None -> (
      match optional_object_field obj "meta" with
      | Ok (Some meta) -> (
          match optional_nonblank_string meta "sandbox_profile" with
          | Ok (Some s) -> Some (sandbox_profile_of_string s)
          | Ok None | Error _ -> None)
      | Ok None | Error _ -> None)

let extract_candle_balance_opt obj =
  let parse_milli = function
    | `Int i -> Some i
    | `String s -> int_of_string_opt (String.trim s)
    | `Float f when Float.is_finite f -> Some (Int.of_float f)
    | `Null | `Bool _ | `Intlit _ | `Float _ | `Assoc _ | `List _ -> None
  in
  match parse_milli (member "candle_balance_milli" obj) with
  | Some v -> Some v
  | None -> (
      match optional_object_field obj "candle" with
      | Ok (Some c) -> parse_milli (member "balance_milli" c)
      | Ok None | Error _ -> None)

let opt_str obj field =
  match optional_nonblank_string obj field with
  | Ok s -> s
  | Error _ -> None

let opt_ts obj field =
  match decode_optional_timestamp_unix obj field with
  | Ok ts -> ts
  | Error _ -> None

(* A whole count above zero, and its start: a timestamp, or null when the
   server does not know it. Any other shape is no streak -- not a streak of
   zero, and not a streak whose start is not known. *)
let extract_turn_failure_streak_opt obj =
  match optional_object_field obj "turn_failure_streak" with
  | Ok (Some streak) -> (
      match
        ( optional_int_field streak "count",
          decode_optional_timestamp_unix streak "since" )
      with
      | Ok (Some count), Ok since_unix when count > 0 ->
          Some { count; since_unix }
      | (Ok (Some _) | Ok None | Error _), (Ok _ | Error _) -> None)
  | Ok None | Error _ -> None

let extract_runtime_path_rest_opt obj =
  match optional_object_field obj "runtime_path_rest" with
  | Ok (Some r) -> (
      match (opt_str r "status", opt_str r "runtime_id") with
      | Some status, Some runtime_id ->
          Some
            {
              status;
              runtime_id;
              release_at_unix = opt_ts r "release_at";
              release_basis = opt_str r "release_basis";
            }
      | None, _ | _, None -> None)
  | Ok None | Error _ -> None

let extract_lane_failures obj =
  let fault_of_json = function
    | `Assoc _ as f -> (
        match (opt_str f "kind", opt_str f "fact") with
        | Some "binding", Some fact -> Some fact
        | Some kind, _ -> Some kind
        | None, _ -> None)
    | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _ | `String _ | `List _ ->
        None
  in
  let decode_one fobj =
    match opt_str fobj "runtime_id" with
    | None -> None
    | Some runtime_id ->
        let attempt =
          match optional_int_field fobj "attempt" with
          | Ok (Some n) -> n
          | Ok None | Error _ -> 0
        in
        let dispatch = Option.value (opt_str fobj "dispatch") ~default:"" in
        let summary =
          match opt_str fobj "summary" with
          | Some s -> s
          | None -> (
              match optional_object_field fobj "failure" with
              | Ok (Some fail_obj) ->
                  Option.value (opt_str fail_obj "summary")
                    ~default:
                      (Option.value (opt_str fail_obj "kind")
                         ~default:"candidate failed")
              | Ok None | Error _ -> "candidate failed")
        in
        let api_candidate_fault =
          fault_of_json (member "api_candidate_fault" fobj)
        in
        Some { attempt; runtime_id; dispatch; summary; api_candidate_fault }
  in
  match optional_object_field obj "runtime_lane_observation" with
  | Ok (Some obs) ->
      let ev =
        match optional_object_field obs "evidence" with
        | Ok (Some ev) -> ev
        | Ok None | Error _ -> obs
      in
      let from_failures =
        match optional_list_field ev "failures" with
        | Ok xs -> List.filter_map decode_one xs
        | Error _ -> []
      in
      let from_terminal =
        match optional_object_field ev "terminal" with
        | Ok (Some term)
          when Option.equal String.equal (opt_str term "kind") (Some "candidate") -> (
            match decode_one term with
            | Some t ->
                let dup =
                  List.exists
                    (fun (x : lane_walk_failure) ->
                      String.equal x.runtime_id t.runtime_id
                      && Int.equal x.attempt t.attempt)
                    from_failures
                in
                if dup then [] else [ t ]
            | None -> [])
        | Ok (Some _) | Ok None | Error _ -> []
      in
      from_failures @ from_terminal
  | Ok None | Error _ -> []

let extract_keeper_diagnostics obj =
  let last_failure_cause, last_failure_at_unix =
    match optional_object_field obj "last_failure" with
    | Ok (Some lf) -> (opt_str lf "cause", opt_ts lf "at_unix")
    | Ok None | Error _ -> (None, None)
  in
  let d =
    {
      phase = opt_str obj "phase";
      failing_since_unix = opt_ts obj "failing_since";
      turn_failure_streak = extract_turn_failure_streak_opt obj;
      next_action = Option.map next_action_of_string (opt_str obj "next_action");
      last_failure_cause;
      last_failure_at_unix;
      runtime_blocker_summary = opt_str obj "runtime_blocker_summary";
      runtime_blocker_signature = opt_str obj "runtime_blocker_signature";
      runtime_path_rest = extract_runtime_path_rest_opt obj;
      lane_failures = extract_lane_failures obj;
      operator_disposition =
        Option.map operator_disposition_of_string
          (opt_str obj "operator_disposition");
      operator_disposition_reason = opt_str obj "operator_disposition_reason";
    }
  in
  if
    Option.is_some d.phase
    || Option.is_some d.failing_since_unix
    || Option.is_some d.turn_failure_streak
    || Option.is_some d.next_action
    || Option.is_some d.last_failure_cause
    || Option.is_some d.runtime_blocker_summary
    || Option.is_some d.runtime_path_rest
    || d.lane_failures <> []
    || Option.is_some d.operator_disposition
  then Some d
  else None

let decode_keepers_roster_extras json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "keepers" in
  let* candle_summary = decode_candle_observation_opt body in
  let roster_total =
    match optional_int_field body "total" with
    | Ok n -> n
    | Error _ -> None
  in
  let roster_truncated =
    match decode_bool_field_or body "truncated" ~default:false with
    | Ok b -> b
    | Error _ -> false
  in
  let profiles = ref [] in
  let balances = ref [] in
  let pulses = ref [] in
  let diagnostics = ref [] in
  List.iter
    (fun item ->
      match optional_nonblank_string item "name" with
      | Ok (Some name) ->
          (match extract_sandbox_profile_opt item with
          | Some p -> profiles := (name, p) :: !profiles
          | None -> ());
          (match extract_candle_balance_opt item with
          | Some b -> balances := (name, b) :: !balances
          | None -> ());
          (* A malformed pulse fails the roster decode
             ([decode_keeper_summary]), so it never reaches here. *)
          (match decode_turn_pulse item with
          | Ok (Some pulse) -> pulses := (name, pulse) :: !pulses
          | Ok None | Error _ -> ());
          (match extract_keeper_diagnostics item with
          | Some diag -> diagnostics := (name, diag) :: !diagnostics
          | None -> ())
      | Ok None | Error _ -> ())
    items;
  Ok
    {
      sandbox_profiles = List.rev !profiles;
      candle_balances_milli = List.rev !balances;
      candle_summary;
      turn_pulses = List.rev !pulses;
      diagnostics = List.rev !diagnostics;
      roster_total;
      roster_truncated;
    }

let roster_observer_instance_id json =
  let read = let* _, body = unwrap_v2_or_raw json in
    optional_nonblank_string body "observer_instance_id" in
  match read with Ok owner -> owner | Error _ -> None

let decode_named_roster_row ~keeper ~observer_instance_id ~observed_at json =
  let* _, body = unwrap_v2_or_raw json in
  let* owner = required_nonblank_string body "observer_instance_id" in
  let* name = required_nonblank_string body "name" in
  let* items = required_list_field body "keepers" in
  let* total = required_int_field body "total" in
  let* truncated = required_bool_field body "truncated" in
  if not (String.equal owner observer_instance_id) || not (String.equal name keeper) || truncated then
    Error "Expected a complete roster result for the requested Keeper"
  else
    let* candle = decode_candle_observation_opt body in
    let* row = match total, items with
    | 0, [] -> Ok Not_listed
    | 1, [item] ->
        let* row = decode_roster_row ~observed_at item in
        (match row with
         | Roster_keeper k when String.equal k.name keeper ->
             let* pulse = decode_turn_pulse item in
             Ok (Listed (k, {
               sandbox_profile = extract_sandbox_profile_opt item;
               balance_milli = extract_candle_balance_opt item;
               pulse; diagnostics = extract_keeper_diagnostics item;
             }))
         | Roster_unreadable u when String.equal u.name keeper -> Ok (Unreadable u)
         | Roster_declared d when String.equal d.name keeper -> Ok (Declared_only d)
         | Roster_keeper _ | Roster_unreadable _ | Roster_declared _ ->
             Error "Keeper row identity mismatch")
    | _, _ -> Error "Expected one Keeper row or confirmed absence" in
    Ok (row, candle)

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
  rows : turn_record_row list;
}

(* The server clamps [limit] to this (Server_dashboard_http_keeper_read_limits
   .trajectory_max_limit). *)
let keeper_turn_records_max_limit = 500

let keeper_turn_records_path ~keeper ~limit =
  Keeper_turn_records_graphql_query.get_path ~keeper:(String.trim keeper)
    ~limit:(max 1 (min keeper_turn_records_max_limit limit))

let turn_usage_scope_of_wire : Keeper_turn_records_graphql_t.usage_scope -> turn_usage_scope =
  function
  | Per_request -> Usage_per_request
  | Turn_total -> Usage_turn_total
  | Conversation_cumulative -> Usage_conversation_cumulative
  | Unavailable -> Usage_scope_unavailable

let turn_input_provenance_of_wire :
    Keeper_turn_records_graphql_t.input_provenance -> turn_input_provenance =
  function
  | Measured_request -> Input_measured_request
  | Context_estimate -> Input_context_estimate
  | Agent_held_context -> Input_agent_held_context

(* Only the fields the context-fill rule reads are selected. *)
let decode_turn_record_row (row : Keeper_turn_records_graphql_t.row) =
  {
    absolute_turn = row.absolute_turn;
    input_tokens = row.input_tokens;
    usage_scope = turn_usage_scope_of_wire row.usage_scope;
    input_provenance = Option.map turn_input_provenance_of_wire row.input_provenance;
    context_window = row.context_window;
    provider_context_window = row.provider_context_window;
  }

let decode_keeper_turn_records json =
  let* normalized = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Keeper_turn_records_graphql_t.query_root) =
    try
      Ok
        (Keeper_turn_records_graphql_j.read_query_root
           (Yojson.Safe.init_lexer ())
           (Lexing.from_string (Yojson.Safe.to_string normalized)))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("keeper turn records GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("keeper turn records GraphQL JSON error: " ^ msg)
  in
  let records = root.keeper_turn_records in
  let* keeper =
    if String.equal (String.trim records.keeper) "" then
      Error "keeperTurnRecords keeper must not be blank"
    else Ok records.keeper
  in
  let* skipped_rows =
    if records.skipped_rows < 0 then
      Error "keeperTurnRecords skippedRows must not be negative"
    else Ok records.skipped_rows
  in
  Ok { keeper; skipped_rows; rows = List.map decode_turn_record_row records.rows }

(* The same rule Keeper_context_observation_projection applies to the newest
   record: a fill is measured only for per-request usage whose input is a
   count (a dispatched request, or the context an ACP agent counts its
   session holding), against the provider window (else the configured one),
   and never above that window. *)
let turn_record_context_fill (r : turn_record_row) =
  let measured_tokens =
    match r.usage_scope, r.input_provenance with
    | Usage_per_request, Some (Input_measured_request | Input_agent_held_context)
      -> r.input_tokens
    | Usage_per_request, (Some Input_context_estimate | None)
    | ( ( Usage_turn_total | Usage_conversation_cumulative
        | Usage_scope_unavailable )
      , ( Some
            ( Input_measured_request | Input_context_estimate
            | Input_agent_held_context )
        | None ) ) ->
        None
  in
  let window =
    match r.provider_context_window with
    | Some _ as reported -> reported
    | None -> r.context_window
  in
  match measured_tokens, window with
  | Some tokens, Some maximum
    when maximum > 0 && tokens >= 0 && tokens <= maximum ->
      Some (Float.of_int tokens /. Float.of_int maximum)
  | Some _, (Some _ | None) | None, (Some _ | None) -> None

let empty_scorecard =
  {
    tasks_done_24h = Observed.unreported;
    tasks_done_total = Observed.unreported;
    tasks_in_progress = Observed.unreported;
    tasks_claimed = Observed.unreported;
    tasks_awaiting_verification = Observed.unreported;
    tasks_todo = Observed.unreported;
    tasks_cancelled = Observed.unreported;
    goals_completed_24h = Observed.unreported;
    verifications_passed_24h = Observed.unreported;
    verifications_rejected_24h = Observed.unreported;
    board_posts_24h = Observed.unreported;
    turns_24h = Observed.unreported;
    cost_24h_usd = Observed.unreported;
  }

let decode_daily_scorecard ~observed_at json =
  let* tasks_done_24h = observed_int ~observed_at json "tasks_done_24h" in
  let* tasks_done_total = observed_int ~observed_at json "tasks_done_total" in
  let* tasks_in_progress = observed_int ~observed_at json "tasks_in_progress" in
  let* tasks_claimed = observed_int ~observed_at json "tasks_claimed" in
  let* tasks_awaiting_verification =
    observed_int ~observed_at json "tasks_awaiting_verification"
  in
  let* tasks_todo = observed_int ~observed_at json "tasks_todo" in
  let* tasks_cancelled = observed_int ~observed_at json "tasks_cancelled" in
  let* goals_completed_24h =
    observed_int ~observed_at json "goals_completed_24h"
  in
  let* verifications_passed_24h =
    observed_int ~observed_at json "verifications_passed_24h"
  in
  let* verifications_rejected_24h =
    observed_int ~observed_at json "verifications_rejected_24h"
  in
  let* board_posts_24h = observed_int ~observed_at json "board_posts_24h" in
  let* turns_24h = observed_int ~observed_at json "turns_24h" in
  let* cost_24h_usd = observed_float ~observed_at json "cost_24h_usd" in
  Ok
    {
      tasks_done_24h;
      tasks_done_total;
      tasks_in_progress;
      tasks_claimed;
      tasks_awaiting_verification;
      tasks_todo;
      tasks_cancelled;
      goals_completed_24h;
      verifications_passed_24h;
      verifications_rejected_24h;
      board_posts_24h;
      turns_24h;
      cost_24h_usd;
    }

let shell_nonneg_int ~field value =
  if value < 0 then
    Error (Printf.sprintf "field %S must be >= 0, got %d" field value)
  else Ok value

let shell_opt_nonblank = function
  | None -> None
  | Some raw ->
      let trimmed = String.trim raw in
      if String.equal trimmed "" then None else Some trimmed

let shell_opt_observed_int ~observed_at = function
  | None -> Observed.absent
  | Some n -> Observed.known ~observed_at n

let shell_opt_observed_float ~observed_at ~field = function
  | None -> Ok Observed.absent
  | Some f when Float.is_finite f -> Ok (Observed.known ~observed_at f)
  | Some _ -> Error (Printf.sprintf "field %S must be a finite number" field)

let decode_dashboard_shell_scorecard ~observed_at
    (sc : Dashboard_shell_graphql_t.dashboard_shell_scorecard) =
  let* cost_24h_usd =
    shell_opt_observed_float ~observed_at
      ~field:"dashboardShell.scorecard24h.cost24hUsd" sc.cost_24h_usd
  in
  Ok
    {
      tasks_done_24h = Observed.known ~observed_at sc.tasks_done_24h;
      tasks_done_total = Observed.known ~observed_at sc.tasks_done_total;
      tasks_in_progress = Observed.known ~observed_at sc.tasks_in_progress;
      tasks_claimed = Observed.known ~observed_at sc.tasks_claimed;
      tasks_awaiting_verification =
        Observed.known ~observed_at sc.tasks_awaiting_verification;
      tasks_todo = Observed.known ~observed_at sc.tasks_todo;
      tasks_cancelled = Observed.known ~observed_at sc.tasks_cancelled;
      goals_completed_24h =
        shell_opt_observed_int ~observed_at sc.goals_completed_24h;
      verifications_passed_24h =
        shell_opt_observed_int ~observed_at sc.verifications_passed_24h;
      verifications_rejected_24h =
        shell_opt_observed_int ~observed_at sc.verifications_rejected_24h;
      board_posts_24h = shell_opt_observed_int ~observed_at sc.board_posts_24h;
      turns_24h = shell_opt_observed_int ~observed_at sc.turns_24h;
      cost_24h_usd;
    }

let decode_dashboard_shell_group
    (g : Dashboard_shell_graphql_t.dashboard_shell_group) =
  let* group =
    match g.group with
    | None -> Ok None
    | Some raw ->
        let trimmed = String.trim raw in
        if String.equal trimmed "" then
          Error "field \"dashboardShell.groups[].group\" must not be blank"
        else Ok (Some trimmed)
  in
  let* keeper_count =
    shell_nonneg_int ~field:"dashboardShell.groups[].keeperCount" g.keeper_count
  in
  Ok { group; keeper_count; keepers = g.keepers }

let decode_dashboard_shell ~observed_at json =
  let* data = Planning_graphql_normalize.extract_normalized_data json in
  let* (root : Dashboard_shell_graphql_t.query_root) =
    try
      Ok
        (Dashboard_shell_graphql_j.query_root_of_string
           (Yojson.Safe.to_string data))
    with
    | Atdgen_runtime.Oj_run.Error msg ->
        Error ("dashboardShell GraphQL decode failed: " ^ msg)
    | Yojson.Json_error msg ->
        Error ("dashboardShell GraphQL JSON error: " ^ msg)
  in
  let shell = root.Dashboard_shell_graphql_t.dashboard_shell in
  let* generated_at_ts = parse_rfc3339_unix shell.generated_at in
  let project = shell_opt_nonblank (Some shell.status.project) in
  let version = shell_opt_nonblank shell.status.version in
  let counts = shell.counts in
  let* agents =
    shell_nonneg_int ~field:"dashboardShell.counts.agents" counts.agents
  in
  let* tasks =
    shell_nonneg_int ~field:"dashboardShell.counts.tasks" counts.tasks
  in
  let* tasks_done_24h =
    shell_nonneg_int ~field:"dashboardShell.counts.tasksDone24h"
      counts.tasks_done_24h
  in
  let* keepers =
    shell_nonneg_int ~field:"dashboardShell.counts.keepers" counts.keepers
  in
  let* total_runtimes =
    shell_nonneg_int ~field:"dashboardShell.counts.totalRuntimes"
      counts.total_runtimes
  in
  let persisted_keepers =
    shell_opt_observed_int ~observed_at counts.persisted_keepers
  in
  let configured_keepers =
    Observed.known ~observed_at counts.configured_keepers
  in
  let* scorecard_24h =
    match shell.scorecard_24h with
    | None -> Ok empty_scorecard
    | Some sc -> decode_dashboard_shell_scorecard ~observed_at sc
  in
  let* groups =
    decode_list "dashboardShell.groups" decode_dashboard_shell_group shell.groups
  in
  Ok
    {
      generated_at_unix = Some generated_at_ts;
      project;
      version;
      counts =
        {
          agents;
          tasks;
          tasks_done_24h;
          keepers;
          persisted_keepers;
          configured_keepers;
          total_runtimes;
        };
      scorecard_24h;
      groups;
    }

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

let decode_fleet_reading json =
  let* status = required_nonblank_string json "status" in
  let* operator_action_required =
    required_bool_field json "operator_action_required"
  in
  let* bootable_count = required_nonnegative_int_field json "bootable_count" in
  let* running_count = required_nonnegative_int_field json "running_count" in
  let* executable_count =
    required_nonnegative_int_field json "executable_count"
  in
  let* failing_count = required_nonnegative_int_field json "failing_count" in
  let* recovering_count =
    required_nonnegative_int_field json "recovering_count"
  in
  let* paused_count = required_nonnegative_int_field json "paused_count" in
  let* proactive_interval_sec =
    optional_int_field json "proactive_interval_sec"
  in
  Ok
    {
      status;
      operator_action_required;
      bootable_count;
      running_count;
      executable_count;
      failing_count;
      recovering_count;
      paused_count;
      proactive_interval_sec;
    }

let decode_degradation_fields json =
  let* since_unix = required_finite_float json "since" in
  let* reason = required_nonblank_string json "reason" in
  Ok { since_unix; reason }

let decode_fleet_stream_event json =
  (* Matches [Fleet_stream.encode] in [lib/fleet_stream/fleet_stream.ml]. *)
  let* event_name = required_nonblank_string json "event" in
  let* revision = required_int_field json "revision" in
  let* () =
    if revision < 1 then Error "fleet stream revision must be >= 1" else Ok ()
  in
  match event_name with
  | "snapshot" ->
      let* schema = required_int_field json "schema" in
      let* measured_at_unix = required_finite_float json "measured_at" in
      let* fleet_json = required_object_field json "fleet" in
      let* reading = decode_fleet_reading fleet_json in
      let* degraded =
        match optional_object_field json "degraded" with
        | Ok None -> Ok None
        | Ok (Some deg) ->
            let* d = decode_degradation_fields deg in
            Ok (Some d)
        | Error _ as err -> err
      in
      Ok (Fleet_snapshot { schema; revision; measured_at_unix; reading; degraded })
  | "changed" ->
      let* measured_at_unix = required_finite_float json "measured_at" in
      let* fleet_json = required_object_field json "fleet" in
      let* reading = decode_fleet_reading fleet_json in
      Ok (Fleet_changed { revision; measured_at_unix; reading })
  | "unavailable_snapshot" ->
      let* schema = required_int_field json "schema" in
      let* degradation = decode_degradation_fields json in
      Ok (Fleet_unavailable_snapshot { schema; revision; degradation })
  | "degraded" ->
      let* degradation = decode_degradation_fields json in
      Ok (Fleet_degraded { revision; degradation })
  | other -> Error (Printf.sprintf "unknown fleet stream event %S" other)

type connector_location = {
  server_name : string option;
  channel_name : string option;
}

type chat_surface =
  | Surface_dashboard
  | Surface_agent
  | Surface_broadcast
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
    }

type chat_peer =
  | Peer_keeper of string
  | Peer_external of string
  | Peer_agent_session of string
  | Peer_unresolved of string option

type chat_role =
  | Role_user
  | Role_peer of {
      peer : chat_peer;
      surface : chat_surface option;
    }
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

let retained_image_of_attachment ?caption (a : Wire_attachment.t) =
  let caption =
    match caption with
    | Some c when not (String.equal (String.trim c) "") -> Some c
    | Some _ | None -> a.filename
  in
  {
    media_path = a.url;
    caption;
    mime_type = Some a.mime_type;
    attachment_id = Some a.attachment_id;
    width = a.width;
    height = a.height;
    bytes = if a.bytes > 0 then Some a.bytes else None;
    filename = a.filename;
    kind = a.kind;
  }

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

type interrupt_skipped =
  | Skipped_not_current
  | Skipped_settling
  | Skipped_maintenance_running
  | Skipped_held_by_autonomous_turn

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
      operation_id : string option; tool_use_id : string; kind : string; reason : string option;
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
  | Chunk_error of {
      operation_id : string option;
      code : string option;
      message : string;
    }
  | Chunk_ignored

let encode_chat_submit_request req =
  (* Strict allowlist in [server_routes_http_keeper_stream.ml:366-434]:
     [request_id; name; message; turn_instructions; channel; attachments;
     since_seq; admission_intent]. *)
  let channel_field =
    match req.origin with
    | Origin_bare -> []
    | Origin_connector ch -> [ ("channel", `String ch) ]
  in
  let admission_field =
    match req.mode with
    | Follow_up -> []
    | Steer { control_token; operation_id } ->
        [
          ( "admission_intent"
          , `Assoc
              [
                ("kind", `String "interactive");
                ("control_token", `String control_token);
                ("interrupt_token", `Null);
                ("operation_id", `String operation_id);
              ] );
        ]
    | Steer_autonomous_turn { control_token; interrupt_token } ->
        [
          ( "admission_intent"
          , `Assoc
              [
                ("kind", `String "interactive");
                ("control_token", `String control_token);
                ("interrupt_token", `String interrupt_token);
                ("operation_id", `Null);
              ] );
        ]
  in
  let instructions_field =
    match req.turn_instructions with
    | None -> []
    | Some instr -> [ ("turn_instructions", `String instr) ]
  in
  let since_seq_field =
    match req.since_seq with
    | None -> []
    | Some s -> [ ("since_seq", `Int s) ]
  in
  let attachments_field =
    match req.attachments with
    | [] -> []
    | items ->
        let text_blocks =
          if String.equal (String.trim req.message) "" then []
          else [ `Assoc [ ("type", `String "text"); ("text", `String req.message) ] ]
        in
        let att_blocks = List.map Wire_attachment.encode_user_block items in
        [
          ("user_blocks", `List (text_blocks @ att_blocks));
          ("attachments", `List (List.map Wire_attachment.encode_attachment_ref items));
        ]
  in
  `Assoc
    ([
       ("request_id", `String req.request_id);
       ("name", `String req.keeper_name);
       ("message", `String req.message);
     ]
    @ channel_field @ instructions_field @ since_seq_field @ admission_field
    @ attachments_field)

let decode_connector_location json =
  let* server_name = optional_nonblank_string json "server_name" in
  let* channel_name = optional_nonblank_string json "channel_name" in
  Ok { server_name; channel_name }

(* The server's closed [Surface_ref.t] vocabulary; it rejects an unknown kind
   the same way. *)
let decode_chat_surface ~message json =
  let* kind = required_nonblank_string json "kind" in
  match kind with
  | "dashboard" -> Ok Surface_dashboard
  | "agent" -> Ok Surface_agent
  | "broadcast" -> Ok Surface_broadcast
  | "discord" ->
      let* location = decode_connector_location json in
      Ok
        (Surface_discord
           {
             reply_origin = Wire_discord_reply.decode_origin ~message ~surface:json;
             location;
           })
  | "slack" ->
      let* location = decode_connector_location json in
      Ok (Surface_slack location)
  | "webhook" -> Ok Surface_webhook
  | "gate" ->
      let* label = required_nonblank_string json "label" in
      let* location = decode_connector_location json in
      if String.equal label "telegram" then Ok (Surface_telegram location)
      else Ok (Surface_gate { label; location })
  | other -> Error (Printf.sprintf "unknown surface kind value %S" other)

type speaker_authority =
  | Authority_owner
  | Authority_keeper
  | Authority_external
  | Authority_agent_session

(* The server writes [Keeper_chat_store.speaker_authority] as these four
   labels. *)
let speaker_authority_of_string = function
  | "owner" -> Some Authority_owner
  | "keeper" -> Some Authority_keeper
  | "external" -> Some Authority_external
  | "agent_session" -> Some Authority_agent_session
  | _ -> None

(* Every Keeper input is a [user] row: the operator's, another Keeper's
   message or broadcast, a connector author's, an agent session's. Only
   [speaker_authority] says which, so a row without it is unresolved rather
   than the operator's. *)
let decode_user_role json =
  let* authority =
    decode_optional_enum ~field:"speaker_authority" speaker_authority_of_string
      json
  in
  let* speaker_id = optional_nonblank_string json "speaker_id" in
  let* speaker_name = optional_nonblank_string json "speaker_name" in
  let name = match speaker_name with Some _ -> speaker_name | None -> speaker_id in
  let peer_role peer =
    let* surface_json = optional_object_field json "surface" in
    let* surface =
      match surface_json with
      | None -> Ok None
      | Some s -> Result.map Option.some (decode_chat_surface ~message:json s)
    in
    Ok (Role_peer { peer; surface })
  in
  match authority, name with
  | Some Authority_owner, (Some _ | None) -> Ok Role_user
  | Some Authority_keeper, Some n -> peer_role (Peer_keeper n)
  | Some Authority_external, Some n -> peer_role (Peer_external n)
  | Some Authority_agent_session, Some n -> peer_role (Peer_agent_session n)
  | ( Some (Authority_keeper | Authority_external | Authority_agent_session)
    | None ),
    (Some _ | None) ->
      peer_role (Peer_unresolved speaker_id)

let decode_chat_role json =
  let* raw = required_string_field json "role" in
  match raw with
  | "operator" -> Ok Role_user
  | "user" -> decode_user_role json
  | "assistant" | "keeper" -> Ok Role_assistant
  | "system" -> Ok Role_system
  | "tool" -> Ok Role_tool
  | "request_failure" -> Ok Role_request_failure
  | other -> Error (Printf.sprintf "unknown role value %S" other)

let extract_history_thinking (json : Yojson.Safe.t) : history_thinking option =
  let nonblank_opt = function
    | Some (`String s) ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some trimmed
    | Some _ | None -> None
  in
  let push_unique rev_acc s =
    if List.exists (String.equal s) rev_acc then rev_acc else s :: rev_acc
  in
  match json with
  | `Assoc fields ->
      let rev_parts = ref [] in
      let redacted = ref false in
      let push s = rev_parts := push_unique !rev_parts s in
      (match nonblank_opt (List.assoc_opt "thinking" fields) with
      | Some s -> push s
      | None -> (
          match nonblank_opt (List.assoc_opt "reasoning" fields) with
          | Some s -> push s
          | None -> (
              match nonblank_opt (List.assoc_opt "reasoning_content" fields) with
              | Some s -> push s
              | None -> ())));
      (match List.assoc_opt "blocks" fields with
      | Some (`List blocks) ->
          List.iter
            (function
              | `Assoc bfields -> (
                  match List.assoc_opt "t" bfields with
                  | Some (`String "thinking") -> (
                      match List.assoc_opt "redacted" bfields with
                      | Some (`Bool true) -> redacted := true
                      | Some (`Bool false) | None -> (
                          match nonblank_opt (List.assoc_opt "content" bfields) with
                          | Some s -> push s
                          | None -> ())
                      | Some _ -> ())
                  | Some (`String "trace") -> (
                      match List.assoc_opt "trace" bfields with
                      | Some (`List steps) ->
                          List.iter
                            (function
                              | `Assoc sfields -> (
                                  match List.assoc_opt "kind" sfields with
                                  | Some (`String "think") -> (
                                      match List.assoc_opt "content_withheld" sfields with
                                      | Some (`Bool true) -> redacted := true
                                      | Some (`Bool false) | None -> (
                                          match nonblank_opt (List.assoc_opt "text" sfields) with
                                          | Some s -> push s
                                          | None -> ())
                                      | Some _ -> ())
                                  | Some (`String "reason") -> (
                                      match
                                        nonblank_opt (List.assoc_opt "text" sfields),
                                        nonblank_opt (List.assoc_opt "detail" sfields)
                                      with
                                      | Some t, Some d -> push (t ^ "\n" ^ d)
                                      | Some t, None -> push t
                                      | None, Some d -> push d
                                      | None, None -> ())
                                  | Some _ | None -> ())
                              | _ -> ())
                            steps
                      | Some _ | None -> ())
                  | Some _ | None -> ())
              | _ -> ())
            blocks
      | Some _ | None -> ());
      (match List.rev !rev_parts with
      | [] -> if !redacted then Some Thinking_redacted else None
      | xs ->
          let joined = String.concat "\n\n" xs in
          if !redacted then Some (Thinking_partial joined)
          else Some (Thinking_visible joined))
  | _ -> None

let is_valid_media_or_attachment_path path =
  match Wire_attachment.served_path path with
  | Some (Wire_attachment.Attachment_id id) -> not (String.equal id "")
  | Some (Wire_attachment.Media_token token) ->
      Wire_runtime.is_lowercase_sha256_hex token
      || String.starts_with ~prefix:"att_" token
  | None -> false

let decode_retained_images json =
  let seen = Hashtbl.create 8 in
  let rev_acc = ref [] in
  let add (img : retained_image) =
    let key =
      match img.attachment_id with
      | Some id when not (String.equal id "") -> "id:" ^ id
      | Some _ | None -> "url:" ^ img.media_path
    in
    if not (Hashtbl.mem seen key) then begin
      Hashtbl.replace seen key ();
      rev_acc := img :: !rev_acc
    end
  in
  (* 1. Top-level canonical attachments[] (user, tool, assistant rows). *)
  (match member "attachments" json with
   | `List items ->
       List.iter
         (fun item ->
           match Wire_attachment.decode_attachment_ref item with
           | Ok att when is_valid_media_or_attachment_path att.url ->
               add (retained_image_of_attachment att)
           | Ok _ | Error _ -> ())
         items
   | _ -> ());
  (* 2. Structured blocks[] (t = "attachment" or t = "image"). *)
  (match member "blocks" json with
   | `List blocks ->
       List.iter
         (fun block ->
           match member "t" block with
           | `String "attachment" -> (
               match Wire_attachment.decode_attachment_ref block with
               | Ok att when is_valid_media_or_attachment_path att.url ->
                   let caption =
                     match member "cap" block with
                     | `String cap when not (String.equal (String.trim cap) "") ->
                         Some cap
                     | _ -> None
                   in
                   add (retained_image_of_attachment ?caption att)
               | Ok _ | Error _ -> ())
           | `String "image" -> (
               let path_opt =
                 match member "src" block, member "url" block with
                 | `String s, _ when is_valid_media_or_attachment_path s -> Some s
                 | _, `String u when is_valid_media_or_attachment_path u -> Some u
                 | _ -> (
                     match member "attachment_id" block with
                     | `String id when not (String.equal (String.trim id) "") ->
                         Some (Wire_attachment.attachment_path id)
                     | _ -> None)
               in
               match path_opt with
               | None -> ()
               | Some media_path ->
                   let caption =
                     match member "cap" block, member "caption" block with
                     | `String cap, _ when not (String.equal (String.trim cap) "") ->
                         Some cap
                     | _, `String cap when not (String.equal (String.trim cap) "") ->
                         Some cap
                     | _ -> None
                   in
                   let mime_type =
                     match member "mimeType" block, member "mime_type" block with
                     | `String m, _ when not (String.equal (String.trim m) "") ->
                         Some (String.trim m)
                     | _, `String m when not (String.equal (String.trim m) "") ->
                         Some (String.trim m)
                     | _ -> None
                   in
                   let attachment_id =
                     match member "attachment_id" block, member "id" block with
                     | `String id, _ when not (String.equal (String.trim id) "") ->
                         Some (String.trim id)
                     | _, `String id when not (String.equal (String.trim id) "") ->
                         Some (String.trim id)
                     | _ -> None
                   in
                   let opt_int k =
                     match member k block with `Int n when n > 0 -> Some n | _ -> None
                   in
                   let filename =
                     match member "filename" block with
                     | `String f when not (String.equal (String.trim f) "") ->
                         Some (String.trim f)
                     | _ -> None
                   in
                   add
                     {
                       media_path;
                       caption;
                       mime_type;
                       attachment_id;
                       width = opt_int "width";
                       height = opt_int "height";
                       bytes = opt_int "bytes";
                       filename;
                       kind = Wire_attachment.Kind_image;
                     })
           | _ -> ())
         blocks
   | _ -> ());
  List.rev !rev_acc

let trace_tool_status_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "pending" -> Some Trace_tool_pending
  | "ok" -> Some Trace_tool_ok
  | "err" | "error" -> Some Trace_tool_err
  | _ -> None

let extract_trace_tools (json : Yojson.Safe.t) : trace_tool_step list =
  let nonblank_opt = function
    | Some (`String s) ->
        let trimmed = String.trim s in
        if String.equal trimmed "" then None else Some trimmed
    | Some _ | None -> None
  in
  let payload_opt = function
    | None | Some `Null -> None
    | Some (`String s) ->
        if String.equal (String.trim s) "" then None else Some s
    | Some other -> Some (Yojson.Safe.to_string other)
  in
  let first_some a b = match a with Some _ as x -> x | None -> b in
  match json with
  | `Assoc fields -> (
      match List.assoc_opt "blocks" fields with
      | Some (`List blocks) ->
          let rev_steps = ref [] in
          List.iter
            (function
              | `Assoc bfields -> (
                  match List.assoc_opt "t" bfields with
                  | Some (`String "trace") -> (
                      match List.assoc_opt "trace" bfields with
                      | Some (`List steps) ->
                          List.iter
                            (function
                              | `Assoc sfields -> (
                                  match List.assoc_opt "kind" sfields with
                                  | Some (`String "tool") -> (
                                      match nonblank_opt (List.assoc_opt "name" sfields) with
                                      | None -> ()
                                      | Some name ->
                                          let tool_call_id =
                                            first_some
                                              (nonblank_opt (List.assoc_opt "tool_call_id" sfields))
                                              (nonblank_opt (List.assoc_opt "toolCallId" sfields))
                                          in
                                          let execution_id =
                                            first_some
                                              (nonblank_opt (List.assoc_opt "execution_id" sfields))
                                              (nonblank_opt (List.assoc_opt "executionId" sfields))
                                          in
                                          let status =
                                            Option.bind
                                              (nonblank_opt (List.assoc_opt "status" sfields))
                                              trace_tool_status_of_string
                                          in
                                          let dur = nonblank_opt (List.assoc_opt "dur" sfields) in
                                          let args = payload_opt (List.assoc_opt "args" sfields) in
                                          let result = payload_opt (List.assoc_opt "result" sfields) in
                                          rev_steps :=
                                            {
                                              name;
                                              tool_call_id;
                                              execution_id;
                                              status;
                                              dur;
                                              args;
                                              result;
                                            }
                                            :: !rev_steps)
                                  | Some _ | None -> ())
                              | _ -> ())
                            steps
                      | Some _ | None -> ())
                  | Some _ | None -> ())
              | _ -> ())
            blocks;
          List.rev !rev_steps
      | Some _ | None -> [])
  | _ -> []

let reconcile_history_trace_tools (messages : chat_message list) : chat_message list =
  let first_some a b = match a with Some _ as x -> x | None -> b in
  let merge_status a b =
    match (a, b) with
    | ( Some Trace_tool_ok
      , (Some (Trace_tool_ok | Trace_tool_err | Trace_tool_pending) | None) ) ->
        Some Trace_tool_ok
    | ( Some Trace_tool_err
      , (Some (Trace_tool_ok | Trace_tool_err | Trace_tool_pending) | None) ) ->
        Some Trace_tool_err
    | (Some Trace_tool_pending | None), Some Trace_tool_ok ->
        Some Trace_tool_ok
    | (Some Trace_tool_pending | None), Some Trace_tool_err ->
        Some Trace_tool_err
    | Some Trace_tool_pending, (Some Trace_tool_pending | None)
    | None, Some Trace_tool_pending ->
        Some Trace_tool_pending
    | None, None -> None
  in
  let merge_step (a : trace_tool_step) (b : trace_tool_step) : trace_tool_step =
    {
      name = if String.equal (String.trim a.name) "" then b.name else a.name;
      tool_call_id = first_some a.tool_call_id b.tool_call_id;
      execution_id = first_some a.execution_id b.execution_id;
      status = merge_status a.status b.status;
      dur = first_some a.dur b.dur;
      args = first_some a.args b.args;
      result = first_some a.result b.result;
    }
  in
  let role_tool_eids : (string, unit) Hashtbl.t = Hashtbl.create 16 in
  let trace_by_eid : (string, trace_tool_step) Hashtbl.t = Hashtbl.create 16 in
  List.iter
    (fun (msg : chat_message) ->
      (match msg.role, msg.execution_id with
      | Role_tool, Some eid -> Hashtbl.replace role_tool_eids eid ()
      | ( Role_tool
        | Role_user
        | Role_peer _
        | Role_assistant
        | Role_system
        | Role_request_failure )
        , (Some _ | None) ->
          ());
      List.iter
        (fun (step : trace_tool_step) ->
          match step.execution_id with
          | None -> ()
          | Some eid ->
              let merged =
                match Hashtbl.find_opt trace_by_eid eid with
                | Some prev -> merge_step prev step
                | None -> step
              in
              Hashtbl.replace trace_by_eid eid merged)
        msg.trace_tools)
    messages;
  let emitted_trace_eids : (string, unit) Hashtbl.t = Hashtbl.create 16 in
  let filter_trace_steps steps =
    List.filter_map
      (fun (step : trace_tool_step) ->
        match step.execution_id with
        | None -> Some step
        | Some eid ->
            if Hashtbl.mem role_tool_eids eid || Hashtbl.mem emitted_trace_eids eid then
              None
            else begin
              Hashtbl.replace emitted_trace_eids eid ();
              Some (Option.value ~default:step (Hashtbl.find_opt trace_by_eid eid))
            end)
      steps
  in
  List.map
    (fun (msg : chat_message) ->
      match msg.role with
      | Role_tool ->
          let enriched =
            match Option.bind msg.execution_id (Hashtbl.find_opt trace_by_eid) with
            | None -> msg
            | Some step ->
                let tool_call_name =
                  first_some msg.tool_call_name
                    (if String.equal (String.trim step.name) "" then None
                     else Some step.name)
                in
                let tool_call_id = first_some msg.tool_call_id step.tool_call_id in
                let content =
                  if String.equal (String.trim msg.content) "" then
                    Option.value ~default:"" step.args
                  else msg.content
                in
                let tool_meta =
                  let prev_status, prev_dur, prev_result =
                    match msg.tool_meta with
                    | Some m -> (m.status, m.dur, m.result)
                    | None -> (None, None, None)
                  in
                  let status = first_some prev_status step.status in
                  let dur = first_some prev_dur step.dur in
                  let result = first_some prev_result step.result in
                  if Option.is_some status || Option.is_some dur || Option.is_some result
                  then Some { status; dur; result }
                  else None
                in
                { msg with tool_call_name; tool_call_id; content; tool_meta }
          in
          { enriched with trace_tools = filter_trace_steps enriched.trace_tools }
      | Role_user | Role_peer _ | Role_assistant | Role_system | Role_request_failure ->
          { msg with trace_tools = filter_trace_steps msg.trace_tools })
    messages

let decode_chat_message json =
  let* id = required_nonblank_string json "id" in
  let* role = decode_chat_role json in
  let* content = required_string_field json "content" in
  let* ts_unix = required_finite_float json "ts" in
  let* turn_ref = optional_nonblank_string json "turn_ref" in
  let* model_used = optional_nonblank_string json "model_used" in
  let* tool_call_id = optional_nonblank_string json "tool_call_id" in
  let* tool_call_name = optional_nonblank_string json "tool_call_name" in
  let* execution_id = optional_nonblank_string json "execution_id" in
  let* provenance =
    match json with
    | `Assoc fields -> Keeper_chat_delivery_identity.delivery_provenance_of_fields fields
    | value -> field_type_error "chat message" "an object" value
  in
  let* failure_kind = optional_nonblank_string json "failure_kind" in
  let thinking = extract_history_thinking json in
  let trace_tools = extract_trace_tools json in
  Ok
    {
      id;
      role;
      content;
      ts_unix;
      turn_ref;
      model_used;
      tool_call_id;
      tool_call_name;
      execution_id;
      provenance;
      failure_kind;
      thinking;
      retained_images = decode_retained_images json;
      tool_meta = None;
      trace_tools;
    }

let decode_chat_history = function
  | `List items ->
      let* messages = decode_list "chat_history" decode_chat_message items in
      Ok (reconcile_history_trace_tools messages)
  | bad -> field_type_error "chat_history" "a JSON array" bad

let decode_chat_history_page json =
  let* _, body = unwrap_v2_or_raw json in
  let* items = required_list_field body "messages" in
  let* raw_messages = decode_list "messages" decode_chat_message items in
  let messages = reconcile_history_trace_tools raw_messages in
  let* has_more = required_bool_field body "has_more" in
  let* next_cursor = optional_nonblank_string body "next_cursor" in
  Ok { messages; has_more; next_cursor }

let operation_slot (row : chat_message) =
  let open Keeper_chat_delivery_identity in
  match row.provenance with
  | Some { delivery_key = Operation id; transcript_slot } ->
      Some (Request_id.to_string id, transcript_slot)
  | Some { delivery_key = (Operation_checkpoint _ | Operation_native _ | Fusion_run _
                         | Workspace_message _ | Connector_message _ | Approval_lifecycle _
                         | Autonomous_turn _); _ } | None -> None

let accepted_input_operation row =
  match operation_slot row with
  | Some (id, slot) when row.role = Role_user &&
      Keeper_chat_delivery_identity.transcript_slot_equal slot Accepted_user -> Some id
  | None | Some _ -> None

let terminal_operation row =
  let open Keeper_chat_delivery_identity in
  match operation_slot row with
  | Some (id, slot) when
      ((row.role = Role_assistant || row.role = Role_request_failure)
         && transcript_slot_equal slot Terminal_result) ||
      (row.role = Role_request_failure && transcript_slot_equal slot Settled_failure) ->
      Some id
  | None | Some _ -> None

let tool_operation (row : chat_message) =
  let open Keeper_chat_delivery_identity in
  match row.provenance with
  | Some { delivery_key; transcript_slot = (Tool_call _ | Tool_delivery _) } -> (
      match delivery_key with
      | Operation id
      | Operation_checkpoint { operation_id = id; _ }
      | Operation_native { operation_id = id; _ } ->
          Some (Request_id.to_string id)
      | Fusion_run _ | Workspace_message _ | Connector_message _
      | Approval_lifecycle _ | Autonomous_turn _ ->
          None)
  | Some { transcript_slot = (Accepted_user | Terminal_result | Settled_failure
                            | Approval_request | Approval_resolution | Approval_replay
                            | Approval_replay_correction | Approval_continuation
                            | Autonomous_input_binding _); _ }
  | None ->
      None

let chat_operations_path ~keeper =
  Printf.sprintf "/api/v1/keepers/%s/chat/operations" (percent_encode keeper)

let chat_queue_path ~keeper ~after =
  chat_operations_path ~keeper ^ "?state=queued" ^
  (match after with None -> "" | Some seq -> "&after_sequence=" ^ Int64.to_string seq)

let chat_operation_path ~keeper ~operation_id =
  chat_operations_path ~keeper ^ "/" ^ percent_encode operation_id

let operation_state json =
  let* raw = required_string_field json "state" in
  Keeper_chat_operation.State_name.of_wire raw

let is_absent_operation_error ~keeper ~operation_id ~status ~body =
  if status <> 404 then false
  else match Keeper_chat_operation.Operation_id.of_string operation_id with
    | Error _ -> false
    | Ok operation_id ->
        (match Yojson.Safe.from_string body with
         | json -> Keeper_chat_operation_read.confirms_absence { keeper_name = keeper; operation_id } json
         | exception Yojson.Json_error _ -> false)

let decode_chat_operation json =
  let* raw_id = required_string_field json "operation_id" in
  let* id = Keeper_chat_operation.Operation_id.of_string raw_id in
  let* raw = required_string_field json "sequence" in
  let* sequence =
    match Int64.of_string_opt raw with
    | Some seq when seq >= 0L -> Ok seq
    | Some _ | None -> Error "invalid chat operation sequence"
  in
  let* state = operation_state json in
  let* input = optional_object_field json "input" in
  let* message = match input with
    | Some value -> optional_string_field value "message"
    | None -> Ok None
  in
  let* failure_detail =
    match state with
    | Keeper_chat_operation.State_name.Failed ->
        Result.map Option.some (required_nonblank_string json "failure_detail")
    | Queued | Running | Succeeded | Cancelled -> Ok None
  in
  let* batch_id = optional_nonblank_string json "batch_execution_id" in
  let* batch_execution_id =
    match batch_id with
    | None -> Ok None
    | Some id -> Result.map Option.some (Keeper_chat_operation.Operation_id.of_string id)
  in
  Ok { id; sequence; state; message; failure_detail; batch_execution_id }

let decode_chat_queue ~after json =
  let* state = operation_state json in
  let* rows = required_list_field json "operations" in
  let* rows = decode_list "queued operations" decode_chat_operation rows in
  let rec valid_page after = function
    | [] -> true
    | row :: rest ->
        row.state = Keeper_chat_operation.State_name.Queued
        && Option.fold ~none:true ~some:(fun prev -> row.sequence > prev) after
        && valid_page (Some row.sequence) rest
  in
  if state = Keeper_chat_operation.State_name.Queued && valid_page after rows then Ok rows
  else Error "invalid queued operations page"

type running_chat_batch = {
  execution_id : Keeper_chat_operation.Operation_id.t;
  member_count : int;
}

let decode_running_chat_batch json =
  let* batch = optional_object_field json "running_batch" in
  match batch with
  | None -> Ok None
  | Some batch ->
      let* id = required_nonblank_string batch "execution_id" in
      let* execution_id = Keeper_chat_operation.Operation_id.of_string id in
      let* member_count = required_int_field batch "member_count" in
      if member_count < 2 then Error "running batch must include at least two inputs"
      else Ok (Some { execution_id; member_count })

let interrupt_skipped_of_string raw =
  match String.lowercase_ascii (String.trim raw) with
  | "not_current" -> Some Skipped_not_current
  | "settling" -> Some Skipped_settling
  | "maintenance_running" -> Some Skipped_maintenance_running
  | "held_by_autonomous_turn" -> Some Skipped_held_by_autonomous_turn
  | _ -> None

(* An applied receipt reports at most one of signalled, interruptError and
   interruptSkipped; none when the Steer named no target. *)
let decode_applied_interrupt inter =
  let* signalled = required_bool_field inter "signalled" in
  let* error = optional_object_field inter "interruptError" in
  let* skipped =
    decode_optional_enum ~field:"interruptSkipped" interrupt_skipped_of_string inter
  in
  match signalled, error, skipped with
  | false, None, None -> Ok Applied_nothing_named
  | true, None, None -> Ok Applied_signalled
  | false, Some error, None ->
      let* message = required_nonblank_string error "message" in
      Ok (Applied_interrupt_failed message)
  | false, None, Some reason -> Ok (Applied_skipped reason)
  | true, Some _, _ | true, None, Some _ | false, Some _, Some _ ->
      Error "interactive receipt reports more than one interrupt result"

let decode_interactive_outcome inter =
  let* raw = required_nonblank_string inter "outcome" in
  match String.lowercase_ascii (String.trim raw) with
  | "applied" ->
      let* interrupt = decode_applied_interrupt inter in
      Ok (Interactive_applied interrupt)
  | "stale_control" -> Ok Interactive_stale_control
  | "paused" -> Ok Interactive_paused
  | "replayed" -> Ok Interactive_replayed
  | word -> Error (Printf.sprintf "unknown outcome value %S" word)

let operation_run_prefix = "keeper-operation-run-"

let operation_id_of_run_id raw =
  let trimmed = String.trim raw in
  if String.starts_with ~prefix:operation_run_prefix trimmed then
    let plen = String.length operation_run_prefix in
    let rest =
      String.trim (String.sub trimmed plen (String.length trimmed - plen))
    in
    if String.equal rest "" then None else Some rest
  else None

let chunk_operation_id json =
  let* direct = optional_nonblank_string json "operation_id" in
  match direct with
  | Some _ as x -> Ok x
  | None ->
      let* run_id = optional_nonblank_string json "runId" in
      Ok (Option.bind run_id operation_id_of_run_id)

(* AG-UI 1.0 frames other than RUN_STARTED and RUN_FINISHED carry masc's
   fields, runId and the stream occurrence among them, in metadata.masc
   (RFC-agui-1-0-conformance D2). *)
let masc_metadata json =
  let* metadata = required_object_field json "metadata" in
  required_object_field metadata "masc"

(* A Keeper chat response's RUN_STARTED carries the acceptance in
   metadata.masc; the /ag-ui/events prime has no metadata and no
   acceptance, and its frames are not chat chunks. *)
let decode_run_started_acceptance json =
  let* masc = masc_metadata json in
  let* operation_id = required_nonblank_string masc "operationId" in
  let* queued_count = required_nonnegative_int_field masc "queuedCount" in
  let* state = operation_state masc in
  let* interactive_opt = optional_object_field masc "interactive" in
  let* interactive_outcome, control_token =
    match interactive_opt with
    | None -> Ok (None, None)
    | Some inter ->
        let* outcome = decode_interactive_outcome inter in
        let* token = optional_nonblank_string inter "chatControlToken" in
        Ok (Some outcome, token)
  in
  Ok (Chunk_accepted { operation_id; queued_count; state; interactive_outcome; control_token })

let scoped_tool_use_id scope block = Printf.sprintf "scope-%d-block-%d" scope block

(* [provider_id] is the provider's tool call id and [direct_id] a chunk's
   tool_use_id; [occurrence] holds toolStreamScope and toolCallBlockIndex. *)
let resolve_tool_reference_with ~provider_id ~direct_id ~occurrence =
  let provider_tool_call_id =
    match provider_id with Some _ as x -> x | None -> direct_id
  in
  let* scope = optional_int_field occurrence "toolStreamScope" in
  let* block = optional_int_field occurrence "toolCallBlockIndex" in
  match scope, block with
  | Some s, Some b -> Ok (scoped_tool_use_id s b, Some s, provider_tool_call_id)
  | (None, _ | _, None) -> (
      match provider_id, direct_id, scope, block with
      | Some id, _, _, _ | None, Some id, _, _ -> Ok (id, None, Some id)
      | None, None, Some s, _ -> Ok (Printf.sprintf "scope-%d" s, None, None)
      | None, None, None, Some b -> Ok (Printf.sprintf "block-%d" b, None, None)
      | None, None, None, None ->
          Error
            "missing tool call identifier (toolCallId, tool_use_id, or toolStreamScope/toolCallBlockIndex)")

(* A CUSTOM value and the snake_case chunks keep the ids and the occurrence
   in one object. *)
let resolve_tool_reference json =
  let* provider_id = optional_nonblank_string json "toolCallId" in
  let* direct_id = optional_nonblank_string json "tool_use_id" in
  resolve_tool_reference_with ~provider_id ~direct_id ~occurrence:json

let resolve_tool_use_id json = Result.map (fun (id, _, _) -> id) (resolve_tool_reference json)

(* A TOOL_CALL_* frame keeps the occurrence and the provider's id in
   metadata.masc. Its own toolCallId is the server's id for the occurrence,
   which the TUI does not need: the row is named by the occurrence
   (RFC-agui-1-0-conformance D2). *)
let resolve_agui_tool_reference masc =
  let* provider_id = optional_nonblank_string masc "providerToolCallId" in
  resolve_tool_reference_with ~provider_id ~direct_id:None ~occurrence:masc

let resolve_agui_tool_use_id masc =
  Result.map (fun (id, _, _) -> id) (resolve_agui_tool_reference masc)

let native_tool_id_prefix = "native:"

let namespace_native_tool_id id =
  if String.starts_with ~prefix:native_tool_id_prefix id then id
  else native_tool_id_prefix ^ id

let decode_native_completion_ok completion =
  let* kind = optional_nonblank_string completion "kind" in
  let* exit_code = optional_int_field completion "exit_code" in
  match exit_code with
  | Some code when code <> 0 -> Ok (Some false)
  | Some _ | None -> (
      match kind with
      | Some ("error_reported" | "decline_reported") -> Ok (Some false)
      | Some "completion_reported" -> Ok (Some true)
      | Some "result_received" -> (
          let* is_err = optional_bool_field completion "is_error" in
          match is_err with
          | Some true -> Ok (Some false)
          | Some false -> Ok (Some true)
          | None -> Ok None)
      | Some ("end_observed" | "completion_unrecorded" | "unrecognized_status")
      | None ->
          Ok None
      | Some _ -> Ok None)

let thinking_owner value =
  let* response = required_object_field value "response" in
  Wire_chat_journal.decode_response_owner ~owner_field:"response" response

let decode_model_content_activity value =
  let fields = [ "generation"; "stream_scope"; "block_index"; "channel"; "state" ] in
  (* The producer owns the response/block coordinates. The optional provider
     ID is correlation metadata and does not address a block. *)
  let* fields =
    match required_member value "provider_message_id" with
    | Error _ -> Ok fields
    | Ok _ ->
        let* _ = required_nonblank_string value "provider_message_id" in
        Ok ("provider_message_id" :: fields)
  in
  let* () = require_exact_object_fields "model content activity" fields value in
  let* content_generation = required_nonnegative_int_field value "generation" in
  let* stream_scope = required_nonnegative_int_field value "stream_scope" in
  let* block_index = required_nonnegative_int_field value "block_index" in
  let* channel =
    decode_enum ~field:"channel"
      (function "text" -> Some Content_text | "thinking" -> Some Content_thinking | _ -> None)
      value
  in
  let* content_state =
    decode_enum ~field:"state"
      (function "observed" -> Some Content_observed | "ended" -> Some Content_ended | _ -> None)
      value
  in
  Ok { owner = { content_generation; stream_scope }; block_index; channel; content_state }

let decode_keeper_attachment_payload ~outer_op_id value =
  let* attachment = Wire_attachment.decode_attachment_ref value in
  let* block_index = optional_int_field value "block_index" in
  let* tool_call_id =
    match optional_nonblank_string value "tool_call_id" with
    | Ok (Some _ as v) -> Ok v
    | Ok None -> optional_nonblank_string value "toolCallId"
    | Error _ as err -> err
  in
  let* role = optional_nonblank_string value "role" in
  Ok
    (Chunk_attachment
       {
         operation_id = outer_op_id;
         attachment;
         block_index;
         tool_call_id;
         role;
       })

let decode_keeper_media_delta_payload ~outer_op_id value =
  let* mime_opt =
    match optional_nonblank_string value "mime_type" with
    | Ok (Some _ as m) -> Ok m
    | Ok None -> optional_nonblank_string value "mimeType"
    | Error _ as err -> err
  in
  let mime_type = Option.value mime_opt ~default:"application/octet-stream" in
  let* url = optional_nonblank_string value "url" in
  let* attachment_id =
    match optional_nonblank_string value "attachment_id" with
    | Ok (Some _ as id) -> Ok id
    | Ok None -> optional_nonblank_string value "id"
    | Error _ as err -> err
  in
  let* block_index = optional_int_field value "block_index" in
  Ok
    (Chunk_media_delta
       {
         operation_id = outer_op_id;
         mime_type;
         url;
         attachment_id;
         block_index;
       })

let decode_custom_chat_chunk json =
  let* name = required_nonblank_string json "name" in
  let* masc = masc_metadata json in
  let* outer_op_id = chunk_operation_id masc in
  match name with
  (* A turn of the run. Its start resets what the previous turn streamed;
     its end is not the run's: the run ends with RUN_FINISHED or RUN_ERROR,
     which the operation record builds (RFC-agui-1-0-conformance D2). *)
  | "masc.KEEPER_TURN_STARTED" -> Ok (Chunk_run_started { operation_id = outer_op_id })
  | "masc.KEEPER_TURN_FINISHED" | "masc.KEEPER_TURN_FAILED" -> Ok Chunk_ignored
  | "masc.KEEPER_THINKING_SNAPSHOT" ->
      let* value = required_object_field json "value" in
      let* snapshot = required_string_field value "snapshot" in
      let* owner = thinking_owner value in
      Ok (Chunk_thinking_snapshot { operation_id = outer_op_id; snapshot; owner })
  | "masc.KEEPER_MODEL_CONTENT_ACTIVITY" ->
      let* value = required_object_field json "value" in
      let* activity = decode_model_content_activity value in
      Ok (Chunk_model_content { operation_id = outer_op_id; activity })
  | "masc.KEEPER_STREAM_MESSAGE_START" ->
      let* value = required_object_field json "value" in
      let* stream_scope = required_nonnegative_int_field value "stream_scope" in
      let* content_generation = required_nonnegative_int_field value "content_generation" in
      Ok (Chunk_model_response_start { operation_id = outer_op_id; content_generation; stream_scope })
  | "masc.KEEPER_STREAM_MESSAGE_STOP" ->
      let* value = required_member json "value" in
      let* owner = Wire_chat_journal.decode_response_owner ~owner_field:"value" value in
      Ok (Chunk_model_response_stop { operation_id = outer_op_id; owner })
  | "masc.KEEPER_REPLY_DETAILS" ->
      let* value = required_object_field json "value" in
      let* reply = required_string_field value "reply" in
      let* turn_outcome = optional_nonblank_string value "turn_outcome" in
      let* turn_ref = optional_nonblank_string value "turn_ref" in
      Ok
        (Chunk_reply_details
           { operation_id = outer_op_id; reply; turn_outcome; turn_ref })
  | "masc.KEEPER_TOOL_RESULT_READY" ->
      let* value = required_object_field json "value" in
      let* tool_use_id = resolve_tool_use_id value in
      let* exec_camel = optional_nonblank_string value "executionId" in
      let* exec_snake = optional_nonblank_string value "execution_id" in
      let execution_id =
        match exec_camel with Some _ as x -> x | None -> exec_snake
      in
      let* name_camel = optional_nonblank_string value "toolCallName" in
      let* name_snake = optional_nonblank_string value "tool_name" in
      let tool_name =
        match name_camel with Some _ as x -> x | None -> name_snake
      in
      let* is_error_camel = optional_bool_field value "isError" in
      let* is_error_snake = optional_bool_field value "is_error" in
      let ok =
        match
          match is_error_camel with Some _ as x -> x | None -> is_error_snake
        with
        | Some is_err -> Some (not is_err)
        | None -> None
      in
      Ok
        (Chunk_tool_end
           {
             operation_id = outer_op_id;
             tool_use_id;
             tool_name;
             execution_id;
             ok;
             output_preview = None;
           })
  | "masc.KEEPER_NATIVE_TOOL_START" ->
      let* value = required_object_field json "value" in
      let* raw_tool_use_id, stream_scope, provider_tool_call_id =
        resolve_tool_reference value
      in
      let tool_use_id = namespace_native_tool_id raw_tool_use_id in
      let* name_opt = optional_nonblank_string value "toolCallName" in
      let tool_name = Option.value name_opt ~default:"native_tool" in
      Ok
        (Chunk_tool_start
           {
             operation_id = outer_op_id;
             tool_use_id;
             provider_tool_call_id;
             stream_scope;
             tool_name;
             args_preview = None;
           })
  | "masc.KEEPER_NATIVE_TOOL_END" ->
      let* value = required_object_field json "value" in
      let* raw_tool_use_id = resolve_tool_use_id value in
      let tool_use_id = namespace_native_tool_id raw_tool_use_id in
      let* tool_name = optional_nonblank_string value "toolCallName" in
      let* exec_camel = optional_nonblank_string value "executionId" in
      let* exec_snake = optional_nonblank_string value "execution_id" in
      let execution_id =
        match exec_camel with Some _ as x -> x | None -> exec_snake
      in
      let* comp_opt = optional_object_field value "completion" in
      let* ok =
        match comp_opt with
        | Some comp -> decode_native_completion_ok comp
        | None -> Ok None
      in
      Ok
        (Chunk_tool_end
           {
             operation_id = outer_op_id;
             tool_use_id;
             tool_name;
             execution_id;
             ok;
             output_preview = None;
           })
  | "masc.KEEPER_RUNTIME_ATTEMPT_STARTED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None ->
          Ok
            (Chunk_runtime_attempt_started
               {
                 operation_id = outer_op_id;
                 runtime_id = None;
                 attempt_index = None;
               })
      | Some value ->
          let* runtime_id = optional_nonblank_string value "runtime_id" in
          let* attempt_index = optional_int_field value "attempt_index" in
          Ok
            (Chunk_runtime_attempt_started
               { operation_id = outer_op_id; runtime_id; attempt_index }))
  | "masc.KEEPER_PROVIDER_RETRY" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* attempt_obj = optional_object_field value "attempt" in
          let* runtime_id =
            match attempt_obj with
            | Some a -> optional_nonblank_string a "runtime_id"
            | None -> Ok None
          in
          let* retry_obj = optional_object_field value "retry" in
          match retry_obj with
          | None -> Ok Chunk_ignored
          | Some r ->
              let* attempt = optional_int_field r "attempt" in
              let* max_retries = optional_int_field r "max_retries" in
              let* retry_delay_ms = optional_int_field r "retry_delay_ms" in
              let* error_status = optional_int_field r "error_status" in
              Ok
                (Chunk_provider_retry
                   {
                     operation_id = outer_op_id;
                     runtime_id;
                     attempt = Option.value ~default:1 attempt;
                     max_retries = Option.value ~default:0 max_retries;
                     retry_delay_ms = Option.value ~default:0 retry_delay_ms;
                     error_status;
                   }))
  | "masc.KEEPER_CONTINUATION_CHECKPOINT" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* msg_opt = optional_nonblank_string value "message" in
          let* request_id = optional_nonblank_string value "request_id" in
          match msg_opt with
          | Some message ->
              Ok
                (Chunk_continuation_checkpoint
                   { operation_id = outer_op_id; message; request_id })
          | None -> Ok Chunk_ignored)
  | "masc.KEEPER_NATIVE_TOOL_PROGRESS" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value -> (
          let* raw_tool_use_id = resolve_tool_use_id value in
          let tool_use_id = namespace_native_tool_id raw_tool_use_id in
          let* tool_name = optional_nonblank_string value "toolCallName" in
          let* progress_opt = optional_object_field value "progress" in
          let progress_label =
            match progress_opt with
            | None -> None
            | Some p -> (
                match optional_nonblank_string p "kind" with
                | Ok (Some "output_observed") -> (
                    match optional_int_field p "byte_count" with
                    | Ok (Some n) -> Some (Printf.sprintf "%dB out" n)
                    | Ok None | Error _ -> Some "output")
                | Ok (Some "message_reported") -> (
                    match optional_nonblank_string p "message" with
                    | Ok (Some m) -> Some m
                    | Ok None | Error _ -> Some "progress")
                | Ok (Some "heartbeat_reported") -> (
                    match optional_int_field p "elapsed_seconds" with
                    | Ok (Some s) -> Some (Printf.sprintf "%ds" s)
                    | Ok None | Error _ -> Some "running")
                | Ok (Some "retry_reported") -> (
                    let att =
                      match optional_int_field p "attempt" with
                      | Ok (Some n) -> n
                      | Ok None | Error _ -> 1
                    in
                    let max_r =
                      match optional_int_field p "max_retries" with
                      | Ok (Some n) -> n
                      | Ok None | Error _ -> 0
                    in
                    let cat =
                      match optional_nonblank_string p "error_category" with
                      | Ok (Some c) -> " " ^ c
                      | Ok None | Error _ -> ""
                    in
                    Some (Printf.sprintf "retry %d/%d%s" att max_r cat))
                | Ok (Some "retry_cleared") -> Some "retry cleared"
                | Ok (Some other) -> Some other
                | Ok None | Error _ -> None)
          in
          match progress_label with
          | Some progress_label ->
              Ok
                (Chunk_native_tool_progress
                   {
                     operation_id = outer_op_id;
                     tool_use_id;
                     tool_name;
                     progress_label;
                   })
          | None -> Ok Chunk_ignored))
  | "masc.KEEPER_STREAM_PROTOCOL_ERROR" ->
      let* value = required_object_field json "value" in
      let* kind_opt = optional_nonblank_string value "kind" in
      let kind = Option.value ~default:"protocol_error" kind_opt in
      let* reason = optional_nonblank_string value "reason" in
      let* occurrence = optional_object_field value "quarantined_occurrence" in
      (match occurrence with
      | None -> Ok (Chunk_stream_protocol_error { operation_id = outer_op_id; kind; reason })
      | Some occurrence ->
          let* scope = required_nonnegative_int_field occurrence "toolStreamScope" in
          let* block = required_nonnegative_int_field occurrence "toolCallBlockIndex" in
          Ok (Chunk_tool_quarantined
                { operation_id = outer_op_id; tool_use_id = scoped_tool_use_id scope block; kind; reason }))
  | "masc.KEEPER_TOOL_APPROVAL_REQUESTED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* tool_use_id =
            match resolve_tool_use_id value with
            | Ok id -> Ok id
            | Error _ -> required_nonblank_string value "tool_call_id"
          in
          let* tool_name =
            match optional_nonblank_string value "tool_call_name" with
            | Ok (Some _ as x) -> Ok x
            | Ok None -> optional_nonblank_string value "toolCallName"
            | Error _ as err -> err
          in
          Ok
            (Chunk_tool_approval_event
               {
                 operation_id = outer_op_id;
                 tool_use_id;
                 tool_name;
                 status_label = "awaiting approval";
                 refresh_approvals = true;
               }))
  | "masc.KEEPER_TOOL_APPROVAL_SETTLED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* tool_use_id =
            match resolve_tool_use_id value with
            | Ok id -> Ok id
            | Error _ -> required_nonblank_string value "tool_call_id"
          in
          let* outcome_opt = optional_nonblank_string value "outcome" in
          let status_label =
            match outcome_opt with
            | Some o -> "approval: " ^ o
            | None -> "approval settled"
          in
          Ok
            (Chunk_tool_approval_event
               {
                 operation_id = outer_op_id;
                 tool_use_id;
                 tool_name = None;
                 status_label;
                 refresh_approvals = true;
               }))
  | "masc.KEEPER_TOOL_CALL_ADMITTED" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value ->
          let* tool_use_id = resolve_tool_use_id value in
          let* tool_name = optional_nonblank_string value "toolCallName" in
          Ok
            (Chunk_tool_approval_event
               {
                 operation_id = outer_op_id;
                 tool_use_id;
                 tool_name;
                 status_label = "admitted";
                 refresh_approvals = false;
               }))
  | "masc.KEEPER_TOOL_CALL_ARGS_REPLACED" ->
      (* The value carries the call's occurrence as TOOL_CALL_ARGS carries it
         in metadata.masc, so the same row takes the new text. *)
      let* value = required_object_field json "value" in
      let* tool_use_id = resolve_agui_tool_use_id value in
      let* snapshot = required_string_field value "snapshot" in
      Ok
        (Chunk_tool_args
           { operation_id = outer_op_id; tool_use_id; arguments = Args_replaced snapshot })
  | "masc.KEEPER_CHAT_BATCH_BOUND" -> (
      let* value_opt = optional_object_field json "value" in
      match value_opt with
      | None -> Ok Chunk_ignored
      | Some value -> (
          let* op_id = optional_nonblank_string value "operation_id" in
          let* exec_id = optional_nonblank_string value "execution_id" in
          match op_id, exec_id with
          | Some operation_id, Some execution_id ->
              Ok (Chunk_batch_bound { operation_id; execution_id })
          | Some _, None | None, Some _ | None, None -> Ok Chunk_ignored))
  | "masc.KEEPER_EXTERNAL_EFFECT_COMPLETED" ->
      Ok (Chunk_external_effect_completed { operation_id = outer_op_id })
  | "masc.KEEPER_ATTACHMENT" ->
      let* value = required_object_field json "value" in
      decode_keeper_attachment_payload ~outer_op_id value
  | "masc.KEEPER_MEDIA_DELTA" ->
      let* value = required_object_field json "value" in
      decode_keeper_media_delta_payload ~outer_op_id value
  | "masc.KEEPER_CONNECTED"
  | "masc.KEEPER_STREAM_MESSAGE_DELTA"
  | "masc.KEEPER_STREAM_PING"
  | "masc.KEEPER_CONTENT_BLOCK_START"
  | "masc.KEEPER_CONTENT_BLOCK_STOP"
  | "masc.KEEPER_THINKING_SIGNATURE_DELTA"
  | "masc.KEEPER_TOOL_TRANSCRIPT_COMMITTED" ->
      Ok Chunk_ignored
  | other -> Error (Printf.sprintf "unknown CUSTOM chat stream event %S" other)

(* [stream_fields] holds the run and the occurrence: the chunk itself for
   tool_start, metadata.masc for TOOL_CALL_START. *)
let decode_tool_start ~stream_fields ~reference json =
  let* operation_id = chunk_operation_id stream_fields in
  let* tool_use_id, stream_scope, provider_tool_call_id = reference in
  let* name_camel = optional_nonblank_string json "toolCallName" in
  let* tool_name =
    match name_camel with
    | Some n -> Ok n
    | None -> required_nonblank_string json "tool_name"
  in
  let* args_preview = optional_string_field json "args_preview" in
  Ok
    (Chunk_tool_start
       {
         operation_id;
         tool_use_id;
         provider_tool_call_id;
         stream_scope;
         tool_name;
         args_preview;
       })

let decode_chat_stream_chunk json =
  let* kind = required_nonblank_string json "type" in
  match kind with
  | "CUSTOM" -> decode_custom_chat_chunk json
  | "accepted" ->
      let* operation_id = required_nonblank_string json "operation_id" in
      let* queued_count = required_nonnegative_int_field json "queued_count" in
      let* state = operation_state json in
      Ok
        (Chunk_accepted
           {
             operation_id;
             queued_count;
             state;
             interactive_outcome = None;
             control_token = None;
           })
  | "RUN_STARTED" -> decode_run_started_acceptance json
  | "TEXT_MESSAGE_START" | "TEXT_MESSAGE_END" -> Ok Chunk_ignored
  (* One provider thinking block is one reasoning; its content carries the
     response in metadata.masc.reasoningResponse (RFC-agui-1-0-conformance
     D2). The boundaries add nothing the deltas do not. *)
  | "REASONING_START" | "REASONING_MESSAGE_START" | "REASONING_MESSAGE_END"
  | "REASONING_END" ->
      Ok Chunk_ignored
  | "REASONING_MESSAGE_CONTENT" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* delta = required_string_field json "delta" in
      let* response = required_object_field masc "reasoningResponse" in
      let* owner =
        Wire_chat_journal.decode_response_owner ~owner_field:"reasoningResponse" response
      in
      Ok (Chunk_thinking_delta { operation_id; delta; owner })
  | "TEXT_MESSAGE_CONTENT" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* delta = required_string_field json "delta" in
      let* fields =
        match masc with
        | `Assoc fields -> Ok fields
        | bad -> field_type_error "TEXT_MESSAGE_CONTENT metadata.masc" "an object" bad
      in
      let* owner =
        Wire_chat_journal.decode_text_owner_fields ~owner_field:"textResponse"
          fields
      in
      Ok (Chunk_text_delta { operation_id; delta; owner })
  | "text_delta" ->
      let* operation_id = chunk_operation_id json in
      let* delta = required_string_field json "delta" in
      let* fields =
        match json with
        | `Assoc fields -> Ok fields
        | bad -> field_type_error "text_delta" "an object" bad
      in
      let* owner = Wire_chat_journal.decode_journal_text_owner fields in
      Ok (Chunk_text_delta { operation_id; delta; owner })
  | "thinking_delta" ->
      let* operation_id = chunk_operation_id json in
      let* delta = required_string_field json "delta" in
      let* owner = thinking_owner json in
      Ok (Chunk_thinking_delta { operation_id; delta; owner })
  | "tool_start" ->
      decode_tool_start ~stream_fields:json ~reference:(resolve_tool_reference json) json
  | "TOOL_CALL_START" ->
      let* masc = masc_metadata json in
      decode_tool_start ~stream_fields:masc ~reference:(resolve_agui_tool_reference masc) json
  | "TOOL_CALL_ARGS" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* tool_use_id = resolve_agui_tool_use_id masc in
      let* delta = required_string_field json "delta" in
      Ok (Chunk_tool_args { operation_id; tool_use_id; arguments = Args_appended delta })
  | "TOOL_CALL_END" ->
      let* masc = masc_metadata json in
      let* operation_id = chunk_operation_id masc in
      let* tool_use_id = resolve_agui_tool_use_id masc in
      Ok (Chunk_tool_block_end { operation_id; tool_use_id })
  | "tool_end" ->
      let* operation_id = chunk_operation_id json in
      let* tool_use_id = resolve_tool_use_id json in
      let* name_camel = optional_nonblank_string json "toolCallName" in
      let* name_snake = optional_nonblank_string json "tool_name" in
      let tool_name =
        match name_camel with Some _ as x -> x | None -> name_snake
      in
      let* exec_camel = optional_nonblank_string json "executionId" in
      let* exec_snake = optional_nonblank_string json "execution_id" in
      let execution_id =
        match exec_camel with Some _ as x -> x | None -> exec_snake
      in
      let* ok = optional_bool_field json "ok" in
      let* output_preview = optional_string_field json "output_preview" in
      Ok
        (Chunk_tool_end
           { operation_id; tool_use_id; tool_name; execution_id; ok; output_preview })
  | "turn_done" ->
      let* operation_id = chunk_operation_id json in
      let* turn_ref = optional_nonblank_string json "turn_ref" in
      let* reply = optional_string_field json "reply" in
      Ok (Chunk_turn_done { operation_id; turn_ref; reply })
  | "RUN_FINISHED" -> (
      let* operation_id = chunk_operation_id json in
      let* outcome = required_object_field json "outcome" in
      let* kind = required_nonblank_string outcome "type" in
      match kind with
      | "success" -> Ok (Chunk_turn_done { operation_id; turn_ref = None; reply = None })
      | "cancelled" -> Ok (Chunk_run_cancelled { operation_id })
      | other -> Error (Printf.sprintf "unknown RUN_FINISHED outcome %S" other))
  | "error" ->
      let* operation_id = chunk_operation_id json in
      let* code = optional_nonblank_string json "code" in
      let* message = required_nonblank_string json "message" in
      Ok (Chunk_error { operation_id; code; message })
  (* RUN_ERROR names no run: it ends the run this stream has open. *)
  | "RUN_ERROR" ->
      let* code = optional_nonblank_string json "code" in
      let* message = required_nonblank_string json "message" in
      Ok (Chunk_error { operation_id = None; code; message })
  | other -> Error (Printf.sprintf "unknown chat stream chunk type %S" other)

let decode_turn_interrupt_response json =
  let* _, body = unwrap_v2_or_raw json in
  let* signalled = decode_bool_field_or body "signalled" ~default:false in
  let* paused = decode_bool_field_or body "paused" ~default:false in
  let* chat_control_token = optional_nonblank_string body "chat_control_token" in
  let* reason = optional_nonblank_string body "reason" in
  Ok { signalled; paused; chat_control_token; reason }

type keeper_lifecycle_reply = {
  ok : bool;
  action : string option;
  name : string option;
  already_live : bool;
  already_absent : bool;
  committed : bool;
  error : string option;
}

let decode_keeper_lifecycle_reply json =
  let* _, body = unwrap_v2_or_raw json in
  let* ok = required_bool_field body "ok" in
  let* action = optional_nonblank_string body "action" in
  let* name = optional_nonblank_string body "name" in
  let* already_live = decode_bool_field_or body "already_live" ~default:false in
  let* already_absent =
    decode_bool_field_or body "already_absent" ~default:false
  in
  let* committed = decode_bool_field_or body "committed" ~default:false in
  let* error =
    match optional_nonblank_string body "error" with
    | Error _ as err -> err
    | Ok (Some _ as msg) -> Ok msg
    | Ok None -> optional_nonblank_string body "message"
  in
  Ok { ok; action; name; already_live; already_absent; committed; error }
