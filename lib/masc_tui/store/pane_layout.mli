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

val pane_rects : Model.t -> Rect.t list
(** Exact screen rectangles of interactive panes in focus index order
    ([0 .. focusable_pane_count m - 1]) for SSOT mouse hit-testing across 2/3/4
    pane and compact vertical stacked layouts. *)

val personal_keepers_panes : bp:Model.breakpoint -> Rect.t -> Rect.t * Rect.t
(** Exact [(keepers_rect, conversation_rect)] rectangles for Personal Keepers:
    side-by-side when [rect.w >= 88], stacked vertically when narrower. Shared
    by rendering, hit-testing, and transcript scroll bounds. *)

val pane_at : Model.t -> x:int -> y:int -> int option
(** The pane drawn at that cell, or [None] between and around the panes. *)

val composer_rect : Model.t -> Rect.t option
(** Exact bottom composer rectangle matching [Chrome.compute_layout], or
    [None] when the composer is auto-folded or gated by Micro/too-small. *)

val work_pipeline_has_linked_card : Model.t -> bool
(** [true] iff [2 Work > Pipeline] renders the bottom-left Linked Tasks &
    Verifications card ([inner_body_width >= 96 && inner_body_height >= 15],
    matching [left_rect.h = inner_body_height - 1 >= 14]). *)

val work_pipeline_verifs_visible : Model.t -> bool
(** Whether the card beside the Goals, with the focus, draws a verification: the
    keys act on none that is not drawn. *)

val detail_visible : Model.t -> bool
(** Single responsive SSOT for whether the active screen currently renders a
    detail/inspector surface (either split-visible at the current viewport
    width or expanded via [zoomed = true]). *)

val focusable_pane_count : Model.t -> int
(** Single source of truth for the exact number of interactive focusable panes
    currently rendered for [m]'s active view, sub-tab, breakpoint, zoom, and
    data state. Returns [1] when pane cycling is a no-op (never ghost panes). *)

val layout_breakpoint : Model.t -> Masc_tui_ui.Layout.breakpoint
(** The breakpoint in the model. *)

val card_pad_x : Model.t -> width:int -> int
(** The horizontal padding a card [width] cells wide gets. Views pad with it,
    and key handling that bounds a scroll inside a card pads with it too. *)

val keeper_preview_has_inner_split : Model.t -> bool

val has_active_memory_reading : Model.t -> bool

val is_work_goal_zoomed : Model.t -> bool

val is_work_task_zoomed : Model.t -> bool

val dive_panes : Model.t -> Work_dive_panes.pane list
(** By pane index, the panes of the Goal, Task or verification that is open on
    the whole screen. *)

val focused_dive_pane : Model.t -> Work_dive_panes.pane option
(** The one of {!dive_panes} that has the focus. *)
