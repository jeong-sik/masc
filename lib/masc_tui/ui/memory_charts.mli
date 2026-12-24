(** The fact age ladder and the fact count trend, painted directly onto
    {!Masc_tui_term.Cell_grid.t}.

    The ladder runs from the oldest facts on the left to the newest on the
    right, as the trend does. Its bins, ticks and colours come from
    {!Keeper_memory_age_bins}: one colour for facts younger than a day, one
    for facts younger than a week and one for the rest. *)

module Rect = Masc_tui_core.Rect
module Say = Masc_tui_core.Say
module Theme = Masc_tui_core.Theme
module Cell_grid = Masc_tui_term.Cell_grid
module Color = Masc_tui_term.Color
module Presenter = Masc_tui_term.Presenter

type age_tier =
  | Tier_within_day
  | Tier_within_week
  | Tier_past_week

val equal_age_tier : age_tier -> age_tier -> bool

type ladder_cell = {
  count : int;
  tier : age_tier;
}

(** How many neighbouring bins one cell of the ladder adds up. *)
type merge =
  | Each_bin
  | Pairs
  | Fours

val merge_of_width : int -> merge option
(** The least merging whose cells fit in the width, or [None] when even
    {!Fours} does not fit and only the counts are shown. *)

val fold_bins : merge:merge -> Keeper_memory_age_bins.t -> ladder_cell list
(** The cells, oldest first. A cell adds up its bins and takes the
    {!age_tier} of its newest one. *)

val tier_counts : Keeper_memory_age_bins.t -> int * int * int
(** The facts within a day, within a week and older. *)

val level_glyph : unicode:bool -> count:int -> max_count:int -> string
(** Map a bin count onto a single-cell vertical bar glyph (["·"] for [0],
    8-level block ["▁".."█"] for [count > 0], never flooring non-zero to [0]). *)

val tick_header : width:int -> string
(** Build an exact [width]-column tick header placing ["30d"], ["7d"], ["1d"],
    and ["1h"] at their merged column boundaries without overlap. *)

val draw_age_ladder :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  caps:Presenter.capabilities ->
  lang:Say.lang ->
  ?bg:Color.t ->
  ?title:string ->
  ?observed_derived:(int * int) ->
  Keeper_memory_age_bins.t option ->
  int
(** Paint the age ladder (title/summary + tick header + colored bars +
    tier counts / optional Observed/Derived split) into [rect] and return rows
    consumed. Renders a calm Tier-4 italic notice when [age_bins] is [None]. *)

val draw_facts_trend :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  caps:Presenter.capabilities ->
  lang:Say.lang ->
  ?bg:Color.t ->
  ?title:Say.t ->
  ?observed_derived:(int * int) ->
  (float * int) list ->
  Chart.Render_mode.layout_mode
(** Paint the Fact-Count Evolution Braille time series using {!Chart.draw}
    ([Chart.Spec.Time_series]) from chronological [(recorded_at_unix, facts)]
    samples, preserving explicit absent vs zero distinction. *)

type category_bucket = {
  category : string;
  observed : int;
  derived : int;
  pending_molt : bool;
}

val draw_category_distribution :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  caps:Presenter.capabilities ->
  lang:Say.lang ->
  ?bg:Color.t ->
  ?title:Say.t ->
  category_bucket list ->
  int
(** Paint a proportional stacked bar and per-category ratio rows showing
    observed/derived split and pending-molt flags. Returns rows consumed. *)

type merge_activity_counts = {
  created : int;
  reobserved : int;
  revised : int;
  absorbed : int;
  retracted : int;
  removed : int;
  invalidated : int;
  unconfirmed : int;
}

val draw_merge_breakdown :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  caps:Presenter.capabilities ->
  lang:Say.lang ->
  ?bg:Color.t ->
  ?title:Say.t ->
  merge_activity_counts ->
  int
(** Paint a compact Librarian merge/consolidation breakdown bar
    ([Created+Reobserved | Absorbed+Revised | Retracted+Removed+Invalidated |
    Unconfirmed]) with exact counts. Returns rows consumed. *)
