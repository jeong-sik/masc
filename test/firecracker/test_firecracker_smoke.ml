(* Runs only with a fresh workspace set up by scripts/firecracker/smoke.sh.
   No server or provider login. The Keeper tools and the operator's
   interactive session share the disposable work disk. *)
open Masc
open Firecracker_smoke_support
module Lane = Keeper_sandbox_remote_lane
module Images = Keeper_sandbox_image_resolver
module Network = Firecracker_network_smoke

let declared_keeper ~base_path =
  let initial = require "Keeper declaration"
      (Masc_test_deps.meta_of_json_fixture
         (`Assoc ["name", `String keeper_name; "trace_id", `String "firecracker-proof"])) in
  Keeper_meta_contract.effective_meta_result ~base_path initial
  |> require "load the example Keeper TOML"
;;

let meta ~base_path =
  let declared = declared_keeper ~base_path in
  expect "the example must declare a closed Firecracker guest"
    (declared.sandbox_profile = Profile.Micro_vm && declared.microvm_backend = Some backend
     && declared.network_mode = Profile.Network_none && declared.sandbox_image = Some "base");
  declared
;;

(* The smoke driver hosts the Keeper runtime. Compare its lane report with
   the CLI that set up this workspace and the probe from the running guest. *)
let check_guest_release endpoint =
  let status, stdout, _ =
    Process_eio.run_argv_with_status_split ~timeout_sec ["masc"; "--version"] in
  let expected = String.trim stdout in
  expect "the server binary did not report its release"
    (status = Unix.WEXITED 0 && expected <> "");
  let open Yojson.Safe.Util in
  let lane = Keeper_tool_lane_status.json_of_report (Remote.report endpoint) in
  let probe = member "probe" lane in
  let server = member "server_release" probe |> to_string in
  let shim = member "shim_release" probe |> to_string in
  if server <> expected || shim <> expected then
    failwith (Printf.sprintf "release mismatch (masc=%s, driver=%s, guest=%s)" expected server shim);
  expect "a matching guest release still requires operator action"
    (member "operator_action" lane = `Null);
  report (Printf.sprintf "masc, Keeper runtime and guest shim agree on release %s" expected)
;;

let check_inventory ~base_path ~running =
  let open Sandbox_fleet_types in
  let inventory = Sandbox_fleet.read_firecracker_inventory ~base_path ~timeout_sec
    |> require "read Firecracker inventory" in
  let fleet = Sandbox_fleet.build ~base_path
      ~probe:{ phase = Probe_fresh; measured_at = Unix.gettimeofday () }
      ~endpoints:(Ok []) ~firecracker_inventory:(fun () -> Ok inventory) () in
  let row =
    match List.find_opt (fun guest -> guest.mg_keeper = keeper_name) fleet.fs_microvm_guests with
    | Some row -> row
    | None -> failwith "no fleet entry for the declared Keeper" in
  expect "fleet does not match the example Keeper"
    (row.mg_backend = Keeper_microvm_backend.to_string backend
     && row.mg_network_mode = Profile.Network_none
     && row.mg_guest_size.gs_cpus = Some 2 && row.mg_guest_size.gs_memory_mib = Some 2048);
  match running with
  | None ->
    expect "fleet shows a removed guest" (row.mg_presence = Gp_absent && inventory = [])
  | Some endpoint ->
    expect "fleet did not observe the running guest"
      (row.mg_presence = Gp_running && row.mg_guest_name = Remote.name endpoint
       && fleet.fs_summary.sum_microvm_running = 1);
    match row.mg_agent_socket with
    | Sock_present _ -> ()
    | Sock_absent _ | Sock_non_socket _ | Sock_unreadable -> failwith "fleet lost vsock"
;;

let interactive endpoint =
  (* Releasing the session cancels stdin. Whichever arrives first, EOF or
     TERM, the guest must deliver the program's own final status. *)
  let argv = [ "sh"; "-c";
    {|trap 'exit 7' TERM; read -r input && printf '%s' "$input"; read -r rest; exit 7|} ] in
  let prepared =
    match Remote.Stdio_request.prepare ~timeout_sec endpoint ~argv ~env:[||] ~cwd:None with
    | Error _ -> failwith "cannot prepare interactive request"
    | Ok prepared -> prepared in
  let payload = "interactive-keeper" in
  match Keeper_sandbox_remote_stdio.with_stdio prepared
          ~on_dispatch:(fun () -> Ok ()) ~on_receipt:ignore
          ~on_stderr_chunk:ignore ~on_stdout_tail:ignore
          (fun ~input ~output ->
            Eio.Flow.copy_string (payload ^ "\n") output;
            let reply = Cstruct.create (String.length payload) in
            Eio.Flow.read_exact input reply;
            Cstruct.to_string reply) with
  | Error _ -> failwith "interactive request was not delivered"
  | Ok (reply, completion) ->
    expect "interactive payload changed" (reply = payload);
    match completion.dispatch with
    | Remote.Payload_finished { status = Unix.WEXITED 7; _ } -> ()
    | Remote.Payload_finished _ | Remote.Dispatch_failed _ -> failwith "lost interactive exit"

let disconnect_agent endpoint =
  (* Leave the disposable VMM and API live while detaching its relay. *)
  let socket = host_socket endpoint in
  Unix.rename socket (socket ^ ".detached")
;;

(* These are the Keeper tool handlers, including path translation, command
   policy, the turn factory and the same inline result projection. The
   manual fixture has no provider or external account. *)
type visit = Local_guest | First_ssh | Resumed_ssh
let edited = "edited on a later boot"

(* Leaves dirty shared pages for the guest to flush, as a linker can do when
   it exits successfully: no msync and no fsync. The size is printed only after
   every byte was written or read back. *)
let shared_mapping = {|
import mmap, os, sys
size, marker = 1024 * 1024, "/tmp/masc-first-boot"
content = bytes(i % 251 + 1 for i in range(size))
if sys.argv[1] == "write":
    open(marker, "x").close()
    with open("files/result.map", "x+b") as file:
        file.truncate(size)
        mmap.mmap(file.fileno(), size)[:] = content
else:
    assert not os.path.exists(marker), "the scratch folder outlived its boot"
    with open("files/result.map", "rb") as file:
        assert mmap.mmap(file.fileno(), 0, access=mmap.ACCESS_READ)[:] == content
print(size, end="")
|}

let tools ?under_pressure ~visit ~pool_state ~(config : Workspace.config)
    ~(meta : Keeper_meta_contract.keeper_meta) () =
  let open Yojson.Safe.Util in
  Prompt_defaults.init ();
  let meta = { meta with always_allow = Some true } in
  let _installed = Keeper_approval_queue.install_persistence ~base_path:config.base_path
    |> Result.map_error Keeper_approval_queue_result.install_error_to_string
    |> require "fixture tool approvals" in
  let factory = Keeper_sandbox_factory.create ~config ~meta () in
  let turn_sandbox_factory = Some factory in
  let result_projection = Tool_output.default_model_projection in
  let answer operation (execution : Keeper_tool_execution.t) =
    let data = Yojson.Safe.from_string execution.raw_output in
    match execution.disposition with
    | Tool_result.Completed () ->
      expect (operation ^ " did not report success") (member "ok" data = `Bool true);
      data
    | Tool_result.Deferred _ | Tool_result.Failed _ ->
      failwith (operation ^ " refused in the disposable guest: " ^ execution.raw_output) in
  let path = "files/probe.txt" and initial = "written by the Keeper" in
  let via = match visit with Local_guest -> "microvm" | First_ssh | Resumed_ssh -> "remote_ssh" in
  let operation, content, change =
    match visit with
    | Local_guest | First_ssh ->
      "Write", initial, ["mode", `String "overwrite"; "content", `String initial]
    | Resumed_ssh ->
      "Edit", edited,
      ["mode", `String "patch"; "old_string", `String initial; "new_string", `String edited]
  in
  let file = ["path", `String path] in
  let execute ?defer argv = Keeper_tool_execute_runtime.handle_tool_execute_with_outcome
      ~config ~meta ~turn_sandbox_factory ~result_projection ?defer
      ~shell_ir_rewrite:Keeper_shell_tool_command.refuse_reserved_command
      ~args:(`Assoc ["argv", `List (List.map (fun arg -> `String arg) argv);
                     "run_in_background", `Bool (Option.is_some defer)]) ()
      |> answer "Execute" in
  let read () = Keeper_tool_filesystem_runtime.handle_read_file_with_outcome
      ~config ~meta ~turn_sandbox_factory
      ~fits_ceiling:(Tool_projection.within_ceiling ~model_projection:result_projection)
      ~args:(`Assoc file) |> answer "Read" in
  let compete next =
    (* The child inherits the caller's fiber bindings. Exercise both
       orders without a lasting Keeper or a wakeup: the parent leaves
       before the child starts, or while the child is queued for a VM. *)
    let deferred order =
      Eio.Switch.run @@ fun sw ->
      let start, go = Eio.Promise.create () in
      let pending = ref None in
      let defer run =
        pending := Some (Eio.Fiber.fork_promise ~sw (fun () ->
          Eio.Promise.await start;
          let factory = Keeper_sandbox_factory.create_for_switch ~sw ~config ~meta in
          run ~turn_sandbox_factory:(Some factory)));
        (match order with
         | `After_return -> ()
         | `While_queued ->
           Eio.Promise.resolve go ();
           next ());
        Keeper_tool_execution.success_data (`Assoc ["ok", `Bool true])
      in
      ignore (Remote.with_workspace_dispatch (fun () -> execute ~defer ["cat"; path]));
      match !pending with
      | None -> failwith "Execute did not defer the command"
      | Some job ->
        (match order with
         | `After_return -> Eio.Promise.resolve go ()
         | `While_queued ->
           let marker = Filename.concat config.base_path ".dispatcher-returned" in
           Out_channel.with_open_text marker (fun _ -> ()));
        answer "deferred Execute" (Eio.Promise.await_exn job)
    in
    let query () =
      (* The word was on the previous boot's disk, before Edit. A name
         with no matches needs only rg, available in the minimal image. *)
      let result = Keeper_tool_in_process_runtime.handle_keeper_code_query_with_outcome
          ~config ~meta ~turn_sandbox_factory ~name:"keeper_code_query"
          ~args:(`Assoc (("symbol", `String "written") :: file)) () in
      match result.disposition with
      | Tool_result.Completed () ->
        expect "the query did not see the later edit"
          (String_util.contains_substring result.raw_output "Nothing under")
      | Tool_result.Deferred _ | Tool_result.Failed _ -> failwith result.raw_output
    in
    expect "readiness checks must run for every competing dispatch"
      (Env_config_sandbox.Preflight.enabled () && Env_config_sandbox.Preflight.ssh_ttl_sec () = 0
       && Env_config_sandbox.Preflight.ssh_read_ttl_sec () = 0);
    List.iteri (fun i tool ->
      next ();
      let verify bytes =
        expect "the contended tool did not read this Keeper's disk" (bytes = `String edited)
      in
      (match tool with
       | `Execute -> verify (member "output" (execute ["cat"; path]))
       | `Read -> verify (member "content" (read ()))
       | `Deferred order -> verify (member "output" (deferred order))
       | `Code_query -> query ());
      let marker = Filename.concat config.base_path (Printf.sprintf ".checked-dispatch-%d" i) in
      Out_channel.with_open_text marker (fun _ -> ()))
      [`Execute; `Execute; `Read; `Deferred `After_return; `Deferred `While_queued; `Code_query]
  in
  let run () =
    let written = Keeper_tool_filesystem_runtime.handle_file_write_with_outcome
        ~config ~meta ~turn_sandbox_factory
        ~publication_recovery:
          { Keeper_publication_recovery_availability.provider =
              Keeper_publication_recovery_availability.non_runtime_provider
          ; keeper_name = meta.name }
        ~args:(`Assoc (file @ change))
        () |> answer operation in
    expect "file change used another backend" (member "via" written = `String via);
    let read = read () in
    expect "Read did not see the written guest bytes"
      (member "via" read = `String via && member "content" read = `String content);
    let executed = execute ["cat"; path] in
    (match visit with
     | Local_guest ->
       expect "Execute selected another VM" (member "microvm_backend" executed = `String "firecracker")
     | First_ssh | Resumed_ssh ->
       let location = member "execution_location" executed in
       expect "Execute did not run in the workspace guest root"
         (member "playground_root" location = `String ("/masc-work/" ^ meta.name));
       let action = if visit = First_ssh then "write" else "verify" in
       let mapped = execute ["python3"; "-c"; shared_mapping; action] in
       expect "workspace mapping or temporary directory did not match the boot"
         (member "output" mapped = `String "1048576");
       report ("workspace shared mapping " ^ action ^ " and scratch lifecycle"));
    expect "Execute did not read the written file over Firecracker"
      (member "output" executed = `String content);
    Option.iter (fun state ->
      Firecracker_origin_smoke.exercise ~state ~config ~meta ~turn_sandbox_factory ~path) pool_state;
    report (Printf.sprintf "Keeper %s, Read and Execute through %s" operation via)
  in
  Eio_guard.protect ~finally:(fun () -> Keeper_sandbox_factory.cleanup factory)
    (fun () -> match under_pressure with Some next -> compete next | None -> run ())
;;

(* The test supplies a single approved target and its pinned loopback SSH
   endpoint. Exercise the dashboard session's pipe ownership, output
   acknowledgements and cancellation while a command is still running. *)
let disconnect_terminal ~sw ~clock ~base_path ~generation =
  let module T = Server_workspace_terminal_session in
  let _, endpoints =
    Config_dir_resolver.runtime_toml_path_for_base_path ~base_path
    |> Runtime_config_file.load_file_result |> require "read the smoke configuration"
    |> Runtime_config_text.workspace_pool_and_endpoints |> require "read the smoke endpoint"
  in
  let ep = List.find (fun (ep : Exec_ssh_endpoint.t) -> ep.name = "workspace") endpoints in
  expect "the smoke endpoint is not local" (ep.host = "127.0.0.1");
  let target : Server_workspace_pool.terminal_target =
    { keeper = keeper_name; worker = "disposable"; revision = "test"; generation }
  in
  let launch (requested : Server_workspace_pool.terminal_target) (serve : T.serve) =
    let command =
      [ "/usr/bin/ssh"; "-F"; "none"; "-T"; "-i"; ep.identity_file; "-p"; string_of_int ep.port
      ; "-o"; "BatchMode=yes"; "-o"; "IdentitiesOnly=yes"; "-o"; "StrictHostKeyChecking=yes"
      ; "-o"; "UserKnownHostsFile=" ^ ep.known_hosts_file; ep.user ^ "@" ^ ep.host
      ; "masc-workspace"; requested.keeper; "terminal"; requested.generation ]
    in
    match Process_eio.with_stdio ~on_stderr_chunk:ignore ~on_stdout_tail:ignore command serve with
    | Ok ((), Unix.WEXITED 0) -> T.Finished
    | Ok ((), (Unix.WEXITED _ | Unix.WSIGNALED _ | Unix.WSTOPPED _)) | Error _ -> T.Unavailable
  in
  let events = Eio.Stream.create max_int in
  let offer = T.connect ~sw ~clock ~allowed:(( = ) target) ~assigned:(( = ) target)
      ~launch ~send:(Eio.Stream.add events) in
  let bytes = Buffer.create 512 in
  let rec next () =
    match Eio.Stream.take events with
    | T.Ready ->
      offer (T.Input "python3 -IS -c 'import time; print(open(\"files/probe.txt\").read(), flush=True); time.sleep(60)'\r");
      next ()
    | Written -> next ()
    | Ping -> offer T.Pong; next ()
    | Output chunk ->
      Buffer.add_string bytes chunk;
      (* The shell puts its own control codes on the row of the first output. *)
      if String_util.contains_substring (Buffer.contents bytes) edited then
        (* Browser closes before acknowledging the last output. *)
        offer T.Disconnect
      else offer (T.Control {|{"type":"ack"}|});
      next ()
    | Closed Disconnected -> report "terminal saw the Keeper edit and cancelled an active SSH channel"
    | Closed (Finished | Denied | Changed | Protocol | Stalled | Time_limit | Unavailable) ->
      failwith "terminal did not stay connected through the Keeper file read"
  in
  Eio.Time.with_timeout_exn clock 15. (fun () ->
    offer (T.Control (Yojson.Safe.to_string (`Assoc [
      "type", `String "open"; "worker", `String target.worker; "keeper", `String keeper_name;
      "revision", `String target.revision; "generation", `String generation; "confirmed", `Bool true])));
    next ())
;;

type stage = Leave_guest | Recover | Network of Network.tap option

let sweep ~base_path =
  let command_available = String.equal (Keeper_microvm_backend.cli_name backend) in
  let results =
    Turn.sweep_abandoned_microvm_guests ~base_path ~command_available ~timeout_sec
      ~is_pid_alive:Keeper_sandbox_runtime.pid_alive
      ~run_argv:(fun ~timeout_sec argv -> Process_eio.run_argv_with_status ~timeout_sec argv)
  in
  match List.assoc_opt backend results with
  | Some { removed=[_]; failed=[] } -> ()
  | Some {failed=(_, detail) :: _; _} -> failwith ("guest cleanup: " ^ detail)
  | Some {failed=[]; removed=([] | _ :: _ :: _)} | None ->
    failwith "expected one orphaned Firecracker guest to be reclaimed"
;;

let exercise ~base_path ~fs ~net ~clock ~stage =
  let config = Workspace.default_config base_path in
  let meta = meta ~base_path in
  let images = Images.shipped_layouts ()
    |> Result.map_error Keeper_sandbox_image_catalog.load_error_to_string
    |> require "image layouts" in
  Keeper_microvm_shim_readiness.initialize ~fs ~base_path ~images
  |> Result.map_error Keeper_microvm_shim_readiness.error_message |> require "shim";
  let image = Images.for_keeper ~base_path meta
    |> Result.map (fun pinned -> pinned.Keeper_sandbox_image_catalog.reference) in
  let turn () = Turn.create ~config ~meta ~image ~network_mode:meta.network_mode () in
  let start runtime =
    Turn.microvm_remote_endpoint ~timeout_sec runtime |> require "start" in
  let stop = stop_guest ~config ~keeper_name in
  let remove = remove_disk ~base_path ~keeper_name in
  let cleanup () = stop (); require "remove work disk" (remove ()) in
  let attach () = Turn.microvm_attached_endpoint ~timeout_sec ~config ~meta () in
  let runtime = turn () in
  let host_path = Filename.concat (Turn.host_root runtime) "proof.bin" in
  let capture () =
    match Lane.capture_read_authority ~config ~meta () with
    | Ok (Some authority) -> authority
    | Ok None -> failwith "a guest cannot supply shared host access"
    | Error error -> failwith (Lane.unavailable_text error) in
  let read read_authority =
    Keeper_sandbox_read_backend.read_complete_file ~read_authority ~config ~meta
      ~host_path ~timeout_sec () in
  let exercise_guest () =
    expect "a new server attached to an unowned guest" (Result.is_error (attach ()));
    sweep ~base_path;
    expect "an attached read booted a guest" (Result.is_error (attach ()));
    check_inventory ~base_path ~running:None;
    let fresh = ref None in
    let first =
      Otel_spans.with_test_event_emitter ~enabled:true ~emit_event:(fun ~name:_ ~attrs:_ -> ())
        ~emit_attrs:(fun ~attrs ->
          match List.assoc_opt "masc.firecracker.fresh" attrs with
          | Some (`Bool value) -> fresh := Some value
          | Some _ | None -> ())
        (fun () -> start runtime)
    in
    expect "guest telemetry missed the cold boot after cleanup" (!fresh = Some true);
    check_inventory ~base_path ~running:(Some first);
    report "example Keeper TOML, fleet presence, size and vsock";
    let preserved, _ = command first ["cat"; "server-restart"] in
    expect "orphan cleanup removed the work disk" (preserved = "preserved");
    report "another process reclaimed the previous guest and preserved work";
    Remote.check_preflight first |> Result.map_error Remote.preflight_failure_text
    |> require "guest preflight";
    check_guest_release first;
    let out, err = command ~exit:17 first
        ["sh"; "-c"; "id -u; printf error >&2; exit 17"] in
    expect "guest uid or stderr changed"
      (String.trim out = string_of_int (Unix.getuid ()) && err = "error");
    report "guest identity, Landlock preflight, stderr and nonzero exit";
    let body = "keeper\000disk\255\n" in
    ignore (command ~stdin_content:body first
      ["sh"; "-ec"; "cat > proof.bin; printf alive > /tmp/first-boot"]);
    let original = capture () in
    expect "attached read returned different bytes" (require "read" (read original) = body);
    expect "guest write appeared on the host" (not (Sys.file_exists host_path));
    expect "live work volume removal succeeded" (Result.is_error (remove ()));
    report "framed stdin, binary Read and refusal to delete the live disk";
    interactive first;
    report "interactive stdin, stdout and terminal status";
    let next = start (turn ()) in
    expect "a second turn replaced the first guest" (Remote.same_endpoint first next);
    ignore (command next ["test"; "-f"; "/tmp/first-boot"]);
    check_closed_network next;
    report "warm adoption, only loopback up and no default route";
    let refuse_switch network_mode =
      let requested = { meta with network_mode } in
      let attempt = Turn.create ~config ~meta:requested ~image ~network_mode () in
      (match Turn.microvm_remote_endpoint ~timeout_sec attempt with
       | Ok _ -> failwith "unavailable network selection started a guest"
       | Error reason ->
         Printf.printf "Firecracker refused network %s (%s)\n%!"
           (Profile.network_mode_to_string network_mode) (String.trim reason));
      expect "failed network change attached the previous guest to the new settings"
        (Result.is_error (Turn.microvm_attached_endpoint ~timeout_sec ~config ~meta:requested ()));
      expect "network refusal replaced the running guest"
        (Remote.same_endpoint next (require "attach after refusal" (attach ())));
      expect "network refusal lost the original work file"
        (require "read after refusal" (read original) = body);
      ignore (command next ["test"; "-f"; "/tmp/first-boot"]);
      check_closed_network next
    in
    refuse_switch Profile.Network_policy;
    (* Supply a syntactically valid resolver. This fresh workspace has no
       TAP declaration, regardless of the runner's own resolver settings. *)
    Masc_test_deps.with_saved_value "MASC_KEEPER_MICROVM_DNS" "192.0.2.1"
      (fun () ->
        let dns = Turn.For_testing.microvm_boot_nameserver ~backend
            ~network_mode:Profile.Network_inherit |> require "resolve guest DNS" in
        expect "inherit did not resolve a nameserver" (Option.is_some dns);
        refuse_switch Profile.Network_inherit);
    report "policy without a listener and missing TAP refused, same closed guest and work bytes";
    (* Without its agent the VM is ended unsaved, so only the save at the end
       of the command can keep this file. *)
    ignore (command next ["sh"; "-ec"; "printf saved > last-write"]);
    disconnect_agent next;
    let recovered = start (turn ()) in
    expect "the unresponsive agent was adopted" (not (Remote.same_endpoint recovered next));
    expect "a stale turn attached to the new generation"
      (Result.is_error (Turn.microvm_remote_endpoint ~timeout_sec runtime));
    expect "recovery lost the work disk" (require "read after recovery" (read (capture ())) = body);
    report "lost vsock, live VMM recovery, refusal of the old turn";
    let last, _ = command recovered ["cat"; "last-write"] in
    expect "a finished command's file was lost with its VM" (last = "saved");
    report "a finished command's file outlived a VM that was ended unsaved";
    (* A planned stop also keeps what a program writes after its command. The
       command waits until the program has its own session, because the shim
       kills a finished command's process group. Nothing runs in the guest
       between the write and the stop: another command would save the file. *)
    ignore (command recovered
      ["sh"; "-ec"; "printf alive > /tmp/first-boot; \
                     setsid sh -c 'touch /tmp/detached; sleep 1; printf later > left-behind' \
                       </dev/null >/dev/null 2>&1 & \
                     while [ ! -e /tmp/detached ]; do sleep 0.05; done"]);
    let before_stop = capture () in
    Eio.Time.sleep clock 3.;
    stop ();
    check_inventory ~base_path ~running:None;
    expect "read restarted a stopped guest" (Result.is_error (attach ()));
    let restarted = start (turn ()) in
    expect "a stopped generation was reused" (not (Remote.same_endpoint recovered restarted));
    expect "a stale read authority crossed boots" (Result.is_error (read original) && Result.is_error (read before_stop));
    ignore (command ~exit:1 restarted ["test"; "-f"; "/tmp/first-boot"]);
    expect "work data was lost at restart" (require "read after reboot" (read (capture ())) = body);
    let later, _ = command restarted ["cat"; "left-behind"] in
    expect "a planned stop lost what a program left behind had written" (later = "later");
    check_closed_network restarted;
    report "new boot, loopback only, stale route refusal, empty scratch and retained work bytes";
    tools ~visit:Local_guest ~pool_state:None ~config ~meta ()
  in
  let run () = match stage with
    | Leave_guest ->
      let guest = start runtime in
      ignore (command guest ["sh"; "-ec"; "printf preserved > server-restart"]);
      report "first process booted a guest and wrote the work disk"
    | Recover -> exercise_guest (); cleanup (); report "guest and work disk teardown"
    | Network tap ->
      Network.exercise ~net ~clock ~config ~meta ~image ~stop tap;
      cleanup ();
      report "network guest and work disk teardown"
  in
  match run () with
   | () -> ()
   | exception cause ->
     let backtrace = Printexc.get_raw_backtrace () in
     (try cleanup () with Failure reason -> prerr_endline ("cleanup: " ^ reason));
     Printexc.raise_with_backtrace cause backtrace

let () =
  let base_path, stage = match Array.to_list Sys.argv with
    | [_; base; "workspace-write"] -> base, `Workspace (First_ssh, None)
    | [_; base; "workspace-resume"] -> base, `Workspace (Resumed_ssh, None)
    | [_; base; "workspace-write"; state] -> base, `Workspace (First_ssh, Some state)
    | [_; base; "workspace-resume"; state] -> base, `Workspace (Resumed_ssh, Some state)
    | [_; base; "workspace-terminal"; generation] -> base, `Terminal generation
    | [_; base; "workspace-handoff"] -> base, `Handoff
    | [_; base; "leave-guest"] -> base, `Host Leave_guest
    | [_; base; "recover"] -> base, `Host Recover
    | [_; base; "network"] -> base, `Host (Network None)
    | [_; base; "network"; gateway; address] ->
      base, `Host (Network (Some { Network.gateway; address }))
    | _ -> failwith "expected a disposable Firecracker test workspace"
  in
  let base_path = Unix.realpath base_path in
  let disposable = Filename.concat base_path ".firecracker-smoke" in
  expect "this test requires a fresh, disposable workspace"
    (In_channel.with_open_text disposable In_channel.input_line = Some base_path);
  Unix.unlink disposable;
  Masc_test_deps.adopt_workspace base_path;
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let fs = Eio.Stdenv.fs env in
  Fs_compat.set_fs fs;
  Process_eio.init ~cwd_default:Eio.Path.(fs / base_path)
    ~proc_mgr:(Eio.Stdenv.process_mgr env) ~clock:(Eio.Stdenv.clock env);
  let net = Eio.Stdenv.net env and clock = Eio.Stdenv.clock env in
  Eio_context.with_test_env ~net ~clock
    ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw (fun () ->
      Masc_test_deps.with_server_eio_ready (fun () ->
        match stage with
        | `Host stage -> exercise ~base_path ~fs ~net ~clock ~stage
        | `Terminal generation -> disconnect_terminal ~sw ~clock ~base_path ~generation
        | `Handoff ->
          Ssh_stand_in.as_server ~sw (fun () ->
            let config = Workspace.default_config base_path in
            let under_pressure () = Eio.Flow.read_exact (Eio.Stdenv.stdin env) (Cstruct.create 1) in
            tools ~under_pressure ~visit:Resumed_ssh ~pool_state:None ~config
              ~meta:(declared_keeper ~base_path) ())
        | `Workspace (visit, pool_state) ->
          Ssh_stand_in.as_server ~sw (fun () ->
            let config = Workspace.default_config base_path in
            tools ~visit ~pool_state ~config ~meta:(declared_keeper ~base_path) ())))
