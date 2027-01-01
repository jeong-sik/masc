(* Behavioral tests for:
   1. Checkout-grouped since_fork changed files (Keeper_changes_store,
      reserve_first_reads, epoch/target/folder/generation stale-reply guards,
      leave_old_epoch, and Enter toggle/file-peek).
   2. Patchbay group check runs status (Runtime_job_runs fetch + reserve,
      leave_old_epoch reset, and SSE `Patchbay dataset invalidation). *)

open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store

let t0 = Clock.Mono.of_ns 1_000_000_000L
let t1 = Clock.Mono.of_ns 2_000_000_000L
let t2 = Clock.Mono.of_ns 3_000_000_000L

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
             absolute_turn = Some 12;
             measured_at_unix = None;
           });
    total_turns = Observed.known ~observed_at:t0 12;
    last_turn_at_unix = Some 1_700_000_000.0;
    active_turn = None;
  }

let initial_keepers () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 () in
  let fleet =
    m0.fleet
    |> Fleet_roster.apply_keepers ~observed_at:t0
         [ sample_keeper "alpha"; sample_keeper "beta" ]
    |> Fleet_roster.select_keeper "alpha"
    |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox
  in
  {
    m0 with
    nav = { m0.nav with workspace = Nav.Keepers; pane_index = 1 };
    fleet;
  }

let find_checkouts_cmd ~keeper cmds =
  List.find_map
    ((function
      | Cmd.Http_get
          { req = Cmd.Get_keeper_git_checkouts { keeper = k; generation }; _ }
        when String.equal k keeper ->
          Some generation
      | _ -> None) [@warning "-4"])
    cmds

let find_changes_cmd ~keeper ~folder cmds =
  List.find_map
    ((function
      | Cmd.Http_get
          {
            req = Cmd.Get_keeper_git_changes { keeper = k; folder = f; generation };
            _;
          }
        when String.equal k keeper && String.equal f folder ->
          Some generation
      | _ -> None) [@warning "-4"])
    cmds

let has_patchbay_runs_cmd cmds =
  List.exists
    ((function
      | Cmd.Http_get { req = Cmd.Get_patchbay_runs; _ } -> true
      | _ -> false) [@warning "-4"])
    cmds

let has_exact_lane_runs_cmd cmds =
  List.exists
    ((function
      | Cmd.Http_get { req = Cmd.Get_exact_lane_runs _; _ } -> true
      | _ -> false) [@warning "-4"])
    cmds

let single_folder_wf : Wire_keeper_git_changes.work_folders =
  {
    folders = [ { path = "repo-a"; head = Branch "feat/parity" } ];
    complete = true;
  }

let two_folders_wf : Wire_keeper_git_changes.work_folders =
  {
    folders =
      [
        { path = "repo-a"; head = Branch "feat/a" };
        { path = "repo-b"; head = Detached };
      ];
    complete = true;
  }

let sample_changes ?(root = "repo-a") ?(file_path = "repo-a/src/app.ml") () :
    Wire_keeper_git_changes.folder_changes =
  {
    root;
    uncommitted =
      {
        files = [ { path = file_path; change = Tracked Modified } ];
        total = 1;
        withheld = 0;
      };
    committed =
      Since_fork
        {
          default_branch = "main";
          fork = "1234567890abcdef";
          changes =
            {
              files = [ { path = root ^ "/src/lib.ml"; change = Added } ];
              total = 1;
              withheld = 0;
            };
        };
  }

let sample_patchbay_snapshot : Wire_patchbay_runs.snapshot =
  {
    groups =
      [
        {
          group_id = "grp-core";
          group_name = "Core";
          check_runs =
            Check_runs_listing
              {
                runs =
                  [
                    {
                      id = "run-1";
                      check = "dune-test";
                      keeper = "alpha";
                      task = "task-1";
                      runner = "sandbox";
                      started_at_unix = 1_700_000_000.0;
                      timeout_sec = 120;
                      status = Running { stop_requested_by = None };
                    };
                  ];
                unreadable_rows = 0;
                end_verified = true;
              };
        };
      ];
  }

let press ~now key m =
  Update.step ~now m (Msg.Key_event { key; mods = Keymap.Input.no_mods })

let enter_keeper_files m =
  (* Keeper_work_sandbox -> ']' (Sub_tab Next) -> Keeper_files, via full Update.step *)
  press ~now:t0 (Keymap.Input.Char "]") m

let step_reply ~now ~epoch reply m =
  Update.step ~now m (Msg.Http_reply { epoch; reply })

let trigger_epoch_advance ~now m =
  step_reply ~now ~epoch:m.Model.epoch
    (Msg.Reply_keeper_lifecycle
       {
         keeper = "alpha";
         op = Wire_keeper_lifecycle.Keeper_wakeup;
         req_seq = 99;
         modal_submission_id = None;
         result =
           Error
             (Msg.Workspace_mismatch
                {
                  expected_instance = Some "inst-1";
                  observed_instance = Some "inst-2";
                  observed_workspace_sha256 = None;
                  message = "workspace changed";
                });
       })
    m

(* --- Feature 1 behavioral tests --- *)

let test_keeper_files_reserve_auto_open_and_settle () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  Alcotest.(check bool) "tab moved to Keeper_files" true
    (Nav.equal_keeper_tab m1.fleet.keeper_dive_tab Nav.Keeper_files);
  let gen_co =
    match find_checkouts_cmd ~keeper:"alpha" cmds1 with
    | Some g -> g
    | None -> Alcotest.fail "expected Get_keeper_git_checkouts for alpha"
  in
  Alcotest.(check bool) "reserve_first_reads marked checkouts loading" true
    (Observed.is_loading
       (Keeper_changes_store.checkouts_for ~keeper:"alpha" m1.keeper_changes));
  (* Deliver single checkout -> auto-opens repo-a and fetches its changes *)
  let m2, cmds2 =
    step_reply ~now:t1 ~epoch:m1.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co; result = Ok single_folder_wf })
      m1
  in
  Alcotest.(check bool) "single checkout auto-opened" true
    (Keeper_changes_store.is_folder_open ~keeper:"alpha" ~folder:"repo-a"
       m2.keeper_changes);
  let gen_ch =
    match find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds2 with
    | Some g -> g
    | None -> Alcotest.fail "expected Get_keeper_git_changes for auto-opened repo-a"
  in
  Alcotest.(check bool) "reserve_first_reads marked folder changes loading" true
    (Observed.is_loading
       (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
          m2.keeper_changes));
  let m3, _ =
    step_reply ~now:t2 ~epoch:m2.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch;
           result = Ok (sample_changes ());
         })
      m2
  in
  match
    Observed.to_option
      (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
         m3.keeper_changes)
  with
  | Some fc ->
      Alcotest.(check string) "settled folder root" "repo-a" fc.root;
      Alcotest.(check int) "settled uncommitted total" 1 fc.uncommitted.total
  | None -> Alcotest.fail "expected settled folder_changes"

let test_stale_reply_guards_epoch_target_folder_generation () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let gen_co =
    Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1)
  in
  (* 1. Target-name guard: switch selected keeper alpha -> beta, late alpha reply rejected *)
  let m_beta =
    { m1 with fleet = Fleet_roster.select_keeper "beta" m1.fleet }
  in
  let m_after_wrong_target, _ =
    step_reply ~now:t1 ~epoch:m_beta.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co; result = Ok single_folder_wf })
      m_beta
  in
  Alcotest.(check bool) "wrong target-name reply ignored" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.checkouts_for ~keeper:"alpha"
             m_after_wrong_target.keeper_changes)));

  (* 2. Generation guard on checkouts: refresh bumps generation; old generation reply rejected *)
  let m_refreshed, cmds_ref =
    press ~now:t1 (Keymap.Input.Char "r") m1
  in
  let gen_co_new =
    Option.get (find_checkouts_cmd ~keeper:"alpha" cmds_ref)
  in
  Alcotest.(check bool) "refresh bumped checkouts generation" true
    (gen_co_new > gen_co);
  let m_old_gen, _ =
    step_reply ~now:t1 ~epoch:m_refreshed.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co; result = Ok single_folder_wf })
      m_refreshed
  in
  Alcotest.(check bool) "stale checkouts generation rejected" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.checkouts_for ~keeper:"alpha"
             m_old_gen.keeper_changes)));

  (* Settle with current generation (two folders -> neither auto-opened) *)
  let m_two, _ =
    step_reply ~now:t1 ~epoch:m_refreshed.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co_new; result = Ok two_folders_wf })
      m_refreshed
  in
  Alcotest.(check bool) "two folders do not auto-open" false
    (Keeper_changes_store.is_folder_open ~keeper:"alpha" ~folder:"repo-a"
       m_two.keeper_changes);

  (* Open repo-a via Enter -> emits changes request and reserves slot *)
  let m_open, cmds_open =
    press ~now:t1 Keymap.Input.Enter m_two
  in
  let gen_ch_a =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_open)
  in

  (* 3. Folder-path guard: reply for unopened repo-b rejected *)
  let m_wrong_folder, _ =
    step_reply ~now:t2 ~epoch:m_open.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-b";
           generation = gen_ch_a;
           result = Ok (sample_changes ~root:"repo-b" ());
         })
      m_open
  in
  Alcotest.(check bool) "unopened folder reply rejected" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-b"
             m_wrong_folder.keeper_changes)));

  (* 4. Folder-path guard: closing repo-a before reply arrives rejects reply *)
  let m_closed, _ =
    press ~now:t2 Keymap.Input.Enter m_open
  in
  Alcotest.(check bool) "repo-a closed by Enter" false
    (Keeper_changes_store.is_folder_open ~keeper:"alpha" ~folder:"repo-a"
       m_closed.keeper_changes);
  let m_after_close, _ =
    step_reply ~now:t2 ~epoch:m_closed.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch_a;
           result = Ok (sample_changes ());
         })
      m_closed
  in
  Alcotest.(check bool) "reply for closed folder rejected" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
             m_after_close.keeper_changes)));

  (* 5. Generation guard on folder changes: refresh while open rejects old gen *)
  let m_open_ref, cmds_open_ref =
    press ~now:t2 (Keymap.Input.Char "r") m_open
  in
  let gen_ch_a2 =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_open_ref)
  in
  Alcotest.(check bool) "refresh bumped changes generation" true
    (gen_ch_a2 > gen_ch_a);
  let m_stale_ch, _ =
    step_reply ~now:t2 ~epoch:m_open_ref.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch_a;
           result = Ok (sample_changes ~file_path:"repo-a/stale.ml" ());
         })
      m_open_ref
  in
  Alcotest.(check bool) "stale folder generation rejected" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
             m_stale_ch.keeper_changes)));

  (* 6. Epoch guard: old epoch reply dropped *)
  let m_new_epoch = { m_open_ref with epoch = Epoch.next m_open_ref.epoch } in
  let m_old_epoch, _ =
    step_reply ~now:t2 ~epoch:m_open_ref.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch_a2;
           result = Ok (sample_changes ());
         })
      m_new_epoch
  in
  Alcotest.(check bool) "old epoch reply dropped" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
             m_old_epoch.keeper_changes)))

let test_leave_old_epoch_resets_keeper_changes () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let gen_co = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1) in
  Alcotest.(check bool) "loading before epoch change" true
    (Observed.is_loading
       (Keeper_changes_store.checkouts_for ~keeper:"alpha" m1.keeper_changes));
  let m_reset, _ = trigger_epoch_advance ~now:t1 m1 in
  Alcotest.(check bool) "epoch advanced" false
    (Epoch.equal m1.epoch m_reset.epoch);
  Alcotest.(check bool) "leave_old_epoch clears loading checkouts" false
    (Observed.is_loading
       (Keeper_changes_store.checkouts_for ~keeper:"alpha" m_reset.keeper_changes));
  let next_gen =
    Keeper_changes_store.next_checkouts_generation ~keeper:"alpha"
      m_reset.keeper_changes
  in
  Alcotest.(check bool) "generation floor advanced strictly past old generation"
    true (next_gen > gen_co)

let test_enter_on_changed_file_opens_file_inspector () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let gen_co = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1) in
  let m2, cmds2 =
    step_reply ~now:t1 ~epoch:m1.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co; result = Ok single_folder_wf })
      m1
  in
  let gen_ch =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds2)
  in
  let m3, _ =
    step_reply ~now:t2 ~epoch:m2.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch;
           result = Ok (sample_changes ());
         })
      m2
  in
  (* Move down from folder row (0) to first uncommitted file row (1), press Enter *)
  let m4, _ =
    press ~now:t2 Keymap.Input.Down m3
  in
  let m5, _ = press ~now:t2 Keymap.Input.Enter m4 in
  match Model.active_inspector m5 with
  | Some (Nav.File_inspector { keeper; path; line }) ->
      Alcotest.(check string) "inspector keeper" "alpha" keeper;
      Alcotest.(check string) "inspector path" "repo-a/src/app.ml" path;
      Alcotest.(check int) "inspector line" 1 line
  | Some
      ( Nav.Verification_inspector _
      | Nav.Tool_inspector _
      | Nav.Skill_inspector _
      | Nav.Exact_run_inspector _ )
  | None ->
      Alcotest.fail "expected File_inspector on changed file"

let test_close_before_reply_reopen_no_zombie_loading () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let gen_co = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1) in
  let m_two, _ =
    step_reply ~now:t1 ~epoch:m1.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co; result = Ok two_folders_wf })
      m1
  in
  (* Open repo-a -> Loading with gen_ch_1 *)
  let m_open, cmds_open = press ~now:t1 Keymap.Input.Enter m_two in
  let gen_ch_1 =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_open)
  in
  Alcotest.(check bool) "repo-a loading before close" true
    (Observed.is_loading
       (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
          m_open.keeper_changes));
  (* Close repo-a before reply arrives -> clears Loading and advances generation *)
  let m_closed, _ = press ~now:t1 Keymap.Input.Enter m_open in
  Alcotest.(check bool) "closing repo-a clears zombie Loading immediately" false
    (Observed.is_loading
       (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
          m_closed.keeper_changes));
  (* Late gen_ch_1 reply arrives while closed -> rejected *)
  let m_after_late, _ =
    step_reply ~now:t1 ~epoch:m_closed.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch_1;
           result = Ok (sample_changes ~file_path:"repo-a/stale.ml" ());
         })
      m_closed
  in
  Alcotest.(check bool) "late reply while closed ignored" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
             m_after_late.keeper_changes)));
  (* Reopen repo-a before old deadline -> immediately dispatches fresh read with newer gen *)
  let m_reopen, cmds_reopen = press ~now:t1 Keymap.Input.Enter m_after_late in
  let gen_ch_2 =
    match find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_reopen with
    | Some g -> g
    | None ->
        Alcotest.fail
          "expected fresh Get_keeper_git_changes on reopen (no zombie Loading)"
  in
  Alcotest.(check bool) "reopen uses strictly newer generation" true
    (gen_ch_2 > gen_ch_1);
  (* Even if gen_ch_1 arrived after reopen, generation guard still rejects it *)
  let m_still_loading, _ =
    step_reply ~now:t1 ~epoch:m_reopen.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch_1;
           result = Ok (sample_changes ~file_path:"repo-a/stale2.ml" ());
         })
      m_reopen
  in
  Alcotest.(check bool) "pre-close gen rejected after reopen without clearing gen_ch_2 Loading"
    true
    (Observed.is_loading
       (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
          m_still_loading.keeper_changes));
  (* Fresh gen_ch_2 reply settles cleanly *)
  let m_settled, _ =
    step_reply ~now:t2 ~epoch:m_still_loading.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch_2;
           result = Ok (sample_changes ~file_path:"repo-a/fresh.ml" ());
         })
      m_still_loading
  in
  match
    Observed.to_option
      (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
         m_settled.keeper_changes)
  with
  | Some { uncommitted = { files = [ { path = "repo-a/fresh.ml"; _ } ]; _ }; _ } ->
      ()
  | Some _ | None -> Alcotest.fail "expected fresh gen_ch_2 folder changes"

let test_switch_keeper_before_reply_return_no_zombie_loading () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let gen_co_1 = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1) in
  (* Switch alpha -> beta while alpha's checkouts GET is in flight *)
  let m_beta =
    { m1 with fleet = Fleet_roster.select_keeper "beta" m1.fleet }
  in
  (* Late alpha reply arrives while viewing beta -> ignored AND releases Loading *)
  let m_beta_after_late, _ =
    step_reply ~now:t1 ~epoch:m_beta.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co_1; result = Ok single_folder_wf })
      m_beta
  in
  Alcotest.(check bool) "discarded alpha checkouts did not populate value" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.checkouts_for ~keeper:"alpha"
             m_beta_after_late.keeper_changes)));
  Alcotest.(check bool) "discarded alpha checkouts released Loading reservation"
    false
    (Observed.is_loading
       (Keeper_changes_store.checkouts_for ~keeper:"alpha"
          m_beta_after_late.keeper_changes));
  (* Switch back to alpha before old deadline -> immediately refetches checkouts *)
  let m_back_alpha =
    {
      m_beta_after_late with
      fleet = Fleet_roster.select_keeper "alpha" m_beta_after_late.fleet;
    }
  in
  let cmds_back = View_fetches.fetches_for_current_view m_back_alpha in
  let gen_co_2 =
    match find_checkouts_cmd ~keeper:"alpha" cmds_back with
    | Some g -> g
    | None ->
        Alcotest.fail
          "expected fresh Get_keeper_git_checkouts when returning to alpha"
  in
  Alcotest.(check bool) "return refetch uses strictly newer generation" true
    (gen_co_2 > gen_co_1);
  (* Also verify stale Error release for in-flight folder changes across alpha -> beta -> alpha *)
  let m_a1, cmds_a1 = enter_keeper_files m0 in
  let g1 = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds_a1) in
  let m_a2, cmds_a2 =
    step_reply ~now:t1 ~epoch:m_a1.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = g1; result = Ok single_folder_wf })
      m_a1
  in
  let gch1 =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_a2)
  in
  let m_b =
    { m_a2 with fleet = Fleet_roster.select_keeper "beta" m_a2.fleet }
  in
  let m_b_after_err, _ =
    step_reply ~now:t1 ~epoch:m_b.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gch1;
           result = Error (Msg.Transport Health.Timeout);
         })
      m_b
  in
  Alcotest.(check bool) "stale error released folder changes Loading" false
    (Observed.is_loading
       (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
          m_b_after_err.keeper_changes));
  let m_a_back =
    {
      m_b_after_err with
      fleet = Fleet_roster.select_keeper "alpha" m_b_after_err.fleet;
    }
  in
  Alcotest.(check bool) "returning to alpha refetches released folder changes"
    true
    (Option.is_some
       (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a"
          (View_fetches.fetches_for_current_view m_a_back)))

let accept_folders (m : Model.t) cmds folders =
  let generation = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds) in
  step_reply ~now:t2 ~epoch:m.epoch
    (Msg.Reply_keeper_git_checkouts
       { keeper = "alpha"; generation; result = Ok folders }) m

let pending_repo_a () =
  let m, cmds = enter_keeper_files (initial_keepers ()) in
  accept_folders m cmds single_folder_wf

let repo_a_generation cmds =
  Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds)

let answer_repo_a (m : Model.t) cmds result =
  let generation = repo_a_generation cmds in
  fst
    (step_reply ~now:t2 ~epoch:m.epoch
       (Msg.Reply_keeper_git_changes
          { keeper = "alpha"; folder = "repo-a"; generation; result }) m)

let repo_a_slot (m : Model.t) =
  Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
    m.keeper_changes

let test_checkout_body_and_single_settlement () =
  let m, cmds = pending_repo_a () in
  let wrong = Ok (sample_changes ~root:"repo-b" ~file_path:"repo-b/a.ml" ()) in
  let rejected = answer_repo_a m cmds wrong in
  Alcotest.(check bool) "another checkout in a matching envelope fails the read"
    true (Observed.is_failed (repo_a_slot rejected));
  let late = answer_repo_a rejected cmds (Ok (sample_changes ())) in
  Alcotest.(check bool) "same read cannot settle again" true
    (Observed.is_failed (repo_a_slot late));
  let retry, next = press ~now:t2 (Keymap.Input.Char "r") late in
  let good = answer_repo_a retry next (Ok (sample_changes ())) in
  let duplicate = answer_repo_a good next (Error (Msg.Decode_error "late")) in
  let duplicate =
    answer_repo_a duplicate next
      (Ok (sample_changes ~file_path:"repo-a/other.ml" ()))
  in
  let slot = repo_a_slot duplicate in
  Alcotest.(check bool) "late error did not invalidate answer" false
    (Observed.is_stale slot);
  let saved = Option.get (Observed.to_option slot) in
  Alcotest.(check (list string)) "only first answer can publish"
    [ "repo-a/src/app.ml" ]
    (List.map (fun (row : _ Wire_keeper_git_changes.changed_file) -> row.path)
       saved.uncommitted.files);
  let refreshing, reads = press ~now:t2 (Keymap.Input.Char "r") duplicate in
  let failed = answer_repo_a refreshing reads wrong in
  let slot = repo_a_slot failed in
  Alcotest.(check bool) "prior answer stale" true (Observed.is_stale slot);
  Alcotest.(check bool) "refresh failure visible" true
    (Option.is_some (Observed.read_failure slot));
  Alcotest.(check string) "prior checkout retained" "repo-a"
    (Option.get (Observed.to_option slot)).root

let test_returning_checkout_never_reuses_a_read () =
  let m, initial = pending_repo_a () in
  let refresh, reads = press ~now:t2 (Keymap.Input.Char "r") m in
  let gone, _ = accept_folders refresh reads { folders = []; complete = true } in
  let again, reads = press ~now:t2 (Keymap.Input.Char "r") gone in
  let returned, _ = accept_folders again reads single_folder_wf in
  let replay, _ = accept_folders returned reads { folders = []; complete = true } in
  let opened, current = press ~now:t2 Keymap.Input.Enter replay in
  Alcotest.(check bool) "returning folder has a new read" true
    (repo_a_generation current > repo_a_generation initial);
  let late = answer_repo_a opened initial (Ok (sample_changes ())) in
  Alcotest.(check bool) "pre-removal reply cannot settle new read" true
    (Observed.is_loading (repo_a_slot late));
  let done_ = answer_repo_a late current (Ok (sample_changes ())) in
  Alcotest.(check bool) "new answer arrives" true
    (Observed.is_value (repo_a_slot done_))

let test_changed_branch_retires_cached_and_pending_files () =
  let m, first = pending_repo_a () in
  let shown = answer_repo_a m first (Ok (sample_changes ())) in
  let refresh, reads = press ~now:t2 (Keymap.Input.Char "r") shown in
  let changed, next = accept_folders refresh reads two_folders_wf in
  Alcotest.(check bool) "branch changed on open checkout, files read again" true
    (repo_a_generation next > repo_a_generation reads);
  let late = answer_repo_a changed reads (Ok (sample_changes ())) in
  Alcotest.(check bool) "neither cached nor late files under new branch" true
    (Observed.is_loading (repo_a_slot late));
  let fresh = answer_repo_a late next (Ok (sample_changes ())) in
  Alcotest.(check bool) "reading new branch succeeds" true
    (Observed.is_value (repo_a_slot fresh))

let test_apply_checkouts_prunes_vanished_folder_changes () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let gen_co_1 = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1) in
  let m2, cmds2 =
    step_reply ~now:t1 ~epoch:m1.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co_1; result = Ok single_folder_wf })
      m1
  in
  let gen_ch =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds2)
  in
  let m3, _ =
    step_reply ~now:t1 ~epoch:m2.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_ch;
           result = Ok (sample_changes ());
         })
      m2
  in
  Alcotest.(check bool) "repo-a changes present before checkout disappears" true
    (Option.is_some
       (Observed.to_option
          (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
             m3.keeper_changes)));
  let m_ref, cmds_ref = press ~now:t2 (Keymap.Input.Char "r") m3 in
  let gen_co_2 = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds_ref) in
  let replaced_wf : Wire_keeper_git_changes.work_folders =
    { folders = [ { path = "repo-c"; head = Branch "main" } ]; complete = true }
  in
  let m4, _ =
    step_reply ~now:t2 ~epoch:m_ref.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co_2; result = Ok replaced_wf })
      m_ref
  in
  Alcotest.(check bool) "vanished repo-a pruned from changes map" true
    (Option.is_none
       (Observed.to_option
          (Keeper_changes_store.changes_for ~keeper:"alpha" ~folder:"repo-a"
             m4.keeper_changes)));
  Alcotest.(check bool) "vanished repo-a pruned from opened_folders" false
    (Keeper_changes_store.is_folder_open ~keeper:"alpha" ~folder:"repo-a"
       m4.keeper_changes)

let test_selection_identity_preserved_across_late_changes_and_refresh () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let gen_co = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1) in
  let m_two, _ =
    step_reply ~now:t1 ~epoch:m1.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = gen_co; result = Ok two_folders_wf })
      m1
  in
  (* 1. Open repo-a (loading), move cursor to repo-b (index 1), then receive repo-a's files *)
  let m_open_a, cmds_a = press ~now:t1 Keymap.Input.Enter m_two in
  let gen_a =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_a)
  in
  let m_on_b, _ = press ~now:t1 Keymap.Input.Down m_open_a in
  (match Keeper_changes_store.selected_row ~keeper:"alpha" m_on_b.keeper_changes with
  | Some (Keeper_changes_store.Row_folder { folder = { path = "repo-b"; _ }; _ }) ->
      ()
  | Some _ | None -> Alcotest.fail "expected cursor on repo-b before repo-a reply");
  let m_after_a, _ =
    step_reply ~now:t1 ~epoch:m_on_b.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = gen_a;
           result = Ok (sample_changes ~root:"repo-a" ());
         })
      m_on_b
  in
  (match Keeper_changes_store.selected_row ~keeper:"alpha" m_after_a.keeper_changes with
  | Some (Keeper_changes_store.Row_folder { folder = { path = "repo-b"; _ }; _ }) ->
      ()
  | Some _ | None ->
      Alcotest.fail
        "cursor must stay anchored on repo-b after repo-a inserts rows above it");
  (* Pressing Enter toggles repo-b (does NOT open repo-a's first file!) *)
  let m_enter_b, cmds_b = press ~now:t1 Keymap.Input.Enter m_after_a in
  Alcotest.(check bool) "Enter stays on repo-b and does not open File_inspector"
    true (Option.is_none (Model.active_inspector m_enter_b));
  Alcotest.(check bool) "Enter opened repo-b and fetched its changes" true
    (Option.is_some (find_changes_cmd ~keeper:"alpha" ~folder:"repo-b" cmds_b));

  (* 2. Refresh where an earlier file disappears keeps cursor on selected file,
        and when the selected file disappears falls back to its parent folder row *)
  let two_file_changes : Wire_keeper_git_changes.folder_changes =
    {
      root = "repo-a";
      uncommitted =
        {
          files =
            [
              { path = "repo-a/first.ml"; change = Tracked Modified };
              { path = "repo-a/second.ml"; change = Tracked Added };
            ];
          total = 2;
          withheld = 0;
        };
      committed = Since_unknown;
    }
  in
  let m_s0, cmds_s0 = enter_keeper_files m0 in
  let g_co = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds_s0) in
  let m_s1, cmds_s1 =
    step_reply ~now:t1 ~epoch:m_s0.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = g_co; result = Ok single_folder_wf })
      m_s0
  in
  let g_ch1 =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_s1)
  in
  let m_s2, _ =
    step_reply ~now:t1 ~epoch:m_s1.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = g_ch1;
           result = Ok two_file_changes;
         })
      m_s1
  in
  (* Move cursor: 0 (folder) -> 1 (first.ml) -> 2 (second.ml) *)
  let m_f1, _ = press ~now:t1 Keymap.Input.Down m_s2 in
  let m_f2, _ = press ~now:t1 Keymap.Input.Down m_f1 in
  let m_ref, cmds_ref = press ~now:t2 (Keymap.Input.Char "r") m_f2 in
  let g_ch2 =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_ref)
  in
  let after_first_gone : Wire_keeper_git_changes.folder_changes =
    {
      root = "repo-a";
      uncommitted =
        {
          files = [ { path = "repo-a/second.ml"; change = Tracked Added } ];
          total = 1;
          withheld = 0;
        };
      committed = Since_unknown;
    }
  in
  let m_still_f2, _ =
    step_reply ~now:t2 ~epoch:m_ref.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = g_ch2;
           result = Ok after_first_gone;
         })
      m_ref
  in
  (match
     Keeper_changes_store.selected_row ~keeper:"alpha" m_still_f2.keeper_changes
   with
  | Some
      (Keeper_changes_store.Row_uncommitted_file
         { file = { path = "repo-a/second.ml"; _ }; _ }) ->
      ()
  | Some _ | None ->
      Alcotest.fail "cursor must stay on second.ml when first.ml disappears");
  (* Now refresh so second.ml itself disappears while another file appears -> falls back to folder row *)
  let m_ref2, cmds_ref2 = press ~now:t2 (Keymap.Input.Char "r") m_still_f2 in
  let g_ch3 =
    Option.get (find_changes_cmd ~keeper:"alpha" ~folder:"repo-a" cmds_ref2)
  in
  let after_selected_gone : Wire_keeper_git_changes.folder_changes =
    {
      root = "repo-a";
      uncommitted =
        {
          files = [ { path = "repo-a/other.ml"; change = Tracked Deleted } ];
          total = 1;
          withheld = 0;
        };
      committed = Since_unknown;
    }
  in
  let m_fallback, _ =
    step_reply ~now:t2 ~epoch:m_ref2.epoch
      (Msg.Reply_keeper_git_changes
         {
           keeper = "alpha";
           folder = "repo-a";
           generation = g_ch3;
           result = Ok after_selected_gone;
         })
      m_ref2
  in
  (match
     Keeper_changes_store.selected_row ~keeper:"alpha" m_fallback.keeper_changes
   with
  | Some (Keeper_changes_store.Row_folder { folder = { path = "repo-a"; _ }; _ }) ->
      ()
  | Some _ | None ->
      Alcotest.fail
        "cursor must fall back to parent folder row when selected file disappears");
  (* Also verify Enter on a Deleted file does NOT open File_inspector *)
  let m_on_del, _ = press ~now:t2 Keymap.Input.Down m_fallback in
  let m_after_del_enter, _ = press ~now:t2 Keymap.Input.Enter m_on_del in
  Alcotest.(check bool) "Enter on Deleted file does not open File_inspector" true
    (Option.is_none (Model.active_inspector m_after_del_enter))

let test_empty_checkouts_distinguishes_complete_vs_incomplete () =
  let m0 = initial_keepers () in
  let m1, cmds1 = enter_keeper_files m0 in
  let g1 = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds1) in
  let empty_incomplete : Wire_keeper_git_changes.work_folders =
    { folders = []; complete = false }
  in
  let m_inc, _ =
    step_reply ~now:t1 ~epoch:m1.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = g1; result = Ok empty_incomplete })
      m1
  in
  (match
     Keeper_changes_store.checkouts_view_state ~keeper:"alpha"
       m_inc.keeper_changes
   with
  | Keeper_changes_store.Checkouts_empty_incomplete -> ()
  | Keeper_changes_store.Checkouts_pending
  | Keeper_changes_store.Checkouts_absent
  | Keeper_changes_store.Checkouts_failed _
  | Keeper_changes_store.Checkouts_empty_complete
  | Keeper_changes_store.Checkouts_listed _ ->
      Alcotest.fail "expected Checkouts_empty_incomplete when complete=false");
  let m_ref, cmds_ref = press ~now:t2 (Keymap.Input.Char "r") m_inc in
  let g2 = Option.get (find_checkouts_cmd ~keeper:"alpha" cmds_ref) in
  let empty_complete : Wire_keeper_git_changes.work_folders =
    { folders = []; complete = true }
  in
  let m_comp, _ =
    step_reply ~now:t2 ~epoch:m_ref.epoch
      (Msg.Reply_keeper_git_checkouts
         { keeper = "alpha"; generation = g2; result = Ok empty_complete })
      m_ref
  in
  match
    Keeper_changes_store.checkouts_view_state ~keeper:"alpha"
      m_comp.keeper_changes
  with
  | Keeper_changes_store.Checkouts_empty_complete -> ()
  | Keeper_changes_store.Checkouts_pending
  | Keeper_changes_store.Checkouts_absent
  | Keeper_changes_store.Checkouts_failed _
  | Keeper_changes_store.Checkouts_empty_incomplete
  | Keeper_changes_store.Checkouts_listed _ ->
      Alcotest.fail "expected Checkouts_empty_complete when complete=true"

(* --- Feature 2 behavioral tests --- *)

let test_patchbay_runs_fetch_reserve_and_leave_old_epoch () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
  in
  let m_rt =
    {
      m0 with
      nav = { m0.nav with workspace = Nav.Runtime };
      runtime = Runtime_state.set_tab Nav.Runtime_efficiency_spend m0.runtime;
    }
  in
  (* Step from Efficiency_spend -> ']' (Sub_tab Next) -> Runtime_job_runs *)
  let m1, cmds1 =
    press ~now:t0 (Keymap.Input.Char "]") m_rt
  in
  Alcotest.(check bool) "tab is Runtime_job_runs" true
    (Nav.equal_runtime_tab m1.runtime.active_tab Nav.Runtime_job_runs);
  Alcotest.(check bool) "fetches Get_exact_lane_runs" true
    (has_exact_lane_runs_cmd cmds1);
  Alcotest.(check bool) "fetches Get_patchbay_runs" true
    (has_patchbay_runs_cmd cmds1);
  Alcotest.(check bool) "reserve_first_reads marks patchbay_runs loading" true
    (Observed.is_loading m1.runtime.patchbay_runs);
  (* Epoch change clears loading state cleanly *)
  let m_reset, _ = trigger_epoch_advance ~now:t1 m1 in
  Alcotest.(check bool) "leave_old_epoch clears patchbay_runs loading" false
    (Observed.is_loading m_reset.runtime.patchbay_runs);
  (* Reply settles patchbay_runs *)
  let m_settled, _ =
    step_reply ~now:t1 ~epoch:m1.epoch
      (Msg.Reply_patchbay_runs (Ok sample_patchbay_snapshot))
      m1
  in
  Alcotest.(check int) "one patchbay group settled" 1
    (List.length (Runtime_lane_runs_store.patchbay_groups m_settled.runtime))

let test_patchbay_sse_invalidation () =
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:140 ~rows:40 ()
  in
  let seeded =
    {
      m0 with
      runtime =
        Runtime_lane_runs_store.apply_patchbay_runs ~observed_at:t0
          sample_patchbay_snapshot m0.runtime;
    }
  in
  let sse_patchbay m =
    Update.step ~now:t1 m
      (Msg.Sse_event
         {
           epoch = m.Model.epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 1;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Dataset_changed
                        { dataset = `Patchbay; keeper = None });
               };
         })
  in
  (* On Runtime_job_runs: invalidates and refetches Get_patchbay_runs *)
  let on_runs =
    {
      seeded with
      nav = { seeded.nav with workspace = Nav.Runtime };
      runtime = Runtime_state.set_tab Nav.Runtime_job_runs seeded.runtime;
    }
  in
  let m_runs_after, cmds_runs = sse_patchbay on_runs in
  Alcotest.(check bool) "on Runtime_job_runs marks patchbay_runs stale" true
    (Observed.is_stale m_runs_after.runtime.patchbay_runs);
  Alcotest.(check bool) "on Runtime_job_runs refetches Get_patchbay_runs" true
    (has_patchbay_runs_cmd cmds_runs);

  (* On another workspace: marks stale and emits zero Get_patchbay_runs *)
  let on_knowledge =
    { seeded with nav = { seeded.nav with workspace = Nav.Knowledge } }
  in
  let m_away, cmds_away = sse_patchbay on_knowledge in
  Alcotest.(check bool) "away from Runtime_job_runs marks patchbay_runs stale"
    true (Observed.is_stale m_away.runtime.patchbay_runs);
  Alcotest.(check bool) "away from Runtime_job_runs does not fetch" false
    (has_patchbay_runs_cmd cmds_away);

  (* Navigating back to Runtime_job_runs fetches stale patchbay_runs *)
  let back =
    {
      m_away with
      nav = { m_away.nav with workspace = Nav.Runtime };
      runtime = Runtime_state.set_tab Nav.Runtime_job_runs m_away.runtime;
    }
  in
  Alcotest.(check bool) "returning to Runtime_job_runs refetches stale slot"
    true (has_patchbay_runs_cmd (View_fetches.fetches_for_current_view back))

let test_patchbay_prioritizes_failures_and_reports_overflow () =
  let mk_run ~id ~check status : Wire_patchbay_runs.check_run =
    {
      id;
      check;
      keeper = "alpha";
      task = "task-1";
      runner = "sandbox";
      started_at_unix = 1_700_000_000.0;
      timeout_sec = 60;
      status;
    }
  in
  let idle_group id name : Wire_patchbay_runs.group_runs =
    {
      group_id = id;
      group_name = name;
      check_runs =
        Check_runs_listing { runs = []; unreadable_rows = 0; end_verified = true };
    }
  in
  let stopped_failure_group : Wire_patchbay_runs.group_runs =
    {
      group_id = "grp-stopped";
      group_name = "Stopped Failure";
      check_runs =
        Check_runs_listing
          {
            runs =
              [
                mk_run ~id:"r-stop" ~check:"render"
                  (Ended
                     {
                       ended_at_unix = 1_700_000_050.0;
                       ending = Failed Ending_stopped;
                       failed_steps = [ "render"; "overlap" ];
                       progress = Some Progress_not_shrinking;
                       sentence = Some "did not shrink";
                     });
              ];
            unreadable_rows = 0;
            end_verified = true;
          };
    }
  in
  let unavailable_group : Wire_patchbay_runs.group_runs =
    {
      group_id = "grp-unavail";
      group_name = "Unavailable Group";
      check_runs = Check_runs_unavailable { reason = "record unreadable" };
    }
  in
  let interrupted_group : Wire_patchbay_runs.group_runs =
    {
      group_id = "grp-warn";
      group_name = "Interrupted Group";
      check_runs =
        Check_runs_listing
          {
            runs =
              [
                mk_run ~id:"r-int" ~check:"smoke"
                  (Ended
                     {
                       ended_at_unix = 1_700_000_040.0;
                       ending = No_verdict Ending_interrupted;
                       failed_steps = [];
                       progress = None;
                       sentence = None;
                     });
              ];
            unreadable_rows = 0;
            end_verified = true;
          };
    }
  in
  let running_group : Wire_patchbay_runs.group_runs =
    {
      group_id = "grp-run";
      group_name = "Running Group";
      check_runs =
        Check_runs_listing
          {
            runs =
              [
                mk_run ~id:"r-run" ~check:"unit"
                  (Running { stop_requested_by = None });
              ];
            unreadable_rows = 0;
            end_verified = true;
          };
    }
  in
  (* 3 idle groups arrive BEFORE failures/warnings/running in wire order *)
  let snap : Wire_patchbay_runs.snapshot =
    {
      groups =
        [
          idle_group "grp-idle-1" "Idle 1";
          idle_group "grp-idle-2" "Idle 2";
          idle_group "grp-idle-3" "Idle 3";
          running_group;
          interrupted_group;
          stopped_failure_group;
          unavailable_group;
        ];
    }
  in
  let m0 =
    Model.initial ~auth_session:Rbac.admin_session ~cols:80 ~rows:24 ()
  in
  let rt =
    Runtime_lane_runs_store.apply_patchbay_runs ~observed_at:t0 snap m0.runtime
  in
  let ordered = Runtime_lane_runs_store.patchbay_groups rt in
  let ordered_ids =
    List.map (fun (g : Wire_patchbay_runs.group_runs) -> g.group_id) ordered
  in
  Alcotest.(check (list string))
    "failures and unavailable sort before warnings, running, and idle groups"
    [
      "grp-stopped";
      "grp-unavail";
      "grp-warn";
      "grp-run";
      "grp-idle-1";
      "grp-idle-2";
      "grp-idle-3";
    ]
    ordered_ids;
  (* Tight 80x24 vertical-split height budget (max_lines = 5 -> 4 lines + 1 overflow line):
     both failing/unavailable groups stay visible while remaining groups report exact counts *)
  let win = Runtime_lane_runs_store.patchbay_window ~max_lines:5 ordered in
  let visible_ids =
    List.map
      (function
        | Runtime_lane_runs_store.Patchbay_group_full g -> g.group_id
        | Runtime_lane_runs_store.Patchbay_group_truncated { group; _ } ->
            group.group_id)
      win.visible
  in
  Alcotest.(check (list string))
    "later failures stay visible when earlier idle groups would have filled pane"
    [ "grp-stopped"; "grp-unavail" ]
    visible_ids;
  (match win.overflow with
  | None -> Alcotest.fail "expected explicit overflow summary when groups exceed pane"
  | Some ov ->
      Alcotest.(check int) "hidden_groups" 5 ov.hidden_groups;
      Alcotest.(check int) "hidden_runs" 0 ov.hidden_runs;
      Alcotest.(check int) "hidden_failed" 0 ov.hidden_failed;
      Alcotest.(check int) "hidden_warnings" 1 ov.hidden_warnings;
      Alcotest.(check int) "hidden_running" 1 ov.hidden_running);
  (* Even tighter budget (max_lines = 3 -> 2 lines + 1 overflow):
     grp-stopped fits; grp-unavail is in overflow and hidden_failed = 1 is reported *)
  let tight = Runtime_lane_runs_store.patchbay_window ~max_lines:3 ordered in
  (match tight.overflow with
  | None -> Alcotest.fail "expected overflow summary on max_lines=3"
  | Some ov ->
      Alcotest.(check int) "tight hidden_groups" 6 ov.hidden_groups;
      Alcotest.(check int) "tight hidden_failed names hidden unavailable group"
        1 ov.hidden_failed;
      Alcotest.(check int) "tight hidden_warnings" 1 ov.hidden_warnings;
      Alcotest.(check int) "tight hidden_running" 1 ov.hidden_running);
  (* Single oversized group exceeding max_lines truncates runs and accounts for omitted failures *)
  let big_group : Wire_patchbay_runs.group_runs =
    {
      group_id = "grp-big";
      group_name = "Big Failing";
      check_runs =
        Check_runs_listing
          {
            runs =
              [
                mk_run ~id:"b1" ~check:"c1"
                  (Ended
                     {
                       ended_at_unix = 1_700_000_010.0;
                       ending = Passed;
                       failed_steps = [];
                       progress = None;
                       sentence = None;
                     });
                mk_run ~id:"b2" ~check:"c2"
                  (Ended
                     {
                       ended_at_unix = 1_700_000_020.0;
                       ending = Failed Ending_failed;
                       failed_steps = [ "lint" ];
                       progress = None;
                       sentence = None;
                     });
                mk_run ~id:"b3" ~check:"c3"
                  (Ended
                     {
                       ended_at_unix = 1_700_000_030.0;
                       ending = Failed Ending_stopped;
                       failed_steps = [ "build" ];
                       progress = Some Progress_not_shrinking;
                       sentence = None;
                     });
                mk_run ~id:"b4" ~check:"c4"
                  (Ended
                     {
                       ended_at_unix = 1_700_000_040.0;
                       ending = Failed Ending_timed_out;
                       failed_steps = [];
                       progress = None;
                       sentence = None;
                     });
              ];
            unreadable_rows = 0;
            end_verified = true;
          };
    }
  in
  let trunc =
    Runtime_lane_runs_store.patchbay_window ~max_lines:4 [ big_group; unavailable_group ]
  in
  (match trunc.visible with
  | [ Runtime_lane_runs_store.Patchbay_group_truncated { shown_runs; omitted_runs; _ } ] ->
      Alcotest.(check int) "trunc shows 2 runs in budget=3 (1 hdr + 2 runs)"
        2 (List.length shown_runs);
      Alcotest.(check int) "trunc reports 2 omitted runs" 2 omitted_runs
  | _ -> Alcotest.fail "expected single Patchbay_group_truncated entry");
  match trunc.overflow with
  | None -> Alcotest.fail "expected overflow for truncated big group"
  | Some ov ->
      Alcotest.(check int) "trunc hidden_groups" 1 ov.hidden_groups;
      Alcotest.(check int) "trunc hidden_runs" 2 ov.hidden_runs;
      Alcotest.(check int) "trunc hidden_failed counts 2 omitted failed runs + 1 unavailable group"
        3 ov.hidden_failed

let () =
  Alcotest.run "keeper_changes_and_patchbay_runs"
    [
      ( "keeper_files",
        [
          Alcotest.test_case "reserve, auto-open, and settle" `Quick
            test_keeper_files_reserve_auto_open_and_settle;
          Alcotest.test_case "epoch/target/folder/generation stale-reply guards"
            `Quick test_stale_reply_guards_epoch_target_folder_generation;
          Alcotest.test_case "leave_old_epoch resets keeper_changes" `Quick
            test_leave_old_epoch_resets_keeper_changes;
          Alcotest.test_case "Enter on changed file opens File_inspector" `Quick
            test_enter_on_changed_file_opens_file_inspector;
          Alcotest.test_case "close-before-reply -> reopen has no zombie Loading"
            `Quick test_close_before_reply_reopen_no_zombie_loading;
          Alcotest.test_case "switch alpha->beta->alpha has no zombie Loading"
            `Quick test_switch_keeper_before_reply_return_no_zombie_loading;
          Alcotest.test_case "answer must name the requested folder and settle once"
            `Quick test_checkout_body_and_single_settlement;
          Alcotest.test_case "returning checkout does not reuse an outstanding read"
            `Quick test_returning_checkout_never_reuses_a_read;
          Alcotest.test_case "new branch retires cached and pending files"
            `Quick test_changed_branch_retires_cached_and_pending_files;
          Alcotest.test_case "apply_checkouts prunes vanished folder changes"
            `Quick test_apply_checkouts_prunes_vanished_folder_changes;
          Alcotest.test_case
            "selection identity stays anchored across late changes and refresh"
            `Quick test_selection_identity_preserved_across_late_changes_and_refresh;
          Alcotest.test_case
            "empty checkouts distinguishes complete vs incomplete scan" `Quick
            test_empty_checkouts_distinguishes_complete_vs_incomplete;
        ] );
      ( "patchbay_runs",
        [
          Alcotest.test_case "fetch, reserve_first_reads, and leave_old_epoch"
            `Quick test_patchbay_runs_fetch_reserve_and_leave_old_epoch;
          Alcotest.test_case "SSE patchbay dataset invalidation" `Quick
            test_patchbay_sse_invalidation;
          Alcotest.test_case
            "prioritizes failures before idle groups and accounts for overflow"
            `Quick test_patchbay_prioritizes_failures_and_reports_overflow;
        ] );
    ]
