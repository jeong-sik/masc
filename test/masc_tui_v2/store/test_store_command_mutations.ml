open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

let test_p0_actions_settings_safety_and_wired_cmds () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let step m ev = Update.step ~now:t0 m (Msg.Key_event ev) in
  let has_cmd pred cmds = List.exists pred cmds in

  (* 1. P1-11: Settings [n] NEVER triggers Save; Target_keeper_create edits name; Delete stages Remove_key *)
  let schema_edit : Wire_config.config_schema =
    {
      target = Wire_config.Target_runtime;
      keeper = None;
      file_exists = true;
      file_sha256 = "sha-rt-1";
      sections =
        [
          {
            id = "gen";
            category = Wire_config.Cat_general_ui;
            title = "General";
            fields =
              [
                {
                  table = "runtime";
                  key = "default_route";
                  full_key = "runtime.default_route";
                  label = "Default Route";
                  env = None;
                  description = None;
                  kind = Wire_config.Field_string;
                  value = Wire_config.Val_string "sonnet";
                  default_value = None;
                  provenance = Wire_config.Prov_global;
                  value_state = Wire_config.Written_unshipped;
                  shipped_value = None;
                  reload_scope = Wire_config.Hot_reload;
                  secret = false;
                  writable = true;
                };
              ];
          };
        ];
    }
  in
  let cfg_dirty =
    Config_store.empty
    |> Config_store.set_tab Nav.Settings_general_ui
    |> Config_store.apply_schema ~observed_at:t0 schema_edit
    |> Config_store.stage_patch ~full_key:"runtime.default_route"
         (Wire_config.Set_scalar
            { table = "runtime"; key = "default_route"; value = "opus" })
  in
  let m_set =
    {
      m0 with
      nav = { m0.nav with overlay = Some (Nav.Settings Nav.Settings_general_ui) };
      config = cfg_dirty;
    }
  in
  let _, cmds_n = step m_set (char_key "n") in
  let is_any_patch = function
    | Cmd.Http_post { req = Cmd.Post_config_patch _; _ } -> true
    | _ -> false
  in
  Alcotest.(check bool) "bare [n] in Settings NEVER saves" false
    (has_cmd is_any_patch cmds_n);
  let _, cmds_ctrl_s = step m_set (char_key ~ctrl:true "s") in
  Alcotest.(check bool) "Ctrl+S in Settings triggers dry_run=false save" true
    (has_cmd
       (function
         | Cmd.Http_post
             { req = Cmd.Post_config_patch { patch = { dry_run = false; _ }; _ }; _ } ->
             true
         | _ -> false)
       cmds_ctrl_s);

  (* Delete in Settings Inspector toggles Wire_config.Remove_key *)
  let m_clean_insp =
    {
      m_set with
      config =
        Config_store.empty
        |> Config_store.set_tab Nav.Settings_general_ui
        |> Config_store.apply_schema ~observed_at:t0 schema_edit
        |> Config_store.set_pane Config_store.Pane_inspector;
    }
  in
  let m_after_del, _ = step m_clean_insp (key Keymap.Input.Delete) in
  Alcotest.(check bool) "Delete stages Remove_key on writable field" true
    (match
       Config_store.String_map.find_opt "runtime.default_route"
         m_after_del.config.dirty_fields
     with
    | Some (Wire_config.Remove_key { table = "runtime"; key = "default_route" }) ->
        true
    | _ -> false);

  (* Target_keeper_create: [n] on Tab 4 enters keeper-name edit, typing + Enter calls set_new_keeper_name *)
  let m_tab4 =
    {
      m0 with
      nav =
        {
          m0.nav with
          overlay = Some (Nav.Settings Nav.Settings_keepers_companies);
        };
      config =
        Config_store.empty
        |> Config_store.set_tab Nav.Settings_keepers_companies;
    }
  in
  let m_nk0, cmds_nk0 = step m_tab4 (char_key "n") in
  Alcotest.(check bool) "[n] on Settings tab 4 never saves" false
    (has_cmd is_any_patch cmds_nk0);
  Alcotest.(check bool) "[n] on Settings tab 4 fetches Target_keeper_create schema"
    true
    (has_cmd
       (function
         | Cmd.Http_get
             { req = Cmd.Get_config_schema Wire_config.Target_keeper_create; _ } ->
             true
         | _ -> false)
       cmds_nk0);
  Alcotest.(check bool) "[n] on Settings tab 4 enters new_keeper_name edit" true
    (Config_store.is_editing_new_keeper_name m_nk0.config);
  let m_nk1 =
    List.fold_left
      (fun acc ch -> fst (step acc (char_key (String.make 1 ch))))
      m_nk0
      [ 'a'; 'l'; 'p'; 'h'; 'a'; '-'; '2' ]
  in
  let m_nk2, _ = step m_nk1 (key Keymap.Input.Enter) in
  Alcotest.(check string) "new_keeper_name committed via set_new_keeper_name"
    "alpha-2" m_nk2.config.new_keeper_name;
  let create_schema =
    { schema_edit with target = Wire_config.Target_keeper_create }
  in
  let cfg_create_ready =
    m_nk2.config
    |> Config_store.apply_schema ~observed_at:t0 create_schema
    |> Config_store.stage_patch ~full_key:"runtime.default_route"
         (Wire_config.Set_scalar
            { table = "runtime"; key = "default_route"; value = "opus" })
  in
  (match Config_store.build_patch_request ~dry_run:false cfg_create_ready with
  | Ok req ->
      Alcotest.(check (option string)) "Target_keeper_create patch carries keeper_name"
        (Some "alpha-2") req.keeper_name
  | Error err -> Alcotest.fail ("Expected Target_keeper_create patch Ok: " ^ err));
  let name_kept_after_typing text =
    let typed =
      String.fold_left
        (fun m ch -> fst (step m (char_key (String.make 1 ch))))
        m_nk0 text
    in
    (fst (step typed (key Keymap.Input.Enter))).config.new_keeper_name
  in
  Alcotest.(check string) "a name the server refuses is not kept" ""
    (name_kept_after_typing "Scout");
  Alcotest.(check string) "a name the server takes is kept" "release.bot"
    (name_kept_after_typing "release.bot");

  (* 2. P0-3 & P0-4: Work Goal/Task/Verification modals & wired Cmds *)
  let ver1 : Wire_verification.verification_request =
    {
      request_id = "ver-100";
      task_id = "task-100";
      task_title = "Verify patch";
      submitted_by = "alpha";
      created_at_unix = None;
      completion_contract = [];
      required_artifacts = Ok [];
      submitted_evidence = Wire_verification.Submitted [];
      evidence_projection_error = None;
      review_observation = None;
    }
  in
  let task1 : Wire_tasks.task =
    {
      id = "task-100";
      title = "Task 100";
      description = Some "See https://example.com/pr/100";
      priority = 1;
      status =
        Wire_tasks.AwaitingVerification
          {
            assignee = "alpha";
            started_at = "2026-01-01T00:00:00Z";
            submitted_at = "2026-01-01T01:00:00Z";
            verification_id = "ver-100";
          };
      goal_link = Wire_tasks.Linked "goal-100";
      contract = None;
      created_at = None;
      updated_at = None;
      unanswered_rejection = None;
    }
  in
  let goal_confirm : Wire_goals.goal =
    {
      id = "goal-100";
      node_id = "node-goal-100";
      title = "Ship v2.5";
      phase = Wire_goals.Awaiting_confirmation;
      priority = 1;
      due_date = None;
      measure = "All checks pass";
      procedure = "Verify";
      criterion_revision = Some "rev-7";
      measurement = Masc_tui_protocol.Wire_goals.Measurement_not_recorded;
      criterion_verdict = Wire_goals.Criterion_valid;
      last_review_note = None;
      last_review_at = None;
      proof = Wire_goals.Proof_idle;
      created_at = None;
      updated_at = None;
    }
  in
  let goal_exec =
    { goal_confirm with id = "goal-101"; node_id = "node-goal-101"; phase = Wire_goals.Executing }
  in
  let ws_id : Wire_common.workspace_identity =
    {
      instance_id = Some "inst-9";
      base_path = "/repo";
      masc_root = "/repo/.masc";
      workspace_sha256 = Some "ws-sha";
    }
  in
  let m_work =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Work };
      server_identity =
        {
          m0.server_identity with
          workspace = Some ws_id;
          observer_instance_id = Some "inst-9";
        };
      work =
        Work_store.empty
        |> Work_store.toggle_verification_view
        |> Work_store.apply_planning ~observed_at:t0
             (Tui_planning_fixture.snapshot ~goals:[ goal_confirm; goal_exec ] ~tasks:[ task1 ])
        |> Work_store.apply_verifications ~coverage:awaiting_coverage ~observed_at:t0 [ ver1 ];
    }
  in
  (* [n] on Work_pipeline opens direct Goal_upsert_form (measure + procedure); on Work_schedules opens Schedule *)
  let m_goal_modal, _ = step m_work (char_key "n") in
  Alcotest.(check bool) "[n] on Work_pipeline opens direct Goal_upsert_form modal" true
    (Option.equal Nav.equal_overlay m_goal_modal.nav.overlay
       (Some (Nav.Inline_action (Nav.Goal_upsert_form None)))
    &&
    match m_goal_modal.inline_modal with
    | Some md ->
        List.exists
          (fun (f : Model.modal_form_field) ->
            String.equal f.key "goal_procedure" && f.required)
          md.fields
    | None -> false);
  (* Work_pipeline pane_index=1 reaches Verification hotkeys & dive even when Goals exist *)
  let m_work_vp = { m_work with nav = { m_work.nav with pane_index = 1 } } in
  let _, cmds_wp_vapp = step m_work_vp (char_key "a") in
  Alcotest.(check bool) "Work_pipeline pane 1 [a] approves verification" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_verification_verdict
                   {
                     expected_workspace = { base_path = "/repo"; masc_root = "/repo/.masc" };
                     verification_id = "ver-100";
                     verdict = Wire_verification.Verdict_approve;
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       cmds_wp_vapp);
  let m_wp_vdive, _ = step m_work_vp (key Keymap.Input.Enter) in
  Alcotest.(check bool) "Work_pipeline pane 1 Enter opens Verification_inspector"
    true
    (match Model.active_inspector m_wp_vdive with
    | Some (Nav.Verification_inspector "ver-100") -> true
    | _ -> false);
  let m_sched_tab =
    {
      m_work with
      auth_session = Rbac.admin_session;
      work = Work_store.set_tab Nav.Work_schedules m_work.work;
    }
  in
  let m_sched_modal, _ = step m_sched_tab (char_key "n") in
  Alcotest.(check bool) "[n] on Work_schedules opens Schedule_form" true
    (Option.equal Nav.equal_overlay m_sched_modal.nav.overlay
       (Some (Nav.Inline_action Nav.Schedule_form)));

  (* Verification_inspector: [a] approve, [x] -> Verification_reject modal -> submit, [Space] JSON *)
  let operator : Wire_common.auth_whoami =
    { principal = { kind = Rbac.Human; id = "reviewer-1" }; role = Rbac.Admin;
      binding = { kind = Rbac.Session; id = "review-session" } }
  in
  let reconnect (m : Model.t) health who =
    let probing, reads =
      Update.step ~now:t1 m (Msg.Server_health_result { epoch = m.epoch; result = Ok health })
    in
    Alcotest.(check bool) "the reason is hidden until identity confirmation" true
      (Option.is_none probing.inline_modal);
    let connected, effects =
      Update.step ~now:t2 probing
        (Msg.Http_reply { epoch = probing.epoch; reply = Msg.Reply_auth_whoami (Ok who) })
    in
    Alcotest.(check bool) "reconnecting never sends a decision" false
      (has_cmd (function Cmd.Http_post _ -> true | _ -> false) (reads @ effects));
    connected
  in
  let original = { (sample_health ()) with scope = Wire_common.Full_health ws_id } in
  let connected = reconnect (Model.initial ()) original operator in
  let m_vdive =
    {
      connected with
      work = m_work.work;
      nav = { m_work.nav with inspector = Some (Nav.Verification_inspector "ver-100") };
    }
  in
  let unnamed = { m_vdive with server_identity = { m_vdive.server_identity with workspace = None } } in
  let _, approval = step unnamed (char_key "a") in
  let rejected, _ = step unnamed (char_key "x") in
  Alcotest.(check bool) "neither key can decide an unnamed workspace" true
    (not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) approval)
     && Option.is_none rejected.inline_modal);
  let _, cmds_vapp = step m_vdive (char_key "a") in
  Alcotest.(check bool) "Verification_inspector [a] emits Verdict_approve" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_verification_verdict
                   {
                     expected_workspace = { base_path = "/repo"; masc_root = "/repo/.masc" };
                     verification_id = "ver-100";
                     verdict = Wire_verification.Verdict_approve;
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       cmds_vapp);
  let m_vrej, _ = step m_vdive (char_key "x") in
  Alcotest.(check bool) "Verification_inspector [x] opens Verification_reject modal" true
    (Option.equal Nav.equal_overlay m_vrej.nav.overlay
       (Some (Nav.Inline_action (Nav.Verification_reject
          { task_id = "task-100"; verification_id = "ver-100";
            workspace_base_path = "/repo"; workspace_masc_root = "/repo/.masc" }))));
  let m_vrej_typed, _ = step m_vrej (char_key "b") in
  let check_kept (m : Model.t) =
    match m.inline_modal with
    | None -> Alcotest.fail "the unsent reason was lost"
    | Some modal ->
        Alcotest.(check string) "the original reason is still visible" "b"
          (Modal_form.modal_field_value ~key:"reason" modal);
        Alcotest.(check bool) "the original form is open and explains the refusal" true
          (Option.equal Nav.equal_overlay m.nav.overlay m_vrej.nav.overlay
           && Option.is_some modal.error && not modal.submitting)
  in
  let refuse_move (m : Model.t) =
    let after, cmds = step m (key Keymap.Input.Enter) in
    Alcotest.(check bool) "changed target never submits" false
      (has_cmd (function Cmd.Http_post _ -> true | _ -> false) cmds);
    check_kept after
  in
  let while_probing, _ =
    Update.step ~now:t1 m_vrej_typed
      (Msg.Server_health_result { epoch = m_vrej_typed.epoch; result = Ok original })
  in
  let now = Clock.Mono.after_s t1 10. in
  let through_help opening overlay closing who =
    let keypress m ev = Update.step ~now m (Msg.Key_event ev) in
    let protected, writes =
      List.fold_left (fun (m, acc) msg ->
        let m, effects = Update.step ~now m msg in
        m, effects @ acc)
        (while_probing, [])
        [ Msg.Key_event (char_key "1"); Msg.Key_event (char_key "a");
          Msg.Paste_text "private comment"; Msg.Key_event (key Keymap.Input.Enter) ]
    in
    Alcotest.(check bool) "a slow probe does not send input to the workspace" true
      (Option.is_none protected.inline_modal && Option.is_none protected.nav.overlay
       && Nav.equal_workspace protected.nav.workspace Nav.Work
       && Option.equal Nav.equal_inspector protected.nav.inspector while_probing.nav.inspector
       && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) writes));
    let looking, _ = keypress protected opening in
    let in_front m = Option.equal Nav.equal_overlay (Some overlay) m.Model.nav.overlay in
    Alcotest.(check bool) "can open the requested overlay during the probe" true (in_front looking);
    let identified, _ =
      Update.step ~now looking
        (Msg.Http_reply { epoch = looking.epoch; reply = Msg.Reply_auth_whoami (Ok who) })
    in
    Alcotest.(check bool) "the probe cannot close someone else's overlay" true
      (in_front identified && Option.is_none identified.inline_modal);
    let shown, commands = keypress identified closing in
    Alcotest.(check bool) "closing an overlay never submits the suspended form" false
      (has_cmd (function Cmd.Http_post _ -> true | _ -> false) commands);
    shown
  in
  let from_help = through_help (char_key "?") Nav.Help (char_key "?") operator in
  check_kept from_help;
  refuse_move from_help;
  let from_palette =
    through_help (char_key ~ctrl:true "k") Nav.Palette (key Keymap.Input.Escape) operator
  in
  check_kept from_palette;
  let unrelated =
    through_help (char_key "?") Nav.Help (char_key "?")
      { operator with principal = { operator.principal with id = "reviewer-2" } }
  in
  Alcotest.(check bool) "closing help cannot reveal the previous owner's input" true
    (Option.is_none unrelated.inline_modal && Option.is_none unrelated.held_verification_reason);
  let moved = reconnect m_vrej_typed (sample_health ()) operator in
  Alcotest.(check bool) "the old list was cleared on a fresh epoch" true
    (not (Epoch.equal m_vrej_typed.epoch moved.epoch)
     && Work_store.verifications_list moved.work = []);
  check_kept moved;
  refuse_move moved;
  (* An identically named submission in the new workspace cannot claim the draft. *)
  refuse_move { moved with work = m_work.work };
  let mismatch = Msg.Workspace_mismatch {
    expected_instance = Some "inst-9"; observed_instance = Some "inst-2";
    observed_workspace_sha256 = Some "ws-sha-2"; message = "workspace changed" }
  in
  let hidden, recovery =
    Update.step ~now:t1 m_vrej_typed
      (Msg.Server_health_result { epoch = m_vrej_typed.epoch;
        result = Error (Msg.startup_probe_error mismatch) })
  in
  Alcotest.(check bool) "automatic reconnect hides the form before asking about the server" true
    (Option.is_none hidden.inline_modal && Option.is_none hidden.nav.overlay
     && has_get_health recovery
     && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) recovery));
  let timed_out, effects =
    let failure = Msg.startup_probe_error (Msg.Transport Health.Timeout) in
    Update.step ~now hidden
      (Msg.Server_health_result { epoch = hidden.epoch; result = Error failure })
  in
  Alcotest.(check bool) "a failed handshake stops for an explicit retry without sending" true
    (timed_out.server_identity.mismatch_state = Model.Mismatch_halted
     && Option.is_none timed_out.inline_modal && Option.is_some timed_out.held_verification_reason
     && Option.exists (fun (toast : Model.toast) -> toast.level = Model.Toast_warning) timed_out.toast
     && not (has_get_health effects)
     && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) effects));
  let retry, commands =
    Update.step ~now timed_out (Msg.Key_event (char_key "r"))
  in
  Alcotest.(check bool) "refresh retries only the handshake, under a new epoch" true
    (retry.server_identity.mismatch_state = Model.Mismatch_recovering
     && not (Epoch.equal timed_out.epoch retry.epoch)
     && has_get_health commands
     && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) commands));
  let waiting, redundant = Update.step ~now retry (Msg.Key_event (char_key "r")) in
  Alcotest.(check bool) "a repeated press does not start a second handshake" false
    (has_get_health redundant);
  let obsolete, _ =
    Update.step ~now waiting (Msg.Server_health_result { epoch = timed_out.epoch; result = Ok original })
  in
  Alcotest.(check bool) "late health cannot restore a reason without identity" true
    (Option.is_none obsolete.inline_modal && Option.is_some obsolete.held_verification_reason);
  let recovered = reconnect obsolete original operator in
  check_kept recovered;
  refuse_move recovered;
  let restored = reconnect hidden (sample_health ()) operator in
  check_kept restored;
  refuse_move restored;
  let third = { original with scope = Wire_common.Full_health
    { ws_id with base_path = "/third"; masc_root = "/third/.masc" } } in
  let another = reconnect restored third operator in
  check_kept another;
  refuse_move another;
  let returned = reconnect another original operator in
  check_kept returned;
  refuse_move returned;
  let fresh, _ =
    let reply = Msg.Reply_verifications { view = `Pending;
      generation = returned.work.verification_generation;
      result = Ok { requests = [ver1]; coverage = awaiting_coverage } } in
    Update.step ~now:t2 returned (Msg.Http_reply { epoch = returned.epoch; reply })
  in
  let _, sent = step fresh (key Keymap.Input.Enter) in
  Alcotest.(check bool) "only the refreshed original submission can receive that reason" true
    (has_cmd (function
      | Cmd.Http_post { req = Cmd.Post_verification_verdict
          { verification_id = "ver-100"; task_id = "task-100";
            expected_workspace = { base_path = "/repo"; masc_root = "/repo/.masc" };
            verdict = Wire_verification.Verdict_reject { reason = "b" }; _ }; _ } -> true
      | _ -> false) sent);
  List.iter (fun who ->
    let next = reconnect hidden (sample_health ()) who in
    Alcotest.(check bool) "another identity, role or session cannot see the reason" true
      (Option.is_none next.inline_modal && Option.is_none next.held_verification_reason
       && not (Option.equal Nav.equal_overlay next.nav.overlay m_vrej.nav.overlay)))
    [ { operator with principal = { operator.principal with id = "reviewer-2" } };
      { operator with role = Rbac.Worker };
      { operator with binding = { operator.binding with id = "session-2" } } ];
  List.iter (fun workspace ->
    refuse_move { m_vrej_typed with server_identity =
      { m_vrej_typed.server_identity with workspace } })
    [None; Some {ws_id with base_path = "/other"}; Some {ws_id with masc_root = "/new/.masc"}];
  refuse_move { m_vrej_typed with work =
    Work_store.apply_verifications ~coverage:awaiting_coverage ~observed_at:t0
      [{ ver1 with task_id = "task-b" }] m_vrej_typed.work };
  List.iter (fun error ->
    let reply = Msg.Reply_work_mutation {
      label = Say.literal "rejected"; attention_id = None; keeper = None;
      decision_kind = Some Work_store.Decision_verification_rejected;
      target_id = Some "ver-100"; result = Error error;
    } in
    let failed, reads =
      Update.step ~now:t1 m_vdive (Msg.Http_reply { epoch = m_vdive.epoch; reply })
    in
    Alcotest.(check bool) "an unconfirmed verdict warns and rereads without repeating the write" true
      (Option.exists (fun (toast : Model.toast) -> toast.level = Model.Toast_warning) failed.toast
       && Result.is_error (Work_store.verification_read_allows_verdict failed.work)
       && has_cmd (function Cmd.Http_get {req = Cmd.Get_verifications _; _} -> true | _ -> false) reads
       && has_cmd (function Cmd.Http_get {req = Cmd.Get_planning; _} -> true | _ -> false) reads
       && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) reads)))
    [ Msg.Decode_error "Unexpected HTTP status"; Msg.Transport Health.Timeout ];
  let m_vrej_done, cmds_vrej = step m_vrej_typed (key Keymap.Input.Enter) in
  Alcotest.(check bool) "Verification_reject submit emits Verdict_reject" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_verification_verdict
                   {
                     expected_workspace = { base_path = "/repo"; masc_root = "/repo/.masc" };
                     verification_id = "ver-100";
                     verdict = Wire_verification.Verdict_reject _;
                     _;
                   };
               _;
             } ->
             true
         | _ -> false)
       cmds_vrej);
  Alcotest.(check bool) "Verification_reject closes modal cleanly on submit (no hang)"
    true
    (Option.is_none m_vrej_done.inline_modal
     && Option.is_none m_vrej_done.nav.overlay);
  let valid_hash64 =
    "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  in
  let m_hov_no_hh, _ = step m_vdive (char_key "h") in
  Alcotest.(check bool)
    "Verification_inspector [h] warns instead of opening empty modal when no harness verdict"
    true
    (Option.is_none m_hov_no_hh.nav.overlay && Option.is_some m_hov_no_hh.toast);
  let hh_snap_for_task : Wire_verification.harness_health =
    {
      generated_at = 1795254000.0;
      scope_note = "last 7d";
      last_signal_at = Some 1795253900.0;
      calibration =
        {
          total_verdicts = 1;
          approve_count = 1;
          reject_count = 0;
          labeled_count = 1;
          false_positive_count = 0;
          false_negative_count = 0;
          agreement_rate = Some 1.0;
          distinct_runtime_count = 1;
          verdicts_with_generator_runtime = 1;
          distinct_runtime_rate = Some 1.0;
          unreadable_record_count = 0;
        };
      recent_verdicts =
        [
          {
            timestamp = 1700000000.0;
            task_id = "task-100";
            task_title = "Task 100";
            agent_name = "alpha";
            decision = Wire_verification.Harness_approve;
            reason = "";
            evaluator_runtime = "glm";
            notes_hash = valid_hash64;
            review_request_id = Some "ver-100";
          };
        ];
      unreadable_verdicts_count = 0;
    }
  in
  let reviewed =
    match hh_snap_for_task.recent_verdicts with
    | [ row ] -> row
    | _ -> Alcotest.fail "expected a single review fixture"
  in
  let same_task =
    { reviewed with review_request_id = Some "ver-previous"; notes_hash = String.make 64 'f' }
  in
  let other_task = { reviewed with task_id = "task-101"; notes_hash = String.make 64 'e' } in
  let with_verdicts (model : Model.t) recent_verdicts =
    let calibration = { hh_snap_for_task.calibration with total_verdicts = List.length recent_verdicts } in
    let health = { hh_snap_for_task with recent_verdicts; calibration } in
    { model with work = Work_store.apply_harness_health ~observed_at:t0 health model.work }
  in
  let no_correction verdicts =
    let model, commands = step (with_verdicts m_vdive verdicts) (char_key "h") in
    Option.is_none model.nav.overlay && Option.is_some model.toast
    && not (has_cmd (function Cmd.Http_post _ -> true | _ -> false) commands)
  in
  Alcotest.(check bool) "a different submission to this task cannot stand for the selected request"
    true (no_correction [ same_task; other_task; { reviewed with review_request_id = None } ]);
  Alcotest.(check bool) "two different submissions under one request require a direct choice"
    true (no_correction [ reviewed; { reviewed with notes_hash = same_task.notes_hash } ]);
  let m_vdive_hh = with_verdicts m_vdive [ same_task; other_task; reviewed ] in
  let m_hov, _ = step m_vdive_hh (char_key "h") in
  Alcotest.(check bool)
    "Verification_inspector [h] auto-seeds linked 64-hex notes_hash and focuses reason"
    true
    (Option.equal Nav.equal_overlay m_hov.nav.overlay
       (Some (Nav.Inline_action (Nav.Harness_overrule valid_hash64)))
     &&
     match m_hov.inline_modal with
     | Some md -> md.active_field = 1
     | None -> false);
  let m_hov_typed, _ = step m_hov (char_key "r") in
  let m_hov_typed = with_verdicts m_hov_typed [ other_task; reviewed; same_task ] in
  let _, cmds_hov = step m_hov_typed (key Keymap.Input.Enter) in
  let bodies =
    List.filter_map (function
      | Cmd.Http_post { req = (Cmd.Post_harness_overrule _ as post); _ } ->
          Some (Cmd.post_request_body post)
      | _ -> None) cmds_hov
  in
  (match bodies with
   | [ body ] ->
       let member key = Yojson.Safe.Util.member key body |> Yojson.Safe.Util.to_string in
       Alcotest.(check string) "refresh preserves the selected request on submit" valid_hash64
         (member "notes_hash");
       Alcotest.(check string) "correction decision" "approve" (member "verdict");
       Alcotest.(check string) "correction reason" "r" (member "reason");
       Alcotest.(check bool) "the terminal does not share a note without a preview" false
         (List.mem_assoc "shared_note" (Yojson.Safe.Util.to_assoc body))
   | _ -> Alcotest.fail "the correction should send one request");
  let m_vjson, _ = step m_vdive (char_key " ") in
  Alcotest.(check bool) "Work_dive [Space] toggles show_raw_json" true
    m_vjson.infra.show_raw_json;

  (* Zoomed Work > Tasks [x] -> Task_cancel modal -> submit *)
  let m_tdive, _ = Nav_jump.jump_to_task ~zoomed:true m_work "task-100" in
  let m_tc, _ = step m_tdive (char_key "x") in
  Alcotest.(check bool) "Zoomed Work > Tasks [x] opens Task_cancel modal" true
    (Option.equal Nav.equal_overlay m_tc.nav.overlay
       (Some (Nav.Inline_action (Nav.Task_cancel "task-100"))));
  let _, cmds_tc = step m_tc (key Keymap.Input.Enter) in
  Alcotest.(check bool) "Task_cancel submit emits Post_task_cancel" true
    (has_cmd
       (function
         | Cmd.Http_post
             { req = Cmd.Post_task_cancel { task_id = "task-100"; _ }; _ } ->
             true
         | _ -> false)
       cmds_tc);
  (* What goes on the wire: the cancel and Goal routes refuse a body that does
     not name the workspace [/health] reported. *)
  let posted_requests cmds =
    List.filter_map
      (function
        | Cmd.Http_post { req; _ } -> Some req
        | Cmd.Http_get _ | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _ | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _ | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _ | Cmd.Render_memory_diagram _
        | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _
        | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _ | Cmd.Start_local_server
        | Cmd.Restart_tui | Cmd.Quit _ ->
            None)
      cmds
  in
  let posted_bodies cmds =
    List.map Cmd.post_request_body (posted_requests cmds)
  in
  let posted_field key cmds =
    List.map
      (fun body -> Yojson.Safe.to_string (Yojson.Safe.Util.member key body))
      (posted_bodies cmds)
  in
  let health_workspace_json =
    Yojson.Safe.to_string
      (`Assoc
         [
           ("base_path", `String ws_id.base_path);
           ("masc_root", `String ws_id.masc_root);
         ])
  in
  Alcotest.(check (list string))
    "Task_cancel body names the workspace /health reported"
    [ health_workspace_json ]
    (posted_field "expected_workspace" cmds_tc);
  let without_workspace (m : Model.t) =
    { m with server_identity = { m.server_identity with workspace = None } }
  in
  let m_tc_unknown, cmds_tc_unknown =
    step (without_workspace m_tc) (key Keymap.Input.Enter)
  in
  Alcotest.(check int) "Task_cancel posts nothing before /health names the workspace"
    0
    (List.length (posted_bodies cmds_tc_unknown));
  Alcotest.(check bool) "Task_cancel keeps its modal open with an error" true
    (match m_tc_unknown.inline_modal with
    | Some md -> Option.is_some md.error
    | None -> false);

  let fill_modal values (m : Model.t) =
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
  let submit_schedule ?repeat first_run =
    let edit event model =
      let next, commands = step model event in
      match posted_requests commands with
      | [] -> next
      | _ -> Alcotest.fail "editing a schedule posted before Enter"
    in
    let tab = edit (key Keymap.Input.Tab) in
    let type_text text model =
      String.fold_left
        (fun m ch -> edit (char_key (String.make 1 ch)) m)
        model text
    in
    let recurrence = m_sched_modal |> type_text "alpha" |> tab in
    let chosen =
      match repeat with
      | None -> recurrence
      | Some value ->
          recurrence |> edit (char_key ~ctrl:true "u") |> type_text value
    in
    let ready =
      chosen |> tab |> type_text first_run |> tab |> type_text "Check the queue"
    in
    step ready (key Keymap.Input.Enter)
  in
  let submitted ?repeat ?expected_date first_run expected_delay expected_repeat =
    let waiting, commands = submit_schedule ?repeat first_run in
    match posted_requests commands with
    | [ (Cmd.Post_schedule_create { request; modal_submission_id } as post) ] ->
        let unresolved, reads = Update.step ~now:t0 waiting
            (Msg.Http_reply { epoch = waiting.epoch; reply = Msg.Reply_schedule_create {
                schedule_id = request.schedule_id; modal_submission_id;
                result = Error (Msg.Decode_error "lost receipt") } }) in
        Alcotest.(check bool) "a missing receipt refreshes the ledger without posting again" true
          (has_cmd (function Cmd.Http_get { req = Cmd.Get_schedule_page _; _ } -> true | _ -> false) reads
           && posted_requests reads = []);
        let _, retry = step unresolved (key Keymap.Input.Enter) in
        Alcotest.(check bool) "a manual retry reuses the schedule id with a fresh submission number" true
          (match posted_requests retry with
           | [ Cmd.Post_schedule_create { request = retried; modal_submission_id = retry_id } ] ->
               request = retried && retry_id <> modal_submission_id
           | _ -> false);
        Alcotest.(check string) "who wakes" "alpha" request.keeper_name;
        Alcotest.(check string) "wake payload" "Check the queue" request.message;
        let body = Cmd.post_request_body post |> Yojson.Safe.Util.to_assoc in
        Alcotest.(check (option int)) "first delay" expected_delay
          (List.assoc_opt "due_in_sec" body |> Option.map Yojson.Safe.Util.to_int);
        Alcotest.(check (option string)) "local start date" expected_date
          (List.assoc_opt "recurrence_start_date" body |> Option.map Yojson.Safe.Util.to_string);
        Alcotest.(check bool) "the form submits the chosen recurrence" true
          (request.repeat = expected_repeat)
    | _ -> Alcotest.fail "expected one schedule submission"
  in
  submitted "10m" (Some 600) (Wire_schedules.Interval { interval_sec = 3600 });
  submitted ~repeat:"once" "90s" (Some 90) Wire_schedules.One_shot;
  submitted ~repeat:"daily 09:15 Asia/Seoul" "" None
    (Wire_schedules.Daily
       { hour = 9; minute = 15; second = 0; timezone = "Asia/Seoul" });
  submitted ~repeat:"daily 10:00 Europe/London" "" None
    (Wire_schedules.Daily
       { hour = 10; minute = 0; second = 0; timezone = "Europe/London" });
  submitted ~repeat:"DAILY 23:00:05 +05:30" "1d" (Some 86400)
    (Wire_schedules.Daily
       { hour = 23; minute = 0; second = 5; timezone = "+05:30" });
  submitted ~repeat:"cron 0,30  9-17 * * 1-5 KST" "" None
    (Wire_schedules.Cron { expression = "0,30 9-17 * * 1-5"; timezone = "KST" });
  submitted ~repeat:"daily 09:15 Asia/Seoul" ~expected_date:"2028-02-29"
    " 2028-02-29 " None
    (Wire_schedules.Daily
       { hour = 9; minute = 15; second = 0; timezone = "Asia/Seoul" });
  submitted ~repeat:"cron 0 9 * * 1-5 America/New_York" ~expected_date:"2027-01-02"
    "2027-01-02" None
    (Wire_schedules.Cron { expression = "0 9 * * 1-5"; timezone = "America/New_York" });
  List.iter
    (fun (repeat, first_run) ->
      let after, commands = submit_schedule ~repeat first_run in
      let label = repeat ^ " / " ^ first_run in
      Alcotest.(check bool) (label ^ " sends no request") true
        (posted_requests commands = []);
      match after.inline_modal with
      | Some md ->
          Alcotest.(check bool) (label ^ " stays editable with an error") true
            (Option.is_some md.error && not md.submitting);
          Alcotest.(check string) (label ^ " preserves the entry") repeat
            (Modal_form.modal_field_value ~key:"recurrence" md);
          Alcotest.(check string) (label ^ " preserves first run") first_run
            (Modal_form.modal_field_value ~key:"first_run" md)
      | None -> Alcotest.fail (label ^ " closed the form"))
    [
      ("hourly", "10m");
      ("once", "");
      ("once", "2027-01-02");
      ("every 1h", "");
      ("every 1h", "2027-01-02");
      ("daily 09:00", "");
      ("daily 09:0 KST", "");
      ("daily 24:00 KST", "");
      ("daily 10:00 Europe//London", "");
      ("daily 10:00 UTC", "0s");
      ("daily 10:00 UTC", "2027-02-29");
      ("cron 0 9 * * 1-5 KST", "2027-1-2");
      ("cron 0 9 * * UTC", "");
      ("cron 0 9 31 2 * UTC", "");
      ("cron */0 9 * * 1-5 KST", "");
    ];

  (* Connector form -> the bind route's only inputs: the connector as the
     [name] query parameter, and channel_id and keeper_name in the body. *)
  let m_conn_modal, _ = Nav_forms.open_inline_modal m_work Nav.Connector_form in
  let _, cmds_conn =
    step
      (fill_modal
         [ ("connector", "discord"); ("channel", "1234"); ("keeper", "alpha") ]
         m_conn_modal)
      (key Keymap.Input.Enter)
  in
  Alcotest.(check (list string)) "Connector form names the connector in the query"
    [ "/api/v1/gate/connector/bind?name=discord" ]
    (List.map Cmd.post_request_path (posted_requests cmds_conn));
  Alcotest.(check (list string)) "Connector form posts channel_id and keeper_name"
    [ {|{"channel_id":"1234","keeper_name":"alpha"}|} ]
    (List.map Yojson.Safe.to_string (posted_bodies cmds_conn));

  (* A Discord server and a stance go out as target_kind, target_id, trigger
     and unmentioned; a kind or setting the form cannot read posts nothing. *)
  let bind_form fields = fill_modal fields m_conn_modal in
  let _, cmds_server =
    step
      (bind_form
         [
           ("connector", "discord");
           ("channel", "5544");
           ("keeper", "alpha");
           ("kind", "Server");
           ("trigger", "all");
           ("unmentioned", "ignore");
         ])
      (key Keymap.Input.Enter)
  in
  Alcotest.(check (list string)) "Connector form posts a server row with its stance"
    [
      {|{"target_kind":"server","target_id":"5544","keeper_name":"alpha","trigger":"all","unmentioned":"ignore"}|};
    ]
    (List.map Yojson.Safe.to_string (posted_bodies cmds_server));
  let _, cmds_channel_stance =
    step
      (bind_form
         [
           ("connector", "discord");
           ("channel", "1234");
           ("keeper", "alpha");
           ("unmentioned", "wake");
         ])
      (key Keymap.Input.Enter)
  in
  Alcotest.(check (list string))
    "Connector form names a channel's kind once it carries a stance"
    [
      {|{"target_kind":"channel","target_id":"1234","keeper_name":"alpha","unmentioned":"wake"}|};
    ]
    (List.map Yojson.Safe.to_string (posted_bodies cmds_channel_stance));
  List.iter
    (fun (label, fields) ->
      let m_bad, cmds_bad =
        step
          (bind_form
             ([ ("connector", "discord"); ("channel", "5544"); ("keeper", "alpha") ]
             @ fields))
          (key Keymap.Input.Enter)
      in
      Alcotest.(check int) (label ^ " posts nothing") 0
        (List.length (posted_bodies cmds_bad));
      Alcotest.(check bool) (label ^ " keeps the form open with an error") true
        (match m_bad.inline_modal with
        | Some md -> Option.is_some md.error
        | None -> false))
    [
      ("Connector form with kind guild", [ ("kind", "guild") ]);
      ("Connector form with unmentioned shout", [ ("unmentioned", "shout") ]);
    ];

  let m_gdive_exec, _ = Nav_jump.jump_to_goal ~zoomed:true m_work "goal-101" in
  let _, cmds_greq = step m_gdive_exec (char_key "a") in
  Alcotest.(check bool) "Zoomed Goal Executing [a] emits Request_complete" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_goal_transition
                   { request = { goal_id = "goal-101"; action = Wire_goals.Request_complete; _ }; _ };
               _;
             } ->
             true
         | _ -> false)
       cmds_greq);
  Alcotest.(check (list string))
    "Goal transition body names the workspace /health reported"
    [ health_workspace_json ]
    (posted_field "expected_workspace" cmds_greq);
  let _, cmds_greq_unknown = step (without_workspace m_gdive_exec) (char_key "a") in
  Alcotest.(check int)
    "Goal transition posts nothing before /health names the workspace" 0
    (List.length (posted_bodies cmds_greq_unknown));
  let _, cmds_gpause = step m_gdive_exec (char_key "x") in
  Alcotest.(check bool) "Zoomed Goal Executing [x] emits Pause" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_goal_transition
                   { request = { goal_id = "goal-101"; action = Wire_goals.Pause; _ }; _ };
               _;
             } ->
             true
         | _ -> false)
       cmds_gpause);

  (* 3. Knowledge: Memory [a] -> Post_memory_act, Wiki [e]/[Ctrl+E] -> Post_wiki_page / Edit_wiki_page *)
  let m_kmem =
    let writer_status : Wire_memory_diff.keeper_writer_status =
      Keeper_writer_active { keeper = "alpha"; state = Writer_stopped "offline";
                             available_act_tokens = [ "resume" ]; snapshot_file = None }
    in
    let report = Tui_memory_diff_fixture.keeper_diff ~writer_status [] in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; pane_index = 1 };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_memory
        |> Knowledge_memory_store.set_memory_diff_keeper (Some "alpha")
        |> Knowledge_memory_store.set_memory_diff ~keeper:(Some "alpha") ~window:Window_24h
             (Observed.known ~observed_at:t0 report);
    }
  in
  let _, cmds_mact = step m_kmem (char_key "a") in
  Alcotest.(check bool) "Knowledge/Memory [a] emits Post_memory_act" true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_memory_act
                   { keeper = "alpha"; act = Wire_world_memory.Act_resume; _ };
               _;
             } ->
             true
         | _ -> false)
       cmds_mact);
  let wiki_page : Wire_wiki.wiki_page_detail =
    {
      page = "guide";
      slug = "guide";
      file = "guide.md";
      frontmatter =
        {
          title = "Guide";
          summary = "Summary";
          source = Wire_wiki.Source_observation;
          author = "alpha";
          created = "2026-11-20";
          updated = "2026-11-22";
          revision = 3;
          tags = [ "ops" ];
        };
      sha256 = "sha-w3";
      body_markdown = "# Guide\nBody text";
      outgoing_links = [];
      embeds = [];
      backlinks = [];
      lint_findings = [];
    }
  in
  let m_wiki =
    let summary : Wire_wiki.wiki_page_summary =
      {
        slug = wiki_page.slug;
        file = wiki_page.file;
        title = wiki_page.frontmatter.title;
        summary = "Operator guide";
        source = wiki_page.frontmatter.source;
        author = wiki_page.frontmatter.author;
        created = wiki_page.frontmatter.created;
        updated = wiki_page.frontmatter.updated;
        revision = wiki_page.frontmatter.revision;
        tags = wiki_page.frontmatter.tags;
        backlink_count = 0;
        outgoing_link_count = 0;
        sources_count = 0;
        hearsay_count = 0;
        sha256 = wiki_page.sha256;
      }
    in
    let idx : Wire_wiki.wiki_index =
      {
        pages_total = 1;
        pages = [ summary ];
        lint =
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
          };
      }
    in
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Knowledge; zoomed = true };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_wiki
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t0 idx
        |> Knowledge_documents_store.set_wiki_page ~slug:wiki_page.slug
             (Observed.known ~observed_at:t0 wiki_page);
    }
  in
  let saves cmds =
    List.filter_map
      (function
        | Cmd.Http_post { req = Cmd.Post_wiki_page { save; modal_submission_id }; _ } ->
            Some (save, modal_submission_id)
        | _ -> None)
      cmds
  in
  let m_wedit, _ = step m_wiki (char_key "e") in
  let m_wsent, cmds_wsave = step m_wedit (key Keymap.Input.Enter) in
  let save, modal_submission_id =
    match saves cmds_wsave with
    | [ sent ] -> sent
    | sent -> Alcotest.failf "Wiki [e] sent %d saves" (List.length sent)
  in
  Alcotest.(check string) "Wiki [e] saves the page in front" "guide" save.slug;
  Alcotest.(check bool) "the form waits for the answer" true
    (Option.is_some m_wsent.inline_modal);
  (* The server could not read the page back after writing it, so the stored
     page is stale and the Wiki dive reads it again. *)
  let saved : Wire_wiki.wiki_saved =
    { action = Wire_wiki.Wiki_page_updated; revision = 4; warnings = []; page = None }
  in
  let m_wsaved, cmds_wsaved =
    Update.step ~now:t1 m_wsent
      (Msg.Http_reply
         {
           epoch = m_wsent.epoch;
           reply =
             Msg.Reply_wiki_save
               { modal_submission_id; save; result = Ok (Wire_wiki.Wiki_saved saved) };
         })
  in
  Alcotest.(check bool) "the form closes when the page is saved" true
    (Option.is_none m_wsaved.inline_modal && Option.is_none m_wsaved.nav.overlay);
  Alcotest.(check bool) "a saved wiki page is stale until it is read again" true
    (Observed.is_stale
       (Knowledge_documents_store.wiki_page_for ~slug:"guide" m_wsaved.knowledge));
  Alcotest.(check bool) "the Wiki dive reads the saved page again" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "guide" }; _ } -> true
         | _ -> false)
       cmds_wsaved);
  (* Until that read lands the slot holds revision 3, so [e] waits for the
     page instead of opening a form on the text the save replaced, remembers
     the pending edit intent, and opens the modal automatically once rev 4
     arrives while still viewing the page (Issue #54490). *)
  let m_wagain, cmds_wagain = step m_wsaved (char_key "e") in
  Alcotest.(check bool) "[e] right after a save opens no form yet" true
    (Option.is_none m_wagain.inline_modal);
  Alcotest.(check (option string)) "[e] right after a save remembers pending slug"
    (Some "guide") m_wagain.knowledge.pending_wiki_edit_slug;
  Alcotest.(check bool) "[e] right after a save asks for the page" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "guide" }; _ } -> true
         | _ -> false)
       cmds_wagain);
  let page_r4 =
    {
      wiki_page with
      frontmatter = { wiki_page.frontmatter with revision = 4 };
      sha256 = "sha-w4";
      body_markdown = "# Guide\n\nRevision 4 body.";
    }
  in
  let m_wauto, _ =
    Update.step ~now:t1 m_wagain
      (Msg.Http_reply
         {
           epoch = m_wagain.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check (option string)) "pending wiki edit slug cleared on auto-open"
    None m_wauto.knowledge.pending_wiki_edit_slug;
  (match m_wauto.inline_modal, m_wauto.knowledge.wiki_edit_base with
  | Some modal, Some base ->
      Alcotest.(check (option int)) "auto-opened modal uses fresh revision 4" (Some 4)
        (Option.map (fun (page : Wire_wiki.wiki_version) -> page.revision) base.replaces);
      Alcotest.(check string) "auto-opened modal body uses fresh page"
        "# Guide\n\nRevision 4 body."
        (Modal_form.modal_field_value ~key:"wiki_body" modal)
  | _ -> Alcotest.fail "expected edit modal to auto-open on Reply_wiki_page");
  (* Navigating away before the reply arrives clears pending without hijacking. *)
  let m_waway =
    { m_wagain with nav = { m_wagain.nav with workspace = Nav.Pulse; inspector = None } }
  in
  let m_waway_replied, _ =
    Update.step ~now:t1 m_waway
      (Msg.Http_reply
         {
           epoch = m_waway.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check bool) "navigating away suppresses auto-open" true
    (Option.is_none m_waway_replied.inline_modal
     && Option.is_none m_waway_replied.knowledge.pending_wiki_edit_slug);
  (* Fetch error clears pending so a later background reply does not pop open. *)
  let m_werr, _ =
    Update.step ~now:t1 m_wagain
      (Msg.Http_reply
         {
           epoch = m_wagain.epoch;
           reply =
             Msg.Reply_wiki_page
               {
                 page = "guide";
                 result =
                   Error
                     (Msg.Http_error
                        { status = 503; body = "unavailable"; api_error = None });
               };
         })
  in
  Alcotest.(check (option string)) "fetch error clears pending wiki edit slug"
    None m_werr.knowledge.pending_wiki_edit_slug;
  let m_werr_later, _ =
    Update.step ~now:t1 m_werr
      (Msg.Http_reply
         {
           epoch = m_werr.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check bool) "reply after fetch error does not surprise-open modal"
    true (Option.is_none m_werr_later.inline_modal);
  (* Wiki tab (not dive) also auto-opens on first load when [e] is pressed. *)
  let wiki_summary : Wire_wiki.wiki_page_summary =
    {
      slug = "guide";
      file = "guide.md";
      title = "Guide";
      summary = "Operator guide";
      source = Wire_wiki.Source_observation;
      author = "operator";
      created = "2026-11-24T00:00:00Z";
      updated = "2026-11-24T00:00:00Z";
      revision = 4;
      tags = [ "ops" ];
      backlink_count = 0;
      outgoing_link_count = 0;
      sources_count = 0;
      hearsay_count = 0;
      sha256 = "sha-w4";
    }
  in
  let wiki_idx : Wire_wiki.wiki_index =
    {
      pages_total = 1;
      pages = [ wiki_summary ];
      lint =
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
        };
    }
  in
  let m_wtab =
    {
      m_wiki with
      nav = { m_wiki.nav with workspace = Nav.Knowledge; inspector = None };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_store.set_tab Nav.Knowledge_wiki
        |> Knowledge_documents_store.apply_wiki_index ~observed_at:t1 wiki_idx;
    }
  in
  let m_wtab_req, cmds_wtab_req = step m_wtab (char_key "e") in
  Alcotest.(check (option string)) "Wiki tab [e] before load records pending slug"
    (Some "guide") m_wtab_req.knowledge.pending_wiki_edit_slug;
  Alcotest.(check bool) "Wiki tab [e] before load requests page" true
    (has_cmd
       (function
         | Cmd.Http_get { req = Cmd.Get_wiki_page { page = "guide" }; _ } -> true
         | _ -> false)
       cmds_wtab_req);
  let m_wtab_open, _ =
    Update.step ~now:t1 m_wtab_req
      (Msg.Http_reply
         {
           epoch = m_wtab_req.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check bool) "Wiki tab auto-opens edit modal on Reply_wiki_page" true
    (Option.is_some m_wtab_open.inline_modal
     && Option.is_none m_wtab_open.knowledge.pending_wiki_edit_slug);
  (* Opening an overlay before Reply_wiki_page arrives suppresses auto-open. *)
  let m_wtab_help =
    { m_wtab_req with nav = { m_wtab_req.nav with overlay = Some Nav.Help } }
  in
  let m_wtab_help_replied, _ =
    Update.step ~now:t1 m_wtab_help
      (Msg.Http_reply
         {
           epoch = m_wtab_help.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check bool) "active overlay suppresses wiki edit auto-open" true
    (Option.is_none m_wtab_help_replied.inline_modal
     && Option.equal Nav.equal_overlay m_wtab_help_replied.nav.overlay
          (Some Nav.Help)
     && Option.is_none m_wtab_help_replied.knowledge.pending_wiki_edit_slug);
  (* P2 #1a: Esc on zoomed Knowledge_wiki clears pending edit slug before unzooming. *)
  let m_zoom_esc, _ = step m_wagain (key Keymap.Input.Escape) in
  Alcotest.(check (option string)) "Esc on zoomed Knowledge_wiki clears pending slug"
    None m_zoom_esc.knowledge.pending_wiki_edit_slug;
  (* P2 #1b: Esc on Knowledge_wiki tab cancels pending edit intent. *)
  let m_tab_esc, _ = step m_wtab_req (key Keymap.Input.Escape) in
  Alcotest.(check (option string)) "Esc on Wiki tab cancels pending slug"
    None m_tab_esc.knowledge.pending_wiki_edit_slug;
  (* P2 #2: Moving focus to sidebar, filter bar, or composer suppresses auto-open. *)
  let m_tab_sidebar =
    {
      m_wtab_req with
      nav = { m_wtab_req.nav with sidebar_focused = true; sidebar_open = Some true };
    }
  in
  let m_tab_sidebar_replied, _ =
    Update.step ~now:t1 m_tab_sidebar
      (Msg.Http_reply
         {
           epoch = m_tab_sidebar.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check bool) "sidebar focus suppresses wiki edit auto-open" true
    (Option.is_none m_tab_sidebar_replied.inline_modal
     && Option.is_none m_tab_sidebar_replied.knowledge.pending_wiki_edit_slug);
  let m_tab_filter =
    { m_wtab_req with nav = { m_wtab_req.nav with filter_focused = true } }
  in
  let m_tab_filter_replied, _ =
    Update.step ~now:t1 m_tab_filter
      (Msg.Http_reply
         {
           epoch = m_tab_filter.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check bool) "filter focus suppresses wiki edit auto-open" true
    (Option.is_none m_tab_filter_replied.inline_modal
     && Option.is_none m_tab_filter_replied.knowledge.pending_wiki_edit_slug);
  let m_tab_composer =
    { m_wtab_req with drafts = Drafts.set_focus true m_wtab_req.drafts }
  in
  let m_tab_composer_replied, _ =
    Update.step ~now:t1 m_tab_composer
      (Msg.Http_reply
         {
           epoch = m_tab_composer.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  Alcotest.(check bool) "composer focus suppresses wiki edit auto-open" true
    (Option.is_none m_tab_composer_replied.inline_modal
     && Option.is_none m_tab_composer_replied.knowledge.pending_wiki_edit_slug);
  (* A form opened on revision 3 saves against revision 3 even when
     revision 4 lands while it is open: the server then refuses the save
     instead of writing the old text over revision 4. *)
  let m_wopen, _ = step m_wiki (char_key "e") in
  let m_wr4, _ =
    Update.step ~now:t1 m_wopen
      (Msg.Http_reply
         {
           epoch = m_wopen.epoch;
           reply =
             Msg.Reply_wiki_page { page = page_r4.slug; result = Ok (Some page_r4) };
         })
  in
  let _, cmds_wbase = step m_wr4 (key Keymap.Input.Enter) in
  Alcotest.(check bool) "the save names the revision the form opened on" true
    (List.map (fun ((save : Wire_wiki.wiki_save), _) -> save.replaces) (saves cmds_wbase)
     = [ Some { Wire_wiki.revision = 3; sha256 = "sha-w3" } ]);
  let m_mact_mod, _ = step m_kmem (char_key "A") in
  let m_mact_done, cmds_mact_mod = step m_mact_mod (key Keymap.Input.Enter) in
  Alcotest.(check bool) "Memory [A] modal closes on submit and emits Post_memory_act"
    true
    (Option.is_none m_mact_done.inline_modal
     && Option.is_none m_mact_done.nav.overlay
     && has_cmd
          (function
            | Cmd.Http_post { req = Cmd.Post_memory_act { keeper = "alpha"; _ }; _ } ->
                true
            | _ -> false)
          cmds_mact_mod);
  let _, cmds_wext = step m_wiki (char_key ~ctrl:true "e") in
  Alcotest.(check bool) "Wiki [Ctrl+E] emits Edit_wiki_page" true
    (has_cmd
       (function
         | Cmd.Open_editor_escape_hatch (Cmd.Edit_wiki_page "guide") -> true
         | _ -> false)
       cmds_wext);

  (* 4. Infra [p] -> Post_sandbox_probe *)
  let m_infra =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Infra };
      infra = Infra_store.set_tab Nav.Infra_sandboxes Infra_store.empty;
    }
  in
  let _, unknown = step m_infra (char_key "p") in
  Alcotest.(check bool) "no probe before workspace identity"
    false (has_cmd (function Cmd.Http_post _ -> true | _ -> false) unknown);
  let _, cmds_probe = step (identified_workspace m_infra) (char_key "p") in
  Alcotest.(check bool) "Infra Sandboxes [p] emits Post_sandbox_probe" true
    (has_cmd
       (function
         | Cmd.Http_post { req = Cmd.Post_sandbox_probe { target = Wire_sandbox_probe.Fleet; _ }; _ } -> true
         | _ -> false)
       cmds_probe);
  (* 5. Keepers: active turn interrupt (Esc & Ctrl+X), Copy ([y]), [c] quick chat, Server_offline [s], /model *)
  let chat_page : Wire_chat_history.chat_history_page =
    {
      messages =
        [
          {
            id = "m1";
            role = Wire_chat_history.Role_assistant;
            content = "Latest assistant answer for clipboard";
            ts_unix = 100.0;
            turn_ref = None;
            model_used = None;
            tool_call_id = None;
            tool_call_name = None;
            execution_id = None;
            provenance = None;
            failure_kind = None;
            thinking = None;
            retained_images = [];
            tool_meta = None;
            trace_tools = [];
          };
        ];
      has_more = false;
      next_cursor = None;
    }
  in
  let m_kchat =
    {
      m0 with
      nav =
        {
          m0.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
      fleet =
        Fleet_state.empty
        |> Fleet_roster.select_keeper "alpha"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_chat
        |> Fleet_chat_stream.apply_chat_history ~observed_at:t0 ~keeper:"alpha" chat_page
        |> Fleet_turns.apply_turns ~observed_at:t0
             [
               {
                 keeper_name = "alpha";
                 chat_control_token = Some "ctrl-1";
                 state =
                   Wire_keeper_turns.Turn_active
                     {
                       lane = Wire_keeper_turns.Lane_chat;
                       turn_ref = None;
                       started_at_unix = 100.0;
                       interrupt_token = "int-tok-7";
                       preview_observed_through = None;
                       preview = None;
                     };
               };
             ];
    }
  in
  let _, cmds_int_esc = step m_kchat (key Keymap.Input.Escape) in
  Alcotest.(check bool) "Keeper_chat active turn Esc emits Post_keeper_turn_interrupt"
    true
    (has_cmd
       (function
         | Cmd.Http_post
             {
               req =
                 Cmd.Post_keeper_turn_interrupt
                   { keeper = "alpha"; target = `Turn_token "int-tok-7"; expected_control_token = None };
               _;
             } ->
             true
         | _ -> false)
       cmds_int_esc);
  let _, cmds_int_cx = step m_kchat (char_key ~ctrl:true "x") in
  Alcotest.(check bool) "Ctrl+X emits Post_keeper_turn_interrupt" true
    (has_cmd
       (function
         | Cmd.Http_post
             { req = Cmd.Post_keeper_turn_interrupt { keeper = "alpha"; _ }; _ } ->
             true
         | _ -> false)
       cmds_int_cx);
  let _, cmds_copy = step m_kchat (char_key "y") in
  Alcotest.(check bool) "Keeper_chat [y] copies latest assistant reply" true
    (has_cmd
       (function
         | Cmd.Copy_clipboard "Latest assistant answer for clipboard" ->
             true
         | _ -> false)
       cmds_copy);
  (* P2-7a: Finished (active=false) chat_streams MUST NOT shadow newer chat_histories *)
  let m_kchat_stale_stream =
    let fleet =
      m_kchat.fleet
      |> Fleet_chat_stream.start_chat_stream ~keeper:"alpha" ~request_id:"old-req"
      |> Fleet_chat_stream.apply_chat_stream_chunk ~keeper:"alpha" ~request_id:"old-req"
           (Wire_chat_stream.Chunk_text_delta
              {
                operation_id = Some "op-old";
                delta = "Stale previous stream text";
                owner = Wire_chat_journal.Server_text;
              })
      |> Fleet_chat_stream.finish_chat_stream ~keeper:"alpha" ~request_id:"old-req"
           ~error:None
    in
    { m_kchat with fleet }
  in
  let _, cmds_copy_fresh = step m_kchat_stale_stream (char_key "y") in
  Alcotest.(check bool) "finished stream does NOT shadow newer history on [y]" true
    (has_cmd
       (function
         | Cmd.Copy_clipboard "Latest assistant answer for clipboard" ->
             true
         | _ -> false)
       cmds_copy_fresh);
  (* P2-7b: Media_viewer [y] copies raw body (or fetches & copies), [H] copies SHA256 *)
  let art1 : Wire_artifacts.artifact_entry =
    {
      id = "artifact-0123456789abcdef0123456789abcdef";
      revision = 1;
      title = "Report";
      summary = "Daily report";
      author = "alpha";
      created_at_unix = 1700000000.0;
      body = { sha256 = "deadbeef0123456789"; bytes = 1024; mime = "text/html" };
    }
  in
  let m_mv =
    {
      m0 with
      nav = { m0.nav with overlay = Some (Nav.System_gate Nav.Media_viewer) };
      knowledge =
        Knowledge_state.empty
        |> Knowledge_documents_store.apply_artifacts ~observed_at:t0 [ art1 ];
    }
  in
  let _, cmds_mv_y = step m_mv (char_key "y") in
  Alcotest.(check bool) "Media_viewer [y] fetches full body when detail absent"
    true
    (has_cmd
       (function
         | Cmd.Fetch_artifact_and_copy { id; _ } when String.equal id art1.id ->
             true
         | _ -> false)
       cmds_mv_y);
  let _, cmds_mv_h = step m_mv (char_key "H") in
  Alcotest.(check bool) "Media_viewer [H] copies artifact SHA256" true
    (has_cmd
       (function
         | Cmd.Copy_clipboard "deadbeef0123456789" -> true
         | _ -> false)
       cmds_mv_h);
  let art1_detail : Wire_artifacts.published_artifact_detail =
    {
      artifact = art1;
      content = "<!doctype html><h1>Full Report</h1>";
      revisions = [];
      sharing = Some { access = Wire_artifacts.Private; version = 0 };
    }
  in
  let m_mv_loaded =
    {
      m_mv with
      knowledge =
        Knowledge_documents_store.apply_artifact_detail ~observed_at:t0 art1_detail
          m_mv.knowledge;
    }
  in
  let _, cmds_mv_y2 = step m_mv_loaded (char_key "y") in
  Alcotest.(check bool) "Media_viewer [y] copies loaded HTML content directly"
    true
    (has_cmd
       (function
         | Cmd.Copy_clipboard "<!doctype html><h1>Full Report</h1>" -> true
         | _ -> false)
       cmds_mv_y2);
  let m_offline =
    {
      m0 with
      nav =
        {
          m0.nav with
          overlay = Some (Nav.System_gate Nav.Server_offline);
        };
    }
  in
  let _, cmds_start = step m_offline (char_key "s") in
  Alcotest.(check bool) "Server_offline [s] emits Start_local_server" true
    (has_cmd (function Cmd.Start_local_server -> true | _ -> false) cmds_start);
  let m_mod, cmds_mod = Update.execute_slash ~now:t0 m0 Slash.Model in
  Alcotest.(check bool) "/model opens Models" true (Pane_focus.models_in_front m_mod);
  Alcotest.(check bool) "/model reads the model settings" true
    (has_cmd
       (function Cmd.Http_get { req = Cmd.Get_model_settings _; _ } -> true | _ -> false)
       cmds_mod)

(* A Goal that waits for a person, with [a] pressed on its detail. *)
let open_goal_confirmation (goal : Wire_goals.goal) =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let work =
    Work_store.apply_planning ~observed_at:t0 (Tui_planning_fixture.snapshot ~goals:[ goal ] ~tasks:[])
      m0.work
  in
  let detail, _ = Nav_jump.jump_to_goal ~zoomed:true { m0 with work } goal.id in
  Update.step ~now:t0 detail (Msg.Key_event (char_key "a"))

(* Its ids are not the ones the Goal's own row holds. *)
let sample_goal_proof (goal : Wire_goals.goal) : Wire_goal_confirmation.proof =
  {
    goal_node_id = goal.node_id;
    criterion_revision = "rev-of-the-proof";
    request_id = "req-1";
    verification_run_id = "run-1";
    actor = "verifier";
    recorded_at = "2026-12-25T01:02:03Z";
    evidence = "All 12 checks passed.";
  }

let goal_read (m : Model.t) =
  match m.inline_modal with
  | Some { goal_standing = Model.Reading_goal_proof read_id; _ } -> read_id
  | _ -> Alcotest.fail "no proof read in flight"

let answer_goal_confirmation ?read_id ~goal_id result (m : Model.t) =
  let read_id = match read_id with Some id -> id | None -> goal_read m in
  fst
    (Update.step ~now:t1 m
       (Msg.Http_reply
          {
            epoch = m.epoch;
            reply = Msg.Reply_goal_confirmation { goal_id; read_id; result };
          }))

let confirmations_after_enter (m : Model.t) =
  let next, cmds = Update.step ~now:t2 m (Msg.Key_event (key Keymap.Input.Enter)) in
  ( next
  , List.filter_map
      (function
        | Cmd.Http_post
            { req = Cmd.Post_goal_confirmation { goal_id; proof; _ }; _ } ->
            Some (goal_id, proof)
        | _ -> None)
      cmds )

let test_goal_confirmation_reads_its_goal () =
  let goal = sample_goal () in
  let reading, cmds = open_goal_confirmation goal in
  let reads =
    List.filter_map
      (function
        | Cmd.Http_get
            { req = Cmd.Get_goal_confirmation { goal_id; node_id; read_id }; _ } ->
            Alcotest.(check int) "this opening owns the query" (goal_read reading) read_id;
            Some (goal_id, node_id)
        | _ -> None)
      cmds
  in
  Alcotest.(check (list (pair string string)))
    "the dialog reads the proof of the Goal it opened on"
    [ (goal.id, goal.node_id) ]
    reads

let test_goal_confirmation_ignores_earlier_read () =
  let goal = sample_goal () in
  let first, _ = open_goal_confirmation goal in
  let closed, _ = Update.step ~now:t1 first (Msg.Key_event (key Keymap.Input.Escape)) in
  let second, _ = Update.step ~now:t2 closed (Msg.Key_event (char_key "a")) in
  let first_id = goal_read first and second_id = goal_read second in
  Alcotest.(check bool) "reopening the same Goal starts another read" true (first_id <> second_id);
  let proof = sample_goal_proof goal in
  let offer read_id p model =
    answer_goal_confirmation ~read_id ~goal_id:goal.id (Ok (Wire_goal_confirmation.Proven p)) model
  in
  let still_waiting = offer first_id proof second in
  Alcotest.(check int) "Enter cannot confirm the old answer" 0
    (List.length (snd (confirmations_after_enter still_waiting)));
  let latest = { proof with request_id = "req-after-reopen" } in
  let fresh = offer second_id latest still_waiting in
  let after_duplicates = offer first_id proof (offer second_id proof fresh) in
  Alcotest.(check bool) "only the accepted proof reaches the write" true
    (snd (confirmations_after_enter after_duplicates) = [goal.id, latest])

let test_goal_confirmation_waits_for_a_proof () =
  let goal = sample_goal () in
  let reading, _ = open_goal_confirmation goal in
  let proven = Ok (Wire_goal_confirmation.Proven (sample_goal_proof goal)) in
  let answered ~goal_id result = answer_goal_confirmation ~goal_id result reading in
  let failed =
    answered ~goal_id:goal.id (Error (Msg.Transport Health.Timeout))
  in
  List.iter
    (fun (label, m) ->
      let next, confirmations = confirmations_after_enter m in
      Alcotest.(check int) (label ^ ": Enter confirms nothing") 0
        (List.length confirmations);
      Alcotest.(check bool) (label ^ ": the dialog stays open") true
        (Option.is_some next.inline_modal))
    [
      ("the proof is being read", reading);
      ("the proof of another Goal came", answered ~goal_id:"g-2" proven);
      ( "nothing proves the Goal",
        answered ~goal_id:goal.id (Ok Wire_goal_confirmation.Unproven) );
      ( "the Goal no longer waits",
        answered ~goal_id:goal.id (Ok Wire_goal_confirmation.Not_waiting) );
      ("the read failed", failed);
    ];
  (* In a form a letter goes to a field and clears the error. This dialog has no
     field. *)
  let typed, _ = Update.step ~now:t2 failed (Msg.Key_event (char_key "z")) in
  let error_of (m : Model.t) =
    Option.bind m.inline_modal (fun (modal : Model.inline_modal_state) ->
        modal.error)
  in
  Alcotest.(check bool) "the dialog says that the read failed" true
    (Option.is_some (error_of failed));
  Alcotest.(check (option string)) "a letter leaves the error there"
    (error_of failed) (error_of typed)

let test_goal_confirmation_sends_the_proof_shown () =
  let goal = sample_goal () in
  let proof = sample_goal_proof goal in
  let reading, _ = open_goal_confirmation goal in
  List.iter
    (fun (label, standing) ->
      let next, confirmations =
        confirmations_after_enter
          (answer_goal_confirmation ~goal_id:goal.id (Ok standing) reading)
      in
      Alcotest.(check bool) (label ^ ": Enter names the proof that was shown")
        true
        (confirmations = [ (goal.id, proof) ]);
      Alcotest.(check bool) (label ^ ": the dialog closes") true
        (Option.is_none next.inline_modal && Option.is_none next.nav.overlay))
    [
      ("a proven Goal", Wire_goal_confirmation.Proven proof);
      ( "a confirmation the server did not finish",
        Wire_goal_confirmation.Confirmed_unfinished proof );
    ]

(* The new epoch drops the answer the dialog waits for, and a proof it already
   shows was read from the process that is gone. *)
let test_goal_confirmation_closes_with_its_server () =
  let goal = sample_goal () in
  let reading, _ = open_goal_confirmation goal in
  let shown =
    answer_goal_confirmation ~goal_id:goal.id
      (Ok (Wire_goal_confirmation.Proven (sample_goal_proof goal)))
      reading
  in
  List.iter
    (fun (label, m) ->
      let next, _ = Update.step ~now:t2 m (Msg.Server_start_result (Ok ())) in
      Alcotest.(check bool) label true
        (Option.is_none next.inline_modal && Option.is_none next.nav.overlay))
    [
      ("a dialog that reads closes", reading);
      ("a dialog that shows a proof closes", shown);
    ]

let send_goal_confirmation (goal : Wire_goals.goal) proof reading =
  let shown = answer_goal_confirmation ~goal_id:goal.id
      (Ok (Wire_goal_confirmation.Proven proof)) reading in
  let sent, cmds = Update.step ~now:t2 shown (Msg.Key_event (key Keymap.Input.Enter)) in
  match List.filter_map (function
    | Cmd.Http_post { req = Cmd.Post_goal_confirmation { submission_id; _ }; _ } -> Some submission_id
    | _ -> None) cmds with
  | [submission_id] -> sent, submission_id
  | _ -> Alcotest.fail "expected one confirmation"

let deliver_goal_confirmation ~goal_id submission_id result (m : Model.t) =
  fst (Update.step ~now:t2 m
    (Msg.Http_reply { epoch = m.epoch;
      reply = Msg.Reply_goal_confirmation_sent { goal_id; submission_id; result } }))

let test_late_goal_confirmation () =
  let goal = sample_goal () in
  let proof = sample_goal_proof goal in
  let first, _ = open_goal_confirmation goal in
  let submitted, prior = send_goal_confirmation goal proof first in
  let reopened, _ = Update_action_modals.open_goal_confirm_modal submitted goal in
  let reply = deliver_goal_confirmation ~goal_id:goal.id in
  let id = "goal:" ^ goal.id in
  let unchanged (m : Model.t) answer =
    let attention = Attention.mark_in_flight ~id m.attention in
    let after = reply prior answer { m with attention } in
    Alcotest.(check bool) "the current decision remains in flight" true
      (Attention.is_in_flight ~id after.attention);
    Alcotest.(check bool) "no stale success or refusal notice" true (m.toast = after.toast);
    Alcotest.(check int) "no stale decision" 0 (List.length after.work.recent_decisions_24h);
    after
  in
  let late_error = Error (Msg.Decode_error "earlier proof refused") in
  let still_reading = unchanged (unchanged reopened (Ok ())) late_error in
  Alcotest.(check int) "the second read is still active" (goal_read reopened) (goal_read still_reading);
  let next, current = send_goal_confirmation goal { proof with request_id = "new-proof" } still_reading in
  let pending = unchanged (unchanged next late_error) (Ok ()) in
  let accepted = reply current (Ok ()) pending in
  Alcotest.(check int) "the current submission is recorded once" 1
    (List.length accepted.work.recent_decisions_24h);
  Alcotest.(check int) "a duplicate response is ignored" 1
    (List.length (reply current (Ok ()) accepted).work.recent_decisions_24h)

let test_refused_goal_confirmation_says_why () =
  let goal = sample_goal () in
  let reading, _ = open_goal_confirmation goal in
  let m, submission_id = send_goal_confirmation goal (sample_goal_proof goal) reading in
  let reason = "the Goal has another proof" in
  let refused =
    deliver_goal_confirmation ~goal_id:goal.id submission_id (Error (Msg.Decode_error reason)) m
  in
  Alcotest.(check int) "no decision is recorded" 0
    (List.length refused.work.recent_decisions_24h);
  match refused.toast with
  | Some { level = Model.Toast_error; message; _ } ->
      Alcotest.(check string) "the toast is the server's reason" reason
        (Say.resolve Say.Lang_ko message)
  | Some _ | None -> Alcotest.fail "a refusal must be told"

let suites =
  [ ( "command_mutations"
    , [ Alcotest.test_case "P0-3/P0-4/P1-11 Settings safety & all wired Cmd mutations"
            `Quick test_p0_actions_settings_safety_and_wired_cmds
      ; Alcotest.test_case "goal confirmation reads its goal" `Quick
            test_goal_confirmation_reads_its_goal
      ; Alcotest.test_case "a reopened Goal ignores the previous proof" `Quick
            test_goal_confirmation_ignores_earlier_read
      ; Alcotest.test_case "goal confirmation waits for a proof" `Quick
            test_goal_confirmation_waits_for_a_proof
      ; Alcotest.test_case "goal confirmation sends the proof shown" `Quick
            test_goal_confirmation_sends_the_proof_shown
      ; Alcotest.test_case "goal confirmation closes with its server" `Quick
            test_goal_confirmation_closes_with_its_server
      ; Alcotest.test_case "a submitted confirmation cannot settle the next one" `Quick
            test_late_goal_confirmation
      ; Alcotest.test_case "refused goal confirmation says why" `Quick
            test_refused_goal_confirmation_says_why
      ] )
  ]
