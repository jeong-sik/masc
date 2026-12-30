(** Cost and usage: spend by Keeper and by company, cache hits, and the token and call series. *)

open Masc_tui_core
open Masc_tui_protocol

type velocity_series_kind =
  | Velocity_tokens of (float * float * float) list
      (** [(ts_start, inclusive_input_tok, output_tok)] chronological buckets *)
  | Velocity_calls_and_spend of (float * float * float option) list
      (** [(ts_start, entry_count, total_cost_usd)] chronological buckets.
          Missing cost is [None]; the bucket and call count remain present. *)
  | Velocity_tool_calls_and_p95 of Wire_tool_series.bucket list
      (** Retain idle intervals without inventing a latency. *)
  | Velocity_empty

type keeper_spend_row = {
  keeper : string;
  company : string;
  calls : int option;
  turns : int option;
  cost_linked_to_turns : bool;
  partial_cost : bool;
  cache_paired_read_tokens : int option;
  cache_paired_input_tokens : int option;
  cache_hit_pct : float Observed.t;
  cost_usd : float option;
}

type company_spend_group = {
  company : string;
  total_cost_usd : float option;
  calls : int option;
  turns : int option;
  cost_linked_to_turns : bool;
  partial_cost : bool;
  members : keeper_spend_row list;
}

val apply_keeper_costs :
  observed_at:Clock.Mono.t -> Wire_keeper_costs.keeper_costs_window -> Runtime_state.t -> Runtime_state.t

val apply_efficiency :
  observed_at:Clock.Mono.t -> Wire_keeper_efficiency.efficiency_month -> Runtime_state.t -> Runtime_state.t

val apply_models_metrics :
  observed_at:Clock.Mono.t -> Wire_model_metrics.models_metrics_snapshot -> Runtime_state.t -> Runtime_state.t

val apply_runtime_metrics :
  observed_at:Clock.Mono.t -> Wire_runtime_metrics.runtime_metrics_snapshot -> Runtime_state.t -> Runtime_state.t

val apply_runtime_resolved :
  observed_at:Clock.Mono.t -> Wire_runtime_resolved.runtime_resolved_snapshot -> Runtime_state.t -> Runtime_state.t

val map_models : (Models_store.t -> Models_store.t) -> Runtime_state.t -> Runtime_state.t

val effective_cache_hit_pct : Runtime_state.t -> float Observed.t
(** The fleet's prompt cache hit % of the last 24 hours. Prefer fresh
    readings, then [runtime_metrics] over [models_metrics] on a tie.
    [Observed.unreported] when neither has a figure, as on an idle day. *)

type spend_24h_source =
  | Spend_models_24h
  | Spend_runtimes_24h
  | Spend_keeper_turns_24h
  | Spend_unreported

type spend_24h_breakdown = {
  source : spend_24h_source;
  total_usd : float Observed.t;
  keeper_attributed_usd : float Observed.t;
}

type spend_table_window =
  | Spend_window_mtd of { month : string; days_covered : int }
  | Spend_window_month_complete of { month : string; days_covered : int }
  | Spend_window_rolling of { window_minutes : int }
  | Spend_window_none

val effective_spend_24h_usd : Runtime_state.t -> float Observed.t
(** The selected 24-hour measurement, in the same order as [spend_24h_breakdown]. *)

val spend_24h_breakdown : Runtime_state.t -> spend_24h_breakdown
(** Prefer the 24-hour model costs, then attributed runtime costs and
    finally complete Keeper records. These sources can describe different
    sets of requests. A difference cannot identify the spender. *)

val keeper_spend_table_window : Runtime_state.t -> spend_table_window
(** Authoritative time-window provenance of {!keeper_spend_rows} so monthly MTD
    ([Query.keeperEfficiency]) is never mislabeled as 24h. *)

type monthly_tool_coverage = {
  recorded_calls : int;
  measured_durations : int;
  missing_durations : int;
  invalid_durations : int;
  duration_overflow : bool;
}

val monthly_duration_notice : Runtime_state.t -> monthly_tool_coverage option
(** When the monthly spend table needs a duration notice, the coverage
    of readable calls in the entire selected month. A malformed
    time differs from an unreported one. Unreadable rows are counted apart. *)

val tool_series_totals : Runtime_state.t -> (int * int * float option) option
(** The reported daily call count, failures and whole-window p95. *)

val cache_hit_series_24h : Runtime_state.t -> (float * float option) list
(** Chronological hourly [(ts_start, cache_hit_pct)] series from the
    snapshot selected for {!effective_cache_hit_pct}. Missing hours are
    never filled from another population. *)

val velocity_series_24h : Runtime_state.t -> velocity_series_kind
(** Chronological 24h dual-inverted throughput series for [Efficiency & Spend]:
    prefers real hourly input/output tokens when present, falling back cleanly
    to hourly calls & USD spend from [models_metrics], then hourly tool calls &
    p95 latency from {!Runtime_tools_store.daily_tool_usage}. *)

val sync_keeper_companies : Wire_keepers_roster.keeper_summary list -> Runtime_state.t -> Runtime_state.t
(** Sync keeper -> resolved company lookup table from the authoritative fleet
    roster so Efficiency & Spend grouping matches Keepers & Pulse. *)

val keeper_costs_24h_assoc : Runtime_state.t -> Keeper_companies.daily_costs
(** Preserve freshness, incomplete readings and explicit no-turn rows.
    Only a window of exactly 24 hours can contribute. *)

val keeper_cost_usd : keeper:string -> Runtime_state.t -> float Observed.t
(** A Keeper's complete cost in the selected window. Incomplete amounts
    are unreported. Missing rows and read failures stay distinct. *)

val keeper_cost_24h_usd : keeper:string -> Runtime_state.t -> float Observed.t
(** As [keeper_cost_usd], restricted to the window named by the daily column. *)

val keeper_tokens : keeper:string -> Runtime_state.t -> int Observed.t
(** The keeper's [total_tokens] over the [keeper_costs] window, under the
    same rule as [keeper_cost_usd]. *)

val window_label : window_minutes:int -> string
(** Hours for whole hours, minutes for other durations. *)

val keeper_costs_window_label : Runtime_state.t -> string option
(** The loaded [keeper_costs] duration. [None] before the
    response arrives. *)

val keeper_spend_rows : Runtime_state.t -> keeper_spend_row list
(** [partial_cost] marks a known monthly subtotal. It can contribute to
    another subtotal but never to a per-turn rate. The monthly report takes precedence, including a reported empty month.
    Only the rolling window is used when no monthly answer is available.
    A rolling turn sample carries no tool-call count. *)

val cache_hit_pct_of_spend_rows : keeper_spend_row list -> float option
(** Sum only paired cache-read and inclusive-input tokens before dividing.
    No pair or an overflowing sum leaves the group unmeasured. *)

val grouped_keeper_spend_rows : Runtime_state.t -> company_spend_group list
(** Canonical SSOT company-grouped Efficiency & Spend rows: companies sorted by
    total USD desc then company name asc; members inside each company sorted by
    USD desc then calls desc then keeper name asc. *)

val keeper_spend_display_rows : Runtime_state.t -> keeper_spend_row list
(** Flattened visual display order of {!grouped_keeper_spend_rows}, shared by
    both [Runtime_efficiency_view.render] and [move_selection]. *)

val selected_keeper_spend_row : Runtime_state.t -> keeper_spend_row option
(** Currently selected keeper row in {!keeper_spend_display_rows}. *)

val cost_per_turn : linked:bool -> cost_usd:float option -> turns:int option -> float option
(** Cost divided by the number of reported turns, when both are available
    and at least one turn was observed. Manual charges lack a turn. *)
