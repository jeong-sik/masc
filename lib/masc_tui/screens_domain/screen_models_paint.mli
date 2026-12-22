(** Puts the lines of the Models screen on the grid. *)

open Masc_tui_core
open Masc_tui_term

val fill : Cell_grid.t -> Rect.t -> theme:Theme.t -> bg:Theme.rgb -> unit

val lines :
  Cell_grid.t -> rect:Rect.t -> theme:Theme.t -> bg:Theme.rgb -> Screen_models_text.t list -> unit
(** From the top. What does not fit is left out. *)

val list :
  ?part:int ->
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  bg:Theme.rgb ->
  is_focused:bool ->
  chosen:int option ->
  Screen_models_text.t list ->
  unit
(** What fits of a list, with the chosen line in the middle, so what is around it
    can be read. [part] is the line that begins the part the chosen one is in:
    nothing above it is shown as long as there is more to show below, so a person
    who goes to a part sees as much of it as fits. *)
