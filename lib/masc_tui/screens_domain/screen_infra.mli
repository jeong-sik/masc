(** [[6] Infra] workspace renderer (4 sub-tabs: microVM & SSH Sandboxes, Repos
    & Read-Only Syntax-Highlighted Diffs, Code Browser, Unified Activity & Logs
    — with in-place [[z]] detail zoom and opt-in [[Space]] collapsible
    {!Masc_tui_ui.Json_tree}).

    Pure projection onto {!Masc_tui_term.Cell_grid.t}: zero Eio/network
    imports, zero global mutable state, zero raw JSON dumps. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit

val sandbox_table_columns_for :
  entries:Masc_tui_store.Infra_store.sandbox_row list ->
  Masc_tui_ui.Table.column list
(** Sandbox fleet table columns pruned to drop columns with no populated data
    across [entries]. *)
