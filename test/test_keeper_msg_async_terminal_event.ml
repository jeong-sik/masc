(** What the Keeper of a background run is told, and when the run is closed.

    A run is closed in one order: its end is saved, its receipt is written, its
    open record is removed. Whoever waits for a run waits for that receipt, so a
    run that could end without one left its reader waiting forever (masc#23924).
    These tests submit through [Keeper_msg_async.submit] and look at what [tell]
    is given and at the records after each step that can fail. *)

open Alcotest
module Keeper_msg_async = Masc.Keeper_msg_async

let () = Mirage_crypto_rng_unix.use_default ()
let caller = "terminal-event-test-caller"
exception Synthetic_background_switch_closed

let done_ body : Keeper_msg_async.answer =
  { disposition = Tool_result.Completed (); output = `String body }
;;

let accepted_request_id = function
  | Ok request_id -> request_id
  | Error error ->
    fail (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
;;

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
      (Printf.sprintf "masc-23924-terminal-event-%d-%06x" (Unix.getpid ()) (Random.bits ()))
  in
  Unix.mkdir base 0o755;
  (* [get_temp_dir_name] hands back the path with its symlinks intact, and on
     macOS that is [/var/folders/...] for a directory whose real path is
     [/private/var/folders/...]. The code under test resolves what it is given,
     so an unresolved base makes every identity comparison fail on that string
     alone. Resolve once here, where the directory is created, rather than at
     each comparison. *)
  let base = try Unix.realpath base with Unix.Unix_error _ -> base in
  Fun.protect ~finally:(fun () -> rm_rf base) (fun () -> f base)
;;

let deadline_seconds = 10.

let await env promise =
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) deadline_seconds (fun () ->
    Eio.Promise.await promise)
;;

let load ~base_path request_id =
  Keeper_msg_async.load_canonical_request ~base_path ~caller request_id
;;

let test_identified_worker_receives_accepted_request_id () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        let observed, resolve_observed = Eio.Promise.create () in
        let accepted =
          Keeper_msg_async.submit
            ~tell:(fun _ -> Ok ())
            ~wake:ignore
            ~background_sw:sw
            ~base_path
            ~caller
            ~keeper_name:"terminal-event-identified"
            ~f:(fun ~request_id _request_sw ->
              Eio.Promise.resolve resolve_observed request_id;
              done_ "completed")
            ()
          |> accepted_request_id
        in
        check string
          "worker identity is the accepted request id"
          accepted
          (await env observed))))
;;

(* The first [tell] fails, as one whose outbox cannot be written. *)
let test_a_receipt_that_was_not_written_is_owed_still () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        let told = ref [] in
        let first, resolve_first = Eio.Promise.create () in
        let tell (run : Keeper_msg_async.ended Keeper_msg_async.record) =
          told := run.state :: !told;
          match !told with
          | [ _ ] ->
            Eio.Promise.resolve resolve_first ();
            Error "synthetic outbox failure"
          | _ -> Ok ()
        in
        let woken = ref 0 in
        let request_id =
          Keeper_msg_async.submit
            ~tell
            ~wake:(fun _ -> incr woken)
            ~background_sw:sw
            ~base_path
            ~caller
            ~keeper_name:"terminal-event-owed"
            ~f:(fun ~request_id:_ _request_sw -> done_ "ok")
            ()
          |> accepted_request_id
        in
        await env first;
        (* The worker lets go of the run after its failed [tell]. *)
        let rec await_released () =
          if Keeper_msg_async.For_testing.held_run_count () > 0
          then (
            Eio.Time.sleep (Eio.Stdenv.clock env) 0.01;
            await_released ())
        in
        Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) deadline_seconds await_released;
        (match load ~base_path request_id with
         | Keeper_msg_async.Found (Open _) -> ()
         | _ -> fail "a run whose receipt was not written was closed");
        let report = Keeper_msg_async.settle_open_runs ~tell ~base_path in
        check int "the next pass closes it with its answer" 1 report.answered;
        (match !told with
         | [ second; first ] ->
           check bool "the same end is told again" true (first = second);
           check bool "and it is the answer" true
             (first.ending = Keeper_msg_async.Answered (done_ "ok"))
         | _ -> fail "the end was not told exactly twice");
        check int "a pass wakes nobody" 0 !woken;
        (match load ~base_path request_id with
         | Keeper_msg_async.Found (Closed _) -> ()
         | _ -> fail "the run is still open after its receipt was written");
        let report = Keeper_msg_async.settle_open_runs ~tell ~base_path in
        check int "a closed run is not told again" 2 (List.length !told);
        check int "and the pass finds nothing" 0 report.answered)))
;;

(* The wake comes after the run is closed. A server that stops cancels it, and
   that was once stored as the end of a run whose receipt had been written. *)
let test_what_a_wake_raises_changes_nothing exn () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun env ->
      Eio.Switch.run (fun sw ->
        let told = ref 0 in
        let tell _ =
          incr told;
          Ok ()
        in
        let submit ~wake =
          Keeper_msg_async.submit
            ~tell
            ~wake
            ~background_sw:sw
            ~base_path
            ~caller
            ~keeper_name:"terminal-event-wake"
            ~f:(fun ~request_id:_ _request_sw -> done_ "ok")
            ()
          |> accepted_request_id
        in
        let first, resolve_first = Eio.Promise.create () in
        let request_id =
          submit ~wake:(fun _ ->
            Eio.Promise.resolve resolve_first ();
            raise exn)
        in
        await env first;
        (* The switch of the server still carries a run. *)
        let second, resolve_second = Eio.Promise.create () in
        let (_ : string) = submit ~wake:(fun _ -> Eio.Promise.resolve resolve_second ()) in
        await env second;
        (match load ~base_path request_id with
         | Keeper_msg_async.Found (Closed { state = { ending = Answered answer; _ }; _ }) ->
           check bool "the run is closed with its answer" true (answer = done_ "ok")
         | _ -> fail "the wake changed how the run ended");
        let report = Keeper_msg_async.settle_open_runs ~tell ~base_path in
        check int "a pass finds nothing to close" 0 report.answered;
        check int "each run was told once" 2 !told)))
;;

let test_closed_background_switch_rejects_worker_acceptance () =
  with_temp_base (fun base_path ->
    Eio_main.run (fun _env ->
      let submit_result = ref None in
      let told = ref 0 in
      (try
         Eio.Switch.run (fun sw ->
           Eio.Switch.fail sw Synthetic_background_switch_closed;
           submit_result :=
             Some
               (Eio.Cancel.protect (fun () ->
                  Keeper_msg_async.submit
                    ~tell:(fun _ ->
                      incr told;
                      Ok ())
                    ~wake:ignore
                    ~background_sw:sw
                    ~base_path
                    ~caller
                    ~keeper_name:"terminal-event-closed-background-switch"
                    ~f:(fun ~request_id:_ _request_sw ->
                      fail "worker ran on a closed background switch")
                    ())))
       with
       | Synthetic_background_switch_closed -> ()
       | Eio.Cancel.Cancelled Synthetic_background_switch_closed -> ());
      (match !submit_result with
       | Some (Error (Keeper_msg_async.Background_fork_failed { reason = _ })) -> ()
       | Some (Error error) ->
         fail (Keeper_msg_async.submit_error_to_json error |> Yojson.Safe.to_string)
       | Some (Ok (_ : string)) -> fail "a closed background switch accepted a run"
       | None -> fail "submit did not return before the background switch closed");
      match Keeper_msg_async.read_durable_active_inventory ~base_path with
      | Ok { entries = []; record_errors = [] } ->
        let report =
          Keeper_msg_async.settle_open_runs
            ~tell:(fun _ ->
              incr told;
              Ok ())
            ~base_path
        in
        check int "the refused run is told to nobody" 0
          (!told + report.never_started)
      | Ok _ -> fail "the refused run left its open record"
      | Error _ -> fail "the open runs could not be read"))
;;

let () =
  run
    "keeper_msg_async_terminal_event"
    [ ( "worker identity"
      , [ test_case "identified worker receives accepted request id" `Quick
            test_identified_worker_receives_accepted_request_id
        ] )
    ; ( "closing"
      , [ test_case "a receipt that was not written is owed still" `Quick
            test_a_receipt_that_was_not_written_is_owed_still
        ; test_case "a wake that is cancelled changes nothing" `Quick
            (test_what_a_wake_raises_changes_nothing (Eio.Cancel.Cancelled Exit))
        ; test_case "a wake that raises changes nothing" `Quick
            (test_what_a_wake_raises_changes_nothing (Failure "synthetic wake failure"))
        ; test_case
            "closed background switch rejects worker acceptance"
            `Quick
            test_closed_background_switch_rejects_worker_acceptance
        ] )
    ]
;;
