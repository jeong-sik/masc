(** Memory tab: the memory explorer with the Librarian's state under it. *)

val render_memory_tab : Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> name:String.t -> focused:bool -> unit
