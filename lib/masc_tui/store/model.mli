(** Pure immutable root TEA [Model.t] (~20 top-level fields) plus pure
    selectors for viewport breakpoints, focus scope chains, Compact composer
    auto-fold, and the fast-path Approval Strip.

    Zero mutable fields, zero Eio/IO imports, zero UI rendering dependencies. *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol

module String_set : Set.S with type elt = string

type viewport = {
  cols : int;
  rows : int;
}

type breakpoint =
  | Wide
  | Standard
  | Compact
  | Micro

type composer_mode =
  | Auto_folded_pill
  | Collapsed_bar
  | Expanded_multiline

type memory_diff_pin_frame = {
  pin_keeper : string option;
  from_rev : int;
  to_rev : int;
}

type workspace_return_frame = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
  work_tab : Nav.work_tab;
  work_return_entity_id : string option;
      (** Selected Goal ID (on {!Nav.Work_pipeline}) or Task ID (on
          {!Nav.Work_tasks}) captured on jump so [Esc] restores the exact
          entity when returning across sub-tabs. *)
  knowledge_tab : Nav.knowledge_tab;
  runtime_tab : Nav.runtime_tab;
  infra_tab : Nav.infra_tab;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  overlay : Nav.overlay option;
  memory_diff_pin : memory_diff_pin_frame option;
      (** A pinned Memory revision range left by the jump, re-pinned when
          [Esc] returns to this frame. *)
}

type fold_mode =
  | Fold_compact
  | Fold_expanded

val equal_fold_mode : fold_mode -> fold_mode -> bool
val toggle_fold_mode : fold_mode -> fold_mode

type nav_state = {
  workspace : Nav.workspace;
  inspector : Nav.inspector option;
  inspector_return : (int * bool * Nav.overlay option) option;
      (** Return frame [(pane_index, zoomed, overlay)] captured on
          {!Nav_open.open_inspector} (preserved across depth-1 inspector
          replacements) and restored by {!Nav_open.close_inspector}. *)
  workspace_return_stack : workspace_return_frame list;
      (** Explicit cross-workspace jump return frames captured by
          {!Nav_jump.jump_to_workspace} and restored on [Esc] without
          relying on {!inspector} or discarding an open Ask draft. *)
  overlay : Nav.overlay option;
  pane_index : int;
  pre_zoom_pane_index : int option;
  zoomed : bool;
  filter_focused : bool;
  sidebar_open : bool option;
      (** [None] = auto-docked when [cols >= 132] on non-[Micro] non-too-small
          viewports ([cols >= 132 && rows >= 24]), hidden narrower;
          [Some true] = explicitly shown (docked or floating drawer);
          [Some false] = explicitly collapsed. *)
  sidebar_focused : bool;
  sidebar_cursor : int;
  sidebar_scroll : int;
  collapsed_sidebar_sections : Nav.menu_section list;
  sidebar_width_delta : int;
  split_ratio_delta : float;
  inspector_scroll_offset : int;
  inspector_fold : fold_mode;
  detail_payload_fold : fold_mode;
  keeper_detail_scroll_offset : int;
  json_scroll_offset : int;
  help_scroll_offset : int;
  help_filter_query : string;
  queue_scroll_offset : int;
  btw_scroll_offset : int;
  palette_scroll_offset : int;
  modal_edit_cursor : int;
  return_overlay : Nav.overlay option;
}

val has_preserved_ask_return : nav_state -> bool
(** [true] when either {!nav_state.inspector_return} or
    {!nav_state.workspace_return_stack} preserves a suspended {!Nav.Ask_answer}
    overlay whose {!t.ask_modal} draft must stay alive. *)

type pulse_pane =
  | Pulse_attention
  | Pulse_companies
  | Pulse_goals
  | Pulse_world

type freshness_state = {
  observer : Health.source_freshness;
  fleet : Health.source_freshness;
  view_stream : Health.source_freshness option;
  last_observer_cursor : int option;
  last_wall_unix : float;
  last_mono : Clock.Mono.t;
  server_offline : bool;
}

type view_ssot_mode =
  | Live_sse of {
      stream_name : string;
      freshness : Health.source_freshness;
      live_count : int;
      planned_count : int;
    }
  | Synced_snapshot of {
      observer : Health.source_freshness;
      observed_at : Clock.Mono.t option;
    }
  | Snapshot_only of { observed_at : Clock.Mono.t option }

type mismatch_state =
  | Mismatch_none
  | Mismatch_recovering
  | Mismatch_halted

type server_identity = {
  health : Wire_common.server_health option;
  workspace : Wire_common.workspace_identity option;
  observer_instance_id : string option;
  observer_version : string option;
  observer_commit : string option;
  mismatch_state : mismatch_state;
  last_mismatch_epoch : Epoch.t option;
  autostart_attempted : bool;
}

type discord_source = {
  target : Wire_discord_reply.target;
  speaker : string;
  excerpt : string;
}

type palette_mode =
  | Palette_commands
  | Palette_keepers
  | Palette_discord_replies of {
      epoch : Epoch.t;
      workspace : Wire_common.expected_workspace;
      sources : discord_source list;
    }

type palette_state = {
  mode : palette_mode;
  query : string;
  selected : int;
}

type modal_form_field = {
  key : string;
  label : Say.t;
  value : string;
  required : bool;
  secret : bool;
}

type inline_modal_state = {
  kind : Nav.inline_action_kind;
  fields : modal_form_field list;
  active_field : int;
  submitting : bool;
  submission_id : int;
  board_attachments : Drafts.board_attachments;
  skill_target_at_open : Yojson.Safe.t option;
  (** Skill edit and delete bind to this source and revision when opened.
      [None] cannot acquire a target from a later catalog or read reply. *)
  skill_preview_id : int option;
  (** Cleared on a draft edit or submission. Only this preview may settle. *)
  note_prefill_id : int option;
  (** [Some id] allows that note read to seed this open draft. [None] means
      there is no eligible prefill, including after an operator edit. *)
  error : string option;
}

module Ask_draft_key : sig
  type t = string * string
  val compare : t -> t -> int
end

module Ask_draft_map : Map.S with type key = Ask_draft_key.t

type ask_answer_mode =
  | Ask_mode_unanswered
  | Ask_mode_choices
  | Ask_mode_free_text
  | Ask_mode_skipped

type ask_question_draft = {
  choice_ids : string list;
  free_text : string;
  free_text_cursor : int;
  mode : ask_answer_mode;
}

type ask_modal_row =
  | Ask_row_choice of int * Wire_approvals.ask_choice
  | Ask_row_free_text
  | Ask_row_skip

type ask_live_status =
  | Ask_live_open
  | Ask_live_in_flight
  | Ask_live_closed

type ask_modal = {
  ask : Wire_approvals.ask_row;
  lane_addon_declaration_id : string option;
  question_idx : int;
  cursor : int;
  prompt_scroll : int;
  per_question : ask_question_draft Ask_draft_map.t;
  editing_free_text : bool;
  submitting : bool;
  error : Say.t option;
}

type toast_level =
  | Toast_info
  | Toast_success
  | Toast_warning
  | Toast_error

type toast_tag =
  | Toast_generic
  | Toast_quit_arm
  | Toast_keeper_stop_arm

(** What a second [U] would cut: one account of an OAuth provider of a Keeper, or a binding
    row of a connector. [keeper_name] is the Keeper the row names, as the
    unbind request sends it: a row bound to another Keeper since the first
    press is another target, and [U] asks again. *)
type unbind_target =
  | Unbind_oauth_provider of { keeper : string; provider : string; account : string }
  | Unbind_connector_target of {
      connector : string;
      target : Wire_runtime.binding_target;
      keeper_name : string;
    }

type toast = {
  message : Say.t;
  level : toast_level;
  tag : toast_tag;
  expires_at : Clock.Mono.t;
}

(** 0-based terminal cell coordinate for mouse text selection. *)
type cell_pos = { x : int; y : int }

type mouse_selection_state =
  | No_selection
  | Dragging of { anchor : cell_pos; cursor : cell_pos }
  | Settled of { anchor : cell_pos; cursor : cell_pos; copied : bool }
(** App-internal drag-select state. [Dragging] tracks the live drag;
    [Settled] keeps the highlight after release until the next key,
    wheel, resize, or new press clears it. The settled text copy is
    performed by the app shell once (see [copied]). *)

type inspector_fetched_image = {
  url : string;
  png_bytes : string;
  dims : (int * int) option;
  decoded_rgba : (Masc_tui_term.Png_decode.rgba_image, string) result;
      (** Cached decoded RGBA pixels for half-block rendering (computed once
          when image bytes arrive, never re-decoded during render). *)
}

type image_inspector_state = {
  images : Wire_fleet.retained_image list;
  index : int;
  zoom : float;
  pan_x : float;
  pan_y : float;
  fetched : inspector_fetched_image Observed.t;
}

type server_starting = {
  step : Server_boot.step option;
  retry_at : Clock.Mono.t option;
      (** [None] while the health or identity check is in flight. *)
}

type t = {
  epoch : Epoch.t;
  viewport : viewport;
  breakpoint : breakpoint;
  lang : Say.lang;
  theme_preset : Theme.preset;
  cli_lang_override : bool;
  cli_theme_override : bool;
  tz_offset_sec : int;
  tui_version : string;
  tui_commit : string option;
  nav : nav_state;
  freshness : freshness_state;
  server_identity : server_identity;
  auth_session : Rbac.auth_session;
  last_auth_recheck_mono : Clock.Mono.t option;
  server_starting : server_starting option;
      (** Startup reported by the current server, kept until the identity
          check settles or the connection scope changes. *)
  attention : Attention.t;
  incidents : Incidents.t;
  unknown_observation_topics : String_set.t;
      (** Notice names this build lacks that this process has already put
          in [incidents] once. The ledger may have dropped the entry since;
          the name is not put there again. Every notice with one still reads
          the screen again. *)
  drafts : Drafts.t;
  fleet : Fleet_state.t;
  keeper_context : Keeper_context_store.t;
  work : Work_store.t;
  knowledge : Knowledge_state.t;
  studio : Tui_studio.state;
  runtime : Runtime_store.t;
  infra : Infra_store.t;
  config : Config_store.t;
  account : Account_store.t;
  personal_keepers : Personal_keepers_store.t;
  personal_memory : Personal_memory_store.t;
  palette : palette_state;
  inline_modal : inline_modal_state option;
  image_inspector : image_inspector_state option;
  discord_replies : Discord_reply_store.t;
  ask_modal : ask_modal option;
  toast : toast option;
  quit_armed_at : Clock.Mono.t option;
  keeper_stop_armed : (string * Clock.Mono.t) option;
  unbind_armed : (unbind_target * Clock.Mono.t) option;
  typing_guard : Typing_guard.t;
  keeper_resume_op_ids : (string * string * int) list;
  keeper_lifecycle_seq : int;
  modal_submission_seq : int;
  mouse_selection : mouse_selection_state;
  terminal_focused : bool;
}

val current_inspected_image :
  image_inspector_state -> Wire_fleet.retained_image option
val open_image_inspector :
  read:Observed.read ->
  images:Wire_fleet.retained_image list ->
  ?index:int ->
  t ->
  t
val close_image_inspector : t -> t
val inspector_zoom_by :
  factor:float -> image_inspector_state -> image_inspector_state
val inspector_reset_view : image_inspector_state -> image_inspector_state
val inspector_pan_by :
  dx:float -> dy:float -> image_inspector_state -> image_inspector_state
val inspector_select_delta :
  read:Observed.read ->
  delta:int ->
  image_inspector_state ->
  image_inspector_state
val inspector_viewport_window :
  img_px:int * int ->
  zoom:float ->
  pan_x:float ->
  pan_y:float ->
  cols:int ->
  rows:int ->
  Masc_tui_term.Graphics.viewport_window

val inspector_modal_rect : outer:Rect.t -> Rect.t
val inspector_canvas_rect_of_modal : Rect.t -> Rect.t
val image_inspector_viewport_rect : model:t -> Rect.t option

val equal_cell_pos : cell_pos -> cell_pos -> bool
val equal_mouse_selection_state : mouse_selection_state -> mouse_selection_state -> bool
val clear_mouse_selection : t -> t
val begin_mouse_selection : x:int -> y:int -> t -> t
val extend_mouse_selection : x:int -> y:int -> t -> t
val settle_mouse_selection : t -> t
val mark_mouse_selection_copied : t -> t
val mouse_selection_rect : t -> Rect.t option
val mouse_selection_is_pending_copy : t -> bool

val quit_arm_window_s : float
(** Seconds during which a second [Ctrl+Q] confirms and exits the TUI. *)

val quit_arm_toast_message : Say.t
(** Single-SSOT warning toast shown while [Ctrl+Q] quit-confirmation is armed. *)

val disarm_quit : t -> t
(** Clear [quit_armed_at] and any {!Toast_quit_arm} warning toast without
    disturbing unrelated toasts. *)

val keeper_stop_arm_window_s : float
(** Seconds during which a second [D] confirms and shuts down the armed Keeper. *)

val keeper_stop_arm_toast_message : name:string -> Say.t
(** Single-SSOT warning toast shown while [D] stop-confirmation is armed. *)

val disarm_keeper_stop : t -> t
(** Clear [keeper_stop_armed] and any {!Toast_keeper_stop_arm} warning toast
    without disturbing unrelated toasts. *)

val unbind_arm_window_s : float
(** Seconds during which a second [U] on the same target sends the request. The
    same window as {!keeper_stop_arm_window_s}. *)

val unbind_is_armed : now:Clock.Mono.t -> unbind_target -> t -> bool
(** Whether [unbind_armed] holds this target and its window is still open. *)

val next_keeper_lifecycle_seq : t -> int * t
(** Mint a strictly monotonic sequence number for a Keeper lifecycle POST or
    resume operation id. Never reset across epochs. *)

val next_modal_submission_id : t -> int * t
(** Mint a strictly monotonic identifier for a request owned by an inline
    modal. Never reset across epochs. *)

val modal_mark_submitting_with_id : inline_modal_state -> t -> int * t
(** Mint a fresh submission id via {!next_modal_submission_id} and mark the
    modal submitting with that exact [submission_id] and cleared error. *)

val resume_op_id_for : keeper:string -> t -> string option
(** Return the currently pinned resume [operator_operation_id] for [keeper],
    if any. *)

val get_or_create_resume_op_id : keeper:string -> t -> string * t
(** Return the pending [operator_operation_id] for [keeper] if one exists
    (for idempotent retry), or mint and record a fresh unique ID tagged with
    its monotonic [minted_seq]. *)

val clear_resume_op_id :
  keeper:string -> operator_operation_id:string -> t -> t
(** Remove [keeper]'s pending [operator_operation_id] when it matches the
    committed/completed [operator_operation_id]. *)

val clear_resume_op_ids_for_keeper :
  keeper:string -> before_seq:int -> t -> t
(** Remove pending [operator_operation_id] entries for [keeper] whose
    [minted_seq < before_seq], so an out-of-order delayed [ok = true] reply
    from an earlier lifecycle POST can never erase a later resume's id. *)

val equal_breakpoint : breakpoint -> breakpoint -> bool
val equal_composer_mode : composer_mode -> composer_mode -> bool
val equal_palette_mode : palette_mode -> palette_mode -> bool
val equal_mismatch_state : mismatch_state -> mismatch_state -> bool
val equal_pulse_pane : pulse_pane -> pulse_pane -> bool

val pulse_panes : t -> pulse_pane list
(** Ordered interactive panes rendered on [1 Pulse] (omitting [Pulse_attention]
    when the human action queue is empty). *)

val active_pulse_pane : t -> pulse_pane
(** Currently focused {!pulse_pane} derived from [m.nav.pane_index] and
    {!pulse_panes}. *)

val inner_body_width : t -> int
(** Exact inset body width matching [Layout.inset_body] / [Chrome.compute_layout],
    accounting for the docked Left Navigation Sidebar when visible. *)

val inner_body_height : t -> int
(** Exact inset body height matching [Chrome.compute_layout]. *)

val keeper_dive_focused : t -> bool
(** The selected Keeper detail occupies the body without the navigation menu. *)

val sidebar_width : int
val sidebar_gap : int
val sidebar_docked_min_cols : int
val sidebar_width_delta_min : int
val sidebar_width_delta_max : int
val split_ratio_delta_min : float
val split_ratio_delta_max : float
val clamp_sidebar_width_delta : int -> int
val clamp_split_ratio_delta : float -> float
val effective_sidebar_width : t -> int
val effective_split_ratio :
  base:float -> ?min_ratio:float -> ?max_ratio:float -> t -> float
val effective_split_ratio_for_width :
  total_w:int ->
  base:float ->
  ?min_pane_w:int ->
  ?min_ratio:float ->
  ?max_ratio:float ->
  t ->
  float
val activity_logs_three_pane_ratios : total_w:int -> t -> float * float
val keeper_split_left_width : total_w:int -> gap:int -> t -> int
val tool_inspector_top_height : body_h:int -> int
val adjust_sidebar_width : delta:int -> t -> t
val adjust_split_ratio : delta:float -> t -> t
val reset_pane_sizes : t -> t
val is_sidebar_section_collapsed : Nav.menu_section -> t -> bool
val toggle_sidebar_section : Nav.menu_section -> t -> t
val toggle_active_sidebar_section : t -> t
val sidebar_docked : t -> bool
val sidebar_drawer_open : t -> bool
val sidebar_visible : t -> bool
val sidebar_has_focus : t -> bool
(** [true] iff the Left Navigation Sidebar is currently visible and owns
    keyboard focus (no overlay, filter bar, or composer active). Single source
    of truth so resizing to a narrower viewport can never trap focus in a
    hidden sidebar. *)

type sidebar_row =
  | Sidebar_section of Nav.menu_section
  | Sidebar_item of {
      index : int;
      item : Nav.menu_item;
    }

val sidebar_visual_rows : sidebar_row list
val sidebar_visual_rows_for : collapsed:Nav.menu_section list -> sidebar_row list
val sidebar_cursor_visual_row : cursor:int -> int
val sidebar_cursor_visual_row_for : rows:sidebar_row list -> cursor:int -> int
val sidebar_viewport_start : inner_h:int -> scroll:int -> cursor:int -> int
val sidebar_viewport_start_for :
  rows:sidebar_row list -> inner_h:int -> scroll:int -> cursor:int -> int
val sidebar_has_below_overflow : inner_h:int -> start:int -> bool
val sidebar_has_below_overflow_for :
  rows:sidebar_row list -> inner_h:int -> start:int -> bool
val sidebar_visible_data_rows_for :
  rows:sidebar_row list -> inner_h:int -> start:int -> int
val sidebar_hidden_below_sections : inner_h:int -> start:int -> Nav.menu_section list
val sidebar_hidden_below_sections_for :
  rows:sidebar_row list -> inner_h:int -> start:int -> Nav.menu_section list
val active_menu_target : t -> Nav.menu_target
val sync_sidebar_cursor : t -> t
val body_top_y : t -> int
val sidebar_rect : t -> Rect.t option
val body_rect : t -> Rect.t
val connector_column_rects :
  bp:Masc_tui_ui.Layout.breakpoint ->
  show_bindings:bool ->
  t ->
  Rect.t ->
  Rect.t * Rect.t
(** The connector list and binding list rectangles of the Connectors screen's
    left column. Too short for both, the one [show_bindings] names gets the
    whole column and the other is empty. *)

val pane_rects : t -> Rect.t list
(** Exact screen rectangles of interactive panes in focus index order
    ([0 .. focusable_pane_count m - 1]) for SSOT mouse hit-testing across 2/3/4
    pane and compact vertical stacked layouts. *)
val composer_rect : t -> Rect.t option
(** Exact bottom composer rectangle matching [Chrome.compute_layout], or
    [None] when the composer is auto-folded or gated by Micro/too-small. *)

val work_pipeline_has_linked_card : t -> bool
(** [true] iff [2 Work > Pipeline] renders the bottom-left Linked Tasks &
    Verifications card ([inner_body_width >= 96 && inner_body_height >= 15],
    matching [left_rect.h = inner_body_height - 1 >= 14]). *)
val work_pipeline_verifs_visible : t -> bool
(** [true] iff [2 Work > Pipeline] pane 1 has both the Linked Card rendered and
    sufficient vertical space to display at least one verification row. *)

val can_zoom_current_view : t -> bool
(** [true] iff [z] ([Toggle_zoom]) renders a zoomed detail view on the active
    screen (Keeper detail, [Keepers] with a selected keeper, [Knowledge], or a
    master-detail tab in [Work], [Runtime], or [Infra]). *)

val is_zoomed_active : t -> bool
(** Single SSOT for whether the active view is currently rendered zoomed
    ([m.nav.zoomed && can_zoom_current_view m]). *)

val detail_visible : t -> bool
(** Single responsive SSOT for whether the active screen currently renders a
    detail/inspector surface (either split-visible at the current viewport
    width or expanded via [zoomed = true]). *)

val focusable_pane_count : t -> int
(** Single source of truth for the exact number of interactive focusable panes
    currently rendered for [m]'s active view, sub-tab, breakpoint, zoom, and
    data state. Returns [1] when pane cycling is a no-op (never ghost panes). *)

val layout_breakpoint : t -> Masc_tui_ui.Layout.breakpoint
(** {!breakpoint} as the UI layout reads it. *)

val card_pad_x : t -> width:int -> int
(** The horizontal padding a card [width] cells wide gets. Views pad with it,
    and key handling that bounds a scroll inside a card pads with it too. *)

val keeper_preview_has_inner_split : t -> bool
val has_active_memory_reading : t -> bool

val is_work_goal_zoomed : t -> bool
val is_work_task_zoomed : t -> bool

val task_dive_has_two_main_panes : t -> string -> bool
(** [true] iff zoomed Task detail for [task_id] renders both a non-empty
    Description section and a linked Verification section as separate focusable
    panes. *)

val dive_work_json_pane_index : t -> int option
(** Active pane index of the opt-in Raw JSON card inside [Verification_inspector] or
    zoomed Work Goal/Task detail, or [None] when [show_raw_json] is off. Returns
    [Some 0] when the viewport is too narrow ([< 88] cols) and JSON replaces the
    main card. *)

val classify_viewport : viewport -> breakpoint
val is_too_small_viewport : viewport -> bool

val initial :
  ?cols:int ->
  ?rows:int ->
  ?lang:Say.lang ->
  ?theme_preset:Theme.preset ->
  ?cli_lang_override:bool ->
  ?cli_theme_override:bool ->
  ?tz_offset_sec:int ->
  ?wall_unix:float ->
  ?tui_version:string ->
  ?tui_commit:string option ->
  ?auth_session:Rbac.auth_session ->
  unit ->
  t

val active_inspector : t -> Nav.inspector option
val tools_surface_keeper : t -> string option
val step_tools_surface_keeper : delta:int -> t -> t
val inspected_tool_backend : t -> string option
val active_machine_view : t -> Runtime_store.machine_view option

val drawer_queue :
  keeper:string -> t -> Fleet_state.chat_queue * Drafts.pending_message list
(** Server waiting rows and local transmissions not represented by those rows. *)

val target_keeper : t -> string option
(** The keeper the composer and the Ctrl+T drawer address: the composer's
    active keeper, else the selected roster keeper. *)

val is_keeper_lifecycle_surface : t -> bool
(** [true] iff no overlay, Micro/too-small viewport gate, text-capture input,
    or sidebar focus is active and the operator is on [4 Keepers] (where bare
    [W]/[D] lifecycle hotkeys apply). *)

val wardrobe_target : keeper:string -> t -> Wire_wardrobe.target option

val selected_keeper_name : t -> string option
(** Selected keeper name on [4 Keepers]: prefers the loaded roster summary and
    falls back to [fleet.selected_keeper] during cold-start jumps before the
    roster snapshot lands. *)

val memory_prompt_captures : keeper:string -> t -> Wire_prompt_capture.prompt_capture_index Observed.t

val is_memory_explorer_surface : t -> bool
(** [true] iff no overlay is open and the active body surface is Memory
    Explorer ([Knowledge > Memory] or [Keepers] split/zoomed [Keeper_memory]),
    where bare [d] switches to Diff view. *)

val is_memory_diff_pin_surface : t -> bool
(** [true] iff {!is_memory_explorer_surface} holds and the active Memory
    subview is the diff-flow view ([Mem_diff_flow] / [Kmem_diff_flow]), where
    uppercase [D] pins the diff range instead of arming keeper stop. *)

val is_artifact_dive_search_active : t -> bool
(** [true] iff no overlay/composer/filter/sidebar holds focus,
    [Knowledge > Artifacts] has detail focus (pane 1 or zoomed), and
    [knowledge.artifact_search_query] is non-empty after trimming. In this
    state bare [n]/[N] step search matches instead of firing Approval Strip
    [Fast_deny_top] (which remains reachable via [Alt+N]). *)

val target_keeper_for_lifecycle : t -> string option
(** Single-SSOT target keeper for lifecycle actions ([W]/[D], slash commands,
    and [Ctrl+K] palette): on [4 Keepers], yields [None] when a collapsed
    company header is focused on unzoomed [pane 0], else the selected keeper
    (including split [pane 1] and zoomed preview), else {!target_keeper}. *)
val is_personal_keepers_mode : t -> bool
(** [true] iff [fleet.fleet_mode = Nav.Fleet_personal], selecting the caller's
    own Personal Keepers surface ([/api/v1/auth/keepers*]) instead of the
    Operator Fleet surface on [4 Keepers]. *)

val is_in_keeper_chat : t -> bool
val uses_keeper_split : width:int -> t -> bool
val is_keeper_config_active : t -> bool
(** [true] when [overlay = None], no dive is active, and [4 Keepers] Split
    [pane 1] or zoomed view has [fleet.keeper_dive_tab = Keeper_config]. *)

val fast_approval_entry_access : Attention.entry -> Rbac.route_access
(** Authority for the entry in the approval strip and its contextual actions. *)

val fast_approval_strip_item : t -> Attention.entry option
val composer_mode : t -> composer_mode
(** Compact auto-fold selector: on {!Compact} / {!Micro}, folds to
    {!Auto_folded_pill} strictly when composer is unfocused, draft is empty,
    voice is off, there is no active transmission for the target keeper, and
    the operator is not inside [Keepers > Chat]. *)

val active_focus_scope : t -> Nav.focus_scope
val focus_scope_chain : t -> Keymap.scope list
val body_has_focus : t -> bool
(** [true] iff the main workspace/dive body owns keyboard focus (composer is
    unfocused, filter bar is unfocused, and no overlay is open). Body card
    renderers MUST gate [focused] through this SSOT helper so two surfaces never
    appear simultaneously focused. *)
val pane_focused : t -> int -> bool
(** [body_has_focus m && m.nav.pane_index = idx]. *)
val personal_memory_in_front : t -> Personal_memory_store.view option
(** The open personal-Memory view, when the Keepers workspace is on the Memory
    tab of the view's Keeper. Away from it the view is dropped. *)
val personal_memory_focused : t -> Personal_memory_store.view option
(** {!personal_memory_in_front} when keys reach that tab: no overlay, inspector,
    filter, sidebar or composer focus, the detail pane focused or zoomed, and
    the terminal window focused. *)
val personal_memory_confirming : t -> bool
(** A retraction's confirmation is open and keys and pastes go to its reason.
    The terminal window's focus is not part of this: it moves neither. After a
    step no confirmation is open unless this holds. *)
val models_in_front : t -> bool
(** The body shows the Models tab, whatever is open over it. *)

val models_takes_keys : t -> bool
(** Keys go to the Models screen: nothing is open over it, the session may
    read and change the settings, and neither the filter, the sidebar nor the
    composer has the focus. *)

val models_types_text : t -> bool
(** A letter is text on the Models screen now, not a key. *)

val detail_pane_focused : detail_index:int -> t -> bool
(** [body_has_focus m] when zoomed into the active detail surface, otherwise
    {!pane_focused} [m detail_index]. *)
val asks_to_restore_preset : t -> bool
(** Keys go to the detail of a preset, and it asks whether to restore it. After a
    step nothing is asked unless this holds, so the question is on the screen
    whenever the next [a] would restore. *)
val active_focus_label : t -> Say.t
(** Concise human-readable indicator of the currently focused surface/pane for
    the footer focus pill (e.g. ["1/2 Fleet"], ["COMPOSER"], ["FILTER"]). *)
val is_board_detail_active : t -> bool
(** [true] when no overlay or dive is open and [3 Knowledge > Board] has
    detail focus ([pane_index >= 1] or zoomed). *)

val is_wiki_detail_active : t -> bool
(** The Wiki page card has focus or is zoomed, with no overlay or inspector. *)
val is_artifact_doc_search_active : t -> bool
(** [true] when no overlay or dive is open and [3 Knowledge > Artifacts] has
    detail focus ([pane_index >= 1] or zoomed), routing [/], [n], and [N] to
    in-document artifact search. *)
val is_text_capture_active : t -> bool
(** [true] when a free-text input surface (composer, filter bar, palette,
    settings field editor, retraction reason, a field of the Models screen, or
    inline modal) owns printable characters. *)

val is_typing_text : t -> bool
(** {!is_text_capture_active}, less a form that was submitted and waits for its
    reply, an [Inline_action] overlay with no modal behind it, and a login on the
    Models screen that nothing is being written for. Where
    {!Typing_guard} starts: closing a field that takes typed keys is what turns
    the next letters into hotkeys. *)

val inline_modal_for : Nav.inline_action_kind -> inline_modal_state
val is_viewing_wiki_slug : slug:string -> t -> bool
(** [true] when no overlay is open and the user is currently viewing [slug]
    in the Knowledge Wiki tab. *)
val open_wiki_edit_modal_for_detail :
  Wire_wiki.wiki_page_detail -> t -> t
(** Open the inline Wiki edit modal seeded with [detail], recording [detail]
    as [knowledge.wiki_edit_base] and clearing any pending wiki edit slug. *)
val modal_field_value : key:string -> inline_modal_state -> string
val connector_form_allows_server : inline_modal_state -> bool
val connector_form_names_scope : inline_modal_state -> Wire_runtime.connector_name_scope option
val modal_active_field_value : inline_modal_state -> string
val modal_field_multiline : modal_form_field -> bool
(** The inline form's body fields accept literal line breaks. *)
val modal_field_help : key:string -> Say.t option
(** Concise contextual help / allowed enum values for the focused inline modal
    field, rendered below the input row so short labels never clip options. *)
val modal_field_raw_value : key:string -> inline_modal_state -> string
(** Untrimmed field value for body editors (skills, prompt overrides). *)
val modal_update_active_field :
  (string -> string) -> inline_modal_state -> inline_modal_state
val modal_cycle_field : delta:int -> inline_modal_state -> inline_modal_state

val tool_approval_markdown : lang:Say.lang -> Wire_approvals.held_tool_approval -> string
(** The full approval request, including the reason when one was supplied. *)

(** {1 Dedicated Ask Answer Modal State & Pure Transitions} *)

val equal_ask_answer_mode : ask_answer_mode -> ask_answer_mode -> bool
val equal_ask_live_status : ask_live_status -> ask_live_status -> bool
val ask_choice_letters : string
(** Canonical ordered quick-pick choice letters inside the Ask Answer Modal
    (["abcdefhlmnopqrstuvwxyz"], skipping [g]/[i]/[j]/[k] reserved for
    home/free-text/down/up). *)
val ask_choice_hotkey_char : int -> char option
val ask_choice_index_of_char : char -> int option

val empty_ask_question_draft : ask_question_draft
val ask_modal_for :
  ?preselect_choice_1based:int -> Wire_approvals.ask_row -> ask_modal
val ask_modal_for_lane_addon : Wire_runtime.lane_addon_ask_row -> ask_modal
val ask_modal_current_question : ask_modal -> Wire_approvals.ask_question option
val ask_modal_rows : Wire_approvals.ask_question -> ask_modal_row list
val ask_modal_current_row : ask_modal -> ask_modal_row option
val ask_question_draft_for :
  ask_modal -> Wire_approvals.ask_question -> ask_question_draft
val ask_question_response :
  ask_modal -> Wire_approvals.ask_question -> Wire_approvals.ask_response option
val ask_modal_all_answered : ask_modal -> bool
val ask_modal_build_answers :
  ask_modal -> ((string * Wire_approvals.ask_response) list, int) result
val ask_live_status : t -> string -> ask_live_status
(** Derive whether [ask_id] is still open, in-flight, or already
    answered/withdrawn in live [m.attention]. *)

val ask_modal_move_cursor : delta:int -> ask_modal -> ask_modal
val ask_modal_set_cursor : int -> ask_modal -> ask_modal
val ask_modal_scroll_prompt : ?max_scroll:int -> delta:int -> ask_modal -> ask_modal
val ask_modal_prompt_markdown :
  compact:bool -> Wire_approvals.ask_row -> Wire_approvals.ask_question -> string
val ask_modal_select_question : int -> ask_modal -> ask_modal
val ask_modal_step_question : delta:int -> ask_modal -> ask_modal
val ask_modal_set_editing_free_text : bool -> ask_modal -> ask_modal
val ask_modal_enter_free_text : ask_modal -> ask_modal
val ask_modal_toggle_or_select_choice : int -> ask_modal -> ask_modal
val ask_modal_toggle_skip : ask_modal -> ask_modal
val ask_modal_set_skipped : ask_modal -> ask_modal
val ask_modal_insert_free_text : string -> ask_modal -> ask_modal
val ask_modal_backspace_free_text : ask_modal -> ask_modal
val ask_modal_delete_free_text : ask_modal -> ask_modal
val ask_modal_move_free_text_cursor :
  [ `Left | `Right | `Home | `End ] -> ask_modal -> ask_modal
val ask_modal_kill_free_text_start : ask_modal -> ask_modal
val ask_modal_confirm_free_text : ask_modal -> ask_modal * bool

val with_toast :
  now:Clock.Mono.t ->
  ?duration_s:float ->
  ?tag:toast_tag ->
  level:toast_level ->
  Say.t ->
  t ->
  t

val with_incident :
  source:Health.incident_source ->
  summary:Say.t ->
  detail:string ->
  status:Health.incident_status ->
  t ->
  t
(** Append a Channel 3 historical incident to [m.incidents] using
    [m.freshness.last_wall_unix] without mutating Channel 2 live health. *)

val expire_toast : now:Clock.Mono.t -> t -> t

val rebuild_attention : t -> t
(** Recompute Channel 1 {!Attention.t} from authoritative work/knowledge
    slices without touching Channel 2 live health or Channel 3 incidents. *)

val mark_all_domains_stale : t -> t

val selected_sandbox_keeper : t -> string option

type pulse_hero_metrics = {
  running_keepers : int;
  total_keepers : int;
  company_count : int;
  turns_24h : int Observed.t;
  tool_calls_24h : int Observed.t;
  tool_error_rate_pct : float Observed.t;
  p95_latency_ms : float Observed.t;
  cache_hit_pct : float Observed.t;
  spend_24h_usd : float Observed.t;
  microvm_count : int;
  ssh_count : int;
  docker_count : int;
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  active_goals_count : int;
  verifications_passed : int;
  verifications_rejected : int;
  verifications_awaiting : int;
  candle_circulating_milli : string option;
}

val effective_scorecard : t -> Wire_fleet.daily_scorecard
(** Merge [fleet.shell.scorecard_24h] with authoritative live readings from
    [work.planning]/[backlog_counts], [work.verifications], [fleet.keepers]
    24h turn pulses, [runtime.models_metrics]/[runtime_metrics]/[keeper_costs],
    and [knowledge.board] so Pulse never falls back to [—] when live data exists. *)

val pulse_hero_metrics_with :
  ?company_count:int ->
  ?scorecard:Wire_fleet.daily_scorecard ->
  t ->
  pulse_hero_metrics
(** Like {!pulse_hero_metrics}, reusing precomputed [company_count] and/or
    [scorecard] within the same frame to avoid redundant scans. *)

val pulse_hero_metrics : t -> pulse_hero_metrics
(** Single authoritative selector for the Pulse 4-KPI Hero Band & 24h Daily
    Scorecard. *)

val sync_effective_scorecard : now:Clock.Mono.t -> t -> t
(** Project {!effective_scorecard} back onto [fleet.shell.scorecard_24h] when
    shell is loaded so Pulse views read consistent metrics. *)

val active_view_ssot_mode : t -> view_ssot_mode
(** Honest per-view SSOT telemetry provenance derived purely from [(m.nav,
    m.freshness)] and the active surface's primary {!Observed.t} timestamp. *)

val tui_build_label : t -> string
(** Concise TUI executable build label derived from [m.tui_version] and the
    first 8 chars of [m.tui_commit] (e.g. ["v0.81.0 (2a58dc57)"], ["v0.81.0"]
    when commit is absent/blank, or [""] when both are absent). Safe on short
    commit strings. *)

val server_build_label : t -> string option
(** Concise connected server build label derived from
    [m.server_identity.observer_version] and [observer_commit] (falling back to
    [server_identity.health] before the observer handshake completes), e.g.
    [Some "v0.81.0 (4a271ac5)"], or [None] when neither version nor commit has
    been observed. *)

val build_commit_mismatch : t -> bool
(** [true] iff both the TUI's embedded commit and the server's reported commit
    are non-empty and disagree. *)

val focused_artifact : t -> Wire_artifacts.artifact_entry option
(** Authoritative artifact for [Nav.Media_viewer] rendering, scrolling, and
    actions: returns [Knowledge_documents_store.selected_artifact m.knowledge]. *)

type keeper_banner_row = {
  tone : Theme.status_token;
  glyph : Glyph.t;
  text : string;
}

val keeper_failing_since : name:string -> t -> float option
(** When the keeper started failing (unix seconds), from the roster
    diagnostics' [failing_since]. [None] when the field is absent and while the
    keeper is paused or its health is not failing, degraded or recovering. *)

val keeper_turn_failure_streak :
  name:string -> t -> Wire_fleet.turn_failure_streak option
(** The run of failed turns behind a failing keeper, from the roster
    diagnostics' [turn_failure_streak], under the rule of
    {!keeper_failing_since}. Its start is [None] for a streak restored when
    the keeper was registered again, after a server or keeper restart. *)

val keeper_diagnostic_banner : name:string -> t -> keeper_banner_row list
(** Pure SSOT diagnostic banner lines for a keeper (active blockers, failures on
    unhealthy keepers with how long they have been failing, runnable path rest,
    waiting inventory, actionable disposition). Benign server values (["pass"],
    ["direct_message"]) are suppressed so healthy keepers render zero banner
    rows. *)

val keeper_hero_height :
  embedded:bool -> tab:Nav.keeper_tab -> has_keeper:bool -> inner_h:int -> int
(** Exact number of top rows [Keeper_dive.render_tabs_body] deducts for the
    keeper hero/preview header ([1] for the compact preview bar in embedded
    split view when [inner_h >= 10]; [5] for the multi-row hero + telemetry
    strip when zoomed on non-Chat/non-Memory tabs with [inner_h >= 22]; [0]
    otherwise). Shared by {!Keeper_dive}, {!Chat_transcript}, and
    {!Memory_diagram} so scroll limits and image placement stay in sync. *)

val keeper_diagnostic_banner_height : name:string -> avail_h:int -> t -> int
(** Exact number of rows [Keeper_dive.render_tabs_body] deducts for
    {!keeper_diagnostic_banner}, shared by {!Chat_transcript} and
    {!Memory_diagram} so chat scroll and Kitty image placement stay in sync. *)

val resolve_target_keeper : t -> string option

val expected_workspace_of : t -> Wire_common.expected_workspace option
(** The workspace [/health] reported, as a write's [expected_workspace]
    precondition; [None] until a full health read named it. *)

val sync_runtime_companies_if_needed : t -> Runtime_store.t
(** The runtime store with Keeper companies synced from the observed Keepers;
    the store as it is when none is observed. *)
