(** Where the panes of each screen lie, and how many of them can take the focus. *)

open Masc_tui_core

val has_preserved_ask_return : Model.nav_state -> bool
(** [true] when either {!nav_state.inspector_return} or
    {!nav_state.workspace_return_stack} preserves a suspended {!Nav.Ask_answer}
    overlay whose {!t.ask_modal} draft must stay alive. *)

val inner_body_width : Model.t -> int
(** Exact inset body width matching [Layout.inset_body] / [Chrome.compute_layout],
    accounting for the docked Left Navigation Sidebar when visible. *)

val inner_body_height : Model.t -> int
(** Exact inset body height matching [Chrome.compute_layout]. *)

val body_top_y : Model.t -> int

val sidebar_rect : Model.t -> Rect.t option

val body_rect : Model.t -> Rect.t

val connector_column_rects :
  bp:Masc_tui_ui.Layout.breakpoint ->
  show_bindings:bool ->
  Model.t ->
  Rect.t ->
  Rect.t * Rect.t
(** The connector list and binding list rectangles of the Connectors screen's
    left column. Too short for both, the one [show_bindings] names gets the
    whole column and the other is empty. *)

val pane_rects : Model.t -> Rect.t list
(** Exact screen rectangles of interactive panes in focus index order
    ([0 .. focusable_pane_count m - 1]) for SSOT mouse hit-testing across 2/3/4
    pane and compact vertical stacked layouts. *)

val composer_rect : Model.t -> Rect.t option
(** Exact bottom composer rectangle matching [Chrome.compute_layout], or
    [None] when the composer is auto-folded or gated by Micro/too-small. *)

val work_pipeline_has_linked_card : Model.t -> bool
(** [true] iff [2 Work > Pipeline] renders the bottom-left Linked Tasks &
    Verifications card ([inner_body_width >= 96 && inner_body_height >= 15],
    matching [left_rect.h = inner_body_height - 1 >= 14]). *)

val work_pipeline_verifs_visible : Model.t -> bool
(** [true] iff [2 Work > Pipeline] pane 1 has both the Linked Card rendered and
    sufficient vertical space to display at least one verification row. *)

val detail_visible : Model.t -> bool
(** Single responsive SSOT for whether the active screen currently renders a
    detail/inspector surface (either split-visible at the current viewport
    width or expanded via [zoomed = true]). *)

val focusable_pane_count : Model.t -> int
(** Single source of truth for the exact number of interactive focusable panes
    currently rendered for [m]'s active view, sub-tab, breakpoint, zoom, and
    data state. Returns [1] when pane cycling is a no-op (never ghost panes). *)

val layout_breakpoint : Model.t -> Masc_tui_ui.Layout.breakpoint
(** {!breakpoint} as the UI layout reads it. *)

val card_pad_x : Model.t -> width:int -> int
(** The horizontal padding a card [width] cells wide gets. Views pad with it,
    and key handling that bounds a scroll inside a card pads with it too. *)

val keeper_preview_has_inner_split : Model.t -> bool

val has_active_memory_reading : Model.t -> bool

val is_work_goal_zoomed : Model.t -> bool

val is_work_task_zoomed : Model.t -> bool

val task_dive_has_two_main_panes : Model.t -> string -> bool
(** [true] iff zoomed Task detail for [task_id] renders both a non-empty
    Description section and a linked Verification section as separate focusable
    panes. *)

val dive_work_json_pane_index : Model.t -> int option
(** Active pane index of the opt-in Raw JSON card inside [Verification_inspector] or
    zoomed Work Goal/Task detail, or [None] when [show_raw_json] is off. Returns
    [Some 0] when the viewport is too narrow ([< 88] cols) and JSON replaces the
    main card. *)
