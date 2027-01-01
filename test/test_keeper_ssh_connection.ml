(** The owner of the SSH connections to one machine, with a real OpenSSH and the
    real shim on both ends (RFC
    an-ssh-connection-is-opened-once-and-used-again, §7 step 3): a case for
    every line of its §5 that the design rests on.

    The machine is this host. [sshd -i] serves one connection as the proxy
    command of [ssh], so no port is opened, and it logs this user in with a key
    made for the case. *)

open Alcotest
module Plan = Masc.Keeper_ssh_connection_plan
module Ssh = Masc.Keeper_ssh_connection
module Session_check = Masc.Keeper_ssh_session_check

let self = ref ""
let shim = ref ""
let ( // ) = Filename.concat
let save path text = Out_channel.with_open_bin path (fun out -> output_string out text)
let load path = In_channel.with_open_bin path In_channel.input_all

(* ── Processes ─────────────────────────────────────────────────────────── *)

type process =
  { pid : int
  ; parent : int
  ; name : string
  ; alive : bool
  }

let process pid =
  match load (Printf.sprintf "/proc/%d/stat" pid) with
  | exception Sys_error _ -> None
  | stat ->
    let opening = String.index stat '(' and closing = String.rindex stat ')' in
    let after = String.sub stat (closing + 2) (String.length stat - closing - 2) in
    (match String.split_on_char ' ' after with
     | state :: parent :: _ ->
       Some
         { pid
         ; parent = int_of_string parent
         ; name = String.sub stat (opening + 1) (closing - opening - 1)
         ; alive = not (String.equal state "Z")
         }
     | [] | [ _ ] -> None)

let processes () =
  List.filter_map
    (fun entry -> Option.bind (int_of_string_opt entry) process)
    (Array.to_list (Sys.readdir "/proc"))

let rec below pid all =
  List.concat_map (fun it -> if it.parent = pid then it :: below it.pid all else []) all

let alive pid = Option.fold ~none:false ~some:(fun it -> it.alive) (process pid)

let signal signal it =
  try Unix.kill it.pid signal with
  | Unix.Unix_error (Unix.ESRCH, _, _) -> ()

(* Those of them that are still there after ten seconds. *)
let rec outlive ?(tries = 200) them =
  match List.filter (fun it -> alive it.pid) them with
  | [] -> []
  | some when tries = 0 -> List.map (fun it -> it.name) some
  | _ :: _ ->
    Unix.sleepf 0.05;
    outlive ~tries:(tries - 1) them

let started_here () = below (Unix.getpid ()) (processes ())

(* The machine's end of every connection this process has. *)
let machine_end () =
  List.filter (fun it -> String.starts_with ~prefix:"sshd" it.name) (started_here ())

let ssh_left () =
  List.filter_map
    (fun it -> if it.alive && String.equal it.name "ssh" then Some it.name else None)
    (started_here ())

(* ── The machine ───────────────────────────────────────────────────────── *)

let ssh = "/usr/bin/ssh"
let ssh_keygen = "/usr/bin/ssh-keygen"
let sshd = "/usr/sbin/sshd"
let setsid = "/usr/bin/setsid"

type machine =
  { dir : string
  ; ssh_options : string list
  }

let key machine = machine.dir // "key"
let known_hosts machine = machine.dir // "known_hosts"
let authorized_keys machine = machine.dir // "authorized_keys"
let root machine = machine.dir // "root"
let shim_config machine = machine.dir // "shim.conf"

let make_key path =
  let argv = [| ssh_keygen; "-q"; "-t"; "ed25519"; "-N"; ""; "-C"; "test"; "-f"; path |] in
  let pid = Unix.create_process ssh_keygen argv Unix.stdin Unix.stdout Unix.stderr in
  match Unix.waitpid [] pid with
  | _, Unix.WEXITED 0 -> ()
  | _, (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _) -> failf "no key at %s" path

let with_machine ?(sshd_options = []) ?(ssh_options = []) use =
  if not (List.for_all Sys.file_exists [ ssh; ssh_keygen; sshd; setsid ]) then skip ();
  let dir = Unix.realpath (Filename.temp_dir "ssh-machine-" "") in
  let machine = { dir; ssh_options } in
  let log = dir // "sshd.log" in
  Fun.protect
    ~finally:(fun () -> Fs_compat.remove_tree dir)
    (fun () ->
      make_key (key machine);
      make_key (dir // "host_key");
      save (authorized_keys machine) (load (key machine ^ ".pub"));
      (* ssh would offer this key even after the other file has changed. *)
      Sys.remove (key machine ^ ".pub");
      save (known_hosts machine) ("machine " ^ load (dir // "host_key.pub"));
      Unix.mkdir (root machine) 0o700;
      save (shim_config machine)
        (Printf.sprintf "remote_root=%s\nscratch_root=%s\n" (root machine) (root machine));
      Unix.chmod (shim_config machine) 0o644;
      save (dir // "sshd_config")
        (String.concat "\n"
           ([ "HostKey " ^ (dir // "host_key")
            ; "AuthorizedKeysFile " ^ authorized_keys machine
            ; "PasswordAuthentication no"
            ; "KbdInteractiveAuthentication no"
            ; "UsePAM no"
            ; "StrictModes no"
            ; "PidFile none"
            ]
            @ sshd_options
            @ [ "" ]));
      try use machine with
      | exn ->
        let backtrace = Printexc.get_raw_backtrace () in
        if Sys.file_exists log then prerr_string (load log);
        Printexc.raise_with_backtrace exn backtrace)

(* What the server gives ssh, with the options it gives today. *)
let ssh_argv machine ~control =
  (* In a session of its own the machine's end gets no signal that is meant for
     the server's. It does not hold the stderr of ssh open either: no machine
     does. *)
  let machine_end =
    Printf.sprintf "%s %s -i -f %s -E %s 2>/dev/null" setsid sshd
      (machine.dir // "sshd_config") (machine.dir // "sshd.log")
  in
  let options =
    machine.ssh_options
    @ [ "BatchMode=yes"
      ; "ConnectTimeout=10"
      ; "GlobalKnownHostsFile=/dev/null"
      ; "IdentitiesOnly=yes"
      ; "IdentityAgent=none"
      ; "ProxyCommand=" ^ machine_end
      ; "ServerAliveCountMax=2"
      ; "ServerAliveInterval=15"
      ; "StrictHostKeyChecking=yes"
      ; "UserKnownHostsFile=" ^ known_hosts machine
      ]
  in
  [ ssh; "-T"; "-F"; "none" ]
  @ control
  @ List.concat_map (fun option -> [ "-o"; option ]) options
  @ [ "-i"; key machine; (Unix.getpwuid (Unix.getuid ())).Unix.pw_name ^ "@machine" ]

let opens_connection control = List.mem "ControlMaster=yes" control
let a_second_late argv = [ "/bin/sh"; "-c"; "sleep 1; exec \"$@\""; "sh" ] @ argv

let shim_command machine =
  Printf.sprintf "env %s=%s %s" Exec_ssh_protocol.shim_config_env_var
    (Filename.quote (shim_config machine))
    (Filename.quote !shim)

let answer_and_stay machine = shim_command machine ^ " --probe && exec cat"
let ready_then_shim machine = "echo ready && exec " ^ shim_command machine

let request ?(stdin = "") machine script =
  let request : Exec_ssh_protocol.request =
    { v = V3
    ; argv = [ "/bin/sh"; "-c"; script ]
    ; env = []
    ; cwd = root machine
    ; remote_root = root machine
    ; timeout_sec = 60.
    ; stdin = Framed (Int64.of_int (String.length stdin))
    ; mode = Effect
    ; acceptance_frame = false
    ; live_paths = false
    }
  in
  match Exec_ssh_protocol.encode_request request ~stdin with
  | Ok frame -> frame
  | Error detail -> fail detail

(* ── What came of it, in words ─────────────────────────────────────────── *)

let status_text = function
  | Unix.WEXITED code -> Printf.sprintf "exit %d" code
  | Unix.WSIGNALED signal -> Printf.sprintf "signal %d" signal
  | Unix.WSTOPPED signal -> Printf.sprintf "stopped by %d" signal

let cause_text = function
  | Ssh.Host_failure detail -> "host failure: " ^ detail
  | Ssh.No_answer -> "no answer"
  | Ssh.Not_a_shim line -> "not a shim: " ^ line
  | Ssh.Ssh_exited status -> "ssh " ^ status_text status
  | Ssh.Let_go Plan.Files_changed -> "files changed"
  | Ssh.Let_go Plan.Files_unreadable -> "files unreadable"
  | Ssh.Let_go Plan.Served_long_enough -> "served long enough"
  | Ssh.Let_go Plan.Silent -> "silent"
  | Ssh.Let_go Plan.Session_refused -> "session refused"
  | Ssh.Cut_off -> "cut off"

let unready_text = function
  | Ssh.Ready_line_late -> "late"
  | Ssh.Other_first_line line -> "first line " ^ line
  | Ssh.Ended_before_ready None -> "ended"
  | Ssh.Ended_before_ready (Some status) -> status_text status
  | Ssh.Failed_before_ready detail -> "failed: " ^ detail
  | Ssh.Ended_before_input None -> "ended before input"
  | Ssh.Ended_before_input (Some status) -> "before input: " ^ status_text status
  | Ssh.Withdrawn reason -> "withdrawn: " ^ reason

let connection_text = function
  | None -> ""
  | Some { Ssh.cause; said = _ } -> "; connection: " ^ cause_text cause

(* "exit 3: text" is a command that ran to its end and wrote "text". *)
let outcome_text = function
  | Ssh.Not_ready { cause; stderr = _; connection } ->
    "not sent, " ^ unready_text cause ^ connection_text connection
  | Ssh.Exited { status = Unix.WEXITED 0; stdout; stderr; connection = None } ->
    (match Exec_ssh_protocol.parse_trailer stderr with
     | Ok { exit = Some code; _ } -> Printf.sprintf "exit %d: %s" code stdout
     | Ok { exit = None; _ } -> "ended by the shim: " ^ stderr
     | Error detail -> detail)
  | Ssh.Exited { status; stdout = _; stderr = _; connection } ->
    "lost, " ^ status_text status ^ connection_text connection
  | Ssh.Timed_out { stdout; stderr = _ } -> "timed out: " ^ stdout
  | Ssh.Broken { reason = _; stdout; stderr = _ } -> "broken: " ^ stdout

let change_text = function
  | Ssh.Opened _ -> "opened"
  | Ssh.Not_opened { cause; said = _ } -> "not opened: " ^ cause_text cause
  | Ssh.Ended { ended = { cause; said = _ }; open_sec = _; commands } ->
    Printf.sprintf "ended with %d commands: %s" commands (cause_text cause)

(* ── The server ────────────────────────────────────────────────────────── *)

type server =
  { machine : machine
  ; connections : Ssh.t
  ; sw : Eio.Switch.t
  ; clock : float Eio.Time.clock_ty Eio.Resource.t
  ; changes : Ssh.change list ref  (* the last one first *)
  ; sockets : string list ref  (* one for every ssh, the last one first *)
  }

let limits = Ssh.limits ~opens_within_sec:20. ~answers_within_sec:60.

let socket_of control =
  List.find_map
    (fun option ->
      match String.split_on_char '=' option with
      | [ "ControlPath"; path ] -> Some path
      | [] | _ :: _ -> None)
    control

exception Stop

(* Runs [use] in a server that stops when it returns, or raises [Stop]. *)
let with_server ?(limits = limits) ?(open_command = answer_and_stay) ?(ssh = ssh_argv) machine use =
  let changes = ref [] in
  let sockets = ref [] in
  let of_machine : Ssh.machine =
    { ssh =
        (fun ~control ->
          sockets := Option.to_list (socket_of control) @ !sockets;
          ssh machine ~control)
    ; open_command = open_command machine
    ; identity_file = key machine
    ; known_hosts_file = known_hosts machine
    }
  in
  let serve env =
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock 50. @@ fun () ->
    Eio.Switch.run @@ fun server_sw ->
    let connections =
      Ssh.create ~sw:server_sw ~clock
        ~cwd:Eio.Path.(Eio.Stdenv.fs env / machine.dir)
        ~env:(Array.append [| "SHELL=/bin/sh" |] (Unix.environment ()))
        ~on_change:(fun change -> changes := change :: !changes)
        ~limits of_machine
    in
    Eio.Switch.run @@ fun sw -> use { machine; connections; sw; clock; changes; sockets }
  in
  (try Eio_main.run serve with
   | Stop -> ());
  check (list string) "no ssh is left" [] (ssh_left ());
  check (list string) "no socket folder is left" []
    (List.filter Sys.file_exists (List.map Filename.dirname !sockets))

(* Whether it comes true within ten seconds. *)
let comes_true server condition =
  let rec poll tries =
    condition ()
    || (tries > 0
        && (Eio.Time.sleep server.clock 0.05;
            poll (tries - 1)))
  in
  poll 200

let until server what condition = check bool what true (comes_true server condition)

(* Two connections report in either order. *)
let expect_changes server expected =
  let expected = List.sort String.compare expected in
  let changes () = List.sort String.compare (List.map change_text !(server.changes)) in
  ignore (comes_true server (fun () -> List.equal String.equal expected (changes ())) : bool);
  check (list string) "what became of the connections" expected (changes ())

(* Checks of every command that its caller heard of the request being written
   when it was, and of all the output the outcome has. *)
let send ?command ?(ready_within_sec = 20.) ?(timeout_sec = 40.) ?withdrawn
    ?(on_stdout_chunk = ignore) ?(on_ended = ignore) server request =
  let command = Option.value command ~default:(ready_then_shim server.machine) in
  let writes = ref 0 in
  let heard_stdout = Buffer.create 64 in
  let heard_stderr = Buffer.create 64 in
  let expect_heard ~writes:expected ~stdout ~stderr =
    check int "how often the request was written" expected !writes;
    check bool "the caller heard all of stdout" true
      (String.equal stdout (Buffer.contents heard_stdout));
    check bool "and of stderr" true (String.equal stderr (Buffer.contents heard_stderr))
  in
  Eio.Switch.run @@ fun sw ->
  match Ssh.borrow ~sw server.connections with
  | Error (Ssh.Files_unreadable _) -> "files unreadable"
  | Error (Ssh.No_connection { cause; said = _ }) -> "no connection: " ^ cause_text cause
  | Ok lease ->
    let outcome =
      Ssh.run lease ~command ~ready_line:"ready" ~ready_within_sec
        ~request:(fun () ->
          match withdrawn with
          | Some reason -> Error reason
          | None -> Ok { Ssh.text = request; timeout_sec })
        ~on_request_write:(fun () -> incr writes)
        ~on_stdout_chunk:(fun chunk ->
          Buffer.add_string heard_stdout chunk;
          on_stdout_chunk chunk)
        ~on_stderr_chunk:(Buffer.add_string heard_stderr) ~on_ended
    in
    (match outcome with
     | Ssh.Not_ready { stderr; cause = _; connection = _ } ->
       expect_heard ~writes:0 ~stdout:"" ~stderr
     | Ssh.Exited { stdout; stderr; status = _; connection = _ }
     | Ssh.Timed_out { stdout; stderr }
     | Ssh.Broken { stdout; stderr; reason = _ } -> expect_heard ~writes:1 ~stdout ~stderr);
    outcome_text outcome

let sh ?stdin server script = send server (request ?stdin server.machine script)

(* A command in a fiber of its own. *)
type command =
  { output : Buffer.t
  ; printed : unit Eio.Promise.t  (* it has written something *)
  ; ended : unit Eio.Promise.t  (* its ssh is gone *)
  ; ends : int ref
  ; stop : unit -> unit  (* cancels the caller, whose outcome is "stopped" then *)
  ; outcome : string Eio.Promise.t
  }

let start ?command ?ready_within_sec ?timeout_sec ?withdrawn ?(listen = ignore) server script =
  let output = Buffer.create 64 in
  let printed, set_printed = Eio.Promise.create () in
  let ended, set_ended = Eio.Promise.create () in
  let stopped, set_stopped = Eio.Promise.create () in
  let outcome, set_outcome = Eio.Promise.create () in
  let ends = ref 0 in
  Eio.Fiber.fork ~sw:server.sw (fun () ->
    Eio.Promise.resolve set_outcome
      (Eio.Fiber.first
         (fun () ->
           Eio.Promise.await stopped;
           "stopped")
         (fun () ->
           send ?command ?ready_within_sec ?timeout_sec ?withdrawn server
             (request server.machine script)
             ~on_stdout_chunk:(fun chunk ->
               Buffer.add_string output chunk;
               ignore (Eio.Promise.try_resolve set_printed () : bool);
               listen chunk)
             ~on_ended:(fun () ->
               incr ends;
               ignore (Eio.Promise.try_resolve set_ended () : bool)))));
  { output
  ; printed
  ; ended
  ; ends
  ; stop = (fun () -> Eio.Promise.resolve set_stopped ())
  ; outcome
  }

let file server name = root server.machine // name
let make server name = save (file server name) ""
let expect_file server name = until server name (fun () -> Sys.file_exists (file server name))
let expect_not_run server = check bool "it did not run" false (Sys.file_exists (file server "ran"))
let run_marker = "touch ran"

(* Runs until the test makes the file "go". *)
let until_go = "echo started; while ! [ -e go ]; do sleep 0.05; done; echo done"

(* Ignores the signal that asks a command to end. Prints its process id. *)
let stubborn = "trap '' TERM; echo $$; while :; do sleep 0.2; done"

(* Holds the login shell before its ready line, once it has made "waiting". *)
let ready_after seconds machine =
  Printf.sprintf ": > %s; sleep %g; %s"
    (Filename.quote (root machine // "waiting"))
    seconds (ready_then_shim machine)

(* ── Many commands, one connection ─────────────────────────────────────── *)

let test_commands_share_a_connection () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  check string "its own input, output and exit code" "exit 3: from stdin"
    (sh server ~stdin:"from stdin" "cat; exit 3");
  check string "the next one" "exit 0: next\n" (sh server "echo next");
  expect_changes server [ "opened" ]

let test_a_released_lease_starts_no_command () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  let lease =
    Eio.Switch.run (fun sw ->
      match Ssh.borrow ~sw server.connections with
      | Ok lease -> lease
      | Error (Ssh.Files_unreadable detail) -> fail detail
      | Error (Ssh.No_connection { cause; said = _ }) -> fail (cause_text cause))
  in
  let starts = List.length !(server.sockets) in
  let writes = ref 0 and ends = ref 0 in
  let outcome =
    Ssh.run lease ~command:(ready_then_shim machine) ~ready_line:"ready"
      ~ready_within_sec:20.
      ~request:(fun () -> Ok { Ssh.text = request machine run_marker; timeout_sec = 40. })
      ~on_request_write:(fun () -> incr writes)
      ~on_stdout_chunk:ignore ~on_stderr_chunk:ignore ~on_ended:(fun () -> incr ends)
  in
  (match outcome with
   | Ssh.Not_ready _ -> ()
   | Ssh.Exited _ | Ssh.Timed_out _ | Ssh.Broken _ ->
     failf "unexpected outcome: %s" (outcome_text outcome));
  check int "no ssh started" starts (List.length !(server.sockets));
  check int "nothing sent" 0 !writes;
  check int "one end" 1 !ends;
  expect_not_run server;
  check string "a new lease still works" "exit 0: next\n" (sh server "echo next");
  expect_changes server [ "opened" ]

let test_eight_at_once () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  let own n = String.init (1 lsl 20) (fun at -> Char.chr (Char.code 'a' + ((at * n) mod 26))) in
  let commands = [ 1; 3; 5; 7; 9; 11; 15; 17 ] in
  let outcomes =
    Eio.Fiber.List.map
      (fun n -> sh server ~stdin:(own n) (Printf.sprintf "cat; exit %d" n))
      commands
  in
  List.iter2
    (fun n outcome ->
      check bool
        (Printf.sprintf "command %d got its own bytes and exit code" n)
        true
        (String.equal outcome (Printf.sprintf "exit %d: %s" n (own n))))
    commands outcomes;
  expect_changes server [ "opened" ]

(* ── A connection that cannot be used ──────────────────────────────────── *)

(* The connection itself has one of the two sessions. *)
let one_at_a_time = [ "MaxSessions 2" ]

let expect_drained server running why =
  make server "go";
  check string "the running command went on" "exit 0: started\ndone\n"
    (Eio.Promise.await running.outcome);
  expect_changes server [ "opened"; "opened"; "ended with 0 commands: " ^ why ]

let test_no_session_left () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let running = start server until_go in
  Eio.Promise.await running.printed;
  check string "the machine refuses one more session" "not sent, exit 255"
    (sh server run_marker);
  expect_not_run server;
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  expect_drained server running "session refused"

(* Nobody waits for the command any more when the machine refuses it. *)
let test_refused_without_a_caller () =
  let ssh machine ~control =
    let argv = ssh_argv machine ~control in
    if opens_connection control then argv else a_second_late argv
  in
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine ~ssh @@ fun server ->
  let running = start server until_go in
  Eio.Promise.await running.printed;
  let refused = start server run_marker in
  until server "its ssh is started" (fun () -> List.length !(server.sockets) = 3);
  refused.stop ();
  Eio.Promise.await refused.ended;
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  expect_drained server running "session refused";
  expect_not_run server

let test_no_socket () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  check string "a command" "exit 0: " (sh server "true");
  List.iter Sys.remove (List.sort_uniq String.compare !(server.sockets));
  check string "ssh opens no connection of its own" "not sent, exit 255"
    (sh server run_marker);
  expect_not_run server;
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  expect_changes server
    [ "opened"; "opened"; "ended with 0 commands: session refused" ]

(* Exactly one probe per call. A failure goes back to that caller. Only
   the next call may establish a fresh master. *)
let pool_probe server =
  let until, release = Eio.Promise.create () in
  Fun.protect ~finally:(fun () -> Eio.Promise.resolve release ()) @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  match Ssh.borrow ~pool_open:(Ssh.Preflight until) ~sw server.connections with
  | Error reason -> fail (Ssh.no_lease_to_string reason)
  | Ok lease ->
    match Ssh.first_answer lease with
    | Some _ -> "new master"
    | None ->
      let returned = ref 0 in
      match Ssh.probe_for_dispatch lease ~until ~on_ended:(fun () -> incr returned) with
      | Ok _ -> "existing master"
      | Error (Ssh.Files_unreadable reason) -> fail reason
      | Error (Ssh.No_connection { cause; said = _ }) ->
        check int "the failed probe returned its session" 1 !returned;
        cause_text cause

let test_pool_probe_no_socket () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  check string "initial probe" "new master" (pool_probe server);
  List.iter Sys.remove (List.sort_uniq String.compare !(server.sockets));
  check string "no fallback login" "ssh exit 255" (pool_probe server);
  check string "a later probe opens a new connection" "new master" (pool_probe server);
  check string "it also runs the command" "exit 0: next\n" (sh server "echo next");
  expect_changes server [ "opened"; "opened"; "ended with 0 commands: session refused" ]

let test_pool_probe_no_session_left () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let running = start server until_go in
  Eio.Promise.await running.printed;
  check string "one more probe is refused" "ssh exit 255" (pool_probe server);
  check string "a later probe opens a new connection" "new master" (pool_probe server);
  expect_drained server running "session refused"

let test_connection_breaks () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  let running = start server "echo started; sleep 20" in
  Eio.Promise.await running.printed;
  let waiting = start server run_marker ~command:(ready_after 5. machine) in
  expect_file server "waiting";
  List.iter (signal Sys.sigkill) (machine_end ());
  check string "a command that ran may have done something"
    "lost, exit 255; connection: ssh exit 255"
    (Eio.Promise.await running.outcome);
  check string "one that waited for its ready line was not sent"
    "not sent, exit 255; connection: ssh exit 255"
    (Eio.Promise.await waiting.outcome);
  (match !(server.changes) with
   | [ Ssh.Ended { ended; open_sec = _; commands = 2 }; Ssh.Opened _ ] ->
     check bool "with what ssh said about it" true (String.length ended.said > 0)
   | changes ->
     failf "not one connection that ended with two commands: %s"
       (String.concat ", " (List.map change_text changes)));
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  expect_not_run server

(* ── How many sessions a machine takes ─────────────────────────────────── *)

let sessions_text server sessions =
  match Session_check.ask server.connections ~sessions with
  | Session_check.Enough -> "enough"
  | Session_check.Only taken -> Printf.sprintf "only %d" taken
  | Session_check.Unanswered _ -> "unanswered"

let test_sessions () =
  with_machine ~sshd_options:[ "MaxSessions 4" ] @@ fun machine ->
  with_server machine @@ fun server ->
  check string "one more than it allows" "only 4" (sessions_text server 5);
  check string "as many as it allows" "enough" (sessions_text server 4);
  expect_changes server
    [ "opened"; "opened"; "ended with 0 commands: session refused" ]

let test_sessions_without_a_login () =
  with_machine @@ fun machine ->
  save (authorized_keys machine) "";
  with_server machine @@ fun server ->
  check string "nothing is known" "unanswered" (sessions_text server 4)

(* ── A machine that does not answer for a while ────────────────────────── *)

let with_machine_stopped use =
  let stopped = machine_end () in
  Fun.protect
    ~finally:(fun () -> List.iter (signal Sys.sigcont) stopped)
    (fun () ->
      List.iter (signal Sys.sigstop) stopped;
      use ())

let test_short_stop () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  let running = start server until_go in
  Eio.Promise.await running.printed;
  let sent =
    with_machine_stopped (fun () ->
      make server "go";
      let sent = start server "echo sent" in
      Eio.Time.sleep server.clock 2.;
      check bool "nothing is answered meanwhile" false (Eio.Promise.is_resolved sent.outcome);
      sent)
  in
  check string "the running command went on" "exit 0: started\ndone\n"
    (Eio.Promise.await running.outcome);
  check string "so did the one sent meanwhile" "exit 0: sent\n" (Eio.Promise.await sent.outcome);
  expect_changes server [ "opened" ]

let test_long_stop () =
  with_machine ~ssh_options:[ "ServerAliveInterval=1" ]
  @@ fun machine ->
  with_server machine @@ fun server ->
  let running = start server "echo started; sleep 20" in
  Eio.Promise.await running.printed;
  with_machine_stopped (fun () ->
    check string "ssh gives the connection up" "lost, exit 255; connection: ssh exit 255"
      (Eio.Promise.await running.outcome));
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  expect_changes server
    [ "opened"; "opened"; "ended with 1 commands: ssh exit 255" ]

(* ── Commands that are given up ────────────────────────────────────────── *)

(* For a machine that takes one command at a time: the next one runs only when
   the place of the last one is free. sshd frees it when it has read that the
   session is closed, a moment after the ssh has ended. An end that was told
   too early shows with a command that takes the two seconds the shim gives. *)
let expect_place_free server command =
  Eio.Promise.await command.ended;
  Eio.Time.sleep server.clock 0.5;
  check string "the next command runs" "exit 0: next\n" (sh server "echo next");
  check int "its end was told once" 1 !(command.ends);
  expect_changes server [ "opened" ]

let test_cancelled script () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let command = start server script in
  Eio.Promise.await command.printed;
  command.stop ();
  check string "its caller goes" "stopped" (Eio.Promise.await command.outcome);
  check bool "without waiting for its end" false (Eio.Promise.is_resolved command.ended);
  expect_place_free server command

let test_cancelled_before_ready () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let command = start server run_marker ~command:(ready_after 1. machine) in
  expect_file server "waiting";
  command.stop ();
  expect_place_free server command;
  expect_not_run server

let test_out_of_time () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let command = start server "echo started; sleep 20" ~timeout_sec:3. in
  check string "with what it wrote until then" "timed out: started\n"
    (Eio.Promise.await command.outcome);
  expect_place_free server command

(* What the machine takes to start a command is not that command's time. *)
let test_slow_start () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  check string "it has all of its time" "exit 0: ran\n"
    (send server (request machine "echo ran") ~command:(ready_after 4. machine) ~timeout_sec:3.)

let test_listener_hangs () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let listens = ref false in
  let listen _ =
    listens := true;
    Fun.protect ~finally:(fun () -> listens := false) Eio.Fiber.await_cancel
  in
  let command = start server "echo started; sleep 20" ~timeout_sec:3. ~listen in
  check string "the time limit holds" "timed out: started\n"
    (Eio.Promise.await command.outcome);
  check bool "nothing of its caller still runs" false !listens;
  expect_place_free server command

let test_ready_line_late () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let command =
    start server run_marker ~command:(ready_after 2. machine) ~ready_within_sec:1.
  in
  check string "its caller had less time" "not sent, late" (Eio.Promise.await command.outcome);
  expect_place_free server command;
  expect_not_run server

let test_a_withdrawn_request () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let command = start server run_marker ~withdrawn:"no time left" in
  check string "its caller had nothing to send" "not sent, withdrawn: no time left"
    (Eio.Promise.await command.outcome);
  expect_place_free server command;
  expect_not_run server

let test_exit_while_waiting_to_send () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let heard = Buffer.create 32 in
  let ended = ref 0 in
  let outcome =
    Eio.Switch.run @@ fun sw ->
    match Ssh.borrow ~sw server.connections with
    | Error _ -> fail "the server could not open a session"
    | Ok lease ->
      Eio.Time.with_timeout_exn server.clock 10.0 @@ fun () ->
      Ssh.run ~admit:Eio.Fiber.await_cancel lease
        ~command:"echo ready; echo slot-lost >&2; exit 23"
        ~ready_line:"ready" ~ready_within_sec:10.
        ~request:(fun () -> fail "built a request without a slot")
        ~on_request_write:(fun () -> fail "a request was sent to the exited session")
        ~on_stdout_chunk:ignore ~on_stderr_chunk:(Buffer.add_string heard)
        ~on_ended:(fun () -> incr ended)
  in
  (match outcome with
   | Ssh.Not_ready { cause = Ended_before_input (Some (Unix.WEXITED 23)); stderr; connection = None } ->
     check bool "kept the error from the session" true
       (List.mem "slot-lost" (String.split_on_char '\n' stderr));
     check string "delivered the same error to the caller" stderr (Buffer.contents heard)
   | other -> fail ("lost the session's exit: " ^ outcome_text other));
  check int "one session ended" 1 !ended;
  check string "the same connection still runs commands" "exit 0: next\n" (sh server "echo next")

let test_other_first_line () =
  with_machine ~sshd_options:one_at_a_time @@ fun machine ->
  with_server machine @@ fun server ->
  let command = start server run_marker ~command:"echo hello; exec cat" in
  check string "it is not the ready line" "not sent, first line hello"
    (Eio.Promise.await command.outcome);
  expect_place_free server command

(* ── A connection that is up and says nothing ──────────────────────────── *)

let short_answers = { limits with Ssh.answers_within_sec = 3. }

let test_pool_probe_silent () =
  let ssh machine ~control =
    if opens_connection control
    then ssh_argv machine ~control
    else [ "/bin/sh"; "-c"; "exec sleep 20" ]
  in
  with_machine @@ fun machine ->
  with_server machine ~ssh ~limits:short_answers @@ fun server ->
  check string "initial probe" "new master" (pool_probe server);
  check string "the refresh cannot wait forever" "no answer" (pool_probe server);
  check string "the next probe recovers" "new master" (pool_probe server);
  expect_changes server [ "opened"; "opened"; "ended with 0 commands: silent" ]

let test_never_ready () =
  with_machine @@ fun machine ->
  with_server machine ~limits:short_answers @@ fun server ->
  let running = start server until_go in
  Eio.Promise.await running.printed;
  let command = start server run_marker ~command:"exec sleep 10" in
  check string "it is not sent" "not sent, late" (Eio.Promise.await command.outcome);
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  expect_drained server running "silent"

let test_never_ends () =
  with_machine @@ fun machine ->
  with_server machine ~limits:short_answers @@ fun server ->
  (* No shim, so nothing on the machine heeds the end of the input. *)
  let command = start server run_marker ~command:"echo ready; echo started; exec sleep 10" in
  Eio.Promise.await command.printed;
  command.stop ();
  Eio.Promise.await command.ended;
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  expect_changes server [ "opened"; "opened"; "ended with 0 commands: silent" ]

(* The command has ended long before its caller takes the rest of what it wrote. *)
let test_slow_listener () =
  with_machine @@ fun machine ->
  with_server machine ~limits:short_answers @@ fun server ->
  let listen _ = Eio.Time.sleep server.clock 8. in
  let command = start server "echo hi; sleep 1; exit 3" ~listen in
  check string "it still gets the exit code" "exit 3: hi\n"
    (Eio.Promise.await command.outcome);
  expect_changes server [ "opened" ]

(* Its caller has to hear something although this ssh never ends. *)
let test_ssh_outlives_its_output () =
  let ssh machine ~control =
    if opens_connection control
    then ssh_argv machine ~control
    else [ "/bin/sh"; "-c"; "echo ready; echo started; exec sleep 20 >&-" ]
  in
  with_machine @@ fun machine ->
  with_server machine ~limits:short_answers ~ssh @@ fun server ->
  check string "the request was written" "broken: started\n" (sh server run_marker);
  expect_changes server [ "opened"; "ended with 0 commands: silent" ]

(* ── Letting go of a connection ────────────────────────────────────────── *)

let test_new_key () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  let running = start server until_go in
  Eio.Promise.await running.printed;
  let other = machine.dir // "other" in
  make_key other;
  save (authorized_keys machine) (load (other ^ ".pub"));
  save (key machine) (load other);
  check string "the next command logs in with the new key" "exit 0: next\n"
    (sh server "echo next");
  expect_drained server running "files changed"

let test_new_host_key () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  check string "a command" "exit 0: " (sh server "true");
  let other = machine.dir // "other" in
  make_key other;
  save (known_hosts machine) ("machine " ^ load (other ^ ".pub"));
  check string "the machine has another host key" "no connection: ssh exit 255"
    (sh server run_marker);
  expect_not_run server;
  expect_changes server
    [ "opened"; "ended with 0 commands: files changed"; "not opened: ssh exit 255" ]

let test_no_key_file () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  check string "a command" "exit 0: " (sh server "true");
  let away = machine.dir // "away" in
  Sys.rename (key machine) away;
  check string "nothing is sent" "files unreadable" (sh server run_marker);
  expect_not_run server;
  expect_changes server [ "opened"; "ended with 0 commands: files unreadable" ];
  Sys.rename away (key machine);
  check string "with the key back" "exit 0: next\n" (sh server "echo next")

let test_time_is_up () =
  with_machine @@ fun machine ->
  with_server machine ~limits:{ limits with Ssh.serves_for_sec = 2. } @@ fun server ->
  let running = start server until_go in
  Eio.Promise.await running.printed;
  Eio.Time.sleep server.clock 2.5;
  check string "the next command gets another connection" "exit 0: next\n"
    (sh server "echo next");
  make server "go";
  check string "the running command went on" "exit 0: started\ndone\n"
    (Eio.Promise.await running.outcome);
  (* The second one ends without a command to make it. *)
  expect_changes server
    [ "opened"
    ; "opened"
    ; "ended with 0 commands: served long enough"
    ; "ended with 0 commands: served long enough"
    ]

let test_key_removed_on_the_machine () =
  with_machine @@ fun machine ->
  with_server machine ~limits:{ limits with Ssh.serves_for_sec = 5. } @@ fun server ->
  check string "a command" "exit 0: " (sh server "true");
  save (authorized_keys machine) "";
  check string "the open connection does not know" "exit 0: next\n" (sh server "echo next");
  expect_changes server [ "opened"; "ended with 0 commands: served long enough" ];
  check string "a new one is refused" "no connection: ssh exit 255" (sh server run_marker);
  expect_not_run server

(* ── Opening one ───────────────────────────────────────────────────────── *)

let test_refused_once_for_all () =
  (* All three ask before the machine can answer the first. *)
  let ssh machine ~control = a_second_late (ssh_argv machine ~control) in
  with_machine @@ fun machine ->
  let keys = load (authorized_keys machine) in
  save (authorized_keys machine) "";
  with_server machine ~ssh @@ fun server ->
  check (list string) "all who waited get the one answer"
    (List.init 3 (fun _ -> "no connection: ssh exit 255"))
    (Eio.Fiber.List.map (fun () -> sh server run_marker) [ (); (); () ]);
  expect_changes server [ "not opened: ssh exit 255" ];
  expect_not_run server;
  save (authorized_keys machine) keys;
  check string "the next command tries again" "exit 0: next\n" (sh server "echo next")

let test_first_caller_leaves () =
  with_machine @@ fun machine ->
  with_server machine ~open_command:(fun machine -> "sleep 2; " ^ answer_and_stay machine)
  @@ fun server ->
  let first = start server run_marker in
  until server "the first caller has it opened" (fun () -> !(server.sockets) <> []);
  let second = start server "echo second" in
  first.stop ();
  check string "the first caller goes" "stopped" (Eio.Promise.await first.outcome);
  check string "the second one gets the connection" "exit 0: second\n"
    (Eio.Promise.await second.outcome);
  expect_not_run server;
  expect_changes server [ "opened" ]

let test_not_a_shim command ~limits cause () =
  with_machine @@ fun machine ->
  with_server machine ~limits ~open_command:(fun _ -> command) @@ fun server ->
  check string "no connection" ("no connection: " ^ cause) (sh server run_marker);
  expect_changes server [ "not opened: " ^ cause ]

(* ── Ending everything ─────────────────────────────────────────────────── *)

let test_cut () =
  with_machine @@ fun machine ->
  with_server machine @@ fun server ->
  let running = start server stubborn in
  Eio.Promise.await running.printed;
  let on_the_machine = int_of_string (String.trim (Buffer.contents running.output)) in
  Ssh.cut server.connections;
  expect_changes server [ "opened"; "ended with 1 commands: cut off" ];
  check string "the command is cut" "lost, exit 255; connection: cut off"
    (Eio.Promise.await running.outcome);
  check string "nothing is opened again" "no connection: cut off" (sh server run_marker);
  until server "the command ends on the machine" (fun () -> not (alive on_the_machine))

let test_cut_while_opening () =
  with_machine @@ fun machine ->
  with_server machine ~open_command:(fun machine -> "sleep 5; " ^ answer_and_stay machine)
  @@ fun server ->
  let command = start server run_marker in
  until server "its ssh is there" (fun () -> ssh_left () <> []);
  let cut () =
    Ssh.cut server.connections;
    check (list string) "it returns when the ssh is gone" [] (ssh_left ())
  in
  (* The second one finds nothing left to tell. *)
  Eio.Fiber.both cut cut;
  check string "the command is not sent" "no connection: cut off"
    (Eio.Promise.await command.outcome);
  expect_changes server [ "not opened: cut off" ]

let test_server_stops () =
  with_machine @@ fun machine ->
  let seen = ref None in
  with_server machine (fun server ->
    let running = start server stubborn in
    Eio.Promise.await running.printed;
    seen := Some (server, running, started_here ());
    raise Stop);
  match !seen with
  | None -> fail "it ran no command"
  | Some (server, running, had) ->
    check int "the end of the command was told" 1 !(running.ends);
    (match !(server.changes) with
     | [ Ssh.Ended { ended = { cause = Ssh.Cut_off; said = _ }; open_sec = _; commands = _ }
       ; Ssh.Opened _
       ] -> ()
     | changes ->
       failf "not one connection that was cut off: %s"
         (String.concat ", " (List.map change_text changes)));
    check (list string) "all of it ends" [] (outlive had)

(* This program again, as a server that is killed while a command runs. *)
let serve dir =
  with_server { dir; ssh_options = [] } @@ fun server ->
  let running = start server stubborn in
  Eio.Promise.await running.printed;
  print_endline (List.hd !(server.sockets));
  Eio.Fiber.await_cancel ()

let test_killed_server () =
  with_machine @@ fun machine ->
  let from_server, to_test = Unix.pipe ~cloexec:true () in
  let server =
    Unix.create_process !self
      [| !self; "--server"; machine.dir; !shim |]
      Unix.stdin to_test Unix.stderr
  in
  Unix.close to_test;
  let input = Unix.in_channel_of_descr from_server in
  let socket =
    Fun.protect ~finally:(fun () -> close_in input) (fun () -> In_channel.input_line input)
  in
  let had = below server (processes ()) in
  Unix.kill server Sys.sigkill;
  ignore (Unix.waitpid [] server : int * Unix.process_status);
  let socket =
    match socket with
    | Some socket -> socket
    | None -> fail "the server ran no command"
  in
  check bool "it had a connection and a command" true
    (List.for_all
       (fun name -> List.exists (fun it -> String.starts_with ~prefix:name it.name) had)
       [ "ssh"; "sshd"; "masc_exec_shim"; "sh" ]);
  check (list string) "all of it ends by itself" [] (outlive had);
  check bool "the socket is gone" false (Sys.file_exists socket);
  Unix.rmdir (Filename.dirname socket)

let () =
  let case name test = test_case name `Quick test in
  match Array.to_list Sys.argv with
  | [ _; "--server"; dir; shim_path ] ->
    shim := shim_path;
    serve dir
  | [ program; shim_path ] ->
    self := Unix.realpath program;
    shim := Unix.realpath shim_path;
    run ~argv:[| program |] "keeper ssh connection"
      [ ( "one connection"
        , [ case "is used by one command after another" test_commands_share_a_connection
          ; case "starts no command on a released lease" test_a_released_lease_starts_no_command
          ; case "keeps the bytes of eight commands apart" test_eight_at_once
          ] )
      ; ( "a connection that cannot be used"
        , [ case "has no session left" test_no_session_left
          ; case "has none left for a command whose caller went" test_refused_without_a_caller
          ; case "has lost its socket" test_no_socket
          ; case "loses its socket before a pool probe" test_pool_probe_no_socket
          ; case "refuses a pool probe while a command runs" test_pool_probe_no_session_left
          ; case "breaks under its commands" test_connection_breaks
          ; case "survives a machine that stops for a moment" test_short_stop
          ; case "ends when the machine stays silent" test_long_stop
          ] )
      ; ( "the sessions of a machine"
        , [ case "are counted" test_sessions
          ; case "are not known without a login" test_sessions_without_a_login
          ] )
      ; ( "a command that is given up"
        , [ case "ends" (test_cancelled "echo started; sleep 20")
          ; case "ends although it ignores SIGTERM" (test_cancelled stubborn)
          ; case "ends while it pours output"
              (test_cancelled "while :; do echo 0123456789abcdef0123456789abcdef; done")
          ; case "is not sent before its ready line" test_cancelled_before_ready
          ; case "has run out of time" test_out_of_time
          ; case "had a slow start" test_slow_start
          ; case "has a listener that never returns" test_listener_hangs
          ; case "had no ready line in its caller's time" test_ready_line_late
          ; case "was withdrawn when the machine was ready" test_a_withdrawn_request
          ; case "hears the exit and stderr during admission" test_exit_while_waiting_to_send
          ; case "began with another line" test_other_first_line
          ] )
      ; ( "a silent connection"
        , [ case "sends no ready line" test_never_ready
          ; case "sends no pool probe answer" test_pool_probe_silent
          ; case "does not end a command" test_never_ends
          ; case "is not blamed for a slow caller" test_slow_listener
          ; case "leaves its ssh behind" test_ssh_outlives_its_output
          ] )
      ; ( "letting go"
        , [ case "of an old key" test_new_key
          ; case "of an old host key" test_new_host_key
          ; case "without a key file" test_no_key_file
          ; case "after its time" test_time_is_up
          ; case "stops a key the machine removed" test_key_removed_on_the_machine
          ] )
      ; ( "opening"
        , [ case "fails once for all who wait" test_refused_once_for_all
          ; case "goes on without its first caller" test_first_caller_leaves
          ; case "finds no shim" (test_not_a_shim "echo hello; exec cat" ~limits "not a shim: hello")
          ; case "finds nothing to run" (test_not_a_shim "exit 3" ~limits "ssh exit 3")
          ; case "gets no answer"
              (test_not_a_shim "exec sleep 5"
                 ~limits:{ limits with Ssh.opens_within_sec = 1. }
                 "no answer")
          ] )
      ; ( "ending everything"
        , [ case "cuts the commands" test_cut
          ; case "cuts a connection that is opening" test_cut_while_opening
          ; case "follows a server that stops" test_server_stops
          ; case "follows a killed server" test_killed_server
          ] )
      ]
  | _ -> failwith "expected the masc_exec_shim binary"
