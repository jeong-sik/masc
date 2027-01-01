(* The [container exec] transport of the remote lane.

   A stub stands in for the [container] CLI: it records the argv it was
   given, reads the framed request off stdin, and answers by mode with the
   same trailer the shim writes. The runner must not be able to tell the two
   transports apart except through the argv it spawns and the error codes it
   mints. *)

open Alcotest
open Masc

let binary_fixture () =
  let chunk = "/masc-work/keeper-a/payload\000\255" in
  let capture_limit = Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes in
  "RIFF" ^ String.concat "" (List.init (capture_limit / String.length chunk + 1) (fun _ -> chunk))

(* A guest command that prints paths under the Keeper's guest root. *)
let guest_paths_stdout = "/masc-work/keeper-a/src\n"
let guest_paths_stderr = "error: /masc-work/keeper-a/src/main.ml:3\n"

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
      if got = 0 then failwith "container stub: truncated frame" else loop (offset + got)
  in
  loop 0;
  Bytes.unsafe_to_string bytes
;;

let save path content =
  let oc = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out oc) (fun () -> output_string oc content)
;;

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in ic)
    (fun () -> really_input_string ic (in_channel_length ic))
;;

let large_observations () = List.init 40000 (fun _ -> 41)
let rs_payload () = "guest\x1e" ^ String.make 70000 'p' ^ "\x1eend"
let large_refusal () =
  String.make (Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes + 1) 'x'

let stub_main () =
  let frame_path = Sys.argv.(2) in
  let mode = Sys.argv.(3) in
  let args = Array.to_list (Array.sub Sys.argv 4 (Array.length Sys.argv - 4)) in
  save (frame_path ^ ".argv") (String.concat "\n" args);
  (* The CLI's own failure: nothing was exec'd, so no frame is consumed and
     no trailer is written. Observed live on container 1.3.1 for a missing
     guest: exit 1, "Error: get failed: container <name> not found". *)
  if String.equal mode "cli-not-found"
  then (
    write_all Unix.stderr "Error: get failed: container masc-keeper-vm-keeper-a not found\n";
    exit 1);
  (* [--probe] takes no frame: the shim answers its identity on stdout and
     exits. The two probe modes differ only in what the shim says it can
     build, which is the one fact the observe stage reads. *)
  if List.mem "--probe" args
  then (
    (* "probe-plain" and "probe-v2" are shims from before the Effect box. *)
    let box =
      if List.mem mode [ "probe-plain"; "probe-v2" ] then []
      else [ Exec_ssh_protocol.effect_box_capability ]
    in
    let capabilities =
      if List.mem mode ["accept-large-observe"; "accept-large-refusal"] then
        [Exec_ssh_protocol.interactive_stdin_capability;
         Exec_ssh_protocol.request_acceptance_capability]
      else if String.equal mode "probe-observe" then [ Exec_ssh_protocol.observe_capability ]
      else if String.starts_with ~prefix:"accept-" mode
      then [ Exec_ssh_protocol.request_acceptance_capability ]
      else []
    in
    (* "probe-v2" stands in for a shim one release behind: it speaks the
       previous major and has no box. Every other mode answers the current
       major, so the runner frames v3 as before. *)
    let major =
      if String.equal mode "probe-v2"
      then Exec_ssh_protocol.protocol_version - 1
      else Exec_ssh_protocol.protocol_version
    in
    write_all Unix.stdout
      (Exec_ssh_protocol.render_probe
         { name = "masc-exec-shim"
           ; version = string_of_int major ^ ".0.0"
           ; capabilities = capabilities @ box
           ; release = None
           ; source_identity = None
           ; boot_id = None
           } ^ "\n");
    exit 0);
  let header = read_exact Unix.stdin 8 in
  let body_len = Bytes.get_int64_be (Bytes.unsafe_of_string header) 0 |> Int64.to_int in
  let frame = header ^ read_exact Unix.stdin body_len in
  save frame_path frame;
  (* The trailer answers in the request's own major, as the shim does. *)
  let request =
    match Exec_ssh_protocol.decode_request frame with
    | Ok (request, _) -> request
    | Error error -> failwith ("container stub could not read the frame: " ^ error)
  in
  let v = request.Exec_ssh_protocol.v in
  let trailer ?exit ?signal ?(timed_out = false) ?shim_error () =
    Exec_ssh_protocol.render_trailer
      { v; exit; signal; timed_out; shim_error; observed_syscalls = [] }
  in
  (* The "accept-" modes advertise the acceptance frame in their probe and
     write it only when the request asked, as the shim does. *)
  let acceptance =
    if request.Exec_ssh_protocol.acceptance_frame
    then Exec_ssh_protocol.render_acceptance_frame v
    else ""
  in
  let half s = String.sub s 0 (String.length s / 2) in
  let after_half s = String.sub s (String.length s / 2) (String.length s - String.length s / 2) in
  match mode with
  | "accept-large-observe" | "accept-large-refusal" ->
    let refused = String.equal mode "accept-large-refusal" in
    let execution_receipt : Exec_ssh_protocol.execution_receipt =
      {mode=request.mode;boundary=(if refused then Refused else Sandbox_applied)} in
    let result = Exec_ssh_protocol.render_trailer ~execution_receipt
        {v;exit=(if refused then None else Some 3);signal=None;timed_out=false;
         shim_error=(if refused then Some (large_refusal ()) else None);
         observed_syscalls=large_observations ()} in
    write_all Unix.stderr (acceptance ^ rs_payload ());
    (* Split real rendered control bytes across transport writes. *)
    let rec write offset =
      if offset < String.length result then (
        let length = min 4093 (String.length result - offset) in
        write_all Unix.stderr (String.sub result offset length);
        write (offset + length)) in
    write 0;
    exit (if refused then 1 else 0)
  | "accept-ok" ->
    write_all Unix.stdout "guest-out";
    write_all Unix.stderr (acceptance ^ "guest-err" ^ trailer ~exit:3 ());
    exit 0
  | "accept-split" ->
    (* The frame arrives in two reads, with a pause between them. *)
    write_all Unix.stderr (half acceptance);
    Unix.sleepf 0.3;
    write_all Unix.stderr (after_half acceptance ^ "guest-err" ^ trailer ~exit:3 ());
    exit 0
  | "accept-die" ->
    (* Accepted, then the wire died with no trailer. *)
    write_all Unix.stderr acceptance;
    exit 1
  | "accept-partial" ->
    write_all Unix.stderr (half acceptance);
    exit 1
  | "accept-preamble" ->
    (* The transport prints a line of its own before the shim runs. *)
    write_all Unix.stderr ("Warning: transport line\n" ^ acceptance ^ "guest-err" ^ trailer ~exit:3 ());
    exit 0
  | "accept-long-preamble" ->
    (* A transport line longer than the frame bound, then the frame. *)
    write_all Unix.stderr
      (String.make (Exec_ssh_protocol.acceptance_frame_max_bytes + 10) 'w' ^ "\n"
       ^ acceptance ^ "guest-err" ^ trailer ~exit:3 ());
    exit 0
  | "accept-silent" -> exit 1
  | "accept-rs-payload" ->
    write_all Unix.stderr ("\x1e{\"not\":\"a frame\"}\x1eguest-err" ^ trailer ~exit:3 ());
    exit 0
  | "die" -> exit 1
  | "guest-paths" ->
    write_all Unix.stdout guest_paths_stdout;
    write_all Unix.stderr (guest_paths_stderr ^ trailer ~exit:0 ());
    exit 0
  | "binary" ->
    write_all Unix.stdout (binary_fixture ());
    write_all Unix.stderr (trailer ~exit:0 ());
    exit 0
  | "timeout-receipt" ->
    let execution_receipt : Exec_ssh_protocol.execution_receipt =
      { mode = request.mode; boundary = Sandbox_applied } in
    write_all Unix.stderr
      (Exec_ssh_protocol.render_trailer ~execution_receipt
         { v; exit = None; signal = Some 15; timed_out = true; shim_error = None
         ; observed_syscalls = [] });
    exit 0
  | "receipt" ->
    let code = match request.mode with
      | Exec_ssh_protocol.Observe -> 0
      | Effect | Terminal -> 7
      | Guest_local -> 3 in
    let execution_receipt : Exec_ssh_protocol.execution_receipt =
      { mode = request.mode; boundary = Sandbox_applied } in
    write_all Unix.stderr
      (Exec_ssh_protocol.render_trailer ~execution_receipt
         { v; exit = Some code; signal = None; timed_out = false; shim_error = None
         ; observed_syscalls = [] });
    exit 0
  | "bad-receipt" ->
    write_all Unix.stderr
      ("\x1e" ^ Yojson.Safe.to_string
         (`Assoc ["masc_exec_result", `Assoc
           ["v", `Int (Exec_ssh_protocol.int_of_major v); "exit", `Int 3;
            "signal", `Null; "timed_out", `Bool false; "shim_error", `Null;
            "execution_receipt", `Null]]) ^ "\x1e");
    exit 0
  | "exit3" | "probe-observe" | "probe-plain" | "probe-v2" ->
    write_all Unix.stdout "guest-out";
    write_all Unix.stderr ("guest-err" ^ trailer ~exit:3 ());
    exit 0
  | "shim-error" ->
    write_all Unix.stderr
      (trailer ~shim_error:"remote_ssh_path_jail_violation: outside root" ());
    exit 1
  | "shim-error-invalid" ->
    write_all Unix.stderr
      ("\x1e" ^ Yojson.Safe.to_string
         (`Assoc ["masc_exec_result", `Assoc
           ["v", `Int (Exec_ssh_protocol.int_of_major v); "exit", `Null;
            "signal", `Null; "timed_out", `Bool false;
            "shim_error", `String "fixture refusal"; "execution_receipt", `Null]]) ^ "\x1e");
    exit 1
  | "shim-error-receipt" ->
    let execution_receipt : Exec_ssh_protocol.execution_receipt =
      { mode = request.mode; boundary = Refused } in
    write_all Unix.stderr
      (Exec_ssh_protocol.render_trailer ~execution_receipt
         { v; exit = None; signal = None; timed_out = false
         ; shim_error = Some "fixture refusal"; observed_syscalls = [] });
    exit 1
  | "malformed" ->
    write_all Unix.stderr "guest-err\x1ebad\x1e";
    exit 0
  | "hold-until-eof" ->
    (* A transport that stays up until its input closes, as ssh does while
       the remote command runs. The pid is published whole, by rename. *)
    let pid_path = frame_path ^ ".pid" in
    save (pid_path ^ ".partial") (string_of_int (Unix.getpid ()));
    Sys.rename (pid_path ^ ".partial") pid_path;
    let byte = Bytes.create 1 in
    let rec until_eof () = if Unix.read Unix.stdin byte 0 1 > 0 then until_eof () in
    until_eof ();
    exit 0
  | other -> failwith ("unknown container stub mode: " ^ other)
;;

let shell_quote s = "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

let temp_dir () =
  let path = Filename.temp_file "masc-remote-guest-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path
;;

let make_stub ~dir ~mode =
  let frame_path = Filename.concat dir ("frame-" ^ mode) in
  let script_path = Filename.concat dir ("container-" ^ mode) in
  save script_path
    (Printf.sprintf "#!/bin/sh\nexec %s --container-stub %s %s \"$@\"\n"
       (shell_quote Sys.executable_name)
       (shell_quote frame_path)
       (shell_quote mode));
  Unix.chmod script_path 0o755;
  script_path, frame_path
;;

let with_eio_env f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () -> f env)
;;

let with_eio f = with_eio_env (fun _ -> f ())
;;

(* An SSH endpoint is reached only while the server runs. *)
let with_ssh_server f =
  with_eio (fun () -> Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw f))
;;

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value previous ~default:""))
    f
;;

let guest_name = "masc-keeper-vm-keeper-a"
let shim_path = "/opt/masc-exec-shim/masc-exec-shim"
let shim_config_path = "/opt/masc-exec-shim/masc-exec-shim.conf"
let remote_root = "/masc-work"
let gh_config_dir = "/masc-runtime/.masc/keepers/keeper-a/github-cli"

(* The prefix is built by the declaring microVM runtime and handed over whole
   ({!Keeper_sandbox_microvm.shim_exec_prefix_for}), so the fixture spells out
   what nerdctl's runtime produces rather than letting this file re-derive it. *)
let exec_prefix ~cli =
  [ cli; "exec"; "-i"; "--user"; "501:20"; "-w"; remote_root
  ; "--env"; "HOME=" ^ Masc.Keeper_microvm_backend.scratch_guest_root
  ; "--env"; "MASC_EXEC_SHIM_CONFIG=" ^ shim_config_path; guest_name ]
;;

let guest ~cli ?probe_prefix () : Keeper_sandbox_remote.container_exec =
  { prefix = exec_prefix ~cli; probe_prefix; container_name = guest_name; shim_path }
;;

let keeper_state ~base_path ~cli keeper_name =
  Keeper_sandbox_remote.of_container_exec ~base_path ~keeper_name
    ~remote_root ~gh_config_dir ~injected_env:[] ~env_allowlist:[ "LANG" ]
    ~connect_timeout_sec:1 ~max_concurrent_sessions:2 (guest ~cli ())
;;

let make_state ~base_path ~cli = keeper_state ~base_path ~cli "keeper-a"

let make_docker_state ~base_path ~cli =
  Keeper_sandbox_remote.of_docker_exec ~base_path ~keeper_name:"keeper-a"
    ~remote_root ~gh_config_dir ~injected_env:[] ~env_allowlist:[ "LANG" ]
    ~connect_timeout_sec:1 ~max_concurrent_sessions:2 (guest ~cli ())
;;

let contains needle haystack =
  let n = String.length needle and h = String.length haystack in
  let rec go i = i + n <= h && (String.sub haystack i n = needle || go (i + 1)) in
  go 0
;;

let status_testable =
  testable
    (fun fmt -> function
      | Unix.WEXITED code -> Format.fprintf fmt "exit %d" code
      | Unix.WSIGNALED signal -> Format.fprintf fmt "signal %d" signal
      | Unix.WSTOPPED signal -> Format.fprintf fmt "stopped %d" signal)
    ( = )
;;

(* The request and probe argvs of a guest a local process carries. *)
let process_argvs state =
  match Keeper_sandbox_remote.carrier state with
  | Keeper_sandbox_remote.Local_process { request; probe } -> request, probe
  | Keeper_sandbox_remote.Ssh_client _ | Keeper_sandbox_remote.Guest_agent _ ->
    fail "this guest is carried by a local process"
;;

let test_transport_and_probe_argv () =
  let state = make_state ~base_path:"/workspace" ~cli:"nerdctl" in
  let prefix = exec_prefix ~cli:"nerdctl" in
  (* The other tests here drive a stub CLI, so the fixture has to stay
     parameterised by executable. This one is about the argv, so it first
     pins the fixture against the builder that actually runs: without this
     the two can drift and every assertion below would keep passing against
     a prefix production no longer produces. *)
  (match
     Keeper_sandbox_microvm.shim_exec_prefix_for
       Keeper_microvm_backend.Nerdctl_kata_exec
       ~container_name:guest_name
       ~uid:501
       ~gid:20
       ~remote_root
       ~shim_config_path
   with
   | Error detail -> fail ("the declaring runtime refused its own prefix: " ^ detail)
   | Ok built ->
     check (list string) "the fixture is what the production builder emits" built prefix);
  let request, probe = process_argvs state in
  check (list string) "exec argv delivers the frame to the shim" (prefix @ [ shim_path ]) request;
  check (list string) "probe is its own argv element" (prefix @ [ shim_path; "--probe" ]) probe;
  check string "endpoint name is the guest" guest_name (Keeper_sandbox_remote.name state);
  check string "keeper root on the volume" "/masc-work/keeper-a"
    (Keeper_sandbox_remote.workspace_root state);
  check string "lane prefix" "microvm_remote"
    (Keeper_sandbox_remote.lane_prefix (Keeper_sandbox_remote.transport state))
;;

let test_container_exec_probe_argv_prefers_probe_prefix () =
  let prefix = [ "container"; "exec"; "-i"; "guest" ] in
  let probe_prefix = [ "container"; "exec"; "guest" ] in
  let custom_guest : Keeper_sandbox_remote.container_exec =
    { prefix; probe_prefix = Some probe_prefix; container_name = guest_name; shim_path }
  in
  let state =
    Keeper_sandbox_remote.of_container_exec ~base_path:"/workspace" ~keeper_name:"keeper-a"
      ~remote_root ~gh_config_dir ~injected_env:[] ~env_allowlist:[ "LANG" ]
      ~connect_timeout_sec:1 ~max_concurrent_sessions:2 custom_guest
  in
  let request, probe = process_argvs state in
  check (list string) "transport argv uses prefix" (prefix @ [ shim_path ]) request;
  check (list string) "probe argv uses probe_prefix without -i"
    (probe_prefix @ [ shim_path; "--probe" ])
    probe
;;

let build_box : Exec_ssh_endpoint.t =
  { name = "build-box"; host = "build.example"; user = "masc"; port = 22
  ; identity_file = ".masc/ssh/build-box.key"
  ; known_hosts_file = ".masc/ssh/known_hosts.d/build-box"
  ; remote_root = "/srv/masc/playground"; connect_timeout_sec = 1
  ; max_concurrent_sessions = 1; env_allowlist = []; channel = Exec_ssh_endpoint.Shell; tenant = None; private_home = false
  ; allowed_paths = [] }
;;

(* The stub as the shim of an SSH endpoint. *)
let openssh_stub ~dir ~mode endpoint : Keeper_sandbox_remote.openssh * string =
  let cli, frame_path = make_stub ~dir ~mode in
  let ssh_bin =
    Ssh_stand_in.install ~dir
      ~shim:(Printf.sprintf "#!/bin/sh\nexec %s \"$@\"\n" (shell_quote cli)) ()
  in
  let identity_file = Filename.concat dir "key" in
  let known_hosts_file = Filename.concat dir "hosts" in
  List.iter Ssh_stand_in.save_key [ identity_file; known_hosts_file ];
  { endpoint; workspace_keeper = None; ssh_bin; identity_file; known_hosts_file }, frame_path
;;

let test_pool_follows_the_principal () =
  let base_path = temp_dir () in
  let endpoint = { build_box with remote_root = "/masc-work"
    ; channel = Firecracker_pool { default_for_new_keepers = true; internet = false } } in
  let create keeper_name = Keeper_sandbox_ssh.create ~base_path ~keeper_name ~endpoint () in
  let route keeper =
    match create keeper with
    | Error error -> fail error
    | Ok state ->
      check string "private directory" ("/masc-work/" ^ keeper)
        (Keeper_sandbox_remote.workspace_root state);
      (match Keeper_sandbox_remote.carrier state with
       | Ssh_client { openssh; request } ->
         check string "bound run" ("masc-workspace " ^ keeper ^ " run") (List.hd (List.rev request));
         openssh
       | Local_process _ | Guest_agent _ -> fail "missing SSH channel")
  in
  let a = route "keeper-a" and b = route "keeper-b" in
  check bool "different SSH connection identities" true (a <> b);
  check bool "stable connection for the same owner" true (a = route "keeper-a");
  check bool "unsafe principal refused" true (Result.is_error (create "name extra"))
;;

(* The OpenSSH command stays one shell word, because sshd hands the remote
   command to a shell. *)
let test_openssh_command_stays_one_word () =
  let base_path = temp_dir () in
  match Keeper_sandbox_ssh.create ~base_path ~keeper_name:"keeper-a" ~endpoint:build_box () with
  | Error error -> fail error
  | Ok state ->
    check string "workspace root" "/srv/masc/playground/keeper-a"
      (Keeper_sandbox_remote.workspace_root state);
    check string "Keeper control root" "/srv/masc/playground/keeper-a"
      (Keeper_sandbox_remote.keeper_control_root state);
    (match Keeper_sandbox_remote.carrier state with
     | Keeper_sandbox_remote.Ssh_client { request; _ } ->
       (match List.rev request with
        | (_ : string) :: before_it :: _ ->
          check string "one word follows the destination" "masc@build.example" before_it
        | [ _ ] | [] -> fail "the request has no command")
     | Keeper_sandbox_remote.Local_process _ | Keeper_sandbox_remote.Guest_agent _ ->
       fail "ssh carries an OpenSSH endpoint");
    check string "lane prefix" "remote_ssh"
      (Keeper_sandbox_remote.lane_prefix (Keeper_sandbox_remote.transport state))
;;

(* This test build's source, which the server compares a shim's with, and one
   this build is not: no git object name is all one digit. *)
let this_source =
  match Source_identity.current with
  | Some identity -> identity
  | None -> failwith "this test build has no source identity"
;;

let source_of digit = { this_source with Source_identity.commit = String.make 40 digit }

(* A shim that is not this server's is repaired where the transport keeps it:
   on the remote host for OpenSSH, in this host's shim directory for a microVM
   guest, in the container for Docker. One sentence for all three told the
   operator of a microVM to run the SSH bootstrap. *)
let test_the_outdated_shim_repair_is_the_transports () =
  let base_path = temp_dir () in
  let bootstrap = "masc-exec-ssh-bootstrap" in
  let host_shim =
    Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path) "masc-exec-shim"
  in
  let names transport parts repair =
    List.iter (fun part -> check bool (transport ^ ": " ^ part) true (contains part repair)) parts
  in
  (match Keeper_sandbox_ssh.create ~base_path ~keeper_name:"keeper-a" ~endpoint:build_box () with
   | Error error -> fail error
   | Ok state ->
     names "OpenSSH: the bootstrap for this endpoint, and this host's own shim"
       [ bootstrap ^ " --endpoint build-box"; host_shim ]
       (Keeper_sandbox_remote.outdated_shim_repair state));
  let microvm =
    Keeper_sandbox_remote.outdated_shim_repair (make_state ~base_path ~cli:"container")
  in
  names "microVM: the host's copy and the hash beside it" [ host_shim; ".sha256" ] microvm;
  check bool "microVM: not the SSH bootstrap" false (contains bootstrap microvm);
  names "Docker: the path the server execs in that container" [ guest_name; shim_path ]
    (Keeper_sandbox_remote.outdated_shim_repair (make_docker_state ~base_path ~cli:"docker"))
;;

let run_request runner ?(env = [| "LANG=C" |]) ?(cwd = None) () =
  Masc_exec.Sandbox_target.status_tuple
    (runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:(Some "in")
       ~argv:[ "/usr/bin/printf"; "hello" ] ~env ~cwd)
;;

let test_binary_stdout_is_complete_and_not_rewritten () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"binary" in
  let state = make_state ~base_path ~cli in
  let runner = Keeper_sandbox_remote.runner ~stdout_mode:Keeper_sandbox_remote.Binary_bytes ~timeout_sec:10. state in
  let status, stdout, _ = run_request runner ~cwd:None () in
  check status_testable "binary exit" (Unix.WEXITED 0) status;
  let expected = binary_fixture () in
  check int "complete length" (String.length expected) (String.length stdout);
  check string "exact binary SHA" (Agent_core_sha256.hex expected)
    (Agent_core_sha256.hex stdout);
  check string "remote path bytes unchanged" expected stdout

(* The Keeper reads its own namespace in its output, as in its cwd: a guest
   path a command prints is one its next command can use. Captured and
   streamed text both carry the guest's bytes. *)
let test_text_output_keeps_guest_paths () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"guest-paths" in
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:10. (make_state ~base_path ~cli) in
  let streamed_stdout = Buffer.create 64 in
  let streamed_stderr = Buffer.create 64 in
  let status, stdout, stderr =
    Masc_exec.Sandbox_target.status_tuple
      (runner
         ~on_stdout_chunk:(Some (Buffer.add_string streamed_stdout))
         ~on_stderr_chunk:(Some (Buffer.add_string streamed_stderr))
         ~stdin_content:(Some "in") ~argv:[ "/bin/pwd" ] ~env:[| "LANG=C" |] ~cwd:None)
  in
  check status_testable "exit" (Unix.WEXITED 0) status;
  check string "captured stdout keeps the guest path" guest_paths_stdout stdout;
  check string "streamed stdout keeps the guest path" guest_paths_stdout
    (Buffer.contents streamed_stdout);
  check string "captured stderr keeps the guest path" guest_paths_stderr stderr;
  check string "streamed stderr keeps the guest path" guest_paths_stderr
    (Buffer.contents streamed_stderr)
;;

let test_frame_exit_and_injected_env () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let state = make_state ~base_path ~cli in
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:2.0 state in
  let status, stdout, stderr =
    run_request runner
      ~cwd:(Some (Filename.concat base_path ".masc/playground/keeper-a/src")) ()
  in
  check status_testable "payload exit from trailer" (Unix.WEXITED 3) status;
  check string "stdout" "guest-out" stdout;
  check string "stderr trailer stripped" "guest-err" stderr;
  check (list string) "spawned argv is the transport argv minus the CLI"
    (List.tl (fst (process_argvs state)))
    (String.split_on_char '\n' (read_file (frame_path ^ ".argv")));
  match Exec_ssh_protocol.decode_request (read_file frame_path) with
  | Error error -> fail error
  | Ok (request, stdin) ->
    check (list string) "request argv" [ "/usr/bin/printf"; "hello" ] request.argv;
    check string "host bookkeeping cwd lands on the volume" "/masc-work/keeper-a/src"
      request.cwd;
    check string "request root is the keeper workspace" "/masc-work/keeper-a"
      request.remote_root;
    check string "raw stdin" "in" stdin;
    check (list (pair string string))
      "identity env names the mounted snapshot and the keeper's commit names, \
       then allowlisted caller env"
      [ "GH_CONFIG_DIR", gh_config_dir
      ; "GIT_TERMINAL_PROMPT", "0"
      ; "GIT_AUTHOR_NAME", "keeper-a"
      ; "GIT_COMMITTER_NAME", "keeper-a"
      ; "LANG", "C"
      ]
      request.env
;;

(* An endpoint may allowlist the runner-owned names for callers. The caller's
   copy must still lose: the frame carries each name once, with the value the
   runtime chose for this Keeper. *)
let test_caller_cannot_replace_runner_owned_env () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let state =
    Keeper_sandbox_remote.of_container_exec ~base_path ~keeper_name:"keeper-a"
      ~remote_root ~gh_config_dir ~injected_env:[]
      ~env_allowlist:
        [ "LANG"; "GIT_AUTHOR_NAME"; "GIT_COMMITTER_NAME"; "GH_CONFIG_DIR" ]
      ~connect_timeout_sec:1 ~max_concurrent_sessions:2 (guest ~cli ())
  in
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:2.0 state in
  ignore
    (run_request runner ~cwd:None
       ~env:
         [| "LANG=C"
          ; "GIT_AUTHOR_NAME=impostor"
          ; "GIT_COMMITTER_NAME=impostor"
          ; "GH_CONFIG_DIR=/impostor/gh"
         |]
       ()
     : Unix.process_status * string * string);
  match Exec_ssh_protocol.decode_request (read_file frame_path) with
  | Error error -> fail error
  | Ok (request, _) ->
    let values name =
      List.filter_map
        (fun (key, value) -> if String.equal key name then Some value else None)
        request.env
    in
    check (list string) "author is the keeper, once" [ "keeper-a" ]
      (values "GIT_AUTHOR_NAME");
    check (list string) "committer is the keeper, once" [ "keeper-a" ]
      (values "GIT_COMMITTER_NAME");
    check (list string) "GitHub config is the lane's, once" [ gh_config_dir ]
      (values "GH_CONFIG_DIR");
    check (list string) "ordinary allowlisted caller env still passes" [ "C" ]
      (values "LANG")
;;

let test_default_cwd_is_the_request_root () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let state = make_state ~base_path ~cli in
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:2.0 state in
  ignore (run_request runner ~cwd:None () : Unix.process_status * string * string);
  match Exec_ssh_protocol.decode_request (read_file frame_path) with
  | Error error -> fail error
  | Ok (request, _) ->
    check string "default cwd" "/masc-work/keeper-a" request.cwd;
    check string "same request root" request.cwd request.remote_root;
    let runner =
      Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe ~timeout_sec:2.0
        (make_docker_state ~base_path ~cli)
    in
    ignore (run_request runner ~cwd:None () : Unix.process_status * string * string);
    (match Exec_ssh_protocol.decode_request (read_file frame_path) with
     | Error error -> fail error
     | Ok (request, _) ->
       check string "Docker cwd stays at its resolved root" remote_root request.cwd;
       check string "Docker request root" request.cwd request.remote_root)
;;

let test_docker_relative_cwd_is_rejected () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"exit3" in
  let runner =
    Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe ~timeout_sec:2.0
      (make_docker_state ~base_path ~cli)
  in
  let status, _, stderr = run_request runner ~cwd:(Some "relative/path") () in
  check status_testable "request refused before dispatch" (Unix.WEXITED 1) status;
  check bool "names absolute-cwd contract" true
    (contains "docker_observe_cwd_requires_guest_absolute_path" stderr)
;;

(* ── the box ────────────────────────────────────────────────────────── *)

let decoded_mode frame_path =
  match Exec_ssh_protocol.decode_request (read_file frame_path) with
  | Error error -> fail error
  | Ok (request, _) -> Exec_ssh_protocol.mode_to_string request.mode
;;

(* The runner asks for the box in the request and nowhere else: same
   transport argv, same env, one more field. Omitted, it is Effect, so every
   caller that never heard of the box still runs what it ran. *)
let test_the_requested_mode_travels_in_the_frame () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let state = make_state ~base_path ~cli in
  let run mode =
    let runner = Keeper_sandbox_remote.runner ?mode ~timeout_sec:2.0 state in
    ignore (run_request runner ~cwd:None () : Unix.process_status * string * string);
    decoded_mode frame_path
  in
  check string "omitted is effect" "effect" (run None);
  check string "observe is asked for by name" "observe" (run (Some Exec_ssh_protocol.Observe))
;;

let test_microvm_guest_local_is_never_sent () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"probe-observe" in
  let endpoint = make_state ~base_path ~cli in
  let receipts = ref [] in
  let runner =
    Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Guest_local
      ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
      ~timeout_sec:2.0 endpoint
  in
  let status, _, stderr = run_request runner () in
  check status_testable "direct request is refused" (Unix.WEXITED 1) status;
  check string "the ownership reason survives" Keeper_sandbox_remote.microvm_guest_local_unavailable_reason stderr;
  check bool "no request or probe reached the CLI" false
    (Sys.file_exists frame_path || Sys.file_exists (frame_path ^ ".argv"));
  check bool "receipt says request was not sent" true
    (!receipts =
       [ Keeper_sandbox_remote.Execution_unavailable Keeper_sandbox_remote.Request_not_sent ]);
  let target_of_runner _ = Masc_exec.Sandbox_target.host () in
  (match
     Keeper_sandbox_shell_ir_target.observe_route_for_endpoint
       ~run:Keeper_types_profile_sandbox.Guest_local ~timeout_sec:2.0
       ~target_of_runner endpoint
   with
   | No_box reason ->
     check string "route retains the reason" Keeper_sandbox_remote.microvm_guest_local_unavailable_reason reason
   | Boxed _ -> fail "unverified microVM volume cannot use guest_local");
  check bool "route refused before probing the CLI" false (Sys.file_exists (frame_path ^ ".argv"));
  (match
     Keeper_sandbox_shell_ir_target.observe_route_for_endpoint
       ~run:Keeper_types_profile_sandbox.Observe ~timeout_sec:2.0
       ~target_of_runner endpoint
   with
   | Boxed { run = Keeper_types_profile_sandbox.Observe; _ } -> ()
   | Boxed { run = Keeper_types_profile_sandbox.Guest_local; _ }
   | No_box _ -> fail "the supported read-only Observe route was lost")
;;

let test_ssh_guest_local_still_requires_private_home () =
  with_ssh_server @@ fun () ->
  let base_path = temp_dir () in
  let openssh, frame_path = openssh_stub ~dir:base_path ~mode:"probe-observe" build_box in
  let endpoint private_home =
    Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name:"keeper-a"
      { openssh with endpoint = { build_box with private_home } }
  in
  let route state =
    Keeper_sandbox_shell_ir_target.observe_route_for_endpoint
      ~run:Keeper_types_profile_sandbox.Guest_local ~timeout_sec:2.0
      ~target_of_runner:(fun _ -> Masc_exec.Sandbox_target.host ()) state
  in
  (match route (endpoint false) with
   | No_box _ -> ()
   | Boxed _ -> fail "SSH without private_home must keep the judge");
  let private_endpoint = endpoint true in
  (match route private_endpoint with
   | Boxed { run = Keeper_types_profile_sandbox.Guest_local; _ } -> ()
   | Boxed { run = Keeper_types_profile_sandbox.Observe; _ }
   | No_box _ -> fail "SSH private_home with a capable shim must retain guest_local");
  let runner = Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Guest_local
    ~timeout_sec:2.0 private_endpoint in
  ignore (run_request runner ~env:[||] () : Unix.process_status * string * string);
  check string "SSH still sends guest_local" "guest_local" (decoded_mode frame_path)
;;

(* An observe box reads the whole account and returns what it reads without
   the judge. The Keepers of one endpoint share the account, so the box is
   for an account the operator has called this keeper's alone. *)
let test_ssh_observe_requires_private_home () =
  with_ssh_server @@ fun () ->
  let base_path = temp_dir () in
  let openssh, _ = openssh_stub ~dir:base_path ~mode:"probe-observe" build_box in
  let endpoint private_home =
    Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name:"keeper-a"
      { openssh with endpoint = { build_box with private_home } }
  in
  let route state =
    Keeper_sandbox_shell_ir_target.observe_route_for_endpoint
      ~run:Keeper_types_profile_sandbox.Observe ~timeout_sec:2.0
      ~target_of_runner:(fun _ -> Masc_exec.Sandbox_target.host ()) state
  in
  (match route (endpoint false) with
   | No_box reason ->
     check bool "the reason names the route and the endpoint" true
       (String.starts_with
          ~prefix:
            ("remote_ssh_observe_requires_private_home: the keeper asks observation_run = \
              \"observe\", but endpoint "
             ^ build_box.Exec_ssh_endpoint.name
             ^ " does not declare private_home = true")
          reason)
   | Boxed _ -> fail "SSH without private_home must not hand an observe box to a shared account");
  (match route (endpoint true) with
   | Boxed { run = Keeper_types_profile_sandbox.Observe; _ } -> ()
   | Boxed { run = Keeper_types_profile_sandbox.Guest_local; _ }
   | No_box _ -> fail "SSH private_home with a capable shim must keep observe")
;;

let test_guest_target_refuses_guest_local_before_runtime_acquisition () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let name = "unverified-guest-local" in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Error detail -> fail detail
    | Ok meta ->
      { meta with sandbox_profile = Keeper_types_profile_sandbox.Micro_vm
      ; microvm_backend = Some Keeper_microvm_backend.Apple_container
      ; sandbox_image = Some "base" }
  in
  Masc_test_deps.declare_fixture_keeper ~base_path
    ~sandbox_profile:(Some Keeper_types_profile_sandbox.Micro_vm) ~sandbox_image:"base" name;
  let toml_path = Config_dir_resolver.keeper_toml_path_for_base_path ~base_path name in
  save toml_path (read_file toml_path ^ "\nobservation_run = \"guest_local\"\n");
  Masc_test_deps.write_sandbox_image_catalog
    ~store:(Keeper_sandbox_image_catalog.Microvm Keeper_microvm_backend.Apple_container)
    ~base_path [ "base", "alpine:test" ];
  let cli_log = Filename.concat base_path "container-called" in
  let cli = Filename.concat base_path "container" in
  save cli (Printf.sprintf "#!/bin/sh\nprintf called >> %s\nexit 1\n" (Filename.quote cli_log));
  Unix.chmod cli 0o755;
  with_env "PATH" base_path @@ fun () ->
  let config = Workspace.default_config base_path in
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  Fun.protect ~finally:(fun () -> Keeper_sandbox_factory.cleanup factory) @@ fun () ->
  let binding = match Keeper_sandbox_factory.resolve factory ~cwd:base_path with
    | Runtime binding -> binding
    | No_factory | Remote_ssh_profile -> fail "expected a microVM runtime binding"
  in
  let dispatch =
    match Keeper_sandbox_shell_ir_target.guest_target ~binding ~meta ~cwd:base_path
            ~timeout_sec:2.0 ~base_path () with
    | Ok dispatch -> dispatch
    | Error error -> fail error.message
  in
  (match dispatch.observe_route () with
   | No_box reason ->
     check string "the ownership refusal precedes acquisition"
       Keeper_sandbox_remote.microvm_guest_local_unavailable_reason reason
   | Boxed _ -> fail "unverified guest_local was boxed");
  check bool "the isolated runtime CLI was not invoked" false (Sys.file_exists cli_log)
;;

(* A lane status read starts nothing. When the runtime observes the microVM
   guest as not running, the keeper's next Execute is what starts it, so the
   status names no operator action. When the guest cannot be observed (or is
   running and still unattached), starting it is not the repair and the
   operator action stays, as it does for an undeclared OpenSSH endpoint. *)
let test_unattached_lanes_name_who_acts_by_profile () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  let fixture_meta name =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Error detail -> fail detail
    | Ok meta -> meta
  in
  let field name json = Yojson.Safe.Util.member name json in
  let is_string = function `String _ -> true | _ -> false in
  let guest_name = "unprepared-guest" in
  Masc_test_deps.declare_fixture_keeper ~base_path
    ~sandbox_profile:(Some Keeper_types_profile_sandbox.Micro_vm) ~sandbox_image:"base" guest_name;
  let guest_meta =
    { (fixture_meta guest_name) with
      sandbox_profile = Keeper_types_profile_sandbox.Micro_vm
    ; microvm_backend = Some Keeper_microvm_backend.Apple_container
    ; sandbox_image = Some "base" }
  in
  let cli_log = Filename.concat base_path "container-called" in
  let cli = Filename.concat base_path "container" in
  (* Every subcommand but the guest listing fails, so no guest can be
     inspected, created, started or run; [listing_exit] decides whether the
     runtime can see that the guest is absent. *)
  let status ~listing_exit =
    save cli
      (Printf.sprintf
         "#!/bin/sh\nprintf '%%s\\n' \"$1\" >> %s\nif [ \"$1\" = list ]; then printf '[]'; exit %d; fi\nexit 1\n"
         (Filename.quote cli_log) listing_exit);
    Unix.chmod cli 0o755;
    with_env "PATH" base_path @@ fun () ->
    Keeper_tool_lane_status.handle ~config ~args:(`Assoc []) ~meta:guest_meta
  in
  let absent = status ~listing_exit:0 in
  check bool "an absent guest is unreachable" true (is_string (field "unreachable" absent));
  check bool "an absent guest asks nothing of the operator" true
    (field "operator_action" absent = `Null);
  check bool "an absent guest is described by a note" true (is_string (field "note" absent));
  let unobserved = status ~listing_exit:1 in
  check bool "an unobserved guest is unreachable" true
    (is_string (field "unreachable" unobserved));
  check bool "an unobserved guest keeps the operator action" true
    (is_string (field "operator_action" unobserved));
  check bool "an unobserved guest gets no start note" true (field "note" unobserved = `Null);
  let called =
    if Sys.file_exists cli_log
    then String.split_on_char '\n' (read_file cli_log) |> List.filter (fun line -> line <> "")
    else [] in
  check bool "the runtime was asked about the guest" true (List.mem "list" called);
  check bool "a status read only inspects and lists guests" true
    (List.for_all (fun subcommand -> subcommand = "inspect" || subcommand = "list") called);
  let ssh_name = "undeclared-endpoint" in
  Masc_test_deps.declare_fixture_keeper ~base_path
    ~sandbox_profile:(Some Keeper_types_profile_sandbox.Remote_ssh) ssh_name;
  let ssh_status =
    Keeper_tool_lane_status.handle ~config ~args:(`Assoc [])
      ~meta:
        { (fixture_meta ssh_name) with
          sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh }
  in
  check bool "an undeclared endpoint is unreachable" true
    (is_string (field "unreachable" ssh_status));
  check bool "an undeclared endpoint keeps the operator action" true
    (is_string (field "operator_action" ssh_status))
;;

(* Whether there is a box is the shim's answer, read from its probe: a shim
   that advertises none gets no observe run, one that does gets one, and a
   probe that cannot run is a no. Each state has its own base path because
   the answer is remembered per endpoint for the life of the process. *)
let test_observe_support_is_what_the_shim_advertises () =
  with_eio @@ fun () ->
  let supported mode =
    let base_path = temp_dir () in
    let cli, _ = make_stub ~dir:base_path ~mode in
    Keeper_sandbox_remote.observe_supported (make_state ~base_path ~cli)
  in
  check bool "a shim without the box" false (supported "probe-plain");
  check bool "a shim with the box" true (supported "probe-observe");
  check bool "a probe that fails" false (supported "cli-not-found")
;;

(* The stub's shim names no source, which the server reports as outdated. The
   line it logs for a microVM guest is the one an operator reads, so it is
   read here as logged: the host path of this workspace, not the bootstrap. *)
let test_the_outdated_shim_warning_names_the_microvm_repair () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"probe-plain" in
  let state = make_state ~base_path ~cli in
  (* Asking is what probes; this stub's shim offers no box. *)
  check bool "a shim without the box" false (Keeper_sandbox_remote.observe_supported state);
  let host_shim =
    Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path) "masc-exec-shim"
  in
  match
    Log.Ring.recent ~limit:50 ~module_filter:"Keeper" ()
    |> List.find_opt (fun (entry : Log.Ring.entry) -> contains host_shim entry.message)
  with
  | None -> fail "no log line names this workspace's shim"
  | Some entry ->
    check bool "it is the outdated-shim warning" true
      (contains ("remote_shim_outdated: endpoint " ^ guest_name) entry.message);
    check bool "and it does not send a microVM to the SSH bootstrap" false
      (contains "masc-exec-ssh-bootstrap" entry.message)
;;

(* A shim that speaks v2 is from before the Effect box: it would run a
   command inside reach of the other Keepers on the host. The probe says so,
   and the server sends it neither an Effect command nor an observation. *)
let test_a_v2_shim_gets_no_command () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"probe-v2" in
  let state = make_state ~base_path ~cli in
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:2.0 state in
  let status, _, stderr = run_request runner ~cwd:None () in
  check status_testable "an Effect command is refused" (Unix.WEXITED 1) status;
  check bool "because the box is missing" true
    (contains "microvm_remote_effect_box_missing:" stderr);
  check bool "and was not sent" false (Sys.file_exists frame_path);
  check bool "no box from a v2 shim" false (Keeper_sandbox_remote.observe_supported state);
  let boxed = Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe ~timeout_sec:2.0 state in
  let status, _, stderr = run_request boxed ~cwd:None () in
  check status_testable "asking a v2 shim for a box is refused before the wire" (Unix.WEXITED 1) status;
  check bool "by name" true (contains "remote_ssh_version_error" stderr)
;;

(* What the shim answers its probe with decides whether an Effect command is
   sent, and is asked again on every call until it offers the box: replacing
   the shim is enough, without a server restart. *)
let test_an_effect_command_waits_for_a_shim_with_the_box () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let stub, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let answer_path = Filename.concat base_path "probe-answer.json" in
  let cli = Filename.concat base_path "replaced-shim" in
  save cli
    (Printf.sprintf
       "#!/bin/sh\ncase \"$*\" in\n  *--probe*) exec cat %s ;;\n  *) exec %s \"$@\" ;;\nesac\n"
       (shell_quote answer_path) (shell_quote stub));
  Unix.chmod cli 0o700;
  let install capabilities =
    save answer_path
      (Exec_ssh_protocol.render_probe
         { name = "masc-exec-shim"
         ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
         ; capabilities
         ; release = Some "0.83.17"
         ; source_identity = None
         ; boot_id = None
         })
  in
  let receipts = ref [] in
  let runner mode =
    Keeper_sandbox_remote.runner ~mode
      ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
      ~timeout_sec:2.0 (make_state ~base_path ~cli)
  in
  let effect_runner = runner Exec_ssh_protocol.Effect in
  let refused label code =
    receipts := [];
    let status, _, stderr = run_request effect_runner ~cwd:None () in
    check status_testable (label ^ ": refused") (Unix.WEXITED 1) status;
    check bool (label ^ ": " ^ stderr) true (String.starts_with ~prefix:code stderr);
    check bool (label ^ ": nothing was sent") false (Sys.file_exists frame_path);
    check bool (label ^ ": and the call says so") true
      (!receipts
       = [ Keeper_sandbox_remote.Execution_unavailable Keeper_sandbox_remote.Request_not_sent ]);
    stderr
  in
  let (_ : string) = refused "no answer" "microvm_remote_transport_error:" in
  install [ Exec_ssh_protocol.observe_capability ];
  let stderr = refused "an answer without the box" "microvm_remote_effect_box_missing:" in
  check bool "it names the file to replace" true
    (contains (Config_dir_resolver.microvm_shim_dir ~base_path) stderr);
  let status, _, _ = run_request (runner Exec_ssh_protocol.Observe) ~cwd:None () in
  check status_testable "an observation has its own box and still runs" (Unix.WEXITED 3) status;
  Sys.remove frame_path;
  install [ Exec_ssh_protocol.observe_capability; Exec_ssh_protocol.effect_box_capability ];
  let status, stdout, _ = run_request effect_runner ~cwd:None () in
  check status_testable "the same runner works once the shim is replaced" (Unix.WEXITED 3) status;
  check string "stdout" "guest-out" stdout
;;

(* The lane report is the last dispatch's own branch and the
   probe's own answer, kept with the endpoint's shared state -- not a reading
   of the message text, and empty before anything has been asked. *)
let test_the_lane_report_is_what_the_last_dispatch_said () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"exit3" in
  let state = make_state ~base_path ~cli in
  (match Keeper_sandbox_remote.report state with
   | { probe = Probe_not_asked; last_dispatch = None; lane = "microvm_remote"; _ } -> ()
   | { probe = Probe_answered _ | Probe_failed _; _ } -> fail "probed before anything asked"
   | { last_dispatch = Some _; _ } -> fail "a dispatch recorded before any ran"
   | { lane; _ } -> fail ("lane label " ^ lane));
  let before = Unix.gettimeofday () in
  let _ = run_request (Keeper_sandbox_remote.runner ~timeout_sec:2.0 state) ~cwd:None () in
  let after = Unix.gettimeofday () in
  (match Keeper_sandbox_remote.report state with
   | { probe = Probe_answered { observed_at; _ }; _ } ->
     check bool "the answer is stamped when this process got it" true
       (observed_at >= before && observed_at <= after)
   | { probe = Probe_not_asked | Probe_failed _; _ } -> fail "the first dispatch probes");
  (match Keeper_sandbox_remote.report state with
   | { probe = Probe_answered { major = Exec_ssh_protocol.V3; _ }
     ; last_dispatch = Some (Payload_finished { status = Unix.WEXITED 3; _ })
     ; _ } -> ()
   | { probe = Probe_answered { major = Exec_ssh_protocol.V2; _ }; _ } -> fail "the stub speaks v3"
   | { probe = Probe_not_asked | Probe_failed _; _ } -> fail "the first dispatch probes"
   | { last_dispatch = Some (Payload_finished { status; _ }); _ } ->
     fail ("payload status " ^ Keeper_sandbox_exec_failure.status_label status)
   | { last_dispatch = Some (Dispatch_failed { detail; _ }); _ } -> fail ("lane failed: " ^ detail)
   | { last_dispatch = None; _ } -> fail "exit3 left no record");
  (* The Keeper-keyed standing is what the status surface reads without an
     endpoint declaration: a payload that exits 3 is the lane delivering. *)
  let standing () = Keeper_sandbox_remote.lane_standing ~base_path ~keeper_name:"keeper-a" in
  (match standing () with
   | Some (Keeper_sandbox_remote.Lane_answering _) -> ()
   | Some (Keeper_sandbox_remote.Lane_failed { detail; _ }) ->
     fail ("a finished payload left the lane failed: " ^ detail)
   | Some (Keeper_sandbox_remote.Lane_other_build _) -> fail "a finished payload was not sent"
   | None -> fail "a finished payload left no standing");
  let cli, _ = make_stub ~dir:base_path ~mode:"shim-error" in
  let state = make_state ~base_path ~cli in
  let _ = run_request (Keeper_sandbox_remote.runner ~timeout_sec:2.0 state) ~cwd:None () in
  (match standing () with
   | Some (Keeper_sandbox_remote.Lane_answering _) -> ()
   | Some (Keeper_sandbox_remote.Lane_failed { detail; _ }) ->
     fail ("a shim refusal is the shim answering, not the lane failing: " ^ detail)
   | Some (Keeper_sandbox_remote.Lane_other_build _) -> fail "a refused request was not sent"
   | None -> fail "a shim refusal left no standing");
  (match (Keeper_sandbox_remote.report state).last_dispatch with
   | Some (Dispatch_failed { failure = Shim_refused; detail; _ }) ->
     check bool "the shim's own words" true (contains "remote_ssh_path_jail_violation" detail)
   | Some (Dispatch_failed { failure = Not_sent | Local_timeout | Remote_timeout | Transport_failed | Trailer_disagreement; detail; _ }) ->
     fail ("wrong class for a shim_error trailer: " ^ detail)
   | Some (Payload_finished _) | None -> fail "a shim_error trailer is a lane failure");
  let cli, _ = make_stub ~dir:base_path ~mode:"malformed" in
  let state = make_state ~base_path ~cli in
  let _ = run_request (Keeper_sandbox_remote.runner ~timeout_sec:2.0 state) ~cwd:None () in
  (match (Keeper_sandbox_remote.report state).last_dispatch with
   | Some (Dispatch_failed { failure = Transport_failed; _ }) -> ()
   | Some (Dispatch_failed { failure = Not_sent | Local_timeout | Remote_timeout | Shim_refused | Trailer_disagreement; detail; _ }) ->
     fail ("wrong class for an unreadable trailer: " ^ detail)
   | Some (Payload_finished _) | None -> fail "an unreadable trailer is a lane failure");
  (match standing () with
   | Some (Keeper_sandbox_remote.Lane_failed { endpoint; _ }) ->
     check string "the standing names the endpoint that did not deliver"
       (Keeper_sandbox_remote.name state) endpoint
   | Some (Keeper_sandbox_remote.Lane_answering _) ->
     fail "a transport failure left the lane answering"
   | Some (Keeper_sandbox_remote.Lane_other_build _) -> fail "a request that was sent was not sent"
   | None -> fail "a transport failure left no standing");
  (* The lane delivering again clears it, with no one resetting anything. *)
  let cli, _ = make_stub ~dir:base_path ~mode:"exit3" in
  let state = make_state ~base_path ~cli in
  let _ = run_request (Keeper_sandbox_remote.runner ~timeout_sec:2.0 state) ~cwd:None () in
  match standing () with
  | Some (Keeper_sandbox_remote.Lane_answering _) -> ()
  | Some (Keeper_sandbox_remote.Lane_failed { detail; _ }) ->
    fail ("a delivered request left the lane failed: " ^ detail)
  | Some (Keeper_sandbox_remote.Lane_other_build _) -> fail "a delivered request was not sent"
  | None -> fail "a delivered request left no standing"
;;

let changing_probe_fixture () =
  let base_path = temp_dir () in
  let response_path = Filename.concat base_path "probe-response.json" in
  let cli = Filename.concat base_path "probe-cli" in
  save cli ("#!/bin/sh\ncat " ^ shell_quote response_path ^ "\n");
  Unix.chmod cli 0o700;
  base_path, response_path, keeper_state ~base_path ~cli
;;

(* A server built from a checkout has the release number of the last release,
   and so has that release's shim: the number does not say that the two were
   built from different sources. *)
let test_the_outdated_warning_follows_the_shims_source () =
  with_eio @@ fun () ->
  let base_path, response_path, state = changing_probe_fixture () in
  let first = state "keeper-a" and second = state "keeper-b" in
  let boot = Some "70d55243-7a2b-47bc-95b3-c133f134854e" in
  let reboot = Some "8c4c50be-d69a-497a-a5a8-d80e4848b0f3" in
  let host_shim =
    Filename.concat (Config_dir_resolver.microvm_shim_dir ~base_path) "masc-exec-shim"
  in
  let warnings label count =
    Log.Ring.recent ~limit:50 ~module_filter:"Keeper" ()
    |> List.filter (fun (entry : Log.Ring.entry) ->
      contains "remote_shim_outdated" entry.message && contains host_shim entry.message)
    |> List.length |> check int label count
  in
  let probe ?(capabilities = []) ?(release = Build_version.current) keeper boot_id source_identity =
    save response_path (Exec_ssh_protocol.render_probe
      { name = "masc-exec-shim"; version = "3.0.0"; capabilities; release = Some release
      ; source_identity; boot_id });
    match Keeper_sandbox_remote.For_testing.run_probe keeper with
    | Ok _ -> ()
    | Error error -> fail error
  in
  let old = Some (source_of '0') in
  probe first boot old;
  warnings "the server's release from another source" 1;
  probe ~capabilities:[ "observe" ] second boot old;
  warnings "another Keeper shares the warning" 1;
  check bool "the new capability is visible to the first Keeper" true
    (Keeper_sandbox_remote.observe_supported first);
  Sys.remove response_path;
  (match Keeper_sandbox_remote.For_testing.run_probe second with
   | Error _ -> ()
   | Ok _ -> fail "missing response was accepted");
  probe first None old;
  warnings "failure and missing boot ID retain the baseline" 1;
  probe second reboot old;
  warnings "a confirmed reboot reports a shim that stayed" 2;
  probe first reboot (Some (source_of '1'));
  warnings "another shim that is not this server's" 3;
  probe first reboot None;
  probe second reboot None;
  warnings "a shim that names no source is reported once" 4;
  probe ~release:"0.0.1" first reboot None;
  warnings "one from another release, which names none either" 5;
  probe second reboot Source_identity.current;
  warnings "this server's own shim" 5;
  probe first reboot None;
  warnings "recurrence after repair" 6
;;

(* What the Sandboxes screen says of a machine's shim is the source that the
   machine named in its answer, next to this server's. *)
let test_the_fleet_compares_a_machines_shim_by_its_source () =
  with_ssh_server @@ fun () ->
  let parity source_identity =
    let base_path = temp_dir () in
    let answer =
      Exec_ssh_protocol.render_probe
        { name = "masc-exec-shim"; version = "3.0.0"; capabilities = []
        ; release = Some Build_version.current; source_identity; boot_id = None }
    in
    let ssh =
      Ssh_stand_in.install ~dir:base_path
        ~shim:(Printf.sprintf "#!/bin/sh\nprintf '%%s\\n' %s\n" (shell_quote answer)) ()
    in
    Ssh_stand_in.save_keys ~base_path build_box;
    Keeper_sandbox_ssh.For_testing.set_ssh_bin_override (Some ssh);
    Fun.protect ~finally:(fun () -> Keeper_sandbox_ssh.For_testing.set_ssh_bin_override None)
    @@ fun () ->
    (match Keeper_sandbox_ssh.create ~base_path ~keeper_name:"keeper-a" ~endpoint:build_box () with
     | Error error -> fail error
     | Ok machine ->
       (match Keeper_sandbox_remote.For_testing.run_probe machine with
        | Ok (_ : Exec_ssh_protocol.major) -> ()
        | Error error -> fail error));
    let declared : Keeper_sandbox_ssh.configured_endpoint = { endpoint = build_box; note = None } in
    let fleet =
      Sandbox_fleet.build ~base_path
        ~probe:{ Sandbox_fleet_types.phase = Sandbox_fleet_types.Probe_fresh; measured_at = 0. }
        ~endpoints:(Ok [ declared, Sandbox_fleet_types.Ssh_probe_pending ]) ()
    in
    match fleet.Sandbox_fleet_types.fs_ssh_pools with
    | [ { Sandbox_fleet_types.sp_shim_probe =
            Sandbox_fleet_types.Spr_answered { shim_parity; _ }; _ } ] -> shim_parity
    | _ -> fail "the machine's answer is not in the fleet"
  in
  let named = Source_identity.to_string in
  let other = source_of '0' in
  check bool "this server's own shim" true
    (parity (Some this_source)
     = Sandbox_fleet_types.Shim_matched { build_identity = named this_source });
  check bool "a shim from another source, and whose is whose" true
    (parity (Some other)
     = Sandbox_fleet_types.Shim_mismatch { shim = named other; server = Some (named this_source) });
  check bool "a shim that names no source" true
    (parity None = Sandbox_fleet_types.Shim_undeclared)
;;

let test_fresh_probe_and_boot_comparison () =
  with_eio @@ fun () ->
  let _, response_path, state = changing_probe_fixture () in
  let state = state "keeper-a" in
  let boot_a = "70d55243-7a2b-47bc-95b3-c133f134854e" in
  let boot_b = "8c4c50be-d69a-497a-a5a8-d80e4848b0f3" in
  let answer boot_id =
    save response_path (Exec_ssh_protocol.render_probe
      { name = "masc-exec-shim"; version = "3.0.0"; capabilities = [];
        release = None; source_identity = None; boot_id }) in
  let ask () = Keeper_sandbox_remote.For_testing.run_probe state in
  let observed expected_change expected_id =
    match (Keeper_sandbox_remote.report state).probe with
    | Probe_answered { boot; _ } ->
      check bool "boot comparison" true (boot.change = expected_change);
      check (option string) "boot observation" expected_id boot.boot_id;
      boot.last_changed_at
    | Probe_not_asked | Probe_failed _ -> fail "expected answered probe" in
  answer (Some boot_a);
  ignore (ask ());
  ignore (observed Boot_first (Some boot_a));
  ignore (ask ());
  ignore (observed Boot_unchanged (Some boot_a));
  Sys.remove response_path;
  (match ask () with Error _ -> () | Ok _ -> fail "missing endpoint answer was accepted");
  (match (Keeper_sandbox_remote.report state).probe with
   | Probe_failed _ -> () | Probe_not_asked | Probe_answered _ -> fail "old success hid a newer failure");
  answer None;
  ignore (ask ());
  ignore (observed Boot_unreported None);
  answer (Some boot_b);
  ignore (ask ());
  let changed_at = observed Boot_changed (Some boot_b) in
  check bool "change time retained" true (Option.is_some changed_at);
  ignore (ask ());
  check bool "last change remains visible" true
    (observed Boot_unchanged (Some boot_b) = changed_at)
;;

(* The first shim captures the old boot but cannot answer until released.
   A second Keeper names the same endpoint and would answer the new boot
   immediately if probes were allowed to overlap. *)
let delayed_probe_fixture ~base_path ~fail_first ~fail_second =
  let boot_a = "70d55243-7a2b-47bc-95b3-c133f134854e" in
  let boot_b = "8c4c50be-d69a-497a-a5a8-d80e4848b0f3" in
  let path name = Filename.concat base_path name in
  let first_started = path "first-started" in
  let second_started = path "second-started" in
  let release_first = path "release-first" in
  let probe boot_id = Exec_ssh_protocol.render_probe
      { name = "masc-exec-shim"; version = "3.0.0"; capabilities = [];
        release = None; source_identity = None; boot_id = Some boot_id } in
  save (path "boot-a") (probe boot_a);
  save (path "boot-b") (probe boot_b);
  let first_response = if fail_first then "echo first-offline >&2; exit 255"
    else "cat " ^ shell_quote (path "boot-a") in
  let second_response = if fail_second then "echo second-offline >&2; exit 255"
    else "cat " ^ shell_quote (path "boot-b") in
  let cli = path "serial-probe-cli" in
  save cli
    (Printf.sprintf
       "#!/bin/sh\nprintf x >> %s\nif mkdir %s 2>/dev/null; then\n  : > %s\n  while [ ! -e %s ]; do sleep 0.02; done\n  %s\nelse\n  : > %s\n  %s\nfi\n"
       (shell_quote (path "probe-invocations")) (shell_quote (path "first-owner")) (shell_quote first_started)
       (shell_quote release_first) first_response
       (shell_quote second_started) second_response);
  Unix.chmod cli 0o700;
  let state = keeper_state ~base_path ~cli in
  state "keeper-a", state "keeper-b", first_started, second_started, release_first, boot_a, boot_b
;;

let await_fixture_file clock path =
  Eio.Time.with_timeout_exn clock 3.0 (fun () ->
    let rec wait () =
      if not (Sys.file_exists path) then (Eio.Time.sleep clock 0.01; wait ()) in
    wait ())
;;

let assert_new_boot state boot_b =
  match (Keeper_sandbox_remote.report state).probe with
  | Probe_answered { boot; _ } ->
    check (option string) "last probe observed the new boot" (Some boot_b) boot.boot_id;
    check bool "the boot changed after the first answer" true (boot.change = Boot_changed)
  | Probe_not_asked | Probe_failed _ -> fail "expected the second probe to answer"
;;

let test_concurrent_probes_do_not_reorder_boots () =
  with_eio_env @@ fun env ->
  let base_path = temp_dir () in
  let first, second, first_started, second_started, release_first, boot_a, boot_b =
    delayed_probe_fixture ~base_path ~fail_first:false ~fail_second:false in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let first_result, finish_first = Eio.Promise.create () in
  let second_entered, enter_second = Eio.Promise.create () in
  let second_result, finish_second = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve finish_first (Keeper_sandbox_remote.For_testing.run_probe first));
  await_fixture_file clock first_started;
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve enter_second ();
    Eio.Promise.resolve finish_second (Keeper_sandbox_remote.For_testing.run_probe second));
  Eio.Promise.await second_entered;
  Eio.Time.sleep clock 0.1;
  check bool "the second endpoint probe waits for the first" false (Sys.file_exists second_started);
  save release_first "release";
  (match Eio.Promise.await first_result, Eio.Promise.await second_result with
   | Ok _, Ok _ -> ()
   | _ -> fail "a serialized probe failed");
  check bool "the waiting Keeper reused the first probe" false (Sys.file_exists second_started);
  (match (Keeper_sandbox_remote.report second).probe with
   | Probe_answered { boot; _ } ->
     check (option string) "shared observation is the first boot" (Some boot_a) boot.boot_id;
     check bool "one shared probe establishes only one baseline" true (boot.change = Boot_first)
   | Probe_not_asked | Probe_failed _ -> fail "expected the shared probe to answer");
  (match Keeper_sandbox_remote.For_testing.run_probe second with Ok _ -> () | Error error -> fail error);
  assert_new_boot second boot_b
;;

let test_concurrent_failed_probes_are_shared () =
  with_eio_env @@ fun env ->
  let base_path = temp_dir () in
  let first, second, first_started, second_started, release_first, _, boot_b =
    delayed_probe_fixture ~base_path ~fail_first:true ~fail_second:false in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let first_result, finish_first = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve finish_first (Keeper_sandbox_remote.For_testing.run_probe first));
  await_fixture_file clock first_started;
  let waiters = List.init 3 (fun _ ->
    let entered, enter = Eio.Promise.create () in
    let result, finish = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.resolve enter ();
      Eio.Promise.resolve finish (Keeper_sandbox_remote.For_testing.run_probe second));
    entered, result) in
  List.iter (fun (entered, _) -> Eio.Promise.await entered) waiters;
  Eio.Time.sleep clock 0.1;
  check bool "failure waiters did not launch another probe" false (Sys.file_exists second_started);
  save release_first "release";
  let first_error = match Eio.Promise.await first_result with
    | Error error -> error | Ok _ -> fail "the first probe should fail" in
  List.iter (fun (_, result) -> match Eio.Promise.await result with
    | Error error -> check string "waiter shares the exact failure" first_error error
    | Ok _ -> fail "a shared failed probe became success") waiters;
  check bool "no waiting caller spawned a probe" false (Sys.file_exists second_started);
  (match Keeper_sandbox_remote.For_testing.run_probe second with Ok _ -> () | Error error -> fail error);
  (match (Keeper_sandbox_remote.report second).probe with
   | Probe_answered { boot; _ } ->
     check (option string) "a later probe observes recovery" (Some boot_b) boot.boot_id;
     check bool "failure did not create a boot baseline" true (boot.change = Boot_first)
   | Probe_not_asked | Probe_failed _ -> fail "later recovery was not observed")
;;

let test_forced_preflights_share_only_a_new_probe () =
  with_eio_env @@ fun env ->
  let base_path = temp_dir () in
  let first, second, first_started, second_started, release_first, _, _ =
    delayed_probe_fixture ~base_path ~fail_first:true ~fail_second:true in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let first_result, finish_first = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve finish_first (Keeper_sandbox_remote.For_testing.run_probe first));
  await_fixture_file clock first_started;
  let forced = List.init 4 (fun index ->
    let target = Keeper_sandbox_remote.of_container_exec ~base_path
        ~keeper_name:(Printf.sprintf "keeper-force-%d" index)
        ~remote_root ~gh_config_dir ~injected_env:[] ~env_allowlist:[ "LANG" ]
        ~connect_timeout_sec:1 ~max_concurrent_sessions:2
        (guest ~cli:(Filename.concat base_path "serial-probe-cli") ()) in
    let entered, enter = Eio.Promise.create () in
    let result, finish = Eio.Promise.create () in
    Eio.Fiber.fork ~sw (fun () ->
      Eio.Promise.resolve enter ();
      Eio.Promise.resolve finish (Keeper_sandbox_remote.check_preflight ~force:true target));
    entered, result) in
  List.iter (fun (entered, _) -> Eio.Promise.await entered) forced;
  Eio.Time.sleep clock 0.1;
  check bool "forced probe still waits for the active probe" false (Sys.file_exists second_started);
  save release_first "release";
  (match Eio.Promise.await first_result with Error error ->
     check bool "first failure came from first probe" true (contains "first-offline" error)
   | Ok _ -> fail "the first probe should fail");
  let text = Keeper_sandbox_remote.preflight_failure_text in
  List.iter (fun (_, result) -> match Eio.Promise.await result with Error failure ->
      check bool "forced preflight observes the newer probe" true
        (contains "second-offline" (text failure))
    | Ok () -> fail "the forced probe should fail") forced;
  check bool "force starts a fresh probe" true (Sys.file_exists second_started);
  let count () = String.length (read_file (Filename.concat base_path "probe-invocations")) in
  check int "four forced waiters shared one new probe" 2 (count ());
  (match Keeper_sandbox_remote.check_preflight ~force:true second with Error failure ->
     check bool "sequential force observes its own probe" true
       (contains "second-offline" (text failure))
   | Ok () -> fail "the later forced probe should fail");
  check int "a later forced call starts another probe" 3 (count ())
;;

let test_cancelled_probe_waiter_releases_ownership () =
  with_eio_env @@ fun env ->
  let base_path = temp_dir () in
  let first, second, first_started, second_started, release_first, _, boot_b =
    delayed_probe_fixture ~base_path ~fail_first:false ~fail_second:false in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let first_result, finish_first = Eio.Promise.create () in
  let waiter_context, provide_waiter_context = Eio.Promise.create () in
  let waiter_result, finish_waiter = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    Eio.Promise.resolve finish_first (Keeper_sandbox_remote.For_testing.run_probe first));
  await_fixture_file clock first_started;
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      try Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve provide_waiter_context context;
        ignore (Keeper_sandbox_remote.For_testing.run_probe second);
        `Returned)
      with Eio.Cancel.Cancelled _ -> `Cancelled in
    Eio.Promise.resolve finish_waiter result);
  let context = Eio.Promise.await waiter_context in
  Eio.Cancel.cancel context Exit;
  (match Eio.Promise.await waiter_result with
   | `Cancelled -> () | `Returned -> fail "a cancelled waiter entered the probe");
  check bool "the cancelled waiter did not start a process" false (Sys.file_exists second_started);
  save release_first "release";
  (match Eio.Promise.await first_result with Ok _ -> () | Error error -> fail error);
  (match Keeper_sandbox_remote.For_testing.run_probe second with Ok _ -> () | Error error -> fail error);
  assert_new_boot second boot_b
;;

let test_cancelled_probe_owner_releases_ownership () =
  with_eio_env @@ fun env ->
  let base_path = temp_dir () in
  let first, second, first_started, _, _, _, boot_b =
    delayed_probe_fixture ~base_path ~fail_first:false ~fail_second:false in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let owner_context, provide_owner_context = Eio.Promise.create () in
  let owner_result, finish_owner = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let result =
      try Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve provide_owner_context context;
        ignore (Keeper_sandbox_remote.For_testing.run_probe first);
        `Returned)
      with Eio.Cancel.Cancelled _ -> `Cancelled in
    Eio.Promise.resolve finish_owner result);
  let context = Eio.Promise.await owner_context in
  await_fixture_file clock first_started;
  Eio.Cancel.cancel context Exit;
  (match Eio.Promise.await owner_result with
   | `Cancelled -> () | `Returned -> fail "the owner ignored cancellation");
  (match Keeper_sandbox_remote.For_testing.run_probe second with Ok _ -> () | Error error -> fail error);
  (match (Keeper_sandbox_remote.report second).probe with
   | Probe_answered { boot; _ } ->
     check (option string) "the next probe observed the new boot" (Some boot_b) boot.boot_id;
     check bool "a cancelled probe did not establish a baseline" true (boot.change = Boot_first)
   | Probe_not_asked | Probe_failed _ -> fail "probe did not resume after owner cancellation")
;;

(* The tool's JSON names the operator action from the failure's class. *)
(* The shim names the source it was built from, so the keeper reading its own
   lane sees whether the endpoint runs this server's shim. This server's shim
   asks nothing of anyone. A shim from another source and one that names no
   source are distinct observations. *)
let test_the_lane_status_names_a_shim_from_another_source () =
  let report probe =
    Keeper_tool_lane_status.json_of_report
      { Keeper_sandbox_remote.lane = "remote_ssh"
      ; endpoint = "builder"
      ; probe
      ; last_dispatch = None
      }
  in
  let field name json = Yojson.Safe.Util.member name json in
  let answered source_identity =
    report
      (Keeper_sandbox_remote.Probe_answered
         { major = Exec_ssh_protocol.V3; capabilities = []; release = Some Build_version.current
         ; source_identity; observed_at = 100.0
         ; boot = { boot_id = None; change = Boot_unreported; last_changed_at = None } })
  in
  let source name json = field name (field "probe" json) in
  let named identity = `String (Source_identity.to_string identity) in
  let same = answered (Some this_source) in
  check bool "this server's own shim asks nothing" true (field "operator_action" same = `Null);
  check bool "the probe names the shim's source" true (source "shim_source" same = named this_source);
  check bool "and the server's own" true (source "server_source" same = named this_source);
  check (float 0.0) "and when it answered, so an old reading reads as old" 100.0
    (Yojson.Safe.Util.to_float (field "observed_at_unix" (field "probe" same)));
  let other = answered (Some (source_of '0')) in
  check bool "another source is the operator's, whatever the release says" true
    (match field "operator_action" other with `String _ -> true | _ -> false);
  check bool "and is named" true (source "shim_source" other = named (source_of '0'));
  let unnamed = answered None in
  check bool "a shim that names no source has guidance of its own" true
    (match field "operator_action" unnamed with `String _ -> true | _ -> false);
  check bool "not that of a known difference" false
    (field "operator_action" unnamed = field "operator_action" other);
  check bool "it still answered" true (field "state" (field "probe" unnamed) = `String "answered");
  check int "the negotiated protocol is preserved" 3
    (Yojson.Safe.Util.to_int (field "protocol_major" (field "probe" unnamed)));
  check bool "and its source reads as null" true (source "shim_source" unnamed = `Null)

let test_the_lane_status_names_who_acts () =
  let at = 1.0 in
  let report last_dispatch probe =
    Keeper_tool_lane_status.json_of_report
      { Keeper_sandbox_remote.lane = "microvm_remote"; endpoint = "vm-x"; probe; last_dispatch }
  in
  let field name json = Yojson.Safe.Util.member name json in
  let version_skew =
    report
      (Some
         (Keeper_sandbox_remote.Dispatch_failed
            { at = 101.0; failure = Transport_failed
            ; detail = "remote_ssh_version_error: trailer carries v=2, this build speaks v3" }))
      (Keeper_sandbox_remote.Probe_answered
         { major = Exec_ssh_protocol.V3; capabilities = []; release = None
         ; source_identity = None; observed_at = 100.0
         ; boot = { boot_id = None; change = Boot_unreported; last_changed_at = None } })
  in
  check string "failure class" "transport_failed"
    (Yojson.Safe.Util.to_string (field "failure" (field "last_dispatch" version_skew)));
  check bool "transport failure does not prove power state" true
    (contains "does not establish" (Yojson.Safe.Util.to_string (field "operator_action" version_skew)));
  check bool "the action says who replaces the shim" true
    (contains "operator has to replace the shim" (Yojson.Safe.Util.to_string (field "operator_action" version_skew)));
  let timeout_action failure =
    report
      (Some (Keeper_sandbox_remote.Dispatch_failed { at; failure; detail = "timeout" }))
      (Keeper_sandbox_remote.Probe_answered
         { major = Exec_ssh_protocol.V3; capabilities = []; release = Some Build_version.current
         ; source_identity = Some this_source; observed_at = 0.5
         ; boot = { boot_id = None; change = Boot_unreported; last_changed_at = None } })
    |> field "operator_action"
    |> Yojson.Safe.Util.to_string
  in
  let local_timeout = timeout_action Keeper_sandbox_remote.Local_timeout in
  check bool "a local timeout keeps payload execution and effects unknown" true
    (contains "unknown" local_timeout && contains "before retrying" local_timeout);
  check bool "an old probe does not prove current health" true
    (contains "earlier probe does not prove" local_timeout);
  check bool "a local timeout does not claim the lane worked" false
    (contains "lane itself worked" local_timeout);
  let remote_timeout = timeout_action Keeper_sandbox_remote.Remote_timeout in
  check bool "a remote timeout is attributed to the shim" true
    (contains "shim reported" remote_timeout && contains "before retrying" remote_timeout);
  check bool "local and remote timeouts have distinct guidance" false
    (String.equal local_timeout remote_timeout);
  let finished =
    report (Some (Keeper_sandbox_remote.Payload_finished { at; status = Unix.WEXITED 0 })) Keeper_sandbox_remote.Probe_not_asked
  in
  check bool "a finished payload asks nothing of the operator" true
    (field "operator_action" finished = `Null);
  let probe_down = report None (Keeper_sandbox_remote.Probe_failed { at; detail = "endpoint_unreachable" }) in
  check string "probe state" "failed" (Yojson.Safe.Util.to_string (field "state" (field "probe" probe_down)));
  check bool "a failed probe is the operator's" true
    (contains "operator" (Yojson.Safe.Util.to_string (field "operator_action" probe_down)));
  let recovered = report
      (Some (Keeper_sandbox_remote.Payload_finished { at = 2.0; status = Unix.WEXITED 0 }))
      (Keeper_sandbox_remote.Probe_failed { at = 1.0; detail = "old failure" }) in
  check bool "a later successful dispatch supersedes old probe advice" true
    (field "operator_action" recovered = `Null);
  let failed_again = report
      (Some (Keeper_sandbox_remote.Payload_finished { at = 1.0; status = Unix.WEXITED 0 }))
      (Keeper_sandbox_remote.Probe_failed { at = 2.0; detail = "new failure" }) in
  check bool "a later failed probe is reported" true
    (match field "operator_action" failed_again with `String _ -> true | _ -> false);
  let reconnected = report
      (Some (Keeper_sandbox_remote.Dispatch_failed { at = 1.0; failure = Transport_failed; detail = "lost" }))
      (Keeper_sandbox_remote.Probe_answered
        { major = Exec_ssh_protocol.V3; capabilities = []; release = Some Build_version.current
        ; source_identity = Some this_source; observed_at = 2.0
        ; boot = { boot_id = None; change = Boot_unreported; last_changed_at = None } }) in
  check bool "a successful probe does not settle an uncertain dispatch" true
    (contains "effect may have happened" (Yojson.Safe.Util.to_string (field "operator_action" reconnected)));
  let unsent = report
      (Some (Keeper_sandbox_remote.Dispatch_failed { at; failure = Not_sent; detail = "refused" }))
      Keeper_sandbox_remote.Probe_not_asked in
  check string "a request that was not sent is a class of its own" "not_sent"
    (Yojson.Safe.Util.to_string (field "failure" (field "last_dispatch" unsent)));
  check bool "and sends nobody to look for effects" false
    (contains "effect may have happened" (Yojson.Safe.Util.to_string (field "operator_action" unsent)))
;;

let test_lane_error_codes () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let expect mode ~code =
    let cli, _ = make_stub ~dir:base_path ~mode in
    let runner = Keeper_sandbox_remote.runner ~timeout_sec:2.0 (make_state ~base_path ~cli) in
    let status, _, stderr = run_request runner () in
    check status_testable (mode ^ " status") (Unix.WEXITED 1) status;
    check bool (mode ^ " names the guest lane") true (contains code stderr)
  in
  expect "malformed" ~code:"microvm_remote_transport_error:";
  expect "cli-not-found" ~code:"microvm_remote_transport_error:";
  let cli, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:2.0 (make_state ~base_path ~cli) in
  let status, _, stderr = run_request runner ~env:[| "NOPE=value" |] () in
  check status_testable "policy failure" (Unix.WEXITED 1) status;
  check bool "allowlist error names the guest lane" true
    (contains "microvm_remote_env_not_allowlisted:" stderr);
  check bool "CLI was not spawned" false (Sys.file_exists frame_path);
  let cli, _ = make_stub ~dir:base_path ~mode:"shim-error" in
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:2.0 (make_state ~base_path ~cli) in
  let _, _, stderr = run_request runner () in
  check bool "shim-minted code passes through unchanged" true
    (String.starts_with ~prefix:"remote_ssh_path_jail_violation:" stderr)
;;

let test_preflight_unreachable_names_the_guest () =
  with_eio @@ fun () ->
  with_env "MASC_KEEPER_SSH_PREFLIGHT_TTL_SEC" "0" @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"cli-not-found" in
  let state = make_state ~base_path ~cli in
  Keeper_sandbox_remote.For_testing.clear_preflight_cache ();
  match Keeper_sandbox_remote.check_preflight ~force:true state with
  | Ok () -> fail "a missing guest passed preflight"
  | Error failure ->
    let error = Keeper_sandbox_remote.preflight_failure_text failure in
    check bool "unreachable is named for the guest lane" true
      (String.starts_with ~prefix:"microvm_remote_endpoint_unreachable:" error);
    check bool "the guest is named" true (contains guest_name error)
;;

let test_receipts_are_owned_by_each_transport_call () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"receipt" in
  let state = make_state ~base_path ~cli in
  let observe_receipts = ref [] and effect_receipts = ref [] in
  let observe = Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe
      ~on_receipt:(fun receipt -> observe_receipts := receipt :: !observe_receipts)
      ~timeout_sec:2.0 state in
  let effect_runner = Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Effect
      ~on_receipt:(fun receipt -> effect_receipts := receipt :: !effect_receipts)
      ~timeout_sec:2.0 state in
  let observe_result, effect_result = Eio.Fiber.pair
      (fun () -> run_request observe ()) (fun () -> run_request effect_runner ()) in
  let check_receipt mode code = function
    | [Keeper_sandbox_remote.Execution_observed (receipt, outcome)] ->
      check bool "exact responding shim mode" true (receipt.mode = mode);
      check bool "actual applied acknowledgement" true
        (receipt.boundary = Exec_ssh_protocol.Sandbox_applied);
      check (option int) "same response process exit" (Some code) outcome.exit
    | _ -> fail "per-call receipt was missing or crossed concurrent calls"
  in
  check_receipt Exec_ssh_protocol.Observe 0 !observe_receipts;
  check_receipt Exec_ssh_protocol.Effect 7 !effect_receipts;
  let observe_status, _, _ = observe_result and effect_status, _, _ = effect_result in
  check status_testable "Observe status remains real" (Unix.WEXITED 0) observe_status;
  check status_testable "Effect status remains real" (Unix.WEXITED 7) effect_status;
  ignore (run_request effect_runner ());
  check int "multiple stages preserve every receipt" 2 (List.length !effect_receipts)
;;

let test_interrupted_wire_publishes_unknown_receipt () =
  with_eio_env @@ fun env ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"exit3" in
  let observations = ref [] in
  let runner = Keeper_sandbox_remote.runner
      ~on_receipt:(fun receipt -> observations := receipt :: !observations)
      ~timeout_sec:2.0 (make_state ~base_path ~cli) in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let cancel_context, provide_context = Eio.Promise.create () in
  let received_output, signal_output = Eio.Promise.create () in
  let wait_for_cancel, release_callback = Eio.Promise.create () in
  let result, finish = Eio.Promise.create () in
  Fun.protect ~finally:(fun () -> Eio.Promise.resolve release_callback ()) @@ fun () ->
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      try Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve provide_context context;
        ignore (runner
          ~on_stdout_chunk:(Some (fun _ ->
            Eio.Promise.resolve signal_output ();
            Eio.Promise.await wait_for_cancel))
          ~on_stderr_chunk:None ~stdin_content:None ~argv:["/bin/true"] ~env:[||] ~cwd:None);
        `Returned)
      with Eio.Cancel.Cancelled cause -> `Cancelled cause in
    Eio.Promise.resolve finish outcome);
  let context = Eio.Promise.await cancel_context in
  Eio.Time.with_timeout_exn clock 5.0 (fun () -> Eio.Promise.await received_output);
  Eio.Cancel.cancel context Exit;
  let rec cancellation_cause_is_exit = function
    | Exit -> true
    | Eio.Cancel.Cancelled cause -> cancellation_cause_is_exit cause
    | _ -> false in
  (match Eio.Time.with_timeout_exn clock 10.0 (fun () -> Eio.Promise.await result) with
   | `Cancelled cause ->
     check bool "cancellation keeps the requested cause" true (cancellation_cause_is_exit cause)
   | `Returned -> fail "the runner swallowed cancellation");
  let open Keeper_sandbox_remote in
  match !observations with
  | [Execution_unavailable (Transport_unavailable _)] -> ()
  | [] | _ :: _ :: _
  | [Execution_observed _]
  | [Execution_unavailable
       (Request_not_sent | Request_withheld_at_deadline | Connection_not_ready
       | Peer_receipt_missing | Invalid_receipt _ | Shim_refused_without_receipt)] ->
    fail "an interrupted wire did not publish its uncertain effect"
;;

let process_alive pid =
  match Unix.kill pid 0 with
  | () -> true
  | exception Unix.Unix_error (Unix.ESRCH, _, _) -> false
;;

(* #32910: a request whose caller is cancelled ends its local transport
   process. That end closes the channel, and the closed channel is what tells
   the guest's shim to stop the command (Exec_shim's On_eof kill). A transport
   left running would keep the command, and the endpoint's session, until the
   request's own timeout. On an OpenSSH endpoint the request shares a connection
   with others, so there its input is closed instead
   ({!Keeper_ssh_connection.run}). *)
let test_cancelled_request_ends_its_transport_process () =
  with_eio_env @@ fun env ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"hold-until-eof" in
  let pid_path = frame_path ^ ".pid" in
  (* Far past the test's own patience: only the cancellation can end it. *)
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:600.0 (make_state ~base_path ~cli) in
  let clock = Eio.Stdenv.clock env in
  Eio.Switch.run @@ fun sw ->
  let cancel_context, provide_context = Eio.Promise.create () in
  let result, finish = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    let outcome =
      try Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve provide_context context;
        ignore (runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
                  ~argv:["gh"; "auth"; "login"] ~env:[||] ~cwd:None);
        `Returned)
      with Eio.Cancel.Cancelled _ -> `Cancelled in
    Eio.Promise.resolve finish outcome);
  let context = Eio.Promise.await cancel_context in
  Eio.Time.with_timeout_exn clock 10.0 (fun () ->
    while not (Sys.file_exists pid_path) do Eio.Time.sleep clock 0.05 done);
  let pid = int_of_string (String.trim (read_file pid_path)) in
  check bool "the transport process is running before the cancellation" true
    (process_alive pid);
  Eio.Cancel.cancel context Exit;
  (match Eio.Time.with_timeout_exn clock 10.0 (fun () -> Eio.Promise.await result) with
   | `Cancelled -> ()
   | `Returned -> fail "the runner swallowed cancellation");
  check bool "the cancelled request ended and reaped its transport process" false
    (process_alive pid)
;;

(* Every session slot of this endpoint is taken. A request with a deadline
   waits for one only while the deadline still leaves time beyond the
   endpoint's connect and drain allowance, then ends withheld: no byte is
   written, and the lane keeps no failure, because the endpoint did nothing
   wrong. *)
let check_endpoint_limit ~clock ~frame_path ~holding ~state ~deadline_sec =
  let pid_path = frame_path ^ ".pid" in
  let run ?on_receipt ?deadline ~timeout_sec state =
    Keeper_sandbox_remote.runner ?on_receipt ?deadline ~timeout_sec state
      ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
      ~argv:[ "true" ] ~env:[||] ~cwd:None
  in
  Eio.Switch.run @@ fun sw ->
  let holder_context, provide_holder_context = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    try
      Eio.Cancel.sub (fun context ->
        Eio.Promise.resolve provide_holder_context context;
        ignore (run ~timeout_sec:600.0 holding))
    with Eio.Cancel.Cancelled _ -> ());
  let holder = Eio.Promise.await holder_context in
  Eio.Time.with_timeout_exn clock 10.0 (fun () ->
    while not (Sys.file_exists pid_path) do Eio.Time.sleep clock 0.05 done);
  let receipts = ref [] in
  let started = Monotonic_deadline.start () in
  (* A runner that ignored the deadline would wait for the holder's 600 s. *)
  let outcome =
    Eio.Time.with_timeout_exn clock 10.0 (fun () ->
      run ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
        ~deadline:(Monotonic_deadline.after ~seconds:deadline_sec) ~timeout_sec:30.0 state)
  in
  let waited = Monotonic_deadline.elapsed_seconds started in
  let lane = Keeper_sandbox_remote.report state in
  Eio.Cancel.cancel holder Exit;
  (match outcome with
   | Masc_exec.Sandbox_target.Transport_failed
       { failure = Masc_exec.Sandbox_target.Lane_unavailable; _ } -> ()
   | Masc_exec.Sandbox_target.Transport_failed
       { failure = (Masc_exec.Sandbox_target.Payload_timed_out | Runner_deadline _); _ }
   | Masc_exec.Sandbox_target.Ran _ ->
     fail "a request that had no slot in time was started");
  (match !receipts with
   | [ Keeper_sandbox_remote.Execution_unavailable
         Keeper_sandbox_remote.Request_withheld_at_deadline ] -> ()
   | _ -> fail "the request did not say it was withheld at its deadline");
  check bool "the wait ended when no payload time was left, before the deadline" true
    (waited < deadline_sec);
  check bool "the lane keeps no failure" true (Option.is_none lane.last_dispatch)
;;

let with_endpoint_clock f =
  with_eio_env @@ fun env ->
  let clock = Eio.Stdenv.clock env in
  let saved_context = Eio_context.snapshot_state () in
  Eio_context.set_clock clock;
  Fun.protect ~finally:(fun () -> Eio_context.restore_state saved_context) (fun () -> f clock)
;;

let test_a_full_endpoint_withholds_a_request_at_its_deadline () =
  with_endpoint_clock @@ fun clock ->
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode:"hold-until-eof" in
  let state =
    Keeper_sandbox_remote.of_container_exec ~base_path ~keeper_name:"keeper-a"
      ~remote_root ~gh_config_dir ~injected_env:[] ~env_allowlist:[ "LANG" ]
      ~connect_timeout_sec:1 ~max_concurrent_sessions:1 (guest ~cli ())
  in
  check_endpoint_limit ~clock ~frame_path ~holding:state ~state
    ~deadline_sec:(Keeper_sandbox_remote.dispatch_overhead_sec state +. 0.3)
;;

(* One shared command slot. Stop one Keeper twice before it can write,
   first while opening the master, then while waiting for the run channel.
   A different Keeper's live VM must answer during each wait. *)
let test_pool_wait_does_not_occupy_the_command_slot () =
  with_endpoint_clock @@ fun clock ->
  Eio.Switch.run @@ fun sw ->
  Ssh_stand_in.as_server ~sw @@ fun () ->
  let base_path = temp_dir () in
  let endpoint =
    { build_box with remote_root = "/masc-work"
    ; channel = Firecracker_pool { default_for_new_keepers = true; internet = false } }
  in
  let openssh, _ = openssh_stub ~dir:base_path ~mode:"exit3" endpoint in
  let file = Filename.concat base_path in
  let gate = file "gate" in
  Unix.mkfifo gate 0o600;
  Unix.mkfifo (file "joined") 0o600;
  let signal = Unix.openfile gate [Unix.O_RDWR; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 in
  Fun.protect ~finally:(fun () -> Unix.close signal) @@ fun () ->
  let script = file "machine-bin/masc-workspace" in
  save script (Printf.sprintf {|#!/bin/sh
dir=%s
if [ "$1" = cold ]; then
  : > "$dir/$2"
  read -r grant < "$dir/gate" || exit 1
  case "$2" in
    open)
      [ "$(dd bs=1 count=1 2>/dev/null)" = + ] || exit 1
      masc-exec-shim --probe || exit 1
      [ "$(dd bs=1 count=1 2>/dev/null)" = - ] || exit 1
      : > "$dir/returned"
      echo joined > "$dir/joined"
      exec cat ;;
    run)
      [ ! -e "$dir/returned" ] || exit 1
      echo ready
      read -r joined < "$dir/joined" || exit 1
      exec masc-exec-shim ;;
  esac
fi
case "$2" in
  open) masc-exec-shim --probe && exec cat ;;
  probe) echo ready && exec masc-exec-shim --probe ;;
  run) echo ready && exec masc-exec-shim ;;
  *) exit 1 ;;
esac
|} (shell_quote base_path));
  Unix.chmod script 0o700;
  let command keeper_name =
    let state = Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name openssh in
    let status, _, stderr =
      run_request (Keeper_sandbox_remote.runner ~timeout_sec:2.0 state) ~env:[||] ()
    in
    check status_testable (keeper_name ^ " command: " ^ stderr) (Unix.WEXITED 3) status
  in
  command "warm";
  Eio.Time.with_timeout_exn clock 10.0 @@ fun () ->
  let waiting = Eio.Fiber.fork_promise ~sw (fun () -> command "cold") in
  let while_blocked stage =
    while not (Sys.file_exists (file stage)) do Eio.Time.sleep clock 0.01 done;
    Fun.protect ~finally:(fun () -> write_all signal "resume\n") (fun () -> command "warm")
  in
  while_blocked "open";
  while_blocked "run";
  Eio.Promise.await_exn waiting;
  check bool "the run released the opening probe" true (Sys.file_exists (file "returned"));
  command "warm"
;;

(* Both channels pass the initial capacity check. The second one has
   already sent a frame when the first gets its ready line. *)
let test_wait_after_ready ending () =
  let module Remote = Keeper_sandbox_remote in
  with_endpoint_clock @@ fun clock ->
  Eio.Switch.run @@ fun sw ->
  Ssh_stand_in.as_server ~sw @@ fun () ->
  let base_path = temp_dir () in
  let endpoint =
    { build_box with remote_root = "/masc-work"
    ; channel = Firecracker_pool { default_for_new_keepers = true; internet = false } }
  in
  let openssh, _ = openssh_stub ~dir:base_path ~mode:"exit3" endpoint in
  let hold, frame = make_stub ~dir:base_path ~mode:"hold-until-eof" in
  let state keeper_name = Remote.of_openssh ~base_path ~keeper_name openssh in
  let first = state "first" and other = state "other" in
  let file = Filename.concat base_path in
  let gate = file "ready-gate" in
  Unix.mkfifo gate 0o600;
  let signal = Unix.openfile gate [Unix.O_RDWR; Unix.O_NONBLOCK; Unix.O_CLOEXEC] 0 in
  Eio.Switch.on_release sw (fun () -> Unix.close signal);
  let script = file "machine-bin/masc-workspace" in
  save script (Printf.sprintf {|#!/bin/sh
dir=%s
case "$2" in
  open) masc-exec-shim --probe && exec cat ;;
  probe) echo ready && exec masc-exec-shim --probe ;;
  run)
    case "$1" in
      other) echo ready && exec %s ;;
      first)
        if [ ! -e "$dir/first" ]; then
          : > "$dir/first"
          read -r start < "$dir/ready-gate" || exit 1
          echo ready
          : > "$dir/announced"
          %s
        fi
        echo ready && exec masc-exec-shim ;;
      *) exit 1 ;;
    esac ;;
  *) exit 1 ;;
esac
|} (shell_quote base_path) (shell_quote hold)
      (match ending with
       | `Deadline -> {|exec cat > "$dir/unsent"|}
       | `Exit -> "exit 255"));
  Unix.chmod script 0o700;
  let until_file path =
    while not (Sys.file_exists path) do Eio.Time.sleep clock 0.01 done
  in
  let receipts = ref [] in
  let on_receipt receipt = receipts := receipt :: !receipts in
  Eio.Time.with_timeout_exn clock 12.0 @@ fun () ->
  let pending = Eio.Fiber.fork_promise ~sw (fun () ->
    let deadline = match ending with
      | `Deadline -> Some (Monotonic_deadline.after ~seconds:(Remote.dispatch_overhead_sec first +. 3.0))
      | `Exit -> None
    in
    run_request (Remote.runner ?deadline ~on_receipt ~timeout_sec:30.0 first) ~env:[||] ())
  in
  until_file (file "first");
  let holder, set_holder = Eio.Promise.create () in
  Eio.Fiber.fork ~sw (fun () ->
    try Eio.Cancel.sub (fun context ->
      Eio.Promise.resolve set_holder context;
      ignore (run_request (Remote.runner ~timeout_sec:60.0 other) ~env:[||] ()))
    with Eio.Cancel.Cancelled _ -> ());
  let holder = Eio.Promise.await holder in
  until_file (frame ^ ".pid");
  write_all signal "ready\n";
  until_file (file "announced");
  ignore (Eio.Promise.await_exn pending);
  let expected = match ending with
    | `Deadline -> Remote.Request_withheld_at_deadline
    | `Exit -> Remote.Connection_not_ready
  in
  check bool "the request was never sent while the other still held the slot" true
    (!receipts = [Remote.Execution_unavailable expected]);
  Eio.Cancel.cancel holder Exit;
  let status, _, stderr = run_request (Remote.runner ~timeout_sec:2.0 first) ~env:[||] () in
  check status_testable ("both slots returned: " ^ stderr) (Unix.WEXITED 3) status;
  match ending with
  | `Deadline -> check int "no input byte reached the expired command" 0 (Unix.stat (file "unsent")).st_size
  | `Exit -> ()
;;

let test_pool_limits_and_probes () =
  with_endpoint_clock @@ fun clock ->
  Eio.Switch.run @@ fun sw ->
  Ssh_stand_in.as_server ~sw @@ fun () ->
  let base_path = temp_dir () in
  let endpoint = { build_box with remote_root = "/masc-work"
    ; channel = Firecracker_pool { default_for_new_keepers = true; internet = false } } in
  let openssh, frame_path = openssh_stub ~dir:base_path ~mode:"hold-until-eof" endpoint in
  let script = Filename.concat base_path "machine-bin/masc-workspace" in
  save script {|#!/bin/sh
case "$2" in
  open) masc-exec-shim --probe && exec cat ;;
  probe) echo ready && exec masc-exec-shim --probe ;;
  run) echo ready && exec masc-exec-shim ;;
  *) exit 1 ;;
esac
|};
  Unix.chmod script 0o700;
  let holding = Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name:"first" openssh in
  (* Disable the creation default while Keepers remain on this endpoint. *)
  let manual =
    { openssh with endpoint =
        { endpoint with channel = Firecracker_pool { default_for_new_keepers = false; internet = true } } }
  in
  let state = Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name:"second" manual in
  let fleet assigned_keepers = Keeper_sandbox_remote.openssh_probe ~base_path ~assigned_keepers manual in
  (* Shorter than a guest may take to boot. The wait for a slot still ends
     while a guest that is up could finish a command. *)
  check_endpoint_limit ~clock ~frame_path ~holding ~state
    ~deadline_sec:(Keeper_sandbox_remote.dispatch_overhead_sec state +. 0.3);
  (match fleet [ "second" ] with
   | Probe_not_asked -> ()
   | _ -> fail "a blocked Keeper borrowed an unrelated probe");
  (match fleet [ "first"; "second" ] with
   | Probe_answered _ -> ()
   | _ -> fail "the pool did not show its actual guest's answer");
  Sys.remove script;
  ignore (Keeper_sandbox_remote.check_endpoint_preflight state);
  (match fleet [ "second"; "first" ], fleet [ "first" ] with
   | Probe_failed _, Probe_answered _ -> ()
   | _ -> fail "the latest failure was hidden or crossed into another Keeper")
;;

(* The first request to a machine waits for it as long as the setting says. This
   guest takes seven seconds to boot. *)
let test_a_slow_machine_has_the_time_that_is_set () =
  with_ssh_server @@ fun () ->
  let first_request () =
    let base_path = temp_dir () in
    let endpoint = { build_box with remote_root = "/masc-work"
      ; channel = Firecracker_pool { default_for_new_keepers = false; internet = false } } in
    let openssh, _ = openssh_stub ~dir:base_path ~mode:"exit3" endpoint in
    let script = Filename.concat base_path "machine-bin/masc-workspace" in
    save script {|#!/bin/sh
case "$2" in
  open) sleep 7; masc-exec-shim --probe && exec cat ;;
  probe) echo ready && exec masc-exec-shim --probe ;;
  run) echo ready && exec masc-exec-shim ;;
  *) exit 1 ;;
esac
|};
    Unix.chmod script 0o700;
    let state = Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name:"keeper-a" openssh in
    run_request (Keeper_sandbox_remote.runner ~timeout_sec:2.0 state) ~env:[||] ()
  in
  let status, _, stderr = first_request () in
  check status_testable ("the command ran in the guest: " ^ stderr) (Unix.WEXITED 3) status;
  Masc_test_deps.with_saved_value Env_config_sandbox.Runtime.answer_timeout_sec_env "1"
  @@ fun () ->
  let status, _, _ = first_request () in
  check status_testable "a machine that needs longer runs nothing" (Unix.WEXITED 1) status
;;

let test_trusted_remote_timeout_retains_receipt () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"timeout-receipt" in
  let observed = ref None in
  let runner = Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe
      ~on_receipt:(fun receipt -> observed := Some receipt)
      ~timeout_sec:2.0 (make_state ~base_path ~cli) in
  (match runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
           ~argv:["/bin/true"] ~env:[||] ~cwd:None with
   | Masc_exec.Sandbox_target.Transport_failed _ -> ()
   | Ran _ -> fail "remote timeout became a successful transport result");
  match !observed with
  | Some (Keeper_sandbox_remote.Execution_observed (receipt, outcome)) ->
    check bool "actual timeout outcome retained" true outcome.timed_out;
    check (option int) "remote signal retained" (Some 15) outcome.signal;
    check bool "same response's child acknowledgement retained" true
      (receipt.mode = Exec_ssh_protocol.Observe
       && receipt.boundary = Exec_ssh_protocol.Sandbox_applied)
  | _ -> fail "validated remote timeout was mislabeled as missing transport evidence"
;;

let test_missing_and_invalid_receipts_keep_actual_status () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  List.iter (fun fixture ->
    let cli, _ = make_stub ~dir:base_path ~mode:fixture in
    let observed = ref None in
    let runner = Keeper_sandbox_remote.runner
        ~on_receipt:(fun receipt -> observed := Some receipt)
        ~timeout_sec:2.0 (make_state ~base_path ~cli) in
    let status, _, _ = run_request runner () in
    check status_testable "receipt loss never rewrites payload exit" (Unix.WEXITED 3) status;
    match fixture, !observed with
    | "exit3", Some (Keeper_sandbox_remote.Execution_unavailable Peer_receipt_missing)
    | "bad-receipt", Some (Keeper_sandbox_remote.Execution_unavailable (Invalid_receipt _)) -> ()
    | _ -> fail "missing or malformed receipt became caller-inferred execution")
    ["exit3"; "bad-receipt"]
;;

let test_shim_refusal_preserves_its_distinct_observation () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  List.iter (fun fixture ->
    let cli, _ = make_stub ~dir:base_path ~mode:fixture in
    let observed = ref None in
    let runner = Keeper_sandbox_remote.runner
        ~on_receipt:(fun receipt -> observed := Some receipt)
        ~timeout_sec:2.0 (make_state ~base_path ~cli) in
    (match runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
             ~argv:["/bin/true"] ~env:[||] ~cwd:None with
     | Masc_exec.Sandbox_target.Transport_failed _ -> ()
     | Ran _ -> fail "shim refusal became a child result");
    match fixture, !observed with
    | ("shim-error" | "shim-error-invalid"),
      Some (Keeper_sandbox_remote.Execution_unavailable Shim_refused_without_receipt) -> ()
    | "shim-error-receipt", Some (Keeper_sandbox_remote.Execution_observed (_, outcome))
      when Option.is_some outcome.shim_error -> ()
    | _ -> fail "shim refusal lost the distinction from a child exit")
    ["shim-error"; "shim-error-invalid"; "shim-error-receipt"]
;;

(* A group check run is no Keeper's: its frame carries no GitHub login and no
   commit names, is jailed at the root the run names, and leaves a Keeper on
   the same endpoint with no standing and no dispatch of its own. *)
let test_check_box_requests_belong_to_no_keeper () =
  with_ssh_server @@ fun () ->
  let base_path = temp_dir () in
  let endpoint : Exec_ssh_endpoint.t =
    { name = "web-checker"; host = "checker.invalid"; user = "masc"; port = 22
    ; identity_file = "key"; known_hosts_file = "hosts"
    ; remote_root = "/srv/masc"; connect_timeout_sec = 1
    ; max_concurrent_sessions = 1; env_allowlist = [ "LANG" ]
    ; channel = Exec_ssh_endpoint.Shell; tenant = None
    ; private_home = false; allowed_paths = [] }
  in
  let openssh, frame_path = openssh_stub ~dir:base_path ~mode:"exit3" endpoint in
  let box = Keeper_sandbox_remote.of_check_box ~base_path openssh in
  check string "the box keeps the declared root" "/srv/masc"
    (Keeper_sandbox_remote.check_box_remote_root box);
  let runner request_root =
    Keeper_sandbox_remote.check_box_runner ~request_root ~timeout_sec:2.0 box
  in
  let run_root = "/srv/masc/.masc-checks/run-1" in
  let run =
    match runner run_root with
    | Ok run -> run
    | Error error -> fail error
  in
  let status, stdout, stderr = run_request run () in
  check status_testable ("stub dispatch ran: " ^ stderr) (Unix.WEXITED 3) status;
  check string "stdout" "guest-out" stdout;
  (match Exec_ssh_protocol.decode_request (read_file frame_path) with
   | Error error -> fail error
   | Ok (request, _) ->
     check string "the request is jailed at the run's folder" run_root request.remote_root;
     check string "the default cwd is the run's folder" run_root request.cwd;
     check (list (pair string string))
       "no GitHub login and no commit names, then allowlisted caller env"
       [ "GIT_TERMINAL_PROMPT", "0"; "LANG", "C" ]
       request.env;
     check bool "a check run writes" true (request.mode = Exec_ssh_protocol.Effect));
  let _, _, _ = run_request run ~cwd:(Some (run_root ^ "/harness")) () in
  (match Exec_ssh_protocol.decode_request (read_file frame_path) with
   | Error error -> fail error
   | Ok (request, _) ->
     check string "a cwd below the run's folder is kept" (run_root ^ "/harness") request.cwd);
  let refused cwd =
    match
      run ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
        ~argv:[ "true" ] ~env:[||] ~cwd:(Some cwd)
    with
    | Masc_exec.Sandbox_target.Transport_failed { reason; _ } -> reason
    | Masc_exec.Sandbox_target.Ran _ -> fail ("a cwd outside the run's folder ran: " ^ cwd)
  in
  List.iter
    (fun cwd ->
       let reason = refused cwd in
       check bool ("refused " ^ cwd ^ ": " ^ reason) true
         (String.length reason > 0))
    [ "/srv/masc"; "/srv/masc/keeper-a"; run_root ^ "/../run-2"; "harness" ];
  List.iter
    (fun request_root ->
       match runner request_root with
       | Ok _ -> fail ("a run root outside the endpoint root was accepted: " ^ request_root)
       | Error _ -> ())
    [ "/srv"; "/srv/masc-other"; "/srv/masc/../etc"; ".masc-checks/run-1" ];
  (match runner "/srv/masc" with
   | Ok _ -> ()
   | Error error -> fail ("the endpoint root itself is a run root: " ^ error));
  check bool "the check run left no Keeper a standing" true
    (Option.is_none
       (Keeper_sandbox_remote.lane_standing ~base_path ~keeper_name:"keeper-a"));
  check bool "no Keeper on the endpoint is shown the check run's dispatch" true
    (Option.is_none
       (Keeper_sandbox_remote.report_openssh ~keeper_name:"keeper-a" ~base_path
          openssh).last_dispatch)
;;

let test_openssh_observation_reads_the_dispatch_cache () =
  with_ssh_server @@ fun () ->
  let base_path = temp_dir () in
  let endpoint : Exec_ssh_endpoint.t =
    { name = "observed-box"; host = "fleet.invalid"; user = "masc"; port = 22
    ; identity_file = "key"; known_hosts_file = "hosts"
    ; remote_root = "/srv/masc"; connect_timeout_sec = 1
    ; max_concurrent_sessions = 1; env_allowlist = [ "LANG" ]
    ; channel = Exec_ssh_endpoint.Shell; tenant = None
    ; private_home = false; allowed_paths = [] }
  in
  let openssh, _ = openssh_stub ~dir:base_path ~mode:"exit3" endpoint in
  let probe ~base_path = Keeper_sandbox_remote.openssh_probe ~base_path ~assigned_keepers:[] openssh in
  (match probe ~base_path with
   | Probe_not_asked -> ()
   | _ -> fail "an unused endpoint cannot have a probe observation");
  let state =
    Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name:"keeper-a"
      openssh
  in
  let status, _, stderr = run_request (Keeper_sandbox_remote.runner ~timeout_sec:2.0 state) () in
  check status_testable ("stub dispatch ran: " ^ stderr) (Unix.WEXITED 3) status;
  Sys.remove openssh.ssh_bin;
  let observed =
    Keeper_sandbox_remote.report_openssh ~keeper_name:"keeper-a" ~base_path openssh
  in
  (match observed.probe, observed.last_dispatch with
   | Probe_answered _, Some (Payload_finished _) -> ()
   | _ -> fail "the observation must contain the dispatch's probe and outcome");
  check bool "the endpoint's probe is the one the report shows" true
    (probe ~base_path = observed.probe);
  check string "cached observation is exactly the runner's report"
    (Yojson.Safe.to_string (Keeper_tool_lane_status.json_of_report (Keeper_sandbox_remote.report state)))
    (Yojson.Safe.to_string (Keeper_tool_lane_status.json_of_report observed));
  let assert_unobserved label report =
    (match report.Keeper_sandbox_remote.probe with
     | Probe_not_asked -> ()
     | _ -> fail (label ^ " inherited another endpoint's probe"));
    check bool (label ^ " has no inherited dispatch") true
      (Option.is_none report.last_dispatch)
  in
  List.iter
    (fun (label, changed) ->
       assert_unobserved (label ^ " projection")
         (Keeper_sandbox_remote.report_openssh ~keeper_name:"keeper-a" ~base_path
            changed);
       let runner = Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name:"keeper-a" changed in
       assert_unobserved (label ^ " runner") (Keeper_sandbox_remote.report runner))
    [ "host", { openssh with endpoint = { endpoint with host = "changed.invalid" } }
    ; "user", { openssh with endpoint = { endpoint with user = "other-user" } }
    ; "port", { openssh with endpoint = { endpoint with port = 2222 } }
    ; "root", { openssh with endpoint = { endpoint with remote_root = "/new-root" } }
    ; "key declaration", { openssh with endpoint = { endpoint with identity_file = "new-key" } }
    ; "key transport", { openssh with identity_file = "resolved-new-key" }
    ; "host pin", { openssh with known_hosts_file = "resolved-new-hosts" }
    ; "allowlist", { openssh with endpoint = { endpoint with env_allowlist = [ "TERM" ] } }
    ; "paths", { openssh with endpoint = { endpoint with allowed_paths = [ "/app" ] } }
    ; "home policy", { openssh with endpoint = { endpoint with private_home = true } }
    ; "SSH binary", { openssh with ssh_bin = "another-ssh" }
    ];
  (match probe ~base_path:(base_path ^ "-other") with
   | Probe_not_asked -> ()
   | _ -> fail "another workspace cannot see this workspace's observation")
;;

let test_shared_openssh_dispatches_belong_to_their_keepers () =
  with_ssh_server @@ fun () ->
  let base_path = temp_dir () in
  let openssh, _ =
    openssh_stub ~dir:base_path ~mode:"receipt"
      { name = "shared-box"; host = "fleet.invalid"; user = "masc"; port = 22
      ; identity_file = "key"; known_hosts_file = "hosts"
      ; remote_root = "/srv/masc"; connect_timeout_sec = 1
      ; max_concurrent_sessions = 2; env_allowlist = [ "LANG" ]
      ; channel = Exec_ssh_endpoint.Shell; tenant = None
      ; private_home = false; allowed_paths = [] }
  in
  let state keeper_name =
    Keeper_sandbox_remote.of_openssh ~base_path ~keeper_name openssh
  in
  let keeper_a = state "keeper-a" and keeper_b = state "keeper-b" in
  let report keeper_name =
    Keeper_sandbox_remote.report_openssh ~keeper_name ~base_path openssh
  in
  let expect_status label expected report =
    match report.Keeper_sandbox_remote.last_dispatch with
    | Some (Payload_finished { status; _ }) -> check status_testable label expected status
    | Some (Dispatch_failed _) | None -> fail (label ^ ": expected a completed dispatch")
  in
  let status_a, _, _ =
    run_request (Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Effect
      ~timeout_sec:2.0 keeper_a) ()
  in
  check status_testable "keeper A actually ran" (Unix.WEXITED 7) status_a;
  (match (report "keeper-b").probe with
   | Probe_answered _ -> ()
   | Probe_not_asked | Probe_failed _ -> fail "endpoint probe should be shared");
  check bool "keeper B has not dispatched" true
    (Option.is_none (report "keeper-b").last_dispatch);
  let status_b, _, _ =
    run_request (Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe
      ~timeout_sec:2.0 keeper_b) ()
  in
  check status_testable "keeper B actually ran" (Unix.WEXITED 0) status_b;
  expect_status "keeper A keeps its own result" (Unix.WEXITED 7) (report "keeper-a");
  expect_status "keeper B sees its own result" (Unix.WEXITED 0) (report "keeper-b");
  expect_status "runner A agrees with its projection" (Unix.WEXITED 7)
    (Keeper_sandbox_remote.report keeper_a)
;;

(* --- request acceptance frame --- *)

let run_with_stderr_chunks mode =
  let base_path = temp_dir () in
  let cli, frame_path = make_stub ~dir:base_path ~mode in
  let observed = ref [] in
  let chunks = Buffer.create 64 in
  let runner = Keeper_sandbox_remote.runner
      ~on_receipt:(fun receipt -> observed := receipt :: !observed)
      ~timeout_sec:2.0 (make_state ~base_path ~cli) in
  let outcome =
    runner ~on_stdout_chunk:None
      ~on_stderr_chunk:(Some (Buffer.add_string chunks))
      ~stdin_content:None ~argv:["/bin/true"] ~env:[||] ~cwd:None
  in
  let asked =
    match Exec_ssh_protocol.decode_request (read_file frame_path) with
    | Ok (request, _) -> request.Exec_ssh_protocol.acceptance_frame
    | Error error -> fail error
  in
  outcome, !observed, Buffer.contents chunks, asked
;;

let test_acceptance_frame_is_asked_only_of_a_shim_that_advertises_it () =
  with_eio @@ fun () ->
  let _, _, _, plain = run_with_stderr_chunks "exit3" in
  check bool "a shim whose probe lists nothing is not asked" false plain;
  let _, _, _, advertising = run_with_stderr_chunks "accept-ok" in
  check bool "a shim that lists request_acceptance_frame is asked" true advertising
;;

let test_acceptance_frame_never_reaches_the_payload_stderr () =
  with_eio @@ fun () ->
  List.iter (fun mode ->
    match run_with_stderr_chunks mode with
    | Masc_exec.Sandbox_target.Ran { stderr; status; _ }, _, streamed, true ->
      check status_testable (mode ^ ": the payload status is the real one")
        (Unix.WEXITED 3) status;
      check string (mode ^ ": the stderr result starts at the payload") "guest-err" stderr;
      check string (mode ^ ": the streamed stderr starts at the payload") "guest-err" streamed
    | _ -> fail (mode ^ ": the run did not finish as a payload result"))
    ["accept-ok"; "accept-split"]
;;

(* A line the transport printed ahead of the shim is the caller's, in its
   place; the frame behind it is not. *)
let test_a_transport_line_ahead_of_the_frame_stays_and_the_frame_goes () =
  with_eio @@ fun () ->
  match run_with_stderr_chunks "accept-preamble" with
  | Masc_exec.Sandbox_target.Ran { stderr; _ }, observed, streamed, true ->
    let expected = "Warning: transport line\nguest-err" in
    check string "the result keeps the line and drops the frame" expected stderr;
    check string "the stream keeps the line and drops the frame" expected streamed;
    check bool "a run that finished leaves no unknown effect behind" true
      (List.for_all (function
         | Keeper_sandbox_remote.Execution_unavailable (Transport_unavailable _) -> false
         | _ -> true) observed)
  | _ -> fail "the run did not finish as a payload result"
;;

(* A payload may start with a record separator of its own. When the request
   asked for a frame and the first bytes are not one, nothing is lost. *)
let test_a_head_that_is_not_the_frame_stays_payload () =
  with_eio @@ fun () ->
  match run_with_stderr_chunks "accept-rs-payload" with
  | Masc_exec.Sandbox_target.Ran { stderr; _ }, _, streamed, true ->
    let expected = "\x1e{\"not\":\"a frame\"}\x1eguest-err" in
    check string "the result keeps every payload byte" expected stderr;
    check string "the stream keeps every payload byte" expected streamed
  | _ -> fail "the run did not finish as a payload result"
;;

(* The stream gives up on a frame that starts past the bound, so the text the
   host reads afterwards must not take it out either: what the caller gets is
   the same on both paths. *)
let test_a_frame_past_the_bound_is_kept_by_the_stream_and_the_result () =
  with_eio @@ fun () ->
  match run_with_stderr_chunks "accept-long-preamble" with
  | Masc_exec.Sandbox_target.Ran { stderr; _ }, _, streamed, true ->
    let frame = Exec_ssh_protocol.render_acceptance_frame Exec_ssh_protocol.newest in
    check bool "the result still carries the frame" true (contains frame stderr);
    check bool "the stream still carries the frame" true (contains frame streamed);
    check string "both paths show the caller the same bytes" streamed stderr
  | _ -> fail "the run did not finish as a payload result"
;;

let test_acceptance_evidence_stays_with_an_unknown_effect () =
  with_eio @@ fun () ->
  List.iter (fun (mode, expected, wire_word) ->
    match run_with_stderr_chunks mode with
    | Masc_exec.Sandbox_target.Transport_failed { stderr; _ }, [observation], streamed, _ ->
      check bool (mode ^ ": no frame byte reaches the caller") false
        (String.contains stderr '\x1e' || String.contains streamed '\x1e');
      (match observation with
       | Keeper_sandbox_remote.Execution_unavailable
           (Keeper_sandbox_remote.Transport_unavailable evidence) ->
         check bool (mode ^ ": the evidence is what the wire showed") true
           (evidence = expected);
         check bool (mode ^ ": it reaches the tool result") true
           (contains (Printf.sprintf "\"acceptance_frame\":\"%s\"" wire_word)
              (Yojson.Safe.to_string
                 (Keeper_sandbox_remote.execution_observation_to_yojson observation)))
       | _ -> fail (mode ^ ": a dead wire was not an unknown effect"))
    | _ -> fail (mode ^ ": the dead wire did not fail as a transport"))
    [ "accept-die", Keeper_sandbox_remote.Acceptance_read, "read"
    ; "accept-silent", Keeper_sandbox_remote.Acceptance_not_read, "not_read"
    ; "accept-partial", Keeper_sandbox_remote.Acceptance_not_read, "not_read"
    ; "die", Keeper_sandbox_remote.Acceptance_not_asked, "not_asked" ]
;;

let check_large_receipt observed ~refused =
  let receipt, trailer = match observed with
    | [Keeper_sandbox_remote.Execution_observed (receipt, trailer)] -> receipt, trailer
    | [Keeper_sandbox_remote.Execution_unavailable _] | [] | _ :: _ :: _ ->
      fail "large control frame lost its execution receipt"
  in
    check bool "complete observed syscall list" true
      (trailer.observed_syscalls = large_observations ());
    check bool "receipt retains requested mode and actual boundary" true
      (receipt = Exec_ssh_protocol.{mode=Observe;
        boundary=(if refused then Refused else Sandbox_applied)});
    if refused then check (option int) "large refusal is complete"
      (Some (String.length (large_refusal ()))) (Option.map String.length trailer.shim_error)

let test_large_trailer_is_separate_from_payload_preview () =
  with_eio @@ fun () ->
  List.iter (fun refused ->
    let base_path = temp_dir () in
    let mode = if refused then "accept-large-refusal" else "accept-large-observe" in
    let cli, _ = make_stub ~dir:base_path ~mode in
    let observed = ref [] and streamed = Buffer.create 32 in
    let state = make_state ~base_path ~cli in
    let runner = Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe
        ~on_receipt:(fun receipt -> observed := receipt :: !observed)
        ~timeout_sec:10. state in
    let result = runner ~on_stdout_chunk:None
        ~on_stderr_chunk:(Some (Buffer.add_string streamed))
        ~stdin_content:None ~argv:["/bin/true"] ~env:[||] ~cwd:None in
    (match refused, result with
     | false, Masc_exec.Sandbox_target.Ran {status;stderr;_} ->
       check status_testable "actual payload exit" (Unix.WEXITED 3) status;
       check string "payload result contains no control JSON" (rs_payload ()) stderr
     | true, Masc_exec.Sandbox_target.Transport_failed {failure;_} ->
       check bool "refused lane" true (failure=Masc_exec.Sandbox_target.Lane_unavailable)
     | true, Masc_exec.Sandbox_target.Ran _
     | false, Masc_exec.Sandbox_target.Transport_failed _ ->
       fail "large trailer changed the completion classification");
    check string "stream contains exactly payload RS bytes" (rs_payload ()) (Buffer.contents streamed);
    check_large_receipt !observed ~refused)
    [false;true]

let test_interactive_large_observe_trailer_is_retained () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"accept-large-observe" in
  let endpoint = make_state ~base_path ~cli in
  let prepared = match Keeper_sandbox_remote.Stdio_request.prepare
      ~mode:Exec_ssh_protocol.Observe ~timeout_sec:10. endpoint
      ~argv:["/bin/true"] ~env:[||] ~cwd:None with
    | Ok prepared -> prepared | Error _ -> fail "interactive fixture preparation failed" in
  let observed = ref [] and streamed = Buffer.create 32 in
  let result = Keeper_sandbox_remote_stdio.with_stdio prepared
      ~on_dispatch:(fun () -> Ok ())
      ~on_receipt:(fun receipt -> observed := receipt :: !observed)
      ~on_stderr_chunk:(Buffer.add_string streamed) ~on_stdout_tail:ignore
      (fun ~input:_ ~output:_ -> ()) in
  (match result with
   | Ok ((), completion) ->
     (match completion.dispatch with
      | Keeper_sandbox_remote.Payload_finished {status;_} ->
        check status_testable "interactive actual exit" (Unix.WEXITED 3) status
      | Keeper_sandbox_remote.Dispatch_failed _ -> fail "interactive large trailer failed")
   | Error _ -> fail "interactive large trailer failed");
  check string "interactive stream excludes all control bytes" (rs_payload ()) (Buffer.contents streamed);
  check_large_receipt !observed ~refused:false

exception Stderr_callback_failed

let test_callback_failure_does_not_discard_received_control () =
  let module Stderr = Keeper_sandbox_remote_stderr in
  let trailer = Exec_ssh_protocol.render_trailer
      {v=V3;exit=Some 3;signal=None;timed_out=false;shim_error=None;observed_syscalls=[]} in
  let state = Stderr.create ~acceptance_frame:false ~on_accepted:ignore
      ~callback:(fun _ -> raise Stderr_callback_failed) () in
  (match Stderr.stream_chunk state ("payload" ^ trailer) with
   | () -> fail "callback failure disappeared"
   | exception Stderr_callback_failed -> ());
  check string "already-received control survives callback failure" trailer (Stderr.tail state)

let test_finite_callback_failure_keeps_payload_and_receipt () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"accept-large-observe" in
  let observed = ref [] and called = ref false in
  let runner = Keeper_sandbox_remote.runner ~mode:Exec_ssh_protocol.Observe
      ~on_receipt:(fun receipt -> observed := receipt :: !observed)
      ~timeout_sec:10. (make_state ~base_path ~cli) in
  let result = runner ~on_stdout_chunk:None
      ~on_stderr_chunk:(Some (fun _ -> called := true; raise Stderr_callback_failed))
      ~stdin_content:None ~argv:["/bin/true"] ~env:[||] ~cwd:None in
  (match result with
   | Masc_exec.Sandbox_target.Ran {status;stderr;_} ->
     check status_testable "actual exit despite callback failure" (Unix.WEXITED 3) status;
     check string "preview retains all payload despite callback failure" (rs_payload ()) stderr
   | Masc_exec.Sandbox_target.Transport_failed _ ->
     fail "finite callback error changed established process-collector behavior");
  check bool "callback did fail" true !called;
  check_large_receipt !observed ~refused:false

let test_missing_carrier_keeps_transport_diagnostic () =
  with_eio @@ fun () ->
  let base_path = temp_dir () in
  let cli, _ = make_stub ~dir:base_path ~mode:"exit3" in
  Unix.unlink cli;
  let runner = Keeper_sandbox_remote.runner ~timeout_sec:2. (make_state ~base_path ~cli) in
  match runner ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
      ~argv:["/bin/true"] ~env:[||] ~cwd:None with
  | Masc_exec.Sandbox_target.Transport_failed {stderr;_} ->
    check bool "missing carrier cause remains visible" true (contains cli stderr)
  | Masc_exec.Sandbox_target.Ran _ -> fail "missing carrier became a payload result"

let () =
  if Array.length Sys.argv > 1 && String.equal Sys.argv.(1) "--container-stub"
  then stub_main ()
  else
    run "keeper_sandbox_remote"
      [ ( "container_exec"
        , [ test_case "concurrent calls retain their own shim receipts" `Quick
              test_receipts_are_owned_by_each_transport_call
          ; test_case "missing and invalid receipts retain actual status" `Quick
              test_missing_and_invalid_receipts_keep_actual_status
          ; test_case "the acceptance frame is asked only of a shim that lists it" `Quick
              test_acceptance_frame_is_asked_only_of_a_shim_that_advertises_it
          ; test_case "the acceptance frame never reaches the payload stderr" `Quick
              test_acceptance_frame_never_reaches_the_payload_stderr
          ; test_case "large control frame is separate from payload preview" `Quick
              test_large_trailer_is_separate_from_payload_preview
          ; test_case "interactive Observe retains the complete large trailer" `Quick
              test_interactive_large_observe_trailer_is_retained
          ; test_case "callback failure preserves already-received control" `Quick
              test_callback_failure_does_not_discard_received_control
          ; test_case "finite callback failure preserves payload and receipt" `Quick
              test_finite_callback_failure_keeps_payload_and_receipt
          ; test_case "missing carrier retains transport diagnostics" `Quick
              test_missing_carrier_keeps_transport_diagnostic
          ; test_case "a transport line ahead of the frame stays" `Quick
              test_a_transport_line_ahead_of_the_frame_stays_and_the_frame_goes
          ; test_case "a frame past the bound is the same on both paths" `Quick
              test_a_frame_past_the_bound_is_kept_by_the_stream_and_the_result
          ; test_case "a head that is not the frame stays payload" `Quick
              test_a_head_that_is_not_the_frame_stays_payload
          ; test_case "acceptance evidence stays with an unknown effect" `Quick
              test_acceptance_evidence_stays_with_an_unknown_effect
          ; test_case "shim refusals remain distinct from child exits" `Quick
              test_shim_refusal_preserves_its_distinct_observation
          ; test_case "remote timeout retains its trusted receipt" `Quick
              test_trusted_remote_timeout_retains_receipt
          ; test_case "interrupted wire retains unknown receipt" `Quick
              test_interrupted_wire_publishes_unknown_receipt
          ; test_case "a cancelled request ends its transport process" `Quick
              test_cancelled_request_ends_its_transport_process
          ; test_case "a full endpoint withholds a request at its deadline" `Quick
              test_a_full_endpoint_withholds_a_request_at_its_deadline
          ; test_case "a waiting VM leaves the pool command slot to a running VM" `Quick
              test_pool_wait_does_not_occupy_the_command_slot
          ; test_case "a deadline after ready returns both pool slots without sending" `Quick
              (test_wait_after_ready `Deadline)
          ; test_case "an SSH exit after ready ends the pool wait without sending" `Quick
              (test_wait_after_ready `Exit)
          ; test_case "pool sessions share admission and report only assigned probes" `Quick
              test_pool_limits_and_probes
          ; test_case "transport + probe argv" `Quick test_transport_and_probe_argv
          ; test_case "latest probe and boot comparison" `Quick test_fresh_probe_and_boot_comparison
          ; test_case "the outdated warning follows the shim's source" `Quick
              test_the_outdated_warning_follows_the_shims_source
          ; test_case "the fleet compares a machine's shim by its source" `Quick
              test_the_fleet_compares_a_machines_shim_by_its_source
          ; test_case "shared endpoint probes cannot reorder boots" `Quick test_concurrent_probes_do_not_reorder_boots
          ; test_case "concurrent failed probes share one result" `Quick test_concurrent_failed_probes_are_shared
          ; test_case "forced preflights share only a new probe" `Quick test_forced_preflights_share_only_a_new_probe
          ; test_case "cancelled probe waiter leaves lock reusable" `Quick test_cancelled_probe_waiter_releases_ownership
          ; test_case "cancelled probe owner leaves lock reusable" `Quick test_cancelled_probe_owner_releases_ownership
          ; test_case "caller cannot replace runner-owned env" `Quick
              test_caller_cannot_replace_runner_owned_env
          ; test_case "probe prefers probe_prefix when present" `Quick
              test_container_exec_probe_argv_prefers_probe_prefix
          ; test_case "openssh command stays one word" `Quick
              test_openssh_command_stays_one_word
          ; test_case "pool routes follow the Keeper principal" `Quick test_pool_follows_the_principal
          ; test_case "a slow machine has the time that is set" `Quick
              test_a_slow_machine_has_the_time_that_is_set
          ; test_case "an outdated shim's repair is the transport's" `Quick
              test_the_outdated_shim_repair_is_the_transports
          ; test_case "the outdated-shim warning names the microVM repair" `Quick
              test_the_outdated_shim_warning_names_the_microvm_repair
          ; test_case "binary transport retains complete raw bytes" `Quick test_binary_stdout_is_complete_and_not_rewritten
          ; test_case "text output keeps guest paths" `Quick
              test_text_output_keeps_guest_paths
          ; test_case "frame, exit and injected env" `Quick
              test_frame_exit_and_injected_env
          ; test_case "default cwd is the request root" `Quick
              test_default_cwd_is_the_request_root
          ; test_case "Docker rejects relative cwd" `Quick
              test_docker_relative_cwd_is_rejected
          ; test_case "the requested mode travels in the frame" `Quick
              test_the_requested_mode_travels_in_the_frame
          ; test_case "microVM guest_local is refused before transport" `Quick
              test_microvm_guest_local_is_never_sent
          ; test_case "SSH guest_local retains its private-home boundary" `Quick
              test_ssh_guest_local_still_requires_private_home
          ; test_case "SSH observe keeps the judge on a shared account" `Quick
              test_ssh_observe_requires_private_home
          ; test_case "guest target refuses before acquiring a microVM" `Quick
              test_guest_target_refuses_guest_local_before_runtime_acquisition
          ; test_case "unattached lanes name who acts by profile" `Quick
              test_unattached_lanes_name_who_acts_by_profile
          ; test_case "observe support is what the shim advertises" `Quick
              test_observe_support_is_what_the_shim_advertises
          ; test_case "a v2 shim gets no command" `Quick test_a_v2_shim_gets_no_command
          ; test_case "an effect command waits for a shim with the box" `Quick
              test_an_effect_command_waits_for_a_shim_with_the_box
          ; test_case "the lane report is what the last dispatch said" `Quick
              test_the_lane_report_is_what_the_last_dispatch_said
          ; test_case "the lane status names who acts" `Quick
              test_the_lane_status_names_who_acts
          ; test_case "the lane status names a shim from another source" `Quick
              test_the_lane_status_names_a_shim_from_another_source
          ; test_case "SSH observation reads the dispatch cache" `Quick
              test_openssh_observation_reads_the_dispatch_cache
          ; test_case "check box requests belong to no Keeper" `Quick
              test_check_box_requests_belong_to_no_keeper
          ; test_case "shared SSH dispatches belong to their Keepers" `Quick
              test_shared_openssh_dispatches_belong_to_their_keepers
          ; test_case "lane error codes" `Quick test_lane_error_codes
          ; test_case "preflight unreachable names the guest" `Quick
              test_preflight_unreachable_names_the_guest
          ] )
      ]
