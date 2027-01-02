(** Reliability Scorecard card on Pulse ([Query.reliabilityScorecard]).

    Strictly separates [Official External] and [Internal Smoke] tiers without
    ever blending or averaging metrics across tiers, renders [UNAVAILABLE] and
    [None] rates explicitly (["—"], never ["0%"]), and highlights non-zero
    safety violations. *)

val render_reliability_panel :
  Masc_tui_term.Cell_grid.t ->
  cache:Masc_tui_ui.Card.Cache.t ->
  rect:Masc_tui_core.Rect.t ->
  theme:Masc_tui_core.Theme.t ->
  model:Masc_tui_store.Model.t ->
  bp:Masc_tui_ui.Layout.breakpoint ->
  unit
