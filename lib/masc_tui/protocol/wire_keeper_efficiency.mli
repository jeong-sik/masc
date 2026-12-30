(** Keeper efficiency wire codecs: tokens, cache use and calls per turn, by month. *)

open Masc_tui_core

val keeper_efficiency_path : string

type tool_timing = {
  measured : int;
  missing : int;
  invalid : int;
  overflowed : bool;
  subtotal_ms : float option;
  rows_complete : bool;
  total_ms : float option;
}

type keeper_efficiency_row = {
  keeper : string;
  turns : int;
  input_tokens : int;
  cache_read_tokens : int Observed.t;
  cache_paired_read_tokens : int option;
  cache_paired_input_tokens : int option;
  cache_creation_tokens : int Observed.t;
  output_tokens : int;
  cache_hit_pct : float Observed.t;
  (** A present rate is calculated from the paired amounts. Missing rates
      and invalid partitions do not become observed values. *)
  cost_subtotal_usd : float option;
  cost_complete : bool;
  raw_only_turns : int;
  manual_rows : int;
  calls : int;
  failed : int;
  deferred : int;
  tool_timing : tool_timing;
}

type token_velocity_sample = {
  at_unix : float;
  input_tok_per_min : float Observed.t;
  cache_read_tok_per_min : float Observed.t;
  output_tok_per_min : float Observed.t;
}

type efficiency_window_kind =
  | Efficiency_month_mtd
  | Efficiency_month_complete

type efficiency_month = {
  month : string;
  window_kind : efficiency_window_kind option;
  generated_at_unix : float;
  days_covered : int;
  tool_rows_rejected : int;
  cost_rows_rejected : int;
  cost_rows_conflicting : int;
  keepers : keeper_efficiency_row list;
  velocity : token_velocity_sample list;
}

val decode_efficiency_month :
  observed_at:Clock.Mono.t -> Yojson.Safe.t -> (efficiency_month, string) result
(** Decodes the answer to [keeper_efficiency_path]. The server answers no
    [velocity] samples, so that list is empty. *)
