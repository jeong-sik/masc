(** Wiki tab: the page list, the page, its links, and its lint findings. *)

val render_wiki : model:Masc_tui_store.Model.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> bp:Masc_tui_store.Wiki_card_layout.Layout.breakpoint -> Masc_tui_term.Cell_grid.t -> unit
