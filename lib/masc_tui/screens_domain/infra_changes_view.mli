(** Repositories tab: the files Keepers changed in each repository, and the change itself. *)

val render_repos_changes : model:Masc_tui_store.Model.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> bp:Masc_tui_ui.Layout.breakpoint -> Masc_tui_ui.Card.Cell_grid.t -> unit
