(** The raw JSON card beside an open Goal, Task or verification: where it goes
    and how it is drawn. What it holds is {!Work_dive_content}. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val split_dive_with_json : model:Model.t -> Rect.t -> Rect.t * Rect.t
(** Split [rect] into peer main + Raw JSON cards when [show_raw_json] is active
    (side-by-side 58/42 at [w >= 88], full-width JSON when narrow). *)

val render_opt_in_json_tree :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  cache:Card.Cache.t ->
  Yojson.Safe.t ->
  unit
(** Render the opt-in [[Space]] scrubbed [Json_tree] inspector card. *)
