(** Browser pane of the Addons & Browser tab: the connected browsers and the tabs of the selected one. *)

val draw :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  clients:Masc_tui_protocol.Wire_browser_lane.browser_client_row list ->
  tabs:Masc_tui_protocol.Wire_browser_lane.browser_tab_row list ->
  browser_issues:Masc_tui_protocol.Wire_browser_lane.browser_inventory_issue list ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  Masc_tui_term.Cell_grid.t ->
  unit
