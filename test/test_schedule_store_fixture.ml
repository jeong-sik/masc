open Alcotest
open Schedule_domain
open Schedule_store

(* Fixture tick for create and modify: the runner's floor tick, below every
   interval these fixtures declare, so the runner-tick check never refuses one
   of them. *)
let runner_tick_sec = 1.0

let schedules_path config =
  Filename.concat (Workspace_utils.masc_dir config) "schedules.json"
;;

let finished_schedules_path config =
  Filename.concat (Workspace_utils.masc_dir config) Schedule_store.finished_schedules_filename
;;

let schedule_notes_path config =
  Filename.concat (Workspace_utils.masc_dir config) Schedule_store.schedule_notes_filename
;;

(* Most cases here are about what becomes Due, not about what leaves the
   ledger, so they pass the library's own window. The retention cases below
   call [Schedule_store.refresh_due] with the window they mean. *)
let refresh_due config ~now =
  Schedule_store.refresh_due config ~now
    ~retention_days:Schedule_store.terminal_schedule_retention_days
;;

let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = Filename.temp_dir "schedule_store_test" "" in
  Eio.Switch.run
  @@ fun sw ->
  Eio.Switch.on_release sw (fun () -> Masc_test_deps.cleanup_test_workspace dir);
  let config = Workspace_core.default_config dir in
  ignore (Workspace_core.init config ~agent_name:(Some "test"));
  f config
;;

let schedules_recovery_path config = schedules_path config ^ ".last-good"

let human ?display_name id = { id; kind = Human_operator; display_name }

(* This library holds no Keeper queue, so the cases here withdraw nothing.
   Withdrawing the queued wake is covered through the cancel tool in
   test_schedule_consumer_dispatch. *)
let cancel_request config ~schedule_id =
  match make_cancellation ~cancelled_by:(human "operator") ~reason:"store test cancel" with
  | Error msg -> fail ("cancellation fixture rejected: " ^ msg)
  | Ok cancellation ->
    Schedule_store.cancel_request
      config
      ~authority:Operator_authority
      ~schedule_id
      ~cancellation
      ~withdraw_queued_wakes:(fun _request _cancellation -> Ok ())
;;

let payload_json () =
  `Assoc
    [ "kind", `String "consumer.note"
    ; "body", `Assoc [ "text", `String "ship later" ]
    ]
;;

let make_request
  ?(schedule_id = "sched-1")
  ?expires_at
  ?recurrence
  ()
  =
  match
    create_request ~schedule_id ~requested_by:(human "requester")
      ~scheduled_by:(human "scheduler") ~requested_at:100.0 ~due_at:200.0
      ?expires_at ~payload:(payload_json ()) ~source:Operator_request ?recurrence ()
  with
  | Ok request -> request
  | Error msg -> fail msg
;;

let insert_ok config request =
  match insert_request config ~runner_tick_sec request with
  | Ok stored -> stored
  | Error err -> fail (store_error_to_string err)
;;

let store_ok label = function
  | Ok value -> value
  | Error err -> fail (label ^ ": " ^ store_error_to_string err)
;;

let current_candidate config ~schedule_id =
  match get_schedule config ~schedule_id with
  | Some request -> request
  | None -> fail "fixture candidate disappeared"
;;

let start_request ?started_at config ~now ~schedule_id =
  start_due_candidate ?started_at config ~now
    ~candidate:(current_candidate config ~schedule_id)
;;

let check_error label expected = function
  | Ok _ -> fail (label ^ ": expected error")
  | Error actual ->
    check string label (store_error_to_string expected) (store_error_to_string actual)
;;

let check_status label expected actual =
  check string label (schedule_status_to_string expected) (schedule_status_to_string actual)
;;

let recovery_path config = schedules_path config ^ ".last-good"

(* Corrupt both the primary and the .last-good recovery file. After [insert_ok],
   [write_state] has produced a parseable .last-good, so we overwrite both files
   with non-JSON to simulate out-of-band corruption (e.g. partial write / schema
   evolution). *)
let corrupt_both config =
  Workspace_core.write_text config (schedules_path config) "{not json";
  Workspace_core.write_text config (recovery_path config) "}also not json"
;;

let write_attempt_fixture config (state : Schedule_store.state) =
  let json = `Assoc
    [ "version", `Int state.version; "updated_at", `Float state.updated_at
    ; "schedules", `List (List.map schedule_request_to_yojson state.schedules)
    ; "wakes", `List (List.map wake_record_to_yojson state.wakes) ] in
  Workspace_core.write_text config (schedules_path config) (Yojson.Safe.to_string json)
;;

let rec with_due_at value = function
  | `Assoc fields ->
    `Assoc
      (List.map
         (fun (key, field) ->
           if String.equal key "due_at" then key, value else key, with_due_at value field)
         fields)
  | `List items -> `List (List.map (with_due_at value) items)
  | json -> json
;;

let note_on config ~schedule_id ~now =
  match
    append_note config ~schedule_id ~author_id:"operator" ~author_kind:Human_operator
      ~body:"looked at this" ~now
  with
  | Ok _ -> ()
  | Error err -> fail ("note: " ^ store_error_to_string err)
;;
