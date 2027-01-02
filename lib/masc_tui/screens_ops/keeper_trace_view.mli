(** Trace tab: turn context, tool calls, metrics and logs, runtime trace, and
    the persistent causal waterfall turn tree. *)

val render_trace_tab : Masc_tui_term.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> name:string -> unit
