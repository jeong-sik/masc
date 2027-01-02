(* Store, RBAC/epoch purge, staleness guards, strict tier separation, cycle-safe
   causal tree, and narrow/ASCII rendering tests for:
   - Reliability Scorecard (Pulse_scorecard + Pulse_reliability_view + Screen_pulse)
   - Persistent Causal Waterfall Turn Tree (Causal_waterfall_tree + Keeper_context_store + Keeper_trace_view) *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_term
open Masc_tui_ui
open Masc_tui_store
open Masc_tui_screens_core
open Masc_tui_screens_ops

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L
let t2 = Clock.Mono.of_ns 3_000_000_000L
let t3 = Clock.Mono.of_ns 4_000_000_000L

let mk_key ?(ctrl = false) ?(alt = false) ?(shift = false) key :
    Keymap.Input.key_event =
  { key; mods = { Keymap.Input.ctrl; alt; shift } }

let char_key s = mk_key (Keymap.Input.Char s)

let contains_substring ~needle haystack =
  let nlen = String.length needle in
  let hlen = String.length haystack in
  let rec loop i =
    if i + nlen > hlen then false
    else if String.equal (String.sub haystack i nlen) needle then true
    else loop (i + 1)
  in
  if nlen = 0 then true else loop 0

let grid_all_text (grid : Cell_grid.t) =
  let cols = Cell_grid.cols grid in
  let rows = Cell_grid.rows grid in
  List.init rows (fun y ->
      let buf = Buffer.create cols in
      for x = 0 to cols - 1 do
        match (Cell_grid.get grid ~x ~y).glyph with
        | Cell_grid.Empty -> Buffer.add_char buf ' '
        | Cell_grid.Ascii c -> Buffer.add_char buf c
        | Cell_grid.Braille mask ->
            Buffer.add_string buf (Cell_grid.braille_utf8 mask)
        | Cell_grid.Utf8 s -> Buffer.add_string buf s
        | Cell_grid.Continuation -> ()
      done;
      Buffer.contents buf)
  |> String.concat "\n"

let has_reliability_cmd cmds =
  List.exists
    ((function
      | Cmd.Http_get { req = Cmd.Get_reliability_scorecard; _ } -> true
      | _ -> false)
    [@warning "-4"])
    cmds

let find_causal_cmd ~keeper cmds =
  List.find_map
    ((function
      | Cmd.Http_get
          {
            req = Cmd.Get_causal_waterfall { keeper = k; turn_ref; generation; _ };
            _;
          }
        when String.equal k keeper ->
          Some (turn_ref, generation)
      | _ -> None)
    [@warning "-4"])
    cmds

let sample_keeper name : Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some "core";
    company = "core";
    health = Wire_keepers_roster.Keeper_healthy;
    paused = false;
    keepalive_running = true;
    activation_mode = Wire_keepers_roster.Activation_autonomous;
    runtime = Wire_keepers_roster.Runs_on "rt-1";
    model_id = Some "claude-opus";
    current_task_id = None;
    context =
      Observed.known ~observed_at:t0
        (Wire_keepers_roster.Context_measured
           {
             ratio = Some 0.25;
             tokens = 50_000;
             window = Some 200_000;
             absolute_turn = Some 2;
             measured_at_unix = None;
           });
    total_turns = Observed.known ~observed_at:t0 2;
    last_turn_at_unix = Some 1_700_000_000.0;
    active_turn = None;
  }

let sample_turn_record ~keeper ~trace_id ~absolute_turn : Turn_record.t =
  let turn_ref = Ids.Turn_ref.make ~trace_id ~absolute_turn in
  {
    keeper;
    trace_id;
    absolute_turn;
    turn_ref;
    agent_name = keeper;
    turn_kind = Turn_record.Direct;
    execution_ids =
      [ Ids.Execution_id.of_string (Printf.sprintf "exec-%d" absolute_turn) ];
    ts = float_of_int absolute_turn;
    prompt_link = Prompt_capture_link.Legacy_prompt_link;
    blocks = [];
    input_components = None;
    runtime_profile = "test";
    selected_model = None;
    finish_reason = None;
    tool_surface_ref = None;
    context_window = None;
    provider_context_window = None;
    price_input_per_million = None;
    price_output_per_million = None;
    request_latency_ms = None;
    ttfrc_ms = None;
    request_wire_observation = None;
    model_input_window = None;
    response_observed_model_input = None;
    refused_model_input = None;
    raw_trace_run_ref = None;
    request_observations = [];
    sampling =
      {
        Turn_record.temperature = None;
        top_p = None;
        max_tokens = None;
        enable_thinking = None;
      };
    usage = Turn_record.usage_unavailable;
    turn_output_tokens = None;
    causal_origin = None;
  }

let sample_turn_records_page ~keeper : Wire_turn_records.turn_records_page =
  let r2 = sample_turn_record ~keeper ~trace_id:"tr" ~absolute_turn:2 in
  let r1 = sample_turn_record ~keeper ~trace_id:"tr" ~absolute_turn:1 in
  {
    keeper;
    count = 2;
    skipped_rows = 0;
    health = Some "healthy";
    stale_reason = None;
    live_turn_in_progress = false;
    memory_os = None;
    entries =
      [
        { Wire_turn_records.record = r2; diff_vs_prev = None };
        { Wire_turn_records.record = r1; diff_vs_prev = None };
      ];
  }

let sample_available_scorecard : Wire_reliability_scorecard.scorecard =
  Wire_reliability_scorecard.Available
    {
      campaign_id = Some "camp-2027-01";
      generated_at = Some "2027-01-02T00:00:00Z";
      official_external =
        Some
          {
            suites_count = 2;
            safety_measured = 20;
            safety_violations = 2;
            episodes = 20;
            scored_episodes = 20;
            unscored_episodes = 0;
            passed = 17;
            run_pass_rate = Some 0.85;
            cohorts =
              [
                {
                  suite_id = "ext-suite";
                  harness = "h1";
                  arm = "v2";
                  profile_kind = "official";
                  settings_id = "s1";
                  dataset_revisions = [ "r1" ];
                  k = 3;
                  pass_at_1 = Some 0.70;
                  pass_at_k = Some 0.90;
                  pass_hat_k = None;
                  episodes = 20;
                  scored_episodes = 20;
                  unscored_episodes = 0;
                  passed = 17;
                  run_pass_rate = Some 0.85;
                };
              ];
          };
      internal_smoke =
        Some
          {
            suites_count = 1;
            safety_measured = 5;
            safety_violations = 0;
            episodes = 5;
            scored_episodes = 0;
            unscored_episodes = 5;
            passed = 0;
            run_pass_rate = None;
            cohorts =
              [
                {
                  suite_id = "smoke-suite";
                  harness = "smoke";
                  arm = "local";
                  profile_kind = "internal_smoke";
                  settings_id = "s2";
                  dataset_revisions = [];
                  k = 1;
                  pass_at_1 = None;
                  pass_at_k = None;
                  pass_hat_k = None;
                  episodes = 5;
                  scored_episodes = 0;
                  unscored_episodes = 5;
                  passed = 0;
                  run_pass_rate = None;
                };
              ];
          };
    }

let sample_waterfall ?(truncated = false) ~root_turn_ref () :
    Wire_causal_waterfall.waterfall =
  {
    root_id = "turn:alpha:" ^ root_turn_ref;
    scope_notice = Wire_causal_waterfall.default_scope_notice;
    truncated;
    nodes =
      [
        {
          id = "turn:alpha:" ^ root_turn_ref;
          depth = 0;
          keeper = "alpha";
          kind = Wire_causal_waterfall.Node_turn;
          turn_ref = Some root_turn_ref;
          recorded_at = Some 1_700_000_001.0;
          request_latency_ms = Some 320;
          patch_id = None;
          cable_id = None;
          verification_id = None;
          gap = None;
        };
        {
          id = "gap:beta:missing";
          depth = 1;
          keeper = "beta";
          kind = Wire_causal_waterfall.Node_gap;
          turn_ref = Some "tr#99";
          recorded_at = None;
          request_latency_ms = None;
          patch_id = None;
          cable_id = None;
          verification_id = None;
          gap = Some Wire_causal_waterfall.Gap_missing;
        };
        {
          id = "gap:gamma:unreadable";
          depth = 1;
          keeper = "gamma";
          kind = Wire_causal_waterfall.Node_gap;
          turn_ref = None;
          recorded_at = None;
          request_latency_ms = None;
          patch_id = None;
          cable_id = None;
          verification_id = None;
          gap = Some Wire_causal_waterfall.Gap_unreadable;
        };
      ];
    edges =
      [
        {
          parent_id = "turn:alpha:" ^ root_turn_ref;
          child_id = "gap:beta:missing";
          kind = Wire_causal_waterfall.Edge_delegation;
        };
        {
          parent_id = "turn:alpha:" ^ root_turn_ref;
          child_id = "gap:gamma:unreadable";
          kind = Wire_causal_waterfall.Edge_verification_submission;
        };
      ];
  }

let initial_keepers_on_runtime () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
  in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0
         [ sample_keeper "alpha"; sample_keeper "beta" ]
    |> Fleet_roster.select_keeper "alpha"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace
  in
  let keeper_context =
    m0.keeper_context
    |> Keeper_context_store.apply_turn_records ~observed_at:t0 ~keeper:"alpha"
         (sample_turn_records_page ~keeper:"alpha")
    |> Keeper_context_store.set_trace_section ~keeper:"alpha"
         Keeper_context_store.Trace_runtime
  in
  {
    m0 with
    lang = Say.Lang_ko;
    nav = { m0.nav with workspace = Nav.Keepers; pane_index = 1 };
    fleet;
    keeper_context;
  }

let test_reliability_fetch_reserve_refresh_and_no_tick_poll () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
  in
  let m_work = { m0 with nav = { m0.nav with workspace = Nav.Work } } in
  let m_pulse, cmds =
    Update.step ~now:t0 m_work (Msg.Key_event (char_key "1"))
  in
  Alcotest.(check bool) "entering Pulse emits Get_reliability_scorecard" true
    (has_reliability_cmd cmds);
  Alcotest.(check bool) "reserve_first_reads marks reliability_scorecard loading"
    true
    (Observed.is_loading m_pulse.runtime.reliability_scorecard);
  let _m_tick, tick_cmds =
    Update.step ~now:t1 m_pulse (Msg.Tick { wall_unix = 1_700_000_010.0 })
  in
  Alcotest.(check bool) "tick emits zero reliability_scorecard polling" false
    (has_reliability_cmd tick_cmds);
  let m_loaded, _ =
    Update.step ~now:t1 m_pulse
      (Msg.Http_reply
         {
           epoch = m_pulse.epoch;
           reply = Msg.Reply_reliability_scorecard (Ok sample_available_scorecard);
         })
  in
  Alcotest.(check bool) "reply populates reliability_scorecard" true
    (Observed.is_value m_loaded.runtime.reliability_scorecard);
  let _m_refreshed, refresh_cmds =
    Update.step ~now:t2 m_loaded (Msg.Key_event (char_key "r"))
  in
  Alcotest.(check bool) "manual [r] re-fetches reliability_scorecard" true
    (has_reliability_cmd refresh_cmds)

let test_scorecard_tier_separation_honesty_and_rendering () =
  Alcotest.(check string) "None rate in UTF-8 is em-dash (never 0%)" "—"
    (Pulse_scorecard.format_reliability_rate ~ascii:false None);
  Alcotest.(check string) "None rate in ASCII is dash (never 0%)" "-"
    (Pulse_scorecard.format_reliability_rate ~ascii:true None);
  Alcotest.(check string) "explicit 0.0 rate formats as 0.0%" "0.0%"
    (Pulse_scorecard.format_reliability_rate ~ascii:false (Some 0.0));
  Alcotest.(check string) "0.85 probability formats as 85.0%" "85.0%"
    (Pulse_scorecard.format_reliability_rate ~ascii:false (Some 0.85));

  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
  in
  let m_avail =
    {
      m0 with
      lang = Say.Lang_ko;
      runtime =
        Pulse_scorecard.apply_reliability_scorecard ~observed_at:t0
          sample_available_scorecard m0.runtime;
    }
  in
  (match Pulse_scorecard.reliability_scorecard_view m_avail with
  | Pulse_scorecard.Reliability_available { view; stale = false } ->
      Alcotest.(check bool) "has_any_safety_violation true" true
        view.has_any_safety_violation;
      (match view.official_external with
      | Pulse_scorecard.Tier_present off ->
          Alcotest.(check bool) "official tier kind" true
            (Pulse_scorecard.equal_reliability_tier_kind off.kind
               Pulse_scorecard.Tier_official_external);
          Alcotest.(check int) "official episodes stay separate (20, not 25)" 20
            off.episodes;
          Alcotest.(check bool) "official safety violation flagged" true
            off.has_safety_violation
      | Pulse_scorecard.Tier_absent _ ->
          Alcotest.fail "expected official_external tier");
      (match view.internal_smoke with
      | Pulse_scorecard.Tier_present sm ->
          Alcotest.(check bool) "smoke tier kind" true
            (Pulse_scorecard.equal_reliability_tier_kind sm.kind
               Pulse_scorecard.Tier_internal_smoke);
          Alcotest.(check int) "smoke episodes stay separate (5, not 25)" 5
            sm.episodes;
          Alcotest.(check bool) "smoke run_pass_rate remains None" true
            (Option.is_none sm.run_pass_rate);
          Alcotest.(check bool) "smoke has no safety violation" false
            sm.has_safety_violation
      | Pulse_scorecard.Tier_absent _ ->
          Alcotest.fail "expected internal_smoke tier")
  | Pulse_scorecard.Reliability_available { stale = true; _ }
  | Pulse_scorecard.Reliability_loading
  | Pulse_scorecard.Reliability_unreported
  | Pulse_scorecard.Reliability_failed _
  | Pulse_scorecard.Reliability_unavailable ->
      Alcotest.fail "expected fresh Reliability_available");

  (* Render on Wide (140x40), Compact (80x24), Micro (40x12) *)
  let cache = Card.Cache.create () in
  let theme = Theme.of_preset m_avail.theme_preset in
  let wide_grid = Cell_grid.create ~cols:140 ~rows:40 in
  Screen_pulse.render ~model:m_avail ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:140 ~h:40) wide_grid;
  let wide_txt = grid_all_text wide_grid in
  Alcotest.(check bool) "renders Official External tier" true
    (contains_substring ~needle:"공식 외부" wide_txt);
  Alcotest.(check bool) "renders Internal Smoke tier" true
    (contains_substring ~needle:"내부 스모크" wide_txt);
  Alcotest.(check bool) "renders 85.0% pass rate" true
    (contains_substring ~needle:"85.0%" wide_txt);
  Alcotest.(check bool) "renders em-dash for None rate" true
    (contains_substring ~needle:"—" wide_txt);
  Alcotest.(check bool) "renders safety violation count" true
    (contains_substring ~needle:"safety 2/20" wide_txt);
  Alcotest.(check bool) "renders campaign id" true
    (contains_substring ~needle:"camp-2027-01" wide_txt);

  let compact_grid = Cell_grid.create ~cols:80 ~rows:24 in
  Screen_pulse.render ~model:m_avail ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:24) compact_grid;
  let micro_grid = Cell_grid.create ~cols:40 ~rows:12 in
  Screen_pulse.render ~model:m_avail ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:40 ~h:12) micro_grid;

  (* UNAVAILABLE honesty: explicit UNAVAILABLE, never 0% *)
  let m_unavail =
    {
      m0 with
      lang = Say.Lang_en;
      runtime =
        Pulse_scorecard.apply_reliability_scorecard ~observed_at:t0
          Wire_reliability_scorecard.Unavailable m0.runtime;
    }
  in
  (match Pulse_scorecard.reliability_scorecard_view m_unavail with
  | Pulse_scorecard.Reliability_unavailable -> ()
  | Pulse_scorecard.Reliability_loading
  | Pulse_scorecard.Reliability_unreported
  | Pulse_scorecard.Reliability_failed _
  | Pulse_scorecard.Reliability_available _ ->
      Alcotest.fail "expected Reliability_unavailable");
  let rel_grid = Cell_grid.create ~cols:72 ~rows:10 in
  Pulse_reliability_view.render_reliability_panel rel_grid ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:72 ~h:10) ~theme ~model:m_unavail
    ~bp:Layout.Standard;
  let rel_txt = grid_all_text rel_grid in
  Alcotest.(check bool) "UNAVAILABLE banner rendered" true
    (contains_substring ~needle:"UNAVAILABLE" rel_txt);
  Alcotest.(check bool) "UNAVAILABLE never synthesizes 0%" false
    (contains_substring ~needle:"0%" rel_txt)

let test_causal_waterfall_fetch_reserve_turn_step_and_staleness () =
  let m0 = initial_keepers_on_runtime () in
  (* Press [t] to move Trace_runtime -> Trace_causal *)
  let m1, cmds1 = Update.step ~now:t0 m0 (Msg.Key_event (char_key "t")) in
  let ks1 = Keeper_context_store.get_keeper ~keeper:"alpha" m1.keeper_context in
  Alcotest.(check bool) "section advanced to Trace_causal" true
    (Keeper_context_store.equal_trace_section ks1.trace_section
       Keeper_context_store.Trace_causal);
  let turn_ref_1, gen_1 =
    match find_causal_cmd ~keeper:"alpha" cmds1 with
    | Some pair -> pair
    | None -> Alcotest.fail "expected Get_causal_waterfall command"
  in
  Alcotest.(check string) "first turn_ref is tr#2" "tr#2" turn_ref_1;
  Alcotest.(check bool) "reserve_first_reads marks causal_waterfall loading" true
    (Observed.is_loading ks1.causal_waterfall);
  let _m_tick, tick_cmds =
    Update.step ~now:t1 m1 (Msg.Tick { wall_unix = 1_700_000_010.0 })
  in
  Alcotest.(check bool) "tick emits zero causal_waterfall polling" false
    (Option.is_some (find_causal_cmd ~keeper:"alpha" tick_cmds));

  (* Stale Epoch reply is ignored *)
  let m_bad_epoch, _ =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = Epoch.next m1.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = turn_ref_1;
                 generation = gen_1;
                 result = Ok (sample_waterfall ~root_turn_ref:"tr#2" ());
               };
         })
  in
  Alcotest.(check bool) "stale epoch reply ignored" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m_bad_epoch.keeper_context)));

  (* Step turn older (<) -> tr#1 before gen_1 replies *)
  let m2, cmds2 = Update.step ~now:t1 m1 (Msg.Key_event (char_key "<")) in
  let turn_ref_2, gen_2 =
    match find_causal_cmd ~keeper:"alpha" cmds2 with
    | Some pair -> pair
    | None -> Alcotest.fail "expected Get_causal_waterfall for tr#1"
  in
  Alcotest.(check string) "stepped turn_ref is tr#1" "tr#1" turn_ref_2;
  Alcotest.(check bool) "generation strictly increased" true (gen_2 > gen_1);

  (* Delayed reply for old turn/generation MUST be discarded *)
  let m_after_stale, _ =
    Update.step ~now:t2 m2
      (Msg.Http_reply
         {
           epoch = m2.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = turn_ref_1;
                 generation = gen_1;
                 result = Ok (sample_waterfall ~root_turn_ref:"tr#2" ());
               };
         })
  in
  Alcotest.(check bool) "stale (turn_ref, generation) reply discarded" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m_after_stale.keeper_context)));

  (* Current reply for tr#1 / gen_2 lands cleanly *)
  let m_loaded, _ =
    Update.step ~now:t3 m_after_stale
      (Msg.Http_reply
         {
           epoch = m_after_stale.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = turn_ref_2;
                 generation = gen_2;
                 result =
                   Ok (sample_waterfall ~truncated:true ~root_turn_ref:"tr#1" ());
               };
         })
  in
  match
    Keeper_context_store.causal_waterfall_for_selected_turn
      (Keeper_context_store.get_keeper ~keeper:"alpha" m_loaded.keeper_context)
  with
  | Some wf ->
      Alcotest.(check string) "loaded matching turn root_id" "turn:alpha:tr#1"
        wf.root_id;
      Alcotest.(check bool) "loaded truncated flag" true wf.truncated
  | None -> Alcotest.fail "expected matching causal waterfall to land"

let test_rbac_policy_and_epoch_purge () =
  let wf_req =
    Cmd.Get_causal_waterfall
      {
        keeper = "alpha";
        turn_ref = "tr#2";
        max_depth = Some 6;
        max_nodes = Some 64;
        generation = 1;
      }
  in
  Alcotest.(check bool) "admin can fetch reliability_scorecard" true
    (Rbac_policy.can_fetch_get Rbac.admin_session Cmd.Get_reliability_scorecard);
  Alcotest.(check bool) "worker can fetch reliability_scorecard" true
    (Rbac_policy.can_fetch_get Rbac.worker_session Cmd.Get_reliability_scorecard);
  Alcotest.(check bool) "player denied reliability_scorecard" false
    (Rbac_policy.can_fetch_get Rbac.player_session Cmd.Get_reliability_scorecard);
  Alcotest.(check bool) "admin can fetch causal_waterfall" true
    (Rbac_policy.can_fetch_get Rbac.admin_session wf_req);
  Alcotest.(check bool) "worker can fetch causal_waterfall" true
    (Rbac_policy.can_fetch_get Rbac.worker_session wf_req);
  Alcotest.(check bool) "player denied causal_waterfall" false
    (Rbac_policy.can_fetch_get Rbac.player_session wf_req);
  Alcotest.(check bool) "probing health denied causal_waterfall" false
    (Rbac_policy.can_fetch_get Rbac.Probing_health wf_req);

  (* Populate both reliability_scorecard and causal_waterfall *)
  let m0 = initial_keepers_on_runtime () in
  let m1, cmds1 = Update.step ~now:t0 m0 (Msg.Key_event (char_key "t")) in
  let tr, gen =
    match find_causal_cmd ~keeper:"alpha" cmds1 with
    | Some pair -> pair
    | None -> Alcotest.fail "expected causal waterfall cmd"
  in
  let m_populated, _ =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = m1.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = tr;
                 generation = gen;
                 result = Ok (sample_waterfall ~root_turn_ref:tr ());
               };
         })
  in
  let m_populated =
    {
      m_populated with
      runtime =
        Pulse_scorecard.apply_reliability_scorecard ~observed_at:t1
          sample_available_scorecard m_populated.runtime;
    }
  in
  Alcotest.(check bool) "precondition: both populated" true
    (Observed.is_value m_populated.runtime.reliability_scorecard
    && Option.is_some
         (Keeper_context_store.causal_waterfall_for_selected_turn
            (Keeper_context_store.get_keeper ~keeper:"alpha"
               m_populated.keeper_context)));

  (* 1. RBAC demotion to Worker scrubs causal_waterfall (privacy scope change) *)
  let m_worker =
    Update_session.purge_disallowed_state ~session:Rbac.worker_session
      m_populated
  in
  Alcotest.(check bool) "demotion to worker clears causal_waterfall" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m_worker.keeper_context)));

  (* 2. RBAC demotion to Player clears BOTH reliability_scorecard and causal_waterfall *)
  let m_player =
    Update_session.purge_disallowed_state ~session:Rbac.player_session
      m_populated
  in
  Alcotest.(check bool) "demotion to player clears reliability_scorecard" false
    (Observed.is_value m_player.runtime.reliability_scorecard);
  Alcotest.(check bool) "demotion to player clears causal_waterfall" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m_player.keeper_context)));

  (* 3. Account/session switch clears BOTH even across equal Admin privilege levels *)
  let other_admin =
    Rbac.Signed_in
      {
        principal = { Rbac.kind = Rbac.Human; id = "other-admin-account" };
        role = Rbac.Admin;
        binding = { Rbac.kind = Rbac.Session; id = "sess-other-admin" };
        auth_methods = Rbac.default_auth_methods;
      }
  in
  let m_switched, _ =
    Update_session.apply_auth_session_transition ~now:t2
      ~next_session:other_admin m_populated
  in
  Alcotest.(check bool) "account switch advances epoch" false
    (Epoch.equal m_populated.epoch m_switched.epoch);
  Alcotest.(check bool) "account switch clears reliability_scorecard" false
    (Observed.is_value m_switched.runtime.reliability_scorecard);
  Alcotest.(check bool) "account switch clears causal_waterfall" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m_switched.keeper_context)));

  (* 4. Epoch transition (leave_old_epoch via Update.step + token swap) clears BOTH *)
  let m_epoch_left, _ =
    Update.step ~now:t2 m_populated (Msg.Server_start_result (Ok ()))
  in
  Alcotest.(check bool) "leave_old_epoch advances epoch" false
    (Epoch.equal m_populated.epoch m_epoch_left.epoch);
  Alcotest.(check bool) "leave_old_epoch clears reliability_scorecard" false
    (Observed.is_value m_epoch_left.runtime.reliability_scorecard);
  Alcotest.(check bool) "leave_old_epoch clears causal_waterfall" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m_epoch_left.keeper_context)));
  let m_swapped, _ =
    Update_session.apply_runtime_token_swap ~now:t2 ~token:(Some "new-token")
      m_populated
  in
  Alcotest.(check bool) "token swap advances epoch" false
    (Epoch.equal m_populated.epoch m_swapped.epoch);
  Alcotest.(check bool) "token swap clears reliability_scorecard" false
    (Observed.is_value m_swapped.runtime.reliability_scorecard);
  Alcotest.(check bool) "token swap clears causal_waterfall" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m_swapped.keeper_context)))

let test_causal_tree_cycles_diamonds_ancestors_and_ascii () =
  let mk_node id depth keeper kind ?turn_ref ?gap () :
      Wire_causal_waterfall.node =
    {
      id;
      depth;
      keeper;
      kind;
      turn_ref;
      recorded_at = None;
      request_latency_ms = None;
      patch_id = None;
      cable_id = None;
      verification_id = None;
      gap;
    }
  in
  (* Cycle: a -> b -> a *)
  let cyc_wf : Wire_causal_waterfall.waterfall =
    {
      root_id = "a";
      scope_notice = Wire_causal_waterfall.default_scope_notice;
      truncated = false;
      nodes =
        [
          mk_node "a" 0 "alpha" Wire_causal_waterfall.Node_turn ~turn_ref:"t1" ();
          mk_node "b" 1 "beta" Wire_causal_waterfall.Node_turn ~turn_ref:"t2" ();
        ];
      edges =
        [
          {
            parent_id = "a";
            child_id = "b";
            kind = Wire_causal_waterfall.Edge_delegation;
          };
          {
            parent_id = "b";
            child_id = "a";
            kind = Wire_causal_waterfall.Edge_delegate_completion;
          };
        ];
    }
  in
  let cyc_tree = Causal_waterfall_tree.build cyc_wf in
  Alcotest.(check int) "cycle terminates with 3 rows (a, b, cycle->a)" 3
    (List.length cyc_tree.rows);
  let has_cycle_ref =
    List.exists
      (fun (r : Causal_waterfall_tree.tree_row) ->
        match r.kind with
        | Causal_waterfall_tree.Cycle_ref { target_id = "a"; _ } -> true
        | Causal_waterfall_tree.Cycle_ref _
        | Causal_waterfall_tree.Node_row _
        | Causal_waterfall_tree.Shared_ref _ ->
            false)
      cyc_tree.rows
  in
  Alcotest.(check bool) "cycle emits explicit Cycle_ref" true has_cycle_ref;

  (* Upstream ancestor + diamond DAG: anc -> root, root -> x, root -> y, x -> d, y -> d *)
  let dag_wf : Wire_causal_waterfall.waterfall =
    {
      root_id = "root";
      scope_notice = Wire_causal_waterfall.default_scope_notice;
      truncated = true;
      nodes =
        [
          mk_node "anc" 1 "parent" Wire_causal_waterfall.Node_turn
            ~turn_ref:"t0" ();
          mk_node "root" 0 "alpha" Wire_causal_waterfall.Node_turn
            ~turn_ref:"t1" ();
          mk_node "x" 1 "bx" Wire_causal_waterfall.Node_patchbay_passage ();
          mk_node "y" 1 "by" Wire_causal_waterfall.Node_verification ();
          mk_node "d" 2 "delta" Wire_causal_waterfall.Node_gap
            ~gap:Wire_causal_waterfall.Gap_unreadable ();
        ];
      edges =
        [
          {
            parent_id = "anc";
            child_id = "root";
            kind = Wire_causal_waterfall.Edge_delegation;
          };
          {
            parent_id = "root";
            child_id = "x";
            kind = Wire_causal_waterfall.Edge_patchbay_delivery;
          };
          {
            parent_id = "root";
            child_id = "y";
            kind = Wire_causal_waterfall.Edge_verification_submission;
          };
          {
            parent_id = "x";
            child_id = "d";
            kind = Wire_causal_waterfall.Edge_patchbay_wake;
          };
          {
            parent_id = "y";
            child_id = "d";
            kind = Wire_causal_waterfall.Edge_verification_followup;
          };
        ];
    }
  in
  let dag_tree = Causal_waterfall_tree.build dag_wf in
  Alcotest.(check int) "row_count matches built rows" (List.length dag_tree.rows)
    (Causal_waterfall_tree.row_count dag_wf);
  let has_shared =
    List.exists
      (fun (r : Causal_waterfall_tree.tree_row) ->
        match r.kind with
        | Causal_waterfall_tree.Shared_ref { target_id = "d"; _ } -> true
        | Causal_waterfall_tree.Shared_ref _
        | Causal_waterfall_tree.Node_row _
        | Causal_waterfall_tree.Cycle_ref _ ->
            false)
      dag_tree.rows
  in
  Alcotest.(check bool) "diamond emits Shared_ref" true has_shared;
  let root_marked =
    List.exists
      (fun (r : Causal_waterfall_tree.tree_row) ->
        match r.kind with
        | Causal_waterfall_tree.Node_row { node; is_root = true } ->
            String.equal node.id "root"
        | Causal_waterfall_tree.Node_row { is_root = false; _ }
        | Causal_waterfall_tree.Cycle_ref _
        | Causal_waterfall_tree.Shared_ref _ ->
            false)
      dag_tree.rows
  in
  Alcotest.(check bool) "root marked even with upstream ancestor" true
    root_marked;

  (* ASCII vs UTF-8 Glyph connectors *)
  let ascii_conn =
    Causal_waterfall_tree.format_connectors ~ascii:true
      [
        Causal_waterfall_tree.Pipe;
        Causal_waterfall_tree.Space;
        Causal_waterfall_tree.Tee;
        Causal_waterfall_tree.Corner;
      ]
  in
  let all_ascii =
    String.to_seq ascii_conn
    |> Seq.for_all (fun c -> Char.code c >= 32 && Char.code c < 127)
  in
  Alcotest.(check bool) "ASCII connectors strictly printable ASCII" true
    all_ascii;
  let utf8_conn =
    Causal_waterfall_tree.format_connectors ~ascii:false
      [ Causal_waterfall_tree.Tee; Causal_waterfall_tree.Corner ]
  in
  Alcotest.(check bool) "UTF-8 connectors use Glyph tree chars" true
    (contains_substring ~needle:(Glyph.to_utf8 Glyph.Tree_tee) utf8_conn
    && contains_substring ~needle:(Glyph.to_utf8 Glyph.Tree_corner) utf8_conn)

let test_causal_trace_rendering_and_small_screen_guards () =
  let m0 = initial_keepers_on_runtime () in
  let m1, cmds1 = Update.step ~now:t0 m0 (Msg.Key_event (char_key "t")) in
  let tr, gen =
    match find_causal_cmd ~keeper:"alpha" cmds1 with
    | Some pair -> pair
    | None -> Alcotest.fail "expected causal waterfall cmd"
  in
  let wf = sample_waterfall ~truncated:true ~root_turn_ref:tr () in
  let m_loaded, _ =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = m1.epoch;
           reply =
             Msg.Reply_causal_waterfall
               { keeper = "alpha"; turn_ref = tr; generation = gen; result = Ok wf };
         })
  in
  let theme = Theme.of_preset m_loaded.theme_preset in
  let wide_grid = Cell_grid.create ~cols:120 ~rows:24 in
  Keeper_trace_view.render_trace_tab wide_grid
    ~rect:(Rect.make ~x:0 ~y:0 ~w:120 ~h:24) ~theme ~model:m_loaded
    ~name:"alpha";
  let txt = grid_all_text wide_grid in
  Alcotest.(check bool) "renders fixed scope_notice banner" true
    (contains_substring ~needle:Wire_causal_waterfall.default_scope_notice txt);
  Alcotest.(check bool) "renders truncated banner" true
    (contains_substring ~needle:"truncated" txt);
  Alcotest.(check bool) "renders [ROOT] marker" true
    (contains_substring ~needle:"[ROOT]" txt);
  Alcotest.(check bool) "renders GAP markers" true
    (contains_substring ~needle:"GAP(" txt);

  (* Narrow 80x24 and 40x12 rendering safety *)
  let narrow_grid = Cell_grid.create ~cols:80 ~rows:24 in
  Keeper_trace_view.render_trace_tab narrow_grid
    ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:24) ~theme ~model:m_loaded
    ~name:"alpha";
  let tiny_grid = Cell_grid.create ~cols:40 ~rows:12 in
  Keeper_trace_view.render_trace_tab tiny_grid
    ~rect:(Rect.make ~x:0 ~y:0 ~w:40 ~h:12) ~theme ~model:m_loaded
    ~name:"alpha";

  (* Too-small (<40x12) key guard blocks non-quit keys like [t] and [<] *)
  let m_tiny, _ =
    Update.step ~now:t2 m_loaded (Msg.Resize { cols = 38; rows = 10 })
  in
  let m_after_t, cmds_t =
    Update.step ~now:t3 m_tiny (Msg.Key_event (char_key "t"))
  in
  Alcotest.(check bool) "too-small viewport blocks [t] section cycle" true
    (Keeper_context_store.equal_trace_section
       (Keeper_context_store.get_keeper ~keeper:"alpha" m_after_t.keeper_context)
         .trace_section
       Keeper_context_store.Trace_causal);
  Alcotest.(check int) "too-small viewport emits no fetch cmds on [t]" 0
    (List.length cmds_t)

let () =
  Alcotest.run "causal_and_scorecard_store"
    [
      ( "reliability_scorecard"
      , [
          Alcotest.test_case "Pulse fetch, reserve, manual refresh, zero tick poll"
            `Quick test_reliability_fetch_reserve_refresh_and_no_tick_poll;
          Alcotest.test_case
            "strict tier separation, UNAVAILABLE/None honesty, safety alert & render"
            `Quick test_scorecard_tier_separation_honesty_and_rendering;
        ] );
      ( "causal_waterfall"
      , [
          Alcotest.test_case "Trace_causal fetch, reserve, turn step & stale discard"
            `Quick test_causal_waterfall_fetch_reserve_turn_step_and_staleness;
          Alcotest.test_case "RBAC policy, demotion, account switch & epoch purge"
            `Quick test_rbac_policy_and_epoch_purge;
          Alcotest.test_case "cycle-safe, diamond DAG, ancestor & ASCII connectors"
            `Quick test_causal_tree_cycles_diamonds_ancestors_and_ascii;
          Alcotest.test_case
            "scope_notice, GAP, truncated rendering & small-screen guard" `Quick
            test_causal_trace_rendering_and_small_screen_guards;
        ] );
    ]
