(** The balances card of the Candle tab, from the top down. *)

open Masc_tui_core
open Masc_tui_protocol

val half_life_sec : int -> float
(** The hours of a half-life in seconds. *)

val decay : Wire_candle.candle_ledger -> (float * float) option
(** The Candles in circulation and their half-life in seconds, when the ledger
    has both. *)

type t = {
  chart : Rect.t;  (** Empty without {!decay} or room for it. *)
  heading : Rect.t;  (** Between a chart and the table. *)
  table : Rect.t;
}

val of_ledger :
  bp:Masc_tui_ui.Layout.breakpoint -> Rect.t -> Wire_candle.candle_ledger -> t
