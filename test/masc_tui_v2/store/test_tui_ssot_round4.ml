open Masc_tui_core
open Masc_tui_protocol
open Masc_tui_store
open Masc_tui_ui

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L

let err_500 =
  Msg.Http_error { status = 500; body = "server error"; api_error = None }

let err_ws_mismatch =
  Msg.Workspace_mismatch
    {
      expected_instance = Some "inst-a";
      observed_instance = Some "inst-b";
      observed_workspace_sha256 = None;
      message = "workspace restarted";
    }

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
    context = Observed.unreported;
    total_turns = Observed.known ~observed_at:t0 1;
    last_turn_at_unix = Some 1_700_000_000.0;
    active_turn = None;
  }

let sample_health_row keeper_id : Wire_keeper_memory_health.keeper_memory_health_row =
  {
    keeper_id;
    revision = 3;
    facts = 12;
    observed_facts = 10;
    derived_facts = 2;
    support_invalidations = 0;
    snapshot_bytes = 2048;
    added = 1;
    removed = 0;
    snapshot_present = true;
    age_bins = None;
    facts_by_hour = [];
    librarian_failures = 0;
    vision_ingest_errors = 0;
    read_error = None;
    source_facts = 10;
    source_invalidations = 0;
    source_read_error = None;
    alerts = [];
  }

let sample_journal keeper : Wire_keeper_memory_journal.keeper_memory_journal =
  {
    keeper;
    returned = 0;
    undecodable_lines = 0;
    entries = [];
    activity = Wire_keeper_memory_journal.Activity_unreported;
  }

let sample_open_ask : Wire_approvals.ask_row =
  {
    ask_id = "ask-1";
    keeper = "alpha";
    asked_at = 1_700_000_000.0;
    context = None;
    questions =
      [
        {
          question_id = "q-1";
          header = "Approve";
          prompt = "Proceed?";
          mode = Wire_approvals.Ask_single;
          allow_free_text = false;
          free_text_hint = None;
          choices =
            [
              {
                choice_id = "yes";
                label = "Yes";
                description = None;
              };
            ];
        };
      ];
    resolution = Wire_approvals.Ask_open;
    viewer_can_answer = true;
  }

let is_fresh_idle (obs : _ Observed.t) =
  match obs with
  | Observed.Value { freshness = Observed.Fresh; reading = Observed.Idle; _ } ->
      true
  | Observed.Value _ | Observed.Loading _ | Observed.Absent
  | Observed.Unreported | Observed.Failed _ ->
      false

let is_stale_idle (obs : _ Observed.t) =
  match obs with
  | Observed.Value { freshness = Observed.Stale; reading = Observed.Idle; _ } ->
      true
  | Observed.Value _ | Observed.Loading _ | Observed.Absent
  | Observed.Unreported | Observed.Failed _ ->
      false

let rect_of_scope ~label m =
  match Memory_diagram.active_memory_scope_rect m with
  | Some (_, rect) -> rect
  | None -> Alcotest.fail (label ^ ": expected Some active_memory_scope_rect")

(* 1. Finding #2a: Memory_diagram.active_memory_scope_rect tracks sidebar resize
      via Pane_layout.body_rect on both Knowledge > Memory and Keepers > Memory,
      and Pane_layout.body_rect normalizes stale breakpoints. *)
let test_memory_diagram_sidebar_resize_parity () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:150 ~rows:40 () in
  let fleet =
    base.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha" ]
    |> Fleet_roster.select_keeper "alpha"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory
  in
  let m_knowledge =
    {
      base with
      fleet;
      nav = { base.nav with workspace = Nav.Knowledge; sidebar_open = Some true };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge;
    }
  in
  let m_keepers =
    {
      base with
      fleet;
      nav = { base.nav with workspace = Nav.Keepers; sidebar_open = Some true };
    }
  in
  let check_view ~label m0 =
    let body0 = Pane_layout.body_rect m0 in
    let rect0 = rect_of_scope ~label:(label ^ " base") m0 in
    let m_wider = Sidebar_layout.adjust_sidebar_width ~delta:8 m0 in
    let body_w = Pane_layout.body_rect m_wider in
    let rect_w = rect_of_scope ~label:(label ^ " +8") m_wider in
    let m_narrower = Sidebar_layout.adjust_sidebar_width ~delta:(-6) m0 in
    let body_n = Pane_layout.body_rect m_narrower in
    let rect_n = rect_of_scope ~label:(label ^ " -6") m_narrower in
    Alcotest.(check int) (label ^ ": +8 shifts body_rect.x by +8")
      (body0.x + 8) body_w.x;
    Alcotest.(check int) (label ^ ": +8 shrinks body_rect.w by 8")
      (body0.w - 8) body_w.w;
    Alcotest.(check int) (label ^ ": +8 shifts memory scope rect.x by +8")
      (rect0.x + 8) rect_w.x;
    Alcotest.(check int) (label ^ ": +8 shrinks memory scope rect.w by 8")
      (rect0.w - 8) rect_w.w;
    Alcotest.(check int) (label ^ ": -6 shifts memory scope rect.x by -6")
      (rect0.x - 6) rect_n.x;
    Alcotest.(check int) (label ^ ": -6 widens memory scope rect.w by 6")
      (rect0.w + 6) rect_n.w;
    Alcotest.(check int) (label ^ ": body/scope right-edge inset invariant (+8)")
      (body0.x + body0.w - (rect0.x + rect0.w))
      (body_w.x + body_w.w - (rect_w.x + rect_w.w));
    Alcotest.(check int) (label ^ ": body/scope right-edge inset invariant (-6)")
      (body0.x + body0.w - (rect0.x + rect0.w))
      (body_n.x + body_n.w - (rect_n.x + rect_n.w))
  in
  check_view ~label:"Knowledge > Memory" m_knowledge;
  check_view ~label:"Keepers > Memory" m_keepers;
  (* Synthetic model with stale breakpoint still normalizes identically *)
  let m_stale_bp = { m_knowledge with breakpoint = Model.Compact } in
  let b_clean = Pane_layout.body_rect m_knowledge in
  let b_stale = Pane_layout.body_rect m_stale_bp in
  Alcotest.(check bool)
    "Pane_layout.body_rect normalizes stale breakpoint to match Wide viewport"
    true (Rect.equal b_clean b_stale)

(* 2. Finding #2b: Chat_transcript.keeper_content_rect_size stays locked to
      Pane_layout.body_rect across collapsed/expanded composer, approval strip,
      resized sidebar, and embedded split. *)
let test_chat_transcript_geometry_ssot_parity () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:150 ~rows:40 () in
  let fleet =
    base.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0 [ sample_keeper "alpha" ]
    |> Fleet_roster.select_keeper "alpha"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
  in
  let m_collapsed =
    {
      base with
      fleet;
      nav = { base.nav with workspace = Nav.Keepers; sidebar_open = Some true };
    }
  in
  let expected_for ~embedded (m : Model.t) =
    let body = Pane_layout.body_rect m in
    let target =
      if embedded && Model.uses_keeper_split ~width:body.w m then
        let gap = Layout.card_gap_x m.breakpoint in
        let left_w =
          Sidebar_layout.keeper_split_left_width ~total_w:body.w ~gap m
        in
        match Layout.split_h_bp m.breakpoint body [ Layout.Fixed left_w; Layout.Flex 1 ] with
        | [ _; right ] -> right
        | [] | [ _ ] | _ :: _ :: _ :: _ -> body
      else body
    in
    let { Keeper_banner.content; _ } =
      Keeper_banner.panes ?name:(Model.selected_keeper_name m) ~embedded
        ~tab:m.fleet.keeper_dive_tab
        ~has_keeper:(Option.is_some (Fleet_roster.selected_keeper_summary m.fleet))
        m (Card.inner_rect target)
    in
    (content.w, content.h)
  in
  let check_parity ~label ~embedded m =
    let actual = Chat_transcript.keeper_content_rect_size ~embedded ~model:m in
    let expected = expected_for ~embedded m in
    Alcotest.(check (pair int int)) label expected actual;
    actual
  in
  let w_col, h_col =
    check_parity ~label:"collapsed composer" ~embedded:false m_collapsed
  in
  let m_expanded =
    let drafts =
      m_collapsed.drafts
      |> Drafts.set_active_keeper "alpha"
      |> Drafts.set_focus true
      |> Drafts.set_current_text "line 1\nline 2\nline 3\nline 4"
    in
    { m_collapsed with drafts }
  in
  let _, h_exp =
    check_parity ~label:"expanded multiline composer" ~embedded:false m_expanded
  in
  Alcotest.(check bool) "expanded multiline composer reduces chat content height"
    true (h_exp < h_col);
  let body_col = Pane_layout.body_rect m_collapsed in
  let m_approval_other =
    {
      m_collapsed with
      work =
        Work_store.apply_asks ~observed_at:t0
          [ { sample_open_ask with keeper = "beta" } ]
          m_collapsed.work;
    }
    |> Model.rebuild_attention
  in
  Alcotest.(check bool) "fast approval strip is active (other keeper)" true
    (Option.is_some
       (Fast_approval_strip.fast_approval_strip_item m_approval_other));
  Alcotest.(check int)
    "fast approval strip reduces Pane_layout.body_rect.h by 1"
    (body_col.h - 1) (Pane_layout.body_rect m_approval_other).h;
  let _, h_app_other =
    check_parity ~label:"with fast approval strip (other keeper)"
      ~embedded:false m_approval_other
  in
  Alcotest.(check int)
    "approval strip for another keeper reduces chat content height by 1"
    (h_col - 1) h_app_other;
  let m_approval_alpha =
    {
      m_collapsed with
      work =
        Work_store.apply_asks ~observed_at:t0 [ sample_open_ask ]
          m_collapsed.work;
    }
    |> Model.rebuild_attention
  in
  Alcotest.(check bool) "fast approval strip is active (selected keeper)" true
    (Option.is_some
       (Fast_approval_strip.fast_approval_strip_item m_approval_alpha));
  Alcotest.(check int)
    "fast approval strip reduces Pane_layout.body_rect.h by 1 (selected keeper)"
    (body_col.h - 1) (Pane_layout.body_rect m_approval_alpha).h;
  let _, h_app_alpha =
    check_parity ~label:"with fast approval strip + keeper HITL banner"
      ~embedded:false m_approval_alpha
  in
  Alcotest.(check int)
    "approval strip + selected keeper HITL banner reduce chat content height by 2"
    (h_col - 2) h_app_alpha;
  let m_sidebar_wide = Sidebar_layout.adjust_sidebar_width ~delta:8 m_collapsed in
  let w_sw, _ =
    check_parity ~label:"resized sidebar (+8)" ~embedded:false m_sidebar_wide
  in
  Alcotest.(check int) "sidebar +8 shrinks chat content width by 8"
    (w_col - 8) w_sw;
  ignore (check_parity ~label:"embedded split" ~embedded:true m_collapsed)

(* 3. Finding #3 (update_http_memory.ml): stale keeper errors neither leak
      false Toast_error/incidents nor swallow Workspace_mismatch. *)
let test_update_http_memory_stale_errors () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let fleet =
    base.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0
         [ sample_keeper "alpha"; sample_keeper "beta" ]
    |> Fleet_roster.select_keeper "beta"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory
  in
  let knowledge =
    base.knowledge
    |> Knowledge_memory_store.set_memory_diff_keeper (Some "beta")
    |> Knowledge_memory_store.apply_memory_health_keeper ~observed_at:t0
         ~keeper:"beta" (Some (sample_health_row "beta"))
    |> Knowledge_memory_store.apply_keeper_memory_journal ~observed_at:t0
         ~keeper:"beta" (sample_journal "beta")
  in
  let m0 =
    {
      base with
      fleet;
      knowledge;
      nav = { base.nav with workspace = Nav.Keepers };
    }
  in
  let deliver reply m =
    Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let incidents_before = Incidents.count m0.incidents in

  (* (a) Stale Reply_memory_health_keeper 500: zero toast, zero incident, beta slot untouched *)
  let m_h500, cmds_h500 =
    deliver
      (Msg.Reply_memory_health_keeper
         { keeper = "alpha"; result = Error err_500 })
      m0
  in
  Alcotest.(check bool) "stale health 500 leaves epoch unchanged" true
    (Epoch.equal m_h500.epoch m0.epoch);
  Alcotest.(check int) "stale health 500 records 0 incidents"
    incidents_before (Incidents.count m_h500.incidents);
  Alcotest.(check bool) "stale health 500 emits no toast" true
    (Option.is_none m_h500.toast);
  Alcotest.(check int) "stale health 500 emits 0 cmds" 0 (List.length cmds_h500);
  Alcotest.(check bool) "stale health 500 keeps beta health fresh" true
    (is_fresh_idle m_h500.knowledge.memory_health_keeper);

  (* (b) Stale Reply_memory_health_keeper Workspace_mismatch: bumps epoch,
         records incident, and marks domains stale-idle without failing beta *)
  let m_hws, _ =
    deliver
      (Msg.Reply_memory_health_keeper
         { keeper = "alpha"; result = Error err_ws_mismatch })
      m0
  in
  Alcotest.(check bool) "stale health Workspace_mismatch bumps epoch" true
    (not (Epoch.equal m_hws.epoch m0.epoch));
  Alcotest.(check bool) "stale health Workspace_mismatch records incident" true
    (Incidents.count m_hws.incidents > incidents_before);
  Alcotest.(check bool)
    "stale health Workspace_mismatch invalidates beta health to stale-idle (not failed)"
    true (is_stale_idle m_hws.knowledge.memory_health_keeper);

  (* (c) Stale Reply_keeper_memory_journal 500: zero toast, zero incident, beta journal untouched *)
  let m_j500, cmds_j500 =
    deliver
      (Msg.Reply_keeper_memory_journal
         { keeper = "alpha"; result = Error err_500 })
      m0
  in
  Alcotest.(check bool) "stale journal 500 leaves epoch unchanged" true
    (Epoch.equal m_j500.epoch m0.epoch);
  Alcotest.(check int) "stale journal 500 records 0 incidents"
    incidents_before (Incidents.count m_j500.incidents);
  Alcotest.(check bool) "stale journal 500 emits no toast" true
    (Option.is_none m_j500.toast);
  Alcotest.(check int) "stale journal 500 emits 0 cmds" 0 (List.length cmds_j500);
  Alcotest.(check bool) "stale journal 500 keeps beta journal fresh" true
    (is_fresh_idle m_j500.knowledge.keeper_memory_journal);

  (* (d) Stale Reply_keeper_memory_journal Workspace_mismatch: bumps epoch,
         records incident, and marks domains stale-idle without failing beta *)
  let m_jws, _ =
    deliver
      (Msg.Reply_keeper_memory_journal
         { keeper = "alpha"; result = Error err_ws_mismatch })
      m0
  in
  Alcotest.(check bool) "stale journal Workspace_mismatch bumps epoch" true
    (not (Epoch.equal m_jws.epoch m0.epoch));
  Alcotest.(check bool) "stale journal Workspace_mismatch records incident" true
    (Incidents.count m_jws.incidents > incidents_before);
  Alcotest.(check bool)
    "stale journal Workspace_mismatch invalidates beta journal to stale-idle (not failed)"
    true (is_stale_idle m_jws.knowledge.keeper_memory_journal)

let () =
  Alcotest.run "tui_ssot_round4"
    [
      ( "tui_ssot_round4"
      , [
          Alcotest.test_case
            "Memory_diagram.active_memory_scope_rect locks step with Pane_layout.body_rect across sidebar resize"
            `Quick test_memory_diagram_sidebar_resize_parity;
          Alcotest.test_case
            "Chat_transcript.keeper_content_rect_size stays aligned with Pane_layout.body_rect"
            `Quick test_chat_transcript_geometry_ssot_parity;
          Alcotest.test_case
            "Update_http_memory drops stale 500 cleanly and routes stale Workspace_mismatch"
            `Quick test_update_http_memory_stale_errors;
        ] );
    ]
