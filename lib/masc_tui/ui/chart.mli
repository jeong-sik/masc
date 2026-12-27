(** Charts drawn in the cells of a screen.

    How a chart is drawn follows from the room it gets and from what the
    terminal can draw. Each kind of chart has its own layouts, from the full
    plot down to a number. A missing sample is never drawn as 0. *)

open Masc_tui_core
open Masc_tui_term
module Time_window = Chart_spec.Time_window
module Gradient = Chart_spec.Gradient
module Scale = Chart_spec.Scale
module Series = Chart_spec.Series
module Spec = Chart_spec.Spec

type time_series_layout =
  | Area of { cols : int; rows : int; axis : bool; ticks : bool }
  | Line of { cols : int }  (** A sparkline, with its figures around it. *)
  | Number

val time_series_layout : w:int -> h:int -> time_series_layout

type mirror_layout =
  | Mirror of { cols : int; half_rows : int; zero_line : bool; ticks : bool }
  | Lines of { cols : int }  (** A sparkline for each series. *)
  | Numbers

val mirror_layout : w:int -> h:int -> mirror_layout

val draw_sparkline_run :
  ?clip:Rect.t ->
  Cell_grid.t ->
  x:int ->
  y:int ->
  width:int ->
  theme:Theme.t ->
  bg:Color.t ->
  unicode:bool ->
  gradient:Gradient.t ->
  Series.sample array ->
  int
(** {!Chart_marks.sparkline}, for a row of a list or a card. *)

val draw_ratio_bar_run :
  ?clip:Rect.t ->
  Cell_grid.t ->
  x:int ->
  y:int ->
  width:int ->
  theme:Theme.t ->
  bg:Color.t ->
  unicode:bool ->
  gradient:Gradient.t ->
  ratio:float ->
  int
(** {!Chart_marks.ratio_bar}, for a row of a list or a card. *)

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  caps:Presenter.capabilities ->
  lang:Say.lang ->
  ?show_title:bool ->
  ?end_label:Say.t ->
  Spec.t ->
  int
(** Draw into [rect] and return the rows that the chart took. Pass
    [~show_title:false] in a card that already has the title on its border.
    [end_label] says what the last value is when the record stops before now. *)
