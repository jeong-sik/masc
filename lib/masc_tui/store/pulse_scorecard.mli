(** The numbers at the top of Pulse, from the scorecard or from what the TUI has read itself. *)

open Masc_tui_core
open Masc_tui_protocol

type pulse_hero_metrics = {
  running_keepers : int;
  total_keepers : int;
  failing_keepers : int;
  turns_24h : int Observed.t;
  turns_coverage : Wire_dashboard_shell.turn_coverage Observed.t;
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
  active_goals_count : int Observed.t;
  verdicts_24h : (int * int) Observed.t;  (** Passed and rejected. *)
  candle_circulating_milli : string option;
}

val effective_scorecard : Model.t -> Wire_dashboard_shell.daily_scorecard
(** Use the shell's Board count and turn coverage, including their read
    state. Feed pages and roster rows cannot answer either full window. Supplement current Task counts
    and spend from the corresponding live readings. *)

val pulse_hero_metrics : Model.t -> pulse_hero_metrics
(** The numbers of the band across the top of Pulse that more than one reading
    can answer, each from the reading that has it. A screen draws one that is
    missing here as missing. *)

val sync_effective_scorecard : Model.t -> Model.t
(** Project {!effective_scorecard} back onto [fleet.shell.scorecard_24h] when
    shell is loaded so Pulse views read consistent metrics. *)

(** {1 Reliability Scorecard ([Query.reliabilityScorecard])}

    Strictly separates [Tier_official_external] and [Tier_internal_smoke]
    without ever blending, summing, or averaging metrics across tiers.
    [None] rates and [UNAVAILABLE] payloads remain explicit and are never
    collapsed to [0%]. *)

type reliability_tier_kind =
  | Tier_official_external
  | Tier_internal_smoke

val equal_reliability_tier_kind :
  reliability_tier_kind -> reliability_tier_kind -> bool

val reliability_tier_label : reliability_tier_kind -> Say.t

type reliability_cohort_row = {
  suite_id : string;
  harness : string;
  arm : string;
  profile_kind : string;
  settings_id : string;
  dataset_revisions : string list;
  k : int;
  pass_at_1 : float option;
  pass_at_k : float option;
  pass_hat_k : float option;
  episodes : int;
  scored_episodes : int;
  unscored_episodes : int;
  passed : int;
  run_pass_rate : float option;
}

type reliability_tier_summary = {
  kind : reliability_tier_kind;
  suites_count : int;
  safety_measured : int;
  safety_violations : int;
  has_safety_violation : bool;
  episodes : int;
  scored_episodes : int;
  unscored_episodes : int;
  passed : int;
  run_pass_rate : float option;
  cohorts : reliability_cohort_row list;
}

type reliability_tier_view =
  | Tier_present of reliability_tier_summary
  | Tier_absent of reliability_tier_kind

type available_reliability_view = {
  campaign_id : string option;
  generated_at : string option;
  official_external : reliability_tier_view;
  internal_smoke : reliability_tier_view;
  has_any_safety_violation : bool;
}

type reliability_view =
  | Reliability_loading
  | Reliability_unreported
  | Reliability_failed of {
      reason : string;
      retryable : bool;
    }
  | Reliability_unavailable
  | Reliability_available of {
      view : available_reliability_view;
      stale : bool;
    }

val format_reliability_rate : ?ascii:bool -> float option -> string
(** Format a probability in [[0.0, 1.0]] as ["%.1f%%"], or the explicit
    missing glyph (["—"] in UTF-8, ["-"] in ASCII) when [None]. Never renders
    missing rates as ["0%"] or ["0.0%"]. *)

val format_cohort_identity : reliability_cohort_row -> string
(** Format a cohort's distinguishing identity ([suite_id], optional
    [@dataset_revisions], arm/settings variant, and [k]) so separate cohorts
    for the same [suite_id] and [k] across different dataset revisions remain
    distinguishable. *)

val tier_summary_of_wire :
  kind:reliability_tier_kind ->
  Wire_reliability_scorecard.tier ->
  reliability_tier_summary

val reliability_scorecard_view : Model.t -> reliability_view
(** Project [model.runtime.reliability_scorecard] into a render-ready view with
    strictly separated official-external and internal-smoke tiers. *)

val apply_reliability_scorecard :
  observed_at:Clock.Mono.t ->
  Wire_reliability_scorecard.scorecard ->
  Runtime_state.t ->
  Runtime_state.t
(** Settle a decoded [Query.reliabilityScorecard] answer onto [Runtime_state.t]. *)
