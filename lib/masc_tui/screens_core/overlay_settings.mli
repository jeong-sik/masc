(** Settings overlay renderer ({!Masc_tui_core.Nav.Settings}): the tab strip,
    the section tree, the property inspector with provenance and reload-scope
    badges, secret masking, and the dry-run diff preview of staged changes. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_settings :
  Cell_grid.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  theme:Theme.t ->
  model:Model.t ->
  active_tab:Nav.settings_tab ->
  unit
