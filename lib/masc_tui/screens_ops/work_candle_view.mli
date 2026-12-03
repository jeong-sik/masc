(** The Candle sub-tab of [[2] Work]: decaying balances + half-life decay curve
    ([Chart.Time_series]), append-only [candle-ledger.jsonl] event table,
    root-cause banner for [unattributed]/[backlog_fenced] Goals, contract
    note (portrait accessories only), and Company/Keeper Leaderboard. *)

open Masc_tui_core
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store

val render_candle_scorecard :
  model:Model.t ->
  cache:Card.Cache.t ->
  rect:Rect.t ->
  Cell_grid.t ->
  unit
