(** The posix_spawn process manager must behave like eio_posix's fork-based
    one for everything masc's process layer uses: stdout capture through a
    pipe, exit status, working directory, environment, and a child killed
    when its switch is released. Each case runs against both managers and
    compares. *)

open Alcotest

let managers env =
  [ "eio_posix", Eio.Stdenv.process_mgr env
  ; "posix_spawn", Posix_spawn_process_mgr.mgr
  ; "foreground", Posix_spawn_process_mgr.foreground_mgr
      ~clock:(Eio.Stdenv.clock env) ~grace_seconds:2.
  ]
;;

let capture_stdout ?cwd ?env mgr args =
  Eio.Process.parse_out ?cwd ?env mgr Eio.Buf_read.take_all args
;;

let test_stdout_capture () =
  Eio_main.run
  @@ fun env ->
  List.iter
    (fun (label, mgr) ->
      check string (label ^ " captures stdout") "hello\n"
        (capture_stdout mgr [ "/bin/echo"; "hello" ]))
    (managers env)
;;

let test_exit_status () =
  Eio_main.run
  @@ fun env ->
  List.iter
    (fun (label, mgr) ->
      Eio.Switch.run
      @@ fun sw ->
      let proc = Eio.Process.spawn ~sw mgr [ "/bin/sh"; "-c"; "exit 3" ] in
      match Eio.Process.await proc with
      | `Exited code -> check int (label ^ " exit code") 3 code
      | `Signaled signal -> failf "%s: signaled %d" label signal)
    (managers env)
;;

let test_original_birth_survives_reap () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 10. @@ fun () ->
  List.iter (fun mgr -> Eio.Switch.run @@ fun sw ->
    let input, release = Eio_unix.pipe sw in
    let proc = Eio.Process.spawn ~sw mgr ~stdin:input
        ["/bin/sh"; "-c"; "read release; exit 7"] in
    let started = Posix_spawn_process_mgr.original_start proc in
    check bool "live original birth was captured" true (Option.is_some started);
    check (option string) "capture belongs to the still-owned original child"
      (Posix_spawn_detached.process_start (Eio.Process.pid proc)) started;
    Eio.Flow.copy_string "exit\n" release;
    (match Eio.Process.await proc with
     | `Exited code -> check int "original child exits" 7 code
     | `Signaled _ -> fail "original child was signalled");
    (match Unix.waitpid [Unix.WNOHANG] (Eio.Process.pid proc) with
     | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
     | _ -> fail "original child is not yet reaped");
    check (option string) "original handle retains birth after PID release"
      started (Posix_spawn_process_mgr.original_start proc);
    (* A child may finish before [spawn] returns. Its retained observation is
       either the original birth or an explicit absence, never a later lookup. *)
    let fast = Eio.Process.spawn ~sw mgr ["/bin/sh"; "-c"; "exit 3"] in
    let original = Posix_spawn_process_mgr.original_start fast in
    ignore (Eio.Process.await fast);
    check (option string) "fast-exit handle keeps the original observation"
      original (Posix_spawn_process_mgr.original_start fast))
    [Posix_spawn_process_mgr.mgr;
     Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:2.];
  Eio.Switch.run @@ fun sw ->
  let foreign = Eio.Process.spawn ~sw (Eio.Stdenv.process_mgr env)
      ["/bin/sh"; "-c"; "exit 0"] in
  ignore (Eio.Process.await foreign);
  check (option string) "unsupported manager does not synthesize an identity"
    None (Posix_spawn_process_mgr.original_start foreign)
;;

let test_cwd_and_env () =
  Eio_main.run
  @@ fun env ->
  let dir = Filename.get_temp_dir_name () in
  let expected_dir = Unix.realpath dir in
  List.iter
    (fun (label, mgr) ->
      let cwd = Eio.Path.(Eio.Stdenv.fs env / dir) in
      let pwd = capture_stdout ~cwd mgr [ "/bin/pwd" ] |> String.trim |> Unix.realpath in
      check string (label ^ " honours cwd") expected_dir pwd;
      let printed =
        capture_stdout ~env:[| "MASC_SPAWN_PROBE=present" |] mgr [ "/usr/bin/env" ]
      in
      check bool (label ^ " passes the environment") true
        (String_util.contains_substring printed "MASC_SPAWN_PROBE=present");
      check bool (label ^ " passes only the given environment") false
        (String_util.contains_substring printed "PATH="))
    (managers env)
;;

let test_missing_executable () =
  Eio_main.run
  @@ fun env ->
  List.iter
    (fun (label, mgr) ->
      Eio.Switch.run
      @@ fun sw ->
      match Eio.Process.spawn ~sw mgr [ "/nonexistent/masc-spawn-probe" ] with
      | _ -> failf "%s: spawning a missing executable succeeded" label
      | exception Eio.Io _ -> ()
      | exception Unix.Unix_error _ -> ())
    (managers env)
;;

let test_child_is_killed_when_the_switch_is_released () =
  Eio_main.run
  @@ fun env ->
  List.iter
    (fun (label, mgr) ->
      let pid =
        Eio.Switch.run
        @@ fun sw ->
        let proc = Eio.Process.spawn ~sw mgr [ "/bin/sleep"; "60" ] in
        Eio.Process.pid proc
      in
      let alive =
        match Unix.kill pid 0 with
        | () -> true
        | exception Unix.Unix_error (Unix.ESRCH, _, _) -> false
      in
      check bool (label ^ " child is gone after the switch is released") false alive)
    (managers env)
;;

(* The manager awaits a child through [Eio_unix.Process.sigchld], which only a
   backend that installs a SIGCHLD handler broadcasts. eio_posix installs one
   at startup and eio_linux does not, so on Linux the wait used to never end.
   Removing the handler here puts this backend into the state the other one
   starts in, which is what lets the Linux failure run on any machine. *)
(* The spawn call suspends its fiber, so the switch it was given can finish
   before the call returns. Its release hook then stops the child at once and
   the caller is refused, as [Eio.Switch.on_release] does on a finished
   switch. The duration names the child for the search below. *)
let unowned_child_seconds = "61.37"

let unowned_child_is_running () =
  (* The dot is escaped so the shell that runs the search does not match
     its own command line. *)
  let pattern = String.concat "\\." (String.split_on_char '.' unowned_child_seconds) in
  match Unix.system (Printf.sprintf "pgrep -f 'sleep %s' > /dev/null" pattern) with
  | Unix.WEXITED 0 -> true
  | Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _ -> false
;;

let test_switch_that_finishes_during_the_spawn_leaves_no_child () =
  Eio_main.run
  @@ fun _env ->
  let refused =
    Eio.Switch.run
    @@ fun outer ->
    let handed, hand = Eio.Promise.create () in
    let released, release = Eio.Promise.create () in
    Eio.Fiber.fork ~sw:outer (fun () ->
      Eio.Switch.run (fun sw ->
        Eio.Promise.resolve hand sw;
        Eio.Promise.await released));
    let sw = Eio.Promise.await handed in
    (* The fiber above is runnable from here; it runs, and ends its switch,
       when this fiber suspends inside the spawn. *)
    Eio.Promise.resolve release ();
    match
      Eio.Process.spawn ~sw Posix_spawn_process_mgr.mgr [ "/bin/sleep"; unowned_child_seconds ]
    with
    | (_ : _ Eio.Process.t) -> false
    | exception Invalid_argument _ -> true
  in
  check bool "the caller is refused" true refused;
  check bool "no child outlives the refusal" false (unowned_child_is_running ())
;;

(* [Systhread_host.start] is once per process, so every case of the last
   group starts it and the groups before it run without one. *)
let with_the_host test () =
  Systhread_host.start ~minor_heap:Minor_heap.Runtime_default ();
  test ()
;;

let test_await_without_the_backends_sigchld_handler () =
  Eio_main.run
  @@ fun env ->
  Sys.set_signal Sys.sigchld Sys.Signal_default;
  Eio.Switch.run
  @@ fun sw ->
  let proc = Eio.Process.spawn ~sw Posix_spawn_process_mgr.mgr [ "/bin/echo"; "hi" ] in
  match
    Eio.Time.with_timeout (Eio.Stdenv.clock env) 10.0 (fun () ->
      Ok (Eio.Process.await proc))
  with
  | Ok (`Exited code) -> check int "exit code" 0 code
  | Ok (`Signaled signal) -> failf "signaled %d" signal
  | Error `Timeout ->
    (* Put it back before failing: the switch's release hook reaps through the
       same condition, so the teardown would hang here too. *)
    Eio_unix.Process.install_sigchld_handler ();
    fail "await never returned: the manager waited on a handler nothing installed"
;;

(* A spawn installs a SIGCHLD handler only when the process has none. With one
   in place it writes nothing: each write to the runtime's handler table is
   one another domain reads while it polls for signals, which ThreadSanitizer
   reported for every spawn (#51395). The handler set here is this case's
   own, so finding it again after the spawn says the spawn left the table
   alone. *)
let spawn_keeps_the_installed_sigchld_handler ~spawn_and_wait () =
  Eio_main.run
  @@ fun _env ->
  let handler (_ : int) = Eio.Condition.broadcast Eio_unix.Process.sigchld in
  Sys.set_signal Sys.sigchld (Sys.Signal_handle handler);
  let found =
    Fun.protect
      ~finally:(fun () -> Sys.set_signal Sys.sigchld (Sys.Signal_handle handler))
      (fun () ->
         Eio.Switch.run spawn_and_wait;
         Sys.signal Sys.sigchld Sys.Signal_default)
  in
  match found with
  | Sys.Signal_handle after -> check bool "the handler set before the spawn" true (after == handler)
  | Sys.Signal_default -> fail "the spawn left no handler"
  | Sys.Signal_ignore -> fail "the spawn left SIGCHLD ignored"
;;

external start_sigchld_on_another_thread : unit -> unit
  = "masc_test_sigchld_on_another_thread_start"

external join_sigchld_on_another_thread : unit -> unit
  = "masc_test_sigchld_on_another_thread_join"

(* A SIGCHLD that landed just before the scheduler blocked was recorded and
   woke nothing, so a child's exit went unseen until the next timer (eio 1.3,
   ocaml-multicore/eio#956). Here the signal lands on another thread while the
   scheduler is blocked, which leaves the same state every time. Both managers
   reap through the condition awaited here, and the handler is the one a spawn
   installs. The timer is the only other thing that can wake the loop. A late
   handler runs as soon as the timer wakes it and the condition still wins, so
   the case reads how long the wait took, not which side ended it. *)
let test_sigchld_wakes_a_blocked_scheduler () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let next_timer_seconds = 10. in
  Sys.set_signal Sys.sigchld Sys.Signal_default;
  Posix_spawn_detached.ensure_sigchld_handler ();
  let started = Eio.Time.now clock in
  start_sigchld_on_another_thread ();
  Fun.protect ~finally:join_sigchld_on_another_thread (fun () ->
    Eio.Fiber.first
      (fun () -> Eio.Condition.await_no_mutex Eio_unix.Process.sigchld)
      (fun () -> Eio.Time.sleep clock next_timer_seconds));
  check bool "woken by the signal, not by the timer" true
    (Eio.Time.now clock -. started < next_timer_seconds /. 2.)
;;

let manager_child_runs_to_its_end sw =
  match Eio.Process.await (Eio.Process.spawn ~sw Posix_spawn_process_mgr.mgr [ "/bin/echo"; "hi" ]) with
  | `Exited code -> check int "exit code" 0 code
  | `Signaled signal -> failf "signaled %d" signal
;;

let detached_child_runs_to_its_end sw =
  let output = Unix.openfile "/dev/null" [ Unix.O_WRONLY; Unix.O_CLOEXEC ] 0 in
  let child =
    Fun.protect
      ~finally:(fun () -> Unix.close output)
      (fun () ->
         Posix_spawn_detached.spawn ~sw ~argv:[ "/bin/echo"; "hi" ] ~env:[||] ~stdin:None ~stdout:output ~stderr:output)
  in
  match child with
  | Error reason -> fail reason
  | Ok child ->
    (match Eio.Promise.await child.exited with
     | Some (Unix.WEXITED code) -> check int "exit code" 0 code
     | Some (Unix.WSIGNALED signal) -> failf "signaled %d" signal
     | Some (Unix.WSTOPPED signal) -> failf "stopped %d" signal
     | None -> fail "another waiter reaped the child")
;;

(* This spawn closes a descriptor it was not given. eio_posix does not, and
   that difference is deliberate.

   exec only closes descriptors marked close-on-exec, so fork+exec hands the
   child every other one -- eio's manager included. Measured 2026-09-07 on
   macOS with a raw [Unix.pipe ()]: eio_posix's child inherited the write end
   and the reader never saw EOF; this manager's child did not.

   What makes the difference is the flag the stub sets:
   POSIX_SPAWN_CLOEXEC_DEFAULT on macOS, and since 2026-09-07
   posix_spawn_file_actions_addclosefrom_np on glibc. Before that the glibc
   branch relied on "masc opens its descriptors close-on-exec", which is a
   whole-process claim nothing enforces -- OCaml's [?cloexec] defaults to
   false, and lib/exec_shim (three pipes) and bin/main_eio each open one that
   way. Measured in C on glibc 2.39 the same day: without the closing action
   the EOF never arrived, with it it did.

   So the file's parity rule has one stated exception, and this is it. A
   future reader who makes the two agree by dropping the guarantee is
   removing the thing that keeps a stray descriptor out of a child; make eio
   stricter instead, or leave them apart.

   The pipe is raw [Unix.pipe ()] on purpose: eio's own pipes pass
   [~cloexec:true] (eio_posix low_level.ml:498) and cannot leak, so a test
   built on those could not fail and would prove nothing. This is the shape
   the repo actually opens without the flag. The timeout keeps a regression a
   failed case instead of a hung suite. *)
let test_this_spawn_does_not_inherit_an_unlisted_pipe () =
  Eio_main.run
  @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let bystander_r, bystander_w = Unix.pipe () in
  Fun.protect
    ~finally:(fun () ->
      (try Unix.close bystander_r with Unix.Unix_error _ -> ());
      try Unix.close bystander_w with Unix.Unix_error _ -> ())
    (fun () ->
      Eio.Switch.run
      @@ fun sw ->
      (* Spawned while the pipe is open and named by no file action. *)
      let holder =
        Eio.Process.spawn ~sw Posix_spawn_process_mgr.mgr [ "/bin/sleep"; "30" ]
      in
      Unix.close bystander_w;
      Unix.set_nonblock bystander_r;
      (* Every write end this process knows of is gone. A read that still
         finds the pipe open means the child kept one. *)
      let rec drain deadline =
        match Unix.read bystander_r (Bytes.create 64) 0 64 with
        | 0 -> true
        | _ -> drain deadline
        | exception Unix.Unix_error ((Unix.EAGAIN | Unix.EWOULDBLOCK), _, _) ->
          if Eio.Time.now clock > deadline
          then false
          else (
            Eio.Time.sleep clock 0.01;
            drain deadline)
      in
      let saw_eof = drain (Eio.Time.now clock +. 10.) in
      Eio.Process.signal holder Sys.sigkill;
      check bool "the child did not inherit a pipe this spawn never named" true
        saw_eof)
;;

let group_fixture = {|import os, signal, sys, time
signal.signal(signal.SIGTERM, signal.SIG_IGN if sys.argv[2] == "ignore" else lambda *_: sys.exit(0))
r, w = os.pipe()
child = os.fork()
if child == 0:
    os.close(r)
    signal.signal(signal.SIGTERM, signal.SIG_IGN)
    for fd in (0, 1, 2):
        os.close(fd)
    with open(sys.argv[1], "w") as f:
        f.write(str(os.getpid()))
    os.write(w, b"r")
    os.close(w)
    time.sleep(60)
    os._exit(0)
os.close(w)
os.read(r, 1)
os.close(r)
if sys.argv[2] == "exit":
    sys.exit(0)
while True:
    signal.pause()
|}

let with_group_fixture f =
  let marker = Filename.temp_file "foreground-group" ".pid" in
  Sys.remove marker;
  Fun.protect ~finally:(fun () -> if Sys.file_exists marker then Sys.remove marker)
    (fun () -> Eio_main.run (fun env -> f env marker))
;;

let wait_for_marker clock marker =
  Eio.Time.with_timeout_exn clock 10. (fun () ->
    let rec loop () =
      if Sys.file_exists marker && (Unix.stat marker).Unix.st_size > 0 then ()
      else (Eio.Time.sleep clock 0.01; loop ()) in
    loop ());
  let ic = open_in marker in
  Fun.protect ~finally:(fun () -> close_in ic) (fun () -> int_of_string (input_line ic))
;;

let assert_descendant_stopped env pid =
  (* Orphan zombies may await the platform's init reaper. They cannot run;
     group cleanup does not claim to reap a process that is not our child. *)
  let stopped () =
    let state = Eio.Process.parse_out (Eio.Stdenv.process_mgr env)
      Eio.Buf_read.take_all ~is_success:(fun _ -> true)
      [ "/bin/ps"; "-o"; "stat="; "-p"; string_of_int pid ] |> String.trim in
    state = "" || state.[0] = 'Z' in
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. (fun () ->
    let rec loop () =
      if stopped () then () else (Eio.Time.sleep (Eio.Stdenv.clock env) 0.01; loop ()) in
    loop ())
;;

let test_group_term_keeps_owner_after_leader_exit ~mode () =
  with_group_fixture (fun env marker ->
    let clock = Eio.Stdenv.clock env in
    let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:2. in
    Eio.Switch.run (fun sw ->
      let sibling = Eio.Process.spawn ~sw Posix_spawn_process_mgr.mgr [ "/bin/sleep"; "60" ] in
      let proc = Eio.Process.spawn ~sw mgr [ "python3"; "-c"; group_fixture; marker; mode ] in
      let descendant = wait_for_marker clock marker in
      let requested_at = Eio.Time.now clock in
      Eio.Process.signal proc Sys.sigterm;
      ignore (Eio.Process.await proc);
      check bool "a live descendant keeps the group TERM grace after leader exit" true
        (Eio.Time.now clock -. requested_at >= 2.);
      assert_descendant_stopped env descendant;
      Unix.kill (Eio.Process.pid sibling) 0;
      Eio.Process.signal sibling Sys.sigkill))
;;

(* The leader is the whole group: once TERM ends it, nobody is left to give
   the grace to. *)
let leader_only_fixture = {|import os, signal, sys
signal.signal(signal.SIGTERM, lambda *_: sys.exit(0))
with open(sys.argv[1], "w") as f:
    f.write(str(os.getpid()))
while True:
    signal.pause()
|}

let test_group_term_ends_once_the_group_has_exited () =
  with_group_fixture (fun env marker ->
    let clock = Eio.Stdenv.clock env in
    let grace_seconds = 2. in
    let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds in
    Eio.Switch.run (fun sw ->
      let proc = Eio.Process.spawn ~sw mgr [ "python3"; "-c"; leader_only_fixture; marker ] in
      ignore (wait_for_marker clock marker : int);
      let requested_at = Eio.Time.now clock in
      Eio.Process.signal proc Sys.sigterm;
      check bool "the leader exited on TERM" true (Eio.Process.await proc = `Exited 0);
      check bool "a group with no member left is reaped before its TERM grace ends" true
        (Eio.Time.now clock -. requested_at < grace_seconds)))
;;

let test_group_explicit_kill_reaps_leader_and_stops_descendant () =
  with_group_fixture (fun env marker ->
    let clock = Eio.Stdenv.clock env in
    let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:2. in
    Eio.Switch.run (fun sw ->
      let proc = Eio.Process.spawn ~sw mgr
        [ "python3"; "-c"; group_fixture; marker; "ignore" ] in
      let descendant = wait_for_marker clock marker in
      Eio.Process.signal proc Sys.sigkill;
      (match Eio.Process.await proc with
       | `Signaled signal -> check int "leader received SIGKILL" Sys.sigkill signal
       | `Exited code -> failf "killed leader exited normally: %d" code);
      assert_descendant_stopped env descendant;
      match Unix.waitpid [ Unix.WNOHANG ] (Eio.Process.pid proc) with
      | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
      | _ -> fail "explicitly killed foreground leader left unreaped"))
;;

let test_group_final_reap_needs_no_second_signal () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let interrupted = Atomic.make false in
  let waitpid pid =
    if not (Atomic.exchange interrupted true)
    then raise (Unix.Unix_error (Unix.EINTR, "waitpid", ""))
    else Unix.waitpid [] pid in
  let mgr = Posix_spawn_process_mgr.For_testing.foreground_mgr
      ~clock ~grace_seconds:2. ~waitpid in
  Eio.Switch.run @@ fun sw ->
  let proc = Eio.Process.spawn ~sw mgr ["/bin/sh"; "-c"; "exit 7"] in
  (match Eio.Time.with_timeout_exn clock 10. (fun () -> Eio.Process.await proc) with
   | `Exited code -> check int "actual exit survives interrupted final reap" 7 code
   | `Signaled _ -> fail "completed child was reported killed");
  check bool "final wait was reached" true (Atomic.get interrupted);
  match Unix.waitpid [Unix.WNOHANG] (Eio.Process.pid proc) with
  | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
  | _ -> fail "leader was not reaped exactly once"
;;

let test_group_final_reap_does_not_block_scheduler () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let entered, publish_entered = Eio.Promise.create () in
  let input, output = Unix.pipe ~cloexec:true () in
  Fun.protect ~finally:(fun () -> Unix.close input; Unix.close output) @@ fun () ->
  let calls = Atomic.make 0 in
  let waitpid pid =
    ignore (Atomic.fetch_and_add calls 1 : int);
    Eio.Promise.resolve publish_entered ();
    let byte = Bytes.create 1 in
    ignore (Unix.read input byte 0 1 : int);
    Unix.waitpid [] pid in
  let mgr = Posix_spawn_process_mgr.For_testing.foreground_mgr
      ~clock ~grace_seconds:2. ~waitpid in
  Eio.Switch.run @@ fun sw ->
  let proc = Eio.Process.spawn ~sw mgr ["/bin/sh"; "-c"; "exit 9"] in
  Eio.Promise.await entered;
  (* This fiber must run while the final wait blocks its system thread.
     A concurrent termination request cannot signal/reap the owned PID. *)
  Fun.protect
    ~finally:(fun () -> ignore (Unix.write_substring output "x" 0 1 : int))
    (fun () -> Eio.Process.signal proc Sys.sigterm);
  (match Eio.Time.with_timeout_exn clock 10. (fun () -> Eio.Process.await proc) with
   | `Exited code -> check int "original exit preserved" 9 code
   | `Signaled _ -> fail "reaping child was signalled");
  check int "one owner performs final wait" 1 (Atomic.get calls)
;;

exception Fixture_final_wait_failed

let test_observation_cancel_preserves_physical_reap () =
  List.iter (fun (target_stage,fail_after_wait) ->
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let injected = ref false and captured = ref None in
    let waits = Atomic.make 0 in
    let waitpid pid =
      ignore (Atomic.fetch_and_add waits 1 : int);
      let observed = Unix.waitpid [] pid in
      if fail_after_wait then raise Fixture_final_wait_failed;
      observed in
    let mgr = Posix_spawn_process_mgr.For_testing.foreground_mgr ~clock ~grace_seconds:2. ~waitpid in
    Exec_tap.enable ~writer:(fun line ->
      let stage = Yojson.Safe.Util.member "stage" (Yojson.Safe.from_string line) in
      match target_stage with
      | Some target when stage = `String target ->
        injected := true;
        raise (Eio.Cancel.Cancelled (Failure "fixture lifecycle observer cancelled"))
      | Some _ | None -> ());
    Fun.protect ~finally:Exec_tap.disable @@ fun () ->
    (* Fixture guard only. The production owner does not use a deadline. *)
    Eio.Time.with_timeout_exn clock 10. @@ fun () ->
    let propagated = match Eio.Switch.run (fun sw ->
      let proc = Eio.Process.spawn ~sw mgr ["/bin/sh";"-c";"exit 7"] in
      captured := Some proc;
      Eio.Fiber.await_cancel ()) with
      | () -> `None
      | exception Eio.Cancel.Cancelled _ -> `Cancellation
      | exception Fixture_final_wait_failed -> `Wait_failure in
    check bool "observer cancellation was injected only when requested" (Option.is_some target_stage) !injected;
    check bool "observer cancellation propagates even if wait also fails" (Option.is_some target_stage)
      (propagated = `Cancellation);
    check bool "normal observer preserves the raw syscall failure" (Option.is_none target_stage)
      (propagated = `Wait_failure);
    check int "one owner physically waits once" 1 (Atomic.get waits);
    let proc = match !captured with Some proc -> proc | None -> fail "child not captured" in
    (match fail_after_wait,Eio.Process.await proc with
     | false,`Exited code -> check int "settled original exit survives observer failure" 7 code
     | false,`Signaled _ -> fail "observer failure changed a completed exit"
     | true,_ -> fail "canonical wait failure disappeared"
     | exception Fixture_final_wait_failed -> check bool "canonical failure remains explicit" true fail_after_wait);
    match Unix.waitpid [Unix.WNOHANG] (Eio.Process.pid proc) with
    | exception Unix.Unix_error (Unix.ECHILD,_,_) -> ()
    | _ -> fail "observer failure left an unreaped child")
    [Some "waitpid_started",false;Some "waitpid_returned",false;
     Some "waitpid_started",true;None,true]
;;

let test_group_normal_exit_reaps_in_long_lived_switch () =
  with_group_fixture (fun env marker ->
    let clock = Eio.Stdenv.clock env in
    let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:2. in
    Eio.Switch.run (fun sw ->
      for _ = 1 to 12 do
        let proc = Eio.Process.spawn ~sw mgr [ "/bin/sh"; "-c"; "exit 0" ] in
        ignore (Eio.Process.await proc);
        (match Unix.waitpid [ Unix.WNOHANG ] (Eio.Process.pid proc) with
         | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
         | _ -> fail "foreground leader left unreaped in a live switch")
      done;
      let proc = Eio.Process.spawn ~sw mgr [ "python3"; "-c"; group_fixture; marker; "exit" ] in
      let descendant = wait_for_marker clock marker in
      ignore (Eio.Process.await proc);
      assert_descendant_stopped env descendant))
;;

(* An official-client adapter is cancelled by its turn owner, even when the
   vendor leader and an MCP child have both stopped writing to the pipes.
   Returning from the cancelled switch must leave neither process running. *)
let test_client_switch_cancel_reaps_leader_and_stops_descendant () =
  with_group_fixture (fun env marker ->
    let clock = Eio.Stdenv.clock env in
    let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock
      ~grace_seconds:Process_eio.child_exit_grace_seconds in
    let leader = ref None in
    let descendant = ref None in
    Eio.Switch.run (fun siblings ->
      let sibling = Eio.Process.spawn ~sw:siblings Posix_spawn_process_mgr.mgr
        [ "/bin/sleep"; "60" ] in
      Eio.Fiber.first
        (fun () -> Eio.Switch.run (fun sw ->
          let proc = Eio.Process.spawn ~sw mgr
            [ "python3"; "-c"; group_fixture; marker; "ignore" ] in
          leader := Some (Eio.Process.pid proc);
          ignore (Eio.Process.await proc)))
        (fun () -> descendant := Some (wait_for_marker clock marker));
      (match !descendant with
       | Some pid -> assert_descendant_stopped env pid
       | None -> fail "client cancellation fixture never became ready");
      (match !leader with
       | None -> fail "client leader was not recorded"
       | Some pid ->
         (match Unix.waitpid [ Unix.WNOHANG ] pid with
          | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
          | _ -> fail "cancelled client leader was not reaped"));
      Unix.kill (Eio.Process.pid sibling) 0;
      Eio.Process.signal sibling Sys.sigkill))
;;

(* Startup failure cleanup may already be waiting under protection before
   Retire cancels the process switch. Its reaper must publish the original exit
   without waiting for a switch release hook that cannot run yet. *)
let test_cancel_settles_protected_await () =
  List.iter (fun cleanup_already_started ->
    with_group_fixture (fun env marker ->
      let clock = Eio.Stdenv.clock env in
      let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:2. in
      let original = ref None and descendant = ref None in
      let entered, notify = Eio.Promise.create () in
      Eio.Time.with_timeout_exn clock 10. (fun () ->
        Eio.Fiber.first
          (fun () -> Eio.Switch.run (fun sw ->
            let proc = Eio.Process.spawn ~sw mgr
                ["python3"; "-c"; group_fixture; marker; "ignore"] in
            original := Some proc;
            descendant := Some (wait_for_marker clock marker);
            let settle () = Eio.Cancel.protect (fun () ->
              Eio.Process.signal proc Sys.sigterm;
              if cleanup_already_started then Eio.Promise.resolve notify ();
              ignore (Eio.Process.await proc)) in
            if cleanup_already_started then settle ()
            else
              match Eio.Promise.resolve notify (); Eio.Fiber.await_cancel () with
              | () -> fail "cancellation fixture resumed normally"
              | exception (Eio.Cancel.Cancelled _ as exn) -> settle (); raise exn))
          (fun () -> Eio.Promise.await entered));
      (match !original with
       | None -> fail "original child was not started"
       | Some proc ->
         ignore (Eio.Process.await proc);
         (match Unix.waitpid [Unix.WNOHANG] (Eio.Process.pid proc) with
          | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
          | _ -> fail "cancelled protected cleanup left the original child unreaped"));
      match !descendant with
      | Some pid -> assert_descendant_stopped env pid
      | None -> fail "original descendant was not observed"))
    [false; true]
;;

let test_native_command_cancel_cleans_closed_pipe_descendant () =
  with_group_fixture (fun env marker ->
    let clock = Eio.Stdenv.clock env in
    Process_eio.init ~cwd_default:(Eio.Stdenv.fs env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock;
    let descendant = ref None in
    Eio.Fiber.first
      (fun () -> ignore (Process_eio.run_argv_with_status_split
         [ "python3"; "-c"; group_fixture; marker; "wait" ]))
      (fun () -> descendant := Some (wait_for_marker clock marker));
    match !descendant with
    | Some pid -> assert_descendant_stopped env pid
    | None -> fail "command exited before cancellation fixture was ready")
;;

exception Unrelated_stop

(* Two ways a Keeper turn starts a child: spawning it on its own switch, as
   the official-client adapters do, or through the capture helpers a tool
   call uses. Both nest the child's switch inside the turn's. *)
let spawn_on_own_switch ~clock ~marker =
  let mgr = Posix_spawn_process_mgr.foreground_mgr ~clock
      ~grace_seconds:Process_eio.child_exit_grace_seconds in
  Eio.Switch.run (fun sw ->
    let proc = Eio.Process.spawn ~sw mgr
        [ "python3"; "-c"; group_fixture; marker; "ignore" ] in
    ignore (Eio.Process.await proc))
;;

let spawn_through_capture ~clock:_ ~marker =
  ignore (Process_eio.run_argv_with_status_split
    [ "python3"; "-c"; group_fixture; marker; "ignore" ])
;;

(* Server shutdown fails a running Keeper turn's switch with
   [Stop_without_grace]. Nobody waits on that turn's children any more, so
   they end at once instead of holding shutdown for the TERM grace. Any other
   reason keeps the grace (#49684). The fixture's leader and descendant ignore
   TERM, so a kept grace runs out in full. *)
let test_turn_stop_reason_decides_the_grace ~spawn ~reason ~keeps_grace () =
  with_group_fixture (fun env marker ->
    let clock = Eio.Stdenv.clock env in
    Process_eio.init ~cwd_default:(Eio.Stdenv.fs env)
      ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock;
    let grace = Process_eio.child_exit_grace_seconds in
    let descendant = ref None in
    let stopped_at = ref None in
    (match
       Eio.Switch.run (fun turn ->
         Eio.Fiber.fork ~sw:turn (fun () -> spawn ~clock ~marker);
         descendant := Some (wait_for_marker clock marker);
         stopped_at := Some (Eio.Time.now clock);
         Eio.Switch.fail turn reason)
     with
     | () -> fail "the stopped turn switch returned normally"
     | exception raised ->
       check bool "the turn switch ends with its stop reason" true (raised == reason));
    let elapsed = match !stopped_at with
      | Some at -> Eio.Time.now clock -. at
      | None -> fail "the turn never stopped" in
    if keeps_grace then
      check bool "another stop reason waits out the TERM grace" true (elapsed >= grace)
    else
      check bool "a shutdown stop ends the child before the TERM grace" true (elapsed < grace);
    match !descendant with
    | Some pid -> assert_descendant_stopped env pid
    | None -> fail "the turn child never became ready")
;;

(* A restart's readiness check reads which process holds the server as its
   child (RFC #52396 §4.2). Darwin answers from the kernel's process table;
   Linux, which CI runs, from /proc. *)
let parent =
  testable
    (fun ppf -> function
       | Posix_spawn_detached.Parent pid -> Format.fprintf ppf "Parent %d" pid
       | Posix_spawn_detached.No_process -> Format.pp_print_string ppf "No_process"
       | Posix_spawn_detached.Unreadable -> Format.pp_print_string ppf "Unreadable")
    ( = )

external exited_without_reaping : int -> bool = "masc_process_exited_without_reaping"

let test_parent_of_a_held_and_a_reaped_child () =
  Eio_main.run @@ fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 10. @@ fun () ->
  check parent "this process's own parent"
    (Posix_spawn_detached.Parent (Unix.getppid ())) (Posix_spawn_detached.parent_pid (Unix.getpid ()));
  Eio.Switch.run @@ fun sw ->
  let input, release = Eio_unix.pipe sw in
  let proc = Eio.Process.spawn ~sw Posix_spawn_process_mgr.mgr ~stdin:input
      [ "/bin/sh"; "-c"; "read release; exit 0" ] in
  let pid = Eio.Process.pid proc in
  check parent "a child still running names this process"
    (Posix_spawn_detached.Parent (Unix.getpid ())) (Posix_spawn_detached.parent_pid pid);
  Eio.Flow.copy_string "exit\n" release;
  (match Eio.Process.await proc with
   | `Exited code -> check int "the child exits" 0 code
   | `Signaled _ -> fail "the child was signalled");
  check parent "a reaped child is no longer in the table" Posix_spawn_detached.No_process
    (Posix_spawn_detached.parent_pid pid)
;;

(* A server that dies is a zombie until its parent reaps it, and the kernel
   still names that parent. The child here is started outside every reaper,
   so it stays a zombie until this test reaps it. *)
let test_a_zombie_still_names_its_parent () =
  let pid =
    Unix.create_process "/bin/sh" [| "/bin/sh"; "-c"; "exit 0" |] Unix.stdin Unix.stdout Unix.stderr
  in
  let deadline = Unix.gettimeofday () +. 10. in
  let rec until_exited () =
    if not (exited_without_reaping pid) then
      if Unix.gettimeofday () > deadline then fail "the child did not exit"
      else (
        (try Unix.sleepf 0.01 with Unix.Unix_error (Unix.EINTR, _, _) -> ());
        until_exited ())
  in
  until_exited ();
  check parent "an exited child not yet reaped" (Posix_spawn_detached.Parent (Unix.getpid ()))
    (Posix_spawn_detached.parent_pid pid);
  let rec reap () =
    match Unix.waitpid [] pid with
    | _ -> ()
    | exception Unix.Unix_error (Unix.EINTR, _, _) -> reap ()
  in
  reap ();
  check parent "the same child once reaped" Posix_spawn_detached.No_process (Posix_spawn_detached.parent_pid pid)
;;

(* A number outside pid_t is answered before either platform is asked.
   Otherwise Darwin would cast it and read the row of the pid it wraps to,
   and a Linux without /proc would read it Unreadable. *)
let test_a_number_that_is_no_pid_reads_no_process () =
  List.iter
    (fun (label, number) ->
      check parent label Posix_spawn_detached.No_process (Posix_spawn_detached.parent_pid number))
    [ "zero", 0
    ; "negative", -1
    ; "this pid past 32 bits", Unix.getpid () + (1 lsl 32)
    ]
;;

let stat_line =
  testable
    (fun ppf { Linux_proc_stat.state; parent; group; start } ->
      Format.fprintf ppf "{ state = %S; parent = %d; group = %d; start = %S }" state parent group start)
    ( = )

(* pid 4242, ppid 17, pgrp 23, session 29, tpgid 31 and starttime 98765
   all differ, so a field read one place off shows. *)
let stat_fields_after_command =
  "S 17 23 29 34816 31 4194304 100 0 0 0 1 2 0 0 20 0 1 0 98765 1024 10\n"

let test_proc_stat_fields_start_after_the_last_parenthesis () =
  check (option stat_line) "a command holding spaces and ')'"
    (Some { Linux_proc_stat.state = "S"; parent = 17; group = 23; start = "98765" })
    (Linux_proc_stat.parse ("4242 (a) b (c)) " ^ stat_fields_after_command));
  check (option stat_line) "a line with no command" None
    (Linux_proc_stat.parse ("4242 " ^ stat_fields_after_command));
  check (option stat_line) "a line that stops before starttime" None
    (Linux_proc_stat.parse "4242 (sh) S 17 23 23");
  check (option stat_line) "a ppid that is not a number" None
    (Linux_proc_stat.parse "4242 (sh) S x 23 23 34816 23 4194304 100 0 0 0 1 2 0 0 20 0 1 0 98765")
;;

(* Darwin's group kill answers EPERM when it signalled nobody; the member
   snapshot decides whether nobody was left to signal. *)
module Members = Process_group_members

let snapshot_leader = 4242
let snapshot_owner = 100

let group_member ?(parent = snapshot_leader) pid state =
  { Members.pid; parent; state }

let no_live_member members =
  Members.no_live_member ~leader:snapshot_leader ~owner:snapshot_owner members

let owned_leader state = group_member ~parent:snapshot_owner snapshot_leader state

let test_zombie_group_has_no_live_member () =
  check bool "a zombie leader alone" true
    (no_live_member [ owned_leader Members.Zombie ]);
  check bool "a zombie leader and a zombie descendant" true
    (no_live_member [ owned_leader Members.Zombie; group_member 4243 Members.Zombie ])
;;

let test_exiting_member_is_not_live () =
  (* #39768: a Claude Code descendant still tearing down its exit when the
     group SIGKILL went out. The kernel's group walk no longer sees it, so the
     kill reached nobody; it is not a process left running. *)
  check bool "a zombie leader and an exiting descendant" true
    (no_live_member [ owned_leader Members.Zombie; group_member 4243 Members.Exiting ]);
  check bool "an exiting leader" true (no_live_member [ owned_leader Members.Exiting ])
;;

let test_live_member_is_a_refusal () =
  check bool "a live descendant" false
    (no_live_member [ owned_leader Members.Zombie; group_member 4243 Members.Live ]);
  check bool "a live leader" false (no_live_member [ owned_leader Members.Live ])
;;

let test_group_without_its_owned_leader_is_not_ours () =
  check bool "no members" false (no_live_member []);
  check bool "members but no leader" false
    (no_live_member [ group_member 4243 Members.Zombie ]);
  check bool "a leader another process owns" false
    (no_live_member [ group_member ~parent:1 snapshot_leader Members.Zombie ]);
  (* Ownership is read off the leader's own row: another member being our
     child does not make the leader ours. *)
  check bool "the leader pid and our child on different rows" false
    (no_live_member
       [ group_member ~parent:1 snapshot_leader Members.Zombie
       ; group_member ~parent:snapshot_owner 4243 Members.Zombie
       ])
;;

(* The rows come from the kernel only on Darwin, which has no /proc. There
   every child reaped above also reads its own group as one zombie. *)
let test_a_running_group_has_a_live_member () =
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  Eio.Time.with_timeout_exn clock 10. @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let input, release = Eio_unix.pipe sw in
  let proc =
    Eio.Process.spawn ~sw (Posix_spawn_process_mgr.foreground_mgr ~clock ~grace_seconds:2.)
      ~stdin:input [ "/bin/sh"; "-c"; "read release; exit 0" ]
  in
  let pid = Eio.Process.pid proc in
  let from_the_kernel, from_proc =
    if Sys.file_exists "/proc/self/stat" then None, Some true else Some true, None
  in
  check (option bool) "in the kernel's rows" from_the_kernel (Members.live_member_left pid);
  check (option bool) "in /proc" from_proc (Members.proc_live_member_left pid);
  Eio.Flow.copy_string "exit\n" release;
  match Eio.Process.await proc with
  | `Exited code -> check int "the leader exits" 0 code
  | `Signaled _ -> fail "the leader was signalled"
;;

let () =
  run "posix_spawn_process_mgr"
    [ ( "a group signal that reached nobody",
        [ test_case "a zombie-only group has no live member" `Quick
            test_zombie_group_has_no_live_member
        ; test_case "an exiting member is not live" `Quick
            test_exiting_member_is_not_live
        ; test_case "a live member makes EPERM a refusal" `Quick
            test_live_member_is_a_refusal
        ; test_case "a group needs the leader this process owns" `Quick
            test_group_without_its_owned_leader_is_not_ours
        ; test_case "a running group has a live member" `Quick
            test_a_running_group_has_a_live_member ])
    ; ( "original process identity",
        [ test_case "birth observation survives original child reap" `Quick
            test_original_birth_survives_reap ])
    ; ( "the parent the kernel records",
        [ test_case "a held child names this process, a reaped one nobody" `Quick
            test_parent_of_a_held_and_a_reaped_child
        ; test_case "a zombie still names its parent" `Quick
            test_a_zombie_still_names_its_parent
        ; test_case "a number that is no pid reads no process" `Quick
            test_a_number_that_is_no_pid_reads_no_process
        ; test_case "/proc stat fields start after the last ')'" `Quick
            test_proc_stat_fields_start_after_the_last_parenthesis ])
    ; ( "foreground group ownership",
        [ test_case "observer cancellation cannot strand physical reap or its owner promise" `Quick
            test_observation_cancel_preserves_physical_reap
        ; test_case "final reap leaves scheduler and signal responsive" `Quick
            test_group_final_reap_does_not_block_scheduler
        ; test_case "final reap needs no second SIGCHLD" `Quick
            test_group_final_reap_needs_no_second_signal
        ; test_case "TERM leader exits before closed-pipe descendant" `Quick
            (test_group_term_keeps_owner_after_leader_exit ~mode:"wait")
        ; test_case "TERM-ignoring leader still reaches group escalation" `Quick
            (test_group_term_keeps_owner_after_leader_exit ~mode:"ignore")
        ; test_case "TERM ends the grace once the group has exited" `Quick
            test_group_term_ends_once_the_group_has_exited
        ; test_case "explicit group SIGKILL reaps leader and stops descendant" `Quick
            test_group_explicit_kill_reaps_leader_and_stops_descendant
        ; test_case "normal leaders reap inside a long-lived switch" `Quick
            test_group_normal_exit_reaps_in_long_lived_switch
        ; test_case "client switch cancellation owns leader and descendants" `Quick
            test_client_switch_cancel_reaps_leader_and_stops_descendant
        ; test_case "switch cancellation settles protected original-child await" `Quick
            test_cancel_settles_protected_await
        ; test_case "native command cancellation cleans its group" `Quick
            test_native_command_cancel_cleans_closed_pipe_descendant
        ; test_case "a shutdown stop kills a turn's own child without the TERM grace" `Quick
            (test_turn_stop_reason_decides_the_grace ~spawn:spawn_on_own_switch
               ~reason:Posix_spawn_process_mgr.Stop_without_grace ~keeps_grace:false)
        ; test_case "a shutdown stop kills a captured turn child without the TERM grace" `Quick
            (test_turn_stop_reason_decides_the_grace ~spawn:spawn_through_capture
               ~reason:Posix_spawn_process_mgr.Stop_without_grace ~keeps_grace:false)
        ; test_case "another stop reason keeps a turn's own child's TERM grace" `Quick
            (test_turn_stop_reason_decides_the_grace ~spawn:spawn_on_own_switch
               ~reason:Unrelated_stop ~keeps_grace:true)
        ; test_case "another stop reason keeps a captured turn child's TERM grace" `Quick
            (test_turn_stop_reason_decides_the_grace ~spawn:spawn_through_capture
               ~reason:Unrelated_stop ~keeps_grace:true) ])
    ; ( "parity with eio_posix"
      , [ test_case "captures stdout" `Quick test_stdout_capture
        ; test_case "reports the exit status" `Quick test_exit_status
        ; test_case "honours cwd and env" `Quick test_cwd_and_env
        ; test_case "rejects a missing executable" `Quick test_missing_executable
        ; test_case "kills the child when the switch is released" `Quick
            test_child_is_killed_when_the_switch_is_released
        ] )
    ; ( "own dependencies"
      , [ test_case "awaits without the backend's SIGCHLD handler" `Quick
            test_await_without_the_backends_sigchld_handler
        ; test_case "a SIGCHLD wakes a blocked scheduler" `Quick
            test_sigchld_wakes_a_blocked_scheduler
        ; test_case "a spawn keeps the SIGCHLD handler it finds" `Quick
            (spawn_keeps_the_installed_sigchld_handler
               ~spawn_and_wait:manager_child_runs_to_its_end)
        ; test_case "a detached spawn keeps the SIGCHLD handler it finds" `Quick
            (spawn_keeps_the_installed_sigchld_handler
               ~spawn_and_wait:detached_child_runs_to_its_end)
        ] )
    ; ( "stricter than eio_posix"
      , [ test_case "closes a descriptor it was not given" `Quick
            test_this_spawn_does_not_inherit_an_unlisted_pipe
        ] )
    ; ( "the spawn suspends its fiber"
      , [ test_case "a switch that finishes meanwhile leaves no child" `Quick
            test_switch_that_finishes_during_the_spawn_leaves_no_child
        ] )
    ; ( "with the system-thread host started"
      , [ test_case "captures stdout" `Quick (with_the_host test_stdout_capture)
        ; test_case "reports the exit status" `Quick (with_the_host test_exit_status)
        ; test_case "honours cwd and env" `Quick (with_the_host test_cwd_and_env)
        ; test_case "rejects a missing executable" `Quick
            (with_the_host test_missing_executable)
        ; test_case "kills the child when the switch is released" `Quick
            (with_the_host test_child_is_killed_when_the_switch_is_released)
        ; test_case "keeps the start time read before the reap" `Quick
            (with_the_host test_original_birth_survives_reap)
        ; test_case "closes a descriptor it was not given" `Quick
            (with_the_host test_this_spawn_does_not_inherit_an_unlisted_pipe)
        ; test_case "a switch that finishes meanwhile leaves no child" `Quick
            (with_the_host test_switch_that_finishes_during_the_spawn_leaves_no_child)
        ] )
    ]
;;
