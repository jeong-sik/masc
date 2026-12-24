(** Sandboxes tab: the machine, SSH and storage cards, and one row per Keeper sandbox. *)

val sandbox_table_columns_for :
  entries:Masc_tui_store.Infra_store.sandbox_row list ->
  Masc_tui_ui.Table.column list
(** Sandbox fleet table columns pruned to drop columns with no populated data
    across [entries]. *)

val render_sandboxes : model:Masc_tui_store.Model.t -> cache:Masc_tui_ui.Card.Cache.t -> rect:Masc_tui_core.Rect.t -> theme:Masc_tui_core.Theme.t -> bp:Masc_tui_ui.Layout.breakpoint -> Masc_tui_term.Cell_grid.t -> unit
