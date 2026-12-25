(** The numbers at the top of Pulse, from the scorecard or from what the TUI has read itself. *)

open Masc_tui_core
open Masc_tui_protocol

type pulse_hero_metrics = {
  running_keepers : int;
  total_keepers : int;
  failing_keepers : int;
  turns_24h : int Observed.t;
  tool_calls_24h : int Observed.t;
  tool_error_rate_pct : float Observed.t;
  p95_latency_ms : float Observed.t;
  cache_hit_pct : float Observed.t;
  spend_24h_usd : float Observed.t;
  microvm_count : int;
  ssh_count : int;
      (** With the Keepers whose endpoint the server could not find. *)
  docker_count : int;
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  active_goals_count : int;
  verdicts_24h : (int * int) Observed.t;  (** Passed and rejected. *)
  candle_circulating_milli : string option;
}

val effective_scorecard : Model.t -> Wire_dashboard_shell.daily_scorecard
(** Merge [fleet.shell.scorecard_24h] with authoritative live readings from
    [work.planning]/[backlog_counts], [work.verifications], [fleet.keepers]
    24h turn pulses, [runtime.models_metrics]/[runtime_metrics]/[keeper_costs],
    and [knowledge.board] so Pulse never falls back to [—] when live data exists. *)

val pulse_hero_metrics : Model.t -> pulse_hero_metrics
(** The numbers of the band across the top of Pulse that more than one reading
    can answer, each from the reading that has it. A screen draws one that is
    missing here as missing. *)

val sync_effective_scorecard : now:Clock.Mono.t -> Model.t -> Model.t
(** Project {!effective_scorecard} back onto [fleet.shell.scorecard_24h] when
    shell is loaded so Pulse views read consistent metrics. *)
