(** The Keepers a session has read: the rows, their turns, their chat streams, and the operator's place in the list. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_map : Map.S with type key = string
module String_set : Set.S with type elt = string
module Position_set : Set.S with type elt = Chat_frame_position.t

module Operation_map : Map.S with type key = string * string
(** Keyed by [(keeper, operation_id)]. *)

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
  operations : Wire_chat_operations.chat_operation list;
  running_batch : Wire_chat_operations.running_chat_batch option;
  read : unit Observed.t;
}

type chat_stream_buffer = {
  request_id : string;
  operation_id : string option;
  execution_id : string option;
      (** Primary execution operation ID when this member belongs to a coalesced
          batch ([KEEPER_CHAT_BATCH_BOUND]). Persisted terminal/tool rows are
          keyed by [execution_id]. *)
  batch_bindings : (string * string) list;
      (** Observed [(member_id, execution_id)] bindings for the current active
          observer batch so sibling [Chunk_runtime_attempt_started] /
          [Chunk_run_started] frames across N>=2 batch members cannot reset the
          live buffer or erase [execution_id]. *)
  turn_ref : string option;
  run_started : bool;
  interrupting : bool;
  text : string;
  text_ownership : Cut_reply.ownership;
  thinking : string;
  model_activity : Model_activity.t;
  tools : active_tool_call list;
  attachments : Wire_chat_history.retained_image list;
  active_runtime_id : string option;
  attempt_index : int option;
  retry_notice : string option;
  checkpoint_notice : string option;
  protocol_warning : string option;
  active : bool;
  ended : bool;
  terminal_seen : bool;
      (** [true] once a real terminal outcome was observed for this operation
          ([Chunk_turn_done], [Chunk_error], settled [Chunk_accepted], or
          persisted history retirement). Remains [false] after transport EOF
          ([Fleet_chat_stream.finish_chat_stream]) or epoch detach ([Fleet_chat_stream.detach_chat_streams]) so
          observer SSE frames for a still-running operation can take over. *)
  tool_only_settled : bool;
      (** [true] when the turn settled without persisting a separate assistant
          reply row ([KEEPER_EXTERNAL_EFFECT_COMPLETED], [external_effect_completed],
          or [no_visible_reply]). *)
  last_error : string option;
  from_observer : bool;
      (** [true] when this buffer is driven by observer SSE
          [keeper_chat_operation_event] frames rather than a direct local
          [POST /api/v1/keepers/chat/stream] socket. *)
  seen_positions : Position_set.t;
      (** Bounded set (at most [Fleet_chat_stream.max_seen_positions]) of frame positions
          already applied to this buffer across direct [POST /chat/stream] and
          observer SSE delivery, used to ignore duplicate or replayed frames. *)
}

val buffer_operation_ids : chat_stream_buffer -> string list
(** Operation IDs under which persisted history rows for this buffer may be
    recorded (the buffer's own operation/request ID plus its coalesced batch
    [execution_id], when distinct). *)

type t = {
  shell : Wire_dashboard_shell.dashboard_shell Observed.t;
  raw_shell_scorecard : Wire_dashboard_shell.daily_scorecard option;
  keepers : Wire_keepers_roster.keeper_summary list Observed.t;
  roster_read_order : Roster_order.t;
  unreadable_keepers : Wire_keepers_roster.unreadable_keeper list;
      (** Roster rows whose effective meta did not read, from the last roster. *)
  declared_keepers : Wire_keepers_roster.declared_keeper list;
      (** Roster rows of Keepers declared in config that have never started,
          from the last roster. *)
  turns : Wire_keeper_turns.keeper_turn_row list Observed.t;
  turns_observer_instance_id : string option;
      (** The scoped turns reply can arrive before the first roster or handshake. *)
  turns_scope_since : Clock.Mono.t option;
      (** The last Observer ownership boundary for in-flight turn reads. *)
  turns_background_refresh : bool;
      (** The last turn snapshot remains presentable through a connected
          background refresh. Command authority still depends on [turns]. *)
  turns_pending_lifecycle : String_set.t;
      (** Keepers with a lifecycle notice received after the last fresh reply. *)
  turns_refresh_queued : bool;
      (** Follow-up requested while the executor is serving another turn read. *)
  turn_preview_updates : Wire_keeper_turns.turn_preview_update String_map.t;
  worked : (float * int) String_map.t;
      (** Last observed successful completion per Keeper as (Unix time, elapsed ms). *)
  interrupting_turn_tokens : string String_map.t;
      (** In-flight interrupt token per keeper for observed turns without a
          local chat stream or pending tx. *)
  esc_attempted_turn_tokens : string String_map.t;
  esc_attempted_operation_ids : string String_map.t;
  turn_records : Wire_turn_context_fill.keeper_turn_records Observed.t String_map.t;
      (** Recent turn records per keeper, read for the Ctrl+T Context tab. *)
  chat_control_tokens : string String_map.t;
  sandbox_profiles : Wire_keepers_roster.keeper_sandbox_profile String_map.t;
  candle_balances_milli : int String_map.t;
  candle_summary_fallback : Wire_keepers_roster.candle_observation option;
  turn_pulses : Wire_turn_pulse.turn_pulse String_map.t;
      (** Each keeper's turn pulse from the last roster read. *)
  keeper_diagnostics : Wire_keeper_diagnostics.keeper_diagnostics String_map.t;
      (** Per-keeper failure diagnostics, path rest, and failover walk trail
          decoded from the last roster read. *)
  roster_total : int option;
  roster_truncated : bool;
  wall_unix : float;
      (** Current wall-clock Unix seconds used to anchor 24h pulse windows. *)
  fleet_reading : Wire_fleet_stream.fleet_stream_reading Observed.t;
  fleet_degradation : Wire_fleet_stream.fleet_degradation option;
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
      (** Keepers currently carrying an open item in {!Attention.t}, kept in
          sync by [Model.rebuild_attention] so roster sorting and keyboard
          navigation agree. *)
  chat_histories : Wire_chat_history.chat_history_page Observed.t String_map.t;
  chat_queues : chat_queue String_map.t;
  chat_streams : chat_stream_buffer String_map.t;
  cut_replies : Cut_reply.t Observed.t Operation_map.t;
      (** The reply text each cut operation's journal holds, read for its
          failure row. *)
  chat_origin_mode : chat_display_origin;
  chat_tools_mode : Slash.tools_mode;
  chat_thinking_mode : thinking_display;
  chat_turn_details_expanded : bool;
  chat_scroll_offset : int;
  document_pages : int String_map.t;
      (** Active 1-based page index for each rendered chat document attachment,
          keyed by {!Wire_attachment.canonical_attachment_base_path}. Absent
          entries default to page [1]. *)
  keeper_dive_tab : Nav.keeper_tab;
}

val empty : t

val equal_chat_display_origin : chat_display_origin -> chat_display_origin -> bool
val equal_thinking_display : thinking_display -> thinking_display -> bool
val equal_group_axis : group_axis -> group_axis -> bool
val group_axis_label : group_axis -> Say.t

val keepers_list : t -> Wire_keepers_roster.keeper_summary list
val find_keeper : name:string -> t -> Wire_keepers_roster.keeper_summary option
val active_turn_for : keeper:string -> t -> Wire_keeper_turns.active_turn option

val turns_list : t -> Masc_tui_protocol.Wire_keeper_turns.keeper_turn_row list
