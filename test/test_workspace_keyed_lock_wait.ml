(** How fibers of one process wait for a keyed workspace lease. *)

open Alcotest
open Masc

(* A clock that stands still. A lease retry sleeps for half a second at most
   and the wait behind another fiber of this process lasts a lease's
   lifetime, minutes; the clock tells the two apart by that. A retry sleep is
   counted and returns after a yield, so a polling fiber spends its attempts
   without real time. The lifetime sleep returns when the test says the
   lease ran out. *)
module Still_clock = struct
  type t =
    { lease_lifetime : float
    ; retry_sleeps : int Atomic.t
    ; lease_ran_out : unit Eio.Promise.t
    }

  type time = float

  let now _ = 0.0

  let sleep_until t time =
    if time < t.lease_lifetime
    then (
      Atomic.incr t.retry_sleeps;
      Eio.Fiber.yield ())
    else Eio.Promise.await t.lease_ran_out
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

(* Runs [f] in a filesystem workspace. [on_clock clock run] runs [run] with
   [clock] as the clock every workspace lock reads. *)
let with_workspace f =
  Eio_main.run
  @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let dir = temp_dir () in
  Fun.protect ~finally:(fun () -> rm_rf dir)
  @@ fun () ->
  let config = Workspace.default_config dir in
  ignore (Workspace.init config ~agent_name:(Some "planner"));
  let on_clock clock run =
    Eio.Switch.run
    @@ fun sw ->
    Eio_context.with_test_env
      ~net:(Eio.Stdenv.net env)
      ~clock
      ~mono_clock:(Eio.Stdenv.mono_clock env)
      ~sw
      run
  in
  f ~env ~on_clock config
;;

let with_still_clock f =
  with_workspace
  @@ fun ~env ~on_clock config ->
  let lease_ran_out, resolve_lease_ran_out = Eio.Promise.create () in
  let still =
    { Still_clock.lease_lifetime =
        float_of_int (config.Workspace_utils.lock_expiry_minutes * 60)
    ; retry_sleeps = Atomic.make 0
    ; lease_ran_out
    }
  in
  let clock : float Eio.Time.clock_ty Eio.Resource.t =
    Eio.Resource.T (still, Eio.Time.Pi.clock (module Still_clock))
  in
  on_clock clock (fun () ->
    f
      ~env
      ~retry_sleeps:still.retry_sleeps
      ~lease_runs_out:(Eio.Promise.resolve resolve_lease_ran_out)
      config)
;;

let masc_path config name = Filename.concat (Workspace_utils.masc_dir config) name
let error_text = Masc_domain.masc_error_to_string

(* The real time the first holder keeps the lease while the other fibers
   arrive. A waiter that polled would meet the held lease inside it. *)
let hold_s = 0.2

let test_fibers_wait_without_polling () =
  with_still_clock
  @@ fun ~env ~retry_sleeps ~lease_runs_out:_ config ->
  let path = masc_path config "contended.json" in
  let waiters = 8 in
  let inside = ref 0 in
  let overlaps = ref 0 in
  let outcomes = ref [] in
  let locked ~hold =
    let outcome =
      Workspace_utils_ops.with_file_lock_r config path (fun () ->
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
      locked ~hold:(fun () ->
        Eio.Promise.resolve notify_held ();
        Eio.Time.sleep (Eio.Stdenv.clock env) hold_s));
    Eio.Promise.await held;
    for _ = 1 to waiters do
      Eio.Fiber.fork ~sw (fun () -> locked ~hold:Eio.Fiber.yield)
    done);
  check int "no fiber was refused" (waiters + 1)
    (List.length (List.filter Result.is_ok !outcomes));
  check int "every fiber returned" (waiters + 1) (List.length !outcomes);
  check int "bodies never overlapped" 0 !overlaps;
  check int "no fiber slept on a lease retry" 0 (Atomic.get retry_sleeps)
;;

(* Two fibers take two keys in opposite orders. Each second acquisition is
   made while holding a lease, so it polls: the pair ends, and a fiber that
   could not get its second key is told so. *)
let test_opposite_orders_end () =
  with_still_clock
  @@ fun ~env:_ ~retry_sleeps ~lease_runs_out:_ config ->
  let first = masc_path config "first.json" in
  let second = masc_path config "second.json" in
  let both_hold, notify_both_hold = Eio.Promise.create () in
  let holding = ref 0 in
  let nested = ref [] in
  let take ~outer ~inner =
    match
      Workspace_utils_ops.with_file_lock_r config outer (fun () ->
        incr holding;
        if !holding = 2 then Eio.Promise.resolve notify_both_hold ();
        Eio.Promise.await both_hold;
        nested := Workspace_utils_ops.with_file_lock_r config inner ignore :: !nested)
    with
    | Ok () -> ()
    | Error error -> failf "outer lock: %s" (error_text error)
  in
  Eio.Fiber.both
    (fun () -> take ~outer:first ~inner:second)
    (fun () -> take ~outer:second ~inner:first);
  let refused =
    List.filter
      (function
        | Error (Masc_domain.System (Masc_domain.System_error.LockContention _)) -> true
        | Ok () -> false
        | Error error -> failf "nested lock: %s" (error_text error))
      !nested
  in
  check int "both nested acquisitions returned" 2 (List.length !nested);
  check bool "a nested acquisition was refused as contended" true (refused <> []);
  check bool "the nested acquisitions polled" true (Atomic.get retry_sleeps > 0)
;;

(* A holder that does not leave. The waiter waits behind it for a lease's
   lifetime and no longer: then it polls, as a fiber did before there was
   anything to wait on, and is told the lease is still held. *)
let test_wait_lasts_no_longer_than_a_lease () =
  with_still_clock
  @@ fun ~env:_ ~retry_sleeps ~lease_runs_out config ->
  let path = masc_path config "held.json" in
  let held, notify_held = Eio.Promise.create () in
  let leave, notify_leave = Eio.Promise.create () in
  let waiter_outcome =
    Eio.Switch.run (fun sw ->
      Eio.Fiber.fork ~sw (fun () ->
        match
          Workspace_utils_ops.with_file_lock_r config path (fun () ->
            Eio.Promise.resolve notify_held ();
            Eio.Promise.await leave)
        with
        | Ok () -> ()
        | Error error -> failf "holder: %s" (error_text error));
      Eio.Promise.await held;
      let waiter =
        Eio.Fiber.fork_promise ~sw (fun () ->
          Workspace_utils_ops.with_file_lock_r config path ignore)
      in
      lease_runs_out ();
      let outcome = Eio.Promise.await_exn waiter in
      Eio.Promise.resolve notify_leave ();
      outcome)
  in
  match waiter_outcome with
  | Error (Masc_domain.System (Masc_domain.System_error.LockContention { attempts; _ })) ->
    check int "the waiter slept once for each attempt it reports" attempts
      (Atomic.get retry_sleeps)
  | Ok () -> fail "the waiter ran its body while the lease was held"
  | Error error -> failf "waiter: %s" (error_text error)
;;

(* A lease that has run out while its holder is still inside belongs to
   whoever asks next. The waiter stops waiting behind that holder when the
   lease's lifetime, here none, has passed, and takes the lease over. *)
let test_waiter_takes_over_a_lease_that_ran_out () =
  with_workspace
  @@ fun ~env ~on_clock config ->
  let config = { config with Workspace_utils.lock_expiry_minutes = 0 } in
  on_clock (Eio.Stdenv.clock env)
  @@ fun () ->
  let path = masc_path config "expired.json" in
  let holder_inside, notify_holder_inside = Eio.Promise.create () in
  let taken_over, notify_taken_over = Eio.Promise.create () in
  let holder_was_inside = ref false in
  let inside = ref 0 in
  let locked body =
    match
      Workspace_utils_ops.with_file_lock_r config path (fun () ->
        incr inside;
        body ();
        decr inside)
    with
    | Ok () -> ()
    | Error error -> failf "lock: %s" (error_text error)
  in
  Eio.Fiber.both
    (fun () ->
       locked (fun () ->
         Eio.Promise.resolve notify_holder_inside ();
         Eio.Promise.await taken_over))
    (fun () ->
       Eio.Promise.await holder_inside;
       locked (fun () ->
         holder_was_inside := !inside = 2;
         Eio.Promise.resolve notify_taken_over ()));
  check bool "the waiter ran while the first holder was still inside" true
    !holder_was_inside
;;

let () =
  run
    "workspace keyed lock wait"
    [ ( "in-process"
      , [ test_case "fibers wait without polling" `Quick test_fibers_wait_without_polling
        ; test_case "opposite orders end" `Quick test_opposite_orders_end
        ; test_case "a wait lasts no longer than a lease" `Quick
            test_wait_lasts_no_longer_than_a_lease
        ; test_case "a waiter takes over a lease that ran out" `Quick
            test_waiter_takes_over_a_lease_that_ran_out
        ] )
    ]
;;
