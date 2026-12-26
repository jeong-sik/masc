(** The raw JSON of a Goal, a Task or a verification, without the secrets in it. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val draw_in :
  Cell_grid.t ->
  inner:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  Work_dive_panes.subject ->
  unit
(** In the card of the detail, in place of it. *)

(** {1 A card of its own, beside what is open on the whole screen} *)

val has_focus : Model.t -> bool

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  cache:Card.Cache.t ->
  Work_dive_panes.subject ->
  unit
