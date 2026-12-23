(** [[5] Runtime] workspace renderer (6 sub-tabs: Models, Efficiency & Spend,
    Internal job runs, Tools & Usage, Connectors, Addons & Browser) plus the
    Runtime inspector ([Tool] / [Skill] / [Exact Run]). *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit

val render_inspector :
  target:[ `Tool of string | `Skill of string | `Exact_run of string ] ->
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit

