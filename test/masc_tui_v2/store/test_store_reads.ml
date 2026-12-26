open Masc_tui_core
open Masc_tui_keymap
open Masc_tui_protocol
open Masc_tui_store
open Test_store_fixture

(* 1. Epoch stale-reply rejection *)
let test_epoch_stale_reply_rejection () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let old_epoch = m0.epoch in
  let new_epoch = Epoch.next old_epoch in
  let m1 = { m0 with epoch = new_epoch } in
  (* Late HTTP reply carrying old epoch must be dropped cleanly *)
  let m2, cmds2 =
    Update.step ~now:t1 m1
      (Msg.Http_reply
         {
           epoch = old_epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "stale-k" ]));
         })
  in
  Alcotest.(check bool) "stale HTTP reply dropped" true
    (Option.is_none (Fleet_state.find_keeper ~name:"stale-k" m2.fleet));
  Alcotest.(check int) "stale HTTP emits 0 cmds" 0 (List.length cmds2);
  (* Late SSE delivery carrying old epoch must be dropped *)
  let m3, cmds3 =
    Update.step ~now:t1 m2
      (Msg.Sse_event
         {
           epoch = old_epoch;
           event =
             Msg.Sse_observer_delivery
               {
                 cursor = Some 77;
                 decoded = Wire_observer.Undecodable "late garbage";
               };
         })
  in
  Alcotest.(check int) "stale SSE creates 0 incidents" 0
    (Incidents.count m3.incidents);
  Alcotest.(check bool) "stale SSE keeps cursor None" true
    (Option.is_none m3.freshness.last_observer_cursor);
  Alcotest.(check int) "stale SSE emits 0 cmds" 0 (List.length cmds3);
  (* Current epoch reply is applied *)
  let m4, _ =
    Update.step ~now:t2 m3
      (Msg.Http_reply
         {
           epoch = new_epoch;
           reply = roster_reply (Ok (roster_of [ sample_keeper "live-k" ]));
         })
  in
  Alcotest.(check bool) "current epoch reply applied" true
    (Option.is_some (Fleet_state.find_keeper ~name:"live-k" m4.fleet))

let test_fetch_failure_lands_on_panel_slot () =
  let step_reply r (m : Model.t) =
    fst (Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply = r }))
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let m1 =
    step_reply (Msg.Reply_asks (Error (Msg.Decode_error "asks[0]: drift"))) m0
  in
  (match m1.work.asks with
  | Observed.Failed { retryable; _ } ->
      Alcotest.(check bool) "a decode failure is not retryable" false retryable
  | Observed.Loading _ | Observed.Value _ | Observed.Absent
  | Observed.Unreported ->
      Alcotest.fail "a panel that never loaded shows the fetch failure");
  let m2 = step_reply (Msg.Reply_asks (Ok [])) m1 in
  let m3 =
    step_reply (Msg.Reply_asks (Error (Msg.Transport Health.Timeout))) m2
  in
  match m3.work.asks with
  | Observed.Value { data; _ } as obs ->
      Alcotest.(check int) "a failed refetch keeps the last rows" 0
        (List.length data);
      Alcotest.(check bool) "a failed refetch marks the rows stale" true
        (Observed.is_stale obs)
  | Observed.Loading _ | Observed.Failed _ | Observed.Absent
  | Observed.Unreported ->
      Alcotest.fail "a failed refetch keeps the last good value"

(* A failure that is not retryable is asked again once the question changes.
   New parameters mark it stale, and another keeper has its own slot. *)
let test_failure_is_asked_again_for_a_new_question () =
  (match
     Observed.invalidate
       (Observed.settle
          (Observed.answer_failed (Observed.failure ~reason:"board[0]: drift" ~retryable:false ~at:t0))
          Observed.unreported)
   with
  | Observed.Failed { retryable; reason; _ } ->
      Alcotest.(check bool) "new parameters make the failure retryable" true
        retryable;
      Alcotest.(check string) "the panel keeps the reason" "board[0]: drift"
        reason
  | Observed.Loading _ | Observed.Value _ | Observed.Absent
  | Observed.Unreported ->
      Alcotest.fail "a stale failure stays a failure");
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let failed, _ =
    Update.step ~now:t1 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply =
             Msg.Reply_keeper_sandbox
               {
                 keeper = "alpha";
                 result =
                   Error
                     (Msg.Http_error
                        { status = 400; body = "bad keeper"; api_error = None });
               };
         })
  in
  let beta =
    {
      failed with
      fleet =
        failed.fleet
        |> Fleet_roster.select_keeper "beta"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
      nav =
        {
          failed.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let asks_beta =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_keeper_sandbox { keeper }; _ } ->
            String.equal keeper "beta"
        | Cmd.Http_get _ | Cmd.Batch _ | Cmd.Http_post _ | Cmd.Http_put _ | Cmd.Http_delete _
        | Cmd.Http_post_stream _ | Cmd.Sync_streams _
        | Cmd.Open_keeper_gift_windows _
        | Cmd.Set_bearer_token _ | Cmd.Reset_bearer_token_to_default | Cmd.Update_workspace_guard _ | Cmd.Voice_cmd _
        | Cmd.Copy_clipboard _ | Cmd.Render_memory_diagram _
        | Cmd.Cancel_memory_diagram | Cmd.Hang_up_models | Cmd.Fetch_artifact_and_copy _
        | Cmd.Export_artifact _ | Cmd.Upload_attachment_file _ | Cmd.Paste_clipboard_image _ | Cmd.Fetch_inspector_image _ | Cmd.Export_attachment _ | Cmd.Play_media _ | Cmd.Stop_media_playback | Cmd.Open_memory_postcard _ | Cmd.Open_external_url _
        | Cmd.Open_editor_escape_hatch _ | Cmd.Open_terminal_program _ | Cmd.Start_local_server
        | Cmd.Restart_tui | Cmd.Quit _ ->
            false)
      (Cmd.flatten (View_fetches.fetches_for_current_view beta))
  in
  Alcotest.(check bool) "a keeper's sandbox is asked after another 400" true
    asks_beta

(* Each answer lands in its own target's slot: one keeper's failure or 404
   does not touch another keeper's slot. *)
let test_answers_land_on_their_own_target () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let reply (m : Model.t) r =
    fst (Update.step ~now:t1 m (Msg.Http_reply { epoch = m.epoch; reply = r }))
  in
  let http status = Msg.Http_error { status; body = "x"; api_error = None } in
  let retryable_failure = function
    | Observed.Failed { retryable; _ } -> Some retryable
    | Observed.Value _ | Observed.Loading _ | Observed.Absent
    | Observed.Unreported ->
        None
  in
  let sandbox_error keeper status =
    Msg.Reply_keeper_sandbox { keeper; result = Error (http status) }
  in
  let m1 =
    reply (reply m0 (sandbox_error "alpha" 503)) (sandbox_error "beta" 400)
  in
  Alcotest.(check (option bool)) "alpha keeps its own retryable failure"
    (Some true)
    (retryable_failure
       (Infra_store.keeper_sandbox_for ~keeper:"alpha" m1.infra));
  Alcotest.(check (option bool)) "beta's 400 lands on beta" (Some false)
    (retryable_failure (Infra_store.keeper_sandbox_for ~keeper:"beta" m1.infra));
  let absent =
    reply m1
      (Msg.Reply_keeper_sandbox {
         keeper = "alpha";
         result =
           Ok (Wire_infra.Keeper_sandbox_not_found
                 { keeper = "alpha"; message = "keeper has no telemetry" });
       })
  in
  Alcotest.(check bool) "the named missing answer settles as an empty observation"
    true (Infra_store.keeper_sandbox_for ~keeper:"alpha" absent.infra = Observed.absent);
  let fault = reply m1 (sandbox_error "alpha" 404) in
  Alcotest.(check (option bool)) "generic 404 stays a read failure" (Some false)
    (retryable_failure (Infra_store.keeper_sandbox_for ~keeper:"alpha" fault.infra));
  let on_beta_sandbox =
    {
      m1 with
      fleet =
        m1.fleet
        |> Fleet_roster.select_keeper "beta"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_work_sandbox;
      nav =
        {
          m1.nav with
          workspace = Nav.Keepers;
          zoomed = true;
        };
    }
  in
  let asks_sandbox_of keeper =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_keeper_sandbox { keeper = k }; _ } ->
            String.equal k keeper
        | _ -> false)
      (Cmd.flatten (View_fetches.fetches_for_current_view on_beta_sandbox))
  in
  Alcotest.(check bool) "beta's 400 is not asked again on the next plan" false
    (asks_sandbox_of "beta");
  let internals_error keeper status =
    Msg.Reply_keeper_memory_os_internals { keeper; result = Error (http status) }
  in
  let m2 =
    reply (reply m0 (internals_error "alpha" 503)) (internals_error "beta" 404)
  in
  Alcotest.(check (option bool)) "beta's 404 leaves alpha's internals alone"
    (Some true)
    (retryable_failure
       (Knowledge_memory_store.memory_os_internals_for ~keeper:"alpha" m2.knowledge));
  Alcotest.(check bool) "beta's 404 is Absent on beta" true
    (match
       Knowledge_memory_store.memory_os_internals_for ~keeper:"beta" m2.knowledge
     with
     | Observed.Absent -> true
     | Observed.Value _ | Observed.Loading _ | Observed.Unreported
     | Observed.Failed _ ->
         false)

let test_wrong_keeper_reply_settles_the_requested_slot () =
  let m = Model.initial ~auth_session:Rbac.admin_session () in
  let read = Observed.read ~epoch:m.epoch ~since_ns:t0 ~deadline_ns:t1 in
  let knowledge =
    Knowledge_memory_store.set_keeper_memory_activity ~keeper:"alpha"
      (Observed.reserve read Observed.unreported) m.knowledge
  in
  let activity : Wire_keeper_memory.keeper_memory_activity =
    { keeper = "beta"; limit = 1; journal_lines = 0; undecodable_lines = 0;
      events = []; notes = [] }
  in
  let next, _ =
    Update.step ~now:t1 { m with knowledge }
      (Msg.Http_reply
         { epoch = m.epoch;
           reply = Msg.Reply_keeper_memory_activity
             { keeper = "alpha"; result = Ok activity } })
  in
  let slot keeper =
    Knowledge_memory_store.keeper_memory_activity_for ~keeper next.knowledge
  in
  Alcotest.(check bool) "alpha's read settles as failed" true
    (match slot "alpha" with Observed.Failed _ -> true | _ -> false);
  Alcotest.(check bool) "beta's data is discarded" true
    (slot "beta" = Observed.unreported)

(* A slot nobody has answered waits on the GET the step sent: that GET's
   epoch, send time and deadline. So does a slot holding a failure. *)
let test_first_reads_wait_on_the_get_that_went_out () =
  let refresh (m : Model.t) =
    Update.step ~now:t1 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "refresh";
                 ack_scope = Msg.Ack_refresh_view;
                 for_modal = None;
                 result = Ok ();
               };
         })
  in
  let sent (m : Model.t) cmds req =
    List.mem (Cmd.Http_get { epoch = m.epoch; req }) (Cmd.flatten cmds)
  in
  let waits_on (m : Model.t) req = function
    | Observed.Loading (read : Observed.read) ->
        let expected = Cmd.read_of_get ~epoch:m.epoch ~now:t1 req in
        Epoch.equal read.epoch expected.epoch
        && Clock.Mono.equal read.since_ns expected.since_ns
        && Clock.Mono.equal read.deadline_ns expected.deadline_ns
    | Observed.Value _ | Observed.Unreported | Observed.Absent
    | Observed.Failed _ ->
        false
  in
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let pulse, cmds = refresh m0 in
  Alcotest.(check bool) "Pulse sends the shell and roster reads" true
    (sent pulse cmds Cmd.Get_dashboard_shell
     && sent pulse cmds Cmd.Get_keepers_roster);
  Alcotest.(check bool) "the shell waits on the read that went out" true
    (waits_on pulse Cmd.Get_dashboard_shell pulse.fleet.shell);
  Alcotest.(check bool) "the roster waits on the read that went out" true
    (waits_on pulse Cmd.Get_keepers_roster pulse.fleet.keepers);
  let earlier =
    Observed.reserve
      (Observed.read ~epoch:m0.epoch ~since_ns:t0 ~deadline_ns:t0) Observed.unreported
  in
  let next_epoch = Epoch.next m0.epoch in
  let moved, _ =
    refresh { m0 with epoch = next_epoch; fleet = { m0.fleet with shell = earlier } }
  in
  Alcotest.(check bool) "a read from an earlier epoch gives way to this epoch's"
    true (waits_on moved Cmd.Get_dashboard_shell moved.fleet.shell);
  let failed = Observed.failed ~reason:"HTTP 503" ~retryable:true ~at:t0 in
  let refailed, _ = refresh { m0 with fleet = { m0.fleet with shell = failed } } in
  Alcotest.(check bool) "a failed shell waits on the read that went out"
    true (waits_on refailed Cmd.Get_dashboard_shell refailed.fleet.shell);
  let history_req =
    Cmd.Get_chat_history { keeper = "alpha"; limit = Some 80; cursor = None }
  in
  let chat, chat_cmds = refresh (in_alpha_chat m0) in
  Alcotest.(check bool) "the chat tab sends the first history page" true
    (sent chat chat_cmds history_req);
  Alcotest.(check bool) "a history nobody has read waits on that page" true
    (match Fleet_state.String_map.find_opt "alpha" chat.fleet.chat_histories with
     | Some history -> waits_on chat history_req history
     | None -> false)

(* Goals came back and the executor asks for tasks with a timeout of its own. *)
let test_planning_tasks_wait_on_the_call_that_is_out () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let first = Cmd.read_of_get ~epoch:m0.epoch ~now:t0 Cmd.Get_planning in
  let sent =
    { m0 with work = Work_store.start_planning_tasks ~read:first m0.work }
  in
  let goals, _ =
    Update.step ~now:t2 sent
      (Msg.Http_reply
         { epoch = sent.epoch; reply = Msg.Reply_planning_goals [ sample_goal () ] })
  in
  let tasks_call = Cmd.read_of_get ~epoch:sent.epoch ~now:t2 Cmd.Get_planning in
  Alcotest.(check bool)
    "the tasks read keeps when it began and takes the tasks call's deadline" true
    (match goals.work.planning with
     | Observed.Loading (read : Observed.read) ->
         Epoch.equal read.epoch sent.epoch
         && Clock.Mono.equal read.since_ns t0
         && Clock.Mono.equal read.deadline_ns tasks_call.deadline_ns
     | Observed.Value _ | Observed.Unreported | Observed.Absent
     | Observed.Failed _ ->
         false)

(* A notice during the goals read stays with the tasks call that continues it. *)
let test_planning_tasks_keep_a_notice_from_the_goals_read () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let first = Cmd.read_of_get ~epoch:m0.epoch ~now:t0 Cmd.Get_planning in
  let work = Work_store.start_planning_tasks ~read:first m0.work in
  let noticed = { m0 with work = { work with planning = Observed.invalidate work.planning } } in
  let goals, _ =
    Update.step ~now:t2 noticed
      (Msg.Http_reply
         { epoch = noticed.epoch; reply = Msg.Reply_planning_goals [ sample_goal () ] })
  in
  Alcotest.(check bool) "the tasks call is the same read, invalidated" true
    (match goals.work.planning with
     | Observed.Loading (read : Observed.read) ->
         Clock.Mono.equal read.since_ns t0 && read.invalidated
     | Observed.Value _ | Observed.Unreported | Observed.Absent
     | Observed.Failed _ ->
         false)

(* Queue pages continue one read, so a notice during it reaches the last
   page's answer, and the stale queue is read again. *)
let test_queue_pages_keep_a_notice_from_the_first_page () =
  let model = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let drafts = Drafts.set_active_keeper "alpha" model.drafts in
  let model, _ = Update.execute_action ~now:t0 { model with drafts } Keymap.Open_queue_context in
  let receive model result =
    Update.step ~now:t2 model
      (Msg.Http_reply
         { epoch = model.Model.epoch;
           reply =
             Msg.Reply_chat_queue
               { keeper = "alpha"; requested_at = t1; operations = []; running_batch = None; result } })
    |> fst
  in
  let queue_read (m : Model.t) = (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" m.fleet).read in
  let first = receive model None in
  let queue = Fleet_chat_stream.chat_queue_for ~keeper:"alpha" first.fleet in
  let noticed =
    { first with
      fleet =
        Fleet_chat_stream.set_chat_queue ~keeper:"alpha"
          { queue with read = Observed.invalidate queue.read } first.fleet }
  in
  let second = receive noticed None in
  Alcotest.(check bool) "the next page keeps the notice that came during the read" true
    (match queue_read second with
     | Observed.Loading (read : Observed.read) ->
         Clock.Mono.equal read.since_ns t1 && read.invalidated
     | Observed.Value _ | Observed.Unreported | Observed.Absent
     | Observed.Failed _ ->
         false);
  let last = receive second (Some (Ok ())) in
  Alcotest.(check bool) "the last page lands stale" true (Observed.is_stale (queue_read last));
  Alcotest.(check bool) "the stale queue is read again" true
    (List.exists
       (function
         | Cmd.Http_get { req = Cmd.Get_chat_queue { keeper = "alpha" }; _ } -> true
         | _ -> false)
       (View_fetches.overlay_fetches last))

(* A notice during a paged queue read reaches a failure on a later page too:
   the failure becomes retryable and the queue is read again. Without the
   notice the same failure is final. *)
let test_a_queue_failure_after_a_notice_is_retried () =
  let model = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let drafts = Drafts.set_active_keeper "alpha" model.drafts in
  let model, _ = Update.execute_action ~now:t0 { model with drafts } Keymap.Open_queue_context in
  let receive model result =
    Update.step ~now:t2 model
      (Msg.Http_reply
         { epoch = model.Model.epoch;
           reply =
             Msg.Reply_chat_queue
               { keeper = "alpha"; requested_at = t1; operations = []; running_batch = None; result } })
    |> fst
  in
  let queue_read (m : Model.t) = (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" m.fleet).read in
  let failed_with ~retryable (m : Model.t) =
    match queue_read m with
    | Observed.Failed f -> Bool.equal f.retryable retryable
    | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent -> false
  in
  let asks_again (m : Model.t) =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_chat_queue { keeper = "alpha" }; _ } -> true
        | _ -> false)
      (View_fetches.overlay_fetches m)
  in
  let gone = Some (Error (Msg.Http_error { status = 404; body = "gone"; api_error = None })) in
  let first = receive model None in
  let unnoticed = receive first gone in
  Alcotest.(check bool) "a failure with no notice is final" true
    (failed_with ~retryable:false unnoticed);
  Alcotest.(check bool) "a final failure is not read again" false (asks_again unnoticed);
  let queue = Fleet_chat_stream.chat_queue_for ~keeper:"alpha" first.fleet in
  let noticed =
    { first with
      fleet =
        Fleet_chat_stream.set_chat_queue ~keeper:"alpha"
          { queue with read = Observed.invalidate queue.read } first.fleet }
  in
  let after_notice = receive noticed gone in
  Alcotest.(check bool) "a failure after a notice is retryable" true
    (failed_with ~retryable:true after_notice);
  Alcotest.(check bool) "the queue is read again" true (asks_again after_notice)

(* A reconnect during the harness read reaches the read's failure: the failure
   becomes retryable and the harness is read again. Without it the same
   failure is final. *)
let test_a_harness_failure_after_a_notice_is_retried () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let model =
    { base with
      nav = { base.nav with workspace = Nav.Work };
      work = Work_store.set_tab Nav.Work_harness base.work }
  in
  let receive (m : Model.t) reply =
    Update.step ~now:t2 m (Msg.Http_reply { epoch = m.epoch; reply }) |> fst
  in
  let reading = receive model (Msg.Reply_harness_health_started t1) in
  let forbidden =
    Msg.Reply_harness_health
      (Error (Msg.Http_error { status = 403; body = "forbidden"; api_error = None }))
  in
  let failed_with ~retryable (m : Model.t) =
    match m.work.harness_read with
    | Observed.Failed f -> Bool.equal f.retryable retryable
    | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent -> false
  in
  let asks_again (m : Model.t) =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_harness_health; _ } -> true
        | _ -> false)
      (Cmd.flatten (View_fetches.fetches_for_current_view m))
  in
  Alcotest.(check bool) "the read is out" true (Observed.is_loading reading.work.harness_read);
  let unnoticed = receive reading forbidden in
  Alcotest.(check bool) "a failure with no notice is final" true
    (failed_with ~retryable:false unnoticed);
  Alcotest.(check bool) "a final failure is not read again" false (asks_again unnoticed);
  let noticed = { reading with work = Work_store.mark_stale_all reading.work } in
  let after_notice = receive noticed forbidden in
  Alcotest.(check bool) "a failure after a notice is retryable" true
    (failed_with ~retryable:true after_notice);
  Alcotest.(check bool) "the harness is read again" true (asks_again after_notice)

let test_work_reads_keep_the_named_server_refusal () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let receive (m : Model.t) reply =
    Update.step ~now:t2 m (Msg.Http_reply { epoch = m.epoch; reply })
  in
  let refusal ~status ~code =
    let json = `Assoc [ "error", `String "read not admitted"; "code", `String code ] in
    match Wire_common.decode_api_error json with
    | Ok api_error ->
        Msg.Http_error { status; body = Yojson.Safe.to_string json; api_error = Some api_error }
    | Error detail -> Alcotest.fail detail
  in
  let check_failure ~expected ~request ~retryable (failure : Observed.failure) =
    Alcotest.(check bool) "the reply keeps its server reason and request name" true
      (match failure.server_refusal with
       | Some (cause, name) -> cause = expected && Say.equal name request
       | None -> false);
    Alcotest.(check bool) "the refusal supplies a shared notice" true
      (Option.is_some (Observed.refusal_notice failure));
    Alcotest.(check bool) "the reply keeps its retry policy" retryable failure.retryable
  in
  let check_refusal ~status ~code ~expected ~retryable =
    let err = refusal ~status ~code in
    let receive_verifications (m : Model.t) =
      receive m
        (Msg.Reply_verifications
           { view = m.work.verification_view;
             generation = m.work.verification_generation;
             result = Error err })
      |> fst
    in
    let check_verifications =
      check_failure ~expected ~retryable
        ~request:(Say.make ~ko:"검증 목록 조회" ~en:"Verifications fetch")
    in
    let first = receive_verifications base in
    (match first.work.verifications with
     | Observed.Failed failure -> check_verifications failure
     | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
         Alcotest.fail "expected the refusal on the first verification read");
    let work = Work_store.apply_verifications ~observed_at:t0 [] base.work in
    let retained = receive_verifications { base with work } in
    Alcotest.(check bool) "the refusal leaves the verification rows visible and stale" true
      (Observed.is_stale retained.work.verifications
       && Observed.is_value retained.work.verifications);
    (match retained.work.verification_failure with
     | Some { failure; coverage = None } -> check_verifications failure
     | Some { coverage = Some _; _ } | None ->
         Alcotest.fail "expected a server refusal without new verification coverage");
    let reading, _ = receive base (Msg.Reply_harness_health_started t1) in
    let harness, _ = receive reading (Msg.Reply_harness_health (Error err)) in
    match harness.work.harness_read with
    | Observed.Failed failure ->
        check_failure ~expected ~retryable
          ~request:(Say.make ~ko:"하네스 상태 조회" ~en:"Harness health fetch") failure
    | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent ->
        Alcotest.fail "expected the refusal on the harness read"
  in
  check_refusal ~status:409 ~code:"workspace_precondition_failed"
    ~expected:Observed.Workspace_precondition ~retryable:false;
  check_refusal ~status:503 ~code:"server_booting"
    ~expected:(Observed.Server_starting None) ~retryable:true

(* The same for a board thread read. The comment cursor stays for the read
   that follows a retryable failure. *)
let test_a_board_thread_failure_after_a_notice_is_retried () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let base =
    { base with knowledge = Knowledge_store.set_tab Nav.Knowledge_board base.knowledge }
  in
  let reading, _ = Nav_jump.jump_to_knowledge_thread base "post-x" in
  let reading =
    { reading with
      knowledge = { reading.knowledge with thread_selected_comment = Some "c-1" } }
  in
  let gone (m : Model.t) =
    Update.step ~now:t2 m
      (Msg.Http_reply
         { epoch = m.epoch;
           reply =
             Msg.Reply_board_thread
               { post_id = "post-x";
                 result =
                   Error (Msg.Http_error { status = 404; body = "gone"; api_error = None }) } })
    |> fst
  in
  let failed_with ~retryable (m : Model.t) =
    match m.knowledge.active_thread with
    | Observed.Failed f -> Bool.equal f.retryable retryable
    | Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent -> false
  in
  let asks_again (m : Model.t) =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_board_thread { post_id = "post-x"; _ }; _ } -> true
        | _ -> false)
      (Cmd.flatten (View_fetches.fetches_for_current_view m))
  in
  Alcotest.(check bool) "the read is out" true (Observed.is_loading reading.knowledge.active_thread);
  let unnoticed = gone reading in
  Alcotest.(check bool) "a failure with no notice is final" true
    (failed_with ~retryable:false unnoticed);
  Alcotest.(check bool) "a final failure is not read again" false (asks_again unnoticed);
  let noticed =
    { reading with knowledge = Knowledge_store.mark_stale_all reading.knowledge }
  in
  let after_notice = gone noticed in
  Alcotest.(check bool) "a failure after a notice is retryable" true
    (failed_with ~retryable:true after_notice);
  Alcotest.(check bool) "the thread is read again" true (asks_again after_notice);
  Alcotest.(check (option string)) "a final failure drops the comment cursor" None
    unnoticed.knowledge.thread_selected_comment;
  Alcotest.(check (option string)) "a retried thread keeps the comment cursor" (Some "c-1")
    after_notice.knowledge.thread_selected_comment

(* The same for a chat history's first read, which the step reserves when it
   sends the first page. *)
let test_a_first_chat_history_failure_after_a_notice_is_retried () =
  let refresh (m : Model.t) =
    Update.step ~now:t1 m
      (Msg.Http_reply
         {
           epoch = m.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label = Say.literal "refresh";
                 ack_scope = Msg.Ack_refresh_view;
                 for_modal = None;
                 result = Ok ();
               };
         })
    |> fst
  in
  let gone (m : Model.t) =
    Update.step ~now:t2 m
      (Msg.Http_reply
         { epoch = m.epoch;
           reply =
             Msg.Reply_chat_history
               { keeper = "alpha";
                 result =
                   Error (Msg.Http_error { status = 404; body = "gone"; api_error = None }) } })
    |> fst
  in
  let history (m : Model.t) = Fleet_state.String_map.find_opt "alpha" m.fleet.chat_histories in
  let failed_with ~retryable (m : Model.t) =
    match history m with
    | Some (Observed.Failed f) -> Bool.equal f.retryable retryable
    | Some (Observed.Value _ | Observed.Loading _ | Observed.Unreported | Observed.Absent)
    | None ->
        false
  in
  let asks_again (m : Model.t) =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_chat_history { keeper = "alpha"; cursor = None; _ }; _ } ->
            true
        | _ -> false)
      (Cmd.flatten (View_fetches.fetches_for_current_view m))
  in
  let reading =
    refresh (in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()))
  in
  Alcotest.(check bool) "the first page is out" true
    (match history reading with Some h -> Observed.is_loading h | None -> false);
  let unnoticed = gone reading in
  Alcotest.(check bool) "a failure with no notice is final" true
    (failed_with ~retryable:false unnoticed);
  Alcotest.(check bool) "a final failure is not read again" false (asks_again unnoticed);
  let noticed =
    { reading with fleet = Fleet_transcript_view.mark_chat_history_stale ~keeper:"alpha" reading.fleet }
  in
  let after_notice = gone noticed in
  Alcotest.(check bool) "a failure after a notice is retryable" true
    (failed_with ~retryable:true after_notice);
  Alcotest.(check bool) "the history is read again" true (asks_again after_notice)

let test_first_chat_history_keeps_server_refusal () =
  let keeper = "alpha" in
  let model = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let receive (m : Model.t) err =
    Update.step ~now:t2 m
      (Msg.Http_reply
         { epoch = m.epoch;
           reply = Msg.Reply_chat_history { keeper; result = Error err } })
    |> fst
  in
  let history (m : Model.t) = Fleet_state.String_map.find_opt keeper m.fleet.chat_histories in
  let check_refusal ~status ~code ~cause ~retryable =
    let json = `Assoc [ "error", `String "declined"; "code", `String code ] in
    let api_error =
      match Wire_common.decode_api_error json with
      | Ok api_error -> api_error
      | Error detail -> Alcotest.fail detail
    in
    let err = Msg.Http_error { status; body = Yojson.Safe.to_string json; api_error = Some api_error } in
    (match history (receive model err) with
     | Some (Observed.Failed failure) ->
         Alcotest.(check bool) "the history keeps its retry policy" retryable failure.retryable;
         Alcotest.(check bool) "the history keeps the typed cause" true
           (match failure.server_refusal with
            | Some (held, _) -> held = cause
            | None -> false)
     | Some (Observed.Loading _ | Observed.Value _ | Observed.Absent | Observed.Unreported)
     | None -> Alcotest.fail "expected an initial history refusal");
    let page : Wire_chat_history.chat_history_page =
      { messages = []; has_more = false; next_cursor = None }
    in
    let retained =
      { model with fleet = Fleet_chat_stream.apply_chat_history ~observed_at:t1 ~keeper page model.fleet }
    in
    Alcotest.(check bool) "refresh refusal leaves the retained page and freshness intact" true
      (history retained = history (receive retained err))
  in
  check_refusal ~status:409 ~code:"workspace_precondition_failed"
    ~cause:Observed.Workspace_precondition ~retryable:false;
  check_refusal ~status:503 ~code:"server_booting"
    ~cause:(Observed.Server_starting None) ~retryable:true

(* Two queue reads overlap after a notice. The newer read's first page takes
   the queue and keeps the notice, since the store cannot tell whether it came
   before the newer read went out. The older read's later page is dropped, and
   the newer answer lands stale, so the queue is read once more. *)
let test_a_newer_queue_read_takes_the_queue_between_pages () =
  let model = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let drafts = Drafts.set_active_keeper "alpha" model.drafts in
  let model, _ = Update.execute_action ~now:t0 { model with drafts } Keymap.Open_queue_context in
  let row id : Wire_chat_operations.chat_operation = {
    id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string id);
    state = Keeper_chat_operation.State_name.Queued;
    sequence = 1L; message = Some id; failure_detail = None;
    batch_execution_id = None } in
  let receive ~requested_at id result model =
    Update.step ~now:t2 model
      (Msg.Http_reply
         { epoch = model.Model.epoch;
           reply =
             Msg.Reply_chat_queue
               { keeper = "alpha"; requested_at; operations = [ row id ];
                 running_batch = None; result } })
    |> fst
  in
  let queue (m : Model.t) = Fleet_chat_stream.chat_queue_for ~keeper:"alpha" m.fleet in
  let rows m =
    List.map
      (fun (op : Wire_chat_operations.chat_operation) ->
        Keeper_chat_operation.Operation_id.to_string op.id)
      (queue m).operations
  in
  let older = receive ~requested_at:t1 "older-row" None model in
  let noticed =
    { older with
      fleet =
        Fleet_chat_stream.set_chat_queue ~keeper:"alpha"
          { (queue older) with read = Observed.invalidate (queue older).read } older.fleet }
  in
  let newer = receive ~requested_at:t2 "newer-row" None noticed in
  Alcotest.(check bool) "the newer read's page takes the queue and keeps the notice" true
    (match (queue newer).read with
     | Observed.Loading (read : Observed.read) ->
         Clock.Mono.equal read.since_ns t2 && read.invalidated
     | Observed.Value _ | Observed.Unreported | Observed.Absent
     | Observed.Failed _ ->
         false);
  let late = receive ~requested_at:t1 "older-row" None newer in
  Alcotest.(check (list string)) "the older read's later page is dropped" [ "newer-row" ] (rows late);
  let last = receive ~requested_at:t2 "newer-row" (Some (Ok ())) late in
  Alcotest.(check (list string)) "the newer read's answer stands" [ "newer-row" ] (rows last);
  Alcotest.(check bool) "the newer read's answer lands stale" true
    (Observed.is_stale (queue last).read)

(* A write's ack refreshes the view by force, and the ack does not say which
   answers the write changed: each Work slot the refresh re-reads turns stale
   before its GET goes out. *)
let test_a_write_refresh_turns_the_slots_it_rereads_stale () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let fresh x = Observed.settle (Observed.answer ~observed_at:t0 x) Observed.unreported in
  let gate : Wire_gate.gate_snapshot =
    { generated_at = None; pending = []; pending_error = None; retry_meta = [];
      rules = []; rules_error = None; recent_resolved = []; recent_resolved_error = None;
      recent_resolved_partial = false; hitl = None }
  in
  let all_fresh tab =
    { base with
      nav = { base.nav with workspace = Nav.Work };
      work =
        Work_store.set_tab tab
          { base.work with
            asks = fresh [];
            tool_approvals = fresh [];
            gate_pending = fresh [];
            gate_snapshot = fresh gate;
            planning = fresh ({ goals = []; tasks = [] } : Wire_planning.planning_snapshot);
            planning_goals = fresh [] } }
  in
  let ack m =
    Update.step ~now:t1 m
      (Msg.Http_reply
         { epoch = m.Model.epoch;
           reply =
             Msg.Reply_action_ack
               { label = Say.literal "saved"; ack_scope = Msg.Ack_refresh_view;
                 for_modal = None; result = Ok () } })
  in
  let check_tab label tab =
    let m, cmds = ack (all_fresh tab) in
    let reread =
      List.filter_map
        (function
          | Cmd.Http_get { req = Cmd.Get_asks { keeper = None; include_resolved = false }; _ } ->
              Some ("asks", Observed.is_stale m.work.asks)
          | Cmd.Http_get { req = Cmd.Get_tool_approvals; _ } ->
              Some ("tool approvals", Observed.is_stale m.work.tool_approvals)
          | Cmd.Http_get { req = Cmd.Get_gate_pending; _ } ->
              Some ("gate",
                    Observed.is_stale m.work.gate_pending && Observed.is_stale m.work.gate_snapshot)
          | Cmd.Http_get { req = Cmd.Get_planning; _ } ->
              Some ("planning",
                    Observed.is_stale m.work.planning && Observed.is_stale m.work.planning_goals)
          | _ -> None)
        (Cmd.flatten cmds)
    in
    Alcotest.(check bool) (label ^ ": the refresh re-reads planning") true
      (List.mem_assoc "planning" reread);
    List.iter
      (fun (slot, stale) ->
        Alcotest.(check bool) (Printf.sprintf "%s: %s turns stale" label slot) true stale)
      reread
  in
  check_tab "Work pipeline" Nav.Work_pipeline;
  check_tab "Work inbox" Nav.Work_inbox

(* A refusal a branch used to write straight into the slot still replaces the
   value, so the planner stops asking until a notice or r. A notice during
   the read makes the refusal retryable. Nothing reserves [lane_addon_asks]
   yet, so the test reserves it by hand: it checks the transition the reply
   branch uses, ready for stage 2's reservations. *)
let test_a_refused_read_replaces_the_value_and_keeps_a_notice () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let held =
    { base with
      nav = { base.nav with workspace = Nav.Pulse };
      runtime =
        { base.runtime with
          lane_addon_asks =
            Observed.settle (Observed.answer ~observed_at:t0 []) Observed.unreported } }
  in
  let refuse (m : Model.t) =
    fst
      (Update.step ~now:t1 m
         (Msg.Http_reply
            { epoch = m.epoch;
              reply =
                Msg.Reply_lane_addon_asks
                  (Error (Msg.Http_error { status = 403; body = "no"; api_error = None })) }))
  in
  let asks_again ~force (m : Model.t) =
    List.exists
      (function
        | Cmd.Http_get { req = Cmd.Get_lane_addon_asks { include_resolved = false }; _ } -> true
        | _ -> false)
      (Cmd.flatten (View_fetches.fetches_for_current_view ~force m))
  in
  let failed_with ~retryable = function
    | Observed.Failed f -> Bool.equal f.retryable retryable
    | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported -> false
  in
  let refused = refuse held in
  Alcotest.(check bool) "a refusal replaces the value with a final failure" true
    (failed_with ~retryable:false refused.runtime.lane_addon_asks);
  Alcotest.(check bool) "a final refusal is not asked again" false
    (asks_again ~force:false refused);
  Alcotest.(check bool) "r asks again" true (asks_again ~force:true refused);
  let read =
    Cmd.read_of_get ~epoch:held.epoch ~now:t0
      (Cmd.Get_lane_addon_asks { include_resolved = false })
  in
  let noticed =
    { held with
      runtime =
        { held.runtime with
          lane_addon_asks =
            Observed.invalidate (Observed.reserve read held.runtime.lane_addon_asks) } }
  in
  let refused_after_notice = refuse noticed in
  Alcotest.(check bool) "a refusal after a notice is retryable" true
    (failed_with ~retryable:true refused_after_notice.runtime.lane_addon_asks);
  Alcotest.(check bool) "a retryable refusal is asked again" true
    (asks_again ~force:false refused_after_notice)

let test_a_newer_verification_generation_takes_the_slot () =
  let base = Model.initial ~auth_session:Rbac.admin_session () in
  let m0 =
    { base with
      nav = { base.nav with workspace = Nav.Work };
      work = { base.work with verification_view = `Pending } }
  in
  let backlog_notice ~now (m : Model.t) =
    Update.step ~now m
      (Msg.Sse_event
         { epoch = m.epoch;
           event =
             Msg.Sse_observer_delivery
               { cursor = None;
                 decoded =
                   Wire_observer.Event
                     (Wire_observer.Dataset_changed
                        { dataset = `Backlog; keeper = None }) } })
  in
  let sent (m, cmds) =
    match
      List.find_map
        (function
          | Cmd.Http_get { req = Cmd.Get_verifications { view; generation; _ }; _ } ->
              Some (view, generation)
          | _ -> None)
        (Cmd.flatten cmds)
    with
    | Some request -> (m, request)
    | None -> Alcotest.fail "expected a verification GET"
  in
  let first, _ = sent (backlog_notice ~now:t0 m0) in
  let second, (view, generation) = sent (backlog_notice ~now:t1 first) in
  let snapshot =
    match
      Wire_verification.decode_verification_snapshot
        (empty_verification_page ~awaiting_unresolved_total:0)
    with
    | Ok data -> data
    | Error message -> Alcotest.fail message
  in
  let answered, _ =
    Update.step ~now:t2 second
      (Msg.Http_reply
         { epoch = second.epoch;
           reply = Msg.Reply_verifications { view; generation; result = Ok snapshot } })
  in
  Alcotest.(check bool) "the newer generation's answer lands fresh" true
    (Observed.is_value answered.work.verifications
     && not (Observed.is_stale answered.work.verifications))

(* A goals failure ends the planning read: the tasks call never goes out, so
   the tasks keep their data, turn stale and keep the failure. *)
let test_a_goals_failure_ends_the_planning_read () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let tasks =
    Observed.settle
      (Observed.answer ~observed_at:t0 ({ goals = []; tasks = [] } : Wire_planning.planning_snapshot))
      Observed.unreported
  in
  let read = Cmd.read_of_get ~epoch:m0.epoch ~now:t1 Cmd.Get_planning in
  let reading =
    { m0 with work = Work_store.start_planning_tasks ~read { m0.work with planning = tasks } }
  in
  let failed, _ =
    Update.step ~now:t2 reading
      (Msg.Http_reply
         { epoch = reading.epoch;
           reply =
             Msg.Reply_planning
               (Error
                  (Msg.Planning_goals_failed
                     (Msg.Http_error { status = 503; body = ""; api_error = None }))) })
  in
  Alcotest.(check bool) "the tasks turn stale and the read ends failed" true
    (match failed.work.planning with
     | Observed.Value
         { freshness = Observed.Stale; reading = Observed.Read_failed _; data = _; observed_at = _ } ->
         true
     | Observed.Value _ | Observed.Loading _ | Observed.Absent | Observed.Unreported
     | Observed.Failed _ ->
         false)

(* A notice says the answer a slot holds may no longer stand, so the slot shows
   it stale while the read the notice sends is out, and a reply that never
   comes leaves it for the planner. *)
let test_notices_turn_the_slots_they_reread_stale () =
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let fresh x = Observed.settle (Observed.answer ~observed_at:t0 x) Observed.unreported in
  let gate : Wire_gate.gate_snapshot =
    { generated_at = None; pending = []; pending_error = None; retry_meta = [];
      rules = []; rules_error = None; recent_resolved = []; recent_resolved_error = None;
      recent_resolved_partial = false; hitl = None }
  in
  let all_fresh =
    { m0 with
      work =
        { m0.work with
          asks = fresh [];
          tool_approvals = fresh [];
          gate_pending = fresh [];
          gate_snapshot = fresh gate;
          planning = fresh ({ goals = []; tasks = [] } : Wire_planning.planning_snapshot);
          planning_goals = fresh [] } }
  in
  let notice event =
    Update.step ~now:t1 all_fresh
      (Msg.Sse_event
         { epoch = all_fresh.epoch;
           event =
             Msg.Sse_observer_delivery
               { cursor = Some 1; decoded = Wire_observer.Event event } })
    |> fst
  in
  let input_required =
    Wire_observer.Agent_core
      { kind = Wire_observer.Agent_input_required
                 { elapsed_s = 0.5; request_id = "r1"; question = "Proceed?" };
        agent = Some "beta"; tool = None; task = None; turn = None; tool_use_id = None;
        at_unix = 100.0; run_id = None; execution_id = None }
  in
  let stale label slot_is_stale event =
    Alcotest.(check bool) label true (slot_is_stale (notice event).Model.work)
  in
  let asks (w : Work_store.t) = Observed.is_stale w.asks in
  let gate_slots (w : Work_store.t) =
    Observed.is_stale w.gate_pending && Observed.is_stale w.gate_snapshot
  in
  let planning_slots (w : Work_store.t) =
    Observed.is_stale w.planning && Observed.is_stale w.planning_goals
  in
  stale "asks after Agent_input_required" asks input_required;
  stale "asks after Keeper_asks_changed" asks
    (Wire_observer.Approval_changed (Wire_observer.Keeper_asks_changed { keeper = "alpha" }));
  List.iter
    (fun (label, ev) -> stale label gate_slots (Wire_observer.Approval_changed ev))
    [ ("gate after Approval_queue_changed", Wire_observer.Approval_queue_changed);
      ("gate after Approval_rules_changed", Wire_observer.Approval_rules_changed);
      ("gate after Gate_mode_changed", Wire_observer.Gate_mode_changed) ];
  stale "tool approvals after Tool_approval_waits_changed"
    (fun w -> Observed.is_stale w.tool_approvals)
    (Wire_observer.Approval_changed (Wire_observer.Tool_approval_waits_changed { keeper = "alpha" }));
  stale "planning after Pending_confirms_changed" planning_slots Wire_observer.Pending_confirms_changed;
  stale "planning after Goal_projection_changed" planning_slots Wire_observer.Goal_projection_changed

(* The queue read after run-next overtakes a queue read already out: that
   read's answer, which may hold the old order, does not reach the queue. *)
let test_run_next_overtakes_the_queue_read_out () =
  let m0 = in_alpha_chat (Model.initial ~auth_session:Rbac.admin_session ()) in
  let out = Cmd.read_of_get ~epoch:m0.epoch ~now:t0 (Cmd.Get_chat_queue { keeper = "alpha" }) in
  let queue = Fleet_chat_stream.chat_queue_for ~keeper:"alpha" m0.fleet in
  let reading =
    { m0 with
      fleet =
        Fleet_chat_stream.set_chat_queue ~keeper:"alpha"
          { queue with read = Observed.reserve out queue.read } m0.fleet }
  in
  let moved, cmds =
    Update.step ~now:t2 reading
      (Msg.Http_reply
         { epoch = reading.epoch;
           reply = Msg.Reply_keeper_run_next { keeper = "alpha"; request_id = "req-1"; result = Ok () } })
  in
  Alcotest.(check bool) "run-next reads the queue again" true
    (List.mem
       (Cmd.Http_get { epoch = moved.epoch; req = Cmd.Get_chat_queue { keeper = "alpha" } })
       (Cmd.flatten cmds));
  Alcotest.(check bool) "the queue waits on the read sent after run-next" true
    (match (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" moved.fleet).read with
     | Observed.Loading (read : Observed.read) -> Clock.Mono.equal read.since_ns t2
     | Observed.Value _ | Observed.Unreported | Observed.Absent
     | Observed.Failed _ ->
         false);
  let op : Wire_chat_operations.chat_operation = {
    id = Result.get_ok (Keeper_chat_operation.Operation_id.of_string "old-order");
    state = Keeper_chat_operation.State_name.Queued;
    sequence = 3L; message = Some "old"; failure_detail = None;
    batch_execution_id = None } in
  let late, _ =
    Update.step ~now:t2 moved
      (Msg.Http_reply
         { epoch = moved.epoch;
           reply =
             Msg.Reply_chat_queue
               { keeper = "alpha"; requested_at = t0; operations = [ op ]; running_batch = None;
                 result = Some (Ok ()) } })
  in
  Alcotest.(check int) "the overtaken read's answer leaves the queue as it was" 0
    (List.length (Fleet_chat_stream.chat_queue_for ~keeper:"alpha" late.fleet).operations)

let test_single_slot_dive_error_target_guards () =
  let ws_mismatch_err =
    Msg.Workspace_mismatch
      {
        expected_instance = Some "inst-a";
        observed_instance = Some "inst-b";
        observed_workspace_sha256 = None;
        message = "restarted";
      }
  in
  let err_500 detail =
    Msg.Http_error { status = 500; body = detail; api_error = None }
  in
  let err_403 detail =
    Msg.Http_error { status = 403; body = detail; api_error = None }
  in
  let err_401 detail =
    Msg.Http_error { status = 401; body = detail; api_error = None }
  in
  let is_failed = function
    | Observed.Failed _ -> true
    | Observed.Absent | Observed.Unreported | Observed.Loading _
    | Observed.Value _ ->
        false
  in
  (* (b) Verification_inspector B ignores delayed 401/403/500 Error for A without
     poisoning verification_evidence or verification_evidence_auth_denied,
     still routes Workspace_mismatch, and applies matching B errors. *)
  let m_verif_b =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    {
      base with
      nav =
        {
          base.nav with
          workspace = Nav.Work;
          inspector = Some (Nav.Verification_inspector "verif-B");
        };
    }
  in
  List.iter
    (fun (label, err) ->
      let m_stale, cmds_stale =
        Update.step ~now:t1 m_verif_b
          (Msg.Http_reply
             {
               epoch = m_verif_b.epoch;
               reply =
                 Msg.Reply_verification_evidence
                   { verification_id = "verif-A"; result = Error err };
             })
      in
      Alcotest.(check bool)
        (Printf.sprintf "Verification_inspector B ignores stale verif-A %s (slot intact)"
           label)
        false
        (is_failed m_stale.work.verification_evidence);
      Alcotest.(check bool)
        (Printf.sprintf
           "Verification_inspector B ignores stale verif-A %s (auth_denied stays false)"
           label)
        false m_stale.work.verification_evidence_auth_denied;
      Alcotest.(check int)
        (Printf.sprintf "Verification_inspector B ignores stale verif-A %s (0 cmds)"
           label)
        0
        (List.length (Cmd.flatten cmds_stale)))
    [
      ("403", err_403 "forbidden A");
      ("401", err_401 "unauthorized A");
      ("500", err_500 "server error A");
      ("transport", Msg.Transport (Health.Other_io "timeout A"));
    ];
  let m_v_ws, _ =
    Update.step ~now:t1 m_verif_b
      (Msg.Http_reply
         {
           epoch = m_verif_b.epoch;
           reply =
             Msg.Reply_verification_evidence
               { verification_id = "verif-A"; result = Error ws_mismatch_err };
         })
  in
  Alcotest.(check bool)
    "Verification_inspector B still handles Workspace_mismatch even for verif-A" true
    (not (Epoch.equal m_v_ws.epoch m_verif_b.epoch));
  let m_v_denied, _ =
    Update.step ~now:t1 m_verif_b
      (Msg.Http_reply
         {
           epoch = m_verif_b.epoch;
           reply =
             Msg.Reply_verification_evidence
               {
                 verification_id = "verif-B";
                 result = Error (err_403 "forbidden B");
               };
         })
  in
  Alcotest.(check bool)
    "Verification_inspector B matching 403 sets verification_evidence_auth_denied"
    true m_v_denied.work.verification_evidence_auth_denied;
  Alcotest.(check bool)
    "Verification_inspector B matching 403 marks verification_evidence Failed" true
    (is_failed m_v_denied.work.verification_evidence);
  let m_v_500, _ =
    Update.step ~now:t1 m_verif_b
      (Msg.Http_reply
         {
           epoch = m_verif_b.epoch;
           reply =
             Msg.Reply_verification_evidence
               {
                 verification_id = "verif-B";
                 result = Error (err_500 "server error B");
               };
         })
  in
  Alcotest.(check bool)
    "Verification_inspector B matching 500 marks verification_evidence Failed" true
    (is_failed m_v_500.work.verification_evidence);
  Alcotest.(check bool)
    "Verification_inspector B matching 500 leaves auth_denied false" false
    m_v_500.work.verification_evidence_auth_denied;
  (* (c) Keepers > Trace (Trace_runtime) B ignores delayed Error for A, accepts B. *)
  let m_trace_b =
    let base = Model.initial ~auth_session:Rbac.admin_session () in
    {
      base with
      fleet =
        base.fleet
        |> Fleet_roster.select_keeper "beta"
        |> Fleet_roster.set_keeper_dive_tab Nav.Keeper_trace;
      keeper_context =
        Keeper_context_store.set_trace_section ~keeper:"beta"
          Keeper_context_store.Trace_runtime base.keeper_context;
      nav = { base.nav with workspace = Nav.Keepers; zoomed = true };
    }
  in
  let m_t_stale, _ =
    Update.step ~now:t1 m_trace_b
      (Msg.Http_reply
         {
           epoch = m_trace_b.epoch;
           reply =
             Msg.Reply_keeper_runtime_trace
               { keeper = "alpha"; result = Error (err_500 "stale alpha") };
         })
  in
  Alcotest.(check bool)
    "Trace_runtime beta ignores stale alpha Error" false
    (is_failed m_t_stale.infra.runtime_trace);
  let m_t_match, _ =
    Update.step ~now:t1 m_trace_b
      (Msg.Http_reply
         {
           epoch = m_trace_b.epoch;
           reply =
             Msg.Reply_keeper_runtime_trace
               { keeper = "beta"; result = Error (err_500 "beta boom") };
         })
  in
  Alcotest.(check bool)
    "Trace_runtime beta records matching beta Error" true
    (is_failed m_t_match.infra.runtime_trace)

let test_timeout_detail_retryable_and_update_parity () =
  let cases =
    [
      (Health.Timeout_connect, Some 5.0, Some "/api/v1/dashboard/tools");
      (Health.Timeout_connect_cooldown, Some 5.0, Some "/api/v1/infra/sandboxes");
      (Health.Timeout_response, Some 30.0, Some "/api/v1/dashboard/tools");
      (Health.Timeout_stream_header, Some 45.0, Some "/api/v1/keepers/chat/stream");
      (Health.Timeout_stream_idle, Some 120.0, Some "/mcp");
    ]
  in
  Alcotest.(check bool) "legacy Timeout retryable" true
    (Msg.http_error_retryable (Msg.Transport Health.Timeout));
  List.iter
    (fun (phase, after_sec, path) ->
      let err =
        Msg.Transport (Health.Timeout_detail { phase; after_sec; path })
      in
      Alcotest.(check bool) "Timeout_detail is retryable" true
        (Msg.http_error_retryable err))
    cases;
  (* Update.ml: Server_health_result treats Timeout_detail identically to Timeout
     (does not mark server_offline or trigger Start_local_server, records incident) *)
  let m0 = Model.initial ~auth_session:Rbac.admin_session () in
  let td_err =
    Msg.Transport
      (Health.Timeout_detail
         {
           phase = Health.Timeout_response;
           after_sec = Some 12.0;
           path = Some "/health";
         })
  in
  let m_health, health_cmds =
    Update.step ~now:t0 m0
      (Msg.Server_health_result { epoch = m0.epoch; result = Error (Msg.startup_probe_error td_err) })
  in
  Alcotest.(check bool) "health Timeout_detail does not mark server_offline"
    false m_health.freshness.server_offline;
  Alcotest.(check int) "health Timeout_detail emits no autostart cmd" 0
    (List.length health_cmds);
  Alcotest.(check int) "health Timeout_detail records 1 incident" 1
    (List.length m_health.incidents.entries);
  let inc = List.hd m_health.incidents.entries in
  Alcotest.(check string) "health incident detail preserves phase/sec/path"
    "Response timed out (12.0s · /health)" inc.detail;
  (* Msg.http_error_summary & http_error_detail scrub secrets and preserve UTF-8 *)
  let synth_bearer = "Bearer " ^ "tok_" ^ "secret1234567890abcdef" in
  let secret_err =
    Msg.Http_error
      {
        status = 502;
        body = Printf.sprintf "{\"error\":\"upstream %s %s\"}" synth_bearer (String.make 70 'a');
        api_error = None;
      }
  in
  let summary_en = Say.resolve Say.Lang_en (Msg.http_error_summary secret_err) in
  let detail_s = Msg.http_error_detail secret_err in
  let contains_sub ~needle ~haystack =
    let n = String.length needle and h = String.length haystack in
    if n = 0 then true
    else if n > h then false
    else
      let rec loop i =
        if i > h - n then false
        else if String.equal (String.sub haystack i n) needle then true
        else loop (i + 1)
      in
      loop 0
  in
  Alcotest.(check bool) "http_error_summary scrubs bearer secret" false
    (contains_sub ~needle:"secret1234567890abcdef" ~haystack:summary_en);
  Alcotest.(check bool) "http_error_detail scrubs bearer secret" false
    (contains_sub ~needle:"secret1234567890abcdef" ~haystack:detail_s);
  let long_reason = String.concat " " (List.init 60 (Printf.sprintf "table%d")) in
  Alcotest.(check string) "http_error_detail gives the whole reason of an answer without a code"
    ("HTTP 400: " ^ long_reason)
    (Msg.http_error_detail
       (Msg.Http_error
          {
            status = 400;
            body =
              Yojson.Safe.to_string
                (`Assoc [ ("ok", `Bool false); ("error", `String long_reason) ]);
            api_error = None;
          }));
  let utf8_body = String.concat "" (List.init 120 (fun _ -> "한글")) in
  let utf8_detail =
    Msg.http_error_detail
      (Msg.Http_error { status = 500; body = utf8_body; api_error = None })
  in
  Alcotest.(check bool) "http_error_detail produces valid UTF-8 on multibyte truncation" true
    (String.is_valid_utf_8 utf8_detail);

  (* Update_http.ml: Reply_action_ack uses Msg.http_error_summary for Timeout_detail
     (identical to Health.Timeout, distinct from Health.Other_io which shows label) *)
  let action_err =
    Msg.Transport
      (Health.Timeout_detail
         {
           phase = Health.Timeout_response;
           after_sec = Some 30.0;
           path = Some "/api/v1/infra/sandboxes/probe";
         })
  in
  let m_ack, _ =
    Update.step ~now:t1 m0
      (Msg.Http_reply
         {
           epoch = m0.epoch;
           reply =
             Msg.Reply_action_ack
               {
                 label =
                   Say.make ~ko:"샌드박스 프로브 요청됨"
                     ~en:"Sandbox probe requested";
                 ack_scope = Msg.Ack_refresh_view;
                 for_modal = None;
                 result = Error action_err;
               };
         })
  in
  (match m_ack.toast with
  | None -> Alcotest.fail "expected error toast on Reply_action_ack Timeout_detail"
  | Some _ -> ())

let suites =
  [ ( "failed_and_moot_answers"
    , [ Alcotest.test_case "Timeout_detail KO/EN formatting, retryable & Update/Update_http parity"
            `Quick test_timeout_detail_retryable_and_update_parity
      ; Alcotest.test_case "stale reply rejection" `Quick
            test_epoch_stale_reply_rejection
      ; Alcotest.test_case "A failed fetch lands on the panel slot, keeping the last value"
            `Quick test_fetch_failure_lands_on_panel_slot
      ; Alcotest.test_case "A failure is asked again for new parameters or another keeper"
            `Quick test_failure_is_asked_again_for_a_new_question
      ; Alcotest.test_case "An answer lands on its own target's slot"
            `Quick test_answers_land_on_their_own_target
      ; Alcotest.test_case "A reply for another keeper settles the requested slot"
            `Quick test_wrong_keeper_reply_settles_the_requested_slot
      ; Alcotest.test_case
            "Single-slot dive Error replies honor active target ID guard except Workspace_mismatch"
            `Quick test_single_slot_dive_error_target_guards
      ] )
  ; ( "reads_out_and_notices"
    , [ Alcotest.test_case "A first read waits on the GET that went out"
            `Quick test_first_reads_wait_on_the_get_that_went_out
      ; Alcotest.test_case "Planning tasks wait on the call that is out"
            `Quick test_planning_tasks_wait_on_the_call_that_is_out
      ; Alcotest.test_case "Planning tasks keep a notice from the goals read"
            `Quick test_planning_tasks_keep_a_notice_from_the_goals_read
      ; Alcotest.test_case "Queue pages keep a notice from the first page"
            `Quick test_queue_pages_keep_a_notice_from_the_first_page
      ; Alcotest.test_case "A queue failure after a notice is retried"
            `Quick test_a_queue_failure_after_a_notice_is_retried
      ; Alcotest.test_case "A harness failure after a notice is retried"
            `Quick test_a_harness_failure_after_a_notice_is_retried
      ; Alcotest.test_case "Work reads keep the named server refusal"
            `Quick test_work_reads_keep_the_named_server_refusal
      ; Alcotest.test_case "A board thread failure after a notice is retried"
            `Quick test_a_board_thread_failure_after_a_notice_is_retried
      ; Alcotest.test_case "A first chat history failure after a notice is retried"
            `Quick test_a_first_chat_history_failure_after_a_notice_is_retried
      ; Alcotest.test_case "First chat history keeps a typed server refusal"
            `Quick test_first_chat_history_keeps_server_refusal
      ; Alcotest.test_case "Run-next overtakes the queue read out"
            `Quick test_run_next_overtakes_the_queue_read_out
      ; Alcotest.test_case "A newer queue read takes the queue between pages"
            `Quick test_a_newer_queue_read_takes_the_queue_between_pages
      ; Alcotest.test_case "Notices turn the slots they re-read stale"
            `Quick test_notices_turn_the_slots_they_reread_stale
      ; Alcotest.test_case "A newer verification generation takes the slot"
            `Quick test_a_newer_verification_generation_takes_the_slot
      ; Alcotest.test_case "A write refresh turns the slots it re-reads stale"
            `Quick test_a_write_refresh_turns_the_slots_it_rereads_stale
      ; Alcotest.test_case "A refused read replaces the value and keeps a notice"
            `Quick test_a_refused_read_replaces_the_value_and_keeps_a_notice
      ; Alcotest.test_case "A goals failure ends the planning read"
            `Quick test_a_goals_failure_ends_the_planning_read
      ] )
  ]
