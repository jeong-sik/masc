(* One call of an account at a time ([Runtime_account_call]): the door that
   refuses, the door that waits its turn, and what the two do to each other.

   A fiber that is forked is given the processor before the next step of the
   test looks, by a yield, so no case waits on a clock. *)

open Alcotest

module Call = Runtime_account_call
module Id = Authz_types.Provider_account_id

exception Cancel_waiter
exception Work_failed

let account_of hex =
  match Id.of_string (String.make 64 hex) with
  | Ok id -> id
  | Error _ -> fail "a made-up account id was refused"
;;

let one = account_of 'a'
let other = account_of 'b'

(* Whether a call that does not wait gets the account now. *)
let free account = Call.one_call_of account ~busy:() (fun _ -> Ok ()) = Ok ()

(* Runs [f] in the running call of [one], which nothing else holds yet. *)
let hold f =
  match Call.try_acquire one (fun _ -> f ()) with
  | Call.Acquired () -> ()
  | Call.Account_busy _ -> fail "the account already had a running call"
;;

let test_refused_while_a_call_runs () =
  Eio_main.run
  @@ fun _env ->
  let inner =
    Call.one_call_of one ~busy:() (fun call ->
      check bool "the call names its account" true (Id.equal one (Call.account call));
      Ok (free one))
  in
  check bool "a second call is refused while the first runs" true (inner = Ok false);
  check bool "the account is free after the call" true (free one)
;;

let test_another_account_is_not_held () =
  Eio_main.run
  @@ fun _env ->
  let inner = Call.one_call_of one ~busy:() (fun _ -> Ok (free other)) in
  check bool "a call of another account runs meanwhile" true (inner = Ok true)
;;

let test_free_after_the_work_raises () =
  Eio_main.run
  @@ fun env ->
  (match Call.one_call_of one ~busy:() (fun _ -> raise Work_failed) with
   | exception Work_failed -> ()
   | Ok () | Error () -> fail "the exception of the work did not surface");
  check bool "free after the call that does not wait raised" true (free one);
  (match
     Call.call_in_turn_of_with_timeout ~clock:(Eio.Stdenv.clock env) ~timeout_s:5.0 one
       (fun _ -> raise Work_failed)
   with
   | exception Work_failed -> ()
   | Call.Acquired () | Call.Account_busy _ ->
     fail "the exception of the work did not surface");
  check bool "free after the call that waits raised" true (free one)
;;

let test_try_acquire_returns_account_busy_without_blocking () =
  Eio_main.run
  @@ fun _env ->
  let held, release = Eio.Promise.create () in
  let started, mark_started = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      ignore
        (Call.try_acquire one (fun _ ->
           Eio.Promise.resolve mark_started ();
           Eio.Promise.await held;
           "holder")));
    Eio.Promise.await started;
    (match Call.try_acquire one (fun _ -> "unexpected") with
     | Call.Account_busy acct ->
       check bool "busy reports the contended account id" true (Id.equal one acct)
     | Call.Acquired _ -> fail "contended account was acquired concurrently");
    (match Call.try_acquire other (fun _ -> "sibling-ok") with
     | Call.Acquired "sibling-ok" -> ()
     | Call.Acquired _ | Call.Account_busy _ ->
       fail "sibling account was blocked by contended account");
    Eio.Promise.resolve release ());
  match Call.try_acquire one (fun _ -> "free-again") with
  | Call.Acquired "free-again" -> ()
  | Call.Acquired _ | Call.Account_busy _ ->
    fail "account was not released after holder completed"
;;

let test_call_in_turn_of_with_timeout_preserves_fifo_order () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let ran = ref [] in
  let first_may_end, end_first = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      match
        Call.call_in_turn_of_with_timeout ~clock ~timeout_s:5.0 one (fun _ ->
          Eio.Promise.await first_may_end;
          ran := 0 :: !ran)
      with
      | Call.Acquired () -> ()
      | Call.Account_busy _ -> fail "first holder unexpectedly busy");
    Eio.Fiber.yield ();
    List.iter
      (fun n ->
         Eio.Fiber.fork ~sw (fun () ->
           match
             Call.call_in_turn_of_with_timeout ~clock ~timeout_s:5.0 one (fun _ ->
               ran := n :: !ran)
           with
           | Call.Acquired () -> ()
           | Call.Account_busy _ -> fail "queued waiter unexpectedly timed out");
         Eio.Fiber.yield ())
      [ 1; 2; 3 ];
    check (list int) "no queued waiter ran before holder released" [] !ran;
    check bool "non-blocking caller cannot jump queued waiters" false (free one);
    Eio.Promise.resolve end_first ());
  check (list int) "bounded FIFO waiters ran in arrival order" [ 0; 1; 2; 3 ] (List.rev !ran);
  check bool "account free after all bounded waiters finish" true (free one)
;;

let test_call_in_turn_of_with_timeout_expires_and_cleans_up () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let held, mark_held = Eio.Promise.create () in
  let release, do_release = Eio.Promise.create () in
  let ran_timed_out = ref false in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      hold (fun () ->
        Eio.Promise.resolve mark_held ();
        Eio.Promise.await release));
    Eio.Promise.await held;
    (match
       Call.call_in_turn_of_with_timeout ~clock ~timeout_s:0.05 one (fun _ ->
         ran_timed_out := true;
         "should-not-run")
     with
     | Call.Account_busy acct ->
       check bool "timeout reports busy account id" true (Id.equal one acct)
     | Call.Acquired _ -> fail "waiter acquired slot despite active holder");
    check bool "timed-out work did not execute" false !ran_timed_out;
    Eio.Promise.resolve do_release ());
  check bool "account is reusable and entry cleaned up after timeout" true (free one)
;;

let test_call_in_turn_of_with_timeout_does_not_cancel_long_work () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  (match
     Call.call_in_turn_of_with_timeout ~clock ~timeout_s:0.02 one (fun _ ->
       Eio.Time.sleep clock 0.08;
       "completed-past-admission-timeout")
   with
   | Call.Acquired v ->
     check string "healthy work outlives admission wait budget"
       "completed-past-admission-timeout" v
   | Call.Account_busy _ -> fail "uncontended work failed to acquire");
  check bool "account free after long work finishes" true (free one)
;;

let test_call_in_turn_of_with_timeout_cancel_during_wait () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let ran = ref [] in
  let first_may_end, end_first = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      hold (fun () ->
        Eio.Promise.await first_may_end;
        ran := "first" :: !ran));
    Eio.Fiber.yield ();
    (match
       Eio.Switch.run (fun waiter_sw ->
         Eio.Fiber.fork ~sw:waiter_sw (fun () ->
           ignore
             (Call.call_in_turn_of_with_timeout ~clock ~timeout_s:5.0 one (fun _ ->
                ran := "cancelled" :: !ran)));
         Eio.Fiber.yield ();
         Eio.Switch.fail waiter_sw Cancel_waiter)
     with
     | () -> fail "switch failure did not surface"
     | exception Cancel_waiter -> ());
    Eio.Fiber.fork ~sw (fun () ->
      match
        Call.call_in_turn_of_with_timeout ~clock ~timeout_s:5.0 one (fun _ ->
          ran := "next" :: !ran)
      with
      | Call.Acquired () -> ()
      | Call.Account_busy _ -> fail "subsequent waiter unexpectedly timed out");
    Eio.Fiber.yield ();
    Eio.Promise.resolve end_first ());
  check (list string) "cancelled bounded waiter skipped and next waiter ran"
    [ "first"; "next" ] (List.rev !ran);
  check bool "account free after cancelled bounded waiter" true (free one)
;;

let test_call_in_turn_of_with_timeout_non_positive_delegates_to_try_acquire () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let held, mark_held = Eio.Promise.create () in
  let release, do_release = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      hold (fun () ->
        Eio.Promise.resolve mark_held ();
        Eio.Promise.await release));
    Eio.Promise.await held;
    check bool "zero timeout returns Account_busy immediately" true
      (match Call.call_in_turn_of_with_timeout ~clock ~timeout_s:0.0 one (fun _ -> ()) with
       | Call.Account_busy acct -> Id.equal one acct
       | Call.Acquired () -> false);
    check bool "NaN timeout returns Account_busy immediately" true
      (match Call.call_in_turn_of_with_timeout ~clock ~timeout_s:Float.nan one (fun _ -> ()) with
       | Call.Account_busy acct -> Id.equal one acct
       | Call.Acquired () -> false);
    Eio.Promise.resolve do_release ());
  check bool "zero timeout succeeds when free" true
    (match Call.call_in_turn_of_with_timeout ~clock ~timeout_s:0.0 one (fun _ -> "ok") with
     | Call.Acquired "ok" -> true
     | Call.Acquired _ | Call.Account_busy _ -> false)
;;

let () =
  run
    "runtime_account_call"
    [ ( "one call of an account at a time"
      , [ test_case "refused while a call runs" `Quick test_refused_while_a_call_runs
        ; test_case
            "try_acquire returns typed Account_busy without blocking"
            `Quick
            test_try_acquire_returns_account_busy_without_blocking
        ; test_case
            "call_in_turn_of_with_timeout preserves FIFO order"
            `Quick
            test_call_in_turn_of_with_timeout_preserves_fifo_order
        ; test_case
            "call_in_turn_of_with_timeout expires with Account_busy and cleans up"
            `Quick
            test_call_in_turn_of_with_timeout_expires_and_cleans_up
        ; test_case
            "call_in_turn_of_with_timeout does not cancel healthy long work"
            `Quick
            test_call_in_turn_of_with_timeout_does_not_cancel_long_work
        ; test_case
            "call_in_turn_of_with_timeout propagates outer cancellation and keeps slot usable"
            `Quick
            test_call_in_turn_of_with_timeout_cancel_during_wait
        ; test_case
            "call_in_turn_of_with_timeout non-positive timeout delegates to try_acquire"
            `Quick
            test_call_in_turn_of_with_timeout_non_positive_delegates_to_try_acquire
        ; test_case "another account is not held" `Quick test_another_account_is_not_held
        ; test_case "free after the work raises" `Quick test_free_after_the_work_raises
        ] )
    ]
;;
