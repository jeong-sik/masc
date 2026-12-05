(** The retry schedule of a polled lease, and how fibers of one process take
    their turns at it.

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

(* The schedule this suite holds the module to, written out: a change to the
   module's constants fails here. *)
let attempts_of_one_acquisition = 50
let sleeps_of_one_acquisition = 49

let delay_bound index = Float.min 0.5 (0.05 *. (2.0 ** float_of_int index))

(* A lease with at most one owner. *)
type shared_lease = { mutable owner : string option }

type lease =
  { attempt : unit -> bool
  ; release : unit -> unit
  ; attempted : int ref
  }

(* [release_steps] is how many times a release lets other fibers run after it
   has freed the lease and before it returns, as a release that writes to a
   store does. *)
let lease_of ?(release_steps = 0) shared ~owner =
  let attempted = ref 0 in
  { attempt =
      (fun () ->
        incr attempted;
        match shared.owner with
        | None ->
          shared.owner <- Some owner;
          true
        | Some _ -> false)
  ; release =
      (fun () ->
        (match shared.owner with
         | Some current when String.equal current owner -> shared.owner <- None
         | Some _ | None -> ());
        Eio.Cancel.protect (fun () ->
          for _ = 1 to release_steps do
            Eio.Fiber.yield ()
          done))
  ; attempted
  }
;;

(* Time does not pass: a sleep ends only by being cancelled. A fiber that
   gets its lease with this sleep was woken by something other than a retry. *)
let frozen sleeping (_ : float) =
  incr sleeping;
  Fun.protect ~finally:(fun () -> decr sleeping) Eio.Fiber.await_cancel
;;

(* Every sleep is over after one yield, so a fiber spends its retry schedule
   in as many scheduler turns. The delays asked for are kept, newest first. *)
let instant asked delay =
  asked := delay :: !asked;
  Eio.Fiber.yield ()
;;

(* A lease that outlives its case. *)
let never_ends () = Eio.Fiber.await_cancel ()

(* What a caller does with an acquisition: [body] under the lease, then the
   release. [false] means the lease was refused. *)
let with_lease ?(lease_ended = never_ends) ~sleep mutex lease body =
  Acquisition.in_turn
    ~sleep
    ~lease_ended
    ~wait_for_mutex:(Mutex.with_lock_until mutex)
    lease.attempt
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
let hold ?lease_ended ~sw mutex lease =
  let inside, notify_inside = Eio.Promise.create () in
  let told_to_leave, leave = Eio.Promise.create () in
  let left, notify_left = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let entered =
      with_lease ?lease_ended ~sleep:(frozen (ref 0)) mutex lease (fun () ->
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

(* The delays one acquisition asked for, oldest first, against the schedule:
   each below its bound, and together neither the bounds themselves nor a
   small fraction of them. *)
let check_follows_the_schedule asked =
  let delays = List.rev asked in
  check int "one sleep between two attempts" sleeps_of_one_acquisition (List.length delays);
  List.iteri
    (fun index delay ->
       let bound = delay_bound index in
       if delay < 0.0 || delay > bound
       then failf "sleep %d asked for %.3f s, above its bound of %.3f s" index delay bound)
    delays;
  let bounds = List.init sleeps_of_one_acquisition delay_bound in
  let sum = List.fold_left ( +. ) 0.0 in
  check (float 1e-9) "the bounds add up to 23.25 s" 23.25 (sum bounds);
  (* Uniform draws below these bounds add up to 11.6 s on average, with a
     standard deviation under 1 s. *)
  if sum delays < 5.0 then failf "the sleeps add up to %.2f s: the delay does not grow" (sum delays);
  if sum delays >= sum bounds then fail "every sleep is its bound: there is no jitter"
;;

let test_poll_takes_a_free_lease =
  run_case
  @@ fun () ->
  let shared = { owner = None } in
  let asked = ref [] in
  let lease = lease_of shared ~owner:"caller" in
  (match Acquisition.poll ~sleep:(instant asked) lease.attempt with
   | Acquisition.Acquired -> ()
   | Acquisition.Contended -> fail "a free lease was refused");
  check int "one attempt" 1 !(lease.attempted);
  check int "no sleep" 0 (List.length !asked);
  check (option string) "the lease is the caller's" (Some "caller") shared.owner
;;

let test_poll_gives_up_after_its_attempts =
  run_case
  @@ fun () ->
  let shared = { owner = Some "elsewhere" } in
  let asked = ref [] in
  let lease = lease_of shared ~owner:"caller" in
  (match Acquisition.poll ~sleep:(instant asked) lease.attempt with
   | Acquisition.Contended -> ()
   | Acquisition.Acquired -> fail "a held lease was acquired");
  check int "the module's attempts" attempts_of_one_acquisition Acquisition.attempts;
  check int "every attempt was made" attempts_of_one_acquisition !(lease.attempted);
  check_follows_the_schedule !asked
;;

(* One acquisition cannot tell a cap of 0.4 s from one of 0.5 s, nor draws
   from the upper half of their range from draws over all of it. Forty
   acquisitions can: 1,800 of their sleeps are drawn below the cap.
   [refused_acquisition] makes one refused acquisition and returns the delays
   it asked for, newest first. *)
let check_sleeps_reach_both_ends_of_their_range refused_acquisition =
  let first_capped_sleep = 4 in
  let nearest_the_cap = ref 0.0 in
  let nearest_zero = ref 1.0 in
  for _ = 1 to 40 do
    List.iteri
      (fun index delay ->
         let share = delay /. delay_bound index in
         nearest_zero := Float.min !nearest_zero share;
         if index >= first_capped_sleep then nearest_the_cap := Float.max !nearest_the_cap share)
      (List.rev (refused_acquisition ()))
  done;
  check (float 1e-9) "the cap is reached at the fifth sleep" 0.5 (delay_bound first_capped_sleep);
  if !nearest_the_cap < 0.95
  then failf "no capped sleep came near 0.5 s: the longest was %.3f s" (!nearest_the_cap *. 0.5);
  if !nearest_zero > 0.05
  then failf "no sleep came near 0 s: the shortest was %.0f%% of its bound" (!nearest_zero *. 100.0)
;;

let test_sleeps_reach_both_ends_of_their_range =
  run_case
  @@ fun () ->
  let shared = { owner = Some "elsewhere" } in
  check_sleeps_reach_both_ends_of_their_range (fun () ->
    let asked = ref [] in
    match Acquisition.poll ~sleep:(instant asked) (lease_of shared ~owner:"caller").attempt with
    | Acquisition.Contended -> !asked
    | Acquisition.Acquired -> fail "a held lease was acquired")
;;

(* Eight fibers wait for a held lease. Time does not pass, so each gets the
   lease only because a release woke it, and they get it in the order they
   came, each with the one attempt that took it. *)
let test_release_wakes_the_waiters_in_order =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let sleeping = ref 0 in
  let ids = List.init 8 (fun index -> index + 1) in
  let leases = List.map (fun id -> id, lease_of shared ~owner:(string_of_int id)) ids in
  let entered = ref [] in
  let refused = ref 0 in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    List.iter
      (fun (id, lease) ->
         Eio.Fiber.fork ~sw (fun () ->
           let got =
             with_lease ~sleep:(frozen sleeping) mutex lease (fun () ->
               entered := id :: !entered;
               Eio.Fiber.yield ())
           in
           if not got then incr refused))
      leases;
    check int "every waiter sleeps on its first retry" (List.length ids) !sleeping;
    List.iter
      (fun (_, lease) -> check int "a waiting fiber made no attempt" 0 !(lease.attempted))
      leases;
    let_go holder);
  check int "no waiter was refused" 0 !refused;
  check (list int) "the waiters entered in the order they came" ids (List.rev !entered);
  List.iter
    (fun (_, lease) -> check int "one attempt took the lease" 1 !(lease.attempted))
    leases;
  check int "no waiter is left in a retry sleep" 0 !sleeping;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* The waiters' sleeps keep ending while each release is under way: the lease
   is free before the release has returned. A waiter that attempted then
   would take it ahead of the fiber the release wakes. None does. *)
let test_waiters_leave_a_freed_lease_to_the_next_in_line =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let release_steps = 3 in
  let ids = List.init 4 (fun index -> index + 1) in
  let leases =
    List.map (fun id -> id, lease_of ~release_steps shared ~owner:(string_of_int id)) ids
  in
  let entered = ref [] in
  let refused = ref 0 in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of ~release_steps shared ~owner:"holder") in
    List.iter
      (fun (id, lease) ->
         Eio.Fiber.fork ~sw (fun () ->
           let got =
             with_lease ~sleep:(instant (ref [])) mutex lease (fun () ->
               entered := id :: !entered)
           in
           if not got then incr refused))
      leases;
    let_go holder);
  check int "no waiter was refused" 0 !refused;
  check (list int) "the waiters entered in the order they came" ids (List.rev !entered);
  List.iter
    (fun (_, lease) -> check int "one attempt took the lease" 1 !(lease.attempted))
    leases;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* A holder that does not leave. The waiter behind it sleeps the sleeps a
   polling fiber sleeps, makes no attempt, and is refused. *)
let test_waiter_is_refused_after_its_sleeps =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let asked = ref [] in
  let lease = lease_of shared ~owner:"waiter" in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    let got = with_lease ~sleep:(instant asked) mutex lease ignore in
    check bool "the waiter was refused" false got;
    check (option string) "the lease is still the holder's" (Some "holder") shared.owner;
    let_go holder);
  check int "a waiting fiber made no attempt" 0 !(lease.attempted);
  check_follows_the_schedule !asked
;;

(* The sleeps of a waiting fiber are drawn from the same ranges. *)
let test_sleeps_of_a_waiter_reach_both_ends_of_their_range =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    check_sleeps_reach_both_ends_of_their_range (fun () ->
      let asked = ref [] in
      if with_lease ~sleep:(instant asked) mutex (lease_of shared ~owner:"waiter") ignore
      then fail "a waiter got a lease its holder never left";
      !asked);
    let_go holder)
;;

(* The holder leaves after the waiter has slept some of its sleeps, and by
   then the lease belongs to another process. Given the mutex, the waiter
   polls with what it has left: its sleeps and attempts are those of one
   acquisition, not of two. *)
let test_sleeps_slept_while_waiting_are_not_slept_again =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let asked = ref [] in
  let lease = lease_of shared ~owner:"waiter" in
  let slept_before_the_first_attempt = ref None in
  let attempt () =
    if Option.is_none !slept_before_the_first_attempt
    then slept_before_the_first_attempt := Some (List.length !asked);
    lease.attempt ()
  in
  let sleeps_before_the_holder_leaves = 10 in
  let inside, notify_inside = Eio.Promise.create () in
  let got = ref true in
  Eio.Fiber.both
    (fun () ->
       let entered =
         with_lease ~sleep:(frozen (ref 0)) mutex (lease_of shared ~owner:"holder") (fun () ->
           Eio.Promise.resolve notify_inside ();
           while List.length !asked < sleeps_before_the_holder_leaves do
             Eio.Fiber.yield ()
           done;
           shared.owner <- Some "elsewhere")
       in
       if not entered then fail "the holder was refused a free lease")
    (fun () ->
       Eio.Promise.await inside;
       got := with_lease ~sleep:(instant asked) mutex { lease with attempt } ignore);
  check bool "the waiter was refused" false !got;
  let waited =
    match !slept_before_the_first_attempt with
    | Some slept -> slept
    | None -> fail "the waiter made no attempt after it was given the mutex"
  in
  check bool "the waiter slept before it was given the mutex" true
    (waited >= sleeps_before_the_holder_leaves);
  check int "attempts are what the sleeps left" (attempts_of_one_acquisition - waited)
    !(lease.attempted);
  check_follows_the_schedule !asked;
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
  let lease = lease_of shared ~owner:"waiter" in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw mutex (lease_of shared ~owner:"holder") in
    let wait = acquire_cancellably ~sw ~sleep:(frozen sleeping) mutex lease in
    check int "the waiter sleeps on its first retry" 1 !sleeping;
    Eio.Cancel.cancel wait.context Requested_cancel;
    check bool "the waiter was cancelled" true (Eio.Promise.await wait.was_cancelled);
    check bool "its body did not run" false !(wait.body_ran);
    check int "it made no attempt" 0 !(lease.attempted);
    check int "it left its retry sleep" 0 !sleeping;
    check (option string) "the lease is still the holder's" (Some "holder") shared.owner;
    let_go holder);
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* The holder is still at work when its lease runs out. It gives the mutex
   back, and the fiber behind it takes the lease over. What the holder does
   when it ends at last touches neither the lease nor the mutex, which by
   then are another fiber's. *)
let test_mutex_is_given_back_when_the_lease_has_run_out =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let sleeping = ref 0 in
  let lifetime_passed, end_lifetime = Eio.Promise.create () in
  let beside_the_holder = ref false in
  let late_entered = ref false in
  Eio.Switch.run (fun sw ->
    let overrunning =
      hold
        ~lease_ended:(fun () -> Eio.Promise.await lifetime_passed)
        ~sw
        mutex
        (lease_of shared ~owner:"overrunning")
    in
    let waiter =
      Eio.Fiber.fork_promise ~sw (fun () ->
        with_lease ~sleep:(frozen sleeping) mutex (lease_of shared ~owner:"waiter") (fun () ->
          beside_the_holder := true))
    in
    check int "the waiter sleeps behind the holder" 1 !sleeping;
    (* The lease runs out: its store no longer counts it, and the lifetime
       the holder acquired it with has passed. *)
    shared.owner <- None;
    Eio.Promise.resolve end_lifetime ();
    check bool "the waiter got the lease" true (Eio.Promise.await_exn waiter);
    check bool "it ran while the holder was still inside" true !beside_the_holder;
    let next = hold ~sw mutex (lease_of shared ~owner:"next") in
    let_go overrunning;
    check (option string) "the lease is still the next holder's" (Some "next") shared.owner;
    check bool "the mutex is still the next holder's" false (mutex_is_free mutex);
    let late =
      Eio.Fiber.fork_promise ~sw (fun () ->
        with_lease ~sleep:(frozen sleeping) mutex (lease_of shared ~owner:"late") (fun () ->
          late_entered := true))
    in
    check int "a late fiber waits behind the next holder" 1 !sleeping;
    check bool "it has not entered" false !late_entered;
    let_go next;
    check bool "the late fiber got the lease" true (Eio.Promise.await_exn late));
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* The attempt that takes the lease cannot be cancelled once it has taken
   it, so a cancellation that arrives meanwhile is still pending when the
   attempt returns. The work runs all the same, since it is what releases
   the lease, and meets the cancellation itself. *)
let test_cancelled_during_the_winning_attempt_still_releases =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_ran = ref false in
  let was_cancelled =
    try
      Eio.Cancel.sub (fun context ->
        let attempt () =
          let taken = lease.attempt () in
          Eio.Cancel.cancel context Requested_cancel;
          taken
        in
        ignore
          (with_lease ~sleep:(frozen (ref 0)) mutex { lease with attempt } (fun () ->
             work_ran := true;
             Eio.Fiber.check ())
           : bool));
      false
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  check bool "the work ran" true !work_ran;
  check bool "the call ended in the cancellation" true was_cancelled;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* As above, with work that never looks at the cancellation: it runs once,
   and the call returns as it would have without the cancellation. *)
let test_cancelled_during_the_winning_attempt_runs_the_work_once =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_runs = ref 0 in
  let returned = ref None in
  (try
     Eio.Cancel.sub (fun context ->
       let attempt () =
         let taken = lease.attempt () in
         Eio.Cancel.cancel context Requested_cancel;
         taken
       in
       returned
       := Some
            (with_lease ~sleep:(frozen (ref 0)) mutex { lease with attempt } (fun () ->
               incr work_runs)))
   with
   | Eio.Cancel.Cancelled _ -> ());
  check int "the work ran once" 1 !work_runs;
  check (option bool) "the call returned that it held the lease" (Some true) !returned;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* The work returns after its caller was cancelled, as a commit that cannot
   be cancelled does. Its value is returned: the cancellation is the caller's
   to meet afterwards. *)
let test_value_returned_under_a_cancelled_caller_is_kept =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_runs = ref 0 in
  let returned = ref None in
  (try
     Eio.Cancel.sub (fun context ->
       returned
       := Some
            (with_lease ~sleep:(frozen (ref 0)) mutex lease (fun () ->
               incr work_runs;
               Eio.Cancel.cancel context Requested_cancel)))
   with
   | Eio.Cancel.Cancelled _ -> ());
  check int "the work ran once" 1 !work_runs;
  check (option bool) "the call returned that it held the lease" (Some true) !returned;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

exception Work_failed

let test_work_that_raises_frees_the_mutex =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_runs = ref 0 in
  (match
     with_lease ~sleep:(frozen (ref 0)) mutex lease (fun () ->
       incr work_runs;
       raise Work_failed)
   with
   | exception Work_failed -> ()
   | true | false -> fail "the work that raised returned");
  check int "the work ran once" 1 !work_runs;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* Work cancelled where it waits ends there: it is not run again. *)
let test_work_cancelled_where_it_waits_is_not_run_again =
  run_case
  @@ fun () ->
  let mutex = Mutex.create () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_runs = ref 0 in
  let was_cancelled =
    try
      Eio.Cancel.sub (fun context ->
        ignore
          (with_lease ~sleep:(frozen (ref 0)) mutex lease (fun () ->
             incr work_runs;
             Eio.Cancel.cancel context Requested_cancel;
             Eio.Fiber.await_cancel ())
           : bool));
      false
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  check bool "the call ended in the cancellation" true was_cancelled;
  check int "the work ran once" 1 !work_runs;
  check (option string) "the lease is free" None shared.owner;
  check bool "the mutex is free" true (mutex_is_free mutex)
;;

(* Two fibers take two leases in opposite orders. Neither second acquisition
   can be given its lease while the other waits, so each spends its sleeps:
   the pair ends, and a fiber that could not get its second lease is told
   so. *)
let test_opposite_orders_end =
  run_case
  @@ fun () ->
  let first = Mutex.create (), { owner = None } in
  let second = Mutex.create (), { owner = None } in
  let sleep = instant (ref []) in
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
        ; test_case "sleeps reach both ends of their range" `Quick
            test_sleeps_reach_both_ends_of_their_range
        ] )
    ; ( "in turn"
      , [ test_case "a release wakes the waiters in order" `Quick
            test_release_wakes_the_waiters_in_order
        ; test_case "waiters leave a freed lease to the next in line" `Quick
            test_waiters_leave_a_freed_lease_to_the_next_in_line
        ; test_case "a waiter is refused after its sleeps" `Quick
            test_waiter_is_refused_after_its_sleeps
        ; test_case "the sleeps of a waiter reach both ends of their range" `Quick
            test_sleeps_of_a_waiter_reach_both_ends_of_their_range
        ; test_case "sleeps slept while waiting are not slept again" `Quick
            test_sleeps_slept_while_waiting_are_not_slept_again
        ; test_case "a cancelled waiter takes nothing" `Quick
            test_cancelled_waiter_takes_nothing
        ; test_case "the mutex is given back when the lease has run out" `Quick
            test_mutex_is_given_back_when_the_lease_has_run_out
        ; test_case "cancelled during the winning attempt still releases" `Quick
            test_cancelled_during_the_winning_attempt_still_releases
        ; test_case "cancelled during the winning attempt runs the work once" `Quick
            test_cancelled_during_the_winning_attempt_runs_the_work_once
        ; test_case "a value returned under a cancelled caller is kept" `Quick
            test_value_returned_under_a_cancelled_caller_is_kept
        ; test_case "work that raises frees the mutex" `Quick
            test_work_that_raises_frees_the_mutex
        ; test_case "work cancelled where it waits is not run again" `Quick
            test_work_cancelled_where_it_waits_is_not_run_again
        ; test_case "opposite orders end" `Quick test_opposite_orders_end
        ] )
    ]
;;
