module Lock = Cross_context_mutex

type cancellation_outcome =
  | Returned
  | Cancelled
  | Raised of string

exception Requested_cancel

let rec await_atomic flag =
  if Atomic.get flag
  then ()
  else (
    Eio.Fiber.yield ();
    await_atomic flag)
;;

let await_atomic_in_domain flag =
  while not (Atomic.get flag) do
    Domain.cpu_relax ()
  done
;;

let test_eio_waiter_yields_until_owner_releases () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner_entered, resolve_owner_entered = Eio.Promise.create () in
  let release_owner, resolve_release_owner = Eio.Promise.create () in
  let waiter_attempted = Atomic.make false in
  let waiter_entered = Atomic.make false in
  let waiter_done, resolve_waiter_done = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Lock.with_lock lock (fun () ->
      Eio.Promise.resolve resolve_owner_entered ();
      Eio.Promise.await release_owner));
  Eio.Promise.await owner_entered;
  Eio.Fiber.fork ~sw (fun () ->
    Atomic.set waiter_attempted true;
    Lock.with_lock lock (fun () -> Atomic.set waiter_entered true);
    Eio.Promise.resolve resolve_waiter_done ());
  await_atomic waiter_attempted;
  Eio.Fiber.yield ();
  Alcotest.(check bool) "same lock remains serialized" false (Atomic.get waiter_entered);
  Eio.Promise.resolve resolve_release_owner ();
  Eio.Promise.await waiter_done;
  Alcotest.(check bool) "waiter enters after release" true (Atomic.get waiter_entered)
;;

let test_domain_owner_and_eio_waiter_share_lock () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let independent = Lock.create () in
  let owner_entered = Atomic.make false in
  let release_owner = Atomic.make false in
  let waiter_attempted = Atomic.make false in
  let waiter_entered = Atomic.make false in
  let holder =
    Domain.spawn (fun () ->
      Lock.with_lock lock (fun () ->
        Atomic.set owner_entered true;
        await_atomic_in_domain release_owner))
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set release_owner true;
      Domain.join holder)
    (fun () ->
       await_atomic owner_entered;
       let waiter_done, resolve_waiter_done = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         Atomic.set waiter_attempted true;
         Lock.with_lock lock (fun () -> Atomic.set waiter_entered true);
         Eio.Promise.resolve resolve_waiter_done ());
       await_atomic waiter_attempted;
       Eio.Fiber.yield ();
       Alcotest.(check bool)
         "Eio waiter does not re-lock Domain-owned mutex"
         false
         (Atomic.get waiter_entered);
       Lock.with_lock independent (fun () -> ());
       Atomic.set release_owner true;
       Eio.Promise.await waiter_done;
       Alcotest.(check bool) "waiter enters after Domain release" true
         (Atomic.get waiter_entered))
;;

let test_exception_does_not_poison_lock () =
  Eio_main.run @@ fun _env ->
  let lock = Lock.create () in
  (match Lock.with_lock lock (fun () -> raise Exit) with
   | _ -> Alcotest.fail "expected callback exception"
   | exception Exit -> ());
  Alcotest.(check int) "lock is reusable" 42 (Lock.with_lock lock (fun () -> 42))
;;

let test_durable_waiter_is_cancellable_before_acquisition () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner_entered = Atomic.make false in
  let release_owner = Atomic.make false in
  let callback_entered = Atomic.make false in
  let holder =
    Domain.spawn (fun () ->
      Lock.with_lock lock (fun () ->
        Atomic.set owner_entered true;
        await_atomic_in_domain release_owner))
  in
  Fun.protect
    ~finally:(fun () ->
      Atomic.set release_owner true;
      Domain.join holder)
    (fun () ->
       await_atomic owner_entered;
       let context, resolve_context = Eio.Promise.create () in
       let result, resolve_result = Eio.Promise.create () in
       Eio.Fiber.fork ~sw (fun () ->
         let outcome =
           try
             Eio.Cancel.sub (fun cancel_context ->
               Eio.Promise.resolve resolve_context cancel_context;
               Lock.with_durable_lock lock (fun () ->
                 Atomic.set callback_entered true);
               Returned)
           with
           | Eio.Cancel.Cancelled _ -> Cancelled
           | exn -> Raised (Printexc.to_string exn)
         in
         Eio.Promise.resolve resolve_result outcome);
       let cancel_context = Eio.Promise.await context in
       Eio.Cancel.cancel cancel_context Requested_cancel;
       (match Eio.Promise.await result with
        | Cancelled -> ()
        | Returned -> Alcotest.fail "cancelled waiter unexpectedly acquired the lock"
        | Raised detail -> Alcotest.failf "cancelled waiter raised: %s" detail);
       Alcotest.(check bool)
         "callback is not entered before acquisition"
         false
         (Atomic.get callback_entered);
       Atomic.set release_owner true;
       Alcotest.(check int)
         "lock remains reusable after cancelled waiter"
         7
         (Lock.with_lock lock (fun () -> 7)))
;;

let test_durable_callback_completes_before_cancellation_surfaces () =
  Eio_main.run @@ fun _env ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let context, resolve_context = Eio.Promise.create () in
  let entered, resolve_entered = Eio.Promise.create () in
  let release, resolve_release = Eio.Promise.create () in
  let durable_result, resolve_durable_result = Eio.Promise.create () in
  let cancellation_result, resolve_cancellation_result = Eio.Promise.create () in
  let committed = Atomic.make false in
  Eio.Fiber.fork ~sw (fun () ->
    let cancellation_outcome =
      try
        Eio.Cancel.sub (fun cancel_context ->
          Eio.Promise.resolve resolve_context cancel_context;
          let durable_outcome =
            try
              Lock.with_durable_lock lock (fun () ->
                Eio.Promise.resolve resolve_entered ();
                Eio.Promise.await release;
                Atomic.set committed true);
              Returned
            with
            | Eio.Cancel.Cancelled _ -> Cancelled
            | exn -> Raised (Printexc.to_string exn)
          in
          Eio.Promise.resolve resolve_durable_result durable_outcome;
          match durable_outcome with
          | Returned ->
            Eio.Fiber.check ();
            Returned
          | Cancelled | Raised _ -> durable_outcome)
      with
      | Eio.Cancel.Cancelled _ -> Cancelled
      | exn -> Raised (Printexc.to_string exn)
    in
    Eio.Promise.resolve resolve_cancellation_result cancellation_outcome);
  let cancel_context = Eio.Promise.await context in
  Eio.Promise.await entered;
  Eio.Cancel.cancel cancel_context Requested_cancel;
  Eio.Fiber.yield ();
  Alcotest.(check bool)
    "durable callback remains active while cancellation is pending"
    false
    (Atomic.get committed);
  Eio.Promise.resolve resolve_release ();
  (match Eio.Promise.await durable_result with
   | Returned -> ()
   | Cancelled -> Alcotest.fail "durable lock hid its committed result"
   | Raised detail -> Alcotest.failf "durable callback raised: %s" detail);
  Alcotest.(check bool)
    "durable callback committed before returning"
    true
    (Atomic.get committed);
  (match Eio.Promise.await cancellation_result with
   | Cancelled -> ()
   | Returned -> Alcotest.fail "explicit cancellation check did not propagate"
   | Raised detail -> Alcotest.failf "cancellation check raised: %s" detail);
  Alcotest.(check int)
    "durable lock is reusable after cancellation"
    9
    (Lock.with_lock lock (fun () -> 9))
;;

type held =
  { release : unit Eio.Promise.u
  ; left : unit Eio.Promise.t
  }

(* Forks a fiber that holds [lock] until [release] is resolved, and returns
   once it holds. *)
let hold ~sw lock =
  let entered, resolve_entered = Eio.Promise.create () in
  let released, release = Eio.Promise.create () in
  let left, resolve_left = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Lock.with_lock lock (fun () ->
      Eio.Promise.resolve resolve_entered ();
      Eio.Promise.await released);
    Eio.Promise.resolve resolve_left ());
  Eio.Promise.await entered;
  { release; left }
;;

let leave held =
  Eio.Promise.resolve held.release ();
  Eio.Promise.await held.left
;;

let free_now lock = Lock.try_with_lock lock (fun () -> ()) |> Option.is_some

(* Real seconds a bounded-wait case may take. A wait that never ends fails
   its case here and does not hang the suite. *)
let hang_guard_s = 30.0

let guarded f =
  Eio_main.run @@ fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) hang_guard_s f
;;

let test_bounded_wait_does_not_ask_on_a_free_lock () =
  guarded @@ fun () ->
  let lock = Lock.create () in
  let asked = ref false in
  let result =
    Lock.with_lock_until lock ~stop_waiting:(fun () -> asked := true) (fun ~give_back:_ -> 5)
  in
  Alcotest.(check (option int)) "callback ran" (Some 5) result;
  Alcotest.(check bool) "stop_waiting was not called" false !asked;
  Alcotest.(check bool) "lock is free again" true (free_now lock)
;;

let test_bounded_wait_ends_when_told () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner = hold ~sw lock in
  let stop, resolve_stop = Eio.Promise.create () in
  let entered = ref false in
  let waiter =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Lock.with_lock_until
        lock
        ~stop_waiting:(fun () -> Eio.Promise.await stop)
        (fun ~give_back:_ -> entered := true))
  in
  Eio.Promise.resolve resolve_stop ();
  Alcotest.(check (option unit))
    "waiter is told the lock is still held"
    None
    (Eio.Promise.await_exn waiter);
  Alcotest.(check bool) "callback did not run" false !entered;
  Alcotest.(check bool) "owner still holds the lock" false (free_now lock);
  leave owner;
  Alcotest.(check bool) "lock is free after the owner leaves" true (free_now lock)
;;

let test_bounded_wait_gets_the_lock_when_the_owner_leaves_first () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner = hold ~sw lock in
  let never, _ = Eio.Promise.create () in
  let waiter =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Lock.with_lock_until
        lock
        ~stop_waiting:(fun () -> Eio.Promise.await never)
        (fun ~give_back:_ -> 3))
  in
  leave owner;
  Alcotest.(check (option int)) "callback ran" (Some 3) (Eio.Promise.await_exn waiter);
  Alcotest.(check bool) "lock is free again" true (free_now lock)
;;

(* The owner leaves and the wait ends in one scheduler step. Whichever the
   waiter sees first, the callback runs exactly when the lock was given, and
   the lock is free afterwards. *)
let test_bounded_wait_and_release_together_leave_the_lock_free () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner = hold ~sw lock in
  let stop, resolve_stop = Eio.Promise.create () in
  let entered = ref false in
  let waiter =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Lock.with_lock_until
        lock
        ~stop_waiting:(fun () -> Eio.Promise.await stop)
        (fun ~give_back:_ -> entered := true))
  in
  Eio.Promise.resolve owner.release ();
  Eio.Promise.resolve resolve_stop ();
  let result = Eio.Promise.await_exn waiter in
  Eio.Promise.await owner.left;
  Alcotest.(check bool)
    "callback ran exactly when the lock was given"
    (Option.is_some result)
    !entered;
  Alcotest.(check bool) "lock is free" true (free_now lock)
;;

type cancellable_wait =
  { context : Eio.Cancel.t
  ; outcome : cancellation_outcome Eio.Promise.t
  ; entered : bool ref
  }

(* Forks a fiber that waits for [lock] inside a cancellation context of its
   own, and returns once it waits. *)
let wait_cancellably ~sw lock =
  let never, _ = Eio.Promise.create () in
  let entered = ref false in
  let context, resolve_context = Eio.Promise.create () in
  let outcome, resolve_outcome = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      try
        Eio.Cancel.sub (fun cancel_context ->
          Eio.Promise.resolve resolve_context cancel_context;
          ignore
            (Lock.with_lock_until
               lock
               ~stop_waiting:(fun () -> Eio.Promise.await never)
               (fun ~give_back:_ -> entered := true)
             : unit option);
          Returned)
      with
      | Eio.Cancel.Cancelled _ -> Cancelled
      | exn -> Raised (Printexc.to_string exn)
    in
    Eio.Promise.resolve resolve_outcome result);
  { context = Eio.Promise.await context; outcome; entered }
;;

let check_was_cancelled wait =
  (match Eio.Promise.await wait.outcome with
   | Cancelled -> ()
   | Returned -> Alcotest.fail "cancelled waiter returned"
   | Raised detail -> Alcotest.failf "cancelled waiter raised: %s" detail);
  Alcotest.(check bool) "callback did not run" false !(wait.entered)
;;

let test_bounded_wait_cancelled_leaves_the_lock_to_its_owner () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner = hold ~sw lock in
  let wait = wait_cancellably ~sw lock in
  Eio.Cancel.cancel wait.context Requested_cancel;
  check_was_cancelled wait;
  Alcotest.(check bool) "owner still holds the lock" false (free_now lock);
  leave owner;
  Alcotest.(check bool) "lock is free after the owner leaves" true (free_now lock)
;;

(* The owner leaves and its release wakes the waiting fiber. Before that fiber
   runs, the caller is cancelled: the fiber takes the lock, and the call ends
   in the cancellation without having run its callback. The lock it was given
   is given back. *)
let test_bounded_wait_cancelled_after_the_release_gives_the_lock_back () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner = hold ~sw lock in
  let wait = wait_cancellably ~sw lock in
  Eio.Promise.resolve owner.release ();
  Eio.Fiber.yield ();
  Eio.Cancel.cancel wait.context Requested_cancel;
  check_was_cancelled wait;
  Eio.Promise.await owner.left;
  Alcotest.(check bool) "lock is free" true (free_now lock)
;;

exception Wait_failed

(* As above, with a [stop_waiting] that raises in place of the cancellation. *)
let test_bounded_wait_that_raises_after_the_release_gives_the_lock_back () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let owner = hold ~sw lock in
  let stop, resolve_stop = Eio.Promise.create () in
  let entered = ref false in
  let waiter =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Lock.with_lock_until
        lock
        ~stop_waiting:(fun () ->
          Eio.Promise.await stop;
          raise Wait_failed)
        (fun ~give_back:_ -> entered := true))
  in
  Eio.Promise.resolve owner.release ();
  Eio.Promise.resolve resolve_stop ();
  (match Eio.Promise.await waiter with
   | Error Wait_failed -> ()
   | Error exn -> Alcotest.failf "the wait raised %s" (Printexc.to_string exn)
   | Ok (Some ()) | Ok None -> Alcotest.fail "the wait that raised returned");
  Eio.Promise.await owner.left;
  Alcotest.(check bool) "callback did not run" false !entered;
  Alcotest.(check bool) "lock is free" true (free_now lock)
;;

exception Callback_failed

let no_wait () = Alcotest.fail "a free lock was waited for"

let test_bounded_wait_callback_that_raises_releases_the_lock () =
  guarded @@ fun () ->
  let lock = Lock.create () in
  (match
     Lock.with_lock_until lock ~stop_waiting:no_wait (fun ~give_back:_ ->
       raise Callback_failed)
   with
   | exception Callback_failed -> ()
   | Some () | None -> Alcotest.fail "the callback that raised returned");
  Alcotest.(check bool) "lock is free" true (free_now lock)
;;

let test_bounded_wait_cancelled_callback_releases_the_lock () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let never, _ = Eio.Promise.create () in
  let context, resolve_context = Eio.Promise.create () in
  let holder =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Eio.Cancel.sub (fun cancel_context ->
        Lock.with_lock_until lock ~stop_waiting:no_wait (fun ~give_back:_ ->
          Eio.Promise.resolve resolve_context cancel_context;
          Eio.Promise.await never)))
  in
  let context = Eio.Promise.await context in
  Alcotest.(check bool) "the callback holds the lock" false (free_now lock);
  Eio.Cancel.cancel context Requested_cancel;
  (match Eio.Promise.await holder with
   | Error (Eio.Cancel.Cancelled _) -> ()
   | Error exn -> Alcotest.failf "the callback raised %s" (Printexc.to_string exn)
   | Ok (Some ()) | Ok None -> Alcotest.fail "the cancelled callback returned");
  Alcotest.(check bool) "lock is free" true (free_now lock)
;;

(* The callback gives the lock back and goes on working. Another holder takes
   the lock meanwhile, and the end of the callback leaves it with that
   holder. *)
let test_bounded_wait_gives_the_lock_back_before_its_callback_ends () =
  guarded @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let lock = Lock.create () in
  let gave_back, resolve_gave_back = Eio.Promise.create () in
  let finish, resolve_finish = Eio.Promise.create () in
  let early =
    Eio.Fiber.fork_promise ~sw (fun () ->
      Lock.with_lock_until lock ~stop_waiting:no_wait (fun ~give_back ->
        give_back ();
        give_back ();
        Eio.Promise.resolve resolve_gave_back ();
        Eio.Promise.await finish;
        7))
  in
  Eio.Promise.await gave_back;
  Alcotest.(check bool) "lock is free once given back" true (free_now lock);
  let next = hold ~sw lock in
  Eio.Promise.resolve resolve_finish ();
  Alcotest.(check (option int)) "callback returned" (Some 7) (Eio.Promise.await_exn early);
  Alcotest.(check bool) "the next holder still holds the lock" false (free_now lock);
  leave next;
  Alcotest.(check bool) "lock is free after the next holder leaves" true (free_now lock)
;;

let () =
  Alcotest.run
    "cross-context-mutex"
    [ ( "serialization"
      , [ Alcotest.test_case "Eio waiter yields" `Quick
            test_eio_waiter_yields_until_owner_releases
        ; Alcotest.test_case "Domain owner excludes Eio waiter" `Quick
            test_domain_owner_and_eio_waiter_share_lock
        ; Alcotest.test_case "callback exception releases lock" `Quick
            test_exception_does_not_poison_lock
        ; Alcotest.test_case "durable waiter acquisition is cancellable" `Quick
            test_durable_waiter_is_cancellable_before_acquisition
        ; Alcotest.test_case
            "durable callback completes before cancellation"
            `Quick
            test_durable_callback_completes_before_cancellation_surfaces
        ] )
    ; ( "bounded wait"
      , [ Alcotest.test_case "free lock is taken without asking" `Quick
            test_bounded_wait_does_not_ask_on_a_free_lock
        ; Alcotest.test_case "wait ends when told" `Quick test_bounded_wait_ends_when_told
        ; Alcotest.test_case "owner leaving first gives the lock" `Quick
            test_bounded_wait_gets_the_lock_when_the_owner_leaves_first
        ; Alcotest.test_case "release and end of wait together" `Quick
            test_bounded_wait_and_release_together_leave_the_lock_free
        ; Alcotest.test_case "cancelled wait leaves the lock to its owner" `Quick
            test_bounded_wait_cancelled_leaves_the_lock_to_its_owner
        ; Alcotest.test_case "cancelled after the release gives the lock back" `Quick
            test_bounded_wait_cancelled_after_the_release_gives_the_lock_back
        ; Alcotest.test_case "callback that raises releases the lock" `Quick
            test_bounded_wait_callback_that_raises_releases_the_lock
        ; Alcotest.test_case "cancelled callback releases the lock" `Quick
            test_bounded_wait_cancelled_callback_releases_the_lock
        ; Alcotest.test_case "lock given back before the callback ends" `Quick
            test_bounded_wait_gives_the_lock_back_before_its_callback_ends
        ; Alcotest.test_case "raising after the release gives the lock back" `Quick
            test_bounded_wait_that_raises_after_the_release_gives_the_lock_back
        ] )
    ]
;;
