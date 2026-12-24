(** The numbers at the top of Pulse, from the scorecard or from what the TUI has read itself. *)

open Masc_tui_core
open Masc_tui_protocol

type pulse_hero_metrics = {
  running_keepers : int;
  total_keepers : int;
  company_count : int;
  turns_24h : int Observed.t;
  tool_calls_24h : int Observed.t;
  tool_error_rate_pct : float Observed.t;
  p95_latency_ms : float Observed.t;
  cache_hit_pct : float Observed.t;
  spend_24h_usd : float Observed.t;
  microvm_count : int;
  ssh_count : int;
  docker_count : int;
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  active_goals_count : int;
  verifications_passed : int;
  verifications_rejected : int;
  verifications_awaiting : int;
  candle_circulating_milli : string option;
}

val effective_scorecard : Model.t -> Wire_dashboard_shell.daily_scorecard
(** Merge [fleet.shell.scorecard_24h] with authoritative live readings from
    [work.planning]/[backlog_counts], [work.verifications], [fleet.keepers]
    24h turn pulses, [runtime.models_metrics]/[runtime_metrics]/[keeper_costs],
    and [knowledge.board] so Pulse never falls back to [—] when live data exists. *)

val pulse_hero_metrics_with :
  ?company_count:int ->
  ?scorecard:Wire_dashboard_shell.daily_scorecard ->
  Model.t ->
  pulse_hero_metrics
(** Like {!pulse_hero_metrics}, reusing precomputed [company_count] and/or
    [scorecard] within the same frame to avoid redundant scans. *)

val pulse_hero_metrics : Model.t -> pulse_hero_metrics
(** Single authoritative selector for the Pulse 4-KPI Hero Band & 24h Daily
    Scorecard. *)

val sync_effective_scorecard : now:Clock.Mono.t -> Model.t -> Model.t
(** Project {!effective_scorecard} back onto [fleet.shell.scorecard_24h] when
    shell is loaded so Pulse views read consistent metrics. *)
