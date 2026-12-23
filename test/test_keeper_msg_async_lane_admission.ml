(** Tests for masc#25398: keeper_msg lane admission is bounded.

    Before the fix, [with_lane_gate] fell back to an unbounded
    [Eio.Mutex.lock] when the lane was contended, so one hung durable write
    leaked the per-keeper submission/persistence lane permanently and every
    later submit for that keeper hung behind it.

    The lane gate is now a one-token [Eio.Semaphore]; the submit path races
    each acquisition against a shared per-submit budget
    ([MASC_KEEPER_LANE_ADMISSION_WAIT_BUDGET_SEC]) and fails with
    [Submit_lane_unavailable] instead of waiting forever. Status-settlement
    acquisitions stay unbounded so a committed write can always settle.

    These tests hold a lane by blocking inside the [before_durable_write]
    hook (which runs while the persistence lane is held) and assert:
    1. without an ambient monotonic clock, a contended bounded acquisition
       refuses immediately instead of hanging (honest refusal);
    2. a contended submit fails fast with [Submit_lane_unavailable], and the
       lane is usable again once the stuck write finishes (no starvation);
    3. a persistence-lane timeout lets go of the new run;
    4. a finished worker's settlement is never rejected — it waits unbounded;
    5. contended submitters are admitted FIFO;
    6. a write that raises leaves no run held;
    7. a refused submission answers within its budget, whoever has the lane;
    8. a lane granted at the moment the budget ends is let go again. *)

open Alcotest
module Keeper_msg_async = Masc.Keeper_msg_async

let () = Mirage_crypto_rng_unix.use_default ()
let caller = "lane-admission-test-caller"
let budget_env_key = "MASC_KEEPER_LANE_ADMISSION_WAIT_BUDGET_SEC"

let set_budget sec = Unix.putenv budget_env_key (Printf.sprintf "%.3f" sec)

exception Synthetic_background_switch_closed

let rec rm_rf path =
  if Sys.file_exists path then
    if Sys.is_directory path
    then (
      Sys.readdir path |> Array.iter (fun e -> rm_rf (Filename.concat path e));
      Unix.rmdir path)
    else Sys.remove path
;;

let with_temp_base f =
  let base =
    Filename.concat
      (Filename.get_temp_dir_name ())
      (Printf.sprintf
         "masc-25398-lane-admission-%d-%06x"
         (Unix.getpid ())
         (Random.bits ()))
  in
  Unix.mkdir base 0o755;
  let base = try Unix.realpath base with Unix.Unix_error _ -> base in
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f base)
;;

(** A [before_durable_write] hook that, while [armed] is set, signals
    [write_started] and then blocks until [release] is resolved — the
    minimal reproduction of a durable write that hangs while holding the
    per-keeper persistence lane. *)
let make_blocking_hook ~armed ~write_started ~release =
  fun _stage ->
    if !armed
    then (
      (match write_started with
       | Some resolve -> Eio.Promise.resolve resolve ()
       | None -> ());
      Eio.Promise.await release)
;;

let answer body : Keeper_msg_async.answer =
  { disposition = Tool_result.Completed (); output = `String body }
;;

let submit ops =
  Keeper_msg_async.For_testing.submit ops ~tell:(fun _ -> Ok ()) ~wake:ignore
;;

let accepted = function
  | Ok request_id -> request_id
  | Error error ->
    fail (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
;;

let expect_lane_unavailable = function
  | Error
      (Keeper_msg_async.Submit_lane_unavailable { lane; wait_budget_sec }) ->
    lane, wait_budget_sec
  | Ok request_id -> fail ("expected Submit_lane_unavailable, got accepted: " ^ request_id)
  | Error error ->
    fail
      ("expected Submit_lane_unavailable, got: "
       ^ (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string))
;;

(** 1. Pre-boot honest refusal: with no ambient monotonic clock installed, a
    contended bounded acquisition fails fast instead of hanging. This case
    must run before any case that installs the clock (the context is
    process-global), which Alcotest's declaration order guarantees. *)
let test_contended_submit_without_clock_refuses_fast () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun _env ->
      Eio.Switch.run (fun sw ->
        (* Deliberately do NOT call [Eio_context.set_mono_clock]. *)
        set_budget 30.0;
        let armed = ref true in
        let write_started_p, write_started = Eio.Promise.create () in
        let release_p, release = Eio.Promise.create () in
        let blocking_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:
              (make_blocking_hook
                 ~armed
                 ~write_started:(Some write_started)
                 ~release:release_p)
            ()
        in
        let stuck =
          Eio.Fiber.fork_promise ~sw (fun () ->
            submit
              blocking_ops
              ~background_sw:sw
              ~base_path
              ~caller
              ~f:(fun ~request_id:_ _request_sw ->
                answer "stuck-write")
              ~keeper_name:"lane-no-clock"
              ())
        in
        Eio.Promise.await write_started_p;
        let started = Unix.gettimeofday () in
        let lane, _ =
          submit
            (Keeper_msg_async.For_testing.make_request_ops ())
            ~background_sw:sw
            ~base_path
            ~caller
            ~f:(fun ~request_id:_ _request_sw -> answer "second")
            ~keeper_name:"lane-no-clock"
            ()
          |> expect_lane_unavailable
        in
        let elapsed = Unix.gettimeofday () -. started in
        check string "refused on the submission lane" "submission" lane;
        check
          bool
          "refusal was immediate, not a 30s wait"
          true
          (elapsed < 5.0);
        armed := false;
        Eio.Promise.resolve release ();
        let (_ : string) = Eio.Promise.await_exn stuck |> accepted in
        Keeper_msg_async.For_testing.clear ())))
;;

(** 2. Bounded expiry fails fast with [Submit_lane_unavailable]; once the
    stuck write finishes, the same lane accepts again (no starvation, no
    leak). *)
let test_contended_submit_times_out_and_lane_recovers () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      Eio.Switch.run (fun sw ->
        set_budget 0.3;
        let armed = ref true in
        let write_started_p, write_started = Eio.Promise.create () in
        let release_p, release = Eio.Promise.create () in
        let blocking_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:
              (make_blocking_hook
                 ~armed
                 ~write_started:(Some write_started)
                 ~release:release_p)
            ()
        in
        let stuck =
          Eio.Fiber.fork_promise ~sw (fun () ->
            submit
              blocking_ops
              ~background_sw:sw
              ~base_path
              ~caller
              ~f:(fun ~request_id:_ _request_sw ->
                answer "stuck-write")
              ~keeper_name:"lane-timeout"
              ())
        in
        Eio.Promise.await write_started_p;
        let started = Unix.gettimeofday () in
        let lane, budget =
          submit
            (Keeper_msg_async.For_testing.make_request_ops ())
            ~background_sw:sw
            ~base_path
            ~caller
            ~f:(fun ~request_id:_ _request_sw -> answer "second")
            ~keeper_name:"lane-timeout"
            ()
          |> expect_lane_unavailable
        in
        let elapsed = Unix.gettimeofday () -. started in
        check string "timed out on the submission lane" "submission" lane;
        check bool "budget is the configured one" true (budget > 0.2 && budget < 0.4);
        check bool "failed near the budget, did not hang" true (elapsed < 5.0);
        armed := false;
        Eio.Promise.resolve release ();
        let (_ : string) = Eio.Promise.await_exn stuck |> accepted in
        (* The lane survived: a fresh submit on the same keeper is accepted. *)
        let (_ : string) =
          submit
            (Keeper_msg_async.For_testing.make_request_ops ())
            ~background_sw:sw
            ~base_path
            ~caller
            ~f:(fun ~request_id:_ _request_sw -> answer "done")
            ~keeper_name:"lane-timeout"
            ()
          |> accepted
        in
        Keeper_msg_async.For_testing.clear ())))
;;

(* A request whose worker waits for the returned [finish] and then settles
   through [ops]. *)
let submit_waiting ops ~sw ~base_path ~keeper_name =
  let started, resolve_started = Eio.Promise.create () in
  let finish, resolve_finish = Eio.Promise.create () in
  let request_id =
    submit
      ops
      ~background_sw:sw
      ~base_path
      ~caller
      ~f:(fun ~request_id:_ _request_sw ->
        Eio.Promise.resolve resolve_started ();
        Eio.Promise.await finish;
        answer "done")
      ~keeper_name
      ()
    |> accepted
  in
  Eio.Promise.await started;
  request_id, resolve_finish
;;

(** 3. After a persistence-lane timeout this process holds no more runs than
    before. *)
let test_persistence_lane_timeout_lets_go_of_the_run () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      Eio.Switch.run (fun sw ->
        set_budget 0.3;
        let armed = ref false in
        let write_started_p, write_started = Eio.Promise.create () in
        let release_p, release = Eio.Promise.create () in
        let blocking_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:
              (make_blocking_hook
                 ~armed
                 ~write_started:(Some write_started)
                 ~release:release_p)
            ()
        in
        let (_ : string), finish =
          submit_waiting blocking_ops ~sw ~base_path ~keeper_name:"lane-persist"
        in
        (* The worker's settlement blocks holding the persistence lane only;
           the submission lane stays free. *)
        armed := true;
        Eio.Promise.resolve finish ();
        Eio.Promise.await write_started_p;
        let baseline = Keeper_msg_async.For_testing.held_run_count () in
        let lane, _ =
          submit
            (Keeper_msg_async.For_testing.make_request_ops ())
            ~background_sw:sw
            ~base_path
            ~caller
            ~f:(fun ~request_id:_ _request_sw ->
              answer "second")
            ~keeper_name:"lane-persist"
            ()
          |> expect_lane_unavailable
        in
        check string "timed out on the persistence lane" "persistence" lane;
        check
          int
          "the refused run is held no more"
          baseline
          (Keeper_msg_async.For_testing.held_run_count ());
        armed := false;
        Eio.Promise.resolve release ();
        Keeper_msg_async.For_testing.clear ())))
;;

(** 4. The settlement path is never lane-rejected: a second worker of the
    Keeper that ends while the persistence lane is stuck waits (unbounded) and
    its result is stored once the lane frees. *)
let test_settlement_path_waits_without_rejection () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run (fun sw ->
        set_budget 0.3;
        let armed = ref false in
        let write_started_p, write_started = Eio.Promise.create () in
        let release_p, release = Eio.Promise.create () in
        let blocking_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:
              (make_blocking_hook
                 ~armed
                 ~write_started:(Some write_started)
                 ~release:release_p)
            ()
        in
        let (_ : string), finish_first =
          submit_waiting blocking_ops ~sw ~base_path ~keeper_name:"lane-settle"
        in
        let second, finish_second =
          submit_waiting
            (Keeper_msg_async.For_testing.make_request_ops ())
            ~sw
            ~base_path
            ~keeper_name:"lane-settle"
        in
        armed := true;
        Eio.Promise.resolve finish_first ();
        Eio.Promise.await write_started_p;
        Eio.Promise.resolve finish_second ();
        Eio.Time.sleep clock 0.5;
        let still_running () =
          match
            Keeper_msg_async.For_testing.load_record ~base_path ~request_id:second
          with
          | Keeper_msg_async.Found (Open { state = Running; _ }) -> true
          | Keeper_msg_async.Found (Closed { state = { ending = Answered _; _ }; _ }) ->
            false
          | Keeper_msg_async.Found _
          | Keeper_msg_async.Absent
          | Keeper_msg_async.Unreadable _
          | Keeper_msg_async.Rejected _ -> fail "the second record says something else"
        in
        check bool "the second result still waits for the lane" true (still_running ());
        armed := false;
        Eio.Promise.resolve release ();
        let rec await_stored () =
          if still_running ()
          then (
            Eio.Time.sleep clock 0.01;
            await_stored ())
        in
        Eio.Time.with_timeout_exn clock 15. await_stored;
        Keeper_msg_async.For_testing.clear ())))
;;

(** 5. Contended submitters are admitted FIFO: the first queued submit
    completes before the second once the stuck write releases. *)
let test_contended_submitters_admitted_fifo () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run (fun sw ->
        set_budget 5.0;
        let armed = ref true in
        let write_started_p, write_started = Eio.Promise.create () in
        let release_p, release = Eio.Promise.create () in
        let blocking_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:
              (make_blocking_hook
                 ~armed
                 ~write_started:(Some write_started)
                 ~release:release_p)
            ()
        in
        let stuck =
          Eio.Fiber.fork_promise ~sw (fun () ->
            submit
              blocking_ops
              ~background_sw:sw
              ~base_path
              ~caller
              ~f:(fun ~request_id:_ _request_sw ->
                answer "stuck-write")
              ~keeper_name:"lane-fifo"
              ())
        in
        Eio.Promise.await write_started_p;
        let completion_order = ref [] in
        let record name = completion_order := name :: !completion_order in
        let waiting_ops = Keeper_msg_async.For_testing.make_request_ops () in
        let first =
          Eio.Fiber.fork_promise ~sw (fun () ->
            let result =
              submit
                waiting_ops
                ~background_sw:sw
                ~base_path
                ~caller
                ~f:(fun ~request_id:_ _request_sw ->
                  answer "first")
                ~keeper_name:"lane-fifo"
                ()
            in
            record "first";
            result)
        in
        Eio.Time.sleep clock 0.15;
        let second =
          Eio.Fiber.fork_promise ~sw (fun () ->
            let result =
              submit
                waiting_ops
                ~background_sw:sw
                ~base_path
                ~caller
                ~f:(fun ~request_id:_ _request_sw ->
                  answer "second")
                ~keeper_name:"lane-fifo"
                ()
            in
            record "second";
            result)
        in
        Eio.Time.sleep clock 0.15;
        armed := false;
        Eio.Promise.resolve release ();
        ignore (Eio.Promise.await_exn stuck);
        (match Eio.Promise.await_exn first, Eio.Promise.await_exn second with
         | Ok (_ : string), Ok (_ : string) -> ()
         | first_result, second_result ->
           let render = function
             | Ok request_id -> request_id
             | Error error ->
               Keeper_msg_async.submit_error_to_json error
               |> Yojson.Safe.to_string
           in
           failf
             "both queued submits must be accepted; first=%s second=%s"
             (render first_result)
             (render second_result));
        (match List.rev !completion_order with
         | [ "first"; "second" ] -> ()
         | order ->
           failf
             "expected FIFO completion [first; second], got [%s]"
             (String.concat "; " order));
        Keeper_msg_async.For_testing.clear ())))
;;

(** 6. A durable write that *raises* (not times out) leaves no run held. *)
let test_raising_durable_write_lets_go_of_the_run () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      Eio.Switch.run (fun sw ->
        set_budget 5.0;
        let baseline = Keeper_msg_async.For_testing.held_run_count () in
        let raising_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:(fun _stage -> failwith "synthetic write crash")
            ()
        in
        (match
           submit
             raising_ops
             ~background_sw:sw
             ~base_path
             ~caller
             ~f:(fun ~request_id:_ _request_sw -> answer "x")
             ~keeper_name:"lane-raise"
             ()
         with
         | Ok (_ : string) -> fail "a run whose record was not written was accepted"
         | Error (_ : Keeper_msg_async.submit_error) -> ()
         | exception Failure _ -> ());
        check
          int
          "no run is held after the write raised"
          baseline
          (Keeper_msg_async.For_testing.held_run_count ());
        Keeper_msg_async.For_testing.clear ())))
;;

(** 7. A submission whose first record is not written lets go of the lane, and
    takes it once more to remove what may be there. Another worker can have it
    by then, with a write that hangs. *)
let test_refused_submission_answers_within_its_budget () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      let clock = Eio.Stdenv.clock env in
      Eio.Switch.run (fun sw ->
        set_budget 0.3;
        let keeper_name = "lane-refused" in
        let armed = ref false in
        let hangs_p, hangs = Eio.Promise.create () in
        let release_p, release = Eio.Promise.create () in
        let hanging_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:
              (make_blocking_hook ~armed ~write_started:(Some hangs) ~release:release_p)
            ()
        in
        let (_ : string), finish = submit_waiting hanging_ops ~sw ~base_path ~keeper_name in
        let baseline = Keeper_msg_async.For_testing.held_run_count () in
        let saving_p, saving = Eio.Promise.create () in
        let fails_p, fails = Eio.Promise.create () in
        let failing_ops =
          Keeper_msg_async.For_testing.make_request_ops
            ~before_durable_write:(fun _stage ->
              Eio.Promise.resolve saving ();
              Eio.Promise.await fails_p;
              failwith "synthetic write failure")
            ()
        in
        let refused =
          Eio.Fiber.fork_promise ~sw (fun () ->
            submit
              failing_ops
              ~background_sw:sw
              ~base_path
              ~caller
              ~f:(fun ~request_id:_ _request_sw -> answer "never")
              ~keeper_name
              ())
        in
        Eio.Promise.await saving_p;
        (* The first run ends now, and waits for the lane that the submission
           holds. *)
        armed := true;
        Eio.Promise.resolve finish ();
        Eio.Time.sleep clock 0.1;
        Eio.Promise.resolve fails ();
        Eio.Promise.await hangs_p;
        (match
           Eio.Time.with_timeout_exn clock 5. (fun () -> Eio.Promise.await_exn refused)
         with
         | Error (Keeper_msg_async.Initial_persistence_failed _) -> ()
         | Error error ->
           fail (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
         | Ok (_ : string) -> fail "a run whose record was not written was accepted");
        check
          int
          "the refused run is held no more"
          baseline
          (Keeper_msg_async.For_testing.held_run_count ());
        armed := false;
        Eio.Promise.resolve release ();
        Keeper_msg_async.For_testing.clear ())))
;;

(** 8. The holder keeps the scheduler past the budget of the caller that waits
    and lets go of the lane then. The timer and the grant come in one pass, the
    timer first. The settlement behind that caller waits for good when nobody
    lets go of what the caller was granted. *)
let test_a_lane_granted_as_the_budget_ends_is_let_go_again () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio_context.set_mono_clock (Eio.Stdenv.mono_clock env);
      let budget = 0.05 in
      let keeper_name =
        match Keeper_id.Keeper_name.of_string "lane-edge" with
        | Ok name -> name
        | Error detail -> fail detail
      in
      let in_lane ?wait_budget f =
        Masc.Keeper_msg_async_locks.with_keeper_persistence_lock
          ?wait_budget
          ~base_path
          ~keeper_name
          f
      in
      let granted = ref false in
      let settled = ref false in
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 5. (fun () ->
        Eio.Fiber.all
          [ (fun () ->
              in_lane (fun () ->
                Eio.Fiber.yield ();
                Unix.sleepf (2. *. budget)))
          ; (fun () -> in_lane ~wait_budget:budget (fun () -> granted := true))
          ; (fun () -> in_lane (fun () -> settled := true))
          ]);
      check bool "the caller has the lane it was granted" true !granted;
      check bool "and the settlement behind it runs" true !settled))
;;

let () =
  Alcotest.run
    "keeper_msg_async_lane_admission"
    [ ( "lane admission"
      , [ test_case "no clock: contended submit refuses fast" `Quick
            test_contended_submit_without_clock_refuses_fast
        ; test_case "contended submit times out, lane recovers" `Quick
            test_contended_submit_times_out_and_lane_recovers
        ; test_case "persistence-lane timeout lets go of the run" `Quick
            test_persistence_lane_timeout_lets_go_of_the_run
        ; test_case "settlement path waits without rejection" `Quick
            test_settlement_path_waits_without_rejection
        ; test_case "contended submitters admitted FIFO" `Quick
            test_contended_submitters_admitted_fifo
        ; test_case "raising durable write lets go of the run" `Quick
            test_raising_durable_write_lets_go_of_the_run
        ; test_case "refused submission answers within its budget" `Quick
            test_refused_submission_answers_within_its_budget
        ; test_case "a lane granted as the budget ends is let go again" `Quick
            test_a_lane_granted_as_the_budget_ends_is_let_go_again
        ] )
    ]
;;
