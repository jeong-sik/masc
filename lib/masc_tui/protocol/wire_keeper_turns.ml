open Json_decode_fields
open Wire_common
open Result.Syntax

let keepers_turns_path =
  Keeper_turns_graphql_query.get_path ^ "&keeperTurnPreparation=addonStartWait"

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
  | "addon_start_wait" -> Some Prep_addon_start_wait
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
  | Prep_addon_start_wait -> 9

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
  let* startup = optional_object_field json "startup_preparation" in
  let* preparation =
    match prep_obj, startup with
    | None, None -> Ok None
    | Some _, Some _ -> Error "conflicting preparation observations"
    | Some pjson, None -> Result.map Option.some (decode_turn_preparation pjson)
    | None, Some pjson ->
        let* p = decode_turn_preparation pjson in
        (match p.phase with
         | Prep_addon_start_wait -> Ok (Some p)
         | Prep_task | Prep_world | Prep_context | Prep_prompt | Prep_tools
         | Prep_skills | Prep_lane_inputs | Prep_workspace_memory | Prep_wiki ->
             Error "unexpected startup preparation phase")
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
  | Keeper_turns_graphql_t.Phase_addon_start_wait -> Prep_addon_start_wait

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
      let tool_use_id = Option.bind t.tool_use_id nonblank_text in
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
        match Option.bind t.tool_reach nonblank_text with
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
          task_id = Option.bind w.work_task_id nonblank_text;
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
      last_tool = Option.bind p.last_tool nonblank_text;
      last_failure = Option.bind p.last_failure nonblank_text;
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
      turn_ref = Option.bind t.turn_ref nonblank_text;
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
      let chat_control_token = nonblank_text row.chat_control_token in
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
      nonblank_text
        root.Keeper_turns_graphql_t.keeper_turns.observer_instance_id
  | Error _ -> None
