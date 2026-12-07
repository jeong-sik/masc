open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_map = Map.Make (String)
module String_set = Set.Make (String)
module Position_set = Set.Make (Chat_frame_position)

module Operation_map = Map.Make (struct
  type t = string * string

  let compare (keeper_a, operation_a) (keeper_b, operation_b) =
    match String.compare keeper_a keeper_b with
    | 0 -> String.compare operation_a operation_b
    | order -> order
end)

type chat_display_origin =
  | Display_origin_bare
  | Display_origin_inline
  | Display_origin_row

type thinking_display =
  | Thinking_folded
  | Thinking_full
  | Thinking_hidden

type group_axis =
  | Group_by_company
  | Group_by_status
  | Group_by_sandbox
  | Group_by_runtime

type tool_call_state =
  | Tool_pending
  | Tool_result_pending of { model_output_after_close : bool }
  | Tool_settled
  | Tool_unfinished

type active_tool_call = {
  tool_use_id : string;
  provider_tool_call_id : string option;
  stream_scope : int option;
  tool_name : string;
  execution_id : string option;
  args_preview : string option;
  progress_label : string option;
  tool_state : tool_call_state;
  suspended_state : tool_call_state option;
  ok : bool option;
  output_preview : string option;
}

type chat_queue = {
  operations : Wire_fleet.chat_operation list;
  running_batch : Wire_fleet.running_chat_batch option;
  read : unit Observed.t;
}

type model_activity =
  | Waiting_for_content
  | Receiving_delta of Wire_fleet.model_content_channel
  | Receiving_response of {
      owner : Wire_chat_journal.response_owner;
      blocks : Wire_fleet.model_content_activity list;
    }
  | Response_stopped of Wire_chat_journal.response_owner

type response_start = Scope_only_start of int | Owned_start

type chat_stream_buffer = {
  request_id : string;
  operation_id : string option;
  execution_id : string option;
  batch_bindings : (string * string) list;
  turn_ref : string option;
  run_started : bool;
  interrupting : bool;
  text : string;
  text_ownership : Cut_reply.ownership;
  thinking : string;
  model_activity : model_activity;
  response_start : response_start option;
  tools : active_tool_call list;
  attachments : Wire_fleet.retained_image list;
  active_runtime_id : string option;
  attempt_index : int option;
  retry_notice : string option;
  checkpoint_notice : string option;
  protocol_warning : string option;
  active : bool;
  ended : bool;
  terminal_seen : bool;
  tool_only_settled : bool;
  last_error : string option;
  from_observer : bool;
  seen_positions : Position_set.t;
}

let buffer_operation_ids (buf : chat_stream_buffer) =
  let primary = Option.value buf.operation_id ~default:buf.request_id in
  match buf.execution_id with
  | Some exec_id when not (String.equal exec_id primary) -> [ primary; exec_id ]
  | Some _ | None -> [ primary ]

let max_seen_positions = 4096

let add_seen_position s seen =
  if Position_set.mem s seen then seen
  else
    let next = Position_set.add s seen in
    if Position_set.cardinal next > max_seen_positions then
      match Position_set.min_elt_opt next with
      | Some oldest -> Position_set.remove oldest next
      | None -> next
    else next

let empty_model_activity = Waiting_for_content

let current_model_content buf =
  match buf.model_activity with
  | Waiting_for_content | Response_stopped _ -> None
  | Receiving_delta channel -> Some channel
  | Receiving_response { blocks; _ } ->
      List.find_map
        (fun (block : Wire_fleet.model_content_activity) ->
          match block.content_state with
          | Content_observed -> Some block.channel
          | Content_ended -> None)
        blocks

let current_tool buf =
  let receiving_content = Option.is_some (current_model_content buf) in
  List.fold_left
    (fun pending tool ->
      match tool.tool_state with
      | Tool_result_pending { model_output_after_close = true } when receiving_content ->
          pending
      | Tool_pending | Tool_result_pending _ -> Some tool
      | Tool_settled | Tool_unfinished -> pending)
    None buf.tools

(* Only a full answer describes the displayed page and its fleet-wide count. *)
type roster_page =
  | Incomplete_page
  | Complete_page of String_set.t
  | Awaiting_roster of Clock.Mono.t

type roster_read_order = {
  observer_instance_id : string option;
  latest_full : Clock.Mono.t option;
  page : roster_page;
  candle : (Clock.Mono.t * Wire_fleet.candle_observation option) option;
  named : (Clock.Mono.t * Wire_fleet.named_roster_row) String_map.t;
}

let empty_roster_read_order = {
  observer_instance_id = None; latest_full = None; page = Incomplete_page;
  candle = None; named = String_map.empty;
}

type t = {
  shell : Wire_fleet.dashboard_shell Observed.t;
  raw_shell_scorecard : Wire_fleet.daily_scorecard option;
  keepers : Wire_fleet.keeper_summary list Observed.t;
  roster_read_order : roster_read_order;
  unreadable_keepers : Wire_fleet.unreadable_keeper list;
  declared_keepers : Wire_fleet.declared_keeper list;
  turns : Wire_fleet.keeper_turn_row list Observed.t;
  turns_observer_instance_id : string option;
  turns_scope_since : Clock.Mono.t option;
  turns_background_refresh : bool;
  turns_pending_lifecycle : String_set.t;
  turns_refresh_queued : bool;
  turn_preview_updates : Wire_fleet.turn_preview_update String_map.t;
  worked : (float * int) String_map.t;
      (** Last observed successful completion per Keeper as (Unix time, elapsed ms). *)
  interrupting_turn_tokens : string String_map.t;
  esc_attempted_turn_tokens : string String_map.t;
  esc_attempted_operation_ids : string String_map.t;
  turn_records : Wire_fleet.keeper_turn_records Observed.t String_map.t;
  chat_control_tokens : string String_map.t;
  sandbox_profiles : Wire_fleet.keeper_sandbox_profile String_map.t;
  candle_balances_milli : int String_map.t;
  candle_summary_fallback : Wire_fleet.candle_observation option;
  turn_pulses : Wire_fleet.turn_pulse String_map.t;
  keeper_diagnostics : Wire_fleet.keeper_diagnostics String_map.t;
  roster_total : int option;
  roster_truncated : bool;
  wall_unix : float;
  fleet_reading : Wire_fleet.fleet_stream_reading Observed.t;
  fleet_degradation : Wire_fleet.fleet_degradation option;
  fleet_mode : Nav.keepers_fleet_mode;
  group_axis : group_axis;
  selected_index : int;
  scroll_offset : int;
  pulse_scroll_offset : int;
  filter_query : string;
  selected_keeper : string option;
  selected_collapsed_company : string option;
  collapsed_companies : String_set.t;
  chat_histories : Wire_fleet.chat_history_page Observed.t String_map.t;
  chat_queues : chat_queue String_map.t;
  chat_streams : chat_stream_buffer String_map.t;
  cut_replies : Cut_reply.t Observed.t Operation_map.t;
  chat_origin_mode : chat_display_origin;
  chat_tools_mode : Slash.tools_mode;
  chat_thinking_mode : thinking_display;
  chat_turn_details_expanded : bool;
  chat_scroll_offset : int;
  document_pages : int String_map.t;
  keeper_dive_tab : Nav.keeper_tab;
}

let empty =
  {
    shell = Observed.unreported;
    raw_shell_scorecard = None;
    keepers = Observed.unreported;
    roster_read_order = empty_roster_read_order;
    unreadable_keepers = [];
    declared_keepers = [];
    turns = Observed.unreported;
    turns_observer_instance_id = None;
    turns_scope_since = None;
    turns_background_refresh = false;
    turns_pending_lifecycle = String_set.empty;
    turns_refresh_queued = false;
    turn_preview_updates = String_map.empty;
    worked = String_map.empty;
    interrupting_turn_tokens = String_map.empty;
    esc_attempted_turn_tokens = String_map.empty;
    esc_attempted_operation_ids = String_map.empty;
    turn_records = String_map.empty;
    chat_control_tokens = String_map.empty;
    sandbox_profiles = String_map.empty;
    candle_balances_milli = String_map.empty;
    candle_summary_fallback = None;
    turn_pulses = String_map.empty;
    keeper_diagnostics = String_map.empty;
    roster_total = None;
    roster_truncated = false;
    wall_unix = 0.0;
    fleet_reading = Observed.unreported;
    fleet_degradation = None;
    fleet_mode = Nav.Fleet_companies;
    group_axis = Group_by_company;
    selected_index = 0;
    scroll_offset = 0;
    pulse_scroll_offset = 0;
    filter_query = "";
    selected_keeper = None;
    selected_collapsed_company = None;
    collapsed_companies = String_set.empty;
    chat_histories = String_map.empty;
    chat_queues = String_map.empty;
    chat_streams = String_map.empty;
    cut_replies = Operation_map.empty;
    chat_origin_mode = Display_origin_bare;
    chat_tools_mode = Slash.Tools_compact;
    chat_thinking_mode = Thinking_folded;
    chat_turn_details_expanded = false;
    chat_scroll_offset = 0;
    document_pages = String_map.empty;
    keeper_dive_tab = Nav.Keeper_chat;
  }

let count_newlines s =
  let n = ref 0 in
  String.iter (fun c -> if Char.equal c '\n' then incr n) s;
  !n

let chat_scroll_delta_for_text ~prev_text ~next_text =
  let d = count_newlines next_text - count_newlines prev_text in
  if d > 0 then d else 0

let equal_chat_display_origin a b =
  match a, b with
  | Display_origin_bare, Display_origin_bare
  | Display_origin_inline, Display_origin_inline
  | Display_origin_row, Display_origin_row ->
      true
  | Display_origin_bare, (Display_origin_inline | Display_origin_row)
  | Display_origin_inline, (Display_origin_bare | Display_origin_row)
  | Display_origin_row, (Display_origin_bare | Display_origin_inline) ->
      false

let equal_thinking_display a b =
  match a, b with
  | Thinking_folded, Thinking_folded
  | Thinking_full, Thinking_full
  | Thinking_hidden, Thinking_hidden ->
      true
  | Thinking_folded, (Thinking_full | Thinking_hidden)
  | Thinking_full, (Thinking_folded | Thinking_hidden)
  | Thinking_hidden, (Thinking_folded | Thinking_full) ->
      false

let equal_group_axis a b =
  match (a, b) with
  | Group_by_company, Group_by_company
  | Group_by_status, Group_by_status
  | Group_by_sandbox, Group_by_sandbox
  | Group_by_runtime, Group_by_runtime ->
      true
  | Group_by_company, (Group_by_status | Group_by_sandbox | Group_by_runtime)
  | Group_by_status, (Group_by_company | Group_by_sandbox | Group_by_runtime)
  | Group_by_sandbox, (Group_by_company | Group_by_status | Group_by_runtime)
  | Group_by_runtime, (Group_by_company | Group_by_status | Group_by_sandbox) ->
      false

let group_axis_label = function
  | Group_by_company -> Say.make ~ko:"조직" ~en:"Company"
  | Group_by_status -> Say.make ~ko:"상태" ~en:"Status"
  | Group_by_sandbox -> Say.make ~ko:"샌드박스" ~en:"Sandbox"
  | Group_by_runtime -> Say.make ~ko:"런타임" ~en:"Runtime"

let next_group_axis = function
  | Group_by_company -> Group_by_status
  | Group_by_status -> Group_by_sandbox
  | Group_by_sandbox -> Group_by_runtime
  | Group_by_runtime -> Group_by_company

(* RFC turn-activity-is-open-work D5. What the server saw start and did not
   see end names the turn. A server that does not report it leaves the field
   out, and the wording in use before stays. A failed attempt and a turn that
   is still preparing say so before any open work. *)
type open_work_kind =
  | Open_tool_running
  | Open_tool_called
  | Open_prefill
  | Open_reasoning
  | Open_answer
  | Open_nothing_yet
  | Open_nothing

type open_work = {
  kind : open_work_kind;
  phrase : Say.t;
  since_unix : float option;
    (** When the open state began. [None] when nothing is open. *)
}

let open_activity_kind = function
  | Wire_fleet.Open_response { channel = Wire_fleet.Channel_prefill _; _ } -> Open_prefill
  | Wire_fleet.Open_tool { stage = Wire_fleet.Tool_executing; _ } -> Open_tool_running
  | Wire_fleet.Open_tool { stage = Wire_fleet.Tool_requested; _ } -> Open_tool_called
  | Wire_fleet.Open_response { channel = Wire_fleet.Channel_thinking; _ } ->
      Open_reasoning
  | Wire_fleet.Open_response { channel = Wire_fleet.Channel_text; _ } -> Open_answer
  | Wire_fleet.Open_response { channel = Wire_fleet.Channel_none; _ } ->
      Open_nothing_yet

let open_activity_phrase = function
  | Wire_fleet.Open_response
      { channel = Wire_fleet.Channel_prefill { processed_tokens; total_tokens }; _ } ->
      if Int.equal processed_tokens total_tokens then
        Say.make ~ko:"프롬프트 처리 완료 · 첫 출력 대기" ~en:"Prefill complete · Waiting for output"
      else
        Say.make
          ~ko:(Printf.sprintf "프롬프트 처리 중 · %d/%d 토큰" processed_tokens total_tokens)
          ~en:(Printf.sprintf "Prompt prefill · %d/%d tokens" processed_tokens total_tokens)
  | Wire_fleet.Open_tool { name; stage = Wire_fleet.Tool_executing; _ } ->
      Say.make ~ko:("도구 실행 중 · " ^ name) ~en:("Running " ^ name)
  | Wire_fleet.Open_tool { name; stage = Wire_fleet.Tool_requested; _ } ->
      Say.make ~ko:("도구 실행 전 · " ^ name) ~en:("Calling " ^ name)
  | Wire_fleet.Open_response { channel = Wire_fleet.Channel_thinking; _ } ->
      Say.make ~ko:"추론 중" ~en:"Thinking"
  | Wire_fleet.Open_response { channel = Wire_fleet.Channel_text; _ } ->
      Say.make ~ko:"답변 중" ~en:"Answering"
  | Wire_fleet.Open_response { channel = Wire_fleet.Channel_none; _ } ->
      Say.make ~ko:"모델 응답 대기" ~en:"Waiting for model"

let open_activity_since = function
  | Wire_fleet.Open_response { since_unix; _ }
  | Wire_fleet.Open_tool { since_unix; _ } ->
      since_unix

let is_tool_call = function
  | Wire_fleet.Open_tool _ -> true
  | Wire_fleet.Open_response _ -> false

let is_running = function
  | Wire_fleet.Open_tool { stage = Wire_fleet.Tool_executing; _ } -> true
  | Wire_fleet.Open_tool { stage = Wire_fleet.Tool_requested; _ }
  | Wire_fleet.Open_response _ ->
      false

(* The place of the first open call that runs, and 0 when none does. The
   named call is left out of the count by its place, never by its value: two
   open calls can look the same and are still two. *)
let running_index tools =
  let rec look index = function
    | [] -> 0
    | activity :: _ when is_running activity -> index
    | _ :: rest -> look (index + 1) rest
  in
  look 0 tools

let open_work_of_preview (p : Wire_fleet.turn_preview) =
  let reported =
    match p.activity with
    | Wire_fleet.Preview_failed | Wire_fleet.Preview_preparing -> None
    | Wire_fleet.Preview_waiting
    | Wire_fleet.Preview_streaming
    | Wire_fleet.Preview_tool_observed ->
        p.open_activities
  in
  match reported with
  | None -> None
  | Some [] ->
      Some
        { kind = Open_nothing
        ; phrase = Say.make ~ko:"열린 일 없음" ~en:"Nothing open"
        ; since_unix = None
        }
  | Some (first :: more) -> (
      (* A tool says more than the response that asked for it. Of the open
         calls the one that runs is named, and the others are counted behind
         it: a call that never ran, or a run whose end never came, sits first
         in the list and must not hide it. *)
      match List.filter is_tool_call (first :: more) with
      | [] ->
          (* The server keeps one response open at a time. *)
          Some
            { kind = open_activity_kind first
            ; phrase = open_activity_phrase first
            ; since_unix = Some (open_activity_since first)
            }
      | _ :: _ as tools ->
          let at = running_index tools in
          let named = List.nth tools at in
          let others = List.filteri (fun index _ -> index <> at) tools in
          let phrase =
            match others with
            | [] -> open_activity_phrase named
            | _ :: _ ->
                Say.concat ~sep:" "
                  [ open_activity_phrase named
                  ; Say.make
                      ~ko:(Printf.sprintf "외 %d건" (List.length others))
                      ~en:(Printf.sprintf "+%d more" (List.length others))
                  ]
          in
          Some
            { kind = open_activity_kind named
            ; phrase
            ; since_unix = Some (open_activity_since named)
            })

let working_detail_of_active_turn (turn_opt : Wire_fleet.active_turn option) =
  match turn_opt with
  | None -> Say.make ~ko:"턴 실행 중" ~en:"In turn"
  | Some turn -> (
      match turn.preview with
      | Some p -> (
          match p.preparation with
          | Some { state = Wire_fleet.Prep_active; _ } ->
              Say.make ~ko:"턴 준비 중" ~en:"Preparing turn"
          | Some { state = Wire_fleet.Prep_prepared; _ } ->
              Say.make ~ko:"준비 완료" ~en:"Prepared"
          | Some
              {
                state =
                  ( Wire_fleet.Prep_rejected
                  | Wire_fleet.Prep_raised
                  | Wire_fleet.Prep_cancelled );
                _;
              } ->
              Say.make ~ko:"준비 중단" ~en:"Preparation halted"
          | None -> (
              match open_work_of_preview p with
              | Some work -> work.phrase
              | None -> (
                  match p.activity with
                  | Wire_fleet.Preview_tool_observed -> (
                      match p.last_tool with
                      | Some tool ->
                          Say.make
                            ~ko:("도구 활동: " ^ tool)
                            ~en:("Tool activity: " ^ tool)
                      | None ->
                          Say.make ~ko:"도구 활동 중" ~en:"Tool activity")
                  | Wire_fleet.Preview_streaming ->
                      Say.make ~ko:"응답 생성 중…" ~en:"Streaming…"
                  | Wire_fleet.Preview_waiting ->
                      Say.make ~ko:"응답 대기 중" ~en:"Waiting for model"
                  | Wire_fleet.Preview_preparing ->
                      Say.make ~ko:"턴 준비 중" ~en:"Preparing turn"
                  | Wire_fleet.Preview_failed ->
                      Say.make ~ko:"시도 실패" ~en:"Attempt failed")))
      | None -> Say.make ~ko:"턴 실행 중" ~en:"In turn")

let keeper_live_state (k : Wire_fleet.keeper_summary) =
  match k.health with
  | Wire_fleet.Keeper_healthy -> (
      match k.active_turn with
      | Some _ -> Health.Working { detail = working_detail_of_active_turn k.active_turn }
      | None -> Health.Healthy)
  | Wire_fleet.Keeper_working ->
      Health.Working { detail = working_detail_of_active_turn k.active_turn }
  | Wire_fleet.Keeper_idle -> (
      match k.active_turn with
      | Some _ -> Health.Working { detail = working_detail_of_active_turn k.active_turn }
      | None -> Health.Idle)
  | Wire_fleet.Keeper_paused -> Health.Idle
  | Wire_fleet.Keeper_booting ->
      Health.Working { detail = Say.make ~ko:"시작 중" ~en:"Booting" }
  | Wire_fleet.Keeper_recovering ->
      Health.Degraded { reason = Say.make ~ko:"복구 중" ~en:"Recovering" }
  | Wire_fleet.Keeper_degraded ->
      Health.Degraded { reason = Say.make ~ko:"성능 저하" ~en:"Degraded" }
  | Wire_fleet.Keeper_failing ->
      Health.Down { reason = Say.make ~ko:"실행 실패" ~en:"Failing" }
  | Wire_fleet.Keeper_offline -> Health.Idle

type context_display =
  | Context_fill of { ratio : float; estimated : bool }
  | Context_tokens_only of int
  | Context_unavailable of Wire_fleet.context_unavailable_reason

let clamp_unit_ratio r = Float.max 0.0 (Float.min 1.0 r)

let context_display = function
  | Wire_fleet.Context_measured { ratio = Some r; _ } ->
      Context_fill { ratio = clamp_unit_ratio r; estimated = false }
  | Wire_fleet.Context_measured { ratio = None; tokens; _ } ->
      Context_tokens_only tokens
  | Wire_fleet.Context_not_measured { estimated_ratio = Some r; _ } ->
      Context_fill { ratio = clamp_unit_ratio r; estimated = true }
  | Wire_fleet.Context_not_measured { reason; estimated_ratio = None } ->
      Context_unavailable reason

let context_pct_lut = Array.init 101 (fun i -> Int.to_string i ^ "%")
let context_est_pct_lut = Array.init 101 (fun i -> "~" ^ Int.to_string i ^ "%")

let context_fill_label ~estimated ratio =
  let pct = ratio *. 100.0 in
  if Float.is_finite pct && pct >= 0.0 && pct <= 100.0 then
    let fl = Float.floor pct in
    let frac = pct -. fl in
    let i = int_of_float fl in
    let rounded =
      if frac > 0.5 then i + 1
      else if frac < 0.5 then i
      else if i land 1 = 0 then i
      else i + 1
    in
    if rounded >= 0 && rounded <= 100 then
      if estimated then Array.unsafe_get context_est_pct_lut rounded
      else Array.unsafe_get context_pct_lut rounded
    else if estimated then Printf.sprintf "~%.0f%%" pct
    else Printf.sprintf "%.0f%%" pct
  else if estimated then Printf.sprintf "~%.0f%%" pct
  else Printf.sprintf "%.0f%%" pct

let context_unavailable_label = function
  | Wire_fleet.Context_measurement_missing ->
      Say.make ~ko:"기록 없음" ~en:"no record"
  | Wire_fleet.Context_record_undecodable ->
      Say.make ~ko:"기록 손상" ~en:"bad record"
  | Wire_fleet.Context_record_read_failed ->
      Say.make ~ko:"읽기 실패" ~en:"read failed"
  | Wire_fleet.Context_record_without_usage ->
      Say.make ~ko:"토큰 없음" ~en:"no usage"
  | Wire_fleet.Context_trace_mismatch -> Say.make ~ko:"새로 시작" ~en:"restarted"
  | Wire_fleet.Context_cumulative_usage ->
      Say.make ~ko:"대화 누적" ~en:"cumulative"
  | Wire_fleet.Context_turn_total_usage ->
      Say.make ~ko:"턴 합계" ~en:"turn total"
  | Wire_fleet.Context_usage_scope_unavailable ->
      Say.make ~ko:"범위 모름" ~en:"scope unknown"
  | Wire_fleet.Context_tokens_exceed_window ->
      Say.make ~ko:"창 초과" ~en:"over window"
  | Wire_fleet.Context_input_estimate ->
      Say.make ~ko:"입력 추정" ~en:"input estimated"
  | Wire_fleet.Context_input_provenance_unavailable ->
      Say.make ~ko:"출처 모름" ~en:"no provenance"

type fleet_health_counts = {
  total : int;
  active : int;
  working : int;
  healthy : int;
  degraded : int;
  failing : int;
  paused : int;
  offline : int;
}

let fleet_health_counts (ks : Wire_fleet.keeper_summary list) :
    fleet_health_counts =
  List.fold_left
    (fun acc (k : Wire_fleet.keeper_summary) ->
      let total = acc.total + 1 in
      match k.health with
      | Wire_fleet.Keeper_failing ->
          { acc with total; failing = acc.failing + 1 }
      | Wire_fleet.Keeper_offline ->
          { acc with total; offline = acc.offline + 1 }
      | Wire_fleet.Keeper_paused ->
          { acc with total; paused = acc.paused + 1 }
      | Wire_fleet.Keeper_healthy
      | Wire_fleet.Keeper_working
      | Wire_fleet.Keeper_booting
      | Wire_fleet.Keeper_idle
      | Wire_fleet.Keeper_degraded
      | Wire_fleet.Keeper_recovering
        when k.paused ->
          { acc with total; paused = acc.paused + 1 }
      | Wire_fleet.Keeper_working | Wire_fleet.Keeper_booting ->
          { acc with total; active = acc.active + 1; working = acc.working + 1 }
      | Wire_fleet.Keeper_degraded | Wire_fleet.Keeper_recovering ->
          { acc with total; active = acc.active + 1; degraded = acc.degraded + 1 }
      | Wire_fleet.Keeper_healthy ->
          if Option.is_some k.active_turn then
            { acc with total; active = acc.active + 1; working = acc.working + 1 }
          else
            { acc with total; active = acc.active + 1; healthy = acc.healthy + 1 }
      | Wire_fleet.Keeper_idle ->
          if Option.is_some k.active_turn then
            { acc with total; active = acc.active + 1; working = acc.working + 1 }
          else if k.keepalive_running then
            { acc with total; active = acc.active + 1; healthy = acc.healthy + 1 }
          else { acc with total; offline = acc.offline + 1 })
    {
      total = 0;
      active = 0;
      working = 0;
      healthy = 0;
      degraded = 0;
      failing = 0;
      paused = 0;
      offline = 0;
    }
    ks

let contains_ci = Store_scroll.contains_ci
let adjust_scroll = Store_scroll.adjust_scroll
let adjust_grouped_scroll = Store_scroll.adjust_grouped_scroll

let keepers_list t =
  match Observed.to_option t.keepers with Some ks -> ks | None -> []

let filter_matched_keepers t =
  let q = String.trim t.filter_query in
  let base = keepers_list t in
  if String.equal q "" then base
  else
    List.filter
      (fun (k : Wire_fleet.keeper_summary) ->
        contains_ci ~needle:q k.name
        || contains_ci ~needle:q k.company
        || contains_ci ~needle:q k.runtime_id
        ||
        match k.model_id with
        | Some m -> contains_ci ~needle:q m
        | None -> false)
      base

type companies_nav_row =
  | Nav_company_collapsed of string
  | Nav_keeper of Wire_fleet.keeper_summary

let group_key_of_keeper t (k : Wire_fleet.keeper_summary) =
  match t.group_axis with
  | Group_by_company -> k.company
  | Group_by_status -> (
      match k.health with
      | Wire_fleet.Keeper_failing -> "Failing"
      | Wire_fleet.Keeper_degraded -> "Degraded"
      | Wire_fleet.Keeper_working -> "Working"
      | Wire_fleet.Keeper_healthy -> "Healthy"
      | Wire_fleet.Keeper_recovering -> "Recovering"
      | Wire_fleet.Keeper_booting -> "Booting"
      | Wire_fleet.Keeper_idle -> "Idle"
      | Wire_fleet.Keeper_paused -> "Paused"
      | Wire_fleet.Keeper_offline -> "Offline")
  | Group_by_sandbox -> (
      match String_map.find_opt k.name t.sandbox_profiles with
      | Some Wire_fleet.Profile_microvm -> "microVM"
      | Some Wire_fleet.Profile_remote_ssh -> "Remote SSH"
      | Some Wire_fleet.Profile_docker -> "Docker"
      | Some (Wire_fleet.Profile_other s) ->
          let trimmed = String.trim s in
          if String.equal trimmed "" then "Other" else trimmed
      | None -> "Unreported")
  | Group_by_runtime ->
      let rt = String.trim k.runtime_id in
      if String.equal rt "" then "(unassigned)" else rt

let status_group_rank = function
  | "Failing" -> 0
  | "Degraded" -> 1
  | "Working" -> 2
  | "Healthy" -> 3
  | "Recovering" -> 4
  | "Booting" -> 5
  | "Idle" -> 6
  | "Paused" -> 7
  | "Offline" -> 8
  | _ -> 9

let sandbox_group_rank = function
  | "microVM" -> 0
  | "Remote SSH" -> 1
  | "Docker" -> 2
  | "Local / Unreported" -> 4
  | _ -> 3

let company_groups_with_costs ?attention ?now_unix ~keeper_costs_24h t =
  let sandbox_profiles = String_map.bindings t.sandbox_profiles in
  let turn_pulses = String_map.bindings t.turn_pulses in
  let now_unix =
    match now_unix with
    | Some _ as n -> n
    | None -> if Float.is_finite t.wall_unix && t.wall_unix > 0.0 then Some t.wall_unix else None
  in
  Wire_fleet.group_by_company ?attention ~sandbox_profiles ~keeper_costs_24h
    ?now_unix ~turn_pulses
    (filter_matched_keepers t)

let company_groups ?attention ?now_unix t =
  company_groups_with_costs ?attention ?now_unix ~keeper_costs_24h:[] t

let grouped_keepers ?attention ?now_unix ?(keeper_costs_24h = []) t =
  match t.group_axis with
  | Group_by_company ->
      company_groups_with_costs ?attention ?now_unix ~keeper_costs_24h t
  | Group_by_status | Group_by_sandbox | Group_by_runtime ->
      let matched = filter_matched_keepers t in
      let now_opt =
        match now_unix with
        | Some _ as n -> n
        | None ->
            if Float.is_finite t.wall_unix && t.wall_unix > 0.0 then
              Some t.wall_unix
            else None
      in
      let attn_by_keeper =
        match attention with
        | None -> String_map.empty
        | Some items ->
            List.fold_left
              (fun acc (it : Wire_fleet.attention_item) ->
                match it.keeper with
                | None -> acc
                | Some kn ->
                    let prev =
                      Option.value ~default:0 (String_map.find_opt kn acc)
                    in
                    String_map.add kn (prev + 1) acc)
              String_map.empty items
      in
      let cost_by_keeper =
        List.fold_left
          (fun acc (kn, usd) -> String_map.add kn usd acc)
          String_map.empty keeper_costs_24h
      in
      let buckets =
        List.fold_left
          (fun acc (k : Wire_fleet.keeper_summary) ->
            let key = group_key_of_keeper t k in
            let prev = Option.value ~default:[] (String_map.find_opt key acc) in
            String_map.add key (k :: prev) acc)
          String_map.empty matched
      in
      let groups =
        String_map.fold
          (fun bucket_key rev_ks acc ->
            let ks =
              List.sort
                (fun (a : Wire_fleet.keeper_summary) (b : Wire_fleet.keeper_summary) ->
                  String.compare a.name b.name)
                rev_ks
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
            let spark_slots = Array.make Wire_fleet.pulse_window_slots_24h 0.0 in
            let has_spark = ref false in
            List.iter
              (fun (k : Wire_fleet.keeper_summary) ->
                if k.keepalive_running && not k.paused then incr running_count;
                (match k.health with
                 | Wire_fleet.Keeper_working -> incr working_count
                 | Wire_fleet.Keeper_failing -> incr failing_count
                 | Wire_fleet.Keeper_paused -> incr paused_count
                 | Wire_fleet.Keeper_healthy | Wire_fleet.Keeper_idle
                 | Wire_fleet.Keeper_degraded | Wire_fleet.Keeper_recovering
                 | Wire_fleet.Keeper_booting | Wire_fleet.Keeper_offline -> ());
                attention_count :=
                  !attention_count
                  + Option.value ~default:0 (String_map.find_opt k.name attn_by_keeper);
                (match String_map.find_opt k.name t.sandbox_profiles with
                 | Some Wire_fleet.Profile_microvm -> incr microvm_count
                 | Some Wire_fleet.Profile_remote_ssh -> incr ssh_count
                 | Some Wire_fleet.Profile_docker -> incr docker_count
                 | Some (Wire_fleet.Profile_other _) | None -> ());
                (match String_map.find_opt k.name cost_by_keeper with
                 | Some c when Float.is_finite c ->
                     cost_24h_usd := !cost_24h_usd +. c
                 | Some _ | None -> ());
                match (now_opt, String_map.find_opt k.name t.turn_pulses) with
                | Some now_u, Some pulse ->
                    turns_24h :=
                      !turns_24h
                      + Wire_fleet.turns_24h_of_pulse ~now_unix:now_u pulse;
                    let sp =
                      Wire_fleet.sparkline_24h_of_pulse ~now_unix:now_u pulse
                    in
                    List.iteri
                      (fun i v ->
                        if i < Array.length spark_slots then begin
                          spark_slots.(i) <- spark_slots.(i) +. v;
                          has_spark := true
                        end)
                      sp
                | (Some _ | None), (Some _ | None) -> ())
              ks;
            let grp : Wire_fleet.company_group =
              {
                company = bucket_key;
                keepers = ks;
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
                sparkline_24h =
                  if !has_spark then Array.to_list spark_slots else [];
              }
            in
            grp :: acc)
          buckets []
      in
      List.sort
        (fun (a : Wire_fleet.company_group) (b : Wire_fleet.company_group) ->
          match t.group_axis with
          | Group_by_status ->
              let c =
                Int.compare (status_group_rank a.company)
                  (status_group_rank b.company)
              in
              if c <> 0 then c else String.compare a.company b.company
          | Group_by_sandbox ->
              let c =
                Int.compare (sandbox_group_rank a.company)
                  (sandbox_group_rank b.company)
              in
              if c <> 0 then c else String.compare a.company b.company
          | Group_by_runtime | Group_by_company ->
              let c = Int.compare (List.length b.keepers) (List.length a.keepers) in
              if c <> 0 then c else String.compare a.company b.company)
        groups

let companies_nav_rows t =
  let groups = grouped_keepers t in
  List.concat_map
    (fun (g : Wire_fleet.company_group) ->
      if String_set.mem g.company t.collapsed_companies then
        [ Nav_company_collapsed g.company ]
      else List.map (fun k -> Nav_keeper k) g.keepers)
    groups

let filtered_keepers t =
  let matched = filter_matched_keepers t in
  match t.fleet_mode with
  | Nav.Fleet_companies ->
      let groups = grouped_keepers t in
      let uncollapsed =
        List.concat_map
          (fun (g : Wire_fleet.company_group) ->
            if String_set.mem g.company t.collapsed_companies then []
            else g.keepers)
          groups
      in
      if uncollapsed <> [] then uncollapsed
      else List.concat_map (fun (g : Wire_fleet.company_group) -> g.keepers) groups
  | Nav.Fleet_attention ->
      List.stable_sort
        (fun a b ->
          let ra = Health.live_severity_rank (keeper_live_state a) in
          let rb = Health.live_severity_rank (keeper_live_state b) in
          let c = Int.compare rb ra in
          if c <> 0 then c else String.compare a.name b.name)
        matched
  | Nav.Fleet_pulse_wall ->
      List.stable_sort
        (fun (a : Wire_fleet.keeper_summary) (b : Wire_fleet.keeper_summary) ->
          let turns name =
            match String_map.find_opt name t.turn_pulses with
            | Some pulse -> Wire_fleet.turns_24h_of_pulse ~now_unix:t.wall_unix pulse
            | None -> 0
          in
          let c = Int.compare (turns b.name) (turns a.name) in
          if c <> 0 then c else String.compare a.name b.name)
        matched
  | Nav.Fleet_personal -> matched

let company_count t = Wire_fleet.count_companies (filter_matched_keepers t)

let sandbox_profile_of ~keeper t =
  String_map.find_opt keeper t.sandbox_profiles

let fleet_infra_counts t =
  String_map.fold
    (fun _ prof (vm, ssh, dock) ->
      match prof with
      | Wire_fleet.Profile_microvm -> (vm + 1, ssh, dock)
      | Wire_fleet.Profile_remote_ssh -> (vm, ssh + 1, dock)
      | Wire_fleet.Profile_docker -> (vm, ssh, dock + 1)
      | Wire_fleet.Profile_other _ -> (vm, ssh, dock))
    t.sandbox_profiles (0, 0, 0)

let set_wall_unix w t =
  if Float.is_finite w && w > t.wall_unix then { t with wall_unix = w } else t

let sparkline_24h ~now_unix ~keeper t =
  match String_map.find_opt keeper t.turn_pulses with
  | Some pulse -> Wire_fleet.sparkline_24h_of_pulse ~now_unix pulse
  | None -> []

let keeper_turns_24h ~now_unix ~keeper t =
  match String_map.find_opt keeper t.turn_pulses with
  | Some pulse -> Some (Wire_fleet.turns_24h_of_pulse ~now_unix pulse)
  | None -> None

let total_turns_24h ~now_unix t =
  let ks = keepers_list t in
  let has_any, sum =
    List.fold_left
      (fun (has_any, acc) (k : Wire_fleet.keeper_summary) ->
        match String_map.find_opt k.name t.turn_pulses with
        | Some pulse ->
            (true, acc + Wire_fleet.turns_24h_of_pulse ~now_unix pulse)
        | None -> (has_any, acc))
      (false, 0) ks
  in
  if has_any then Some sum else None

let find_keeper ~name t =
  List.find_opt
    (fun (k : Wire_fleet.keeper_summary) -> String.equal k.name name)
    (keepers_list t)

let clamp_index = Store_scroll.clamp_index

let selected_keeper_summary t =
  let ks = filtered_keepers t in
  match t.selected_keeper with
  | Some name -> (
      match
        List.find_opt
          (fun (k : Wire_fleet.keeper_summary) -> String.equal k.name name)
          ks
      with
      | Some k -> Some k
      | None -> List.nth_opt ks (clamp_index (List.length ks) t.selected_index))
  | None -> List.nth_opt ks (clamp_index (List.length ks) t.selected_index)

let selected_company_keeper t =
  let groups = company_groups t in
  let total = List.length groups in
  if total = 0 then None
  else
    let by_name =
      match t.selected_keeper with
      | None -> None
      | Some name ->
          List.find_map
            (fun (g : Wire_fleet.company_group) ->
              List.find_opt
                (fun (k : Wire_fleet.keeper_summary) ->
                  String.equal k.name name)
                g.keepers)
            groups
    in
    match by_name with
    | Some _ as k -> k
    | None -> (
        match List.nth_opt groups (clamp_index total t.selected_index) with
        | Some g -> (
            match g.keepers with lead :: _ -> Some lead | [] -> None)
        | None -> None)

let turns_list t =
  match Observed.to_option t.turns with Some rows -> rows | None -> []

let chat_control_token_for ~keeper t =
  match String_map.find_opt keeper t.chat_control_tokens with
  | Some _ as tok -> tok
  | None -> (
      match
        List.find_opt
          (fun (r : Wire_fleet.keeper_turn_row) ->
            String.equal r.keeper_name keeper)
          (turns_list t)
      with
      | Some row -> row.chat_control_token
      | None -> None)

let update_chat_control_token ~keeper ~token t =
  let trimmed = String.trim token in
  if String.equal trimmed "" then t
  else
    let chat_control_tokens =
      String_map.add keeper trimmed t.chat_control_tokens
    in
    let turns =
      Observed.map
        (List.map (fun (r : Wire_fleet.keeper_turn_row) ->
             if String.equal r.keeper_name keeper then
               { r with chat_control_token = Some trimmed }
             else r))
        t.turns
    in
    { t with chat_control_tokens; turns }

let has_active_chat_stream ~keeper t =
  match String_map.find_opt keeper t.chat_streams with
  | Some b -> b.active
  | None -> false

let active_turn_for ~keeper t =
  match
    List.find_opt
      (fun (r : Wire_fleet.keeper_turn_row) ->
        String.equal r.keeper_name keeper)
      (turns_list t)
  with
  | Some { state = Wire_fleet.Turn_active turn; _ } -> Some turn
  | Some { state = Wire_fleet.Turn_idle | Wire_fleet.Turn_unavailable _; _ }
  | None -> (
      match find_keeper ~name:keeper t with
      | Some k -> k.active_turn
      | None -> None)

let apply_shell ~observed_at shell t =
  {
    t with
    shell = Observed.settle (Observed.answer ~observed_at shell) t.shell;
    raw_shell_scorecard = Some shell.scorecard_24h;
  }

let index_of_keeper_name name (ks : Wire_fleet.keeper_summary list) =
  let rec find i = function
    | [] -> None
    | (k : Wire_fleet.keeper_summary) :: rest ->
        if String.equal k.name name then Some i else find (i + 1) rest
  in
  find 0 ks

let resolve_current_index t (ks : Wire_fleet.keeper_summary list) =
  let len = List.length ks in
  match t.selected_keeper with
  | Some name -> (
      match index_of_keeper_name name ks with
      | Some idx -> idx
      | None -> clamp_index len t.selected_index)
  | None -> clamp_index len t.selected_index

let visual_row_for_selection t ~selected_index ~selected_keeper =
  match t.fleet_mode with
  | Nav.Fleet_attention | Nav.Fleet_pulse_wall | Nav.Fleet_personal ->
      (selected_index, selected_index)
  | Nav.Fleet_companies -> (
      let groups = grouped_keepers t in
      match selected_keeper with
      | None -> (selected_index, selected_index)
      | Some want ->
          let rec walk_groups row = function
            | [] -> (selected_index, selected_index)
            | (g : Wire_fleet.company_group) :: rest ->
                let hdr_row = row in
                if String_set.mem g.company t.collapsed_companies then
                  if
                    List.exists
                      (fun (k : Wire_fleet.keeper_summary) ->
                        String.equal k.name want)
                      g.keepers
                  then (hdr_row, hdr_row)
                  else walk_groups (row + 1) rest
                else
                  let rec walk_members first r = function
                    | [] -> walk_groups r rest
                    | (k : Wire_fleet.keeper_summary) :: ks ->
                        if String.equal k.name want then
                          ((if first then hdr_row else r), r)
                        else walk_members false (r + 1) ks
                  in
                  walk_members true (row + 1) g.keepers
          in
          walk_groups 0 groups)

let sync_selection_after_change ~prev_index ~reset_scroll ~clear_if_empty next =
  let visible = filtered_keepers next in
  let len = List.length visible in
  let n_groups = List.length (company_groups next) in
  let pulse_scroll_offset =
    if reset_scroll || n_groups = 0 then 0
    else min next.pulse_scroll_offset (max 0 (n_groups - 1))
  in
  (* A roster refresh can remove the company the cursor sits on while its
     collapsed flag stays set. Keep the header selection only while its row is
     still one of the navigable rows. *)
  let selected_collapsed_company =
    match next.selected_collapsed_company with
    | None -> None
    | Some company ->
        let still_navigable =
          List.exists
            (function
              | Nav_company_collapsed name -> String.equal name company
              | Nav_keeper _ -> false)
            (companies_nav_rows next)
        in
        if still_navigable then Some company else None
  in
  if len = 0 then
    let selected_keeper = if clear_if_empty then None else next.selected_keeper in
    {
      next with
      selected_index = 0;
      scroll_offset = 0;
      pulse_scroll_offset;
      selected_keeper;
      selected_collapsed_company;
    }
  else
    let selected_index, selected_keeper =
      match next.selected_keeper with
      | Some name -> (
          match index_of_keeper_name name visible with
          | Some idx -> (idx, Some name)
          | None ->
              let idx = clamp_index len prev_index in
              let kp =
                match List.nth_opt visible idx with
                | Some k -> Some k.name
                | None -> None
              in
              (idx, kp))
      | None ->
          let idx = clamp_index len prev_index in
          let kp =
            match List.nth_opt visible idx with
            | Some k -> Some k.name
            | None -> None
          in
          (idx, kp)
    in
    let header_row, vis_row =
      visual_row_for_selection next ~selected_index ~selected_keeper
    in
    let base_scroll = if reset_scroll then 0 else next.scroll_offset in
    let scroll_offset =
      adjust_grouped_scroll ~scroll:base_scroll ~header_row vis_row
    in
    {
      next with
      selected_index;
      scroll_offset;
      pulse_scroll_offset;
      selected_keeper;
      selected_collapsed_company;
    }

let overlay_turn_on_keeper rows (k : Wire_fleet.keeper_summary) =
  match List.find_opt (fun (r : Wire_fleet.keeper_turn_row) ->
    String.equal r.keeper_name k.name) rows with
  | Some { state = Wire_fleet.Turn_active turn; _ } -> { k with active_turn = Some turn }
  | Some { state = Wire_fleet.Turn_idle; _ } -> { k with active_turn = None }
  | Some { state = Wire_fleet.Turn_unavailable _; _ } | None -> k

let overlay_turns_on_keepers rows ks = List.map (overlay_turn_on_keeper rows) ks

let with_newer_preview (preview : Wire_fleet.turn_preview)
    (turn : Wire_fleet.active_turn) =
  if Option.compare Int.compare preview.revision turn.preview_observed_through > 0
  then { turn with preview = Some preview; preview_observed_through = preview.revision }
  else turn

let apply_preview (update : Wire_fleet.turn_preview_update)
    (turn : Wire_fleet.active_turn) =
  if Wire_fleet.preview_update_belongs_to_turn update turn
  then with_newer_preview update.preview turn
  else turn

let map_active_turn f (row : Wire_fleet.keeper_turn_row) =
  match row.state with
  | Wire_fleet.Turn_active turn -> { row with state = Wire_fleet.Turn_active (f turn) }
  | Wire_fleet.Turn_idle | Wire_fleet.Turn_unavailable _ -> row

let apply_row_preview update (row : Wire_fleet.keeper_turn_row) =
  map_active_turn (apply_preview update) row

let apply_keeper_preview update (keeper : Wire_fleet.keeper_summary) =
  { keeper with active_turn = Option.map (apply_preview update) keeper.active_turn }

let observe_turn_preview ~keeper (update : Wire_fleet.turn_preview_update) t =
  let previous_revision =
    Option.bind (String_map.find_opt keeper t.turn_preview_updates)
      (fun previous -> previous.preview.revision)
  in
  if Option.compare Int.compare update.preview.revision previous_revision <= 0
  then t
  else
    let turn_preview_updates = String_map.add keeper update t.turn_preview_updates in
    let turns =
      Observed.map
        (List.map (fun (row : Wire_fleet.keeper_turn_row) ->
           if String.equal row.keeper_name keeper then apply_row_preview update row
           else row))
        t.turns
    in
    let keepers =
      Observed.map
        (List.map (fun (row : Wire_fleet.keeper_summary) ->
           if String.equal row.name keeper then apply_keeper_preview update row
           else row))
        t.keepers
    in
    { t with turn_preview_updates; turns; keepers }

let clear_turn_preview_updates t =
  { t with turn_preview_updates = String_map.empty }

let clear_turns_scope ~since t =
  let keepers =
    Observed.map
      (List.map (fun (keeper : Wire_fleet.keeper_summary) -> { keeper with active_turn = None }))
      t.keepers
  in
  { t with
    keepers;
    turns = Observed.unreported;
    turns_observer_instance_id = None;
    turns_scope_since = Some since;
    turns_background_refresh = false;
    turns_pending_lifecycle = String_set.empty;
    turns_refresh_queued = false;
    turn_preview_updates = String_map.empty;
    interrupting_turn_tokens = String_map.empty;
    esc_attempted_turn_tokens = String_map.empty;
    chat_control_tokens = String_map.empty;
    turn_pulses = String_map.empty;
  }

let current_turns_scope ~started_at t =
  Option.fold ~none:true
    ~some:(fun since -> Clock.Mono.compare started_at since >= 0)
    t.turns_scope_since

let turns_owner_changed ~observer_instance_id t =
  match t.turns_observer_instance_id, observer_instance_id with
  | Some held, Some observed -> not (String.equal held observed)
  | None, _ | Some _, None -> false

let roster_keeper_with_turn t (keeper : Wire_fleet.keeper_summary) =
  match Observed.to_option t.turns with
  | Some rows -> overlay_turn_on_keeper rows keeper
  | None ->
      (match String_map.find_opt keeper.name t.turn_preview_updates with
       | Some update -> apply_keeper_preview update keeper
       | None -> keeper)

let settle_keepers ~observed_at ks t =
  let ks = List.map (roster_keeper_with_turn t) ks in
  { t with keepers = Observed.settle (Observed.answer ~observed_at ks) t.keepers }

let sync_roster_selection ~previous next =
  let prev_index = resolve_current_index previous (filtered_keepers previous) in
  sync_selection_after_change ~prev_index ~reset_scroll:false ~clear_if_empty:true next

let apply_keepers ~observed_at ks t =
  settle_keepers ~observed_at ks t |> sync_roster_selection ~previous:t

let apply_roster ~observed_at (roster : Wire_fleet.keepers_roster) t =
  apply_keepers ~observed_at roster.keepers
    { t with unreadable_keepers = roster.unreadable; declared_keepers = roster.declared }

let apply_roster_extras (extras : Wire_fleet.keeper_roster_extras) t =
  let sandbox_profiles =
    List.fold_left
      (fun acc (name, prof) -> String_map.add name prof acc)
      t.sandbox_profiles extras.sandbox_profiles
  in
  let candle_balances_milli =
    List.fold_left
      (fun acc (name, bal) -> String_map.add name bal acc)
      String_map.empty extras.candle_balances_milli
  in
  (* The roster read carries every keeper's pulse, so it replaces the map: a
     keeper whose row no longer sends one has none. *)
  let turn_pulses =
    List.fold_left
      (fun acc (name, pulse) -> String_map.add name pulse acc)
      String_map.empty extras.turn_pulses
  in
  let keeper_diagnostics =
    List.fold_left
      (fun acc (name, diag) -> String_map.add name diag acc)
      String_map.empty extras.diagnostics
  in
  {
    t with
    sandbox_profiles;
    candle_balances_milli;
    candle_summary_fallback = extras.candle_summary;
    turn_pulses;
    keeper_diagnostics;
    roster_total = extras.roster_total;
    roster_truncated = extras.roster_truncated;
  }

let clear_roster_read_order t =
  { t with roster_read_order = empty_roster_read_order;
           candle_balances_milli = String_map.empty; candle_summary_fallback = None }

let roster_observer_instance_id t =
  if Observed.is_value t.keepers then t.roster_read_order.observer_instance_id else None

let can_read_roster_member ~keeper t = match t.roster_read_order.page with
  | Complete_page names -> String_set.mem keeper names
  | Incomplete_page | Awaiting_roster _ -> false

let roster_refresh_required t = match t.roster_read_order.page with
  | Awaiting_roster _ -> true
  | Incomplete_page | Complete_page _ -> false

let later_time a b = if Clock.Mono.compare a b >= 0 then a else b

let require_roster_read ~since t =
  let order = t.roster_read_order in
  let since = match order.page with
    | Awaiting_roster at -> later_time since at
    | Complete_page _ | Incomplete_page -> since in
  let since = match order.candle with Some (at, _) -> later_time since at | None -> since in
  { t with keepers = Observed.invalidate t.keepers;
    roster_read_order = { order with page = Awaiting_roster since; named = String_map.empty } }

let started_after ~started_at = function
  | None -> true
  | Some previous -> Clock.Mono.compare started_at previous >= 0

let current_roster_read ~started_at t =
  started_after ~started_at t.roster_read_order.latest_full &&
  match t.roster_read_order.page with
  | Awaiting_roster at -> Clock.Mono.compare started_at at >= 0
  | Incomplete_page | Complete_page _ -> true

let current_keeper_row_read ~keeper ~started_at t =
  current_roster_read ~started_at t &&
  started_after ~started_at (Option.map fst (String_map.find_opt keeper t.roster_read_order.named))

let applied_keeper_row ~keeper ~started_at ~before t =
  let named = t.roster_read_order.named in
  before.roster_read_order.named != named &&
  match String_map.find_opt keeper named with
  | Some ((at, _) as receipt) ->
      (* Each applied reply installs its own (start, row) binding, even when
         its value and timestamp match. Unrelated reads keep this binding. *)
      Clock.Mono.equal started_at at &&
      not (Option.exists (fun previous -> previous == receipt)
        (String_map.find_opt keeper before.roster_read_order.named))
  | None -> false

(* A known member can move between the readable and unreadable lists. *)
let replace_roster_member name_of keeper replacement rows =
  let matches row = String.equal (name_of row) keeper in
  match replacement with
  | None -> List.filter (fun row -> not (matches row)) rows
  | Some value when List.exists matches rows ->
      List.map (fun row -> if matches row then value else row) rows
  | Some value ->
      let rec insert = function
        | [] -> [value]
        | head :: _ as rest when String.compare keeper (name_of head) < 0 -> value :: rest
        | head :: tail -> head :: insert tail
      in
      insert rows

let patch_roster_row keeper row t =
  let summary, unreadable, declared, extras = match row with
    | Wire_fleet.Listed (summary, extras) ->
        Some (roster_keeper_with_turn t summary), None, None, Some extras
    | Unreadable unreadable -> None, Some unreadable, None, None
    | Declared_only declared -> None, None, Some declared, None
    | Not_listed -> None, None, None, None in
  (* Execution also supplies sandbox profiles. The Gate owns its balances. *)
  let patch_extra field ~retain map =
    match Option.bind extras field with
    | Some value -> String_map.add keeper value map
    | None when retain && Option.is_some summary -> map
    | None -> String_map.remove keeper map in
  { t with
    keepers = Observed.map (replace_roster_member
      (fun (k : Wire_fleet.keeper_summary) -> k.name) keeper summary) t.keepers;
    unreadable_keepers = replace_roster_member
      (fun (u : Wire_fleet.unreadable_keeper) -> u.name) keeper unreadable t.unreadable_keepers;
    declared_keepers = replace_roster_member
      (fun (d : Wire_fleet.declared_keeper) -> d.name) keeper declared t.declared_keepers;
    sandbox_profiles = patch_extra (fun ex -> ex.sandbox_profile) ~retain:true t.sandbox_profiles;
    candle_balances_milli = (match t.candle_summary_fallback with
      | Some (Wire_fleet.Candle_ready _) ->
          patch_extra (fun ex -> ex.balance_milli) ~retain:false t.candle_balances_milli
      | None | Some (Candle_off | Candle_disabled _) -> String_map.empty);
    turn_pulses = patch_extra (fun ex -> ex.pulse) ~retain:false t.turn_pulses;
    keeper_diagnostics = patch_extra (fun ex -> ex.diagnostics) ~retain:false t.keeper_diagnostics }

(* Missing Candle is a different Gate projection from an authorized read of
   an off or disabled ledger. Only a ready ledger supplies keeper balances. *)
type candle_projection = Omitted | Unavailable | Balances

let candle_projection = function
  | None -> Omitted
  | Some (Wire_fleet.Candle_off | Candle_disabled _) -> Unavailable
  | Some (Wire_fleet.Candle_ready _) -> Balances

type gate_candle_order =
  | Current_projection of roster_read_order
  | Changed_projection of roster_read_order
  | Older_projection of Clock.Mono.t

let compare_gate_candle ~started_at candle order =
  match order.candle with
  | Some (at, previous) when Clock.Mono.compare at started_at > 0 ->
      if candle_projection previous = candle_projection candle
      then Current_projection order else Older_projection at
  | previous ->
      let order = { order with candle = Some (started_at, candle) } in
      match previous with
      | Some (_, previous) when candle_projection previous <> candle_projection candle ->
          Changed_projection { order with named = String_map.empty }
      | Some _ | None -> Current_projection order

let gate_candle order = Option.bind order.candle snd

let observe_keeper_row ~keeper ~started_at (row, candle) t =
  match compare_gate_candle ~started_at candle t.roster_read_order with
  | Older_projection at -> require_roster_read ~since:at t
  | Changed_projection order ->
      require_roster_read ~since:started_at
        { t with roster_read_order = order; candle_summary_fallback = candle;
                 candle_balances_milli = String_map.empty }
  | Current_projection order ->
      let next = { t with roster_read_order = order; candle_summary_fallback = gate_candle order } in
      match row with
      | Wire_fleet.Not_listed -> require_roster_read ~since:started_at next
      | Listed _ | Unreadable _ | Declared_only _ ->
          if not (can_read_roster_member ~keeper next) then require_roster_read ~since:started_at next
          else
            let named = String_map.add keeper (started_at, row) order.named in
            patch_roster_row keeper row { next with roster_read_order = { order with named } }
            |> sync_roster_selection ~previous:t

let observe_roster ~observer_instance_id ~started_at ~observed_at (roster : Wire_fleet.keepers_roster) extras t =
  let candle = Option.bind extras (fun (ex : Wire_fleet.keeper_roster_extras) -> ex.candle_summary) in
  let order = t.roster_read_order in
  let projection =
    if Option.equal String.equal observer_instance_id order.observer_instance_id then
      compare_gate_candle ~started_at candle order
    else match order.candle with
      | Some (at, _) when Clock.Mono.compare at started_at > 0 -> Older_projection at
      | None | Some _ -> compare_gate_candle ~started_at candle empty_roster_read_order in
  match projection with
  | Older_projection at -> require_roster_read ~since:at t
  | Current_projection order | Changed_projection order ->
      let names =
        List.fold_left (fun acc (k : Wire_fleet.keeper_summary) -> String_set.add k.name acc)
          String_set.empty roster.keepers
        |> fun names ->
        List.fold_left (fun acc (u : Wire_fleet.unreadable_keeper) -> String_set.add u.name acc)
          names roster.unreadable
        |> fun names ->
        List.fold_left (fun acc (d : Wire_fleet.declared_keeper) -> String_set.add d.name acc)
          names roster.declared in
      let page = match extras with
        | Some ex when not ex.roster_truncated && ex.roster_total = Some (String_set.cardinal names) ->
            Complete_page names
        | None | Some _ -> Incomplete_page in
      let newer = String_map.filter
          (fun _ (at, _) -> Clock.Mono.compare at started_at > 0) order.named in
      let named, missing = String_map.partition (fun name _ -> String_set.mem name names) newer in
      let order = { order with observer_instance_id; latest_full = Some started_at; page; named } in
      let next = settle_keepers ~observed_at roster.keepers
          { t with roster_read_order = order; unreadable_keepers = roster.unreadable;
                   declared_keepers = roster.declared } in
      let next = match extras with
        | Some ex -> apply_roster_extras ex next
        | None -> { next with roster_total = None; roster_truncated = false } in
      let candle_summary_fallback = gate_candle order in
      let candle_balances_milli = match candle_summary_fallback with
        | Some (Wire_fleet.Candle_ready _) -> next.candle_balances_milli
        | None when Option.is_none observer_instance_id && Option.is_some extras ->
            (* An older, unscoped server can supply balances without a summary. *)
            next.candle_balances_milli
        | None | Some (Candle_off | Candle_disabled _) -> String_map.empty in
      let next = { next with candle_summary_fallback; candle_balances_milli } in
      let next = String_map.fold (fun keeper (_, row) acc -> patch_roster_row keeper row acc) named next
          |> sync_roster_selection ~previous:t in
      if String_map.is_empty missing then next else require_roster_read ~since:started_at next

let diagnostics_for ~keeper t = String_map.find_opt keeper t.keeper_diagnostics

let path_rest_for ~(keeper : Wire_fleet.keeper_summary) t =
  let runnable =
    (not keeper.paused)
    && keeper.keepalive_running
    &&
    match keeper.health with
    | Wire_fleet.Keeper_paused | Wire_fleet.Keeper_offline -> false
    | Wire_fleet.Keeper_healthy
    | Wire_fleet.Keeper_working
    | Wire_fleet.Keeper_idle
    | Wire_fleet.Keeper_degraded
    | Wire_fleet.Keeper_recovering
    | Wire_fleet.Keeper_failing
    | Wire_fleet.Keeper_booting ->
        true
  in
  if not runnable then None
  else
    match String_map.find_opt keeper.name t.keeper_diagnostics with
    | Some { runtime_path_rest = Some r; phase; _ }
      when (match Wire_fleet.classify_path_rest_status r.status with
            | Wire_fleet.Path_rest_resting -> true
            | Wire_fleet.Path_rest_other _ -> false)
           && (match r.release_at_unix with
               | Some ts when t.wall_unix > 0.0 && ts <= t.wall_unix -> false
               | Some _ | None -> true)
           && not
                (match Option.map Wire_fleet.classify_keeper_phase phase with
                | Some
                    ( Wire_fleet.Phase_paused
                    | Wire_fleet.Phase_stopped
                    | Wire_fleet.Phase_offline ) ->
                    true
                | Some (Wire_fleet.Phase_other _) | None -> false) ->
        Some r
    | Some _ | None -> None

let turn_pulse t name = String_map.find_opt name t.turn_pulses

let apply_execution_enrichments ~observed_at (enrichments, candle_opt) t =
  let by_name = Hashtbl.create (max 8 (List.length enrichments)) in
  let sandbox_profiles =
    List.fold_left
      (fun acc (e : Wire_fleet.execution_keeper_enrichment) ->
        Hashtbl.replace by_name e.keeper_name e;
        match e.sandbox_profile with
        | Some p -> String_map.add e.keeper_name p acc
        | None -> acc)
      t.sandbox_profiles enrichments
  in
  let keepers =
    Observed.map
      (List.map (fun (k : Wire_fleet.keeper_summary) ->
           match Hashtbl.find_opt by_name k.name with
           | None -> k
           | Some e ->
               let total_turns =
                 if Observed.is_value k.total_turns then k.total_turns
                 else
                   match e.total_turns with
                   | Some tt -> Observed.known ~observed_at tt
                   | None -> k.total_turns
               in
               { k with total_turns }))
      t.keepers
  in
  let candle_summary_fallback =
    (* Execution is a fallback until the scoped Gate reports its projection,
       including a Gate that has withheld Candle for this reader. *)
    match t.roster_read_order.observer_instance_id, candle_opt with
    | None, (Some _ as supplied) -> supplied
    | Some _, _ | None, None -> t.candle_summary_fallback
  in
  { t with keepers; sandbox_profiles; candle_summary_fallback }

let enrich_scorecard f t =
  let raw_shell_scorecard =
    match t.raw_shell_scorecard with
    | Some _ as r -> r
    | None ->
        Option.map
          (fun (sh : Wire_fleet.dashboard_shell) -> sh.scorecard_24h)
          (Observed.to_option t.shell)
  in
  let shell =
    Observed.map
      (fun (sh : Wire_fleet.dashboard_shell) ->
        let raw = Option.value ~default:sh.scorecard_24h raw_shell_scorecard in
        { sh with scorecard_24h = f raw })
      t.shell
  in
  { t with shell; raw_shell_scorecard }

let observe_worked ~keeper ~at_unix ~elapsed_ms t =
  let worked =
    String_map.update keeper (function
      | Some (latest, _) as previous when latest >= at_unix -> previous
      | Some _ | None -> Some (at_unix, elapsed_ms))
      t.worked
  in
  { t with worked }

let apply_turns ?observer_instance_id ~observed_at rows t =
  let preserve_current_preview keeper (turn : Wire_fleet.active_turn) =
    match active_turn_for ~keeper t with
    | Some previous when String.equal previous.interrupt_token turn.interrupt_token
      && Option.compare Int.compare previous.preview_observed_through
           turn.preview_observed_through > 0 ->
        { turn with preview = previous.preview;
          preview_observed_through = previous.preview_observed_through }
    | Some _ | None -> turn
  in
  let rows =
    List.map (fun (row : Wire_fleet.keeper_turn_row) ->
      let row = map_active_turn (preserve_current_preview row.keeper_name) row in
      match String_map.find_opt row.keeper_name t.turn_preview_updates with
      | Some update -> apply_row_preview update row
      | None -> row) rows
  in
  let chat_control_tokens =
    List.fold_left
      (fun acc (r : Wire_fleet.keeper_turn_row) ->
        match r.chat_control_token with
        | Some tok when not (String.equal (String.trim tok) "") ->
            String_map.add r.keeper_name (String.trim tok) acc
        | Some _ | None -> acc)
      t.chat_control_tokens rows
  in
  let prune_turn_tokens tokens =
    String_map.filter
      (fun keeper tok ->
        match
          List.find_opt
            (fun (r : Wire_fleet.keeper_turn_row) ->
              String.equal r.keeper_name keeper)
            rows
        with
        | Some { state = Wire_fleet.Turn_active turn; _ } ->
            String.equal turn.interrupt_token tok
        | Some { state = Wire_fleet.Turn_idle; _ } -> false
        | Some { state = Wire_fleet.Turn_unavailable _; _ } | None -> true)
      tokens
  in
  let interrupting_turn_tokens = prune_turn_tokens t.interrupting_turn_tokens in
  let esc_attempted_turn_tokens = prune_turn_tokens t.esc_attempted_turn_tokens in
  let keepers = Observed.map (overlay_turns_on_keepers rows) t.keepers in
  let turns = Observed.settle (Observed.answer ~observed_at rows) t.turns in
  let stale = Observed.is_stale turns in
  {
    t with
    turns;
    turns_observer_instance_id =
      (match observer_instance_id with
       | Some _ as owner -> owner
       | None -> t.turns_observer_instance_id);
    turns_background_refresh = t.turns_background_refresh && stale;
    turns_pending_lifecycle =
      (if stale then t.turns_pending_lifecycle else String_set.empty);
    turns_refresh_queued = false;
    interrupting_turn_tokens;
    esc_attempted_turn_tokens;
    chat_control_tokens;
    keepers;
  }

let apply_fleet_stream_event ~observed_at ev t =
  match ev with
  | Wire_fleet.Fleet_snapshot { reading; degraded; _ } ->
      {
        t with
        fleet_reading =
          Observed.settle (Observed.answer ~observed_at reading) t.fleet_reading;
        fleet_degradation = degraded;
      }
  | Wire_fleet.Fleet_changed { reading; _ } ->
      {
        t with
        fleet_reading =
          Observed.settle (Observed.answer ~observed_at reading) t.fleet_reading;
        fleet_degradation = None;
      }
  | Wire_fleet.Fleet_unavailable_snapshot { degradation; _ }
  | Wire_fleet.Fleet_degraded { degradation; _ } ->
      { t with fleet_degradation = Some degradation }

let apply_heartbeat ~keeper ~in_turn ~at_unix t =
  let keepers =
    Observed.map
      (List.map (fun (k : Wire_fleet.keeper_summary) ->
           if not (String.equal k.name keeper) then k
           else
             let active_turn =
               match in_turn with
               | Some false -> None
               | Some true | None -> k.active_turn
             in
             let last_turn_at_unix =
               match k.last_turn_at_unix with
               | Some prev when prev >= at_unix -> Some prev
               | Some _ | None -> Some at_unix
             in
             { k with active_turn; last_turn_at_unix }))
      t.keepers
  in
  { t with keepers }

let retire_pending_tool tool =
  match tool.tool_state with
  | Tool_pending | Tool_result_pending _ ->
      { tool with tool_state = Tool_unfinished; suspended_state = None }
  | Tool_settled | Tool_unfinished -> { tool with suspended_state = None }

let retire_pending_tools tools = List.map retire_pending_tool tools

let suspend_pending_tool tool =
  match tool.tool_state with
  | (Tool_pending | Tool_result_pending _) as prev ->
      { tool with tool_state = Tool_unfinished; suspended_state = Some prev }
  | Tool_settled | Tool_unfinished -> tool

let suspend_pending_tools tools = List.map suspend_pending_tool tools

let reopen_suspended_tools tools =
  List.map
    (fun tool ->
      match tool.tool_state, tool.suspended_state with
      | Tool_unfinished, Some prev ->
          { tool with tool_state = prev; suspended_state = None }
      | (Tool_pending | Tool_result_pending _ | Tool_settled), (Some _ | None)
      | Tool_unfinished, None ->
          tool)
    tools

let has_persisted_op_match f (messages : Wire_fleet.chat_message list) op_ids =
  List.exists
    (fun row ->
      match f row with
      | Some id -> List.exists (String.equal id) op_ids
      | None -> false)
    messages

let apply_chat_history ~observed_at ~keeper (page : Wire_fleet.chat_history_page)
    t =
  let chat_histories =
    let held =
      Option.value ~default:Observed.unreported
        (String_map.find_opt keeper t.chat_histories)
    in
    String_map.add keeper
      (Observed.settle (Observed.answer ~observed_at page) held)
      t.chat_histories
  in
  let chat_streams =
    match String_map.find_opt keeper t.chat_streams with
    | Some b when (not b.terminal_seen) && (b.from_observer || not b.active) ->
        let op_ids = buffer_operation_ids b in
        let retired_by_history =
          has_persisted_op_match Wire_fleet.terminal_operation page.messages op_ids
          || (b.tool_only_settled
              && has_persisted_op_match Wire_fleet.tool_operation page.messages op_ids)
        in
        if retired_by_history then
          let retired =
            {
              b with
              active = false;
              ended = true;
              terminal_seen = true;
              interrupting = false;
              tools = retire_pending_tools b.tools;
            }
          in
          String_map.add keeper retired t.chat_streams
        else t.chat_streams
    | Some _ | None -> t.chat_streams
  in
  { t with chat_histories; chat_streams }

let chat_queue_for ~keeper t =
  Option.value (String_map.find_opt keeper t.chat_queues)
    ~default:{ operations = []; running_batch = None; read = Observed.unreported }

let set_chat_queue ~keeper queue t =
  { t with chat_queues = String_map.add keeper queue t.chat_queues }

let queue_read_slot (queue : chat_queue) = Observed.without_value queue.read

let note_model_content current (event : Wire_fleet.model_content_activity) =
  let compare = Wire_chat_journal.compare_response_owner in
  let start () = Some (Receiving_response { owner = event.owner; blocks = [ event ] }) in
  match current with
  | Waiting_for_content | Receiving_delta _ -> start ()
  | Response_stopped owner ->
      if compare event.owner owner > 0 then start () else None
  | Receiving_response { owner; blocks } ->
      let order = compare event.owner owner in
      if order < 0 then None
      else if order > 0 then start ()
      else
        let same_block (block : Wire_fleet.model_content_activity) =
          Int.equal block.block_index event.block_index
        in
        match blocks with
        | latest :: _ when same_block latest
                           && latest.content_state = event.content_state
                           && latest.channel = event.channel ->
            Some current
        | _ :: _ | [] -> (
            match List.find_opt same_block blocks with
            | Some block when block.content_state = Content_ended || block.channel <> event.channel ->
                None
            | Some _ | None ->
                Some (Receiving_response
                  { owner; blocks = event :: List.filter (fun block -> not (same_block block)) blocks }))

let stop_model_response current owner =
  match owner, current with
  | None, (Waiting_for_content | Receiving_delta _) -> Waiting_for_content
  | None, (Receiving_response _ | Response_stopped _) -> current
  | Some owner, Receiving_response { owner = prev; _ } ->
      if Wire_chat_journal.compare_response_owner owner prev = 0 then
        Response_stopped owner
      else current
  | Some _, Response_stopped _ -> current
  | Some owner, (Waiting_for_content | Receiving_delta _) ->
      Response_stopped owner

let retire_model_activity = function
  | Waiting_for_content | Receiving_delta _ -> Waiting_for_content
  | Receiving_response { owner; _ } | Response_stopped owner -> Response_stopped owner

let note_unscoped_delta current channel delta =
  match current with
  | Waiting_for_content | Receiving_delta _ ->
      if String.equal delta "" then current else Receiving_delta channel
  | Receiving_response _ | Response_stopped _ -> current

let model_response_owner = function
  | Receiving_response { owner; _ } | Response_stopped owner -> Some owner
  | Waiting_for_content | Receiving_delta _ -> None

let latest_response_scope b =
  let model_scope = Option.map
      (fun (owner : Wire_chat_journal.response_owner) -> owner.stream_scope)
      (model_response_owner b.model_activity)
  in
  match b.response_start with
  | Some (Scope_only_start scope) -> Some (Option.fold ~none:scope ~some:(max scope) model_scope)
  | Some Owned_start | None -> model_scope

let before_scope_only_start b (owner : Wire_chat_journal.response_owner) =
  match b.response_start with
  | Some (Scope_only_start scope) when owner.stream_scope < scope ->
      Option.for_all
        (fun (current : Wire_chat_journal.response_owner) ->
           current.content_generation = owner.content_generation)
        (model_response_owner b.model_activity)
  | Some (Scope_only_start _ | Owned_start) | None -> false

let admit_model_bytes b owner =
  match owner, model_response_owner b.model_activity with
  | Wire_chat_journal.Observed_response incoming, _ when before_scope_only_start b incoming ->
      Cut_reply.Drop
  | Wire_chat_journal.Observed_response incoming, Some current
    when Wire_chat_journal.compare_response_owner incoming current < 0 -> Cut_reply.Drop
  | (Wire_chat_journal.Observed_response _ | Unobserved_scope _), _ ->
      Cut_reply.admit b.text_ownership owner

let close_tool_block tool =
  match tool.tool_state with
  | Tool_pending ->
      { tool with tool_state = Tool_result_pending { model_output_after_close = false } }
  | Tool_result_pending _ | Tool_settled | Tool_unfinished -> tool

(* A provider can emit text after a tool block closes, before the tool runs.
   That text takes display precedence while it is open. A later provider
   scope starts after the earlier tool batch has returned. *)
let tool_from_earlier_scope ~stream_scope tool =
  Option.exists (fun scope -> scope < stream_scope) tool.stream_scope

let retire_tool_from_earlier_scope ~stream_scope tool =
  if tool_from_earlier_scope ~stream_scope tool then retire_pending_tool tool
  else tool

let start_model_response b ~content_generation ~stream_scope =
  let current = model_response_owner b.model_activity in
  let retire_earlier () = List.map (retire_tool_from_earlier_scope ~stream_scope) b.tools in
  match content_generation with
  | None ->
      (* Older producers attach a generation to content, but not to starts.
         Only a start with an explicit generation establishes the newer format. *)
      (match b.response_start with
      | Some Owned_start -> b
      | Some (Scope_only_start _) | None ->
          if Option.exists (fun previous -> stream_scope <= previous) (latest_response_scope b) then b
          else
            { b with response_start = Some (Scope_only_start stream_scope);
              model_activity = retire_model_activity b.model_activity; tools = retire_earlier () })
  | Some content_generation ->
      let owner = { Wire_chat_journal.content_generation; stream_scope } in
      let order = Option.map (Wire_chat_journal.compare_response_owner owner) current in
      let precedes_known_scope = Option.is_some current && before_scope_only_start b owner in
      if precedes_known_scope || Option.exists (fun n -> n < 0) order then b
      else
        match Cut_reply.admit b.text_ownership (Observed_response owner) with
        | Cut_reply.Drop -> b
        | Append text_ownership when order = Some 0 ->
            { b with response_start = Some Owned_start; text_ownership }
        | Append text_ownership ->
            let tools =
              match current with
              | Some prior when prior.content_generation < content_generation ->
                  retire_pending_tools b.tools
              | Some _ | None -> retire_earlier ()
            in
            { b with model_activity = Receiving_response { owner; blocks = [] };
              response_start = Some Owned_start; text_ownership; tools }

let note_tool_during_model_output ~stream_scope tool =
  if tool_from_earlier_scope ~stream_scope tool then
    retire_pending_tool tool
  else
    match tool.tool_state with
    | Tool_result_pending { model_output_after_close = false } ->
        { tool with tool_state = Tool_result_pending { model_output_after_close = true } }
    | Tool_pending | Tool_result_pending _ | Tool_settled | Tool_unfinished -> tool

let rec note_tools_during_model_output ~stream_scope = function
  | [] -> []
  | tool :: rest as tools ->
      let next = note_tool_during_model_output ~stream_scope tool in
      let next_rest = note_tools_during_model_output ~stream_scope rest in
      if next == tool && next_rest == rest then tools else next :: next_rest

(* The bytes of a delta are the evidence that output followed a closed tool.
   The bridge writes one activity line per content block, so a block that was
   already open when the tool closed has no second line to say it kept going. *)
let note_tools_during_delta ~delta (owner : Wire_chat_journal.response_owner option) tools =
  match owner with
  | Some owner when not (String.equal delta "") ->
      note_tools_during_model_output ~stream_scope:owner.stream_scope tools
  | Some _ | None -> tools

let fresh_stream_buffer ~from_observer ~operation_id ~request_id =
  {
    request_id;
    operation_id;
    execution_id = None;
    batch_bindings = [];
    turn_ref = None;
    run_started = false;
    interrupting = false;
    text = "";
    text_ownership = Cut_reply.fresh_ownership;
    thinking = "";
    model_activity = empty_model_activity;
    response_start = None;
    tools = [];
    attachments = [];
    active_runtime_id = None;
    attempt_index = None;
    retry_notice = None;
    checkpoint_notice = None;
    protocol_warning = None;
    active = true;
    ended = false;
    terminal_seen = false;
    tool_only_settled = false;
    last_error = None;
    from_observer;
    seen_positions = Position_set.empty;
  }

let start_chat_stream ~keeper ~request_id t =
  let buf =
    fresh_stream_buffer ~from_observer:false ~operation_id:None ~request_id
  in
  {
    t with
    chat_streams = String_map.add keeper buf t.chat_streams;
    esc_attempted_operation_ids =
      String_map.remove keeper t.esc_attempted_operation_ids;
  }

let merge_opt_op prev_op incoming_op =
  match incoming_op with Some _ as x -> x | None -> prev_op

let is_explicit_execution_start = function
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _ ->
      true
  | Wire_fleet.Chunk_accepted { state = Keeper_chat_operation.State_name.Running; _ } -> true
  | Wire_fleet.Chunk_accepted
      {
        state =
          ( Keeper_chat_operation.State_name.Queued
          | Keeper_chat_operation.State_name.Succeeded
          | Keeper_chat_operation.State_name.Failed
          | Keeper_chat_operation.State_name.Cancelled );
        _;
      }
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_error _
  | Wire_fleet.Chunk_ignored ->
      false

let is_queued_acceptance = function
  | Wire_fleet.Chunk_accepted { state = Keeper_chat_operation.State_name.Queued; _ } -> true
  | Wire_fleet.Chunk_accepted
      {
        state =
          ( Keeper_chat_operation.State_name.Running
          | Keeper_chat_operation.State_name.Succeeded
          | Keeper_chat_operation.State_name.Failed
          | Keeper_chat_operation.State_name.Cancelled );
        _;
      }
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_error _
  | Wire_fleet.Chunk_ignored ->
      false

let buffer_matches_operation ~operation_id (b : chat_stream_buffer) =
  String.equal b.request_id operation_id
  || Option.equal String.equal b.operation_id (Some operation_id)

let stream_matches_key ~from_observer ~request_id (b : chat_stream_buffer) =
  if from_observer then buffer_matches_operation ~operation_id:request_id b
  else String.equal b.request_id request_id

(* Activity frames annotate the matching live buffer. They cannot admit a
   request, replace another buffer, or reopen a settled stream. *)
let update_live_stream ~from_observer ~keeper ~request_id ~operation_id update t
    =
  match String_map.find_opt keeper t.chat_streams with
  | Some b
    when b.active
         && Bool.equal b.from_observer from_observer
         && stream_matches_key ~from_observer ~request_id b
         && Option.for_all
              (fun id -> Option.for_all (String.equal id) b.operation_id)
              operation_id ->
      let updated = update b in
      if updated == b then t
      else
        { t with chat_streams = String_map.add keeper updated t.chat_streams }
  | Some _ | None -> t

let update_model_activity ~from_observer ~keeper ~request_id ~operation_id
    update t =
  update_live_stream ~from_observer ~keeper ~request_id ~operation_id
    (fun b ->
      let model_activity = update b.model_activity in
      if model_activity == b.model_activity then b else { b with model_activity })
    t

let update_stream_tool ~from_observer ~keeper ~request_id ~operation_id
    ~tool_use_id update t =
  update_live_stream ~from_observer ~keeper ~request_id ~operation_id
    (fun b ->
      let tools =
        List.map
          (fun tool ->
            if String.equal tool.tool_use_id tool_use_id then update tool else tool)
          b.tools
      in
      { b with tools })
    t

let apply_thinking b ~operation_id ~owner ~thought ~update =
  let admission =
    match owner with
    | Some owner -> admit_model_bytes b (Observed_response owner)
    | None -> Cut_reply.Append b.text_ownership
  in
  match admission with
  | Cut_reply.Drop -> b
  | Append text_ownership ->
      { b with
        operation_id = merge_opt_op b.operation_id operation_id;
        run_started = true;
        thinking = update b.thinking thought;
        text_ownership;
        model_activity = note_unscoped_delta b.model_activity Content_thinking thought;
        tools = note_tools_during_delta ~delta:thought owner b.tools;
        retry_notice = None;
        active = true }

let protocol_warning kind = function
  | Some reason -> kind ^ ": " ^ reason
  | None -> kind

let apply_chat_stream_chunk_core ~from_observer ~allow_takeover ~keeper
    ~request_id ~operation_id_hint chunk t =
  match chunk with
  | Wire_fleet.Chunk_ignored -> t
  | Wire_fleet.Chunk_model_content { operation_id; activity } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b ->
          if before_scope_only_start b activity.owner then b
          else match note_model_content b.model_activity activity with
          | None -> b
          | Some model_activity ->
              let tools =
                match activity.content_state with
                | Content_observed ->
                    note_tools_during_model_output ~stream_scope:activity.owner.stream_scope
                      b.tools
                | Content_ended -> b.tools
              in
              let response_start =
                match b.response_start, model_response_owner b.model_activity with
                | Some (Scope_only_start _), Some previous
                  when activity.owner.content_generation > previous.content_generation -> None
                | (Some (Scope_only_start _ | Owned_start) | None), _ -> b.response_start
              in
              if model_activity == b.model_activity && tools == b.tools && response_start == b.response_start
              then b else { b with model_activity; response_start; tools })
        t
  | Wire_fleet.Chunk_model_response_start { operation_id; content_generation; stream_scope } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b -> start_model_response b ~content_generation ~stream_scope) t
  | Wire_fleet.Chunk_model_response_stop { operation_id; owner } ->
      update_model_activity ~from_observer ~keeper ~request_id ~operation_id
        (fun current -> stop_model_response current owner) t
  | Wire_fleet.Chunk_provider_retry { operation_id; runtime_id; attempt; max_retries; retry_delay_ms; error_status } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun buf ->
          let runtime = Option.fold ~none:"" ~some:(fun id -> id ^ " · ") runtime_id in
          let status = Option.fold ~none:"" ~some:(Printf.sprintf "HTTP %d · ") error_status in
          let retry_notice = Some (Printf.sprintf "%s%sretry %d/%d (%dms)"
              runtime status attempt max_retries retry_delay_ms) in
          { buf with active_runtime_id = merge_opt_op buf.active_runtime_id runtime_id; retry_notice }) t
  | Wire_fleet.Chunk_continuation_checkpoint { operation_id; message; request_id = checkpoint_request } ->
      if Option.for_all (String.equal request_id) checkpoint_request then
        update_live_stream ~from_observer ~keeper ~request_id ~operation_id
          (fun buf -> { buf with checkpoint_notice = Some message }) t
      else t
  | Wire_fleet.Chunk_native_tool_progress { operation_id; tool_use_id; tool_name; progress_label } ->
      update_stream_tool ~from_observer ~keeper ~request_id ~operation_id ~tool_use_id
        (fun tool ->
          match tool.tool_state with
          | Tool_pending | Tool_result_pending _ ->
              { tool with progress_label = Some progress_label;
                          tool_name = Option.value tool_name ~default:tool.tool_name }
          | Tool_unfinished | Tool_settled -> tool) t
  | Wire_fleet.Chunk_tool_approval_event
      { operation_id; tool_use_id; tool_name; status_label; refresh_approvals = _ } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b ->
          let is_open_tool tool =
            match tool.tool_state with
            | Tool_pending | Tool_result_pending _ -> true
            | Tool_unfinished | Tool_settled -> false
          in
          let matches_exact (tool : active_tool_call) =
            String.equal tool.tool_use_id tool_use_id
            || Option.equal String.equal tool.provider_tool_call_id (Some tool_use_id)
          in
          let has_exact = List.exists matches_exact b.tools in
          let matched_fallback = ref false in
          let tools =
            List.map
              (fun tool ->
                let hit =
                  if has_exact then matches_exact tool
                  else
                    (not !matched_fallback)
                    && is_open_tool tool
                    &&
                    match tool_name with
                    | Some name -> String.equal tool.tool_name name
                    | None ->
                        Option.equal String.equal tool.progress_label
                          (Some "awaiting approval")
                in
                if hit then (
                  matched_fallback := true;
                  match tool.tool_state with
                  | Tool_pending | Tool_result_pending _ ->
                      {
                        tool with
                        progress_label = Some status_label;
                        tool_name = Option.value tool_name ~default:tool.tool_name;
                      }
                  | Tool_unfinished | Tool_settled -> tool)
                else tool)
              b.tools
          in
          { b with tools })
        t
  | Wire_fleet.Chunk_stream_protocol_error { operation_id; kind; reason } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun buf -> { buf with protocol_warning = Some (protocol_warning kind reason) }) t
  | Wire_fleet.Chunk_tool_quarantined { operation_id; tool_use_id; kind; reason } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun buf ->
          let tools = List.map (fun tool ->
              if String.equal tool.tool_use_id tool_use_id then retire_pending_tool tool else tool)
            buf.tools in
          { buf with tools; protocol_warning = Some (protocol_warning kind reason) }) t
  | Wire_fleet.Chunk_tool_block_end { operation_id; tool_use_id } ->
      update_stream_tool ~from_observer ~keeper ~request_id ~operation_id ~tool_use_id
        close_tool_block t
  | Wire_fleet.Chunk_batch_bound { operation_id; execution_id } ->
      update_live_stream ~from_observer ~keeper ~request_id
        ~operation_id:(Some operation_id)
        (fun b ->
          let batch_bindings =
            if
              List.exists
                (fun (m, e) ->
                  String.equal m operation_id && String.equal e execution_id)
                b.batch_bindings
            then b.batch_bindings
            else (operation_id, execution_id) :: b.batch_bindings
          in
          { b with execution_id = Some execution_id; batch_bindings })
        t
  | Wire_fleet.Chunk_external_effect_completed { operation_id } ->
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        (fun b -> { b with tool_only_settled = true })
        t
  | Wire_fleet.Chunk_attachment { operation_id; attachment; _ } ->
      let img = Wire_fleet.retained_image_of_attachment attachment in
      let append_unique (b : chat_stream_buffer) =
        let exists =
          List.exists
            (fun (x : Wire_fleet.retained_image) ->
              String.equal x.media_path img.media_path
              || (Option.is_some x.attachment_id
                 && Option.equal String.equal x.attachment_id img.attachment_id))
            b.attachments
        in
        if exists then b else { b with attachments = b.attachments @ [ img ] }
      in
      update_live_stream ~from_observer ~keeper ~request_id ~operation_id
        append_unique t
  | Wire_fleet.Chunk_media_delta { operation_id; mime_type; url; attachment_id; _ } ->
      let path_opt =
        match url, attachment_id with
        | Some u, _ when not (String.equal (String.trim u) "") -> Some (String.trim u)
        | _, Some id when not (String.equal (String.trim id) "") ->
            Some (Wire_attachment.attachment_path id)
        | _ -> None
      in
      (match path_opt with
      | None -> t
      | Some media_path ->
          let img : Wire_fleet.retained_image =
            {
              media_path;
              caption = None;
              mime_type = Some mime_type;
              attachment_id;
              width = None;
              height = None;
              bytes = None;
              filename = None;
              kind = Wire_attachment.kind_of_mime mime_type;
            }
          in
          let append_unique (b : chat_stream_buffer) =
            let exists =
              List.exists
                (fun (x : Wire_fleet.retained_image) ->
                  String.equal x.media_path img.media_path
                  || (Option.is_some x.attachment_id
                     && Option.equal String.equal x.attachment_id img.attachment_id))
                b.attachments
            in
            if exists then b else { b with attachments = b.attachments @ [ img ] }
          in
          update_live_stream ~from_observer ~keeper ~request_id ~operation_id
            append_unique t)
  | ( Wire_fleet.Chunk_accepted _
    | Wire_fleet.Chunk_run_started _
    | Wire_fleet.Chunk_runtime_attempt_started _
    | Wire_fleet.Chunk_text_delta _
    | Wire_fleet.Chunk_thinking_delta _
    | Wire_fleet.Chunk_thinking_snapshot _
    | Wire_fleet.Chunk_tool_start _
    | Wire_fleet.Chunk_tool_args _
    | Wire_fleet.Chunk_tool_end _
    | Wire_fleet.Chunk_reply_details _
    | Wire_fleet.Chunk_turn_done _
    | Wire_fleet.Chunk_run_cancelled _
    | Wire_fleet.Chunk_error _ ) as chunk -> (
      let t =
        if from_observer then t
        else
          match chunk with
          | Wire_fleet.Chunk_accepted { control_token = Some tok; _ } ->
              update_chat_control_token ~keeper ~token:tok t
          | Wire_fleet.Chunk_accepted { control_token = None; _ }
          | Wire_fleet.Chunk_run_started _
          | Wire_fleet.Chunk_runtime_attempt_started _
          | Wire_fleet.Chunk_provider_retry _
          | Wire_fleet.Chunk_continuation_checkpoint _
          | Wire_fleet.Chunk_native_tool_progress _
          | Wire_fleet.Chunk_tool_approval_event _
          | Wire_fleet.Chunk_stream_protocol_error _
          | Wire_fleet.Chunk_text_delta _
          | Wire_fleet.Chunk_thinking_delta _
          | Wire_fleet.Chunk_thinking_snapshot _
          | Wire_fleet.Chunk_model_content _
          | Wire_fleet.Chunk_model_response_start _
          | Wire_fleet.Chunk_model_response_stop _
          | Wire_fleet.Chunk_tool_start _
          | Wire_fleet.Chunk_tool_args _
          | Wire_fleet.Chunk_tool_block_end _
          | Wire_fleet.Chunk_tool_end _
          | Wire_fleet.Chunk_tool_quarantined _
          | Wire_fleet.Chunk_batch_bound _
          | Wire_fleet.Chunk_external_effect_completed _
          | Wire_fleet.Chunk_attachment _
          | Wire_fleet.Chunk_media_delta _
          | Wire_fleet.Chunk_reply_details _
          | Wire_fleet.Chunk_turn_done _
          | Wire_fleet.Chunk_run_cancelled _
          | Wire_fleet.Chunk_error _
          | Wire_fleet.Chunk_ignored ->
              t
      in
      let prev_opt =
        match String_map.find_opt keeper t.chat_streams with
        | Some b
          when stream_matches_key ~from_observer ~request_id b
               && Bool.equal b.from_observer from_observer ->
            Some b
        | Some b
          when (not from_observer)
               && b.from_observer
               && String.equal b.request_id request_id ->
            if is_queued_acceptance chunk || b.ended then None
            else Some { b with from_observer = false }
        | Some b ->
            if
              allow_takeover
              && (not (is_queued_acceptance chunk))
              && ((not b.active) || is_explicit_execution_start chunk)
            then
              Some
                (fresh_stream_buffer ~from_observer
                   ~operation_id:operation_id_hint ~request_id)
            else None
        | None ->
            if is_queued_acceptance chunk then None
            else
              Some
                (fresh_stream_buffer ~from_observer
                   ~operation_id:operation_id_hint ~request_id)
      in
      match prev_opt with
      | None -> t
      | Some prev when prev.ended -> t
      | Some prev ->
          let updated =
            match chunk with
            | Wire_fleet.Chunk_accepted { operation_id; state; _ } ->
                let run_started =
                  prev.run_started
                  ||
                  match state with
                  | Keeper_chat_operation.State_name.Running -> true
                  | Keeper_chat_operation.State_name.Queued
                  | Keeper_chat_operation.State_name.Succeeded
                  | Keeper_chat_operation.State_name.Failed
                  | Keeper_chat_operation.State_name.Cancelled ->
                      false
                in
                let active =
                  match state with
                  | Keeper_chat_operation.State_name.Running -> true
                  | Keeper_chat_operation.State_name.Queued -> prev.run_started
                  | Keeper_chat_operation.State_name.Succeeded
                  | Keeper_chat_operation.State_name.Failed
                  | Keeper_chat_operation.State_name.Cancelled ->
                      false
                in
                (* The head's state is the operation's when the submit
                   was taken. A settled operation's head is followed by its
                   replay and then its run's end, which ends the stream
                   (RFC-agui-1-0-conformance D2 「응답 머리」), so the head
                   ends nothing. *)
                { prev with operation_id = Some operation_id; run_started; active }
            | Wire_fleet.Chunk_run_started { operation_id } ->
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  run_started = true;
                  text = "";
                  text_ownership = Cut_reply.fresh_ownership;
                  thinking = "";
                  model_activity = empty_model_activity;
                  response_start = None;
                  tools = retire_pending_tools prev.tools;
                  retry_notice = None;
                  checkpoint_notice = None;
                  protocol_warning = None;
                  active = true;
                }
            | Wire_fleet.Chunk_runtime_attempt_started
                { operation_id; runtime_id; attempt_index } ->
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  run_started = true;
                  text = "";
                  text_ownership = Cut_reply.retire_attempt prev.text_ownership;
                  thinking = "";
                  model_activity = retire_model_activity prev.model_activity;
                  tools = retire_pending_tools prev.tools;
                  active_runtime_id =
                    (match runtime_id with
                    | Some _ as r -> r
                    | None -> prev.active_runtime_id);
                  attempt_index =
                    (match attempt_index with
                    | Some _ as i -> i
                    | None -> prev.attempt_index);
                  retry_notice = None;
                  active = true;
                }
            | Wire_fleet.Chunk_text_delta { operation_id; delta; owner } -> (
                match admit_model_bytes prev owner with
                | Cut_reply.Append text_ownership ->
                    let response_owner =
                      match owner with
                      | Wire_chat_journal.Observed_response response -> Some response
                      | Wire_chat_journal.Unobserved_scope _ -> None
                    in
                    {
                      prev with
                      operation_id = merge_opt_op prev.operation_id operation_id;
                      run_started = true;
                      text = prev.text ^ delta;
                      text_ownership;
                      model_activity =
                        note_unscoped_delta prev.model_activity Content_text delta;
                      tools = note_tools_during_delta ~delta response_owner prev.tools;
                      retry_notice = None;
                      active = true;
                    }
                | Cut_reply.Drop -> prev)
            | Wire_fleet.Chunk_thinking_delta { operation_id; delta; owner } ->
                apply_thinking prev ~operation_id ~owner ~thought:delta ~update:( ^ )
            | Wire_fleet.Chunk_thinking_snapshot { operation_id; snapshot; owner } ->
                apply_thinking prev ~operation_id ~owner ~thought:snapshot ~update:(fun _ snapshot -> snapshot)
            | Wire_fleet.Chunk_tool_start { stream_scope = Some scope; _ }
              when Option.exists (fun current -> scope < current) (latest_response_scope prev) ->
                prev
            | Wire_fleet.Chunk_tool_start
                {
                  operation_id;
                  tool_use_id;
                  provider_tool_call_id;
                  stream_scope;
                  tool_name;
                  args_preview;
                } ->
                let entry =
                  {
                    tool_use_id;
                    provider_tool_call_id;
                    stream_scope;
                    tool_name;
                    execution_id = None;
                    args_preview;
                    tool_state = Tool_pending;
                    suspended_state = None;
                    progress_label = None;
                    ok = None;
                    output_preview = None;
                  }
                in
                let tools =
                  List.filter_map
                    (fun tool ->
                      if String.equal tool.tool_use_id tool_use_id then None
                      else
                        let tool =
                          match stream_scope with
                          | Some stream_scope -> retire_tool_from_earlier_scope ~stream_scope tool
                          | None -> tool
                        in
                        Some tool)
                    prev.tools
                  @ [ entry ]
                in
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  run_started = true;
                  model_activity = stop_model_response prev.model_activity None;
                  tools;
                  retry_notice = None;
                  active = true;
                }
            | Wire_fleet.Chunk_tool_args
                { operation_id; tool_use_id; arguments } ->
                let tools =
                  List.map
                    (fun (c : active_tool_call) ->
                      if String.equal c.tool_use_id tool_use_id then
                        let args_preview =
                          match arguments with
                          | Wire_fleet.Args_replaced text -> Some text
                          | Wire_fleet.Args_appended delta ->
                              Some (Option.value c.args_preview ~default:"" ^ delta)
                        in
                        { c with args_preview }
                      else c)
                    prev.tools
                in
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  run_started = true;
                  tools;
                  active = true;
                }
            | Wire_fleet.Chunk_tool_end
                {
                  operation_id;
                  tool_use_id;
                  tool_name;
                  execution_id;
                  ok;
                  output_preview;
                } ->
                let found =
                  List.exists
                    (fun (c : active_tool_call) ->
                      String.equal c.tool_use_id tool_use_id)
                    prev.tools
                in
                let tools =
                  if found then
                    List.map
                      (fun (c : active_tool_call) ->
                        if String.equal c.tool_use_id tool_use_id then
                          {
                            c with
                            tool_name =
                              Option.value tool_name ~default:c.tool_name;
                            execution_id =
                              (match execution_id with
                              | Some _ as x -> x
                              | None -> c.execution_id);
                            tool_state = Tool_settled;
                            ok =
                              (match ok with Some _ as x -> x | None -> c.ok);
                            output_preview =
                              (match output_preview with
                              | Some _ as x -> x
                              | None -> c.output_preview);
                          }
                        else c)
                      prev.tools
                  else
                    prev.tools
                    @ [
                        {
                          tool_use_id;
                          provider_tool_call_id = None;
                          stream_scope = None;
                          tool_name = Option.value tool_name ~default:"tool";
                          execution_id;
                          args_preview = None;
                          tool_state = Tool_settled;
                          suspended_state = None;
                          progress_label = None;
                          ok;
                          output_preview;
                        };
                      ]
                in
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  run_started = true;
                  tools;
                  active = true;
                }
            | Wire_fleet.Chunk_reply_details
                { operation_id; reply; turn_ref; turn_outcome } ->
                let tool_only =
                  Option.equal String.equal turn_outcome (Some "external_effect_completed")
                  || Option.equal String.equal turn_outcome (Some "no_visible_reply")
                in
                let text =
                  if tool_only || String.equal (String.trim reply) "" then prev.text
                  else reply
                in
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  turn_ref =
                    (match turn_ref with
                    | Some _ as tr -> tr
                    | None -> prev.turn_ref);
                  run_started = true;
                  text;
                  tool_only_settled = prev.tool_only_settled || tool_only;
                  model_activity = retire_model_activity prev.model_activity;
                  active = true;
                }
            | Wire_fleet.Chunk_turn_done { operation_id; turn_ref; reply } ->
                let text =
                  match reply with
                  | Some r when not (String.equal (String.trim r) "") -> r
                  | Some _ | None -> prev.text
                in
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  turn_ref =
                    (match turn_ref with
                    | Some _ as tr -> tr
                    | None -> prev.turn_ref);
                  text;
                  active = false;
                  ended = true;
                  terminal_seen = true;
                  interrupting = false;
                  tools = retire_pending_tools prev.tools;
                }
            | Wire_fleet.Chunk_run_cancelled { operation_id } ->
                (* Cancelled while queued: before any turn, or between a
                   continuation's turns, whose text stays. There is no error
                   to show. *)
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  active = false;
                  ended = true;
                  terminal_seen = true;
                  interrupting = false;
                  tools = retire_pending_tools prev.tools;
                }
            | Wire_fleet.Chunk_error { operation_id; message; code = _ } ->
                {
                  prev with
                  operation_id = merge_opt_op prev.operation_id operation_id;
                  active = false;
                  ended = true;
                  terminal_seen = true;
                  interrupting = false;
                  last_error = Some message;
                  tools = retire_pending_tools prev.tools;
                }
            | Wire_fleet.Chunk_model_content _
            | Wire_fleet.Chunk_model_response_start _
            | Wire_fleet.Chunk_model_response_stop _
            | Wire_fleet.Chunk_provider_retry _
            | Wire_fleet.Chunk_continuation_checkpoint _
            | Wire_fleet.Chunk_native_tool_progress _
            | Wire_fleet.Chunk_tool_approval_event _
            | Wire_fleet.Chunk_stream_protocol_error _
            | Wire_fleet.Chunk_tool_quarantined _
            | Wire_fleet.Chunk_tool_block_end _
            | Wire_fleet.Chunk_batch_bound _
            | Wire_fleet.Chunk_external_effect_completed _
            | Wire_fleet.Chunk_attachment _
            | Wire_fleet.Chunk_media_delta _
            | Wire_fleet.Chunk_ignored -> prev
          in
          let chat_scroll_offset =
            if
              t.chat_scroll_offset > 0
              && Option.equal String.equal t.selected_keeper (Some keeper)
            then
              t.chat_scroll_offset
              + chat_scroll_delta_for_text ~prev_text:prev.text
                  ~next_text:updated.text
            else t.chat_scroll_offset
          in
          {
            t with
            chat_streams = String_map.add keeper updated t.chat_streams;
            chat_scroll_offset;
          })

let record_stream_position ~keeper ~from_observer ~request_id ~position t =
  match position with
  | None -> t
  | Some s -> (
      match String_map.find_opt keeper t.chat_streams with
      | Some b
        when Bool.equal b.from_observer from_observer
             && stream_matches_key ~from_observer ~request_id b ->
          if Position_set.mem s b.seen_positions then t
          else
            let updated = { b with seen_positions = add_seen_position s b.seen_positions } in
            { t with chat_streams = String_map.add keeper updated t.chat_streams }
      | Some _ | None -> t)

let apply_chat_stream_chunk ?(allow_takeover = false) ?position ~keeper ~request_id
    chunk t =
  let is_dup =
    match position, String_map.find_opt keeper t.chat_streams with
    | Some s, Some b
      when String.equal b.request_id request_id && Position_set.mem s b.seen_positions ->
        true
    | Some _, Some _ | Some _, None | None, (Some _ | None) -> false
  in
  if is_dup then t
  else
    let next =
      apply_chat_stream_chunk_core ~from_observer:false ~allow_takeover ~keeper
        ~request_id ~operation_id_hint:None chunk t
    in
    if next == t then next
    else record_stream_position ~keeper ~from_observer:false ~request_id ~position next

let is_observer_ghost_chunk = function
  | Wire_fleet.Chunk_ignored
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_error _ ->
      true
  | Wire_fleet.Chunk_accepted
      {
        state =
          ( Keeper_chat_operation.State_name.Queued
          | Keeper_chat_operation.State_name.Succeeded
          | Keeper_chat_operation.State_name.Failed
          | Keeper_chat_operation.State_name.Cancelled );
        _;
      } ->
      true
  | Wire_fleet.Chunk_accepted
      { state = Keeper_chat_operation.State_name.Running; _ }
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _ ->
      false

let apply_observer_chat_stream_chunk ~keeper ~operation_id ~position chunk t =
  match chunk with
  | Wire_fleet.Chunk_ignored -> t
  | Wire_fleet.Chunk_accepted _
  | Wire_fleet.Chunk_run_started _
  | Wire_fleet.Chunk_runtime_attempt_started _
  | Wire_fleet.Chunk_provider_retry _
  | Wire_fleet.Chunk_continuation_checkpoint _
  | Wire_fleet.Chunk_native_tool_progress _
  | Wire_fleet.Chunk_tool_approval_event _
  | Wire_fleet.Chunk_stream_protocol_error _
  | Wire_fleet.Chunk_text_delta _
  | Wire_fleet.Chunk_thinking_delta _
  | Wire_fleet.Chunk_thinking_snapshot _
  | Wire_fleet.Chunk_model_content _
  | Wire_fleet.Chunk_model_response_start _
  | Wire_fleet.Chunk_model_response_stop _
  | Wire_fleet.Chunk_tool_start _
  | Wire_fleet.Chunk_tool_args _
  | Wire_fleet.Chunk_tool_block_end _
  | Wire_fleet.Chunk_tool_end _
  | Wire_fleet.Chunk_tool_quarantined _
  | Wire_fleet.Chunk_batch_bound _
  | Wire_fleet.Chunk_external_effect_completed _
  | Wire_fleet.Chunk_attachment _
  | Wire_fleet.Chunk_media_delta _
  | Wire_fleet.Chunk_reply_details _
  | Wire_fleet.Chunk_turn_done _
  | Wire_fleet.Chunk_run_cancelled _
  | Wire_fleet.Chunk_error _ ->
      let apply_on base =
        apply_chat_stream_chunk_core ~from_observer:true ~allow_takeover:true
          ~keeper ~request_id:operation_id
          ~operation_id_hint:(Some operation_id) chunk base
        |> record_stream_position ~keeper ~from_observer:true
             ~request_id:operation_id ~position
      in
      let is_seen b =
        match position with
        | Some s -> Position_set.mem s b.seen_positions
        | None -> false
      in
      let is_same_batch_sibling (b : chat_stream_buffer) =
        match b.execution_id with
        | None -> false
        | Some exec_id ->
            String.equal exec_id operation_id
            || List.exists
                 (fun (m, e) ->
                   String.equal m operation_id && String.equal e exec_id)
                 b.batch_bindings
      in
      let record_batch_binding ~member_id ~exec_id (b : chat_stream_buffer) =
        if
          List.exists
            (fun (m, e) -> String.equal m member_id && String.equal e exec_id)
            b.batch_bindings
        then b
        else { b with batch_bindings = (member_id, exec_id) :: b.batch_bindings }
      in
      (match String_map.find_opt keeper t.chat_streams with
      | Some b when (not b.from_observer) && b.active ->
          (* Active direct POST /chat/stream owns this keeper's live buffer. *)
          t
      | Some b when buffer_matches_operation ~operation_id b ->
          if b.terminal_seen || is_seen b then t
          else if b.from_observer && b.active then apply_on t
          else if is_queued_acceptance chunk then t
          else
            (* Direct stream ended on transport EOF/error or epoch detach
               without a terminal frame (or observer buffer was detached):
               hand off ownership to observer SSE while keeping accumulated
               text, thinking, tools, text_ownership, and seen_positions intact. *)
            let resumed =
              {
                b with
                operation_id = Some operation_id;
                from_observer = true;
                active = true;
                ended = false;
                last_error = None;
                tools = reopen_suspended_tools b.tools;
              }
            in
            let t_resumed =
              {
                t with
                chat_streams = String_map.add keeper resumed t.chat_streams;
              }
            in
            apply_on t_resumed
      | Some b when b.from_observer && b.active -> (
          match chunk with
          | Wire_fleet.Chunk_batch_bound
              { operation_id = member_id; execution_id = exec_id } ->
              (* Remember sibling batch bindings arriving on other members of
                 this batch (even before the active buffer receives its own
                 [Batch_bound]) so later [Chunk_runtime_attempt_started] frames
                 from any sibling in an N>=2 batch never reset this buffer. *)
              let updated = record_batch_binding ~member_id ~exec_id b in
              if updated == b then t
              else
                {
                  t with
                  chat_streams = String_map.add keeper updated t.chat_streams;
                }
          | Wire_fleet.Chunk_accepted _
          | Wire_fleet.Chunk_run_started _
          | Wire_fleet.Chunk_runtime_attempt_started _
          | Wire_fleet.Chunk_provider_retry _
          | Wire_fleet.Chunk_continuation_checkpoint _
          | Wire_fleet.Chunk_native_tool_progress _
          | Wire_fleet.Chunk_tool_approval_event _
          | Wire_fleet.Chunk_stream_protocol_error _
          | Wire_fleet.Chunk_text_delta _
          | Wire_fleet.Chunk_thinking_delta _
          | Wire_fleet.Chunk_thinking_snapshot _
          | Wire_fleet.Chunk_model_content _
          | Wire_fleet.Chunk_model_response_start _
          | Wire_fleet.Chunk_model_response_stop _
          | Wire_fleet.Chunk_tool_start _
          | Wire_fleet.Chunk_tool_args _
          | Wire_fleet.Chunk_tool_block_end _
          | Wire_fleet.Chunk_tool_end _
          | Wire_fleet.Chunk_tool_quarantined _
          | Wire_fleet.Chunk_external_effect_completed _
          | Wire_fleet.Chunk_attachment _
          | Wire_fleet.Chunk_media_delta _
          | Wire_fleet.Chunk_reply_details _
          | Wire_fleet.Chunk_turn_done _
          | Wire_fleet.Chunk_run_cancelled _
          | Wire_fleet.Chunk_error _
          | Wire_fleet.Chunk_ignored ->
              if is_same_batch_sibling b then t
              else if is_explicit_execution_start chunk then apply_on t
              else t)
      | Some _ | None ->
          if is_observer_ghost_chunk chunk then t else apply_on t)

let active_stream_for_operation ~keeper ~operation_id t =
  match String_map.find_opt keeper t.chat_streams with
  | Some b as found
    when b.active
         && (String.equal b.request_id operation_id
            || Option.equal String.equal b.operation_id (Some operation_id)) ->
      found
  | Some _ | None -> None

let set_operation_interrupting ~keeper ~operation_id ~interrupting t =
  match active_stream_for_operation ~keeper ~operation_id t with
  | Some b ->
      let next = { b with interrupting } in
      { t with chat_streams = String_map.add keeper next t.chat_streams }
  | None -> t

let is_operation_interrupting ~keeper ~operation_id t =
  Option.exists (fun b -> b.interrupting)
    (active_stream_for_operation ~keeper ~operation_id t)

let mark_turn_interrupting ~keeper ~interrupt_token t =
  {
    t with
    interrupting_turn_tokens =
      String_map.add keeper interrupt_token t.interrupting_turn_tokens;
  }

let is_turn_interrupting ~keeper ~interrupt_token t =
  match String_map.find_opt keeper t.interrupting_turn_tokens with
  | Some tok -> String.equal tok interrupt_token
  | None -> false

let clear_turn_interrupting ~keeper ~interrupt_token t =
  if is_turn_interrupting ~keeper ~interrupt_token t then
    {
      t with
      interrupting_turn_tokens =
        String_map.remove keeper t.interrupting_turn_tokens;
    }
  else t

let mark_esc_interrupt_attempted_turn ~keeper ~interrupt_token t =
  {
    t with
    esc_attempted_turn_tokens =
      String_map.add keeper interrupt_token t.esc_attempted_turn_tokens;
  }

let is_esc_interrupt_attempted_turn ~keeper ~interrupt_token t =
  match String_map.find_opt keeper t.esc_attempted_turn_tokens with
  | Some tok -> String.equal tok interrupt_token
  | None -> false

let mark_esc_interrupt_attempted_op ~keeper ~operation_id t =
  {
    t with
    esc_attempted_operation_ids =
      String_map.add keeper operation_id t.esc_attempted_operation_ids;
  }

let is_esc_interrupt_attempted_op ~keeper ~operation_id t =
  match String_map.find_opt keeper t.esc_attempted_operation_ids with
  | Some op -> String.equal op operation_id
  | None -> false

let clear_inactive_chat_stream_error ~keeper t =
  match String_map.find_opt keeper t.chat_streams with
  | Some b when (not b.active) && Option.is_some b.last_error ->
      if
        String.equal (String.trim b.text) ""
        && String.equal (String.trim b.thinking) ""
        && b.tools = []
      then { t with chat_streams = String_map.remove keeper t.chat_streams }
      else
        let next = { b with last_error = None } in
        { t with chat_streams = String_map.add keeper next t.chat_streams }
  | Some _ | None -> t

let finish_chat_stream ~keeper ~request_id ~error t =
  match String_map.find_opt keeper t.chat_streams with
  | Some b when (not b.from_observer) && String.equal b.request_id request_id ->
      let next =
        {
          b with
          active = false;
          ended = true;
          interrupting = false;
          tools = suspend_pending_tools b.tools;
          last_error =
            (match error with Some _ as e -> e | None -> b.last_error);
        }
      in
      {
        t with
        chat_streams = String_map.add keeper next t.chat_streams;
        esc_attempted_operation_ids =
          String_map.remove keeper t.esc_attempted_operation_ids;
      }
  | Some _ | None -> t

let detach_chat_streams t =
  {
    t with
    chat_queues = String_map.empty;
    esc_attempted_turn_tokens = String_map.empty;
    esc_attempted_operation_ids = String_map.empty;
    interrupting_turn_tokens = String_map.empty;
    chat_streams =
      String_map.map
        (fun (b : chat_stream_buffer) ->
          if b.active then
            { b with active = false; ended = true; interrupting = false;
                     tools = suspend_pending_tools b.tools }
          else b)
        t.chat_streams;
  }

let set_fleet_mode fleet_mode t =
  let next = { t with fleet_mode; selected_collapsed_company = None } in
  sync_selection_after_change ~prev_index:0 ~reset_scroll:true
    ~clear_if_empty:false next

let cycle_fleet_mode dir t =
  let next_mode =
    match dir with
    | Keymap.Next -> Nav.next_keepers_fleet_mode t.fleet_mode
    | Keymap.Prev -> Nav.prev_keepers_fleet_mode t.fleet_mode
  in
  set_fleet_mode next_mode t

let set_keeper_dive_tab keeper_dive_tab t = { t with keeper_dive_tab }

let cycle_keeper_dive_tab dir t =
  let next_tab =
    match dir with
    | Keymap.Next -> Nav.next_keeper_tab t.keeper_dive_tab
    | Keymap.Prev -> Nav.prev_keeper_tab t.keeper_dive_tab
  in
  { t with keeper_dive_tab = next_tab }

let cycle_origin_mode t =
  let chat_origin_mode =
    match t.chat_origin_mode with
    | Display_origin_bare -> Display_origin_inline
    | Display_origin_inline -> Display_origin_row
    | Display_origin_row -> Display_origin_bare
  in
  { t with chat_origin_mode }

let set_tools_mode chat_tools_mode t =
  { t with chat_tools_mode; chat_turn_details_expanded = false }

let cycle_tools_mode t =
  let chat_tools_mode =
    match t.chat_tools_mode with
    | Slash.Tools_compact -> Slash.Tools_results
    | Slash.Tools_results -> Slash.Tools_full
    | Slash.Tools_full -> Slash.Tools_compact
  in
  let chat_turn_details_expanded =
    match chat_tools_mode with
    | Slash.Tools_compact -> false
    | Slash.Tools_results | Slash.Tools_full -> t.chat_turn_details_expanded
  in
  { t with chat_tools_mode; chat_turn_details_expanded }

let cycle_thinking_mode t =
  let chat_thinking_mode =
    match t.chat_thinking_mode with
    | Thinking_folded -> Thinking_full
    | Thinking_full -> Thinking_hidden
    | Thinking_hidden -> Thinking_folded
  in
  { t with chat_thinking_mode }

let toggle_turn_details t =
  let expanded =
    t.chat_turn_details_expanded
    ||
    match t.chat_tools_mode with
    | Slash.Tools_compact -> false
    | Slash.Tools_results | Slash.Tools_full -> true
  in
  if expanded then
    {
      t with
      chat_turn_details_expanded = false;
      chat_tools_mode = Slash.Tools_compact;
    }
  else
    {
      t with
      chat_turn_details_expanded = true;
      chat_tools_mode = Slash.Tools_full;
    }

let visual_row_for_collapsed_company t company =
  let groups = grouped_keepers t in
  let rec walk row = function
    | [] -> (0, 0)
    | (g : Wire_fleet.company_group) :: rest ->
        if String.equal g.company company then (row, row)
        else
          let step =
            if String_set.mem g.company t.collapsed_companies then 1
            else 1 + List.length g.keepers
          in
          walk (row + step) rest
  in
  walk 0 groups

let toggle_company_collapsed company t =
  let prev_index = resolve_current_index t (filtered_keepers t) in
  let was_collapsed = String_set.mem company t.collapsed_companies in
  let collapsed_companies =
    if was_collapsed then String_set.remove company t.collapsed_companies
    else String_set.add company t.collapsed_companies
  in
  let next = { t with collapsed_companies } in
  if not was_collapsed then
    let selected_was_in_company =
      match t.selected_keeper with
      | None -> true
      | Some sn ->
          let groups = grouped_keepers t in
          List.exists
            (fun (g : Wire_fleet.company_group) ->
              String.equal g.company company
              && List.exists
                   (fun (k : Wire_fleet.keeper_summary) ->
                     String.equal k.name sn)
                   g.keepers)
            groups
    in
    let synced =
      sync_selection_after_change ~prev_index ~reset_scroll:false
        ~clear_if_empty:false next
    in
    let all_collapsed = filtered_keepers next = [] in
    if selected_was_in_company || all_collapsed then
      (* Collapsing the active company (or the last open company) anchors cursor
         on the collapsed company header so the operator can immediately
         re-expand it with Space/Enter instead of getting trapped outside. *)
      let header_row, vis_row = visual_row_for_collapsed_company next company in
      let scroll_offset =
        adjust_grouped_scroll ~scroll:t.scroll_offset ~header_row vis_row
      in
      {
        synced with
        selected_collapsed_company = Some company;
        scroll_offset;
      }
    else
      { synced with selected_collapsed_company = t.selected_collapsed_company }
  else
    (* Expanding clears collapsed-header focus and selects the first keeper in
       this company so the newly revealed members are immediately focused. *)
    let first_keeper_opt =
      let groups = grouped_keepers next in
      List.find_map
        (fun (g : Wire_fleet.company_group) ->
          if String.equal g.company company then
            match g.keepers with k :: _ -> Some k.name | [] -> None
          else None)
        groups
    in
    let next1 =
      {
        next with
        selected_collapsed_company = None;
        selected_keeper =
          (match first_keeper_opt with
          | Some _ as k -> k
          | None -> next.selected_keeper);
      }
    in
    sync_selection_after_change ~prev_index ~reset_scroll:false
      ~clear_if_empty:false next1

let set_group_axis axis t =
  if equal_group_axis t.group_axis axis then t
  else
    let next =
      {
        t with
        group_axis = axis;
        collapsed_companies = String_set.empty;
        selected_collapsed_company = None;
        scroll_offset = 0;
      }
    in
    sync_selection_after_change ~prev_index:0 ~reset_scroll:true
      ~clear_if_empty:false next

let cycle_group_axis t = set_group_axis (next_group_axis t.group_axis) t

let collapse_all_groups t =
  let prev_index = resolve_current_index t (filtered_keepers t) in
  let groups = grouped_keepers t in
  let collapsed_companies =
    List.fold_left
      (fun acc (g : Wire_fleet.company_group) -> String_set.add g.company acc)
      String_set.empty groups
  in
  let first_group =
    match groups with
    | (g : Wire_fleet.company_group) :: _ -> Some g.company
    | [] -> None
  in
  let synced =
    sync_selection_after_change ~prev_index ~reset_scroll:true
      ~clear_if_empty:true { t with collapsed_companies }
  in
  { synced with selected_collapsed_company = first_group; scroll_offset = 0 }

let expand_all_groups t =
  let prev_index = resolve_current_index t (filtered_keepers t) in
  let next =
    {
      t with
      collapsed_companies = String_set.empty;
      selected_collapsed_company = None;
    }
  in
  sync_selection_after_change ~prev_index ~reset_scroll:false
    ~clear_if_empty:false next

let select_keeper name t =
  let changed = not (Option.equal String.equal t.selected_keeper (Some name)) in
  let chat_scroll_offset = if changed then 0 else t.chat_scroll_offset in
  let ks = filtered_keepers t in
  match index_of_keeper_name name ks with
  | Some idx ->
      let selected_keeper = Some name in
      let header_row, vis_row =
        visual_row_for_selection t ~selected_index:idx ~selected_keeper
      in
      let scroll_offset =
        adjust_grouped_scroll ~scroll:t.scroll_offset ~header_row vis_row
      in
      {
        t with
        selected_keeper;
        selected_collapsed_company = None;
        selected_index = idx;
        scroll_offset;
        chat_scroll_offset;
      }
  | None ->
      {
        t with
        selected_keeper = Some name;
        selected_collapsed_company = None;
        chat_scroll_offset;
      }

let move_selection ?viewport_rows ~delta t =
  match t.fleet_mode with
  | Nav.Fleet_companies ->
      let nav_rows = companies_nav_rows t in
      let nav_len = List.length nav_rows in
      if nav_len = 0 then { t with selected_collapsed_company = None }
      else
        let cur_nav =
          match t.selected_collapsed_company with
          | Some c ->
              let rec find i = function
                | [] -> 0
                | Nav_company_collapsed name :: _ when String.equal name c -> i
                | (Nav_company_collapsed _ | Nav_keeper _) :: rest ->
                    find (i + 1) rest
              in
              find 0 nav_rows
          | None -> (
              match t.selected_keeper with
              | Some sn ->
                  let rec find i = function
                    | [] -> clamp_index nav_len t.selected_index
                    | Nav_keeper k :: _ when String.equal k.name sn -> i
                    | (Nav_company_collapsed _ | Nav_keeper _) :: rest ->
                        find (i + 1) rest
                  in
                  find 0 nav_rows
              | None -> clamp_index nav_len t.selected_index)
        in
        let next_nav = clamp_index nav_len (cur_nav + delta) in
        (match List.nth_opt nav_rows next_nav with
        | Some (Nav_company_collapsed company) ->
            let header_row, vis_row =
              visual_row_for_collapsed_company t company
            in
            let scroll_offset =
              adjust_grouped_scroll ?viewport_rows ~scroll:t.scroll_offset
                ~header_row vis_row
            in
            {
              t with
              selected_collapsed_company = Some company;
              scroll_offset;
            }
        | Some (Nav_keeper k) ->
            let ks = filtered_keepers t in
            let selected_index =
              match index_of_keeper_name k.name ks with
              | Some idx -> idx
              | None -> clamp_index (List.length ks) t.selected_index
            in
            let selected_keeper = Some k.name in
            let changed =
              not (Option.equal String.equal t.selected_keeper selected_keeper)
            in
            let chat_scroll_offset =
              if changed then 0 else t.chat_scroll_offset
            in
            let header_row, vis_row =
              visual_row_for_selection t ~selected_index ~selected_keeper
            in
            let scroll_offset =
              adjust_grouped_scroll ?viewport_rows ~scroll:t.scroll_offset
                ~header_row vis_row
            in
            {
              t with
              selected_index;
              scroll_offset;
              selected_keeper;
              selected_collapsed_company = None;
              chat_scroll_offset;
            }
        | None -> t)
  | Nav.Fleet_attention | Nav.Fleet_pulse_wall | Nav.Fleet_personal ->
      let ks = filtered_keepers t in
      let len = List.length ks in
      let cur = resolve_current_index t ks in
      let selected_index = clamp_index len (cur + delta) in
      let selected_keeper =
        match List.nth_opt ks selected_index with
        | Some k -> Some k.name
        | None -> None
      in
      let changed =
        not (Option.equal String.equal t.selected_keeper selected_keeper)
      in
      let chat_scroll_offset = if changed then 0 else t.chat_scroll_offset in
      let header_row, vis_row =
        visual_row_for_selection t ~selected_index ~selected_keeper
      in
      let scroll_offset =
        if len = 0 then 0
        else
          adjust_grouped_scroll ?viewport_rows ~scroll:t.scroll_offset
            ~header_row vis_row
      in
      {
        t with
        selected_index;
        scroll_offset;
        selected_keeper;
        selected_collapsed_company = None;
        chat_scroll_offset;
      }

let move_company_selection ?viewport_rows ~delta t =
  let groups = company_groups t in
  let total = List.length groups in
  if total = 0 then { t with pulse_scroll_offset = 0 }
  else
    let current_group_idx =
      let sel_name =
        match t.selected_keeper with
        | Some _ as s -> s
        | None ->
            Option.map
              (fun (k : Wire_fleet.keeper_summary) -> k.name)
              (selected_company_keeper t)
      in
      let by_selected =
        match sel_name with
        | None -> None
        | Some name ->
            let rec find i = function
              | [] -> None
              | (g : Wire_fleet.company_group) :: rest ->
                  if
                    List.exists
                      (fun (k : Wire_fleet.keeper_summary) ->
                        String.equal k.name name)
                      g.keepers
                  then Some i
                  else find (i + 1) rest
            in
            find 0 groups
      in
      match by_selected with
      | Some idx -> idx
      | None -> clamp_index total t.selected_index
    in
    let target_idx = clamp_index total (current_group_idx + delta) in
    let vr =
      max 1 (Option.value ~default:Store_scroll.default_viewport_rows viewport_rows)
    in
    let max_pulse_scroll = max 0 (total - vr) in
    let pulse_scroll_offset =
      adjust_scroll ~viewport_rows:vr ~scroll:t.pulse_scroll_offset target_idx
      |> Store_scroll.clamp_scroll ~max_scroll:max_pulse_scroll
    in
    match List.nth_opt groups target_idx with
    | None -> { t with pulse_scroll_offset }
    | Some target_group -> (
        match target_group.keepers with
        | [] -> { t with pulse_scroll_offset }
        | lead :: _ ->
            let ks = filtered_keepers t in
            let selected_index =
              match index_of_keeper_name lead.name ks with
              | Some idx -> idx
              | None -> clamp_index (List.length ks) t.selected_index
            in
            let selected_keeper = Some lead.name in
            let changed =
              not (Option.equal String.equal t.selected_keeper selected_keeper)
            in
            let chat_scroll_offset =
              if changed then 0 else t.chat_scroll_offset
            in
            let header_row, vis_row =
              visual_row_for_selection t ~selected_index ~selected_keeper
            in
            let scroll_offset =
              adjust_grouped_scroll ~scroll:t.scroll_offset ~header_row vis_row
            in
            {
              t with
              selected_index;
              scroll_offset;
              pulse_scroll_offset;
              selected_keeper;
              chat_scroll_offset;
            })

let move_chat_scroll ?max_scroll ~delta t =
  let next =
    match max_scroll with
    | None -> max 0 (t.chat_scroll_offset + delta)
    | Some hi ->
        let hi = max 0 hi in
        let base = min hi t.chat_scroll_offset in
        max 0 (min hi (base + delta))
  in
  { t with chat_scroll_offset = next }

let reset_chat_scroll t = { t with chat_scroll_offset = 0 }

let set_filter filter_query t =
  let next = { t with filter_query; selected_collapsed_company = None } in
  sync_selection_after_change ~prev_index:0 ~reset_scroll:true
    ~clear_if_empty:false next

let mark_keeper_details_stale t =
  {
    t with
    keepers = Observed.invalidate t.keepers;
    turn_records = String_map.map Observed.invalidate t.turn_records;
  }

(* A roster change can also mean a finished turn. *)
let mark_keepers_stale t =
  {
    (mark_keeper_details_stale t) with
    turns = Observed.invalidate t.turns;
    turns_background_refresh = false;
  }

let turn_records_for ~keeper t =
  match String_map.find_opt keeper t.turn_records with
  | Some obs -> obs
  | None -> Observed.unreported

let set_turn_records ~keeper obs t =
  { t with turn_records = String_map.add keeper obs t.turn_records }

let cut_reply_for ~keeper ~operation_id t =
  match Operation_map.find_opt (keeper, operation_id) t.cut_replies with
  | Some obs -> obs
  | None -> Observed.unreported

let set_cut_reply ~keeper ~operation_id obs t =
  {
    t with
    cut_replies = Operation_map.add (keeper, operation_id) obs t.cut_replies;
  }

(* A failure row stands for a cut reply when it is the first failure row of
   its operation and no assistant row of that operation is in the history.
   An assistant row with a delivery key sits only in the operation's
   Terminal_result slot (Keeper_chat_store_delivery_rules.validate_delivery_role),
   so it is the operation's delivered reply; a settled failure appended after
   it is a separate fact, not a cut (Keeper_chat_store
   .append_settled_failure_once). One operation can leave two failure rows,
   a Terminal_result one and a Settled_failure one; the reply is drawn once. *)
let cut_reply_rows ~keeper t =
  let messages =
    match String_map.find_opt keeper t.chat_histories with
    | None -> []
    | Some obs -> (
        match Observed.to_option obs with
        | Some (page : Wire_fleet.chat_history_page) -> page.messages
        | None -> [])
  in
  let replied =
    List.fold_left
      (fun acc (m : Wire_fleet.chat_message) ->
        match m.role, Wire_fleet.terminal_operation m with
        | Wire_fleet.Role_assistant, Some op -> String_set.add op acc
        | ( ( Wire_fleet.Role_user
            | Wire_fleet.Role_peer _
            | Wire_fleet.Role_assistant
            | Wire_fleet.Role_system
            | Wire_fleet.Role_tool
            | Wire_fleet.Role_request_failure )
          , (Some _ | None) ) ->
            acc)
      String_set.empty messages
  in
  let _, rows =
    List.fold_left
      (fun (seen, rows) (m : Wire_fleet.chat_message) ->
        match m.role, Wire_fleet.terminal_operation m with
        | Wire_fleet.Role_request_failure, Some op ->
            if String_set.mem op seen || String_set.mem op replied then
              (seen, rows)
            else (String_set.add op seen, (m.id, op) :: rows)
        | ( ( Wire_fleet.Role_user
            | Wire_fleet.Role_peer _
            | Wire_fleet.Role_assistant
            | Wire_fleet.Role_system
            | Wire_fleet.Role_tool
            | Wire_fleet.Role_request_failure )
          , (Some _ | None) ) ->
            (seen, rows))
      (String_set.empty, []) messages
  in
  List.rev rows

let cut_replies_by_row ~keeper t =
  List.fold_left
    (fun acc (row_id, operation_id) ->
      match
        Option.bind
          (Observed.to_option (cut_reply_for ~keeper ~operation_id t))
          Cut_reply.text
      with
      | Some text -> String_map.add row_id text acc
      | None -> acc)
    String_map.empty
    (cut_reply_rows ~keeper t)

(* A history with an answer keeps it, and the read it holds, as before: a
   failure settled into it would turn it stale, and the planner reads only
   freshness until RFC #55665 stage 2, so it would ask again on every plan. *)
let mark_chat_history_failed ~keeper ~failure t =
  match String_map.find_opt keeper t.chat_histories with
  | (None | Some (Observed.Loading _ | Observed.Unreported | Observed.Failed _)) as
    held ->
      {
        t with
        chat_histories =
          String_map.add keeper
            (Observed.settle
               (Observed.answer_failed failure)
               (Option.value held ~default:Observed.unreported))
            t.chat_histories;
      }
  | Some (Observed.Value _ | Observed.Absent) -> t

let mark_chat_history_stale ~keeper t =
  match String_map.find_opt keeper t.chat_histories with
  | None -> t
  | Some hist ->
      {
        t with
        chat_histories =
          String_map.add keeper (Observed.invalidate hist) t.chat_histories;
      }

let mark_stale_all t =
  {
    t with
    shell = Observed.invalidate t.shell;
    keepers = Observed.invalidate t.keepers;
    turns = Observed.invalidate t.turns;
    turns_background_refresh = false;
    turn_records = String_map.map Observed.invalidate t.turn_records;
    fleet_reading = Observed.invalidate t.fleet_reading;
    chat_histories = String_map.map Observed.invalidate t.chat_histories;
    chat_queues = String_map.map (fun q -> { q with read = Observed.invalidate q.read }) t.chat_queues;
    cut_replies = Operation_map.map Observed.invalidate t.cut_replies;
  }

let document_page_in_map ~url map =
  let key = Wire_attachment.canonical_attachment_base_path url in
  if String.equal key "" then 1
  else
    match String_map.find_opt key map with
    | Some p when p >= 1 -> p
    | Some _ | None -> 1

let document_page_for ~url t = document_page_in_map ~url t.document_pages

let set_document_page ~url ~page t =
  let key = Wire_attachment.canonical_attachment_base_path url in
  if String.equal key "" then t
  else
    let clamped = Int.max 1 page in
    let document_pages =
      if clamped <= 1 then String_map.remove key t.document_pages
      else String_map.add key clamped t.document_pages
    in
    { t with document_pages }

let equal_document_pages a b = String_map.equal Int.equal a b
