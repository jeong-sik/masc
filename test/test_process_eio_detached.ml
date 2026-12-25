(* Integration tests for [Process_eio.spawn_detached] and
   [tree_kill]. These spawn real child processes so they stay under
   [`Quick] time budget by using tiny payloads. *)

open Alcotest
module P = Process_eio

let read_all_fd fd =
  let buf = Buffer.create 256 in
  let chunk = Bytes.create 4096 in
  let rec loop () =
    match Unix.read fd chunk 0 (Bytes.length chunk) with
    | 0 -> ()
    | n -> Buffer.add_subbytes buf chunk 0 n; loop ()
    | exception Unix.Unix_error ((Unix.EINTR | Unix.EAGAIN), _, _) -> loop ()
    | exception Unix.Unix_error (_, _, _) -> ()
  in
  loop ();
  Buffer.contents buf

let waitpid_nohang pid =
  match Unix.waitpid [ Unix.WNOHANG ] pid with
  | 0, _ -> None
  | _, status -> Some status
  | exception Unix.Unix_error (Unix.ECHILD, _, _) -> Some (Unix.WEXITED 0)

let wait_until ~timeout_s f =
  let deadline = Unix.gettimeofday () +. timeout_s in
  let rec loop () =
    if f () then true
    else if Unix.gettimeofday () >= deadline then false
    else begin
      (* A SIGCHLD can interrupt the pause; the loop re-reads [f] and the
         deadline either way. *)
      (try ignore (Unix.select [] [] [] 0.02)
       with Unix.Unix_error (Unix.EINTR, _, _) -> ());
      loop ()
    end
  in
  loop ()

let env_of_current () = Unix.environment ()

let test_echo_roundtrip () =
  match
    P.spawn_detached
      ~argv:[ "/bin/echo"; "legendary-bash" ]
      ~env:(env_of_current ())
      ~cwd:""
  with
  | Error e -> failf "spawn_detached failed: %s" e
  | Ok h ->
      (* Wait for the child to exit before reading — echo is tiny. *)
      let exited =
        wait_until ~timeout_s:2.0 (fun () ->
          match waitpid_nohang h.pid with Some _ -> true | None -> false)
      in
      check bool "child exited" true exited;
      let stdout = read_all_fd h.stdout_fd in
      let stderr = read_all_fd h.stderr_fd in
      Unix.close h.stdout_fd;
      Unix.close h.stderr_fd;
      check string "stdout captured" "legendary-bash\n" stdout;
      check string "stderr empty" "" stderr

let assert_group_and_cleanup ~pid ~pgid ~close =
  Fun.protect
    ~finally:(fun () ->
      (* Kill the owned PID as a fallback even if the group assertion fails. *)
      (try Unix.kill pid Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
      ignore (Unix.waitpid [] pid);
      close ())
    (fun () ->
      check int "pgid equals pid" pid pgid;
      (* This OS query must succeed immediately when spawn returns. Polling
         here would hide a parent handle published before child setsid. *)
      Unix.kill (-pgid) 0;
      Unix.kill (-pgid) Sys.sigterm)

let test_pgid_equals_pid () =
  match P.spawn_detached ~argv:[ "/bin/sleep"; "30" ]
    ~env:(env_of_current ()) ~cwd:"" with
  | Error error -> failf "spawn failed: %s" error
  | Ok handle ->
    assert_group_and_cleanup ~pid:handle.pid ~pgid:handle.pgid
      ~close:(fun () -> Unix.close handle.stdout_fd; Unix.close handle.stderr_fd)

let test_devnull_pgid_exists_immediately () =
  match P.spawn_detached_devnull ~argv:[ "/bin/sleep"; "30" ]
    ~env:(env_of_current ()) ~cwd:"" with
  | Error error -> failf "devnull spawn failed: %s" error
  | Ok handle ->
    assert_group_and_cleanup ~pid:handle.devnull_pid ~pgid:handle.devnull_pgid
      ~close:(fun () -> ())

let test_setup_eof_rejects_without_leaking_fds () =
  (* An ordinary file cannot be chdir'd into. The piped child finishes setsid
     but fails before readiness, and the quiet one is never started; the
     parent must report Error and close all its pipe/devnull descriptors.
     Unlike an arbitrary nonexistent path, this fixture cannot accidentally
     become a valid directory. *)
  let cwd = Filename.temp_file "detached-invalid-cwd" ".file" in
  Fun.protect ~finally:(fun () -> Sys.remove cwd) (fun () ->
    let descriptors_before = Array.length (Sys.readdir "/dev/fd") in
    (match P.spawn_detached ~argv:[ "/bin/true" ] ~env:(env_of_current ()) ~cwd with
     | Error _ -> ()
     | Ok handle ->
       Unix.close handle.stdout_fd; Unix.close handle.stderr_fd;
       ignore (Unix.waitpid [] handle.pid);
       fail "pipe spawn published a handle after pre-ready setup failure");
    check int "pipe setup EOF closes every parent descriptor" descriptors_before
      (Array.length (Sys.readdir "/dev/fd"));
    (match P.spawn_detached_devnull ~argv:[ "/bin/true" ] ~env:(env_of_current ()) ~cwd with
     | Error _ -> ()
     | Ok handle ->
       ignore (Unix.waitpid [] handle.devnull_pid);
       fail "devnull spawn published a handle after pre-ready setup failure");
    check int "devnull setup EOF closes every parent descriptor" descriptors_before
      (Array.length (Sys.readdir "/dev/fd")))

let test_tree_kill_sigterm () =
  match
    P.spawn_detached ~argv:[ "/bin/sleep"; "30" ]
      ~env:(env_of_current ()) ~cwd:""
  with
  | Error e -> failf "spawn failed: %s" e
  | Ok h ->
      let alive =
        wait_until ~timeout_s:1.0 (fun () ->
          P.is_pgid_alive ~pgid:h.pgid)
      in
      check bool "pgroup reaches alive state" true alive;
      P.tree_kill ~pgid:h.pgid ~signal:Sys.sigterm ~grace_sec:2.0;
      let status = ref None in
      let exited =
        wait_until ~timeout_s:3.0 (fun () ->
          match waitpid_nohang h.pid with
          | Some s -> status := Some s; true
          | None -> false)
      in
      check bool "child exited after tree_kill" true exited;
      let dead = not (P.is_pgid_alive ~pgid:h.pgid) in
      check bool "pgroup dead after tree_kill" true dead;
      Unix.close h.stdout_fd; Unix.close h.stderr_fd

let check_tree_kill_escalates_to_sigkill ~terminate =
  (* Publish readiness after installing SIG_IGN, then retain it across exec.
     There is one reapable PID, not an orphaned shell child whose zombie can
     keep kill(-pgid, 0) true after successful SIGKILL delivery. *)
  let script = "trap '' TERM; printf R; exec sleep 30" in
  match
    P.spawn_detached
      ~argv:[ "/bin/sh"; "-c"; script ]
      ~env:(env_of_current ()) ~cwd:""
  with
  | Error e -> failf "spawn failed: %s" e
  | Ok h ->
      let reaped = ref false in
      let rec reap flags =
        try Unix.waitpid flags h.pid
        with Unix.Unix_error (Unix.EINTR, _, _) -> reap flags
      in
      Fun.protect
        ~finally:(fun () ->
          Fun.protect
            ~finally:(fun () -> Unix.close h.stdout_fd; Unix.close h.stderr_fd)
            (fun () ->
              if not !reaped then begin
                (try Unix.kill h.pid Sys.sigkill
                 with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
                ignore (reap [])
              end))
        (fun () ->
          let ready = wait_until ~timeout_s:1.0 (fun () ->
            match Unix.select [h.stdout_fd] [] [] 0.0 with
            | [], _, _ -> false
            | _ -> true
            | exception Unix.Unix_error (Unix.EINTR, _, _) -> false) in
          check bool "TERM handler readiness published" true ready;
          let marker = Bytes.create 1 in
          let rec read_marker () =
            try Unix.read h.stdout_fd marker 0 1
            with Unix.Unix_error (Unix.EINTR, _, _) -> read_marker ()
          in
          check int "readiness byte received" 1 (read_marker ());
          check string "TERM handler installed" "R" (Bytes.to_string marker);
          terminate h.pgid;
          let status = ref None in
          let exited = wait_until ~timeout_s:2.0 (fun () ->
            match reap [Unix.WNOHANG] with
            | 0, _ -> false
            | _, s -> reaped := true; status := Some s; true) in
          check bool "child exited after escalation" true exited;
          check bool "waitpid proves SIGKILL reached the TERM-ignoring process" true
            (!status = Some (Unix.WSIGNALED Sys.sigkill)))

let test_tree_kill_escalates_to_sigkill () =
  check_tree_kill_escalates_to_sigkill ~terminate:(fun pgid ->
    P.tree_kill ~pgid ~signal:Sys.sigterm ~grace_sec:0.5)

let test_tree_kill_escalates_on_cancel () =
  check_tree_kill_escalates_to_sigkill ~terminate:(fun pgid ->
    Eio_main.run @@ fun _env ->
    match
      Eio.Cancel.sub (fun context ->
        Eio.Cancel.cancel context Exit;
        P.tree_kill ~pgid ~signal:Sys.sigterm ~grace_sec:0.5)
    with
    | () -> fail "tree_kill swallowed cancellation"
    | exception Eio.Cancel.Cancelled Exit -> ())

let test_tree_kill_rejects_unsafe_group_ids () =
  List.iter (fun pgid ->
    check bool "unsafe group is not alive" false (P.is_pgid_alive ~pgid);
    (* Signal zero is nondestructive even if the admission guard regresses. *)
    P.tree_kill ~pgid ~signal:0 ~grace_sec:0.0)
    [ 0; 1; -1; -Unix.getpid () ]

let test_held_open_stdin_drains_both_outputs () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let clock = Eio.Stdenv.clock env in
  let byte_count = 1 lsl 20 in
  let stdout = Exec_buffer.create ~head_cap:0 ~tail_cap:64 in
  let stderr = Exec_buffer.create ~head_cap:0 ~tail_cap:64 in
  (* Fill both output pipes before reading stdin. Serial writing would
     deadlock because the requested input is also larger than a pipe. *)
  let script = Printf.sprintf
    "head -c %d /dev/zero; head -c %d /dev/zero >&2; head -c %d | wc -c"
    byte_count byte_count byte_count in
  let status = Eio.Time.with_timeout_exn clock 10.0 (fun () ->
    Eio_process_capture.spawn_and_drain_both_with_stdin_held_open
      ~sw (Eio.Stdenv.process_mgr env) ~cwd:(Eio.Stdenv.cwd env)
      ~stdin_content:(String.make byte_count 'x') ~clock
      [ "/bin/sh"; "-ec"; script ] stdout stderr) in
  check bool "process exited successfully" true (status = Unix.WEXITED 0);
  check int "stderr drained before stdin" byte_count (Exec_buffer.total_bytes stderr);
  let stdout_tail = Exec_buffer.tail stdout in
  let count_and_newline = string_of_int byte_count ^ "\n" in
  check bool "child consumed the entire stdin payload" true
    (String.ends_with ~suffix:count_and_newline stdout_tail);
  check bool "stdout payload also drained" true
    (Exec_buffer.total_bytes stdout >= byte_count + String.length count_and_newline)

(* No grandchild reach test.  A naive
   [sh -c 'sleep 30 & wait'] keeps the shell as a zombie after
   SIGTERM, and [kill(-pgid, 0)] on macOS returns 0 on zombie
   pgroups, which makes [is_pgid_alive] report the group "alive"
   indefinitely until someone waitpid's the leader.  The
   single-process SIGTERM and SIGKILL cases above cover the
   primitive layer. *)

let test_empty_argv_rejected () =
  match P.spawn_detached ~argv:[] ~env:(env_of_current ()) ~cwd:"" with
  | Error msg ->
      check bool "error mentions empty" true
        (let lower = String.lowercase_ascii msg in
         let re = Str.regexp_string "empty" in
         (try let _ = Str.search_forward re lower 0 in true
          with Not_found -> false))
  | Ok _ -> fail "empty argv must not spawn"

let test_devnull_spawn_exits_without_pipe_handles () =
  match
    P.spawn_detached_devnull
      ~argv:[ "/bin/sh"; "-c"; "printf stdout-noise; printf stderr-noise >&2" ]
      ~env:(env_of_current ())
      ~cwd:""
  with
  | Error e -> failf "spawn_detached_devnull failed: %s" e
  | Ok h ->
    check int "pgid equals pid" h.devnull_pid h.devnull_pgid;
    let exited =
      wait_until ~timeout_s:2.0 (fun () ->
        match waitpid_nohang h.devnull_pid with
        | Some _ -> true
        | None -> false)
    in
    check bool "child exited" true exited

let test_devnull_empty_argv_rejected () =
  match P.spawn_detached_devnull ~argv:[] ~env:(env_of_current ()) ~cwd:"" with
  | Error msg ->
    check bool "error mentions empty" true
      (let lower = String.lowercase_ascii msg in
       let re = Str.regexp_string "empty" in
       try
         let _ = Str.search_forward re lower 0 in
         true
       with
       | Not_found -> false)
  | Ok _ -> fail "empty argv must not spawn"

let test_missing_binary_reports_error () =
  (* We can't easily distinguish "fork failed" vs "child exec failed"
     here because exec errors manifest as exit 127 inside the child.
     This test just verifies spawn_detached returns a handle — the
     exec failure surfaces later via waitpid. *)
  match
    P.spawn_detached
      ~argv:[ "/no/such/tool/for/test_legendary_bash" ]
      ~env:(env_of_current ()) ~cwd:""
  with
  | Error _ -> () (* Some systems may reject at fork time *)
  | Ok h ->
      let exited =
        wait_until ~timeout_s:1.0 (fun () ->
          match waitpid_nohang h.pid with Some _ -> true | None -> false)
      in
      check bool "child exited" true exited;
      Unix.close h.stdout_fd; Unix.close h.stderr_fd

let () =
  run "process_eio_detached"
    [
      ( "spawn_detached",
        [
          test_case "echo roundtrip" `Quick test_echo_roundtrip;
          test_case "pgid exists immediately" `Quick test_pgid_equals_pid;
          test_case "devnull pgid exists immediately" `Quick test_devnull_pgid_exists_immediately;
          test_case "setup EOF rejects and closes descriptors" `Quick test_setup_eof_rejects_without_leaking_fds;
          test_case "empty argv rejected" `Quick test_empty_argv_rejected;
          test_case "devnull spawn exits" `Quick
            test_devnull_spawn_exits_without_pipe_handles;
          test_case "devnull empty argv rejected" `Quick
            test_devnull_empty_argv_rejected;
          test_case "missing binary handled" `Quick
            test_missing_binary_reports_error;
        ] );
      ( "pipe capture",
        [ test_case "drains stdout and stderr while writing held-open stdin" `Quick
            test_held_open_stdin_drains_both_outputs ] );
      ( "tree_kill",
        [
          test_case "unsafe group IDs are rejected" `Quick test_tree_kill_rejects_unsafe_group_ids;
          test_case "cancelled grace still escalates" `Quick test_tree_kill_escalates_on_cancel;
          test_case "SIGTERM kills pgroup" `Quick test_tree_kill_sigterm;
          test_case "SIGKILL escalation after grace" `Quick
            test_tree_kill_escalates_to_sigkill;
        ] );
    ]
