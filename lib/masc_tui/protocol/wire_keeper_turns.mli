(** Running turn wire codecs: each Keeper's turn, its preparation, its open tools, and its preview. *)

val keepers_turns_path : string
(** [GET /graphql] path of [Query.keeperTurns]. The opt-in for Add-on
    wait details travels outside the document so old servers can read it. *)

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
  | Prep_addon_start_wait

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

val decode_keeper_turns : Yojson.Safe.t -> (keeper_turn_row list, string) result
(** Decode a GraphQL [Query.keeperTurns] response via
    {!Planning_graphql_normalize} and {!Keeper_turns_graphql_j}. *)

val keeper_turns_observer_instance_id : Yojson.Safe.t -> string option
(** Workspace observer instance ID from a GraphQL [Query.keeperTurns] response.
    [None] when the response is malformed or the field is blank. *)
