(** The one-line strip of usable runtimes and what is left on each account. *)

val render_runtime_usage_strip : Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> unit
