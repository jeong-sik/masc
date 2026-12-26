(** Draws the rows of {!Masc_tui_store.Artifact_body}. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_store

val draw :
  Cell_grid.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  scroll:int ->
  ?search:Artifact_body.search ->
  Artifact_body.row list ->
  unit
(** The rows from [scroll] on that fit [rect], on one background that also fills
    what they leave of it. Rows that [search] found stand out, and the current
    one more so. *)
