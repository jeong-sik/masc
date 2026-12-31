open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_term
open Masc_tui_protocol
open Masc_tui_store
open Test_keymap_matrix_fixture

(* ---------- Grid Rendering Helper (Full Chrome + Body + Overlay) ---------- *)

let grid_row_text (grid : Cell_grid.t) y =
  let cols = Cell_grid.cols grid in
  let buf = Buffer.create cols in
  for x = 0 to cols - 1 do
    let cell = Cell_grid.get grid ~x ~y in
    match cell.glyph with
    | Cell_grid.Empty -> Buffer.add_char buf ' '
    | Cell_grid.Ascii c -> Buffer.add_char buf c
    | Cell_grid.Braille mask -> Buffer.add_string buf (Cell_grid.braille_utf8 mask)
    | Cell_grid.Utf8 s -> Buffer.add_string buf s
    | Cell_grid.Continuation -> ()
  done;
  Buffer.contents buf

let grid_all_text (grid : Cell_grid.t) =
  List.init (Cell_grid.rows grid) (grid_row_text grid) |> String.concat "\n"

(* ---------- Wave 3: Scroll Bounds, Stale Guards, CanAdmin Notices & Secret Masking ---------- *)

let test_wave3_surfaces_scroll_bounds_guards_and_secrets () =
  let base = populated_model ~cols:140 ~rows:30 ~lang:Say.Lang_en () in
  let valid_hash =
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  in
  (* 2. Surface 2: Work_harness valid vs invalid notes_hash pre-seeding & Verification_inspector 4 tabs *)
  let hh_snap : Wire_verification.harness_health =
    {
      generated_at = 1795254000.0;
      scope_note = "last 7d";
      last_signal_at = Some 1795253900.0;
      calibration =
        {
          total_verdicts = 2;
          approve_count = 1;
          reject_count = 1;
          labeled_count = 2;
          false_positive_count = 0;
          false_negative_count = 0;
          agreement_rate = Some 1.0;
          distinct_runtime_count = 1;
          verdicts_with_generator_runtime = 2;
          distinct_runtime_rate = Some 1.0;
          unreadable_record_count = 0;
        };
      recent_verdicts =
        [
          {
            timestamp = 1795253900.0;
            task_id = "task-valid";
            task_title = "Valid hash verdict";
            agent_name = "alpha";
            decision = Wire_verification.Harness_reject;
            reason = "";
            evaluator_runtime = "opus";
            notes_hash = valid_hash;
            review_request_id = None;
          };
          {
            timestamp = 1795253800.0;
            task_id = "task-bad";
            task_title = "Bad hash verdict";
            agent_name = "beta";
            decision = Wire_verification.Harness_reject;
            reason = "";
            evaluator_runtime = "opus";
            notes_hash = "not-a-valid-64-hex";
            review_request_id = None;
          };
        ];
      unreadable_verdicts_count = 0;
    }
  in
  let m_hh =
    {
      base with
      nav = { base.nav with workspace = Nav.Work; pane_index = 0 };
      work =
        base.work
        |> Work_store.set_tab Nav.Work_harness
        |> Work_store.apply_harness_health ~observed_at:t0 hh_snap;
    }
  in
  let m_hh_y, _ = step m_hh (char_key "y") in
  Alcotest.(check bool) "Work_harness [y] pre-seeds valid 64-hex notes_hash" true
    (Option.equal Nav.equal_overlay m_hh_y.nav.overlay
       (Some (Nav.Inline_action (Nav.Harness_overrule valid_hash))));
  let m_hh_bad = fst (step m_hh (mk_key Keymap.Input.Down)) in
  let m_hh_bad_n, _ = step m_hh_bad (char_key "n") in
  Alcotest.(check bool)
    "Work_harness [n] refuses empty modal when notes_hash is invalid (warns instead)"
    true
    (Option.is_none m_hh_bad_n.nav.overlay && Option.is_some m_hh_bad_n.toast);

  let harness_reply model reply =
    fst
      (Update.step ~now:t0 model
         (Msg.Http_reply { epoch = model.Model.epoch; reply }))
  in
  let reading =
    harness_reply m_hh (Msg.Reply_harness_health_started t0)
  in
  Alcotest.(check bool) "Harness read starts while retaining the selected sample" true
    (Observed.is_loading reading.work.harness_read
     && Observed.is_stale reading.work.harness_health
     && Work_store.selected_harness_verdict reading.work
        = List.nth_opt hh_snap.recent_verdicts 0);
  let harness_get = function
    | Cmd.Http_get { req = Cmd.Get_harness_health; _ } -> true
    | _ -> false
  in
  Alcotest.(check bool) "Harness does not request a non-forced read in flight" false
    (List.exists harness_get (View_fetches.fetches_for_current_view reading));
  let failed =
    harness_reply reading
      (Msg.Reply_harness_health
         (Error
            (Msg.Http_error
               { status = 503; body = "retry later"; api_error = None })))
  in
  Alcotest.(check bool) "Harness failure leaves the old rows and a retryable error" true
    (Observed.is_stale failed.work.harness_health
     && Work_store.harness_verdicts_list failed.work = hh_snap.recent_verdicts
     && (match failed.work.harness_read with
         | Observed.Failed { reason; retryable; _ } ->
             retryable && not (String.equal reason "")
         | Observed.Loading _ | Observed.Value _ | Observed.Absent
         | Observed.Unreported -> false));
  Alcotest.(check bool) "Harness can retry after a read failure" true
    (List.exists harness_get (View_fetches.fetches_for_current_view failed));
  let incomplete = { hh_snap with recent_verdicts = []; unreadable_verdicts_count = 3 } in
  let partial = harness_reply failed (Msg.Reply_harness_health (Ok incomplete)) in
  Alcotest.(check bool) "Harness partial success replaces the failure and sample" true
    (Observed.is_value partial.work.harness_read
     && not (Observed.is_stale partial.work.harness_health)
     && Option.exists
          (fun (v : Wire_verification.harness_health) -> v.unreadable_verdicts_count = 3)
          (Observed.to_option partial.work.harness_health)
     && Option.is_none (Work_store.selected_harness_verdict partial.work));
  let mismatch =
    Msg.Workspace_mismatch
      {
        expected_instance = Some "first";
        observed_instance = Some "second";
        observed_workspace_sha256 = Some "second-workspace";
        message = "workspace changed";
      }
  in
  let moved = harness_reply m_hh_y (Msg.Reply_harness_health (Error mismatch)) in
  let moved, _ =
    Update.step ~now:t0 moved
      (Msg.Http_reply { epoch = m_hh.epoch; reply = Msg.Reply_harness_health (Ok hh_snap) })
  in
  Alcotest.(check bool) "New epoch drops the old sample and its unsent label" true
    (not (Epoch.equal moved.epoch m_hh.epoch)
     && Work_store.harness_verdicts_list moved.work = []
     && Option.is_none (Work_store.selected_harness_verdict moved.work)
     && Option.is_none moved.inline_modal);

  (* Verification_inspector [v] cycles verification tabs + CanAdmin 403 notice *)
  let m_vdive =
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Work;
          inspector = Some (Nav.Verification_inspector "verif-1");
        };
      work =
        Work_store.mark_verification_evidence_denied ~at:t0 ~reason:"403 CanAdmin"
          base.work;
    }
  in
  let sample : Wire_verification.verification_rocq =
    { updated_at = "2026-12-01T10:00:00Z";
      rocq = Wire_verification.Rocq.Unavailable NO_REGISTRY } in
  let m_vdive = { m_vdive with work =
      Work_store.apply_verification_rocq ~observed_at:t0 sample m_vdive.work } in
  let m_vd_sum, summary = step m_vdive (char_key "v") in
  let m_vd_rocq, observations = step m_vd_sum (char_key "v") in
  let reads_source cmds =
    List.find_map (function
      | Cmd.Http_get { req = Cmd.Get_verification_rocq { generation }; _ } -> Some generation
      | _ -> None) cmds
  in
  let requested cmds =
    match reads_source cmds with Some g -> g | None -> Alcotest.fail "missing Rocq read"
  in
  let deliver (m : Model.t) generation result =
    let reply = Msg.Reply_verification_rocq { generation; result } in
    fst (Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let notice (m : Model.t) =
    let data = {|{"type":"dashboard_observation_changed","topic":"verification_rocq","scope":"workspace"}|} in
    let event = Msg.Sse_observer_delivery (Wire_observer.decode_frame { id = None; data }) in
    Update.step ~now:t0 m (Msg.Sse_event { epoch = m.epoch; event })
  in
  Alcotest.(check (option int)) "summary does not verify checkout inputs" None (reads_source summary);
  Alcotest.(check (option int)) "invisible notice does not start a source read"
    None (reads_source (snd (notice m_vd_sum)));
  let first = requested observations in
  Alcotest.(check bool) "Rocq entry invalidates the previous result" true
    (Observed.is_stale m_vd_rocq.work.verification_rocq);
  let m_vd_evidence, _ = step m_vd_rocq (char_key "v") in
  let cycle m = step m (char_key "v") in
  let reopened, again = cycle (fst (cycle m_vd_evidence)) in
  let second = requested again in
  let refreshed, refresh = step reopened (char_key "r") in
  let third = requested refresh in
  Alcotest.(check bool) "each new read owns a distinct generation" true
    (first < second && second < third);
  let module R = Wire_verification.Rocq in
  let suite : R.suite =
    Rocq_registry.of_fields ~name:"demo" ~namespace:"Demo" ~proof:"proofs/demo/Demo.v"
      ~extraction:"lib/demo/demo_laws" ~listed:1 |> Result.get_ok
  in
  let old = { sample with rocq = R.Verified {
      verified_at = sample.updated_at; prover = "Rocq"; ocaml = "5.3";
      inputs_sha256 = String.make 64 'a'; results = [suite, 2] } } in
  let newer = { sample with rocq = R.Stale (INPUTS_CHANGED, [suite]) } in
  let pending = deliver (deliver refreshed first (Ok old)) second (Error (Msg.Decode_error "old")) in
  Alcotest.(check bool) "superseded success and failure cannot end the new read" true
    (match pending.work.verification_rocq with
     | Observed.Value { data; freshness = Stale; reading = Reading _; _ } -> data = sample
     | _ -> false);
  let latest = deliver (deliver pending third (Ok newer)) first (Ok old) in
  Alcotest.(check bool) "delayed success cannot overwrite the current observation" true
    (match latest.work.verification_rocq with
     | Observed.Value { data; freshness = Fresh; reading = Idle; _ } -> data = newer
     | _ -> false);
  let announced, new_reads = notice latest in
  let fourth = requested new_reads in
  Alcotest.(check bool) "visible inventory notice revalidates the source" true
    (fourth > third && Observed.is_stale announced.work.verification_rocq);
  Alcotest.(check bool) "Verification_inspector [v] cycles Evidence, Summary, Rocq, Evidence"
    true
    (Work_store.equal_verification_dive_tab m_vd_sum.work.verification_dive_tab
       Work_store.Verif_tab_summary
     && Work_store.equal_verification_dive_tab m_vd_rocq.work.verification_dive_tab
          Work_store.Verif_tab_rocq
     && Work_store.equal_verification_dive_tab m_vd_evidence.work.verification_dive_tab
          Work_store.Verif_tab_evidence);

  (* 3. Surface 3: Infra_code stale (scope, path) guard + file scroll bounds + [g] git mode cycle *)
  let big_file_content =
    String.concat "\n" (List.init 80 (fun i -> Printf.sprintf "let line_%d = %d" i i))
  in
  let inf_code =
    base.infra
    |> Infra_store.set_tab Nav.Infra_code
    |> Infra_store.apply_workspace_file ~observed_at:t0 ~scope:Wire_infra.Ws_project
         ~path:"lib/demo.ml"
         { path = "lib/demo.ml"; content = big_file_content; revision = "rev1" }
    |> Infra_store.apply_workspace_file ~observed_at:t0
         ~scope:(Wire_infra.Ws_repo "other-repo") ~path:"other.ml"
         { path = "other.ml"; content = "STALE_SCOPE"; revision = "rev2" }
  in
  Alcotest.(check (option string)) "Infra_code stale scope guard ignores wrong scope file"
    (Some "lib/demo.ml")
    (Option.map (fun (f : Wire_infra.workspace_file_content) -> f.path)
       (Infra_store.open_file_for_current inf_code));
  let m_code =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 1 };
      infra = inf_code;
    }
  in
  let m_code_end, _ = step m_code (mk_key Keymap.Input.End) in
  let m_code_extra, _ = step m_code_end (mk_key Keymap.Input.Down) in
  Alcotest.(check bool) "Infra_code file viewer End scrolls > 0" true
    (m_code_end.infra.code.file_scroll_offset > 0);
  Alcotest.(check int) "Infra_code file viewer Down past End stays clamped"
    m_code_end.infra.code.file_scroll_offset
    m_code_extra.infra.code.file_scroll_offset;
  let m_code_top, _ = step m_code_end (char_key "g") in
  Alcotest.(check int) "Infra_code [g] jumps to top (Vim Home)" 0
    m_code_top.infra.code.file_scroll_offset;
  (* Down and Up move the file's cursor; the view moves only when the cursor
     would leave it. *)
  let m_code_down, _ = step m_code (mk_key Keymap.Input.Down) in
  Alcotest.(check (pair int int)) "Infra_code Down moves the cursor, not the view"
    (1, 0)
    (m_code_down.infra.code.file_cursor_line, m_code_down.infra.code.file_scroll_offset);
  Alcotest.(check int) "Infra_code End puts the cursor on the last line" 79
    m_code_end.infra.code.file_cursor_line;
  Alcotest.(check bool) "Infra_code End leaves the cursor inside the view" true
    (m_code_end.infra.code.file_cursor_line >= m_code_end.infra.code.file_scroll_offset);
  Alcotest.(check int) "Infra_code [g] puts the cursor on the first line" 0
    m_code_top.infra.code.file_cursor_line;
  let m_code_git, _ = step m_code (char_key "v") in
  Alcotest.(check bool) "Infra_code [v] cycles File -> Git Status" true
    (Infra_store.equal_code_right_mode m_code_git.infra.code.right_mode
       Infra_store.Code_git_status);
  let expected_code_scopes =
    Wire_infra.Ws_project
    :: (List.map
          (fun (r : Wire_infra.repository) -> Wire_infra.Ws_repo r.id)
          (Infra_store.filtered_repositories m_code.infra)
       @
       match Observed.to_option m_code.fleet.keepers with
       | Some ks ->
           List.map
             (fun (k : Wire_keepers_roster.keeper_summary) -> Wire_infra.Ws_keeper k.name)
             ks
       | None -> [])
  in
  Alcotest.(check bool) "Infra_code has multiple scopes to cycle via [s]" true
    (List.length expected_code_scopes >= 2);
  Alcotest.(check bool) "Infra_code starts on Ws_project scope" true
    (Wire_infra.equal_workspace_scope m_code.infra.code.scope
       Wire_infra.Ws_project);
  let m_code_cycled =
    List.fold_left
      (fun m_cur expected_next ->
        let m_next, cmds = step m_cur (char_key "s") in
        Alcotest.(check bool)
          "Infra_code [s] cycles to expected next code scope" true
          (Wire_infra.equal_workspace_scope m_next.infra.code.scope
             expected_next);
        Alcotest.(check bool)
          "Infra_code [s] triggers workspace fetches for cycled scope" true
          (List.length cmds > 0);
        m_next)
      m_code
      (List.tl expected_code_scopes @ [ Wire_infra.Ws_project ])
  in
  Alcotest.(check bool) "Infra_code [s] wraps cleanly back to Ws_project" true
    (Wire_infra.equal_workspace_scope m_code_cycled.infra.code.scope
       Wire_infra.Ws_project);

  (* 4. Surface 4: Knowledge > Memory & Keeper > Memory [v] sub-views + [g] Braille intact *)
  let m_kmem =
    {
      base with
      nav = { base.nav with workspace = Nav.Knowledge };
      knowledge = Knowledge_store.set_tab Nav.Knowledge_memory base.knowledge;
    }
  in
  let m_kmem_hl, _ = step m_kmem (char_key "v") in
  let m_kmem_ctx, _ = step m_kmem_hl (char_key "v") in
  Alcotest.(check bool) "Knowledge > Memory [v] cycles Diff->Health/Ledger->Context"
    true
    (Knowledge_state.equal_memory_subview m_kmem_hl.knowledge.memory_subview
       Knowledge_state.Mem_health_ledger
     && Knowledge_state.equal_memory_subview m_kmem_ctx.knowledge.memory_subview
          Knowledge_state.Mem_context);
  let m_kpmem =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_memory;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      knowledge =
        Knowledge_memory_store.apply_keeper_memory_facts ~observed_at:t0 ~keeper:"alpha"
          {
            keeper = "alpha";
            ordinary =
              Wire_keeper_memory.Memory_store_present
                {
                  revision = 3;
                  snapshot_sha256 = "sha-alpha";
                  updated_at_unix = 1795250000.0;
                  facts =
                    [
                      {
                        memory_id = "f-1";
                        claim = "fact one";
                        category = Wire_keeper_memory.Cat_custom "architecture";
                        origin = Wire_keeper_memory.Origin_authored;
                        basis = Wire_keeper_memory.Basis_observed;
                        first_seen_unix = 1795250000.0;
                        last_seen_unix = 1795250000.0;
                        merged_from = [];
                        events =
                          {
                            retrieval = Wire_keeper_memory.Never_retrieved;
                            search_turns = [];
                            retracted_count = 0;
                            revised_from = [];
                          };
                      };
                    ];
                  support_invalidations = [];
                };
            source_bound = Wire_keeper_memory.Memory_store_absent;
            events_unreadable_lines = 0;
            search_history = None;
            events_read_error = None;
          }
          base.knowledge;
    }
  in
  let m_kpm_h, _ = step m_kpmem (char_key "v") in
  let m_kpm_f, _ = step m_kpm_h (char_key "v") in
  let m_kpm_f_tog, _ = step m_kpm_f (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "Keeper > Memory Facts Tree Enter collapses category" true
    (Knowledge_state.String_set.mem "architecture"
       m_kpm_f_tog.knowledge.collapsed_fact_categories);

  (* 5. Surface 5: Keeper_identity masked GitHub PAT NEVER echoed/leaked in grid or toast *)
  let secret_pat = "test-pat-Wave3SecretMustNeverLeak123456" in
  let m_id =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_identity;
      nav =
        {
          base.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let m_pat_open, _ = step m_id (char_key ~shift:true "K") in
  Alcotest.(check bool) "[K] opens Github_token_form modal" true
    (Option.equal Nav.equal_overlay m_pat_open.nav.overlay
       (Some (Nav.Inline_action (Nav.Github_token_form "alpha"))));
  let m_pat_typed, _ = type_str m_pat_open secret_pat in
  let pat_grid_txt = grid_all_text (render_full ~model:m_pat_typed) in
  let contains needle hay =
    let n = String.length needle and h = String.length hay in
    let rec f i =
      if i + n > h then false
      else if String.sub hay i n = needle then true
      else f (i + 1)
    in
    f 0
  in
  Alcotest.(check bool) "Masked PAT modal NEVER renders plaintext PAT" false
    (contains secret_pat pat_grid_txt);
  let m_pat_sub, pat_cmds = step m_pat_typed (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "PAT submit emits Post_github_token" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_github_token { keeper = "alpha"; token; _ }; _ }
           when String.equal token secret_pat ->
             true
         | _ -> false)
       pat_cmds);
  Alcotest.(check bool) "PAT submit toast NEVER leaks plaintext PAT" false
    (match m_pat_sub.toast with
    | Some t -> contains secret_pat (Say.resolve Say.Lang_en t.message)
    | None -> false);

  (* Surface 5b: Addons [p] Package Catalog toggle & Connectors /connector/names ←/→ picker *)
  let m_add =
    {
      base with
      nav = { base.nav with workspace = Nav.Runtime };
      runtime = Runtime_state.set_tab Nav.Runtime_addons_browser base.runtime;
    }
  in
  let m_add_cat, _ = step m_add (char_key "p") in
  Alcotest.(check bool) "Addons [p] toggles Package Catalog mode" true
    (m_add_cat.runtime.addon_view = Catalog);

  let name_page connector_id kind mappings : Wire_connectors.connector_names_page =
    { connector_id; kind; mappings; total = List.length mappings; has_more = false }
  in
  let seed_channel_names connector_id mappings =
    let scope = Wire_connectors.Channel_names in
    Runtime_connectors_store.update_connector_name_page ~connector_id ~scope
      (fun _ -> Observed.known ~observed_at:t0 (name_page connector_id scope mappings))
  in
  let picker_connectors =
    Observed.to_option base.runtime.connectors
    |> Option.value ~default:[]
    |> List.map (fun (row : Wire_connectors.connector_row) ->
           match row.connector_id with
           | "telegram-eng" -> { row with connector_id = "telegram" }
           | "discord-ops" -> { row with connector_id = "discord" }
           | _ -> row)
  in
  let m_conn =
    {
      base with
      nav = { base.nav with workspace = Nav.Runtime };
      runtime =
        Runtime_state.set_tab Nav.Runtime_connectors base.runtime
        |> Runtime_connectors_store.apply_connectors ~observed_at:t0 picker_connectors
        |> seed_channel_names "telegram"
             [
               { id = "C01ENG"; name = "engineering" };
               { id = "C02OPS"; name = "ops" };
             ]
        |> seed_channel_names "discord" [ { id = "D01OPS"; name = "discord ops" } ];
    }
  in
  let m_bind, _ = step m_conn (char_key "n") in
  let m_bind_kind = fst (step m_bind (mk_key Keymap.Input.Tab)) in
  let m_bind_ch = fst (step m_bind_kind (mk_key Keymap.Input.Tab)) in
  let m_bind_cycled = fst (step m_bind_ch (mk_key Keymap.Input.Right)) in
  let ch_val =
    match m_bind_cycled.inline_modal with
    | Some md -> Modal_form.modal_field_value ~key:"channel" md
    | None -> ""
  in
  Alcotest.(check bool) "Connector Bind modal ←/→ cycles real channel_id from /connector/names"
    true
    (String.equal ch_val "C01ENG" || String.equal ch_val "C02OPS");

  (* The arrows replace only an id offered by the current scope's list. *)
  let with_modal_fields values (m : Model.t) =
    match m.inline_modal with
    | None -> Alcotest.fail "expected an open modal"
    | Some md ->
        let fields =
          List.map
            (fun (f : Model.modal_form_field) ->
              match List.assoc_opt f.key values with
              | Some value -> { f with value }
              | None -> f)
            md.fields
        in
        { m with inline_modal = Some { md with fields } }
  in
  let modal_value key (m : Model.t) =
    match m.inline_modal with
    | Some md -> Modal_form.modal_field_value ~key md
    | None -> "<closed>"
  in
  let after arrow m = fst (step m (mk_key arrow)) in
  Alcotest.(check string) "Telegram offers a channel target" "channel"
    (modal_value "kind" (after Keymap.Input.Right m_bind_kind));
  let _, rejected = step
      (with_modal_fields [ ("kind", "server"); ("channel", "G01OPS");
                           ("keeper", "alpha") ] m_bind_ch)
      (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "a manually entered Telegram server sends no binding" false
    (has_cmd (function Cmd.Http_post { req = Cmd.Post_connector_bind _; _ } -> true
                     | _ -> false) rejected);
  let m_discord_kind =
    with_modal_fields [ ("connector", "discord"); ("channel", "C01ENG") ] m_bind_kind
  in
  let m_server_kind, query = step m_discord_kind (mk_key Keymap.Input.Right) in
  Alcotest.(check string) "changing target scope clears the old channel ID" ""
    (modal_value "channel" m_server_kind);
  let fetches_discord_servers = has_cmd (function
      | Cmd.Http_get { req = Cmd.Get_connector_names
                          { connector = "discord"; scope = Wire_connectors.Server_names }; _ } -> true
      | _ -> false) in
  Alcotest.(check bool) "server scope reads the selected connector's named servers" true
    (fetches_discord_servers query);
  let waiting = { m_server_kind with
                  runtime = Runtime_state.set_tab Nav.Runtime_connectors Runtime_state.empty } in
  let _, after_roster = Update.step ~now:t0 waiting
      (Msg.Http_reply { epoch = waiting.epoch; reply = Msg.Reply_connectors { generation = waiting.runtime.connector_generation; result = Ok picker_connectors } }) in
  Alcotest.(check bool) "a connector list arriving during binding starts the server lookup" true
    (fetches_discord_servers after_roster);
  let scope = Wire_connectors.Server_names in
  let page = name_page "discord" scope [ { id = "G01OPS"; name = "ops server" } ] in
  let m_named, _ =
    Update.step ~now:t0 m_server_kind
      (Msg.Http_reply { epoch = m_server_kind.epoch;
                        reply = Msg.Reply_connector_names { connector = "discord"; scope; result = Ok page } })
  in
  Alcotest.(check (list string)) "server lookup leaves the same connector's channel names available"
    [ "D01OPS" ]
    (List.map (fun (name : Wire_connectors.connector_name_mapping) -> name.id)
       (Runtime_connectors_store.connector_channel_names ~connector_id:"discord" m_named.runtime));
  let _, refreshed = step (after Keymap.Input.Left m_named) (mk_key Keymap.Input.Right) in
  Alcotest.(check bool) "selecting server scope again refreshes its names" true
    (fetches_discord_servers refreshed);
  let picked = m_named |> after Keymap.Input.Tab |> after Keymap.Input.Right in
  let _, bound =
    step (with_modal_fields [ ("keeper", "alpha") ] picked) (mk_key Keymap.Input.Enter)
  in
  Alcotest.(check bool) "picking a server submits its server binding" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_connector_bind
                             { connector = "discord";
                               target = Wire_connectors.Server_target "G01OPS"; keeper_name = "alpha"; _ }; _ } -> true
         | _ -> false)
       bound);
  List.iter
    (fun (label, values, expected) ->
      let typed = with_modal_fields values m_bind_ch in
      List.iter
        (fun arrow ->
          Alcotest.(check string) label expected
            (modal_value "channel" (after arrow typed)))
        [ Keymap.Input.Left; Keymap.Input.Right ])
    [
      ( "a server id is left alone"
      , [ ("channel", "5544"); ("kind", "server") ]
      , "5544" );
      ( "a listed id given as a server id is left alone"
      , [ ("channel", "C01ENG"); ("kind", "Server") ]
      , "C01ENG" );
      ("an unlisted channel id is left alone", [ ("channel", "999") ], "999");
    ];
  Alcotest.(check string) "a listed channel id still cycles" "C02OPS"
    (modal_value "channel"
       (after Keymap.Input.Right
          (with_modal_fields [ ("channel", "C01ENG") ] m_bind_ch)));
  let m_two_lists =
    {
      m_bind with
      runtime =
        seed_channel_names "discord"
          [ { id = "D01OPS"; name = "ops" } ]
          m_bind.runtime;
    }
  in
  let switched values =
    after Keymap.Input.Right
      (with_modal_fields (("connector", "telegram") :: values) m_two_lists)
  in
  Alcotest.(check string) "the arrow moved to the next connector" "discord"
    (modal_value "connector" (switched [ ("channel", "C01ENG") ]));
  Alcotest.(check string) "switching replaces an id the old list supplied"
    "D01OPS"
    (modal_value "channel" (switched [ ("channel", "C01ENG") ]));
  let without_next_page = { m_bind with runtime =
      Runtime_connectors_store.update_connector_name_page ~connector_id:"discord" ~scope:Wire_connectors.Channel_names
        (fun _ -> Observed.unreported) m_bind.runtime } in
  Alcotest.(check string) "switching to an unread list clears the old picker ID" ""
    (modal_value "channel"
       (after Keymap.Input.Right (with_modal_fields
         [ ("connector", "telegram"); ("channel", "C01ENG") ] without_next_page)));
  Alcotest.(check string) "switching keeps a server id" "5544"
    (modal_value "channel"
       (switched [ ("channel", "5544"); ("kind", "server") ]));
  Alcotest.(check string) "switching keeps an unlisted id" "999"
    (modal_value "channel" (switched [ ("channel", "999") ]));

  (* Slack keeps no binding rows ([configured_bindings = None]): each Keeper
     answers through its own app. Selected or not, the bind form never names
     it. *)
  let slack_row : Wire_connectors.connector_row =
    {
      connector_id = "slack";
      display_name = "Slack";
      connection = Wire_connectors.Connector_connected;
      enabled = true;
      config_state = Wire_connectors.Config_enabled;
      error = None;
      configured_bindings = None;
      gateway = None;
    }
  in
  let m_slack_selected =
    {
      m_conn with
      runtime =
        {
          (Runtime_connectors_store.apply_connectors ~observed_at:t0
             (slack_row :: picker_connectors) m_conn.runtime)
          with
          connector_selected_index = 0;
        };
    }
  in
  Alcotest.(check (option string)) "the selected connector is Slack" (Some "slack")
    (Option.map
       (fun (c : Wire_connectors.connector_row) -> c.connector_id)
       (Runtime_connectors_store.selected_connector m_slack_selected.runtime));
  let m_slack_bind, _ = step m_slack_selected (char_key "n") in
  let rec cycled_connectors count m seen =
    if count <= 0 then seen
    else
      let next = after Keymap.Input.Right m in
      cycled_connectors (count - 1) next (modal_value "connector" next :: seen)
  in
  let offered =
    cycled_connectors (List.length picker_connectors + 1) m_slack_bind
      [ modal_value "connector" m_slack_bind ]
  in
  let rows_connector_ids =
    List.map
      (fun (c : Wire_connectors.connector_row) -> c.connector_id)
      picker_connectors
  in
  Alcotest.(check (list string))
    "the bind form offers exactly the connectors with binding rows"
    (List.sort_uniq String.compare rows_connector_ids)
    (List.sort_uniq String.compare offered);
  let _, slack_bind_cmds =
    step
      (with_modal_fields [ ("channel", "C01ENG"); ("keeper", "alpha") ] m_slack_bind)
      (mk_key Keymap.Input.Enter)
  in
  Alcotest.(check bool)
    "the bind form opened on Slack posts one binding, to a connector with rows"
    true
    (match
       List.filter_map
         (function
           | Cmd.Http_post { req = Cmd.Post_connector_bind { connector; _ }; _ } ->
               Some connector
           | _ -> None)
         slack_bind_cmds
     with
     | [ connector ] -> List.mem connector rows_connector_ids
     | _ -> false);

  (* 6. Wave 3 adversarial review regressions (#416 & #417) *)
  (* 6b. Activity backfill deduplicates by seq and orders newest-first *)
  let act_items : Wire_infra.activity_event_item list =
    [
      {
        seq = 10;
        ts_ms = 1795254000000;
        ts_iso = "";
        kind = Activity_event_kind.Other "turn.old";
        actor_id = Some "alpha";
        actor_kind = Some "keeper";
        subject_id = None;
        tags = [];
        payload = `Null;
      };
      {
        seq = 12;
        ts_ms = 1795254005000;
        ts_iso = "";
        kind = Activity_event_kind.Other "turn.new";
        actor_id = Some "alpha";
        actor_kind = Some "keeper";
        subject_id = None;
        tags = [];
        payload = `Null;
      };
    ]
  in
  let inf_act =
    Infra_store.empty
    |> Infra_store.apply_activity_events_backfill act_items
    |> Infra_store.apply_activity_events_backfill act_items
  in
  Alcotest.(check int) "activity backfill deduplicates seq on repeat refresh" 2
    (List.length inf_act.activity_events);
  Alcotest.(check string) "activity backfill sorts newest-first" "turn.new"
    (List.hd inf_act.activity_events).summary;

  (* 6c. Addons Package Preview scrolls in the catalog detail pane *)
  let rt_cat_scroll =
    Runtime_store.move_selection ~pane_index:1 ~max_detail_scroll:(lazy 20) ~delta:5
      m_add_cat.runtime
  in
  Alcotest.(check int) "Addons Package Preview scrolls detail_scroll_offset" 5
    rt_cat_scroll.detail_scroll_offset;

  (* 6d. Code stale path guard rejects file/diff for non-active path *)
  let inf_path_guard =
    Infra_store.empty
    |> Infra_store.set_tab Nav.Infra_code
    |> Infra_store.set_code_active_file (Some "lib/active.ml")
    |> Infra_store.apply_workspace_file ~observed_at:t0
         ~scope:Wire_infra.Ws_project ~path:"lib/stale.ml"
         { path = "lib/stale.ml"; content = "STALE"; revision = "r0" }
  in
  Alcotest.(check bool) "Code stale-path guard drops non-active file reply" true
    (Option.is_none (Infra_store.open_file_for_current inf_path_guard));

  (* 6e. OAuth mutation Ack triggers Get_oauth_attached_tools refetch *)
  let _, oauth_cmds =
    Update.step ~now:t0 m_id
      (Msg.Http_reply
         {
           epoch = m_id.epoch;
           reply =
             Msg.Reply_oauth_mutation
               {
                 keeper = "alpha";
                 label = Say.literal "OAuth refreshed";
                 result = Ok [];
               };
         })
  in
  Alcotest.(check bool) "Reply_oauth_mutation Ok refetches attached-tools" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_oauth_attached_tools { keeper = "alpha" }; _ }
           ->
             true
         | _ -> false)
       oauth_cmds);

  (* 7. Wave 3 PR #54486 P2 review regressions (a)-(g) *)
  let is_stale_value = function
    | Observed.Value { freshness = Observed.Stale; _ } -> true
    | Observed.Value { freshness = Observed.Fresh; _ }
    | Observed.Loading _
    | Observed.Absent
    | Observed.Unreported
    | Observed.Failed _ ->
        false
  in
  let is_unreported = function
    | Observed.Unreported -> true
    | Observed.Loading _
    | Observed.Value _
    | Observed.Absent
    | Observed.Failed _ ->
        false
  in

  (* 7a. 4 *_auth_denied flags reset on mark_stale_all + force=true bypass in View_fetches *)
  let kc_denied =
    base.keeper_context
    |> Keeper_context_store.mark_oauth_denied ~at:t0 ~keeper:"alpha" ~reason:"403"
    |> Keeper_context_store.mark_github_denied ~at:t0 ~keeper:"alpha" ~reason:"403"
  in
  let m_id_denied = { m_id with keeper_context = kc_denied } in
  let id_cmds_no_force = View_fetches.fetches_for_current_view ~force:false m_id_denied in
  let id_cmds_force = View_fetches.fetches_for_current_view ~force:true m_id_denied in
  Alcotest.(check bool) "oauth/github auth_denied blocks force=false fetch" false
    (has_cmd
       (function
         | Cmd.Http_get
             {
               req =
                 ( Cmd.Get_oauth_attached_tools { keeper = "alpha" }
                 | Cmd.Get_github_identity { keeper = "alpha" } );
               _;
             } ->
             true
         | _ -> false)
       id_cmds_no_force);
  Alcotest.(check bool) "oauth_auth_denied bypassed when force=true" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_oauth_attached_tools { keeper = "alpha" }; _ }
           ->
             true
         | _ -> false)
       id_cmds_force);
  Alcotest.(check bool) "github_auth_denied bypassed when force=true" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_github_identity { keeper = "alpha" }; _ } ->
             true
         | _ -> false)
       id_cmds_force);
  let kc_alpha_stale =
    Keeper_context_store.mark_stale_all kc_denied
    |> Keeper_context_store.get_keeper ~keeper:"alpha"
  in
  Alcotest.(check bool) "Keeper_context_store.mark_stale_all clears oauth/github auth_denied"
    true
    ((not kc_alpha_stale.oauth_auth_denied)
     && not kc_alpha_stale.github_auth_denied);

  let pkg_prev : Wire_lane_addon_packages.addon_package_preview =
    {
      impact = { complete = true; items = [] };
      manifest_path = "addons/browser/lane.toml";
      id = "browser";
      revision = "1.0.0";
      title = "Browser";
      ui_category = Some "browser";
      execution = Host_process;
      execution_revision = String.make 64 'a';
      command = [];
      directory = None;
    }
  in
  let rt_preview =
    base.runtime
    |> Runtime_addons_store.apply_addon_package_preview ~observed_at:t0
         ~manifest_path:"addons/browser/lane.toml" pkg_prev
  in
  let rt_stale = Runtime_store.mark_stale_all ~now:t0 rt_preview in
  Alcotest.(check bool) "Runtime_store.mark_stale_all marks addon preview stale" true
    (is_stale_value rt_stale.addon_package_preview);

  Alcotest.(check bool) "verification_evidence_auth_denied blocks force=false" false
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_verification_evidence _; _ } -> true
         | _ -> false)
       (View_fetches.fetches_for_current_view ~force:false m_vdive));
  Alcotest.(check bool) "verification_evidence_auth_denied bypassed when force=true" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_verification_evidence _; _ } -> true
         | _ -> false)
       (View_fetches.fetches_for_current_view ~force:true m_vdive));
  Alcotest.(check bool) "Work_store.mark_stale_all clears verification_evidence_auth_denied"
    false
    (Work_store.mark_stale_all m_vdive.work).verification_evidence_auth_denied;

  (* 7b. Observed.Failed { retryable = false } NEVER triggers repeat refetch when force=false *)
  let non_retry_fail = Observed.failed ~reason:"404" ~retryable:false ~at:t0 in
  let m_vdive_nr =
    {
      m_vdive with
      work =
        {
          m_vdive.work with
          verification_evidence = non_retry_fail;
          verification_evidence_auth_denied = false;
        };
    }
  in
  Alcotest.(check bool) "Verification_inspector non-retryable fail skips force=false refetch"
    false
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_verification_evidence _; _ } -> true
         | _ -> false)
       (View_fetches.fetches_for_current_view ~force:false m_vdive_nr));
  let m_rtrace_nr =
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
      keeper_context =
        Keeper_context_store.set_trace_section ~keeper:"alpha"
          Keeper_context_store.Trace_runtime base.keeper_context;
      nav = { base.nav with workspace = Nav.Keepers; zoomed = true };
      infra = { base.infra with runtime_trace = non_retry_fail };
    }
  in
  Alcotest.(check bool) "Keeper_trace Trace_runtime non-retryable fail skips force=false refetch"
    false
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_keeper_runtime_trace _; _ } -> true
         | _ -> false)
       (View_fetches.fetches_for_current_view ~force:false m_rtrace_nr));
  let m_add_nr =
    {
      m_add_cat with
      runtime =
        {
          (Runtime_addons_store.apply_addon_package_catalog ~observed_at:t0
             {
               root = "addons";
               entries =
                 [
                   Wire_lane_addon_packages.Catalog_package
                     {
                       manifest_path = "addons/browser/lane.toml";
                       carried = None;
                       id = "browser";
                       title = "Browser";
                       revision = "1.0.0";
                       description = None;
                       ui_category = None;
                     };
                 ];
             }
             m_add_cat.runtime)
          with
          addon_package_preview = non_retry_fail;
        };
    }
  in
  Alcotest.(check bool) "Runtime_addons_browser preview non-retryable fail skips force=false refetch"
    false
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_addon_package_preview _; _ } -> true
         | _ -> false)
       (View_fetches.fetches_for_current_view ~force:false m_add_nr));
  let m_git_nr =
    {
      m_code with
      infra =
        {
          m_code.infra with
          code =
            {
              m_code.infra.code with
              right_mode = Infra_store.Code_git_status;
              git_status = non_retry_fail;
            };
        };
    }
  in
  Alcotest.(check bool) "Infra_code git_status non-retryable fail skips force=false refetch"
    false
    (has_cmd
       (function Cmd.Http_get { req = Cmd.Get_git_status _; _ } -> true | _ -> false)
       (View_fetches.fetches_for_current_view ~force:false m_git_nr));
  Alcotest.(check bool) "Infra_code git_status non-retryable fail refetches on force=true"
    true
    (has_cmd
       (function Cmd.Http_get { req = Cmd.Get_git_status _; _ } -> true | _ -> false)
       (View_fetches.fetches_for_current_view ~force:true m_git_nr));

  (* 7c. activity_seen_seqs bounded to max_activity + reset on mark_stale_all/forget_log_cursor + code stale *)
  let many_acts =
    List.init (Infra_store.max_activity + 60) (fun i : Wire_infra.activity_event_item ->
        {
          seq = i + 1;
          ts_ms = 1795254000000 + (i * 1000);
          ts_iso = "";
          kind = Activity_event_kind.Other (Printf.sprintf "turn.ev_%d" (i + 1));
          actor_id = Some "alpha";
          actor_kind = Some "keeper";
          subject_id = None;
          tags = [];
          payload = `Null;
        })
  in
  let inf_many =
    Infra_store.empty
    |> Infra_store.apply_activity_events_backfill many_acts
  in
  Alcotest.(check int) "activity_events capped at max_activity"
    Infra_store.max_activity (List.length inf_many.activity_events);
  Alcotest.(check bool) "activity_seen_seqs bounded to <= max_activity" true
    (Infra_store.String_set.cardinal inf_many.activity_seen_seqs
     <= Infra_store.max_activity);
  let inf_code_full =
    inf_code
    |> Infra_store.begin_workspace_search ~query:"demo"
    |> Infra_store.apply_workspace_search ~observed_at:t0 ~scope:Wire_infra.Ws_project
         { root = "."; query = "demo"; truncated = false; matches = [] }
    |> Infra_store.apply_git_blame ~observed_at:t0 ~scope:Wire_infra.Ws_project
         ~path:"lib/demo.ml" []
    |> Infra_store.apply_git_log ~observed_at:t0 ~scope:Wire_infra.Ws_project
         ~path:"lib/demo.ml" []
    |> Infra_store.apply_git_diff ~observed_at:t0 ~scope:Wire_infra.Ws_project
         ~path:"lib/demo.ml" { has_changes = false; rows = []; no_hunk_change = None }
    |> Infra_store.apply_activity_events_backfill act_items
  in
  let inf_stale = Infra_store.mark_stale_all inf_code_full in
  Alcotest.(check bool) "Infra_store.mark_stale_all clears activity_seen_seqs & marks code slots stale"
    true
    (Infra_store.String_set.is_empty inf_stale.activity_seen_seqs
     && is_stale_value inf_stale.code.open_file
     && is_stale_value inf_stale.code.search_result
     && is_stale_value inf_stale.code.git_blame
     && is_stale_value inf_stale.code.git_log
     && is_stale_value inf_stale.code.git_diff);
  let inf_restarted =
    { inf_act with last_log_seq = Some 99 }
    |> Infra_store.forget_log_cursor
  in
  Alcotest.(check bool) "forget_log_cursor clears last_log_seq & activity_seen_seqs"
    true
    (Option.is_none inf_restarted.last_log_seq
     && Infra_store.String_set.is_empty inf_restarted.activity_seen_seqs);
  let inf_after_restart =
    Infra_store.apply_activity_events_backfill
      [
        {
          seq = 10;
          ts_ms = 1795254999000;
          ts_iso = "";
             kind = Activity_event_kind.Other "turn.after_restart";
          actor_id = Some "alpha";
          actor_kind = Some "keeper";
          subject_id = None;
          tags = [];
          payload = `Null;
        };
      ]
      inf_restarted
  in
  Alcotest.(check string) "server restart seq=10 accepted after forget_log_cursor"
    "turn.after_restart" (List.hd inf_after_restart.activity_events).summary;

  (* 7d. Knowledge_store stale-keeper fail guard & set_memory_diff_keeper reset *)
  let beta_facts : Wire_keeper_memory.keeper_memory_facts =
    {
      keeper = "beta";
      ordinary =
        Wire_keeper_memory.Memory_store_present
          {
            revision = 2;
            snapshot_sha256 = "sha-beta";
            updated_at_unix = 1795250000.0;
            facts = [];
            support_invalidations = [];
          };
      source_bound = Wire_keeper_memory.Memory_store_absent;
      events_unreadable_lines = 0;
      search_history = None;
      events_read_error = None;
    }
  in
  let beta_journal : Wire_keeper_memory_journal.keeper_memory_journal =
    {
      keeper = "beta";
      returned = 0;
      undecodable_lines = 0;
      entries = [];
      activity = Activity_unreported;
    }
  in
  let ks_beta =
    Knowledge_state.empty
    |> Knowledge_memory_store.set_memory_diff_keeper (Some "beta")
    |> Knowledge_memory_store.apply_keeper_memory_facts ~observed_at:t0 ~keeper:"beta"
         beta_facts
    |> Knowledge_memory_store.apply_keeper_memory_journal ~observed_at:t0 ~keeper:"beta"
         beta_journal
    |> Knowledge_memory_store.apply_memory_health_keeper ~observed_at:t0 ~keeper:"beta"
         None
    |> Knowledge_memory_store.mark_keeper_memory_facts_failed ~at:t0
         ~keeper:"alpha" ~reason:"403" ~retryable:false ~auth_denied:true
    |> Knowledge_memory_store.mark_keeper_memory_journal_failed ~at:t0 ~active_keeper:"beta"
         ~keeper:"alpha" ~reason:"403" ~retryable:false ~auth_denied:true
    |> Knowledge_memory_store.mark_memory_health_keeper_failed ~at:t0 ~active_keeper:"beta"
         ~keeper:"alpha" ~reason:"500" ~retryable:true
  in
  Alcotest.(check bool) "stale keeper alpha failure does NOT overwrite active beta memory slots"
    true
    (Option.is_some (Knowledge_memory_store.memory_facts_for_keeper ~keeper:"beta" ks_beta)
     && Option.is_some (Knowledge_memory_store.memory_journal_for_keeper ~keeper:"beta" ks_beta)
     && (match ks_beta.memory_health_keeper with
        | Observed.Value { data = "beta", _; _ } -> true
        | _ -> false)
     && Knowledge_state.String_set.mem "alpha" ks_beta.keeper_memory_facts_auth_denied);
  let ks_beta_failed_then_switched =
    ks_beta
    |> Knowledge_memory_store.mark_keeper_memory_facts_failed ~at:t0
         ~keeper:"beta" ~reason:"500" ~retryable:false ~auth_denied:false
    |> Knowledge_memory_store.mark_keeper_memory_journal_failed ~at:t0 ~active_keeper:"beta"
         ~keeper:"beta" ~reason:"500" ~retryable:false ~auth_denied:false
    |> Knowledge_memory_store.mark_memory_health_keeper_failed ~at:t0 ~active_keeper:"beta"
         ~keeper:"beta" ~reason:"500" ~retryable:false
    |> Knowledge_memory_store.set_memory_diff_keeper (Some "gamma")
  in
  Alcotest.(check bool) "set_memory_diff_keeper resets Failed slots and isolates per-keeper facts"
    true
    (is_unreported
       (Knowledge_memory_store.keeper_memory_facts_for ~keeper:"gamma"
          ks_beta_failed_then_switched)
     && (match
           Knowledge_memory_store.keeper_memory_facts_for ~keeper:"beta"
             ks_beta_failed_then_switched
         with
        | Observed.Failed _ -> true
        | _ -> false)
     && is_unreported ks_beta_failed_then_switched.keeper_memory_journal
     && is_unreported ks_beta_failed_then_switched.memory_health_keeper);

  (* 7e. Reply_github_identity leaves open Github_token_form modal intact *)
  let gh_obs =
    match
      Wire_keeper_oauth.decode_github_identity
        (Yojson.Safe.from_string
           {|{ "keeper": "alpha", "hostname": "github.com", "config_dir": "/tmp/gh", "projected_token_env_names": [], "stored": { "authenticated": false }, "effective": { "authenticated": false }, "effective_probe_scope": "host_process_credential_only", "checked_at_unix": 1795254000.0 }|})
    with
    | Ok v -> v
    | Error msg -> Alcotest.fail ("decode_github_identity fixture: " ^ msg)
  in
  let m_pat_after_reply, _ =
    Update.step ~now:t0 m_pat_typed
      (Msg.Http_reply
         {
           epoch = m_pat_typed.epoch;
           reply = Msg.Reply_github_identity { keeper = "alpha"; result = Ok gh_obs };
         })
  in
  Alcotest.(check bool) "Reply_github_identity preserves open Github_token_form modal"
    true
    (Option.equal Nav.equal_overlay m_pat_after_reply.nav.overlay
       (Some (Nav.Inline_action (Nav.Github_token_form "alpha")))
     && Option.is_some m_pat_after_reply.inline_modal);

  (* 7f. Ripgrep jump-to-line offset preserved & clamped on Reply_workspace_file *)
  let m_search_ready =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 1 };
      infra =
        Infra_store.empty
        |> Infra_store.set_tab Nav.Infra_code
        |> Infra_store.begin_workspace_search ~query:"target"
        |> Infra_store.apply_workspace_search ~observed_at:t0
             ~scope:Wire_infra.Ws_project
             {
               root = ".";
               query = "target";
               truncated = false;
               matches = [ { path = "lib/jump.ml"; line = 35; text = "let target = 1" } ];
             };
    }
  in
  let m_jumped, jump_cmds = step m_search_ready (mk_key Keymap.Input.Enter) in
  Alcotest.(check bool) "ripgrep Enter dispatches Get_workspace_file & sets pending_jump_line"
    true
    (Option.equal
       (fun (p1, l1) (p2, l2) -> String.equal p1 p2 && Int.equal l1 l2)
       m_jumped.infra.code.pending_jump_line (Some ("lib/jump.ml", 35))
     && has_cmd
          (function
            | Cmd.Http_get
                { req = Cmd.Get_workspace_file { path = "lib/jump.ml"; _ }; _ } ->
                true
            | _ -> false)
          jump_cmds);
  let sixty_lines =
    String.concat "\n" (List.init 60 (fun i -> Printf.sprintf "line %d" (i + 1)))
  in
  let m_file_loaded, _ =
    Update.step ~now:t0 m_jumped
      (Msg.Http_reply
         {
           epoch = m_jumped.epoch;
           reply =
             Msg.Reply_workspace_file
               {
                 scope = Wire_infra.Ws_project;
                 path = "lib/jump.ml";
                 result =
                   Ok { path = "lib/jump.ml"; content = sixty_lines; revision = "r1" };
               };
         })
  in
  Alcotest.(check int) "Reply_workspace_file preserves jump line offset 34" 34
    m_file_loaded.infra.code.file_scroll_offset;
  Alcotest.(check int) "Reply_workspace_file puts the cursor on the jump line" 34
    m_file_loaded.infra.code.file_cursor_line;
  Alcotest.(check bool) "pending_jump_line cleared after apply" true
    (Option.is_none m_file_loaded.infra.code.pending_jump_line);
  let ten_lines =
    String.concat "\n" (List.init 10 (fun i -> Printf.sprintf "line %d" (i + 1)))
  in
  let m_file_clamped, _ =
    Update.step ~now:t0 m_jumped
      (Msg.Http_reply
         {
           epoch = m_jumped.epoch;
           reply =
             Msg.Reply_workspace_file
               {
                 scope = Wire_infra.Ws_project;
                 path = "lib/jump.ml";
                 result =
                   Ok { path = "lib/jump.ml"; content = ten_lines; revision = "r2" };
               };
         })
  in
  Alcotest.(check int) "Reply_workspace_file clamps jump offset to file line count" 9
    m_file_clamped.infra.code.file_scroll_offset;
  Alcotest.(check int) "Reply_workspace_file clamps the cursor to the last line" 9
    m_file_clamped.infra.code.file_cursor_line;

  let refresh_file (model : Model.t) ~content ~revision =
    Update.step ~now:t0 model
      (Msg.Http_reply
         {
           epoch = model.epoch;
           reply =
             Msg.Reply_workspace_file
               {
                 scope = Wire_infra.Ws_project;
                 path = "lib/jump.ml";
                 result = Ok { path = "lib/jump.ml"; content; revision };
               };
         })
    |> fst
  in
  let shrunk = refresh_file m_file_loaded ~content:ten_lines ~revision:"r2" in
  let grown = refresh_file shrunk ~content:sixty_lines ~revision:"r3" in
  Alcotest.(check int) "same-file refresh keeps the clamped cursor" 9
    grown.infra.code.file_cursor_line;
  Alcotest.(check int) "same-file refresh never restores an offset past the cursor" 9
    grown.infra.code.file_scroll_offset;

  (* 7g. Reply_workspace_search does NOT hijack pane_index on other screens/scopes *)
  let search_res : Wire_infra.workspace_search_result =
    { root = "."; query = "foo"; truncated = false; matches = [] }
  in
  let m_on_work =
    {
      base with
      nav = { base.nav with workspace = Nav.Work; pane_index = 0 };
      infra = base.infra |> Infra_store.begin_workspace_search ~query:"foo";
    }
  in
  let m_work_after_srch, _ =
    Update.step ~now:t0 m_on_work
      (Msg.Http_reply
         {
           epoch = m_on_work.epoch;
           reply =
             Msg.Reply_workspace_search
               { scope = Wire_infra.Ws_project; query = "foo"; generation = 1; result = Ok search_res };
         })
  in
  Alcotest.(check int) "Reply_workspace_search does not hijack pane_index on Work" 0
    m_work_after_srch.nav.pane_index;
  let m_code_p0 =
    {
      base with
      nav = { base.nav with workspace = Nav.Infra; pane_index = 0 };
      infra =
        Infra_store.empty
        |> Infra_store.set_tab Nav.Infra_code
        |> Infra_store.begin_workspace_search ~query:"foo";
    }
  in
  let m_code_stale_scope, _ =
    Update.step ~now:t0 m_code_p0
      (Msg.Http_reply
         {
           epoch = m_code_p0.epoch;
           reply =
             Msg.Reply_workspace_search
               { scope = Wire_infra.Ws_repo "other"; query = "foo"; generation = 1; result = Ok search_res };
         })
  in
  Alcotest.(check int) "Reply_workspace_search stale scope does not hijack pane_index" 0
    m_code_stale_scope.nav.pane_index;
  let m_code_match_scope, _ =
    Update.step ~now:t0 m_code_p0
      (Msg.Http_reply
         {
           epoch = m_code_p0.epoch;
           reply =
             Msg.Reply_workspace_search
               { scope = Wire_infra.Ws_project; query = "foo"; generation = 1; result = Ok search_res };
         })
  in
  Alcotest.(check int) "Reply_workspace_search matching Infra_code focuses pane_index=1" 1
    m_code_match_scope.nav.pane_index

let test_journal_ownership () =
  let base = populated_model ~with_attention:false () in
  let model =
    { base with
      nav = { base.nav with workspace = Nav.Keepers; inspector = None };
      fleet = { base.fleet with selected_keeper = Some "alpha" };
      knowledge =
        { base.knowledge with keeper_memory_subview = Knowledge_state.Kmem_journal } }
  in
  let journal : Wire_keeper_memory_journal.keeper_memory_journal =
    { keeper = "alpha"; returned = 2; undecodable_lines = 1; activity = Activity_unreported;
      entries =
        [ Committed { structural_id = "j-1"; recorded_at = 10.; revision = 1;
                      source_kind = "librarian"; added = 0; removed = 0;
                      retained = None; invalidated = 0 };
          Undecodable { structural_id = "j-2"; error = "damaged" } ] }
  in
  let deliver (m : Model.t) keeper result =
    let reply = Msg.Reply_keeper_memory_journal { keeper; result } in
    fst (Update.step ~now:t0 m (Msg.Http_reply { epoch = m.epoch; reply }))
  in
  let tones k =
    Memory_detail_lines.keeper_memory_subview_lines ~width:110 ~name:"alpha" k
    |> List.map (fun (l : Detail_text.styled_line) -> l.tone)
  in
  let alpha = deliver model "alpha" (Ok journal) in
  let shown = tones alpha.knowledge in
  Alcotest.(check bool) "commit and damage have separate presentations" true
    (List.mem Detail_text.Line_ok shown && List.mem Detail_text.Line_error shown
     && not (List.mem Detail_text.Line_warn shown));
  let partial = deliver alpha "alpha"
      (Ok { journal with activity = Activity_unreadable "missing event reason" }) in
  let partial_tones = tones partial.knowledge in
  Alcotest.(check bool) "only the failed activity warns and the journal stays current" true
    (List.mem Detail_text.Line_warn partial_tones
     && List.mem Detail_text.Line_ok partial_tones
     && List.mem Detail_text.Line_error partial_tones
     && not (Observed.is_stale partial.knowledge.keeper_memory_journal));
  let recovered = deliver partial "alpha" (Ok journal) in
  Alcotest.(check bool) "the next valid page clears the activity warning" false
    (List.mem Detail_text.Line_warn (tones recovered.knowledge));
  let invalidated =
    { alpha.knowledge with keeper_memory_journal = Observed.invalidate alpha.knowledge.keeper_memory_journal }
  in
  Alcotest.(check bool) "the held page is marked stale after invalidation" true
    (List.mem Detail_text.Line_warn (tones invalidated));
  let beta = { journal with keeper = "beta" } in
  let late = deliver alpha "beta" (Ok beta) in
  let late = deliver late "beta" (Error (Msg.Decode_error "bad page")) in
  let selected k = Knowledge_memory_store.memory_journal_for_keeper ~keeper:"alpha" k in
  Alcotest.(check bool) "other Keeper's late responses leave alpha's page alone" true
    (selected late.knowledge = Some journal && late.toast = alpha.toast);
  let wrong = deliver alpha "alpha" (Ok beta) in
  Alcotest.(check bool) "a mismatched response fails the selected read" true
    (Option.is_none (selected wrong.knowledge)
     && List.mem Detail_text.Line_error (tones wrong.knowledge)
     && not (List.mem Detail_text.Line_ok (tones wrong.knowledge)));
  let restored = deliver wrong "alpha" (Ok journal) in
  Alcotest.(check bool) "a new response for the selected Keeper restores the page" true
    (selected restored.knowledge = Some journal)

let suites =
  [ ( "surface_guards"
    , [ Alcotest.test_case
            "Wave 3: Scroll Bounds, Stale Guards, CanAdmin Notices, Masked PAT & Catalog/Names"
            `Quick test_wave3_surfaces_scroll_bounds_guards_and_secrets
      ; Alcotest.test_case "Journal page ownership, damage and stale state" `Quick test_journal_ownership
      ] )
  ]
