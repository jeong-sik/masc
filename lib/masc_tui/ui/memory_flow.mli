(** Pure observed Memory Flow time-series bucketing & Braille chart builder.

    Zero synthetic/fabricated points:
    - Empty observed revisions emit empty sample arrays ([| |]) plus an honest
      window-expansion subtitle.
    - A lone revision is placed in its actual time bucket. A revision
      axis with one observation narrows to that revision.
    - [Flow_io] renders a mirrored {!Chart.Spec.Dual_inverted} Braille chart
      ([added] UP in [Efficiency] gradient; [removed] (including invalidations) /
      [retracted] DOWN in [Warm_flow] gradient).
    - [Net_total] renders a {!Chart.Spec.Time_series} Braille chart anchored
      backward from the server's verified [end_total]. *)

open Masc_tui_core
open Masc_tui_term

type revision_tick = {
  rev : int;
  at_unix : float;
  added : int;
  removed : int;
}

type window_kind =
  | Window_24h
  | Window_7d
  | Window_30d
  | Window_revs of { from_rev : int; to_rev : int }

type chart_mode =
  | Flow_io
  | Net_total

type input = {
  revisions : revision_tick list;
  from_unix : float option;
  to_unix : float option;
  end_total : int option;
  is_world : bool;
  window : window_kind;
}

type built = {
  spec : Chart.Spec.t;
  subtitle : Say.t option;
  observed_count : int;
}

val build : now_unix:float -> mode:chart_mode -> input -> built
(** Select usable revisions before computing a series. Net totals require
    an end count and a time for every supplied change. *)

val toggle_mode : chart_mode -> chart_mode
val mode_label : chart_mode -> Say.t

val chart_height_for : avail_h:int -> int
(** Exact vertical row reservation shared by the renderers and the
    modules that say how far a pane scrolls:
    returns [7] when [avail_h >= 15], [2] when [avail_h >= 6], else [0]. *)

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  caps:Presenter.capabilities ->
  lang:Say.lang ->
  now_unix:float ->
  mode:chart_mode ->
  input ->
  unit
(** Render the observed Memory Flow chart (or honest empty/single-point notice)
    into [rect]. *)

type merge_tick = {
  rev : int;
  at_unix : float;
  consolidated : int;
  removed_or_invalidated : int;
}

type merge_velocity_input = {
  ticks : merge_tick list;
  from_unix : float option;
  to_unix : float option;
  window : window_kind;
}

val merge_velocity_height_for : avail_w:int -> avail_h:int -> int
(** Exact vertical row reservation for {!draw_merge_velocity}: returns [7] when
    [avail_w >= 36 && avail_h >= 15], [6] when [avail_w >= 36 && avail_h >= 14],
    else [0]. Always satisfies {!Chart.Render_mode.Dual_mirror_chart}'s
    [36 x 6] minimum while keeping at least 8 rows for the event list below. *)

val build_merge_velocity : now_unix:float -> merge_velocity_input -> built
(** Build a mirrored {!Chart.Spec.Dual_inverted} Braille chart showing
    Librarian merges/revisions UP ([Ai_flow]) vs retractions/invalidations DOWN
    ([Warm_flow]), preserving explicit empty and single-point honesty. *)

val draw_merge_velocity :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  caps:Presenter.capabilities ->
  lang:Say.lang ->
  now_unix:float ->
  merge_velocity_input ->
  int
(** Render the observed Librarian merge-velocity mirrored chart into [rect] and
    return the exact number of rows consumed. *)
