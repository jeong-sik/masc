(** How fibers of one process take their turns at a keyed workspace lease.

    The workspace locks and the lease's store read one clock of the test, so
    no case waits for real time or depends on it. *)

open Alcotest
open Masc

module Refusal = Masc_domain.System_error

(* The retry schedule this suite holds the locks to. *)
let attempts_of_one_acquisition = 50
let longest_retry_delay_s = 0.5

type retry_sleep =
  | Frozen (** A retry sleep ends only by being cancelled. *)
  | Instant (** A retry sleep is over after one yield. *)

(* Time passes only when a case moves it. A sleep longer than any retry delay
   is the lifetime of a lease, and ends when the case has moved time past it.
   A retry sleep is [Frozen] or [Instant]: on a frozen clock a fiber that gets
   its lease was woken by something other than a retry, and on an instant one
   a polling fiber spends its whole retry schedule at once. [retry_sleeps]
   counts the retry sleeps made. *)
module Test_clock = struct
  type t =
    { retry_sleep : retry_sleep
    ; mutable time : float
    ; moved : Eio.Condition.t
    ; retry_sleeps : int Atomic.t
    }

  type time = float

  let now t = t.time

  let sleep_until t wake =
    if wake -. t.time > longest_retry_delay_s
    then
      while t.time < wake do
        Eio.Condition.await_no_mutex t.moved
      done
    else (
      Atomic.incr t.retry_sleeps;
      match t.retry_sleep with
      | Instant -> Eio.Fiber.yield ()
      | Frozen -> Eio.Fiber.await_cancel ())
  ;;

  let move_to t time =
    t.time <- time;
    Eio.Condition.broadcast t.moved
  ;;
end

let temp_dir () =
  let path = Filename.temp_file "workspace_keyed_lock_wait_" "" in
  Sys.remove path;
  Unix.mkdir path 0o755;
  path
;;

let rec rm_rf path =
  if Sys.file_exists path
  then
    if Sys.is_directory path
    then (
      Array.iter (fun entry -> rm_rf (Filename.concat path entry)) (Sys.readdir path);
      Unix.rmdir path)
    else Sys.remove path
;;

(* Real seconds a case may take. No case waits for real time when the code
   is right; a fiber left waiting for a wake that never comes would
   otherwise hang the suite. *)
let hang_guard_s = 60.0

(* Runs [f] in a filesystem workspace whose locks and leases read a clock of
   the case. *)
let with_workspace retry_sleep f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> rm_rf dir)
  @@ fun () ->
  let config = Workspace.default_config dir in
  ignore (Workspace.init config ~agent_name:(Some "planner"));
  let test_clock =
    { Test_clock.retry_sleep
    ; time = 0.0
    ; moved = Eio.Condition.create ()
    ; retry_sleeps = Atomic.make 0
    }
  in
  let clock : float Eio.Time.clock_ty Eio.Resource.t =
    Eio.Resource.T (test_clock, Eio.Time.Pi.clock (module Test_clock))
  in
  Time_compat.set_clock clock;
  Fun.protect ~finally:Time_compat.clear_clock
  @@ fun () ->
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
       Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) hang_guard_s (fun () ->
         f test_clock config))
;;

let retry_sleeps (clock : Test_clock.t) = Atomic.get clock.retry_sleeps

let rec wait_until condition =
  if not (condition ())
  then (
    Eio.Fiber.yield ();
    wait_until condition)
;;

let masc_path config name = Filename.concat (Workspace_utils.masc_dir config) name
let error_text = Masc_domain.masc_error_to_string
let lock config path body = Workspace_utils_ops.with_file_lock_r config path body

let locked config path body =
  match lock config path body with
  | Ok () -> ()
  | Error error -> failf "lock %s: %s" (Filename.basename path) (error_text error)
;;

(* How many fibers wait for the lock of [path]. The lock tells its name to
   whoever holds it, so the name is asked for while the lock is free. *)
let line_of config path =
  match Workspace_utils_ops.with_named_file_lock_r config path (fun ~lock_name -> lock_name) with
  | Ok name -> fun () -> Workspace_lease_line.For_testing.standing ~name
  | Error error -> failf "lock %s: %s" (Filename.basename path) (error_text error)
;;

(* One attempt at a key the case expects to be free. *)
let locked_once config path body =
  match Workspace_utils_ops.try_with_file_lock config path body with
  | Workspace_utils_ops.Lock_acquired () -> ()
  | Lock_contended -> fail "one attempt at a free key was refused"
  | Lock_unavailable detail -> fail detail
;;

let refusal =
  testable
    (fun ppf refusal -> Format.pp_print_string ppf (Refusal.lock_refusal_to_string refusal))
    ( = )
;;

let attempts_spent = Refusal.Attempts_spent { attempts = attempts_of_one_acquisition }

let refusal_of = function
  | Error (Masc_domain.System (Refusal.LockContention { refusal; _ })) -> Some refusal
  | Ok () -> None
  | Error error -> failf "lock: %s" (error_text error)
;;

(* Eight fibers ask for a key while a ninth holds it, and the holder leaves
   once all eight wait. Time does not pass, so each gets the lease only
   because a release woke it, and they get it in the order they asked. *)
let test_release_wakes_the_waiters_in_order () =
  with_workspace Frozen
  @@ fun clock config ->
  let path = masc_path config "contended.json" in
  let waiting = line_of config path in
  let waiters = List.init 8 (fun index -> index + 1) in
  let inside = ref 0 in
  let overlaps = ref 0 in
  let entered = ref [] in
  let outcomes = ref [] in
  let enter ~id ~hold =
    let outcome =
      lock config path (fun () ->
        incr inside;
        if !inside > 1 then incr overlaps;
        entered := id :: !entered;
        hold ();
        decr inside)
    in
    outcomes := outcome :: !outcomes
  in
  let held, notify_held = Eio.Promise.create () in
  let leave, notify_leave = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      enter ~id:0 ~hold:(fun () ->
        Eio.Promise.resolve notify_held ();
        Eio.Promise.await leave));
    Eio.Promise.await held;
    List.iter
      (fun id ->
         Eio.Fiber.fork ~sw (fun () -> enter ~id ~hold:Eio.Fiber.yield);
         (* The next fiber asks once this one waits, so the order they asked
            in is the order of [waiters]. *)
         wait_until (fun () -> waiting () = id))
      waiters;
    Eio.Promise.resolve notify_leave ());
  check int "every fiber returned" (List.length waiters + 1) (List.length !outcomes);
  check int "no fiber was refused" (List.length waiters + 1)
    (List.length (List.filter Result.is_ok !outcomes));
  check int "bodies never overlapped" 0 !overlaps;
  check (list int) "the fibers entered in the order they asked" (0 :: waiters)
    (List.rev !entered);
  check int "no fiber slept" 0 (retry_sleeps clock);
  check int "no fiber is left waiting" 0 (waiting ())
;;

(* A fiber that already holds another key waits the same way. *)
let test_release_wakes_a_fiber_that_holds_another_key () =
  with_workspace Frozen
  @@ fun _clock config ->
  let outer = masc_path config "outer.json" in
  let inner = masc_path config "inner.json" in
  let waiting = line_of config inner in
  let inner_held, notify_inner_held = Eio.Promise.create () in
  let reached = ref false in
  Eio.Fiber.both
    (fun () ->
       locked config inner (fun () ->
         Eio.Promise.resolve notify_inner_held ();
         wait_until (fun () -> waiting () = 1)))
    (fun () ->
       Eio.Promise.await inner_held;
       locked config outer (fun () -> locked config inner (fun () -> reached := true)));
  check bool "the nested acquisition got its lease" true !reached
;;

(* A second request for a key that the caller has is refused at once. [inside]
   says which fiber asks: the one that has the key, or one that it forked and
   waits for. *)
let a_key_is_not_given_twice ~inside () =
  with_workspace Frozen
  @@ fun clock config ->
  let path = masc_path config "own.json" in
  let answers = ref [] in
  locked config path (fun () ->
    inside (fun () -> answers := refusal_of (lock config path ignore) :: !answers));
  check (list (option refusal)) "the second request was refused"
    [ Some Refusal.Circular_wait ] !answers;
  check int "no fiber slept" 0 (retry_sleeps clock)
;;

(* Two fibers take two keys in opposite orders. The one that asks second is
   told at once that they would wait for each other, and gives up the key it
   has; the other then gets its second key. Time does not pass. [inside] is
   as above. *)
let one_of_two_opposite_orders_is_refused ~inside () =
  with_workspace Frozen
  @@ fun clock config ->
  let first = masc_path config "first.json" in
  let second = masc_path config "second.json" in
  let both_hold, notify_both_hold = Eio.Promise.create () in
  let holding = ref 0 in
  let nested = ref [] in
  let take ~outer ~inner =
    locked config outer (fun () ->
      incr holding;
      if !holding = 2 then Eio.Promise.resolve notify_both_hold ();
      Eio.Promise.await both_hold;
      inside (fun () ->
        let answer = lock config inner ignore in
        nested := refusal_of answer :: !nested))
  in
  Eio.Fiber.both
    (fun () -> take ~outer:first ~inner:second)
    (fun () -> take ~outer:second ~inner:first);
  check (list (option refusal)) "one was refused, and then the other got its key"
    [ Some Refusal.Circular_wait; None ]
    (List.rev !nested);
  check int "no fiber slept" 0 (retry_sleeps clock)
;;

(* Counts the calls of the hook that reports a refused acquisition. *)
let counting_refusals f =
  let refusals = ref [] in
  let hook = Workspace_hooks.distributed_lock_acquire_failed_fn in
  let previous = Atomic.get hook in
  Atomic.set hook (fun ~key:_ refusal -> refusals := refusal :: !refusals);
  Fun.protect ~finally:(fun () -> Atomic.set hook previous) (fun () -> f refusals)
;;

(* The holder stays longer than the whole schedule of a poller whose sleeps
   end at once. The fiber behind it is not refused, and gets the key. *)
let test_a_waiter_outlasts_the_retry_schedule () =
  with_workspace Instant
  @@ fun clock config ->
  let path = masc_path config "held.json" in
  let waiting = line_of config path in
  let held, notify_held = Eio.Promise.create () in
  let entered = ref false in
  counting_refusals
  @@ fun refusals ->
  Eio.Fiber.both
    (fun () ->
       locked config path (fun () ->
         Eio.Promise.resolve notify_held ();
         wait_until (fun () -> waiting () = 1);
         for _ = 1 to 10 * attempts_of_one_acquisition do
           Eio.Fiber.yield ()
         done;
         check int "the fiber still waits" 1 (waiting ())))
    (fun () ->
       Eio.Promise.await held;
       locked config path (fun () -> entered := true));
  check bool "the waiter got the key" true !entered;
  check int "it did not sleep" 0 (retry_sleeps clock);
  check int "no refusal was reported" 0 (List.length !refusals)
;;

(* A fiber is still at work when its lease runs out. From then on it keeps
   nobody waiting: the fiber behind it is given the turn and takes the lease
   over, as any caller may. Time does not pass until the case moves it, so
   the waiter was woken by the end of the lease and not by a retry. *)
let overrunning_holder_stops_keeping_the_others_waiting ~first_enters () =
  with_workspace Frozen
  @@ fun clock config ->
  let path = masc_path config "overrun.json" in
  let waiting = line_of config path in
  let lease_lifetime_s = float_of_int (config.Workspace_utils.lock_expiry_minutes * 60) in
  let holder_inside, notify_holder_inside = Eio.Promise.create () in
  let taken_over, notify_taken_over = Eio.Promise.create () in
  let holder_was_inside = ref false in
  let inside = ref 0 in
  let enter acquire body =
    acquire config path (fun () ->
      incr inside;
      body ();
      decr inside)
  in
  check bool "a lease outlives every retry delay" true (lease_lifetime_s > longest_retry_delay_s);
  Eio.Fiber.all
    [ (fun () ->
        enter first_enters (fun () ->
          Eio.Promise.resolve notify_holder_inside ();
          Eio.Promise.await taken_over))
    ; (fun () ->
        Eio.Promise.await holder_inside;
        enter locked (fun () ->
          holder_was_inside := !inside = 2;
          Eio.Promise.resolve notify_taken_over ()))
    ; (fun () ->
        wait_until (fun () -> waiting () = 1);
        check int "the waiter has not entered" 1 !inside;
        Test_clock.move_to clock (lease_lifetime_s +. 1.0))
    ];
  check bool "the waiter ran while the first holder was still inside" true
    !holder_was_inside
;;

exception Stop_waiting

(* A waiter cancelled while it waits takes nothing with it. *)
let test_cancelled_waiter_leaves_the_key_free () =
  with_workspace Frozen
  @@ fun _clock config ->
  let path = masc_path config "cancelled.json" in
  let waiting = line_of config path in
  let held, notify_held = Eio.Promise.create () in
  let leave, notify_leave = Eio.Promise.create () in
  let waiter_context, notify_waiter_context = Eio.Promise.create () in
  let waiter_was_cancelled = ref false in
  let entered = ref false in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      locked config path (fun () ->
        Eio.Promise.resolve notify_held ();
        Eio.Promise.await leave));
    Eio.Promise.await held;
    let waiter_done =
      Eio.Fiber.fork_promise ~sw (fun () ->
        try
          Eio.Cancel.sub (fun context ->
            Eio.Promise.resolve notify_waiter_context context;
            locked config path (fun () -> entered := true))
        with
        | Eio.Cancel.Cancelled _ -> waiter_was_cancelled := true)
    in
    wait_until (fun () -> waiting () = 1);
    Eio.Cancel.cancel (Eio.Promise.await waiter_context) Stop_waiting;
    Eio.Promise.await_exn waiter_done;
    Eio.Promise.resolve notify_leave ());
  check bool "the waiter was cancelled" true !waiter_was_cancelled;
  check bool "its body did not run" false !entered;
  check int "it left the line" 0 (waiting ());
  match Workspace_utils_ops.try_with_file_lock config path ignore with
  | Workspace_utils_ops.Lock_acquired () -> ()
  | Lock_contended -> fail "the cancelled waiter left the key held"
  | Lock_unavailable detail -> fail detail
;;

(* One attempt takes its turn too. It is refused while another fiber has the
   key, and a fiber that asks while it holds the key is woken by its release:
   time does not pass, so nothing else could wake that fiber. *)
let test_one_attempt_takes_its_turn () =
  with_workspace Frozen
  @@ fun _clock config ->
  let path = masc_path config "one-attempt.json" in
  let waiting = line_of config path in
  let once body = Workspace_utils_ops.try_with_file_lock config path body in
  let held, notify_held = Eio.Promise.create () in
  let leave, notify_leave = Eio.Promise.create () in
  let waiter_entered = ref false in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      match
        once (fun () ->
          Eio.Promise.resolve notify_held ();
          Eio.Promise.await leave)
      with
      | Workspace_utils_ops.Lock_acquired () -> ()
      | Lock_contended -> fail "one attempt at a free key was refused"
      | Lock_unavailable detail -> fail detail);
    Eio.Promise.await held;
    (match once ignore with
     | Workspace_utils_ops.Lock_contended -> ()
     | Lock_acquired () -> fail "one attempt took a key another fiber holds"
     | Lock_unavailable detail -> fail detail);
    Eio.Fiber.fork ~sw (fun () -> locked config path (fun () -> waiter_entered := true));
    wait_until (fun () -> waiting () = 1);
    check bool "the waiter has not entered" false !waiter_entered;
    Eio.Promise.resolve notify_leave ());
  check bool "the release woke the waiter" true !waiter_entered;
  check int "no fiber is left waiting" 0 (waiting ())
;;

(* One attempt cancelled inside its work takes nothing with it either. *)
let test_cancelled_one_attempt_leaves_the_key_free () =
  with_workspace Frozen
  @@ fun _clock config ->
  let path = masc_path config "one-attempt-cancelled.json" in
  let inside, notify_inside = Eio.Promise.create () in
  let never, _ = Eio.Promise.create () in
  let context, notify_context = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    let holder =
      Eio.Fiber.fork_promise ~sw (fun () ->
        try
          Eio.Cancel.sub (fun cancel_context ->
            Eio.Promise.resolve notify_context cancel_context;
            locked_once config path (fun () ->
              Eio.Promise.resolve notify_inside ();
              Eio.Promise.await never));
          false
        with
        | Eio.Cancel.Cancelled _ -> true)
    in
    Eio.Promise.await inside;
    Eio.Cancel.cancel (Eio.Promise.await context) Stop_waiting;
    check bool "the holder was cancelled" true (Eio.Promise.await_exn holder));
  locked_once config path ignore
;;

(* A lease held outside this process wakes nobody here: the fiber polls it
   on the same schedule and is refused. *)
let test_lease_held_elsewhere_is_polled () =
  with_workspace Instant
  @@ fun clock config ->
  let path = masc_path config "elsewhere.json" in
  let backend =
    match config.Workspace_utils.backend with
    | Workspace_utils.FileSystem backend -> backend
    | Workspace_utils.Memory _ -> fail "expected the FileSystem backend"
  in
  let key =
    match Workspace_utils.key_of_path config path with
    | Some key -> key
    | None -> fail "the path has no backend key"
  in
  let other = "another-process" in
  (match Backend.FileSystem.acquire_lock backend ~key ~owner:other ~ttl_seconds:120 with
   | Ok true -> ()
   | Ok false | Error _ -> fail "could not place the other holder's lease");
  counting_refusals (fun refusals ->
    check (option refusal) "the fiber was refused after its attempts" (Some attempts_spent)
      (refusal_of (lock config path ignore));
    check (list refusal) "the refusal was reported once" [ attempts_spent ] !refusals);
  check int "one sleep between two attempts" (attempts_of_one_acquisition - 1)
    (retry_sleeps clock);
  (match Backend.FileSystem.release_lock backend ~key ~owner:other with
   | Ok true -> ()
   | Ok false | Error _ -> fail "could not remove the other holder's lease");
  locked config path ignore
;;

let () =
  run
    "workspace keyed lock wait"
    [ ( "in-process"
      , [ test_case "a release wakes the waiters in order" `Quick
            test_release_wakes_the_waiters_in_order
        ; test_case "a release wakes a fiber that holds another key" `Quick
            test_release_wakes_a_fiber_that_holds_another_key
        ; test_case "a key is not given twice" `Quick
            (a_key_is_not_given_twice ~inside:(fun ask -> ask ()))
        ; test_case "a key is not given to a forked fiber of its holder" `Quick
            (a_key_is_not_given_twice ~inside:(fun ask -> Eio.Fiber.both ask ignore))
        ; test_case "one of two opposite orders is refused" `Quick
            (one_of_two_opposite_orders_is_refused ~inside:(fun ask -> ask ()))
        ; test_case "one of two opposite orders in forked fibers is refused" `Quick
            (one_of_two_opposite_orders_is_refused ~inside:(fun ask ->
               Eio.Fiber.both ask ignore))
        ; test_case "a waiter outlasts the retry schedule" `Quick
            test_a_waiter_outlasts_the_retry_schedule
        ; test_case "an overrunning holder stops keeping the others waiting" `Quick
            (overrunning_holder_stops_keeping_the_others_waiting ~first_enters:locked)
        ; test_case "an overrunning single attempt stops keeping the others waiting" `Quick
            (overrunning_holder_stops_keeping_the_others_waiting ~first_enters:locked_once)
        ; test_case "a cancelled waiter leaves the key free" `Quick
            test_cancelled_waiter_leaves_the_key_free
        ; test_case "one attempt takes its turn" `Quick test_one_attempt_takes_its_turn
        ; test_case "a cancelled single attempt leaves the key free" `Quick
            test_cancelled_one_attempt_leaves_the_key_free
        ; test_case "a lease held elsewhere is polled" `Quick
            test_lease_held_elsewhere_is_polled
        ] )
    ]
;;
