(** The retry schedule of a polled lease, and how fibers of one process take
    their turns at it.

    The lease here is a variable and a sleep is a function of the test, so
    each case fixes its own interleaving and none waits for real time. *)

open Alcotest
module Acquisition = Workspace_lease_acquisition
module Line = Workspace_lease_line
module Refusal = Masc_domain.System_error

(* Real seconds a case may take. A fiber left waiting for a wake that never
   comes fails its case here and does not hang the suite. *)
let hang_guard_s = 30.0

let run_case f () =
  Eio_main.run @@ fun env -> Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) hang_guard_s f
;;

let refusal =
  testable
    (fun ppf refusal -> Format.pp_print_string ppf (Refusal.lock_refusal_to_string refusal))
    ( = )
;;

let outcome = result unit refusal

(* The schedule this suite holds the module to, written out: a change to the
   module's constants fails here. *)
let attempts_of_one_acquisition = 50
let sleeps_of_one_acquisition = 49
let attempts_spent = Refusal.Attempts_spent { attempts = attempts_of_one_acquisition }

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
   gets its lease with this sleep did not get it by a retry. *)
let frozen (_ : float) = Eio.Fiber.await_cancel ()

(* Every sleep is over after one yield, so a fiber spends its retry schedule
   in as many scheduler turns. The delays asked for are kept, newest first. *)
let instant asked delay =
  asked := delay :: !asked;
  Eio.Fiber.yield ()
;;

(* A lease that outlives its case. *)
let never_ends () = Eio.Fiber.await_cancel ()

(* The lines of all leases are one state of the process, so a case names its
   own. *)
let new_line =
  let made = ref 0 in
  fun () ->
    incr made;
    Printf.sprintf "lease %d of the suite" !made
;;

let standing line = Line.For_testing.standing ~name:line

let line_is_free line =
  Option.is_some (Line.try_with_turn ~name:line (Line.new_turn ()) (fun ~give_back:_ -> ()))
;;

(* What a caller does with an acquisition: [body] under the lease, then the
   release. [holding] are the turns of the leases that the caller has. *)
let with_lease ?(lease_ended = never_ends) ?(holding = []) ?(turn = Line.new_turn ()) ~sleep
    line lease body =
  Acquisition.in_turn ~sleep ~lease_ended ~name:line ~holding turn lease.attempt (fun () ->
    Fun.protect ~finally:lease.release body)
;;

type holder =
  { leave : unit Eio.Promise.u
  ; left : unit Eio.Promise.t
  }

(* Forks a fiber that has the lease until it is told to leave, and returns
   once it is inside. *)
let hold ?lease_ended ~sw line lease =
  let inside, notify_inside = Eio.Promise.create () in
  let told_to_leave, leave = Eio.Promise.create () in
  let left, notify_left = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let answer =
      with_lease ?lease_ended ~sleep:frozen line lease (fun () ->
        Eio.Promise.resolve notify_inside ();
        Eio.Promise.await told_to_leave)
    in
    check outcome "the holder got the free lease" (Ok ()) answer;
    Eio.Promise.resolve notify_left ());
  Eio.Promise.await inside;
  { leave; left }
;;

let let_go holder =
  Eio.Promise.resolve holder.leave ();
  Eio.Promise.await holder.left
;;

let check_left_free line shared =
  check (option string) "the lease is free" None shared.owner;
  check bool "the line is free" true (line_is_free line)
;;

let test_poll_takes_a_free_lease =
  run_case
  @@ fun () ->
  let shared = { owner = None } in
  let asked = ref [] in
  let lease = lease_of shared ~owner:"caller" in
  check outcome "the free lease was taken" (Ok ())
    (Acquisition.poll ~sleep:(instant asked) lease.attempt);
  check int "one attempt" 1 !(lease.attempted);
  check int "no sleep" 0 (List.length !asked);
  check (option string) "the lease is the caller's" (Some "caller") shared.owner
;;

(* The delays one acquisition asked for, against the schedule: each below its
   bound, and together neither the bounds themselves nor a small fraction of
   them. *)
let test_poll_gives_up_after_its_attempts =
  run_case
  @@ fun () ->
  let shared = { owner = Some "elsewhere" } in
  let asked = ref [] in
  let lease = lease_of shared ~owner:"caller" in
  check outcome "the held lease was refused" (Error attempts_spent)
    (Acquisition.poll ~sleep:(instant asked) lease.attempt);
  check int "every attempt was made" attempts_of_one_acquisition !(lease.attempted);
  let delays = List.rev !asked in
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

(* One acquisition cannot tell a cap of 0.4 s from one of 0.5 s, nor draws
   from the upper half of their range from draws over all of it. Forty
   acquisitions can: 1,800 of their sleeps are drawn below the cap. *)
let test_sleeps_reach_both_ends_of_their_range =
  run_case
  @@ fun () ->
  let shared = { owner = Some "elsewhere" } in
  let first_capped_sleep = 4 in
  let nearest_the_cap = ref 0.0 in
  let nearest_zero = ref 1.0 in
  for _ = 1 to 40 do
    let asked = ref [] in
    check outcome "the held lease was refused" (Error attempts_spent)
      (Acquisition.poll ~sleep:(instant asked) (lease_of shared ~owner:"caller").attempt);
    List.iteri
      (fun index delay ->
         let share = delay /. delay_bound index in
         nearest_zero := Float.min !nearest_zero share;
         if index >= first_capped_sleep then nearest_the_cap := Float.max !nearest_the_cap share)
      (List.rev !asked)
  done;
  check (float 1e-9) "the cap is reached at the fifth sleep" 0.5 (delay_bound first_capped_sleep);
  if !nearest_the_cap < 0.95
  then failf "no capped sleep came near 0.5 s: the longest was %.3f s" (!nearest_the_cap *. 0.5);
  if !nearest_zero > 0.05
  then failf "no sleep came near 0 s: the shortest was %.0f%% of its bound" (!nearest_zero *. 100.0)
;;

(* Eight fibers wait for a held lease. Time does not pass, so each gets the
   lease only because the end of a turn woke it, and they get it in the order
   they came, each with the one attempt that took it. *)
let test_the_end_of_a_turn_wakes_the_waiters_in_order =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  let ids = List.init 8 (fun index -> index + 1) in
  let leases = List.map (fun id -> id, lease_of shared ~owner:(string_of_int id)) ids in
  let entered = ref [] in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw line (lease_of shared ~owner:"holder") in
    List.iter
      (fun (id, lease) ->
         Eio.Fiber.fork ~sw (fun () ->
           check outcome "no waiter was refused" (Ok ())
             (with_lease ~sleep:frozen line lease (fun () ->
                entered := id :: !entered;
                Eio.Fiber.yield ()))))
      leases;
    check int "every fiber stands in the line" (List.length ids) (standing line);
    List.iter
      (fun (_, lease) -> check int "a waiting fiber made no attempt" 0 !(lease.attempted))
      leases;
    let_go holder);
  check (list int) "the waiters entered in the order they came" ids (List.rev !entered);
  List.iter
    (fun (_, lease) -> check int "one attempt took the lease" 1 !(lease.attempted))
    leases;
  check_left_free line shared
;;

(* The lease is free before its release has returned. A waiter that attempted
   then would take it ahead of the fiber that is next. None does. *)
let test_waiters_leave_a_freed_lease_to_the_next_in_line =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  let release_steps = 3 in
  let ids = List.init 4 (fun index -> index + 1) in
  let leases =
    List.map (fun id -> id, lease_of ~release_steps shared ~owner:(string_of_int id)) ids
  in
  let entered = ref [] in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw line (lease_of ~release_steps shared ~owner:"holder") in
    List.iter
      (fun (id, lease) ->
         Eio.Fiber.fork ~sw (fun () ->
           check outcome "no waiter was refused" (Ok ())
             (with_lease ~sleep:(instant (ref [])) line lease (fun () ->
                entered := id :: !entered))))
      leases;
    let_go holder);
  check (list int) "the waiters entered in the order they came" ids (List.rev !entered);
  List.iter
    (fun (_, lease) -> check int "one attempt took the lease" 1 !(lease.attempted))
    leases;
  check_left_free line shared
;;

(* The turn in front lasts longer than the whole schedule of a poller whose
   sleeps end at once. The fiber behind it waits on, and gets the lease. *)
let test_a_waiter_outlasts_the_retry_schedule =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  let asked = ref [] in
  let lease = lease_of shared ~owner:"waiter" in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw line (lease_of shared ~owner:"holder") in
    let waiter =
      Eio.Fiber.fork_promise ~sw (fun () ->
        with_lease ~sleep:(instant asked) line lease ignore)
    in
    for _ = 1 to 10 * attempts_of_one_acquisition do
      Eio.Fiber.yield ()
    done;
    check int "the waiter still stands in the line" 1 (standing line);
    let_go holder;
    check outcome "the waiter got the lease" (Ok ()) (Eio.Promise.await_exn waiter));
  check int "one attempt took the lease" 1 !(lease.attempted);
  check int "the waiter never slept" 0 (List.length !asked);
  check_left_free line shared
;;

(* The lease of the fiber whose turn it is belongs to another process, which
   wakes nobody here: that fiber polls and is refused, and the next one gets
   its own attempts. *)
let test_a_refused_turn_passes_to_the_next =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = Some "elsewhere" } in
  let first = lease_of shared ~owner:"first" in
  let second = lease_of shared ~owner:"second" in
  Eio.Fiber.both
    (fun () ->
       check outcome "the first fiber was refused" (Error attempts_spent)
         (with_lease ~sleep:(instant (ref [])) line first ignore);
       shared.owner <- None)
    (fun () ->
       check outcome "the second fiber got the lease" (Ok ())
         (with_lease ~sleep:(instant (ref [])) line second ignore));
  check int "the first fiber made its attempts" attempts_of_one_acquisition !(first.attempted);
  check_left_free line shared
;;

exception Requested_cancel

type cancellable_wait =
  { context : Eio.Cancel.t
  ; was_cancelled : bool Eio.Promise.t
  ; body_ran : bool ref
  }

(* Forks a fiber that acquires inside a cancellation context of its own, and
   returns when that fiber first waits. *)
let acquire_cancellably ~sw line lease =
  let body_ran = ref false in
  let context, notify_context = Eio.Promise.create () in
  let was_cancelled, notify = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let cancelled =
      try
        Eio.Cancel.sub (fun context ->
          Eio.Promise.resolve notify_context context;
          check outcome "the fiber was not refused" (Ok ())
            (with_lease ~sleep:frozen line lease (fun () -> body_ran := true)));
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
  let line = new_line () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"waiter" in
  Eio.Switch.run (fun sw ->
    let holder = hold ~sw line (lease_of shared ~owner:"holder") in
    let wait = acquire_cancellably ~sw line lease in
    check int "the fiber stands in the line" 1 (standing line);
    Eio.Cancel.cancel wait.context Requested_cancel;
    check bool "the waiter was cancelled" true (Eio.Promise.await wait.was_cancelled);
    check bool "its body did not run" false !(wait.body_ran);
    check int "it made no attempt" 0 !(lease.attempted);
    check int "it left the line" 0 (standing line);
    check (option string) "the lease is still the holder's" (Some "holder") shared.owner;
    let_go holder);
  check_left_free line shared
;;

(* The turn of the first waiter comes, and it is cancelled before it runs.
   Whatever it does with its turn, the second waiter gets the next one. *)
let test_a_waiter_cancelled_after_its_turn_came_keeps_nobody_waiting =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  Eio.Switch.run (fun sw ->
    let waiters = ref None in
    check outcome "the holder got the free lease" (Ok ())
      (with_lease ~sleep:frozen line (lease_of shared ~owner:"holder") (fun () ->
         let first = acquire_cancellably ~sw line (lease_of shared ~owner:"first") in
         let second =
           Eio.Fiber.fork_promise ~sw (fun () ->
             with_lease ~sleep:frozen line (lease_of shared ~owner:"second") ignore)
         in
         check int "both fibers stand in the line" 2 (standing line);
         waiters := Some (first, second)));
    match !waiters with
    | None -> fail "the holder did not run"
    | Some (first, second) ->
      check int "the turn of the first waiter has come" 1 (standing line);
      Eio.Cancel.cancel first.context Requested_cancel;
      check outcome "the second waiter got the lease" (Ok ()) (Eio.Promise.await_exn second);
      ignore (Eio.Promise.await first.was_cancelled : bool));
  check_left_free line shared
;;

(* The holder cancels the first waiter and ends its own turn before that
   waiter runs. The turn comes to a fiber that is about to leave, which hands
   it on to the second one. *)
let test_a_turn_given_to_a_cancelled_waiter_goes_on =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  Eio.Switch.run (fun sw ->
    let first, second =
      match
        Line.with_turn ~name:line ~holding:[] (Line.new_turn ()) (fun ~give_back ->
          let first = acquire_cancellably ~sw line (lease_of shared ~owner:"first") in
          let second =
            Eio.Fiber.fork_promise ~sw (fun () ->
              with_lease ~sleep:frozen line (lease_of shared ~owner:"second") ignore)
          in
          check int "both fibers stand in the line" 2 (standing line);
          Eio.Cancel.cancel first.context Requested_cancel;
          give_back ();
          first, second)
      with
      | Some waiters -> waiters
      | None -> fail "the free line was refused"
    in
    check bool "the first waiter was cancelled" true (Eio.Promise.await first.was_cancelled);
    check bool "its body did not run" false !(first.body_ran);
    check outcome "the second waiter got the lease" (Ok ()) (Eio.Promise.await_exn second));
  check_left_free line shared
;;

(* The holder is still at work when its lease runs out. Its turn ends, and
   the fiber behind it takes the lease over. What the holder does when it ends
   at last touches neither the lease nor the turn, which by then are another
   fiber's. *)
let test_a_turn_ends_when_the_lease_has_run_out =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  let lifetime_passed, end_lifetime = Eio.Promise.create () in
  let beside_the_holder = ref false in
  let late_entered = ref false in
  Eio.Switch.run (fun sw ->
    let overrunning =
      hold
        ~lease_ended:(fun () -> Eio.Promise.await lifetime_passed)
        ~sw
        line
        (lease_of shared ~owner:"overrunning")
    in
    let waiter =
      Eio.Fiber.fork_promise ~sw (fun () ->
        with_lease ~sleep:frozen line (lease_of shared ~owner:"waiter") (fun () ->
          beside_the_holder := true))
    in
    check int "a fiber waits behind the holder" 1 (standing line);
    (* The lease runs out: its store no longer counts it, and the lifetime
       the holder acquired it with has passed. *)
    shared.owner <- None;
    Eio.Promise.resolve end_lifetime ();
    check outcome "the waiter got the lease" (Ok ()) (Eio.Promise.await_exn waiter);
    check bool "it ran while the holder was still inside" true !beside_the_holder;
    let next = hold ~sw line (lease_of shared ~owner:"next") in
    let_go overrunning;
    check (option string) "the lease is still the next holder's" (Some "next") shared.owner;
    check bool "the turn is still the next holder's" false (line_is_free line);
    let late =
      Eio.Fiber.fork_promise ~sw (fun () ->
        with_lease ~sleep:frozen line (lease_of shared ~owner:"late") (fun () ->
          late_entered := true))
    in
    check int "a late fiber waits behind the next holder" 1 (standing line);
    check bool "it has not entered" false !late_entered;
    let_go next;
    check outcome "the late fiber got the lease" (Ok ()) (Eio.Promise.await_exn late));
  check_left_free line shared
;;

(* The attempt that takes the lease cannot be cancelled once it has taken
   it, so a cancellation that arrives meanwhile is still pending when the
   attempt returns. The work runs all the same, since it is what releases
   the lease, and meets the cancellation itself. *)
let test_cancelled_during_the_winning_attempt_still_releases =
  run_case
  @@ fun () ->
  let line = new_line () in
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
        check outcome "the call was not refused" (Ok ())
          (with_lease ~sleep:frozen line { lease with attempt } (fun () ->
             work_ran := true;
             Eio.Fiber.check ())));
      false
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  check bool "the work ran" true !work_ran;
  check bool "the call ended in the cancellation" true was_cancelled;
  check_left_free line shared
;;

(* As above, with work that never looks at the cancellation: it runs once,
   and the call returns as it would have without the cancellation. *)
let test_cancelled_during_the_winning_attempt_runs_the_work_once =
  run_case
  @@ fun () ->
  let line = new_line () in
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
            (with_lease ~sleep:frozen line { lease with attempt } (fun () -> incr work_runs)))
   with
   | Eio.Cancel.Cancelled _ -> ());
  check int "the work ran once" 1 !work_runs;
  check (option outcome) "the call returned that it held the lease" (Some (Ok ())) !returned;
  check_left_free line shared
;;

(* The work returns after its caller was cancelled, as a commit that cannot
   be cancelled does. Its value is returned: the cancellation is the caller's
   to meet afterwards. *)
let test_value_returned_under_a_cancelled_caller_is_kept =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_runs = ref 0 in
  let returned = ref None in
  (try
     Eio.Cancel.sub (fun context ->
       returned
       := Some
            (with_lease ~sleep:frozen line lease (fun () ->
               incr work_runs;
               Eio.Cancel.cancel context Requested_cancel)))
   with
   | Eio.Cancel.Cancelled _ -> ());
  check int "the work ran once" 1 !work_runs;
  check (option outcome) "the call returned that it held the lease" (Some (Ok ())) !returned;
  check_left_free line shared
;;

exception Work_failed

let test_work_that_raises_ends_its_turn =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_runs = ref 0 in
  (match
     with_lease ~sleep:frozen line lease (fun () ->
       incr work_runs;
       raise Work_failed)
   with
   | exception Work_failed -> ()
   | Ok () | Error _ -> fail "the work that raised returned");
  check int "the work ran once" 1 !work_runs;
  check_left_free line shared
;;

(* Work cancelled where it waits ends there: it is not run again. *)
let test_work_cancelled_where_it_waits_is_not_run_again =
  run_case
  @@ fun () ->
  let line = new_line () in
  let shared = { owner = None } in
  let lease = lease_of shared ~owner:"caller" in
  let work_runs = ref 0 in
  let was_cancelled =
    try
      Eio.Cancel.sub (fun context ->
        check outcome "the call was not refused" (Ok ())
          (with_lease ~sleep:frozen line lease (fun () ->
             incr work_runs;
             Eio.Cancel.cancel context Requested_cancel;
             Eio.Fiber.await_cancel ())));
      false
    with
    | Eio.Cancel.Cancelled _ -> true
  in
  check bool "the call ended in the cancellation" true was_cancelled;
  check int "the work ran once" 1 !work_runs;
  check_left_free line shared
;;

(* Two fibers take two leases in opposite orders. The one that asks second is
   told at once that they would wait for each other; it gives up what it has,
   and the other gets its second lease. Time does not pass. *)
let test_one_of_two_opposite_orders_is_refused =
  run_case
  @@ fun () ->
  let first = new_line (), { owner = None } in
  let second = new_line (), { owner = None } in
  let both_hold, notify_both_hold = Eio.Promise.create () in
  let holding = ref 0 in
  let nested = ref [] in
  let take ~owner ~outer:(outer_line, outer_lease) ~inner:(inner_line, inner_lease) =
    let turn = Line.new_turn () in
    check outcome "an outer lease was given" (Ok ())
      (with_lease ~turn ~sleep:frozen outer_line (lease_of outer_lease ~owner) (fun () ->
         incr holding;
         if !holding = 2 then Eio.Promise.resolve notify_both_hold ();
         Eio.Promise.await both_hold;
         let answer =
           with_lease ~holding:[ turn ] ~sleep:frozen inner_line (lease_of inner_lease ~owner)
             ignore
         in
         nested := answer :: !nested))
  in
  Eio.Fiber.both
    (fun () -> take ~owner:"one" ~outer:first ~inner:second)
    (fun () -> take ~owner:"two" ~outer:second ~inner:first);
  check (list outcome) "one was refused, and then the other got its lease"
    [ Error Refusal.Circular_wait; Ok () ]
    (List.rev !nested);
  List.iter (fun (line, shared) -> check_left_free line shared) [ first; second ]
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
      , [ test_case "the end of a turn wakes the waiters in order" `Quick
            test_the_end_of_a_turn_wakes_the_waiters_in_order
        ; test_case "waiters leave a freed lease to the next in line" `Quick
            test_waiters_leave_a_freed_lease_to_the_next_in_line
        ; test_case "a waiter outlasts the retry schedule" `Quick
            test_a_waiter_outlasts_the_retry_schedule
        ; test_case "a refused turn passes to the next" `Quick
            test_a_refused_turn_passes_to_the_next
        ; test_case "a cancelled waiter takes nothing" `Quick
            test_cancelled_waiter_takes_nothing
        ; test_case "a waiter cancelled after its turn came keeps nobody waiting" `Quick
            test_a_waiter_cancelled_after_its_turn_came_keeps_nobody_waiting
        ; test_case "a turn given to a cancelled waiter goes on" `Quick
            test_a_turn_given_to_a_cancelled_waiter_goes_on
        ; test_case "a turn ends when the lease has run out" `Quick
            test_a_turn_ends_when_the_lease_has_run_out
        ; test_case "cancelled during the winning attempt still releases" `Quick
            test_cancelled_during_the_winning_attempt_still_releases
        ; test_case "cancelled during the winning attempt runs the work once" `Quick
            test_cancelled_during_the_winning_attempt_runs_the_work_once
        ; test_case "a value returned under a cancelled caller is kept" `Quick
            test_value_returned_under_a_cancelled_caller_is_kept
        ; test_case "work that raises ends its turn" `Quick
            test_work_that_raises_ends_its_turn
        ; test_case "work cancelled where it waits is not run again" `Quick
            test_work_cancelled_where_it_waits_is_not_run_again
        ; test_case "one of two opposite orders is refused" `Quick
            test_one_of_two_opposite_orders_is_refused
        ] )
    ]
;;
