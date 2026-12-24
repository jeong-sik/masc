(** Memory tab: World Memory, its Librarians, and what changed over a window. *)

val render_memory : model:Masc_tui_store.Model.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> bp:Masc_tui_ui.Layout.breakpoint -> Masc_tui_term.Cell_grid.t -> unit
