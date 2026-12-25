open Alcotest
open Masc

let tr_ok body : Keeper_msg_async.answer =
  { disposition = Tool_result.Completed (); output = `String body }
;;

let caller = "keeper-msg-test-caller"

(* The receipt is written, and nobody is woken for it. *)
let tell _ = Ok ()
let submit = Keeper_msg_async.submit ~tell ~wake:ignore
let submit_with ops = Keeper_msg_async.For_testing.submit ops ~tell ~wake:ignore

(* A [tell] that keeps what it was given, the last one first. *)
let telling () =
  let told = ref [] in
  let tell (run : Keeper_msg_async.ended Keeper_msg_async.record) =
    told := run :: !told;
    Ok ()
  in
  told, tell
;;

let accepted_request_id = function
  | Ok request_id -> request_id
  | Error error ->
    Alcotest.failf
      "keeper_msg submission rejected: %s"
      (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
;;

let describe : Keeper_msg_async.load_result -> string = function
  | Found (Open run) -> Keeper_msg_async.opened_to_string run.state
  | Found (Closed run) ->
    Yojson.Safe.to_string (Keeper_msg_async_record.ended_to_json run)
  | Absent -> "absent"
  | Unreadable reason -> "unreadable: " ^ reason
  | Rejected rejection ->
    Keeper_msg_async.access_rejection_to_json rejection |> Yojson.Safe.to_string
;;

let wait_for_answer clock ~base_path request_id =
  let rec loop remaining =
    match Keeper_msg_async.load_canonical_request ~base_path ~caller request_id with
    | Found (Closed ({ state = { ending = Answered answer; _ }; _ } as run)) -> run, answer
    | loaded when remaining <= 0 ->
      Alcotest.failf "request %s did not complete: %s" request_id (describe loaded)
    | _ ->
      Eio.Time.sleep clock 0.01;
      loop (remaining - 1)
  in
  loop 100
;;

(* #29024: these waits used to sample the store in a loop -- originally
   spinning on [Eio.Fiber.yield], which only reschedules fibers already
   runnable in this domain and so handed no time at all to the separate OS
   thread that produces the transition ([Eio_guard.run_in_systhread] in
   keeper_fs.ml).

   [f] is invoked after the Running status is committed, so entering [f] IS the
   signal for a worker start.

   The deadline below is a failure detector, not the wait: without it a
   transition that never comes would hang the run instead of failing it. *)
let signal_deadline_seconds = 10.0

let await_signal clock ~what promise =
  match
    Eio.Time.with_timeout clock signal_deadline_seconds (fun () ->
      Ok (Eio.Promise.await promise))
  with
  | Ok value -> value
  | Error `Timeout ->
    failwith
      (Printf.sprintf "%s did not signal within %.0fs" what signal_deadline_seconds)
;;

(* #30627: a directory that a [Keeper_msg_async] worker writes to is removed
   only after the [Eio.Switch.run] hosting that worker has returned, so the
   switch goes inside [Fun.protect ~finally], never around it. Workers are
   daemon fibers: when the case body returns, the switch cancels the ones still
   running and waits for them, and their durable writes run on a systhread that
   can still be creating files in the directory at that moment. A [~finally]
   inside the switch let the removal race those writes, raise ENOTEMPTY, and turn a
   passing case into [Fun.Finally_raised]. *)
let temp_dir prefix =
  let path = Filename.temp_file prefix "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  Unix.realpath path
;;

let with_eio_env f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Eio_guard.enable ();
  Fun.protect
    ~finally:(fun () ->
      (* Keeper_msg_async keeps three process-wide tables: the runs it holds
         and the two lane tables. Clearing here covers every case, including
         ones added later. *)
      Keeper_msg_async.For_testing.clear ();
      Fs_compat.clear_fs ();
      Eio_guard.disable ())
    (fun () -> f env)
;;

let test_keeper_msg_async_persistence_lane_samples_are_unique () =
  let samples = Keeper_msg_async.For_testing.persistence_lane_samples () in
  let assert_sample metric expected_kind =
    let name = Keeper_metrics.to_string metric in
    let matching =
      List.filter
        (fun (sample : Otel_metrics.sample) ->
           String.equal sample.name name && sample.labels = [])
        samples
    in
    match matching with
    | [ sample ] ->
      check bool (name ^ " kind") true (sample.kind = expected_kind);
      check bool (name ^ " nonnegative") true (sample.value >= 0.0)
    | matches ->
      failf "%s direct sample count=%d" name (List.length matches)
  in
  assert_sample Keeper_metrics.PersistenceLaneWaits Otel_metrics.Counter;
  assert_sample Keeper_metrics.PersistenceLanePending Otel_metrics.Gauge;
  assert_sample Keeper_metrics.PersistenceLaneInFlight Otel_metrics.Gauge;
  check int "only the three direct lane samples" 3 (List.length samples)
;;

let test_keeper_msg_async_roundtrip () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let base_path = temp_dir "keeper-msg-async-roundtrip-" in
  let given = tr_ok (Yojson.Safe.to_string (`Assoc [ "kind", `String "done" ])) in
  let request_id =
    submit
      ~background_sw:sw
      ~base_path
      ~caller
      ~keeper_name:"alpha.with.dot"
      ~f:(fun ~request_id:_ _request_sw ->
        Eio.Fiber.yield ();
        given)
      ()
    |> accepted_request_id
  in
  let run, answer = wait_for_answer clock ~base_path request_id in
  Alcotest.(check string) "submitted_by is recorded" caller run.submitted_by;
  Alcotest.(check string)
    "base_path stored as canonical identity"
    (Fs_compat.realpath base_path)
    run.base_path;
  Alcotest.(check string) "dotted keeper name accepted" "alpha.with.dot"
    (Keeper_id.Keeper_name.to_string run.keeper_name);
  Alcotest.(check bool) "the answer is recorded as text" true (answer = given);
  match
    Keeper_msg_async.load_canonical_request ~base_path ~caller:"different-caller" request_id
  with
  | Keeper_msg_async.Rejected Keeper_msg_async.Caller_mismatch -> ()
  | _ -> Alcotest.fail "cross-caller read must be rejected"
;;

let test_keeper_msg_async_keeps_structured_answer () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let base_path = temp_dir "keeper-msg-async-done-" in
  let given : Keeper_msg_async.answer =
    { disposition = Tool_result.Failed ()
    ; output = `Assoc [ "kind", `String "done"; "body", `Null ]
    }
  in
  let request_id =
    submit
      ~background_sw:sw
      ~base_path
      ~caller
      ~keeper_name:"beta"
      ~f:(fun ~request_id:_ _request_sw -> given)
      ()
    |> accepted_request_id
  in
  let (_ : Keeper_msg_async.ended Keeper_msg_async.record), answer =
    wait_for_answer clock ~base_path request_id
  in
  Alcotest.(check bool) "the disposition and the payload come back" true (answer = given)
;;

let test_keeper_msg_async_survives_submitter_turn_switch () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun root_sw ->
  let clock = Eio.Stdenv.clock env in
  let base_path = temp_dir "keeper-msg-root-lifetime-" in
  let worker_started, resolve_worker_started = Eio.Promise.create () in
  let release_worker, resolve_release_worker = Eio.Promise.create () in
  let request_switch_is_turn_switch = Atomic.make true in
  let request_id =
    Eio.Switch.run
    @@ fun turn_sw ->
    let request_id =
      submit
        ~background_sw:root_sw
        ~base_path
        ~caller
        ~keeper_name:"root-lifetime"
        ~f:(fun ~request_id:_ request_sw ->
          Atomic.set request_switch_is_turn_switch (request_sw == turn_sw);
          Eio.Promise.resolve resolve_worker_started ();
          Eio.Promise.await release_worker;
          tr_ok "{}")
        ()
      |> accepted_request_id
    in
    Eio.Promise.await worker_started;
    request_id
  in
  Alcotest.(check bool)
    "request uses a per-entry switch, not the submitter turn switch"
    false
    (Atomic.get request_switch_is_turn_switch);
  Eio.Promise.resolve resolve_release_worker ();
  let (_ : Keeper_msg_async.ended Keeper_msg_async.record * Keeper_msg_async.answer) =
    wait_for_answer clock ~base_path request_id
  in
  ()
;;

let test_keeper_msg_async_resolves_server_root_switch () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun root_sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw:root_sw
  @@ fun () ->
  Eio.Switch.run
  @@ fun turn_sw ->
  Eio_context.with_turn_switch turn_sw
  @@ fun () ->
  match Keeper_msg_async.server_background_switch () with
  | Error error ->
      Alcotest.failf
        "server background switch rejected: %s"
        (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
  | Ok resolved ->
      Alcotest.(check bool) "server root is selected" true (resolved == root_sw);
      Alcotest.(check bool) "turn-local switch is not selected" false (resolved == turn_sw)
;;

let test_keeper_msg_async_does_not_accept_failed_initial_persistence () =
  with_eio_env
  @@ fun _env ->
  Eio.Switch.run
  @@ fun background_sw ->
  let base_path = Filename.temp_file "keeper-msg-non-directory-base-" "" in
  Fun.protect
    ~finally:(fun () -> Sys.remove base_path)
    (fun () ->
       let worker_ran = Atomic.make false in
       match
         submit
           ~background_sw
           ~base_path
           ~caller
           ~keeper_name:"initial-persist-failure"
           ~f:(fun ~request_id:_ _request_sw ->
             Atomic.set worker_ran true;
             tr_ok "{}")
           ()
       with
       | Error
           (Keeper_msg_async.Submit_rejected
              (Keeper_msg_async.Invalid_base_path _)) ->
         Alcotest.(check bool) "worker was not started" false (Atomic.get worker_ran)
       | Error error ->
         Alcotest.failf
           "expected invalid base path rejection, got %s"
           (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
       | Ok (_ : string) -> Alcotest.fail "request was not durably rejected")
;;

let fail_once_on_write_stage expected =
  let armed = Atomic.make true in
  fun actual ->
    if actual = expected && Atomic.compare_and_set armed true false
    then failwith "synthetic durable write failure"
;;

let test_keeper_msg_async_request_id_collision_uses_reservation_index () =
  with_eio_env
  @@ fun env ->
  let base_path = temp_dir "keeper-msg-reservation-collision-" in
  Fun.protect
    ~finally:(fun () ->
      Keeper_msg_async.For_testing.clear ();
      Fs_compat.remove_tree base_path)
    (fun () ->
       Eio.Switch.run
       @@ fun sw ->
       let generated = Atomic.make 0 in
       let generate_request_id () =
         match Atomic.fetch_and_add generated 1 with
         | 0 | 1 -> "kmsg-reserved-collision"
         | ordinal -> Printf.sprintf "kmsg-reserved-unique-%d" ordinal
       in
       let first_at_write, resolve_first_at_write = Eio.Promise.create () in
       let release_mutex = Mutex.create () in
       let release_condition = Condition.create () in
       let release_first = ref false in
       let release_first_write () =
         Stdlib.Mutex.protect release_mutex (fun () ->
           if not !release_first
           then (
             release_first := true;
             Condition.broadcast release_condition))
       in
       let block_first = Atomic.make true in
       let before_durable_write stage =
         if
           stage = Keeper_fs.Payload_write
           && Atomic.compare_and_set block_first true false
         then (
           Eio.Promise.resolve resolve_first_at_write ();
           Mutex.lock release_mutex;
           Fun.protect
             ~finally:(fun () -> Mutex.unlock release_mutex)
             (fun () ->
                while not !release_first do
                  Condition.wait release_condition release_mutex
                done))
       in
       let request_ops =
         Keeper_msg_async.For_testing.make_request_ops
           ~before_durable_write
           ~generate_request_id
           ()
       in
       let first_result, resolve_first_result = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         Eio.Promise.resolve
           resolve_first_result
           (submit_with
              request_ops
              ~background_sw:sw
              ~base_path
              ~caller
              ~keeper_name:"reservation-first"
              ~f:(fun ~request_id:_ _ -> tr_ok "{}")
              ()));
       Fun.protect
         ~finally:release_first_write
         (fun () ->
            Eio.Promise.await first_at_write;
            let second_request_id =
              submit_with
                request_ops
                ~background_sw:sw
                ~base_path
                ~caller
                ~keeper_name:"reservation-second"
                ~f:(fun ~request_id:_ _ -> tr_ok "{}")
                ()
              |> accepted_request_id
            in
            release_first_write ();
            let first_request_id =
              Eio.Promise.await first_result |> accepted_request_id
            in
            Alcotest.(check string)
              "first request keeps deterministic id"
              "kmsg-reserved-collision"
              first_request_id;
            Alcotest.(check bool)
              "second request skips in-memory collision before disk publication"
              true
              (not (String.equal first_request_id second_request_id));
            Alcotest.(check bool) "generator retried collision" true
              (Atomic.get generated >= 3)))
;;

let fail_once_on_remove_stage expected =
  let armed = Atomic.make true in
  fun actual ->
    if actual = expected && Atomic.compare_and_set armed true false
    then failwith "synthetic durable remove failure"
;;

let refused_submission ~request_ops ~base_path ~keeper_name =
  Eio.Switch.run
  @@ fun background_sw ->
  let worker_ran = Atomic.make false in
  (match
     submit_with
       request_ops
       ~background_sw
       ~base_path
       ~caller
       ~keeper_name
       ~f:(fun ~request_id:_ _request_sw ->
         Atomic.set worker_ran true;
         tr_ok "{}")
       ()
   with
   | Error (Keeper_msg_async.Initial_persistence_failed _) -> ()
   | Error error ->
     Alcotest.failf
       "unexpected initial failure: %s"
       (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
   | Ok (_ : string) -> Alcotest.fail "an uncertain write was accepted");
  Alcotest.(check bool) "worker was not started" false (Atomic.get worker_ran);
  Alcotest.(check int) "this process holds no run" 0
    (Keeper_msg_async.For_testing.held_run_count ())
;;

let open_run_ids ~base_path =
  match Keeper_msg_async.read_durable_active_inventory ~base_path with
  | Ok { entries; record_errors = [] } ->
    List.map
      (fun (run : Keeper_msg_async.opened Keeper_msg_async.record) -> run.request_id)
      entries
  | Ok _ | Error _ -> Alcotest.fail "the open runs could not be read"
;;

let test_keeper_msg_async_initial_post_publish_failure_rolls_back () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-initial-rollback-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       refused_submission
         ~request_ops:
           (Keeper_msg_async.For_testing.make_request_ops
              ~before_durable_write:
                (fail_once_on_write_stage
                   Keeper_fs.Parent_directory_fsync_after_rename)
              ())
         ~base_path
         ~keeper_name:"initial-rollback";
       Alcotest.(check (list string)) "no open record stays" [] (open_run_ids ~base_path))
;;

let test_keeper_msg_async_refused_run_whose_record_stays_never_started () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-initial-uncertain-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       refused_submission
         ~request_ops:
           (Keeper_msg_async.For_testing.make_request_ops
              ~before_durable_write:
                (fail_once_on_write_stage
                   Keeper_fs.Parent_directory_fsync_after_rename)
              ~before_durable_remove:(fail_once_on_remove_stage Keeper_fs.Unlink)
              ())
         ~base_path
         ~keeper_name:"initial-uncertain";
       Alcotest.(check int) "the record could not be taken back" 1
         (List.length (open_run_ids ~base_path));
       let told, tell = telling () in
       let report = Keeper_msg_async.settle_open_runs ~tell ~base_path in
       Alcotest.(check int) "the next pass closes it" 1 report.never_started;
       (match !told with
        | [ { state = { ending = Never_started _; _ }; _ } ] -> ()
        | _ -> Alcotest.fail "the Keeper was not told that the run never started");
       Alcotest.(check (list string)) "and no open record stays" [] (open_run_ids ~base_path))
;;


let test_keeper_msg_async_running_write_failure_starts_no_command () =
  with_eio_env
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let base_path = temp_dir "keeper-msg-running-write-failure-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let payload_writes = Atomic.make 0 in
       let worker_ran = Atomic.make false in
       let closed, resolve_closed = Eio.Promise.create () in
       let request_ops =
         Keeper_msg_async.For_testing.make_request_ops
           ~before_durable_write:(fun stage ->
             if stage = Keeper_fs.Payload_write
             then (
               let ordinal = Atomic.fetch_and_add payload_writes 1 + 1 in
               if ordinal = 2
               then failwith "synthetic Running persistence failure"))
           ()
       in
       let told, tell = telling () in
       Eio.Switch.run (fun background_sw ->
         let (_ : string) =
           Keeper_msg_async.For_testing.submit
             request_ops
             ~tell
             ~wake:(fun run -> Eio.Promise.resolve resolve_closed run)
             ~background_sw
             ~base_path
             ~caller
             ~keeper_name:"running-write-failure"
             ~f:(fun ~request_id:_ _request_sw ->
               Atomic.set worker_ran true;
               tr_ok "{}")
             ()
           |> accepted_request_id
         in
         match await_signal clock ~what:"the closed run" closed with
         | { state = { ending = Never_started { reason }; _ }; _ } ->
           Alcotest.(check bool) "the reason is the failed write" true
             (String_util.string_contains_substring
                ~needle:"synthetic Running persistence failure"
                reason)
         | _ -> Alcotest.fail "a run that never started was told otherwise");
       Alcotest.(check bool) "the command was not handed over" false
         (Atomic.get worker_ran);
       Alcotest.(check int) "its Keeper is told once" 1 (List.length !told))
;;

let test_keeper_msg_async_pass_closes_only_runs_without_a_worker () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let entered_worker, notify_entered_worker = Eio.Promise.create () in
  let base_path = temp_dir "keeper-msg-async-recover-sweep-" in
  let never, _resolver = Eio.Promise.create () in
  let request_id =
    submit
      ~background_sw:sw
      ~base_path
      ~caller
      ~keeper_name:"sweep"
      ~f:(fun ~request_id:_ _request_sw ->
        Eio.Promise.resolve notify_entered_worker ();
        Eio.Promise.await never)
      ()
    |> accepted_request_id
  in
  await_signal clock ~what:"worker start" entered_worker;
  let told, tell = telling () in
  let record_path location =
    match location ~base_path ~request_id with
    | Some path -> path
    | None -> Alcotest.fail "expected a safe record path"
  in
  let active_path = record_path Keeper_msg_async.For_testing.active_record_path in
  let terminal_path = record_path Keeper_msg_async.For_testing.terminal_record_path in
  let expect_running what =
    match Keeper_msg_async.load_canonical_request ~base_path ~caller request_id with
    | Found (Open { state = Running; _ }) -> ()
    | loaded -> Alcotest.failf "%s: %s" what (describe loaded)
  in
  let report = Keeper_msg_async.settle_open_runs ~tell ~base_path in
  Alcotest.(check int) "a run whose worker goes on is left alone" 0 report.cut_off;
  Alcotest.(check int) "and nobody is told about it" 0 (List.length !told);
  expect_running "the running run did not stay open";
  Keeper_msg_async.For_testing.clear ();
  expect_running "a read closed a run it does not hold";
  let report = Keeper_msg_async.settle_open_runs ~tell ~base_path in
  Alcotest.(check int) "a run without a worker is cut off" 1 report.cut_off;
  Alcotest.(check int) "its Keeper is told once" 1 (List.length !told);
  Alcotest.(check bool) "the open record is removed" false (Sys.file_exists active_path);
  Alcotest.(check bool) "the end record stays" true (Sys.file_exists terminal_path);
  match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
  | Found (Closed { state = { ending = Cut_off { reason }; _ }; _ }) ->
    Alcotest.(check bool) "and says why" true (String.length reason > 0)
  | loaded -> Alcotest.failf "expected a run that was cut off: %s" (describe loaded)
;;

let test_keeper_msg_async_cancelled_worker_is_cut_off_and_told () =
  with_eio_env
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let entered_worker, notify_entered_worker = Eio.Promise.create () in
  let base_path = temp_dir "keeper-msg-async-cancel-" in
  let told, tell = telling () in
  (* The switch teardown at the end of this block is what cancels the worker,
     and it returns after the worker has stopped. *)
  let request_id =
    Eio.Switch.run
    @@ fun sw ->
    let never, _resolver = Eio.Promise.create () in
    let request_id =
      Keeper_msg_async.submit
        ~tell
        ~wake:ignore
        ~background_sw:sw
        ~base_path
        ~caller
        ~keeper_name:"cancelled"
        ~f:(fun ~request_id:_ _request_sw ->
          Eio.Promise.resolve notify_entered_worker ();
          Eio.Promise.await never)
        ()
      |> accepted_request_id
    in
    await_signal clock ~what:"worker start" entered_worker;
    request_id
  in
  Alcotest.(check int) "its Keeper is told before the server is gone" 1
    (List.length !told);
  match Keeper_msg_async.load_canonical_request ~base_path ~caller request_id with
  | Found (Closed { state = { ending = Cut_off { reason }; _ }; _ }) ->
    Alcotest.(check bool) "the reason mentions cancellation" true
      (String_util.string_contains_substring ~needle:"cancelled" (String.lowercase_ascii reason))
  | loaded -> Alcotest.failf "expected a run that was cut off: %s" (describe loaded)
;;

let test_keeper_msg_async_closed_run_leaves_only_its_end_record () =
  with_eio_env
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let base_path = temp_dir "keeper-msg-async-gc-" in
  let request_id =
    submit
      ~background_sw:sw
      ~base_path
      ~caller
      ~keeper_name:"delta"
      ~f:(fun ~request_id:_ _request_sw ->
        Eio.Fiber.yield ();
        tr_ok "{}")
      ()
    |> accepted_request_id
  in
  let (_ : Keeper_msg_async.ended Keeper_msg_async.record * Keeper_msg_async.answer) =
    wait_for_answer clock ~base_path request_id
  in
  let exists location =
    match location ~base_path ~request_id with
    | Some path -> Sys.file_exists path
    | None -> Alcotest.fail "expected a safe record path"
  in
  Alcotest.(check bool) "the end record stays" true
    (exists Keeper_msg_async.For_testing.terminal_record_path);
  Alcotest.(check bool) "the open record is gone" false
    (exists Keeper_msg_async.For_testing.active_record_path);
  Alcotest.(check int) "this process holds nothing of it" 0
    (Keeper_msg_async.For_testing.held_run_count ())
;;

let test_keeper_msg_async_rejects_oversized_request_id () =
  let base_path = temp_dir "keeper-msg-id-limit-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let max_id = String.make 128 'a' in
       let too_long = String.make 129 'a' in
       check
         bool
         "128-char request id accepted"
         true
         (Option.is_some
            (Keeper_msg_async.For_testing.active_record_path
               ~base_path
               ~request_id:max_id));
       check
         (option string)
         "129-char request id rejected"
         None
         (Keeper_msg_async.For_testing.active_record_path ~base_path ~request_id:too_long))
;;

let rec mkdir_p path =
  if not (Sys.file_exists path)
  then (
    mkdir_p (Filename.dirname path);
    try Unix.mkdir path 0o755 with
    | Unix.Unix_error (Unix.EEXIST, _, _) -> ())
;;

type disk_record_location =
  | Active_record
  | Terminal_record

let disk_record_path ~location ~base_path ~request_id =
  match location with
  | Active_record ->
    Keeper_msg_async.For_testing.active_record_path ~base_path ~request_id
  | Terminal_record ->
    Keeper_msg_async.For_testing.terminal_record_path ~base_path ~request_id
;;

let write_disk_record ?(location = Active_record) ~base_path ~request_id content =
  match disk_record_path ~location ~base_path ~request_id with
  | None -> Alcotest.fail "expected safe record path"
  | Some path ->
    mkdir_p (Filename.dirname path);
    Fs_compat.save_file path content
;;

let request_record_json ?(keeper_name = "recovery-test") ~base_path ~request_id ~status
    ~status_fields () =
  `Assoc
    ([ "schema_version", `Int Keeper_msg_async.For_testing.record_schema_version
     ; "request_id", `String request_id
     ; "keeper_name", `String keeper_name
     ; "base_path", `String (Fs_compat.realpath base_path)
     ; "submitted_by", `String caller
     ; "request_context", `Null
     ; "status", `String status
     ; "submitted_at", `Float 1.0
     ]
     @ status_fields)
;;

let write_request_record ?location ?keeper_name ~base_path ~request_id ~status
    ~status_fields () =
  request_record_json
    ?keeper_name
    ~base_path
    ~request_id
    ~status
    ~status_fields
    ()
  |> Yojson.Safe.to_string
  |> write_disk_record ?location ~base_path ~request_id
;;

let require_record_path ~location ~base_path ~request_id =
  match disk_record_path ~location ~base_path ~request_id with
  | Some path -> path
  | None -> Alcotest.fail "expected safe partitioned request path"
;;

let test_keeper_msg_async_exact_load_rejects_outside_symlink_records () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-record-symlink-base-" in
  let outside = temp_dir "keeper-msg-record-symlink-outside-" in
  Fun.protect
    ~finally:(fun () ->
      Fs_compat.remove_tree base_path;
      Fs_compat.remove_tree outside)
    (fun () ->
       [ Active_record; Terminal_record ]
       |> List.iteri (fun index location ->
         let request_id = Printf.sprintf "kmsg_outside_symlink_%d_0" index in
         let status, status_fields =
           match location with
           | Active_record -> "running", []
           | Terminal_record ->
             ( "done"
             , [ "completed_at", `Float 2.0
               ; "ok", `Bool true
               ; "body", `String "outside"
               ] )
         in
         let outside_path = Filename.concat outside (request_id ^ ".json") in
         let outside_content =
           request_record_json
             ~base_path
             ~request_id
             ~status
             ~status_fields
             ()
           |> Yojson.Safe.to_string
         in
         Fs_compat.save_file outside_path outside_content;
         let record_path = require_record_path ~location ~base_path ~request_id in
         mkdir_p (Filename.dirname record_path);
         Unix.symlink outside_path record_path;
         (match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
          | Keeper_msg_async.Unreadable reason ->
            Alcotest.(check bool)
              "symlink rejection is explicit"
              true
              (String.length reason > 0)
          | Keeper_msg_async.Found _ ->
            Alcotest.fail "outside symlink record crossed the BasePath boundary"
          | Keeper_msg_async.Absent ->
            Alcotest.fail "outside symlink record was silently hidden"
          | Keeper_msg_async.Rejected _ ->
            Alcotest.fail "persisted symlink was misclassified as caller input");
         Alcotest.(check bool)
           "canonical record name remains a symlink"
           true
           ((Unix.lstat record_path).st_kind = Unix.S_LNK);
         Alcotest.(check string)
           "outside evidence remains untouched"
           outside_content
           (Fs_compat.load_file outside_path)))
;;

let test_keeper_msg_async_recover_ends_by_what_the_open_record_says () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-active-running-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let queued = "kmsg_open_queued_0_0" in
       let running = "kmsg_open_running_0_0" in
       List.iter
         (fun (request_id, status) ->
            write_request_record ~base_path ~request_id ~status ~status_fields:[] ())
         [ queued, "queued"; running, "running" ];
       let told, tell = telling () in
       let report = Keeper_msg_async.recover ~tell ~base_path in
       Alcotest.(check int) "a queued run never started" 1 report.never_started;
       Alcotest.(check int) "a running run was cut off" 1 report.cut_off;
       Alcotest.(check (list string))
         "both Keepers are told"
         [ queued; running ]
         (List.map
            (fun (run : Keeper_msg_async.ended Keeper_msg_async.record) -> run.request_id)
            !told
          |> List.sort String.compare);
       Alcotest.(check (list string)) "no run stays open" [] (open_run_ids ~base_path);
       let ending request_id =
         match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
         | Found (Closed run) -> run.state.ending
         | loaded -> Alcotest.failf "expected a closed run: %s" (describe loaded)
       in
       match ending queued, ending running with
       | Never_started _, Cut_off _ -> ()
       | _ -> Alcotest.fail "the end records say something else")
;;

let test_keeper_msg_async_saved_end_is_what_a_pass_tells () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-stale-active-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_stale_active_0_0" in
       write_request_record
         ~location:Terminal_record
         ~base_path
         ~request_id
         ~status:"done"
         ~status_fields:
           [ "completed_at", `Float 2.0
           ; "ok", `Bool true
           ; "body", `String "terminal"
           ]
         ();
       write_request_record
         ~location:Active_record
         ~base_path
         ~request_id
         ~status:"running"
         ~status_fields:[]
         ();
       let told, tell = telling () in
       let report = Keeper_msg_async.recover ~tell ~base_path in
       Alcotest.(check int) "the run was answered" 1 report.answered;
       (match !told with
        | [ { state = { ending = Answered answer; completed_at }; _ } ] ->
          Alcotest.(check bool) "the saved answer is told" true
            (answer = tr_ok "terminal" && Float.equal completed_at 2.0)
        | _ -> Alcotest.fail "the Keeper was not told the saved end");
       match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
       | Found (Closed { state = { ending = Answered answer; _ }; _ }) ->
         Alcotest.(check bool) "the saved answer stays" true (answer = tr_ok "terminal")
       | loaded -> Alcotest.failf "expected the closed run: %s" (describe loaded))
;;

let test_keeper_msg_async_preserves_mismatched_nonterminal_source_identity () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-source-identity-conflict-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_source_identity_conflict_0_0" in
       write_request_record
         ~location:Terminal_record
         ~keeper_name:"canonical-keeper"
         ~base_path
         ~request_id
         ~status:"done"
         ~status_fields:
           [ "completed_at", `Float 2.0
           ; "ok", `Bool true
           ; "body", `String "canonical"
           ]
         ();
       write_request_record
         ~location:Active_record
         ~keeper_name:"different-keeper"
         ~base_path
         ~request_id
         ~status:"running"
         ~status_fields:[]
         ();
       let told, tell = telling () in
       let report = Keeper_msg_async.recover ~tell ~base_path in
       (match report.record_errors with
        | [ { error = End_record_unreadable _; _ } ] -> ()
        | _ -> Alcotest.fail "the end of another run was not reported");
       Alcotest.(check int) "nobody is told the end of another run" 0 (List.length !told);
       let active_path =
         require_record_path ~location:Active_record ~base_path ~request_id
       in
       Alcotest.(check bool) "mismatched source evidence is preserved" true
         (Sys.file_exists active_path))
;;

let test_keeper_msg_async_reports_json_directory_as_record_error () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-record-directory-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_record_directory_0_0" in
       let path =
         require_record_path ~location:Active_record ~base_path ~request_id
       in
       mkdir_p path;
       let report = Keeper_msg_async.recover ~tell ~base_path in
       (match report.record_errors with
        | [ { error = Open_record_unreadable _; keeper_name = None; _ } ] -> ()
        | _ -> Alcotest.fail "record directory was silently skipped or misattributed");
       Alcotest.(check bool) "directory evidence is preserved" true
         (Sys.file_exists path && Sys.is_directory path))
;;

let test_keeper_msg_async_recovery_excludes_terminal_history () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-terminal-excluded-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_terminal_history_0_0" in
       write_request_record
         ~location:Terminal_record
         ~base_path
         ~request_id
         ~status:"running"
         ~status_fields:[]
         ();
       let terminal_path =
         require_record_path ~location:Terminal_record ~base_path ~request_id
       in
       let terminal_artifact =
         Filename.concat
           (Filename.dirname terminal_path)
           "unrelated-terminal-artifact"
       in
       Fs_compat.save_file terminal_artifact "terminal evidence";
       let report = Keeper_msg_async.recover ~tell ~base_path in
       Alcotest.(check int) "terminal history is not scanned" 0
         (report.answered + report.never_started + report.cut_off
          + List.length report.record_errors);
       Alcotest.(check int) "terminal staging inventory is not scanned" 0
         (report.staging_files_deleted + report.staging_files_preserved);
       Alcotest.(check bool) "terminal history row is untouched" true
         (Sys.file_exists terminal_path);
       Alcotest.(check bool) "terminal artifact is untouched" true
         (Sys.file_exists terminal_artifact))
;;

let test_keeper_msg_async_recovers_current_staging_files () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-current-staging-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let staging =
         Keeper_msg_async.For_testing.atomic_staging_dir ~base_path
       in
       Fs_compat.mkdir_p staging;
       Fs_compat.save_file (Filename.concat staging ".atomic_empty.tmp") "";
       Fs_compat.save_file
         (Filename.concat staging ".atomic_evidence.tmp")
         "unpublished v3 evidence";
       let report = Keeper_msg_async.recover ~tell ~base_path in
       Alcotest.(check int) "two current staging files inspected" 2
         report.staging_files_inspected;
       Alcotest.(check int) "empty staging file deleted" 1
         report.staging_files_deleted;
       Alcotest.(check int) "non-empty staging file preserved" 1
         report.staging_files_preserved;
       Alcotest.(check int) "staging recovery succeeds" 0
         (List.length report.store_errors))
;;

let test_keeper_msg_async_recovery_rejects_linked_request_root () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-recovery-linked-base-" in
  let outside = temp_dir "keeper-msg-recovery-linked-outside-" in
  let linked_masc = Filename.concat base_path ".masc" in
  Fun.protect
    ~finally:(fun () ->
      (match Unix.lstat linked_masc with
       | { Unix.st_kind = Unix.S_LNK; _ } -> Unix.unlink linked_masc
       | _ -> ()
       | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ());
      Fs_compat.remove_tree base_path;
      Fs_compat.remove_tree outside)
    (fun () ->
       Fs_compat.mkdir_p (Filename.concat outside ".masc");
       Unix.symlink (Filename.concat outside ".masc") linked_masc;
       let request_id = "kmsg_linked_duplicate_0_0" in
       write_request_record
         ~location:Active_record
         ~base_path
         ~request_id
         ~status:"running"
         ~status_fields:[]
         ();
       write_request_record
         ~location:Terminal_record
         ~base_path
         ~request_id
         ~status:"done"
         ~status_fields:
           [ "completed_at", `Float 2.0
           ; "ok", `Bool true
           ; "body", `String "terminal"
           ; "data", `Null
           ]
         ();
       let active_path =
         require_record_path ~location:Active_record ~base_path ~request_id
       in
       let terminal_path =
         require_record_path ~location:Terminal_record ~base_path ~request_id
       in
       let report = Keeper_msg_async.recover ~tell ~base_path in
       Alcotest.(check bool)
         "linked request root is a typed store failure"
         true
         (report.store_errors <> []);
       Alcotest.(check bool)
         "outside active source remains untouched"
         true
         (Sys.file_exists active_path);
       Alcotest.(check bool)
         "outside terminal source remains untouched"
         true
         (Sys.file_exists terminal_path))
;;

let test_keeper_persistence_ready_rejects_second_preparation () =
  with_eio_env
  @@ fun _env ->
  let base_a = temp_dir "keeper-persistence-ready-a-" in
  let base_b = temp_dir "keeper-persistence-ready-b-" in
  Fun.protect
    ~finally:(fun () ->
      Server_bootstrap_loops.For_testing.reset_keeper_persistence_lifecycle ();
      Fs_compat.remove_tree base_a;
      Fs_compat.remove_tree base_b)
    (fun () ->
       Server_bootstrap_loops.For_testing.reset_keeper_persistence_lifecycle ();
       let config_a = Workspace.default_config base_a in
       let config_b = Workspace.default_config base_b in
       let request_id = "kmsg_ready_reject_b_0_0" in
       write_request_record
         ~base_path:base_b
         ~request_id
         ~status:"running"
         ~status_fields:[]
         ();
       (match Server_bootstrap_loops.prepare_keeper_persistence ~accept_store_quarantine:false ~config:config_a () with
        | Ok _ -> ()
        | Error error ->
          Alcotest.failf
            "first persistence preparation failed: %s"
            (Server_bootstrap_loops.keeper_persistence_prepare_error_to_string
               error));
       (match Server_bootstrap_loops.prepare_keeper_persistence ~accept_store_quarantine:false ~config:config_b () with
        | Error Server_bootstrap_loops.Preparation_awaiting_claim -> ()
        | Error error ->
          Alcotest.failf
            "ready preparation returned the wrong second-owner error: %s"
            (Server_bootstrap_loops.keeper_persistence_prepare_error_to_string
               error)
        | Ok _ -> Alcotest.fail "ready persistence preparation was replaced");
       match
         Keeper_msg_async.For_testing.load_record
           ~base_path:base_b
           ~request_id
       with
       | Keeper_msg_async.Found (Open { state = Running; _ }) -> ()
       | _ -> Alcotest.fail "rejected second preparation mutated its BasePath")
;;

let test_keeper_persistence_canonical_start_token_is_affine () =
  with_eio_env
  @@ fun _env ->
  let parent = temp_dir "keeper-persistence-canonical-" in
  let real_a = Filename.concat parent "real-a" in
  let real_b = Filename.concat parent "real-b" in
  let alias = Filename.concat parent "owner" in
  mkdir_p real_a;
  mkdir_p real_b;
  Unix.symlink real_a alias;
  Fun.protect
    ~finally:(fun () ->
      Server_bootstrap_loops.For_testing.reset_keeper_persistence_lifecycle ();
      Fs_compat.remove_tree parent)
    (fun () ->
       Server_bootstrap_loops.For_testing.reset_keeper_persistence_lifecycle ();
       let canonical_config = Workspace.default_config (Unix.realpath real_a) in
       let config =
         { canonical_config with base_path = alias; workspace_path = alias }
       in
       let prepared =
         match
           Server_bootstrap_loops.prepare_keeper_persistence
             ~requested_base_path:alias
             ~accept_store_quarantine:false
             ~config:canonical_config
             ()
         with
         | Ok prepared -> prepared
         | Error error ->
           Alcotest.failf
             "canonical fixture preparation failed: %s"
             (Server_bootstrap_loops.keeper_persistence_prepare_error_to_string
                error)
       in
       let requested, canonical =
         Server_bootstrap_loops.For_testing.prepared_base_paths prepared
       in
       Alcotest.(check string) "requested alias is retained" config.base_path requested;
       Alcotest.(check string) "canonical BasePath is frozen" (Unix.realpath real_a)
         canonical;
       Sys.remove alias;
       Unix.symlink real_b alias;
       (match
          Server_bootstrap_loops.claim_prepared_keeper_persistence ~config prepared
        with
        | Error Server_bootstrap_loops.Claim_base_path_mismatch -> ()
        | Error error ->
          Alcotest.failf
            "retargeted claim returned the wrong error: %s"
            (Server_bootstrap_loops.keeper_persistence_claim_error_to_string error)
       | Ok _ -> Alcotest.fail "retargeted BasePath claimed stale recovery");
       Sys.remove alias;
       Unix.symlink real_a alias;
       let claimed =
         match
           Server_bootstrap_loops.claim_prepared_keeper_persistence
             ~config:canonical_config
             prepared
         with
         | Ok claimed -> claimed
         | Error error ->
           Alcotest.failf
             "restored canonical claim failed: %s"
             (Server_bootstrap_loops.keeper_persistence_claim_error_to_string error)
       in
       Sys.remove alias;
       Unix.symlink real_b alias;
       (match
          Server_bootstrap_loops.claim_prepared_keeper_persistence ~config prepared
        with
        | Error Server_bootstrap_loops.Claim_already_claimed -> ()
        | Error error ->
          Alcotest.failf
            "terminal claim state was hidden by retargeted path: %s"
            (Server_bootstrap_loops.keeper_persistence_claim_error_to_string error)
        | Ok _ -> Alcotest.fail "claimed token was reused after path retarget");
       (match
          Server_bootstrap_loops.For_testing.begin_keeper_loops_start
            ~config
            claimed
        with
        | Error (Server_bootstrap_loops.Start_base_path_mismatch _) -> ()
        | Error error ->
          Alcotest.failf
            "retargeted start returned the wrong error: %s"
            (Server_bootstrap_loops.keeper_persistence_start_error_to_string error)
        | Ok _ -> Alcotest.fail "retargeted BasePath started stale recovery");
       Sys.remove alias;
       Unix.symlink real_a alias;
       let ownership =
         match
           Server_bootstrap_loops.For_testing.begin_keeper_loops_start
             ~config:canonical_config
             claimed
         with
         | Ok ownership -> ownership
         | Error error ->
           Alcotest.failf
             "canonical start ownership failed: %s"
             (Server_bootstrap_loops.keeper_persistence_start_error_to_string error)
       in
       (match
          Server_bootstrap_loops.For_testing.begin_keeper_loops_start
            ~config
            claimed
        with
        | Error Server_bootstrap_loops.Start_in_progress -> ()
        | Error error ->
          Alcotest.failf
            "concurrent start returned the wrong error: %s"
            (Server_bootstrap_loops.keeper_persistence_start_error_to_string error)
        | Ok _ -> Alcotest.fail "claimed token started twice concurrently");
       (match
          Server_bootstrap_loops.For_testing.finish_keeper_loops_start ownership
        with
        | Ok () -> ()
        | Error error ->
          Alcotest.failf
            "canonical start ownership did not finish: %s"
            (Server_bootstrap_loops.keeper_persistence_start_error_to_string error));
       Sys.remove alias;
       Unix.symlink real_b alias;
       match
         Server_bootstrap_loops.For_testing.begin_keeper_loops_start ~config claimed
       with
       | Error Server_bootstrap_loops.Start_already_started -> ()
       | Error error ->
         Alcotest.failf
           "reused start token returned the wrong error: %s"
           (Server_bootstrap_loops.keeper_persistence_start_error_to_string error)
       | Ok _ -> Alcotest.fail "claimed token started Keeper loops twice")
;;

let test_keeper_persistence_claim_is_one_shot_for_process () =
  with_eio_env
  @@ fun _env ->
  let base_a = temp_dir "keeper-persistence-claim-a-" in
  let base_b = temp_dir "keeper-persistence-claim-b-" in
  Fun.protect
    ~finally:(fun () ->
      Server_bootstrap_loops.For_testing.reset_keeper_persistence_lifecycle ();
      Fs_compat.remove_tree base_a;
      Fs_compat.remove_tree base_b)
    (fun () ->
       Server_bootstrap_loops.For_testing.reset_keeper_persistence_lifecycle ();
       let config_a = Workspace.default_config base_a in
       let config_b = Workspace.default_config base_b in
       let prepare config =
         match Server_bootstrap_loops.prepare_keeper_persistence ~accept_store_quarantine:false ~config () with
         | Ok prepared -> prepared
         | Error error ->
           Alcotest.failf
             "claim fixture preparation failed: %s"
             (Server_bootstrap_loops.keeper_persistence_prepare_error_to_string
                error)
       in
       let prepared_a = prepare config_a in
       (match
          Server_bootstrap_loops.claim_prepared_keeper_persistence
            ~config:config_b
            prepared_a
        with
        | Error Server_bootstrap_loops.Claim_base_path_mismatch -> ()
        | _ -> Alcotest.fail "BasePath mismatch was not typed");
       (match
          Server_bootstrap_loops.claim_prepared_keeper_persistence
            ~config:config_a
            prepared_a
        with
        | Ok _ -> ()
        | Error _ -> Alcotest.fail "latest preparation could not be claimed");
       (match
          Server_bootstrap_loops.claim_prepared_keeper_persistence
            ~config:config_a
            prepared_a
        with
        | Error Server_bootstrap_loops.Claim_already_claimed -> ()
        | _ -> Alcotest.fail "second claim was not rejected");
       match Server_bootstrap_loops.prepare_keeper_persistence ~accept_store_quarantine:false ~config:config_b () with
       | Error Server_bootstrap_loops.Preparation_already_claimed -> ()
       | Error error ->
         Alcotest.failf
           "second startup owner returned the wrong error: %s"
           (Server_bootstrap_loops.keeper_persistence_prepare_error_to_string
              error)
       | Ok _ -> Alcotest.fail "second startup owner mutated claimed persistence")
;;

let test_keeper_msg_async_rejects_v2_record_without_compatibility () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-reject-v2-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_unsupported_v2_0_0" in
       write_disk_record
         ~location:Active_record
         ~base_path
         ~request_id
         (Yojson.Safe.to_string
            (`Assoc
                [ "schema_version", `Int 2
                ; "request_id", `String request_id
                ; "keeper_name", `String "alpha"
                ; "base_path", `String (Fs_compat.realpath base_path)
                ; "submitted_by", `String caller
                ; "status", `String "running"
                ; "submitted_at", `Float 1.0
                ]));
       (match Keeper_msg_async.load_canonical_request ~base_path ~caller request_id with
        | Keeper_msg_async.Unreadable reason ->
          Alcotest.(check bool) "schema rejection is explicit" true
            (String.length reason > 0)
        | Keeper_msg_async.Found _ ->
          Alcotest.fail "unsupported v2 record was decoded"
        | Keeper_msg_async.Absent ->
          Alcotest.fail "unsupported v2 evidence was hidden"
        | Keeper_msg_async.Rejected _ ->
          Alcotest.fail "unsupported persisted schema was classified as caller input");
       let report = Keeper_msg_async.recover ~tell ~base_path in
       (match report.record_errors with
        | [ { error = Open_record_unreadable _; _ } ] -> ()
        | _ -> Alcotest.fail "the unsupported v2 record was not reported unreadable");
       let active_path =
         require_record_path ~location:Active_record ~base_path ~request_id
       in
       Alcotest.(check bool) "unsupported v2 evidence is preserved" true
         (Sys.file_exists active_path))
;;

let test_keeper_msg_async_load_record_absent_id () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-load-absent-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       match
         Keeper_msg_async.For_testing.load_record
           ~base_path
           ~request_id:"kmsg_never_existed_0_0"
       with
       | Keeper_msg_async.Absent -> ()
       | Keeper_msg_async.Found _ -> Alcotest.fail "expected absent, got found"
       | Keeper_msg_async.Unreadable reason ->
         Alcotest.failf "expected absent, got unreadable: %s" reason
       | Keeper_msg_async.Rejected _ -> Alcotest.fail "expected absent, got rejected")
;;

let test_keeper_msg_async_load_record_corrupt_json_is_unreadable () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-load-corrupt-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_corrupt_0_0" in
       write_disk_record ~base_path ~request_id "{ this is not json";
       (match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
        | Keeper_msg_async.Unreadable reason ->
          Alcotest.(check bool)
            "unreadable reason non-empty"
            true
            (String.length reason > 0)
        | Keeper_msg_async.Found _ -> Alcotest.fail "expected unreadable, got found"
        | Keeper_msg_async.Absent -> Alcotest.fail "expected unreadable, got absent"
        | Keeper_msg_async.Rejected _ -> Alcotest.fail "expected unreadable, got rejected");
       (* A read by the submitter must surface the same distinction. *)
       match Keeper_msg_async.load_canonical_request ~base_path ~caller request_id with
       | Keeper_msg_async.Unreadable _ -> ()
       | Keeper_msg_async.Found _ -> Alcotest.fail "expected an unreadable answer, got found"
       | Keeper_msg_async.Absent -> Alcotest.fail "expected an unreadable answer, got absent"
       | Keeper_msg_async.Rejected _ -> Alcotest.fail "expected an unreadable answer, got rejected")
;;

let test_keeper_msg_async_load_record_missing_status_is_unreadable () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-load-missing-status-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_missing_status_0_0" in
       write_disk_record
         ~base_path
         ~request_id
         (Yojson.Safe.to_string
            (`Assoc
                [ "schema_version", `Int Keeper_msg_async.For_testing.record_schema_version
                ; "request_id", `String request_id
                ; "keeper_name", `String "alpha"
                ; "base_path", `String (Fs_compat.realpath base_path)
                ; "submitted_by", `String caller
                ; "request_context", `Null
                ; "submitted_at", `Float 1.0
                ]));
       match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
       | Keeper_msg_async.Unreadable reason ->
         Alcotest.(check bool)
           "reason mentions missing fields"
           true
           (String_util.string_contains_substring ~needle:"missing required string field \"status\"" reason)
       | Keeper_msg_async.Found _ -> Alcotest.fail "expected unreadable, got found"
       | Keeper_msg_async.Absent -> Alcotest.fail "expected unreadable, got absent"
       | Keeper_msg_async.Rejected _ -> Alcotest.fail "expected unreadable, got rejected")
;;

let test_keeper_msg_async_load_record_unknown_status_is_unreadable () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-load-unknown-status-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_unknown_status_0_0" in
       write_disk_record
         ~base_path
         ~request_id
         (Yojson.Safe.to_string
            (`Assoc
                [ "schema_version", `Int Keeper_msg_async.For_testing.record_schema_version
                ; "request_id", `String request_id
                ; "keeper_name", `String "alpha"
                ; "base_path", `String (Fs_compat.realpath base_path)
                ; "submitted_by", `String caller
                ; "request_context", `Null
                ; "status", `String "sideways"
                ; "submitted_at", `Float 1.0
                ]));
       match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
       | Keeper_msg_async.Unreadable reason ->
         Alcotest.(check bool)
           "the reason names the unknown status"
           true
           (String_util.string_contains_substring ~needle:"sideways" reason)
       | Keeper_msg_async.Found _ -> Alcotest.fail "expected unreadable, got found"
       | Keeper_msg_async.Absent -> Alcotest.fail "expected unreadable, got absent"
       | Keeper_msg_async.Rejected _ -> Alcotest.fail "expected unreadable, got rejected")
;;

let test_keeper_msg_async_rejects_filename_request_id_mismatch () =
  with_eio_env
  @@ fun _env ->
  let base_path = temp_dir "keeper-msg-load-id-mismatch-" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree base_path)
    (fun () ->
       let request_id = "kmsg_filename_id_0_0" in
       write_disk_record
         ~base_path
         ~request_id
         (Yojson.Safe.to_string
            (`Assoc
                [ "schema_version", `Int Keeper_msg_async.For_testing.record_schema_version
                ; "request_id", `String "kmsg_different_id_0_0"
                ; "keeper_name", `String "alpha"
                ; "base_path", `String (Fs_compat.realpath base_path)
                ; "submitted_by", `String caller
                ; "status", `String "queued"
                ; "submitted_at", `Float 1.0
                ]));
       match Keeper_msg_async.For_testing.load_record ~base_path ~request_id with
       | Keeper_msg_async.Unreadable reason ->
         Alcotest.(check bool)
           "filename/request id consistency is enforced"
           true
           (String_util.string_contains_substring ~needle:"does not match filename request_id" reason)
       | Keeper_msg_async.Found _ -> Alcotest.fail "mismatched request id must not load"
       | Keeper_msg_async.Absent -> Alcotest.fail "mismatched record unexpectedly absent"
       | Keeper_msg_async.Rejected _ -> Alcotest.fail "mismatched id is a record error")
;;

let test_yield_meter_noops_without_runnable_fiber () =
  let meter = Eio_guard.create_yield_meter ~interval:0 () in
  Eio_guard.enable ();
  Fun.protect ~finally:Eio_guard.disable (fun () ->
    Eio_guard.yield_step meter;
    Eio_guard.yield_step meter)
;;

let test_yield_meter_can_be_shared_across_fibers () =
  with_eio_env
  @@ fun _env ->
  Eio.Switch.run
  @@ fun sw ->
  let meter = Eio_guard.create_yield_meter ~interval:2 () in
  for _ = 1 to 8 do
    Eio.Fiber.fork ~sw (fun () ->
      for _ = 1 to 50 do
        Eio_guard.yield_step meter
      done)
  done
;;

let test_voice_output_turn_serializes_speakers () =
  with_eio_env
  @@ fun _env ->
  Eio.Switch.run
  @@ fun sw ->
  let first_entered, notify_first_entered = Eio.Promise.create () in
  let release_first, notify_release_first = Eio.Promise.create () in
  let second_done, notify_second_done = Eio.Promise.create () in
  let second_entered = Atomic.make false in
  Eio.Fiber.fork ~sw (fun () ->
    Voice_bridge_core.with_voice_output_turn ~agent_id:"first" (fun () ->
      Eio.Promise.resolve notify_first_entered ();
      Eio.Promise.await release_first));
  Eio.Promise.await first_entered;
  Eio.Fiber.fork ~sw (fun () ->
    Voice_bridge_core.with_voice_output_turn ~agent_id:"second" (fun () ->
      Atomic.set second_entered true;
      Eio.Promise.resolve notify_second_done ()));
  for _ = 1 to 10 do
    Eio.Fiber.yield ()
  done;
  Alcotest.(check bool)
    "second speaker waits while first holds the output turn"
    false
    (Atomic.get second_entered);
  Eio.Promise.resolve notify_release_first ();
  Eio.Promise.await second_done;
  Alcotest.(check bool)
    "second speaker enters after first releases"
    true
    (Atomic.get second_entered)
;;

let () =
  run
    "keeper_mutex_coverage"
    [ ( "keeper_msg_async"
      , [ test_case
            "persistence lane direct samples are unique"
            `Quick
            test_keeper_msg_async_persistence_lane_samples_are_unique
        ; test_case "submit/read roundtrip" `Quick test_keeper_msg_async_roundtrip
        ; test_case
            "structured answer comes back from disk"
            `Quick
            test_keeper_msg_async_keeps_structured_answer
        ; test_case
            "request survives submitter turn switch"
            `Quick
            test_keeper_msg_async_survives_submitter_turn_switch
        ; test_case
            "server root switch ignores turn-local binding"
            `Quick
            test_keeper_msg_async_resolves_server_root_switch
        ; test_case
            "initial persistence failure is not accepted"
            `Quick
            test_keeper_msg_async_does_not_accept_failed_initial_persistence
        ; test_case
            "request id collision uses reservation index"
            `Quick
            test_keeper_msg_async_request_id_collision_uses_reservation_index
        ; test_case
            "initial post-publish failure rolls back durably"
            `Quick
            test_keeper_msg_async_initial_post_publish_failure_rolls_back
        ; test_case
            "refused run whose record stays never started"
            `Quick
            test_keeper_msg_async_refused_run_whose_record_stays_never_started
        ; test_case
            "running write failure starts no command"
            `Quick
            test_keeper_msg_async_running_write_failure_starts_no_command
        ; test_case
            "a pass closes only runs without a worker"
            `Quick
            test_keeper_msg_async_pass_closes_only_runs_without_a_worker
        ; test_case
            "cancelled worker is cut off and told"
            `Quick
            test_keeper_msg_async_cancelled_worker_is_cut_off_and_told
        ; test_case
            "a closed run leaves only its end record"
            `Quick
            test_keeper_msg_async_closed_run_leaves_only_its_end_record
        ; test_case
            "recovery ends a run by what its open record says"
            `Quick
            test_keeper_msg_async_recover_ends_by_what_the_open_record_says
        ; test_case
            "a saved end is what recovery tells"
            `Quick
            test_keeper_msg_async_saved_end_is_what_a_pass_tells
        ; test_case
            "mismatched nonterminal source identity is preserved"
            `Quick
            test_keeper_msg_async_preserves_mismatched_nonterminal_source_identity
        ; test_case
            "json directory is a typed record error"
            `Quick
            test_keeper_msg_async_reports_json_directory_as_record_error
        ; test_case
            "recovery excludes terminal history"
            `Quick
            test_keeper_msg_async_recovery_excludes_terminal_history
        ; test_case
            "current staging files recover without legacy scan"
            `Quick
            test_keeper_msg_async_recovers_current_staging_files
        ; test_case
            "request recovery rejects a linked store root"
            `Quick
            test_keeper_msg_async_recovery_rejects_linked_request_root
        ; test_case
            "exact load rejects active and terminal outside symlinks"
            `Quick
            test_keeper_msg_async_exact_load_rejects_outside_symlink_records
        ; test_case
            "ready persistence preparation rejects a second owner"
            `Quick
            test_keeper_persistence_ready_rejects_second_preparation
        ; test_case
            "canonical persistence start token is affine"
            `Quick
            test_keeper_persistence_canonical_start_token_is_affine
        ; test_case
            "persistence claim is one-shot for the process"
            `Quick
            test_keeper_persistence_claim_is_one_shot_for_process
        ; test_case
            "oversized request id rejected"
            `Quick
            test_keeper_msg_async_rejects_oversized_request_id
        ; test_case
            "load_record absent id is Absent"
            `Quick
            test_keeper_msg_async_load_record_absent_id
        ; test_case
            "v2 request record is rejected without compatibility"
            `Quick
            test_keeper_msg_async_rejects_v2_record_without_compatibility
        ; test_case
            "load_record corrupt JSON is Unreadable"
            `Quick
            test_keeper_msg_async_load_record_corrupt_json_is_unreadable
        ; test_case
            "load_record missing status field is Unreadable"
            `Quick
            test_keeper_msg_async_load_record_missing_status_is_unreadable
        ; test_case
            "load_record unknown status is Unreadable"
            `Quick
            test_keeper_msg_async_load_record_unknown_status_is_unreadable
        ; test_case
            "filename request id mismatch is rejected"
            `Quick
            test_keeper_msg_async_rejects_filename_request_id_mismatch
        ] )
    ; ( "eio_guard"
      , [ test_case
            "yield meter noops without runnable fiber"
            `Quick
            test_yield_meter_noops_without_runnable_fiber
        ; test_case
            "yield meter can be shared across fibers"
            `Quick
            test_yield_meter_can_be_shared_across_fibers
        ] )
    ; ( "voice_bridge"
      , [ test_case
            "output turn serializes speakers"
            `Quick
            test_voice_output_turn_serializes_speakers
        ] )
    ]
;;
