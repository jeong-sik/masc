(* Keeper_sandbox_remote's Agent_socket delivery: the runner and the probe
   reach the real agent relay and the real shim through the guest agent
   socket.

   The agent here runs without root as this test's own uid and gid, and the
   Keeper ids below are ones it cannot have, so the production check refuses
   its hello. One case relies on that refusal. The others put a proxy in
   front of the agent that replaces only the hello with one that has every
   fact the check wants; every byte after the hello is the real agent and the
   real shim, unless the case's proxy mode says it drops or cuts them. *)

open Alcotest
open Masc
module Relay = Exec_ssh_protocol.Relay
module Remote = Keeper_sandbox_remote

let shim_binary = ref ""
let keeper = "keeper-a"
let guest_name = "guest-a"

(* Ids the agent cannot report: it runs as this test's own uid and gid. *)
let expected = { Keeper_guest_socket.uid = Unix.geteuid () + 1; gid = Unix.getegid () + 1 }
let connect_timeout_sec = 5
let timeout_sec = 20.0

type agent =
  { socket : string
  ; root : string
  }

let agent = ref None

let the_agent () =
  match !agent with
  | Some agent -> agent
  | None -> fail "the agent was not started"

let with_temp_dir f =
  let dir = Filename.temp_dir "masc-agent-socket-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree dir) (fun () -> f dir)

(* Before any Eio loop: the agent is a forked process. *)
let start_agent dir =
  let root = Filename.concat dir "root" in
  Unix.mkdir root 0o755;
  Unix.mkdir (Filename.concat root keeper) 0o755;
  let config = Filename.concat dir "shim.conf" in
  Out_channel.with_open_bin config (fun channel ->
    Out_channel.output_string channel
      (Printf.sprintf "remote_root=%s\nscratch_root=%s\n" root root));
  Unix.chmod config 0o644;
  Unix.putenv Exec_ssh_protocol.shim_config_env_var config;
  let socket = Filename.concat dir "agent.sock" in
  let listener = Unix.socket ~cloexec:true Unix.PF_UNIX Unix.SOCK_STREAM 0 in
  Unix.bind listener (Unix.ADDR_UNIX socket);
  Unix.listen listener 16;
  match Unix.fork () with
  | 0 ->
    (match
       Shim_agent.serve ~listener ~program:!shim_binary
         ~host_signal_number:Exec_shim.host_signal_number
     with
     | _ -> Unix._exit 3
     | exception _ -> Unix._exit 3)
  | pid ->
    Unix.close listener;
    agent := Some { socket; root };
    pid

let contains ~needle text =
  let rec at index =
    index + String.length needle <= String.length text
    && (String.sub text index (String.length needle) = needle || at (index + 1))
  in
  at 0

let forged_hello () : Relay.hello =
  { Relay.relay_version = Relay.version
  ; source_identity = Source_identity.current
  ; root_read_only = true
  ; uid = expected.Keeper_guest_socket.uid
  ; gid = expected.Keeper_guest_socket.gid
  ; no_new_privs = true
  }

let quietly f = try f () with Eio.Io _ | End_of_file -> ()

let read_exact flow count =
  let buffer = Cstruct.create count in
  Eio.Flow.read_exact flow buffer;
  Cstruct.to_string buffer

let drain flow =
  quietly (fun () -> Eio.Flow.copy flow (Eio.Flow.buffer_sink (Buffer.create 256)))

(* What the proxy does with one connection. *)
type proxy_mode =
  | Relay_all  (* the forged hello, then every byte both ways *)
  | Drop_answers  (* the request reaches the agent; no answer reaches the host *)
  | Close_after_request  (* no agent: the connection closes once the request starts *)
  | Late_hello of
      { answered_first : int
      ; silent_connections : int
      }
      (* the first [answered_first] connections are [Relay_all], the next
         [silent_connections] get no word at all, the rest are [Relay_all] *)
  | After_the_probe of proxy_mode
      (* connection 0 carries the runner's probe and is [Relay_all]; the
         request after it gets the given mode *)

let send_forged_hello client =
  Eio.Flow.copy_string (Relay.encode (Relay.Hello (forged_hello ()))) client

let skip_hello upstream =
  let header = read_exact upstream 5 in
  ignore (read_exact upstream (Int32.to_int (String.get_int32_be header 1)) : string)

(* Firecracker maps host EOF to both shutdown flags on the guest connection.
   A request that depended on a send-only shutdown could lose its reply. *)
let relay ~net ~agent_socket ~on_host_eof ~answers client =
  Eio.Switch.run
  @@ fun connection ->
  let upstream = Eio.Net.connect ~sw:connection net (`Unix agent_socket) in
  skip_hello upstream;
  send_forged_hello client;
  Eio.Fiber.both
    (fun () ->
      quietly (fun () -> Eio.Flow.copy client upstream);
      quietly (fun () -> Eio.Flow.shutdown upstream on_host_eof))
    (fun () -> answers upstream client)

let relay_answers upstream client =
  quietly (fun () -> Eio.Flow.copy upstream client);
  quietly (fun () -> Eio.Flow.shutdown client `Send)

let drop_answers upstream _client = drain upstream

let rec serve ~net ~agent_socket ~on_host_eof mode index client =
  let forward answers = relay ~net ~agent_socket ~on_host_eof ~answers client in
  match mode with
  | Relay_all -> forward relay_answers
  | Drop_answers -> forward drop_answers
  | Close_after_request ->
    send_forged_hello client;
    quietly (fun () -> ignore (read_exact client 1 : string))
  | Late_hello { answered_first; silent_connections } ->
    if answered_first <= index && index < answered_first + silent_connections
    then drain client
    else forward relay_answers
  | After_the_probe mode ->
    serve ~net ~agent_socket ~on_host_eof (if index = 0 then Relay_all else mode) index client

(* Each connection is closed when its handler returns. *)
let proxy ~sw ~net ~connection ~agent_socket ~mode socket =
  let listening = Eio.Net.listen ~sw ~backlog:8 net (`Unix socket) in
  let accepted = ref 0 in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec loop () =
      Eio.Net.accept_fork ~sw listening ~on_error:ignore (fun client _ ->
        let index = !accepted in
        incr accepted;
        let on_host_eof =
          match connection with
          | Keeper_guest_socket.Published_socket -> `Send
          | Keeper_guest_socket.Firecracker_vsock ->
            let request = Printf.sprintf "CONNECT %d\n" Relay.vsock_port in
            check string "vsock request" request (read_exact client (String.length request));
            Eio.Flow.copy_string "OK 1073741824\n" client;
            `All
        in
        serve ~net ~agent_socket ~on_host_eof mode index client);
      loop ()
    in
    loop ());
  fun () -> !accepted

let endpoint ?(connection = Keeper_guest_socket.Published_socket)
    ?(connect_timeout_sec = connect_timeout_sec) ?(expected = expected) ~host_socket () =
  let { root; _ } = the_agent () in
  let make = match connection with
    | Keeper_guest_socket.Published_socket -> Remote.of_agent_socket
    | Keeper_guest_socket.Firecracker_vsock -> Remote.of_firecracker_socket in
  make ~base_path:root ~keeper_name:keeper ~remote_root:root
    ~gh_config_dir:(Filename.concat (Filename.concat root keeper) ".config/gh")
    ~injected_env:[] ~env_allowlist:[] ~connect_timeout_sec ~max_concurrent_sessions:2
    ~container_name:guest_name ~shim_path:"/opt/masc-exec-shim/masc-exec-shim" ~host_socket
    ~expected

let with_eio f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  Eio_context.with_test_env ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
    (fun () -> f ~sw ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env))

type session =
  { endpoint : Remote.t
  ; now : unit -> float
  ; sleep : float -> unit
  ; connections : unit -> int  (* connections the proxy accepted *)
  }

let with_proxy ?(connection = Keeper_guest_socket.Published_socket)
    ?(mode = Relay_all) ?connect_timeout_sec f =
  let { socket = agent_socket; _ } = the_agent () in
  with_temp_dir
  @@ fun dir ->
  let host_socket = Filename.concat dir "proxy.sock" in
  with_eio
  @@ fun ~sw ~net ~clock ->
  let connections = proxy ~sw ~net ~connection ~agent_socket ~mode host_socket in
  f
    { endpoint = endpoint ~connection ?connect_timeout_sec ~host_socket ()
    ; now = (fun () -> Eio.Time.now clock)
    ; sleep = Eio.Time.sleep clock
    ; connections
    }

let wait_until session ~seconds ready =
  let deadline = session.now () +. seconds in
  let rec loop () =
    ready ()
    || (session.now () < deadline
        &&
        (session.sleep 0.05;
         loop ()))
  in
  loop ()

let alive pid =
  match Unix.kill pid 0 with
  | () -> true
  | exception Unix.Unix_error (Unix.ESRCH, _, _) -> false

let run_request ?(timeout_sec = timeout_sec) ?on_stdout_chunk ?on_stderr_chunk endpoint argv =
  let observed = ref None in
  let run =
    Remote.runner ~on_receipt:(fun observation -> observed := Some observation) ~timeout_sec
      endpoint
  in
  let outcome =
    run ~on_stdout_chunk ~on_stderr_chunk ~stdin_content:None ~argv ~env:[||] ~cwd:None
  in
  outcome, !observed

let describe = function
  | Masc_exec.Sandbox_target.Ran { status; stdout; stderr; _ } ->
    Printf.sprintf "ran (%s) stdout=%S stderr=%S"
      (match status with
       | Unix.WEXITED code -> Printf.sprintf "exit %d" code
       | Unix.WSIGNALED signal -> Printf.sprintf "signal %d" signal
       | Unix.WSTOPPED signal -> Printf.sprintf "stopped %d" signal)
      stdout stderr
  | Masc_exec.Sandbox_target.Transport_failed { reason; _ } -> "transport failed: " ^ reason

(* The real shim runs a payload only where it can build the Effect box. On
   another host it refuses the request with effect_box_unsupported, which is
   the box working, not this transport failing. *)
let need_effect_box () =
  if not (Exec_shim.effect_box_supported ()) then skip ()

let test_a_request_runs_through_the_agent connection () =
  need_effect_box ();
  with_proxy ~connection
  @@ fun session ->
  let streamed_stdout = Buffer.create 16
  and streamed_stderr = Buffer.create 16 in
  match
    run_request ~on_stdout_chunk:(Buffer.add_string streamed_stdout)
      ~on_stderr_chunk:(Buffer.add_string streamed_stderr) session.endpoint
      [ "sh"; "-c"; "echo out; echo err >&2; exit 3" ]
  with
  | Masc_exec.Sandbox_target.Ran { status = Unix.WEXITED 3; stdout; stderr; _ }, observed ->
    check string "stdout" "out\n" stdout;
    check string "stderr, without the acceptance frame and the trailer" "err\n" stderr;
    check string "stdout streamed" "out\n" (Buffer.contents streamed_stdout);
    check string "stderr streamed, without the acceptance frame and the trailer" "err\n"
      (Buffer.contents streamed_stderr);
    (match observed with
     | Some (Remote.Execution_observed _) -> ()
     | Some (Remote.Execution_unavailable _) | None ->
       fail "the shim's receipt was not observed")
  | outcome, _ -> fail (describe outcome)

let check_real_shim endpoint =
  match Remote.For_testing.run_probe endpoint with
  | Error detail -> fail detail
  | Ok major ->
    check int "the shim's major" Exec_ssh_protocol.protocol_version
      (Exec_ssh_protocol.int_of_major major);
    (match (Remote.report endpoint).probe with
     | Remote.Probe_answered { release; source_identity; _ } ->
       check (option string) "the agent relayed the Keeper's release"
         (Some Build_version.current) release;
       check (option string) "and a shim built with this server is its own"
         (Option.map Source_identity.to_string Source_identity.current)
         (Option.map Source_identity.to_string source_identity)
     | Remote.Probe_not_asked | Remote.Probe_failed _ ->
       fail "the successful probe left no release observation")

let test_a_probe_reads_the_shim_through_the_agent () =
  with_proxy (fun session -> check_real_shim session.endpoint)

(* A live interactive shim cancels its payload when the relay closes stdin.
   Wait for an actual round trip first, then have the payload report terminal
   output only after cancellation. The socket must remain open for it. *)
let test_firecracker_closes_stdin_and_reads_the_shim_exit () =
  need_effect_box ();
  with_proxy ~connection:Keeper_guest_socket.Firecracker_vsock
  @@ fun session ->
  let script = {|import os, signal, sys
def finish(*_):
    os.write(1, b"tail\x00")
    os.write(2, b"finished\n")
    os._exit(7)
signal.signal(signal.SIGTERM, finish)
data = sys.stdin.buffer.read(int(sys.argv[1]))
sys.stdout.buffer.write(data)
sys.stdout.buffer.flush()
while True:
    signal.pause()
|} in
  let bytes = String.init (Relay.input_block_max_bytes + 1) (fun i -> Char.chr (i mod 256)) in
  let final = "\255\000\n" in
  let size = String.length bytes + String.length final in
  let argv = [ "python3"; "-c"; script; string_of_int size ] in
  let prepared =
    match Remote.Stdio_request.prepare ~timeout_sec session.endpoint ~argv ~env:[||] ~cwd:None with
    | Ok prepared -> prepared
    | Error _ -> fail "could not prepare Firecracker stdio"
  in
  let tail = Buffer.create 16 and stderr = Buffer.create 16 in
  let result =
    Keeper_sandbox_remote_stdio.with_stdio prepared
      ~on_dispatch:(fun () -> Ok ()) ~on_receipt:ignore
      ~on_stderr_chunk:(Buffer.add_string stderr) ~on_stdout_tail:(Buffer.add_string tail)
      (fun ~input ~output ->
        Eio.Flow.write output [ Cstruct.empty; Cstruct.of_string bytes; Cstruct.of_string final ];
        read_exact input size)
  in
  match result with
  | Error _ -> fail "Firecracker stdio did not complete"
  | Ok (echo, completion) ->
    check bool "all bytes crossed the block boundary" true (String.equal (bytes ^ final) echo);
    check string "stdout after cancellation" "tail\000" (Buffer.contents tail);
    check string "stderr after cancellation" "finished\n" (Buffer.contents stderr);
    (match completion.dispatch with
     | Remote.Payload_finished { status = Unix.WEXITED 7; _ } -> ()
     | Remote.Payload_finished _ | Remote.Dispatch_failed _ ->
       fail "the cancellation handler's exit was lost");
    check int "one probe and one request" 2 (session.connections ())

(* The shim stops the payload at the request's own budget. *)
let test_the_payload_budget_is_the_shims () =
  need_effect_box ();
  with_proxy
  @@ fun session ->
  match run_request ~timeout_sec:1.0 session.endpoint [ "sleep"; "30" ] with
  | ( Masc_exec.Sandbox_target.Transport_failed
        { failure = Masc_exec.Sandbox_target.Payload_timed_out; _ }
    , _ ) -> ()
  | outcome, _ -> fail (describe outcome)

(* The probe answers first on connection 0, so the runner reads the shim's
   major from it and does not probe again. The request's next four
   connections get no hello, so its hello comes about 7.3 s into its 8 s
   connect budget. The request still has its own budget and the shim's
   margin after it, so the shim, not the host, stops the payload. *)
let test_a_late_hello_leaves_the_request_its_budget () =
  need_effect_box ();
  with_proxy ~mode:(Late_hello { answered_first = 1; silent_connections = 3 })
    ~connect_timeout_sec:8
  @@ fun session ->
  (match Remote.For_testing.run_probe session.endpoint with
   | Ok _ -> ()
   | Error detail -> fail detail);
  (match run_request ~timeout_sec:1.0 session.endpoint [ "sleep"; "30" ] with
   | ( Masc_exec.Sandbox_target.Transport_failed
         { failure = Masc_exec.Sandbox_target.Payload_timed_out; _ }
     , _ ) -> ()
   | outcome, _ -> fail (describe outcome));
  check int "the probe's connection, three silent ones, then the request's" 5
    (session.connections ())

(* No answer reaches the host, so its own budget (connect + T + 4 s) ends the
   request: a stalled lane, not a payload timeout. *)
let test_a_request_with_no_answer_ends_at_the_host_budget () =
  need_effect_box ();
  with_proxy ~mode:(After_the_probe Drop_answers) ~connect_timeout_sec:1
  @@ fun session ->
  match run_request ~timeout_sec:1.0 session.endpoint [ "true" ] with
  | ( Masc_exec.Sandbox_target.Transport_failed
        { failure = Masc_exec.Sandbox_target.Lane_unavailable; reason; _ }
    , Some (Remote.Execution_unavailable (Remote.Transport_unavailable _)) ) ->
    check bool "the host's own timeout" true (contains ~needle:"local_timeout" reason)
  | outcome, _ -> fail (describe outcome)

(* The connection ends after the request started going out and before an
   exit chunk. The request may have started, so it is not "not sent". *)
let test_a_connection_cut_after_the_request_is_a_transport_failure () =
  need_effect_box ();
  with_proxy ~mode:(After_the_probe Close_after_request)
  @@ fun session ->
  match run_request session.endpoint [ "true" ] with
  | ( Masc_exec.Sandbox_target.Transport_failed
        { failure = Masc_exec.Sandbox_target.Lane_unavailable; reason; _ }
    , Some (Remote.Execution_unavailable (Remote.Transport_unavailable _)) ) ->
    check bool "not the host's timeout" false (contains ~needle:"local_timeout" reason)
  | outcome, _ -> fail (describe outcome)

(* Cancelling the request's fiber closes its connection; the agent closes the
   shim's stdin and the shim stops the payload. *)
let test_a_cancelled_request_stops_its_payload () =
  need_effect_box ();
  let { root; _ } = the_agent () in
  let pid_file = Filename.concat (Filename.concat root keeper) "cancelled-payload.pid" in
  with_proxy
  @@ fun session ->
  let payload_pid () =
    match In_channel.with_open_bin pid_file In_channel.input_all with
    | text -> int_of_string_opt (String.trim text)
    | exception Sys_error _ -> None
  in
  Eio.Fiber.first
    (fun () ->
      ignore
        (run_request ~timeout_sec:30.0 session.endpoint
           [ "sh"; "-c"; Printf.sprintf "echo $$ > %s; exec sleep 30" (Filename.quote pid_file) ]))
    (fun () ->
      ignore (wait_until session ~seconds:10.0 (fun () -> Option.is_some (payload_pid ()))));
  match payload_pid () with
  | None -> fail "the payload never wrote its pid"
  | Some pid ->
    check bool "the payload stopped" true
      (wait_until session ~seconds:10.0 (fun () -> not (alive pid)))

(* The real agent's hello is refused, and no request reaches it. *)
let test_a_refused_agent_gets_no_request () =
  let { socket; root } = the_agent () in
  let marker = Filename.concat root "refused-ran" in
  with_eio (fun ~sw:_ ~net:_ ~clock:_ ->
    match run_request (endpoint ~host_socket:socket ()) [ "touch"; marker ] with
    | ( Masc_exec.Sandbox_target.Transport_failed
          { failure = Masc_exec.Sandbox_target.Lane_unavailable; reason; _ }
      , Some (Remote.Execution_unavailable Remote.Request_not_sent) ) ->
      check bool "the reason says the agent was refused" true (contains ~needle:"refused" reason)
    | outcome, _ -> fail (describe outcome));
  check bool "the request never ran" false (Sys.file_exists marker)

let test_an_unreachable_agent_gets_no_request () =
  with_temp_dir
  @@ fun dir ->
  with_eio
  @@ fun ~sw:_ ~net:_ ~clock:_ ->
  let endpoint =
    Remote.of_agent_socket ~base_path:dir ~keeper_name:keeper ~remote_root:dir
      ~gh_config_dir:dir ~injected_env:[] ~env_allowlist:[] ~connect_timeout_sec:1
      ~max_concurrent_sessions:1 ~container_name:guest_name
      ~shim_path:"/opt/masc-exec-shim/masc-exec-shim"
      ~host_socket:(Filename.concat dir "absent.sock") ~expected
  in
  match run_request endpoint [ "true" ] with
  | ( Masc_exec.Sandbox_target.Transport_failed
        { failure = Masc_exec.Sandbox_target.Lane_unavailable; _ }
    , Some (Remote.Execution_unavailable Remote.Request_not_sent) ) -> ()
  | outcome, _ -> fail (describe outcome)

(* Outside Eio there is no network or clock to reach an agent with. *)
let test_a_probe_outside_eio_reaches_no_agent () =
  let { socket; _ } = the_agent () in
  match Remote.For_testing.run_probe (endpoint ~host_socket:socket ()) with
  | Ok _ -> fail "a probe outside Eio reached the agent"
  | Error detail -> check bool "the reason names Eio" true (contains ~needle:"Eio fiber" detail)

let test_an_agent_socket_guest_is_carried_by_its_agent () =
  let endpoint = endpoint ~host_socket:"/nonexistent/guest.sock" () in
  (match Remote.carrier endpoint with
   | Remote.Guest_agent { host_socket; expected = owner; connection } ->
     check bool "agent speaks first" true (connection = Keeper_guest_socket.Published_socket);
     check string "the host socket" "/nonexistent/guest.sock" host_socket;
     check (pair int int) "the owner its hello must report"
       (expected.Keeper_guest_socket.uid, expected.Keeper_guest_socket.gid)
       (owner.Keeper_guest_socket.uid, owner.Keeper_guest_socket.gid)
   | Remote.Local_process _ | Remote.Ssh_client _ ->
     fail "an agent socket guest has no local process");
  check string "the lane" "microvm_remote" (Remote.lane_prefix (Remote.transport endpoint));
  check string "named by its guest" guest_name (Remote.name endpoint)

(* A route names the agent's socket and owner, so a captured read authority
   does not outlive a change of either. *)
let test_a_route_names_the_agent_socket_and_owner () =
  let route ?connection ?expected host_socket =
    Yojson.Safe.to_string
      (Keeper_sandbox_remote_lane.microvm_endpoint_route
         (endpoint ?connection ?expected ~host_socket ()))
  in
  let other_owner =
    { Keeper_guest_socket.uid = expected.Keeper_guest_socket.uid + 1
    ; gid = expected.Keeper_guest_socket.gid
    }
  in
  check bool "another socket is another route" false
    (String.equal (route "/guest-a.sock") (route "/guest-b.sock"));
  check bool "a different socket protocol is another route" false
    (String.equal (route "/guest-a.sock")
       (route ~connection:Keeper_guest_socket.Firecracker_vsock "/guest-a.sock"));
  check bool "another owner is another route" false
    (String.equal (route "/guest-a.sock") (route ~expected:other_owner "/guest-a.sock"))

(* ── what an attach reads before it adopts an agent guest (RFC 3.6) ──── *)

module Agent = Keeper_microvm_agent_socket

let host_socket_of session =
  match Remote.carrier session.endpoint with
  | Remote.Guest_agent { host_socket; _ } -> host_socket
  | Remote.Local_process _ | Remote.Ssh_client _ -> fail "an agent session has an agent socket"

let ask_agent host_socket =
  Agent.check_agent ~host_socket ~expected
    ~connect_budget_sec:(float_of_int connect_timeout_sec) ~budget_sec:timeout_sec

let describe_check = Agent.agent_check_message

let test_an_agent_that_answers_is_adopted () =
  with_proxy (fun session ->
    match ask_agent (host_socket_of session) with
    | Agent.Agent_answered -> ()
    | other -> fail (describe_check other))

let test_firecracker_checks_and_retires_the_boot () =
  let connection = Keeper_guest_socket.Firecracker_vsock in
  let { root; _ } = the_agent () in
  with_proxy ~connection @@ fun session ->
  let host_socket = host_socket_of session in
  (match Agent.check_firecracker_agent ~host_socket ~expected
      ~connect_budget_sec:(float_of_int connect_timeout_sec) ~budget_sec:timeout_sec with
   | Agent.Agent_answered -> ()
   | other -> fail (describe_check other));
  check_real_shim session.endpoint;
  let probe_state () = (Remote.report (endpoint ~connection ~host_socket ())).probe in
  Remote.forget_firecracker_guest ~base_path:root ~container_name:"different-guest";
  (match probe_state () with
   | Remote.Probe_answered _ -> ()
   | Remote.Probe_not_asked | Remote.Probe_failed _ ->
     fail "another guest's teardown lost the current probe");
  Remote.forget_firecracker_guest ~base_path:root ~container_name:guest_name;
  check bool "later handles start without the retired probe" true
    (probe_state () = Remote.Probe_not_asked);
  match (Remote.report session.endpoint).probe with
  | Remote.Probe_answered _ -> ()
  | Remote.Probe_not_asked | Remote.Probe_failed _ ->
    fail "teardown erased an in-flight handle's guest observation"

(* The real agent runs as this test's ids, which the Keeper's are not. *)
let test_an_agent_whose_hello_is_refused_is_replaced () =
  let { socket; _ } = the_agent () in
  with_eio (fun ~sw:_ ~net:_ ~clock:_ ->
    match ask_agent socket with
    | Agent.Agent_refused (Keeper_guest_socket.Root_writable | Keeper_guest_socket.Other_owner _) -> ()
    | other -> fail (describe_check other))

let test_a_socket_with_no_agent_is_replaced () =
  with_temp_dir
  @@ fun dir ->
  with_eio
  @@ fun ~sw:_ ~net:_ ~clock:_ ->
  match
    Agent.check_agent ~host_socket:(Filename.concat dir "absent.sock") ~expected
      ~connect_budget_sec:1.0 ~budget_sec:timeout_sec
  with
  | Agent.Agent_silent reason ->
    check bool "the reason says no hello came" true (contains ~needle:"no hello" reason)
  | other -> fail (describe_check other)

(* Only a guest that says nothing is ended without being asked to save. *)
let test_an_agent_that_said_hello_is_not_silent () =
  let { socket = agent_socket; _ } = the_agent () in
  with_temp_dir
  @@ fun dir ->
  let host_socket = Filename.concat dir "proxy.sock" in
  with_eio
  @@ fun ~sw ~net ~clock:_ ->
  let connections =
    proxy ~sw ~net ~connection:Keeper_guest_socket.Published_socket ~agent_socket
      ~mode:Drop_answers host_socket
  in
  (match Agent.check_agent ~host_socket ~expected ~connect_budget_sec:2.0 ~budget_sec:2.0 with
   | Agent.Agent_unusable _ -> ()
   | other -> fail (describe_check other));
  check int "one connection was enough" 1 (connections ())

(* Neither case says anything about the guest, so neither replaces it. *)
let test_a_check_that_could_not_ask_replaces_nothing () =
  let { socket; _ } = the_agent () in
  (match ask_agent socket with
   | Agent.Check_unavailable detail ->
     check bool "outside Eio the reason names Eio" true (contains ~needle:"Eio fiber" detail)
   | other -> fail (describe_check other));
  with_eio (fun ~sw:_ ~net:_ ~clock:_ ->
    match
      Agent.check_agent ~host_socket:socket ~expected ~connect_budget_sec:Float.nan
        ~budget_sec:timeout_sec
    with
    | Agent.Check_unavailable detail ->
      check bool "a budget that is not a number is the caller's" true
        (contains ~needle:"budget" detail)
    | other -> fail (describe_check other))

let () =
  if Array.length Sys.argv <> 2 then failwith "expected the masc-exec-shim binary path";
  shim_binary := Unix.realpath Sys.argv.(1);
  (* The shim's main ignores SIGPIPE before it dispatches; the forked agent
     and the proxy have to see the same, or a closed connection kills them. *)
  Sys.set_signal Sys.sigpipe Sys.Signal_ignore;
  let dir = Filename.temp_dir "masc-agent-socket-agent-" "" in
  let pid = start_agent dir in
  at_exit (fun () ->
    (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
    (try ignore (Unix.waitpid [] pid) with Unix.Unix_error _ -> ());
    Fs_compat.remove_tree dir);
  run ~argv:[| Sys.argv.(0) |] "keeper sandbox remote agent socket"
    [ ( "agent socket"
      , [ test_case "a request runs through the agent" `Quick
            (test_a_request_runs_through_the_agent Keeper_guest_socket.Published_socket)
        ; test_case "a Firecracker request reaches the shim over vsock" `Quick
            (test_a_request_runs_through_the_agent Keeper_guest_socket.Firecracker_vsock)
        ; test_case "Firecracker cancellation preserves final output and exit" `Quick
            test_firecracker_closes_stdin_and_reads_the_shim_exit
        ; test_case "a probe reads the shim through the agent" `Quick
            test_a_probe_reads_the_shim_through_the_agent
        ; test_case "the payload budget is the shim's" `Quick
            test_the_payload_budget_is_the_shims
        ; test_case "a late hello leaves the request its budget" `Quick
            test_a_late_hello_leaves_the_request_its_budget
        ; test_case "a request with no answer ends at the host budget" `Quick
            test_a_request_with_no_answer_ends_at_the_host_budget
        ; test_case "a connection cut after the request is a transport failure" `Quick
            test_a_connection_cut_after_the_request_is_a_transport_failure
        ; test_case "a cancelled request stops its payload" `Quick
            test_a_cancelled_request_stops_its_payload
        ; test_case "a refused agent gets no request" `Quick
            test_a_refused_agent_gets_no_request
        ; test_case "an unreachable agent gets no request" `Quick
            test_an_unreachable_agent_gets_no_request
        ; test_case "a probe outside Eio reaches no agent" `Quick
            test_a_probe_outside_eio_reaches_no_agent
        ; test_case "an agent socket guest is carried by its agent" `Quick
            test_an_agent_socket_guest_is_carried_by_its_agent
        ; test_case "a route names the agent socket and owner" `Quick
            test_a_route_names_the_agent_socket_and_owner
        ] )
    ; ( "attach check"
      , [ test_case "an agent that answers is adopted" `Quick
            test_an_agent_that_answers_is_adopted
        ; test_case "Firecracker checks the shim and retires its boot" `Quick
            test_firecracker_checks_and_retires_the_boot
        ; test_case "an agent whose hello is refused is replaced" `Quick
            test_an_agent_whose_hello_is_refused_is_replaced
        ; test_case "a socket with no agent is replaced" `Quick
            test_a_socket_with_no_agent_is_replaced
        ; test_case "an agent that said hello is not silent" `Quick
            test_an_agent_that_said_hello_is_not_silent
        ; test_case "a check that could not ask replaces nothing" `Quick
            test_a_check_that_could_not_ask_replaces_nothing
        ] )
    ]
