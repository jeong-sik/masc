(** The strip of documents open beside a Wiki or artifact list. *)

val draw_doc_tab_strip : grid:Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> lang:Masc_tui_core.Say.lang -> tab:Masc_tui_core.Nav.knowledge_tab -> Masc_tui_store.Knowledge_state.t -> unit
