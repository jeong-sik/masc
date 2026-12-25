(** Memory tab: the window and scope, filtered rows, diagrams, and memory reads. *)

open Masc_tui_core
open Masc_tui_protocol

val memory_diff_for :
  keeper:string option ->
  window:Knowledge_state.memory_diff_window ->
  Knowledge_state.t ->
  Wire_memory_diff.memory_diff Observed.t
(** The diff of [keeper]'s memory ([None]: world memory) over [window].
    Each pair keeps its own pending read, even while another window is open. *)

val set_memory_diff :
  keeper:string option ->
  window:Knowledge_state.memory_diff_window ->
  Wire_memory_diff.memory_diff Observed.t ->
  Knowledge_state.t ->
  Knowledge_state.t
val current_memory_diff : Knowledge_state.t -> Wire_memory_diff.memory_diff Observed.t
(** The Knowledge Memory tab's diff: [memory_diff_keeper] over
    [memory_diff_window]. *)

val memory_os_internals_for :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory_journal.memory_os_internals Observed.t
(** The internals read and its answer for [keeper]. *)

val set_memory_os_internals :
  keeper:string -> Wire_keeper_memory_journal.memory_os_internals Observed.t -> Knowledge_state.t -> Knowledge_state.t

val keeper_memory_facts_for :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory.keeper_memory_facts Observed.t
(** The facts read and its answer for [keeper]. *)

val set_keeper_memory_facts :
  keeper:string -> Wire_keeper_memory.keeper_memory_facts Observed.t -> Knowledge_state.t -> Knowledge_state.t

val keeper_memory_activity_for :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory.keeper_memory_activity Observed.t
(** The activity read and its answer for [keeper]. *)

val set_keeper_memory_activity :
  keeper:string -> Wire_keeper_memory.keeper_memory_activity Observed.t -> Knowledge_state.t -> Knowledge_state.t

val set_memory_diff_window : Knowledge_state.memory_diff_window -> Knowledge_state.t -> Knowledge_state.t
val cycle_memory_diff_window : Knowledge_state.t -> Knowledge_state.t
val set_memory_diff_keeper : string option -> Knowledge_state.t -> Knowledge_state.t
val set_memory_view_mode : Knowledge_state.memory_view_mode -> Knowledge_state.t -> Knowledge_state.t
val cycle_memory_view_mode : Knowledge_state.t -> Knowledge_state.t
val toggle_memory_facts_sort : Knowledge_state.t -> Knowledge_state.t
val toggle_memory_turn_window : Knowledge_state.t -> Knowledge_state.t
val open_memory_reading : Knowledge_state.memory_reading_entry -> Knowledge_state.t -> Knowledge_state.t
val close_memory_reading : Knowledge_state.t -> Knowledge_state.t
val scroll_memory_reading : max_scroll:int -> delta:int -> Knowledge_state.t -> Knowledge_state.t

val next_memory_diagram_request_id : Knowledge_state.t -> int
(** Next strictly monotonic request nonce for opening/refreshing a memory
    diagram. Never resets on diagram close or scope change. *)

val open_memory_diagram : Knowledge_state.memory_diagram_state -> Knowledge_state.t -> Knowledge_state.t
val close_memory_diagram : Knowledge_state.t -> Knowledge_state.t
val memory_diagram_matches_scope :
  keeper_opt:string option -> Knowledge_state.memory_diagram_state -> bool
val scroll_memory_diagram : max_scroll:int -> delta:int -> Knowledge_state.t -> Knowledge_state.t
val memory_diagram_rendered : Knowledge_state.memory_diagram_state -> Knowledge_state.memory_diagram_payload option
(** The finished diagram; [None] while the job runs or after it failed. *)

val apply_memory_diagram_progress :
  request_id:int -> Knowledge_state.memory_diagram_phase -> Knowledge_state.t -> Knowledge_state.t
(** Advance the active request to the last confirmed phase. Ignore stale or
    regressing progress and keep the original start time. *)

val apply_memory_diagram_result :
  request_id:int ->
  keeper:string ->
  event_identity:string ->
  kind:Knowledge_state.memory_diagram_kind ->
  mode:Knowledge_state.memory_diagram_mode ->
  (Knowledge_state.memory_diagram_payload, string) result ->
  Knowledge_state.t ->
  Knowledge_state.t
val move_memory_activity :
  keeper:string -> ?viewport_rows:int -> delta:int -> Knowledge_state.t -> Knowledge_state.t
val move_memory_facts :
  keeper:string -> ?viewport_rows:int -> delta:int -> Knowledge_state.t -> Knowledge_state.t
val move_memory_diff_cursor : delta:int -> Knowledge_state.t -> Knowledge_state.t
val world_stories : Knowledge_state.t -> Knowledge_state.world_story list
val cycle_world_order : Knowledge_state.t -> Knowledge_state.t
val cycle_world_chart : Knowledge_state.t -> Knowledge_state.t
val toggle_memory_flow_mode : Knowledge_state.t -> Knowledge_state.t
val is_memory_diff_pinned : Knowledge_state.t -> bool
val pin_memory_diff_revs :
  ?keeper:string option -> from_rev:int -> to_rev:int -> Knowledge_state.t -> Knowledge_state.t
val unpin_memory_diff_revs : Knowledge_state.t -> Knowledge_state.t
val apply_world_memory :
  observed_at:Clock.Mono.t -> Wire_world_memory.world_memory -> Knowledge_state.t -> Knowledge_state.t
val apply_keeper_memory_facts :
  observed_at:Clock.Mono.t ->
  ?keeper:string ->
  Wire_keeper_memory.keeper_memory_facts ->
  Knowledge_state.t ->
  Knowledge_state.t
val apply_keeper_memory_health :
  observed_at:Clock.Mono.t -> Wire_keeper_memory_health.keeper_memory_health_row list -> Knowledge_state.t -> Knowledge_state.t
val fail_keeper_memory_health :
  reason:string -> retryable:bool -> at:Clock.Mono.t -> Knowledge_state.t -> Knowledge_state.t
val record_memory_act_answer :
  keeper:string -> Wire_world_memory.memory_act_answer -> Knowledge_state.t -> Knowledge_state.t

val filtered_memory_conflicts : Knowledge_state.t -> Wire_world_memory.memory_conflict list
val filtered_librarian_writers : Knowledge_state.t -> Wire_world_memory.librarian_writer_row list
val selected_memory_left_row : Knowledge_state.t -> Knowledge_state.memory_left_row option

val health_row_for_keeper :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory_health.keeper_memory_health_row option

val filtered_memory_activity_events :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory.memory_activity_event list

val selected_activity_event_for :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory.memory_activity_event option

val selected_activity_event : Knowledge_state.t -> Wire_keeper_memory.memory_activity_event option
(** Selected memory activity event in the current memory explorer scope.
    Clean hook for PR 2 Pele Card ([.]) and Formation Tree ([Ctrl+O]). *)

val filtered_memory_fact_rows :
  ?captures:Wire_prompt_capture.prompt_capture_index ->
  keeper:string -> Knowledge_state.t -> Knowledge_state.memory_fact_row list

val selected_memory_fact_row :
  ?captures:Wire_prompt_capture.prompt_capture_index ->
  keeper:string -> Knowledge_state.t -> Knowledge_state.memory_fact_row option

val retain_memory_fact_selection :
  keeper:string ->
  previous:Knowledge_state.t ->
  previous_captures:Wire_prompt_capture.prompt_capture_index option ->
  captures:Wire_prompt_capture.prompt_capture_index option ->
  Knowledge_state.t -> Knowledge_state.t
(** Relocate the selected row after its Keeper's facts or captured turns
    change. If the row disappeared, select the nearest remaining index. *)

val filtered_memory_diff_items_for :
  keeper_opt:string option -> Knowledge_state.t -> Knowledge_state.memory_diff_item list
(** Filtered items of [keeper_opt]'s diff over [memory_diff_window]
    ([None]: world memory). *)

val filtered_memory_diff_items : Knowledge_state.t -> Knowledge_state.memory_diff_item list
(** Single-SSOT filtered diff items for [t.memory_diff_keeper]. *)

val selected_memory_diff_item_for :
  keeper_opt:string option -> Knowledge_state.t -> Knowledge_state.memory_diff_item option

val memory_diff_line_count : Knowledge_state.t -> int
(** Exact flattened visual line count of {!filtered_memory_diff_items} for
    line-level scrolling in [3 Knowledge > Memory]. *)

val keeper_memory_diff_line_count : name:string -> Knowledge_state.t -> int
(** Exact rendered line count of [name]'s diff over [memory_diff_window] in
    the [Keeper_memory] tab. *)

val memory_diff_rev_bounds : Wire_memory_diff.memory_diff -> (int * int) option
(** The revisions the diff covers, to pin them: the range the server names, or
    the lowest and highest revision among its changes. *)

val memory_flow_input_of_diff :
  Wire_memory_diff.memory_diff ->
  Knowledge_state.memory_diff_window ->
  Masc_tui_ui.Memory_flow.input
val cycle_memory_subview : Knowledge_state.t -> Knowledge_state.t
val cycle_keeper_memory_subview : Knowledge_state.t -> Knowledge_state.t
val set_keeper_memory_subview : Knowledge_state.keeper_memory_subview -> Knowledge_state.t -> Knowledge_state.t
val apply_memory_health_keeper :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_memory_health.keeper_memory_health_row option ->
  Knowledge_state.t ->
  Knowledge_state.t
val mark_memory_health_keeper_failed :
  at:Clock.Mono.t ->
  ?active_keeper:string ->
  keeper:string ->
  reason:string ->
  retryable:bool ->
  Knowledge_state.t ->
  Knowledge_state.t
val apply_workspace_memory_ledger :
  observed_at:Clock.Mono.t -> Wire_workspace_memory.workspace_memory_ledger -> Knowledge_state.t -> Knowledge_state.t
val mark_workspace_memory_ledger_failed :
  at:Clock.Mono.t -> reason:string -> retryable:bool -> auth_denied:bool -> Knowledge_state.t -> Knowledge_state.t
val apply_workspace_memory_context :
  observed_at:Clock.Mono.t -> Wire_workspace_memory.workspace_memory_context -> Knowledge_state.t -> Knowledge_state.t
val mark_workspace_memory_context_failed :
  at:Clock.Mono.t -> reason:string -> retryable:bool -> auth_denied:bool -> Knowledge_state.t -> Knowledge_state.t
val mark_keeper_memory_facts_failed :
  at:Clock.Mono.t ->
  keeper:string ->
  reason:string ->
  retryable:bool ->
  auth_denied:bool ->
  Knowledge_state.t ->
  Knowledge_state.t
val apply_keeper_memory_journal :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_keeper_memory_journal.keeper_memory_journal ->
  Knowledge_state.t ->
  Knowledge_state.t
val mark_keeper_memory_journal_failed :
  at:Clock.Mono.t ->
  ?active_keeper:string ->
  keeper:string ->
  reason:string ->
  retryable:bool ->
  auth_denied:bool ->
  Knowledge_state.t ->
  Knowledge_state.t
val memory_health_for_keeper :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory_health.keeper_memory_health_row option
val memory_facts_for_keeper :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory.keeper_memory_facts option
val memory_journal_for_keeper :
  keeper:string -> Knowledge_state.t -> Wire_keeper_memory_journal.keeper_memory_journal option
val toggle_fact_category : string -> Knowledge_state.t -> Knowledge_state.t
val move_memory_subview_scroll : ?max_scroll:int -> delta:int -> Knowledge_state.t -> Knowledge_state.t
val move_facts_selection : count:int -> delta:int -> Knowledge_state.t -> Knowledge_state.t

val memory_left_rows : Knowledge_state.t -> Knowledge_state.memory_left_row list

val memory_diff_entry_count : Knowledge_state.t -> int
