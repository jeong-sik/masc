open Alcotest
open Schedule_domain
open Schedule_store
open Test_schedule_store_fixture

(* A schedule that finished leaves the ledger for the finished file, with its
   wakes. What a reader sees is the same state in either place. *)

let stored_ids config path =
  match state_of_yojson (Workspace_core.read_json config path) with
  | Ok state ->
    List.sort String.compare
      (List.map (fun (request : schedule_request) -> request.schedule_id) state.schedules)
  | Error detail -> fail detail
;;

let status_of config ~schedule_id =
  match get_schedule config ~schedule_id with
  | Some request -> request.status
  | None -> fail (schedule_id ^ " is not in the store")
;;

let wakes_of (state : state) ~schedule_id =
  List.filter (fun (wake : wake_record) -> String.equal wake.schedule_id schedule_id) state.wakes
;;

let live = "live"
let finished = "finished"

(* One schedule that recurs, and one that ran once and finished. *)
let with_one_finished f =
  with_workspace
  @@ fun config ->
  ignore (insert_ok config (make_request ~schedule_id:finished ()));
  ignore (store_ok "mark due" (refresh_due config ~now:201.0));
  let started = store_ok "start" (start_request config ~now:202.0 ~schedule_id:finished) in
  ignore (store_ok "accept" (accept_running config ~now:203.0 ~attempt:started.attempt ()));
  ignore
    (insert_ok config
       (make_request ~schedule_id:live ~recurrence:(Interval { interval_sec = 60 }) ()));
  f config
;;

let test_a_step_of_a_live_schedule_leaves_the_finished_file () =
  with_one_finished
  @@ fun config ->
  let finished_path = finished_schedules_path config in
  check (list string) "the ledger holds what can still run" [ live ]
    (stored_ids config (schedules_path config));
  check (list string) "the finished file holds the other" [ finished ]
    (stored_ids config finished_path);
  let written = File_version_cache.version_of_path finished_path in
  ignore (store_ok "mark due" (refresh_due config ~now:204.0));
  let started = store_ok "start" (start_request config ~now:205.0 ~schedule_id:live) in
  ignore (store_ok "accept" (accept_running config ~now:206.0 ~attempt:started.attempt ()));
  check bool "an occurrence of the live one does not write the finished file" true
    (Option.equal File_version_cache.same_version written
       (File_version_cache.version_of_path finished_path));
  let state = read_state config in
  check int "a reader finds both schedules" 2 (List.length state.schedules);
  List.iter
    (fun schedule_id ->
       check int (schedule_id ^ " has its wake") 1 (List.length (wakes_of state ~schedule_id)))
    [ live; finished ]
;;

let write_state_as_one_ledger config (state : state) =
  write_attempt_fixture config state;
  Workspace_core.delete_path config (finished_schedules_path config)
;;

(* An earlier build kept every schedule in the ledger. *)
let test_finished_schedules_of_one_ledger_move_at_the_next_write () =
  with_one_finished
  @@ fun config ->
  let before = read_state config in
  write_state_as_one_ledger config before;
  check bool "the ledger alone reads the same" true
    (List.equal ( = ) (read_state config).schedules before.schedules
     && List.equal ( = ) (read_state config).wakes before.wakes);
  ignore (insert_ok config (make_request ~schedule_id:"next" ()));
  check (list string) "the ledger holds what can still run" [ live; "next" ]
    (stored_ids config (schedules_path config));
  check (list string) "the finished one moved" [ finished ]
    (stored_ids config (finished_schedules_path config));
  check int "with its wake" 1
    (List.length (wakes_of (read_state config) ~schedule_id:finished))
;;

(* The finished file is written first. A ledger write that does not follow
   leaves the mutation undone: the row in the ledger is the committed one. *)
let test_a_ledger_that_does_not_follow_undoes_the_finish () =
  with_one_finished
  @@ fun config ->
  let staging = Masc_test_deps.write_stage (schedules_path config) in
  Unix.mkdir staging 0o755;
  (match cancel_request config ~schedule_id:live with
   | Error (Persistence_failed _) -> ()
   | Error err -> fail (store_error_to_string err)
   | Ok _ -> fail "a cancel whose ledger write failed was accepted");
  Unix.rmdir staging;
  check (list string) "both files hold it" [ finished; live ]
    (stored_ids config (finished_schedules_path config));
  check_status "and it is still scheduled" Scheduled (status_of config ~schedule_id:live);
  check int "read once" 2 (List.length (read_state config).schedules);
  ignore (store_ok "cancel again" (cancel_request config ~schedule_id:live));
  check_status "the next cancel takes effect" Cancelled (status_of config ~schedule_id:live);
  check (list string) "and it left the ledger" [] (stored_ids config (schedules_path config))
;;

let test_an_unreadable_finished_file_is_kept () =
  with_one_finished
  @@ fun config ->
  let finished_path = finished_schedules_path config in
  let broken = "{unreadable finished file" in
  Workspace_core.write_text config finished_path broken;
  (match read_state_observed config with
   | Ok (state, Recovery_mirror Finished_unusable) ->
     check (list string) "what can still run is read from the mirror" [ live ]
       (List.map (fun (request : schedule_request) -> request.schedule_id) state.schedules)
   | Ok (_, (Primary_ledger | Uninitialized | Recovery_mirror (Primary_missing | Primary_unusable)))
     -> fail "the finished file was not named"
   | Error err -> fail (read_error_to_string err));
  (match cancel_request config ~schedule_id:live with
   | Error (Primary_ledger_unavailable Finished_unusable) -> ()
   | Error err -> fail (store_error_to_string err)
   | Ok _ -> fail "a mutation was accepted beside an unreadable finished file");
  check string "its bytes are kept" broken (Workspace_core.read_text config finished_path)
;;

let test_a_finished_file_without_a_ledger_is_not_a_new_store () =
  with_one_finished
  @@ fun config ->
  Workspace_core.delete_path config (schedules_path config);
  Workspace_core.delete_path config (schedules_recovery_path config);
  (match insert_request config ~runner_tick_sec (make_request ~schedule_id:"next" ()) with
   | Error (Corrupt_ledger _) -> ()
   | Error err -> fail (store_error_to_string err)
   | Ok _ -> fail "a lost ledger was started over");
  check (list string) "the finished file is kept" [ finished ]
    (stored_ids config (finished_schedules_path config))
;;

let suites =
  [ ( "finished schedules"
    , [ test_case "a step of a live schedule leaves the finished file" `Quick
          test_a_step_of_a_live_schedule_leaves_the_finished_file
      ; test_case "finished schedules of one ledger move at the next write" `Quick
          test_finished_schedules_of_one_ledger_move_at_the_next_write
      ; test_case "a ledger that does not follow undoes the finish" `Quick
          test_a_ledger_that_does_not_follow_undoes_the_finish
      ; test_case "an unreadable finished file is kept" `Quick
          test_an_unreadable_finished_file_is_kept
      ; test_case "a finished file without a ledger is not a new store" `Quick
          test_a_finished_file_without_a_ledger_is_not_a_new_store
      ] )
  ]
;;
