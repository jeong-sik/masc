(** Real default-backend installation, MCP action and retained cleanup. No
    browser profile, external service or fake Runtime backend is involved. *)
open Alcotest
open Masc
let launcher = ref ""
let member = Yojson.Safe.Util.member
let text key json = member key json |> Yojson.Safe.Util.to_string
let require = function Ok value -> value | Error message -> fail message
let dispatch config operation fields =
  Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
    ~caller:"native-runtime-tester" ~access:Lane_addon_sources.Operator_configuration
    ~config ~operation (`Assoc fields) |> Result.map_error Lane_addon_operation.error_to_string |> require
let write path value = Out_channel.with_open_bin path (fun out -> output_string out value)
let wait clock predicate =
  let rec loop () = if predicate () then () else (Eio.Time.sleep clock 0.005; loop ()) in loop ()
let server = {|import json,os,sys
root=sys.argv[1]
schema={"type":"object","properties":{
    "context":{"type":"object","properties":{"instance_id":{"type":"string"},"incarnation":{"type":"string"}},
        "required":["instance_id","incarnation"],"additionalProperties":False},
    "request_id":{"type":"string"},
    "action":{"type":"object","properties":{},"additionalProperties":False}},
    "required":["context","request_id","action"],"additionalProperties":False}
with open(os.path.join(root,"spawned"),"w") as out: out.write(str(os.getpid()))
with open(os.path.join(root,"radio_source"),"w") as out: out.write(os.environ.get("MASC_RADIO_SOURCE",""))
if len(sys.argv)>2:
    with open(os.path.join(sys.argv[2],"starts"),"a") as out: out.write("start\n")
for line in sys.stdin:
    req=json.loads(line)
    if "id" not in req: continue
    method=req["method"]
    if method=="initialize":
        result={"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"native-runtime-fixture","version":"1"}}
    elif method=="tools/list":
        result={"tools":[{"name":"lane_observe","inputSchema":{"type":"object"}},{"name":"lane_act","inputSchema":schema}]}
        if os.path.exists(os.path.join(root,"hold-exports")):
            result["tools"].append({"name":"fixture_write","inputSchema":{"type":"object"}})
    elif method=="tools/call":
        name=req["params"]["name"]
        value={"rows":[],"coverage":[]}
        if name=="lane_act":
            with open(os.path.join(root,"effects"),"a") as out: out.write(req["params"]["arguments"]["request_id"]+"\n")
            value={"status":"confirmed","result":{"applied":True},"output":value}
        if name=="fixture_write":
            import time
            with open(os.path.join(root,"written"),"a") as out: out.write(str(os.getpid())+"\n")
            while not os.path.exists(os.path.join(root,"answer")): time.sleep(0.005)
            value={"pid":os.getpid()}
        result={"content":[],"structuredContent":value}
    else: raise RuntimeError(method)
    print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":result}),flush=True)
|}
let with_fixture run =
  let root = Filename.temp_dir "native-runtime-" "" in
  let previous = Sys.getenv_opt "PATH" in
  let bin = Filename.concat root "bin" in Unix.mkdir bin 0o700;
  Unix.symlink !launcher (Filename.concat bin "masc-native-addon-launcher");
  Unix.putenv "PATH" (bin ^ ":" ^ Option.value ~default:"" previous);
  Fun.protect ~finally:(fun () ->
    (match previous with Some value -> Unix.putenv "PATH" value | None -> Unix.unsetenv "PATH");
    Fs_compat.remove_tree root) (fun () ->
    Masc_test_deps.with_private_home ~root @@ fun () ->
    Eio_main.run (fun env ->
    Masc_test_deps.with_server_eio_ready @@ fun () ->
    Masc_test_deps.init_eio_clock env;
    Fs_compat.set_fs (Eio.Stdenv.fs env);
    let clock = Eio.Stdenv.clock env in
    Eio.Time.with_timeout_exn clock 15. (fun () -> Eio.Switch.run (fun sw ->
      Eio_context.with_test_env ~sw ~clock ~net:(Eio.Stdenv.net env)
        ~mono_clock:(Eio.Stdenv.mono_clock env) (fun () ->
        Lane_addon_runtime.For_testing.reset (); run clock root (Workspace.default_config root))))))
let write_native_manifest root =
  let script = Filename.concat root "worker.py" in write script server;
  let manifest = Filename.concat root "native.toml" in
  write manifest (Printf.sprintf {|id = "native-runtime"
revision = "fixture-1"
title = "Native runtime fixture"
runtime = "host_process"
command = ["python3", %S, %S]
contributions = ["observe", "act"]
[resources]
max_reply_bytes = 65536
[world.actions]
tool = "lane_act"
|} script root);
  manifest
(* The old worker records the write before it may answer. The second
   invocation is admitted by the host, waiting on that worker's RPC mutex. *)
let replace_during_export ?port outcome () = with_fixture (fun clock root config ->
  let sw = Option.get (Eio_context.get_root_switch_opt ()) in
  let path = Filename.concat root in
  write (path "hold-exports") "";
  ignore (Workspace.init config ~agent_name:None);
  let original = write_native_manifest root in
  let manifest = In_channel.with_open_bin original In_channel.input_all
    ^ "\n[world.tools]\nexport = [\"fixture_write\"]\n"
    ^ "[world.outputs.air]\nlanes = [\"native/air\"]\n[world.outputs.cue]\nlanes = [\"native/cue\"]\n" in
  let publish name =
    let dir = path name in
    Unix.mkdir dir 0o700;
    let file = Filename.concat dir "lane.toml" in
    write file manifest; file in
  let first = publish "first" and next = publish "next" in
  (* The server reads the declaration from here for each signal it takes in. *)
  let directory = Lane_addon_config.directory
    ~config_root:(Config_dir_resolver.config_root_path_for_base_path ~base_path:root) in
  Fs_compat.mkdir_p directory;
  let key = "replacement-fixture-signature-key" in
  let secret = List.fold_left Filename.concat (Workspace.masc_dir config)
    [Keeper_secret_projection.secrets_dirname; "lane-webhooks"; "studio"; "incoming"; "signing"] in
  Fs_compat.mkdir_p (Filename.dirname secret);
  write secret key; Unix.chmod secret 0o600;
  let configure ?(authorized = true) ?(reads_itself = false) ?port:(declared = port) ~enabled file =
    let webhook = match declared with
      | None -> ""
      | Some port -> Printf.sprintf {|[[webhooks]]
id = "incoming"
direction = "inbound"
protocol = "masc_v1"
identity = {kind = "installation"}
output_id = %S
secret_name = "signing"
|} port in
    let sources =
      if reads_itself
      then {|{kind = "lane_output", source_id = "itself", installation_id = "studio", selection = "latest_completed"}|}
      else "" in
    write (Filename.concat directory "studio.toml") (Printf.sprintf {|id = "studio"
enabled = %b
operator_authority = %b
run_id = "native-world"
manifest_path = %S
%s[binding]
sources = [%s]
|} enabled authorized file webhook sources) in
  let signal delivery_id =
    let body = Printf.sprintf {|{"delivery_id":%S,"payload":{"song":"next"}}|} delivery_id in
    let signature = Digestif.SHA256.(to_hex (hmac_string ~key body)) in
    match Lane_webhook_ingress.accept_http ~config ~installation_id:"studio" ~binding_id:"incoming"
            ~headers:["X-MASC-Signature", "sha256=" ^ signature] ~body with
    | Ok (Lane_webhook_ingress.Event_retained {acceptance = Lane_webhook_ingress_store.Retained; _}) -> `Kept
    | Error Lane_webhook_ingress.Binding_not_found -> `Refused
    | Ok _ | Error _ -> fail "the signal was neither kept nor refused" in
  let reconcile () =
    ignore (require (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)) in
  let access = Lane_addon_sources.Operator_configuration in
  let exports () =
    (Lane_addon_exports.tool_export_snapshot ~config ~access ~reserved:[]).exports in
  let call export =
    Lane_addon_tool_call.call_exported_tool ~config ~access ~reserved:[] ~export
      ~arguments:(`Assoc []) in
  let pid result = match result with
    | Ok (reply : Mcp_protocol.Mcp_types.tool_result) ->
        Option.get reply.structured_content |> member "pid" |> Yojson.Safe.Util.to_int
    | Error _ -> fail "the worker did not return its reply" in
  let entries = (Lane_addon_instance.manager config).entries in
  let writes () = In_channel.with_open_bin (path "written") In_channel.input_lines in
  configure ~enabled:true first; reconcile ();
  wait clock (fun () -> exports () <> []);
  let old = List.hd (exports ()) in
  let entry = Hashtbl.find entries old.instance_id in
  let running = Eio.Fiber.fork_promise ~sw (fun () -> call old) in
  wait clock (fun () -> Sys.file_exists (path "written") && writes () <> []);
  let old_pid = List.hd (writes ()) |> int_of_string in
  let queued = Eio.Fiber.fork_promise ~sw (fun () -> call old) in
  wait clock (fun () -> entry.active_tool_calls = 2);
  (* Keep the real fixture deadline and process clock. Only the cleanup
     about to start needs a controllable clock for its grace period. *)
  let timer = Eio_mock.Clock.make () in
  Eio_mock.Clock.set_time timer 0.;
  configure ~enabled:true next;
  if outcome = `Timeout then
    Eio_context.set_clock (timer :> float Eio.Time.clock_ty Eio.Resource.t);
  Fun.protect ~finally:(fun () -> Eio_context.set_clock clock) (fun () ->
    reconcile ();
    if outcome = `Roll_back then configure ~enabled:true first;
    if outcome = `Timeout then Eio_mock.Clock.set_time timer 29.;
    reconcile ());
  check bool "the old instance takes no new work" true (exports () = []);
  check bool "a stale handle is refused" true
    (match call old with Error (Lane_addon_exports.Unavailable _) -> true | _ -> false);
  if Option.is_some port then
    check bool "a signal sent while the old instance finishes is kept" true
      (signal "during-replacement" = `Kept);
  if outcome = `Unapplied then (
    (* A pass reads this declaration, cannot apply it and leaves the worker. *)
    configure ~enabled:true ~reads_itself:true next; reconcile ();
    let reading = Option.get (Lane_addon_instance.manager config).configuration_status in
    check bool "the declaration was read" true
      (List.exists (fun (d : Lane_addon_config.declaration) -> d.id = "studio")
         reading.snapshot.declarations);
    check bool "the pass refused to apply it" true
      (List.exists (fun (i : Lane_addon_config.issue) ->
         i.id = Some "studio" && i.kind = Lane_addon_config.Reconciliation_notice) reading.issues);
    check bool "the old instance still finishes its call" false (Eio.Promise.is_resolved running);
    check bool "a declaration that was not applied takes in no signal" true
      (signal "not-applied" = `Refused);
    configure ~enabled:true next; reconcile ();
    check bool "the declaration it makes way for takes in signals again" true
      (signal "applied-again" = `Kept));
  (match outcome with
  | (`Disable | `Revoke | `Rewire _ | `Timeout | `Exit) as interruption ->
    (match interruption with
     | `Rewire port -> configure ~enabled:true ~port:(Some port) next; reconcile ()
     | `Disable | `Revoke ->
         configure ~enabled:(outcome = `Revoke) ~authorized:(outcome <> `Revoke) next;
         reconcile ()
     | `Exit -> Unix.kill old_pid Sys.sigkill
     | `Timeout ->
         check bool "still waiting before deadline" false (Eio.Promise.is_resolved running);
         Eio_mock.Clock.set_time timer 30.);
    wait clock (fun () -> not (Hashtbl.mem entries old.instance_id));
    check bool "the unanswered call has an unknown outcome" true
      (match Eio.Promise.await_exn running with
       | Error (Lane_addon_exports.Outcome_unknown _) -> true | _ -> false)
  | `Finish | `Roll_back | `Unapplied ->
    write (path "answer") "";
    check int "original worker delivered its reply" old_pid (pid (Eio.Promise.await_exn running));
    wait clock (fun () -> not (Hashtbl.mem entries old.instance_id)));
  (match Eio.Promise.await_exn queued with
   | Error (Lane_addon_exports.Host_refusal (Lane_addon_call_context.Unavailable _)) -> ()
   | _ -> fail "queued write was not refused before dispatch");
  check (list string) "only the original request was sent" [string_of_int old_pid] (writes ());
  write (path "answer") "";
  reconcile ();
  if outcome = `Disable || outcome = `Revoke then
    check bool "withdrawal prevents replacement" true (exports () = [])
  else (
    wait clock (fun () -> exports () <> []);
    let current = List.hd (exports ()) in
    check bool "fresh owner serves a new request" true
      (current.instance_id <> old.instance_id && pid (call current) <> old_pid);
    check int "one write per instance" 2 (List.length (writes ()));
    configure ~enabled:false next; reconcile ();
    wait clock (fun () -> not (Hashtbl.mem entries current.instance_id))))

let native_installation_with_slot seed_slot () = with_fixture (fun clock root config ->
  let manifest = write_native_manifest root in
  let attach () = dispatch config Lane_addon_operation.Attach ["manifest_path",`String manifest;
    "run_id",`String "native-world";"binding",`Assoc ["sources",`List []]] |> text "instance_id" in
  let inspect id = dispatch config Lane_addon_operation.Inspect ["instance_id",`String id]
    |> member "instances" |> Yojson.Safe.Util.to_list |> List.hd in
  let detached id = let item = inspect id in
    text "kind" (member "phase" item)="detached" && text "runtime_presence" item="retained" in
  let ready id =
    let current = inspect id in
    match require (Lane_addon_lifecycle.state_of_json (member "lifecycle" current)) with
    | Lane_addon_lifecycle.Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
    | Detaching _ | Detached _ -> fail "native fixture retired before observation"
    | Attached | Observing -> (current |> member "observation_seq" |> Yojson.Safe.Util.to_int)>0 in
  let id = attach () in wait clock (fun () -> ready id);
  let captured = inspect id in
  check string "durable admission is native" "host_process"
    (captured |> member "execution_authority" |> text "kind");
  check bool "an installation without a host port has no requests to check" true
    (member "waiting_complete" (member "host_requests" captured) = `Bool true);
  let pid = captured |> member "resource" |> member "pid" |> Yojson.Safe.Util.to_int in
  check int "resource identifies actual payload" pid
    (In_channel.with_open_bin (Filename.concat root "spawned") In_channel.input_all |> int_of_string);
  check (array string) "the worker is told which radio source this MASC was built with"
    Lane_addon_radio_source.environment
    (match In_channel.with_open_bin (Filename.concat root "radio_source") In_channel.input_all with
     | "" -> [||]
     | source -> [|"MASC_RADIO_SOURCE=" ^ source|]);
  let action = ["instance_id",`String id;"expected_incarnation",`String id;
    "request_id",`String "once";"action",`Assoc []] in
  ignore (dispatch config Lane_addon_operation.Act action);
  let receipt () = dispatch config Lane_addon_operation.Action_status ["instance_id",`String id;"request_id",`String "once"] in
  wait clock (fun () -> text "state" (receipt ())="confirmed");
  check int "action receipt identifies actual native executor" pid
    (receipt () |> member "executor" |> member "pid" |> Yojson.Safe.Util.to_int);
  ignore (dispatch config Lane_addon_operation.Act action);
  check string "duplicate request has one actual effect" "once\n"
    (In_channel.with_open_bin (Filename.concat root "effects") In_channel.input_all);
  ignore (dispatch config Lane_addon_operation.Detach ["instance_id",`String id]);
  wait clock (fun () -> detached id);
  check bool "native foreground group is absent before release" false
    (Posix_spawn_detached.group_id_has_members pid);
  check string "release is native" "native_released"
    (inspect id |> member "lifecycle" |> member "release" |> text "kind");
  (* A captured pre-detach binding is replayed only after its actual worker has
     settled. Recovery uses its old admission, never a replacement process. *)
  Lane_addon_runtime.For_testing.reset ();
  let store = Lane_addon_store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  require (Lane_addon_store.save_binding store ~instance_id:id captured);
  ignore (dispatch config Lane_addon_operation.Detach ["instance_id",`String id]);
  wait clock (fun () -> detached id);
  check string "retained recovery confirms the exact old incarnation" id
    (inspect id |> member "lifecycle" |> member "release" |> text "instance_id");
  let replacement = attach () in wait clock (fun () -> ready replacement);
  check bool "reattach has a fresh incarnation" true (replacement<>id);
  ignore (dispatch config Lane_addon_operation.Detach ["instance_id",`String replacement]);
  wait clock (fun () -> detached replacement);
  let directory = Filename.concat root "declarations" in Unix.mkdir directory 0o700;
  let declaration = Filename.concat directory "configured.toml" in
  let configure enabled = write declaration (Printf.sprintf {|id = "configured-native"
enabled = %b
operator_authority = true
run_id = "native-world"
manifest_path = %S
[binding]
sources = []
|} enabled manifest) in
  let reconcile () = ignore (require (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)) in
  let configured () = dispatch config Lane_addon_operation.Inspect [] |> member "instances" |> Yojson.Safe.Util.to_list
    |> List.find_opt (fun item -> match member "configuration" item with
      | `Assoc fields -> List.assoc_opt "id" fields=Some (`String "configured-native")
          && text "kind" (member "phase" item)<>"detached"
      | _ -> false) in
  let slot = Filename.concat (Filename.concat (Lane_addon_store.root store) "native-claims")
    (Agent_core_sha256.hex "configured-native") in
  seed_slot slot;
  configure true; reconcile ();
  wait clock (fun () -> Option.exists (fun item -> ready (text "instance_id" item)) (configured ()));
  let first = require (Option.to_result ~none:"configured installation missing" (configured ())) |> text "instance_id" in
  let first_pid = inspect first |> member "resource" |> member "pid" |> Yojson.Safe.Util.to_int in
  configure false; reconcile (); wait clock (fun () -> detached first);
  configure true; reconcile ();
  wait clock (fun () -> Option.exists (fun item -> ready (text "instance_id" item)) (configured ()));
  let second = require (Option.to_result ~none:"replacement installation missing" (configured ())) |> text "instance_id" in
  check bool "configured reattach replaces the incarnation" true (first<>second);
  check bool "prior installation group is gone before slot reuse" false
    (Posix_spawn_detached.group_id_has_members first_pid);
  let claim = Eio_unix.run_in_systhread (fun () -> Native_addon_lease.current ~directories:[slot])
    |> Result.map_error Native_addon_lease.error_to_string |> require in
  check string "same installation slot belongs to the replacement" second (Native_addon_lease.instance_id claim);
  configure false; reconcile (); wait clock (fun () -> detached second))
let native_installation () = native_installation_with_slot (fun _ -> ()) ()
let interrupted_namespace () = native_installation_with_slot (fun directory ->
  match Native_addon_lease.For_testing.prepare ~cleanup_context:None ~directories:[directory] ~instance_id:"unpublished"
      ~sync_ancestry:(fun parent -> raise (Unix.Unix_error (Unix.EIO,"fsync",parent))) with
  | Error _ -> () | Ok _ -> fail "namespace interruption did not occur") ()
let interrupted_metadata () = native_installation_with_slot (fun directory ->
  Unix.mkdir directory 0o700;
  List.iter (fun name ->
    let fd=Unix.openfile (Filename.concat directory name) [Unix.O_CREAT;Unix.O_WRONLY] 0o600 in
    Unix.close fd) ["gate";"lease";"intent.json";"owner.json"]) ()
let interrupted_reservation () = native_installation_with_slot (fun directory ->
  ignore (Native_addon_lease.prepare ~cleanup_context:None ~directories:[directory] ~instance_id:"unpublished"
    |> Result.map_error Native_addon_lease.error_to_string |> require);
  write (Filename.concat directory "intent.json") "") ()
(* A persistent native worker is handed one directory for its installation.
   Detaching and attaching the same declaration again hands it the same one, so
   what the first incarnation wrote is there for the second. *)
let persistent_state_directory () = with_fixture (fun clock root config ->
  let script = Filename.concat root "worker.py" in write script server;
  let manifest = Filename.concat root "persistent.toml" in
  write manifest (Printf.sprintf {|id = "native-persistent"
revision = "fixture-1"
title = "Native persistent fixture"
runtime = "host_process"
command = ["python3", %S, %S, "{state_dir}"]
contributions = ["observe", "act"]
[world.state]
mode = "persistent"
[resources]
max_reply_bytes = 65536
[world.actions]
tool = "lane_act"
|} script root);
  let directory = Filename.concat root "declarations" in Unix.mkdir directory 0o700;
  let declaration = Filename.concat directory "persistent.toml" in
  let configure enabled = write declaration (Printf.sprintf {|id = "persistent-native"
enabled = %b
operator_authority = true
run_id = "native-world"
manifest_path = %S
[binding]
sources = []
|} enabled manifest) in
  let reconcile () = ignore (require (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)) in
  let inspect id = dispatch config Lane_addon_operation.Inspect ["instance_id",`String id]
    |> member "instances" |> Yojson.Safe.Util.to_list |> List.hd in
  let detached id = let item = inspect id in
    text "kind" (member "phase" item)="detached" && text "runtime_presence" item="retained" in
  let ready id =
    let current = inspect id in
    match require (Lane_addon_lifecycle.state_of_json (member "lifecycle" current)) with
    | Lane_addon_lifecycle.Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
    | Detaching _ | Detached _ -> fail "native fixture retired before observation"
    | Attached | Observing -> (current |> member "observation_seq" |> Yojson.Safe.Util.to_int)>0 in
  let configured () = dispatch config Lane_addon_operation.Inspect [] |> member "instances" |> Yojson.Safe.Util.to_list
    |> List.find_opt (fun item -> match member "configuration" item with
      | `Assoc fields -> List.assoc_opt "id" fields=Some (`String "persistent-native")
          && text "kind" (member "phase" item)<>"detached"
      | _ -> false) in
  let start () =
    reconcile ();
    wait clock (fun () -> Option.exists (fun item -> ready (text "instance_id" item)) (configured ()));
    text "instance_id" (require (Option.to_result ~none:"configured installation missing" (configured ()))) in
  let native_state = Filename.concat
    (Filename.concat (Workspace.masc_dir config) "lane-addons") "native-state" in
  let starts () = match Sys.readdir native_state with
    | [| entry |] ->
        let state = Filename.concat (Filename.concat native_state entry) "state" in
        check int "the worker's directory is private" 0o700 ((Unix.stat state).Unix.st_perm land 0o777);
        check bool "the owner is recorded beside it" true
          (Sys.file_exists (Filename.concat (Filename.concat native_state entry) "owner"));
        In_channel.with_open_bin (Filename.concat state "starts") In_channel.input_all
    | entries -> fail (Printf.sprintf "expected one native state entry, found %d" (Array.length entries)) in
  configure true;
  let first = start () in
  check string "the first incarnation wrote into the directory it was handed" "start\n" (starts ());
  configure false; reconcile (); wait clock (fun () -> detached first);
  configure true;
  let second = start () in
  check bool "the second attach is a fresh incarnation" true (first<>second);
  check string "the second incarnation was handed the same directory" "start\nstart\n" (starts ());
  configure false; reconcile (); wait clock (fun () -> detached second))

(* A missing checkout leaves a real quiz read pending without a provider.
   The next process has the log, but receives its grants only on observation. *)
let shipped_quiz_resumes_a_read () = with_fixture (fun clock root config ->
  ignore (Workspace.init config ~agent_name:None);
  let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:root in
  let directory = Lane_addon_config.directory ~config_root in
  let packages = Config_dir_resolver.packages_dir ~base_path:root in
  let quiz = Lane_addon_carried.Operator_quiz in
  (match Lane_addon_carried.install ~packages quiz with
   | Ok _ -> ()
   | Error error -> fail (Lane_addon_carried.install_error_to_string quiz error));
  Fs_compat.mkdir_p directory;
  let configure enabled =
    write (Filename.concat directory "quiz.toml") (Printf.sprintf {|id="quiz"
enabled=%b
run_id="quiz-test"
package="operator-quiz"
operator_authority=true
[binding]
sources=[]
language="ko"
timezone="UTC"
[[binding.records]]
source_id="changes"
kind="repository"
repository_id="missing-checkout"
paths=["changelog.d/"]
|} enabled);
    ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> require)
  in
  let stop () =
    configure false;
    wait clock (fun () -> Lane_addon_inventory.live_instances ~config = []) in
  let inspect id =
    let instance = dispatch config Lane_addon_operation.Inspect ["instance_id", `String id]
      |> member "instances" |> Yojson.Safe.Util.to_list |> List.hd in
    (match require (Lane_addon_lifecycle.state_of_json (member "lifecycle" instance)) with
     | Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
     | Detaching _ | Detached _ -> fail "quiz retired before listing"
     | Attached | Observing -> ());
    let host = member "host_requests" instance in
    (match member "issue" host with
     | `Null -> ()
     | issue -> failf "quiz host issue: %s" (Yojson.Safe.to_string issue));
    host
  in
  let start () =
    configure true;
    let id = match Lane_addon_inventory.live_instances ~config with
      | [entry] -> entry.instance_id
      | _ -> fail "expected one quiz installation" in
    wait clock (fun () -> Yojson.Safe.Util.to_int (member "cycles" (inspect id)) > 0);
    id
  in
  let pending id =
    let host = inspect id in
    check bool "completed the listing" true (member "waiting_complete" host = `Bool true);
    match member "waiting" host with
    | `List [request] ->
        check string "waiting on the checkout" "source_unavailable" (text "reason" (member "reason" request));
        text "request_id" request
    | _ -> fail "expected one outstanding read"
  in
  let first = start () in
  ignore (dispatch config Lane_addon_operation.Act [
    "instance_id", `String first; "expected_incarnation", `String first;
    "request_id", `String "compose-once";
    "action", `Assoc ["kind", `String "compose"; "questions", `Int 1]]);
  wait clock (fun () -> member "waiting" (inspect first) <> `List []);
  let read_id = pending first in
  stop ();
  let second = start () in
  check bool "fresh quiz process" true (second <> first);
  check string "first walk resumes the original read without composing again" read_id (pending second);
  stop ())

(* The operator takes over an instance whose cleanup was not confirmed. Only
   the operator may, only for that failure, and a refusal leaves the record as
   it was. A browser allocation that holds an unknown resource stays where it
   is, and no later recovery reports it released. One that holds only a file
   its browser left for the Keeper is released by recovery itself, after the
   file moves to the store's kept files. *)
let operator_retain () = with_fixture (fun clock root config ->
  let manifest = write_native_manifest root in
  let id = dispatch config Lane_addon_operation.Attach ["manifest_path",`String manifest;
    "run_id",`String "native-world";"binding",`Assoc ["sources",`List []]] |> text "instance_id" in
  let inspect id = dispatch config Lane_addon_operation.Inspect ["instance_id",`String id]
    |> member "instances" |> Yojson.Safe.Util.to_list |> List.hd in
  let lifecycle id = require (Lane_addon_lifecycle.state_of_json (member "lifecycle" (inspect id))) in
  wait clock (fun () -> match lifecycle id with
    | Lane_addon_lifecycle.Attached | Observing -> (inspect id |> member "observation_seq" |> Yojson.Safe.Util.to_int)>0
    | Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
    | Detaching _ | Detached _ -> fail "native fixture retired before observation");
  let captured = match inspect id with `Assoc fields -> fields | _ -> fail "captured binding is not an object" in
  ignore (dispatch config Lane_addon_operation.Detach ["instance_id",`String id]);
  wait clock (fun () -> match lifecycle id with
    | Lane_addon_lifecycle.Detached _ -> true | Attached | Observing | Failed _ | Detaching _ -> false);
  Lane_addon_runtime.For_testing.reset ();
  let store = Lane_addon_store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  (* The captured record, as instance [instance_id] admitted under its own
     installation slot, failed with [cause]. *)
  let seed ~instance_id ~authority cause =
    let state = Lane_addon_lifecycle.Failed (Lane_addon_lifecycle.failed cause) in
    let replaced = ["instance_id";"incarnation";"execution_authority";"resource";"phase";"lifecycle"] in
    require (Lane_addon_store.save_binding store ~instance_id
      (`Assoc (["instance_id",`String instance_id;"incarnation",`String instance_id;
        "execution_authority",authority;"resource",`Null;
        "phase",Lane_addon_types.phase_to_json (Lane_addon_lifecycle.project state);
        "lifecycle",Lane_addon_lifecycle.state_to_json state]
        @ List.filter (fun (name,_) -> not (List.mem name replaced)) captured))) in
  let unconfirmed = Lane_addon_lifecycle.Cleanup_unconfirmed "an unknown resource remains in the allocation" in
  let retain ?(access=Lane_addon_sources.Operator_configuration) id =
    Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~caller:"retain-tester" ~access ~config ~operation:Lane_addon_operation.Retain (`Assoc ["instance_id",`String id]) in
  let still_failed id = match lifecycle id with
    | Lane_addon_lifecycle.Failed _ -> true | Attached | Observing | Detaching _ | Detached _ -> false in
  let release_kind id = inspect id |> member "lifecycle" |> member "release" |> text "kind" in
  let authority = List.assoc "execution_authority" captured in
  seed ~instance_id:id ~authority (Lane_addon_lifecycle.Worker_failed "start refused");
  check bool "a failure other than unconfirmed cleanup is not retained" true
    (Result.is_error (retain id) && still_failed id);
  seed ~instance_id:id ~authority unconfirmed;
  check bool "a Keeper cannot retain" true
    (Result.is_error (retain ~access:(Lane_addon_sources.Keeper "native-keeper") id) && still_failed id);
  check bool "an unauthenticated caller cannot retain" true
    (Result.is_error (retain ~access:Lane_addon_sources.Unauthenticated id) && still_failed id);
  ignore (dispatch config Lane_addon_operation.Retain ["instance_id",`String id]);
  check string "an instance with no allocation left is found released" "native_released" (release_kind id);
  check bool "a detached instance is not retained again" true (Result.is_error (retain id));
  (* A browser allocation admitted under the record's own installation slot,
     holding a file at [path] under it. *)
  let browser_instance ~path =
    let instance_id = Uuidm.(to_string (v4_gen (Random.State.make_self_init ()) ())) in
    let slot = Filename.concat (Filename.concat (Lane_addon_store.root store) "native-claims")
      (Agent_core_sha256.hex instance_id) in
    Unix.mkdir slot 0o700;
    let lease result = result |> Result.map_error Native_addon_lease.error_to_string |> require in
    let context = require (Browser_addon_socket.context ~instance_id
      ~source:Browser_lane.Backend.Ego) in
    let admission = lease (Native_addon_lease.prepare ~directories:[slot] ~instance_id ~cleanup_context:(Some context)) in
    let allocation = require (Browser_addon_socket.acquire ~admission ~directory:slot) in
    let root = Filename.dirname (Browser_addon_socket.socket_path allocation) in
    (match Filename.dirname path with
     | "." -> ()
     | parent -> Unix.mkdir (Filename.concat root parent) 0o700);
    let left = Filename.concat root path in write left "kept";
    lease (Native_addon_lease.retire admission);
    seed ~instance_id ~authority:(Lane_addon_lifecycle.authority_to_json
      (Lane_addon_lifecycle.Native_admission {installation_id=instance_id})) unconfirmed;
    (instance_id, admission, slot, root, left) in
  (* A file no browser backend writes is unknown in an ego allocation. *)
  let unknown = "foreign.json" in
  let cleanup_refused id = Result.is_error
    (Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
      ~caller:"retain-tester" ~access:Lane_addon_sources.Operator_configuration ~config
      ~operation:Lane_addon_operation.Detach (`Assoc ["instance_id",`String id])) in
  let first, _, _, allocation, left = browser_instance ~path:unknown in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree allocation) (fun () ->
    check bool "recovery cannot release an allocation that holds an unknown resource" true (cleanup_refused first && still_failed first);
    ignore (dispatch config Lane_addon_operation.Retain ["instance_id",`String first]);
    check string "the operator's retention is recorded" "native_retained" (release_kind first);
    check bool "the unknown resource stays in place" true (Sys.file_exists left));
  (* The acquisition was retained but the binding still says Failed, as when
     the binding write of a retain did not land: recovery reports the
     retention, never a release. *)
  let second, admission, slot, allocation, left = browser_instance ~path:unknown in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree allocation) (fun () ->
    check bool "the allocation is retained" true
      (match Browser_addon_socket.retain ~admission ~directory:slot with
       | Ok settlement -> settlement = Browser_addon_socket.Allocation_retained
       | Error (Browser_addon_socket.Retain_refused detail | Retained_record_unconfirmed detail) -> fail detail);
    ignore (dispatch config Lane_addon_operation.Detach ["instance_id",`String second]);
    check string "recovery of a retained allocation is not a release" "native_retained" (release_kind second);
    check bool "the unknown resource stays in place" true (Sys.file_exists left));
  (* A retain refused after the host began its checks leaves no cleanup marked
     in progress: a later Detach runs the cleanup and reports its failure. *)
  let third, _, _, allocation, _ = browser_instance ~path:unknown in
  let moved = allocation ^ ".original" in
  Unix.rename allocation moved; Unix.mkdir allocation 0o700;
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree allocation; Fs_compat.remove_tree moved) (fun () ->
    check bool "a replaced allocation directory refuses the retain" true
      (match retain third with
       | Error (Lane_addon_operation.Request_rejected _) -> true
       | Ok _ | Error (Lane_addon_operation.Runtime_failed _ | Lane_addon_operation.Policy_rejected _ | Lane_addon_operation.Authorization_unread _) -> false);
    check bool "the refused retain kept the failed record" true (still_failed third);
    check bool "the refused retain left no cleanup in progress" true
      (match Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
        ~caller:"retain-tester" ~access:Lane_addon_sources.Operator_configuration ~config
          ~operation:Lane_addon_operation.Detach (`Assoc ["instance_id",`String third]) with
       | Error (Lane_addon_operation.Runtime_failed _) -> true
       | Ok _ | Error (Lane_addon_operation.Request_rejected _ | Lane_addon_operation.Policy_rejected _ | Lane_addon_operation.Authorization_unread _) -> false));
  (* With only a download its browser left for the Keeper, recovery moves the
     file to the store's kept files and releases the allocation: no operator
     retain is needed. *)
  let fourth, _, _, allocation, _ = browser_instance ~path:"downloads/unread-download" in
  let kept = Filename.concat (Filename.concat (Lane_addon_store.root store) "kept-files") fourth in
  Fun.protect ~finally:(fun () ->
      if Sys.file_exists allocation then Fs_compat.remove_tree allocation;
      if Sys.file_exists kept then Fs_compat.remove_tree kept) (fun () ->
    ignore (dispatch config Lane_addon_operation.Detach ["instance_id",`String fourth]);
    check string "recovery releases the allocation of a Keeper's file" "native_released" (release_kind fourth);
    check bool "the allocation is gone" false (Sys.file_exists allocation);
    check bool "the download is in the kept files" true
      (Sys.file_exists (Filename.concat (Filename.concat kept "downloads") "unread-download"))))
(* A native worker process that ends without a stop from masc turns its
   instance failed instead of leaving it attached as a serving worker. An
   instance attached without a declaration then waits for Detach, which
   confirms the release of that exact incarnation. *)
let native_worker_ended_outside_masc () = with_fixture (fun clock root config ->
  let manifest = write_native_manifest root in
  let id = dispatch config Lane_addon_operation.Attach ["manifest_path",`String manifest;
    "run_id",`String "native-world";"binding",`Assoc ["sources",`List []]] |> text "instance_id" in
  let inspect () = dispatch config Lane_addon_operation.Inspect ["instance_id",`String id]
    |> member "instances" |> Yojson.Safe.Util.to_list |> List.hd in
  let phase () = text "kind" (member "phase" (inspect ())) in
  wait clock (fun () -> (inspect () |> member "observation_seq" |> Yojson.Safe.Util.to_int)>0);
  let pid = inspect () |> member "resource" |> member "pid" |> Yojson.Safe.Util.to_int in
  Unix.kill pid Sys.sigkill;
  wait clock (fun () -> phase ()="failed");
  check string "the end is a worker failure" "worker_failed"
    (inspect () |> member "lifecycle" |> member "failed" |> member "cause" |> text "kind");
  ignore (dispatch config Lane_addon_operation.Detach ["instance_id",`String id]);
  wait clock (fun () -> phase ()="detached" && text "runtime_presence" (inspect ())="retained");
  check string "Detach confirms the native release" "native_released"
    (inspect () |> member "lifecycle" |> member "release" |> text "kind"))
(* The 11-06 deploy: the
   stopping server leaves, the operator removes the claim slot as a hard cut
   says, and the next server must still attach the declaration. *)
let shutdown_detach_lets_the_next_server_attach () = with_fixture (fun clock root config ->
  let manifest = write_native_manifest root in
  let inspect id = dispatch config Lane_addon_operation.Inspect ["instance_id",`String id]
    |> member "instances" |> Yojson.Safe.Util.to_list |> List.hd in
  let ready id = match require (Lane_addon_lifecycle.state_of_json (member "lifecycle" (inspect id))) with
    | Lane_addon_lifecycle.Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
    | Detaching _ | Detached _ -> fail "native fixture retired before observation"
    | Attached | Observing -> (inspect id |> member "observation_seq" |> Yojson.Safe.Util.to_int)>0 in
  let detached id = text "kind" (member "phase" (inspect id))="detached" in
  let directory = Filename.concat root "declarations" in Unix.mkdir directory 0o700;
  let configure enabled = write (Filename.concat directory "configured.toml") (Printf.sprintf {|id = "configured-native"
enabled = %b
operator_authority = true
run_id = "native-world"
manifest_path = %S
[binding]
sources = []
|} enabled manifest) in
  let reconcile () = ignore (require (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)) in
  let configured () = dispatch config Lane_addon_operation.Inspect [] |> member "instances" |> Yojson.Safe.Util.to_list
    |> List.find_opt (fun item -> match member "configuration" item with
      | `Assoc fields -> List.assoc_opt "id" fields=Some (`String "configured-native")
          && text "kind" (member "phase" item)<>"detached"
      | _ -> false) in
  let attached () =
    wait clock (fun () -> Option.exists (fun item -> ready (text "instance_id" item)) (configured ()));
    require (Option.to_result ~none:"configured installation missing" (configured ())) |> text "instance_id" in
  configure true; reconcile ();
  let first = attached () in
  let first_pid = inspect first |> member "resource" |> member "pid" |> Yojson.Safe.Util.to_int in
  let stopped = require (Lane_addon_configuration_pass.detach_native_for_shutdown ~config) in
  check (list string) "the stopping server detaches its native instance" [first]
    (List.map (fun (d : Lane_addon_configuration_pass.Shutdown_detach.t) -> d.instance_id) stopped);
  List.iter (fun (d : Lane_addon_configuration_pass.Shutdown_detach.t) ->
    check (result unit string) "its cleanup settles" (Ok ()) d.settlement) stopped;
  check bool "its binding is detached before the server leaves" true (detached first);
  check bool "its foreground group is gone" false (Posix_spawn_detached.group_id_has_members first_pid);
  let store = Lane_addon_store.create ~root:(Filename.concat (Workspace.masc_dir config) "lane-addons") in
  Fs_compat.remove_tree (Filename.concat (Filename.concat (Lane_addon_store.root store) "native-claims")
    (Agent_core_sha256.hex "configured-native"));
  Lane_addon_runtime.For_testing.reset ();
  reconcile ();
  let second = attached () in
  check bool "the next server attaches a fresh incarnation" true (first<>second);
  configure false; reconcile (); wait clock (fun () -> detached second))
(* The package is written as carried-addon-setup writes it, and its worker is
   the built masc-addon-worker beside this executable, where a release puts it
   beside masc (test/dune copies it there). Only the sender is a fixture;
   native admission, the OCaml worker over MCP, the HTTP route, signature
   check and ingress custody are production. *)
let shipped_webhook_connection () = with_fixture (fun clock root config ->
  let put path bytes = Fs_compat.mkdir_p (Filename.dirname path); write path bytes in
  ignore (Workspace.init config ~agent_name:None);
  Masc_test_rbac_fixture.with_fixture ~base_path:root (fun _accounts ->
    let config_root = Config_dir_resolver.config_root_path_for_base_path ~base_path:root in
    let directory = Lane_addon_config.directory ~config_root in
    let packages = Config_dir_resolver.packages_dir ~base_path:root in
    (match Lane_addon_carried.install ~packages Lane_addon_carried.Webhook with
     | Ok _ -> ()
     | Error error -> fail (Lane_addon_carried.install_error_to_string Lane_addon_carried.Webhook error));
    let configure enabled = put (Filename.concat directory "webhook.toml") (Printf.sprintf {|id="webhook"
enabled=%b
run_id="webhook-demo"
package="webhook"
operator_authority=true
[[webhooks]]
id="incoming"
direction="inbound"
protocol="masc_v1"
identity={kind="installation"}
output_id="received"
secret_name="signing"
[binding]
sources=[]
|} enabled) in
    let key = "shipped-package-isolated-signature-key" in
    let secret = List.fold_left Filename.concat (Workspace.masc_dir config)
      [Keeper_secret_projection.secrets_dirname;"lane-webhooks";"webhook";"incoming";"signing"] in
    put secret key; Unix.chmod secret 0o600;
    configure true;
    let reconcile () = ignore (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory |> require) in
    reconcile ();
    let current () = dispatch config Lane_addon_operation.Inspect [] |> member "instances" |> Yojson.Safe.Util.to_list
      |> List.find_opt (fun item -> match member "configuration" item with
        | `Assoc fields -> List.assoc_opt "id" fields=Some (`String "webhook")
            && text "kind" (member "phase" item)<>"detached"
        | _ -> false) in
    wait clock (fun () -> match current () with
      | None -> false
      | Some item ->
          match Lane_addon_lifecycle.state_of_json (member "lifecycle" item) |> require with
          | Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
          | Detaching _ | Detached _ -> fail "shipped Webhook retired before observation"
          | Attached | Observing -> member "observation_seq" item |> Yojson.Safe.Util.to_int |> fun seq -> seq>0);
    let item = current () |> Option.get in
    let instance_id = text "instance_id" item in
    check string "the shipped package uses the actual native launcher" "host_process"
      (item |> member "execution_authority" |> text "kind");
    let pid = item |> member "resource" |> member "pid" |> Yojson.Safe.Util.to_int in
    check bool "the native worker process group is live" true (Posix_spawn_detached.group_id_has_members pid);
    let previous = Server_auth.For_testing.snapshot_server_state () in
    Fun.protect ~finally:(fun () -> Server_auth.For_testing.restore_server_state previous) (fun () ->
      Server_auth.For_testing.restore_server_state (Some (Mcp_server.For_testing.create_state ~base_path:root));
      Masc_test_deps.with_server_state_ready @@ fun () ->
      let router = Server_routes_http_routes_lane_webhooks.add_routes (Http_server_eio.Router.create ()) in
      let body = {|{"delivery_id":"shipped-webhook-receipt","payload":{"message":"from the installed package connection"}}|} in
      let signature = Digestif.SHA256.(to_hex (hmac_string ~key body)) in
      let wire = Printf.sprintf "POST /api/v1/lane-webhooks/webhook/incoming HTTP/1.1\r\nHost: localhost:8935\r\nConnection: close\r\nX-MASC-Signature: sha256=%s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s"
          signature (String.length body) body in
      let authority = Server_request_authority.of_host_port ~host:"localhost" ~port:8935
          |> Result.map_error (fun `Malformed -> "invalid fixture HTTP authority") |> require in
      let response = Server_request_authority.with_current authority (fun () ->
        let connection = Httpun.Server_connection.create (fun reqd ->
          Http_server_eio.Router.dispatch router (Httpun.Reqd.request reqd) (Http_reqd.of_httpun reqd)) in
        let input = Bigstringaf.of_string ~off:0 ~len:(String.length wire) wire in
        ignore (Httpun.Server_connection.read_eof connection input ~off:0 ~len:(Bigstringaf.length input));
        let output = Buffer.create 256 in
        let rec drain () = match Httpun.Server_connection.next_write_operation connection with
          | `Write vectors ->
              let written = List.fold_left (fun size (v:Bigstringaf.t Httpun.IOVec.t) ->
                Buffer.add_string output (Bigstringaf.substring v.buffer ~off:v.off ~len:v.len); size+v.len) 0 vectors in
              Httpun.Server_connection.report_write_result connection (`Ok written); drain ()
          | `Yield ->
              let ready,resolve = Eio.Promise.create () in
              Httpun.Server_connection.yield_writer connection (fun () -> Eio.Promise.resolve resolve ());
              Eio.Promise.await ready; drain ()
          | `Close _ -> Buffer.contents output in
        drain ()) in
      check int "the actual HTTP route retained the signed input" 202
        (String.split_on_char ' ' response |> fun fields -> int_of_string (List.nth fields 1)));
    configure false; reconcile ();
    wait clock (fun () -> match current () with None -> true | Some _ -> false);
    check bool "reconcile releases the actual shipped worker" false (Posix_spawn_detached.group_id_has_members pid);
    check string "the installed incarnation is retained as detached" "detached"
      (dispatch config Lane_addon_operation.Inspect ["instance_id",`String instance_id] |> member "instances"
       |> Yojson.Safe.Util.to_list |> List.hd |> member "phase" |> text "kind")))

(* The registration is the one that an install on a Mac writes. The server reads the schemas of a worker's tools before
   it lets one start, and off a Mac this worker starts, too. *)
let mac_apps_start_as_an_install_registers_them () = with_fixture (fun clock root config ->
  ignore (Workspace.init config ~agent_name:None);
  Fs_compat.mkdir_p (Config_dir_resolver.keepers_dir_for_base_path ~base_path:root);
  let package = Lane_addon_carried.Mac_apps in
  (match Lane_addon_carried.install ~packages:(Config_dir_resolver.packages_dir ~base_path:root) package with
   | Ok _ -> ()
   | Error error -> fail (Lane_addon_carried.install_error_to_string package error));
  let directory = match require (Mac_apps_addon_setup.declare ~host:Sandbox_readiness.Macos ~base_path:root) with
    | Declared { path } -> Filename.dirname path
    | Not_on_a_mac | No_config_root | There_already | Unread _ -> fail "the package is not registered" in
  ignore (require (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory));
  let instances () =
    dispatch config Lane_addon_operation.Inspect [] |> member "instances" |> Yojson.Safe.Util.to_list in
  wait clock (fun () -> match instances () with
    | [ item ] ->
        (match require (Lane_addon_lifecycle.state_of_json (member "lifecycle" item)) with
         | Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
         | Detaching _ | Detached _ -> fail "the worker is gone before it has observed anything"
         | Attached | Observing -> Yojson.Safe.Util.to_int (member "observation_seq" item) > 0)
    | [] | _ :: _ :: _ -> false);
  List.iter (fun (stopped : Lane_addon_configuration_pass.Shutdown_detach.t) ->
      check (result unit string) "it ends with the server" (Ok ()) stopped.settlement)
    (require (Lane_addon_configuration_pass.detach_native_for_shutdown ~config)))

let storage_connection ~worker () = with_fixture (fun clock root config ->
  let module Storage = Keeper_storage in
  let storage result = require (Result.map_error Storage.error_message result) in
  let read path = In_channel.with_open_bin path In_channel.input_all in
  let pkg = Filename.concat root "storage-probe" in
  Unix.mkdir pkg 0o700;
  let directory = Filename.concat root "declarations" in
  Unix.mkdir directory 0o700;
  let source = Filename.concat directory "connection.toml" in
  let configure enabled = write source (Printf.sprintf {|id = "transfer"
enabled = %b
operator_authority = true
run_id = "file-exchange"
manifest_path = "../storage-probe/native.toml"
[binding]
sources = []
|} enabled) in
  (* A test-only OCaml worker (test/addon_storage_probe) over the real stdio
     transport, without a Docker daemon or host bind mounts. *)
  let native storage_flag = write (Filename.concat pkg "native.toml") (Printf.sprintf {|id = "storage-probe"
revision = "0.1.0"
title = "Storage probe"
runtime = "host_process"
command = [%s, "{state_dir}"]
contributions = ["observe", "act"]
[world]
shared_storage = %b
[world.state]
mode = "persistent"
[world.actions]
tool = "lane_act"
[resources]
max_reply_bytes = 4194304
|} (Yojson.Safe.to_string (`String worker)) storage_flag) in
  let reconcile () =
    require (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory);
    Lane_addon_snapshot.configuration_json (Lane_addon_instance.manager config)
      ~reader:{ Lane_addon_visibility.access = Lane_addon_sources.Operator_configuration;
        keeper_caller = Keeper_access.Unresolved_turn } in
  let folder name =
    let path = Filename.concat root name in
    Unix.mkdir path 0o700;
    storage (Storage.set ~base_path:root ~name ~path ~grants:[]);
    path in
  let src = Filename.concat (folder "input") "original.bin" in
  let dst = Filename.concat (folder "output") "복사본 1.bin" in
  let bytes = "\000\255\001" in
  write src bytes;
  native true;
  configure true;
  let report = reconcile () in
  if member "issues" report <> `List [] then fail (Yojson.Safe.to_string report);
  wait clock (fun () -> Lane_addon_inventory.storage_installations ~config <> []);
  let instance = List.hd (Lane_addon_inventory.live_instances ~config) in
  let graphql query variables =
    let caller = Masc_test_deps.operator_caller () in
    let response = Masc_test_graphql.handle_request ~config ~caller ~reads_keeper:(Fun.const true)
      ~find_document:(fun id -> Alcotest.failf "this request names no document id: %s" id)
      (Yojson.Safe.to_string (`Assoc ["query", `String query; "variables", `Assoc variables])) in
    let body = Yojson.Safe.from_string response.body in
    if member "errors" body <> `Null then fail response.body;
    member "data" body in
  let grant name action =
    let data = graphql {|{ sharedStorage { name revision }
                          sharedStorageAddons { installationId workerRevision } }|} [] in
    let folder = member "sharedStorage" data |> Yojson.Safe.Util.to_list
      |> List.find (fun row -> text "name" row = name) in
    let lane = member "sharedStorageAddons" data |> Yojson.Safe.Util.to_list
      |> List.find (fun row -> text "installationId" row = "transfer") in
    let result = graphql
      {|mutation Assign($name: String!, $revision: String!, $id: String!, $worker: String!,
                        $action: SharedStorageGrantAction!) {
          changeSharedStorageAddonGrant(storage: $name, expectedRevision: $revision,
            installationId: $id, workerRevision: $worker, action: $action)
        }|}
      ["name", `String name; "revision", member "revision" folder;
       "id", member "installationId" lane; "worker", member "workerRevision" lane;
       "action", `String action] in
    check string "saved grant for running installation" "SAVED" (text "changeSharedStorageAddonGrant" result) in
  let copy request_id expected =
    let target = ["instance_id", `String instance.instance_id; "request_id", `String request_id] in
    let action = `Assoc ["kind", `String "copy"; "source", `String "input"; "name", `String (Filename.basename src);
                        "destination", `String "output"; "new_name", `String (Filename.basename dst)] in
    ignore (dispatch config Lane_addon_operation.Act (("expected_incarnation", `String instance.incarnation) :: ("action", action) :: target));
    wait clock (fun () ->
      let rows = dispatch config Lane_addon_operation.Slice ["run_id", `String "file-exchange"] |> member "rows" |> Yojson.Safe.Util.to_list in
      List.exists (fun row -> member "subject_id" row = `String request_id
        && member "request_id" (member "fields" row) = `String request_id
        && member "status" (member "fields" row) = `String expected) rows)
  in
  grant "input" "ALLOW_READ";
  grant "output" "ALLOW_READ";
  copy "denied-copy" "not_allowed";
  check bool "no publication" false (Sys.file_exists dst);
  grant "output" "ALLOW_READ_WRITE";
  copy "new-copy" "ok";
  check string "copied bytes" bytes (read dst);
  write src "changed";
  copy "conflict" "different_file";
  check string "preserve original" bytes (read dst);
  configure false;
  ignore (reconcile ());
  wait clock (fun () -> (Lane_addon_inventory.live_instances ~config) = []);
  native false;
  configure true;
  check bool "native persistent state stays private after detach" true
    (member "issues" (reconcile ()) |> Yojson.Safe.Util.to_list |> List.exists (fun issue ->
       member "message" issue = `String "Persistent state has a more restrictive owner; use a new installation id"));
  check bool "no shared successor" true ((Lane_addon_inventory.live_instances ~config) = []))

(* Use the package the operator can select, including its real manifest,
   snapshot acquisition and Python command. Observe what Patchbay is told. *)
let source_lineage_connection () = with_fixture (fun clock root config ->
  let module Types = Lane_addon_types in
  let addon = Filename.concat root "source-lineage" in
  let directory = Filename.concat root "declarations" in
  let shipped = Filename.concat (Filename.dirname Sys.executable_name) "../addons" in
  Fs_compat.mkdir_p addon;
  Fs_compat.mkdir_p directory;
  List.iter (fun name ->
    Fs_compat.save_file (Filename.concat root name) (Fs_compat.load_file (Filename.concat shipped name)))
    ["protocol.py"; "source-lineage/lane.toml"; "source-lineage/worker.py"; "source-lineage/example.json"];
  let snapshot = Filename.concat addon "example.json" in
  let configure enabled =
    require (Fs_compat.save_file_atomic (Filename.concat directory "sources.toml")
      (Printf.sprintf {|id = "sources"
run_id = "knowledge"
enabled = %b
operator_authority = true
manifest_path = %S
[[binding.sources]]
source_id = "kr-policy"
kind = "snapshot_file"
path = %S
|} enabled (Filename.concat addon "lane.toml") snapshot));
    require (Lane_addon_configuration_pass.reconcile_configuration ~config ~directory)
  in
  let announcements = ref [] in
  Lane_addon_instance_record.install_observation_committed_observer
    (fun ~base_path:_ ~run_id ~installation_id ~instance_id:_ ~seq ~output_ids ->
      announcements := (seq, run_id, installation_id, output_ids) :: !announcements);
  Fun.protect ~finally:(fun () ->
    Lane_addon_instance_record.install_observation_committed_observer
      (fun ~base_path:_ ~run_id:_ ~installation_id:_ ~instance_id:_ ~seq:_ ~output_ids:_ -> ()))
    (fun () ->
      configure true;
      let entry = match Lane_addon_instance.entries (Lane_addon_instance.manager config) with
        | [entry] -> entry
        | _ -> fail "expected the configured source-lineage installation" in
      let instance_id = entry.instance_id in
      let await seq = wait clock (fun () -> match entry.state with
        | Failed failure -> fail (Lane_addon_lifecycle.failure_detail failure.cause)
        | Detaching _ | Detached _ -> fail "lineage observer retired during the test"
        | Attached | Observing -> entry.seq >= seq) in
      let selection = List.assoc "lineage_state" entry.package.outputs in
      let affected state =
        Types.selected_rows ~instance_id selection entry.output.rows
        |> List.filter_map (fun (row : Types.row) ->
          check bool "the output does not forward the retained snapshot" true (row.evidence = []);
          let data = `Assoc row.fields in
          if text "state" data = state then Some (text "item_id" data) else None)
        |> List.sort String.compare in
      await 1;
      check (list string) "both direct and transitive users need review" ["case-12"; "guide"] (affected "review");
      let envelope = Fs_compat.load_file snapshot |> Yojson.Safe.from_string |> Yojson.Safe.Util.to_assoc in
      let rows = List.assoc "observations" envelope |> Yojson.Safe.Util.to_list in
      let refresh seq observations =
        let changed = `Assoc (("observations", `List observations) :: List.remove_assoc "observations" envelope) in
        require (Fs_compat.save_file_atomic snapshot (Yojson.Safe.to_string changed));
        ignore (dispatch config Lane_addon_operation.Observe ["instance_id", `String instance_id]);
        await seq in
      refresh 2 (List.rev rows);
      refresh 3 (List.filter (fun row -> text "item_id" (member "record" row) <> "travel") rows);
      check (list string) "a missing source reaches both branches" ["case-12"; "faq"; "guide"] (affected "missing");
      configure false;
      wait clock (fun () -> Lane_addon_inventory.live_instances ~config = []);
      check bool "port changes reach Patchbay once each, regardless of file order" true
        (List.rev !announcements = [1, "knowledge", "sources", ["lineage_state"];
                                   3, "knowledge", "sources", ["lineage_state"]])))

let () =
  if Array.length Sys.argv<>3 then fail "expected the native launcher and the storage probe worker";
  launcher := Unix.realpath Sys.argv.(1);
  run ~argv:[|Sys.argv.(0)|] "lane_addon_native_runtime" ["installation",[
    test_case "a package refresh finishes the sent call and refuses the queued write" `Quick
      (replace_during_export `Finish);
    test_case "returning to the original package during cleanup keeps the reply" `Quick
      (replace_during_export ~port:"air" `Roll_back);
    test_case "a silent worker loses its slot at the first refresh deadline" `Quick
      (replace_during_export `Timeout);
    test_case "a package refresh finishes the sent call of a worker with webhooks" `Quick
      (replace_during_export ~port:"air" `Finish);
    test_case "moving a webhook to another port interrupts a pending package refresh" `Quick
      (replace_during_export ~port:"air" (`Rewire "cue"));
    test_case "a declaration that a pass could not apply takes in no signal" `Quick
      (replace_during_export ~port:"air" `Unapplied);
    test_case "an exiting worker releases the slot before the grace expires" `Quick
      (replace_during_export `Exit);
    test_case "switching Off interrupts a package refresh waiting on a call" `Quick
      (replace_during_export `Disable);
    test_case "revoking operator authority overrides a pending package refresh" `Quick
      (replace_during_export `Revoke);
    test_case "a storage worker copies bytes only after an operator grant" `Quick
      (storage_connection ~worker:(Unix.realpath Sys.argv.(2)));
    test_case "the source-lineage package announces only a changed citation graph" `Quick source_lineage_connection;
    test_case "shipped Webhook native installation retains signed HTTP input" `Quick shipped_webhook_connection;
    test_case "the Mac apps start as an install registers them" `Quick mac_apps_start_as_an_install_registers_them;
    test_case "a replacement quiz worker resumes the pending read on its first walk" `Quick
      shipped_quiz_resumes_a_read;
    test_case "actual installation action detach retained recovery reattach" `Quick native_installation;
    test_case "a persistent native worker is handed one directory across attaches" `Quick persistent_state_directory;
    test_case "configuration resumes after interrupted slot namespace" `Quick interrupted_namespace;
    test_case "configuration resumes after interrupted slot metadata" `Quick interrupted_metadata;
    test_case "configuration retires unpublished reservation before fresh attach" `Quick interrupted_reservation;
    test_case "the operator retains an unconfirmed native instance" `Quick operator_retain;
    test_case "a native worker that ends outside masc turns failed and Detach releases it" `Quick
      native_worker_ended_outside_masc;
    test_case "a stopping server detaches its native instance and the next server attaches without its claim slot" `Quick
      shutdown_detach_lets_the_next_server_attach]]
