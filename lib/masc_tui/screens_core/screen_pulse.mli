(** Workspace [[1] Pulse] — Executive Cockpit & World Pulse.

    Renders the authoritative 4-KPI Hero Band (owning Fleet health/turns,
    Cache/spend, Tasks/verification, and World Memory claims/conflicts/failure
    reason plus unattributed Candle alerts across Wide, Standard, and Compact
    layouts), the 1-line Runtime usability strip, the collapsible Needs
    Attention queue, the Autonomous Companies roster, Goals & Verification,
    and signal-only World Pulse Board threads. *)

val render :
  model:Masc_tui_store.Model.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  Masc_tui_term.Cell_grid.t ->
  unit
