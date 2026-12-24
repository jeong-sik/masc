(** Activity & Logs tab: server logs and activity events, with the one selected in full. *)

val render_activity_logs : model:Masc_tui_store.Model.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> bp:Masc_tui_ui.Layout.breakpoint -> Masc_tui_term.Cell_grid.t -> unit
