(** Config tab: the Keeper's settings as a form, with the change shown as a diff. *)

val build_keeper_form_state :
  model:Masc_tui_store.Model.t ->
  name:string ->
  target_matches:bool ->
  suppress_local_diff:bool ->
  Masc_tui_ui.Form.state * bool
(** Project the Keeper's loaded config schema, staged patches, and live editing
    buffer into a {!Masc_tui_ui.Form.state} alongside whether the loaded schema
    matches [name]. *)

val render_config_tab : Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> name:String.t -> unit
