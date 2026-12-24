(** Config tab: the Keeper's settings as a form, with the change shown as a diff. *)

val render_config_tab : Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> name:String.t -> unit
