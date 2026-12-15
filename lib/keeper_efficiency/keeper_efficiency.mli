(** Keeper_efficiency — one month of per-Keeper turn and tool totals.

    The TUI Keepers view answers "what did each Keeper do for the turns it
    consumed" from these numbers: tool calls per turn, tool seconds per turn,
    output tokens per turn, failure share, and the same values as the
    run-weighted fleet row for comparison.

    Inputs are the two durable ledgers that already exist — the cost ledger
    ([Cost_ledger], [.masc/costs/]) and the Keeper tool-call ledger
    ([.masc/tool_calls/], written by [Keeper_tool_call_log]). This module
    only reads them; no write path changes. Counts are:

    - [turns]: distinct [(agent, keeper_turn_id)] pairs named by any cost
      ledger row of the day, whatever its projection. A turn id that two
      different days both record counts twice; the spend ledger writes one
      row per turn, so that needs a restart mid-turn.
    - token and cost sums: rows whose projection is [Resolved_delta] or
      [Resolved_attempt_delta] — the rows the ledger contract says add up.
      Raw observations ([per_request], [turn_total],
      [conversation_cumulative]) repeat spend and are not summed.
      The one exception is the gateway-reported spend a [per_request] row
      carries ({!Gateway_spend_fields}): it exists on that row and no other,
      so adding it repeats nothing. It is summed apart, by
      {!read_gateway_spend_window}, and never enters a [keeper_month].
    - [calls]/[failed]/[deferred]/[tool_ms]: [record_kind = tool_call] rows,
      by their typed disposition when one is recorded.

    Per-day results and per-file read boundaries are cached under
    [<masc_root>/keeper-efficiency/YYYY-MM.json] following the RFC-0162
    boundary-cache shape: a closed day file is never re-read and the growing
    current-day file only reads bytes appended since the last call. Each call
    also reads the projection cache and checks the retained day files. When
    their boundaries are unchanged, the cache file stays in place without
    serializing or writing the same projection again. The cache is a
    rebuildable projection of the ledgers: a corrupt, missing or
    schema-mismatched cache is recomputed from the files, and a day file
    that shrank below its cached boundary (rewrite) is re-read from zero for
    that day alone.

    @since 0.67.0 — task-2944 *)

type keeper_month = {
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
  cost_complete : bool;
  calls : int;
  failed : int;
  deferred : int;
  tool_ms : float;
}
(** Month totals for one Keeper. [input_tokens] is the resolved spend's
    reported input total (cache-inclusive, as the runtime reported it);
    [cache_read_tokens], [cache_creation_tokens], and [cache_hit_pct] stay
    [None] (serialized as [null]) whenever no resolved row reported cache
    telemetry. The JSON projection also carries the paired read/input totals
    used by [cache_hit_pct], so consumers aggregate those totals rather than
    averaging percentages. [cost_usd] sums reported amounts, and
    [cost_complete] is false when any resolved row lacks an authoritative
    cost observation; partial or unpriced spend is not a complete total. *)

type fleet = {
  turns_total : int;
  calls_per_turn : float;
  tool_s_per_turn : float;
  output_tokens_per_turn : float;
  input_tokens_per_turn : float;
  cost_usd_per_turn : float;
  cost_complete : bool;
  cache_hit_pct : float option;
}
(** Run-weighted fleet row: totals divided by the fleet's total turns.
    [cache_hit_pct] is weighted over rows reporting cache reads and stays
    [None] when unreported. *)

type window_kind =
  | Month_mtd
  | Month_complete
[@@deriving enumerate]
(** Whether a month view spans the current in-progress UTC calendar month
    ([Month_mtd], serialized as ["month_mtd"]) or a completed past month
    ([Month_complete], serialized as ["month_complete"]). *)

val window_kind_to_string : window_kind -> string

type month_view = {
  month : string;  (** ["YYYY-MM"], as requested. *)
  generated_at : float;  (** Unix time of the aggregation that answered. *)
  days_covered : int;  (** Days of the month with at least one row. *)
  keepers : keeper_month list;  (** Sorted by keeper name. *)
  fleet : fleet;
}

val window_kind_of_view : month_view -> window_kind
(** Whether the view spans the in-progress month or a completed one, judged
    at the view's own [generated_at], as [month_view_to_json] writes it. *)

val valid_month : string -> bool
(** Whether a string has the ["YYYY-MM"] calendar month shape ([01..12]). *)

val month_of_unix_time : float -> string
(** The UTC calendar month of a Unix time, as ["YYYY-MM"]. The REST route
    answers this month of the server's clock when no month is asked, and the
    GraphQL field always does. *)

val read_month : masc_root:string -> month:string -> (month_view, string) result
(** Aggregate the requested month, reusing and updating the boundary cache.
    An invalid month string is an [Error]. A missing ledger is an empty
    month, not an error: the view then carries zero totals.

    Calls take turns. A call from an Eio fiber waits for its turn as a fiber,
    so the other fibers of its domain keep running; a call from outside Eio
    blocks its thread. *)

val month_view_to_json :
  ?registered_keepers:string list ->
  ?active_only:bool ->
  month_view ->
  Yojson.Safe.t
(** The wire/cache projection of a month view. The response schema is
    ["masc.keeper-efficiency/v1"]; the TUI decoder consumes the same shape.
    When [registered_keepers] is provided, each keeper row carries
    [registered : bool] (whether it is in the active roster vs historical/retired);
    when [active_only] is [true] alongside [registered_keepers], unregistered
    rows are filtered out and [fleet] is recomputed over active rows. *)

module Gateway_spend : sig
  type row =
    { keeper : string
    ; billing_source : string option
      (** The gateway's own label, as the ledger row wrote it. [None] when a
          row carried spend but no label. *)
    ; requests : int
      (** [per_request] rows that carried any gateway spend. *)
    ; requests_with_allowance : int
      (** The rows among [requests] that carried an allowance. What a label
          is expected to report is the reader's call; this module counts. *)
    ; allowance_usd : float
      (** Sum of the allowance those rows reported. *)
    }

  type window =
    { first_day : string  (** ["YYYY-MM-DD"], the oldest UTC day asked for. *)
    ; last_day : string  (** The newest UTC day asked for. *)
    ; days_with_rows : int
      (** Days of the window that carried gateway spend. *)
    ; rows : row list  (** Sorted by Keeper, then label. *)
    }
end

val read_gateway_spend_window :
  masc_root:string -> now:float -> days:int -> (Gateway_spend.window, string) result
(** The gateway-reported spend per Keeper and billing label over the [days]
    UTC calendar days that end with the day [now] falls in. [days] below 1 or
    a non-finite [now] is an [Error]. A missing ledger is an empty window.

    It reads the months the window touches through the same per-day boundary
    cache as {!read_month}, so a closed day is not read again. The caller
    chooses [days]; nothing here fixes a window length or bounds it, so a
    caller that takes [days] from outside bounds it first. *)

val cache_path : masc_root:string -> month:string -> (string, string) result
(** Where the month's boundary cache lives. Exposed for tooling that wants
    to inspect or precompute it; [read_month] needs no help from it. *)

val cache_dirname : string
(** The cache directory below [<base>/.masc]. *)
