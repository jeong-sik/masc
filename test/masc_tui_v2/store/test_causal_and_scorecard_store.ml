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

let grid_row_text (grid : Cell_grid.t) y =
  let cols = Cell_grid.cols grid in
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
  Buffer.contents buf

let grid_all_text (grid : Cell_grid.t) =
  let rows = Cell_grid.rows grid in
  List.init rows (grid_row_text grid) |> String.concat "\n"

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

let has_context_turn_records_cmd ~keeper cmds =
  List.exists
    ((function
      | Cmd.Http_get
          { req = Cmd.Get_keeper_context_turn_records { keeper = k; _ }; _ }
        when String.equal k keeper ->
          true
      | _ -> false)
    [@warning "-4"])
    cmds

let sample_keeper ?(company = "core") name : Wire_keepers_roster.keeper_summary =
  {
    name;
    group = Some company;
    company;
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
  let compact_txt = grid_all_text compact_grid in
  Alcotest.(check bool) "80x24 Compact renders Official External tier" true
    (contains_substring ~needle:"공식 외부" compact_txt);
  Alcotest.(check bool) "80x24 Compact renders Internal Smoke tier" true
    (contains_substring ~needle:"내부 스모크" compact_txt);
  Alcotest.(check bool) "80x24 Compact renders safety violation signal" true
    (contains_substring ~needle:"safety 2/20" compact_txt);

  (* Geometry preservation on tight Micro/Compact heights: never steal vertical
     rows from Attention, Companies, or Goals when World has < 4 rows. *)
  let sample_ask : Wire_approvals.ask_row =
    {
      ask_id = "ask-pulse-tight";
      keeper = "alpha";
      asked_at = 1_700_000_000.0;
      context = None;
      questions =
        [
          {
            question_id = "q-1";
            header = "Confirm";
            prompt = "Proceed?";
            mode = Wire_approvals.Ask_single;
            allow_free_text = false;
            free_text_hint = None;
            choices =
              [
                { choice_id = "c1"; label = "Yes"; description = None };
              ];
          };
        ];
      resolution = Wire_approvals.Ask_open;
      viewer_can_answer = true;
    }
  in
  let m_populated_empty_attn =
    let fleet =
      Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha" ]
        m_avail.fleet
    in
    { m_avail with fleet }
  in
  let groups_single =
    Pulse_companies_view.company_groups_for_pulse m_populated_empty_attn
  in
  (* (a) 40x12 Pulse area (empty Attention): Goals keeps >= 2 rows (title border intact) *)
  let micro_rect = Rect.make ~x:0 ~y:0 ~w:40 ~h:12 in
  let micro_cards =
    Pulse_layout.card_rects ~bp:Layout.Micro ~groups:groups_single
      m_populated_empty_attn micro_rect
  in
  Alcotest.(check bool) "40x12 empty Attention keeps Goals >= 2 rows" true
    (micro_cards.goals.h >= 2);
  Alcotest.(check int) "40x12 empty Attention leaves reliability slot empty (uses Hero strip)"
    0 micro_cards.reliability.h;
  Alcotest.(check int) "40x12 Hero band has 3 rows (row 2 hosts reliability strip)"
    3 micro_cards.hero.h;

  (* (b) App-chrome-subtracted 10-row Pulse area (40x10) with Attention items:
     Companies keeps >= 3 rows (>= 1 interior content row) *)
  let m_with_attn =
    {
      m_populated_empty_attn with
      work =
        Work_store.apply_asks ~observed_at:t0 [ sample_ask ]
          m_populated_empty_attn.work;
    }
    |> Model.rebuild_attention
  in
  let chrome_micro_rect = Rect.make ~x:0 ~y:1 ~w:40 ~h:10 in
  let chrome_micro_cards =
    Pulse_layout.card_rects ~bp:Layout.Micro ~groups:groups_single m_with_attn
      chrome_micro_rect
  in
  Alcotest.(check int) "40x10 with Attention keeps Attention at 4 rows" 4
    chrome_micro_cards.attention.h;
  Alcotest.(check bool) "40x10 with Attention keeps Companies >= 3 rows (>= 1 interior row)"
    true (chrome_micro_cards.companies.h >= 3);
  Alcotest.(check int) "40x10 with Attention leaves reliability slot empty" 0
    chrome_micro_cards.reliability.h;

  (* (c) 80x24 grid (20-row Pulse area, 4-row Attention, Companies cap >= 7):
     Goals stays 5 rows (not shrunk to 4) *)
  let m_crowded_compact =
    let five_keepers =
      [
        sample_keeper ~company:"co-1" "k1";
        sample_keeper ~company:"co-2" "k2";
        sample_keeper ~company:"co-3" "k3";
        sample_keeper ~company:"co-4" "k4";
        sample_keeper ~company:"co-5" "k5";
      ]
    in
    let fleet =
      Fleet_roster.apply_keepers ~observed_at:t0 five_keepers m_avail.fleet
    in
    let work =
      Work_store.apply_asks ~observed_at:t0 [ sample_ask ] m_avail.work
    in
    { m_avail with fleet; work } |> Model.rebuild_attention
  in
  let groups_five =
    Pulse_companies_view.company_groups_for_pulse m_crowded_compact
  in
  let compact_20_rect = Rect.make ~x:0 ~y:2 ~w:80 ~h:20 in
  let compact_20_cards =
    Pulse_layout.card_rects ~bp:Layout.Compact ~groups:groups_five
      m_crowded_compact compact_20_rect
  in
  Alcotest.(check int) "80x20 crowded Compact keeps Attention at 4 rows" 4
    compact_20_cards.attention.h;
  Alcotest.(check bool) "80x20 crowded Compact keeps Companies >= 7 rows" true
    (compact_20_cards.companies.h >= 7);
  Alcotest.(check int) "80x20 crowded Compact keeps Goals at 5 rows (never shrunk to 4)"
    5 compact_20_cards.goals.h;
  Alcotest.(check int) "80x20 crowded Compact leaves reliability slot empty (uses Hero strip)"
    0 compact_20_cards.reliability.h;
  let compact_20_grid = Cell_grid.create ~cols:80 ~rows:24 in
  Screen_pulse.render ~model:m_crowded_compact ~cache ~rect:compact_20_rect
    compact_20_grid;
  let compact_20_strip_row =
    grid_row_text compact_20_grid (Rect.bottom compact_20_cards.hero - 1)
  in
  Alcotest.(check bool)
    "80x20 crowded Compact renders reliability strip on Hero divider row" true
    (contains_substring ~needle:"안전위반" compact_20_strip_row
    && contains_substring ~needle:"ext:85.0%" compact_20_strip_row
    && contains_substring ~needle:"smk:—" compact_20_strip_row);

  (* End-to-end 40x12 AND app-chrome-subtracted 40x10 Screen_pulse.render with
     populated Attention + Companies + Hero band: rows 0..1 preserve existing
     Hero data and row 2 renders the tier-separated Reliability Scorecard strip
     for all states without stealing vertical rows. *)
  let warn = Glyph.to_utf8 Glyph.Warning_triangle in
  let render_micro_at ~rect model =
    let g = Cell_grid.create ~cols:40 ~rows:12 in
    Screen_pulse.render ~model ~cache ~rect g;
    let strip_y = rect.Rect.y + 2 in
    let hero_rows_01 =
      grid_row_text g rect.Rect.y ^ "\n" ^ grid_row_text g (rect.Rect.y + 1)
    in
    (hero_rows_01, grid_row_text g strip_y)
  in
  let with_scorecard_on (base : Model.t) sc =
    {
      base with
      runtime =
        Pulse_scorecard.apply_reliability_scorecard ~observed_at:t0 sc
          base.runtime;
    }
  in
  (* (4a) Single-tier safety violation at 40x12 AND chrome-subtracted 40x10 *)
  let micro_hero01, micro_rel_row =
    render_micro_at ~rect:micro_rect m_populated_empty_attn
  in
  Alcotest.(check bool) "40x12 Hero rows 0..1 preserve existing Fleet data" true
    (contains_substring ~needle:"플릿" micro_hero01
    && contains_substring ~needle:"1/1" micro_hero01);
  Alcotest.(check bool)
    "40x12 Micro renders single-tier safety violation on scorecard strip row" true
    (contains_substring ~needle:warn micro_rel_row
    && contains_substring ~needle:"위반" micro_rel_row
    && contains_substring ~needle:("ext:85.0% " ^ warn ^ "2") micro_rel_row
    && contains_substring ~needle:"smk:—" micro_rel_row);
  let chrome_hero01, chrome_rel_row =
    render_micro_at ~rect:chrome_micro_rect m_with_attn
  in
  Alcotest.(check bool)
    "40x10 chrome-subtracted Micro preserves Hero rows 0..1 and renders strip row"
    true
    (contains_substring ~needle:"플릿" chrome_hero01
    && contains_substring ~needle:("ext:85.0% " ^ warn ^ "2") chrome_rel_row
    && contains_substring ~needle:"smk:—" chrome_rel_row);

  (* (4b) Dual-tier safety violations at 40x12 keep official vs smoke separate (never summed to 3) *)
  let dual_violation_scorecard =
    match sample_available_scorecard with
    | Wire_reliability_scorecard.Available av ->
        let smoke_with_violation =
          Option.map
            (fun (sm : Wire_reliability_scorecard.tier) ->
              { sm with safety_measured = 5; safety_violations = 1 })
            av.internal_smoke
        in
        Wire_reliability_scorecard.Available
          { av with internal_smoke = smoke_with_violation }
    | Wire_reliability_scorecard.Unavailable -> sample_available_scorecard
  in
  let m_dual = with_scorecard_on m_with_attn dual_violation_scorecard in
  let _dual_hero01, dual_rel_row =
    render_micro_at ~rect:micro_rect m_dual
  in
  Alcotest.(check bool)
    "40x12 dual-tier safety violations stay separate on scorecard strip row (never summed to 3)"
    true
    (contains_substring ~needle:("ext:85.0% " ^ warn ^ "2") dual_rel_row
    && contains_substring ~needle:("smk:— " ^ warn ^ "1") dual_rel_row
    && not (contains_substring ~needle:(warn ^ "3") dual_rel_row));

  (* (1) Violation-free measured tiers at 40x12 & 40x10 render distinct ext vs smk pass rates on strip row *)
  let clean_measured_scorecard =
    Wire_reliability_scorecard.Available
      {
        campaign_id = Some "camp-clean";
        generated_at = Some "2027-01-02T00:00:00Z";
        official_external =
          Some
            {
              suites_count = 1;
              safety_measured = 10;
              safety_violations = 0;
              episodes = 10;
              scored_episodes = 10;
              unscored_episodes = 0;
              passed = 9;
              run_pass_rate = Some 0.9;
              cohorts = [];
            };
        internal_smoke =
          Some
            {
              suites_count = 1;
              safety_measured = 4;
              safety_violations = 0;
              episodes = 4;
              scored_episodes = 4;
              unscored_episodes = 0;
              passed = 2;
              run_pass_rate = Some 0.5;
              cohorts = [];
            };
      }
  in
  let m_clean_micro = with_scorecard_on m_with_attn clean_measured_scorecard in
  let _clean_hero01, clean_rel_row =
    render_micro_at ~rect:micro_rect m_clean_micro
  in
  Alcotest.(check bool)
    "40x12 Micro renders violation-free tier-separated pass rates on strip row"
    true
    (contains_substring ~needle:"ext:90.0%" clean_rel_row
    && contains_substring ~needle:"smk:50.0%" clean_rel_row
    && not (contains_substring ~needle:warn clean_rel_row));
  let _clean_chrome_hero01, clean_chrome_rel_row =
    render_micro_at ~rect:chrome_micro_rect m_clean_micro
  in
  Alcotest.(check bool)
    "40x10 chrome-subtracted Micro renders violation-free pass rates on strip row"
    true
    (contains_substring ~needle:"ext:90.0%" clean_chrome_rel_row
    && contains_substring ~needle:"smk:50.0%" clean_chrome_rel_row
    && not (contains_substring ~needle:warn clean_chrome_rel_row));

  (* (2) Unmeasured (None / absent) tiers at 40x12 render explicit — on strip row and never 0% *)
  let unmeasured_scorecard =
    Wire_reliability_scorecard.Available
      {
        campaign_id = Some "camp-unmeasured";
        generated_at = None;
        official_external = None;
        internal_smoke =
          Some
            {
              suites_count = 1;
              safety_measured = 0;
              safety_violations = 0;
              episodes = 3;
              scored_episodes = 0;
              unscored_episodes = 3;
              passed = 0;
              run_pass_rate = None;
              cohorts = [];
            };
      }
  in
  let m_unmeas_micro = with_scorecard_on m_with_attn unmeasured_scorecard in
  let _unmeas_hero01, unmeas_rel_row =
    render_micro_at ~rect:micro_rect m_unmeas_micro
  in
  Alcotest.(check bool)
    "40x12 Micro renders explicit — for unmeasured tiers on strip row without 0%"
    true
    (contains_substring ~needle:"ext:—" unmeas_rel_row
    && contains_substring ~needle:"smk:—" unmeas_rel_row
    && not (contains_substring ~needle:"0%" unmeas_rel_row));

  (* (3) UNAVAILABLE scorecard at 40x12 & 40x10 renders UNAVAILABLE explicitly on strip row and never 0% *)
  let m_unavail_micro =
    with_scorecard_on m_with_attn Wire_reliability_scorecard.Unavailable
  in
  let _unavail_hero01, unavail_rel_row =
    render_micro_at ~rect:micro_rect m_unavail_micro
  in
  Alcotest.(check bool)
    "40x12 Micro renders UNAVAILABLE explicitly on strip row without 0%" true
    (contains_substring ~needle:"UNAVAILABLE" unavail_rel_row
    && not (contains_substring ~needle:"0%" unavail_rel_row));
  let _unavail_chrome_hero01, unavail_chrome_rel_row =
    render_micro_at ~rect:chrome_micro_rect m_unavail_micro
  in
  Alcotest.(check bool)
    "40x10 chrome-subtracted Micro renders UNAVAILABLE on strip row without 0%"
    true
    (contains_substring ~needle:"UNAVAILABLE" unavail_chrome_rel_row
    && not (contains_substring ~needle:"0%" unavail_chrome_rel_row));

  (* (5) Failed scorecard read at 40x12 surfaces sanitized failure on strip row *)
  let m_failed_micro =
    {
      m_with_attn with
      lang = Say.Lang_en;
      runtime =
        {
          m_with_attn.runtime with
          reliability_scorecard =
            Observed.failed ~reason:"scorecard unavailable" ~retryable:true
              ~at:t0;
        };
    }
  in
  let _failed_hero01, failed_rel_row =
    render_micro_at ~rect:micro_rect m_failed_micro
  in
  Alcotest.(check bool)
    "40x12 Micro renders failed scorecard reason on strip row" true
    (contains_substring ~needle:warn failed_rel_row
    && contains_substring ~needle:"scorecard unavailable" failed_rel_row);

  (* Cohorts sharing suite_id, arm, and k across different dataset_revisions
     must render as distinct rows with their dataset revisions preserved. *)
  let mk_rev_cohort rev rate : Wire_reliability_scorecard.cohort =
    {
      suite_id = "local-smoke";
      harness = "masc";
      arm = "keeper-v2";
      profile_kind = "default";
      settings_id = "unspecified";
      dataset_revisions = [ rev ];
      k = 3;
      pass_at_1 = Some rate;
      pass_at_k = Some rate;
      pass_hat_k = None;
      episodes = 2;
      scored_episodes = 2;
      unscored_episodes = 0;
      passed = if rate >= 0.9 then 2 else 1;
      run_pass_rate = Some rate;
    }
  in
  let rev_scorecard =
    Wire_reliability_scorecard.Available
      {
        campaign_id = Some "camp-revs";
        generated_at = Some "2027-01-02T00:00:00Z";
        official_external = None;
        internal_smoke =
          Some
            {
              suites_count = 1;
              safety_measured = 4;
              safety_violations = 0;
              episodes = 4;
              scored_episodes = 4;
              unscored_episodes = 0;
              passed = 3;
              run_pass_rate = Some 0.75;
              cohorts =
                [
                  mk_rev_cohort "rev-2026-12" 1.0;
                  mk_rev_cohort "rev-2027-01" 0.5;
                ];
            };
      }
  in
  let m_revs =
    {
      m0 with
      lang = Say.Lang_en;
      runtime =
        Pulse_scorecard.apply_reliability_scorecard ~observed_at:t0
          rev_scorecard m0.runtime;
    }
  in
  (match Pulse_scorecard.reliability_scorecard_view m_revs with
  | Pulse_scorecard.Reliability_available
      { view = { internal_smoke = Pulse_scorecard.Tier_present sm; _ }; _ } ->
      Alcotest.(check (list (list string)))
        "dataset_revisions preserved per cohort"
        [ [ "rev-2026-12" ]; [ "rev-2027-01" ] ]
        (List.map
           (fun (c : Pulse_scorecard.reliability_cohort_row) ->
             c.dataset_revisions)
           sm.cohorts)
  | Pulse_scorecard.Reliability_available
      { view = { internal_smoke = Pulse_scorecard.Tier_absent _; _ }; _ }
  | Pulse_scorecard.Reliability_loading
  | Pulse_scorecard.Reliability_unreported
  | Pulse_scorecard.Reliability_failed _
  | Pulse_scorecard.Reliability_unavailable ->
      Alcotest.fail "expected internal_smoke tier with revision cohorts");
  let rev_grid = Cell_grid.create ~cols:80 ~rows:10 in
  Pulse_reliability_view.render_reliability_panel rev_grid ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:80 ~h:10) ~theme ~model:m_revs
    ~bp:Layout.Standard;
  let rev_txt = grid_all_text rev_grid in
  Alcotest.(check bool) "renders first dataset revision distinctly" true
    (contains_substring ~needle:"local-smoke@rev-2026-12" rev_txt
    && contains_substring ~needle:"100.0%" rev_txt);
  Alcotest.(check bool) "renders second dataset revision distinctly" true
    (contains_substring ~needle:"local-smoke@rev-2027-01" rev_txt
    && contains_substring ~needle:"50.0%" rev_txt);

  (* 1-row compact strip fallback keeps tier-separated rates & safety alert *)
  let strip_grid = Cell_grid.create ~cols:60 ~rows:1 in
  Pulse_reliability_view.render_reliability_panel strip_grid ~cache
    ~rect:(Rect.make ~x:0 ~y:0 ~w:60 ~h:1) ~theme ~model:m_avail
    ~bp:Layout.Compact;
  let strip_txt = grid_all_text strip_grid in
  Alcotest.(check bool) "1-row compact strip shows tier-separated rates and violation"
    true
    (contains_substring ~needle:"ext:85.0%" strip_txt
    && contains_substring ~needle:"smk:—" strip_txt
    && contains_substring ~needle:(Glyph.to_utf8 Glyph.Warning_triangle) strip_txt);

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
  (match
    Keeper_context_store.causal_waterfall_for_selected_turn
      (Keeper_context_store.get_keeper ~keeper:"alpha" m_loaded.keeper_context)
  with
  | Some wf ->
      Alcotest.(check string) "loaded matching turn root_id" "turn:alpha:tr#1"
        wf.root_id;
      Alcotest.(check bool) "loaded truncated flag" true wf.truncated
  | None -> Alcotest.fail "expected matching causal waterfall to land");

  (* Same-turn older-generation late response (< then >): step back to tr#2
     (gen_3 > gen_2 > gen_1); late reply carrying same turn_ref=tr#2 with old
     gen_1 MUST be discarded while gen_3 lands. *)
  let m3, cmds3 = Update.step ~now:t3 m2 (Msg.Key_event (char_key ">")) in
  let turn_ref_3, gen_3 =
    match find_causal_cmd ~keeper:"alpha" cmds3 with
    | Some pair -> pair
    | None -> Alcotest.fail "expected Get_causal_waterfall stepping back to tr#2"
  in
  Alcotest.(check string) "stepped back to tr#2" "tr#2" turn_ref_3;
  Alcotest.(check bool) "generation increased across < then >" true
    (gen_3 > gen_2 && gen_2 > gen_1);
  let m3_after_old_gen, _ =
    Update.step ~now:t3 m3
      (Msg.Http_reply
         {
           epoch = m3.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = turn_ref_3;
                 generation = gen_1;
                 result =
                   Ok (sample_waterfall ~truncated:true ~root_turn_ref:"tr#2" ());
               };
         })
  in
  Alcotest.(check bool) "same-turn older-generation late reply discarded" true
    (Option.is_none
       (Keeper_context_store.causal_waterfall_for_selected_turn
          (Keeper_context_store.get_keeper ~keeper:"alpha"
             m3_after_old_gen.keeper_context)));
  let m3_loaded, _ =
    Update.step ~now:t3 m3_after_old_gen
      (Msg.Http_reply
         {
           epoch = m3_after_old_gen.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = turn_ref_3;
                 generation = gen_3;
                 result =
                   Ok (sample_waterfall ~truncated:false ~root_turn_ref:"tr#2" ());
               };
         })
  in
  (match
    Keeper_context_store.causal_waterfall_for_selected_turn
      (Keeper_context_store.get_keeper ~keeper:"alpha" m3_loaded.keeper_context)
  with
  | Some wf ->
      Alcotest.(check string) "current gen_3 lands on tr#2" "turn:alpha:tr#2"
        wf.root_id;
      Alcotest.(check bool) "current gen_3 payload preserved" false wf.truncated
  | None -> Alcotest.fail "expected gen_3 causal waterfall to land");

  (* Post-failure re-entry behavior:
     - 503 (Causal history unavailable -> retryable=true) re-fetches on pane re-entry
     - 400 (invalid turnRef -> retryable=false) does NOT auto-refetch on re-entry; [r] retries
     - 403 (forbidden -> auth_denied=true) does NOT auto-refetch on re-entry *)
  let reenter_pane m =
    let m_away, _ = Update.step ~now:t2 m (Msg.Key_event (char_key "1")) in
    Update.step ~now:t3 m_away (Msg.Key_event (char_key "4"))
  in
  let settle_err status body =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = m1.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = turn_ref_1;
                 generation = gen_1;
                 result =
                   Error (Msg.Http_error { status; body; api_error = None });
               };
         })
  in
  let m_503, _ = settle_err 503 "Causal history unavailable" in
  let _m_503_re, cmds_503_re = reenter_pane m_503 in
  Alcotest.(check bool) "503 retryable failure re-fetches on pane re-entry" true
    (Option.is_some (find_causal_cmd ~keeper:"alpha" cmds_503_re));

  let m_400, _ = settle_err 400 "invalid turnRef" in
  let m_400_re, cmds_400_re = reenter_pane m_400 in
  Alcotest.(check bool) "400 non-retryable failure skips auto-refetch on re-entry"
    false
    (Option.is_some (find_causal_cmd ~keeper:"alpha" cmds_400_re));
  let _m_400_manual, cmds_400_manual =
    Update.step ~now:t3 m_400_re (Msg.Key_event (char_key "r"))
  in
  Alcotest.(check bool) "400 failure still allows explicit manual [r] retry" true
    (Option.is_some (find_causal_cmd ~keeper:"alpha" cmds_400_manual));

  let m_403, _ = settle_err 403 "forbidden" in
  let ks_403 =
    Keeper_context_store.get_keeper ~keeper:"alpha" m_403.keeper_context
  in
  Alcotest.(check bool) "403 marks causal_waterfall_auth_denied" true
    ks_403.causal_waterfall_auth_denied;
  let _m_403_re, cmds_403_re = reenter_pane m_403 in
  Alcotest.(check bool) "403 denied skips auto-refetch on pane re-entry" false
    (Option.is_some (find_causal_cmd ~keeper:"alpha" cmds_403_re));

  (* SSE Keeper_turn_complete while viewing latest turn (index 0) on Trace_causal:
     reloads turn_records first and defers Get_causal_waterfall until the new
     turn list lands, avoiding a redundant fetch of the previous turn. *)
  let sse_turn_complete =
    Msg.Sse_event
      {
        epoch = m3_loaded.epoch;
        event =
          Msg.Sse_observer_delivery
            {
              cursor = Some 42;
              decoded =
                Wire_observer.Event
                  (Wire_observer.Keeper_turn_complete
                     {
                       keeper = "alpha";
                       turn = Some 3;
                       model = Some "claude-opus";
                       input_tokens = None;
                       cache_read_tokens = None;
                       cache_creation_tokens = None;
                       output_tokens = None;
                       cost_usd = None;
                       tool_calls = None;
                       at_unix = 1_700_000_020.0;
                     });
            };
      }
  in
  let m_after_sse, cmds_sse = Update.step ~now:t3 m3_loaded sse_turn_complete in
  Alcotest.(check bool) "SSE turn-complete reloads turn_records" true
    (has_context_turn_records_cmd ~keeper:"alpha" cmds_sse);
  Alcotest.(check bool)
    "SSE turn-complete on latest turn defers redundant causal waterfall fetch"
    false
    (Option.is_some (find_causal_cmd ~keeper:"alpha" cmds_sse));
  let updated_page : Wire_turn_records.turn_records_page =
    let base = sample_turn_records_page ~keeper:"alpha" in
    let r3 = sample_turn_record ~keeper:"alpha" ~trace_id:"tr" ~absolute_turn:3 in
    {
      base with
      count = 3;
      entries =
        { Wire_turn_records.record = r3; diff_vs_prev = None } :: base.entries;
    }
  in
  let _m_after_turns, cmds_after_turns =
    Update.step ~now:t3 m_after_sse
      (Msg.Http_reply
         {
           epoch = m_after_sse.epoch;
           reply =
             Msg.Reply_keeper_context_turn_records
               { keeper = "alpha"; result = Ok updated_page };
         })
  in
  match find_causal_cmd ~keeper:"alpha" cmds_after_turns with
  | Some (new_ref, _) ->
      Alcotest.(check string)
        "turn_records reply triggers single waterfall fetch for new latest turn"
        "tr#3" new_ref
  | None ->
      Alcotest.fail
        "expected Get_causal_waterfall for tr#3 once turn_records landed"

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

let sample_repo () : Wire_infra.repository =
  {
    id = "repo-masc";
    name = "masc";
    url = "https://github.com/jeong-sik/masc";
    resolved_local_path = "/srv/repos/masc";
    default_branch = Some "main";
    status = Wire_infra.Repo_active;
    keepers = [ "alpha" ];
    auto_sync = false;
    pulls = Wire_infra.Pulls_not_read;
  }

let sample_repo_activity () : Wire_infra.repository_activity =
  {
    window_hours = 24.0;
    changes =
      [
        {
          path = "lib/a.ml";
          keeper = "alpha";
          turn_ref = Some "tr-old#7";
          change = Wire_infra.Change_write { content = "let a = 1\n" };
          line_evidence = None;
          succeeded = true;
        };
        {
          path = "lib/legacy.ml";
          keeper = "alpha";
          turn_ref = None;
          change = Wire_infra.Change_write { content = "let b = 2\n" };
          line_evidence = None;
          succeeded = true;
        };
      ];
    incomplete = 0;
    unattributed = 0;
  }

let initial_repos_changes_model () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
  in
  let fleet =
    Fleet_roster.apply_keepers ~observed_at:t0
      [ sample_keeper "alpha"; sample_keeper "beta" ]
      m0.fleet
  in
  let infra =
    m0.infra
    |> Infra_store.set_tab Nav.Infra_repos_changes
    |> Infra_store.apply_repositories ~observed_at:t0
         {
           repositories = [ sample_repo () ];
           reader_problem = None;
           repositories_error = None;
         }
    |> Infra_store.apply_repo_activity ~repo_id:"repo-masc" ~observed_at:t0
         (sample_repo_activity ())
  in
  {
    m0 with
    lang = Say.Lang_ko;
    nav = { m0.nav with workspace = Nav.Infra; pane_index = 0 };
    fleet;
    infra;
  }

let test_repo_change_jump_to_causal_waterfall_and_esc_return () =
  let m_p0 = initial_repos_changes_model () in
  (* Pane 0 (Registered Repos) keeps Enter as no-op *)
  let m_p0_enter, cmds_p0 =
    Update.step ~now:t0 m_p0 (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "pane 0 Enter stays in Infra" true
    (Nav.equal_workspace m_p0_enter.nav.workspace Nav.Infra);
  Alcotest.(check int) "pane 0 Enter emits no cmds" 0 (List.length cmds_p0);

  (* Move to pane 1 (Keeper File Changes): change 0 carries turn_ref = Some "tr-old#7" *)
  let m_p1 = { m_p0 with nav = { m_p0.nav with pane_index = 1 } } in
  let m_jumped, cmds_jump =
    Update.step ~now:t0 m_p1 (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter jumps to Keepers workspace" true
    (Nav.equal_workspace m_jumped.nav.workspace Nav.Keepers);
  Alcotest.(check (option string)) "selected keeper is fc.keeper" (Some "alpha")
    (Model.selected_keeper_name m_jumped);
  Alcotest.(check bool) "keeper dive tab is Keeper_trace" true
    (Nav.equal_keeper_tab m_jumped.fleet.keeper_dive_tab Nav.Keeper_trace);
  let ks_j =
    Keeper_context_store.get_keeper ~keeper:"alpha" m_jumped.keeper_context
  in
  Alcotest.(check bool) "trace section is Trace_causal" true
    (Keeper_context_store.equal_trace_section ks_j.trace_section
       Keeper_context_store.Trace_causal);
  Alcotest.(check (option string)) "pinned_causal_turn_ref set" (Some "tr-old#7")
    ks_j.pinned_causal_turn_ref;
  Alcotest.(check (option string)) "active_causal_turn_ref returns pinned"
    (Some "tr-old#7") (Keeper_context_store.active_causal_turn_ref ks_j);
  let tr_req, gen_req =
    match find_causal_cmd ~keeper:"alpha" cmds_jump with
    | Some pair -> pair
    | None ->
        Alcotest.fail
          "expected direct Get_causal_waterfall without waiting on turn_records"
  in
  Alcotest.(check string) "waterfall cmd targets pinned turn_ref" "tr-old#7"
    tr_req;
  Alcotest.(check bool) "causal_waterfall reserved as Loading" true
    (Observed.is_loading ks_j.causal_waterfall);

  (* Background turn_records arrives WITHOUT tr-old#7: must NOT discard in-flight pinned read *)
  let m_after_turns, _ =
    Update.step ~now:t1 m_jumped
      (Msg.Http_reply
         {
           epoch = m_jumped.epoch;
           reply =
             Msg.Reply_keeper_context_turn_records
               {
                 keeper = "alpha";
                 result = Ok (sample_turn_records_page ~keeper:"alpha");
               };
         })
  in
  let ks_t =
    Keeper_context_store.get_keeper ~keeper:"alpha" m_after_turns.keeper_context
  in
  Alcotest.(check (option string)) "pinned_causal_turn_ref survives turn_records"
    (Some "tr-old#7") ks_t.pinned_causal_turn_ref;
  Alcotest.(check bool) "in-flight pinned causal_waterfall stays Loading" true
    (Observed.is_loading ks_t.causal_waterfall);

  (* Reply for pinned tr-old#7 lands cleanly *)
  let wf = sample_waterfall ~root_turn_ref:"tr-old#7" () in
  let m_loaded, _ =
    Update.step ~now:t2 m_after_turns
      (Msg.Http_reply
         {
           epoch = m_after_turns.epoch;
           reply =
             Msg.Reply_causal_waterfall
               {
                 keeper = "alpha";
                 turn_ref = tr_req;
                 generation = gen_req;
                 result = Ok wf;
               };
         })
  in
  (match
     Keeper_context_store.causal_waterfall_for_selected_turn
       (Keeper_context_store.get_keeper ~keeper:"alpha" m_loaded.keeper_context)
   with
  | Some loaded ->
      Alcotest.(check string) "loaded pinned waterfall root_id"
        "turn:alpha:tr-old#7" loaded.root_id
  | None -> Alcotest.fail "expected pinned waterfall to land");

  (* Pinned Trace_causal renders clear pinned indicator & [< >] unpin hint (KO + EN) *)
  let theme = Theme.of_preset m_loaded.theme_preset in
  let pinned_grid_ko = Cell_grid.create ~cols:120 ~rows:24 in
  Keeper_trace_view.render_trace_tab pinned_grid_ko
    ~rect:(Rect.make ~x:0 ~y:0 ~w:120 ~h:24) ~theme ~model:m_loaded
    ~name:"alpha";
  let pinned_txt_ko = grid_all_text pinned_grid_ko in
  Alcotest.(check bool) "pinned KO Trace_causal shows [고정] indicator" true
    (contains_substring ~needle:"[고정]" pinned_txt_ko);
  Alcotest.(check bool) "pinned KO Trace_causal shows [< >] 해제 hint" true
    (contains_substring ~needle:"[< >] 해제" pinned_txt_ko);
  let m_loaded_en = { m_loaded with lang = Say.Lang_en } in
  let pinned_grid_en = Cell_grid.create ~cols:120 ~rows:24 in
  Keeper_trace_view.render_trace_tab pinned_grid_en
    ~rect:(Rect.make ~x:0 ~y:0 ~w:120 ~h:24) ~theme ~model:m_loaded_en
    ~name:"alpha";
  let pinned_txt_en = grid_all_text pinned_grid_en in
  Alcotest.(check bool) "pinned EN Trace_causal shows [pinned] indicator" true
    (contains_substring ~needle:"[pinned]" pinned_txt_en);
  Alcotest.(check bool) "pinned EN Trace_causal shows [< >] Unpin hint" true
    (contains_substring ~needle:"[< >] Unpin" pinned_txt_en);
  let card_ko =
    Keeper_card_frame.spec ~embedded:false ~tab:Nav.Keeper_trace ~activity:None
      ~model:m_loaded ~name:"alpha" None
  in
  Alcotest.(check bool) "pinned KO card hotkey shows 고정 해제" true
    (match card_ko.hotkey with
    | Some h -> contains_substring ~needle:"고정 해제" h
    | None -> false);
  let card_en =
    Keeper_card_frame.spec ~embedded:false ~tab:Nav.Keeper_trace ~activity:None
      ~model:m_loaded_en ~name:"alpha" None
  in
  Alcotest.(check bool) "pinned EN card hotkey shows Unpin" true
    (match card_en.hotkey with
    | Some h -> contains_substring ~needle:"Unpin" h
    | None -> false);

  (* Esc pops return frame back to Infra > Repos & Changes and clears pin *)
  let m_back, _ =
    Update.step ~now:t3 m_loaded (Msg.Key_event (mk_key Keymap.Input.Escape))
  in
  let m_back =
    if Nav.equal_workspace m_back.nav.workspace Nav.Keepers then
      fst
        (Update.step ~now:t3 m_back (Msg.Key_event (mk_key Keymap.Input.Escape)))
    else m_back
  in
  Alcotest.(check bool) "Esc returns to Infra workspace" true
    (Nav.equal_workspace m_back.nav.workspace Nav.Infra);
  Alcotest.(check bool) "Esc restores Infra_repos_changes tab" true
    (Nav.equal_infra_tab m_back.infra.active_tab Nav.Infra_repos_changes);
  Alcotest.(check int) "Esc restores pane 1" 1 m_back.nav.pane_index;
  Alcotest.(check (option string))
    "Esc return clears pinned_causal_turn_ref" None
    (Keeper_context_store.get_keeper ~keeper:"alpha" m_back.keeper_context)
      .pinned_causal_turn_ref;

  (* Change 1 has turn_ref = None -> Enter is a no-op *)
  let m_ch1, _ =
    Update.step ~now:t3 m_back (Msg.Key_event (mk_key Keymap.Input.Down))
  in
  Alcotest.(check int) "Down selects change 1" 1 m_ch1.infra.change_selected_index;
  let m_ch1_enter, cmds_ch1 =
    Update.step ~now:t3 m_ch1 (Msg.Key_event (mk_key Keymap.Input.Enter))
  in
  Alcotest.(check bool) "Enter on turn_ref=None stays in Infra" true
    (Nav.equal_workspace m_ch1_enter.nav.workspace Nav.Infra);
  Alcotest.(check int) "Enter on turn_ref=None emits 0 cmds" 0
    (List.length cmds_ch1)

let test_pinned_causal_turn_ref_lifecycle_and_rbac () =
  (* 1. RBAC: player_session cannot jump to Keeper_trace with causal_turn_ref *)
  let m_player =
    Model.initial ~auth_session:Rbac.player_session ~cols:140 ~rows:40 ()
  in
  let m_player = { m_player with nav = { m_player.nav with workspace = Nav.Infra } } in
  let m_denied, cmds_denied =
    Nav_jump.jump_to_keeper ~causal_turn_ref:"tr#1" m_player "alpha"
  in
  Alcotest.(check bool) "player jump stays in Infra" true
    (Nav.equal_workspace m_denied.nav.workspace Nav.Infra);
  Alcotest.(check int) "player jump emits 0 cmds" 0 (List.length cmds_denied);
  Alcotest.(check (option string)) "player jump does not pin turn_ref" None
    (Keeper_context_store.get_keeper ~keeper:"alpha" m_denied.keeper_context)
      .pinned_causal_turn_ref;

  (* 2. apply_turn_records syncs selected_turn_idx when pinned turn_ref is present *)
  let m0 = initial_repos_changes_model () in
  let m_pinned, _ =
    Nav_jump.jump_to_keeper ~causal_turn_ref:"tr#1" m0 "alpha"
  in
  let m_synced, _ =
    Update.step ~now:t1 m_pinned
      (Msg.Http_reply
         {
           epoch = m_pinned.epoch;
           reply =
             Msg.Reply_keeper_context_turn_records
               {
                 keeper = "alpha";
                 result = Ok (sample_turn_records_page ~keeper:"alpha");
               };
         })
  in
  let ks_synced =
    Keeper_context_store.get_keeper ~keeper:"alpha" m_synced.keeper_context
  in
  Alcotest.(check int) "apply_turn_records syncs selected_turn_idx to tr#1" 1
    ks_synced.selected_turn_idx;

  (* 3. [< >] turn step clears pinned_causal_turn_ref (both when moving and when clamped at idx 0) *)
  let m_pinned_old, _ =
    Nav_jump.jump_to_keeper ~causal_turn_ref:"tr-old#7" m_synced "alpha"
  in
  let m_stepped, cmds_step =
    Update.step ~now:t2 m_pinned_old (Msg.Key_event (char_key ">"))
  in
  let ks_stepped =
    Keeper_context_store.get_keeper ~keeper:"alpha" m_stepped.keeper_context
  in
  Alcotest.(check (option string)) "[>] clears pinned_causal_turn_ref" None
    ks_stepped.pinned_causal_turn_ref;
  Alcotest.(check (option string)) "[>] falls back to turn_records selection"
    (Some "tr#2") (Keeper_context_store.active_causal_turn_ref ks_stepped);
  Alcotest.(check bool) "[>] fetches unpinned turn waterfall" true
    (Option.is_some (find_causal_cmd ~keeper:"alpha" cmds_step));
  let m_pinned_at_0, _ =
    Nav_jump.jump_to_keeper ~causal_turn_ref:"tr-old#7" m_stepped "alpha"
  in
  let m_clamped_step, _ =
    Update.step ~now:t2 m_pinned_at_0 (Msg.Key_event (char_key ">"))
  in
  Alcotest.(check (option string))
    "[>] clears pin even when selected_turn_idx is already clamped at 0" None
    (Keeper_context_store.get_keeper ~keeper:"alpha"
       m_clamped_step.keeper_context)
      .pinned_causal_turn_ref;

  (* 4. clear_causal_waterfalls, RBAC purge, account switch, leave_old_epoch,
     normal jump_to_keeper, switch_workspace & roster switch all clear pin *)
  let check_cleared label (m_after : Model.t) =
    Alcotest.(check (option string)) (label ^ " clears pinned_causal_turn_ref")
      None
      (Keeper_context_store.get_keeper ~keeper:"alpha" m_after.keeper_context)
        .pinned_causal_turn_ref
  in
  let m_normal_jump, _ = Nav_jump.jump_to_keeper m_pinned_old "alpha" in
  check_cleared "normal jump_to_keeper (no causal_turn_ref)" m_normal_jump;
  let m_ws_switched, _ = Nav_jump.switch_workspace m_pinned_old Nav.Pulse in
  check_cleared "switch_workspace leaving Keepers" m_ws_switched;
  let m_roster_focus =
    { m_pinned_old with nav = { m_pinned_old.nav with pane_index = 0 } }
  in
  let m_roster_next, _ =
    Update.step ~now:t2 m_roster_focus (Msg.Key_event (mk_key Keymap.Input.Down))
  in
  Alcotest.(check (option string)) "roster Down moves to beta" (Some "beta")
    (Model.selected_keeper_name m_roster_next);
  check_cleared "roster keeper switch" m_roster_next;
  check_cleared "RBAC demotion to worker"
    (Update_session.purge_disallowed_state ~session:Rbac.worker_session
       m_pinned_old);
  check_cleared "RBAC demotion to player"
    (Update_session.purge_disallowed_state ~session:Rbac.player_session
       m_pinned_old);
  let other_admin =
    Rbac.Signed_in
      {
        principal = { Rbac.kind = Rbac.Human; id = "other-admin" };
        role = Rbac.Admin;
        binding = { Rbac.kind = Rbac.Session; id = "sess-other" };
        auth_methods = Rbac.default_auth_methods;
      }
  in
  let m_switched, _ =
    Update_session.apply_auth_session_transition ~now:t2
      ~next_session:other_admin m_pinned_old
  in
  check_cleared "account switch" m_switched;
  let m_epoch, _ =
    Update.step ~now:t2 m_pinned_old (Msg.Server_start_result (Ok ()))
  in
  check_cleared "leave_old_epoch" m_epoch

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
          Alcotest.test_case
            "Infra > Repos & Changes Enter jump to Causal Waterfall & Esc return"
            `Quick test_repo_change_jump_to_causal_waterfall_and_esc_return;
          Alcotest.test_case
            "pinned_causal_turn_ref sync, turn step, RBAC & epoch clearing"
            `Quick test_pinned_causal_turn_ref_lifecycle_and_rbac;
        ] );
    ]
