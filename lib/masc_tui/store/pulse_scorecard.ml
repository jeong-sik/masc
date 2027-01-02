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
  docker_count : int;
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  active_goals_count : int Observed.t;
  verdicts_24h : (int * int) Observed.t;
  candle_circulating_milli : string option;
}

let empty_scorecard : Wire_dashboard_shell.daily_scorecard =
  {
    tasks_done_24h = Observed.unreported;
    tasks_done_total = Observed.unreported;
    tasks_in_progress = Observed.unreported;
    tasks_claimed = Observed.unreported;
    tasks_awaiting_verification = Observed.unreported;
    tasks_todo = Observed.unreported;
    tasks_cancelled = Observed.unreported;
    verifications_passed_24h = Observed.unreported;
    verifications_rejected_24h = Observed.unreported;
    board_posts_24h = Observed.unreported;
    turns_24h = Observed.unreported;
    turns_coverage = Observed.unreported;
    cost_24h_usd = Observed.unreported;
  }

let or_observed primary fallback =
  if Observed.is_value primary then primary else fallback

let effective_scorecard m : Wire_dashboard_shell.daily_scorecard =
  let base, obs_at =
    match m.Model.fleet.shell with
    | Observed.Value { data; observed_at; _ } ->
        let raw =
          match m.Model.fleet.raw_shell_scorecard with
          | Some r -> r
          | None -> data.scorecard_24h
        in
        (raw, observed_at)
    | Observed.Loading _ | Observed.Absent | Observed.Unreported | Observed.Failed _ ->
        (empty_scorecard, Clock.Mono.zero)
  in
  let backlog_opt = Work_store.effective_task_counts m.Model.work in
  let from_backlog f =
    match backlog_opt with
    | Some c -> Observed.known ~observed_at:obs_at (f c)
    | None -> Observed.unreported
  in
  let from_shell field =
    let shell = m.Model.fleet.shell in
    match field with
    | Observed.Value { data; _ } when Observed.is_stale shell -> Observed.map (fun _ -> data) shell
    | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Failed _ | Observed.Unreported ->
        Observed.bind shell (fun _ -> field)
  in
  let turns_24h = from_shell base.turns_24h in
  let turns_coverage = from_shell base.turns_coverage in
  let spend_from_rt = Runtime_spend_store.effective_spend_24h_usd m.Model.runtime in
  let board_posts_24h = from_shell base.board_posts_24h in
  {
    tasks_done_24h = base.tasks_done_24h;
    tasks_done_total =
      or_observed base.tasks_done_total
        (from_backlog (fun c -> c.Wire_planning.done_total));
    tasks_in_progress =
      or_observed base.tasks_in_progress
        (from_backlog (fun c -> c.Wire_planning.in_progress));
    tasks_claimed =
      or_observed base.tasks_claimed
        (from_backlog (fun c -> c.Wire_planning.claimed));
    tasks_awaiting_verification =
      or_observed base.tasks_awaiting_verification
        (from_backlog (fun c -> c.Wire_planning.awaiting_verification));
    tasks_todo =
      or_observed base.tasks_todo (from_backlog (fun c -> c.Wire_planning.todo));
    tasks_cancelled =
      or_observed base.tasks_cancelled
        (from_backlog (fun c -> c.Wire_planning.cancelled));
    verifications_passed_24h = base.verifications_passed_24h;
    verifications_rejected_24h = base.verifications_rejected_24h;
    board_posts_24h;
    turns_24h;
    turns_coverage;
    cost_24h_usd = or_observed base.cost_24h_usd spend_from_rt;
  }

(* Keepers by where they run. Every Keeper has to name a sandbox, so a list
   that counts none has read no Keeper's settings. The roster still knows the
   sandbox a Keeper had last. *)
let sandbox_counts m =
  match Infra_store.sandbox_snapshot m.Model.infra with
  | Some { microvm_declared; ssh_keepers_count; ssh_unbound_keepers_count;
           docker_keepers_count; _ }
    when microvm_declared + ssh_keepers_count + ssh_unbound_keepers_count
         + docker_keepers_count > 0 ->
      ( microvm_declared,
        ssh_keepers_count + ssh_unbound_keepers_count,
        docker_keepers_count )
  | Some _ | None -> Fleet_roster.fleet_infra_counts m.Model.fleet

let pulse_hero_metrics m =
  let sc = effective_scorecard m in
  let health =
    Fleet_roster.fleet_health_counts
      (Option.value ~default:[] (Observed.to_option m.Model.fleet.keepers))
  in
  let running_keepers, total_keepers =
    match Observed.to_option m.Model.fleet.fleet_reading with
    | _ when health.total > 0 -> (health.active, health.total)
    | Some reading -> (reading.running_count, reading.executable_count)
    | None -> (0, 0)
  in
  let daily = Runtime_tools_store.daily_tool_usage m.Model.runtime in
  let tool_calls_24h = Observed.map (fun (s : Wire_tool_series.summary) -> s.total_calls) daily in
  let from_daily f =
    Observed.bind daily (fun summary ->
      match f summary with
      | None -> Observed.unreported
      | Some value -> Observed.map (fun _ -> value) daily)
  in
  let tool_error_rate_pct =
    from_daily (fun s ->
      Wire_tool_series.failure_percent ~calls:s.total_calls ~failures:s.total_failures
        ~deferred:s.total_deferred)
  in
  let p95_latency_ms = from_daily (fun s -> s.p95_ms) in
  let microvm_count, ssh_count, docker_count = sandbox_counts m in
  let active_goals_count = Work_store.pulse_active_goal_count m.Model.work in
  let spend = Runtime_spend_store.effective_spend_24h_usd m.Model.runtime in
  let candle_circulating_milli =
    match Observed.to_option m.Model.work.candle_ledger with
    | Some l -> Some l.circulating_milli
    | None -> (
        match m.Model.fleet.candle_summary_fallback with
        | Some (Wire_keepers_roster.Candle_ready supply) -> Some supply.circulating_milli
        | Some (Wire_keepers_roster.Candle_off | Wire_keepers_roster.Candle_disabled _) | None ->
            None)
  in
  {
    running_keepers;
    total_keepers;
    failing_keepers = health.failing;
    turns_24h = sc.turns_24h;
    turns_coverage = sc.turns_coverage;
    tool_calls_24h;
    tool_error_rate_pct;
    p95_latency_ms;
    cache_hit_pct = Runtime_spend_store.effective_cache_hit_pct m.Model.runtime;
    spend_24h_usd = or_observed spend sc.cost_24h_usd;
    microvm_count;
    ssh_count;
    docker_count;
    tasks_done_24h = sc.tasks_done_24h;
    tasks_done_total = sc.tasks_done_total;
    tasks_in_progress = sc.tasks_in_progress;
    active_goals_count;
    verdicts_24h =
      Observed.bind sc.verifications_passed_24h (fun passed ->
          Observed.map
            (fun rejected -> (passed, rejected))
            sc.verifications_rejected_24h);
    candle_circulating_milli;
  }

let sync_effective_scorecard m =
  let eff = effective_scorecard m in
  let fleet = Fleet_turns.enrich_scorecard (fun _ -> eff) m.Model.fleet in
  { m with Model.fleet }

type reliability_tier_kind =
  | Tier_official_external
  | Tier_internal_smoke

let equal_reliability_tier_kind a b =
  match (a, b) with
  | Tier_official_external, Tier_official_external
  | Tier_internal_smoke, Tier_internal_smoke ->
      true
  | Tier_official_external, Tier_internal_smoke
  | Tier_internal_smoke, Tier_official_external ->
      false

let reliability_tier_label = function
  | Tier_official_external -> Say.make ~ko:"공식 외부" ~en:"Official External"
  | Tier_internal_smoke -> Say.make ~ko:"내부 스모크" ~en:"Internal Smoke"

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

let missing_glyph ~ascii =
  if ascii then Glyph.to_ascii_fallback Glyph.Missing_absent
  else Glyph.to_utf8 Glyph.Missing_absent

let format_reliability_rate ?(ascii = false) = function
  | None -> missing_glyph ~ascii
  | Some rate when Float.is_finite rate -> Printf.sprintf "%.1f%%" (rate *. 100.0)
  | Some _ -> missing_glyph ~ascii

let format_cohort_identity (c : reliability_cohort_row) =
  let clean = Text_util.sanitize_single_line in
  let suite = clean c.suite_id in
  let rev_part =
    match
      List.filter_map
        (fun r ->
          let s = clean r in
          if String.equal s "" then None else Some s)
        c.dataset_revisions
    with
    | [] -> ""
    | revs -> "@" ^ String.concat "," revs
  in
  let arm = clean c.arm in
  let settings = clean c.settings_id in
  let variant_part =
    let show_settings =
      (not (String.equal settings ""))
      && not (String.equal settings "unspecified")
    in
    match (String.equal arm "", show_settings) with
    | false, true -> Printf.sprintf " [%s/%s]" arm settings
    | false, false -> Printf.sprintf " [%s]" arm
    | true, true -> Printf.sprintf " [%s]" settings
    | true, false -> ""
  in
  Printf.sprintf "%s%s%s (k=%d)" suite rev_part variant_part c.k

let cohort_row_of_wire (c : Wire_reliability_scorecard.cohort) :
    reliability_cohort_row =
  {
    suite_id = c.suite_id;
    harness = c.harness;
    arm = c.arm;
    profile_kind = c.profile_kind;
    settings_id = c.settings_id;
    dataset_revisions = c.dataset_revisions;
    k = c.k;
    pass_at_1 = c.pass_at_1;
    pass_at_k = c.pass_at_k;
    pass_hat_k = c.pass_hat_k;
    episodes = c.episodes;
    scored_episodes = c.scored_episodes;
    unscored_episodes = c.unscored_episodes;
    passed = c.passed;
    run_pass_rate = c.run_pass_rate;
  }

let tier_summary_of_wire ~kind (tier : Wire_reliability_scorecard.tier) :
    reliability_tier_summary =
  {
    kind;
    suites_count = tier.suites_count;
    safety_measured = tier.safety_measured;
    safety_violations = tier.safety_violations;
    has_safety_violation = tier.safety_violations > 0;
    episodes = tier.episodes;
    scored_episodes = tier.scored_episodes;
    unscored_episodes = tier.unscored_episodes;
    passed = tier.passed;
    run_pass_rate = tier.run_pass_rate;
    cohorts = List.map cohort_row_of_wire tier.cohorts;
  }

let tier_view_of_opt ~kind = function
  | None -> Tier_absent kind
  | Some tier -> Tier_present (tier_summary_of_wire ~kind tier)

let tier_has_safety_violation = function
  | Tier_absent _ -> false
  | Tier_present summary -> summary.has_safety_violation

let reliability_scorecard_view (m : Model.t) : reliability_view =
  match m.Model.runtime.reliability_scorecard with
  | Observed.Loading _ -> Reliability_loading
  | Observed.Absent | Observed.Unreported -> Reliability_unreported
  | Observed.Failed f ->
      Reliability_failed { reason = f.reason; retryable = f.retryable }
  | Observed.Value { data = Wire_reliability_scorecard.Unavailable; _ } ->
      Reliability_unavailable
  | Observed.Value
      { data = Wire_reliability_scorecard.Available av; freshness; _ } ->
      let official_external =
        tier_view_of_opt ~kind:Tier_official_external av.official_external
      in
      let internal_smoke =
        tier_view_of_opt ~kind:Tier_internal_smoke av.internal_smoke
      in
      let has_any_safety_violation =
        tier_has_safety_violation official_external
        || tier_has_safety_violation internal_smoke
      in
      let stale =
        match freshness with Observed.Fresh -> false | Observed.Stale -> true
      in
      Reliability_available
        {
          view =
            {
              campaign_id = av.campaign_id;
              generated_at = av.generated_at;
              official_external;
              internal_smoke;
              has_any_safety_violation;
            };
          stale;
        }

let apply_reliability_scorecard ~observed_at scorecard (rt : Runtime_state.t) =
  {
    rt with
    reliability_scorecard =
      Observed.settle (Observed.answer ~observed_at scorecard)
        rt.reliability_scorecard;
  }
