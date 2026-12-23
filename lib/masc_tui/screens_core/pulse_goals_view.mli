(** Pulse panel of the active Goals and the last day's scorecard. *)

val render_goals_and_scorecard_panel : Masc_tui_ui.Card.Cell_grid.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> bp:Masc_tui_ui.Layout.breakpoint -> unit
