open Alcotest
open Masc

let write_all fd content =
  let bytes = Bytes.unsafe_of_string content in
  let rec loop offset =
    if offset < Bytes.length bytes
    then
      let wrote = Unix.write fd bytes offset (Bytes.length bytes - offset) in
      loop (offset + wrote)
  in
  loop 0
;;

let read_exact fd length =
  let bytes = Bytes.create length in
  let rec loop offset =
    if offset < length
    then
      let got = Unix.read fd bytes offset (length - offset) in
      if got = 0 then failwith "preflight stub: truncated frame"
      else loop (offset + got)
  in
  loop 0;
  Bytes.unsafe_to_string bytes
;;

let read_file path =
  if not (Sys.file_exists path)
  then ""
  else
    let ic = open_in_bin path in
    Fun.protect ~finally:(fun () -> close_in ic) (fun () ->
      really_input_string ic (in_channel_length ic))
;;

let write_file path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)
;;

let increment path =
  (* Concurrent stubs must not lose an invocation to a read/modify/write race. *)
  Out_channel.with_open_gen [ Open_wronly; Open_append; Open_creat; Open_binary ]
    0o600 path (fun out -> output_char out 'x')
;;

let stub_main () =
  let count_path = Sys.argv.(2) in
  let mode = Sys.argv.(3) in
  increment count_path;
  if Array.mem "--probe" Sys.argv
  then (
    let answer text =
      write_all Unix.stdout (text ^ "\n");
      exit 0
    in
    match mode with
    | "unreachable" ->
      write_all Unix.stderr "connection refused";
      exit 255
    | "login-refused" ->
      write_all Unix.stderr "masc@fixture.invalid: Permission denied (publickey).";
      exit 255
    | "silent" ->
      (* Longer than this server waits for a probe: it ends the client. *)
      Unix.sleep 60;
      exit 0
    | "shim-missing" ->
      write_all Unix.stderr "masc-exec-shim: command not found";
      exit 127
    | "no-box" ->
      answer
        (Printf.sprintf
           {|{"name":"masc-exec-shim","version":"%d.0.0","capabilities":[]}|}
           Exec_ssh_protocol.protocol_version)
    | "current" ->
      (* This release's shim: its answer asks nothing of the operator, so
         what the lane status says about it is reachability alone. *)
      answer
        (Exec_ssh_protocol.render_probe
           { name = "masc-exec-shim"
           ; version = Printf.sprintf "%d.0.0" Exec_ssh_protocol.protocol_version
           ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
           ; release = Some Build_version.current
           ; source_identity = Source_identity.current
           ; boot_id = None
           })
    | "skew" ->
      (* One major past whatever this build speaks: the skew is the fact
         under test, not the number. (One behind is v2, which this build
         still speaks, so it would not be a skew.) *)
      answer
        (Printf.sprintf
           {|{"name":"masc-exec-shim","version":"%d.0.0","capabilities":[]}|}
           (Exec_ssh_protocol.protocol_version + 1))
    | _ ->
      (* The host's own major, read from the protocol rather than typed:
         #33372 moved it from 2 to 3 and a literal here turned every good
         probe into a skew. *)
      answer
        (Printf.sprintf
           {|{"name":"masc-exec-shim","version":"%d.0.0","capabilities":["effect_box"]}|}
           Exec_ssh_protocol.protocol_version))
  else (
    let header = read_exact Unix.stdin 8 in
    let body_len =
      Bytes.get_int64_be (Bytes.unsafe_of_string header) 0 |> Int64.to_int
    in
    let frame = header ^ read_exact Unix.stdin body_len in
    let request, input =
      match Exec_ssh_protocol.decode_request frame with
      | Ok decoded -> decoded
      | Error error -> failwith error
    in
    let result : Exec_ssh_protocol.trailer =
      { v = Exec_ssh_protocol.newest
      ; exit = None
      ; signal = None
      ; timed_out = false
      ; shim_error = None
      ; observed_syscalls = []
      }
    in
    let trailer exit = Exec_ssh_protocol.render_trailer { result with exit = Some exit } in
    let cut () =
      write_all Unix.stderr "connection reset";
      exit 255
    in
    (match mode with
     | "cut" -> cut ()
     | "command-timeout" ->
       write_all Unix.stderr
         (Exec_ssh_protocol.render_trailer { result with timed_out = true });
       exit 0
     | "shim-refused" ->
       write_all Unix.stderr
         (Exec_ssh_protocol.render_trailer
            { result with shim_error = Some "remote_ssh_path_jail_violation: outside root" });
       exit 1
     | _ -> ());
    match request.argv with
    | "git" :: _ ->
      write_all Unix.stdout "git version 2.50.0\n";
      write_all Unix.stderr (trailer 0)
    | "rg" :: _ when String.equal mode "rg-missing" ->
      write_all Unix.stderr ("rg unavailable\n" ^ trailer 127)
    | "rg" :: _ ->
      write_all Unix.stdout "ripgrep 14.1.1\n";
      write_all Unix.stderr (trailer 0)
    (* The identity step is conditional on the endpoint having a login at
       all, which the preflight reads as `test -s <gh config>/hosts.yml`. *)
    | [ "test"; "-s"; path ] when String.equal (Filename.basename path) "hosts.yml" ->
      write_all Unix.stderr
        (trailer (if String.equal mode "gh-unconfigured" then 1 else 0))
    | "test" :: _ -> write_all Unix.stderr (trailer 0)
    | "df" :: _ ->
      let pause () =
        write_file (count_path ^ ".started") "";
        while not (Sys.file_exists (count_path ^ ".release")) do Unix.sleepf 0.01 done
      in
      let available =
        match mode with
        | "disk-low" -> 1
        | "paused-disk-low" -> pause (); 1
        | "paused-cut" -> pause (); cut ()
        | _ -> 2_097_152
      in
      write_all Unix.stdout
        (Printf.sprintf
           "Filesystem 1024-blocks Used Available Capacity Mounted on\nfixture 4000000 10 %d 1%% /srv\n"
           available);
      write_all Unix.stderr (trailer 0)
    | [ "cmp"; "-s"; path; "-" ] when String.equal (Filename.basename path) "hosts.yml" ->
      if String.equal mode "gh-comparison-lost" then cut ();
      let hosts = if String.equal mode "gh-after-logout" then "{}\n" else "github.com:\n  user: fixture\n" in
      write_all Unix.stderr (trailer (if String.equal hosts input then 0 else 1))
    | "env" :: _
      when List.mem mode ["gh-missing"; "gh-unconfigured"; "gh-after-logout"; "gh-comparison-lost"] ->
      (* No hosts.yml means gh reports no login, exactly as in gh-missing.
         The two modes differ only in whether the endpoint was ever given
         one, which is what the preflight now asks first. A fixture where gh
         succeeds here would pass with or without that question. *)
      write_all Unix.stderr ("not logged in\n" ^ trailer 1)
    | "env" :: _ when String.equal mode "gh-blinded" ->
      write_all Unix.stderr
        ( "X Failed to log in to github.com account fixture: The token in \
           hosts.yml is invalid.\n"
        ^ trailer 1 )
    | "env" :: _ -> write_all Unix.stderr (trailer 0)
    | "curl" :: _ when String.equal mode "gh-missing" || String.equal mode "gh-comparison-lost" ->
      (* gh failed for a real identity reason: the API answers. *)
      write_all Unix.stderr (trailer 0)
    | "curl" :: _ ->
      (* gh failed with the endpoint off the network: DNS dies first. *)
      write_all Unix.stderr
        ("curl: (6) Could not resolve host: api.github.com\n" ^ trailer 6)
    | argv -> failwith ("unexpected preflight argv: " ^ String.concat " " argv));
  exit 0
;;

let shell_quote s = "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

let temp_dir () =
  let path = Filename.temp_file "masc-ssh-preflight-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path
;;

let stub_shim ~count_path ~mode =
  Printf.sprintf "#!/bin/sh\nexec %s --preflight-stub %s %s \"$@\"\n"
    (shell_quote Sys.executable_name)
    (shell_quote count_path)
    mode
;;

let make_stub ~dir ~mode =
  let count_path = Filename.concat dir (mode ^ ".count") in
  let shim = stub_shim ~count_path ~mode:(shell_quote mode) in
  Ssh_stand_in.install ~dir ~shim (), count_path
;;

(* A stub that reads its mode from [mode_path] on every call, so one endpoint
   can be down for one call and back for the next. *)
let make_switchable_stub ~dir =
  let mode_path = Filename.concat dir "endpoint.mode" in
  let count_path = Filename.concat dir "switchable.count" in
  let mode = Printf.sprintf "\"$(cat %s)\"" (shell_quote mode_path) in
  Ssh_stand_in.install ~dir ~shim:(stub_shim ~count_path ~mode) (), mode_path
;;

let endpoint : Exec_ssh_endpoint.t =
  { name = "fixture"
  ; host = "fixture.invalid"
  ; user = "masc"
  ; port = 22
  ; identity_file = ".masc/ssh/fixture.key"
  ; known_hosts_file = ".masc/ssh/known_hosts.d/fixture"
  ; remote_root = "/srv/masc/playground"
  ; connect_timeout_sec = 1
  ; max_concurrent_sessions = 2
  ; env_allowlist = []
  ; channel = Exec_ssh_endpoint.Shell; tenant = None
  ; private_home = false
  ; allowed_paths = []
  }
;;

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value previous ~default:""))
    f
;;

let with_eio_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw (fun () -> f env)))
;;

let with_eio f = with_eio_env (fun _ -> f ())

let state_for_endpoint ~base_path ~ssh_bin endpoint =
  Ssh_stand_in.save_keys ~base_path endpoint;
  match
    Keeper_sandbox_ssh.create ~ssh_bin ~base_path ~keeper_name:"keeper-a"
      ~endpoint ()
  with
  | Ok state -> state
  | Error error -> fail error
;;

let invocation_count path = String.length (read_file path)

let make_state ~base_path ~ssh_bin = state_for_endpoint ~base_path ~ssh_bin endpoint
;;

(* Most cases here ask which step refused, and the text names it. *)
let check_preflight ?force ?access state =
  Keeper_sandbox_remote.check_preflight ?force ?access state
  |> Result.map_error Keeper_sandbox_remote.preflight_failure_text
;;

let contains_prefix prefix = function
  | Ok () -> false
  | Error error -> String.starts_with ~prefix error
;;

let test_ready_ttl_and_force () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "60" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, count_path = make_stub ~dir:base_path ~mode:"ok" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  check (result unit string) "first ready" (Ok ())
    (check_preflight state);
  check int "six workspace probes" 6 (invocation_count count_path);
  check (result unit string) "cached ready" (Ok ())
    (check_preflight state);
  check int "cache avoided respawn" 6 (invocation_count count_path);
  check (result unit string) "forced ready" (Ok ())
    (check_preflight ~force:true state);
  check int "force respawned" 12 (invocation_count count_path)
;;

(* Hold the first pass at its last command, the disk check. Later commands see
   an endpoint that is well, so a duplicate pass, stale cache write or lost
   write failure is observable. *)
let with_pending_disk_check
      ?(ttl = "60") ?(mode = "paused-disk-low") ?(failure = "remote_ssh_disk_low:") f =
  with_eio_env @@ fun env ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" ttl @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_DISK_FREE_MIN_KIB" "1024" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, mode_path = make_switchable_stub ~dir:base_path in
  let count_path = Filename.concat base_path "switchable.count" in
  let state () = make_state ~base_path ~ssh_bin in
  let clock = Eio.Stdenv.clock env in
  let release () = write_file (count_path ^ ".release") "" in
  Eio.Switch.run @@ fun sw ->
  let start check =
    let result, finish = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve finish (check (state ())));
    result
  in
  write_file mode_path mode;
  let first = start (fun t -> check_preflight t) in
  Fun.protect ~finally:release @@ fun () ->
  Eio.Time.with_timeout_exn clock 5.0 (fun () ->
    while not (Sys.file_exists (count_path ^ ".started")) do Eio.Time.sleep clock 0.01 done);
  write_file mode_path "ok";
  let finish () =
    release ();
    check bool "the held pass failed" true
      (contains_prefix failure (Eio.Promise.await first))
  in
  f ~state ~start ~finish ~count:(fun () -> invocation_count count_path)
;;

let test_parallel_cache_misses_share_a_pass () =
  with_pending_disk_check @@ fun ~state:_ ~start ~finish ~count ->
  let reader = start (fun t ->
    check_preflight ~access:Keeper_sandbox_remote.Read_only t) in
  let writer = start (fun t -> check_preflight t) in
  finish ();
  check (result unit string) "reader shares the readable verdict" (Ok ()) (Eio.Promise.await reader);
  check bool "writer shares the disk refusal" true
    (contains_prefix "remote_ssh_disk_low:" (Eio.Promise.await writer));
  check int "one probe and five commands" 6 (count ())
;;

(* The endpoint went away under a pass that others were waiting for: they get
   that pass's result, and the caller after them finds the endpoint back. *)
let test_waiters_share_a_pass_without_an_answer () =
  with_pending_disk_check ~mode:"paused-cut" ~failure:"remote_ssh_preflight_unavailable:"
  @@ fun ~state ~start ~finish ~count ->
  let reader = start (fun t -> check_preflight ~access:Keeper_sandbox_remote.Read_only t) in
  let writer = start (fun t -> check_preflight t) in
  finish ();
  check (result unit string) "reader shares the readable verdict" (Ok ()) (Eio.Promise.await reader);
  check bool "writer shares the failure" true
    (contains_prefix "remote_ssh_preflight_unavailable:" (Eio.Promise.await writer));
  check int "one probe and five commands" 6 (count ());
  check (result unit string) "the next reader reuses what it can" (Ok ())
    (check_preflight ~access:Keeper_sandbox_remote.Read_only (state ()));
  check int "without asking" 6 (count ());
  check (result unit string) "the next writer finds the endpoint back" (Ok ())
    (check_preflight (state ()));
  check int "because it asked" 12 (count ())
;;

let test_forced_waiters_need_a_new_pass () =
  with_pending_disk_check @@ fun ~state:_ ~start ~finish ~count ->
  let force t = check_preflight ~force:true t in
  let a = start force in
  let b = start force in
  finish ();
  List.iter (fun pending ->
    check (result unit string) "force sees the repaired disk" (Ok ()) (Eio.Promise.await pending))
    [ a; b ];
  check int "forced callers share only the newer pass" 12 (count ())
;;

let test_invalidation_detaches_a_pending_pass () =
  with_pending_disk_check @@ fun ~state ~start:_ ~finish ~count ->
  Keeper_sandbox_remote.invalidate_preflight (state ());
  let write () = check_preflight (state ()) in
  check (result unit string) "new pass sees the repair" (Ok ()) (write ());
  finish ();
  check (result unit string) "old refusal cannot overwrite the repair" (Ok ()) (write ());
  check int "repair remains cached" 12 (count ())
;;

let test_disabled_cache_keeps_checks_independent () =
  with_pending_disk_check ~ttl:"0" @@ fun ~state ~start:_ ~finish ~count ->
  check (result unit string) "a separate check finishes before the paused pass" (Ok ())
    (check_preflight (state ()));
  finish ();
  check int "each check ran its commands" 12 (count ())
;;

let test_cancelled_waiter_leaves_the_pass_running () =
  with_pending_disk_check @@ fun ~state ~start ~finish ~count ->
  let context, provide = Eio.Promise.create () in
  let waiter = start (fun t ->
    try Eio.Cancel.sub (fun ctx ->
      Eio.Promise.resolve provide ctx;
      ignore (check_preflight ~force:true t);
      false)
    with Eio.Cancel.Cancelled _ -> true) in
  Eio.Cancel.cancel (Eio.Promise.await context) Exit;
  check bool "queued force cancelled" true (Eio.Promise.await waiter);
  finish ();
  check bool "other writers still see the disk refusal" true
    (contains_prefix "remote_ssh_disk_low:" (check_preflight (state ())));
  check int "cancelled force did not start a pass" 6 (count ())
;;

let test_reconfigured_endpoint_does_not_inherit_readiness () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "60" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, count_path = make_stub ~dir:base_path ~mode:"ok" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  check (result unit string) "original ready" (Ok ())
    (check_preflight state);
  List.iter
    (fun (label, declaration) ->
       let state = state_for_endpoint ~base_path ~ssh_bin declaration in
       let before = invocation_count count_path in
       check (result unit string) (label ^ " checked its own endpoint") (Ok ())
         (check_preflight state);
       let after = invocation_count count_path in
       check bool (label ^ " ran new probes") true (after > before);
       check (result unit string) (label ^ " caches only its new result") (Ok ())
         (check_preflight state);
       check int (label ^ " second read uses its own cache") after (invocation_count count_path))
    [ "host", { endpoint with host = "changed.invalid" }
    ; "root", { endpoint with remote_root = "/changed/root" }
    ; "key path", { endpoint with identity_file = "changed-key" }
    ; "host pin", { endpoint with known_hosts_file = "changed-hosts" }
    ; "allowlist", { endpoint with env_allowlist = [ "TERM" ] }
    ; "declared paths", { endpoint with allowed_paths = [ "/app" ] }
    ];
  let count = invocation_count count_path in
  check (result unit string) "original cache remains its own" (Ok ())
    (check_preflight state);
  check int "other declarations do not invalidate original evidence" count (invocation_count count_path)
;;

let test_tenants_keep_readiness_and_workspaces_separate () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "60" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, count_path = make_stub ~dir:base_path ~mode:"ok" in
  let state tenant_id =
    let tenant =
      match
        Exec_ssh_endpoint.make_tenant ~endpoint_name:endpoint.name ~tenant_id
          ~remote_home:base_path
      with
      | Ok tenant -> tenant
      | Error error -> fail error
    in
    (* A tenant's shim is the one in its own home. *)
    Fs_compat.mkdir_p (Filename.dirname tenant.shim_path);
    write_file tenant.shim_path (stub_shim ~count_path ~mode:"ok");
    Unix.chmod tenant.shim_path 0o755;
    state_for_endpoint ~base_path ~ssh_bin { endpoint with tenant = Some tenant }
  in
  let north = state "north" and south = state "south" in
  let check_tenant id remote =
    let relative = "tenants/" ^ id ^ "/keepers/keeper-a" in
    check string "Keeper workspace" (Filename.concat endpoint.remote_root relative)
      (Keeper_sandbox_remote.workspace_root remote);
    check (result unit string) "tenant is ready" (Ok ())
      (check_preflight remote)
  in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  check_tenant "north" north;
  check int "north issued its probes" 6 (invocation_count count_path);
  check_tenant "south" south;
  check int "south issued independent probes" 12 (invocation_count count_path);
  check_tenant "north" north;
  check_tenant "south" south;
  check int "both tenants reused their own readiness" 12 (invocation_count count_path)
;;

let test_zero_ttl_rechecks () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, count_path = make_stub ~dir:base_path ~mode:"ttl-zero" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  check (result unit string) "first ready" (Ok ())
    (check_preflight state);
  check (result unit string) "second ready" (Ok ())
    (check_preflight state);
  check int "zero TTL respawned every probe" 12 (invocation_count count_path)
;;

let test_named_failures () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
  List.iter
    (fun (mode, prefix) ->
      let base_path = temp_dir () in
      let ssh_bin, _ = make_stub ~dir:base_path ~mode in
      let state = make_state ~base_path ~ssh_bin in
      check bool mode true
        (contains_prefix prefix
           (Keeper_sandbox_remote.check_admission_preflight state)))
    [ "unreachable", "remote_ssh_endpoint_unreachable:"
    ; "skew", "remote_shim_version_skew:"
    ; "rg-missing", "remote_ripgrep_unavailable:"
    ; "disk-low", "remote_ssh_disk_low:"
    ]
;;

(* A host under the free-disk floor still answers a read. Calls that read
   (Read, Grep, a read authority, an Execute whose intent is Auto) are the
   ones that pass; the default stays the whole preflight. *)
let test_read_only_passes_a_host_under_the_floor () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"disk-low" in
  let state = make_state ~base_path ~ssh_bin in
  check (result unit string) "a reader passes" (Ok ())
    (check_preflight ~force:true
       ~access:Keeper_sandbox_remote.Read_only state);
  check bool "a writer is refused" true
    (contains_prefix "remote_ssh_disk_low:"
       (check_preflight ~force:true
          ~access:Keeper_sandbox_remote.Read_write state));
  check bool "no access given is a writer" true
    (contains_prefix "remote_ssh_disk_low:"
       (check_preflight ~force:true state))
;;

(* The floor is the only step a reader skips: each other failure still
   refuses it with the same named error. *)
let test_read_only_keeps_every_other_step () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
  List.iter
    (fun (mode, prefix) ->
      let base_path = temp_dir () in
      let ssh_bin, _ = make_stub ~dir:base_path ~mode in
      let state = make_state ~base_path ~ssh_bin in
      check bool mode true
        (contains_prefix prefix
           (check_preflight ~force:true
              ~access:Keeper_sandbox_remote.Read_only state)))
    [ "unreachable", "remote_ssh_endpoint_unreachable:"
    ; "skew", "remote_shim_version_skew:"
    ; "rg-missing", "remote_ripgrep_unavailable:"
    ]
;;

let test_github_refusal_is_scoped_to_admission () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "60" @@ fun () ->
  List.iter
    (fun (mode, prefix) ->
      let base_path = temp_dir () in
      let ssh_bin, count_path = make_stub ~dir:base_path ~mode in
      let state = make_state ~base_path ~ssh_bin in
      let read () =
        check_preflight ~access:Keeper_sandbox_remote.Read_only state
      in
      let write () = check_preflight state in
      check (result unit string) (mode ^ " cold read") (Ok ()) (read ());
      check int (mode ^ " workspace probes only") 6 (invocation_count count_path);
      check (result unit string) (mode ^ " fresh write preflight") (Ok ())
        (check_preflight ~force:true state);
      check bool (mode ^ " admission refusal") true
        (contains_prefix prefix (Keeper_sandbox_remote.check_admission_preflight state));
      let probes = invocation_count count_path in
      check (result unit string) (mode ^ " read after admission") (Ok ()) (read ());
      check (result unit string) (mode ^ " write after admission") (Ok ()) (write ());
      check int (mode ^ " admission preserved the ready cache") probes
        (invocation_count count_path))
    [ "gh-missing", "remote_github_identity_missing:"
    ; "gh-comparison-lost", "remote_github_identity_missing:"
    ; "gh-blinded", "remote_github_unreachable:"
    ]
;;

(* One pass fills the cache for both kinds of caller: a reader that found the
   host under the floor does not make the next writer probe it again. *)
let test_one_pass_serves_both_accesses () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "60" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, count_path = make_stub ~dir:base_path ~mode:"disk-low" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  check (result unit string) "reader" (Ok ())
    (check_preflight
       ~access:Keeper_sandbox_remote.Read_only state);
  let probes = invocation_count count_path in
  check int "one pass probes every workspace step" 6 probes;
  check bool "writer reads the same entry" true
    (contains_prefix "remote_ssh_disk_low:"
       (check_preflight
          ~access:Keeper_sandbox_remote.Read_write state));
  check int "no second pass" probes (invocation_count count_path)
;;

(* A pass that let a reader through serves readers for the read TTL and
   writers for the refusal TTL. The refusal TTL is one second here and the read
   TTL an hour, so what each caller does after the sleep says which TTL it got. *)
let test_reader_keeps_a_ready_pass_longer_than_a_writer () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "1" @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_READ_TTL_SEC" "3600" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, count_path = make_stub ~dir:base_path ~mode:"ok" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  let check_as access = check_preflight ~access state in
  check (result unit string) "reader ready" (Ok ())
    (check_as Keeper_sandbox_remote.Read_only);
  let probes = invocation_count count_path in
  check bool "the reader ran a pass" true (probes > 0);
  Unix.sleepf 1.2;
  check (result unit string) "reader after the refusal TTL" (Ok ())
    (check_as Keeper_sandbox_remote.Read_only);
  check int "reader reused the pass" probes (invocation_count count_path);
  check (result unit string) "writer after the refusal TTL" (Ok ())
    (check_as Keeper_sandbox_remote.Read_write);
  check bool "writer ran a new pass" true (invocation_count count_path > probes)
;;

(* A refusal uses the shorter TTL so a reader can discover a repaired
   endpoint. *)
let test_refused_reader_is_asked_again_after_the_refusal_ttl () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "1" @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_READ_TTL_SEC" "3600" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, count_path = make_stub ~dir:base_path ~mode:"rg-missing" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  let reader () =
    check_preflight
      ~access:Keeper_sandbox_remote.Read_only state
  in
  check bool "refused" true
    (contains_prefix "remote_ripgrep_unavailable:" (reader ()));
  let probes = invocation_count count_path in
  Unix.sleepf 1.2;
  check bool "still refused" true
    (contains_prefix "remote_ripgrep_unavailable:" (reader ()));
  check bool "asked the host again" true (invocation_count count_path > probes)
;;

(* What a failed pass does to the next caller, for each way it can fail. An
   endpoint's own answer stands for the refusal TTL, an hour here. A check it
   did not answer is asked again at once, whatever the TTL. *)
let test_only_an_answer_is_reused () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "3600" @@ fun () ->
  let failure mode state =
    match Keeper_sandbox_remote.check_preflight state with
    | Error failure -> failure
    | Ok () -> fail (mode ^ ": the preflight passed")
  in
  List.iter
    (fun (mode, prefix, answered) ->
      let base_path = temp_dir () in
      let ssh_bin, count_path = make_stub ~dir:base_path ~mode in
      let state = make_state ~base_path ~ssh_bin in
      Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
      let first = failure mode state in
      let asked = invocation_count count_path in
      check bool (mode ^ ": the text names the step") true
        (contains_prefix prefix
           (Error (Keeper_sandbox_remote.preflight_failure_text first)));
      check bool (mode ^ ": the endpoint answered") answered
        (match first with
         | Keeper_sandbox_remote.Preflight_refused _ -> true
         | Keeper_sandbox_remote.Preflight_unanswered _
         | Keeper_sandbox_remote.Preflight_other_build _ -> false);
      check bool (mode ^ ": the lane does not count as answering without one") true
        (answered
         ||
         match Keeper_sandbox_remote.lane_standing ~base_path ~keeper_name:"keeper-a" with
         | Some (Keeper_sandbox_remote.Lane_failed _) -> true
         | Some
             ( Keeper_sandbox_remote.Lane_answering _
             | Keeper_sandbox_remote.Lane_other_build _ )
         | None -> false);
      ignore (failure mode state);
      check bool (mode ^ ": the next caller is told without asking") answered
        (invocation_count count_path = asked))
    [ "unreachable", "remote_ssh_endpoint_unreachable:", false
    ; "login-refused", "remote_ssh_endpoint_unreachable:", false
    ; "cut", "remote_ssh_preflight_unavailable:", false
    ; "command-timeout", "remote_ssh_preflight_unavailable:", false
    ; "shim-missing", "remote_ssh_endpoint_unreachable:", true
    ; "skew", "remote_shim_version_skew:", true
    ; "no-box", "remote_ssh_effect_box_missing:", true
    ; "shim-refused", "remote_ssh_preflight_unavailable:", true
    ; "rg-missing", "remote_ripgrep_unavailable:", true
    ; "disk-low", "remote_ssh_disk_low:", true
    ]
;;

(* This server failing to start ssh is not the endpoint's answer either, though
   both read as exit 127. *)
let test_a_client_that_did_not_start_is_asked_again () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "3600" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"ok" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  Unix.rename ssh_bin (ssh_bin ^ ".away");
  (match Keeper_sandbox_remote.check_preflight state with
   | Error (Keeper_sandbox_remote.Preflight_unanswered _) -> ()
   | Error
       ( Keeper_sandbox_remote.Preflight_refused text
       | Keeper_sandbox_remote.Preflight_other_build text ) -> fail ("an answer: " ^ text)
   | Ok () -> fail "there was no client to run");
  Unix.rename (ssh_bin ^ ".away") ssh_bin;
  check (result unit string) "the next caller asks" (Ok ()) (check_preflight state)
;;

(* Neither is this server ending a client that said nothing in time. *)
let test_a_probe_that_ran_out_of_time_got_no_answer () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"silent" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  Masc_test_deps.with_saved_value Env_config_sandbox.Runtime.answer_timeout_sec_env "1"
  @@ fun () ->
  match Keeper_sandbox_remote.check_preflight state with
  | Error (Keeper_sandbox_remote.Preflight_unanswered _) -> ()
  | Error
      ( Keeper_sandbox_remote.Preflight_refused text
      | Keeper_sandbox_remote.Preflight_other_build text ) -> fail ("an answer: " ^ text)
  | Ok () -> fail "the endpoint said nothing"
;;

(* A shim without the Effect box answers its probe, so the probe alone leaves
   the lane answering. No command runs on it, and the lane says so in the
   words the caller got. The status a Keeper reads next has to say that no
   command left this server, or the Keeper looks for effects there are none of. *)
let test_a_shim_without_the_box_fails_the_lane () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"no-box" in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  match check_preflight state with
  | Ok () -> fail "the shim has no box"
  | Error refusal ->
    (match Keeper_sandbox_remote.lane_standing ~base_path ~keeper_name:"keeper-a" with
     | Some (Keeper_sandbox_remote.Lane_failed { detail; _ }) ->
       check string "the lane's reason" refusal detail
     | Some (Keeper_sandbox_remote.Lane_answering _) ->
       fail "the lane reads as answering while it takes no command"
     | Some (Keeper_sandbox_remote.Lane_other_build _) -> fail "an SSH machine has no guest"
     | None -> fail "the check left no standing");
    check string "the status says nothing was sent" "not_sent"
      (Keeper_tool_lane_status.json_of_report (Keeper_sandbox_remote.report state)
       |> Yojson.Safe.Util.member "last_dispatch"
       |> Yojson.Safe.Util.member "failure"
       |> Yojson.Safe.Util.to_string)
;;

(* The Keeper's answer carries which of the two it was. *)
let test_execute_target_says_whether_the_endpoint_answered () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "keeper-a" ]) with
    | Error error -> fail error
    | Ok meta ->
      { meta with
        Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
      }
  in
  List.iter
    (fun (mode, said) ->
      let base_path = temp_dir () in
      let ssh_bin, _ = make_stub ~dir:base_path ~mode in
      Ssh_stand_in.save_keys ~base_path endpoint;
      match
        Keeper_sandbox_shell_ir_target.ssh_target ~endpoint ~base_path ~meta ~timeout_sec:2.0
          ~ssh_bin ()
      with
      | Ok _ -> fail (mode ^ ": the target was ready")
      | Error { fields; _ } ->
        check (option string) mode (Some said)
          (match List.assoc_opt "preflight" fields with
           | Some (`String said) -> Some said
           | Some _ | None -> None))
    [ "unreachable", "unanswered"; "disk-low", "refused" ]
;;

(* #52292: a probe that failed once is what the endpoint answered then. The
   next Execute does not read it. Once the endpoint is back, that Execute's
   preflight asks again, the call runs, and the lane status stops pointing at
   the operator. *)
let test_a_failed_probe_does_not_hold_the_next_execute () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "60" @@ fun () ->
  let base_path = temp_dir () in
  let ssh_bin, mode_path = make_switchable_stub ~dir:base_path in
  let state = make_state ~base_path ~ssh_bin in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  (* What an Execute on an OpenSSH endpoint runs: the preflight
     ([Keeper_sandbox_remote_lane.ready]), then the call. *)
  let execute () =
    match check_preflight state with
    | Error _ as refused -> refused
    | Ok () ->
      (match
         Masc_exec.Sandbox_target.status_tuple
           (Keeper_sandbox_remote.runner ~timeout_sec:5.0 state
              ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
              ~argv:[ "test"; "-d"; "." ] ~env:[||] ~cwd:None)
       with
       | Unix.WEXITED 0, _, _ -> Ok ()
       | (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _), _, stderr -> Error stderr)
  in
  let member = Yojson.Safe.Util.member in
  let lane_status () =
    Keeper_tool_lane_status.json_of_report (Keeper_sandbox_remote.report state)
  in
  let probe_state status = member "state" (member "probe" status) in
  write_file mode_path "unreachable";
  check bool "an Execute while the endpoint is down is refused" true
    (contains_prefix "remote_ssh_endpoint_unreachable:" (execute ()));
  let down = lane_status () in
  check bool "the lane status reads the failed probe" true
    (probe_state down = `String "failed");
  check bool "with guidance for it" true
    (match member "operator_action" down with `String _ -> true | _ -> false);
  write_file mode_path "current";
  check (result unit string) "the next Execute asks again and runs" (Ok ()) (execute ());
  let up = lane_status () in
  check bool "its probe replaced the failure" true (probe_state up = `String "answered");
  check bool "and the lane status asks nothing of the operator" true
    (member "operator_action" up = `Null)
;;

let test_absent_github_login_is_not_a_blocker () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
  List.iter (fun mode ->
    let base_path = temp_dir () in
    let ssh_bin, _ = make_stub ~dir:base_path ~mode in
    let state = make_state ~base_path ~ssh_bin in
    check (result unit string) ("admit an endpoint without a login: " ^ mode) (Ok ())
      (Keeper_sandbox_remote.check_admission_preflight state))
    ["gh-unconfigured"; "gh-after-logout"]
;;

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--preflight-stub"
  then stub_main ()
  else
    run "keeper_ssh_preflight"
      [ ( "preflight"
        , [ test_case "ready TTL + force" `Quick test_ready_ttl_and_force
          ; test_case "parallel cache misses share a pass" `Quick
              test_parallel_cache_misses_share_a_pass
          ; test_case "waiters share a pass without an answer" `Quick
              test_waiters_share_a_pass_without_an_answer
          ; test_case "forced waiters need a new pass" `Quick
              test_forced_waiters_need_a_new_pass
          ; test_case "invalidation detaches a pending pass" `Quick
              test_invalidation_detaches_a_pending_pass
          ; test_case "disabled cache keeps checks independent" `Quick
              test_disabled_cache_keeps_checks_independent
          ; test_case "cancelled waiter leaves the pass running" `Quick
              test_cancelled_waiter_leaves_the_pass_running
          ; test_case "reconfigured endpoint has independent readiness" `Quick
              test_reconfigured_endpoint_does_not_inherit_readiness
          ; test_case "tenants keep readiness and workspaces separate" `Quick
              test_tenants_keep_readiness_and_workspaces_separate
          ; test_case "zero TTL rechecks" `Quick test_zero_ttl_rechecks
          ; test_case "named workspace failures during admission" `Quick test_named_failures
          ; test_case "GitHub refusal is scoped to admission" `Quick
              test_github_refusal_is_scoped_to_admission
          ; test_case "absent GitHub login" `Quick
              test_absent_github_login_is_not_a_blocker
          ; test_case "read-only passes a host under the floor" `Quick
              test_read_only_passes_a_host_under_the_floor
          ; test_case "read-only keeps every other step" `Quick
              test_read_only_keeps_every_other_step
          ; test_case "one pass serves both accesses" `Quick
              test_one_pass_serves_both_accesses
          ; test_case "reader keeps a ready pass longer than a writer" `Quick
              test_reader_keeps_a_ready_pass_longer_than_a_writer
          ; test_case "refused reader is asked again after the refusal TTL" `Quick
              test_refused_reader_is_asked_again_after_the_refusal_ttl
          ; test_case "only an answer is reused" `Quick test_only_an_answer_is_reused
          ; test_case "a client that did not start is asked again" `Quick
              test_a_client_that_did_not_start_is_asked_again
          ; test_case "a probe that ran out of time got no answer" `Quick
              test_a_probe_that_ran_out_of_time_got_no_answer
          ; test_case "a shim without the box fails the lane" `Quick
              test_a_shim_without_the_box_fails_the_lane
          ; test_case "the Execute target says whether the endpoint answered" `Quick
              test_execute_target_says_whether_the_endpoint_answered
          ; test_case "a failed probe does not hold the next Execute" `Quick
              test_a_failed_probe_does_not_hold_the_next_execute
          ] )
      ]
