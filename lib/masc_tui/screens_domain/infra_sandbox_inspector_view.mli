(** Detail of one sandbox: its state, storage, tools, and recent log. *)

val draw_sandbox_inspector : ?scroll:int -> grid:Masc_tui_ui.Card.Cell_grid.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> bp:Masc_tui_ui.Layout.breakpoint -> lang:Masc_tui_core.Say.lang -> model:Masc_tui_store.Model.t -> Masc_tui_store.Infra_store.sandbox_row option -> Masc_tui_protocol.Wire_infra.sandboxes_snapshot Masc_tui_core.Observed.t -> focused:bool -> unit
