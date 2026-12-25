(** Where the parts of the Activity & Logs tab are. The screen draws in these
    places and the scroll limits measure them. *)

open Masc_tui_core

type t = {
  filters : Rect.t;  (** One line: the source, the level and the counts. *)
  entries : Rect.t;  (** Empty when the detail is zoomed. *)
  detail : Rect.t;
  acting : Rect.t option;  (** The Keepers at work, when their list is open. *)
}

val acting_min_width : int
(** A narrower body has no room for the list of Keepers at work. *)

val panes : bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Model.t -> t

val detail_parts :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Rect.t * Rect.t
(** The heading and the rows inside the detail's card. *)
