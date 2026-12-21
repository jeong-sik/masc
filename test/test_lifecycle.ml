(** Test Shutdown module *)

open Masc

let passed = ref 0
let failed = ref 0

let test name fn =
  try
    fn ();
    incr passed;
    Printf.printf "  PASS  %s\n%!" name
  with e ->
    incr failed;
    Printf.printf "  FAIL  %s: %s\n%!" name (Printexc.to_string e)

(* ══════════════════════════════════════════════════════════════
   Shutdown tests
   ══════════════════════════════════════════════════════════════ *)

let () = test "shutdown hooks run registered cleanup hooks" (fun () ->
  Eio_main.run @@ fun _env ->
  let called = ref false in
  Shutdown.register ~name:"run-all-test" ~priority:99 (fun () ->
    called := true);
  Shutdown_hooks.run_all ();
  assert !called)

(* The purge follows the workspace the process adopted: a regular file under
   its .masc/tmp is removed, and a file beside the workspace root stays. *)
let () = test "shutdown purges tmp files of the adopted workspace" (fun () ->
  let base = Filename.temp_dir "masc-shutdown-tmp" "" in
  let tmp_dir = Config_dir_resolver.tmp_dir ~base_path:base in
  let rec mkdir_p dir =
    if not (Sys.file_exists dir) then begin
      mkdir_p (Filename.dirname dir);
      Unix.mkdir dir 0o755
    end
  in
  mkdir_p tmp_dir;
  let write path = Out_channel.with_open_bin path (fun oc -> output_string oc "x") in
  let leftover = Filename.concat tmp_dir "leftover" in
  let kept = Filename.concat base "kept" in
  write leftover;
  write kept;
  let remove_if_present path =
    try Sys.remove path with Sys_error _ -> ()
  in
  let rmdir_if_present dir =
    try Unix.rmdir dir with Unix.Unix_error _ -> ()
  in
  Fun.protect
    ~finally:(fun () ->
      remove_if_present leftover;
      remove_if_present kept;
      rmdir_if_present tmp_dir;
      rmdir_if_present (Filename.dirname tmp_dir);
      rmdir_if_present base)
    (fun () ->
      Adopted_workspace.with_adopted (Some base) (fun () ->
        Eio_main.run @@ fun _env -> Shutdown_hooks.run_all ());
      assert (not (Sys.file_exists leftover));
      assert (Sys.file_exists kept)))

exception Simulated_switch_shutdown

let rec waitpid_no_intr child_pid =
  try Unix.waitpid [] child_pid with
  | Unix.Unix_error (Unix.EINTR, _, _) -> waitpid_no_intr child_pid

let () = test "shutdown deadline outlives a stuck cancelled switch" (fun () ->
  match Unix.fork () with
  | 0 ->
      (match
         Shutdown.start_process_deadline_watchdog
           ~timeout_s:0.05
       with
       | Error _ -> Unix._exit 25
       | Ok _watchdog ->
           (match
              try
                Eio_main.run @@ fun _env ->
                Eio.Switch.run @@ fun sw ->
                let () =
                  Eio.Fiber.fork_daemon ~sw (fun () ->
                      Eio.Cancel.protect (fun () -> Eio.Fiber.await_cancel ()))
                in
                raise Simulated_switch_shutdown
              with Simulated_switch_shutdown -> `Shutdown_escaped_switch
            with `Shutdown_escaped_switch -> Unix._exit 24))
  | child_pid ->
      let waited_pid, status = waitpid_no_intr child_pid in
      assert (waited_pid = child_pid);
      assert (status = Unix.WEXITED Shutdown.process_deadline_exit_code))

let () = test "shutdown deadline disarm state is explicit" (fun () ->
  let watchdog =
    match
      Shutdown.start_process_deadline_watchdog
        ~timeout_s:1.0
    with
    | Ok watchdog -> watchdog
    | Error error -> failwith (Shutdown.deadline_error_to_string error)
  in
  assert (Shutdown.disarm_deadline_watchdog watchdog = Shutdown.Disarmed);
  assert
    (Shutdown.disarm_deadline_watchdog watchdog = Shutdown.Already_disarmed))

let () = test "shutdown deadline rejects invalid time values" (fun () ->
  assert
    (match
       Shutdown.start_process_deadline_watchdog
         ~timeout_s:nan
     with
     | Error (Shutdown.Non_finite_deadline_timeout _) -> true
     | _ -> false);
  assert
    (match
       Shutdown.start_process_deadline_watchdog
         ~timeout_s:infinity
     with
     | Error (Shutdown.Non_finite_deadline_timeout _) -> true
     | _ -> false);
  assert
    (match
       Shutdown.start_process_deadline_watchdog
         ~timeout_s:0.0
     with
     | Error (Shutdown.Non_positive_deadline_timeout _) -> true
     | _ -> false))

let () = test "shutdown config rejects malformed present values" (fun () ->
  match Unix.fork () with
  | 0 ->
      Unix.putenv "MASC_SHUTDOWN_NOTIFY_DELAY" "0.2";
      Unix.putenv "MASC_SHUTDOWN_CLEANUP_TIMEOUT" "3";
      Unix.putenv "MASC_SHUTDOWN_FORCE_TIMEOUT" "60s";
      (match Shutdown.config_from_env_result () with
       | Error
           (Shutdown.Invalid_config_number
             { field = Shutdown.Force_timeout; raw_value = "60s" }) ->
           Unix._exit 0
       | _ -> Unix._exit 26)
  | child_pid ->
      let waited_pid, status = waitpid_no_intr child_pid in
      assert (waited_pid = child_pid);
      assert (status = Unix.WEXITED 0))

let () = test "shutdown config accepts zero cleanup timeout" (fun () ->
  match Unix.fork () with
  | 0 ->
      Unix.putenv "MASC_SHUTDOWN_NOTIFY_DELAY" "0.2";
      Unix.putenv "MASC_SHUTDOWN_CLEANUP_TIMEOUT" "0";
      Unix.putenv "MASC_SHUTDOWN_FORCE_TIMEOUT" "10";
      (match Shutdown.config_from_env_result () with
       | Ok cfg
         when Float.equal cfg.Shutdown.notify_delay_s 0.2
              && Float.equal cfg.Shutdown.cleanup_timeout_s 0.0
              && Float.equal cfg.Shutdown.force_timeout_s 10.0 ->
           Unix._exit 0
       | _ -> Unix._exit 27)
  | child_pid ->
      let waited_pid, status = waitpid_no_intr child_pid in
      assert (waited_pid = child_pid);
      assert (status = Unix.WEXITED 0))

let with_shutdown_runtime_toml toml f =
  let base_path = Filename.temp_dir "masc-shutdown-toml" "" in
  let rec mkdir_p dir =
    if not (Sys.file_exists dir) then (
      mkdir_p (Filename.dirname dir);
      Unix.mkdir dir 0o755)
  in
  let rec remove_tree path =
    if Sys.file_exists path then
      if Sys.is_directory path then (
        Array.iter
          (fun name -> remove_tree (Filename.concat path name))
          (Sys.readdir path);
        Unix.rmdir path)
      else
        Sys.remove path
  in
  let toml_path = Config_dir_resolver.runtime_toml_path_for_base_path ~base_path in
  Fun.protect
    ~finally:(fun () -> remove_tree base_path)
    (fun () ->
      mkdir_p (Filename.dirname toml_path);
      Out_channel.with_open_bin toml_path (fun oc -> output_string oc toml);
      f base_path)

let clear_shutdown_env_and_boot_store () =
  Unix.unsetenv Env_config_runtime.Shutdown.notify_delay_sec_env;
  Unix.unsetenv Env_config_runtime.Shutdown.cleanup_timeout_sec_env;
  Unix.unsetenv Env_config_runtime.Shutdown.force_timeout_sec_env;
  Config_boot_overrides.reset_for_tests ()

let () = test "shutdown config reads runtime.toml without env vars" (fun () ->
  let toml =
    "[shutdown]\n\
     notify_delay_sec = 0.75\n\
     cleanup_timeout_sec = 30.0\n\
     force_timeout_sec = 45.0\n"
  in
  with_shutdown_runtime_toml toml (fun base_path ->
    match Unix.fork () with
    | 0 ->
        clear_shutdown_env_and_boot_store ();
        (match Keeper_runtime_config.load_and_apply ~base_path with
         | Error failure ->
             Printf.eprintf "load_and_apply failed: %s\n%!"
               (Keeper_runtime_config.load_failure_to_string failure);
             Unix._exit 28
         | Ok _ ->
             (match Shutdown.config_from_env_result () with
              | Ok cfg ->
                  if Float.equal cfg.Shutdown.notify_delay_s 0.75
                     && Float.equal cfg.Shutdown.cleanup_timeout_s 30.0
                     && Float.equal cfg.Shutdown.force_timeout_s 45.0
                  then Unix._exit 0
                  else Unix._exit 29
              | Error error ->
                  Printf.eprintf "unexpected shutdown config error: %s\n%!"
                    (Shutdown.config_error_to_string error);
                  Unix._exit 30))
    | child_pid ->
        let waited_pid, status = waitpid_no_intr child_pid in
        assert (waited_pid = child_pid);
        assert (status = Unix.WEXITED 0)))

let () = test "shutdown config lets env override runtime.toml" (fun () ->
  let toml =
    "[shutdown]\n\
     notify_delay_sec = 0.75\n\
     cleanup_timeout_sec = 30.0\n\
     force_timeout_sec = 45.0\n"
  in
  with_shutdown_runtime_toml toml (fun base_path ->
    match Unix.fork () with
    | 0 ->
        clear_shutdown_env_and_boot_store ();
        Unix.putenv Env_config_runtime.Shutdown.cleanup_timeout_sec_env "0";
        (match Keeper_runtime_config.load_and_apply ~base_path with
         | Error failure ->
             Printf.eprintf "load_and_apply failed: %s\n%!"
               (Keeper_runtime_config.load_failure_to_string failure);
             Unix._exit 31
         | Ok _ ->
             (match Shutdown.config_from_env_result () with
              | Ok cfg ->
                  if Float.equal cfg.Shutdown.notify_delay_s 0.75
                     && Float.equal cfg.Shutdown.cleanup_timeout_s 0.0
                     && Float.equal cfg.Shutdown.force_timeout_s 45.0
                  then Unix._exit 0
                  else Unix._exit 32
              | Error error ->
                  Printf.eprintf "unexpected shutdown config error: %s\n%!"
                    (Shutdown.config_error_to_string error);
                  Unix._exit 33))
    | child_pid ->
        let waited_pid, status = waitpid_no_intr child_pid in
        assert (waited_pid = child_pid);
        assert (status = Unix.WEXITED 0)))

let () = test "watchdog start failure terminates fail-closed" (fun () ->
  match Unix.fork () with
  | 0 ->
      ignore
        (Shutdown.start_process_deadline_watchdog_or_exit
           ~timeout_s:0.0)
  | child_pid ->
      let waited_pid, status = waitpid_no_intr child_pid in
      assert (waited_pid = child_pid);
      assert
        (status =
         Unix.WEXITED Shutdown.process_deadline_start_failure_exit_code))

let () = test "a parked lane does not hold the session switch" (fun () ->
  Eio_main.run @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  (* The lane parks on a promise nobody resolves, the way an owner loop parks
     on its wake once the backlog is empty. Returning from the switch would
     join it; the session switch fails instead. The deadline is the harness
     observing a hang, not a bound on the code under test. *)
  let parked, _never = Eio.Promise.create () in
  match
    Eio.Time.with_timeout clock 5. (fun () ->
      Server_session_switch.run (fun ~runtime_sw:_ sw ->
        Eio.Fiber.fork ~sw (fun () -> Eio.Promise.await parked));
      Ok ())
  with
  | Ok () -> ()
  | Error `Timeout -> failwith "the session switch waited for a parked lane")

(* ── Summary ──────────────────────────────────── *)

let () =
  Printf.printf "\nLifecycle tests: %d passed, %d failed\n%!" !passed !failed;
  if !failed > 0 then exit 1
