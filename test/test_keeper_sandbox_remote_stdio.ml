(** A local carrier reaches the real shim through the real host stdio port.
    This does not exercise an SSH network or a VM. Scripted probe/receipt
    refusals are separate from the real-shim cases. *)
open Alcotest
open Masc
module Remote = Keeper_sandbox_remote
module Request = Remote.Stdio_request
module Stdio = Keeper_sandbox_remote_stdio
module Mcp = Agent_core.Mcp

let self = ref ""
let shim = ref ""
exception Callback_failed
exception Receipt_failed
type decline = Declined

let save path text = Out_channel.with_open_bin path (fun out -> output_string out text)
let load path = In_channel.with_open_bin path In_channel.input_all

let running pid =
  match Unix.openfile (Printf.sprintf "/proc/%d/stat" pid) [Unix.O_RDONLY; Unix.O_CLOEXEC] 0 with
  | fd ->
    let input = Unix.in_channel_of_descr fd in
    let text = Fun.protect ~finally:(fun () -> close_in input) (fun () -> In_channel.input_all input) in
    text.[String.rindex text ')' + 2] <> 'Z'
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> false

let carrier dir mode binary args =
  let probe = args = ["--probe"] in
  let log = open_out_gen [Open_wronly; Open_creat; Open_append] 0o600
      (Filename.concat dir "carrier.log") in
  output_string log (if probe then "probe\n" else "request\n"); close_out log;
  if not probe then (
    save (Filename.concat dir "carrier.pid") (string_of_int (Unix.getpid ()));
    save (Filename.concat dir "carrier.cwd") (Sys.getcwd ()));
  if probe && List.mem mode ["disabled"; "v2"; "broken"; "boxless"] then (
    print_endline (match mode with
      | "disabled" -> {|{"name":"masc-exec-shim","version":"3.0.0","capabilities":[]}|}
      | "v2" -> {|{"name":"masc-exec-shim","version":"2.4.1","capabilities":["interactive_stdin"]}|}
      | "boxless" -> {|{"name":"masc-exec-shim","version":"3.0.0","capabilities":["interactive_stdin"]}|}
      | _ -> "not a probe"); exit 0);
  if not probe && List.mem mode ["wrong-major"; "wrong-mode"] then (
    let header = really_input_string stdin 8 in
    let size = Int64.to_int (String.get_int64_be header 0) in
    let frame = header ^ really_input_string stdin size in
    let request = match Exec_ssh_protocol.decode_request frame with
      | Ok (request, _) -> request | Error detail -> failwith detail in
    if request.acceptance_frame then output_string stderr (Exec_ssh_protocol.render_acceptance_frame request.v);
    let trailer : Exec_ssh_protocol.trailer =
      { v = (if mode = "wrong-major" then V2 else V3); exit = Some 0; signal = None;
        timed_out = false; shim_error = None; observed_syscalls = [] } in
    let execution_receipt : Exec_ssh_protocol.execution_receipt =
      { mode = (if mode = "wrong-mode" then Observe else Effect); boundary = Sandbox_applied } in
    output_string stderr (Exec_ssh_protocol.render_trailer ~execution_receipt trailer);
    flush stderr; exit 0);
  Unix.putenv Exec_ssh_protocol.shim_config_env_var (Filename.concat dir "shim.conf");
  Unix.execv binary (Array.of_list (binary :: args))

type fixture = { dir : string; root : string; endpoint : Remote.t }

let with_fixture ?(mode = "real") f =
  let dir = Unix.realpath (Filename.temp_dir "remote-stdio-" "") in
  let base_path = Filename.concat dir "host" and remote_root = Filename.concat dir "remote" in
  Unix.mkdir base_path 0o700; Unix.mkdir remote_root 0o700;
  let config = Filename.concat dir "shim.conf" in
  save config (Printf.sprintf "remote_root=%s\nscratch_root=%s\nenv_allowlist=CAPTURED\n"
    remote_root remote_root);
  Unix.chmod config 0o644;
  let endpoint = Remote.of_container_exec ~base_path ~keeper_name:"stdio-fixture"
      ~remote_root ~gh_config_dir:(Filename.concat remote_root "gh") ~injected_env:[]
      ~env_allowlist:["CAPTURED"] ~connect_timeout_sec:1 ~max_concurrent_sessions:1
      { prefix = [!self; "--carrier"; dir; mode]; probe_prefix = None;
        container_name = Filename.basename dir; shim_path = !shim } in
  let root = Remote.workspace_root endpoint in
  Unix.mkdir root 0o700;
  Fun.protect ~finally:(fun () ->
    (* A local carrier dying does not prove that a remote payload died. This
       fixture owns the PID its real local payload wrote, and cleans it itself. *)
    let pid_file = Filename.concat root "payload.pid" in
    if Sys.file_exists pid_file then (
      let pid = int_of_string (load pid_file) in
      try Unix.kill (-pid) Sys.sigkill with Unix.Unix_error (Unix.ESRCH, _, _) -> ());
    Fs_compat.remove_tree dir) (fun () -> f {dir; root; endpoint})

(* The same shim behind ssh. The machine runs [before_session] first when a
   session starts on it, and not for a probe. *)
let with_ssh_transport ~before_session f =
  with_fixture @@ fun fixture ->
  let ssh_bin =
    Ssh_stand_in.install ~dir:fixture.dir
      ~on_dial:
        (Printf.sprintf "export %s=%s\ncd %s\ncase \"$*\" in *--probe*) ;; *) %s ;; esac"
           Exec_ssh_protocol.shim_config_env_var
           (Filename.quote (Filename.concat fixture.dir "shim.conf"))
           (Filename.quote fixture.dir) before_session)
      ~shim:(Printf.sprintf "#!/bin/sh\nexec %s \"$@\"\n" (Filename.quote !shim))
      ()
  in
  let identity_file = Filename.concat fixture.dir "key" in
  let known_hosts_file = Filename.concat fixture.dir "hosts" in
  List.iter Ssh_stand_in.save_key [identity_file; known_hosts_file];
  let endpoint : Exec_ssh_endpoint.t =
    { name = "fixture"; host = "fixture.invalid"; user = "masc"; port = 22
    ; identity_file; known_hosts_file
    ; remote_root = Filename.concat fixture.dir "remote"; connect_timeout_sec = 1
    ; max_concurrent_sessions = 1; env_allowlist = []; channel = Exec_ssh_endpoint.Shell; tenant = None
    ; private_home = false; allowed_paths = [] } in
  f fixture { Remote.endpoint; workspace_keeper = None; ssh_bin; identity_file; known_hosts_file }

let with_ssh_fixture ?(before_session = "") f =
  with_ssh_transport ~before_session @@ fun fixture openssh ->
  f { fixture with endpoint =
        Remote.of_openssh ~base_path:(Filename.concat fixture.dir "host")
          ~keeper_name:"stdio-fixture" openssh }

let with_runtime f =
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  Process_eio.init ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / Sys.getcwd ())
    ~proc_mgr:Posix_spawn_process_mgr.mgr ~clock:(Eio.Stdenv.clock env);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 25.0 (fun () -> f (Eio.Stdenv.clock env)))

(* The probe of an SSH endpoint goes over the server's connection to it. *)
let with_ssh_runtime f =
  with_runtime (fun _ -> Eio.Switch.run (fun sw -> Ssh_stand_in.as_server ~sw f))

let prepare ?(env = [||]) ?(timeout_sec = 15.0) fixture argv =
  match Request.prepare ~timeout_sec fixture.endpoint ~argv ~env ~cwd:None with
  | Ok prepared -> prepared | Error _ -> fail "valid fixture request was refused"

let log fixture =
  let path = Filename.concat fixture.dir "carrier.log" in
  if Sys.file_exists path then String.split_on_char '\n' (String.trim (load path)) else []

let read_exact input count =
  let bytes = Cstruct.create count in Eio.Flow.read_exact input bytes; Cstruct.to_string bytes

let invoke ?(on_dispatch = fun () -> Ok ()) ?(on_receipt = ignore)
    ?(on_stderr_chunk = ignore) ?(on_stdout_tail = ignore) prepared use =
  Stdio.with_stdio prepared ~on_dispatch ~on_receipt ~on_stderr_chunk ~on_stdout_tail use

let observed completion =
  match completion.Request.execution with
  | Remote.Execution_observed (receipt, trailer) -> receipt, trailer
  | Remote.Execution_unavailable _ -> fail "the real shim's completed receipt was lost"

let assert_runtime_unavailable fixture prepared =
  let receipts = ref [] and dispatches = ref 0 in
  let result = invoke prepared
      ~on_dispatch:(fun () -> incr dispatches; Ok ())
      ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
      (fun ~input:_ ~output:_ -> fail "unavailable runtime lent process streams") in
  (match result with
   | Error (Stdio.Runtime_unavailable _) -> ()
   | Error (Stdio.Process_unavailable _
       | Stdio.Refused _ | Stdio.Dispatch_declined _ | Stdio.Guest_unavailable _
       | Stdio.Connection_not_ready _ | Stdio.Host_timeout)
   | Ok _ -> fail "unavailable runtime lost its typed refusal");
  check bool "one unsent receipt" true
    (!receipts = [Remote.Execution_unavailable Remote.Request_not_sent]);
  check int "no dispatch callback" 0 !dispatches;
  check (list string) "no probe or carrier without runtime" [] (log fixture)

let test_prepare_refusals_do_not_probe () =
  with_fixture @@ fun fixture ->
  List.iter (fun timeout_sec ->
    match Request.prepare ~timeout_sec fixture.endpoint ~argv:["/bin/true"] ~env:[||] ~cwd:None with
    | Error (Request.Invalid_request _) -> ()
    | Error (Request.Docker_unavailable
        | Request.Mode_unavailable _ | Request.Probe_unavailable _
        | Request.Interactive_unavailable _ | Request.Effect_box_unavailable _) | Ok _ ->
      fail "invalid timeout was not refused before effects")
    [0.0; -1.0; infinity; nan];
  let guest = Remote.of_agent_socket ~base_path:fixture.dir ~keeper_name:"guest"
      ~remote_root:fixture.root ~gh_config_dir:fixture.root ~injected_env:[] ~env_allowlist:[]
      ~connect_timeout_sec:1 ~max_concurrent_sessions:1 ~container_name:"never-connect"
      ~shim_path:!shim ~host_socket:(Filename.concat fixture.dir "absent.sock")
      ~expected:{Keeper_guest_socket.uid=Unix.getuid (); gid=Unix.getgid ()} in
  let docker = Remote.of_docker_exec ~base_path:fixture.dir ~keeper_name:"docker"
      ~remote_root:fixture.root ~gh_config_dir:fixture.root ~injected_env:[] ~env_allowlist:[]
      ~connect_timeout_sec:1 ~max_concurrent_sessions:1
      {prefix=[!self;"--carrier";fixture.dir;"real"];probe_prefix=None;
       container_name="never-dispatch";shim_path= !shim} in
  (match Request.prepare ~timeout_sec:1.0 guest ~argv:["/bin/true"] ~env:[||] ~cwd:None with
   | Ok _ -> ()
   | Error _ -> fail "guest-agent request must prepare without connecting");
  check bool "Docker refused purely" true
    (Request.prepare ~timeout_sec:1.0 docker ~argv:["/bin/true"] ~env:[||] ~cwd:None
     = Error Request.Docker_unavailable);
  check (list string) "pure refusal launched no carrier" [] (log fixture);
  let prepared = prepare fixture ["/bin/true"] in
  Process_eio.reset_for_testing ();
  assert_runtime_unavailable fixture prepared;
  (* An active fiber is not a process owner. The finite probe helper has a
     Unix fallback, so preflight must refuse before that helper is reached. *)
  Eio_main.run (fun _ -> assert_runtime_unavailable fixture prepared);
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    (* An initialized but ended runtime must not permit a later non-Eio call
       to acquire an endpoint lease or run a probe. *)
    Eio_main.run (fun env ->
      Process_eio.init ~cwd_default:(Eio.Stdenv.fs env)
        ~proc_mgr:Posix_spawn_process_mgr.mgr ~clock:(Eio.Stdenv.clock env));
    assert_runtime_unavailable fixture prepared)

let test_probe_refusals_precede_dispatch () =
  List.iter (fun mode -> with_fixture ~mode @@ fun fixture -> with_runtime @@ fun _ ->
    let prepared = prepare fixture ["/bin/true"] in
    let dispatches = ref 0 and receipts = ref [] in
    let result = invoke prepared ~on_dispatch:(fun () -> incr dispatches; Ok ())
        ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
        (fun ~input:_ ~output:_ -> fail "incapable peer reached duplex callback") in
    (match result with
     | Error (Stdio.Refused (Request.Interactive_unavailable _ | Request.Probe_unavailable _)) -> ()
     | Error (Stdio.Refused (Request.Docker_unavailable
          | Request.Mode_unavailable _ | Request.Invalid_request _
          | Request.Effect_box_unavailable _)
         | Stdio.Dispatch_declined _ | Stdio.Process_unavailable _ | Stdio.Runtime_unavailable _
         | Stdio.Guest_unavailable _ | Stdio.Connection_not_ready _ | Stdio.Host_timeout)
     | Ok _ -> fail "peer capability/probe refusal was lost");
    check int "dispatch hook did not run" 0 !dispatches;
    check (list string) "only the probe ran" ["probe"] (log fixture);
    check bool "one unsent observation" true
      (!receipts = [Remote.Execution_unavailable Remote.Request_not_sent]))
    ["disabled"; "v2"; "broken"]

(* The shim can hold a session but would run its command unboxed. It is asked
   twice because the first answer could be from before a repair. *)
let test_a_shim_without_the_effect_box_gets_no_session () =
  with_fixture ~mode:"boxless" @@ fun fixture -> with_runtime @@ fun _ ->
  let prepared = prepare fixture ["/bin/true"] in
  let dispatches = ref 0 in
  let result = invoke prepared ~on_dispatch:(fun () -> incr dispatches; Ok ())
      (fun ~input:_ ~output:_ -> fail "a session opened without the Effect box") in
  (match result with
   | Error (Stdio.Refused (Request.Effect_box_unavailable reason)) ->
     check bool "the refusal is named" true
       (String.starts_with ~prefix:"microvm_remote_effect_box_missing:" reason)
   | Error _ | Ok _ -> fail "the missing Effect box was not the refusal");
  check int "dispatch hook did not run" 0 !dispatches;
  check (list string) "only probes ran" ["probe"; "probe"] (log fixture)

(* The machine takes longer to be ready than the host gives the session, which
   is the payload's time, the connect timeout and the drain grace: 8 s. *)
let test_an_ssh_session_starts_after_the_ready_line () =
  with_ssh_fixture ~before_session:"sleep 9" @@ fun fixture ->
  with_ssh_runtime @@ fun () ->
  let prepared = prepare ~timeout_sec:3.0 fixture ["/bin/echo"; "payload"] in
  match
    invoke prepared
      ~on_stdout_tail:(fun tail -> fail ("unexpected output after the payload: " ^ tail))
      (fun ~input ~output:_ -> read_exact input (String.length "payload\n"))
  with
  | Error _ -> fail "the session over ssh did not run"
  | Ok (text, completion) ->
    check string "the first bytes are the payload's own" "payload\n" text;
    let receipt, _ = observed completion in
    check bool "the real shim ran it" true
      (receipt = Exec_ssh_protocol.{mode=Effect;boundary=Sandbox_applied})

(* The client exits before the machine is ready, or something else answers.
   Whatever the client had taken by then is in [sent]. *)
let test_an_ssh_session_that_never_got_ready_sends_nothing () =
  List.iter (fun (before_session, said) ->
    with_ssh_fixture ~before_session @@ fun fixture -> with_ssh_runtime @@ fun () ->
    let dispatches = ref 0 and receipts = ref [] in
    (match
       invoke (prepare fixture ["/bin/true"])
         ~on_dispatch:(fun () -> incr dispatches; Ok ())
         ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
         (fun ~input:_ ~output:_ -> fail "a session opened on a machine that was not ready")
     with
     | Error (Stdio.Connection_not_ready detail) ->
       check bool ("the failure says why: " ^ detail) true
         (String_util.contains_substring detail said)
     | Error _ | Ok _ -> fail "the machine's missing answer was not the failure");
    check int "the caller was asked once" 1 !dispatches;
    check bool "one receipt that nothing was sent" true
      (!receipts = [Remote.Execution_unavailable Remote.Connection_not_ready]);
    check bool "the lane says the same" true
      (match (Remote.report fixture.endpoint).last_dispatch with
       | Some (Remote.Dispatch_failed {failure=Remote.Not_sent;_}) -> true
       | Some (Remote.Dispatch_failed _ | Remote.Payload_finished _) | None -> false);
    let sent = Filename.concat fixture.dir "sent" in
    check string "the client had no byte of the request" ""
      (if Sys.file_exists sent then load sent else ""))
    [ "exit 255", "closed"
    ; "echo Welcome to fixture; exec cat > sent", "Welcome to fixture" ]

let test_pool_session_exits_while_waiting_for_admission () =
  with_ssh_transport ~before_session:":" @@ fun fixture openssh ->
  let command = Filename.concat fixture.dir "machine-bin/masc-workspace" in
  save command {|#!/bin/sh
case "$2" in
  open) masc-exec-shim --probe && exec cat ;;
  probe) echo ready && exec masc-exec-shim --probe ;;
  run) echo ready; echo slot-lost >&2; exit 255 ;;
  *) exit 1 ;;
esac
|};
  Unix.chmod command 0o700;
  let endpoint =
    { openssh.endpoint with channel = Firecracker_pool { default_for_new_keepers = true; internet = false } }
  in
  let prepared keeper_name =
    let endpoint = Remote.of_openssh ~base_path:(Filename.concat fixture.dir "host")
        ~keeper_name { openssh with endpoint } in
    prepare { fixture with endpoint } ["/bin/true"]
  in
  with_ssh_runtime @@ fun () ->
  Eio.Switch.run @@ fun sw ->
  let owner = prepared "owner" and pending = prepared "waiting" in
  let release, finish = Eio.Promise.create () and held, acquired = Eio.Promise.create () in
  let on_dispatch () =
    Eio.Fiber.fork ~sw (fun () ->
      match Request.with_lease owner (fun launch ->
        (Option.get launch.admit_ready) ();
        Eio.Promise.resolve acquired ();
        Eio.Promise.await release)
      with
      | Ok () -> ()
      | Error _ -> fail "the holder could not take the pool slot");
    Eio.Promise.await held;
    Ok ()
  in
  let receipts = ref [] in
  let on_receipt value = receipts := value :: !receipts in
  let heard = Buffer.create 32 in
  let result = Fun.protect ~finally:(fun () -> Eio.Promise.resolve finish ()) (fun () ->
      invoke pending ~on_dispatch ~on_receipt ~on_stderr_chunk:(Buffer.add_string heard)
        (fun ~input:_ ~output:_ -> fail "a lost channel was given a request")) in
  (match result with
   | Error (Stdio.Connection_not_ready detail) ->
     check bool "reported the session exit" true (String_util.contains_substring detail "255");
     check bool "the caller heard the channel's error" true
       (String_util.contains_substring (Buffer.contents heard) "slot-lost")
   | Error _ | Ok _ -> fail "the exited channel did not end its own wait");
  check bool "one unsent receipt before the holder returned" true
    (!receipts = [Remote.Execution_unavailable Remote.Connection_not_ready]);
  match Request.with_lease pending (fun launch -> (Option.get launch.admit_ready) ()) with
  | Ok () -> ()
  | Error _ -> fail "the pool did not return both slots"

let test_dispatch_decline_sends_no_request () =
  with_fixture @@ fun fixture -> with_runtime @@ fun _ ->
  let prepared = prepare fixture ["/bin/true"] in
  let result = invoke prepared ~on_dispatch:(fun () -> Error Declined)
      (fun ~input:_ ~output:_ -> fail "declined dispatch started payload") in
  check bool "typed caller decline is unchanged" true (result = Error (Stdio.Dispatch_declined Declined));
  check (list string) "probe is separate from request dispatch" ["probe"] (log fixture)

let test_dispatch_hook_cannot_redirect_carrier_cwd () =
  (* The scripted mismatch intentionally supplies no successful sandbox
     receipt. The assertion is the real host carrier's working directory. *)
  with_fixture ~mode:"wrong-major" @@ fun fixture ->
  Eio_main.run @@ fun env ->
  Fs_compat.set_fs (Eio.Stdenv.fs env);
  let initialize cwd =
    Process_eio.init ~cwd_default:Eio.Path.(Eio.Stdenv.fs env / cwd)
      ~proc_mgr:Posix_spawn_process_mgr.mgr ~clock:(Eio.Stdenv.clock env)
  in
  initialize fixture.dir;
  Fun.protect ~finally:Process_eio.reset_for_testing (fun () ->
    let prepared = prepare fixture ["/bin/true"] in
    let dispatches = ref 0 and receipts = ref [] in
    let result = Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 25.0 (fun () ->
      invoke prepared
        ~on_dispatch:(fun () -> incr dispatches; initialize fixture.root; Ok ())
        ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
        (fun ~input:_ ~output:_ -> ())) in
    (match result with
     | Ok ((), completion) ->
       (match completion.Request.dispatch with
        | Remote.Dispatch_failed {failure=Remote.Trailer_disagreement;_} -> ()
        | Remote.Dispatch_failed
            {failure=Remote.Not_sent | Remote.Local_timeout | Remote.Remote_timeout
              | Remote.Transport_failed | Remote.Shim_refused;_}
        | Remote.Payload_finished _ -> fail "scripted mismatch acquired a successful receipt");
       check bool "one final observation" true (!receipts = [completion.execution])
     | Error _ -> fail "host carrier did not complete the scripted request");
    check int "one dispatch admission" 1 !dispatches;
    check string "the carrier uses the runtime captured before admission" fixture.dir
      (load (Filename.concat fixture.dir "carrier.cwd")))

let server = {|import json, os, signal, sys
open("payload.pid", "w").write(str(os.getpid()))
signal.signal(signal.SIGTERM, signal.SIG_DFL)
sys.stderr.buffer.write(b"payload-stderr\x00"); sys.stderr.buffer.flush()
calls = 0
for line in sys.stdin:
    request = json.loads(line)
    method = request.get("method")
    if method == "initialize":
        result = {"protocolVersion":request["params"]["protocolVersion"],
                  "capabilities":{"tools":{}}, "serverInfo":{"name":"real-shim-fixture","version":"1"}}
    elif method == "tools/call":
        calls += 1
        args = request["params"]["arguments"]
        result = {"content":[{"type":"text","text":args["value"]},
                             {"type":"image","mimeType":"image/png","data":"AAEC"}],
                  "isError":args["error"], "structuredContent":{"arguments":args,
                  "declaration":os.getenv("CAPTURED"), "cwd":os.getcwd()}, "_meta":{"retained":True}}
    else:
        continue
    print(json.dumps({"jsonrpc":"2.0","id":request["id"],"result":result}), flush=True)
    if calls == 2:
        while True: signal.pause()
|}

let mcp input output =
  let channel = match Mcp.Channel.create ~input ~output () with
    | Ok channel -> channel | Error detail -> fail detail in
  (match Mcp.Channel.initialize channel ~client_version:"host-stdio-test" with
   | Ok () -> () | Error error -> fail (Agent_core.Error.to_string error));
  channel

let test_actual_shim_mcp_retains_full_results () =
  with_fixture @@ fun fixture -> with_runtime @@ fun _ ->
  let env = [|"CAPTURED=before"|] in
  let prepared = prepare ~env fixture ["python3";"-c";server] in
  env.(0) <- "CAPTURED=after";
  let receipts = ref [] and stderr = Buffer.create 32 in
  let result = invoke prepared ~on_receipt:(fun value -> receipts := value :: !receipts)
      ~on_stderr_chunk:(Buffer.add_string stderr) (fun ~input ~output ->
        let channel = mcp input output in
        List.iter (fun is_error ->
          let value = fixture.root ^ "/original\000bytes" in
          let arguments = `Assoc ["value",`String value;"error",`Bool is_error] in
          match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments with
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok result ->
            let expected_content = Agent_core_protocol.Mcp.Sdk_types.
              [TextContent {type_="text";text=value;annotations=None};
               ImageContent {type_="image";data="AAEC";mime_type="image/png";annotations=None}] in
            check bool "all content blocks preserved" true (result.content = expected_content);
            check (option bool) "isError remains data" (Some is_error) result.is_error;
            check bool "structured result binds original arguments and frozen declaration" true
              (result.structured_content = Some (`Assoc ["arguments",arguments;
                "declaration",`String "before";"cwd",`String fixture.root]));
            check bool "SDK metadata survives" true (result._meta = Some (`Assoc ["retained",`Bool true])))
          [false;true];
        Mcp.Channel.close channel;
        2) in
  (match result with
   | Error _ -> fail "actual shim session failed"
   | Ok (calls, completion) ->
     check int "callback value counts calls, not process success" 2 calls;
     let receipt, trailer = observed completion in
     check bool "real child acknowledged its boundary" true
       (receipt = Exec_ssh_protocol.{mode=Effect;boundary=Sandbox_applied});
     check (option int) "normal channel close cancels the still-running payload" (Some 15) trailer.signal;
     check bool "the one final callback matches completion" true (!receipts=[completion.execution]));
  check string "control frames excluded and payload stderr unchanged"
    "payload-stderr\000" (Buffer.contents stderr)

let test_binary_output_is_neither_capped_nor_rewritten () =
  with_fixture @@ fun fixture -> with_runtime @@ fun _ ->
  let size = Common.max_process_capture_head_bytes + Common.max_process_capture_tail_bytes + 17 in
  let prefix = fixture.root ^ "/unchanged\000" in
  let expected = prefix ^ String.init size (fun i -> Char.chr (i mod 256)) in
  let script = {|import os,signal,sys
open("payload.pid","w").write(str(os.getpid()))
size=int(sys.argv[1]); data=sys.argv[2].encode()+b"/unchanged\x00"+bytes(range(256))*(size//256)+bytes(range(size%256))
sys.stdout.buffer.write(data+b"tail\x00raw"); sys.stdout.buffer.flush()
while True: signal.pause()
|} in
  let tail = Buffer.create 32 in
  let result = invoke (prepare fixture ["python3";"-c";script;string_of_int size;fixture.root])
      ~on_stdout_tail:(Buffer.add_string tail)
      (fun ~input ~output:_ -> read_exact input (String.length expected)) in
  (match result with Ok (bytes, _) ->
     check int "raw output exceeds the capture ceiling without losing length"
       (String.length expected) (String.length bytes);
     check bool "every raw byte reaches the callback without path rewriting" true
       (String.equal expected bytes)
   | Error _ -> fail "raw stdio session failed");
  check string "unread tail is also exact" "tail\000raw" (Buffer.contents tail)

let test_lease_lasts_through_carrier_cleanup () =
  with_fixture @@ fun fixture -> with_runtime @@ fun _ ->
  let prepared = prepare fixture ["python3";"-c";server] in
  let first_ready, start_second = Eio.Promise.create () in
  let second_attempted, announce_attempt = Eio.Promise.create () in
  let second_dispatched = ref false in
  Eio.Fiber.both
    (fun () -> ignore (invoke prepared (fun ~input ~output ->
       let channel = mcp input output in
       Eio.Promise.resolve start_second ();
       Eio.Promise.await second_attempted;
       Eio.Fiber.yield ();
       check bool "second call cannot dispatch during the first session" false !second_dispatched;
       Mcp.Channel.close channel)))
    (fun () ->
      Eio.Promise.await first_ready;
      Eio.Promise.resolve announce_attempt ();
      match invoke prepared ~on_dispatch:(fun () ->
        let old_pid = int_of_string (load (Filename.concat fixture.dir "carrier.pid")) in
        check bool "first carrier is stopped before the lease is reused" false (running old_pid);
        second_dispatched := true; Ok ()) (fun ~input ~output ->
          let channel = mcp input output in Mcp.Channel.close channel) with
      | Ok _ -> () | Error _ -> fail "the endpoint lease was not reusable after cleanup");
  check bool "the second real invocation completed" true !second_dispatched

(* A plain exception leaves the stdio session's switches as the same value.
   A cancellation leaves them wrapped in one more [Cancelled] for each switch
   that still had a fiber to cancel: Eio 1.3 keeps that fiber's [Cancelled]
   over the body's, and the fiber's carries the body's exception as its
   reason. So a cancellation survives when unwrapping reaches the primary. *)
let rec carried_by_cancellation ~primary observed =
  observed == primary
  || (match observed with
      | Eio.Cancel.Cancelled reason -> carried_by_cancellation ~primary reason
      | _ -> false)

let primary_survives ~primary observed =
  match primary with
  | Eio.Cancel.Cancelled _ -> carried_by_cancellation ~primary observed
  | _ -> observed == primary

let test_primary_exception_survives_receipt_failure () =
  List.iter (fun primary -> with_fixture @@ fun fixture -> with_runtime @@ fun _ ->
    let seen = ref [] in
    (match invoke (prepare fixture ["python3";"-c";server])
       ~on_receipt:(fun receipt -> seen := receipt :: !seen; raise Receipt_failed)
       (fun ~input ~output -> let channel = mcp input output in
         Mcp.Channel.close channel; raise primary) with
     | Ok _ | Error _ -> fail "callback exception became a result"
     | exception observed -> check bool "primary exception survives secondary receipt failure"
         true (primary_survives ~primary observed));
    check int "one receipt notification on failure" 1 (List.length !seen);
    (match !seen with
     | [Remote.Execution_unavailable (Remote.Transport_unavailable _)] -> ()
     | [Remote.Execution_observed _]
     | [Remote.Execution_unavailable (Remote.Request_not_sent | Remote.Request_withheld_at_deadline
          | Remote.Connection_not_ready | Remote.Peer_receipt_missing | Remote.Invalid_receipt _
          | Remote.Shim_refused_without_receipt)]
     | [] | _ :: _ :: _ -> fail "interrupted remote execution was claimed settled");
    let old_pid = int_of_string (load (Filename.concat fixture.dir "carrier.pid")) in
    check bool "the owned local carrier was cleaned" false (running old_pid))
    [Callback_failed; Eio.Cancel.Cancelled Callback_failed]

let test_receipt_failure_on_normal_return_propagates () =
  with_fixture @@ fun fixture -> with_runtime @@ fun _ ->
  match invoke (prepare fixture ["/bin/true"])
    ~on_receipt:(fun _ -> raise Receipt_failed) (fun ~input:_ ~output:_ -> ()) with
  | Ok _ | Error _ -> fail "receipt callback failure was swallowed"
  | exception Receipt_failed -> ()

let test_mismatched_peer_receipts_are_not_authoritative () =
  List.iter (fun mode -> with_fixture ~mode @@ fun fixture -> with_runtime @@ fun _ ->
    match invoke (prepare fixture ["/bin/true"]) (fun ~input:_ ~output:_ -> ()) with
    | Error _ -> fail "fixture carrier did not reach completion classification"
    | Ok ((), completion) ->
      (match completion.dispatch with
       | Remote.Dispatch_failed {failure=Remote.Trailer_disagreement;_} -> ()
       | Remote.Payload_finished _
       | Remote.Dispatch_failed {failure=(Remote.Not_sent | Remote.Local_timeout
           | Remote.Remote_timeout | Remote.Transport_failed | Remote.Shim_refused);_} ->
         fail "mismatched result was accepted");
      (match completion.execution with
       | Remote.Execution_unavailable (Remote.Invalid_receipt _) -> ()
       | Remote.Execution_observed _
       | Remote.Execution_unavailable (Remote.Request_not_sent | Remote.Request_withheld_at_deadline
           | Remote.Connection_not_ready | Remote.Transport_unavailable _ | Remote.Peer_receipt_missing
           | Remote.Shim_refused_without_receipt) ->
         fail "mismatched version or mode granted execution evidence"))
    ["wrong-major";"wrong-mode"]

(* The guest sees EOF on the zero-length block. A real socket EOF here
   would cause Firecracker to discard the trailer the test sends next. *)
let vsock_input peer =
  let module Input = struct
    type t = unit
    let read_methods = []
    let left = ref 0
    let ended = ref false
    let single_read () buffer =
      if !ended then raise End_of_file;
      if !left = 0 then (
        let header = match read_exact peer Exec_ssh_protocol.Relay.input_block_header_bytes with
          | header -> header
          | exception End_of_file -> fail "socket EOF instead of stdin end marker" in
        left := String.get_uint16_be header 0);
      if !left = 0 then (ended := true; raise End_of_file);
      match Eio.Flow.single_read peer (Cstruct.sub buffer 0 (min !left (Cstruct.length buffer))) with
      | count -> left := !left - count; count
      | exception End_of_file -> fail "socket EOF inside an input block"
  end in
  Eio.Resource.T ((), Eio.Flow.Pi.source (module Input))

(* Scripted guest peer: exercises the real host/MCP ownership path without
   claiming that this local listener enforced a VM sandbox. *)
let test_guest_mcp_uses_socket_without_process_runtime connection () =
  let module Relay = Exec_ssh_protocol.Relay in
  with_fixture @@ fun fixture ->
  Process_eio.reset_for_testing ();
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw @@ fun () ->
  let socket = Filename.concat fixture.dir "guest.sock" in
  let expected = Keeper_guest_socket.{uid=502;gid=20} in
  let make = match connection with
    | Keeper_guest_socket.Published_socket -> Remote.of_agent_socket
    | Keeper_guest_socket.Firecracker_vsock -> Remote.of_firecracker_socket in
  let endpoint = make ~base_path:fixture.dir ~keeper_name:"guest-stdio"
      ~remote_root:fixture.root ~gh_config_dir:fixture.root ~injected_env:[] ~env_allowlist:[]
      ~connect_timeout_sec:1 ~max_concurrent_sessions:1 ~container_name:"scripted-guest"
      ~shim_path:!shim ~host_socket:socket ~expected in
  let prepared = match Request.prepare ~timeout_sec:10. endpoint
      ~argv:["declared-mcp-service"] ~env:[||] ~cwd:None with
    | Ok prepared -> prepared | Error _ -> fail "guest preparation failed" in
  let admitted = ref false and input_ended = ref false and probes = ref 0 and calls = ref 0 in
  let listening = Eio.Net.listen ~sw ~backlog:4 net (`Unix socket) in
  let answer peer =
    (match connection with
     | Keeper_guest_socket.Published_socket -> ()
     | Keeper_guest_socket.Firecracker_vsock ->
       let command = Printf.sprintf "CONNECT %d\n" Relay.vsock_port in
       check string "each connection negotiates the guest port" command
         (read_exact peer (String.length command));
       Eio.Flow.copy_string "OK 1073741825\n" peer);
    let send chunk = Eio.Flow.copy_string (Relay.encode chunk) peer in
    send (Relay.Hello {relay_version=Relay.version;
      source_identity=Source_identity.current;root_read_only=true;
      uid=expected.uid;gid=expected.gid;no_new_privs=true});
    match Relay.request_kind_of_byte (read_exact peer 1).[0] with
    | Some Relay.Probe ->
      incr probes;
      send (Relay.Stdout {|{"name":"masc-exec-shim","version":"3.0.0","capabilities":["interactive_stdin","request_acceptance_frame","effect_box"]}|});
      send (Relay.Exit (Relay.Exited 0))
    | Some ((Relay.Interactive_run | Relay.Vsock_interactive_run) as kind) ->
      let input = match connection with
        | Keeper_guest_socket.Published_socket ->
          check bool "raw published socket" true (kind = Relay.Interactive_run);
          (peer :> Eio.Flow.source_ty Eio.Resource.t)
        | Keeper_guest_socket.Firecracker_vsock ->
          check bool "framed Firecracker input" true (kind = Relay.Vsock_interactive_run);
          vsock_input peer in
      check bool "owner admitted before payload frame" true !admitted;
      let header = read_exact input 8 in
      let frame = header ^ read_exact input (Int64.to_int (String.get_int64_be header 0)) in
      let request = match Exec_ssh_protocol.decode_request frame with
        | Ok (request, "") -> request
        | Ok _ | Error _ -> fail "invalid interactive frame" in
      check bool "typed interactive contract" true (request.stdin = Exec_ssh_protocol.Interactive);
      send (Relay.Stderr (Exec_ssh_protocol.render_acceptance_frame request.v));
      let lines = Eio.Buf_read.of_flow ~max_size:65536 input in
      let rec rpc () =
        if !calls < 2 then (
          let json = Yojson.Safe.from_string (Eio.Buf_read.line lines) in
          let member name = Yojson.Safe.Util.member name json in
          match member "id" with
          | `Null -> rpc ()
          | (`Bool _ | `Int _ | `Intlit _ | `Float _ | `String _
              | `Assoc _ | `List _) as id ->
            let result = match member "method" with
              | `String "initialize" ->
                `Assoc ["protocolVersion",Yojson.Safe.Util.member "protocolVersion" (member "params");
                  "capabilities",`Assoc ["tools",`Assoc []];
                  "serverInfo",`Assoc ["name",`String "scripted-guest";"version",`String "1"]]
              | `String "tools/call" ->
                incr calls;
                let arguments = Yojson.Safe.Util.member "arguments" (member "params") in
                `Assoc ["content",`List [`Assoc ["type",`String "text";"text",`String "full reply"];
                  `Assoc ["type",`String "image";"mimeType",`String "image/png";"data",`String "AAEC"]];
                  "isError",`Bool (!calls=2);"structuredContent",arguments;
                  "_meta",`Assoc ["retained",`Bool true]]
              | `String _ | `Null | `Bool _ | `Int _ | `Intlit _ | `Float _
              | `Assoc _ | `List _ -> fail "unexpected fixture RPC" in
            send (Relay.Stdout (Yojson.Safe.to_string (`Assoc ["jsonrpc",`String "2.0";"id",id;"result",result]) ^ "\n"));
            rpc ())
      in
      rpc ();
      (match Eio.Buf_read.line lines with
       | _ -> fail "callback returned without closing input"
       | exception End_of_file -> input_ended := true);
      send (Relay.Stdout "tail\000");
      let trailer : Exec_ssh_protocol.trailer =
        {v=request.v;exit=Some 7;signal=None;timed_out=false;shim_error=None;observed_syscalls=[]} in
      let execution_receipt : Exec_ssh_protocol.execution_receipt =
        {mode=request.mode;boundary=Sandbox_applied} in
      send (Relay.Stderr (Exec_ssh_protocol.render_trailer ~execution_receipt trailer));
      send (Relay.Exit (Relay.Exited 0))
    | Some (Relay.Run | Relay.Save) | None -> fail "guest stdio used the finite request path"
  in
  Eio.Fiber.fork_daemon ~sw (fun () ->
    let rec serve () =
      Eio.Net.accept_fork ~sw listening ~on_error:raise (fun peer _ -> answer peer);
      serve () in serve ());
  let receipts = ref [] and tail = Buffer.create 16 in
  let result = Eio.Time.with_timeout_exn clock 12. (fun () ->
    invoke prepared ~on_dispatch:(fun () -> admitted := true; Ok ())
      ~on_stdout_tail:(Buffer.add_string tail)
      ~on_receipt:(fun receipt -> receipts := receipt :: !receipts)
      (fun ~input ~output ->
        let channel = mcp input output in
        List.iter (fun is_error ->
          let arguments = `Assoc ["original",`String "guest\000bytes"] in
          match Mcp.Channel.call_tool_full channel ~name:"echo" ~arguments with
          | Error error -> fail (Agent_core.Error.to_string error)
          | Ok reply ->
            check int "both content blocks survive" 2 (List.length reply.content);
            check (option bool) "isError survives" (Some is_error) reply.is_error;
            check bool "complete structured response" true (reply.structured_content=Some arguments);
            check bool "metadata survives" true (reply._meta=Some (`Assoc ["retained",`Bool true])))
          [false;true];
        Mcp.Channel.close channel;
        2)) in
  (match result with
   | Error _ -> fail "guest socket did not finish"
   | Ok (value, completion) ->
     check int "callback result" 2 value;
     (match completion.dispatch with
      | Remote.Payload_finished {status;_} ->
        check bool "actual guest payload exit" true (status=Unix.WEXITED 7)
      | Remote.Dispatch_failed _ -> fail "guest terminal lost");
     check bool "one settled receipt" true (!receipts=[completion.execution]));
  check int "one control probe" 1 !probes;
  check int "two dependent calls" 2 !calls;
  check bool "input closed before final result" true !input_ended;
  check string "unread tail retained" "tail\000" (Buffer.contents tail);
  check (list string) "no local carrier process" [] (log fixture)

let () =
  match Array.to_list Sys.argv with
  | _ :: "--carrier" :: dir :: mode :: binary :: args -> carrier dir mode binary args
  | [program; shim_path] ->
    self := Unix.realpath program; shim := Unix.realpath shim_path;
    Alcotest.run ~argv:[|program|] "remote owned stdio"
      ["session",
       [test_case "pure preparation refuses before probe" `Quick test_prepare_refusals_do_not_probe;
        test_case "probe and capability refusals precede dispatch" `Quick test_probe_refusals_precede_dispatch;
        test_case "a shim without the Effect box gets no session" `Quick
          test_a_shim_without_the_effect_box_gets_no_session;
        test_case "an ssh session starts after the ready line" `Quick
          test_an_ssh_session_starts_after_the_ready_line;
        test_case "an ssh session that never got ready sends nothing" `Quick
          test_an_ssh_session_that_never_got_ready_sends_nothing;
        test_case "a ready channel that exits gives up its command slot wait" `Quick
          test_pool_session_exits_while_waiting_for_admission;
        test_case "typed dispatch decline sends no request" `Quick test_dispatch_decline_sends_no_request;
        test_case "dispatch hook cannot redirect carrier cwd" `Quick test_dispatch_hook_cannot_redirect_carrier_cwd;
        test_case "actual shim MCP preserves two full results" `Quick test_actual_shim_mcp_retains_full_results;
        test_case "guest MCP uses socket without process runtime" `Quick
          (test_guest_mcp_uses_socket_without_process_runtime Keeper_guest_socket.Published_socket);
        test_case "Firecracker MCP negotiates the probe and interactive session" `Quick
          (test_guest_mcp_uses_socket_without_process_runtime Keeper_guest_socket.Firecracker_vsock);
        test_case "raw stdout exceeds capture bounds without rewrite" `Quick test_binary_output_is_neither_capped_nor_rewritten;
        test_case "endpoint lease lasts through session cleanup" `Quick test_lease_lasts_through_carrier_cleanup;
        test_case "primary exception survives receipt callback failure" `Quick test_primary_exception_survives_receipt_failure;
        test_case "normal receipt callback failure propagates" `Quick test_receipt_failure_on_normal_return_propagates;
        test_case "peer version and mode mismatch are rejected" `Quick test_mismatched_peer_receipts_are_not_authoritative]]
  | _ -> failwith "expected real masc_exec_shim binary path"
