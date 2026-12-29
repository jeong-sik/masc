(** What the rows of one UTC day add up to, per Keeper.

    The rows come from the cost ledger ([.masc/costs/]) and the Keeper
    tool-call ledger ([.masc/tool_calls/]). [Keeper_efficiency] says which
    rows count for what.

    A value never changes: adding a row returns a new one. A read that fails
    half-way through a file therefore leaves the count it started from as it
    was. *)

type tool_timing = {
  measured : int;
  missing : int;
  invalid : int;
  subtotal_ms : float option;
  overflowed : bool;
}
(** [measured] includes a reported zero. The subtotal covers only measured
    calls and is absent when none were measured or addition overflowed. *)

type usage_coverage = {
  raw_only_turns : int;
  manual_rows : int;
  input_complete : bool;
  output_complete : bool;
}
(** A raw reading proves a turn occurred but cannot settle the spend of
    that turn by itself. Manual entries can supply totals but lack a turn
    identity. Input and output can be absent independently. *)

type cost_observation = No_amount | Priced | Amount_overflow

type keeper_totals = {
  keeper : string;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_read_tokens : int option;
  cache_creation_tokens : int option;
  cache_paired_read_tokens : int;
  cache_paired_input_tokens : int;
  cache_hit_pct : float option;
  cost_usd : float;
  cost_observation : cost_observation;
  cost_complete : bool;
  usage_coverage : usage_coverage;
  calls : int;
  failed : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  tool_timing : tool_timing;
  tool_rows_complete : bool;
}

type gateway_row = {
  keeper : string;
  billing_source : string option;
  requests : int;
  requests_with_allowance : int;
  allowance_usd : float;
}

type cost_coverage = {
  decoded : int;
  rejected : int;
  unattributed : int;
}

type t

val empty : t

val add_cost_row : t -> Yojson.Safe.t -> t
(** Each complete row is counted once in coverage. Raw observations
    establish turns. Resolved automatic amounts are selected by identity
    when the reader and the complete date range are known. *)

val reject_cost_row : t -> t
(** A complete line without valid JSON has no trusted Keeper attribution. *)

val coverage : reads_keeper:(string -> bool) -> t list -> cost_coverage
(** Authorized rows and the period's unattributable source errors.
    [unattributed] is a subset of [rejected]. *)

val cost_gap_for : t -> string -> bool
(** A rejected row of that Keeper or an unattributable source error. *)

val add_tool_row : t -> Yojson.Safe.t -> t
(** Only a row whose [record_kind] is [tool_call] and that names its Keeper
    adds something. *)

val reject_tool_row : t -> t
(** An unreadable row without a trusted Keeper attribution. *)

val tool_rows_rejected : reads_keeper:(string -> bool) -> t list -> int
val tool_gap_for : t -> string -> bool

val tool_ms : keeper_totals -> float option
(** A total requires all rows and a valid duration for each recorded call.
    An intact empty set of calls has a zero total. *)

type month

val collect : previous:month option -> (string * t) list -> month
(** Incremental view of the observations across every day of a month.
    Automatic charges accumulate as exact sums of the reported floats.
    Their subtotal rounds once regardless of arrival or lookup order. *)

val monthly_keepers :
  reads_keeper:(string -> bool) -> month -> keeper_totals list * int * int
(** Visible totals, days with visible observations, and conflicting
    automatic settlement rows. All amounts from a conflicting identity are
    withheld. Its observed turns still contribute to the denominator. *)

val keepers : t -> keeper_totals list
(** One entry per Keeper, sorted by name. *)

val gateway : t -> gateway_row list
(** One entry per Keeper and billing label, sorted. *)

(** {1 Sums}

    Duration overflow invalidates the subtotal. Other sums saturate. *)

val total : keeper_totals list -> keeper_totals
(** The sum of all, whatever Keeper each names. *)

val sum_keepers : keeper_totals list -> keeper_totals list
(** One entry per Keeper, sorted by name. *)

val sum_gateway : gateway_row list -> gateway_row list
(** One entry per Keeper and billing label, sorted. The amounts of an entry
    are added in list order. *)

(** {1 Stored form} *)

val to_fields : t -> (string * Yojson.Safe.t) list
val of_json : Yojson.Safe.t -> (t, string) result
(** Reads an object that holds the fields {!to_fields} wrote, among others. *)
