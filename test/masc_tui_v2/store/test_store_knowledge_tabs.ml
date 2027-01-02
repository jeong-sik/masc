open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_ux_batch4_knowledge_runtime_infra () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
  let mk_key key : Keymap.Input.key_event =
    { key; mods = Keymap.Input.no_mods }
  in
  let step m ev = Update.step ~now:t0 m (Msg.Key_event ev) in

  (* UX-28: [w] unpins Window_revs back to Window_24h; Knowledge_memory non-Diff subview guards [e]/[f]/[Enter] *)
  let m_mpin =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed = true; pane_index = 0 };
      knowledge =
        m0.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.pin_memory_diff_revs ~keeper:None ~from_rev:1
             ~to_rev:5;
    }
  in
  let m_mpin_w, _ = step m_mpin (char_key "w") in
  Alcotest.(check bool) "UX-28 [w] unpins Window_revs back to Window_24h"
    true
    (Knowledge_state.equal_memory_diff_window
       m_mpin_w.knowledge.memory_diff_window Knowledge_state.Window_24h);
  let m_kmem_health =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        m0.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.cycle_memory_subview;
    }
  in
  let m_kmem_e, _ = step m_kmem_health (char_key "e") in
  let m_kmem_f, _ = step m_kmem_health (char_key "f") in
  let m_kmem_ret, _ = step m_kmem_health (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "UX-28 [e]/[f] on Health subview do not mutate memory_view_mode"
    true
    (Knowledge_state.equal_memory_view_mode m_kmem_e.knowledge.memory_view_mode
       m_kmem_health.knowledge.memory_view_mode
     && Knowledge_state.equal_memory_view_mode m_kmem_f.knowledge.memory_view_mode
          m_kmem_health.knowledge.memory_view_mode);
  Alcotest.(check bool) "UX-28 [Enter] on Health subview opens no inspector" true
    (Option.is_none m_kmem_ret.nav.inspector);

  (* A pinned revision range survives a sandbox detail round trip: the jump
     unpins it, and Esc re-pins the same range on the same keeper. *)
  let inc_pin, _ =
    Incidents.push ~occurred_at_unix:1_795_254_000.0
      ~source:(Health.Source_sandbox "alpha")
      ~summary:(Say.literal "Sandbox error") ~detail:"sock missing"
      ~status:Health.Resolved Incidents.empty
  in
  let m_pin_inc =
    {
      m0 with
      nav =
        { m0.nav with workspace = Nav.Knowledge; overlay = Some Nav.Incidents };
      knowledge =
        m0.knowledge
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.pin_memory_diff_revs ~keeper:(Some "alpha")
             ~from_rev:2 ~to_rev:7;
      incidents = inc_pin;
    }
  in
  let pinned_2_7 (k : Knowledge_state.t) =
    Knowledge_state.equal_memory_diff_window k.memory_diff_window
      (Knowledge_state.Window_revs { from_rev = 2; to_rev = 7 })
    && Option.equal String.equal k.memory_diff_keeper (Some "alpha")
  in
  let m_pin_jump, _ = step m_pin_inc (char_key "o") in
  Alcotest.(check bool)
    "Sandbox jump from a pinned Memory diff opens Infra and leaves the range"
    true
    (Nav.equal_workspace m_pin_jump.nav.workspace Nav.Infra
    && not (Knowledge_memory_store.is_memory_diff_pinned m_pin_jump.knowledge));
  let m_pin_back, _ = step m_pin_jump (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool)
    "Esc after the sandbox jump restores the pinned revision range" true
    (Nav.equal_workspace m_pin_back.nav.workspace Nav.Knowledge
    && Nav.equal_knowledge_tab m_pin_back.knowledge.active_tab
         Nav.Knowledge_memory
    && pinned_2_7 m_pin_back.knowledge
    && Option.equal Knowledge_state.equal_memory_diff_window
         m_pin_back.knowledge.prev_window_before_pin
         (Some Knowledge_state.Window_24h));
  (* The palette sandbox entry uses the same jump; drive it directly. *)
  let m_pin_pal =
    { m_pin_inc with nav = { m_pin_inc.nav with overlay = None } }
  in
  let m_pal_jump, _ =
    Nav_jump.jump_to_workspace ~pane_index:1 ~return_from:m_pin_pal
      { m_pin_pal with
        infra = Infra_store.set_tab Nav.Infra_sandboxes m_pin_pal.infra }
      Nav.Infra
  in
  let m_pal_back, _ = step m_pal_jump (mk_key Keymap.Input.Escape) in
  Alcotest.(check bool)
    "Esc after a palette-style sandbox jump restores the pinned range" true
    (Nav.equal_workspace m_pal_back.nav.workspace Nav.Knowledge
    && pinned_2_7 m_pal_back.knowledge);

  (* UX-29: Wiki view fetches Get_wiki_log + multiline wiki modal warns and labels $EDITOR *)
  let m_wiki =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_wiki m0.knowledge;
    }
  in
  let wiki_cmds = View_fetches.fetches_for_current_view ~force:true m_wiki in
  Alcotest.(check bool) "UX-29 Knowledge_wiki dispatches Get_wiki_log" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_log _; _ } -> true
         | _ -> false)
       wiki_cmds);
  let multi_wiki : Wire_wiki.wiki_page_detail =
    {
      page = "arch";
      slug = "arch";
      file = "arch.md";
      sha256 = "sha-arch";
      frontmatter =
        {
          title = "Architecture";
          summary = "Overview";
          source = Wire_wiki.Source_observation;
          author = "alpha";
          created = "2026-11-20";
          updated = "2026-11-22";
          revision = 2;
          tags = [];
        };
      body_markdown = "# Heading\nLine 2\nLine 3";
      backlinks = [];
      outgoing_links = [];
      embeds = [];
      lint_findings = [];
    }
  in
  let empty_lint : Wire_wiki.wiki_index_lint =
    {
      counts =
        {
          broken_link = 0;
          unsupported_link = 0;
          broken_media_embed = 0;
          broken_wiki_embed = 0;
          broken_artifact_embed = 0;
          invalid_embed = 0;
          unsupported_embed = 0;
          orphan = 0;
          orphan_unconfirmed = 0;
          missing_sources = 0;
          hearsay_only = 0;
          unreadable_page = 0;
          revision_log_gap = 0;
          revision_log_hole = 0;
          duplicate_title_candidates = 0;
        };
      orphans = [];
      duplicate_title_candidates = [];
    }
  in
  let m_wiki_multi =
    {
      m_wiki with
      knowledge =
        m_wiki.knowledge
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0
             {
               pages_total = 1;
               pages =
                 [
                   {
                     slug = "arch";
                     file = "arch.md";
                     title = "Architecture";
                     summary = "Overview";
                     source = Wire_wiki.Source_observation;
                     author = "alpha";
                     created = "2026-11-20";
                     updated = "2026-11-22";
                     revision = 2;
                     tags = [];
                     backlink_count = 0;
                     outgoing_link_count = 0;
                     sources_count = 0;
                     hearsay_count = 0;
                     sha256 = "sha-arch";
                   };
                 ];
               lint = empty_lint;
             }
        |> Knowledge_documents_store.set_wiki_page ~slug:"arch"
             (Observed.known ~observed_at:t0 multi_wiki);
    }
  in
  let m_wiki_e, _ = step m_wiki_multi (char_key "e") in
  Alcotest.(check bool)
    "UX-29 multiline wiki [e] opens inline editor without $EDITOR nag toast"
    true
    (Option.is_some m_wiki_e.inline_modal && Option.is_none m_wiki_e.toast);
  (match m_wiki_e.inline_modal with
  | None -> Alcotest.fail "expected inline wiki edit modal"
  | Some modal ->
      Alcotest.(check string)
        "UX-29 multiline wiki [e] preserves raw multiline markdown"
        multi_wiki.body_markdown
        (Modal_form.modal_field_raw_value ~key:"wiki_body" modal);
      Alcotest.(check bool)
        "UX-29 wiki_body field enables native multiline editing" true
        (List.exists
           (fun (f : Model.modal_form_field) ->
             String.equal f.key "wiki_body" && Modal_form.modal_field_multiline f)
           modal.fields));

  (* UX-30: set_memory_diff_window resets selection/scroll/reading *)
  let k_dirty =
    {
      m0.knowledge with
      selected_diff_index = 4;
      diff_scroll_offset = 12;
      memory_reading_scroll = 5;
    }
  in
  let k_reset =
    Knowledge_memory_store.set_memory_diff_window Knowledge_state.Window_7d k_dirty
  in
  Alcotest.(check (pair int int)) "UX-30 set_memory_diff_window resets index & scroll"
    (0, 0) (k_reset.selected_diff_index, k_reset.diff_scroll_offset);

  (* UX-31: Infra > Repos & Changes natural pane order 0 Repos -> 1 Changes -> 2 Diff *)
  let repo1 : Wire_infra.repository =
    {
      id = "repo-1";
      name = "masc";
      url = "https://example.com/masc";
      default_branch = Some "main";
      resolved_local_path = "/tmp/masc";
      status = Wire_infra.Repo_cloning;
      auto_sync = true;
      keepers = [ "alpha" ];
      pulls = Pulls_not_read;
    }
  in
  let act1 : Wire_infra.repository_activity =
    {
      window_hours = 24.0;
      changes =
        [
          {
            path = "a.ml";
            keeper = "alpha";
            turn_ref = None;
            change =
              Wire_infra.Change_write
                {
                  content =
                    String.concat "\n"
                      (List.init 40 (fun i -> Printf.sprintf "line %d" i));
                };
            line_evidence = None;
            succeeded = true;
          };
          {
            path = "b.ml";
            keeper = "alpha";
            turn_ref = None;
            change = Wire_infra.Change_write { content = "hello" };
            line_evidence = None;
            succeeded = true;
          };
        ];
      incomplete = 0;
      unattributed = 0;
    }
  in
  let m_repos =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra; pane_index = 0 };
      infra =
        m0.infra
        |> Infra_store.set_tab Nav.Infra_repos_changes
        |> Infra_store.apply_repositories ~observed_at:t0
             { repositories = [ repo1 ]; reader_problem = None; repositories_error = None }
        |> Infra_store.apply_repo_activity ~repo_id:"repo-1" ~observed_at:t0 act1;
    }
  in
  let m_r_p1, _ = step m_repos (mk_key Keymap.Input.Tab) in
  let m_r_p1_dn, _ = step m_r_p1 (mk_key Keymap.Input.Down) in
  Alcotest.(check int) "UX-31 pane 1 moves change_selected_index" 1
    m_r_p1_dn.infra.change_selected_index;
  let m_r_p2, _ = step m_r_p1 (mk_key Keymap.Input.Tab) in
  let m_r_p2_dn, _ = step m_r_p2 (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "UX-31 pane 2 scrolls diff_scroll_offset" true
    (m_r_p2_dn.infra.diff_scroll_offset > 0);

  (* UX-32: Logs live-prepend anchors selection, Log_debug in level cycle, Acting <104 warns, show_raw_json resets on dive push/pop *)
  let mk_log seq =
    {
      Wire_infra.seq;
      ts = Printf.sprintf "2026-11-24T10:%02d:00Z" (seq mod 60);
      level = Wire_infra.Log_info;
      source = "server";
      module_name = "http";
      message = Printf.sprintf "msg-%d" seq;
      keeper = Some "alpha";
      turn_id = None;
      category = None;
      details = `Assoc [];
    }
  in
  let inf_logs =
    m0.infra
    |> Infra_store.set_tab Nav.Infra_activity_logs
    |> Infra_store.apply_log_snapshot [ mk_log 3; mk_log 2; mk_log 1 ]
    |> Infra_store.move_selection ~max_detail_scroll:(lazy 0) ~fleet:Fleet_state.empty ~pane_index:0 ~delta:1
  in
  Alcotest.(check int) "UX-32 logs starts at index 1 (seq 2)" 1
    inf_logs.selected_index;
  let inf_after_append =
    Infra_store.apply_log_frame { reset = false; entries = [ mk_log 4 ] }
      inf_logs
  in
  Alcotest.(check int) "UX-32 live prepend shifts selected_index to keep seq 2 anchored"
    2 inf_after_append.selected_index;
  let inf_dbg = Infra_store.cycle_log_level_filter inf_logs in
  Alcotest.(check bool) "UX-32 cycle_log_level_filter includes Log_debug first"
    true
    (match Infra_store.log_level inf_dbg with
     | Some Wire_infra.Log_debug -> true
     | Some (Wire_infra.Log_info | Wire_infra.Log_warn | Wire_infra.Log_error)
     | None -> false);
  let m_narrow_logs =
    {
      (Model.initial ~auth_session:Rbac.admin_session ~cols:96 ~rows:30 ~lang:Say.Lang_en ()) with
      nav = { m0.nav with workspace = Nav.Infra };
      infra = inf_logs;
    }
  in
  let m_narrow_act, _ = step m_narrow_logs (char_key "a") in
  Alcotest.(check bool) "UX-32 Acting rail at <104 cols stays closed with warning toast"
    true
    ((not m_narrow_act.infra.acting_rail_open) && Option.is_some m_narrow_act.toast);
  let m_raw =
    {
      m0 with
      infra = { m0.infra with show_raw_json = true };
    }
  in
  let m_pushed, _ =
    Nav_open.open_inspector m_raw (Nav.Verification_inspector "ver-1")
  in
  Alcotest.(check bool) "UX-32 open_inspector resets show_raw_json to false" false
    m_pushed.infra.show_raw_json;

  (* UX-33: Runtime [y] copies tab-appropriate entity, [o] guards focus, browser tabs preserve selected id *)
  let m_addons =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime; pane_index = 0 };
      runtime =
        Runtime_state.set_tab Nav.Runtime_addons_browser m0.runtime;
    }
  in
  let m_addons_o, addons_o_cmds = step m_addons (char_key "o") in
  Alcotest.(check bool) "UX-33 Addons [o] on pane 0 does not open external URL and guides user"
    true
    (Option.is_some m_addons_o.toast
     && not
          (List.exists
             (function Cmd.Open_external_url _ -> true | _ -> false)
             addons_o_cmds));
  let tab_row id url : Wire_browser_lane.browser_tab_row =
    {
      id;
      title = "Tab " ^ Int.to_string id;
      url;
      active = false;
      window_id = Some 1;
      opened_by = None;
      label = None;
      dialog_present = false;
      dialog_kind = None;
    }
  in
  let br_client : Wire_browser_lane.browser_client_row =
    {
      client_id = "cli-1";
      browser = "chrome";
      version = "1.0";
      engine_version = "120";
      transport = "cdp";
      space = None;
      ownership = None;
      presence_state = Some "connected";
      presence_reason = None;
      interactions = [];
      last_activities = [];
    }
  in
  let br_lane : Wire_browser_lane.browser_lane_status =
    {
      ok = true;
      available = true;
      inventory_complete = true;
      client_count = 1;
      issue_count = 0;
      automatic_browse_ok = true;
      detail = None;
      clients = [ br_client ];
      issues = [];
    }
  in
  let reply (m : Model.t) reply =
    fst (Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let ticket (m : Model.t) =
    Runtime_state.String_map.find br_client.client_id m.runtime.pending_tab_reads
  in
  let tabs m rows = reply m (Msg.Reply_browser_tabs {
    client_id = br_client.client_id; generation = ticket m;
    result = Ok (Wire_browser_lane.Tabs_read
      { client_id = br_client.client_id; space_id = None; tabs = rows; coverage = All_tabs }) })
  in
  let request m =
    let reading, commands = step m (char_key "t") in
    Alcotest.(check bool) "refresh the chosen browser client" true
      (List.exists (function
         | Cmd.Http_post { req = Cmd.Post_browser_tabs { client_id; generation }; _ } ->
             String.equal client_id br_client.client_id && Int.equal generation (ticket reading)
         | _ -> false) commands);
    reading
  in
  let selected (m : Model.t) =
    Option.map (fun (tab : Wire_browser_lane.browser_tab_row) -> tab.id)
      (Runtime_browser_store.selected_browser_tab m.runtime) in
  let browser, _ = step m_addons (char_key "t") in
  let clients = reply browser (Msg.Reply_browser_lane (Ok br_lane)) in
  let first = tab_row 10 "https://a.test" in
  let listed = tabs (request clients) [first; tab_row 20 "https://b.test/before"] in
  let focused, _ = step listed (char_key " ") in
  let chosen, _ = step focused (mk_key Keymap.Input.Down) in
  Alcotest.(check (option int)) "select the second tab before refreshing" (Some 20) (selected chosen);
  let reading = request chosen in
  Alcotest.(check (option int)) "a pending refresh cannot target the old page" None (selected reading);
  let _, during = step reading (char_key "o") in
  Alcotest.(check bool) "no external navigation during a pending tab refresh" false
    (List.exists (function Cmd.Open_external_url _ -> true | _ -> false) during);
  let moved, _ = step reading (mk_key Keymap.Input.Down) in
  let refreshed = tabs moved [tab_row 99 "https://new.test"; first; tab_row 20 "https://b.test/after"] in
  Alcotest.(check (option int)) "the same tab survives an insertion" (Some 20) (selected refreshed);
  let _, commands = step refreshed (char_key "o") in
  Alcotest.(check bool) "open the selected tab's URL after reordering" true
    (List.exists (function
       | Cmd.Open_external_url url -> String.equal (url :> string) "https://b.test/after"
       | _ -> false) commands);

  let answer m ~generation result = reply m (Msg.Reply_browser_tabs {
    client_id = br_client.client_id; generation; result }) in
  let receive m result = answer m ~generation:(ticket m) (Ok result) in
  let partial client_id space_id rows =
    Wire_browser_lane.Tabs_read { client_id; space_id; tabs = rows; coverage = Partial_tabs 1 }
  in
  let first_only = receive reading (partial br_client.client_id None [first]) in
  Alcotest.(check (option int)) "readable tabs remain selectable" (Some first.id)
    (selected first_only);
  List.iter (fun result ->
    let model = receive reading result in
    Alcotest.(check (option int)) "unread or mismatched tabs cannot retain the old target"
      None (selected model);
    let _, commands = step model (char_key "o") in
    Alcotest.(check bool) "no navigation to an unconfirmed tab" false
      (List.exists (function Cmd.Open_external_url _ -> true | _ -> false) commands))
    [ partial "different" None [first]; partial br_client.client_id (Some 2) [first];
      partial br_client.client_id None []; Wire_browser_lane.Tabs_refused None; Tabs_deferred ];
  let replacement = { br_client with space = Some { space_id = 2; space_name = "new" } } in
  let replace m = reply m (Msg.Reply_browser_lane (Ok { br_lane with clients = [replacement] })) in
  let slot (m : Model.t) =
    Runtime_browser_store.browser_tabs_for ~client_id:br_client.client_id m.runtime in
  List.iter (fun result ->
    let held = receive reading result in
    Alcotest.(check bool) "status retained on the same browser" true
      (Observed.is_value (slot (reply held (Msg.Reply_browser_lane (Ok br_lane)))));
    Alcotest.(check bool) "a replacement does not inherit a previous refusal or deferral"
      false (Observed.is_value (slot (replace held))))
    [ Wire_browser_lane.Tabs_refused None; Tabs_deferred ];
  let moved = replace first_only in
  Alcotest.(check (option int)) "reusing a client ID cannot transfer a tab to another space"
    None (selected moved);
  let next = receive (request moved) (partial br_client.client_id (Some 2) [first]) in
  Alcotest.(check (option int)) "the new space has its own read" (Some first.id) (selected next);

  let ambiguous = reply next (Msg.Reply_browser_lane (Ok {
    br_lane with clients = [br_client; replacement]; client_count = 2 })) in
  Alcotest.(check (option int)) "an ambiguous ID cannot retain the previous tab"
    None (selected ambiguous);
  let ambiguous_read = receive (request ambiguous) (partial br_client.client_id None [first]) in
  Alcotest.(check (option int)) "an ambiguous ID cannot be used to select a connection"
    None (selected ambiguous_read);

  let new_read = request (replace reading) in
  let delayed model result = answer model ~generation:(ticket reading) result in
  List.iter (fun result ->
    let late = delayed new_read result in
    Alcotest.(check int) "a prior space cannot settle the latest read" (ticket new_read) (ticket late);
    let page = receive late (partial br_client.client_id (Some 2) [first]) in
    Alcotest.(check (option int)) "a late message cannot clear the replacement"
      (Some first.id) (selected (delayed page result)))
    [ Ok Wire_browser_lane.Tabs_deferred; Ok (Tabs_refused None); Error (Msg.Http_error { status = 503; body = "late"; api_error = None }) ];
  let newer = request reading in
  let fresh = receive newer (partial br_client.client_id None [first]) in
  let late = delayed fresh (Ok (partial br_client.client_id None [])) in
  Alcotest.(check (option int)) "a newer read wins even when the clock did not move"
    (Some first.id) (selected late);

  (* UX-34: Single-member succession chain is not expandable via Space; [g] jumps Home on Memory *)
  let solo_chain_post : Wire_board.board_post =
    {
      id = "p-solo";
      node_id = "node-p-solo";
      author = "alpha";
      title = "Solo chain";
      body = "Only member";
      created_at_unix = 1795250000.0;
      updated_at_unix = Some 1795250000.0;
      score = 0;
      comment_count = 0;
      author_karma = Observed.absent;
      hearth = Some "ops";
      post_kind = None;
      visibility = None;
      line = Some { Wire_board.root_id = "root-solo"; position = 2; length = 2 };
      extras = None;
      pinned = false;
      typed_media = [];
      attachments = [];
    }
  in
  let k_solo =
    m0.knowledge
    |> Knowledge_store.set_tab Nav.Knowledge_board
    |> Knowledge_board_store.apply_board ~observed_at:t0
         {
           posts = [ solo_chain_post ];
           has_more = false;
           unreadable_sources = [];
         }
  in
  Alcotest.(check (option string))
    "UX-34 single-member chain returns None for selected_post_expandable_chain_root"
    None (Knowledge_board_store.selected_post_expandable_chain_root k_solo);
  let m_kmem_scroll =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        {
          (Knowledge_store.set_tab Nav.Knowledge_memory m0.knowledge) with
          diff_scroll_offset = 5;
          selected_diff_index = 3;
        };
    }
  in
  let m_kmem_g, _ = step m_kmem_scroll (char_key "g") in
  Alcotest.(check (pair int int)) "UX-34 bare [g] on Knowledge > Memory jumps to top (Home)"
    (0, 0)
    (m_kmem_g.knowledge.diff_scroll_offset, m_kmem_g.knowledge.selected_diff_index);

  (* Follow-up P2 from PR #54567: live apply_keepers clears ghost selected_collapsed_company *)
  let k_a = { (sample_keeper "alpha-1") with company = "org-gone"; group = Some "org-gone" } in
  let k_b = { (sample_keeper "beta-1") with company = "org-live"; group = Some "org-live" } in
  let fl_col =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0 [ k_a; k_b ]
    |> Fleet_roster.toggle_company_collapsed "org-gone"
  in
  Alcotest.(check (option string)) "Collapsed org-gone anchored before live roster refresh"
    (Some "org-gone") fl_col.selected_collapsed_company;
  let fl_refreshed = Fleet_roster.apply_keepers ~observed_at:t0 [ k_b ] fl_col in
  Alcotest.(check (option string)) "Live roster refresh clears ghost selected_collapsed_company"
    None fl_refreshed.selected_collapsed_company

let suites =
  [ ( "knowledge_tabs"
    , [ Alcotest.test_case
            "Knowledge_store multi-doc tabs: closed-sum identity, FIFO cap, dedup, cycling, neighbor fallback, layout rect"
            `Quick
            (fun () ->
              let mk_wiki slug title : Wire_wiki.wiki_page_summary =
                { slug; file = slug ^ ".md"; title; summary = "Summary " ^ slug;
                  source = Wire_wiki.Source_direct_experience; author = "alpha";
                  created = "2026-12-01"; updated = "2026-12-01"; revision = 1;
                  tags = [ "docs" ]; backlink_count = 0; outgoing_link_count = 0;
                  sources_count = 1; hearsay_count = 0; sha256 = "sha-" ^ slug }
              in
              let empty_lint : Wire_wiki.wiki_index_lint =
                { counts =
                    { broken_link = 0; unsupported_link = 0; broken_media_embed = 0;
                      broken_wiki_embed = 0; broken_artifact_embed = 0;
                      invalid_embed = 0; unsupported_embed = 0; orphan = 0;
                      orphan_unconfirmed = 0; missing_sources = 0; hearsay_only = 0;
                      unreadable_page = 0; revision_log_gap = 0;
                      revision_log_hole = 0; duplicate_title_candidates = 0 };
                  orphans = []; duplicate_title_candidates = [] }
              in
              let wiki_pages =
                List.init 7 (fun i ->
                    let n = i + 1 in
                    mk_wiki (Printf.sprintf "w%d" n) (Printf.sprintf "Wiki Page %d" n))
              in
              let wiki_idx : Wire_wiki.wiki_index =
                { pages_total = 7;
                  pages = wiki_pages; lint = empty_lint }
              in
              let mk_art id title revision : Wire_artifacts.artifact_entry =
                { id; revision; title; summary = "Art " ^ id; author = "alpha";
                  created_at_unix = 1700000000.0;
                  body = { sha256 = "sha-" ^ id; bytes = 128; mime = "text/markdown" } }
              in
              let artifacts =
                [ mk_art "a1" "Artifact One" 1; mk_art "a2" "Artifact Two" 2;
                  mk_art "a3" "Artifact Three" 3 ]
              in
              let open Knowledge_state in let open Knowledge_documents_store in let open Knowledge_store in
              let check_tabs msg expected actual =
                Alcotest.(check (list string)) msg expected (List.map doc_tab_id actual)
              in
              let check_active msg expected actual =
                Alcotest.(check (option string)) msg expected (Option.map doc_tab_id actual)
              in
              let sel_slug k =
                Option.map (fun (p : Wire_wiki.wiki_page_summary) -> p.slug)
                  (selected_wiki_page k)
              in
              (* 1. Initial load opens w1; blank ids ignored; dedup preserves order *)
              let k0 =
                empty
                |> set_tab Nav.Knowledge_wiki
                |> apply_wiki_index ~observed_at:t0 wiki_idx
                |> open_doc_tab (Tab_wiki "   ")
                |> open_doc_tab (Tab_artifact "")
              in
              check_tabs "initial Wiki load opens w1" [ "w1" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k0);
              check_active "initial Wiki active is w1" (Some "w1")
                (active_doc_tab_for Nav.Knowledge_wiki k0);
              let k1 =
                k0 |> open_doc_tab (Tab_wiki "w2") |> open_doc_tab (Tab_wiki "w1")
              in
              check_tabs "dedup preserves tab order" [ "w1"; "w2" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k1);
              check_active "dedup focuses w1" (Some "w1")
                (active_doc_tab_for Nav.Knowledge_wiki k1);
              (* 2. Bounded capacity (6) with deterministic FIFO oldest eviction *)
              Alcotest.(check int) "max_open_doc_tabs is 6" 6 max_open_doc_tabs;
              let k_full =
                List.fold_left
                  (fun acc n -> open_doc_tab (Tab_wiki (Printf.sprintf "w%d" n)) acc)
                  k1 [ 3; 4; 5; 6; 7 ]
              in
              check_tabs "FIFO eviction drops w1 when opening w7"
                [ "w2"; "w3"; "w4"; "w5"; "w6"; "w7" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_full);
              check_active "active after FIFO eviction is w7" (Some "w7")
                (active_doc_tab_for Nav.Knowledge_wiki k_full);
              (* 3. Domain isolation: Wiki vs Artifacts vs Board/Memory *)
              let k_iso =
                k_full
                |> set_tab Nav.Knowledge_artifacts
                |> apply_artifacts ~observed_at:t0 artifacts
                |> select_artifact_by_id ~id_or_sha:"sha-a2"
              in
              check_tabs "Artifacts records canonical id (not SHA) alongside a1"
                [ "a1"; "a2" ] (open_doc_tabs_for Nav.Knowledge_artifacts k_iso);
              check_tabs "Wiki tabs preserved while on Artifacts"
                [ "w2"; "w3"; "w4"; "w5"; "w6"; "w7" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_iso);
              Alcotest.(check int) "Board has 0 doc tabs" 0
                (List.length (open_doc_tabs_for Nav.Knowledge_board k_iso));
              Alcotest.(check int) "Memory has 0 doc tabs" 0
                (List.length (open_doc_tabs_for Nav.Knowledge_memory k_iso));
              let k_board = set_tab Nav.Knowledge_board k_iso in
              Alcotest.(check bool) "cycle/close on Board are no-ops" true
                (cycle_doc_tab Keymap.Next k_board == k_board
                 && close_active_doc_tab k_board == k_board);
              (* 4. Label resolution: loaded title vs unloaded fallback *)
              Alcotest.(check string) "doc_tab_label resolves Wiki title" "Wiki Page 2"
                (doc_tab_label k_iso (Tab_wiki "w2"));
              Alcotest.(check string) "doc_tab_label resolves Artifact title" "Artifact Two"
                (doc_tab_label k_iso (Tab_artifact "a2"));
              Alcotest.(check string) "doc_tab_label falls back to slug" "missing-slug"
                (doc_tab_label k_iso (Tab_wiki "missing-slug"));
              (* 5. Wrap-around cycling + selection sync *)
              let k_cyc0 =
                empty
                |> set_tab Nav.Knowledge_wiki
                |> apply_wiki_index ~observed_at:t0 wiki_idx
                |> open_doc_tab (Tab_wiki "w2")
                |> open_doc_tab (Tab_wiki "w3")
                |> activate_doc_tab (Tab_wiki "w1")
              in
              let k_prev = cycle_doc_tab Keymap.Prev k_cyc0 in
              check_active "Prev wraps w1 -> w3" (Some "w3")
                (active_doc_tab_for Nav.Knowledge_wiki k_prev);
              Alcotest.(check (option string)) "Prev syncs selected_wiki_page"
                (Some "w3") (sel_slug k_prev);
              let k_next = cycle_doc_tab Keymap.Next k_prev in
              check_active "Next wraps w3 -> w1" (Some "w1")
                (active_doc_tab_for Nav.Knowledge_wiki k_next);
              Alcotest.(check (option string)) "Next syncs selected_wiki_page"
                (Some "w1") (sel_slug k_next);
              (* 6. Deterministic close fallback: inactive, right, left, empty *)
              let k_mid = activate_doc_tab (Tab_wiki "w2") k_cyc0 in
              let k_close_inact = close_doc_tab (Tab_wiki "w1") k_mid in
              check_tabs "closing inactive w1 keeps [w2; w3]" [ "w2"; "w3" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_close_inact);
              check_active "closing inactive preserves active w2" (Some "w2")
                (active_doc_tab_for Nav.Knowledge_wiki k_close_inact);
              let k_c1 = close_active_doc_tab k_mid in
              check_tabs "closing middle w2 leaves [w1; w3]" [ "w1"; "w3" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_c1);
              check_active "closing middle falls back to right neighbor w3" (Some "w3")
                (active_doc_tab_for Nav.Knowledge_wiki k_c1);
              Alcotest.(check (option string)) "close fallback syncs selection to w3"
                (Some "w3") (sel_slug k_c1);
              let k_c2 = close_active_doc_tab k_c1 in
              check_tabs "closing rightmost w3 leaves [w1]" [ "w1" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_c2);
              check_active "closing rightmost falls back to left neighbor w1" (Some "w1")
                (active_doc_tab_for Nav.Knowledge_wiki k_c2);
              let k_c3 = close_active_doc_tab k_c2 in
              check_tabs "closing last w1 empties tabs" []
                (open_doc_tabs_for Nav.Knowledge_wiki k_c3);
              Alcotest.(check bool) "has_open_doc_tabs_for false when empty" false
                (has_open_doc_tabs_for Nav.Knowledge_wiki k_c3);
              (* 7. Background refresh does not resurrect intentionally closed tabs *)
              let k_refreshed = apply_wiki_index ~observed_at:t1 wiki_idx k_c3 in
              Alcotest.(check bool) "background refresh keeps tabs empty" false
                (has_open_doc_tabs_for Nav.Knowledge_wiki k_refreshed);
              (* 8. move_selection pane 0 & follow_wiki_link / wiki_link_back *)
              let k_moved =
                move_selection ~pane_index:0 ~max_detail_scroll:(lazy 0) ~delta:1 k_refreshed
              in
              check_tabs "move_selection pane 0 opens w2" [ "w2" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_moved);
              let k_followed =
                follow_wiki_link ~from:"w2" ~link:"w4.md" ~target:"w4" k_moved
              in
              check_tabs "follow_wiki_link records w4" [ "w2"; "w4" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_followed);
              let k_back =
                match wiki_link_back ~slug:"w4" k_followed with
                | Some k -> k
                | None -> Alcotest.fail "wiki_link_back to w2 failed"
              in
              check_active "wiki_link_back refocuses w2" (Some "w2")
                (active_doc_tab_for Nav.Knowledge_wiki k_back);
              (* 9. Wiki_card_layout tab_strip rect geometry invariant *)
              let rect_tall = Rect.make ~x:0 ~y:0 ~w:120 ~h:30 in
              let f_off =
                Wiki_card_layout.frame ~show_tab_strip:false ~zoomed:false
                  Masc_tui_ui.Layout.Wide rect_tall
              in
              let f_on =
                Wiki_card_layout.frame ~show_tab_strip:true ~zoomed:false
                  Masc_tui_ui.Layout.Wide rect_tall
              in
              Alcotest.(check bool) "show_tab_strip=false keeps tab_strip empty" true
                (Rect.is_empty f_off.tab_strip);
              Alcotest.(check int) "show_tab_strip=true allocates 1-row tab_strip" 1
                f_on.tab_strip.h;
              Alcotest.(check int) "show_tab_strip=true shrinks preview by 1 row"
                (f_off.preview.h - 1) f_on.preview.h;
              let f_short =
                Wiki_card_layout.frame ~show_tab_strip:true ~zoomed:false
                  Masc_tui_ui.Layout.Wide (Rect.make ~x:0 ~y:0 ~w:120 ~h:5)
              in
              Alcotest.(check bool) "short viewport suppresses tab_strip" true
                (Rect.is_empty f_short.tab_strip);
              (* 10. set_tab round-trip keeps selected_doc == active on Wiki & Artifacts *)
              let sel_art_id k =
                Option.map (fun (a : Wire_artifacts.artifact_entry) -> a.id)
                  (selected_artifact k)
              in
              let k_rt_w =
                k_cyc0
                |> activate_doc_tab (Tab_wiki "w2")
                |> set_tab Nav.Knowledge_board
                |> set_tab Nav.Knowledge_wiki
              in
              Alcotest.(check (option string)) "Wiki set_tab round-trip keeps selected == active (w2)"
                (Some "w2") (sel_slug k_rt_w);
              check_active "Wiki set_tab round-trip active is w2" (Some "w2")
                (active_doc_tab_for Nav.Knowledge_wiki k_rt_w);
              let k_rt_a =
                k_iso
                |> set_tab Nav.Knowledge_board
                |> set_tab Nav.Knowledge_artifacts
              in
              Alcotest.(check (option string)) "Artifacts set_tab round-trip keeps selected == active (a2)"
                (Some "a2") (sel_art_id k_rt_a);
              check_active "Artifacts set_tab round-trip active is a2" (Some "a2")
                (active_doc_tab_for Nav.Knowledge_artifacts k_rt_a);
              (* 11. List prepend/reorder preserves selected_doc == active & detail scroll *)
              let k_art_scrolled = { k_rt_a with detail_scroll_offset = 7 } in
              let k_art_prepended =
                apply_artifacts ~observed_at:t1
                  (mk_art "a0" "Prepended Artifact" 1 :: artifacts) k_art_scrolled
              in
              Alcotest.(check (option string)) "apply_artifacts prepend keeps selected == active (a2)"
                (Some "a2") (sel_art_id k_art_prepended);
              check_active "apply_artifacts prepend keeps active a2" (Some "a2")
                (active_doc_tab_for Nav.Knowledge_artifacts k_art_prepended);
              Alcotest.(check int) "apply_artifacts prepend preserves detail_scroll_offset" 7
                k_art_prepended.detail_scroll_offset;
              let k_wiki_scrolled = { k_rt_w with detail_scroll_offset = 5 } in
              let wiki_idx_prepended =
                { wiki_idx with
                  pages_total = 8;
                  pages = mk_wiki "w0" "Prepended Wiki" :: wiki_pages }
              in
              let k_wiki_prepended =
                apply_wiki_index ~observed_at:t1 wiki_idx_prepended k_wiki_scrolled
              in
              Alcotest.(check (option string)) "apply_wiki_index prepend keeps selected == active (w2)"
                (Some "w2") (sel_slug k_wiki_prepended);
              Alcotest.(check int) "apply_wiki_index prepend preserves detail_scroll_offset" 5
                k_wiki_prepended.detail_scroll_offset;
              (* 12. Vanished-document tabs: prune on refresh + preserve filter_query on missing target *)
              let wiki_without_w2 =
                { wiki_idx with
                  pages_total = 6;
                  pages = List.filter (fun (p : Wire_wiki.wiki_page_summary) -> not (String.equal p.slug "w2")) wiki_pages }
              in
              let k_pruned = apply_wiki_index ~observed_at:t1 wiki_without_w2 k_rt_w in
              check_tabs "apply_wiki_index prunes vanished w2" [ "w1"; "w3" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_pruned);
              check_active "vanished active w2 falls back to w3" (Some "w3")
                (active_doc_tab_for Nav.Knowledge_wiki k_pruned);
              Alcotest.(check (option string)) "vanished active w2 syncs selected_wiki_page to w3"
                (Some "w3") (sel_slug k_pruned);
              let k_vanished_flt =
                { k_pruned with
                  filter_query = "Wiki Page 1";
                  selected_index = 0;
                  wiki_doc_tabs =
                    { open_tabs = [ Tab_wiki "w-gone-1"; Tab_wiki "w-gone-2" ];
                      active = Some (Tab_wiki "w-gone-1") } }
              in
              let k_cyc_gone = cycle_doc_tab Keymap.Next k_vanished_flt in
              check_tabs "cycle_doc_tab drops vanished tabs" []
                (open_doc_tabs_for Nav.Knowledge_wiki k_cyc_gone);
              Alcotest.(check string) "cycle_doc_tab on vanished tabs preserves filter_query"
                "Wiki Page 1" k_cyc_gone.filter_query;
              let k_close_gone = close_active_doc_tab k_vanished_flt in
              check_tabs "close_active_doc_tab prunes vanished fallback tabs" []
                (open_doc_tabs_for Nav.Knowledge_wiki k_close_gone);
              Alcotest.(check string) "close_active_doc_tab on vanished tabs preserves filter_query"
                "Wiki Page 1" k_close_gone.filter_query;
              let k_open_gone = open_doc_tab (Tab_wiki "w-never-existed") k_pruned in
              check_tabs "open_doc_tab ignores absent slug on loaded index" [ "w1"; "w3" ]
                (open_doc_tabs_for Nav.Knowledge_wiki k_open_gone);
              let k_art_pruned =
                apply_artifacts ~observed_at:t1 [ mk_art "a1" "Artifact One" 1 ] k_rt_a
              in
              check_tabs "apply_artifacts prunes vanished a2" [ "a1" ]
                (open_doc_tabs_for Nav.Knowledge_artifacts k_art_pruned);
              Alcotest.(check (option string)) "vanished active a2 syncs selected_artifact to a1"
                (Some "a1") (sel_art_id k_art_pruned);
              (* 13. Auth demotion scrubs artifact_doc_tabs alongside artifacts catalog *)
              let m_authed =
                let base = Model.initial ~auth_session:Rbac.admin_session () in
                { base with knowledge = k_rt_a }
              in
              let m_demoted =
                Update_session.purge_disallowed_state ~session:Rbac.Probing_health m_authed
              in
              check_tabs "auth demotion scrubs artifact_doc_tabs" []
                (open_doc_tabs_for Nav.Knowledge_artifacts m_demoted.knowledge);
              check_active "auth demotion clears active artifact tab" None
                (active_doc_tab_for Nav.Knowledge_artifacts m_demoted.knowledge);
              (* 14. set_filter keeps selected_doc & active synced; background refresh never yanks *)
              let k_flt_clear =
                k_rt_w |> set_filter "Wiki" |> set_filter ""
              in
              Alcotest.(check (option string)) "set_filter clear shows w1"
                (Some "w1") (sel_slug k_flt_clear);
              check_active "set_filter clear syncs active to visible open tab w1"
                (Some "w1") (active_doc_tab_for Nav.Knowledge_wiki k_flt_clear);
              let k_flt_w = close_active_doc_tab k_flt_clear in
              check_tabs "w after set_filter closes visible w1 (not unseen w2)"
                [ "w2"; "w3" ] (open_doc_tabs_for Nav.Knowledge_wiki k_flt_w);
              let k_flt_unopened =
                k_flt_w |> set_filter "Wiki Page 1"
              in
              Alcotest.(check (option string)) "set_filter selects non-tabbed w1"
                (Some "w1") (sel_slug k_flt_unopened);
              check_active "set_filter clears active when visible doc is not an open tab"
                None (active_doc_tab_for Nav.Knowledge_wiki k_flt_unopened);
              Alcotest.(check bool) "w is no-op when filtered doc is not an open tab"
                true (close_active_doc_tab k_flt_unopened == k_flt_unopened);
              let k_flt_polled =
                apply_wiki_index ~observed_at:t1 wiki_idx
                  { k_flt_unopened with detail_scroll_offset = 4 }
              in
              Alcotest.(check (option string)) "background apply_wiki_index does not yank off filtered w1"
                (Some "w1") (sel_slug k_flt_polled);
              Alcotest.(check int) "background apply_wiki_index preserves filtered detail_scroll_offset"
                4 k_flt_polled.detail_scroll_offset;
              check_active "cycle Next from active=None enters first open tab w2"
                (Some "w2")
                (active_doc_tab_for Nav.Knowledge_wiki
                   (cycle_doc_tab Keymap.Next k_flt_unopened));
              check_active "cycle Prev from active=None enters last open tab w3"
                (Some "w3")
                (active_doc_tab_for Nav.Knowledge_wiki
                   (cycle_doc_tab Keymap.Prev k_flt_unopened));
              let k_art_flt = k_rt_a |> set_filter "Artifact Three" in
              Alcotest.(check (option string)) "Artifacts set_filter selects non-tabbed a3"
                (Some "a3") (sel_art_id k_art_flt);
              check_active "Artifacts set_filter clears active for non-tabbed a3"
                None (active_doc_tab_for Nav.Knowledge_artifacts k_art_flt);
              let k_art_polled =
                apply_artifacts ~observed_at:t1 artifacts
                  { k_art_flt with detail_scroll_offset = 6 }
              in
              Alcotest.(check (option string)) "background apply_artifacts does not yank off filtered a3"
                (Some "a3") (sel_art_id k_art_polled);
              Alcotest.(check int) "background apply_artifacts preserves filtered detail_scroll_offset"
                6 k_art_polled.detail_scroll_offset;
              (* 15. select_wiki_slug for unlisted slug preserves pending_wiki_jump_slug with open tabs *)
              let k_pending_jump =
                select_wiki_slug ~slug:"w-unlisted" k_rt_w
              in
              Alcotest.(check (option string))
                "select_wiki_slug preserves pending_wiki_jump_slug when open tabs exist"
                (Some "w-unlisted") k_pending_jump.pending_wiki_jump_slug)
      ; Alcotest.test_case
            "Wave 3 Layer 1: Knowledge zoom replaces Dive_knowledge (Board [v]/Esc/Tab, Artifacts search, Palette jumps)"
            `Quick
            (fun () ->
              let step_k m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
              let p1 : Wire_board.board_post =
                {
                  id = "w3-p1";
                  node_id = "node-w3-p1";
                  title = "W3 Post";
                  body = "Body line 1";
                  author = "alpha";
                  hearth = Some "ops";
                  score = 3;
                  comment_count = 2;
                  created_at_unix = 1_795_254_000.0;
                  updated_at_unix = None;
                  pinned = false;
                  typed_media = [];
      attachments = [];
                  author_karma = Observed.absent;
                  post_kind = Some Wire_board.Human_post;
                  visibility = Some Wire_board.Vis_public;
                  line = None;
                  extras = None;
                }
              in
              let c1 : Wire_board.board_comment =
                {
                  id = "w3-c1";
                  parent_id = None;
                  author_karma = Observed.unreported;
                  audience_label = None;
                  author = "beta";
                  body = "First comment body";
                  created_at_unix = 1_795_254_100.0;
                  score = 2;
                  attachments = [];
                }
              in
              let c2 : Wire_board.board_comment =
                {
                  id = "w3-c2";
                  parent_id = Some "w3-c1";
                  author_karma = Observed.unreported;
                  audience_label = None;
                  author = "gamma";
                  body = "Second comment body";
                  created_at_unix = 1_795_254_200.0;
                  score = 1;
                  attachments = [];
                }
              in
              let art : Wire_artifacts.artifact_entry =
                {
                  id = "w3-art-1";
                  revision = 1;
                  title = "W3 Report";
                  summary = "Summary";
                  author = "alpha";
                  created_at_unix = 1_795_254_000.0;
                  body =
                    {
                      sha256 = "sha-w3-art-1";
                      bytes = 512;
                      mime = "text/markdown";
                    };
                }
              in
              let art_body =
                String.concat "\n"
                  (List.init 50 (fun i ->
                       if i = 5 || i = 35 then
                         Printf.sprintf "needle hit line %d" i
                       else Printf.sprintf "filler line %d" i))
              in
              let art_detail : Wire_artifacts.published_artifact_detail =
                {
                  artifact = art;
                  content = art_body;
                  revisions = [];
                  sharing = Some { access = Wire_artifacts.Private; version = 1 };
                }
              in
              let base0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ~lang:Say.Lang_en () in
              let k0 =
                Knowledge_state.empty
                |> Knowledge_store.set_tab Nav.Knowledge_board
                |> Knowledge_board_store.apply_board ~observed_at:t0
                     {
                       Wire_board.posts = [ p1 ];
                       has_more = false;
                       unreadable_sources = [];
                     }
                |> Knowledge_board_store.apply_thread ~observed_at:t0 (p1, [ c1; c2 ])
                |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art ]
                |> Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 art_detail
              in
              let m_board =
                {
                  base0 with
                  nav = { base0.nav with workspace = Nav.Knowledge; pane_index = 0 };
                  knowledge = k0;
                }
              in
              (* 1. Board pane 0 [Enter] zooms in with no inspector *)
              let m_bz, _ = step_k m_board (key Keymap.Input.Enter) in
              Alcotest.(check bool)
                "Board [Enter] zooms without opening an inspector" true
                (m_bz.nav.zoomed && Option.is_none (Model.active_inspector m_bz));
              (* 2. [v] enters Thread_comments; Tab stays in unified focus ring (never hijacked!) *)
              let m_bc, _ = step_k m_bz (char_key "v") in
              Alcotest.(check bool) "[v] switches Board detail to Thread_comments"
                true
                (m_bc.knowledge.thread_view = Knowledge_state.Thread_comments);
              let m_bc_tab, _ = step_k m_bc (key Keymap.Input.Tab) in
              Alcotest.(check bool)
                "Tab in Thread_comments moves to sidebar instead of toggling thread_view"
                true
                (m_bc_tab.nav.sidebar_focused
                 && m_bc_tab.knowledge.thread_view = Knowledge_state.Thread_comments);
              (* 3. > steps to c2, [y] copies c2 body, 1st Esc returns to Thread_post, 2nd Esc unzooms *)
              let m_bc2, _ = step_k m_bc (char_key ">") in
              let _, cmds_y = step_k m_bc2 (char_key "y") in
              Alcotest.(check bool) "[y] in Thread_comments copies selected comment body"
                true
                (List.exists
                   (function
                     | Cmd.Copy_clipboard s -> String.equal s "Second comment body"
                     | _ -> false)
                   cmds_y);
              let m_esc1, _ = step_k m_bc2 (key Keymap.Input.Escape) in
              Alcotest.(check bool) "1st Esc exits Thread_comments while staying zoomed"
                true
                (m_esc1.nav.zoomed
                 && m_esc1.knowledge.thread_view = Knowledge_state.Thread_post);
              let m_esc2, _ = step_k m_esc1 (key Keymap.Input.Escape) in
              Alcotest.(check bool) "2nd Esc unzooms Board" false m_esc2.nav.zoomed;
              (* 4. Artifacts zoomed '/' + [n] updates detail_scroll_offset (never dive_scroll_offset),
                 1st Esc clears search, 2nd Esc unzooms; pane 0 '/' edits list filter_query *)
              let m_art_p0 =
                {
                  m_board with
                  knowledge =
                    Knowledge_store.set_tab Nav.Knowledge_artifacts k0;
                }
              in
              let m_art_p0_f, _ =
                Nav_filter.set_active_filter_query "W3" m_art_p0
              in
              Alcotest.(check bool)
                "Artifacts pane 0 filter edits filter_query, not artifact_search_query"
                true
                (String.equal m_art_p0_f.knowledge.filter_query "W3"
                 && String.equal m_art_p0_f.knowledge.artifact_search_query "");
              let m_art_z, _ = step_k m_art_p0 (key Keymap.Input.Enter) in
              let m_art_q, _ =
                Nav_filter.set_active_filter_query "needle" m_art_z
              in
              let m_art_n, _ = step_k m_art_q (char_key "n") in
              Alcotest.(check bool)
                "Artifacts zoomed [n] scrolls detail_scroll_offset to match and leaves dive_scroll_offset=0"
                true
                (m_art_n.knowledge.artifact_search_match_idx = 1
                 && m_art_n.knowledge.detail_scroll_offset > 0
                 && m_art_n.nav.inspector_scroll_offset = 0
                 && m_art_n.nav.keeper_detail_scroll_offset = 0);
              let m_art_esc1, _ = step_k m_art_n (key Keymap.Input.Escape) in
              Alcotest.(check bool) "1st Esc clears artifact_search_query while staying zoomed"
                true
                (m_art_esc1.nav.zoomed
                 && String.equal m_art_esc1.knowledge.artifact_search_query "");
              let m_art_esc2, _ = step_k m_art_esc1 (key Keymap.Input.Escape) in
              Alcotest.(check bool) "2nd Esc unzooms Artifacts" false
                m_art_esc2.nav.zoomed;
              (* 5. Cross-workspace jump_to_knowledge_thread from Pulse returns cleanly on Esc *)
              let m_pulse =
                { m_board with nav = { m_board.nav with workspace = Nav.Pulse } }
              in
              let m_jumped, _ =
                Nav_jump.jump_to_knowledge_thread ~return_from:m_pulse m_pulse
                  "w3-p1"
              in
              Alcotest.(check bool) "jump_to_knowledge_thread lands on Knowledge_board with return stack"
                true
                (Nav.equal_workspace m_jumped.nav.workspace Nav.Knowledge
                 && Nav.equal_knowledge_tab m_jumped.knowledge.active_tab
                      Nav.Knowledge_board
                 && Option.is_none (Model.active_inspector m_jumped)
                 && m_jumped.nav.workspace_return_stack <> []);
              let m_ret, _ = step_k m_jumped (key Keymap.Input.Escape) in
              Alcotest.(check bool) "Esc returns to Pulse" true
                (Nav.equal_workspace m_ret.nav.workspace Nav.Pulse))
      ; Alcotest.test_case
            "UX Batch 4: Memory dive/window, Wiki $EDITOR/log, Repos order, Logs anchor, Runtime [y]/[o] & [g] Home"
            `Quick test_ux_batch4_knowledge_runtime_infra
      ] )
  ]
