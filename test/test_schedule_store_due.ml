open Alcotest
open Schedule_domain
open Schedule_store
open Test_schedule_store_fixture

let json = testable Yojson.Safe.pp Yojson.Safe.equal

let find_wake_for_occurrence
      state
      ~schedule_instance_id
      ~schedule_id
      ~due_at
      ~payload_digest
  =
  List.find_opt
    (fun (wake : wake_record) ->
       String.equal wake.schedule_instance_id schedule_instance_id
       && String.equal wake.schedule_id schedule_id
       && Float.equal wake.due_at due_at
       && String.equal wake.payload_digest payload_digest)
    state.wakes
;;

let test_cancel_matching_withdrawal_respects_running_and_failure () =
  with_workspace
  @@ fun config ->
  let running_req = insert_ok config (make_request ~schedule_id:"cm-running" ()) in
  let scheduled_req = insert_ok config (make_request ~schedule_id:"cm-scheduled" ()) in
  ignore (store_ok "due" (refresh_due config ~now:201.0));
  ignore (store_ok "start" (start_request config ~now:202.0 ~schedule_id:running_req.schedule_id));
  let withdrawn_calls = ref 0 in
  (match
     cancel_matching
       ~withdraw_queued_wakes:(fun _ ->
         incr withdrawn_calls;
         Ok ())
       config
       ~should_cancel:(fun _ -> true)
   with
   | Error (Transition_refused { current = Running; _ }) ->
     check int "withdrawal is skipped when a matching schedule is running" 0 !withdrawn_calls
   | Ok () -> fail "cancel_matching cancelled while a schedule was running"
   | Error err -> fail (store_error_to_string err));
  (match
     cancel_matching
       ~withdraw_queued_wakes:(fun matched ->
         incr withdrawn_calls;
         check int "only the matched scheduled row is passed" 1 (List.length matched);
         Error "queue unavailable")
       config
       ~should_cancel:(fun req -> String.equal req.schedule_id scheduled_req.schedule_id)
   with
   | Error (Persistence_failed detail) ->
     check bool "withdrawal error propagates" true (String.length detail > 0);
     check int "withdrawal ran once" 1 !withdrawn_calls;
     (match get_schedule config ~schedule_id:scheduled_req.schedule_id with
      | Some row -> check_status "failed withdrawal keeps schedule due" Due row.status
      | None -> fail "schedule disappeared after failed withdrawal")
   | Ok () -> fail "cancel_matching succeeded despite withdrawal failure"
   | Error err -> fail (store_error_to_string err))
;;

let test_store_rejects_non_scheduled_initial_status () =
  with_workspace
  @@ fun config ->
  let req = { (make_request ()) with status = Due } in
  match insert_request config ~runner_tick_sec req with
  | Ok _ -> fail "expected invalid initial status"
  | Error (Invalid_initial_status _) -> ()
  | Error err -> fail (store_error_to_string err)
;;

let test_cancel_request_marks_cancelled () =
  with_workspace
  @@ fun config ->
  let req = make_request ~schedule_id:"cancel-1" () in
  ignore (insert_ok config req);
  (match cancel_request config ~schedule_id:req.schedule_id with
   | Ok updated -> check_status "cancelled status" Cancelled updated.status
   | Error err -> fail (store_error_to_string err));
  match get_schedule config ~schedule_id:req.schedule_id with
  | Some stored -> check_status "stored cancelled" Cancelled stored.status
  | None -> fail "schedule missing"
;;

(* Hand-built requests can bypass [create_request]. Check both the timing
   rejection and the writer's last check for rows the reader cannot load. *)
let test_a_request_the_reader_would_refuse_is_not_written () =
  with_workspace
  @@ fun config ->
  let readable = insert_ok config (make_request ~schedule_id:"readable" ()) in
  let before = Workspace_core.read_text config (schedules_path config) in
  let scheduled = make_request ~schedule_id:"unreadable" () in
  let blank_zone =
    { scheduled with
      recurrence = Daily { hour = 9; minute = 0; second = 0; timezone = "\001" }
    }
  in
  (match insert_request config ~runner_tick_sec blank_zone with
   | Error (Invalid_timing _) -> ()
   | Error err -> fail (store_error_to_string err)
   | Ok _ -> fail "a timezone that becomes blank in the ledger was accepted");
  check string "invalid timing leaves the ledger alone" before
    (Workspace_core.read_text config (schedules_path config));
  (* The writer reads a row back when it had to change a character in it. *)
  let unreadable =
    { scheduled with
      requested_by = human ~display_name:"\001" "requester"
    ; cancelled_at = Some scheduled.requested_at
    }
  in
  (match insert_request config ~runner_tick_sec unreadable with
   | Error (Persistence_failed _) -> ()
   | Error err -> fail (store_error_to_string err)
   | Ok _ -> fail "a request the ledger cannot give back was accepted");
  check string "ledger is unchanged" before
    (Workspace_core.read_text config (schedules_path config));
  check_status "the other schedule still loads" Scheduled
    (current_candidate config ~schedule_id:readable.schedule_id).status
;;

(* A withdrawn wake does not come back, so a reason that the ledger would keep
   as blank is refused before the queued wakes are touched. *)
let test_a_reason_blank_in_the_ledger_withdraws_no_wake () =
  with_workspace
  @@ fun config ->
  let req = insert_ok config (make_request ~schedule_id:"cancel-unreadable" ()) in
  let withdrawals = ref 0 in
  (match
     Schedule_service.cancel
       config
       ~authority:Operator_authority
       ~schedule_id:req.schedule_id
       ~cancelled_by:(human "operator")
       ~reason:"\001"
       ~withdraw_queued_wakes:(fun _request _cancellation ->
         incr withdrawals;
         Ok ())
   with
   | Error (Schedule_service.Invalid_request _) -> ()
   | Error err -> fail (Schedule_service.service_error_to_string err)
   | Ok _ -> fail "a cancellation without a readable reason was accepted");
  check int "no queued wake was withdrawn" 0 !withdrawals;
  check_status "still scheduled" Scheduled
    (current_candidate config ~schedule_id:req.schedule_id).status
;;

(* task-370 follow-up: the durable store previously treated [Wake_running]
   rows of a Running schedule as terminal-toward-prune once the schedule
   itself became Cancelled or any non-{Scheduled,Due,Running} status, so
   they could not be settled by the runner that owned them. The repair
   in [prune_wakes] now asks the live schedule set whether the wake still
   has a runner that can settle it; this regression pins both directions:
   a Running schedule's in-flight wake is kept live, and a Due-only
   schedule's cancel still leaves the (empty) wake list clean. *)
let test_running_wake_is_settleable_so_prune_keeps_it () =
  with_workspace
  @@ fun config ->
  let req = make_request ~schedule_id:"running-stale" () in
  ignore (insert_ok config req);
  (match refresh_due config ~now:201.0 with
   | Ok _ -> ()
   | Error err -> fail (store_error_to_string err));
  (match start_request config ~now:202.0 ~schedule_id:req.schedule_id with
   | Ok _ -> ()
   | Error err -> fail (store_error_to_string err));
  let after_start = read_state config in
  let running_count =
    List.length
      (List.filter
         (fun (w : Schedule_domain.wake_record) ->
            String.equal w.schedule_id req.schedule_id
            && Schedule_domain.(match w.status with Wake_running -> true | _ -> false))
         after_start.wakes)
  in
  check int "running wake present" 1 running_count;
  (* Trying to cancel a Running schedule must refuse -- a runner owns the
     wake, and the store must not orphan it under the runner. *)
  (match cancel_request config ~schedule_id:req.schedule_id with
   | Error
       (Transition_refused
          { current = Running
          ; attempted = Cancel_schedule
          ; last_wake = Some { status = Wake_running; _ }
          ; schedule_id = _
          }) -> ()
   | Ok _ -> fail "cancel of Running schedule must be refused"
   | Error err -> fail (store_error_to_string err));
  let after_cancel_refused = read_state config in
  let still_running =
    List.exists
      (fun (w : Schedule_domain.wake_record) ->
         String.equal w.schedule_id req.schedule_id
         && Schedule_domain.(match w.status with Wake_running -> true | _ -> false))
      after_cancel_refused.wakes
  in
  check bool "running wake survived refused cancel" true still_running
;;

(* Disposition of legacy in-flight rows (task-1198): the live cancel paths
   never meet a [Wake_running] row, because a Running schedule refuses
   cancel in both [cancel_request] and [cancel_matching] -- so the retained
   rows observed live (17 cancelled schedules holding awaiting_ack
   occurrence receipts up to 22.8 days, all recurring) were written by older
   builds. This reproduces exactly that ledger shape directly -- a Cancelled
   schedule with a still-[Wake_running] row -- and checks the next store
   mutation pass disposes it: [prune_wakes] transitions the row to terminal
   with the sweep origin, instead of dropping it as the old code did. *)
let test_legacy_running_wake_against_cancelled_schedule_is_disposed_by_sweep () =
  with_workspace
  @@ fun config ->
  let legacy_id = "legacy-cancelled-with-running-wake" in
  let req = make_request ~schedule_id:legacy_id ~recurrence:(Interval { interval_sec = 60 }) () in
  ignore (insert_ok config req);
  (* Land the schedule in Cancelled the honest way, then rewrite the ledger
     with an in-flight wake row for it -- the exact shape older builds left
     behind on this workspace's live ledger. *)
  (match cancel_request config ~schedule_id:legacy_id with
   | Ok _ -> ()
   | Error err -> fail (store_error_to_string err));
  let state = read_state config in
  let legacy_wake =
    { schedule_instance_id = legacy_id ^ ".legacy"
    ; schedule_id = legacy_id
    ; attempt_identity = Unidentified
    ; settlement_kind = None
    ; started_at = 100.0
    ; finished_at = None
    ; due_at = 100.0
    ; payload_digest = "digest-" ^ legacy_id
    ; status = Wake_running
    ; detail = Some (`String "receipt-must-survive-disposition")
    ; error = None
    }
  in
  let legacy_state = { state with wakes = legacy_wake :: state.wakes } in
  let legacy_state_json : Yojson.Safe.t =
    `Assoc
      [ ("version", `Int legacy_state.version)
      ; ("updated_at", `Float legacy_state.updated_at)
      ; ("schedules", `List (List.map Schedule_domain.schedule_request_to_yojson legacy_state.schedules))
      ; ("wakes", `List (List.map Schedule_domain.wake_record_to_yojson legacy_state.wakes))
      ]
  in  Workspace_core.write_text config
    (schedules_path config)
    (Yojson.Safe.to_string legacy_state_json);
  (* A different schedule's cancel forces a store write pass; the sweep in
     [prune_wakes] must dispose the legacy row (transition, not drop). *)
  let other_id = "other-schedule-to-force-sweep" in
  let other = make_request ~schedule_id:other_id () in
  ignore (insert_ok config other);
  (match cancel_request config ~schedule_id:other_id with
   | Ok _ -> ()
   | Error err -> fail (store_error_to_string err));
  let after = read_state config in
  match
    List.find_opt
      (fun (w : Schedule_domain.wake_record) ->
         String.equal w.schedule_id legacy_id)
      after.wakes
  with
  | None -> Alcotest.fail "legacy running wake was dropped instead of disposed"
  | Some w ->
    (match w.status with
     | Wake_running -> Alcotest.fail "legacy wake still running after sweep"
     | Wake_succeeded | Wake_failed ->
       check string
         "sweep disposition origin is asserted verbatim"
         "schedule left running; wake disposed at store sweep"
         (Option.value ~default:"" w.error);
       check bool
         "receipt detail survives disposition"
         true
         (match w.detail with
          | Some (`String s) -> String.equal s "receipt-must-survive-disposition"
          | _ -> false))
;;

let test_due_candidates_dispatch_without_scheduler_authorization_state () =
  with_workspace
  @@ fun config ->
  let req = make_request () in
  ignore (insert_ok config req);
  (match refresh_due config ~now:201.0 with
   | Ok (_, changed) -> check int "scheduled became due" 1 changed
   | Error err -> fail (store_error_to_string err));
  let candidates = due_wake_candidates (read_state config) in
  check int "one due candidate" 1 (List.length candidates)
;;

let test_due_candidate_starts_without_authorization_state () =
  with_workspace
  @@ fun config ->
  let req = make_request ~schedule_id:"due-1" () in
  ignore (insert_ok config req);
  (match refresh_due config ~now:201.0 with
   | Ok (_, changed) -> check int "request due" 1 changed
   | Error err -> fail (store_error_to_string err));
  check int "due candidate" 1
    (List.length (due_wake_candidates (read_state config)))
;;

let test_refresh_due_expires_scheduled_and_due () =
  with_workspace
  @@ fun config ->
  let scheduled =
    make_request ~schedule_id:"expire-scheduled" ~expires_at:220.0 ()
  in
  let due =
    make_request ~schedule_id:"expire-due" ~expires_at:250.0 ()
  in
  ignore (insert_ok config scheduled);
  ignore (insert_ok config due);
  (match refresh_due config ~now:221.0 with
   | Ok (_, changed) -> check int "scheduled expired and due marked" 2 changed
   | Error err -> fail (store_error_to_string err));
  (match refresh_due config ~now:251.0 with
   | Ok (_, changed) -> check int "due expired" 1 changed
   | Error err -> fail (store_error_to_string err));
  (match
     get_schedule config ~schedule_id:"expire-scheduled",
     get_schedule config ~schedule_id:"expire-due"
   with
   | Some scheduled, Some due ->
     check_status "scheduled expired" Expired scheduled.status;
     check_status "due expired" Expired due.status;
     check int "expired schedules are not due candidates" 0
       (List.length (due_wake_candidates (read_state config)))
   | _ -> fail "expired schedules missing")
;;

let test_insert_and_update_reject_expiry_before_reachable_due () =
  with_workspace
  @@ fun config ->
  let tick = 15.0 in
  let check_expiry_error label result =
    match result with
    | Error (Expiry_before_reachable_due { schedule_id; _ }) ->
      check bool (label ^ ": non-empty schedule_id") true (schedule_id <> "")
    | Error err ->
      failf "%s: expected Expiry_before_reachable_due, got %s" label
        (store_error_to_string err)
    | Ok _ -> failf "%s: expected refusal" label
  in
  List.iter
    (fun bad_expiry ->
       check_expiry_error
         (Printf.sprintf "insert expiry=%g" bad_expiry)
         (insert_request config ~runner_tick_sec:tick
            (make_request ~schedule_id:"bad-exp" ~expires_at:bad_expiry ())))
    [ 150.0; 200.0; 210.0; 215.0 ];
  let inserted =
    match
      insert_request config ~runner_tick_sec:tick
        (make_request ~schedule_id:"good-exp" ~expires_at:250.0 ())
    with
    | Ok r -> r
    | Error err -> fail (store_error_to_string err)
  in
  check_expiry_error "update shortening expiry to <= due + tick"
    (update_request config ~authority:Operator_authority ~now:100.0
       ~runner_tick_sec:tick
       { inserted with expires_at = Some 215.0 });
  check_expiry_error "update with Keep_timing rejects shortening expiry to <= due + tick"
    (update_request config ~authority:Operator_authority ~now:100.0
       ~runner_tick_sec:tick ~timing_update:Keep_timing
       { inserted with due_at = 999.0; expires_at = Some 215.0 });
  check_expiry_error "update pushing due_at beyond explicit expires_at"
    (update_request config ~authority:Operator_authority ~now:100.0
       ~runner_tick_sec:tick
       { inserted with due_at = 240.0; expires_at = Some 250.0 });
  (match
     update_request config ~authority:Operator_authority ~now:100.0
       ~runner_tick_sec:tick
       { inserted with due_at = 220.0; expires_at = Some 250.0 }
   with
   | Ok updated -> check (float 0.0) "valid due_at update keeps expiry" 220.0 updated.due_at
   | Error err -> fail (store_error_to_string err))
;;

let test_reschedule_due_recurring_advances_only_matching_recurring_rows () =
  with_workspace
  @@ fun config ->
  let recurring =
    make_request ~schedule_id:"loop-1"
      ~recurrence:(Interval { interval_sec = 60 })
      ()
  in
  let one_shot = make_request ~schedule_id:"once-1" () in
  ignore (insert_ok config recurring);
  ignore (insert_ok config one_shot);
  (match refresh_due config ~now:201.0 with
   | Ok (_, changed) -> check int "both due" 2 changed
   | Error err -> fail (store_error_to_string err));
  (match
     reschedule_due_recurring config ~now:201.0
       ~schedule_ids:[ "loop-1"; "once-1"; "missing" ]
   with
   | Error err -> fail (store_error_to_string err)
   | Ok (_, changed) -> check int "one rescheduled" 1 changed);
  match
    get_schedule config ~schedule_id:"loop-1",
    get_schedule config ~schedule_id:"once-1"
  with
  | Some loop, Some once ->
    check_status "loop scheduled" Scheduled loop.status;
    check (float 0.001) "loop next due" 260.0 loop.due_at;
    check_status "one-shot left due" Due once.status
  | _ -> fail "schedules missing"
;;

let test_reschedule_due_cron_advances_to_next_match () =
  with_workspace
  @@ fun config ->
  let cron =
    make_request ~schedule_id:"cron-1"
      ~recurrence:(Cron { expression = "0 9 * * 1-5"; timezone = "UTC" })
      ()
  in
  let cron = { cron with due_at = 32400.0 } in
  ignore (insert_ok config cron);
  (match refresh_due config ~now:32401.0 with
   | Ok (_, changed) -> check int "cron due" 1 changed
   | Error err -> fail (store_error_to_string err));
  (match reschedule_due_recurring config ~now:32401.0 ~schedule_ids:[ "cron-1" ] with
   | Error err -> fail (store_error_to_string err)
   | Ok (_, changed) -> check int "cron rescheduled" 1 changed);
  match get_schedule config ~schedule_id:"cron-1" with
  | Some stored ->
    check_status "cron scheduled" Scheduled stored.status;
    check (float 0.001) "cron next due" 118800.0 stored.due_at
  | None -> fail "cron schedule missing"
;;

let test_repeated_clock_wakes_once () =
  with_workspace @@ fun config ->
  let schedule_id = "new-york-fold" in
  let instant text =
    match Time_codec.parse_rfc3339_opt text with
    | Some value -> value
    | None -> fail text
  in
  let first = instant "2024-11-03T05:30:00Z" in
  let repeated = instant "2024-11-03T06:30:00Z" in
  let tomorrow = instant "2024-11-04T06:30:00Z" in
  let next = instant "2024-11-05T06:30:00Z" in
  let recurrence = Cron { expression = "30 1 * * *"; timezone = "America/New_York" } in
  let row = make_request ~schedule_id ~recurrence () in
  ignore (insert_ok config { row with due_at = first });
  let accept now expected =
    let _, changed = store_ok "mark due" (refresh_due config ~now) in
    check int "a single row comes due" 1 changed;
    let started = store_ok "start" (start_request config ~now ~schedule_id) in
    let stored = store_ok "settle" (accept_running config ~now ~attempt:started.attempt ()) in
    check_status "remains scheduled" Scheduled stored.status;
    check (float 0.) "next valid local run" expected stored.due_at
  in
  accept first tomorrow;
  let _, changed = store_ok "second 01:30" (refresh_due config ~now:repeated) in
  check int "the same wall time cannot wake twice" 0 changed;
  accept tomorrow next;
  let wakes = (read_state config).wakes in
  check (list (float 0.)) "exactly the two accepted occurrences" [ first; tomorrow ]
    (List.map (fun (wake : wake_record) -> wake.due_at) wakes |> List.sort Float.compare)
;;

let with_missing_region f =
  with_workspace @@ fun config ->
  let stored = insert_ok config (make_request ~schedule_id:"regional" ()) in
  let interval = insert_ok config
      (make_request ~schedule_id:"elapsed" ~recurrence:(Interval { interval_sec = 60 }) ()) in
  let state = read_state config in
  let recurrence = Daily { hour = 9; minute = 0; second = 0; timezone = "Missing/Zone" } in
  (* Move a previously admitted schedule to a host without its zone file. *)
  write_attempt_fixture config
    { state with version = state.version + 1; schedules = [ { stored with recurrence }; interval ] };
  ignore (store_ok "mark due" (refresh_due config ~now:201.));
  f config stored.schedule_id interval.schedule_id
;;

let test_unavailable_region_does_not_count_as_rescheduled () =
  with_missing_region @@ fun config regional elapsed ->
  let advance ids = store_ok "advance after signal"
      (reschedule_due_recurring config ~now:203. ~schedule_ids:ids) in
  let _, advanced = advance [ regional ] in
  check int "a stop is not a new occurrence" 0 advanced;
  check_status "a stop without any advance is committed" Failed
    (current_candidate config ~schedule_id:regional).status;
  let _, advanced = advance [ regional; elapsed ] in
  check int "the unrelated interval still runs" 1 advanced;
  let next = current_candidate config ~schedule_id:elapsed in
  check_status "next occurrence is scheduled" Scheduled next.status;
  check (float 0.) "next interval keeps the original anchor" 260. next.due_at
;;

let test_accepted_wake_survives_missing_region () =
  with_missing_region @@ fun config schedule_id _ ->
  let started = store_ok "start" (start_request config ~now:202. ~schedule_id) in
  let detail = `Assoc [ "delivered", `Bool true ] in
  let accept finished_at = store_ok "accept despite the missing next clock"
      (accept_running config ~now:203. ~finished_at ~attempt:started.attempt ~detail ()) in
  let stored = accept 204. in
  check_status "only further repetition has failed" Failed stored.status;
  let committed = read_state config in
  ignore (accept 205.);
  let after = read_state config in
  check int "replay did not write again" committed.version after.version;
  match after.wakes with
  | [ wake ] ->
    check bool "the original occurrence succeeded" true
      (wake.status = Wake_succeeded && wake.settlement_kind = Some Accepted);
    check (option (float 0.)) "original acceptance time" (Some 204.) wake.finished_at;
    check (option json) "consumer receipt remains intact" (Some detail) wake.detail
  | _ -> fail "expected just the accepted occurrence"
;;

let test_startup_recovery_returns_only_running_schedule_to_due () =
  with_workspace
  @@ fun config ->
  let interrupted = make_request ~schedule_id:"interrupted" () in
  let untouched = make_request ~schedule_id:"untouched" () in
  ignore (insert_ok config interrupted);
  ignore (insert_ok config untouched);
  (match refresh_due config ~now:201.0 with
   | Ok _ -> ()
   | Error err -> fail (store_error_to_string err));
  (match start_request config ~now:202.0 ~schedule_id:interrupted.schedule_id with
   | Ok running -> check_status "interrupted is running" Running running.request.status
   | Error err -> fail (store_error_to_string err));
  let reason = Interrupted_by_process_restart in
  (match recover_running_on_startup config ~now:203.0 with
   | Ok (_, recovered) -> check int "one interrupted schedule recovered" 1 recovered
   | Error err -> fail (store_error_to_string err));
  (match
     get_schedule config ~schedule_id:interrupted.schedule_id,
     get_schedule config ~schedule_id:untouched.schedule_id
   with
   | Some recovered, Some untouched ->
     check_status "interrupted returned to due" Due recovered.status;
     check_status "other due schedule untouched" Due untouched.status
   | _ -> fail "startup recovery schedules missing");
  (match last_wake_for_schedule_instance (read_state config)
           ~schedule_instance_id:interrupted.schedule_instance_id
           ~schedule_id:interrupted.schedule_id with
   | Some wake ->
     check string "interrupted attempt failed" "failed"
       (wake_status_to_string wake.status);
     check (option string) "typed restart reason serialized"
       (Some (running_recovery_reason_to_string reason))
       wake.error
   | None -> fail "interrupted wake evidence missing");
  let before_repeat = read_state config in
  (match recover_running_on_startup config ~now:204.0 with
   | Ok (_, recovered) -> check int "recovery is idempotent" 0 recovered
   | Error err -> fail (store_error_to_string err));
  check int "idempotent recovery does not rewrite state"
    before_repeat.version
    (read_state config).version
;;

let test_startup_recovery_uses_exact_occurrence_across_clock_rollback () =
  with_workspace
  @@ fun config ->
  let request =
    make_request
      ~schedule_id:"clock-rollback"
      ~recurrence:(Interval { interval_sec = 60 })
      ()
  in
  ignore (insert_ok config request);
  ignore (refresh_due config ~now:201.0);
  let first = store_ok "first start" (start_request config ~now:300.0 ~schedule_id:request.schedule_id) in
  let advanced =
    match accept_running config ~now:301.0 ~attempt:first.attempt () with
    | Ok stored -> stored
    | Error err -> fail (store_error_to_string err)
  in
  check_status "older wake was delivered" Scheduled advanced.status;
  ignore (refresh_due config ~now:advanced.due_at);
  let current =
    match start_request config ~now:100.0 ~schedule_id:request.schedule_id with
    | Ok stored -> stored
    | Error err -> fail (store_error_to_string err)
  in
  check_status "clock-rollback occurrence is running" Running current.request.status;
  (match recover_running_on_startup config ~now:101.0 with
   | Ok (_, recovered) ->
     check int "exact current occurrence recovered" 1 recovered
   | Error err -> fail (store_error_to_string err));
  let state = read_state config in
  (match get_schedule config ~schedule_id:request.schedule_id with
   | Some stored -> check_status "current occurrence returned to due" Due stored.status
   | None -> fail "clock-rollback schedule missing");
  let digest = payload_digest request.payload in
  (match
     find_wake_for_occurrence
       state
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
       ~due_at:advanced.due_at
       ~payload_digest:digest
   with
   | Some wake ->
     check string "newer prepended occurrence failed" "failed"
       (wake_status_to_string wake.status)
   | None -> fail "current clock-rollback wake missing");
  match
    find_wake_for_occurrence
      state
      ~schedule_instance_id:request.schedule_instance_id
      ~schedule_id:request.schedule_id
      ~due_at:request.due_at
      ~payload_digest:digest
  with
  | Some wake ->
    check string "older wake receipt remains succeeded" "succeeded"
      (wake_status_to_string wake.status)
  | None -> fail "older wake receipt missing"
;;

let test_start_and_accept_persist_wake_record () =
  with_workspace
  @@ fun config ->
  let req = make_request ~schedule_id:"exec-1" () in
  ignore (insert_ok config req);
  (match refresh_due config ~now:201.0 with
   | Ok (_, changed) -> check int "became due" 1 changed
   | Error err -> fail (store_error_to_string err));
  let started = store_ok "start" (start_request config ~now:202.0 ~schedule_id:req.schedule_id) in
  check_status "running" Running started.request.status;
  let running_state = read_state config in
  check int "one wake" 1 (List.length running_state.wakes);
  let wake = List.hd running_state.wakes in
  check string "wake status" "running"
    (wake_status_to_string wake.status);
  check string "wake schedule" req.schedule_id wake.schedule_id;
  check (float 0.001) "started at" 202.0 wake.started_at;
  check (float 0.001) "wake due" 200.0 wake.due_at;
  check string "payload digest" (payload_digest req.payload)
    wake.payload_digest;
  (match
     accept_running config ~now:203.0 ~attempt:started.attempt
       ~detail:(`Assoc [ "kind", `String "test.done" ])
       ()
   with
   | Ok stored -> check_status "succeeded" Succeeded stored.status
   | Error err -> fail (store_error_to_string err));
  let completed_state = read_state config in
  match
    last_wake_for_schedule_instance completed_state
      ~schedule_instance_id:req.schedule_instance_id
      ~schedule_id:req.schedule_id
  with
  | None -> fail "missing completed wake"
  | Some completed ->
    check string "completed status" "succeeded"
      (wake_status_to_string completed.status);
    check (option (float 0.001)) "finished at" (Some 203.0)
      completed.finished_at;
    (match completed.detail with
     | Some (`Assoc fields) ->
       (match List.assoc_opt "kind" fields with
        | Some (`String kind) -> check string "detail kind" "test.done" kind
        | _ -> fail "detail kind missing")
     | _ -> fail "detail missing")
;;

let test_accept_running_completes_wake_receipt () =
  with_workspace
  @@ fun config ->
  let request = make_request ~schedule_id:"accepted-1" () in
  ignore (insert_ok config request);
  (match refresh_due config ~now:201.0 with
   | Ok _ -> ()
   | Error err -> fail (store_error_to_string err));
  let started = store_ok "start" (start_request config ~now:202.0 ~schedule_id:request.schedule_id) in
  (match
     accept_running config ~now:203.0 ~attempt:started.attempt
       ~detail:(`Assoc [ "kind", `String "consumer.accepted" ])
       ()
   with
   | Ok stored -> check_status "one-shot wake completed" Succeeded stored.status
   | Error err -> fail (store_error_to_string err));
  (match
     last_wake_for_schedule_instance
       (read_state config)
       ~schedule_instance_id:request.schedule_instance_id
       ~schedule_id:request.schedule_id
   with
   | None -> fail "accepted wake missing"
   | Some wake ->
     check string "wake delivery succeeded" "succeeded"
       (wake_status_to_string wake.status);
     check (option (float 0.001)) "wake receipt is finished" (Some 203.0)
       wake.finished_at);
  (match recover_running_on_startup config ~now:204.0 with
   | Ok (_, recovered) ->
     check int "accepted work is not redispatched after restart" 0 recovered
   | Error err -> fail (store_error_to_string err))
;;

let test_accept_running_keeps_backend_commit_when_local_mirror_fails () =
  with_workspace
  @@ fun filesystem ->
  let memory = { filesystem with Workspace_utils.backend =
    Workspace_utils.Memory (Backend.Memory.create ()) } in
  let request = insert_ok memory (make_request ~schedule_id:"accepted-with-stale-local-mirror" ()) in
  ignore (store_ok "mark due" (refresh_due memory ~now:201.0));
  let started = store_ok "start due" (start_request memory ~now:202.0
    ~schedule_id:request.schedule_id) in
  let local_path = schedules_path memory in
  let local_before = Fs_compat.load_file local_path in
  (* The canonical Memory writer commits its backend before trying this local
     atomic file. A directory rejects that file's rename even for a privileged
     test process, without blocking the authoritative backend mutation. *)
  let previous_local = local_path ^ ".before-acceptance" in
  Unix.rename local_path previous_local;
  Unix.mkdir local_path 0o755;
  let detail = `Assoc [ "kind", `String "consumer.accepted" ] in
  let accepted = accept_running memory ~now:203.0 ~finished_at:204.0
      ~attempt:started.attempt ~detail () in
  check bool "the canonical local mirror target still rejects file replacement" true
    (Sys.is_directory local_path);
  check string "the pre-acceptance local mirror bytes are preserved"
    local_before (Fs_compat.load_file previous_local);
  (* Memory reads bypass the file-version cache and fetch the authoritative
     backend while the canonical local mirror target is still unreadable. *)
  let reread = read_state memory in
  (match List.find_opt (fun (stored : schedule_request) ->
       String.equal stored.schedule_id request.schedule_id) reread.schedules with
   | Some stored -> check_status "backend reread retains completion" Succeeded stored.status
   | None -> fail "authoritative backend lost its accepted schedule");
  (match last_wake_for_schedule_instance reread
      ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id with
   | Some wake ->
     check bool "backend wake completed" true (wake.status = Wake_succeeded);
     check (option (float 0.001)) "original finish time remains committed" (Some 204.0)
       wake.finished_at;
     check (option json) "acceptance detail remains committed" (Some detail) wake.detail
   | None -> fail "backend wake disappeared after acceptance");
  let stored = store_ok "committed acceptance survives the local mirror failure" accepted in
  check_status "caller observes committed acceptance" Succeeded stored.status
;;

let attempt_fixture ?recurrence config schedule_id =
  let candidate = insert_ok config (make_request ~schedule_id ?recurrence ()) in
  ignore (store_ok "mark due" (refresh_due config ~now:201.0));
  let started = store_ok "start identified attempt"
      (start_due_candidate config ~now:202.0 ~candidate) in
  candidate, started
;;

let attempt_id_of_latest config (request : schedule_request) =
  match last_wake_for_schedule_instance (read_state config)
      ~schedule_instance_id:request.schedule_instance_id ~schedule_id:request.schedule_id with
  | Some { attempt_identity = Identified id; _ } -> wake_attempt_id_to_string id
  | Some { attempt_identity = Unidentified; _ } -> fail "new attempt is unidentified"
  | None -> fail "new attempt has no wake"
;;

let expect_superseded = function
  | Error (Running_attempt_superseded _) -> ()
  | Error error -> fail ("expected supersession, got " ^ store_error_to_string error)
  | Ok _ -> fail "stale attempt retained settlement authority"
;;

let test_same_clock_attempts_fence_all_old_settlements () =
  with_workspace @@ fun config ->
  let candidate, first = attempt_fixture config "same-clock-attempts" in
  let first_id = attempt_id_of_latest config candidate in
  let reason = Retryable_dispatch_failure "first refusal" in
  ignore (store_ok "settle first as retry"
    (retry_running config ~now:203.0 ~attempt:first.attempt ~reason));
  let second = store_ok "start same occurrence at same clock"
      (start_due_candidate config ~now:202.0 ~candidate) in
  check bool "same occurrence and same clock still have distinct persisted ids" false
    (String.equal first_id (attempt_id_of_latest config candidate));
  let before = Workspace_core.read_text config (schedules_path config) in
  expect_superseded (accept_running config ~now:203.0 ~attempt:first.attempt ());
  expect_superseded (fail_running config ~now:203.0 ~attempt:first.attempt
    ~failure_scope:Schedule_failure ~error:"stale failure");
  expect_superseded (retry_running config ~now:203.0 ~attempt:first.attempt ~reason);
  check string "stale accept/fail/retry leave the newer Running attempt untouched"
    before (Workspace_core.read_text config (schedules_path config));
  ignore (insert_ok config (make_request ~schedule_id:"unrelated-mutation" ()));
  let detail = `Assoc [ "accepted", `Bool true ] in
  ignore (store_ok "unrelated ledger mutation does not revoke the exact attempt"
    (accept_running config ~now:203.0 ~finished_at:204.0 ~attempt:second.attempt ~detail ()));
  let settled = Workspace_core.read_text config (schedules_path config) in
  ignore (store_ok "same accept is idempotent"
    (accept_running config ~now:203.0 ~finished_at:999.0 ~attempt:second.attempt
      ~detail ()));
  check string "repeat accept preserves original timestamp, details and version"
    settled (Workspace_core.read_text config (schedules_path config));
  expect_superseded (accept_running config ~now:203.0 ~attempt:second.attempt
    ~detail:(`String "a different receipt is not the same committed verdict") ());
  expect_superseded (retry_running config ~now:203.0 ~attempt:second.attempt ~reason)
;;

let test_repeated_failed_verdicts_preserve_exact_receipts () =
  List.iter (fun verdict -> with_workspace @@ fun config ->
    let _, started = attempt_fixture ~recurrence:(Interval { interval_sec = 60 })
        config "repeat-failed-verdict" in
    let settle finished_at = match verdict with
      | `Retry -> retry_running config ~now:203.0 ~finished_at ~attempt:started.attempt
          ~reason:(Retryable_dispatch_failure "not delivered")
      | `Occurrence -> fail_running config ~now:203.0 ~finished_at ~attempt:started.attempt
          ~failure_scope:Occurrence_failure ~error:"occurrence refused"
      | `Schedule -> fail_running config ~now:203.0 ~finished_at ~attempt:started.attempt
          ~failure_scope:Schedule_failure ~error:"definition refused" in
    ignore (store_ok "first verdict" (settle 204.0));
    let before = Workspace_core.read_text config (schedules_path config) in
    ignore (store_ok "same exact verdict" (settle 999.0));
    check string "repeat verdict does not rewrite the old receipt or row" before
      (Workspace_core.read_text config (schedules_path config)))
    [ `Retry; `Occurrence; `Schedule ]
;;

let test_terminal_attempt_requires_typed_exact_verdict () =
  List.iter (fun kind -> with_workspace @@ fun config ->
    let _, started = attempt_fixture config "terminal-evidence" in
    ignore (store_ok "accept" (accept_running config ~now:203.0 ~attempt:started.attempt ()));
    let state = read_state config in
    write_attempt_fixture config { state with wakes = List.map
      (fun (wake : wake_record) -> { wake with settlement_kind = kind }) state.wakes };
    let before = Workspace_core.read_text config (schedules_path config) in
    (match accept_running config ~now:203.0 ~attempt:started.attempt () with
     | Error (Running_attempt_unavailable _) -> ()
     | Error error -> fail (store_error_to_string error)
     | Ok _ -> fail "untyped or contradictory receipt approved a fenced replay");
    check string "missing or contradictory verdict has no write" before
      (Workspace_core.read_text config (schedules_path config))) [ None; Some Retryable_failure ];
  with_workspace @@ fun config ->
  let _, started = attempt_fixture config "different-failure-scope" in
  ignore (store_ok "reject definition"
    (fail_running config ~now:203.0 ~attempt:started.attempt
      ~failure_scope:Schedule_failure ~error:"same text"));
  let before = Workspace_core.read_text config (schedules_path config) in
  expect_superseded (fail_running config ~now:203.0 ~attempt:started.attempt
    ~failure_scope:Occurrence_failure ~error:"same text");
  check string "identical one-shot status and error do not disguise a different scope"
    before (Workspace_core.read_text config (schedules_path config))
;;

let test_stale_candidates_and_later_occurrences_are_fenced () =
  with_workspace @@ fun config ->
  let original = insert_ok config (make_request ~schedule_id:"candidate-replaced"
      ~recurrence:(Interval { interval_sec = 60 }) ()) in
  ignore (store_ok "original due" (refresh_due config ~now:201.0));
  let replacement = make_request ~schedule_id:original.schedule_id
      ~recurrence:(Interval { interval_sec = 60 }) () in
  let replacement = store_ok "replace definition"
      (update_request config ~authority:Operator_authority ~runner_tick_sec ~now:201.0 replacement) in
  ignore (store_ok "replacement due" (refresh_due config ~now:201.0));
  let before = Workspace_core.read_text config (schedules_path config) in
  check_error "stale start refuses replacement" Schedule_not_due_candidate
    (start_due_candidate config ~now:202.0 ~candidate:original);
  check_error "stale rejection refuses replacement" Schedule_not_due_candidate
    (fail_due_candidate config ~now:202.0 ~candidate:original ~error:"old payload refusal");
  check string "stale candidate has no write" before (Workspace_core.read_text config (schedules_path config));
  let first = store_ok "start replacement" (start_due_candidate config ~now:202.0 ~candidate:replacement) in
  let next = store_ok "advance replacement"
      (accept_running config ~now:203.0 ~attempt:first.attempt ()) in
  ignore (store_ok "next occurrence due" (refresh_due config ~now:next.due_at));
  check_error "old due snapshot cannot start later occurrence" Schedule_not_due_candidate
    (start_due_candidate config ~now:next.due_at ~candidate:replacement);
  check_error "old rejection cannot fail later occurrence" Schedule_not_due_candidate
    (fail_due_candidate config ~now:next.due_at ~candidate:replacement ~error:"old refusal");
  let second = store_ok "start later occurrence" (start_due_candidate config ~now:next.due_at ~candidate:next) in
  let before = Workspace_core.read_text config (schedules_path config) in
  expect_superseded (accept_running config ~now:203.0 ~attempt:first.attempt ());
  check string "previous occurrence cannot settle a later Running occurrence" before
    (Workspace_core.read_text config (schedules_path config));
  ignore (store_ok "current occurrence still settles"
    (accept_running config ~now:next.due_at ~attempt:second.attempt ()));
  (* Pruning history cannot make the old capability a permanent retry that
     blocks a schedule the authoritative row has advanced beyond. *)
  let state = read_state config in
  write_attempt_fixture config { state with wakes = List.filter
    (fun (wake : wake_record) -> not (Float.equal wake.due_at original.due_at)) state.wakes };
  expect_superseded (accept_running config ~now:203.0 ~attempt:first.attempt ())
;;

let test_attempt_authority_refuses_missing_primary_and_duplicate_ids () =
  List.iter (fun fault -> with_workspace @@ fun config ->
    let _, started = attempt_fixture config "strict-attempt-authority" in
    let state = read_state config in
    let mirror_before = Workspace_core.read_text config (schedules_recovery_path config) in
    (match fault with
     | `Missing -> Workspace_core.delete_path config (schedules_path config)
     | `Duplicate -> write_attempt_fixture config { state with wakes = List.hd state.wakes :: state.wakes });
    let before = match fault with
      | `Missing -> None
      | `Duplicate -> Some (Workspace_core.read_text config (schedules_path config)) in
    (match accept_running config ~now:203.0 ~attempt:started.attempt () with
     | Error (Running_attempt_unavailable _) -> ()
     | Error error -> fail ("authority failure was misclassified: " ^ store_error_to_string error)
     | Ok _ -> fail "mirror-only or duplicate-id authority approved a settlement");
    check string "refused settlement preserves the recovery evidence" mirror_before
      (Workspace_core.read_text config (schedules_recovery_path config));
    match before with
    | None -> check bool "refused settlement does not recreate a missing primary" false
        (Sys.file_exists (schedules_path config))
    | Some bytes -> check string "refused settlement preserves corrupt primary" bytes
        (Workspace_core.read_text config (schedules_path config))) [ `Missing; `Duplicate ]
;;

let test_legacy_recovery_does_not_invent_attempt_authority () =
  with_workspace @@ fun config ->
  let candidate, started = attempt_fixture config "legacy-recovery" in
  let state = read_state config in
  write_attempt_fixture config { state with wakes = List.map
    (fun (wake : wake_record) -> { wake with attempt_identity = Unidentified;
      settlement_kind = None }) state.wakes };
  (match accept_running config ~now:203.0 ~attempt:started.attempt () with
   | Error (Running_attempt_unavailable _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "unidentified running wake approved a fenced settlement");
  let _, recovered = store_ok "recover historical running input"
      (recover_running_on_startup config ~now:204.0) in
  check int "historical attempt is recovered once" 1 recovered;
  let fresh = store_ok "new identified attempt after recovery"
      (start_due_candidate config ~now:202.0 ~candidate) in
  let wakes = (read_state config).wakes in
  check bool "historical wake identity remains absent" true
    (List.exists (fun (wake : wake_record) -> wake.attempt_identity = Unidentified
      && wake.status = Wake_failed && wake.settlement_kind = Some Process_interrupted) wakes);
  ignore (attempt_id_of_latest config candidate);
  expect_superseded (retry_running config ~now:205.0 ~attempt:started.attempt
    ~reason:(Retryable_dispatch_failure "old capability"));
  ignore (store_ok "fresh capability settles after historical recovery"
    (accept_running config ~now:205.0 ~attempt:fresh.attempt ()))
;;

let test_attempt_capability_survives_primary_failure_but_not_scope_change () =
  with_workspace @@ fun config ->
  let _, started = attempt_fixture config "retry-exact-capability" in
  let other_backend = { config with Workspace_utils.backend =
    Workspace_utils.Memory (Backend.Memory.create ()) } in
  (match accept_running other_backend ~now:203.0 ~attempt:started.attempt () with
   | Error (Running_attempt_unavailable _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "another backend accepted the capability");
  let other_path = Filename.concat config.Workspace_utils.base_path "other-attempt-workspace" in
  let other_workspace = { config with Workspace_utils.base_path = other_path;
    workspace_path = other_path } in
  Workspace_utils.mkdir_p (Workspace_utils.masc_dir other_workspace);
  (match accept_running other_workspace ~now:203.0 ~attempt:started.attempt () with
   | Error (Running_attempt_unavailable _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "another workspace accepted the capability");
  let staging = schedules_path config ^ ".tmp-atomic" in
  Unix.mkdir staging 0o755;
  let reason = Retryable_dispatch_failure "retry after storage repair" in
  (match retry_running config ~now:203.0 ~finished_at:204.0 ~attempt:started.attempt ~reason with
   | Error (Persistence_failed _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "true primary write failure unexpectedly settled the attempt");
  Unix.rmdir staging;
  ignore (store_ok "same exact capability survives primary failure"
    (retry_running config ~now:203.0 ~finished_at:204.0 ~attempt:started.attempt ~reason));
  let before = Workspace_core.read_text config (schedules_path config) in
  ignore (store_ok "same retry receipt is idempotent"
    (retry_running config ~now:203.0 ~finished_at:999.0 ~attempt:started.attempt ~reason));
  check string "repair replay preserves first committed finish time" before
    (Workspace_core.read_text config (schedules_path config))
;;

let test_fail_due_candidate_records_failed_wake () =
  with_workspace
  @@ fun config ->
  let req = make_request ~schedule_id:"unsupported-1" () in
  ignore (insert_ok config req);
  (match refresh_due config ~now:201.0 with
   | Ok (_, changed) -> check int "became due" 1 changed
   | Error err -> fail (store_error_to_string err));
  (match
     fail_due_candidate config ~now:202.0 ~candidate:req
       ~error:"unsupported payload"
   with
   | Ok stored -> check_status "failed" Failed stored.status
   | Error err -> fail (store_error_to_string err));
  (match get_schedule config ~schedule_id:req.schedule_id with
   | Some stored -> check_status "stored failed" Failed stored.status
   | None -> fail "schedule missing");
  (match
     last_wake_for_schedule_instance
       (read_state config)
       ~schedule_instance_id:req.schedule_instance_id
       ~schedule_id:req.schedule_id
   with
   | None -> fail "missing failed wake"
   | Some wake ->
     check string "failed wake status" "failed"
       (wake_status_to_string wake.status);
     check (option string) "failed wake error" (Some "unsupported payload")
       wake.error;
     check (option (float 0.001)) "finished at" (Some 202.0)
       wake.finished_at)
;;

(* Terminal wakes are history the runner never reads back, and every mutation
   rewrites the whole store under its lock. Left unbounded they reached 6,534
   records / 5.3 MB against 64 schedules (2026-08-29) and two runner ticks died
   acquiring that lock on 2026-08-28. The bound is per schedule_id: a broken
   schedule out-writes a healthy one by two orders of magnitude, so a global cap
   would be spent on the broken one and erase every other schedule's history. *)
let test_terminal_wakes_are_bounded_per_schedule () =
  with_workspace
  @@ fun config ->
  let run_occurrences ~schedule_id ~count =
    let req =
      make_request ~schedule_id ~recurrence:(Interval { interval_sec = 60 }) ()
    in
    ignore (insert_ok config req);
    let rec turn n now =
      if n <= 0
      then ()
      else (
        (match refresh_due config ~now with
         | Ok _ -> ()
         | Error err -> fail (store_error_to_string err));
        let started = store_ok "start" (start_request config ~now:(now +. 1.0) ~schedule_id) in
        (match accept_running config ~now:(now +. 2.0) ~attempt:started.attempt () with
         | Ok _ -> ()
         | Error err -> fail (store_error_to_string err));
        turn (n - 1) (now +. 60.0))
    in
    turn count 201.0
  in
  (* Well past the per-schedule bound, so the trim has to engage. *)
  run_occurrences ~schedule_id:"noisy-1" ~count:40;
  (* A quiet schedule whose history must survive the noisy one. *)
  run_occurrences ~schedule_id:"quiet-1" ~count:3;
  let wakes = (read_state config).wakes in
  let for_schedule id =
    List.length
      (List.filter
         (fun (wake : wake_record) -> String.equal wake.schedule_id id)
         wakes)
  in
  check int "noisy schedule is trimmed to the bound" 32 (for_schedule "noisy-1");
  check int "quiet schedule keeps every wake" 3 (for_schedule "quiet-1")
;;

(* The dashboard read one wake of the up-to-32 the store keeps, because the
   only accessor returned one. A reader of a schedule's past needs the list and
   needs it scoped: a replaced definition gets a fresh instance id, and its
   wakes are not evidence for the replacement. *)
let test_wake_list_is_scoped_to_its_instance_and_newest_first () =
  with_workspace
  @@ fun config ->
  let req =
    make_request ~schedule_id:"loop-2" ~recurrence:(Interval { interval_sec = 60 }) ()
  in
  ignore (insert_ok config req);
  let rec turn n now =
    if n <= 0
    then ()
    else (
      (match refresh_due config ~now with
       | Ok _ -> ()
       | Error err -> fail (store_error_to_string err));
      let started = store_ok "start" (start_request config ~now:(now +. 1.0) ~schedule_id:"loop-2") in
      (match accept_running config ~now:(now +. 2.0) ~attempt:started.attempt () with
       | Ok _ -> ()
       | Error err -> fail (store_error_to_string err));
      turn (n - 1) (now +. 60.0))
  in
  turn 3 201.0;
  let state = read_state config in
  let stored =
    match
      List.find_opt
        (fun (r : Schedule_domain.schedule_request) ->
           String.equal r.schedule_id "loop-2")
        state.schedules
    with
    | Some r -> r
    | None -> fail "the schedule under test disappeared"
  in
  let wakes =
    Schedule_store.wakes_for_schedule_instance
      state
      ~schedule_instance_id:stored.schedule_instance_id
      ~schedule_id:"loop-2"
  in
  check int "every occurrence of this instance is listed" 3 (List.length wakes);
  let started = List.map (fun (w : wake_record) -> w.started_at) wakes in
  check (list (float 0.001)) "newest first"
    (List.sort (fun a b -> Float.compare b a) started)
    started;
  (match
     ( Schedule_store.last_wake_for_schedule_instance
         state
         ~schedule_instance_id:stored.schedule_instance_id
         ~schedule_id:"loop-2"
     , wakes )
   with
   | Some head, first :: _ ->
     check (float 0.001) "last_wake is the head of the list" first.started_at
       head.started_at
   | Some _, [] | None, _ -> fail "last_wake and the wake list disagree");
  let other_instance =
    Schedule_store.wakes_for_schedule_instance
      state
      ~schedule_instance_id:"an-instance-that-never-ran"
      ~schedule_id:"loop-2"
  in
  check int "a different instance borrows none of them" 0
    (List.length other_instance);
  check bool "the retention ceiling is a number a reader can see" true
    (Schedule_store.terminal_wakes_retained_per_schedule > 0)
;;

let test_recurring_occurrences_remain_dispatchable () =
  with_workspace
  @@ fun config ->
  let req =
    make_request ~schedule_id:"loop-1"
      ~recurrence:(Interval { interval_sec = 60 })
      ()
  in
  ignore (insert_ok config req);
  (match refresh_due config ~now:201.0 with
   | Ok (_, changed) -> check int "first due" 1 changed
   | Error err -> fail (store_error_to_string err));
  check int "first occurrence candidate" 1
    (List.length (due_wake_candidates (read_state config)));
  let started = store_ok "start" (start_request config ~now:202.0 ~schedule_id:req.schedule_id) in
  check_status "running first occurrence" Running started.request.status;
  (match accept_running config ~now:203.0 ~attempt:started.attempt () with
   | Ok stored ->
     check_status "rescheduled" Scheduled stored.status;
     check (float 0.001) "next due" 260.0 stored.due_at
   | Error err -> fail (store_error_to_string err));
  (match refresh_due config ~now:260.0 with
   | Ok (_, changed) -> check int "second due" 1 changed
   | Error err -> fail (store_error_to_string err));
  check int "second occurrence candidate" 1
    (List.length (due_wake_candidates (read_state config)))
;;

let cancelled_request_with_wake_receipt config ~schedule_id =
  let request =
    make_request ~schedule_id ~recurrence:(Interval { interval_sec = 3600 }) ()
  in
  let stored = insert_ok config request in
  ignore (store_ok "refresh_due" (refresh_due config ~now:201.0));
  let started = store_ok "start_due_candidate"
      (start_request config ~now:202.0 ~schedule_id:stored.schedule_id) in
  let advanced =
    store_ok "accept_running" (accept_running config ~now:203.0 ~attempt:started.attempt ())
  in
  check string "recurring request advanced past the occurrence" "scheduled"
    (schedule_status_to_string advanced.status);
  let cancelled =
    store_ok "cancel_request" (cancel_request config ~schedule_id:stored.schedule_id)
  in
  check string "request is terminal" "cancelled"
    (schedule_status_to_string cancelled.status);
  stored
;;

let test_prune_deletes_terminal_request_and_wake_receipt () =
  with_workspace
  @@ fun config ->
  ignore
    (cancelled_request_with_wake_receipt config ~schedule_id:"prune-completed-wake");
  let state, pruned = store_ok "prune_completed" (prune_completed config) in
  check int "terminal request is pruned" 1 pruned;
  check int "request row removed" 0 (List.length state.schedules);
  check int "wake receipt removed with it" 0 (List.length state.wakes)
;;

(* Which ids of a ledger begin with a given string. Ids that begin with it sit
   in one run of the key order, so the probes below stand before, between and
   after the keys: each of them has a key at or above it that does not begin
   with it, and must still count nothing. *)
let test_schedule_ids_beginning_with_a_string_are_counted_exactly () =
  with_workspace
  @@ fun config ->
  let show = function
    | Schedule_store.Begins_no_schedule -> "none"
    | Schedule_store.Begins_one_schedule (request : Schedule_domain.schedule_request) ->
      "one " ^ request.schedule_id
    | Schedule_store.Begins_several_schedules -> "several"
  in
  let probe label state prefix expected =
    check string
      (Printf.sprintf "%s: %S" label prefix)
      expected
      (show (Schedule_store.schedules_beginning_with state ~prefix))
  in
  let empty = read_state config in
  probe "an empty ledger" empty "sched-" "none";
  let first = "sched-0f061d3a9c11aaaa" in
  let second = "sched-qq" in
  let second_longer = "sched-qq-longer" in
  let high = "sched-\xc3\xa9" in
  List.iter
    (fun schedule_id -> ignore (insert_ok config (make_request ~schedule_id ())))
    [ first; second; second_longer; high ];
  let state = read_state config in
  List.iter
    (fun (label, prefix, expected) -> probe label state prefix expected)
    [ "sorts before every key", "a", "none"
    ; "sorts before the first key", "sched-00", "none"
    ; "between the first and the second key", "sched-m", "none"
    ; "between the longer second key and the high key", "sched-qr", "none"
    ; "sorts after every key", "sched-\xff", "none"
    ; "sorts after every key by its first byte", "zzz", "none"
    ; "extends the longest key", first ^ "b", "none"
    ; "matches one id", "sched-0f", "one " ^ first
    ; "equals an id that begins no other", first, "one " ^ first
    ; "equals the longer of two ids", second_longer, "one " ^ second_longer
    ; "equals an id that begins another", second, "several"
    ; "begins two ids", "sched-q", "several"
    ; "begins every id", "sched-", "several"
    ; "a byte above 0x7f that begins one id", "sched-\xc3", "one " ^ high
    ; "an id with a byte above 0x7f, whole", high, "one " ^ high
    ]
;;

let test_find_schedule_and_notes_for_schedule_use_prepared_indexes () =
  with_workspace
  @@ fun config ->
  let req_a = make_request ~schedule_id:"sched-index-a" () in
  let req_b = make_request ~schedule_id:"sched-index-b" () in
  ignore (insert_ok config req_a);
  ignore (insert_ok config req_b);
  ignore
    (store_ok "note b"
       (Schedule_store.append_note
          config
          ~schedule_id:"sched-index-b"
          ~author_id:"agent-a"
          ~author_kind:Schedule_domain.Automated_actor
          ~body:"later note"
          ~now:300.0));
  ignore
    (store_ok "note a"
       (Schedule_store.append_note
          config
          ~schedule_id:"sched-index-b"
          ~author_id:"agent-a"
          ~author_kind:Schedule_domain.Automated_actor
          ~body:"earlier note"
          ~now:100.0));
  let state = read_state config in
  (match Schedule_store.find_schedule state ~schedule_id:"sched-index-a" with
   | Some found -> check string "indexed find_schedule a" "sched-index-a" found.schedule_id
   | None -> fail "sched-index-a not found by find_schedule");
  (match Schedule_store.find_schedule state ~schedule_id:"sched-missing" with
   | None -> ()
   | Some _ -> fail "unexpected schedule returned for missing id");
  let notes = Schedule_store.read_notes_for_schedule config ~schedule_id:"sched-index-b" in
  check (list string) "notes sorted oldest-first per schedule"
    [ "earlier note"; "later note" ]
    (List.map (fun (n : Schedule_domain.schedule_note) -> n.body) notes)
;;

let test_prune_removes_orphan_wakes_without_terminal_requests () =
  with_workspace @@ fun config ->
  ignore (cancelled_request_with_wake_receipt config ~schedule_id:"orphan-only");
  let state = read_state config in
  check bool "fixture has a wake receipt" true (state.wakes <> []);
  let ledger = Workspace_core.read_json config (finished_schedules_path config) in
  let without_requests = match ledger with
    | `Assoc fields ->
      `Assoc (List.map (fun (key, value) ->
        if String.equal key "schedules" then key, `List [] else key, value) fields)
    | _ -> fail "expected schedule ledger object" in
  Workspace_core.write_text config (finished_schedules_path config)
    (Yojson.Safe.to_string without_requests);
  let result, pruned = store_ok "prune orphan" (prune_completed config) in
  check int "no terminal request remained" 0 pruned;
  check int "orphan wake was removed" 0 (List.length result.wakes);
  check int "orphan removal writes a new version" (state.version + 1) result.version
;;

let test_prune_does_not_bind_orphan_receipt_to_reused_public_id () =
  with_workspace
  @@ fun config ->
  let old_request =
    make_request
      ~schedule_id:"prune-reused-public-id"
      ~recurrence:(Interval { interval_sec = 60 })
      ()
  in
  ignore (insert_ok config old_request);
  ignore (store_ok "refresh old request" (refresh_due config ~now:201.0));
  let started = store_ok "start old occurrence"
      (start_request config ~now:202.0 ~schedule_id:old_request.schedule_id) in
  ignore
    (store_ok
       "dispatch old occurrence"
       (accept_running config ~now:203.0 ~attempt:started.attempt ()));
  let old_state = read_state config in
  Workspace_core.write_text
    config
    (schedules_path config)
    (Yojson.Safe.to_string
       (`Assoc
          [ "version", `Int old_state.version
          ; "updated_at", `Float old_state.updated_at
          ; "schedules", `List []
          ; ( "wakes"
            , `List
                (List.map
                   Schedule_domain.wake_record_to_yojson
                   old_state.wakes) )
          ]
       ));
  let new_request = make_request ~schedule_id:old_request.schedule_id () in
  check bool "public ID reuse mints a new instance" false
    (String.equal
       old_request.schedule_instance_id
       new_request.schedule_instance_id);
  ignore (insert_ok config new_request);
  (match
     last_wake_for_schedule_instance
       (read_state config)
       ~schedule_instance_id:new_request.schedule_instance_id
       ~schedule_id:new_request.schedule_id
   with
   | None -> ()
   | Some _ -> fail "reused public ID inherited the prior instance wake");
  ignore
    (store_ok
       "cancel replacement request"
       (cancel_request config ~schedule_id:new_request.schedule_id));
  let state, pruned = store_ok "prune replacement request" (prune_completed config) in
  check int "old orphan does not retain replacement request" 1 pruned;
  check int "replacement request is removed" 0 (List.length state.schedules);
  check int "orphan wake is removed with its absent owner" 0
    (List.length state.wakes)
;;

let rejection_error = function
  | Ok _ -> None
  | Error error -> Some error
;;

let test_contract_vocabularies_own_strings_and_errors () =
  let cases =
    [ ("actor_kind",
       [ "human_operator"; "automated_actor"; "system" ],
       Schedule_contract_values.actor_kind_strings,
       (fun v -> Result.is_ok (Schedule_contract_values.actor_kind_of_string v)),
       rejection_error (Schedule_contract_values.actor_kind_of_string "nope"))
    ; ("schedule_status",
       [ "scheduled"; "due"; "running"; "succeeded"; "failed"; "cancelled"; "expired" ],
       Schedule_contract_values.schedule_status_strings,
       (fun v -> Result.is_ok (Schedule_contract_values.schedule_status_of_string v)),
       rejection_error (Schedule_contract_values.schedule_status_of_string "nope"))
    ; ("schedule_source",
       [ "operator_request"; "automated_request"; "system_request" ],
       Schedule_contract_values.schedule_source_strings,
       (fun v -> Result.is_ok (Schedule_contract_values.schedule_source_of_string v)),
       rejection_error (Schedule_contract_values.schedule_source_of_string "nope"))
    ; ("recurrence_kind",
       [ "one_shot"; "interval"; "daily"; "cron" ],
       Schedule_contract_values.recurrence_kind_strings,
       (fun v ->
          Result.is_ok (Schedule_contract_values.recurrence_kind_of_string v)),
       rejection_error
         (Schedule_contract_values.recurrence_kind_of_string "nope"))
    ; ("wake_status",
       [ "running"; "succeeded"; "failed" ],
       Schedule_contract_values.wake_status_strings,
       (fun v -> Result.is_ok (Schedule_contract_values.wake_status_of_string v)),
       rejection_error (Schedule_contract_values.wake_status_of_string "nope"))
    ; ("owner",
       [ "self"; "wake_target"; "scheduled_by"; "all" ],
       Schedule_contract_values.owner_kind_strings,
       (fun v -> Result.is_ok (Schedule_contract_values.owner_kind_of_string v)),
       rejection_error (Schedule_contract_values.owner_kind_of_string "nope"))
    ; ("status",
       [ "scheduled"; "due"; "running"; "succeeded"; "failed"; "cancelled"; "expired"
       ; "active"
       ],
       Schedule_contract_values.status_selector_strings,
       (fun v -> Result.is_ok (Schedule_contract_values.status_selector_of_string v)),
       rejection_error (Schedule_contract_values.status_selector_of_string "nope"))
    ; ("error_kind",
       [ "due_already_past"
       ; "queued_wake_withdrawal_failed"
       ; "transition_refused"
       ; "due_inputs_conflict"
       ; "due_input_missing"
       ; "caller_unidentified"
       ; "argument_out_of_range"
       ; "cursor_mismatch"
       ; "not_schedule_owner"
       ; "schedule_id_begins_another"
       ],
       Schedule_contract_values.refusal_kind_strings,
       (fun v -> Result.is_ok (Schedule_contract_values.refusal_kind_of_string v)),
       rejection_error (Schedule_contract_values.refusal_kind_of_string "nope"))
    ]
  in
  List.iter
    (fun (field, expected, contract_strings, decodes, rejection) ->
      check (list string)
        (Printf.sprintf "%s has one canonical wire vocabulary" field)
        expected
        contract_strings;
      match rejection with
      | None -> Alcotest.failf "%s must reject \"nope\"" field
      | Some error ->
        check string
          (Printf.sprintf "%s names its field" field)
          field
          error.Schedule_contract_values.field;
        check string
          (Printf.sprintf "%s carries the rejected value" field)
          "nope"
          error.rejected;
        check (list string)
          (Printf.sprintf "%s carries exactly its accepted set" field)
          expected
          error.accepted;
        check string
          (Printf.sprintf "%s renders one correction hint" field)
          (Printf.sprintf
             "unknown %s: nope; accepted: %s"
             field
             (String.concat ", " expected))
          (Schedule_contract_values.decode_error_to_string error);
        List.iter
          (fun value ->
            check bool
              (Printf.sprintf "%s offers %s, which decodes" field value)
              true
              (decodes value))
          error.accepted)
    cases
;;

let test_notes_live_in_separate_append_only_jsonl_not_schedules_json () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ~schedule_id:"split-notes" ()) in
  let primary = schedules_path config in
  let mirror = schedules_recovery_path config in
  let primary_before = Fs_compat.load_file primary in
  let mirror_before = Fs_compat.load_file mirror in
  ignore
    (store_ok "note 1"
       (append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
          ~author_kind:Human_operator ~body:"first" ~now:101.0));
  ignore
    (store_ok "note 2"
       (append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
          ~author_kind:Human_operator ~body:"second" ~now:102.0));
  let check_no_inline_notes label path =
    match Workspace_core.read_json config path with
    | `Assoc fields ->
      check bool (label ^ " omits inline notes") true (List.assoc_opt "notes" fields = None);
      check bool (label ^ " omits the note timestamps") true
        (List.assoc_opt "note_last_written_at" fields = None)
    | _ -> fail (label ^ " is not a JSON object")
  in
  check_no_inline_notes "primary schedules.json" primary;
  check_no_inline_notes "recovery mirror" mirror;
  check string "appends leave the primary alone" primary_before (Fs_compat.load_file primary);
  check string "appends leave the mirror alone" mirror_before (Fs_compat.load_file mirror);
  let notes_file = schedule_notes_path config in
  check bool "schedule_notes.jsonl created" true (Sys.file_exists notes_file);
  let lines =
    Fs_compat.load_file notes_file
    |> String.split_on_char '\n'
    |> List.filter (fun l -> String.trim l <> "")
  in
  check int "two jsonl lines persisted" 2 (List.length lines);
  check (list string) "notes read back oldest first" [ "first"; "second" ]
    (List.map (fun (n : schedule_note) -> n.body)
       (read_notes_for_schedule config ~schedule_id:request.schedule_id))
;;

let test_note_append_failure_leaves_both_ledgers_alone () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ~schedule_id:"note-append-refusal" ()) in
  note_on config ~schedule_id:request.schedule_id ~now:101.0;
  let primary = schedules_path config in
  let mirror = schedules_recovery_path config in
  let notes = schedule_notes_path config in
  let primary_before = Fs_compat.load_file primary in
  let mirror_before = Fs_compat.load_file mirror in
  let notes_before = Fs_compat.load_file notes in
  (* Warm the index before changing the binding. The old write path could
     change the ledgers before it detected that the note log cannot be written. *)
  check int "existing notes are readable" 1
    (List.length (read_notes_for_schedule config ~schedule_id:request.schedule_id));
  Unix.link notes (notes ^ ".alias");
  (match append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
           ~author_kind:Human_operator ~body:"not committed" ~now:102.0 with
   | Error (Persistence_failed _) -> ()
   | Error error -> fail (store_error_to_string error)
   | Ok _ -> fail "append accepted a shared note file");
  check string "a failed note leaves the primary alone" primary_before
    (Fs_compat.load_file primary);
  check string "a failed note leaves the mirror alone" mirror_before
    (Fs_compat.load_file mirror);
  check string "a failed note leaves the log alone" notes_before (Fs_compat.load_file notes)
;;

let test_invalid_ledger_fields_block_mutation () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ~schedule_id:"schedule-a" ()) in
  let primary = schedules_path config in
  let fields =
    match Workspace_core.read_json config primary with
    | `Assoc fields -> fields
    | _ -> fail "expected a schedule ledger object"
  in
  let invalid_ledgers =
    [ "inline notes", ("notes", `List []) :: fields
    ; "duplicate version", ("version", `Int 0) :: fields
    ; ( "duplicate retired metadata key"
      , ("note_last_written_at", `Assoc []) :: ("note_last_written_at", `Assoc []) :: fields )
    ]
  in
  List.iter
    (fun (label, invalid) ->
      let content = Yojson.Safe.to_string (`Assoc invalid) in
      Workspace_core.write_text config primary content;
      (match
         append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
           ~author_kind:Human_operator ~body:"must not append" ~now:130.0
       with
       | Error (Primary_ledger_unavailable Primary_unusable) -> ()
       | Error error -> fail (label ^ ": " ^ store_error_to_string error)
       | Ok _ -> fail (label ^ " allowed an authoritative write"));
      check string (label ^ " leaves the primary untouched") content
        (Fs_compat.load_file primary);
      check bool (label ^ " leaves the note log untouched") false
        (Sys.file_exists (schedule_notes_path config)))
    invalid_ledgers
;;

let test_inline_notes_in_both_ledgers_are_corrupt () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ~schedule_id:"before-note-split" ()) in
  let append body now =
    append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
      ~author_kind:Human_operator ~body ~now
  in
  ignore (store_ok "seed note log" (append "already split" 101.0));
  let primary = schedules_path config in
  let mirror = schedules_recovery_path config in
  let note_log = schedule_notes_path config in
  let notes_before = Fs_compat.load_file note_log in
  let fields =
    match Workspace_core.read_json config primary with
    | `Assoc fields -> fields
    | _ -> fail "expected a schedule ledger object"
  in
  let assert_refusal notes =
    let old_ledger = Yojson.Safe.to_string (`Assoc (("notes", `List notes) :: fields)) in
    Workspace_core.write_text config primary old_ledger;
    Workspace_core.write_text config mirror old_ledger;
    (match read_state_observed config with
     | Error (Corrupt_read_ledger { primary_err = _; recovery_err = Some _ }) -> ()
     | Error error -> fail (read_error_to_string error)
     | Ok _ -> fail "an older mirror was accepted for observation");
    (match read_notes_for_schedule_result config ~schedule_id:request.schedule_id with
     | Error (Corrupt_notes_ledger _) -> ()
     | Error _ -> fail "expected a corrupt notes ledger error"
     | Ok _ -> fail "notes escaped ledger validation");
    (match append "must not append" 102.0 with
     | Error (Corrupt_ledger { primary_err = _; recovery_err = Some _ }) -> ()
     | Error error -> fail (store_error_to_string error)
     | Ok _ -> fail "two older ledgers allowed an authoritative write");
    check string "primary preserved" old_ledger (Fs_compat.load_file primary);
    check string "mirror preserved" old_ledger (Fs_compat.load_file mirror);
    check string "notes log preserved" notes_before (Fs_compat.load_file note_log)
  in
  let inline_note =
    Schedule_domain.schedule_note_to_yojson
      { note_id = "1"
      ; schedule_id = request.schedule_id
      ; author_id = "operator"
      ; author_kind = Human_operator
      ; created_at = 100.0
      ; body = "only in the legacy ledger"
      }
  in
  assert_refusal [];
  assert_refusal [ inline_note ]
;;

let test_corrupt_notes_log_fails_closed_and_torn_tail_recovers () =
  with_workspace @@ fun config ->
  let request = insert_ok config (make_request ~schedule_id:"torn-and-corrupt" ()) in
  ignore
    (store_ok "seed note"
       (append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
          ~author_kind:Human_operator ~body:"committed" ~now:101.0));
  let notes_file = schedule_notes_path config in
  (* Integer created_at JSONL rows are accepted alongside float timestamps. *)
  let int_ts_row =
    {|{"note_id":"99","schedule_id":"torn-and-corrupt","author_id":"operator","author_kind":"human_operator","created_at":101,"body":"int-ts"}|}
  in
  Fs_compat.append_lines notes_file (int_ts_row ^ "\n");
  (* A crash-torn trailing fragment without newline is ignored on read and cut on next append. *)
  Test_file_fixture.append_bytes notes_file "{\"note_id\":\"torn-fragment";
  check (list string) "torn tail ignored on read" [ "committed"; "int-ts" ]
    (List.map (fun (n : schedule_note) -> n.body)
       (read_notes_for_schedule config ~schedule_id:request.schedule_id));
  let _, count =
    store_ok "append after torn tail"
      (append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
         ~author_kind:Human_operator ~body:"after-torn" ~now:102.0)
  in
  check int "count after torn tail recovery" 3 count;
  let recovered_lines =
    Fs_compat.load_file notes_file
    |> String.split_on_char '\n'
    |> List.filter (fun l -> String.trim l <> "")
  in
  check int "recovered notes file on disk has 3 valid lines without torn tail" 3
    (List.length recovered_lines);
  check bool "every recovered line on disk parses cleanly as a schedule_note" true
    (List.for_all
       (fun line -> Result.is_ok (schedule_note_of_yojson (Yojson.Safe.from_string line)))
       recovered_lines);
  check (list string) "notes after torn tail recovery" [ "committed"; "int-ts"; "after-torn" ]
    (List.map (fun (n : schedule_note) -> n.body)
       (read_notes_for_schedule config ~schedule_id:request.schedule_id));
  (* A newline-terminated malformed row must fail closed on read and refuse append
     without modifying schedules.json. *)
  let ledger_before = Workspace_core.read_text config (schedules_path config) in
  Fs_compat.append_lines notes_file "{not-json\n";
  (match read_notes_for_schedule_result config ~schedule_id:request.schedule_id with
   | Error (Corrupt_notes_log _) -> ()
   | Error (Corrupt_notes_ledger err) ->
     fail ("expected Corrupt_notes_log, got ledger error: " ^ read_error_to_string err)
   | Ok _ -> fail "corrupt notes log silently succeeded");
  (match
     append_note config ~schedule_id:request.schedule_id ~author_id:"operator"
       ~author_kind:Human_operator ~body:"must-not-write" ~now:103.0
   with
   | Error (Persistence_failed _) -> ()
   | Error err -> fail ("expected Persistence_failed, got: " ^ store_error_to_string err)
   | Ok _ -> fail "append_note accepted a corrupt notes log");
  check string "failed append on corrupt notes log leaves schedules.json intact"
    ledger_before (Workspace_core.read_text config (schedules_path config))
;;

let test_notes_split_works_on_memory_backend () =
  with_workspace @@ fun filesystem ->
  let memory =
    { filesystem with
      Workspace_utils.backend = Workspace_utils.Memory (Backend.Memory.create ())
    }
  in
  let request = insert_ok memory (make_request ~schedule_id:"mem-notes" ()) in
  let n1, c1 =
    store_ok "mem note 1"
      (append_note memory ~schedule_id:request.schedule_id ~author_id:"operator"
         ~author_kind:Human_operator ~body:"mem-first" ~now:200.0)
  in
  let n2, c2 =
    store_ok "mem note 2"
      (append_note memory ~schedule_id:request.schedule_id ~author_id:"operator"
         ~author_kind:Human_operator ~body:"mem-second" ~now:150.0)
  in
  check int "first memory count" 1 c1;
  check int "second memory count" 2 c2;
  check bool "distinct memory note ids" false (String.equal n1.note_id n2.note_id);
  check (list string) "memory notes read oldest first" [ "mem-second"; "mem-first" ]
    (List.map (fun (n : schedule_note) -> n.body)
       (read_notes_for_schedule memory ~schedule_id:request.schedule_id))
;;

let suites =
  [ ( "lifecycle"
    , [ test_case "non-scheduled initial status rejected" `Quick
            test_store_rejects_non_scheduled_initial_status
      ; test_case "cancel request marks cancelled" `Quick
            test_cancel_request_marks_cancelled
      ; test_case "a request the reader would refuse is not written" `Quick
            test_a_request_the_reader_would_refuse_is_not_written
      ; test_case "a reason blank in the ledger withdraws no wake" `Quick
            test_a_reason_blank_in_the_ledger_withdraws_no_wake
      ; test_case "cancel_matching withdraws queued wakes atomically under lock" `Quick
            test_cancel_matching_withdrawal_respects_running_and_failure
      ; test_case "running wake stays live across refused cancel" `Quick
            test_running_wake_is_settleable_so_prune_keeps_it
      ; test_case "legacy running wake against cancelled schedule is disposed by sweep" `Quick
            test_legacy_running_wake_against_cancelled_schedule_is_disposed_by_sweep
      ] )
  ; ( "due"
    , [ test_case "due candidates dispatch without scheduler authorization state" `Quick
            test_due_candidates_dispatch_without_scheduler_authorization_state
      ; test_case "due candidate starts without authorization state" `Quick
            test_due_candidate_starts_without_authorization_state
      ; test_case "refresh_due expires scheduled and due" `Quick
            test_refresh_due_expires_scheduled_and_due
      ; test_case "insert and update reject expiry before reachable due" `Quick
            test_insert_and_update_reject_expiry_before_reachable_due
      ; test_case "reschedule due recurring rows" `Quick
            test_reschedule_due_recurring_advances_only_matching_recurring_rows
      ; test_case "reschedule due cron rows" `Quick
            test_reschedule_due_cron_advances_to_next_match
      ; test_case "a repeated wall time has one wake" `Quick test_repeated_clock_wakes_once
      ; test_case "an unreadable region stops without counting a new occurrence" `Quick
            test_unavailable_region_does_not_count_as_rescheduled
      ; test_case "a missing region does not overwrite an accepted wake" `Quick
            test_accepted_wake_survives_missing_region
      ; test_case "start and accept persist wake record" `Quick
            test_start_and_accept_persist_wake_record
      ; test_case "durable acceptance completes wake receipt" `Quick
            test_accept_running_completes_wake_receipt
      ; test_case "accepted backend commit survives local mirror failure" `Quick
            test_accept_running_keeps_backend_commit_when_local_mirror_fails
      ; test_case "same-clock attempts fence all old settlements" `Quick
            test_same_clock_attempts_fence_all_old_settlements
      ; test_case "repeated failed verdicts preserve exact receipts" `Quick
            test_repeated_failed_verdicts_preserve_exact_receipts
      ; test_case "terminal attempts require typed exact verdicts" `Quick
            test_terminal_attempt_requires_typed_exact_verdict
      ; test_case "stale candidates and later occurrences are fenced" `Quick
            test_stale_candidates_and_later_occurrences_are_fenced
      ; test_case "attempt authority refuses mirror-only and duplicate ids" `Quick
            test_attempt_authority_refuses_missing_primary_and_duplicate_ids
      ; test_case "legacy recovery does not invent attempt authority" `Quick
            test_legacy_recovery_does_not_invent_attempt_authority
      ; test_case "attempt capability survives primary failure but not scope change" `Quick
            test_attempt_capability_survives_primary_failure_but_not_scope_change
      ; test_case "startup recovery returns only running schedule to due" `Quick
            test_startup_recovery_returns_only_running_schedule_to_due
      ; test_case "startup recovery ignores wall-clock rollback" `Quick
            test_startup_recovery_uses_exact_occurrence_across_clock_rollback
      ; test_case "fail due candidate records failed wake" `Quick
            test_fail_due_candidate_records_failed_wake
      ; test_case "recurring occurrences remain dispatchable" `Quick
            test_recurring_occurrences_remain_dispatchable
      ; test_case "terminal wakes are bounded per schedule" `Quick
            test_terminal_wakes_are_bounded_per_schedule
      ; test_case "wake list is scoped to its instance, newest first" `Quick
            test_wake_list_is_scoped_to_its_instance_and_newest_first
      ; test_case "prune deletes terminal request and wake receipt"
            `Quick test_prune_deletes_terminal_request_and_wake_receipt
      ; test_case "find_schedule and notes_for_schedule use prepared indexes"
            `Quick test_find_schedule_and_notes_for_schedule_use_prepared_indexes
      ; test_case "ids beginning with a string are counted exactly" `Quick
            test_schedule_ids_beginning_with_a_string_are_counted_exactly
      ; test_case "prune removes orphan wakes without terminal requests"
            `Quick test_prune_removes_orphan_wakes_without_terminal_requests
      ; test_case
            "prune scopes wake receipt ownership by schedule instance"
            `Quick
            test_prune_does_not_bind_orphan_receipt_to_reused_public_id
      ; test_case "contract vocabularies own strings and errors" `Quick
            test_contract_vocabularies_own_strings_and_errors
      ; test_case "notes live in separate append-only jsonl not schedules.json" `Quick
            test_notes_live_in_separate_append_only_jsonl_not_schedules_json
      ; test_case "failed note publication leaves both ledgers alone" `Quick
            test_note_append_failure_leaves_both_ledgers_alone
      ; test_case "invalid schedule ledger fields block writes" `Quick
            test_invalid_ledger_fields_block_mutation
      ; test_case "inline notes in both ledgers are corrupt" `Quick
            test_inline_notes_in_both_ledgers_are_corrupt
      ; test_case "corrupt notes log fails closed and torn tail recovers" `Quick
            test_corrupt_notes_log_fails_closed_and_torn_tail_recovers
      ; test_case "notes split works on memory backend" `Quick
            test_notes_split_works_on_memory_backend
      ] )
  ]
