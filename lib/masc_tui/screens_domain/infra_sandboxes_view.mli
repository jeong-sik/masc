(** Sandboxes tab: the machine, SSH and storage cards, and one row per Keeper sandbox. *)

val render_sandboxes : model:Masc_tui_store.Model.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> bp:Masc_tui_ui.Layout.breakpoint -> Masc_tui_term.Cell_grid.t -> unit

val left_volumes_notice :
  lang:Masc_tui_core.Say.lang -> Masc_tui_store.Sandbox_inspection.left_volumes -> string * bool
(** The summary's line about old volumes, and whether some of it was not read. *)
