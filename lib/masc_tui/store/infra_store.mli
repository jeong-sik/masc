(** Infrastructure domain sub-store: Unified Sandboxes (microVM guests +
    [remote_ssh] pools + Docker + host storage/GC), Repositories &
    Read-Only Diffs, and Unified Activity & System Logs bounded ring with typed
    [Stream_gap] accounting. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_map : Map.S with type key = string

val max_logs : int
(** The newest lines a log list keeps. A read asks for as many, so it takes away no
    line that still fits. *)

val max_activity : int

type activity_kind =
  | Activity_tool_call
  | Activity_turn_complete
  | Activity_agent_core
  | Activity_other
  | Activity_stream_gap

val activity_kind_label : activity_kind -> string

type activity_row = {
  at_unix : float;
  kind : activity_kind;
  keeper : string option;
  summary : string;
  detail : string option;
}

type repo_activity = {
  repo_id : string;  (** The repository this slot answers for. *)
  activity : Wire_infra.repository_activity Observed.t;
}

type activity_source_filter =
  | Source_all
  | Source_logs
  | Source_events

type timeline_entry =
  | Entry_log of Wire_infra.system_log_entry
  | Entry_event of activity_row
module String_set : Set.S with type elt = string

type level_logs = {
  level : Wire_infra.log_level;
  lines : Wire_infra.system_log_entry list;
      (** The newest lines at [level] and up, newest first. *)
}
(** A level filter of the log. It keeps lines of its own: most lines are [Log_info],
    so the newest of every level hold few of the ones a filter is for. *)

type code_right_mode =
  | Code_file
  | Code_search_results
  | Code_lsp_results
  | Code_git_status
  | Code_git_branches
  | Code_git_worktrees
  | Code_git_blame
  | Code_git_log
  | Code_review

type name_pick = {
  name : string;
  occurrence : int;
      (** From 1, counted as the server counts the starts of [name] on the
          line: by substring, not by word, so the [ask] inside [task] is the
          first start of [ask] when [task] comes earlier. *)
}

type name_picker = {
  line : int;  (** From 1: the cursor's line when the list opened. *)
  revision : string;
  names : name_pick list;
  selected : int;
}

type code_state = {
  scope : Wire_infra.workspace_scope;
  expanded_dirs : String_set.t;
  children_by_dir : Wire_infra.workspace_tree_node list String_map.t;
  tree_loaded : bool;
  tree_selected_index : int;
  tree_scroll_offset : int;
  right_mode : code_right_mode;
  active_file_path : string option;
  open_file :
    (Wire_infra.workspace_scope * string * Wire_infra.workspace_file_content)
    Observed.t;
  file_scroll_offset : int;
  file_cursor_line : int;
      (** The open file's cursor, a 0-based line index. Up and Down move it
          and the view follows; a jump puts it on the target line. *)
  pending_jump_line : (string * int) option;
  files_catalog :
    (Wire_infra.workspace_scope * Wire_infra.workspace_files_catalog) Observed.t;
  search_result :
    (Wire_infra.workspace_scope * Wire_infra.workspace_search_result) Observed.t;
  search_selected_index : int;
  active_search_query : string option;
      (** The query last submitted in this scope's search pane; [None] when
          no search is awaiting a reply (cleared on settlement, leaving the
          search pane, or changing scope). *)
  lsp_asked : Wire_infra.lsp_ask option;
      (** The question or outline last asked. Only its answer fills
          [lsp_answer]: one that arrives for an earlier ask is dropped. *)
  lsp_answer : Wire_infra.lsp_answer Observed.t;
  lsp_selected_index : int;
  name_picker : name_picker option;
      (** The names on the cursor's line, open over the file while one is
          picked to ask about. *)
  git_status :
    (Wire_infra.workspace_scope * Wire_infra.git_status_snapshot) Observed.t;
  git_branches :
    (Wire_infra.workspace_scope * Wire_infra.git_branch_entry list) Observed.t;
  git_worktrees :
    (Wire_infra.workspace_scope * Wire_infra.git_worktree_entry list) Observed.t;
  git_blame :
    (Wire_infra.workspace_scope * string * Wire_infra.git_blame_entry list)
    Observed.t;
  git_log :
    (Wire_infra.workspace_scope * string * Wire_infra.git_log_commit list)
    Observed.t;
  git_diff :
    (Wire_infra.workspace_scope * string * Wire_infra.git_diff_snapshot)
    Observed.t;
  git_scroll_offset : int;
}

type sandbox_request

type keeper_sandbox_read = private {
  observation : Wire_infra.keeper_sandbox_response Observed.t;
  retained : (Wire_infra.keeper_sandbox_response * Clock.Mono.t) option;
  pending : sandbox_request option;
}
(** A read carries any later dataset invalidation and inventory transition
    until it settles. A changed binding can confirm the same target or
    contradict a late answer. *)

val sandbox_requested_at : keeper_sandbox_read -> Clock.Mono.t option
val sandbox_read_changed : keeper_sandbox_read -> bool

(** The File inspector's read. Loading and failure belong to this file, so
    one file's state never shows under another file's title. *)
type file_peek_read = {
  peek_keeper : string;
  peek_path : string;
  peek_content : Wire_infra.workspace_file_content Observed.t;
}

type sandbox_target = Browse_sandboxes | Target_keeper of string

type sandbox_entry = Wire_infra.keeper_sandbox_detail

type sandbox_row =
  | Reported of sandbox_entry
  | Retained of sandbox_entry
  | Declared of { keeper : string; profile : Wire_keepers_roster.keeper_sandbox_profile }

type sandbox_fallback_source = Fleet_snapshot | Keeper_roster

type sandbox_inventory

type sandbox_view = {
  entries : sandbox_row list;
  selected : (int * sandbox_row) option;
  filtered_out : bool;
}

type t = {
  active_tab : Nav.infra_tab;
  sandboxes : sandbox_inventory Observed.t;
  keeper_sandboxes : keeper_sandbox_read String_map.t;
      (** One slot per keeper the sandbox route was asked about. *)
  repositories : Wire_infra.repository_list Observed.t;
  repository_details : Wire_infra.repository_observation Observed.t String_map.t;
  repo_activity : repo_activity option;
  logs : Wire_infra.system_log_entry list;
      (** The newest lines of every level, newest first, whatever the filter. The
          Sandbox tab and the incident drawer show them too. *)
  logs_loaded : bool;
  activity_events_loaded : bool;
  activity_seen_seqs : String_set.t;
  activity_seen_entries : (string * float) list;
  last_log_seq : int option;
  stream_gap_count : int;
  log_level_filter : level_logs option;
  log_keeper_filter : string option;
  source_filter : activity_source_filter;
  activity_events : activity_row list;
  acting_rail_open : bool;
  acting_selected_index : int;
  runtime_trace : (string * Wire_infra.runtime_trace_snapshot) Observed.t;
  runtime_trace_keeper : string option;
  code : code_state;
  lsp_generation : int;
  search_generation : int;
      (** Numbers each code search submitted. It outlives [code], which a
          change of scope starts over. *)
  file_peek : file_peek_read option;
      (** The File inspector's read. [None] until one opens. *)
  show_raw_json : bool;
  sandbox_target : sandbox_target;
      (** Explicit navigation keeps the requested Keeper across inventory replies.
          Browsing and a user filter select within the visible rows. *)
  selected_index : int;
  scroll_offset : int;
  diff_scroll_offset : int;
  change_selected_index : int;
  change_scroll_offset : int;
  detail_scroll_offset : int;
  filter_query : string;
}

val empty : t

val set_tab : Nav.infra_tab -> t -> t
val cycle_tab : Keymap.cycle_dir -> t -> t

val sandbox_observation : t -> Wire_infra.sandboxes_snapshot Observed.t
val sandbox_snapshot : t -> Wire_infra.sandboxes_snapshot option
val fleet_sandbox_for : keeper:string -> t -> sandbox_entry option
val resolve_sandbox :
  keeper:string -> t -> (sandbox_entry * sandbox_fallback_source option) option
(** Prefer the newest measured detail, favoring the named read on ties. The source is
    present when the inventory supplied the row. *)

val apply_sandboxes :
  observed_at:Clock.Mono.t -> Wire_infra.sandboxes_snapshot -> t -> t
val discard_sandbox_inventory : t -> t
(** Keep independent named reads, preserving invalidation of measurements
    already superseded or marked stale by the departing inventory. *)
val apply_missing_sandbox_route : fleet:Fleet_state.t -> t -> t
(** HTTP 404 on the fleet route permits a view of declared profiles. It
    carries neither measurements nor a timestamp for an inventory. *)
val sync_sandbox_roster :
  previous:Fleet_state.t -> fleet:Fleet_state.t -> t -> t * bool
(** Recheck a changed declaration on a server with no fleet route. The
    flag indicates a new selection or profile for the visible detail. *)
val keeper_sandbox_for :
  keeper:string -> t -> Wire_infra.keeper_sandbox_response Observed.t
(** [keeper]'s slot. [Unreported] until the route answers for [keeper]. *)

val keeper_sandbox_read_for : keeper:string -> t -> keeper_sandbox_read
val keeper_sandbox_detail :
  keeper_sandbox_read -> (Wire_infra.keeper_sandbox_response * Clock.Mono.t) option

val set_keeper_sandbox :
  keeper:string ->
  ?retain_detail:bool -> Wire_infra.keeper_sandbox_response Observed.t -> t -> t

val request_keeper_sandbox : keeper:string -> now:Clock.Mono.t -> t -> t
val detach_keeper_sandbox_reads : t -> t
val clear_sandbox_observations : t -> t
(** Discard fleet and named reads after the workspace guard reports a mismatch. *)

val keeper_sandbox_needed : force:bool -> keeper:string -> t -> bool
val invalidate_sandboxes : ?keeper:string -> t -> t
(** A new sandbox dataset can replace a confirmed absence or a last value.
    A keeper scope limits named invalidation to that Keeper. A permanent read
    failure keeps its explicit retry requirement. *)

val invalidate_keeper_sandbox : keeper:string -> measured_at:float -> t -> t
(** Invalidate an older named observation without marking the whole
    inventory stale or interrupting a read of another Keeper. *)

val invalidate_sandbox_list : t -> t
(** Like {!invalidate_sandboxes} for the sandbox list only, which carries the
    host disk; each Keeper's sandbox detail is kept. *)
val apply_repositories :
  observed_at:Clock.Mono.t -> Wire_infra.repository_list -> t -> t
val apply_repository_detail :
  repo_id:string ->
  observed_at:Clock.Mono.t ->
  Wire_infra.repository_observation ->
  t ->
  t
val fail_repository_detail :
  repo_id:string ->
  (Wire_infra.repository_observation Observed.t ->
  Wire_infra.repository_observation Observed.t) ->
  t ->
  t
val repository_detail_for :
  repo_id:string -> t -> Wire_infra.repository_observation Observed.t
val request_repo_activity : repo_id:string -> t -> t
(** Point the changes panel at [repo_id]. A slot already for [repo_id] keeps
    what it holds; otherwise the panel has no answer for [repo_id] yet. *)

val reserve_repo_activity : read:Observed.read -> repo_id:string -> t -> t
(** [repo_id]'s read went out. A slot for [repo_id] with no answer, or with a
    read from an earlier epoch, waits on [read]; one that holds an answer, a
    failure or a read of this epoch is returned as it is. An empty panel waits
    on [read]. A slot holding another repository's answer is kept. *)

val apply_repo_activity :
  repo_id:string ->
  observed_at:Clock.Mono.t ->
  Wire_infra.repository_activity ->
  t ->
  t
(** Store the answer when [repo_id] is the selected repository. An answer for
    any other repository is stale and leaves [t] as it was. *)

val fail_repo_activity :
  repo_id:string ->
  (Wire_infra.repository_activity Observed.t ->
  Wire_infra.repository_activity Observed.t) ->
  t ->
  t
(** Apply a failed fetch to the slot when [repo_id] is the selected
    repository; a failure for any other repository is dropped. *)

val apply_log_snapshot : Wire_infra.system_log_entry list -> t -> t
(** The answer to a read of every level. *)

val apply_level_logs :
  level:Wire_infra.log_level -> Wire_infra.system_log_entry list -> t -> t
(** The answer to a read of [level] and up. It is the filter's when the filter is at
    that level, and is left out otherwise. *)

val forget_logs : t -> t
(** Hold no log line, and no filter with lines of its own. *)

val forget_log_cursor : t -> t
(** Drop [last_log_seq], reset log/activity backfill flags, and clear
    [activity_seen_seqs], so the next log stream and activity backfill start
    cleanly on a new server process whose sequence numbers restart from zero. *)
val apply_log_frame : Wire_infra.system_log_frame -> t -> t
(** A reset frame replaces [logs] and [last_log_seq], and the lines of a level filter
    then need a read of their own. Any other frame puts its entries on top of [logs],
    and on top of the filter's lines the ones that it lets through. *)
val push_activity : activity_row -> t -> t
val record_stream_gap : int -> t -> t

val visible_logs : t -> Wire_infra.system_log_entry list
val visible_activity_events : t -> activity_row list

val timeline_of_source :
  activity_source_filter ->
  logs:Wire_infra.system_log_entry list ->
  events:activity_row list ->
  timeline_entry list
(** What a source filter keeps of [logs] and [events], newest first. *)

val visible_timeline : t -> timeline_entry list
val set_source_filter : activity_source_filter -> t -> t
val cycle_source_filter : t -> t
val log_level : t -> Wire_infra.log_level option
(** The level the log is filtered to. *)

val cycle_log_level_filter : t -> t
val log_filter_text : t -> string

val toggle_raw_json : t -> t

val sandbox_row_keeper : sandbox_row -> string
val observed_sandbox_row : keeper:string -> t -> sandbox_row option
(** Current or retained measurement for one name. Roster declarations are
    separate and cannot turn a previous probe into a current one. *)
val sandbox_view : fleet:Fleet_state.t -> t -> sandbox_view
(** One projection supplies the visible rows and selection to both the renderer
    and the actions. An unlisted explicit target has no selected row. *)
val filtered_repositories : t -> Wire_infra.repository list
val selected_sandbox_keeper : fleet:Fleet_state.t -> t -> string option
val select_sandbox_by_keeper : fleet:Fleet_state.t -> string -> t -> t
val selected_repository : t -> Wire_infra.repository option

val selected_repo_activity :
  t ->
  (Wire_infra.repository * Wire_infra.repository_activity Observed.t) option
(** {!selected_repository} with its activity, which is waiting while the slot
    holds another repository's answer. [None] when no repository is
    selected. *)

val repo_changes : t -> Wire_infra.file_change list
(** The selected repository's changes that match the filter, in server order;
    empty while its answer is not in. *)

val selected_change : t -> Wire_infra.file_change option

val change_preview_rows : Wire_infra.file_change -> Masc_tui_ui.Diff.numbered list
(** The rows the preview pane draws: the edit's before and after, the whole
    written body, or the inserted text, numbered where the row records the
    position. A materialized blob has no text to show. *)
val selected_timeline_entry : t -> timeline_entry option

val sandbox_inspector_events : keeper:string -> t -> timeline_entry list
(** Recent retained records with exactly this Keeper as their owner, in
    timeline order. Unattributed and other Keepers' records stay in Logs. *)

val sandbox_inspector_event_count : keeper:string -> t -> int
(** Exact combined log + activity row count rendered in the sandbox inspector
    tail pane for [keeper]. *)

val move_selection :
  fleet:Fleet_state.t ->
  ?pane_index:int ->
  ?viewport_rows:int ->
  max_detail_scroll:int Lazy.t ->
  delta:int ->
  t ->
  t
(** [max_detail_scroll] is where the detail beside the list ends, measured from
    how it is drawn. Only a move that scrolls the detail asks for it. *)

val set_filter : string -> t -> t
val mark_stale_all : t -> t

val apply_activity_events_backfill : Wire_infra.activity_event_item list -> t -> t
val toggle_acting_rail : t -> t
val move_acting_selection : count:int -> delta:int -> t -> t
val apply_runtime_trace :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  Wire_infra.runtime_trace_snapshot ->
  t ->
  t
val reserve_runtime_trace : keeper:string -> read:Observed.read -> t -> t
(** Record an in-flight runtime trace GET for [keeper], dropping a cached value
    belonging to another Keeper first. *)
val sync_runtime_trace_keeper : keeper:string -> t -> t
(** Reset [runtime_trace] to {!Observed.unreported} when the selected Keeper
    changes so a prior Keeper's non-retryable failure or value cannot block or
    mask the newly selected Keeper. *)
val runtime_trace_for :
  keeper:string -> t -> Wire_infra.runtime_trace_snapshot option

val equal_code_right_mode : code_right_mode -> code_right_mode -> bool
val code_right_mode_label : code_right_mode -> Say.t
val cycle_code_git_mode : t -> t

val set_code_right_mode : code_right_mode -> t -> t
(** Show [mode] in the right panel. Entering Review with a loaded status and no
    selected change selects the first one. *)

val set_code_scope : Wire_infra.workspace_scope -> t -> t
val visible_code_tree_nodes : t -> Wire_infra.workspace_tree_node list
val selected_code_tree_node : t -> Wire_infra.workspace_tree_node option
val toggle_code_dir : string -> t -> t
val apply_workspace_children :
  scope:Wire_infra.workspace_scope ->
  dir:string ->
  Wire_infra.workspace_tree_node list ->
  t ->
  t
val apply_workspace_files :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  Wire_infra.workspace_files_catalog ->
  t ->
  t
val begin_workspace_search : query:string -> t -> t
(** Record [query] as the active code search, under the next
    [search_generation], and switch the right panel to [Code_search_results]
    while awaiting its reply. *)
val workspace_search_is_current :
  scope:Wire_infra.workspace_scope -> query:string -> generation:int -> t -> bool
(** Whether this is the latest search and still awaits its reply, even if the
    query is repeated. *)
val apply_workspace_search :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  Wire_infra.workspace_search_result ->
  t ->
  t
val apply_workspace_file :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  Wire_infra.workspace_file_content ->
  t ->
  t
val set_code_active_file : string option -> t -> t
val active_code_file_path : t -> string option
val open_file_for_current : t -> Wire_infra.workspace_file_content option

val code_answer :
  t -> (Wire_infra.workspace_scope * 'answer) Observed.t -> 'answer option
(** What a reading of the Code tab holds, if it is about the tree that the tab
    shows now. *)

val code_file_answer :
  t ->
  (Wire_infra.workspace_scope * string * 'answer) Observed.t ->
  (string * 'answer) option
(** Like {!code_answer}, with its path, for a reading of one file: the one
    {!active_code_file_path} names, or any when it names none. *)

val review_changes : t -> Wire_infra.git_status_change list
(** Changed files of the current scope's git status, in server order. *)

val review_selected_index : t -> int option
(** Position of the active file in [review_changes]. *)

val select_review_change : delta:int -> t -> t
(** Move the review selection [delta] changes (clamped) and make that change
    the active file. With no selection, [delta >= 0] picks the first change and
    a negative [delta] the last. *)

val review_diff_rows : cols:int -> t -> Code_review_layout.row list
(** The selected change's diff as Review rows for a [cols]-wide viewport.
    Empty until that change's diff has arrived. *)

val code_review_active : t -> bool
(** The Code tab shows Review. *)

val step_review_hunk : cols:int -> delta:int -> t -> t
(** Scroll the Review diff to the next ([delta > 0]) or previous hunk header.
    Unchanged when there is none that way. *)

val open_file_peek : keeper:string -> path:string -> t -> t
(** Start a fresh read for this Keeper and path. Every open reads again, so a
    file the Keeper changed since the last open is not shown stale. *)

val file_peek_state :
  keeper:string -> path:string -> t -> Wire_infra.workspace_file_content Observed.t
(** The read for this Keeper and path, or [Unreported] when the slot holds
    another file or none. *)

val file_peek_content :
  keeper:string -> path:string -> t -> Wire_infra.workspace_file_content option
(** The File inspector's content when it is for this Keeper and path. *)

val apply_file_peek :
  observed_at:Clock.Mono.t ->
  keeper:string ->
  path:string ->
  Wire_infra.workspace_file_content ->
  t ->
  t

val reserve_file_peek :
  read:Observed.read -> keeper:string -> path:string -> t -> t
(** The File inspector's read was sent: [Loading] until the reply. A body
    already shown stays shown. *)

val drop_file_peek_content : t -> t
(** Forget the File inspector's body but keep which file it shows. After an
    epoch change the same Keeper and path can name a file in another
    workspace. *)

val fail_file_peek :
  keeper:string ->
  path:string ->
  failure:
    (Wire_infra.workspace_file_content Observed.t ->
    Wire_infra.workspace_file_content Observed.t) ->
  t ->
  t
(** [apply_file_peek] and [fail_file_peek] change the slot only when it holds
    this Keeper and path; a late reply for another file is dropped. *)

val apply_git_status :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  Wire_infra.git_status_snapshot ->
  t ->
  t
val apply_git_branches :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  Wire_infra.git_branch_entry list ->
  t ->
  t
val apply_git_worktrees :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  Wire_infra.git_worktree_entry list ->
  t ->
  t

val lsp_hover_lines : t -> string list
(** The lines of a hover answer, as the results pane draws them. *)

val lsp_symbol_rows : t -> (int * Wire_infra.lsp_symbol) list
(** An outline answer's symbols in reading order, a parent before its
    children, each with its depth from 0. Up and Down select among these. *)

type symbol_lookup_row =
  | Lookup_definition of Wire_infra.symbol_lookup_definition
  | Lookup_other_place of { path : string; line : int }

val lsp_symbol_lookup_rows : t -> symbol_lookup_row list
(** Flattened [definitions] followed by each [(path, line)] in [other_places]
    for a symbol-lookup answer. Up and Down select among these, and Enter jumps
    to the selected [path:line]. *)

val names_on_line : string -> name_pick list
(** Each ASCII identifier on [line] once, at its first whole-word start, with
    the occurrence the server counts for that start. *)

type name_picker_refusal =
  | Picker_not_a_keeper_tree
      (** A language server runs in a Keeper's sandbox: a project or
          repository tree has none. *)
  | Picker_no_open_file
  | Picker_no_name_on_line

val open_name_picker : t -> (t, name_picker_refusal) result
(** Opens the names on the file cursor's line. *)

val close_name_picker : t -> t

type outline_refusal =
  | Outline_not_a_keeper_tree
      (** A language server runs in a Keeper's sandbox: a project or
          repository tree has none. *)
  | Outline_no_open_file

val outline_ask : t -> (Wire_infra.lsp_ask, outline_refusal) result
(** The outline of the open file in a Keeper's tree. *)

val picked_lsp_request :
  question:Wire_infra.lsp_question -> t -> Wire_infra.lsp_request option
(** The question about the selected name, at the line the list opened on. *)

val picked_symbol_lookup_ask : t -> Wire_infra.lsp_ask option
(** A sandbox-local [rg + ctags] lookup for the selected name across the
    Keeper's tree. *)

val ask_lsp : Wire_infra.lsp_ask -> t -> t * Wire_infra.lsp_attempt
(** Opens an empty results pane and returns the attempt to send. *)

val lsp_attempt_is_current : Wire_infra.lsp_attempt -> t -> bool
(** Whether this is the latest attempt, even if the question is repeated. *)

val clear_lsp : t -> t
(** Clears the dedicated results and invalidates any current attempt. *)

val apply_lsp_answer :
  observed_at:Clock.Mono.t -> attempt:Wire_infra.lsp_attempt -> Wire_infra.lsp_answer -> t -> t
(** Fills the results pane for the current attempt only. *)

val selected_lsp_location : t -> (string * Wire_infra.lsp_location) option
(** The Keeper and the selected place, when that place is in the Keeper's
    tree. A selected outline symbol is a place in the outlined file. *)

val apply_git_blame :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  Wire_infra.git_blame_entry list ->
  t ->
  t
val apply_git_log :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  Wire_infra.git_log_commit list ->
  t ->
  t
val git_diff_target_matches :
  scope:Wire_infra.workspace_scope -> path:string -> t -> bool
(** [true] when a diff reply for [scope] and [path] belongs to the file the
    Code tab shows now. A reply for any other file is late and is dropped. *)

val apply_git_diff :
  observed_at:Clock.Mono.t ->
  scope:Wire_infra.workspace_scope ->
  path:string ->
  Wire_infra.git_diff_snapshot ->
  t ->
  t
