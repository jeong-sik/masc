(** Keeper cost wire codecs: tokens and dollars per Keeper over a window. *)

open Masc_tui_core

val keeper_costs_path : window_minutes:int -> string

type keeper_cost_row = {
  keeper_name : string;
  sample_count : int;
  total_tokens : int Observed.t;
  total_cost_usd : float Observed.t;
  tokens_reported_samples : int;
  tokens_missing_samples : int;
  cost_reported_samples : int;
  cost_missing_samples : int;
  rows_unread : bool;
      (** Some of the Keeper's turn records could not be read, so the sums are
          a floor, or [Observed.Failed] when none could. *)
}

type keeper_costs_window = {
  generated_at_unix : float;
  window_minutes : int;
  rows : keeper_cost_row list;
}

val decode_keeper_costs_window :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (keeper_costs_window, string) result
(** Decode the answer of {!keeper_costs_path}. A sum the server left null is
    [Observed.absent], never 0. An answer with GraphQL errors, with no
    [keeperCosts], with a field of another shape, duplicate owners, or
    contradictory sample counts and sums is an error. *)
