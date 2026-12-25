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
  docker_count : int;
  tasks_done_24h : int Observed.t;
  tasks_done_total : int Observed.t;
  tasks_in_progress : int Observed.t;
  active_goals_count : int;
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
  let turns_24h =
    let shell_turns = Observed.bind m.Model.fleet.shell (fun _ -> base.turns_24h) in
    if Observed.is_value shell_turns then shell_turns
    else
      match
        Fleet_roster.total_turns_24h ~now_unix:m.Model.freshness.Model.last_wall_unix m.Model.fleet
      with
      | Some n -> Observed.known ~observed_at:obs_at n
      | None -> shell_turns
  in
  let spend_from_rt = Runtime_spend_store.effective_spend_24h_usd m.Model.runtime in
  let board_posts_fb =
    match Observed.to_option m.Model.knowledge.board with
    | None -> Observed.unreported
    | Some feed ->
        let now_u = m.Model.freshness.Model.last_wall_unix in
        let n =
          if now_u > 0.0 then
            List.fold_left
              (fun acc (p : Wire_board.board_post) ->
                if p.is_signal && p.created_at_unix >= now_u -. 86400.0 then
                  acc + 1
                else acc)
              0 feed.posts
          else
            List.fold_left
              (fun acc (p : Wire_board.board_post) ->
                if p.is_signal then acc + 1 else acc)
              0 feed.posts
        in
        Observed.known ~observed_at:obs_at n
  in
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
    board_posts_24h = or_observed base.board_posts_24h board_posts_fb;
    turns_24h;
    cost_24h_usd = or_observed base.cost_24h_usd spend_from_rt;
  }

(* The server still sends a snapshot when it could not place every Keeper: one
   on an SSH endpoint it does not know, or one whose settings it could not
   read, is in none of the three counts. *)
let leaves_a_keeper_out (sb : Wire_infra.sandboxes_snapshot) =
  sb.ssh_unbound_keepers_count > 0
  || List.exists
       (fun (reason : Wire_infra.unobserved_reason) ->
         String.starts_with ~prefix:"keeper:" reason.scope)
       sb.unobserved_reasons

(* Three zeros mean that no Keeper has a sandbox only when none is left out.
   Otherwise the profiles in the roster say more. *)
let sandbox_counts m =
  match Infra_store.sandbox_snapshot m.Model.infra with
  | Some sb
    when sb.microvm_declared + sb.ssh_keepers_count + sb.docker_keepers_count > 0
         || not (leaves_a_keeper_out sb) ->
      (sb.microvm_declared, sb.ssh_keepers_count, sb.docker_keepers_count)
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
  let active_goals_count =
    List.fold_left
      (fun acc (g : Wire_goals.goal) ->
        match g.phase with
        | Wire_goals.Executing | Wire_goals.Verifying
        | Wire_goals.Awaiting_confirmation ->
            acc + 1
        | Wire_goals.Completed | Wire_goals.Dropped | Wire_goals.Paused _
        | Wire_goals.Blocked _ ->
            acc)
      0 (Work_store.goals m.Model.work)
  in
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

let sync_effective_scorecard ~now:_ m =
  let eff = effective_scorecard m in
  let fleet = Fleet_turns.enrich_scorecard (fun _ -> eff) m.Model.fleet in
  { m with Model.fleet }
