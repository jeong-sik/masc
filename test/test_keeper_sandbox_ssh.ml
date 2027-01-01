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
      if got = 0 then failwith "ssh stub: truncated frame" else loop (offset + got)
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
  Fun.protect ~finally:(fun () -> close_in ic) (fun () ->
    really_input_string ic (in_channel_length ic))
;;

(* One ssh that this host started. *)
type dial =
  { pid : int
  ; args : string list
  }

let is_login dial = List.mem "ControlMaster=yes" dial.args

(* A login asks the shim's version too, as the first thing it does. *)
let is_probe dial =
  (not (is_login dial)) && String.ends_with ~suffix:"--probe" (List.hd (List.rev dial.args))
;;

let dials_path frame_path = frame_path ^ ".ssh"

let save_dial frame_path { pid; args } =
  let line =
    `Assoc [ "pid", `Int pid; "args", `List (List.map (fun arg -> `String arg) args) ]
    |> Yojson.Safe.to_string
  in
  Out_channel.with_open_gen
    [ Open_wronly; Open_append; Open_creat; Open_binary ] 0o600 (dials_path frame_path)
    (fun channel -> Out_channel.output_string channel (line ^ "\n"))
;;

let dials frame_path =
  let of_line line =
    let open Yojson.Safe.Util in
    let json = Yojson.Safe.from_string line in
    { pid = member "pid" json |> to_int
    ; args = member "args" json |> to_list |> List.map to_string
    }
  in
  if Sys.file_exists (dials_path frame_path)
  then List.map of_line (In_channel.with_open_bin (dials_path frame_path) In_channel.input_lines)
  else []
;;

(* A request that arrived although the machine never said it was ready. ssh
   accepts the bytes long before the machine's shell runs. *)
let save_early_request frame_path ~within =
  match Unix.select [ Unix.stdin ] [] [] within with
  | [], _, _ -> ()
  | _ :: _, _, _ ->
    if Unix.read Unix.stdin (Bytes.create 1) 0 1 > 0 then save frame_path "sent early"
;;

let waiting_path frame_path = frame_path ^ ".waiting"

(* The file appears whole: a test may act as soon as it is there. *)
let save_waiting frame_path pid =
  let path = waiting_path frame_path in
  save (path ^ ".part") (string_of_int pid);
  Sys.rename (path ^ ".part") path
;;

let waiting_pid frame_path = int_of_string (read_file (waiting_path frame_path))

let gone pid =
  match Unix.kill pid 0 with
  | () -> false
  | exception Unix.Unix_error (Unix.ESRCH, _, _) -> true
;;

let release_path frame_path = frame_path ^ ".release"

(* Much longer than any test waits. *)
let forever_sec = 600.0

(* Longer than a login and the start of a command are given of a deadline. The
   connection to a pool of VMs stays open while a VM without work ends, so it
   is a command that waits for the next boot. *)
let vm_boot_sec = 7.0

(* What ssh does before the machine's shell runs a command. It is a child of
   the ssh, whose pid the shim keeps. *)
let client_main () =
  let frame_path = Sys.argv.(2) and mode = Sys.argv.(3) in
  let ssh = Unix.getppid () in
  let dial = { pid = ssh; args = Array.to_list (Array.sub Sys.argv 4 (Array.length Sys.argv - 4)) } in
  save_dial frame_path dial;
  match mode, is_login dial, is_probe dial with
  | "mute-login", true, _ ->
    ignore (Unix.select [ Unix.stdin ] [] [] forever_sec);
    exit 255
  | "session-refused", false, false ->
    save_early_request frame_path ~within:0.2;
    write_all Unix.stderr "Session open refused by peer";
    exit 255
  | "other-line", false, false ->
    write_all Unix.stdout "Welcome to build-box\n";
    save_early_request frame_path ~within:forever_sec;
    exit 1
  | "silent", false, false ->
    save_waiting frame_path ssh;
    save_early_request frame_path ~within:forever_sec;
    exit 1
  | "slow-start", false, false -> Unix.sleepf 1.5
  | "vm-boot", false, false -> Unix.sleepf vm_boot_sec
  | _ -> ()
;;

(* The machine's shim. *)
let stub_main () =
  let frame_path = Sys.argv.(2) in
  let mode = Sys.argv.(3) in
  if Array.mem "--probe" Sys.argv
  then (
    write_all Unix.stdout
      (Exec_ssh_protocol.render_probe
         { name = "masc-exec-shim"
         ; version = string_of_int Exec_ssh_protocol.protocol_version ^ ".0.0"
         ; capabilities = [ Exec_ssh_protocol.effect_box_capability ]
         ; release = None
         ; source_identity = None
         ; boot_id = None
         } ^ "\n");
    exit 0);
  let header = read_exact Unix.stdin 8 in
  let body_len =
    Bytes.get_int64_be (Bytes.unsafe_of_string header) 0 |> Int64.to_int
  in
  let frame = header ^ read_exact Unix.stdin body_len in
  save frame_path frame;
  let trailer ?exit ?signal ?(timed_out = false) ?shim_error () =
    Exec_ssh_protocol.render_trailer
      { v = Exec_ssh_protocol.newest
      ; exit
      ; signal
      ; timed_out
      ; shim_error
      ; observed_syscalls = []
      }
  in
  match mode with
  | "slow-start" | "vm-boot" ->
    write_all Unix.stderr (trailer ~exit:0 ());
    exit 0
  | "exit3" ->
    write_all Unix.stdout "remote-out";
    write_all Unix.stderr ("remote-err" ^ trailer ~exit:3 ());
    exit 0
  | "signal9" ->
    write_all Unix.stderr (trailer ~signal:9 ());
    exit 0
  | "remote-timeout" ->
    write_all Unix.stderr (trailer ~timed_out:true ());
    exit 0
  | "shim-error" ->
    write_all Unix.stderr
      (trailer ~shim_error:"remote_ssh_path_jail_violation: outside root" ());
    exit 1
  | "path-output" ->
    let remote = "/srv/masc/playground/keeper-a/src/main.ml" in
    write_all Unix.stdout ("out=" ^ remote);
    write_all Unix.stderr ("err=" ^ remote ^ trailer ~exit:0 ());
    exit 0
  | "malformed" ->
    write_all Unix.stderr "remote-err\x1ebad\x1e";
    exit 0
  | "connection-lost" ->
    write_all Unix.stderr "connection reset";
    exit 255
  | "block" ->
    save_waiting frame_path (Unix.getpid ());
    (* The request has been read, so what is left to read is the end. *)
    ignore (Unix.select [ Unix.stdin ] [] [] forever_sec);
    exit 0
  | "lingers" ->
    (match Exec_ssh_protocol.decode_request frame with
     | Ok (_, "first") ->
       (* Not even the end of its input stops this one. *)
       save_waiting frame_path (Unix.getpid ());
       while not (Sys.file_exists (release_path frame_path)) do
         Unix.sleepf 0.01
       done;
       exit 0
     | Ok (_, _) ->
       write_all Unix.stdout
         (if gone (waiting_pid frame_path) then "the first is gone" else "the first still runs");
       write_all Unix.stderr (trailer ~exit:0 ());
       exit 0
     | Error error -> failwith error)
  | other -> failwith ("unknown ssh stub mode: " ^ other)
;;

let shell_quote s = "'" ^ String.concat "'\\''" (String.split_on_char '\'' s) ^ "'"

let with_env key value f =
  let previous = Sys.getenv_opt key in
  Unix.putenv key value;
  Fun.protect
    ~finally:(fun () -> Unix.putenv key (Option.value previous ~default:""))
    f
;;

let temp_dir () =
  let path = Filename.temp_file "masc-ssh-runner-" "" in
  Sys.remove path;
  Unix.mkdir path 0o700;
  path
;;

let endpoint : Exec_ssh_endpoint.t =
  { name = "build-box"
  ; host = "build.example"
  ; user = "masc"
  ; port = 2222
  ; identity_file = ".masc/ssh/build-box.key"
  ; known_hosts_file = ".masc/ssh/known_hosts.d/build-box"
  ; remote_root = "/srv/masc/playground"
  ; connect_timeout_sec = 1
  ; max_concurrent_sessions = 2
  ; env_allowlist = [ "LANG"; "PATH" ]
  ; channel = Exec_ssh_endpoint.Shell; tenant = None
  ; private_home = false
  ; allowed_paths = []
  }
;;

(* An ssh of its own for every mode, so that no two of them share a
   connection. The machine keeps the request it got in the second path. *)
let make_stub ~dir ~mode =
  Ssh_stand_in.save_keys ~base_path:dir endpoint;
  let stub_dir = Filename.concat dir mode in
  let frame_path = Filename.concat stub_dir "frame" in
  let stub role =
    Printf.sprintf "%s %s %s %s \"$@\"" (shell_quote Sys.executable_name) role
      (shell_quote frame_path) (shell_quote mode)
  in
  let ssh_bin =
    Ssh_stand_in.install ~dir:stub_dir
      ~on_dial:(stub "--ssh-client" ^ " || exit $?")
      ~shim:(Printf.sprintf "#!/bin/sh\nexec %s\n" (stub "--ssh-stub"))
      ()
  in
  ssh_bin, frame_path
;;

let test_registry_read_does_not_create_execution_state () =
  let base_path = temp_dir () in
  let config_dir = Filename.concat base_path ".masc/config" in
  Fs_compat.mkdir_p config_dir;
  let config_path = Filename.concat config_dir "runtime.toml" in
  let read () = Keeper_sandbox_ssh.configured_endpoints ~base_path in
  save config_path (Exec_ssh_endpoint.to_toml endpoint);
  (match read () with
   | Ok [ found ] -> check string "declared endpoint" endpoint.name found.name
   | Ok _ -> fail "registry did not return the configured endpoint"
   | Error detail -> fail detail);
  (match Keeper_sandbox_ssh.configured_endpoints_with_notes ~base_path with
   | Ok [ ({ endpoint = found; note = None } : Keeper_sandbox_ssh.configured_endpoint) ] ->
     check string "declared endpoint without note" endpoint.name found.name
   | Ok _ -> fail "expected single endpoint with no note"
   | Error detail -> fail detail);
  save config_path (Exec_ssh_endpoint.to_toml endpoint ^ "note = \"gpu builder\"\n");
  (match Keeper_sandbox_ssh.configured_endpoints_with_notes ~base_path with
   | Ok [ ({ endpoint = found; note = Some note } : Keeper_sandbox_ssh.configured_endpoint) ] ->
     check string "declared endpoint with note" endpoint.name found.name;
     check string "declared endpoint note text" "gpu builder" note
   | Ok _ -> fail "expected single endpoint with declared note"
   | Error detail -> fail detail);
  check bool "catalogue does not create SSH control state" false
    (Sys.file_exists (Filename.concat base_path ".masc/run/ssh"));
  save config_path "";
  (match read () with Ok [] -> () | Ok _ -> fail "empty registry retained an old row" | Error detail -> fail detail);
  save config_path "[exec.ssh.endpoints.broken]\nunknown = true\n";
  check bool "invalid registry is not an empty catalogue" true (Result.is_error (read ()))
;;

let test_destination_validation_before_side_effects () =
  let base_path = temp_dir () in
  let unsafe =
    { endpoint with user = "-oProxyCommand=/bin/echo option-injection #" }
  in
  (match
     Keeper_sandbox_ssh.create ~base_path ~keeper_name:"keeper-a"
       ~endpoint:unsafe ()
   with
   | Ok _ -> fail "unsafe typed endpoint reached SSH runner creation"
   | Error error ->
     check bool "named endpoint error" true
       (String.starts_with ~prefix:"remote_ssh_endpoint_invalid:" error));
  check bool "no control-path side effect" false
    (Sys.file_exists (Filename.concat base_path ".masc/run/ssh"))
;;

let without_a_server f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init
    ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:(Eio.Stdenv.process_mgr env)
    ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    f ~clock:(Eio.Stdenv.clock env))
;;

let with_eio f =
  without_a_server (fun ~clock ->
    Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw (fun () -> f ~clock)))
;;

let runner_of ~keeper_name ~endpoint ~base_path ~ssh_bin =
  match Keeper_sandbox_ssh.create ~ssh_bin ~base_path ~keeper_name ~endpoint () with
  | Ok state -> state, Keeper_sandbox_remote.runner ~timeout_sec:2.0 state
  | Error error -> fail error
;;

let make_runner = runner_of ~keeper_name:"keeper-a" ~endpoint

(* A Keeper's secret env is the only value an SSH command carries that the
   server reads from the secret store, so which names cross is the boundary:
   those the endpoint lists, the Keeper's value over the shared one, never a
   name the wire refuses and never a GitHub token name. *)
let test_secret_env_admits_only_names_the_endpoint_lists () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let set scope name value =
    match
      Keeper_secret_projection.set_env_entry ~base_path ~keeper_name:"keeper-a"
        ~scope ~name ~value
    with
    | Ok () -> ()
    | Error detail -> fail detail
  in
  set Keeper_secret_projection.Shared_secret "SHARED_VALUE" "from-base";
  set Keeper_secret_projection.Shared_secret "BOTH_SCOPES" "from-base";
  set Keeper_secret_projection.Keeper_secret "BOTH_SCOPES" "from-keeper";
  set Keeper_secret_projection.Keeper_secret "UNLISTED" "stays-home";
  set Keeper_secret_projection.Keeper_secret "LD_PRELOAD" "/never/crosses.so";
  set Keeper_secret_projection.Keeper_secret "GH_TOKEN" "one-identity-for-all";
  let listing =
    { endpoint with
      env_allowlist = [ "SHARED_VALUE"; "BOTH_SCOPES"; "LD_PRELOAD"; "GH_TOKEN" ]
    }
  in
  match
    Keeper_sandbox_ssh.secret_env_for_keeper ~base_path ~keeper_name:"keeper-a"
      ~endpoint:listing
  with
  | Error detail -> fail detail
  | Ok secret_env ->
    let value name = List.assoc_opt name secret_env in
    check (option string) "a listed shared value crosses" (Some "from-base")
      (value "SHARED_VALUE");
    check (option string) "the Keeper's value replaces the shared one"
      (Some "from-keeper") (value "BOTH_SCOPES");
    check (option string) "an unlisted name stays on this host" None
      (value "UNLISTED");
    check (option string) "a name the wire refuses never crosses" None
      (value "LD_PRELOAD");
    check (option string) "a GitHub token name never crosses" None
      (value "GH_TOKEN")
;;

(* The secret is the command's default: [NAME=value cmd] keeps its own value
   for that name, as on the host lane. *)
let test_a_commands_own_value_wins_over_a_secret () =
  let seen = ref [||] in
  let runner : Masc_exec.Sandbox_target.runner =
    fun ~on_stdout_chunk:_ ~on_stderr_chunk:_ ~stdin_content:_ ~argv:_ ~env ~cwd:_ ->
    seen := env;
    Masc_exec.Sandbox_target.Ran
      { status = Unix.WEXITED 0; stdout = ""; stderr = ""; output_files = None }
  in
  let wrapped =
    Keeper_sandbox_ssh.with_secret_env
      [ "OWN_AND_SECRET", "from-secret"; "SECRET_ONLY", "from-secret" ]
      runner
  in
  ignore
    (wrapped ~on_stdout_chunk:None ~on_stderr_chunk:None ~stdin_content:None
       ~argv:[ "true" ] ~env:[| "OWN_AND_SECRET=from-command" |] ~cwd:None
      : Masc_exec.Sandbox_target.run_outcome);
  let entries = Array.to_list !seen in
  check bool "the command's own value is sent" true
    (List.mem "OWN_AND_SECRET=from-command" entries);
  check bool "the secret does not replace it" false
    (List.mem "OWN_AND_SECRET=from-secret" entries);
  check bool "a secret the command does not set is sent" true
    (List.mem "SECRET_ONLY=from-secret" entries)
;;

let test_an_unreadable_secret_store_is_refused () =
  let base_path = temp_dir () in
  let keeper_root =
    Keeper_secret_projection.secret_root ~base_path ~keeper_name:"keeper-a"
  in
  let rec make_dir path =
    if not (Sys.file_exists path) then (
      make_dir (Filename.dirname path);
      Unix.mkdir path 0o700)
  in
  make_dir keeper_root;
  (* [env] must be a directory of one file per name. *)
  save (Filename.concat keeper_root "env") "NOT_A_DIRECTORY=1\n";
  match
    Keeper_sandbox_ssh.secret_env_for_keeper ~base_path ~keeper_name:"keeper-a"
      ~endpoint
  with
  | Ok _ -> fail "an unreadable secret store gave a secret env"
  | Error detail ->
    check bool "the refusal names the secret store" true
      (String.starts_with ~prefix:"remote_ssh_secret_env_unreadable:" detail)
;;

let run_request runner ?on_stdout_chunk ?on_stderr_chunk ?(stdin_content = Some "stdin\x00bytes")
    ?(env = [| "LANG=C"; "PATH=/host/bin" |])
    ?(cwd = Some "/srv/masc/playground/keeper-a") () =
  Masc_exec.Sandbox_target.status_tuple
    (runner ~on_stdout_chunk ~on_stderr_chunk ~stdin_content
       ~argv:[ "/usr/bin/printf"; "hello" ] ~env ~cwd)
;;

let contains needle haystack =
  let needle_len = String.length needle and haystack_len = String.length haystack in
  let rec loop i =
    i + needle_len <= haystack_len
    && (String.sub haystack i needle_len = needle || loop (i + 1))
  in
  loop 0
;;

let status_testable =
  testable
    (fun ppf -> function
      | Unix.WEXITED n -> Format.fprintf ppf "WEXITED %d" n
      | Unix.WSIGNALED n -> Format.fprintf ppf "WSIGNALED %d" n
      | Unix.WSTOPPED n -> Format.fprintf ppf "WSTOPPED %d" n)
    ( = )
;;

let eventually ~clock label reached =
  let rec look () =
    if not (reached ())
    then (
      Eio.Time.sleep clock 0.01;
      look ())
  in
  match Eio.Time.with_timeout clock 10.0 (fun () -> Ok (look ())) with
  | Ok () -> ()
  | Error `Timeout -> failf "%s: not within ten seconds" label
;;

(* The options that say which connection an ssh uses. *)
let connection_options args =
  List.filter
    (fun arg ->
      List.exists
        (fun prefix -> String.starts_with ~prefix arg)
        [ "ControlMaster="; "ControlPath="; "ControlPersist="; "ProxyCommand=" ])
    args
;;

let socket_of dial =
  match List.find_opt (String.starts_with ~prefix:"ControlPath=/") dial.args with
  | Some socket -> socket
  | None -> fail "an ssh without the socket of a connection"
;;

let test_argv_frame_stream_and_exit () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let state, runner = make_runner ~base_path ~ssh_bin in
  let stdout_chunks = Buffer.create 32 and stderr_chunks = Buffer.create 32 in
  let status, stdout, stderr =
    with_env "GH_TOKEN" "ambient-host-secret" @@ fun () ->
    run_request runner
      ~on_stdout_chunk:(Buffer.add_string stdout_chunks)
      ~on_stderr_chunk:(Buffer.add_string stderr_chunks)
      ~cwd:(Some (Filename.concat base_path ".masc/playground/keeper-a")) ()
  in
  check status_testable "payload exit from trailer" (Unix.WEXITED 3) status;
  check string "stdout" "remote-out" stdout;
  check string "stderr trailer stripped" "remote-err" stderr;
  check string "stdout streamed" "remote-out" (Buffer.contents stdout_chunks);
  check string "stderr streamed without trailer" "remote-err" (Buffer.contents stderr_chunks);
  let login, command =
    match dials frame_path with
    | [ login; command ] when is_login login -> login, command
    | dialed -> failf "expected a login and one command, got %d ssh" (List.length dialed)
  in
  (* These are authentication boundaries: only the endpoint's own key is
     offered, and only its own pinned host key is believed. *)
  List.iter
    (fun (name, dial) ->
      List.iter
        (fun option -> check bool (name ^ " has " ^ option) true (List.mem option dial.args))
        [ "IdentitiesOnly=yes"; "IdentityFile=none"; "IdentityAgent=none"
        ; "StrictHostKeyChecking=yes"; "GlobalKnownHostsFile=none"
        ; "UserKnownHostsFile=" ^ Filename.concat base_path endpoint.known_hosts_file ])
    [ "the login", login; "the command", command ];
  check (list string) "the login holds a connection, and ends with this server"
    [ "ControlMaster=yes"; socket_of login; "ControlPersist=no" ]
    (connection_options login.args);
  check (list string) "the command uses it, and cannot dial the machine itself"
    [ "ControlMaster=no"; socket_of login; "ProxyCommand=/usr/bin/false" ]
    (connection_options command.args);
  (match Keeper_sandbox_remote.carrier state with
   | Keeper_sandbox_remote.Ssh_client { request; _ } ->
     check (list string) "the argv a review record keeps names no connection"
       [ "ControlMaster=no"; "ControlPath=none" ]
       (connection_options request);
     let others args =
       let connection = connection_options args in
       List.filter (fun arg -> arg <> "-o" && not (List.mem arg connection)) args
     in
     check (list string) "and is the command that ran in everything else"
       (others command.args) (others (List.tl request))
   | Keeper_sandbox_remote.Local_process _ | Keeper_sandbox_remote.Guest_agent _ ->
     fail "an SSH endpoint has a guest's carrier");
  let frame = read_file frame_path in
  (match Exec_ssh_protocol.decode_request frame with
   | Error error -> fail error
   | Ok (request, stdin) ->
     check (list string) "request argv" [ "/usr/bin/printf"; "hello" ] request.argv;
     check string "request cwd" "/srv/masc/playground/keeper-a" request.cwd;
     check string "raw stdin" "stdin\x00bytes" stdin;
     check (list (pair string string))
       "injected identity env first, then allowlisted caller env; ambient GH_TOKEN absent"
       [ "GH_CONFIG_DIR", "/srv/masc/playground/keeper-a/.config/gh"
       ; "GIT_TERMINAL_PROMPT", "0"
       ; "GIT_AUTHOR_NAME", "keeper-a"
       ; "GIT_COMMITTER_NAME", "keeper-a"
       ; "LANG", "C"
       ]
       request.env)
;;

let test_nonallowlisted_env_fails_before_spawn () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let _, runner = make_runner ~base_path ~ssh_bin in
  let status, _, stderr = run_request runner ~env:[| "NOPE=value" |] () in
  check status_testable "policy failure" (Unix.WEXITED 1) status;
  check bool "named allowlist error" true
    (contains "remote_ssh_env_not_allowlisted:" stderr);
  check int "ssh was not spawned" 0 (List.length (dials frame_path))
;;

let test_signal_and_remote_timeout () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let signal_bin, _ = make_stub ~dir:base_path ~mode:"signal9" in
  let _, signal_runner = make_runner ~base_path ~ssh_bin:signal_bin in
  let status, _, _ = run_request signal_runner () in
  check status_testable "payload signal from trailer" (Unix.WSIGNALED 9) status;
  let timeout_bin, _ = make_stub ~dir:base_path ~mode:"remote-timeout" in
  let _, timeout_runner = make_runner ~base_path ~ssh_bin:timeout_bin in
  let status, _, stderr = run_request timeout_runner () in
  check status_testable "remote timeout reads as a timeout" Process_eio.timed_out_status status;
  check bool "remote timeout named" true
    (String.starts_with ~prefix:"remote_ssh_remote_timeout:" stderr)
;;

let test_transport_failures () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  List.iter
    (fun mode ->
      let ssh_bin, _ = make_stub ~dir:base_path ~mode in
      let _, runner = make_runner ~base_path ~ssh_bin in
      let status, _, stderr = run_request runner () in
      check status_testable (mode ^ " status") (Unix.WEXITED 1) status;
      check bool (mode ^ " named") true
        (contains "remote_ssh_transport_error:" stderr))
    [ "malformed"; "session-refused"; "connection-lost" ]
;;

(* A request that never left must not read as one that may have run. Each call
   has a deadline and asks for all the time left before it, as the GitHub
   requests and a check run's cleanup do. *)
let test_nothing_is_sent_before_the_machine_is_ready () =
  with_eio @@ fun ~clock ->
  let base_path = temp_dir () in
  let run mode =
    let ssh_bin, frame_path = make_stub ~dir:base_path ~mode in
    let state, _ = make_runner ~base_path ~ssh_bin in
    (* Asked before the deadline starts, so a slow start does not use it up. *)
    (match Keeper_sandbox_remote.For_testing.run_probe state with
     | Ok _ -> ()
     | Error error -> fail error);
    let receipt = ref None in
    let seconds = Keeper_sandbox_remote.dispatch_overhead_sec state +. 8.0 in
    let deadline = Monotonic_deadline.after ~seconds in
    let runner =
      Keeper_sandbox_remote.runner ~on_receipt:(fun value -> receipt := Some value) ~deadline
        ~timeout_sec:seconds state
    in
    let status, stdout, stderr = run_request runner () in
    check bool (mode ^ ": back before the deadline") false (Monotonic_deadline.passed deadline);
    let recorded = (Keeper_sandbox_remote.report state).last_dispatch in
    !receipt, recorded, status, stdout, stderr, frame_path, seconds
  in
  let sent_nothing ~why ~lane_failed (mode, said) =
    let receipt, recorded, _, stdout, stderr, frame_path, _ = run mode in
    check bool (mode ^ ": not sent") true
      (receipt = Some (Keeper_sandbox_remote.Execution_unavailable why));
    check bool (mode ^ ": whether the lane says so too") lane_failed
      (match recorded with
       | Some (Keeper_sandbox_remote.Dispatch_failed { failure = Not_sent; _ }) -> true
       | Some (Keeper_sandbox_remote.Dispatch_failed _ | Keeper_sandbox_remote.Payload_finished _) ->
         fail (mode ^ ": another end was recorded")
       | None -> false);
    check bool (mode ^ ": the stub got no byte of it") false (Sys.file_exists frame_path);
    check string (mode ^ ": what the machine said is not output") "" stdout;
    check bool (mode ^ ": the failure says why") true (contains said stderr)
  in
  List.iter
    (sent_nothing ~why:Keeper_sandbox_remote.Connection_not_ready ~lane_failed:true)
    [ "session-refused", "Session open refused by peer"; "other-line", "Welcome to build-box" ];
  (* The three that take seconds, side by side: a machine that never says it is
     ready, one that starts a command later than ssh may take to connect, and
     one that has to boot a VM for it. *)
  Eio.Fiber.all
    [ (fun () ->
        (* The deadline comes long before the time a machine has to answer, so
           this says nothing about the machine. *)
        sent_nothing ~why:Keeper_sandbox_remote.Request_withheld_at_deadline
          ~lane_failed:false ("silent", "did not say it was ready"))
    ; (fun () ->
        let _, _, status, _, _, frame_path, _ = run "slow-start" in
        check status_testable "a slow start still gets its request run" (Unix.WEXITED 0) status;
        check bool "the machine had it" true (Sys.file_exists frame_path))
    ; (fun () ->
        let _, _, status, _, _, frame_path, seconds = run "vm-boot" in
        check status_testable "a VM's boot is waited for" (Unix.WEXITED 0) status;
        match Exec_ssh_protocol.decode_request (read_file frame_path) with
        | Error error -> fail error
        | Ok (request, _) ->
          check bool "and the command has what the boot left of the deadline" true
            (request.timeout_sec > 0. && request.timeout_sec <= seconds -. vm_boot_sec))
    ];
  let silent = waiting_pid (Filename.concat base_path "silent/frame") in
  eventually ~clock "the silent ssh ended" (fun () -> gone silent);
  let receipt, recorded, _, _, _, frame_path, _ = run "connection-lost" in
  check bool "a request that left stays unknown" true
    (receipt
     = Some
         (Keeper_sandbox_remote.Execution_unavailable
            (Keeper_sandbox_remote.Transport_unavailable
               Keeper_sandbox_remote.Acceptance_not_asked)));
  check bool "because the machine had it" true (Sys.file_exists frame_path);
  check bool "and the lane does not call it unsent" true
    (match recorded with
     | Some (Keeper_sandbox_remote.Dispatch_failed { failure = Transport_failed; _ }) -> true
     | Some (Keeper_sandbox_remote.Dispatch_failed _ | Keeper_sandbox_remote.Payload_finished _)
     | None -> false)
;;

(* The other side of a deadline that came first: here the machine had all the
   time it has to answer. *)
let test_a_machine_that_uses_up_its_time_is_what_failed () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"silent" in
  let state, _ = make_runner ~base_path ~ssh_bin in
  (* A busy host may need longer than the second below for the login. *)
  (match Keeper_sandbox_remote.For_testing.run_probe state with
   | Ok _ -> ()
   | Error error -> fail error);
  let receipt = ref None in
  let deadline =
    Monotonic_deadline.after
      ~seconds:(Keeper_sandbox_remote.dispatch_overhead_sec state +. 60.0)
  in
  let runner =
    Keeper_sandbox_remote.runner ~on_receipt:(fun value -> receipt := Some value) ~deadline
      ~timeout_sec:2.0 state
  in
  let status, _, _ =
    Masc_test_deps.with_saved_value Env_config_sandbox.Runtime.answer_timeout_sec_env "1"
      (fun () -> run_request runner ())
  in
  check status_testable "the command did not run" (Unix.WEXITED 1) status;
  check bool "the machine was not ready" true
    (!receipt
     = Some
         (Keeper_sandbox_remote.Execution_unavailable
            Keeper_sandbox_remote.Connection_not_ready));
  check bool "and that is recorded against it" true
    (match (Keeper_sandbox_remote.report state).last_dispatch with
     | Some (Keeper_sandbox_remote.Dispatch_failed { failure = Not_sent; _ }) -> true
     | Some (Keeper_sandbox_remote.Dispatch_failed _ | Keeper_sandbox_remote.Payload_finished _)
     | None -> false)
;;

let test_shim_error () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"shim-error" in
  let _, runner = make_runner ~base_path ~ssh_bin in
  let status, _, stderr = run_request runner () in
  check status_testable "shim error status" (Unix.WEXITED 1) status;
  check bool "shim error preserved" true
    (String.starts_with ~prefix:"remote_ssh_path_jail_violation:" stderr)
;;

let test_preflight_failure_provenance () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  List.iter
    (fun (mode, prefix, detail) ->
      let ssh_bin, _ = make_stub ~dir:base_path ~mode in
      let state, _ = make_runner ~base_path ~ssh_bin in
      match Keeper_sandbox_remote.check_workspace_preflight state with
      | Ok () -> fail (mode ^ " preflight unexpectedly succeeded")
      | Error error ->
        check bool (mode ^ " failure category") true
          (String.starts_with ~prefix error);
        check bool (mode ^ " original failure retained") true
          (contains detail error))
    [ "shim-error", "remote_ssh_preflight_unavailable:",
      "remote_ssh_path_jail_violation: outside root"
    ; "session-refused", "remote_ssh_preflight_unavailable:", "Session open refused by peer"
    ; "connection-lost", "remote_ssh_preflight_unavailable:", "connection reset"
    ; "malformed", "remote_ssh_preflight_unavailable:", "remote_ssh_transport_error:"
    ; "exit3", "remote_ssh_keeper_root_missing:", "exit=3"
    ]
;;

let test_remote_paths_preserved_in_streams () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"path-output" in
  let _, runner = make_runner ~base_path ~ssh_bin in
  let stdout_chunks = Buffer.create 64 and stderr_chunks = Buffer.create 64 in
  let status, stdout, stderr =
    run_request runner
      ~on_stdout_chunk:(Buffer.add_string stdout_chunks)
      ~on_stderr_chunk:(Buffer.add_string stderr_chunks)
      ()
  in
  let remote = "/srv/masc/playground/keeper-a/src/main.ml" in
  check status_testable "exit" (Unix.WEXITED 0) status;
  check string "captured stdout" ("out=" ^ remote) stdout;
  check string "captured stderr" ("err=" ^ remote) stderr;
  check string "streamed stdout" stdout (Buffer.contents stdout_chunks);
  check string "streamed stderr" stderr (Buffer.contents stderr_chunks)
;;

exception Cancel_blocked_ssh

(* Runs [send] until the stub waits, then leaves it. *)
let cancel_once_waiting ~clock frame_path send =
  match
    Eio.Switch.run (fun sw ->
      Eio.Fiber.fork ~sw send;
      eventually ~clock "the stub waits" (fun () -> Sys.file_exists (waiting_path frame_path));
      Eio.Switch.fail sw Cancel_blocked_ssh)
  with
  | () -> fail "the command was not cancelled"
  | exception Cancel_blocked_ssh -> ()
;;

(* Cancelled while the machine has the request, and while it has not said that
   it is ready. The input of the command closes, which is what tells the shim
   to stop it, and the connection stays for the next one. *)
let test_cancellation_ends_the_command_and_not_the_connection () =
  let module Remote = Keeper_sandbox_remote in
  let cancel_in mode ~left_at =
    with_eio @@ fun ~clock ->
    let base_path = temp_dir () in
    let ssh_bin, frame_path = make_stub ~dir:base_path ~mode in
    let state, _ = make_runner ~base_path ~ssh_bin in
    let receipts = ref [] in
    let runner =
      Remote.runner ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
        ~timeout_sec:2.0 state
    in
    cancel_once_waiting ~clock frame_path (fun () -> ignore (run_request runner ()));
    check bool (mode ^ ": the receipt says how far the request got") true
      (!receipts = [ Remote.Execution_unavailable left_at ]);
    let command = waiting_pid frame_path in
    eventually ~clock (mode ^ ": the command ended") (fun () -> gone command);
    let login = List.find is_login (dials frame_path) in
    check bool (mode ^ ": the connection did not") false (gone login.pid)
  in
  cancel_in "block" ~left_at:(Remote.Transport_unavailable Remote.Acceptance_not_asked);
  cancel_in "silent" ~left_at:Remote.Connection_not_ready
;;

(* ── One connection for every command ────────────────────────────────── *)

(* One login serves an endpoint, whichever Keeper calls it. It brought the
   shim's version with it, so no command asks again. A check that does ask is
   one more command on the same connection. *)
let test_commands_share_one_login () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let send keeper_name =
    let _, runner = runner_of ~keeper_name ~endpoint ~base_path ~ssh_bin in
    let status, _, _ = run_request runner ~cwd:None () in
    check status_testable (keeper_name ^ "'s command ran") (Unix.WEXITED 3) status
  in
  Eio.Fiber.both (fun () -> send "keeper-a") (fun () -> send "keeper-b");
  send "keeper-a";
  let login, others =
    match List.partition is_login (dials frame_path) with
    | [ login ], others -> login, others
    | logins, _ -> failf "expected one login, got %d" (List.length logins)
  in
  check int "nobody asked for the version again" 0
    (List.length (List.filter is_probe others));
  check (list string) "every command used that login"
    [ socket_of login; socket_of login; socket_of login ]
    (List.map socket_of others);
  let state, _ = make_runner ~base_path ~ssh_bin in
  (match Keeper_sandbox_remote.For_testing.run_probe state with
   | Ok _ -> ()
   | Error error -> fail error);
  check (list string) "a check of the version is another command on it" [ socket_of login ]
    (List.filter is_probe (dials frame_path) |> List.map socket_of);
  check int "and no other login" 1 (List.length (List.filter is_login (dials frame_path)))
;;

(* The machine counts a session until its ssh is gone, and so does this host.
   The endpoint takes one command at a time here. *)
let test_a_slot_is_free_when_its_ssh_is_gone () =
  with_eio @@ fun ~clock ->
  let base_path = temp_dir () in
  let ssh_bin, frame_path = make_stub ~dir:base_path ~mode:"lingers" in
  let _, runner =
    runner_of ~keeper_name:"keeper-a" ~endpoint:{ endpoint with max_concurrent_sessions = 1 }
      ~base_path ~ssh_bin
  in
  let send stdin = run_request runner ~stdin_content:(Some stdin) () in
  cancel_once_waiting ~clock frame_path (fun () -> ignore (send "first"));
  let (status, stdout, _), () =
    Eio.Fiber.pair
      (fun () -> send "second")
      (fun () ->
        (* Long enough for a slot given back too early to be taken. *)
        Eio.Time.sleep clock 0.5;
        save (release_path frame_path) "")
  in
  check status_testable "the second command ran" (Unix.WEXITED 0) status;
  check string "after the first one's ssh ended" "the first is gone" stdout
;;

(* What removing a registration does, and what an operator who moves the key
   away gets. *)
let test_a_removed_key_ends_its_connection () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let key, others =
    match Keeper_sandbox_ssh.endpoint_credential_files ~base_path endpoint ~remaining:[] with
    | Ok (Keeper_sandbox_ssh.Credential_dedicated key :: others) -> key, others
    | Ok (Keeper_sandbox_ssh.Credential_kept _ :: _ | []) -> fail "the key is not the endpoint's own"
    | Error detail -> fail detail
  in
  (* A runner of its own each time, as every tool call has. *)
  let send () =
    let _, runner = make_runner ~base_path ~ssh_bin in
    run_request runner ()
  in
  let logins () = List.filter is_login (dials frame_path) in
  let ran label =
    let status, _, stderr = send () in
    check status_testable (label ^ ": " ^ stderr) (Unix.WEXITED 3) status
  in
  ran "the first command";
  let first = List.hd (logins ()) in
  List.iter
    (function
      | Keeper_sandbox_ssh.Credential_dedicated path
      | Keeper_sandbox_ssh.Credential_kept { path; _ } ->
        Keeper_sandbox_ssh.end_connections_with_key path)
    others;
  check bool "a file that is not its key ends nothing" false (gone first.pid);
  let content = read_file key in
  Sys.remove key;
  Keeper_sandbox_ssh.end_connections_with_key key;
  check bool "the connection is gone with its key" true (gone first.pid);
  let before = List.length (dials frame_path) in
  let status, _, stderr = send () in
  check status_testable "a command without the key" (Unix.WEXITED 1) status;
  check bool ("is not sent, and says so: " ^ stderr) true
    (contains "the request was not sent" stderr);
  check int "no ssh was started for it" before (List.length (dials frame_path));
  save key content;
  ran "the same registration again";
  check int "logs in again" 2 (List.length (logins ()))
;;

(* The connection belongs to the server, so without one there is nothing to
   send a command on. *)
let test_no_server_sends_nothing () =
  without_a_server @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let ssh_bin, frame_path = make_stub ~dir:base_path ~mode:"exit3" in
  let state, _ = make_runner ~base_path ~ssh_bin in
  let receipt = ref None in
  let runner =
    Keeper_sandbox_remote.runner ~on_receipt:(fun value -> receipt := Some value)
      ~timeout_sec:2.0 state
  in
  let status, _, stderr = run_request runner () in
  check status_testable "the command did not run" (Unix.WEXITED 1) status;
  check bool ("the reason is named: " ^ stderr) true (contains "while the server runs" stderr);
  check bool "the receipt says that nothing was sent" true
    (!receipt
     = Some
         (Keeper_sandbox_remote.Execution_unavailable
            Keeper_sandbox_remote.Connection_not_ready));
  check int "no ssh was started" 0 (List.length (dials frame_path))
;;

(* The login is still going on when the request has to give up on it. *)
let test_a_deadline_ends_the_wait_for_a_login () =
  with_eio @@ fun ~clock ->
  Eio_context.set_clock clock;
  let base_path = temp_dir () in
  let ssh_bin, frame_path = make_stub ~dir:base_path ~mode:"mute-login" in
  let state, _ = make_runner ~base_path ~ssh_bin in
  let receipt = ref None in
  (* What is kept for the start and the end of the command is a second less. *)
  let deadline =
    Monotonic_deadline.after ~seconds:(Keeper_sandbox_remote.dispatch_overhead_sec state)
  in
  let runner =
    Keeper_sandbox_remote.runner ~on_receipt:(fun value -> receipt := Some value) ~deadline
      ~timeout_sec:2.0 state
  in
  let status, _, _ = run_request runner () in
  check status_testable "the command did not run" (Unix.WEXITED 1) status;
  check bool "it was withheld for its deadline" true
    (!receipt
     = Some
         (Keeper_sandbox_remote.Execution_unavailable
            Keeper_sandbox_remote.Request_withheld_at_deadline));
  check bool "which is no failure of the machine" true
    (Option.is_none (Keeper_sandbox_remote.report state).last_dispatch);
  (* The stand-in records the login once its shell has started, which a busy
     host may do after the deadline. *)
  eventually ~clock "the login is recorded" (fun () -> not (List.is_empty (dials frame_path)));
  match dials frame_path with
  | [ login ] -> check bool "the login goes on for the next request" false (gone login.pid)
  | dialed -> failf "expected the login alone, got %d ssh" (List.length dialed)
;;

let test_shell_ir_target_resolves_endpoint () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let keepers_dir = Filename.concat base_path ".masc/config/keepers" in
  Fs_compat.mkdir_p keepers_dir;
  save (Filename.concat keepers_dir "keeper-a.toml")
    {|[keeper]
instructions = "remote test keeper"
sandbox_profile = "remote_ssh"
remote_endpoint = "build-box"
|};
  (* The resolver reads .masc/config/runtime.toml — the path the
     live layout uses — not the .masc root this fixture used to write to. *)
    save
    (Filename.concat base_path ".masc/config/runtime.toml")
    (* R00: derive the fixture table from the typed record via
       Exec_ssh_endpoint.to_toml, the strict decoder mirror, so the
       fixture cannot drift from what Runtime_toml accepts. *)
    (Exec_ssh_endpoint.to_toml
       Exec_ssh_endpoint.
         { name = "build-box"
         ; host = "build.example"
         ; user = "masc"
         ; port = 2222
         ; identity_file = ".masc/ssh/build-box.key"
         ; known_hosts_file = ".masc/ssh/known_hosts.d/build-box"
         ; remote_root = "/srv/masc/playground"
         ; connect_timeout_sec = 1
         ; max_concurrent_sessions = 2
         ; env_allowlist = [ "LANG" ]
         ; channel = Exec_ssh_endpoint.Shell; tenant = None
         ; private_home = false
         ; allowed_paths = []
         });
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"exit3" in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "keeper-a" ]) with
    | Error error -> fail error
    | Ok meta ->
      { meta with
        Keeper_meta_contract.sandbox_profile =
          Keeper_types_profile_sandbox.Remote_ssh
      }
  in
  match
    Keeper_sandbox_shell_ir_target.ssh_target ~endpoint ~base_path ~meta ~timeout_sec:2.0
      ~ssh_bin ()
  with
  | Error error -> fail error.message
  | Ok { target = Masc_exec.Sandbox_target.Ssh { endpoint; _ } } ->
    check string "resolved endpoint" "build-box" endpoint.name;
    check string "resolved identity path"
      (Filename.concat base_path ".masc/ssh/build-box.key")
      endpoint.identity_file
  | Ok { target = Host | Docker _ | Micro_vm _ | Delegated _ } ->
    fail "expected SSH target"
;;

(* One call names where it runs. The Keeper's own endpoint is the answer when
   the call names nothing; any other registered endpoint resolves by name,
   with no list of Keepers allowed to use it. The two refusals are a name the
   registry does not declare and a private account the Keeper is not on, and
   both are decided from files alone. *)
let save_call_endpoint_home ~base_path name home =
  let path = Filename.concat base_path (".masc/config/keepers/" ^ name ^ ".toml") in
  save path
    (Printf.sprintf
       "[keeper]\ninstructions = \"remote test keeper\"\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = %S\n"
       home)
;;

let call_endpoint_fixture () =
  let base_path = temp_dir () in
  let keepers_dir = Filename.concat base_path ".masc/config/keepers" in
  Fs_compat.mkdir_p keepers_dir;
  save_call_endpoint_home ~base_path "keeper-a" "build-box";
  save_call_endpoint_home ~base_path "keeper-b" "solo-box";
  (* [Exec_ssh_endpoint.to_toml] renders one endpoint with its parent
     tables, and a file that repeats [exec] does not parse, so these
     endpoints in one file are written as leaf tables. *)
  let table ?note (endpoint : Exec_ssh_endpoint.t) =
    Printf.sprintf
      "[exec.ssh.endpoints.%s]\nhost = %S\nuser = %S\nport = %d\nremote_root = %S\nprivate_home = %b\n%s"
      endpoint.name
      endpoint.host
      endpoint.user
      endpoint.port
      endpoint.remote_root
      endpoint.private_home
      (match note with
       | None -> ""
       | Some note -> Printf.sprintf "note = %S\n" note)
  in
  save
    (Filename.concat base_path ".masc/config/runtime.toml")
    (String.concat
       "\n"
       [ table endpoint
       ; table
           ~note:"macOS, arm64"
           { endpoint with name = "mac-builder"; host = "mac.example"; user = "builder" }
       ; table { endpoint with name = "solo-box"; host = "solo.example"; private_home = true }
       ; table { endpoint with name = "solo-alias"; host = "SOLO.EXAMPLE" }
       ; table
           { endpoint with
             name = "other-port"
           ; host = "solo.example"
           ; port = endpoint.port + 1
           }
       ]);
  base_path
;;

let resolved_call_endpoint ~base_path ~keeper_name ~requested =
  Keeper_sandbox_ssh.resolve_call_endpoint ~base_path ~keeper_name ~requested
  |> Result.map (fun (endpoint : Exec_ssh_endpoint.t) -> endpoint.name, endpoint.user)
  |> Result.map_error (function
    | Keeper_sandbox_ssh.Endpoint_unavailable detail -> "unavailable: " ^ detail
    | Keeper_sandbox_ssh.Endpoint_refused detail -> "refused: " ^ detail)
;;

let test_named_endpoint_refuses_delegation_before_preflight () =
  with_eio @@ fun ~clock:_ ->
  let base_path = call_endpoint_fixture () in
  let config = Workspace.default_config base_path in
  let meta =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String "keeper-a" ]) with
    | Error detail -> fail detail
    | Ok meta ->
      { meta with
        Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
      }
  in
  let ssh_bin = Filename.concat base_path "fake-ssh" in
  let started = Filename.concat base_path "fake-ssh-started" in
  save ssh_bin (Printf.sprintf "#!/bin/sh\ntouch %s\nexit 1\n" (shell_quote started));
  Unix.chmod ssh_bin 0o700;
  Keeper_sandbox_ssh.For_testing.set_ssh_bin_override (Some ssh_bin);
  Fun.protect
    ~finally:(fun () -> Keeper_sandbox_ssh.For_testing.set_ssh_bin_override None)
    (fun () ->
      let rewrites = ref 0 in
      let shell_ir_rewrite _ =
        incr rewrites;
        Error "the current turn's rewrite was reached"
      in
      let queued = ref false in
      let defer _ =
        queued := true;
        Keeper_tool_execution.deferred_data `Null
      in
      let run ?defer fields =
        let argv = `List [ `String "masc"; `String "lane"; `String "status" ] in
        Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
          ~turn_sandbox_factory:None ~config ~meta ?defer ~shell_ir_rewrite
          ~result_projection:Tool_output.default_model_projection
          ~args:(`Assoc (("argv", argv) :: fields)) ()
      in
      let named = [ "endpoint", `String "mac-builder" ] in
      let check_named result =
        check bool "policy rejection before any effect" true
          (result.Keeper_tool_execution.disposition = Tool_result.Failed Tool_result.Policy_rejection
           && result.failure_effect_disposition = Tool_result.Proven_pre_effect);
        let payload = Yojson.Safe.from_string result.raw_output in
        check (option string) "explicit route refusal"
          (Some "endpoint_does_not_support_delegated_tool")
          (Json_util.get_string payload "code")
      in
      with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "true" (fun () ->
        check_named (run named);
        check_named (run ~defer (("run_in_background", `Bool true) :: named)));
      check bool "no SSH preflight process started" false (Sys.file_exists started);
      check bool "no background job queued" false !queued;
      check int "the named calls skipped the current turn's rewrite" 0 !rewrites;
      with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" (fun () -> ignore (run []));
      check int "the unqualified call still reaches the current turn's rewrite" 1 !rewrites)
;;

(* The endpoint a call names is where the call runs from the first thing the
   handler says about it: a refusal reports this Keeper's root on the named
   endpoint, not on its own. What decides the endpoint is refused before
   anything connects, as the caller's mistake when the caller wrote it and as
   a dependency failure when the Keeper's own declaration is missing. *)
let test_a_named_endpoint_is_where_the_call_runs () =
  with_eio @@ fun ~clock:_ ->
  let base_path = call_endpoint_fixture () in
  let config = Workspace.default_config base_path in
  let runtime_toml = Filename.concat base_path ".masc/config/runtime.toml" in
  let far_root = "/Users/builder/masc" in
  save
    runtime_toml
    (In_channel.with_open_bin runtime_toml In_channel.input_all
     ^ Printf.sprintf
         "\n[exec.ssh.endpoints.far-root]\nhost = \"far.example\"\nuser = \"masc\"\nremote_root = %S\n"
         far_root);
  let meta_of ?(sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh) name =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Error detail -> fail detail
    | Ok meta -> { meta with Keeper_meta_contract.sandbox_profile }
  in
  let dispatched = ref 0 in
  let previous = !(Keeper_tool_execute_runtime.For_testing.dispatch_override) in
  Fun.protect
    ~finally:(fun () -> Keeper_tool_execute_runtime.For_testing.dispatch_override := previous)
    (fun () ->
      Keeper_tool_execute_runtime.For_testing.dispatch_override := Some (fun () ->
        incr dispatched;
        fail "a refused call reached shell dispatch");
      let refuse ~meta ~class_ fields =
        let result =
          Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
            ~turn_sandbox_factory:None ~config ~meta
            ~shell_ir_rewrite:Keeper_shell_tool_command.refuse_reserved_command
            ~result_projection:Tool_output.default_model_projection
            ~args:(`Assoc fields) ()
        in
        (match result.disposition with
         | Tool_result.Failed actual ->
           check string ("refusal class: " ^ result.raw_output)
             (Tool_result.tool_failure_class_to_string class_)
             (Tool_result.tool_failure_class_to_string actual)
         | Tool_result.Completed _ | Tool_result.Deferred _ -> fail "the call was not refused");
        check bool "refused before any effect" true
          (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
        check int "no shell dispatch" 0 !dispatched;
        result.raw_output
      in
      let policy = Tool_result.Policy_rejection in
      let location =
        refuse ~meta:(meta_of "keeper-a") ~class_:policy
          [ "argv", `List []; "endpoint", `String "far-root" ]
        |> Yojson.Safe.from_string
        |> Yojson.Safe.Util.member "execution_location"
      in
      check string "a refusal names this Keeper's root on the named endpoint"
        (Keeper_sandbox_remote.keeper_root ~remote_root:far_root ~keeper_name:"keeper-a")
        (Yojson.Safe.Util.member "playground_root" location |> Yojson.Safe.Util.to_string);
      let uname fields = ("argv", `List [ `String "uname" ]) :: fields in
      check bool "an unregistered name is the caller's refusal" true
        (contains "remote_ssh_endpoint_unknown"
           (refuse ~meta:(meta_of "keeper-a") ~class_:policy
              (uname [ "endpoint", `String "nowhere" ])));
      List.iter
        (fun sandbox_profile ->
          check bool "only a remote_ssh Keeper names an endpoint" true
            (contains "endpoint_requires_remote_ssh_sandbox"
               (refuse ~meta:(meta_of ~sandbox_profile "keeper-a") ~class_:policy
                  (uname [ "endpoint", `String "far-root" ]))))
        [ Keeper_types_profile_sandbox.Docker; Keeper_types_profile_sandbox.Micro_vm ];
      save
        (Filename.concat base_path ".masc/config/keepers/keeper-c.toml")
        "[keeper]\ninstructions = \"remote test keeper\"\nsandbox_profile = \"remote_ssh\"\n";
      check bool "a Keeper with no endpoint of its own is a dependency failure" true
        (contains "remote_ssh_endpoint_missing"
           (refuse ~meta:(meta_of "keeper-c") ~class_:Tool_result.Dependency_unavailable
              (uname [ "endpoint", `String "far-root" ]))))
;;

let test_a_call_names_another_registered_endpoint () =
  let base_path = call_endpoint_fixture () in
  let resolved = result (pair string string) string in
  check resolved "no name is the Keeper's own endpoint" (Ok ("build-box", "masc"))
    (resolved_call_endpoint ~base_path ~keeper_name:"keeper-a" ~requested:None);
  check resolved "a registered name resolves for any Keeper" (Ok ("mac-builder", "builder"))
    (resolved_call_endpoint ~base_path ~keeper_name:"keeper-a" ~requested:(Some "mac-builder"));
  check resolved "the Keeper's own name is the Keeper's own endpoint" (Ok ("build-box", "masc"))
    (resolved_call_endpoint ~base_path ~keeper_name:"keeper-a" ~requested:(Some "build-box"));
  check resolved "another Keeper's shared endpoint resolves" (Ok ("build-box", "masc"))
    (resolved_call_endpoint ~base_path ~keeper_name:"keeper-b" ~requested:(Some "build-box"));
  check resolved "a private_home endpoint resolves for the Keeper it is home to"
    (Ok ("solo-box", "masc"))
    (resolved_call_endpoint ~base_path ~keeper_name:"keeper-b" ~requested:(Some "solo-box"))
;;

let test_a_call_cannot_name_an_unknown_or_private_endpoint () =
  let base_path = call_endpoint_fixture () in
  let refusal ~keeper_name requested =
    match resolved_call_endpoint ~base_path ~keeper_name ~requested:(Some requested) with
    | Ok (name, _) -> failf "endpoint %s unexpectedly resolved as %s" requested name
    | Error message -> message
  in
  let starts_with ~prefix message =
    String.length message >= String.length prefix
    && String.equal prefix (String.sub message 0 (String.length prefix))
  in
  check bool "an undeclared name is the caller's refusal" true
    (starts_with
       ~prefix:"refused: remote_ssh_endpoint_unknown: endpoint nowhere "
       (refusal ~keeper_name:"keeper-a" "nowhere"));
  check bool "another Keeper's private_home is the caller's refusal" true
    (starts_with
       ~prefix:"refused: remote_ssh_endpoint_private_home: endpoint solo-box "
       (refusal ~keeper_name:"keeper-a" "solo-box"));
  (* A Keeper with no endpoint of its own has nothing to compare a
     private_home declaration against, so a named endpoint cannot stand in
     for the missing one. *)
  save
    (Filename.concat base_path ".masc/config/keepers/keeper-c.toml")
    "[keeper]\ninstructions = \"remote test keeper\"\nsandbox_profile = \"remote_ssh\"\n";
  check bool "a Keeper without its own endpoint is unavailable, not refused" true
    (starts_with
       ~prefix:"unavailable: remote_ssh_endpoint_missing: "
       (refusal ~keeper_name:"keeper-c" "mac-builder"))
;;

(* Naming opens no private account the Keeper does not already run on, and
   it takes nothing away either: a call that names nothing resolves as it did
   before, whatever other Keepers declare. *)
let test_a_private_account_stays_private_under_another_name () =
  let base_path = call_endpoint_fixture () in
  let resolve ~keeper_name ~requested =
    Keeper_sandbox_ssh.resolve_call_endpoint ~base_path ~keeper_name ~requested
  in
  let check_resolves message ~expected = function
    | Ok (selected : Exec_ssh_endpoint.t) -> check string message expected selected.name
    | Error
        (Keeper_sandbox_ssh.Endpoint_refused detail
        | Keeper_sandbox_ssh.Endpoint_unavailable detail) -> failf "%s: %s" message detail
  in
  let check_refused message = function
    | Error (Keeper_sandbox_ssh.Endpoint_refused _) -> ()
    | Ok _ | Error (Keeper_sandbox_ssh.Endpoint_unavailable _) -> fail message
  in
  check_resolves "a Keeper on the account can use another name for it" ~expected:"solo-alias"
    (resolve ~keeper_name:"keeper-b" ~requested:(Some "solo-alias"));
  check_resolves "a different port is another account" ~expected:"other-port"
    (resolve ~keeper_name:"keeper-a" ~requested:(Some "other-port"));
  check_refused "a private account stays private under another name"
    (resolve ~keeper_name:"keeper-a" ~requested:(Some "solo-alias"));
  (* A second Keeper declared onto the account already runs there. Neither
     loses its own endpoint, and each may use either name. *)
  save_call_endpoint_home ~base_path "keeper-c" "solo-alias";
  check_resolves "a second Keeper on the account leaves the first one's own endpoint"
    ~expected:"solo-box"
    (resolve ~keeper_name:"keeper-b" ~requested:None);
  check_resolves "a Keeper on the account can use its private name" ~expected:"solo-box"
    (resolve ~keeper_name:"keeper-c" ~requested:(Some "solo-box"));
  (* Another Keeper's declaration that does not load decides nothing here. *)
  save (Filename.concat base_path ".masc/config/keepers/keeper-c.toml") "[keeper\n";
  check_resolves "another Keeper's broken declaration leaves the own endpoint"
    ~expected:"solo-box"
    (resolve ~keeper_name:"keeper-b" ~requested:None);
  check_resolves "another Keeper's broken declaration leaves a named shared endpoint"
    ~expected:"mac-builder"
    (resolve ~keeper_name:"keeper-b" ~requested:(Some "mac-builder"))
;;

(* Removing a Keeper takes its endpoint out of the registry only when that
   Keeper's declaration is the one that names it. A declaration that does not
   read may name it, so it stands against the claim; a Keeper known to name
   it is reported before one that may. *)
let test_the_endpoint_a_keeper_alone_names () =
  let base_path = call_endpoint_fixture () in
  let claim ~keeper_name =
    match Keeper_sandbox_ssh.own_endpoint_claim ~base_path ~keeper_name with
    | Keeper_sandbox_ssh.No_endpoint_named -> "no endpoint named"
    | Keeper_sandbox_ssh.Own_declaration_unread (_ : string) -> "own declaration unread"
    | Keeper_sandbox_ssh.Endpoint_named_alone endpoint -> "alone: " ^ endpoint
    | Keeper_sandbox_ssh.Endpoint_also_named_by { endpoint; keeper } ->
      Printf.sprintf "%s also named by %s" endpoint keeper
    | Keeper_sandbox_ssh.Endpoint_maybe_named_by { endpoint; keeper; unread = (_ : string) } ->
      Printf.sprintf "%s maybe named by %s" endpoint keeper
  in
  save
    (Filename.concat base_path ".masc/config/keepers/keeper-local.toml")
    "[keeper]\ninstructions = \"a Keeper with no endpoint\"\n";
  check string "one Keeper names the endpoint" "alone: solo-box" (claim ~keeper_name:"keeper-b");
  check string "a Keeper that names no endpoint" "no endpoint named"
    (claim ~keeper_name:"keeper-local");
  check string "a name with no declaration" "no endpoint named"
    (claim ~keeper_name:"keeper-missing");
  save_call_endpoint_home ~base_path "keeper-c" "solo-box";
  check string "a second Keeper names the same endpoint" "solo-box also named by keeper-c"
    (claim ~keeper_name:"keeper-b");
  check string "another endpoint is still one Keeper's" "alone: build-box"
    (claim ~keeper_name:"keeper-a");
  save (Filename.concat base_path ".masc/config/keepers/keeper-d.toml") "[keeper\n";
  check string "a declaration that does not read may name it" "build-box maybe named by keeper-d"
    (claim ~keeper_name:"keeper-a");
  check string "a Keeper known to name it is reported first" "solo-box also named by keeper-c"
    (claim ~keeper_name:"keeper-b");
  check string "a Keeper whose own declaration does not read" "own declaration unread"
    (claim ~keeper_name:"keeper-d");
  Unix.unlink (Filename.concat base_path ".masc/config/keepers/keeper-d.toml");
  save
    (Filename.concat base_path ".masc/config/keepers/Alpha.toml")
    "[keeper]\nname = \"alpha\"\n";
  let load =
    Keeper_types_profile.load_keeper_declaration_for_base_path
      ~existing_file:(fun _ -> true) ~base_path
  in
  let detail = "cannot list Keeper declarations" in
  (match load ~list_dir:(fun _ -> Error detail) "alpha" with
   | Error { kind = Read_error; detail = actual; _ } ->
     check string "directory listing error is preserved" detail actual
   | Error error -> fail (Keeper_types_profile.keeper_toml_load_error_to_string error)
   | Ok _ -> fail "a declaration cannot load without its directory listing");
  (* Model a case-insensitive existence check while reading the real listing. *)
  (match load "alpha" with
   | Error { kind = Declaration_not_found "alpha"; _ } -> ()
   | Error error -> fail (Keeper_types_profile.keeper_toml_load_error_to_string error)
   | Ok _ -> fail "a differently cased file cannot declare alpha");
  check string "an omitted declaration blocks deletion of a possibly shared endpoint"
    "build-box maybe named by Alpha" (claim ~keeper_name:"keeper-a")
;;

(* The files bootstrap writes for an entry go with the entry only when they
   are that entry's own: under the workspace's credentials folder, and read
   by no entry that stays. A file is judged where it is: its folder as the
   kernel resolves it, then its name. So a spelling that climbs out through
   a link is judged, and would be unlinked, at the place the kernel reaches. *)
let test_the_credential_files_an_endpoint_alone_reads () =
  let base_path = Unix.realpath (temp_dir ()) in
  let under rel = Filename.concat base_path rel in
  Fs_compat.mkdir_p (under ".masc/ssh/known_hosts.d");
  Fs_compat.mkdir_p (under "outside");
  let fate = function
    | Keeper_sandbox_ssh.Credential_dedicated path -> "dedicated " ^ path
    | Keeper_sandbox_ssh.Credential_kept { path; reason } ->
      Printf.sprintf "kept %s: %s" path (Keeper_sandbox_ssh.credential_kept_to_string reason)
  in
  let files ~remaining candidate =
    match Keeper_sandbox_ssh.endpoint_credential_files ~base_path candidate ~remaining with
    | Ok files -> List.map fate files
    | Error detail -> [ "not judged: " ^ detail ]
  in
  let solo =
    { endpoint with
      name = "solo-box"
    ; identity_file = Exec_ssh_endpoint.default_identity_file ~name:"solo-box"
    ; known_hosts_file = Exec_ssh_endpoint.default_known_hosts_file ~name:"solo-box"
    }
  in
  let pinned = "dedicated " ^ under ".masc/ssh/known_hosts.d/solo-box" in
  let outside path =
    [ Printf.sprintf "kept %s: it is outside .masc/ssh" path
    ; Printf.sprintf "kept %s.pub: it is outside .masc/ssh" path
    ; pinned
    ]
  in
  check (list string) "an entry's own files"
    [ "dedicated " ^ under ".masc/ssh/solo-box.key"
    ; "dedicated " ^ under ".masc/ssh/solo-box.key.pub"
    ; pinned
    ]
    (files ~remaining:[ endpoint ] solo);
  let reader =
    { endpoint with
      name = "shared-box"
    ; identity_file = under ".masc/ssh/solo-box.key"
    ; known_hosts_file = under ".masc/ssh/known_hosts.d/../known_hosts.d/solo-box"
    }
  in
  check (list string) "files an entry that stays reads under another spelling"
    [ "kept " ^ under ".masc/ssh/solo-box.key" ^ ": endpoint shared-box reads it"
    ; "kept " ^ under ".masc/ssh/solo-box.key.pub" ^ ": endpoint shared-box reads it"
    ; "kept " ^ under ".masc/ssh/known_hosts.d/solo-box" ^ ": endpoint shared-box reads it"
    ]
    (files ~remaining:[ endpoint; reader ] solo);
  check (list string) "a key the operator keeps elsewhere"
    (outside (under "outside/operator.key"))
    (files ~remaining:[] { solo with identity_file = under "outside/operator.key" });
  check (list string) "a path that climbs out of the credentials folder"
    (outside (under "outside.key"))
    (files ~remaining:[] { solo with identity_file = ".masc/ssh/../../outside.key" });
  (* [link/..] is the folder above where the link points, not the folder the
     link sits in. *)
  Unix.symlink (under "outside") (under ".masc/ssh/link");
  check (list string) "a path that climbs out through a link"
    (outside (under "victim.key"))
    (files ~remaining:[] { solo with identity_file = ".masc/ssh/link/../victim.key" });
  check (list string) "a file whose folder is not there is left out"
    [ pinned ]
    (files ~remaining:[] { solo with identity_file = ".masc/ssh/nowhere/solo-box.key" });
  (* An entry that stays reaches the key through a link in the folder. *)
  save (under ".masc/ssh/solo-box.key") "fixture";
  Unix.symlink (under ".masc/ssh/solo-box.key") (under ".masc/ssh/alias.key");
  let through_link = { reader with name = "link-box"; identity_file = ".masc/ssh/alias.key" } in
  check (option string) "a key an entry that stays reads through a link"
    (Some ("kept " ^ under ".masc/ssh/solo-box.key" ^ ": endpoint link-box reads it"))
    (List.nth_opt (files ~remaining:[ through_link ] solo) 0)
;;

(* The list a Keeper reads is its own endpoint and the endpoints a call of
   its may name, in the order the registry declares them, each with the note
   the operator wrote. A name the call rule refuses is not listed, so the
   list and the call agree. *)
let test_a_keeper_lists_its_own_endpoint_and_the_ones_it_can_name () =
  let base_path = call_endpoint_fixture () in
  let listed keeper_name =
    match Keeper_sandbox_ssh.endpoints_for_keeper ~base_path ~keeper_name with
    | Error detail -> fail detail
    | Ok listed ->
      List.map
        (fun (item : Keeper_sandbox_ssh.listed_endpoint) ->
          item.endpoint.Exec_ssh_endpoint.name, item.home, item.note)
        listed
  in
  let rows = list (triple string bool (option string)) in
  check rows "another Keeper's private account is listed under neither name"
    [ "build-box", true, None
    ; "mac-builder", false, Some "macOS, arm64"
    ; "other-port", false, None
    ]
    (listed "keeper-a");
  check rows "the Keeper on a private account sees both names for it"
    [ "build-box", false, None
    ; "mac-builder", false, Some "macOS, arm64"
    ; "solo-box", true, None
    ; "solo-alias", false, None
    ; "other-port", false, None
    ]
    (listed "keeper-b");
  (* A Keeper whose own endpoint is not registered has no home in the list.
     The names a call of its may still give are the shared ones. *)
  save_call_endpoint_home ~base_path "keeper-d" "gone";
  check rows "an unregistered own endpoint leaves the shared names, none of them home"
    [ "build-box", false, None
    ; "mac-builder", false, Some "macOS, arm64"
    ; "other-port", false, None
    ]
    (listed "keeper-d");
  save
    (Filename.concat base_path ".masc/config/keepers/keeper-c.toml")
    "[keeper]\ninstructions = \"remote test keeper\"\nsandbox_profile = \"remote_ssh\"\n";
  match Keeper_sandbox_ssh.endpoints_for_keeper ~base_path ~keeper_name:"keeper-c" with
  | Ok _ -> fail "a Keeper with no endpoint of its own has no list"
  | Error detail ->
    check bool "the missing endpoint is the reason" true
      (String.starts_with ~prefix:"remote_ssh_endpoint_missing: " detail)
;;

(* [keeper_lane_status] carries that list for a remote_ssh Keeper. Reading it
   probes nothing, so every endpoint reads [not_asked] in a process that has
   dispatched nowhere. The view of every Keeper's own lane does not carry
   it. *)
let test_lane_status_lists_endpoints_with_their_notes () =
  with_eio @@ fun ~clock:_ ->
  let base_path = call_endpoint_fixture () in
  let config = Workspace.default_config base_path in
  let meta_for name =
    match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
    | Error detail -> fail detail
    | Ok meta ->
      { meta with
        Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
      }
  in
  let meta = meta_for "keeper-a" in
  let member = Yojson.Safe.Util.member in
  let status = Keeper_tool_lane_status.handle ~config ~meta ~args:(`Assoc []) in
  let endpoints =
    match member "endpoints" status with
    | `List items -> items
    | _ -> fail "endpoints is not a list"
  in
  let json = testable Yojson.Safe.pp Yojson.Safe.equal in
  check (list json) "names in registry order"
    [ `String "build-box"; `String "mac-builder"; `String "other-port" ]
    (List.map (member "name") endpoints);
  check (list json) "the Keeper's own endpoint is marked"
    [ `Bool true; `Bool false; `Bool false ]
    (List.map (member "home") endpoints);
  check (list json) "the operator's note is shown as written, or null"
    [ `Null; `String "macOS, arm64"; `Null ]
    (List.map (member "note") endpoints);
  check (list json) "reading the list probes nothing"
    [ `String "not_asked"; `String "not_asked"; `String "not_asked" ]
    (List.map (fun item -> member "state" (member "probe" item)) endpoints);
  check json "the own-lane view carries no list" `Null
    (member "endpoints" (Keeper_tool_lane_status.own_lane ~config ~meta));
  (* A Keeper with no endpoint of its own is told why it has no list. *)
  save
    (Filename.concat base_path ".masc/config/keepers/keeper-c.toml")
    "[keeper]\ninstructions = \"remote test keeper\"\nsandbox_profile = \"remote_ssh\"\n";
  let unlisted =
    Keeper_tool_lane_status.handle ~config ~meta:(meta_for "keeper-c") ~args:(`Assoc [])
  in
  check json "no list without an endpoint of its own" `Null (member "endpoints" unlisted);
  match member "endpoints_unavailable" unlisted with
  | `String detail ->
    check bool "the missing endpoint is the reason" true
      (String.starts_with ~prefix:"remote_ssh_endpoint_missing: " detail)
  | _ -> fail "endpoints_unavailable is not a string"
;;

(* The managed pool is declared without a note. A Keeper that lives on another
   machine still sees which name starts a VM, and that name is one its call
   can give. *)
let remote_ssh_meta name =
  match Masc_test_deps.meta_of_json_fixture (`Assoc [ "name", `String name ]) with
  | Error detail -> fail detail
  | Ok meta ->
    { meta with
      Keeper_meta_contract.sandbox_profile = Keeper_types_profile_sandbox.Remote_ssh
    }
;;

(* The result of a call says which network it had. A guest of the pool has
   none, whatever the Keeper's own setting is. *)
let test_a_call_in_a_vm_reports_no_network () =
  with_env "MASC_KEEPER_SANDBOX_PREFLIGHT_ENABLED" "false" @@ fun () ->
  with_eio @@ fun ~clock:_ ->
  let base_path = call_endpoint_fixture () in
  let meta =
    { (remote_ssh_meta "keeper-a") with
      Keeper_meta_contract.network_mode = Keeper_types_profile_sandbox.Network_inherit
    }
  in
  let reported (endpoint : Exec_ssh_endpoint.t) =
    Ssh_stand_in.save_keys ~base_path endpoint;
    match
      Keeper_tool_execute_route.resolve ~factory:None ~base_path ~meta
        ~endpoint:(Some endpoint) ~cwd:endpoint.remote_root
        ~intent:Keeper_tool_execute_typed_input.Auto ~timeout_sec:2.0
        ~on_receipt:(fun _ -> ())
    with
    | Error error -> fail error.message
    | Ok route -> Yojson.Safe.Util.(member "network_mode" (`Assoc route.conditions) |> to_string)
  in
  check string "an account has the network of its machine" "inherit" (reported endpoint);
  let pool internet =
    { endpoint with
      name = "vm-pool"
    ; remote_root = "/masc-work"
    ; channel = Exec_ssh_endpoint.Firecracker_pool { default_for_new_keepers = false; internet }
    }
  in
  check string "a VM has none" "none" (reported (pool false));
  check string "until the operator turns it on" "inherit" (reported (pool true))
;;

(* A Keeper is marked blocked when its own machine did not take a request. One
   it named for a single call may fail while every other call still runs. *)
let test_only_its_own_machine_blocks_a_keeper () =
  with_eio @@ fun ~clock:_ ->
  let config = Workspace.default_config (call_endpoint_fixture ()) in
  let base_path = config.base_path in
  let ssh_bin, _ = make_stub ~dir:base_path ~mode:"connection-lost" in
  let failed_on endpoint =
    let _, runner = runner_of ~keeper_name:"keeper-a" ~endpoint ~base_path ~ssh_bin in
    let status, _, _ = run_request runner () in
    check status_testable "the request failed" (Unix.WEXITED 1) status;
    (match Keeper_sandbox_remote.lane_standing ~base_path ~keeper_name:"keeper-a" with
     | Some (Keeper_sandbox_remote.Lane_failed { endpoint = failed; _ }) ->
       check string "on this machine" endpoint.Exec_ssh_endpoint.name failed
     | Some (Keeper_sandbox_remote.Lane_answering _ | Keeper_sandbox_remote.Lane_other_build _)
     | None -> fail "no failure was kept");
    Option.is_some
      (Keeper_status_bridge.sandbox_lane_blocker_observation config (remote_ssh_meta "keeper-a"))
  in
  check bool "another machine leaves it working" false
    (failed_on { endpoint with name = "mac-builder" });
  check bool "its own machine blocks it" true (failed_on endpoint);
  save (Filename.concat base_path ".masc/config/keepers/keeper-a.toml") "[keeper\n";
  check bool "a declaration that does not read hides no failure" true (failed_on endpoint)
;;

let test_lane_status_tells_a_vm_from_an_account () =
  with_eio @@ fun ~clock:_ ->
  let base_path = call_endpoint_fixture () in
  let runtime = Filename.concat base_path ".masc/config/runtime.toml" in
  save runtime
    (In_channel.with_open_bin runtime In_channel.input_all
     ^ "\n[exec.ssh.endpoints.vm-pool]\nhost = \"127.0.0.1\"\nuser = \"masc-pool\"\n\
        remote_root = \"/masc-work\"\nworkspace_pool = \"firecracker\"\n");
  let meta = remote_ssh_meta "keeper-a" in
  let kinds =
    Keeper_tool_lane_status.handle ~config:(Workspace.default_config base_path) ~meta
      ~args:(`Assoc [])
    |> Yojson.Safe.Util.member "endpoints"
    |> Yojson.Safe.Util.to_list
    |> List.map (fun item ->
      Yojson.Safe.Util.
        (item |> member "name" |> to_string, item |> member "kind" |> to_string))
  in
  check (list (pair string string)) "only the pool starts a VM"
    [ "build-box", "ssh_account"
    ; "mac-builder", "ssh_account"
    ; "other-port", "ssh_account"
    ; "vm-pool", "firecracker_vm"
    ]
    kinds;
  check (result (pair string string) string) "a call may name it"
    (Ok ("vm-pool", "masc-pool"))
    (resolved_call_endpoint ~base_path ~keeper_name:"keeper-a" ~requested:(Some "vm-pool"))
;;

(* Unchanged bytes are parsed once: the second read answers with the list
   the first one built. An edit is read by the next call, and so is a return
   to the earlier bytes. *)
let test_registry_parse_is_reused_for_unchanged_bytes () =
  let base_path = temp_dir () in
  let config_dir = Filename.concat base_path ".masc/config" in
  Fs_compat.mkdir_p config_dir;
  let config_path = Filename.concat config_dir "runtime.toml" in
  let read () =
    match Keeper_sandbox_ssh.configured_endpoints ~base_path with
    | Ok endpoints -> endpoints
    | Error detail -> fail detail
  in
  let declared = Exec_ssh_endpoint.to_toml endpoint in
  save config_path declared;
  let first = read () in
  check bool "the same bytes answer with the list already built" true (read () == first);
  (match Keeper_sandbox_ssh.resolve_endpoint_name ~base_path ~name:endpoint.name with
   | Ok found -> check bool "a lookup by name reads that list" true (List.memq found first)
   | Error detail -> fail detail);
  save config_path "";
  check int "an edit is read by the next call" 0 (List.length (read ()));
  save config_path declared;
  (match read () with
   | [ found ] -> check string "the earlier bytes are read again" endpoint.name found.name
   | _ -> fail "the registry did not return the configured endpoint")
;;

let test_endpoint_namespace_roundtrip () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  let keepers = Filename.concat base_path ".masc/config/keepers" in
  Fs_compat.mkdir_p keepers;
  save (Filename.concat base_path ".masc/config/runtime.toml")
    (Exec_ssh_endpoint.to_toml endpoint);
  save (Filename.concat keepers "keeper-a.toml")
    "[keeper]\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = \"build-box\"\n";
  let meta = match Masc_test_deps.meta_of_json_fixture
    (`Assoc [ "name", `String "keeper-a" ]) with
    | Error error -> fail error
    | Ok meta -> { meta with Keeper_meta_contract.sandbox_profile =
        Keeper_types_profile_sandbox.Remote_ssh } in
  let profile_defaults = { Keeper_types_profile_defaults.empty_keeper_profile_defaults with
    remote_endpoint = Some endpoint.name } in
  let root = match Keeper_workspace_namespace.resolve ~config ~meta ~profile_defaults with
    | Ok root -> root | Error error -> fail error in
  check string "model root belongs to the endpoint"
    "/srv/masc/playground/keeper-a" root;
  let host_root = Keeper_sandbox.host_root_abs_of_meta ~config meta
    |> Keeper_alerting_path.normalize_path_for_check_stripped in
  let cwd = match Keeper_tool_execute_path.resolve_tool_execute_cwd ~remote_workspace_root:(Some root) ~config ~meta
    ~write_enabled:false ~args:(`Assoc [ "cwd", `String root ]) with
    | Ok cwd -> cwd | Error error -> fail error in
  check string "returned absolute cwd resolves through containment" host_root cwd;
  let overlap_root = Filename.concat base_path "keeper-a" in
  let overlap_config = Workspace.default_config (Filename.concat overlap_root "workspace") in
  let overlap_host = Keeper_sandbox.host_root_abs_of_meta ~config:overlap_config meta
    |> Keeper_alerting_path.normalize_path_for_check_stripped in
  List.iter (fun (label, args, expected) ->
    match Keeper_tool_execute_path.resolve_tool_execute_cwd
      ~remote_workspace_root:(Some overlap_root) ~config:overlap_config ~meta
      ~write_enabled:false ~args with
    | Ok actual -> check string label expected
        (Keeper_alerting_path.normalize_path_for_check_stripped actual)
    | Error error -> fail error)
    [ "omitted cwd is not projected twice", `Assoc [], overlap_host
    ; "relative cwd is not projected twice", `Assoc [ "cwd", `String "subdir" ],
      Filename.concat overlap_host "subdir" ];
  let location = Keeper_sandbox_repo_path.execution_location_json
    ~remote_workspace_root:(Some root) ~config ~meta ~args:(`Assoc []) ~cwd in
  check string "metadata and process use the same namespace" root
    Yojson.Safe.Util.(member "cwd" location |> to_string);
  let remote_file = Filename.concat root "notes.txt" in
  let host_file = Filename.concat host_root "notes.txt" in
  check string "projection uses the captured namespace" host_file
    (Keeper_workspace_namespace.project_input ~remote_workspace_root:root ~config ~meta remote_file);
  save (Filename.concat base_path ".masc/config/runtime.toml")
    (Exec_ssh_endpoint.to_toml { endpoint with remote_root = "/srv/replaced" });
  check string "registry replacement cannot retarget a captured path" host_file
    (Keeper_workspace_namespace.project_input ~remote_workspace_root:root ~config ~meta remote_file);
  let other_path = "/srv/replaced/keeper-a/notes.txt" in
  check string "a different endpoint's absolute name is not borrowed" other_path
    (Keeper_workspace_namespace.project_input ~remote_workspace_root:root ~config ~meta other_path);
  (match Keeper_tool_shared_runtime.resolve_keeper_read_path
    ~config ~meta ~raw_path:host_file with
   | Ok path -> check string "absolute Read reuses the endpoint path" host_file path
   | Error refusal -> fail refusal.message);
  (match Keeper_tool_shared_runtime.resolve_keeper_confined_write_path
    ~config ~meta ~endpoint:Keeper_alerting_path.Lexical_entry ~raw_path:host_file with
   | Ok path -> check string "absolute Write reuses the endpoint path" host_file
       (Keeper_alerting_path.confined_host_path path)
   | Error refusal -> fail refusal.message);
  check bool "sibling endpoint tree remains refused" true
    (Result.is_error (Keeper_tool_shared_runtime.resolve_keeper_read_path
      ~config ~meta ~raw_path:"/srv/masc/playground/keeper-b/notes.txt"));
  let missing = { profile_defaults with remote_endpoint = Some "absent" } in
  check bool "unknown endpoint cannot invent a prompt root" true
    (Result.is_error (Keeper_workspace_namespace.resolve ~config ~meta ~profile_defaults:missing));
  (match Keeper_tool_execute_path.resolve_tool_execute_cwd_typed
    ~remote_workspace_root:None ~config ~meta ~write_enabled:false ~args:(`Assoc []) with
   | Ok _ -> fail "unresolved SSH namespace was admitted"
   | Error error -> check bool "namespace failures belong to the dependency" true
       (Keeper_tool_execute_path.execute_cwd_resolution_error_class error
        = Tool_result.Dependency_unavailable))
;;

let test_validation_refusals_keep_the_captured_endpoint_namespace () =
  with_eio @@ fun ~clock:_ ->
  let base_path = temp_dir () in
  let config = Workspace.default_config base_path in
  let keepers = Filename.concat base_path ".masc/config/keepers" in
  Fs_compat.mkdir_p keepers;
  save (Filename.concat base_path ".masc/config/runtime.toml")
    (Exec_ssh_endpoint.to_toml endpoint);
  let save_profile remote_endpoint =
    save (Filename.concat keepers "keeper-a.toml")
      (Printf.sprintf
         "[keeper]\ninstructions = \"Remote input validation fixture\"\nsandbox_profile = \"remote_ssh\"\nremote_endpoint = %S\n"
         remote_endpoint)
  in
  save_profile endpoint.name;
  let meta = match Masc_test_deps.meta_of_json_fixture
    (`Assoc [ "name", `String "keeper-a" ]) with
    | Error error -> fail error
    | Ok meta -> { meta with Keeper_meta_contract.sandbox_profile =
        Keeper_types_profile_sandbox.Remote_ssh } in
  let root = Keeper_sandbox_remote.keeper_root
    ~remote_root:endpoint.remote_root ~keeper_name:meta.name in
  let dispatched = ref 0 in
  let previous = !(Keeper_tool_execute_runtime.For_testing.dispatch_override) in
  Fun.protect
    ~finally:(fun () -> Keeper_tool_execute_runtime.For_testing.dispatch_override := previous)
    (fun () ->
      Keeper_tool_execute_runtime.For_testing.dispatch_override := Some (fun () ->
        incr dispatched;
        fail "validation refusal reached shell dispatch");
      let refuse ?(class_ = Tool_result.Policy_rejection) args =
        let result = Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
          ~turn_sandbox_factory:None ~config ~meta
          ~shell_ir_rewrite:Keeper_shell_tool_command.refuse_reserved_command
          ~result_projection:Tool_output.default_model_projection ~args () in
        (match result.disposition with
         | Tool_result.Failed actual ->
           check string ("typed refusal: " ^ result.raw_output)
             (Tool_result.tool_failure_class_to_string class_)
             (Tool_result.tool_failure_class_to_string actual)
         | Tool_result.Completed _ | Tool_result.Deferred _ ->
           fail "the validation refusal produced no failure");
        check bool "the refusal remains proven pre-effect" true
          (result.failure_effect_disposition = Tool_result.Proven_pre_effect);
        check int "no shell dispatch" 0 !dispatched;
        Yojson.Safe.from_string result.raw_output
      in
      List.iter (fun (args, expected_cwd) ->
        let json = refuse args in
        let open Yojson.Safe.Util in
        check bool "typed admission refusal" true (member "typed" json = `Bool true);
        let location = member "execution_location" json in
        check string "refusal cwd names the endpoint" expected_cwd
          (member "cwd" location |> to_string);
        check string "the captured endpoint owns the root" root
          (member "playground_root" location |> to_string))
        [ `Assoc [ "argv", `List [] ], root
        ; `Assoc [ "argv", `List []; "cwd", `String root ], root
        ; `Assoc [ "argv", `List []; "cwd", `String "src" ], Filename.concat root "src"
        ; `Assoc [ "argv", `String "echo" ], root
        ; `Null, root
        ; `Assoc [ "argv", `List [ `String "echo" ]; "timeout_sec", `Int 0 ], root
        ];
      let outside = "/srv/another-keeper" in
      let rejected = refuse (`Assoc [ "argv", `List []; "cwd", `String outside ]) in
      let open Yojson.Safe.Util in
      check string "the cwd refusal stays authoritative" "cwd_outside_sandbox"
        (member "code" rejected |> to_string);
      check bool "an unsafe cwd is not invented" true
        (member "cwd" (member "execution_location" rejected) = `Null);
      let reason = match Keeper_remote_path.host_to_remote ~lane:Keeper_remote_path.Ssh_endpoint
        ~base_path ~remote_workspace_root:root ~keeper:meta.name outside with
        | Ok _ -> fail "the out-of-jail fixture unexpectedly projected"
        | Error refusal -> Keeper_remote_path.jail_refusal_to_string refusal in
      check string "the namespace is resolved even when its cwd is refused" reason
        (member "execution_location" rejected |> member "reason" |> to_string);
      save_profile "absent";
      let unavailable = refuse ~class_:Tool_result.Dependency_unavailable
        (`Assoc [ "argv", `List [] ]) in
      check bool "an unresolved endpoint invents no execution location" true
        (member "execution_location" unavailable = `Null))
;;

let () =
  match Array.to_list Sys.argv with
  | _ :: "--ssh-client" :: _ -> client_main ()
  | _ :: "--ssh-stub" :: _ -> stub_main ()
  | _ ->
    run "keeper_sandbox_ssh"
      [ ( "runner"
        , [ test_case "validation refusals retain the captured endpoint namespace" `Quick
              test_validation_refusals_keep_the_captured_endpoint_namespace
          ; test_case "endpoint namespace roundtrip" `Quick test_endpoint_namespace_roundtrip
          ; test_case "pinned argv + framed streams" `Quick test_argv_frame_stream_and_exit
          ; test_case "commands share one login" `Quick test_commands_share_one_login
          ; test_case "a slot is free when its ssh is gone" `Quick
              test_a_slot_is_free_when_its_ssh_is_gone
          ; test_case "a removed key ends its connection" `Quick
              test_a_removed_key_ends_its_connection
          ; test_case "no server sends nothing" `Quick test_no_server_sends_nothing
          ; test_case "a deadline ends the wait for a login" `Quick
              test_a_deadline_ends_the_wait_for_a_login
          ; test_case "signal + remote timeout" `Quick test_signal_and_remote_timeout
          ; test_case "transport failures" `Quick test_transport_failures
          ; test_case "nothing is sent before the machine is ready" `Quick
              test_nothing_is_sent_before_the_machine_is_ready
          ; test_case "a machine that uses up its time is what failed" `Quick
              test_a_machine_that_uses_up_its_time_is_what_failed
          ; test_case "nonallowlisted env fails before spawn" `Quick
              test_nonallowlisted_env_fails_before_spawn
          ; test_case "shim error" `Quick test_shim_error
          ; test_case "preflight retains transport and payload failures" `Quick
              test_preflight_failure_provenance
          ; test_case "remote paths preserved in streams" `Quick
              test_remote_paths_preserved_in_streams
          ; test_case "cancellation ends the command and not the connection" `Quick
              test_cancellation_ends_the_command_and_not_the_connection
          ; test_case "Shell IR target resolves endpoint" `Quick
              test_shell_ir_target_resolves_endpoint
          ; test_case "a named endpoint is where the call runs" `Quick
              test_a_named_endpoint_is_where_the_call_runs
          ; test_case "a call names another registered endpoint" `Quick
              test_a_call_names_another_registered_endpoint
          ; test_case "a call cannot name an unknown or private endpoint" `Quick
              test_a_call_cannot_name_an_unknown_or_private_endpoint
          ; test_case "a private account stays private under another name" `Quick
              test_a_private_account_stays_private_under_another_name
          ; test_case "the credential files an endpoint alone reads" `Quick
              test_the_credential_files_an_endpoint_alone_reads
          ; test_case "the endpoint a Keeper alone names" `Quick
              test_the_endpoint_a_keeper_alone_names
          ; test_case "a named endpoint refuses delegated tools before preflight" `Quick
              test_named_endpoint_refuses_delegation_before_preflight
          ; test_case "a Keeper lists its own endpoint and the ones it can name" `Quick
              test_a_keeper_lists_its_own_endpoint_and_the_ones_it_can_name
          ; test_case "lane status lists endpoints with their notes" `Quick
              test_lane_status_lists_endpoints_with_their_notes
          ; test_case "lane status tells a VM from an account" `Quick
              test_lane_status_tells_a_vm_from_an_account
          ; test_case "a call in a VM reports no network" `Quick
              test_a_call_in_a_vm_reports_no_network
          ; test_case "only its own machine blocks a Keeper" `Quick
              test_only_its_own_machine_blocks_a_keeper
          ; test_case "unsafe typed destination rejected before side effects"
              `Quick test_destination_validation_before_side_effects
          ; test_case "secret env admits only names the endpoint lists" `Quick
              test_secret_env_admits_only_names_the_endpoint_lists
          ; test_case "a command's own value wins over a secret" `Quick
              test_a_commands_own_value_wins_over_a_secret
          ; test_case "an unreadable secret store is refused" `Quick
              test_an_unreadable_secret_store_is_refused
          ; test_case "registry reading is not execution readiness" `Quick
              test_registry_read_does_not_create_execution_state
          ; test_case "registry parse is reused for unchanged bytes" `Quick
              test_registry_parse_is_reused_for_unchanged_bytes
          ] )
      ]
