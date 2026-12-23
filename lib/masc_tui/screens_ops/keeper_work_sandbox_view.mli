(** Work and sandbox tab: Tasks, schedules, Board posts, the wardrobe, and the sandbox. *)

val render_work_sandbox_tab : Masc_tui_ui.Card.Cell_grid.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> model:Masc_tui_store.Model.t -> name:String.t -> unit
