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
  attention_names : String_set.t;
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
    attention_names = String_set.empty;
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

let keepers_list t =
  match Observed.to_option t.keepers with Some ks -> ks | None -> []

let find_keeper ~name t =
  List.find_opt
    (fun (k : Wire_fleet.keeper_summary) -> String.equal k.name name)
    (keepers_list t)

let turns_list t =
  match Observed.to_option t.turns with Some rows -> rows | None -> []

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
