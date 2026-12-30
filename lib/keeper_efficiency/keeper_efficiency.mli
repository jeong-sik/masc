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
      Multiple claims of an automatic inference key in the visible month
      are excluded together. Distinct attempt readings still add up.
      Raw observations ([per_request], [turn_total],
      [conversation_cumulative]) repeat spend and are not summed.
      The one exception is the gateway-reported spend a [per_request] row
      carries ({!Gateway_spend_fields}): it exists on that row and no other,
      so adding it repeats nothing. It is summed apart, by
      {!read_gateway_spend_window}, and never enters a [keeper_month].
    - [calls]/[failed]/[deferred]/[unsettled]/[malformed]: [tool_call] rows
      classified by the same recorded outcome as the detail view.

    [Keeper_efficiency_ledgers] keeps what it has counted, so a read takes
    only the rows added since the one before it.

    @since 0.67.0 — task-2944 *)

type keeper_month = Keeper_efficiency_day.keeper_totals = {
  keeper : string;
  turns : int;
  input_tokens : int;
  output_tokens : int;
  cache_read_tokens : int option;
  cache_creation_tokens : int option;
  cache_paired_read_tokens : int;
  cache_paired_input_tokens : int;
  cache_pair_overflow : bool;
  cache_hit_pct : float option;
  cost_usd : float;
  cost_observation : Keeper_efficiency_day.cost_observation;
  cost_complete : bool;
  usage_coverage : Keeper_efficiency_day.usage_coverage;
  calls : int;
  failed : int;
  deferred : int;
  unsettled : int;
  malformed : int;
  tool_timing : Keeper_efficiency_day.tool_timing;
  tool_rows_complete : bool;
}
(** Month totals for one Keeper. [input_tokens] is the resolved spend's
    reported input total (cache-inclusive, as the runtime reported it);
    [cache_read_tokens], [cache_creation_tokens], and [cache_hit_pct] stay
    [None] whenever no resolved row reported cache telemetry. The paired
    read/input totals behind [cache_hit_pct] are here so readers aggregate
    those totals. On overflow [cache_pair_overflow] stays set, the paired
    totals contribute no sample and [cache_hit_pct] is absent.
    [cost_usd] sums only charges with
    consistent evidence, and [cost_complete] is false when any resolved row lacks an
    authoritative cost observation; partial or unpriced spend is not a
    complete total. A day that observed a turn without any resolved
    amount for that turn cannot establish complete spend. A Keeper with only
    tool rows has no evidence of either price or token totals. [usage_coverage]
    describes the input and output subtotals separately. A later settlement
    of that same daily turn fills the gap in either arrival order. *)

val cost_subtotal_usd : keeper_month -> float option
(** A representable subtotal of observed charges. It may be zero even
    when the month is incomplete. No observations or overflow give [None]. *)

val tool_ms : keeper_month -> float option
(** Sum of tool durations only when the row set and durations are complete. *)

type fleet = {
  turns_total : int;
  calls_per_turn : float option;
  tool_s_per_turn : float option;
  output_tokens_per_turn : float option;
  input_tokens_per_turn : float option;
  cost_usd_per_turn : float option;
  cost_complete : bool;
  cache_hit_pct : float option;
}
(** Run-weighted fleet row. Rates require a positive observed denominator
    and readable source rows. Cost and tool duration also require complete
    measurement of their respective amounts. Missing token counts withhold
    their own rate. A raw-only turn or a charge outside any named turn
    withholds all three spend rates. The amount of a valid manual charge
    still contributes to the monthly subtotal.
    [cache_hit_pct] is weighted over rows reporting cache reads and stays
    [None] when unreported. *)

type window_kind =
  | Month_mtd
  | Month_complete
[@@deriving enumerate]
(** Whether a month view spans the current in-progress UTC calendar month
    ([Month_mtd]) or a completed past month ([Month_complete]). *)

type month_view = {
  month : string;  (** ["YYYY-MM"], as requested. *)
  generated_at : float;  (** Unix time of the aggregation that answered. *)
  days_covered : int;  (** Days of the month with at least one row. *)
  cost_coverage : Keeper_efficiency_day.cost_coverage;
  cost_fields_complete : bool;
  tool_rows_rejected : int;
  cost_rows_conflicting : int;  (** Decoded automatic rows sharing a visible settlement key. *)
  keepers : keeper_month list;  (** Sorted by keeper name. *)
  fleet : fleet;
}

val window_kind_of_view : month_view -> window_kind
(** Whether the view spans the in-progress month or a completed one, judged
    at the view's own [generated_at]. *)

val month_of_unix_time : float -> string
(** The UTC calendar month of a Unix time, as ["YYYY-MM"].
    [Query.keeperEfficiency] answers this month of the server's clock. *)

val read_month : masc_root:string -> month:string -> (month_view, string) result
(** Add up the requested month (["YYYY-MM"]); any other string is an [Error].
    A missing ledger is an empty month, not an error: the view then carries
    zero totals.

    Calls take turns. A call from an Eio fiber waits for its turn as a fiber,
    so the other fibers of its domain keep running; a call from outside Eio
    blocks its thread. *)

val read_month_for_reader :
  reads_keeper:(string -> bool) ->
  masc_root:string ->
  month:string ->
  (month_view, string) result
(** As {!read_month}, keeping only Keepers admitted by [reads_keeper]. Both
    [days_covered] and [fleet] use visible Keepers. Rejected costs with a
    known owner follow that same filter. A line with no owner can affect
    the entire period's completeness, never a Keeper's attributed spend. *)

module Gateway_spend : sig
  type row = Keeper_efficiency_day.gateway_row =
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

    It reads the months the window touches as {!read_month} does. The caller
    chooses [days]; nothing here fixes a window length or bounds it, so a
    caller that takes [days] from outside bounds it first. *)

val read_gateway_spend_window_for_reader :
  reads_keeper:(string -> bool) ->
  masc_root:string ->
  now:float ->
  days:int ->
  (Gateway_spend.window, string) result
(** As {!read_gateway_spend_window}, keeping only rows for Keepers admitted by
    [reads_keeper]. [days_with_rows] counts only days carrying visible rows. *)

val cache_dirname : string
(** The directory below [<base>/.masc] that holds the counted months. *)
