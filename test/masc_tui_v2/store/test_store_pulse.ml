open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_nav_fix2_pulse_company_row_stepping () =
  let ks =
    [
      grouped_keeper ~group:"org-alpha" "alpha-1";
      grouped_keeper ~group:"org-alpha" "alpha-2";
      grouped_keeper ~group:"org-alpha" "alpha-3";
      grouped_keeper ~group:"org-beta" "beta-1";
      grouped_keeper ~group:"org-beta" "beta-2";
      grouped_keeper ~group:"org-gamma" "gamma-1";
      grouped_keeper ~group:"org-gamma" "gamma-2";
    ]
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = m0.epoch; reply = roster_reply (Ok (roster_of ks)) })
  in
  (* Select 3rd keeper inside org-alpha, switch to Pulse, press Down -> must land on org-beta lead *)
  let m_pulse =
    {
      m1 with
      nav = { m1.nav with workspace = Nav.Pulse };
      fleet = Fleet_roster.select_keeper "alpha-3" m1.fleet;
    }
  in
  let m_d1, _ =
    Update.step ~now:t1 m_pulse (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check (option string))
    "Pulse Down from org-alpha member jumps strictly 1 company to beta-1"
    (Some "beta-1") m_d1.fleet.selected_keeper;
  let m_d2, _ =
    Update.step ~now:t1 m_d1 (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check (option string))
    "Pulse second Down jumps strictly 1 company to gamma-1" (Some "gamma-1")
    m_d2.fleet.selected_keeper;
  let m_u1, _ =
    Update.step ~now:t2 m_d2 (Msg.Key_event (key Keymap.Input.Up))
  in
  Alcotest.(check (option string))
    "Pulse Up jumps strictly 1 company back to beta-1" (Some "beta-1")
    m_u1.fleet.selected_keeper;
  let m_u2, _ =
    Update.step ~now:t2 m_u1 (Msg.Key_event (key Keymap.Input.Up))
  in
  Alcotest.(check (option string))
    "Pulse second Up jumps strictly 1 company back to alpha-1" (Some "alpha-1")
    m_u2.fleet.selected_keeper

let test_nav_fix3_runtime_efficiency_company_grouped_display_order () =
  let ks =
    [
      grouped_keeper ~group:"co-high" "high-1";
      grouped_keeper ~group:"co-high" "high-2";
      grouped_keeper ~group:"co-mid" "mid-1";
      grouped_keeper ~group:"co-mid" "mid-2";
      grouped_keeper ~group:"co-tie" "tie-1";
    ]
  in
  let mk_eff keeper cost_usd calls : Wire_keeper_efficiency.keeper_efficiency_row =
    {
      keeper;
      turns = 10;
      input_tokens = 10000;
      cache_read_tokens = Observed.known ~observed_at:t0 8000;
      cache_paired_read_tokens = Some 8000;
      cache_paired_input_tokens = Some 10000;
      cache_creation_tokens = Observed.known ~observed_at:t0 0;
      output_tokens = 500;
      cache_hit_pct = Observed.known ~observed_at:t0 80.0;
      cost_subtotal_usd = Some cost_usd;
      cost_complete = true; raw_only_turns = 0; manual_rows = 0;
      calls;
      failed = 0;
      deferred = 0;
      tool_timing =
        { measured = calls; missing = 0; invalid = 0; overflowed = false;
          subtotal_ms = Some 120.0; rows_complete = true; total_ms = Some 120.0 };
    }
  in
  (* Global USD sort would interleave companies: high-1(10), mid-1(8), tie-1(5), high-2(2), mid-2(1).
     Canonical grouped sort MUST order companies by total USD desc:
       co-high ($12): high-1, high-2
       co-mid  ($9):  mid-1, mid-2
       co-tie  ($5):  tie-1 *)
  let eff : Wire_keeper_efficiency.efficiency_month =
    {
      month = "2026-11";
      window_kind = Some Wire_keeper_efficiency.Efficiency_month_mtd;
      generated_at_unix = 1_795_200_000.0;
      days_covered = 22;
      tool_rows_rejected = 0;
      cost_rows_rejected = 0;
      cost_rows_conflicting = 0;
      keepers =
        [
          mk_eff "mid-2" 1.0 10;
          mk_eff "tie-1" 5.0 30;
          mk_eff "high-2" 2.0 20;
          mk_eff "mid-1" 8.0 40;
          mk_eff "high-1" 10.0 50;
        ];
    }
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = m0.epoch; reply = roster_reply (Ok (roster_of ks)) })
  in
  let m2, _ =
    Update.step ~now:t0 m1
      (Msg.Http_reply
         { epoch = m1.epoch; reply = Msg.Reply_efficiency (Ok eff) })
  in
  let m_rt =
    {
      m2 with
      nav = { m2.nav with workspace = Nav.Runtime };
      runtime =
        Runtime_state.set_tab Nav.Runtime_efficiency_spend m2.runtime;
    }
  in
  let first_group = List.hd (Runtime_spend_store.grouped_keeper_spend_rows m_rt.runtime) in
  Alcotest.(check (option int)) "grouped turns" (Some 20) first_group.turns;
  Alcotest.(check (option (float 1e-9))) "USD per turn, independent of call counts"
    (Some 0.6)
    (Runtime_spend_store.cost_per_turn ~linked:first_group.cost_linked_to_turns ~cost_usd:first_group.total_cost_usd ~turns:first_group.turns);
  Alcotest.(check (option (float 0.))) "calls do not replace a missing denominator"
    None (Runtime_spend_store.cost_per_turn ~linked:true ~cost_usd:(Some 12.) ~turns:(Some 0));
  let manual = { (mk_eff "high-1" 10. 50) with manual_rows = 1 } in
  let month = { eff with keepers = [manual; mk_eff "high-2" 2. 20] } in
  let mixed = Runtime_spend_store.apply_efficiency ~observed_at:t0 month m2.runtime in
  let group = List.hd (Runtime_spend_store.grouped_keeper_spend_rows mixed) in
  let amount = Alcotest.(check (option (float 1e-9))) in
  amount "manual charge still contributes to the total" (Some 12.) group.total_cost_usd;
  amount "manual charge is not spread across other turns" None
    (Runtime_spend_store.cost_per_turn ~linked:group.cost_linked_to_turns
       ~cost_usd:group.total_cost_usd ~turns:group.turns);
  let rate (k : Runtime_spend_store.keeper_spend_row) =
    Runtime_spend_store.cost_per_turn ~linked:k.cost_linked_to_turns ~cost_usd:k.cost_usd ~turns:k.turns
  in
  amount "manual charge prevents its own rate" None (rate (List.hd group.members));
  amount "the other member still has a rate" (Some 0.2) (rate (List.nth group.members 1));
  let partially_priced = { (mk_eff "high-1" 10. 50) with raw_only_turns = 2; cost_complete = false } in
  let for_month keepers =
    let view = Runtime_spend_store.apply_efficiency ~observed_at:t0 {eff with keepers} m2.runtime in
    List.hd (Runtime_spend_store.grouped_keeper_spend_rows view)
  in
  let mixed = for_month [partially_priced; mk_eff "high-2" 2. 20] in
  let partial = List.hd mixed.members in
  Alcotest.(check (pair bool bool)) "both amounts are partial" (true, true)
    (partial.partial_cost, mixed.partial_cost);
  amount "known member subtotal" (Some 10.) partial.cost_usd;
  amount "known group subtotal" (Some 12.) mixed.total_cost_usd;
  amount "no member rate from an incomplete price" None (rate partial);
  amount "no group rate from a partial subtotal" None
    (Runtime_spend_store.cost_per_turn ~linked:mixed.cost_linked_to_turns
       ~cost_usd:mixed.total_cost_usd ~turns:mixed.turns);
  let unpriced = { partially_priced with cost_subtotal_usd = None } in
  amount "no observation for this member" None (for_month [unpriced]).total_cost_usd;
  let free = for_month [{partially_priced with cost_subtotal_usd = Some 0.}] in
  amount "a measured zero is a valid partial subtotal" (Some 0.) free.total_cost_usd;
  Alcotest.(check bool) "the zero stays partial" true free.partial_cost;
  let remainder = for_month [unpriced; mk_eff "high-2" 2. 20] in
  amount "one unpriced owner preserves the other's subtotal" (Some 2.) remainder.total_cost_usd;
  Alcotest.(check bool) "partial group amount" true remainder.partial_cost;
  let display_names =
    Runtime_spend_store.keeper_spend_display_rows m_rt.runtime
    |> List.map (fun (r : Runtime_spend_store.keeper_spend_row) -> r.keeper)
  in
  Alcotest.(check (list string))
    "keeper_spend_display_rows follows company total USD desc then member USD desc"
    [ "high-1"; "high-2"; "mid-1"; "mid-2"; "tie-1" ]
    display_names;
  let rec walk_down m steps acc =
    if steps = 0 then List.rev acc
    else
      let m', _ =
        Update.step ~now:t1 m (Msg.Key_event (key Keymap.Input.Down))
      in
      let sel =
        Option.map (fun (r : Runtime_spend_store.keeper_spend_row) -> r.keeper)
          (Runtime_spend_store.selected_keeper_spend_row m'.runtime)
      in
      walk_down m' (steps - 1) (sel :: acc)
  in
  let initial_sel =
    Option.map (fun (r : Runtime_spend_store.keeper_spend_row) -> r.keeper)
      (Runtime_spend_store.selected_keeper_spend_row m_rt.runtime)
  in
  let trace = walk_down m_rt 4 [ initial_sel ] in
  Alcotest.(check (list (option string)))
    "Down on Runtime Efficiency steps monotonically through company-grouped rows"
    [ Some "high-1"; Some "high-2"; Some "mid-1"; Some "mid-2"; Some "tie-1" ]
    trace

let test_company_cache_hit_uses_paired_tokens () =
  let mk name calls paired_input paired_read : Runtime_spend_store.keeper_spend_row =
    let cache_hit_pct =
      match paired_input, paired_read with
      | Some input, Some read when input > 0 ->
          Observed.known ~observed_at:t0 (100.0 *. Float.of_int read /. Float.of_int input)
      | Some _, Some _ | Some _, None | None, Some _ | None, None ->
          Observed.unreported
    in
    {
      keeper = name;
      company = "core";
      calls = Some calls;
      turns = Some calls;
      cost_linked_to_turns = true;
      partial_cost = false;
      cache_paired_input_tokens = paired_input;
      cache_paired_read_tokens = paired_read;
      cache_hit_pct;
      cost_usd = Some 0.;
    }
  in
  let rows =
    [ mk "small" 1 (Some 100) (Some 50)
    ; mk "large" 1 (Some 900) (Some 810)
    ]
  in
  Alcotest.(check (option (float 0.001))) "sum paired tokens before dividing"
    (Some 86.0) (Runtime_spend_store.cache_hit_pct_of_spend_rows rows);
  let one =
    { (mk "one" 1 None None) with cache_hit_pct = Observed.known ~observed_at:t0 50.0 }
  in
  let two =
    { (mk "two" 1 None None) with cache_hit_pct = Observed.known ~observed_at:t0 90.0 }
  in
  let rate = Runtime_spend_store.cache_hit_pct_of_spend_rows in
  Alcotest.(check (option (float 0.001))) "the denominator is required even for one member"
    None (rate [ one ]);
  Alcotest.(check (option (float 0.001))) "overflow cannot resurrect the last pair"
    None (rate [ mk "huge" 1 (Some max_int) (Some 1); mk "more" 1 (Some 2) (Some 2) ]);
  Alcotest.(check (option (float 0.001))) "an invalid solitary pair has no fallback"
    None (rate [ mk "over" 1 (Some 50) (Some 100) ]);
  Alcotest.(check (option (float 0.001))) "no unweighted average"
    None (Runtime_spend_store.cache_hit_pct_of_spend_rows [ one; two ])

let test_p1_pulse_collapsed_company_dive_and_scroll () =
  let ks =
    [
      grouped_keeper ~group:"org-alpha" "alpha-1";
      grouped_keeper ~group:"org-alpha" "alpha-2";
      grouped_keeper ~group:"org-beta" "beta-1";
      grouped_keeper ~group:"org-beta" "beta-2";
      grouped_keeper ~group:"org-mid" "mid-1";
      grouped_keeper ~group:"org-zeta" "zeta-1";
    ]
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let m1, _ =
    Update.step ~now:t0 m0
      (Msg.Http_reply
         { epoch = m0.epoch; reply = roster_reply (Ok (roster_of ks)) })
  in
  (* Collapse org-beta in Keepers, then navigate Pulse onto org-beta *)
  let m_col =
    {
      m1 with
      nav = { m1.nav with workspace = Nav.Pulse };
      fleet = Fleet_roster.toggle_company_collapsed "org-beta" m1.fleet;
    }
  in
  let m_on_beta, _ =
    Update.step ~now:t0 m_col (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check (option string))
    "Pulse Down lands on collapsed org-beta lead beta-1" (Some "beta-1")
    m_on_beta.fleet.selected_keeper;
  Alcotest.(check (option string))
    "selected_company_keeper resolves beta-1 even when org-beta is collapsed"
    (Some "beta-1")
    (Option.map
       (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
       (Fleet_roster.selected_company_keeper m_on_beta.fleet));
  let m_dived, _ =
    Update.step ~now:t0 m_on_beta (Msg.Key_event (key Keymap.Input.Enter))
  in
  Alcotest.(check bool)
    "Enter on Pulse collapsed org-beta jumps to Keepers beta-1 (not alpha-1)" true
    (Nav.equal_workspace m_dived.nav.workspace Nav.Keepers
     && Option.is_none (Model.active_inspector m_dived)
     && Option.equal String.equal (Model.selected_keeper_name m_dived)
          (Some "beta-1")
     && Nav.equal_keeper_tab m_dived.fleet.keeper_dive_tab Nav.Keeper_chat
     && Int.equal (List.length m_dived.nav.workspace_return_stack) 1);
  let m_popped, _ =
    Update.step ~now:t0 m_dived (Msg.Key_event (key Keymap.Input.Escape))
  in
  let m_on_mid, _ =
    Update.step ~now:t0 m_popped (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check (option string))
    "Next Pulse Down advances cleanly to org-mid (mid-1)" (Some "mid-1")
    m_on_mid.fleet.selected_keeper;

  (* Independent pulse_scroll_offset with 10 companies & viewport_rows=4 *)
  let ks10 =
    List.init 10 (fun i ->
        grouped_keeper
          ~group:(Printf.sprintf "org-%02d" i)
          (Printf.sprintf "k-%02d" i))
  in
  let f10 = Fleet_roster.apply_keepers ~observed_at:t0 ks10 Fleet_state.empty in
  let f10_deep =
    List.fold_left
      (fun acc _ ->
        Fleet_roster.move_company_selection ~viewport_rows:4 ~delta:1 acc)
      f10 (List.init 7 Fun.id)
  in
  Alcotest.(check int) "pulse_scroll_offset advances symmetrically (7 - 4 + 1 = 4)"
    4 f10_deep.pulse_scroll_offset;
  let f10_up1 =
    Fleet_roster.move_company_selection ~viewport_rows:4 ~delta:(-1) f10_deep
  in
  Alcotest.(check int)
    "Pulse Up inside window keeps pulse_scroll_offset = 4" 4
    f10_up1.pulse_scroll_offset

let test_24h_pulse_sparkline_and_sums_use_now_unix () =
  let slot_now = 1_795_251_600 in
  let now_unix = Float.of_int (slot_now + 300) in
  let slot_expired_edge = slot_now - (48 * Wire_turn_pulse.turn_slot_seconds) in
  let slot_oldest_included = slot_now - (47 * Wire_turn_pulse.turn_slot_seconds) in
  let slot_future = slot_now + Wire_turn_pulse.turn_slot_seconds in
  let slot_recent = slot_now - (2 * Wire_turn_pulse.turn_slot_seconds) in
  let mk_slot starts_at ok failed : Wire_turn_pulse.turn_slot =
    {
      starts_at;
      ok;
      rested = 1;
      failed;
      scheduled = ok;
      reacted = failed;
      chat = 0;
      own = 1;
      unknown = 0;
    }
  in
  let stale_pulse : Wire_turn_pulse.turn_pulse =
    {
      known_since = Float.of_int slot_expired_edge;
      slots = [ mk_slot slot_expired_edge 10 2; mk_slot slot_future 7 0 ];
    }
  in
  let recent_pulse : Wire_turn_pulse.turn_pulse =
    {
      known_since = Float.of_int slot_expired_edge;
      slots =
        [
          mk_slot slot_expired_edge 20 0;
          mk_slot slot_oldest_included 1 0;
          mk_slot slot_recent 2 1;
          mk_slot slot_future 9 0;
        ];
    }
  in
  let ks =
    [
      grouped_keeper ~group:"org-a" "stale-keeper";
      grouped_keeper ~group:"org-a" "active-keeper";
      grouped_keeper ~group:"org-b" "no-pulse-keeper";
    ]
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~wall_unix:now_unix () in
  let shell_stub : Wire_dashboard_shell.dashboard_shell =
    {
      generated_at_unix = Some now_unix;
      project = Some "test";
      version = Some "0.1";
      scorecard_24h =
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
          turns_coverage = Observed.unreported;
          turns_24h = Observed.unreported;
          cost_24h_usd = Observed.unreported;
        };
      tasks_done_24h_by_assignee = None;
      groups = Some [];
    }
  in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_shell ~observed_at:t0 shell_stub
    |> Fleet_roster.apply_keepers ~observed_at:t0 ks
    |> Fleet_roster.apply_roster_extras
         {
           sandbox_profiles = [];
           candle_balances_milli = [];
           candle_summary = None;
           turn_pulses =
             [ ("stale-keeper", stale_pulse); ("active-keeper", recent_pulse) ];
           diagnostics = [];
           roster_total = None;
           roster_truncated = false;
         }
  in
  let check_turns label expected fleet =
    let hero = Pulse_scorecard.pulse_hero_metrics { m0 with fleet } in
    Alcotest.(check bool) label true
      (Observed.equal Int.equal expected hero.turns_24h)
  in
  let loading =
    Observed.reserve
      (Observed.read ~epoch:m0.epoch ~since_ns:t0 ~deadline_ns:t1)
      Observed.unreported
  in
  let failed = Observed.failed ~reason:"HTTP 503" ~retryable:true ~at:t1 in
  check_turns "initial shell read stays loading" loading
    { m0.fleet with shell = loading };
  check_turns "initial shell error stays failed" failed
    { m0.fleet with shell = failed };
  let shell_with_turns turns_24h =
    { shell_stub with scorecard_24h = { shell_stub.scorecard_24h with turns_24h } }
  in
  check_turns "absent turn field survives unavailable roster fallback"
    Observed.absent
    (Fleet_roster.apply_shell ~observed_at:t0
       (shell_with_turns Observed.absent) m0.fleet);
  check_turns "roster cannot override a shell failure" failed
    { fleet with shell = failed };
  let reported_zero = Observed.known ~observed_at:t0 0 in
  check_turns "reported zero takes precedence over roster count" reported_zero
    (Fleet_roster.apply_shell ~observed_at:t0
       (shell_with_turns reported_zero) fleet);
  (* Stale keeper has only the 48-slots-ago expired boundary slot and a future
     slot: 0 turns in 24h window and 48 zero slots. *)
  Alcotest.(check (option int)) "stale keeper excludes 48-slots-ago and future slots"
    (Some 0)
    (Fleet_roster.keeper_turns_24h ~now_unix ~keeper:"stale-keeper" fleet);
  Alcotest.(check bool) "stale keeper sparkline is 48 zeros" true
    (let sp = Fleet_roster.sparkline_24h ~now_unix ~keeper:"stale-keeper" fleet in
     List.length sp = 48 && List.for_all (fun v -> Float.equal v 0.0) sp);
  (* Active keeper counts 47-slots-ago boundary (1) + recent slot (2 ok + 1 failed = 3) = 4;
     excludes 48-slots-ago (20), future (9), and rested. *)
  Alcotest.(check (option int))
    "active keeper includes 47-slots-ago & recent, excludes 48-slots-ago & future"
    (Some 4)
    (Fleet_roster.keeper_turns_24h ~now_unix ~keeper:"active-keeper" fleet);
  let active_spark =
    Fleet_roster.sparkline_24h ~now_unix ~keeper:"active-keeper" fleet
  in
  Alcotest.(check int) "active sparkline length is 48" 48
    (List.length active_spark);
  Alcotest.(check (float 0.01))
    "oldest in-window slot (47 slots ago) lands at sparkline index 0" 1.0
    (List.hd active_spark);
  Alcotest.(check (list (float 0.01)))
    "quiet trailing slots after recent turn appear as zeros"
    [ 3.0; 0.0; 0.0 ]
    (List.filteri (fun i _ -> i >= 45) active_spark);
  (* Keeper without pulse returns None / []. *)
  Alcotest.(check (option int)) "no-pulse keeper returns None" None
    (Fleet_roster.keeper_turns_24h ~now_unix ~keeper:"no-pulse-keeper" fleet);
  Alcotest.(check int) "no-pulse keeper sparkline is empty" 0
    (List.length
       (Fleet_roster.sparkline_24h ~now_unix ~keeper:"no-pulse-keeper" fleet));
  check_turns "roster counts do not measure the fleet" Observed.unreported fleet;
  let incomplete = { recent_pulse with known_since = now_unix -. 600. } in
  let partial_fleet =
    { fleet with turn_pulses = Fleet_state.String_map.add "active-keeper" incomplete fleet.turn_pulses }
  in
  Alcotest.(check (option int)) "a ten-minute reading has no daily total" None
    (Fleet_roster.keeper_turns_24h ~now_unix ~keeper:"active-keeper" partial_fleet);
  let group =
    List.find (fun (g : Keeper_companies.company_group) -> String.equal g.company "org-a")
      (Fleet_roster.company_groups ~now_unix partial_fleet)
  in
  Alcotest.(check bool) "short history stays partial" false group.turns_complete;
  Alcotest.(check bool) "missing slots are not a zero trend" true (group.sparkline_24h = []);
  let combined = Fleet_roster.aggregate_sparkline_24h ~now_unix in
  let members = [ "stale-keeper"; "active-keeper" ] in
  Alcotest.(check (list (float 0.01))) "a quiet member contributes zero" active_spark
    (combined ~keepers:members fleet);
  Alcotest.(check (list (float 0.01))) "a short history suppresses the entire chart" []
    (combined ~keepers:members partial_fleet);
  Alcotest.(check (list (float 0.01))) "an absent member prevents a partial chart" []
    (combined ~keepers:("no-pulse-keeper" :: members) fleet);
  Alcotest.(check (list (float 0.01))) "a truncated roster has no fleet chart" []
    (combined ~keepers:members { fleet with roster_truncated = true });
  let coverage : Wire_dashboard_shell.turn_coverage =
    { as_of = now_unix; window_start = Float.of_int slot_oldest_included;
      target_keepers = 3; invalid_declarations = 0; observed_keepers = 2;
      complete_keepers = 1; latest_known_since = Some (now_unix -. 600.);
      observed_turns = Some 4; slot_turns = None }
  in
  let partial_shell =
    { shell_stub with scorecard_24h =
        { shell_stub.scorecard_24h with turns_24h = Observed.absent;
          turns_coverage = Observed.known ~observed_at:t0 coverage } }
  in
  let partial = Fleet_roster.apply_shell ~observed_at:t0 partial_shell fleet in
  check_turns "the subtotal has its own field" Observed.absent partial;
  let failure = Observed.failure ~reason:"offline" ~retryable:true ~at:t1 in
  let shell = Observed.settle (Observed.answer_failed failure) partial.shell in
  let hero = Pulse_scorecard.pulse_hero_metrics { m0 with fleet = { partial with shell } } in
  Alcotest.(check bool) "retained coverage is stale" true (Observed.is_stale hero.turns_coverage);
  Alcotest.(check (option int)) "retains the original subtotal" (Some 4)
    (Option.get (Observed.to_option hero.turns_coverage)).observed_turns;
  let org_a =
    List.find
      (fun (g : Keeper_companies.company_group) -> String.equal g.company "org-a")
      (Fleet_roster.company_groups ~now_unix fleet)
  in
  Alcotest.(check int) "company turns_24h excludes >24h slots" 4 org_a.turns_24h;
  Alcotest.(check int) "company sparkline has 48 aligned slots" 48
    (List.length org_a.sparkline_24h);
  (* Fleet_pulse_wall sorts active-keeper ahead of stale-keeper even though stale
     keeper has more expired turns in its pulse buffer. *)
  let f_wall = Fleet_roster.set_fleet_mode Nav.Fleet_pulse_wall fleet in
  let ordered_names =
    List.map
      (fun (k : Wire_keepers_roster.keeper_summary) -> k.name)
      (Fleet_roster.filtered_keepers f_wall)
  in
  Alcotest.(check (list string))
    "Fleet_pulse_wall ranks in-window active keeper first"
    [ "active-keeper"; "no-pulse-keeper"; "stale-keeper" ]
    ordered_names;
  (* Wall time cannot turn an absent count into a measured zero. *)
  let m1 =
    { m0 with fleet = f_wall } |> Pulse_scorecard.sync_effective_scorecard
  in
  let scorecard_turns (m : Model.t) =
    match Observed.to_option m.fleet.shell with
    | Some sh -> Observed.to_option sh.scorecard_24h.turns_24h
    | None -> None
  in
  Alcotest.(check (option int))
    "no observed total before Tick" None
    (scorecard_turns m1);
  let future_unix = now_unix +. (25.0 *. 3600.0) in
  let m2, _ = Update.step ~now:t1 m1 (Msg.Tick { wall_unix = future_unix }) in
  Alcotest.(check (option int))
    "no invented total after a day without observations" None
    (scorecard_turns m2)

let test_ux_batch1_focus_resize_micro_zoom_and_cli_prefs () =
  let t0 = Clock.Mono.of_ns 1_000_000_000L in
  let mk_approval ~id ~keeper ~tool_name : Wire_approvals.held_tool_approval =
    {
      approval_id = id;
      tool_call_id = "tc-" ^ id;
      keeper;
      tool = tool_name;
      args_preview = "{}";
      question = "Approve " ^ tool_name ^ "?";
      because = None;
      asked_at = 1700000000.0;
      timeout_sec = Some 60.0;
      viewer_can_answer = true;
    }
  in
  (* UX-01: Pulse Attention [Y]/[N]/[J] honors triage_index and clears blocking Inbox filter *)
  let a1 = mk_approval ~id:"apr-1" ~keeper:"alpha" ~tool_name:"shell_exec" in
  let a2 = mk_approval ~id:"apr-2" ~keeper:"beta" ~tool_name:"git_push" in
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let attn =
    Attention.rebuild ~asks:[] ~tool_approvals:[ a1; a2 ] ~gate_pending:[]
      ~goals:[] m0.attention
    |> Attention.select_triage_index 1
  in
  let m_pulse = { m0 with attention = attn } in
  let target = Alcotest.(triple string string string) in
  let expected = (a2.keeper, a2.tool_call_id, a2.approval_id) in
  (match Fast_approval_strip.fast_approval_strip_item m_pulse with
   | Some { payload = Attention.Payload_tool_approval a; _ } ->
       Alcotest.check target "Pulse shows the highlighted approval" expected
         (a.keeper, a.tool_call_id, a.approval_id)
   | _ -> Alcotest.fail "UX-01 expected the selected approval on Pulse");
  let _, cmds_y = Update.execute_action ~now:t0 m_pulse Keymap.Fast_approve_top in
  let approved =
    List.filter_map
      (function
        | Cmd.Http_post
            { req = Cmd.Post_tool_approval { keeper; tool_call_id; approval_id; _ }; _ } ->
            Some (keeper, tool_call_id, approval_id)
        | _ -> None)
      cmds_y
  in
  Alcotest.check (Alcotest.list target)
    "Pulse [Y] sends exactly the highlighted approval" [ expected ] approved;
  let m_pulse_filtered_inbox =
    { m_pulse with work = Work_store.set_filter "alpha-only" m_pulse.work }
  in
  let m_jumped, _ =
    Update.execute_action ~now:t0 m_pulse_filtered_inbox Keymap.Teleport_blocked
  in
  Alcotest.(check bool) "UX-01 [J] switches to Work_inbox" true
    (Nav.equal_workspace m_jumped.nav.workspace Nav.Work
     && Nav.equal_work_tab m_jumped.work.active_tab Nav.Work_inbox);
  Alcotest.(check string) "UX-01 [J] clears stale Inbox filter hiding target" ""
    m_jumped.work.filter_query;
  Alcotest.(check int) "UX-01 [J] selects target apr-2 in Inbox" 1
    m_jumped.attention.triage_index;

  (* UX-02: Micro (<80x24) blurs hidden Composer/Filter and blocks typing & Enter *)
  let m_comp =
    {
      m0 with
      drafts =
        m0.drafts |> Drafts.set_active_keeper "alpha"
        |> Drafts.insert_text "secret-draft"
        |> Drafts.set_focus true;
      nav = { m0.nav with filter_focused = true };
    }
  in
  let m_micro, _ =
    Update.step ~now:t0 m_comp (Msg.Resize { cols = 70; rows = 20 })
  in
  Alcotest.(check bool) "UX-02 Resize to Micro blurs composer" false
    (Drafts.is_focused m_micro.drafts);
  Alcotest.(check bool) "UX-02 Resize to Micro blurs filter" false
    m_micro.nav.filter_focused;
  Alcotest.(check bool) "UX-02 Micro body_has_focus is false" false
    (Pane_focus.body_has_focus m_micro);
  (* The resize closed the fields under the typist's hands, so typed keys are
     held until Esc. This case is about the Micro block, not that hold. *)
  let m_micro_released, _ =
    Update.step ~now:t0 m_micro (Msg.Key_event (key Keymap.Input.Escape))
  in
  let m_micro_typed, cmds_micro_enter =
    let m1, _ =
      Update.step ~now:t0 m_micro_released (Msg.Key_event (char_key "z"))
    in
    Update.step ~now:t0 m1
      (Msg.Key_event
         {
           Keymap.Input.key = Keymap.Input.Enter;
           mods = { ctrl = false; alt = false; shift = false };
         })
  in
  Alcotest.(check string) "UX-02 Micro blocks typing into hidden draft"
    "secret-draft"
    (Drafts.draft_for ~keeper:"alpha" m_micro_typed.drafts).text;
  Alcotest.(check int) "UX-02 Micro blocks Enter submission" 0
    (List.length cmds_micro_enter);
  let ctrl_q_ev =
    Msg.Key_event
      {
        Keymap.Input.key = Keymap.Input.Char "q";
        mods = { ctrl = true; alt = false; shift = false };
      }
  in
  let m_micro_armed, cmds_micro_arm = Update.step ~now:t0 m_micro_typed ctrl_q_ev in
  Alcotest.(check bool) "UX-02 Micro 1st Ctrl+Q arms quit without exiting" true
    (Option.is_some m_micro_armed.quit_armed_at
     && not (List.exists (function Cmd.Quit _ -> true | _ -> false) cmds_micro_arm));
  let _, cmds_micro_quit = Update.step ~now:t0 m_micro_armed ctrl_q_ev in
  Alcotest.(check bool) "UX-02 Micro 2nd Ctrl+Q still allows Quit" true
    (List.exists (function Cmd.Quit _ -> true | _ -> false) cmds_micro_quit);
  let m_micro_help, _ =
    Update.step ~now:t0 m_micro_typed (Msg.Key_event (char_key "?"))
  in
  Alcotest.(check bool) "UX-02 Micro allows '?' Help overlay" true
    (match m_micro_help.nav.overlay with Some Nav.Help -> true | _ -> false);
  let m_micro_attn =
    let m_ma, _ =
      Update.step ~now:t0 m_pulse (Msg.Resize { cols = 70; rows = 20 })
    in
    m_ma
  in
  let m_micro_j, _ =
    Update.step ~now:t0 m_micro_attn (Msg.Key_event (char_key "J"))
  in
  Alcotest.(check bool) "UX-02 Micro allows 'J' Teleport_blocked (visible Queue overlay)" true
    (Option.equal Nav.equal_overlay m_micro_j.nav.overlay
       (Some (Nav.Queue_context Nav.Drawer_queue)));
  let m_micro_settings =
    let m_s, _ =
      Update.step ~now:t0 m_micro_typed
        (Msg.Key_event
           {
             Keymap.Input.key = Keymap.Input.Char ",";
             mods = { ctrl = true; alt = false; shift = false };
           })
    in
    {
      m_s with
      nav = { m_s.nav with filter_focused = true };
      config =
        {
          m_s.config with
          editing_field_key = Some "tui.theme";
          editing_buffer = "paper";
          editing_cursor = 5;
        };
    }
  in
  let m_micro_settings_resized, _ =
    Update.step ~now:t0 m_micro_settings (Msg.Resize { cols = 72; rows = 21 })
  in
  Alcotest.(check bool)
    "UX-02 Micro resize preserves visible Settings overlay filter_focused" true
    m_micro_settings_resized.nav.filter_focused;
  Alcotest.(check bool)
    "UX-02 Micro resize preserves visible Settings field editing" true
    (Config_store.is_editing_field m_micro_settings_resized.config);
  let m_micro_pasted, _ =
    Update.step ~now:t0
      { m_micro_settings_resized with nav = { m_micro_settings_resized.nav with filter_focused = false } }
      (Msg.Paste_text "_light")
  in
  Alcotest.(check string)
    "UX-02 Micro paste works inside visible Settings field editor" "paper_light"
    m_micro_pasted.config.editing_buffer;

  (* UX-03: Resize clamps pane_index, drops unfocused docked pin, Esc closes unfocused drawer *)
  let m_keepers_p1 =
    let m_k =
      {
        m0 with
        fleet =
          Fleet_roster.apply_roster ~observed_at:t0
            (roster_of [ sample_keeper "alpha" ])
            m0.fleet;
        nav =
          {
            m0.nav with
            workspace = Nav.Keepers;
            pane_index = 1;
            sidebar_open = Some true;
            sidebar_focused = false;
          };
      }
    in
    m_k
  in
  let m_shrunk, _ =
    Update.step ~now:t0 m_keepers_p1 (Msg.Resize { cols = 90; rows = 28 })
  in
  Alcotest.(check int) "UX-03 Resize clamps Keepers pane_index 1 -> 0" 0
    m_shrunk.nav.pane_index;
  Alcotest.(check bool)
    "UX-03 Crossing <132 while sidebar unfocused drops floating drawer" false
    (Sidebar_layout.sidebar_drawer_open m_shrunk);
  let m_unfocused_drawer =
    {
      m_shrunk with
      nav = { m_shrunk.nav with sidebar_open = Some true; sidebar_focused = false };
    }
  in
  Alcotest.(check bool) "UX-03 unfocused drawer is open" true
    (Sidebar_layout.sidebar_drawer_open m_unfocused_drawer);
  let m_drawer_esc, _ =
    Update.execute_action ~now:t0 m_unfocused_drawer Keymap.Pop_back_or_close
  in
  Alcotest.(check bool) "UX-03 Esc closes unfocused floating drawer" false
    (Sidebar_layout.sidebar_drawer_open m_drawer_esc);

  (* UX-05: Toggle_zoom keeps truthful ZOOM focus label & restores pane_index on unzoom *)
  let m_zoomed, _ =
    Update.execute_action ~now:t0 m_keepers_p1 Keymap.Toggle_zoom
  in
  Alcotest.(check bool) "UX-05 zoomed = true" true m_zoomed.nav.zoomed;
  Alcotest.(check int) "UX-05 zoomed pane_index clamped to 0" 0
    m_zoomed.nav.pane_index;
  let m_unzoomed, _ =
    Update.execute_action ~now:t0 m_zoomed Keymap.Toggle_zoom
  in
  Alcotest.(check bool) "UX-05 unzoomed = false" false m_unzoomed.nav.zoomed;
  Alcotest.(check int) "UX-05 unzoom restores pane_index = 1" 1
    m_unzoomed.nav.pane_index;

  (* UX-08: Multi-pane Keepers Focus Mode & Focus Pill + Keepers sidebar sub-tab cursor preservation *)
  let m_tc_split =
    {
      m0 with
      fleet =
        m0.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
      keeper_context =
        Keeper_context_store.set_trace_section ~keeper:"alpha"
          Keeper_context_store.Trace_tool_calls m0.keeper_context;
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = false;
          pane_index = 2;
        };
    }
  in
  let with_draft =
    { m_tc_split with
      drafts =
        m_tc_split.drafts |> Drafts.set_active_keeper "alpha"
        |> Drafts.insert_text "unfinished" }
  in
  let press m char = Update.step ~now:t0 m (Msg.Key_event (char_key char)) in
  let focused, _ = press with_draft "z" in
  Alcotest.(check bool) "Keeper detail enters focus preserving Detail inner pane" true
    (focused.nav.zoomed && Int.equal focused.nav.pane_index 1
     && Model.keeper_dive_focused focused);
  let restored, _ = press focused "z" in
  Alcotest.(check bool) "Second z restores split Detail pane and menu preference" true
    ((not restored.nav.zoomed)
     && Int.equal restored.nav.pane_index 2
     && Option.equal Bool.equal restored.nav.sidebar_open with_draft.nav.sidebar_open
     && Nav.equal_workspace restored.nav.workspace Nav.Keepers);
  let menu, _ = press focused "b" in
  Alcotest.(check bool) "b exits Keeper focus and hands input to the menu" true
    ((not menu.nav.zoomed) && Sidebar_layout.sidebar_has_focus menu);
  Alcotest.(check string) "Focus and menu keep the unsent draft" "unfinished"
    (Drafts.draft_for ~keeper:"alpha" menu.drafts).text;
  let m_k_ctx_p0 =
    {
      m_keepers_p1 with
      nav = { m_keepers_p1.nav with pane_index = 0 };
      fleet = Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace m_keepers_p1.fleet;
    }
  in
  Alcotest.(check bool)
    "UX-08 active_menu_target keeps Keeper_trace even on pane 0" true
    (match Sidebar_layout.active_menu_target m_k_ctx_p0 with
     | Nav.Menu_keeper_tab Nav.Keeper_trace -> true
     | _ -> false);

  (* UX-09: CLI --lang / --theme override survives boot Reply_tui_preferences *)
  let m_cli =
    Model.initial ~auth_session:Rbac.admin_session ~lang:Say.Lang_ko ~theme_preset:Theme.Paper_light
      ~cli_lang_override:true ~cli_theme_override:true ()
  in
  let server_prefs : Wire_config.tui_preferences =
    {
      language = Some Say.Lang_en;
      theme = Some "midnight";
      board_sort = None;
      reduce_motion = None;
      hints_visible = None;
      coalesce_queued_input = None;
      send_on_stop = None;
      audio_input_device = None;
      pele_timeout_s = None;
    }
  in
  let m_after_prefs, _ =
    Update.step ~now:t0 m_cli
      (Msg.Http_reply
         {
           epoch = m_cli.epoch;
           reply = Msg.Reply_tui_preferences { generation = 0; result = Ok server_prefs };
         })
  in
  Alcotest.(check bool) "UX-09 CLI --lang ko survives Reply_tui_preferences" true
    (Say.equal_lang m_after_prefs.lang Say.Lang_ko);
  Alcotest.(check bool) "UX-09 CLI --theme paper survives Reply_tui_preferences"
    true
    (Theme.equal_preset m_after_prefs.theme_preset Theme.Paper_light);
  let m_explicit_en, _ =
    Update.execute_slash ~now:t0 m_after_prefs (Slash.Lang (Some Say.Lang_en))
  in
  Alcotest.(check bool) "UX-09 explicit /lang en updates lang" true
    (Say.equal_lang m_explicit_en.lang Say.Lang_en);
  Alcotest.(check bool) "UX-09 explicit /lang clears cli_lang_override" false
    m_explicit_en.cli_lang_override;
  (* The Board is asked while the saved sort is still on its way. *)
  let m_board = Model.initial ~auth_session:Rbac.admin_session () in
  let m_board =
    { m_board with
      nav = { m_board.nav with workspace = Nav.Knowledge };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_board m_board.knowledge }
  in
  let saved_hot (m : Model.t) =
    Update.step ~now:t0 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_tui_preferences { generation = 0; result = Ok { server_prefs with board_sort = Some "hot" } };
         })
  in
  let m_hot, cmds = saved_hot m_board in
  Alcotest.(check int) "the saved sort asks for the Board again" 1
    (List.length
       (List.filter
          ((function
            | Cmd.Http_get
                { req =
                    Cmd.Get_board_feed
                      { filter = { Wire_board.Feed_filter.sort_by = Wire_board.Sort_hot; _ }; _ }
                ; _ } ->
                true
            | _ -> false) [@warning "-4"])
          cmds));
  let m_chosen =
    { m_hot with knowledge = Knowledge_board_store.cycle_board_sort m_hot.knowledge }
  in
  let m_again, _ = saved_hot m_chosen in
  Alcotest.(check bool) "hearing the same saved sort again keeps the one chosen since" true
    (Wire_board.equal_board_sort m_chosen.knowledge.board_sort_by
       m_again.knowledge.board_sort_by)

(* The server sends a snapshot although it could not read a Keeper's settings
   or find its endpoint, and the counts leave that Keeper out. *)
let test_pulse_counts_keepers_by_sandbox () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let counts ~roster snapshot =
    let fleet =
      Fleet_roster.apply_roster_extras
        {
          sandbox_profiles = roster;
          candle_balances_milli = [];
          candle_summary = None;
          turn_pulses = [];
          diagnostics = [];
          roster_total = None;
          roster_truncated = false;
        }
        m0.fleet
    in
    let infra = Infra_store.apply_sandboxes ~observed_at:t0 snapshot m0.infra in
    let hero = Pulse_scorecard.pulse_hero_metrics { m0 with fleet; infra } in
    (hero.microvm_count, hero.ssh_count, hero.docker_count)
  in
  let check label expected ~roster snapshot =
    Alcotest.(check (triple int int int)) label expected (counts ~roster snapshot)
  in
  let none = Tui_sandbox_fixture.fleet [] in
  let on_ssh =
    [ ("ssh-1", Wire_keepers_roster.Profile_remote_ssh);
      ("ssh-2", Wire_keepers_roster.Profile_remote_ssh) ]
  in
  check "no Keeper at all" (0, 0, 0) ~roster:[] none;
  check "the roster answers when no settings could be read" (0, 2, 0)
    ~roster:on_ssh none;
  check "Keepers whose endpoint is unknown still run over SSH" (0, 2, 0)
    ~roster:[] { none with ssh_unbound_keepers_count = 2 };
  check "they count with the others" (1, 3, 0) ~roster:on_ssh
    { none with microvm_declared = 1; ssh_keepers_count = 2;
      ssh_unbound_keepers_count = 1 }

let test_scorecard_read_boundaries () =
  let m = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let known data = Observed.known ~observed_at:t0 data in
  let failure = Observed.failure ~reason:"goals" ~retryable:true ~at:t1 in
  let failed previous = Observed.settle (Observed.answer_failed failure) previous in
  let compare label expected actual =
    Alcotest.(check bool) label true (Observed.equal Int.equal expected actual)
  in
  let count planning_goals =
    let work = { m.work with planning_goals } in
    (Pulse_scorecard.pulse_hero_metrics { m with work }).active_goals_count
  in
  compare "failed request" (failed Observed.unreported) (count (failed Observed.unreported));
  compare "unknown" Observed.unreported (count Observed.unreported);
  compare "observed empty" (known 0) (count (known []));
  let rows =
    known [ sample_goal ~phase:Wire_goals.Executing ()
          ; sample_goal ~id:"done" ~phase:Wire_goals.Completed ()
          ; sample_goal ~id:"waiting" ~phase:Wire_goals.Awaiting_confirmation ()
          ; sample_goal ~id:"checking" ~phase:Wire_goals.Verifying () ]
  in
  compare "shared active phases" (known 3) (count rows);
  compare "retained reading carries its original time and failure" (failed (known 3)) (count (failed rows));
  let card = Pulse_scorecard.effective_scorecard m in
  let board : Wire_board.board_feed =
    { posts = [board_post "first"]; has_more = true; unreadable_sources = [] }
  in
  let knowledge = { m.knowledge with board = known board } in
  let with_count board_posts_24h =
    Fleet_roster.apply_shell ~observed_at:t0
      { generated_at_unix = None; project = None; version = None;
        scorecard_24h = { card with board_posts_24h }; tasks_done_24h_by_assignee = None;
        groups = Some [] } m.fleet
  in
  let projected fleet =
    let model = Pulse_scorecard.sync_effective_scorecard { m with knowledge; fleet } in
    (Pulse_scorecard.effective_scorecard model).board_posts_24h
  in
  compare "page cannot answer a daily total" Observed.unreported (projected (with_count Observed.unreported));
  compare "counted zero" (known 0) (projected (with_count (known 0)));
  let fleet = with_count (known 8) in
  compare "full index wins" (known 8) (projected fleet);
  compare "failure remains attached to a stale count" (failed (known 8))
    (projected { fleet with shell = failed fleet.shell });
  compare "no page fallback on failure" (failed Observed.unreported)
    (projected { fleet with shell = failed Observed.unreported })

let test_pulse_verdicts_need_both_counts () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let known n = Observed.known ~observed_at:t0 n in
  let check label expected ~passed ~rejected =
    let scorecard =
      { (Pulse_scorecard.effective_scorecard m0) with
        verifications_passed_24h = passed; verifications_rejected_24h = rejected }
    in
    let fleet =
      Fleet_roster.apply_shell ~observed_at:t0
        { generated_at_unix = None; project = None; version = None;
          scorecard_24h = scorecard; tasks_done_24h_by_assignee = None;
          groups = Some [] }
        m0.fleet
    in
    let hero = Pulse_scorecard.pulse_hero_metrics { m0 with fleet } in
    Alcotest.(check bool) label true
      (Observed.equal
         (fun (p, r) (p', r') -> Int.equal p p' && Int.equal r r')
         expected hero.verdicts_24h)
  in
  check "both counts" (known (5, 1)) ~passed:(known 5) ~rejected:(known 1);
  check "the missing count says why" Observed.absent ~passed:(known 5)
    ~rejected:Observed.absent;
  check "no count" Observed.unreported ~passed:Observed.unreported
    ~rejected:(known 1)

let suites =
  [ ( "pulse"
    , [ Alcotest.test_case "Fix 2: Pulse strict 1-company-row Up/Down stepping"
            `Quick test_nav_fix2_pulse_company_row_stepping
      ; Alcotest.test_case "Fix 3: Runtime Efficiency SSOT company-grouped display order"
            `Quick test_nav_fix3_runtime_efficiency_company_grouped_display_order
      ; Alcotest.test_case "company cache hit uses paired token totals"
            `Quick test_company_cache_hit_uses_paired_tokens
      ; Alcotest.test_case "P1 #3: Pulse collapsed-company dive & independent pulse_scroll_offset"
            `Quick test_p1_pulse_collapsed_company_dive_and_scroll
      ; Alcotest.test_case
            "24h pulse sparkline, sums, company rollup & wall sort anchor to now_unix"
            `Quick test_24h_pulse_sparkline_and_sums_use_now_unix
      ; Alcotest.test_case
            "UX Batch 1: Pulse Attention, Micro lock, resize clamp, zoom restore, Focus Pill & CLI prefs"
            `Quick test_ux_batch1_focus_resize_micro_zoom_and_cli_prefs
      ; Alcotest.test_case "the band counts Keepers by sandbox"
            `Quick test_pulse_counts_keepers_by_sandbox
      ; Alcotest.test_case "the band's verdicts need both counts"
            `Quick test_pulse_verdicts_need_both_counts
      ; Alcotest.test_case "goal and Board observation boundaries" `Quick test_scorecard_read_boundaries
      ] )
  ]
