(** Fleet & Pulse domain sub-store: Dashboard Shell & Daily Scorecard,
    Companies & Keepers roster (3 grouping modes: [Companies | Attention |
    24h Wall]), live turns, Fleet SSE stream readings, Keeper Chat transcripts
    and streaming buffers, and 5-tab Keeper Dive state.

    Channel 2 live health invariant: live [keeper_summary.health] is updated
    strictly from authoritative server snapshots and heartbeats, never from
    Channel 3 historical incidents or transient HTTP errors. *)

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
  operations : Wire_fleet.chat_operation list;
  running_batch : Wire_fleet.running_chat_batch option;
  read : unit Observed.t;
}

type model_activity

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
      (** [true] once a real terminal outcome was observed for this operation
          ([Chunk_turn_done], [Chunk_error], settled [Chunk_accepted], or
          persisted history retirement). Remains [false] after transport EOF
          ({!finish_chat_stream}) or epoch detach ({!detach_chat_streams}) so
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
      (** Bounded set (at most {!max_seen_positions}) of frame positions
          already applied to this buffer across direct [POST /chat/stream] and
          observer SSE delivery, used to ignore duplicate or replayed frames. *)
}

val buffer_operation_ids : chat_stream_buffer -> string list
(** Operation IDs under which persisted history rows for this buffer may be
    recorded (the buffer's own operation/request ID plus its coalesced batch
    [execution_id], when distinct). *)

val max_seen_positions : int
(** Maximum number of frame positions retained in [seen_positions] per
    {!chat_stream_buffer}. Older entries are pruned when this bound is exceeded. *)

val empty_model_activity : model_activity

val current_model_content : chat_stream_buffer -> Wire_fleet.model_content_channel option
val current_tool : chat_stream_buffer -> active_tool_call option

type roster_read_order

type t = {
  shell : Wire_fleet.dashboard_shell Observed.t;
  raw_shell_scorecard : Wire_fleet.daily_scorecard option;
  keepers : Wire_fleet.keeper_summary list Observed.t;
  roster_read_order : roster_read_order;
  unreadable_keepers : Wire_fleet.unreadable_keeper list;
      (** Roster rows whose effective meta did not read, from the last roster. *)
  declared_keepers : Wire_fleet.declared_keeper list;
      (** Roster rows of Keepers declared in config that have never started,
          from the last roster. *)
  turns : Wire_fleet.keeper_turn_row list Observed.t;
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
  turn_preview_updates : Wire_fleet.turn_preview_update String_map.t;
  worked : (float * int) String_map.t;
      (** Last observed successful completion per Keeper as (Unix time, elapsed ms). *)
  interrupting_turn_tokens : string String_map.t;
      (** In-flight interrupt token per keeper for observed turns without a
          local chat stream or pending tx. *)
  esc_attempted_turn_tokens : string String_map.t;
  esc_attempted_operation_ids : string String_map.t;
  turn_records : Wire_fleet.keeper_turn_records Observed.t String_map.t;
      (** Recent turn records per keeper, read for the Ctrl+T Context tab. *)
  chat_control_tokens : string String_map.t;
  sandbox_profiles : Wire_fleet.keeper_sandbox_profile String_map.t;
  candle_balances_milli : int String_map.t;
  candle_summary_fallback : Wire_fleet.candle_observation option;
  turn_pulses : Wire_fleet.turn_pulse String_map.t;
      (** Each keeper's turn pulse from the last roster read. *)
  keeper_diagnostics : Wire_fleet.keeper_diagnostics String_map.t;
      (** Per-keeper failure diagnostics, path rest, and failover walk trail
          decoded from the last roster read. *)
  roster_total : int option;
  roster_truncated : bool;
  wall_unix : float;
      (** Current wall-clock Unix seconds used to anchor 24h pulse windows. *)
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
      (** Keepers currently carrying an open item in {!Attention.t}, kept in
          sync by [Model.rebuild_attention] so roster sorting and keyboard
          navigation agree. *)
  chat_histories : Wire_fleet.chat_history_page Observed.t String_map.t;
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
val next_group_axis : group_axis -> group_axis
val group_key_of_keeper : t -> Wire_fleet.keeper_summary -> string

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

val open_work_of_preview : Wire_fleet.turn_preview -> open_work option
(** What a running turn is doing, from the work the server saw start and did
    not see end. [None] for a server that does not report the open work, and
    for a failed attempt or a turn that is still preparing. *)

val open_activity_phrase : Wire_fleet.turn_open_activity -> Say.t
(** What one open activity is doing, in the words the status line uses. *)

val open_activity_since : Wire_fleet.turn_open_activity -> float
(** When the activity's channel or stage last changed. *)

val keeper_live_state : Wire_fleet.keeper_summary -> Health.live_state
(** Project authoritative [keeper_health] onto Channel 2 {!Health.live_state}. *)

(** What a context cell shows for one [Wire_fleet.context_reading]. *)
type context_display =
  | Context_fill of { ratio : float; estimated : bool }
      (** [ratio] clamped to [[0, 1]]; [estimated] marks the server's estimate. *)
  | Context_tokens_only of int
      (** A measured input with no reported window. *)
  | Context_unavailable of Wire_fleet.context_unavailable_reason

val context_display : Wire_fleet.context_reading -> context_display

val context_fill_label : estimated:bool -> float -> string
(** ["42%"], or ["~42%"] for an estimate. *)

val context_unavailable_label : Wire_fleet.context_unavailable_reason -> Say.t
(** Short label for why the server has no measured context ratio. *)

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
(** Single-source-of-truth health breakdown across Pulse Hero, Pulse Companies,
    and Keepers Fleet. Strictly separates [offline] (ordinary stopped keepers)
    from [failing] (true live execution faults).
    Invariant: [active = working + healthy + degraded] and
    [active + failing + paused + offline = total]. *)

val fleet_health_counts : Wire_fleet.keeper_summary list -> fleet_health_counts
(** Compute {!fleet_health_counts} over a keeper list. *)

type companies_nav_row =
  | Nav_company_collapsed of string
  | Nav_keeper of Wire_fleet.keeper_summary

val keepers_list : t -> Wire_fleet.keeper_summary list
val filtered_keepers : t -> Wire_fleet.keeper_summary list
val companies_nav_rows : t -> companies_nav_row list
val company_groups :
  ?attention:Wire_fleet.attention_item list ->
  ?now_unix:float ->
  t ->
  Wire_fleet.company_group list
val company_groups_with_costs :
  ?attention:Wire_fleet.attention_item list ->
  ?now_unix:float ->
  keeper_costs_24h:(string * float) list ->
  t ->
  Wire_fleet.company_group list
val grouped_keepers :
  ?attention:Wire_fleet.attention_item list ->
  ?now_unix:float ->
  ?keeper_costs_24h:(string * float) list ->
  t ->
  Wire_fleet.company_group list
(** Group filtered keepers along [t.group_axis] (company, status, sandbox, or
    runtime). Delegates to {!company_groups_with_costs} when [group_axis =
    Group_by_company]. *)
val sandbox_profile_of : keeper:string -> t -> Wire_fleet.keeper_sandbox_profile option
val fleet_infra_counts : t -> int * int * int
(** [(microvm_count, remote_ssh_count, docker_count)] derived from keeper
    [meta.sandbox_profile]. *)
val set_wall_unix : float -> t -> t
(** Advance the fleet store's wall clock used to anchor 24h pulse windows and
    activity ordering. *)
val sparkline_24h : now_unix:float -> keeper:string -> t -> float list
(** 48 half-hour slots ending at the slot holding [now_unix] for [keeper]'s
    turn pulse, or [[]] when [keeper] has no turn pulse. *)
val keeper_turns_24h : now_unix:float -> keeper:string -> t -> int option
(** Executed turns ([ok + failed]) in the 24h window ending at [now_unix] for
    [keeper], or [None] when [keeper] has no turn pulse. *)
val total_turns_24h : now_unix:float -> t -> int option
(** Sum of executed turns ([ok + failed]) in the 24h window ending at [now_unix]
    across keepers in the fleet with turn pulse data, or [None] when no keeper
    has pulse data yet. *)
val find_keeper : name:string -> t -> Wire_fleet.keeper_summary option
val company_count : t -> int
val selected_keeper_summary : t -> Wire_fleet.keeper_summary option
val selected_company_keeper : t -> Wire_fleet.keeper_summary option
(** Resolve the selected keeper across {!company_groups} regardless of
    [collapsed_companies] (for Pulse company-row highlight and dive). *)
val chat_control_token_for : keeper:string -> t -> string option
val update_chat_control_token : keeper:string -> token:string -> t -> t
val active_turn_for : keeper:string -> t -> Wire_fleet.active_turn option
val owner_turn_for : keeper:string -> t -> Wire_fleet.active_turn option
(** The running turn as the Owner published it in [GET /api/v1/keepers/turns],
    or [None] when that row is idle, unavailable or absent. Unlike
    {!active_turn_for} it never falls back to the Keeper listing, so its
    [interrupt_token] is the Owner's own and may name the turn to cut. *)
val has_active_chat_stream : keeper:string -> t -> bool

val apply_shell :
  observed_at:Clock.Mono.t -> Wire_fleet.dashboard_shell -> t -> t
val apply_keepers :
  observed_at:Clock.Mono.t -> Wire_fleet.keeper_summary list -> t -> t
val apply_roster :
  observed_at:Clock.Mono.t -> Wire_fleet.keepers_roster -> t -> t
(** [apply_keepers] for the readable rows; replaces [unreadable_keepers] and
    [declared_keepers]. *)
val apply_roster_extras : Wire_fleet.keeper_roster_extras -> t -> t

val clear_roster_read_order : t -> t
val roster_observer_instance_id : t -> string option
(** Owner of the current roster, absent until a scoped full reply in this epoch. *)
val can_read_roster_member : keeper:string -> t -> bool
(** A named read can replace a member of a fully accounted Gate roster. *)
val require_roster_read : since:Clock.Mono.t -> t -> t
val roster_refresh_required : t -> bool
val current_roster_read : started_at:Clock.Mono.t -> t -> bool
val current_keeper_row_read : keeper:string -> started_at:Clock.Mono.t -> t -> bool
val applied_keeper_row : keeper:string -> started_at:Clock.Mono.t -> before:t -> t -> bool
(** This transition installed the named read, including a fresh observation of
    the same value. A rejected read or a required full roster has no receipt. *)
val observe_roster : observer_instance_id:string option -> started_at:Clock.Mono.t -> observed_at:Clock.Mono.t ->
  Wire_fleet.keepers_roster -> Wire_fleet.keeper_roster_extras option -> t -> t
val observe_keeper_row : keeper:string -> started_at:Clock.Mono.t ->
  Wire_fleet.named_roster_row * Wire_fleet.candle_observation option -> t -> t
(** Changes to membership or Gate projection require a new full roster. *)

val diagnostics_for :
  keeper:string -> t -> Wire_fleet.keeper_diagnostics option

val path_rest_for :
  keeper:Wire_fleet.keeper_summary -> t -> Wire_fleet.runtime_path_rest option
(** Return [Some rest] only when [keeper] is runnable (neither paused nor
    offline) and its walk is actively resting ([rest.status = "resting"]). *)

val roster_priority_rank :
  has_attention:bool ->
  ?path_rest:Wire_fleet.runtime_path_rest ->
  Wire_fleet.keeper_summary ->
  int
(** Single SSOT priority tier for ordering Keepers inside fleet roster groups:
    [0] attention-blocked, [1] failing, [2] degraded/recovering/runnable
    [path_rest], [3] working/booting/active turn, [4] healthy, [5] idle/paused,
    [6] offline. *)

val sort_roster_keepers :
  ?attention_names:String_set.t ->
  t ->
  Wire_fleet.keeper_summary list ->
  Wire_fleet.keeper_summary list
(** Stably sort Keepers by {!roster_priority_rank} ascending, then name
    ascending. Defaults to [t.attention_names] when [~attention_names] is
    omitted. Shared by {!grouped_keepers}, {!companies_nav_rows},
    {!filtered_keepers}, {!visual_row_for_selection}, {!move_selection}, and
    {!Masc_tui_screens_ops.Screen_keepers}. *)

val set_attention_names : String_set.t -> t -> t
(** Replace [t.attention_names] and re-sync selection while keeping the
    currently selected Keeper name and scroll offset where possible. *)

val turn_pulse : t -> string -> Wire_fleet.turn_pulse option
(** The named keeper's turn pulse, [None] when the last roster read sent none. *)
val enrich_scorecard :
  (Wire_fleet.daily_scorecard -> Wire_fleet.daily_scorecard) -> t -> t
val observe_worked : keeper:string -> at_unix:float -> elapsed_ms:int -> t -> t
val apply_turns :
  ?observer_instance_id:string -> observed_at:Clock.Mono.t ->
  Wire_fleet.keeper_turn_row list -> t -> t
val observe_turn_preview :
  keeper:string -> Wire_fleet.turn_preview_update -> t -> t
(** Reconcile a preview only with the matching observed Owner slot. A preview
    received first is available to the next matching turns response. *)
val clear_turn_preview_updates : t -> t
(** [turn_preview_updates] revisions are meaningful within one observer
    process and workspace. *)
val clear_turns_scope : since:Clock.Mono.t -> t -> t
(** Drops current-turn data owned by the previous Observer instance. *)
val current_turns_scope : started_at:Clock.Mono.t -> t -> bool
val turns_owner_changed : observer_instance_id:string option -> t -> bool
val apply_fleet_stream_event :
  observed_at:Clock.Mono.t -> Wire_fleet.fleet_stream_event -> t -> t
val apply_heartbeat :
  keeper:string ->
  in_turn:bool option ->
  at_unix:float ->
  t ->
  t

val apply_chat_history :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_fleet.chat_history_page ->
  t ->
  t

val start_chat_stream : keeper:string -> request_id:string -> t -> t

val apply_chat_stream_chunk :
  ?allow_takeover:bool ->
  ?position:Chat_frame_position.t ->
  keeper:string ->
  request_id:string ->
  Wire_fleet.chat_stream_chunk ->
  t ->
  t
(** Strictly enforces [request_id] ownership on [chat_streams[keeper]]:
    late chunks/errors from a different [request_id] are dropped unless
    [allow_takeover = true] and either the prior buffer is inactive or the chunk
    signals explicit execution start ([Chunk_run_started] /
    [Chunk_accepted { state = Running }]). When [position] is present, records it in
    [seen_positions] (and drops already-seen duplicates) so an observer takeover
    after transport disconnect will not replay earlier deltas. *)

val apply_observer_chat_stream_chunk :
  keeper:string ->
  operation_id:string ->
  position:Chat_frame_position.t option ->
  Wire_fleet.chat_stream_chunk ->
  t ->
  t
(** Apply an AG-UI chunk received over observer SSE
    ([keeper_chat_operation_event]) into [chat_streams[keeper]]. Never
    overwrites or double-appends into an active direct [POST /chat/stream]
    buffer or a buffer whose [terminal_seen = true]. When a direct stream ended
    on transport EOF/error or epoch detach ([not active && not terminal_seen])
    for the same operation, hands off ownership to the observer while preserving
    accumulated content and [seen_positions] deduplication. Avoids spawning ghost
    buffers on lone terminal or ignored frames. *)

val set_operation_interrupting :
  keeper:string -> operation_id:string -> interrupting:bool -> t -> t

val is_operation_interrupting : keeper:string -> operation_id:string -> t -> bool

val mark_turn_interrupting : keeper:string -> interrupt_token:string -> t -> t
val clear_turn_interrupting : keeper:string -> interrupt_token:string -> t -> t
val is_turn_interrupting : keeper:string -> interrupt_token:string -> t -> bool
val mark_esc_interrupt_attempted_turn :
  keeper:string -> interrupt_token:string -> t -> t
val is_esc_interrupt_attempted_turn :
  keeper:string -> interrupt_token:string -> t -> bool
val mark_esc_interrupt_attempted_op :
  keeper:string -> operation_id:string -> t -> t
val is_esc_interrupt_attempted_op :
  keeper:string -> operation_id:string -> t -> bool

val clear_inactive_chat_stream_error : keeper:string -> t -> t

val finish_chat_stream :
  keeper:string -> request_id:string -> error:string option -> t -> t
(** Close a direct [POST /chat/stream] buffer on transport EOF/error without
    setting [terminal_seen = true], so observer SSE frames for a still-running
    operation can take over cleanly. No-op when the keeper's current buffer is
    already owned by the observer ([from_observer = true]). *)

val detach_chat_streams : t -> t
(** End every active stream buffer and keep what it received without setting
    [terminal_seen = true]. For a new epoch, whose guard drops the frames prior
    direct streams still send while allowing new-epoch observer SSE frames to
    resume an in-flight operation. *)

val set_fleet_mode : Nav.keepers_fleet_mode -> t -> t
val cycle_fleet_mode : Keymap.cycle_dir -> t -> t
val set_group_axis : group_axis -> t -> t
val cycle_group_axis : t -> t
val set_keeper_dive_tab : Nav.keeper_tab -> t -> t
val cycle_keeper_dive_tab : Keymap.cycle_dir -> t -> t

val cycle_origin_mode : t -> t
val set_tools_mode : Slash.tools_mode -> t -> t
val cycle_tools_mode : t -> t
val cycle_thinking_mode : t -> t
val toggle_turn_details : t -> t

val toggle_company_collapsed : string -> t -> t
val select_keeper : string -> t -> t
val move_selection : ?viewport_rows:int -> delta:int -> t -> t
val move_company_selection : ?viewport_rows:int -> delta:int -> t -> t
(** Step strictly [±delta] company rows in {!company_groups} (for Pulse
    Companies navigation), updating [pulse_scroll_offset] and selecting the
    target company's lead keeper. *)
val move_chat_scroll : ?max_scroll:int -> delta:int -> t -> t
val reset_chat_scroll : t -> t
val set_filter : string -> t -> t

val mark_stale_all : t -> t
val mark_keeper_details_stale : t -> t
val mark_keepers_stale : t -> t
(** Also marks every keeper's [turn_records] stale. *)

val chat_queue_for : keeper:string -> t -> chat_queue
val set_chat_queue :
  keeper:string -> chat_queue -> t -> t

val queue_read_slot : chat_queue -> unit Observed.t
(** The slot a queue read's transition starts from. The queue read holds no
    data, so a finished read counts as no answer ([Observed.without_value]).
    The slot is [Loading] from a
    read's first partial page, or from the run-next POST and its read-back,
    until the answer;
    the queue GETs the planner and the SSE handler send are not reserved.
    [Reply_chat_queue]'s guard drops pages of a read sent before the one the
    slot holds. *)

val turn_records_for :
  keeper:string -> t -> Wire_fleet.keeper_turn_records Observed.t
(** [Unreported] when the keeper's turn records were never read. *)

val set_turn_records :
  keeper:string -> Wire_fleet.keeper_turn_records Observed.t -> t -> t

val cut_reply_for :
  keeper:string -> operation_id:string -> t -> Cut_reply.t Observed.t
(** [Unreported] when the operation's journal was never read. *)

val set_cut_reply :
  keeper:string -> operation_id:string -> Cut_reply.t Observed.t -> t -> t

val cut_reply_rows : keeper:string -> t -> (string * string) list
(** [(row id, operation_id)] of each failure row in [keeper]'s loaded history
    that stands for a cut reply: the first failure row of its operation, when
    no assistant row of that operation is in the history. An assistant row of
    an operation is its delivered reply, and a failure settled after it is
    not a cut. *)

val cut_replies_by_row : keeper:string -> t -> string String_map.t
(** The rebuilt text to draw under each {!cut_reply_rows} row, keyed by the
    row id: only rows whose journal was read to the end and left text. *)

val mark_chat_history_failed :
  keeper:string -> failure:Observed.failure -> t -> t
val mark_chat_history_stale : keeper:string -> t -> t

val document_page_in_map : url:string -> int String_map.t -> int
(** Active 1-based page for [url] in a [document_pages] map (default [1]). *)

val document_page_for : url:string -> t -> int
(** Active 1-based page for [url] in [t.document_pages] (default [1]). *)

val set_document_page : url:string -> page:int -> t -> t
(** Set the active 1-based page for [url] (clamped to at least [1]; page [1]
    removes the entry so the map stays compact). *)

val equal_document_pages : int String_map.t -> int String_map.t -> bool
