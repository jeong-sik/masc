(** The retry schedule of a polled lease, and how fibers of one process wait
    for it behind one another.

    The lease here is a variable and a sleep is a function of the test, so
    each case fixes its own interleaving and none waits for real time. *)

open Alcotest
module Acquisition = Workspace_lease_acquisition
module Mutex = Cross_context_mutex

(* Real seconds a case may take. A fiber left waiting for a wake that never
   comes fails its case here and does not hang the suite. *)
let hang_guard_s = 30.0

let run_case f () =
  Eio_main.run @@ fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) hang_guard_s f
;;

(* A lease with at most one owner. *)
type shared_lease = { mutable owner : string option }

let lease_of shared ~owner : Acquisition.lease =
  { attempt =
      (fun () ->
        match shared.owner with
        | None ->
          shared.owner <- Some owner;
          true
        | Some _ -> false)
  ; release =
      (fun () ->
        match shared.owner with
        | Some current when String.equal current owner -> shared.owner <- None
        | Some _ | None -> ())
  }
;;

let counting (lease : Acquisition.lease) =
  let made = ref 0 in
  ( made
  , { lease with
      Acquisition.attempt =
        (fun () ->
          incr made;
          lease.attempt ())
    } )
;;

(* Time does not pass: a sleep ends only by being cancelled. A fiber that
   gets its lease with this sleep was woken by something other than a retry. *)
let frozen sleeping (_ : float) =
  incr sleeping;
  Fun.protect ~finally:(fun () -> decr sleeping) Eio.Fiber.await_cancel
;;

(* Every sleep is over after one yield, so a fiber spends its whole retry
   schedule at once. *)
let instant sleeps (_ : float) =
  incr sleeps;
  Eio.Fiber.yield ()
;;

(* What a caller does with an acquisition: [body] under the lease, then the
   release. [false] means the lease was refused. *)
let with_lease ~sleep mutex (lease : Acquisition.lease) body =
  Acquisition.behind_holder
    ~sleep
    ~wait_for_mutex:(Mutex.with_lock_until mutex)
    lease
    (function
      | Acquisition.Acquired ->
        Fun.protect ~finally:lease.release body;
        true
      | Acquisition.Contended -> false)
;;

type holder =
  { leave : unit Eio.Promise.u
  ; left : unit Eio.Promise.t
  }

(* Forks a fiber that holds the mutex and the lease until told to leave, and
   returns once it is inside. *)
let hold ~sw mutex lease =
  let inside, notify_inside = Eio.Promise.create () in
  let told_to_leave, leave = Eio.Promise.create () in
  let left, notify_left = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let entered =
      with_lease ~sleep:(frozen (ref 0)) mutex lease (fun () ->
        Eio.Promise.resolve notify_inside ();
        Eio.Promise.await told_to_leave)
    in
    if not entered then fail "the holder was refused a free lease";
    Eio.Promise.resolve notify_left ());
  Eio.Promise.await inside;
  { leave; left }
;;

let let_go holder =
  Eio.Promise.resolve holder.leave ();
  Eio.Promise.await holder.left
;;

let mutex_is_free mutex = Option.is_some (Mutex.try_with_lock mutex ignore)

let test_poll_takes_a_free_lease =
  run_case
  @@ fun () ->
  let shared = { owner = None } in
  let sleeps = ref 0 in
  let made, lease = counting (lease_of shared ~owner:"caller") in
  (match Acquisition.poll ~sleep:(instant sleeps) lease with
   | Acquisition.Acquired -> ()
   | Acquisition.Contended -> fail "a free lease was refused");
  check int "one attempt" 1 !made;
  check int "no sleep" 0 !sleeps;
  check (option string) "the lease is the caller's" (Some "caller") shared.owner
;;

let test_poll_gives_up_after_its_attempts =
  run_case
  @@ fun () ->
  let shared = { owner = Some "elsewhere" } in
  let sleeps = ref 0 in
  let made, lease = counting (lease_of shared ~owner:"caller") in
  (match Acquisition.poll ~sleep:(instant sleeps) lease with
   | Acquisition.Contended -> ()
   | Acquisition.Acquired -> fail "a held lease was acquired");
  check int "every attempt was made" Acquisition.attempts !made;
  check int "one sleep between two attempts" (Acquisition.attempts - 1) !sleeps
;;

(* Eight fibers wait for a held lease on their first retry. Time does not
   pass, so each gets the lease only because a release woke it, and they get
   it in the order they came. *)
let test_release_wakes_the_waiters_in_order =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let sleeping = ref 0 in
  let waiters = List.init 8 (fun index -> index + 1) in
  let entered = ref [] in
  let refused = ref 0 in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    List.iter
      (fun id ->
         Eio.Fiber.fork ~sw (fun () ->
           let lease = lease_of shared ~owner:(string_of_int id) in
           let got =
             with_lease ~sleep:(frozen sleeping) mutex lease (fun () ->
               entered := id :: !entered;
               Eio.Fiber.yield ())
           in
           if not got then incr refused))
      waiters;
    check int "every waiter sleeps on its first retry" (List.length waiters) !sleeping;
    let_go holder);
  check int "no waiter was refused" 0 !refused;
  check (list int) "the waiters entered in the order they came" waiters (List.rev !entered);
  check int "no waiter is left in a retry sleep" 0 !sleeping;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* The holder's lease runs out while the holder is still inside. The next
   fiber takes it over at its first attempt, without the mutex and without a
   sleep. *)
let test_waiter_takes_over_a_lease_that_ran_out =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let sleeping = ref 0 in
  let ran_beside_the_holder = ref false in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    shared.owner <- None;
    let got =
      with_lease ~sleep:(frozen sleeping) mutex (lease_of shared ~owner:"waiter") (fun () ->
        ran_beside_the_holder := not (mutex_is_free mutex))
    in
    check bool "the waiter got the lease" true got;
    let_go holder);
  check bool "the waiter ran while the holder was still inside" true !ran_beside_the_holder;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* A holder that does not leave. The waiter behind it makes the attempts a
   polling fiber makes, with a sleep between two of them, and is refused. *)
let test_waiter_is_refused_after_its_attempts =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let sleeps = ref 0 in
  let made, lease = counting (lease_of shared ~owner:"waiter") in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    let got = with_lease ~sleep:(instant sleeps) mutex lease ignore in
    check bool "the waiter was refused" false got;
    check (option string) "the lease is still the holder's" (Some "holder") shared.owner;
    let_go holder);
  check int "every attempt was made" Acquisition.attempts !made;
  check int "one sleep between two attempts" (Acquisition.attempts - 1) !sleeps
;;

(* The holder leaves after the waiter has made some attempts, and by then the
   lease belongs to another process. Given the mutex, the waiter makes only
   the attempts it has left. *)
let test_attempts_made_while_waiting_are_not_made_again =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let sleeps = ref 0 in
  let made, lease = counting (lease_of shared ~owner:"waiter") in
  let attempts_before_the_holder_leaves = 10 in
  let inside, notify_inside = Eio.Promise.create () in
  let got = ref true in
  Eio.Fiber.both
    (fun () ->
       let entered =
         with_lease ~sleep:(frozen (ref 0)) mutex (lease_of shared ~owner:"holder") (fun () ->
           Eio.Promise.resolve notify_inside ();
           while !made < attempts_before_the_holder_leaves do
             Eio.Fiber.yield ()
           done;
           shared.owner <- Some "elsewhere")
       in
       if not entered then fail "the holder was refused a free lease")
    (fun () ->
       Eio.Promise.await inside;
       got := with_lease ~sleep:(instant sleeps) mutex lease ignore);
  check bool "the waiter was refused" false !got;
  check int "attempts in all" Acquisition.attempts !made;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

exception Requested_cancel

type cancellable_wait =
  { context : Eio.Cancel.t
  ; was_cancelled : bool Eio.Promise.t
  ; body_ran : bool ref
  }

(* Forks a fiber that acquires inside a cancellation context of its own, and
   returns when that fiber first waits. *)
let acquire_cancellably ~sw ~sleep mutex lease =
  let body_ran = ref false in
  let context, notify_context = Eio.Promise.create () in
  let was_cancelled, notify = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let cancelled =
      try
        Eio.Cancel.sub (fun context ->
          Eio.Promise.resolve notify_context context;
          ignore (with_lease ~sleep mutex lease (fun () -> body_ran := true) : bool));
        false
      with
      | Eio.Cancel.Cancelled _ -> true
    in
    Eio.Promise.resolve notify cancelled);
  { context = Eio.Promise.await context; was_cancelled; body_ran }
;;

let test_cancelled_waiter_takes_nothing =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let sleeping = ref 0 in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    let wait =
      acquire_cancellably ~sw ~sleep:(frozen sleeping) mutex (lease_of shared ~owner:"waiter")
    in
    check int "the waiter sleeps on its first retry" 1 !sleeping;
    Eio.Cancel.cancel wait.context Requested_cancel;
    check bool "the waiter was cancelled" true (Eio.Promise.await wait.was_cancelled);
    check bool "its body did not run" false !(wait.body_ran);
    check int "it left its retry sleep" 0 !sleeping;
    check (option string) "the lease is still the holder's" (Some "holder") shared.owner;
    let_go holder);
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* The waiter takes over a lease that ran out, and its caller is cancelled
   before the waiter has left its wait. The lease it took is given back. *)
let test_waiter_cancelled_after_a_takeover_gives_the_lease_back =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    shared.owner <- None;
    let wait =
      acquire_cancellably ~sw ~sleep:(frozen (ref 0)) mutex (lease_of shared ~owner:"waiter")
    in
    check (option string) "the waiter took the lease over" (Some "waiter") shared.owner;
    check bool "its body has not started" false !(wait.body_ran);
    Eio.Cancel.cancel wait.context Requested_cancel;
    check bool "the waiter was cancelled" true (Eio.Promise.await wait.was_cancelled);
    check bool "its body did not run" false !(wait.body_ran);
    check (option string) "the lease was given back" None shared.owner;
    let_go holder);
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* Two fibers take two leases in opposite orders. Neither second acquisition
   can be given its lease while the other waits, so each spends its
   attempts: the pair ends, and a fiber that could not get its second lease
   is told so. *)
let test_opposite_orders_end =
  run_case
  @@ fun () ->
  let first = Mutex.create (), { owner = None } in
  let second = Mutex.create (), { owner = None } in
  let sleeps = ref 0 in
  let sleep = instant sleeps in
  let both_hold, notify_both_hold = Eio.Promise.create () in
  let holding = ref 0 in
  let nested = ref [] in
  let take ~owner ~outer:(outer_mutex, outer_lease) ~inner:(inner_mutex, inner_lease) =
    let entered =
      with_lease ~sleep outer_mutex (lease_of outer_lease ~owner) (fun () ->
        incr holding;
        if !holding = 2 then Eio.Promise.resolve notify_both_hold ();
        Eio.Promise.await both_hold;
        let got = with_lease ~sleep inner_mutex (lease_of inner_lease ~owner) ignore in
        nested := got :: !nested)
    in
    if not entered then fail "an outer lease was refused"
  in
  Eio.Fiber.both
    (fun () -> take ~owner:"one" ~outer:first ~inner:second)
    (fun () -> take ~owner:"two" ~outer:second ~inner:first);
  check int "both nested acquisitions returned" 2 (List.length !nested);
  check bool "a nested acquisition was refused" true (List.exists not !nested);
  List.iter
    (fun (mutex, shared) ->
       check (option string) "the lease is free" None shared.owner;
       check bool "the mutex is free" true (mutex_is_free mutex))
    [ first; second ]
;;

let () =
  run
    "workspace lease acquisition"
    [ ( "poll"
      , [ test_case "takes a free lease at once" `Quick test_poll_takes_a_free_lease
        ; test_case "gives up after its attempts" `Quick test_poll_gives_up_after_its_attempts
        ] )
    ; ( "behind a holder"
      , [ test_case "a release wakes the waiters in order" `Quick
            test_release_wakes_the_waiters_in_order
        ; test_case "a waiter takes over a lease that ran out" `Quick
            test_waiter_takes_over_a_lease_that_ran_out
        ; test_case "a waiter is refused after its attempts" `Quick
            test_waiter_is_refused_after_its_attempts
        ; test_case "attempts made while waiting are not made again" `Quick
            test_attempts_made_while_waiting_are_not_made_again
        ; test_case "a cancelled waiter takes nothing" `Quick
            test_cancelled_waiter_takes_nothing
        ; test_case "a waiter cancelled after a takeover gives the lease back" `Quick
            test_waiter_cancelled_after_a_takeover_gives_the_lease_back
        ; test_case "opposite orders end" `Quick test_opposite_orders_end
        ] )
    ]
;;
