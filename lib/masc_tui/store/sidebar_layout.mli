(** The sidebar: its width, its sections and rows, and which of them are in view. *)

open Masc_tui_core

val sidebar_width : int

val sidebar_gap : int

val sidebar_docked_min_cols : int

val sidebar_width_delta_min : int

val sidebar_width_delta_max : int

val split_ratio_delta_min : float

val split_ratio_delta_max : float

val clamp_sidebar_width_delta : int -> int

val clamp_split_ratio_delta : float -> float

val effective_sidebar_width : Model.t -> int

val effective_split_ratio :
  base:float -> ?min_ratio:float -> ?max_ratio:float -> Model.t -> float

val effective_split_ratio_for_width :
  total_w:int ->
  base:float ->
  ?min_pane_w:int ->
  ?min_ratio:float ->
  ?max_ratio:float ->
  Model.t ->
  float

val activity_logs_three_pane_ratios : total_w:int -> Model.t -> float * float

val keeper_split_left_width : total_w:int -> gap:int -> Model.t -> int

val tool_inspector_top_height : body_h:int -> int

val adjust_sidebar_width : delta:int -> Model.t -> Model.t

val adjust_split_ratio : delta:float -> Model.t -> Model.t

val reset_pane_sizes : Model.t -> Model.t

val is_sidebar_section_collapsed : Nav.menu_section -> Model.t -> bool

val toggle_sidebar_section : Nav.menu_section -> Model.t -> Model.t

val toggle_active_sidebar_section : Model.t -> Model.t

val sidebar_docked : Model.t -> bool

val sidebar_drawer_open : Model.t -> bool

val sidebar_visible : Model.t -> bool

val sidebar_has_focus : Model.t -> bool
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

val active_menu_target : Model.t -> Nav.menu_target

val sync_sidebar_cursor : Model.t -> Model.t
