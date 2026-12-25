(** The right side of the Code tab: a headline, and under it a file, the answer
    to a question, or what git says. *)

open Masc_tui_core
open Masc_tui_term

type t = {
  model : Masc_tui_store.Model.t;
  grid : Cell_grid.t;
  theme : Theme.t;
  header : Rect.t;
  body : Rect.t;
  focused : bool;
}

val say : t -> ko:string -> en:string -> string

val headline : t -> ?style:Style.t -> string -> unit
(** Bold in the accent color unless [style] says otherwise. *)

val notice : t -> string -> unit
(** In the middle of the body: that there is nothing to show, and why. *)

val unanswered : t -> 'answer Observed.t -> unit
(** The body of a reading that has no answer to show. *)

val scrolled : t -> 'line list -> draw:(y:int -> 'line -> unit) -> unit
(** The lines of a body that scrolls but has none selected. *)

val choices :
  t ->
  none:string ->
  selected:int ->
  draw:(line:Rect.t -> bg:Theme.rgb -> selected:bool -> 'choice -> unit) ->
  'choice list ->
  unit
(** {!Domain_helpers.draw_selectable_rows} over the body, or [none] when there
    are none to choose from. *)
