open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L
let t2 = Clock.Mono.of_ns 3_000_000_000L

let key k : Keymap.Input.key_event = { key = k; mods = Keymap.Input.no_mods }
let char_key s = key (Keymap.Input.Char s)

let err_500 =
  Msg.Http_error { status = 500; body = "server error"; api_error = None }

let err_403 =
  Msg.Http_error { status = 403; body = "forbidden"; api_error = None }

let err_404 =
  Msg.Http_error { status = 404; body = "not found"; api_error = None }

let err_transport = Msg.Transport (Health.Other_io "timeout")

let err_ws_mismatch =
  Msg.Workspace_mismatch
    {
      expected_instance = Some "inst-a";
      observed_instance = Some "inst-b";
      observed_workspace_sha256 = None;
      message = "workspace restarted";
    }

let is_fresh_idle (obs : _ Observed.t) =
  match obs with
  | Observed.Value { freshness = Observed.Fresh; reading = Observed.Idle; _ } ->
      true
  | Observed.Value _ | Observed.Loading _ | Observed.Absent
  | Observed.Unreported | Observed.Failed _ ->
      false

let is_failed_or_read_failed (obs : _ Observed.t) =
  match obs with
  | Observed.Failed _
  | Observed.Value { reading = Observed.Read_failed _; _ } ->
      true
  | Observed.Value { reading = Observed.Idle | Observed.Reading _; _ }
  | Observed.Loading _ | Observed.Absent | Observed.Unreported ->
      false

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

let sample_chat_msg i : Wire_chat_history.chat_message =
  {
    id = Printf.sprintf "msg-%d" i;
    role =
      (if i mod 2 = 0 then Wire_chat_history.Role_user
       else Wire_chat_history.Role_assistant);
    content =
      Printf.sprintf "Message %d line one\nMessage %d line two\nMessage %d line three"
        i i i;
    ts_unix = 1_700_000_000.0 +. float_of_int i;
    turn_ref = None;
    model_used = Some "claude-opus";
    tool_call_id = None;
    tool_call_name = None;
    execution_id = None;
    provenance = None;
    failure_kind = None;
    thinking = None;
    retained_images = [];
    tool_meta = None;
    trace_tools = [];
  }

(* TUI-1: Mouse wheel over Keepers Chat scrolls history while preserving
   composer focus, both when the chat pane is active and when hovering over
   the chat pane from another pane. *)
let test_wheel_scrolls_chat_while_composer_focused () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
  let roster : Wire_keepers_roster.keepers_roster =
    {
      keepers = [ sample_keeper "alpha"; sample_keeper "beta" ];
      unreadable = [];
      declared = [];
    }
  in
  let history : Wire_chat_history.chat_history_page =
    { messages = List.init 25 sample_chat_msg; has_more = false; next_cursor = None }
  in
  let fleet =
    Fleet_roster.apply_roster ~observed_at:t0 roster base.fleet
    |> Fleet_roster.select_keeper "alpha"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
    |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha" history
  in
  let m0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Keepers; pane_index = 1 };
      fleet;
      drafts =
        base.drafts
        |> Drafts.set_active_keeper "alpha"
        |> Drafts.set_focus true;
    }
  in
  let roster_r, chat_r =
    match Pane_layout.pane_rects m0 with
    | [ l; r ] -> (l, r)
    | rects ->
        Alcotest.failf "expected 2 panes on Keepers wide layout, got %d"
          (List.length rects)
  in
  let col = chat_r.x + 2 in
  let row = chat_r.y + 2 in
  Alcotest.(check (option int)) "wheel coordinate hits chat pane 1" (Some 1)
    (Pane_layout.pane_at m0 ~x:(col - 1) ~y:(row - 1));
  Alcotest.(check bool) "composer starts focused" true (Drafts.is_focused m0.drafts);
  Alcotest.(check int) "chat scroll starts at bottom (0)" 0
    m0.fleet.chat_scroll_offset;

  let m_up, _ =
    Update.step ~now:t0 m0
      (Msg.Mouse_event
         (Keymap.Input.Wheel { dir = Keymap.Input.Wheel_up; col; row }))
  in
  Alcotest.(check bool) "Wheel_up scrolls chat history upward" true
    (m_up.fleet.chat_scroll_offset > 0);
  Alcotest.(check bool) "Wheel_up preserves composer focus" true
    (Drafts.is_focused m_up.drafts);

  let m_down, _ =
    Update.step ~now:t1 m_up
      (Msg.Mouse_event
         (Keymap.Input.Wheel { dir = Keymap.Input.Wheel_down; col; row }))
  in
  Alcotest.(check bool) "Wheel_down scrolls chat back toward bottom" true
    (m_down.fleet.chat_scroll_offset < m_up.fleet.chat_scroll_offset);
  Alcotest.(check bool) "Wheel_down preserves composer focus" true
    (Drafts.is_focused m_down.drafts);

  (* Cross-pane wheel: pane 0 active + composer focused, wheel hovering over pane 1. *)
  let m_p0 = { m0 with nav = { m0.nav with pane_index = 0 } } in
  let m_p0_up, _ =
    Update.step ~now:t1 m_p0
      (Msg.Mouse_event
         (Keymap.Input.Wheel { dir = Keymap.Input.Wheel_up; col; row }))
  in
  Alcotest.(check bool) "cross-pane Wheel_up scrolls chat history" true
    (m_p0_up.fleet.chat_scroll_offset > 0);
  Alcotest.(check int) "cross-pane Wheel_up restores original pane_index" 0
    m_p0_up.nav.pane_index;
  Alcotest.(check bool) "cross-pane Wheel_up preserves composer focus" true
    (Drafts.is_focused m_p0_up.drafts);

  (* Focused composer shrinks viewport height; wheeling to the top must reach
     the exact focused max_scroll (not clamp short at unfocused max_scroll). *)
  let focused_max =
    Chat_transcript.max_scroll_for_model_in ~embedded:true ~model:m0
      ~keeper:"alpha"
  in
  let unfocused_max =
    Chat_transcript.max_scroll_for_model_in ~embedded:true
      ~model:{ m0 with drafts = Drafts.set_focus false m0.drafts }
      ~keeper:"alpha"
  in
  Alcotest.(check bool)
    "focused composer strictly increases chat max_scroll over unfocused bar" true
    (focused_max > unfocused_max);
  let wheel_to_top m_start max_target =
    let target_r =
      match Pane_layout.pane_rects m_start with
      | [ _; r ] -> r
      | rects ->
          Alcotest.failf "expected 2 panes on Keepers wide layout, got %d"
            (List.length rects)
    in
    let tc = target_r.x + 2 in
    let tr = target_r.y + 2 in
    List.fold_left
      (fun acc _ ->
        fst
          (Update.step ~now:t2 acc
             (Msg.Mouse_event
                (Keymap.Input.Wheel
                   { dir = Keymap.Input.Wheel_up; col = tc; row = tr }))))
      m_start
      (List.init (max_target + 5) Fun.id)
  in
  let m_focused_top = wheel_to_top m0 focused_max in
  Alcotest.(check int)
    "wheel reaches exact focused-composer max_scroll without clamping short"
    focused_max m_focused_top.fleet.chat_scroll_offset;
  Alcotest.(check bool) "wheel to top preserves focused single-line composer" true
    (Drafts.is_focused m_focused_top.drafts);

  (* Multiline focused draft further shrinks the chat viewport; wheeling to the
     top reaches the exact multiline max_scroll and keeps composer focus. *)
  let m_multi =
    {
      m0 with
      drafts =
        m0.drafts
        |> Drafts.set_current_text "line 1\nline 2\nline 3\nline 4"
        |> Drafts.set_focus true;
    }
  in
  let multi_max =
    Chat_transcript.max_scroll_for_model_in ~embedded:true ~model:m_multi
      ~keeper:"alpha"
  in
  Alcotest.(check bool)
    "multiline focused composer further increases chat max_scroll" true
    (multi_max > focused_max);
  let m_multi_top = wheel_to_top m_multi multi_max in
  Alcotest.(check int)
    "wheel reaches exact multiline-composer max_scroll" multi_max
    m_multi_top.fleet.chat_scroll_offset;
  Alcotest.(check bool) "wheel to top preserves focused multiline composer" true
    (Drafts.is_focused m_multi_top.drafts);

  (* Wheeling over Keepers roster (pane 0) while composer is focused must NOT
     switch target Keeper or replace the active draft mid-typing. *)
  let roster_col = roster_r.x + 2 in
  let roster_row = roster_r.y + 2 in
  Alcotest.(check (option int)) "roster wheel coordinate hits pane 0" (Some 0)
    (Pane_layout.pane_at m0 ~x:(roster_col - 1) ~y:(roster_row - 1));
  let m_draft =
    {
      m0 with
      drafts =
        m0.drafts
        |> Drafts.set_current_text "draft for alpha"
        |> Drafts.set_focus true;
    }
  in
  let check_roster_wheel_keeps_alpha label m_start =
    let m_after, cmds =
      Update.step ~now:t2 m_start
        (Msg.Mouse_event
           (Keymap.Input.Wheel
              { dir = Keymap.Input.Wheel_down; col = roster_col; row = roster_row }))
    in
    Alcotest.(check (option string)) (label ^ ": target_keeper stays alpha")
      (Some "alpha") (Model.target_keeper m_after);
    Alcotest.(check (option string)) (label ^ ": selected_keeper stays alpha")
      (Some "alpha") (Model.selected_keeper_name m_after);
    Alcotest.(check bool) (label ^ ": composer focus preserved") true
      (Drafts.is_focused m_after.drafts);
    Alcotest.(check string) (label ^ ": alpha draft text preserved")
      "draft for alpha" (Drafts.current_draft m_after.drafts).text;
    Alcotest.(check int) (label ^ ": 0 cmds emitted") 0 (List.length cmds)
  in
  check_roster_wheel_keeps_alpha "pane 1 focused, wheel over roster" m_draft;
  check_roster_wheel_keeps_alpha "pane 0 focused, wheel over roster"
    { m_draft with nav = { m_draft.nav with pane_index = 0 } };

  (* Sanity check: when composer is NOT focused, the same roster wheel moves alpha -> beta. *)
  let m_unfocused =
    { m_draft with drafts = Drafts.set_focus false m_draft.drafts }
  in
  let m_unfocused_wheeled, _ =
    Update.step ~now:t2 m_unfocused
      (Msg.Mouse_event
         (Keymap.Input.Wheel
            { dir = Keymap.Input.Wheel_down; col = roster_col; row = roster_row }))
  in
  Alcotest.(check (option string))
    "unfocused wheel over roster still advances selection to beta" (Some "beta")
    (Model.selected_keeper_name m_unfocused_wheeled);

  (* Wheeling over Pulse companies panel while composer is focused must also
     preserve target Keeper, composer focus, and draft text. *)
  let m_pulse =
    {
      base with
      nav = { base.nav with workspace = Nav.Pulse; pane_index = 0 };
      fleet;
      drafts =
        base.drafts
        |> Drafts.set_active_keeper "alpha"
        |> Drafts.set_current_text "draft for alpha"
        |> Drafts.set_focus true;
    }
  in
  let pulse_companies_r =
    let rec find idx = function
      | [] -> Alcotest.fail "expected Pulse_companies pane in wide Pulse layout"
      | r :: rest -> (
          let probe =
            { m_pulse with nav = { m_pulse.nav with pane_index = idx } }
          in
          match Model.active_pulse_pane probe with
          | Model.Pulse_companies -> r
          | Model.Pulse_attention | Model.Pulse_goals | Model.Pulse_world ->
              find (idx + 1) rest)
    in
    find 0 (Pane_layout.pane_rects m_pulse)
  in
  let p_col = pulse_companies_r.x + 2 in
  let p_row = pulse_companies_r.y + 2 in
  let m_pulse_wheeled, cmds_pulse =
    Update.step ~now:t2 m_pulse
      (Msg.Mouse_event
         (Keymap.Input.Wheel
            { dir = Keymap.Input.Wheel_down; col = p_col; row = p_row }))
  in
  Alcotest.(check (option string))
    "wheel over Pulse companies pane keeps target_keeper on alpha" (Some "alpha")
    (Model.target_keeper m_pulse_wheeled);
  Alcotest.(check bool)
    "wheel over Pulse companies pane preserves composer focus" true
    (Drafts.is_focused m_pulse_wheeled.drafts);
  Alcotest.(check string)
    "wheel over Pulse companies pane preserves alpha draft text"
    "draft for alpha" (Drafts.current_draft m_pulse_wheeled.drafts).text;
  Alcotest.(check int)
    "wheel over Pulse companies pane emits 0 cmds" 0 (List.length cmds_pulse)

(* TUI-2: Focusing sidebar and pressing Space toggles section collapse;
   clicking below the collapsed section hits the exact rendered workspace row,
   and sidebar wheel/keyboard scroll clamp to the collapsed row count. *)
let test_sidebar_collapse_space_and_collapsed_geometry () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:24 () in
  let m_focused, _ = Update.step ~now:t0 base (Msg.Key_event (char_key "b")) in
  Alcotest.(check bool) "[b] focuses docked sidebar" true
    (Sidebar_layout.sidebar_has_focus m_focused);
  let m_work, _ =
    Update.step ~now:t0 m_focused (Msg.Key_event (key Keymap.Input.Down))
  in
  Alcotest.(check int) "Down moves sidebar cursor onto Sec_work first item" 1
    m_work.nav.sidebar_cursor;
  let m_collapsed, _ =
    Update.step ~now:t0 m_work (Msg.Key_event (char_key " "))
  in
  Alcotest.(check bool) "[Space] in sidebar collapses Sec_work" true
    (Sidebar_layout.is_sidebar_section_collapsed Nav.Sec_work m_collapsed);

  let collapsed_rows =
    Sidebar_layout.sidebar_visual_rows_for
      ~collapsed:m_collapsed.nav.collapsed_sidebar_sections
  in
  let uncollapsed_count = List.length Sidebar_layout.sidebar_visual_rows in
  let collapsed_count = List.length collapsed_rows in
  Alcotest.(check bool) "collapsing Sec_work reduces rendered visual rows" true
    (collapsed_count < uncollapsed_count);

  let rec find_target_row idx = function
    | [] -> Alcotest.fail "Knowledge_board not found in collapsed sidebar rows"
    | Sidebar_layout.Sidebar_item { item; _ } :: _
      when Nav.equal_menu_target item.target
             (Nav.Menu_knowledge Nav.Knowledge_board) ->
        idx
    | (Sidebar_layout.Sidebar_section _ | Sidebar_layout.Sidebar_item _) :: rest ->
        find_target_row (idx + 1) rest
  in
  let board_vis_idx = find_target_row 0 collapsed_rows in
  let sr =
    match Pane_layout.sidebar_rect m_collapsed with
    | Some r -> r
    | None -> Alcotest.fail "expected docked sidebar rect at cols=140"
  in
  let inner_h = Int.max 1 (sr.h - 2) in
  let start =
    Sidebar_layout.sidebar_viewport_start_for ~rows:collapsed_rows ~inner_h
      ~scroll:m_collapsed.nav.sidebar_scroll
      ~cursor:m_collapsed.nav.sidebar_cursor
  in
  let click_col = sr.x + 2 in
  let click_row = sr.y + 1 + (board_vis_idx - start) + 1 in
  let m_clicked, _ =
    Update.step ~now:t1 m_collapsed
      (Msg.Mouse_event
         (Keymap.Input.Left_press { col = click_col; row = click_row }))
  in
  Alcotest.(check bool) "click below collapsed Sec_work opens Knowledge workspace"
    true
    (Nav.equal_workspace m_clicked.nav.workspace Nav.Knowledge);
  Alcotest.(check bool) "click below collapsed Sec_work opens Knowledge_board tab"
    true
    (Nav.equal_knowledge_tab m_clicked.knowledge.active_tab Nav.Knowledge_board);

  (* Mouse wheel over sidebar clamps to collapsed row count, never uncollapsed count. *)
  let max_scroll_collapsed = Int.max 0 (collapsed_count - inner_h) in
  let max_scroll_uncollapsed = Int.max 0 (uncollapsed_count - inner_h) in
  Alcotest.(check bool) "collapsed max_scroll is strictly smaller than uncollapsed"
    true
    (max_scroll_collapsed < max_scroll_uncollapsed);
  let wheel_col = sr.x + 2 in
  let wheel_row = sr.y + 2 in
  let m_wheeled =
    List.fold_left
      (fun acc _ ->
        fst
          (Update.step ~now:t1 acc
             (Msg.Mouse_event
                (Keymap.Input.Wheel
                   { dir = Keymap.Input.Wheel_down; col = wheel_col; row = wheel_row }))))
      m_collapsed (List.init 30 Fun.id)
  in
  Alcotest.(check int) "sidebar wheel scroll clamps to collapsed row count"
    max_scroll_collapsed m_wheeled.nav.sidebar_scroll;

  (* Keyboard navigation to End clamps sidebar_scroll to collapsed row count. *)
  let m_end, _ =
    Update.step ~now:t1 m_collapsed (Msg.Key_event (key Keymap.Input.End))
  in
  Alcotest.(check bool) "sidebar End scroll stays within collapsed bounds" true
    (m_end.nav.sidebar_scroll <= max_scroll_collapsed);

  (* Pressing Space again re-expands Sec_work. *)
  let m_reexpanded, _ =
    Update.step ~now:t2 m_collapsed (Msg.Key_event (char_key " "))
  in
  Alcotest.(check bool) "[Space] again re-expands Sec_work" false
    (Sidebar_layout.is_sidebar_section_collapsed Nav.Sec_work m_reexpanded)

(* TUI-3: Stale scope/path errors across all 7 single-slot infra.code.*
   handlers leave the active scope/file intact with 0 error toast or incident,
   while still recording Workspace_mismatch without mutating code.*. *)
let test_code_error_scope_and_path_guards () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
  let scope_a = Wire_infra.Ws_keeper "alpha" in
  let scope_b = Wire_infra.Ws_keeper "beta" in
  let path_a = "src/a.ml" in
  let path_b = "src/b.ml" in
  let m0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra };
      infra =
        base.infra
        |> Infra_store.set_tab Nav.Infra_code
        |> Infra_store.set_code_scope scope_b
        |> Infra_store.set_code_active_file (Some path_b)
        |> Infra_store.begin_workspace_search ~query:"needle";
    }
  in
  let deliver reply m =
    Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let ok_replies : Msg.http_reply list =
    [
      Msg.Reply_workspace_files
        { scope = scope_b; result = Ok { root = "beta"; files = [ path_b ] } };
      Msg.Reply_workspace_search
        {
          scope = scope_b;
          query = "needle";
          generation = 1;
          result = Ok { root = "beta"; query = "needle"; matches = []; truncated = false };
        };
      Msg.Reply_git_branches
        {
          scope = scope_b;
          result =
            Ok
              [
                {
                  name = "main";
                  current = true;
                  upstream_name = None;
                  ahead = None;
                  behind = None;
                  commit_epoch = 1;
                  subject = "init";
                };
              ];
        };
      Msg.Reply_git_worktrees
        {
          scope = scope_b;
          result =
            Ok
              [
                {
                  name = "main";
                  main = true;
                  head = Some "deadbeef";
                  state = "clean";
                  branch = Some "main";
                  locked = false;
                  prunable = false;
                };
              ];
        };
      Msg.Reply_git_status
        {
          scope = scope_b;
          result = Ok { head = Some "main"; upstream = None; total = 0; changes = [] };
        };
      Msg.Reply_git_blame
        {
          scope = scope_b;
          path = path_b;
          result =
            Ok
              [
                {
                  file_path = path_b;
                  line_start = 1;
                  line_end = 1;
                  origin =
                    Committed_lines
                      { hash = String.make 40 'b'; author = "beta";
                        authored_at = "1970-01-01T00:00:01Z" };
                };
              ];
        };
      Msg.Reply_git_log
        {
          scope = scope_b;
          path = path_b;
          result =
            Ok
              [
                {
                  hash = "abc1234";
                  timestamp_ms = 1000;
                  author = "beta";
                  subject = "beta commit";
                };
              ];
        };
    ]
  in
  let m_loaded =
    List.fold_left (fun acc reply -> fst (deliver reply acc)) m0 ok_replies
  in
  let m_loaded = { m_loaded with toast = None } in
  let incidents_before = Incidents.active_count m_loaded.incidents in
  let assert_all_7_fresh label (m : Model.t) =
    let c = m.infra.code in
    Alcotest.(check bool) (label ^ ": files_catalog fresh") true
      (is_fresh_idle c.files_catalog);
    Alcotest.(check bool) (label ^ ": search_result fresh") true
      (is_fresh_idle c.search_result);
    Alcotest.(check bool) (label ^ ": git_branches fresh") true
      (is_fresh_idle c.git_branches);
    Alcotest.(check bool) (label ^ ": git_worktrees fresh") true
      (is_fresh_idle c.git_worktrees);
    Alcotest.(check bool) (label ^ ": git_status fresh") true
      (is_fresh_idle c.git_status);
    Alcotest.(check bool) (label ^ ": git_blame fresh") true
      (is_fresh_idle c.git_blame);
    Alcotest.(check bool) (label ^ ": git_log fresh") true
      (is_fresh_idle c.git_log)
  in
  assert_all_7_fresh "loaded scope B" m_loaded;

  let stale_500_cases : (string * Msg.http_reply) list =
    [
      ( "workspace_files scope A"
      , Msg.Reply_workspace_files { scope = scope_a; result = Error err_500 } );
      ( "workspace_search scope A"
      , Msg.Reply_workspace_search { scope = scope_a; query = "needle"; generation = 1; result = Error err_500 } );
      ( "git_branches scope A"
      , Msg.Reply_git_branches { scope = scope_a; result = Error err_500 } );
      ( "git_worktrees scope A"
      , Msg.Reply_git_worktrees { scope = scope_a; result = Error err_500 } );
      ( "git_status scope A"
      , Msg.Reply_git_status { scope = scope_a; result = Error err_500 } );
      ( "git_blame scope A"
      , Msg.Reply_git_blame { scope = scope_a; path = path_b; result = Error err_500 } );
      ( "git_blame stale path A"
      , Msg.Reply_git_blame { scope = scope_b; path = path_a; result = Error err_500 } );
      ( "git_log scope A"
      , Msg.Reply_git_log { scope = scope_a; path = path_b; result = Error err_500 } );
      ( "git_log stale path A"
      , Msg.Reply_git_log { scope = scope_b; path = path_a; result = Error err_500 } );
    ]
  in
  List.iter
    (fun (label, reply) ->
      let m_after, cmds = deliver reply m_loaded in
      assert_all_7_fresh label m_after;
      Alcotest.(check bool) (label ^ ": 0 error toast") true
        (Option.is_none m_after.toast);
      Alcotest.(check int) (label ^ ": 0 new incident") incidents_before
        (Incidents.active_count m_after.incidents);
      Alcotest.(check int) (label ^ ": 0 cmds") 0 (List.length cmds))
    stale_500_cases;

  (* Workspace_mismatch on stale scope still records incident & bumps epoch
     without poisoning code.*. *)
  let m_ws, _ =
    deliver
      (Msg.Reply_workspace_files
         { scope = scope_a; result = Error err_ws_mismatch })
      m_loaded
  in
  Alcotest.(check bool) "stale scope Workspace_mismatch bumps epoch" true
    (not (Epoch.equal m_ws.epoch m_loaded.epoch));
  Alcotest.(check bool) "stale scope Workspace_mismatch records incident" true
    (Incidents.active_count m_ws.incidents > incidents_before);
  Alcotest.(check bool) "stale scope Workspace_mismatch does not fail files_catalog"
    false
    (is_failed_or_read_failed m_ws.infra.code.files_catalog)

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

let test_prompt_block_placement () =
  let module W = Wire_prompt_capture in
  let module S = Keeper_context_store in
  let keeper = "alpha" and trace_id = "trace-1" and turn_ref = "trace-1#2" in
  let text = "회상" and digest = "8706b8f9e84b5748adb8ae0d660fa50a3315ab75c3ceeae1096a0cade32e9e5e" in
  let bytes = String.length text in
  let record = sample_turn_record ~keeper ~trace_id ~absolute_turn:2 in
  let block : Turn_record.prompt_block = { block = Memory_os_recall; bytes; digest } in
  let record = { record with blocks = [block] } in
  let page : Wire_turn_records.turn_records_page = {
    keeper; count = 1; skipped_rows = 0; health = None; stale_reason = None;
    live_turn_in_progress = false; memory_os = None;
    entries = [{record; diff_vs_prev = None}];
  } in
  let unpack = function Ok value -> value | Error err -> Alcotest.fail err in
  let meta = ["id", `String "memory_os_recall"; "bytes", `Int bytes; "sha256", `String digest] in
  let index_fields = [
    "turnRef", `String turn_ref; "traceId", `String trace_id; "absoluteTurn", `Int 2;
    "capturedAt", `Float 2.; "ordinaryMemoryIds", `Null; "totalBlockBytes", `Int bytes;
    "assembledBytes", `Int bytes; "hasAssembled", `Bool true;
    "systemPromptBytes", `Int 0; "hasSystemPrompt", `Bool false;
    "blocks", `List [`Assoc (("destination", `String "UNVERIFIED") :: meta)]] in
  let index_of entries = W.decode_prompt_capture_index
      (`Assoc ["data", `Assoc ["keeperPromptCaptures", `Assoc
        ["keeper", `String keeper; "skippedRows", `Int 0; "entries", `List entries]]]) in
  let index_entry = `Assoc index_fields in
  let index = index_of [index_entry] |> unpack in
  let altered key value = `Assoc ((key, value) :: List.remove_assoc key index_fields) in
  List.iter (fun entries ->
    Alcotest.(check bool) "reject an ambiguous or inconsistent index" true
      (Result.is_error (index_of entries)))
    [ [index_entry; index_entry]; [altered "captureId" (`String "bad-id")];
      [altered "totalBlockBytes" (`Int (bytes + 1))]; [altered "hasAssembled" (`Bool false)];
      [altered "systemPromptBytes" (`Int 1)] ];
  let indexed = S.apply_turn_records ~keeper ~observed_at:t0 page S.empty
    |> S.apply_prompt_captures ~keeper ~observed_at:t1 index in
  let placement store = S.block_destination_for_selected (S.get_keeper ~keeper store) in
  Alcotest.(check bool) "no body required for an unverified index entry" true
    (placement indexed block = Some W.Dest_unverified);
  let raw = `Assoc (("destination", `String "unverified") :: ("text", `String text) :: meta) in
  let decode ?(ids=[]) blocks = W.decode_prompt_capture (`Assoc (ids @ [
    "schema", `String "masc.prompt-capture.v1"; "keeper", `String keeper;
    "turn_ref", `String turn_ref; "trace_id", `String trace_id; "absolute_turn", `Int 2;
    "captured_at", `Float 2.; "blocks", `List blocks; "assembled", `String text;
    "assembled_bytes", `Int bytes; "system_prompt", `Null; "system_prompt_partition", `Null])) in
  let identity = "capture_id", `String digest in
  let identified = unpack (decode ~ids:[identity] [raw]) in
  Alcotest.(check bool) "a detail keeps its capture id" true
    (Option.exists (Agent_core_sha256.equal (Agent_core_sha256.digest_string text)) identified.pc_capture_id);
  List.iter (fun ids ->
    Alcotest.(check bool) "a bad identity is not a legacy body" true
      (Result.is_error (decode ~ids [raw])))
    [ [identity; identity]; ["capture_id", `String ""]; ["capture_id", `Null] ];
  Alcotest.(check bool) "refuse ambiguous block identities" true
    (Result.is_error (decode [raw;raw]));
  let capture = unpack (decode [raw]) in
  let detailed = S.apply_prompt_capture ~keeper ~turn_ref ~observed_at:t2 capture indexed in
  Alcotest.(check bool) "the matching capture provides text and a separate placement state" true
    (S.block_text_in_capture capture record block = S.Block_text text
     && placement detailed block = Some W.Dest_unverified);
  let first = List.hd capture.pc_blocks in
  let located = {capture with pc_blocks=[{first with pcb_destination = W.Dest_extra_context}]} in
  let verified = S.apply_prompt_capture ~keeper ~turn_ref ~observed_at:t2 located indexed in
  Alcotest.(check bool) "matching bytes can use the verified destination" true
    (placement verified block = Some W.Dest_extra_context);
  let missing = {block with block = Prompt_block_id.Operator_note} in
  Alcotest.(check bool) "a block absent from the capture has no destination" true
    (placement indexed missing = None && placement verified missing = None);
  List.iter (fun other ->
    Alcotest.(check bool) "same id and different bytes have an unverified placement" true
      (placement indexed other = Some W.Dest_unverified
       && placement verified other = Some W.Dest_unverified
       && S.block_text_in_capture located record other = S.Block_text_capture_only text))
    [{ block with digest = String.make 64 'e' }; { block with bytes = bytes + 1 }];
  let different_owner = { capture with pc_keeper = "other" } in
  Alcotest.(check bool) "same turn and digest under another keeper" true
    (S.block_text_in_capture different_owner record block = S.Block_capture_unrelated)

let sample_tool_call_entry exec_id : Wire_keeper_tool_calls.tool_call_entry =
  {
    ts_unix = 1_700_000_000.0;
    tool = "read_file";
    execution_id = Some exec_id;
    tool_use_id = Some ("tu-" ^ exec_id);
    turn_kind = Some "direct";
    duration_ms = Some 12.0;
    outcome = Wire_keeper_tool_calls.Succeeded;
    failure_class = None;
    execution_mode = Some Wire_keeper_tool_calls.Serial;
    batch_index = None;
    batch_size = None;
    definition_source = None;
    input = `Assoc [];
    output = "ok";
    original_bytes = Some 2;
    truncated_to = None;
    file_target = None;
  }

let exercise_capture_reads ~keeper ~from_ref ~to_ref ~original ~replacement
    ~exact ~legacy ~comparison =
  let module S = Keeper_context_store in
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
  let roster : Wire_keepers_roster.keepers_roster =
    { keepers = [sample_keeper keeper]; unreadable = []; declared = [] } in
  let model keeper_context =
    { base with nav = {base.nav with workspace = Nav.Keepers; pane_index = 1; zoomed = true};
      fleet = Fleet_roster.apply_roster ~observed_at:t0 roster base.fleet
              |> Fleet_roster.select_keeper keeper
              |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
      keeper_context = keeper_context
              |> S.set_trace_section ~keeper Trace_context
              |> S.set_subtab ~keeper Ctx_prompt_blocks
              |> S.set_prompt_blocks_mode ~keeper Prompt_mode_block_diff }
  in
  let slot (m : Model.t) = S.get_keeper ~keeper m.keeper_context in
  let refresh m = Update.step ~now:t1 m (Msg.Key_event (char_key "r")) in
  let reply (m : Model.t) reply =
    Update.step ~now:t2 m (Msg.Http_reply {epoch = m.epoch; reply}) in
  let index generation result = Msg.Reply_keeper_prompt_captures {keeper; generation; result}
  and body generation result =
    Msg.Reply_keeper_prompt_capture {keeper; turn_ref = to_ref; generation; result}
  and diff generation result =
    Msg.Reply_keeper_prompt_diff {keeper; from_ref; to_ref; generation; result} in
  let latest m = S.prompt_capture_for_selected_turn (slot m) in
  let requested kind (m, cmds) =
    let find cmd =
      match kind, cmd with
      | S.Prompt_index, Cmd.Http_get {req = Get_keeper_prompt_captures {generation; _}; _} ->
          Some generation
      | S.Prompt_detail tr, Cmd.Http_get {req = Get_keeper_prompt_capture {generation; turn_ref; _}; _}
          when String.equal tr turn_ref -> Some generation
      | S.Prompt_comparison (a,b),
        Cmd.Http_get {req = Get_keeper_prompt_diff {generation; from_ref; to_ref; _}; _}
          when String.equal a from_ref && String.equal b to_ref -> Some generation
      | _ -> None in
    match List.find_map find cmds with
    | Some generation when S.prompt_read_current ~keeper ~generation kind m.Model.keeper_context ->
        generation
    | Some _ -> Alcotest.fail "the projected read was not reserved"
    | None -> Alcotest.fail "missing prompt read" in
  let detail_read = requested (S.Prompt_detail to_ref) in
  let compare_read = requested (S.Prompt_comparison (from_ref, to_ref)) in
  let first = refresh (model original) in
  let a = detail_read first in
  let next = reply (fst first) (index (requested Prompt_index first) (Ok replacement)) in
  let b = detail_read next in
  let before, _ = reply (fst next) (body a (Ok legacy)) in
  Alcotest.(check bool) "late unlinked body cannot fill the replacement's empty slot"
    true (Option.is_none (latest before));
  let settled, _ = reply before (body b (Ok exact)) in
  let retained label m =
    let ks = slot m in
    Alcotest.(check bool) label true
      (is_fresh_idle ks.prompt_capture && Option.is_none ks.absent_prompt_capture_ref
       && not ks.prompt_capture_auth_denied && Option.is_some (latest m)) in
  List.iter (fun err ->
      retained "stale failure preserves a newer success"
        (fst (reply settled (body a (Error err)))))
    [err_404; err_transport; err_403; err_500];
  let mismatch, _ = reply settled (body a (Error err_ws_mismatch)) in
  Alcotest.(check bool) "workspace mismatches survive the stale read guard" false
    (Epoch.equal mismatch.epoch settled.epoch);
  let back = refresh (fst next) in
  let old_index = Option.get (Observed.to_option (S.get_keeper ~keeper original).prompt_captures) in
  let again = reply (fst back) (index (requested Prompt_index back) (Ok old_index)) in
  let c = detail_read again in
  let returned, _ = reply (fst again) (body a (Error err_404)) in
  Alcotest.(check bool) "the original read cannot settle A after A-B-A" true
    (S.prompt_read_current ~keeper ~generation:c (Prompt_detail to_ref) returned.keeper_context);
  let absent, _ = reply returned (body c (Error err_404)) in
  Alcotest.(check (option string)) "the current 404 records absence"
    (Some to_ref) (slot absent).absent_prompt_capture_ref;
  let retry = refresh absent in
  let accepted, _ = reply (fst retry) (body (detail_read retry) (Ok legacy)) in
  retained "an explicitly retried legacy capture still works" accepted;
  let one = refresh (model comparison) in
  let two = refresh (fst one) in
  let current_diff = Option.get (S.prompt_diff_for_selected_turn (slot (fst two))) in
  let current_index = Option.get (Observed.to_option (slot (fst two)).prompt_captures) in
  let m, _ = reply (fst two) (index (requested Prompt_index two) (Ok current_index)) in
  let m, _ = reply m (diff (compare_read two) (Ok current_diff)) in
  let m, _ = reply m (diff (compare_read one) (Error err_404)) in
  let m, _ = reply m (index (requested Prompt_index one) (Ok replacement)) in
  Alcotest.(check bool) "a repeated refresh preserves the latest index and comparison"
    true (is_fresh_idle (slot m).prompt_diff && is_fresh_idle (slot m).prompt_captures
          && Option.is_none (slot m).absent_prompt_diff_pair);
  let denied, _ = reply (fst two) (body (detail_read two) (Error err_403)) in
  let denied, _ = reply denied (index (requested Prompt_index two) (Ok current_index)) in
  Alcotest.(check bool) "a pending sibling reply cannot undo a current denial"
    true ((slot denied).prompt_capture_auth_denied && Option.is_none (latest denied)
          && Option.is_none (S.prompt_diff_for_selected_turn (slot denied)))

let test_reissued_capture () =
  let module S = Keeper_context_store in
  let module W = Wire_prompt_capture in
  let keeper = "alpha" and trace_id = "trace-1" in
  let from_ref = "trace-1#1" and to_ref = "trace-1#2" in
  let record = sample_turn_record ~keeper ~trace_id ~absolute_turn:2 in
  let page : Wire_turn_records.turn_records_page =
    { keeper; count = 1; skipped_rows = 0; health = None; stale_reason = None;
      live_turn_in_progress = false; memory_os = None; entries = [{record;diff_vs_prev=None}] } in
  let identity text = Some (Agent_core_sha256.digest_string ("preparation-" ^ text)) in
  let index_entry ref_ number at text : W.prompt_index_entry =
    let bytes = String.length text in
    { pie_turn_ref = ref_; pie_trace_id = trace_id; pie_absolute_turn = number;
      pie_captured_at_unix = at; pie_capture_id = identity text;
      pie_total_block_bytes = bytes;
      pie_assembled_bytes = bytes; pie_has_assembled = true;
      pie_system_prompt_bytes = 0; pie_has_system_prompt = false;
      pie_ordinary_memory_ids = None;
      pie_blocks = [{pib_id = Dynamic_context; pib_bytes = bytes;
                     pib_sha256 = Agent_core_sha256.digest_string text;
                     pib_destination = Dest_extra_context}] } in
  let index from_at to_at text =
    S.apply_prompt_captures ~keeper ~observed_at:t1
      { pci_keeper = keeper; pci_skipped_rows = 0;
        pci_entries = [index_entry to_ref 2 to_at text; index_entry from_ref 1 from_at text] } in
  let capture at text =
    let bytes = String.length text in
    S.apply_prompt_capture ~keeper ~turn_ref:to_ref ~observed_at:t2
      { pc_keeper=keeper; pc_turn_ref=to_ref; pc_trace_id=trace_id; pc_absolute_turn=2;
        pc_captured_at_unix=at; pc_capture_id=identity text; pc_assembled=Some text; pc_assembled_bytes=bytes;
        pc_system_prompt=None; pc_system_prompt_partition=None;
        pc_blocks=[{pcb_id=Dynamic_context; pcb_bytes=bytes; pcb_text=text;
                    pcb_sha256=Agent_core_sha256.digest_string text;
                    pcb_destination=Dest_extra_context}] } in
  let diff ?(text = "one") from_at to_at =
    let sha256 = Agent_core_sha256.digest_string text in
    S.apply_prompt_diff ~keeper ~from_ref ~to_ref ~observed_at:t2
      { pd_keeper=keeper; pd_from_turn_ref=from_ref; pd_to_turn_ref=to_ref;
        pd_from_captured_at_unix=from_at; pd_to_captured_at_unix=to_at;
        pd_from_capture_id=identity text; pd_to_capture_id=identity text;
        pd_summary={pds_from_total_bytes=3; pds_to_total_bytes=3; pds_delta_bytes=0;
                    pds_blocks_added=0; pds_blocks_removed=0; pds_blocks_changed=0; pds_blocks_unchanged=1};
        pd_blocks=[Block_diff_unchanged {id=Dynamic_context;bytes=3;sha256;destination=Dest_extra_context}];
        pd_system_prompt=Carrier_both_absent; pd_assembled=Carrier_same {bytes=3; sha256} } in
  let expect label text compared state =
    let ks = S.get_keeper ~keeper state in
    let body = Option.bind (S.prompt_capture_for_selected_turn ks) (fun c -> c.pc_assembled) in
    Alcotest.(check (pair (option string) bool)) label (text, compared)
      (body, Option.is_some (S.prompt_diff_for_selected_turn ks)) in
  let issued = S.apply_turn_records ~keeper ~observed_at:t0 page S.empty
    |> index 1. 2. "one" |> capture 2. "one" |> diff 1. 2. in
  expect "matching capture and ordered comparison" (Some "one") true issued;
  let new_base = issued |> index 1.5 2. "one" |> diff 1. 2. in
  expect "a replaced base invalidates only the diff" (Some "one") false new_base;
  let new_turn = new_base |> diff 1.5 2. |> index 1.5 3. "one" |> capture 2. "one" |> diff 1.5 2. in
  expect "late detail and comparison for an earlier preparation" None false new_turn;
  let reissued = new_turn |> capture 3. "one" |> diff 1.5 3. in
  expect "comparison shown before the same-time replacement" (Some "one") true reissued;
  let changed = reissued |> index 1.5 3. "two" in
  expect "same-time replacement clears the old detail and comparison" None false changed;
  let late = changed |> capture 3. "one" |> diff 1.5 3. in
  expect "late detail and comparison cannot bind to the replacement" None false late;
  expect "the matching replacement can still be read and compared" (Some "two") true
    (late |> capture 3. "two" |> diff ~text:"two" 1.5 3.);
  (* Same turn, clock, blocks and carrier sizes. Only the instructions and
     the server's id distinguish the two issues. *)
  let current t = S.prompt_capture_for_selected_turn (S.get_keeper ~keeper t) in
  let seed = match current reissued with
    | Some c -> c | None -> Alcotest.fail "missing seed capture" in
  let with_system text =
    let entry = { (index_entry to_ref 2 3. "one") with
      pie_capture_id=identity text; pie_has_system_prompt=true;
      pie_system_prompt_bytes=String.length text } in
    S.apply_prompt_captures ~keeper ~observed_at:t1
      { pci_keeper=keeper; pci_skipped_rows=0; pci_entries=[entry] }
  in
  let detail text = { seed with pc_capture_id=identity text; pc_system_prompt=Some text;
      pc_system_prompt_partition=Some (`Assoc []) } in
  let receive c = S.apply_prompt_capture ~keeper ~turn_ref:to_ref ~observed_at:t2 c in
  let original = reissued |> with_system "old" |> receive (detail "old") in
  let next = original |> with_system "new" in
  expect "replacing just System invalidates the old reading" None false next;
  expect "reject an earlier same-size System" None false (next |> receive (detail "old"));
  let exact = detail "new" in
  let different_destination =
    { exact with pc_blocks=List.map (fun (b : W.prompt_captured_block) ->
        { b with pcb_destination=Dest_system_prompt }) exact.pc_blocks } in
  expect "a conflicting block location invalidates the body" None false
    (next |> receive different_destination);
  expect "carrier presence must agree" None false
    (next |> receive { seed with pc_capture_id=identity "new" });
  let legacy = { (detail "old") with pc_capture_id=None } in
  let old = reissued |> with_system "old" |> receive legacy in
  expect "older servers have no detail id" (Some "one") false old;
  expect "a changed index invalidates a legacy body" None false (old |> with_system "new");
  let replacement = Option.get (Observed.to_option (S.get_keeper ~keeper next).prompt_captures) in
  exercise_capture_reads ~keeper ~from_ref ~to_ref ~original ~replacement ~exact ~legacy
    ~comparison:reissued;
  match next |> receive exact |> receive legacy |> receive (detail "old") |> current with
  | Some c ->
      Alcotest.(check bool) "late legacy and stale ids cannot displace a linked detail" true
        (Option.equal Agent_core_sha256.equal c.pc_capture_id (identity "new")
         && Option.equal String.equal c.pc_system_prompt (Some "new"))
  | None -> Alcotest.fail "missing matching detail"

(* TUI-4: Stale turn/part errors for keeper_provider_input,
   keeper_provider_input_part, keeper_cache_outcome, and keeper_tool_calls
   (including Some _, None) leave the selected turn/part intact while still
   forwarding Workspace_mismatch. *)
let test_keeper_context_error_turn_and_part_guards () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
  let keeper = "alpha" in
  let trace_id = "trace-1" in
  let rec_a = sample_turn_record ~keeper ~trace_id ~absolute_turn:1 in
  let rec_b = sample_turn_record ~keeper ~trace_id ~absolute_turn:2 in
  let turn_ref_a = Ids.Turn_ref.to_string rec_a.turn_ref in
  let turn_ref_b = Ids.Turn_ref.to_string rec_b.turn_ref in
  let deliver reply m =
    Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let turns_page : Wire_turn_records.turn_records_page =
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
          { record = rec_b; diff_vs_prev = None };
          { record = rec_a; diff_vs_prev = None };
        ];
    }
  in
  let part0 : Wire_turn_records.provider_input_part =
    {
      part_index = 0;
      part_kind = Wire_turn_records.Part_system_prompt;
      part_bytes = String.length "instructions";
      part_sha256 = Agent_core_sha256.digest_string "instructions";
    }
  in
  let part1 : Wire_turn_records.provider_input_part =
    {
      part_index = 1;
      part_kind = Wire_turn_records.Part_message { role = "user" };
      part_bytes = String.length "part 1 payload";
      part_sha256 = Agent_core_sha256.digest_string "part 1 payload";
    }
  in
  let manifest_b : Wire_turn_records.provider_input_manifest =
    {
      keeper;
      trace_id;
      absolute_turn = 2;
      turn_ref = turn_ref_b;
      runtime_profile = "test";
      captured_at_unix = 1_700_000_002.0;
      wire_body_bytes = Some 96;
      wire_endpoint = None;
      wire_phase = None;
      wire_capture_id = None;
      wire_provider = None;
      wire_model = None;
      wire_http_codec = None;
      wire_stream = None;
      wire_body_sha256 = None;
      parts = [ part0; part1 ];
    }
  in
  let part1_content : Wire_turn_records.provider_input_part_content =
    { keeper; turn_ref = turn_ref_b; part = part1; text = "part 1 payload" }
  in
  let cache_b : Keeper_cache_outcome_reading.reading =
    {
      keeper;
      turn_ref = rec_b.turn_ref;
      unattributed_rows = 0;
      outcome = Keeper_cache_outcome_reading.Turn_not_in_ledger;
    }
  in
  let calls_b : Wire_keeper_tool_calls.keeper_tool_calls_page =
    {
      keeper;
      count = 1;
      health = None;
      stale_reason = None;
      entries = [ sample_tool_call_entry "exec-2" ];
    }
  in
  let m1, _ =
    deliver
      (Msg.Reply_keeper_context_turn_records { keeper; result = Ok turns_page })
      base
  in
  let m2, _ =
    deliver
      (Msg.Reply_keeper_provider_input
         { keeper; turn_ref = turn_ref_b; result = Ok manifest_b })
      m1
  in
  let m3 =
    {
      m2 with
      keeper_context =
        Keeper_context_store.move_part_selection ~keeper ~delta:1 m2.keeper_context;
    }
  in
  let m4, _ =
    deliver
      (Msg.Reply_keeper_provider_input_part
         { keeper; turn_ref = turn_ref_b; part = part1; result = Ok part1_content })
      m3
  in
  let m5, _ =
    deliver
      (Msg.Reply_keeper_cache_outcome
         { keeper; turn_ref = turn_ref_b; result = Ok cache_b })
      m4
  in
  let m_loaded, _ =
    deliver
      (Msg.Reply_keeper_tool_calls
         { keeper; turn_ref = Some turn_ref_b; result = Ok calls_b })
      m5
  in
  let m_loaded = { m_loaded with toast = None } in
  let incidents_before = Incidents.active_count m_loaded.incidents in
  let ks_of m = Keeper_context_store.get_keeper ~keeper m.Model.keeper_context in
  Alcotest.(check (option string)) "Turn B selected" (Some turn_ref_b)
    (Keeper_context_store.selected_turn_ref (ks_of m_loaded));
  Alcotest.(check (option int)) "Part 1 selected" (Some 1)
    (Option.map
       (fun (p : Wire_turn_records.provider_input_part) -> p.part_index)
       (Keeper_context_store.selected_provider_part (ks_of m_loaded)));

  let assert_all_4_fresh label m =
    let ks = ks_of m in
    Alcotest.(check bool) (label ^ ": provider_input fresh") true
      (is_fresh_idle ks.provider_input);
    Alcotest.(check bool) (label ^ ": part_content fresh") true
      (is_fresh_idle ks.part_content);
    Alcotest.(check bool) (label ^ ": cache_outcome fresh") true
      (is_fresh_idle ks.cache_outcome);
    Alcotest.(check bool) (label ^ ": call_evidence fresh") true
      (is_fresh_idle ks.call_evidence)
  in
  assert_all_4_fresh "loaded Turn B / Part 1" m_loaded;
  let shown m =
    Keeper_context_store.part_content_for_selected (ks_of m)
    |> Option.map (fun (c : Wire_turn_records.provider_input_part_content) -> c.text)
  in
  let replace_manifest part m =
    deliver (Msg.Reply_keeper_provider_input
      { keeper; turn_ref = turn_ref_b; result = Ok { manifest_b with parts = [part0; part] } }) m
    |> fst
  in
  let part_reply part result m =
    deliver (Msg.Reply_keeper_provider_input_part { keeper; turn_ref = turn_ref_b; part; result }) m
    |> fst
  in
  let old = Some part1_content.text in
  let check = Alcotest.(check (option string)) in
  check "freshening an identical manifest retains its part" old
    (shown (replace_manifest part1 m_loaded));
  check "a changed role invalidates even the same bytes" None
    (shown (replace_manifest {part1 with part_kind = Part_message {role="assistant"}} m_loaded));
  let text = "part 2 payload" in
  let changed = {part1 with part_sha256 = Agent_core_sha256.digest_string text} in
  let reissued = replace_manifest changed m_loaded in
  check "same index and length in another preparation" None (shown reissued);
  check "late body for the earlier preparation" None
    (shown (part_reply part1 (Ok part1_content) reissued));
  let current = part_reply changed (Ok {part1_content with part = changed; text}) reissued in
  check "new text arrives" (Some text) (shown current);
  List.iter (fun result ->
    let next = part_reply part1 result current in
    check "a stale reply cannot replace the new text" (Some text) (shown next);
    Alcotest.(check bool) "an earlier failure cannot invalidate the new part" true
      (is_fresh_idle (ks_of next).part_content))
    [Ok part1_content; Error err_transport; Error err_403];

  let stale_cases : (string * Msg.http_reply) list =
    [
      ( "provider_input stale Turn A transport"
      , Msg.Reply_keeper_provider_input
          { keeper; turn_ref = turn_ref_a; result = Error err_transport } );
      ( "provider_input stale Turn A 403"
      , Msg.Reply_keeper_provider_input
          { keeper; turn_ref = turn_ref_a; result = Error err_403 } );
      ( "provider_input stale Turn A 404"
      , Msg.Reply_keeper_provider_input
          { keeper; turn_ref = turn_ref_a; result = Error err_404 } );
      ( "provider_input_part Turn B stale Part 0"
      , Msg.Reply_keeper_provider_input_part
          { keeper; turn_ref = turn_ref_b; part = part0; result = Error err_transport } );
      ( "provider_input_part stale Turn A Part 1"
      , Msg.Reply_keeper_provider_input_part
          { keeper; turn_ref = turn_ref_a; part = part1; result = Error err_transport } );
      ( "cache_outcome stale Turn A transport"
      , Msg.Reply_keeper_cache_outcome
          { keeper; turn_ref = turn_ref_a; result = Error err_transport } );
      ( "cache_outcome stale Turn A 404"
      , Msg.Reply_keeper_cache_outcome
          { keeper; turn_ref = turn_ref_a; result = Error err_404 } );
      ( "tool_calls stale Turn A transport"
      , Msg.Reply_keeper_tool_calls
          { keeper; turn_ref = Some turn_ref_a; result = Error err_transport } );
    ]
  in
  List.iter
    (fun (label, reply) ->
      let m_after, cmds = deliver reply m_loaded in
      assert_all_4_fresh label m_after;
      Alcotest.(check bool) (label ^ ": 0 error toast") true
        (Option.is_none m_after.toast);
      Alcotest.(check int) (label ^ ": 0 new incident") incidents_before
        (Incidents.active_count m_after.incidents);
      Alcotest.(check int) (label ^ ": 0 cmds") 0 (List.length cmds))
    stale_cases;

  (* Selected turn = None: delayed turn-scoped tool_calls error must not poison call_evidence. *)
  let m_none_base = { base with toast = None } in
  let none_incidents = Incidents.active_count m_none_base.incidents in
  let m_none_after, cmds_none =
    deliver
      (Msg.Reply_keeper_tool_calls
         { keeper; turn_ref = Some turn_ref_a; result = Error err_transport })
      m_none_base
  in
  Alcotest.(check bool) "Some turn_ref with None selected leaves call_evidence unfailed"
    false
    (is_failed_or_read_failed (ks_of m_none_after).call_evidence);
  Alcotest.(check int) "Some turn_ref with None selected adds 0 incidents"
    none_incidents
    (Incidents.active_count m_none_after.incidents);
  Alcotest.(check int) "Some turn_ref with None selected emits 0 cmds" 0
    (List.length cmds_none);

  (* Workspace_mismatch on stale turn still bumps epoch & records incident without failing slot. *)
  let m_ws_pi, _ =
    deliver
      (Msg.Reply_keeper_provider_input
         { keeper; turn_ref = turn_ref_a; result = Error err_ws_mismatch })
      m_loaded
  in
  Alcotest.(check bool) "stale Turn A provider_input Workspace_mismatch bumps epoch"
    true
    (not (Epoch.equal m_ws_pi.epoch m_loaded.epoch));
  Alcotest.(check bool) "stale Turn A provider_input Workspace_mismatch records incident"
    true
    (Incidents.active_count m_ws_pi.incidents > incidents_before);
  Alcotest.(check bool) "stale Turn A provider_input Workspace_mismatch does not fail slot"
    false
    (is_failed_or_read_failed (ks_of m_ws_pi).provider_input);

  let m_ws_tc, _ =
    deliver
      (Msg.Reply_keeper_tool_calls
         { keeper; turn_ref = Some turn_ref_a; result = Error err_ws_mismatch })
      m_loaded
  in
  Alcotest.(check bool) "stale Turn A tool_calls Workspace_mismatch bumps epoch"
    true
    (not (Epoch.equal m_ws_tc.epoch m_loaded.epoch));
  Alcotest.(check bool) "stale Turn A tool_calls Workspace_mismatch records incident"
    true
    (Incidents.active_count m_ws_tc.incidents > incidents_before);
  Alcotest.(check bool) "stale Turn A tool_calls Workspace_mismatch does not fail slot"
    false
    (is_failed_or_read_failed (ks_of m_ws_tc).call_evidence)

(* TUI-5: Delayed browser_scene and browser_screenshot errors for another tab
   on the same client leave the active tab's scene & screenshot intact while
   still forwarding Workspace_mismatch. *)
let test_browser_error_tab_id_guards () =
  let base = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:30 () in
  let client_id = "cl-1" in
  let client : Wire_browser_lane.browser_client_row =
    {
      client_id;
      browser = "chromium";
      version = "130";
      engine_version = "130";
      transport = "ws";
      space = None;
      ownership = None;
      presence_state = Some "online";
      presence_reason = None;
      interactions = [];
      last_activities = [];
    }
  in
  let lane : Wire_browser_lane.browser_lane_status =
    {
      ok = true;
      available = true;
      inventory_complete = true;
      client_count = 1;
      issue_count = 0;
      automatic_browse_ok = true;
      detail = None;
      clients = [ client ];
      issues = [];
    }
  in
  let make_tab id : Wire_browser_lane.browser_tab_row =
    {
      id;
      title = Printf.sprintf "Tab %d" id;
      url = Printf.sprintf "https://example.test/%d" id;
      active = id = 2;
      window_id = Some 1;
      opened_by = None;
      label = None;
      dialog_present = false;
      dialog_kind = None;
    }
  in
  let tabs_resp =
    Wire_browser_lane.Tabs_read
      {
        client_id;
        space_id = None;
        tabs = [ make_tab 1; make_tab 2 ];
        coverage = Wire_browser_lane.All_tabs;
      }
  in
  let runtime0 =
    base.runtime
    |> Runtime_browser_store.apply_browser_lane ~observed_at:t0 lane
    |> Runtime_browser_store.apply_browser_tabs ~observed_at:t0 ~client_id tabs_resp
  in
  let m0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Runtime };
      runtime =
        {
          runtime0 with
          active_tab = Nav.Runtime_addons_browser;
          addon_view = Runtime_state.Browser;
          browser_tab_selected_index = 1;
        };
    }
  in
  Alcotest.(check (option int)) "Tab 2 is selected" (Some 2)
    (Option.map
       (fun (tb : Wire_browser_lane.browser_tab_row) -> tb.id)
       (Runtime_browser_store.selected_browser_tab m0.runtime));

  let deliver reply m =
    Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let target_tab2 : Wire_browser_lane.browser_target =
    { target_client = client_id; target_space = None; target_tab = 2 }
  in
  let scene_tab2 : Wire_browser_lane.browser_scene_snapshot =
    {
      document_id = "doc-2";
      target = target_tab2;
      url = "https://example.test/2";
      title = "Tab 2";
      width = 1280.0;
      height = 720.0;
      scroll_x = 0.0;
      scroll_y = 0.0;
      view = "content";
      truncated = false;
      elapsed_ms = Some 10.0;
      nodes = [];
    }
  in
  let shot_tab2 : Wire_browser_lane.browser_screenshot_meta =
    {
      target = target_tab2;
      url = "https://example.test/2";
      title = "Tab 2";
      mime_type = "image/png";
      image_bytes = 2048;
      elapsed_ms = Some 15.0;
    }
  in
  let m1, _ =
    deliver
      (Msg.Reply_browser_scene
         {
           client_id;
           tab_id = 2;
           result = Ok (Wire_browser_lane.View_read scene_tab2);
         })
      m0
  in
  let m_loaded, _ =
    deliver
      (Msg.Reply_browser_screenshot
         {
           client_id;
           tab_id = 2;
           result = Ok (Wire_browser_lane.View_read shot_tab2);
         })
      m1
  in
  let m_loaded = { m_loaded with toast = None } in
  let incidents_before = Incidents.active_count m_loaded.incidents in
  Alcotest.(check bool) "Tab 2 browser_scene starts fresh" true
    (is_fresh_idle m_loaded.runtime.browser_scene);
  Alcotest.(check bool) "Tab 2 browser_screenshot starts fresh" true
    (is_fresh_idle m_loaded.runtime.browser_screenshot);

  let m_after_scene_err, cmds_sc =
    deliver
      (Msg.Reply_browser_scene { client_id; tab_id = 1; result = Error err_500 })
      m_loaded
  in
  Alcotest.(check bool) "stale Tab 1 scene error keeps Tab 2 browser_scene fresh"
    true
    (is_fresh_idle m_after_scene_err.runtime.browser_scene);
  Alcotest.(check bool) "stale Tab 1 scene error emits 0 toast" true
    (Option.is_none m_after_scene_err.toast);
  Alcotest.(check int) "stale Tab 1 scene error adds 0 incidents" incidents_before
    (Incidents.active_count m_after_scene_err.incidents);
  Alcotest.(check int) "stale Tab 1 scene error emits 0 cmds" 0 (List.length cmds_sc);

  let m_after_shot_err, cmds_sh =
    deliver
      (Msg.Reply_browser_screenshot { client_id; tab_id = 1; result = Error err_500 })
      m_loaded
  in
  Alcotest.(check bool) "stale Tab 1 screenshot error keeps Tab 2 screenshot fresh"
    true
    (is_fresh_idle m_after_shot_err.runtime.browser_screenshot);
  Alcotest.(check bool) "stale Tab 1 screenshot error emits 0 toast" true
    (Option.is_none m_after_shot_err.toast);
  Alcotest.(check int) "stale Tab 1 screenshot error adds 0 incidents"
    incidents_before
    (Incidents.active_count m_after_shot_err.incidents);
  Alcotest.(check int) "stale Tab 1 screenshot error emits 0 cmds" 0
    (List.length cmds_sh);

  (* Workspace_mismatch for stale Tab 1 still bumps epoch & records incident
     without poisoning Tab 2's scene or screenshot. *)
  let m_ws_sc, _ =
    deliver
      (Msg.Reply_browser_scene
         { client_id; tab_id = 1; result = Error err_ws_mismatch })
      m_loaded
  in
  Alcotest.(check bool) "stale Tab 1 scene Workspace_mismatch bumps epoch" true
    (not (Epoch.equal m_ws_sc.epoch m_loaded.epoch));
  Alcotest.(check bool) "stale Tab 1 scene Workspace_mismatch records incident" true
    (Incidents.active_count m_ws_sc.incidents > incidents_before);
  Alcotest.(check bool) "stale Tab 1 scene Workspace_mismatch does not fail slot"
    false
    (is_failed_or_read_failed m_ws_sc.runtime.browser_scene);

  let m_ws_sh, _ =
    deliver
      (Msg.Reply_browser_screenshot
         { client_id; tab_id = 1; result = Error err_ws_mismatch })
      m_loaded
  in
  Alcotest.(check bool) "stale Tab 1 screenshot Workspace_mismatch bumps epoch" true
    (not (Epoch.equal m_ws_sh.epoch m_loaded.epoch));
  Alcotest.(check bool) "stale Tab 1 screenshot Workspace_mismatch records incident"
    true
    (Incidents.active_count m_ws_sh.incidents > incidents_before);
  Alcotest.(check bool) "stale Tab 1 screenshot Workspace_mismatch does not fail slot"
    false
    (is_failed_or_read_failed m_ws_sh.runtime.browser_screenshot)

let () =
  Alcotest.run "tui_ux_round3"
    [
      ( "tui_ux_round3"
      , [
          Alcotest.test_case
            "TUI-1 wheel scrolls Keepers chat while preserving composer focus"
            `Quick test_wheel_scrolls_chat_while_composer_focused;
          Alcotest.test_case
            "TUI-2 sidebar Space collapse and collapsed-row click/scroll geometry"
            `Quick test_sidebar_collapse_space_and_collapsed_geometry;
          Alcotest.test_case
            "TUI-3 infra.code.* error handlers guard scope/path and route Workspace_mismatch"
            `Quick test_code_error_scope_and_path_guards;
          Alcotest.test_case "Prompt placement and captured bytes share identity"
            `Quick test_prompt_block_placement;
          Alcotest.test_case
            "TUI-4 keeper_context error handlers guard turn/part/None and route Workspace_mismatch"
            `Quick test_keeper_context_error_turn_and_part_guards;
          Alcotest.test_case "Replaced prompt preparations invalidate the affected text and comparison"
            `Quick test_reissued_capture;
          Alcotest.test_case
            "TUI-5 browser_scene and browser_screenshot error handlers guard tab_id"
            `Quick test_browser_error_tab_id_guards;
        ] );
    ]
