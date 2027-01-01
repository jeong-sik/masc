open Alcotest
open Schedule_domain
open Schedule_store
open Test_schedule_store_fixture

let test_change_observer_runs_after_unlock_and_skips_noops () =
  with_workspace @@ fun config ->
  let observed = ref [] in
  let initial_version = (read_state config).version in
  Fun.protect
    ~finally:(fun () -> install_change_observer (fun ~base_path:_ -> ()))
    (fun () ->
      install_change_observer (fun ~base_path ->
        check string "workspace is retained" config.Workspace_utils.base_path base_path;
        (* Deliberately re-enter in this test to prove the store lock was released. *)
        with_ledger_lock config (fun () ->
          let snapshot = read_state config in
          observed := snapshot.version :: !observed));
      let request = make_request () in
      ignore (insert_ok config request);
      check_error "duplicate" Schedule_already_exists
        (insert_request config ~runner_tick_sec request);
      ignore (store_ok "quiet tick" (refresh_due config ~now:150.0));
      let pruned_state, count = store_ok "empty prune" (prune_completed ~scope:All_terminal config) in
      check int "no schedules pruned" 0 count.pruned_count;
      check int "no wake records pruned" 0 count.pruned_wake_count;
      check int "empty prune does not write" (initial_version + 1) pruned_state.version;
      check (list int) "only the insert notified" [ initial_version + 1 ]
        (List.rev !observed);
      ignore (store_ok "due tick" (refresh_due config ~now:201.0));
      ignore (store_ok "cancel" (cancel_request config ~schedule_id:request.schedule_id));
      check (list int) "each publication is visible after unlocking"
        [ initial_version + 1; initial_version + 2; initial_version + 3 ]
        (List.rev !observed))
;;

let test_change_observer_preserves_caller_cancellation () =
  with_workspace @@ fun config ->
  Fun.protect
    ~finally:(fun () -> install_change_observer (fun ~base_path:_ -> ()))
    (fun () ->
      install_change_observer (fun ~base_path:_ -> raise (Eio.Cancel.Cancelled Exit));
      ignore (insert_ok config (make_request ~schedule_id:"callback-cancel" ()));
      check bool "callback-only cancellation preserves the committed request" true
        (Option.is_some (get_schedule config ~schedule_id:"callback-cancel"));
      let reason = Failure "caller cancelled" in
      (match Eio.Cancel.sub (fun context ->
         install_change_observer (fun ~base_path:_ ->
           Eio.Cancel.cancel context reason;
           raise (Eio.Cancel.Cancelled Exit));
         ignore (insert_ok config (make_request ~schedule_id:"caller-cancel" ()))) with
       | () -> fail "caller cancellation did not propagate"
       | exception Eio.Cancel.Cancelled actual when actual == reason -> ()
       | exception exn -> fail ("unexpected cancellation: " ^ Printexc.to_string exn));
      check bool "caller cancellation occurred after publication" true
        (Option.is_some (get_schedule config ~schedule_id:"caller-cancel")))
;;

let test_insert_persists_and_bumps_version () =
  with_workspace
  @@ fun config ->
  let before = read_state config in
  let req = make_request () in
  (match insert_request config ~runner_tick_sec req with
   | Ok _ -> ()
   | Error err -> fail (store_error_to_string err));
  let after = read_state config in
  check int "version bumped" (before.version + 1) after.version;
  check int "one schedule" 1 (List.length after.schedules);
  check_status "stored scheduled" Scheduled (List.hd after.schedules).status
;;

let test_duplicate_insert_rejected_without_bump () =
  with_workspace
  @@ fun config ->
  let req = make_request () in
  ignore (insert_ok config req);
  let before = read_state config in
  check_error "duplicate" Schedule_already_exists (insert_request config ~runner_tick_sec req);
  let after = read_state config in
  check int "version unchanged" before.version after.version
;;

let test_update_replaces_active_definition_with_fresh_instance () =
  with_workspace
  @@ fun config ->
  let original = make_request ~schedule_id:"modify-1" () in
  ignore (insert_ok config original);
  let replacement =
    { (make_request ~schedule_id:original.schedule_id ()) with due_at = 350.0 }
  in
  let before = read_state config in
  let updated = store_ok "update" (update_request config ~authority:Operator_authority ~runner_tick_sec ~now:100.0 replacement) in
  let after = read_state config in
  check string "stable public id" original.schedule_id updated.schedule_id;
  check bool "fresh instance" false
    (String.equal original.schedule_instance_id updated.schedule_instance_id);
  check (float 0.0) "new due time" 350.0 updated.due_at;
  check_status "replacement starts scheduled" Scheduled updated.status;
  check int "one atomic version bump" (before.version + 1) after.version;
  check int "still one schedule" 1 (List.length after.schedules)
;;

let test_replace_only_the_upcoming_occurrence () =
  with_workspace @@ fun config ->
  let original = make_request ~recurrence:(Interval { interval_sec = 60 }) () in
  ignore (insert_ok config original);
  let schedule_id = original.schedule_id in
  let proposed = make_request ~schedule_id ~recurrence:(Interval { interval_sec = 120 }) () in
  let update ~expected_due_at ~locked_at ~due_at =
    let timing_update = Replace_upcoming { expected_due_at; clock = (fun () -> locked_at) } in
    update_request config ~authority:Operator_authority ~runner_tick_sec ~now:100.
      ~expected_instance_id:original.schedule_instance_id ~timing_update { proposed with due_at }
  in
  let unchanged label ~locked_at ~due_at =
    let before = read_state config in
    let changed = update ~expected_due_at:original.due_at ~locked_at ~due_at in
    check bool label true (Result.is_error changed);
    check int "no ledger write" before.version (read_state config).version
  in
  unchanged "the proposed first run passed while waiting" ~locked_at:151. ~due_at:150.;
  unchanged "the runner has not yet marked the stored occurrence due"
    ~locked_at:original.due_at ~due_at:400.;
  ignore (store_ok "mark due" (refresh_due config ~now:201.));
  unchanged "an occurrence waiting for delivery" ~locked_at:201. ~due_at:400.;
  let first = store_ok "first start" (start_request config ~now:202. ~schedule_id) in
  let next = store_ok "first accepted" (accept_running config ~now:203. ~attempt:first.attempt ()) in
  check string "same registration" original.schedule_instance_id next.schedule_instance_id;
  unchanged "the registration holds a different occurrence" ~locked_at:204. ~due_at:400.;
  let saved = store_ok "a fresh comparison can still be saved"
      (update ~expected_due_at:next.due_at ~locked_at:204. ~due_at:400.) in
  check (float 0.) "the next due time changes" 400. saved.due_at
;;

let test_update_accepts_due_but_refuses_terminal_definition () =
  with_workspace
  @@ fun config ->
  let due = make_request ~schedule_id:"modify-due" () in
  ignore (insert_ok config due);
  ignore (store_ok "refresh due" (refresh_due config ~now:201.0));
  let replacement = make_request ~schedule_id:due.schedule_id () in
  ignore (store_ok "replace due" (update_request config ~authority:Operator_authority ~runner_tick_sec ~now:201.0 replacement));
  ignore (store_ok "cancel replacement" (cancel_request config ~schedule_id:due.schedule_id));
  let before = read_state config in
  (match update_request config ~authority:Operator_authority ~runner_tick_sec ~now:201.0 (make_request ~schedule_id:due.schedule_id ()) with
   | Error (Transition_refused { schedule_id; current; attempted; last_wake }) ->
     check string "the refusal names the schedule" due.schedule_id schedule_id;
     check_status "the refusal reads the stored status" Cancelled current;
     check string "the refusal names the transition" "modify"
       (attempted_transition_to_string attempted);
     check bool "a schedule that never woke has no last wake" true
       (Option.is_none last_wake)
   | Ok _ -> fail "terminal update must be refused"
   | Error err -> fail (store_error_to_string err));
  check int "refusal does not bump" before.version (read_state config).version
;;

(* [Schedule_domain.modify_allowed] is the one written rule for which rows
   accept a modify; the TUI asks it before opening the editor. This pins that
   the store's own answer is that function for every status the contract
   names, so the two cannot drift apart again. *)
let every_status = [ Scheduled; Due; Running; Succeeded; Failed; Cancelled; Expired ]

let test_update_refuses_exactly_where_modify_allowed_says_no () =
  check (list string) "the list names every status the contract has"
    (List.sort compare Schedule_contract_values.schedule_status_strings)
    (List.sort compare (List.map schedule_status_to_string every_status));
  with_workspace
  @@ fun config ->
  let id_of status = "modify-" ^ schedule_status_to_string status in
  List.iter
    (fun status -> ignore (insert_ok config (make_request ~schedule_id:(id_of status) ())))
    every_status;
  let state = read_state config in
  let status_for schedule_id =
    List.find (fun status -> String.equal (id_of status) schedule_id) every_status
  in
  let state_json : Yojson.Safe.t =
    `Assoc
      [ "version", `Int state.version
      ; "updated_at", `Float state.updated_at
      ; ( "schedules"
        , `List
            (List.map
               (fun (request : schedule_request) ->
                  schedule_request_to_yojson
                    { request with status = status_for request.schedule_id })
               state.schedules) )
      ; "wakes", `List []
      ]
  in
  Workspace_core.write_text config (schedules_path config) (Yojson.Safe.to_string state_json);
  List.iter
    (fun status ->
       let label = schedule_status_to_string status in
       match
         ( modify_allowed status
         , update_request config ~authority:Operator_authority ~runner_tick_sec ~now:100.0 (make_request ~schedule_id:(id_of status) ()) )
       with
       | true, Ok _ -> ()
       | false, Error (Transition_refused { current; _ }) ->
         check_status (label ^ ": the refusal reads the stored status") status current
       | true, Error err ->
         fail (label ^ ": modify_allowed says yes, store said " ^ store_error_to_string err)
       | false, Ok _ -> fail (label ^ ": modify_allowed says no, store modified it")
       | false, Error err ->
         fail (label ^ ": expected Transition_refused, got " ^ store_error_to_string err))
    every_status
;;

(* The TUI's edit form sends a due row's due time back as it read it, and a
   Keeper editing only the message does the same: that is not a new due time,
   and refusing it would make a due row uneditable. Moving the due time
   behind the clock is a new one, and it would fire at once. *)
let test_update_refuses_only_a_changed_due_time_behind_the_clock () =
  with_workspace
  @@ fun config ->
  let original = make_request ~schedule_id:"modify-past" () in
  ignore (insert_ok config original);
  let unchanged = make_request ~schedule_id:original.schedule_id () in
  ignore
    (store_ok "the stored due time sent back is accepted"
       (update_request config ~authority:Operator_authority ~runner_tick_sec ~now:500.0 unchanged));
  let moved = { (make_request ~schedule_id:original.schedule_id ()) with due_at = 150.0 } in
  let before = read_state config in
  (match update_request config ~authority:Operator_authority ~runner_tick_sec ~now:500.9 moved with
   | Error (Changed_due_already_past { schedule_id; stored_due_at; due_at; now }) ->
     check string "the refusal names the schedule" original.schedule_id schedule_id;
     check (float 0.0) "the stored due time" 200.0 stored_due_at;
     check (float 0.0) "the refused due time" 150.0 due_at;
     check (float 0.0) "now is the whole second compared" 500.0 now
   | Ok _ -> fail "a due time moved into the past was accepted"
   | Error err -> fail (store_error_to_string err));
  check int "refusal does not bump" before.version (read_state config).version;
  let future = { (make_request ~schedule_id:original.schedule_id ()) with due_at = 900.0 } in
  ignore
    (store_ok "a due time moved into the future is accepted"
       (update_request config ~authority:Operator_authority ~runner_tick_sec ~now:500.0 future))
;;

(* A caller that read a row and builds its replacement from it names the
   instance it read. The store checks that under the lock that guards the
   write, so an edit landing between the read and the write is not
   overwritten. *)
let test_update_conditional_on_the_instance_it_was_built_from () =
  with_workspace
  @@ fun config ->
  let original = insert_ok config (make_request ~schedule_id:"conditional" ()) in
  let replacement () = make_request ~schedule_id:original.schedule_id () in
  let update ?expected_instance_id () =
    update_request
      config
      ~authority:Operator_authority
      ~runner_tick_sec
      ~now:100.0
      ?expected_instance_id
      (replacement ())
  in
  let first =
    store_ok
      "the instance that was read"
      (update ~expected_instance_id:original.schedule_instance_id ())
  in
  check
    bool
    "a new instance"
    false
    (String.equal original.schedule_instance_id first.schedule_instance_id);
  let before = read_state config in
  (match update ~expected_instance_id:original.schedule_instance_id () with
   | Error (Stale_instance { schedule_id; expected; found }) ->
     check string "the schedule" original.schedule_id schedule_id;
     check string "the instance the update was built from" original.schedule_instance_id expected;
     check string "the instance stored now" first.schedule_instance_id found
   | Ok _ -> fail "an update built from a replaced instance was accepted"
   | Error err -> fail (store_error_to_string err));
  check int "the refusal does not bump" before.version (read_state config).version;
  ignore (store_ok "without a condition" (update ()))
;;

(* The instance id is compared after the authority, so a caller that may not
   change the row is told it may not, and is not told which instance is stored. *)
let test_a_stale_instance_is_not_revealed_to_a_caller_without_authority () =
  with_workspace
  @@ fun config ->
  let original = insert_ok config (make_request ~schedule_id:"not-yours" ()) in
  let stranger =
    Named_authority { name = "stranger"; wake_keeper_name = (fun _ -> None) }
  in
  match
    update_request
      config
      ~authority:stranger
      ~runner_tick_sec
      ~now:100.0
      ~expected_instance_id:"an-instance-nobody-stored"
      (make_request ~schedule_id:original.schedule_id ())
  with
  | Error (Not_schedule_owner { caller; schedule_id; _ }) ->
    check string "the refused caller" "stranger" caller;
    check string "the schedule" original.schedule_id schedule_id
  | Error (Stale_instance _) -> fail "the stored instance was revealed to a caller without authority"
  | Error err -> fail (store_error_to_string err)
  | Ok _ -> fail "a caller without authority replaced the schedule"
;;

(* A running schedule with no running wake is one of two facts: the wake was
   never written, or it already finished. The second means the delivery
   happened, so the error carries that wake. *)
let test_running_wake_missing_says_whether_the_wake_finished () =
  with_workspace
  @@ fun config ->
  let settled = make_request ~schedule_id:"running-settled" () in
  let absent = make_request ~schedule_id:"running-absent" () in
  ignore (insert_ok config settled);
  ignore (insert_ok config absent);
  ignore (store_ok "refresh" (refresh_due config ~now:201.0));
  let settled_dispatch = store_ok "start settled"
      (start_request config ~now:202.0 ~schedule_id:settled.schedule_id) in
  let absent_dispatch = store_ok "start absent"
      (start_request config ~now:202.0 ~schedule_id:absent.schedule_id) in
  let state = read_state config in
  let wakes =
    List.filter_map
      (fun (wake : Schedule_domain.wake_record) ->
         if String.equal wake.schedule_id absent.schedule_id
         then None
         else if String.equal wake.schedule_id settled.schedule_id
         then Some { wake with status = Wake_succeeded; finished_at = Some 203.0 }
         else Some wake)
      state.wakes
  in
  let state_json : Yojson.Safe.t =
    `Assoc
      [ "version", `Int state.version
      ; "updated_at", `Float state.updated_at
      ; ( "schedules"
        , `List (List.map Schedule_domain.schedule_request_to_yojson state.schedules) )
      ; "wakes", `List (List.map Schedule_domain.wake_record_to_yojson wakes)
      ]
  in
  Workspace_core.write_text config (schedules_path config) (Yojson.Safe.to_string state_json);
  (match fail_running config ~now:204.0 ~attempt:settled_dispatch.attempt
      ~failure_scope:Schedule_failure ~error:"x" with
   | Error (Running_wake_settled { schedule_id; wake }) ->
     check string "settled names the schedule" settled.schedule_id schedule_id;
     check string "settled carries the finished wake" "succeeded"
       (Schedule_domain.wake_status_to_string wake.status)
   | Ok _ -> fail "a running schedule without a running wake was failed"
   | Error err -> fail (store_error_to_string err));
  (match fail_running config ~now:204.0 ~attempt:absent_dispatch.attempt
      ~failure_scope:Schedule_failure ~error:"x" with
   | Error (Running_wake_absent { schedule_id }) ->
     check string "absent names the schedule" absent.schedule_id schedule_id
   | Ok _ -> fail "a running schedule without any wake was failed"
   | Error err -> fail (store_error_to_string err));
  match cancel_matching config ~should_cancel:(fun _ -> true) with
  | Error (Transition_refused { current = Running; attempted; _ }) ->
    check string "retiring a consumer is its own attempted transition"
      "cancel_for_consumer_retirement"
      (attempted_transition_to_string attempted)
  | Ok () -> fail "cancel_matching cancelled around a running schedule"
  | Error err -> fail (store_error_to_string err)
;;

(* A recurring request keeps its instance id across occurrences, so the
   ledger holds the finished wakes of occurrences already delivered. A running
   occurrence whose own wake is missing is absent, not settled by an older
   occurrence's wake. *)
let test_a_recurring_occurrence_is_not_settled_by_an_earlier_wake () =
  with_workspace
  @@ fun config ->
  let request =
    make_request ~schedule_id:"recurring-missing"
      ~recurrence:(Interval { interval_sec = 60 }) ()
  in
  ignore (insert_ok config request);
  let schedule_id = request.schedule_id in
  ignore (store_ok "first refresh" (refresh_due config ~now:201.0));
  let first = store_ok "first start" (start_request config ~now:202.0 ~schedule_id) in
  let advanced = store_ok "first accept" (accept_running config ~now:203.0 ~attempt:first.attempt ()) in
  let second_due = advanced.due_at +. 1.0 in
  ignore (store_ok "second refresh" (refresh_due config ~now:second_due));
  let second = store_ok "second start" (start_request config ~now:second_due ~schedule_id) in
  let state = read_state config in
  let wakes =
    List.filter
      (fun (wake : Schedule_domain.wake_record) ->
         not
           (String.equal wake.schedule_id schedule_id
            && Float.equal wake.due_at advanced.due_at))
      state.wakes
  in
  check int "the earlier occurrence's wake stays" 1
    (List.length
       (List.filter
          (fun (wake : Schedule_domain.wake_record) ->
             String.equal wake.schedule_id schedule_id)
          wakes));
  let state_json : Yojson.Safe.t =
    `Assoc
      [ "version", `Int state.version
      ; "updated_at", `Float state.updated_at
      ; ( "schedules"
        , `List (List.map Schedule_domain.schedule_request_to_yojson state.schedules) )
      ; "wakes", `List (List.map Schedule_domain.wake_record_to_yojson wakes)
      ]
  in
  Workspace_core.write_text config (schedules_path config) (Yojson.Safe.to_string state_json);
  match fail_running config ~now:(second_due +. 1.0) ~attempt:second.attempt
      ~failure_scope:Occurrence_failure ~error:"x" with
  | Error (Running_wake_absent { schedule_id = refused }) ->
    check string "absent names the schedule" schedule_id refused
  | Error (Running_wake_settled _) ->
    fail "an earlier occurrence's wake was read as this occurrence's"
  | Ok _ -> fail "a running occurrence without its wake was failed"
  | Error err -> fail (store_error_to_string err)
;;

let test_update_requires_an_existing_schedule () =
  with_workspace
  @@ fun config ->
  check_error "missing update" Schedule_not_found
    (update_request config ~authority:Operator_authority ~runner_tick_sec ~now:100.0 (make_request ~schedule_id:"missing" ()))
;;

let test_recovers_from_last_good () =
  with_workspace
  @@ fun config ->
  let req = make_request () in
  ignore (insert_ok config req);
  Workspace_core.write_text config (schedules_path config) "{not json";
  let recovered = read_state config in
  check int "recovered schedule" 1 (List.length recovered.schedules)
;;

let test_change_observer_revalidates_after_attempted_write_failure () =
  with_workspace @@ fun config ->
  ignore (insert_ok config (make_request ~schedule_id:"before-failure" ()));
  let ledger = Workspace_core.read_json config (schedules_path config) in
  Workspace_core.write_text config (schedules_path config)
    (Yojson.Safe.pretty_to_string (with_due_at (`Float Float.infinity) ledger));
  let notifications = ref 0 in
  Fun.protect
    ~finally:(fun () -> install_change_observer (fun ~base_path:_ -> ()))
    (fun () ->
      install_change_observer (fun ~base_path:_ -> incr notifications);
      (match insert_request config ~runner_tick_sec (make_request ~schedule_id:"fails" ()) with
       | Error (Persistence_failed _) -> ()
       | Error err -> fail ("expected Persistence_failed, got: " ^ store_error_to_string err)
       | Ok _ -> fail "the invalid ledger unexpectedly encoded");
      check int "a failed attempted publication requests revalidation" 1 !notifications)
;;

(* A full worker fixes the old append's first suspension at encoding. The
   filesystem backend remains real; only the Fs_compat directory checks use
   their existing synchronous fallback during the two forks. *)
let test_concurrent_notes_keep_both_accepted_appends () =
  Eio_main.run @@ fun env ->
  let previous_fs = Fs_compat.get_fs_opt () in
  let restore_fs () =
    match previous_fs with
    | None -> Fs_compat.clear_fs ()
    | Some fs -> Fs_compat.set_fs fs
  in
  Fun.protect ~finally:restore_fs @@ fun () ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio.Switch.run @@ fun sw ->
  let dir = Filename.temp_dir "schedule_note_overlap" "" in
  Eio.Switch.on_release sw (fun () -> Masc_test_deps.cleanup_test_workspace dir);
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
  @@ fun () ->
  let config = Workspace_core.default_config dir in
  (match config.Workspace_utils.backend with
   | Workspace_utils.FileSystem _ -> ()
   | Workspace_utils.Memory _ -> fail "expected the actual filesystem backend");
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  let request = make_request ~schedule_id:"note-overlap" () in
  ignore (insert_ok config request);
  let append body now =
    append_note config ~schedule_id:request.schedule_id
      ~author_id:"operator" ~author_kind:Human_operator ~body ~now
  in
  ignore (store_ok "seed note" (append "seed" 101.0));
  let before = read_state config in
  check bool "the exact ledger is warm" true (read_state config == before);
  let pool = Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env) in
  let previous_pool = Domain_pool_ref.get () in
  Fun.protect
    ~finally:(fun () ->
      match previous_pool with
      | None -> Domain_pool_ref.clear_for_tests ()
      | Some previous -> Domain_pool_ref.set previous)
  @@ fun () ->
  Domain_pool_ref.set pool;
  Eio.Switch.run @@ fun jobs_sw ->
  let occupied, occupied_u = Eio.Promise.create () in
  let release, release_u = Eio.Promise.create () in
  let release_worker () =
    match Eio.Promise.peek release with
    | None -> Eio.Promise.resolve release_u ()
    | Some () -> ()
  in
  let blocker =
    Domain_pool.submit_cpu_async ~name:__FUNCTION__ ~sw:jobs_sw pool (fun () ->
      Eio.Promise.resolve occupied_u ();
      Eio.Promise.await release)
  in
  Fun.protect ~finally:release_worker @@ fun () ->
  Eio.Promise.await occupied;
  let first, second =
    Fun.protect
      ~finally:(fun () -> Fs_compat.set_fs (Eio.Stdenv.fs env))
      (fun () ->
        Fs_compat.clear_fs ();
        let first = Eio.Fiber.fork_promise ~sw:jobs_sw (fun () -> append "first" 102.0) in
        let second = Eio.Fiber.fork_promise ~sw:jobs_sw (fun () -> append "second" 103.0) in
        first, second)
  in
  check bool "first cannot publish while encode is blocked" true
    (Option.is_none (Eio.Promise.peek first));
  check bool "second cannot publish while encode is blocked" true
    (Option.is_none (Eio.Promise.peek second));
  release_worker ();
  Eio.Promise.await_exn blocker;
  let first_note, first_count = store_ok "first append" (Eio.Promise.await_exn first) in
  let second_note, second_count = store_ok "second append" (Eio.Promise.await_exn second) in
  let after = read_state config in
  check (list string) "both accepted notes survive with the earlier note"
    [ "seed"; "first"; "second" ]
    (List.map (fun (note : schedule_note) -> note.body)
       (read_notes_for_schedule config ~schedule_id:request.schedule_id));
  check bool "accepted appends receive distinct identities" false
    (String.equal first_note.note_id second_note.note_id);
  check (list int) "counts describe successive committed appends" [ 2; 3 ]
    (List.sort Int.compare [ first_count; second_count ]);
  check int "note appends leave the ledger revision alone" before.version after.version
;;

let test_notes_follow_edits_but_never_a_new_schedule () =
  with_workspace @@ fun config ->
  let schedule_id = "kept-notes" in
  let original = insert_ok config (make_request ~schedule_id ()) in
  let append ~expected_instance_id body =
    append_note ~expected_instance_id config ~schedule_id
      ~author_id:"operator" ~author_kind:Human_operator ~body ~now:125.0
  in
  let read request =
    match read_notes_for_request_result config request with
    | Ok notes -> Option.map (List.map (fun (note : schedule_note) -> note.body)) notes
    | Error (Corrupt_notes_ledger error) -> fail (read_error_to_string error)
    | Error (Corrupt_notes_log detail) -> fail detail
  in
  ignore (store_ok "original note" (append ~expected_instance_id:original.schedule_instance_id "why"));
  let edited =
    store_ok "edit the same schedule"
      (update_request config ~authority:Operator_authority ~runner_tick_sec ~now:130.0
         (make_request ~schedule_id ()))
  in
  check (option (list string)) "a replaced definition no longer grants a read" None (read original);
  (match append ~expected_instance_id:original.schedule_instance_id "too late" with
   | Error (Stale_instance _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "the replaced instance accepted a note");
  check (option (list string)) "a fresh read keeps the earlier history" (Some ["why"]) (read edited);
  ignore (store_ok "cancel" (cancel_request config ~schedule_id));
  let _, count = store_ok "terminal note"
    (append ~expected_instance_id:edited.schedule_instance_id "cancelled") in
  check int "terminal rows also have a history" 2 count;
  let disposable = insert_ok config (make_request ~schedule_id:"no-notes" ()) in
  ignore (store_ok "cancel another" (cancel_request config ~schedule_id:disposable.schedule_id));
  ignore (store_ok "prune" (prune_completed ~scope:All_terminal config));
  check (option (list string)) "a pruned row no longer grants a read" None (read edited);
  let before = (read_state config).version in
  (match insert_request config ~runner_tick_sec (make_request ~schedule_id ()) with
   | Error Schedule_already_exists -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "another schedule inherited an earlier history");
  check int "refusal did not publish a row" before (read_state config).version;
  check (list string) "retained notes stay intact" [ "why"; "cancelled" ]
    (read_notes_for_schedule config ~schedule_id |> List.map (fun (note : schedule_note) -> note.body));
  let reused = insert_ok config (make_request ~schedule_id:disposable.schedule_id ()) in
  check (option (list string)) "an unreserved ID still works" (Some []) (read reused)
;;

let test_notes_require_their_authority () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ~schedule_id:"noted" ()) in
  let path = schedule_notes_path config in
  ignore (store_ok "seed" (append_note config ~schedule_id:request.schedule_id
    ~author_id:"operator" ~author_kind:Human_operator ~body:"original" ~now:103.0));
  let original = Fs_compat.load_file path in
  Workspace_core.write_text config path "bad note\n";
  (match insert_request config ~runner_tick_sec (make_request ~schedule_id:"new" ()) with
   | Error (Persistence_failed _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "an unreadable log did not establish that the ID was free");
  check bool "unconfirmed ID was not published" true
    (Option.is_none (get_schedule config ~schedule_id:"new"));
  Workspace_core.write_text config path original;
  Workspace_core.write_text config (schedules_path config) "{broken";
  (match read_state_observed config with
   | Ok (_, Recovery_mirror _) -> ()
   | Ok (_, (Primary_ledger | Uninitialized)) -> fail "expected a recovered schedule"
   | Error error -> fail (read_error_to_string error));
  match read_notes_for_request_result config request with
  | Ok None -> ()
  | Ok (Some _) -> fail "a mirror cannot confirm the current Keeper"
  | Error (Corrupt_notes_ledger error) -> fail (read_error_to_string error)
  | Error (Corrupt_notes_log detail) -> fail detail
;;

let test_note_read_failure_is_not_schedule_absence () =
  with_workspace @@ fun config ->
  let request = make_request ~schedule_id:"note-corruption" () in
  ignore (insert_ok config request);
  corrupt_both config;
  let primary_before = Workspace_core.read_text config (schedules_path config) in
  let mirror_before = Workspace_core.read_text config (schedules_recovery_path config) in
  (match append_note config ~schedule_id:request.schedule_id
           ~author_id:"operator" ~author_kind:Human_operator ~body:"keep evidence" ~now:102.0 with
   | Error (Corrupt_ledger _) -> ()
   | Error err -> fail ("expected Corrupt_ledger, got: " ^ store_error_to_string err)
   | Ok _ -> fail "note append accepted an unreadable ledger");
  check string "primary evidence stays" primary_before
    (Workspace_core.read_text config (schedules_path config));
  check string "mirror evidence stays" mirror_before
    (Workspace_core.read_text config (schedules_recovery_path config))
;;

let test_unchanged_calendar_survives_missing_zone () =
  with_workspace @@ fun config ->
  let initial = insert_ok config (make_request ()) in
  let state = read_state config in
  let recurrence = Daily { hour = 9; minute = 0; second = 0; timezone = "Missing/Zone" } in
  (* A previous host knew this region. The current one can still read
     and edit the message, but must not schedule a new time in it. *)
  let stored = { initial with recurrence; due_at = initial.due_at +. 0.5 } in
  write_attempt_fixture config
    { state with schedules = [stored]; version = state.version + 1 };
  let payload = `Assoc ["kind", `String "consumer.note";
                        "body", `Assoc ["text", `String "change the message"]] in
  let update ?(due_at = stored.due_at +. 60.) timing_update =
    Schedule_service.update config ~authority:Operator_authority ~now:100. ~runner_tick_sec
      ~schedule_id:stored.schedule_id ~requested_at:stored.requested_at
      ~requested_by:stored.requested_by ~scheduled_by:stored.scheduled_by
      ~due_at ~source:stored.source ~payload ~recurrence ~timing_update ()
  in
  let edited = match update Keep_timing with
    | Ok row -> row
    | Error error -> fail (Schedule_service.service_error_to_string error)
  in
  check (float 0.) "the saved instant is unchanged" stored.due_at edited.due_at;
  check bool "the saved zone is unchanged" true (edited.recurrence = stored.recurrence);
  check bool "the new content is stored" true (payload_to_yojson edited.payload = payload);
  let echo due_at =
    match update ~due_at Keep_recurrence with
    | Ok row ->
      check bool "an echoed time keeps the stored zone" true (row.recurrence = recurrence);
      row
    | Error error -> fail (Schedule_service.service_error_to_string error)
  in
  ignore (echo stored.due_at);
  let echoed = echo (Float.floor stored.due_at) in
  (match update ~due_at:echoed.due_at Replace_timing with
   | Error (Schedule_service.Store_error (Invalid_timing _)) -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error)
   | Ok _ -> fail "accepted an explicit new rule with a missing zone");
  (match update Keep_recurrence with
   | Error (Schedule_service.Store_error (Invalid_timing _)) -> ()
   | Error error -> fail (Schedule_service.service_error_to_string error)
   | Ok _ -> fail "moved a schedule in a missing zone");
  check string "the refused edit did not replace the content" echoed.schedule_instance_id
    (current_candidate config ~schedule_id:stored.schedule_id).schedule_instance_id
;;

let test_due_edit_checks_the_current_calendar () =
  with_workspace @@ fun config ->
  let observed = insert_ok config (make_request ()) in
  let update timing_update request =
    update_request config ~authority:Operator_authority ~now:100. ~runner_tick_sec ~timing_update request
  in
  (* The first editor proposes an instant for a one-shot. Before that
     write, a second editor changes the schedule to a daily wake. *)
  let proposal = { (make_request ()) with due_at = max_unix_seconds -. 1. } in
  check bool "the instant works for a one-shot" true (Result.is_ok (validate_new_timing proposal));
  let recurrence = Daily { hour = 9; minute = 0; second = 0; timezone = "UTC" } in
  let latest = store_ok "change recurrence" (update Replace_timing (make_request ~recurrence ())) in
  (match update Keep_recurrence proposal with
   | Error (Invalid_timing _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "accepted a daily wake with no later occurrence");
  check string "the valid calendar was not replaced" latest.schedule_instance_id
    (current_candidate config ~schedule_id:observed.schedule_id).schedule_instance_id
;;

let suites =
  [ ( "definitions"
    , [ test_case "change observer runs after unlock and skips noops" `Quick
            test_change_observer_runs_after_unlock_and_skips_noops
      ; test_case "a message edit keeps a temporarily unavailable calendar" `Quick
            test_unchanged_calendar_survives_missing_zone
      ; test_case "a due-only edit checks the calendar under the ledger lock" `Quick
            test_due_edit_checks_the_current_calendar
      ; test_case "change observer preserves caller cancellation" `Quick
            test_change_observer_preserves_caller_cancellation
      ; test_case "change observer revalidates after attempted write failure" `Quick
            test_change_observer_revalidates_after_attempted_write_failure
      ; test_case "concurrent notes retain accepted appends" `Quick
            test_concurrent_notes_keep_both_accepted_appends
      ; test_case "only edits carry schedule notes forward" `Quick
            test_notes_follow_edits_but_never_a_new_schedule
      ; test_case "unreadable history and a lagging mirror cannot grant ownership" `Quick
            test_notes_require_their_authority
      ; test_case "note read failure differs from absence" `Quick
            test_note_read_failure_is_not_schedule_absence
      ; test_case "insert persists and bumps version" `Quick
            test_insert_persists_and_bumps_version
      ; test_case "duplicate insert rejected without bump" `Quick
            test_duplicate_insert_rejected_without_bump
      ; test_case "update replaces active definition with fresh instance" `Quick
            test_update_replaces_active_definition_with_fresh_instance
      ; test_case "replace only the upcoming occurrence seen before the ledger lock" `Quick
            test_replace_only_the_upcoming_occurrence
      ; test_case "update accepts due and refuses terminal" `Quick
            test_update_accepts_due_but_refuses_terminal_definition
      ; test_case "update refuses exactly where modify_allowed says no" `Quick
            test_update_refuses_exactly_where_modify_allowed_says_no
      ; test_case "update requires existing schedule" `Quick
            test_update_requires_an_existing_schedule
      ; test_case "update refuses only a changed due time behind the clock" `Quick
            test_update_refuses_only_a_changed_due_time_behind_the_clock
      ; test_case "update is conditional on the instance it was built from" `Quick
            test_update_conditional_on_the_instance_it_was_built_from
      ; test_case "a stale instance is not revealed without authority" `Quick
            test_a_stale_instance_is_not_revealed_to_a_caller_without_authority
      ; test_case "running wake missing says whether the wake finished" `Quick
            test_running_wake_missing_says_whether_the_wake_finished
      ; test_case "a recurring occurrence is not settled by an earlier wake" `Quick
            test_a_recurring_occurrence_is_not_settled_by_an_earlier_wake
      ; test_case "corrupt primary recovers from last-good" `Quick
            test_recovers_from_last_good
      ] )
  ]
