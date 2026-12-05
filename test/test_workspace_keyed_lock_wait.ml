(** How fibers of one process wait for a keyed workspace lease.

    A lease retry sleeps on the clock the workspace locks read. The cases
    replace that clock with one of two, so none of them waits for real time. *)

open Alcotest
open Masc

(* A clock on which time does not pass: a sleep ends only by being
   cancelled. [sleeping] counts the fibers inside one. A fiber that gets its
   lease on this clock was woken by something other than a retry sleep. *)
module Frozen_clock = struct
  type t = { sleeping : int Atomic.t }
  type time = float

  let now _ = 0.0

  let sleep_until t _ =
    Atomic.incr t.sleeping;
    Fun.protect ~finally:(fun () -> Atomic.decr t.sleeping) Eio.Fiber.await_cancel
  ;;
end

(* A clock on which every sleep is over after one yield. [sleeps] counts
   them, so a fiber spends its whole retry schedule at once and the count is
   the number of retry sleeps it made. *)
module Instant_clock = struct
  type t = { sleeps : int Atomic.t }
  type time = float

  let now _ = 0.0

  let sleep_until t _ =
    Atomic.incr t.sleeps;
    Eio.Fiber.yield ()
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

(* Runs [f] in a filesystem workspace whose locks read [clock]. *)
let with_workspace ~clock f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> rm_rf dir)
  @@ fun () ->
  let config = Workspace.default_config dir in
  ignore (Workspace.init config ~agent_name:(Some "planner"));
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env
    ~net:(Eio.Stdenv.net env)
    ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env)
    ~sw
    (fun () ->
       Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) hang_guard_s (fun () -> f config))
;;

let on_frozen_clock f =
  let sleeping = Atomic.make 0 in
  let clock : float Eio.Time.clock_ty Eio.Resource.t =
    Eio.Resource.T ({ Frozen_clock.sleeping }, Eio.Time.Pi.clock (module Frozen_clock))
  in
  with_workspace ~clock (f ~sleeping)
;;

let on_instant_clock f =
  let sleeps = Atomic.make 0 in
  let clock : float Eio.Time.clock_ty Eio.Resource.t =
    Eio.Resource.T ({ Instant_clock.sleeps }, Eio.Time.Pi.clock (module Instant_clock))
  in
  with_workspace ~clock (f ~sleeps)
;;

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

let contended_attempts = function
  | Error (Masc_domain.System (Masc_domain.System_error.LockContention { attempts; _ })) ->
    Some attempts
  | Ok () -> None
  | Error error -> failf "lock: %s" (error_text error)
;;

(* Eight fibers ask for a key while a ninth holds it, and the holder leaves
   once all eight sleep on their first retry. Time does not pass, so each
   gets the lease only because a release woke it. *)
let test_release_wakes_the_waiters () =
  on_frozen_clock
  @@ fun ~sleeping config ->
  let path = masc_path config "contended.json" in
  let waiters = 8 in
  let inside = ref 0 in
  let overlaps = ref 0 in
  let outcomes = ref [] in
  let enter ~hold =
    let outcome =
      lock config path (fun () ->
        incr inside;
        if !inside > 1 then incr overlaps;
        hold ();
        decr inside)
    in
    outcomes := outcome :: !outcomes
  in
  let held, notify_held = Eio.Promise.create () in
  Eio.Switch.run (fun sw ->
    Eio.Fiber.fork ~sw (fun () ->
      enter ~hold:(fun () ->
        Eio.Promise.resolve notify_held ();
        wait_until (fun () -> Atomic.get sleeping = waiters)));
    Eio.Promise.await held;
    for _ = 1 to waiters do
      Eio.Fiber.fork ~sw (fun () -> enter ~hold:Eio.Fiber.yield)
    done);
  check int "every fiber returned" (waiters + 1) (List.length !outcomes);
  check int "no fiber was refused" (waiters + 1)
    (List.length (List.filter Result.is_ok !outcomes));
  check int "bodies never overlapped" 0 !overlaps;
  check int "no fiber is left in a retry sleep" 0 (Atomic.get sleeping)
;;

(* A fiber that already holds another key waits the same way. *)
let test_release_wakes_a_fiber_that_holds_another_key () =
  on_frozen_clock
  @@ fun ~sleeping config ->
  let outer = masc_path config "outer.json" in
  let inner = masc_path config "inner.json" in
  let inner_held, notify_inner_held = Eio.Promise.create () in
  let reached = ref false in
  Eio.Fiber.both
    (fun () ->
       locked config inner (fun () ->
         Eio.Promise.resolve notify_inner_held ();
         wait_until (fun () -> Atomic.get sleeping = 1)))
    (fun () ->
       Eio.Promise.await inner_held;
       locked config outer (fun () -> locked config inner (fun () -> reached := true)));
  check bool "the nested acquisition got its lease" true !reached
;;

(* Two fibers take two keys in opposite orders. Neither second acquisition
   can be given its key, so each spends its attempts: the pair ends, and a
   fiber that could not get its second key is told so. *)
let test_opposite_orders_end () =
  on_instant_clock
  @@ fun ~sleeps config ->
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
      let outcome = lock config inner ignore in
      nested := outcome :: !nested)
  in
  Eio.Fiber.both
    (fun () -> take ~outer:first ~inner:second)
    (fun () -> take ~outer:second ~inner:first);
  check int "both nested acquisitions returned" 2 (List.length !nested);
  check bool "a nested acquisition was refused as contended" true
    (List.exists (fun outcome -> Option.is_some (contended_attempts outcome)) !nested);
  check bool "the nested acquisitions made retry sleeps" true (Atomic.get sleeps > 0)
;;

(* A holder that does not leave. The waiter behind it makes the attempts a
   polling fiber makes, with a sleep between two of them, and is refused. *)
let test_waiter_is_refused_after_its_attempts () =
  on_instant_clock
  @@ fun ~sleeps config ->
  let path = masc_path config "held.json" in
  let held, notify_held = Eio.Promise.create () in
  let leave, notify_leave = Eio.Promise.create () in
  let waiter_outcome = ref (Ok ()) in
  Eio.Fiber.both
    (fun () ->
       locked config path (fun () ->
         Eio.Promise.resolve notify_held ();
         Eio.Promise.await leave))
    (fun () ->
       Eio.Promise.await held;
       waiter_outcome := lock config path ignore;
       Eio.Promise.resolve notify_leave ());
  match contended_attempts !waiter_outcome with
  | Some attempts ->
    check int "one sleep between two attempts" (attempts - 1) (Atomic.get sleeps)
  | None -> fail "the waiter ran its body while the lease was held"
;;

(* A lease that has run out while its holder is still inside belongs to
   whoever asks next. The waiter takes it over at its first attempt: time
   does not pass, so it did not wait for the holder or for a retry. *)
let test_waiter_takes_over_a_lease_that_ran_out () =
  on_frozen_clock
  @@ fun ~sleeping:_ config ->
  let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
  let path = masc_path config "expired.json" in
  let holder_inside, notify_holder_inside = Eio.Promise.create () in
  let taken_over, notify_taken_over = Eio.Promise.create () in
  let holder_was_inside = ref false in
  let inside = ref 0 in
  let enter body =
    locked config path (fun () ->
      incr inside;
      body ();
      decr inside)
  in
  Eio.Fiber.both
    (fun () ->
       enter (fun () ->
         Eio.Promise.resolve notify_holder_inside ();
         Eio.Promise.await taken_over))
    (fun () ->
       Eio.Promise.await holder_inside;
       enter (fun () ->
         holder_was_inside := !inside = 2;
         Eio.Promise.resolve notify_taken_over ()));
  check bool "the waiter ran while the first holder was still inside" true
    !holder_was_inside
;;

exception Stop_waiting

(* A waiter cancelled while it waits takes nothing with it. *)
let test_cancelled_waiter_leaves_the_key_free () =
  on_frozen_clock
  @@ fun ~sleeping config ->
  let path = masc_path config "cancelled.json" in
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
    wait_until (fun () -> Atomic.get sleeping = 1);
    Eio.Cancel.cancel (Eio.Promise.await waiter_context) Stop_waiting;
    Eio.Promise.await_exn waiter_done;
    Eio.Promise.resolve notify_leave ());
  check bool "the waiter was cancelled" true !waiter_was_cancelled;
  check bool "its body did not run" false !entered;
  check int "it left its retry sleep" 0 (Atomic.get sleeping);
  match Workspace_utils_ops.try_with_file_lock config path ignore with
  | Workspace_utils_ops.Lock_acquired () -> ()
  | Lock_contended -> fail "the cancelled waiter left the key held"
  | Lock_unavailable detail -> fail detail
;;

(* A lease held outside this process wakes nobody here: the fiber polls it
   on the same schedule and is refused. *)
let test_lease_held_elsewhere_is_polled () =
  on_instant_clock
  @@ fun ~sleeps config ->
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
  (match contended_attempts (lock config path ignore) with
   | Some attempts ->
     check int "one sleep between two attempts" (attempts - 1) (Atomic.get sleeps)
   | None -> fail "the fiber ran its body under another holder's lease");
  (match Backend.FileSystem.release_lock backend ~key ~owner:other with
   | Ok true -> ()
   | Ok false | Error _ -> fail "could not remove the other holder's lease");
  locked config path ignore
;;

let () =
  run
    "workspace keyed lock wait"
    [ ( "in-process"
      , [ test_case "a release wakes the waiters" `Quick test_release_wakes_the_waiters
        ; test_case "a release wakes a fiber that holds another key" `Quick
            test_release_wakes_a_fiber_that_holds_another_key
        ; test_case "opposite orders end" `Quick test_opposite_orders_end
        ; test_case "a waiter is refused after its attempts" `Quick
            test_waiter_is_refused_after_its_attempts
        ; test_case "a waiter takes over a lease that ran out" `Quick
            test_waiter_takes_over_a_lease_that_ran_out
        ; test_case "a cancelled waiter leaves the key free" `Quick
            test_cancelled_waiter_leaves_the_key_free
        ; test_case "a lease held elsewhere is polled" `Quick
            test_lease_held_elsewhere_is_polled
        ] )
    ]
;;
