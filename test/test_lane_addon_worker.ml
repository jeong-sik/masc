(** Real subprocess/stdio lifecycle with a hermetic Docker control fixture.
    This verifies host isolation logic, not kernel resource enforcement.
    Actual Docker enforcement remains an integration qualification. *)
open Alcotest
module Worker = Masc.Lane_addon_worker
module Types = Masc.Lane_addon_types

let docker_fixture = {|#!/usr/bin/env python3
import base64, hashlib, json, os, pathlib, signal, sys
root = pathlib.Path(__file__).parent
argv = sys.argv[1:]
if argv[:2] == ["image", "inspect"]:
    if (root / "hang-image-inspect").exists():
        while True: signal.pause()
    if (root / "daemon-unavailable").exists():
        print("fixture daemon unavailable", file=sys.stderr)
        raise SystemExit(7)
    # Labels are answered for the immutable ID the {{.Id}} read printed, never
    # for the tag, and every read is recorded.
    if argv[:4] == ["image", "inspect", "--format", "{{json .Config.Labels}}"]:
        if argv[4:] != ["sha256:" + "a" * 64]:
            raise SystemExit(2)
        with (root / "label-reads").open("a") as reads:
            reads.write(argv[4] + "\n")
        labels = root / "image-labels"
        print(labels.read_text() if labels.exists() else "null")
        raise SystemExit(0)
    if argv != ["image", "inspect", "--format", "{{.Id}}", "fixture/image"]:
        raise SystemExit(2)
    print("not-an-image-id" if (root / "malformed-image").exists() else "sha256:" + "a" * 64)
    if (root / "retag-after-inspect").exists():
        (root / "tag-image").write_text("sha256:" + "b" * 64)
    raise SystemExit(0)
if argv[:1] == ["volume"]:
    action, args = argv[1], argv[2:]
    if (root / "daemon-unavailable").exists():
        raise SystemExit(7)
    if action == "ls":
        name = args[args.index("--filter") + 1].removeprefix("name=^").removesuffix("$")
        if (root / (name + ".volume")).exists(): print(json.dumps(name))
    elif action == "create":
        name = args[-1]
        path = root / (name + ".volume")
        if not path.exists():
            label = args[args.index("--label") + 1]
            path.write_text(json.dumps({"Name": name, "Labels": dict([label.split("=", 1)])}))
        print(name)
    elif action == "inspect":
        print(json.dumps([json.loads((root / (args[-1] + ".volume")).read_text())]))
    else: raise SystemExit(2)
    raise SystemExit(0)
def engine_id():
    identity = root / "engine-id"
    return identity.read_text().strip() if identity.exists() else "fixture-engine-a"
if argv[:1] == ["info"]:
    if (root / "daemon-unavailable").exists() or (root / "info-unavailable").exists():
        print("fixture daemon unavailable", file=sys.stderr)
        raise SystemExit(7)
    if argv != ["info", "--format", "{{.ID}}"]:
        raise SystemExit(2)
    print(engine_id())
    raise SystemExit(0)
if not argv or argv[0] != "container":
    raise SystemExit(2)
action, args = argv[1], argv[2:]
if (root / "daemon-unavailable").exists():
    print("fixture daemon unavailable", file=sys.stderr)
    raise SystemExit(7)
if (root / "hang-control").exists():
    (root / "control.blocked").write_text(action)
    while True: signal.pause()
def value(flag):
    return args[args.index(flag) + 1]
def path(cid):
    return root / (cid + ".json")
def load(cid):
    return json.loads(path(cid).read_text())
def output(value):
    print(json.dumps(value), flush=True)
def labels():
    return dict(item.split("=", 1) for flag, item in zip(args, args[1:]) if flag == "--label")
def on_this_engine(cid):
    # A container belongs to the engine it was created on; another engine
    # answers "no such container" for it, as a different Docker daemon would.
    return path(cid).exists() and load(cid).get("engine") == engine_id()
if action == "create":
    (root / "create-attempted").write_text("create")
    name = value("--name")
    cid = hashlib.sha256((engine_id() + name + labels().get("masc.lane.instance", "")).encode()).hexdigest()
    taken = [file for file in root.glob("*.json")
        if json.loads(file.read_text()).get("Name") == "/" + name
        and json.loads(file.read_text()).get("engine") == engine_id()]
    if path(cid).exists() or taken:
        print("container name already exists", file=sys.stderr)
        raise SystemExit(1)
    mode = args[-1]
    image_ref = args[args.index("--") + 1]
    image = (root / "tag-image").read_text() if image_ref == 'fixture/image' and (root / "tag-image").exists() else image_ref
    config = {"Id": cid, "Name": "/" + name, "Image": image, "engine": engine_id(),
        "State": {"Status": "running"},
        "Config": {"Labels": labels()},
        "HostConfig": {"NanoCpus": round(float(value("--cpus")) * 1000000000),
            "Memory": int(value("--memory")),
            "MemorySwap": int(value("--memory-swap")),
            "PidsLimit": int(value("--pids-limit"))},
        "mode": mode, "argv": args}
    if mode == "unlimited": config["HostConfig"]["PidsLimit"] = 0
    if mode == "wrong_image": config["Image"] = "sha256:" + "b" * 64
    if mode == "late_create":
        # The daemon accepts the request after the client gave up: the
        # container becomes visible only after the next listing is answered.
        (root / (cid + ".late")).write_text(json.dumps(config))
        print("context deadline exceeded", file=sys.stderr)
        raise SystemExit(1)
    path(cid).write_text(json.dumps(config))
    if mode == "lost_create_response":
        print("create receipt lost", flush=True)
        raise SystemExit(0)
    print(cid, flush=True)
elif action == "inspect":
    cid = args[-1]
    if not on_this_engine(cid):
        print("Error: No such container: " + cid, file=sys.stderr)
        raise SystemExit(1)
    if load(cid)["mode"] == "hang_inspect":
        (root / (cid + ".blocked")).write_text(action)
        while True: signal.pause()
    output([load(args[-1])])
elif action == "ls":
    condition = value("--filter")
    for file in root.glob("*.json"):
        config = json.loads(file.read_text())
        if config.get("engine") != engine_id():
            continue
        if condition.startswith("label="):
            key, _, wanted = condition[len("label="):].partition("=")
            if config["Config"]["Labels"].get(key) == wanted:
                output(config["Id"])
        elif (condition == "id=" + config["Id"] or
            condition == "name=^" + config["Name"] + "$"):
            output(config["Id"])
    for late in root.glob("*.late"):
        late.rename(late.with_suffix(".json"))
    if (root / "flip-on-ls").exists():
        # The ambient context changes while this command is answering.
        (root / "engine-id").write_text("fixture-engine-b")
elif action == "rm":
    cid = args[-1]
    if path(cid).exists() and not on_this_engine(cid):
        print("Error response from daemon: No such container: " + cid, file=sys.stderr)
        raise SystemExit(1)
    if (root / (cid + ".refuse-remove")).exists():
        print("fixture removal refused", file=sys.stderr)
        raise SystemExit(7)
    pidfile = root / (cid + ".pid")
    if pidfile.exists():
        try: os.kill(int(pidfile.read_text()), signal.SIGKILL)
        except ProcessLookupError: pass
        pidfile.unlink()
    if path(cid).exists(): path(cid).unlink()
    print(cid, flush=True)
elif action == "start":
    (root / (args[-1] + ".started")).write_text("started")
    cid = args[-1]
    mode = load(cid)["mode"]
    (root / (cid + ".pid")).write_text(str(os.getpid()))
    if mode == "stderr":
        sys.stderr.write("container stderr line\r\n")
        sys.stderr.write("x" * 5000 + "\n\n")
        sys.stderr.write("<3>an error\n<4>a warning\n<6>information\n<8>not a priority\nERROR in words only\n")
        sys.stderr.write("last line without newline")
        sys.stderr.flush()
    for line in sys.stdin:
        request = json.loads(line)
        if "id" not in request: continue
        method = request["method"]
        if mode == "sampling" and method in ("initialize", "tools/list"):
            output({"jsonrpc":"2.0", "id":"outside-observe", "method":"sampling/createMessage",
                "params":{"messages":[{"role":"user","content":{"type":"text","text":"unauthorized startup"}}],
                    "maxTokens":64}})
            outside_reply = json.loads(sys.stdin.readline())
            assert outside_reply["id"] == "outside-observe", outside_reply
            (root / (cid + ".outside-" + method.replace("/", "-"))).write_text(json.dumps(outside_reply))
        if method == "initialize":
            (root / (cid + ".sampling-capability")).write_text(
                json.dumps("sampling" in request["params"]["capabilities"]))
            if mode == "hang_initialize":
                (root / (cid + ".blocked")).write_text(method)
                while True: signal.pause()
            result = {"protocolVersion": "2025-11-25", "capabilities": {"tools": {}},
                "serverInfo": {"name": "lane-fixture", "version": "1"}}
        elif method == "tools/list":
            result = {"tools": [{"name": "lane_observe", "description": "fixture",
                "inputSchema": {"type": "object"}, "outputSchema": {"type": "object"}}]}
            if mode in ("host", "host_missing"):
                names = ["lane_host_requests"] + (["lane_host_result"] if mode == "host" else [])
                for name in names:
                    result["tools"].append({"name":name, "inputSchema":{"type":"object"}})
            if mode in ("exports", "duplicate_exports"):
                exported = {"name":"machine_step", "description":"Advance the machine",
                    "inputSchema":{"type":"object", "properties":{"frames":{"type":"integer"}}}}
                result["tools"].append(exported)
                if mode == "duplicate_exports": result["tools"].append(exported)
            if mode == "contract_exports":
                schema = {"type":"object", "properties":{"frames":{"type":"integer"}},
                    "required":["frames"], "additionalProperties":False}
                result["tools"].append({"name":"machine_step", "inputSchema":schema,
                    "outputSchema":schema})
            if mode == "artifacts":
                def object_schema(properties):
                    return {"type":"object", "properties":properties,
                        "required":list(properties), "additionalProperties":False}
                result["tools"].append({"name":"lane_act", "description":"explicit action",
                    "inputSchema": object_schema({
                        "context":object_schema({"instance_id":{"type":"string"},
                            "incarnation":{"type":"string"}}),
                        "request_id":{"type":"string"},
                        "action":object_schema({"kind":{"type":"string","enum":["increment"]}})})})
        elif method == "tools/call" and mode == "host" and request["params"]["name"] == "lane_host_requests":
            result = {"structuredContent":json.loads((root / "host-listing.json").read_text()), "content":[]}
        elif method == "tools/call" and mode == "host" and request["params"]["name"] == "lane_host_result":
            arguments = request["params"]["arguments"]
            with (root / "host-deliveries.jsonl").open("a") as log:
                log.write(json.dumps(arguments) + "\n")
            result = {"structuredContent":{"accepted":True}, "content":[]}
        elif method == "tools/call":
            arguments = request["params"]["arguments"]
            request_mode = arguments.get("sources", {}).get("mode", "good")
            if request_mode == "hang":
                (root / (cid + ".blocked")).write_text(method)
                while True: signal.pause()
            if request_mode == "oversize":
                result = {"content": [{"type": "text", "text": "x" * 65536}]}
            elif request_mode == "error":
                result = {"isError": True, "content": [{"type": "text", "text": "fixture failure"}],
                    "structuredContent": {"rows": [], "coverage": []}}
            else:
                result = {"content": [{"type": "text", "text": "not JSON; structuredContent is authoritative"}],
                    "structuredContent": {"rows": [], "coverage": []}}
            if mode == "contract_exports" and request["params"]["name"] == "machine_step":
                count_path = root / (cid + ".calls")
                count_path.write_text(str(int(count_path.read_text()) + 1 if count_path.exists() else 1))
                frames = arguments["frames"]
                result = {"content":[], "structuredContent":{"frames":frames if frames >= 0 else "bad"},
                    "_meta":{"actual_reply":True}}
                if frames == -2:
                    result = {"isError":True, "content":[], "_meta":{"effect":"unknown"}}
            if mode == "artifacts":
                (root / (cid + ".arguments")).write_text(json.dumps(arguments))
                blob = bytes([0, 255, 10]) + b"frame-state"
                evidence_id = "missing" if request_mode == "missing" else "frame"
                packet = {"rows":[{"id":"sample", "lane_id":"world", "kind":"event",
                    "title":"Artifact sample", "observed_at":1, "subject_id":"fixture",
                    "clock":None, "actor":None, "fields":{},
                    "evidence":[{"artifact_id":evidence_id}], "related_ids":[]}],
                    "coverage":[], "artifacts":[{"id":"frame", "mime_type":"application/octet-stream",
                        "data_base64":base64.b64encode(blob).decode()}]}
                if request["params"]["name"] == "lane_act":
                    result = {"structuredContent":{"status":"confirmed",
                        "result":{"applied":1}, "output":packet}, "content":[]}
                else:
                    result = {"structuredContent":packet, "content":[]}
            replay = root / (cid + ".replay-output")
            if mode == "sampling" and replay.exists():
                result = {"structuredContent":json.loads(replay.read_text()), "content":[]}
            elif mode == "sampling":
                output({"jsonrpc":"2.0", "id":"sample-1", "method":"sampling/createMessage",
                    "params":{"messages":[{"role":"user","content":{"type":"text","text":"Compare inputs"}}],
                        "includeContext":"none", "maxTokens":64}})
                reply = json.loads(sys.stdin.readline())
                assert reply["id"] == "sample-1", reply
                (root / (cid + ".sampling-reply")).write_text(json.dumps(reply))
                if "error" in reply:
                    result = {"isError":True, "content":[{"type":"text","text":reply["error"]["message"]}]}
        else: result = {}
        output({"jsonrpc": "2.0", "id": request["id"], "result": result})
else: raise SystemExit(2)
|}

let write path value =
  let channel = open_out_bin path in
  Fun.protect ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel value)

let apple_fixture = {|#!/usr/bin/env python3
import hashlib, json, os, pathlib, re, signal, sys
root = pathlib.Path(__file__).parent
argv = sys.argv[1:]
digest = 'sha256:' + 'a' * 64
def emit(value): print(json.dumps(value), flush=True)
def value(flag): return argv[argv.index(flag) + 1]
if (root / 'daemon-unavailable').exists(): raise SystemExit(7)
if argv[:2] == ['image', 'inspect']:
    assert argv == ['image', 'inspect', 'fixture/image'], argv
    emit([{'configuration': {'descriptor': {'digest': digest}}}])
elif argv[:2] == ['system', 'status']:
    assert argv == ['system', 'status', '--format', 'json'], argv
    if (root / 'info-unavailable').exists(): raise SystemExit(7)
    identity = root / 'engine-id'
    emit({'status': 'running', 'paths': {'appRoot': identity.read_text().strip() if identity.exists() else '/fixture/app-root-a'}})
elif argv[:1] == ['volume']:
    action = argv[1]
    if action == 'list':
        emit([json.loads(p.read_text()) for p in root.glob('*.volume')])
    elif action == 'create':
        name = argv[-1]
        path = root / (name + '.volume')
        if not path.exists():
            label = value('--label').split('=', 1)
            path.write_text(json.dumps({'id': name, 'configuration': {'name': name, 'labels': dict([label])}}))
        print(name)
    elif action == 'inspect': emit([json.loads((root / (argv[-1] + '.volume')).read_text())])
    else: raise SystemExit(2)
elif argv[:1] == ['create']:
    assert '--pull' not in argv and '--pids-limit' not in argv and '--security-opt' not in argv, argv
    assert '--no-dns' in argv and value('--network') == 'none', argv
    assert value('--cap-drop') == 'ALL' and '--read-only' in argv, argv
    assert argv[argv.index('--') + 1] == 'fixture/image', argv
    cid = value('--name')
    # Apple container refuses a name longer than a DNS label (ManagedContainer.nameValid).
    if len(cid) > 63 or not re.fullmatch(r'[a-zA-Z0-9][a-zA-Z0-9_.-]+', cid):
        print(f'Error: container ID {cid} is not a valid container ID', file=sys.stderr)
        raise SystemExit(1)
    mode = argv[-1]
    config = {'id': cid, 'Id': cid, 'mode': mode, 'argv': argv, 'status': 'running',
        'configuration': {'id': cid, 'labels': dict(item.split('=', 1) for flag, item in zip(argv, argv[1:]) if flag == '--label'),
            'resources': {'cpus': int(value('--cpus')), 'memoryInBytes': int(value('--memory')[:-1]) * 1048576},
            'image': {'descriptor': {'digest': digest}}, 'networks': [], 'readOnly': True,
            'capAdd': [], 'capDrop': ['ALL'], 'publishedPorts': [], 'publishedSockets': []}}
    if mode == 'unlimited': config['configuration']['resources']['cpus'] = 0
    if mode == 'wrong_image': config['configuration']['image']['descriptor']['digest'] = 'sha256:' + 'b' * 64
    try:
        with (root / (cid + '.json')).open('x') as output: json.dump(config, output)
    except FileExistsError: raise SystemExit(1)
    print('lost receipt' if mode == 'lost_create_response' else cid, flush=True)
elif argv[:1] == ['inspect']:
    emit([json.loads((root / (argv[-1] + '.json')).read_text())])
elif argv[:1] == ['list']:
    if (root / 'malformed-list').exists(): emit({})
    else: emit([json.loads(p.read_text()) for p in root.glob('*.json') if 'configuration' in json.loads(p.read_text())])
elif argv[:1] == ['delete']:
    assert argv[1] == '--force', argv
    cid = argv[-1]
    if (root / (cid + '.refuse-remove')).exists(): raise SystemExit(7)
    pidfile = root / (cid + '.pid')
    if pidfile.exists():
        try: os.kill(int(pidfile.read_text()), signal.SIGKILL)
        except ProcessLookupError: pass
        pidfile.unlink()
    path = root / (cid + '.json')
    if path.exists(): path.unlink()
    print(cid)
elif argv[:1] == ['start']:
    os.execv(str(root / 'docker-fixture'), ['docker-fixture', 'container'] + argv)
else: raise SystemExit(2)
|}

let rec remove_tree path =
  if Sys.is_directory path then begin
    Array.iter (fun entry -> remove_tree (Filename.concat path entry)) (Sys.readdir path);
    Unix.rmdir path
  end else Sys.remove path

let with_fixture f =
  let dir = Filename.temp_file "lane-worker-" ".fixture" in
  Sys.remove dir;
  Unix.mkdir dir 0o700;
  let docker = Filename.concat dir "docker-fixture" in
  write docker docker_fixture;
  Unix.chmod docker 0o700;
  Fun.protect ~finally:(fun () -> remove_tree dir) (fun () ->
    Eio_main.run (fun env ->
      Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () ->
        Eio.Switch.run (fun sw -> f env sw dir docker))))

let package directory mode : Types.package = {
  id = "worker-test"; revision = "fixture-1"; title = "Worker test";
  ui_category = None; contributions = [ Types.Observe ];
  execution = Types.Container {runtime=Types.Docker;image="fixture/image";
    resources={cpus=0.5;memory_bytes=67_108_864L;pids=Some 16;max_reply_bytes=4096}; image_label=None};
  command = [ "observer"; mode ]; directory; skills_directory = None; action_tool = None; state_storage=Types.Ephemeral;tool_invocation=Types.Direct; replacement_check = None; exported_tools = []; outputs = [];
  binding_schema=None;presentation=Masc.Lane_addon_presentation.empty;refresh_policy=Types.Every_hint;
  model_access=Types.Model_disabled; exact_outputs = []; tool_hooks = []; operator_asks = false; web_search = false; worker_service=Types.Mcp_tools;
  shared_storage = false; host_request_listing = Types.One_answer;
}

let container package = match Types.container package with Ok value -> value | Error detail -> fail detail
let execution_with_reply_bytes package max_reply_bytes =
  let container = container package in
  Types.Container {container with resources={container.resources with max_reply_bytes}}

let unwrap = function Ok value -> value | Error error -> fail (Worker.error_to_string error)
(* The identities the two fixtures report until a test changes them. *)
let docker_engine_a = Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine-a"
let apple_engine_a = Masc.Lane_addon_lifecycle.Apple_app_root "/fixture/app-root-a"
let sources mode = `Assoc [ "mode", `String mode ]
let observe worker mode = Worker.observe worker ~binding:(`Assoc []) ~sources:(sources mode)
let control_timeout_sec = 1.
let start ?state_owner ?(installation_id = "fixture-installation") ?(instance_id = Random_id.uuid_v7 ()) env sw dir docker mode =
  Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id
    ~package:{ (package dir mode) with state_storage =
      (match state_owner with None -> Types.Ephemeral | Some _ -> Types.Persistent) }
    ?state_owner ~docker_command:docker ()

let with_apple_fixture f = with_fixture (fun env sw dir _ ->
  let command = Filename.concat dir "container-fixture" in
  write command apple_fixture;
  Unix.chmod command 0o700;
  f env sw dir command)

(* The base package's resources as Apple container accepts them: whole vCPUs,
   no pids limit, and the 200 MiB it creates at least (#52244). *)
let apple_resources base =
  {(container base).resources with cpus=1.;pids=None;memory_bytes=209_715_200L}

let start_apple ?state_owner ?(instance_id = Random_id.uuid_v7 ()) env sw dir command mode =
  let base = package dir mode in
  let package = { base with
    state_storage = (match state_owner with None -> Types.Ephemeral | Some _ -> Types.Persistent);
    execution = Types.Container {(container base) with runtime=Types.Apple_container;
      resources=apple_resources base} } in
  Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id ~package ?state_owner
    ~container_command:command ()

let test_apple_state_has_one_writer_and_survives_detach () =
  with_apple_fixture (fun env sw dir command ->
    let module State = Masc.Lane_addon_worker_state in
    let runtime = Types.Apple_container in
    let owner = match State.create_owner ~workspace_root:dir ~installation_id:"apple-state"
        ~package_id:"worker-test" with Ok value -> value | Error message -> fail message in
    check int "Apple writer ID fits the engine name contract" 63
      (String.length (State.container_name ~runtime owner));
    let first = unwrap (start_apple ~state_owner:owner ~instance_id:"first" env sw dir command "good") in
    let volume = Filename.concat dir (State.volume_name ~runtime owner ^ ".volume") in
    check bool "state volume exists" true (Sys.file_exists volume);
    check bool "another incarnation cannot take the active writer slot" true
      (Result.is_error (start_apple ~state_owner:owner ~instance_id:"second" env sw dir command "good"));
    ignore (unwrap (observe first "good"));
    unwrap (Worker.stop first);
    check bool "detach retains named Apple volume" true (Sys.file_exists volume);
    let next = unwrap (start_apple ~state_owner:owner ~instance_id:"replacement" env sw dir command "good") in
    unwrap (Worker.recover_stop ~engine:apple_engine_a ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"replacement" ~container_id:None
      ~runtime ~state_owner:owner ~container_command:command ());
    check bool "receiptless recovery removes only the writer" false
      (Sys.file_exists (Filename.concat dir (Worker.container_id next ^ ".json")));
    check bool "recovery retains the volume" true (Sys.file_exists volume))

let test_apple_control_refuses_unknown_state_and_recovers_exact_owner () =
  with_apple_fixture (fun env sw dir command ->
    let first = unwrap (start_apple ~instance_id:"apple-owner" env sw dir command "good") in
    let recover instance_id = Worker.recover_stop ~engine:apple_engine_a ~clock:(Eio.Stdenv.clock env)
      ~control_timeout_sec ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id
      ~container_id:(Some (Worker.container_id first)) ~runtime:Types.Apple_container
      ~container_command:command () in
    check bool "foreign owner cannot delete VM" true (Result.is_error (recover "foreign"));
    write (Filename.concat dir "malformed-list") "unknown";
    check bool "malformed enumeration is not absence" true (Result.is_error (recover "apple-owner"));
    Sys.remove (Filename.concat dir "malformed-list");
    write (Filename.concat dir "daemon-unavailable") "offline";
    check bool "failed enumeration is not absence" true (Result.is_error (recover "apple-owner"));
    Sys.remove (Filename.concat dir "daemon-unavailable");
    ignore (unwrap (observe first "good"));
    unwrap (recover "apple-owner");
    unwrap (recover "apple-owner"))

let test_apple_stale_handle_preserves_replacement () =
  with_apple_fixture (fun env sw dir command ->
    let module State = Masc.Lane_addon_worker_state in
    let owner = match State.create_owner ~workspace_root:dir ~installation_id:"reused-name"
        ~package_id:"worker-test" with Ok value -> value | Error message -> fail message in
    let old = unwrap (start_apple ~state_owner:owner ~instance_id:"old" env sw dir command "good") in
    ignore (Eio.Process.parse_out (Eio.Stdenv.process_mgr env) Eio.Buf_read.take_all
      [command; "delete"; "--force"; Worker.container_id old]);
    let replacement = unwrap (start_apple ~state_owner:owner ~instance_id:"new" env sw dir command "good") in
    check string "Apple reuses the persistent writer name" (Worker.container_id old)
      (Worker.container_id replacement);
    check bool "stale live handle cannot delete replacement owner" true
      (Result.is_error (Worker.stop old));
    ignore (unwrap (observe replacement "good"));
    unwrap (Worker.stop replacement);
    unwrap (Worker.stop old))

let test_apple_create_receipt_and_verified_resources () =
  with_apple_fixture (fun env sw dir command ->
    let other = unwrap (start_apple env sw dir command "good") in
    check bool "wrong resources reject before MCP start" true
      (Result.is_error (start_apple env sw dir command "unlimited"));
    check bool "changed image descriptor rejects before MCP start" true
      (Result.is_error (start_apple env sw dir command "wrong_image"));
    check bool "lost create receipt is recovered by owned name" true
      (Result.is_error (start_apple ~instance_id:"lost-apple-create" env sw dir command "lost_create_response"));
    check int "only unrelated VM remains" 1
      (Array.fold_left (fun count name -> if Filename.check_suffix name ".json" then count + 1 else count)
        0 (Sys.readdir dir));
    ignore (unwrap (observe other "good"));
    write (Filename.concat dir "daemon-unavailable") "offline";
    let base = package dir "good" in
    (match Worker.inspect_image ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
       ~mgr:(Eio.Stdenv.process_mgr env) ~package:{base with execution=Types.Container {(container base) with runtime=Types.Apple_container}}
       ~container_command:command () with
     | Error (Worker.Engine_failed {runtime=Types.Apple_container;_}) -> ()
     | _ -> fail "Apple image failure lost its runtime identity");
    Sys.remove (Filename.concat dir "daemon-unavailable");
    unwrap (Worker.stop other))

let await_marker clock file =
  let rec wait () =
    if Sys.file_exists file then ()
    else (Eio.Time.sleep clock 0.005; wait ())
  in wait ()

let test_persistent_state_has_one_writer_and_survives_detach () =
  with_fixture (fun env sw dir docker ->
    let module State = Masc.Lane_addon_worker_state in
    let state_owner = match State.create_owner ~workspace_root:dir
        ~installation_id:"machine-installation" ~package_id:(package dir "good").id with
      | Ok owner -> owner | Error message -> fail message in
    let first = unwrap (start ~state_owner ~instance_id:"first-writer" env sw dir docker "good") in
    let volume = Filename.concat dir (State.volume_name state_owner ^ ".volume") in
    check bool "state exists before worker use" true (Sys.file_exists volume);
    check bool "another incarnation cannot concurrently write this installation" true
      (Result.is_error (start ~state_owner ~instance_id:"second-writer" env sw dir docker "good"));
    ignore (unwrap (observe first "good"));
    unwrap (Worker.stop first);
    check bool "detach retains named state" true (Sys.file_exists volume);
    let replacement = unwrap (start ~state_owner ~instance_id:"replacement" env sw dir docker "good") in
    let recovery = Worker.recover_stop ~engine:docker_engine_a ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"replacement" ~container_id:None
      ~state_owner ~docker_command:docker () in
    unwrap recovery;
    check bool "receiptless recovery finds the persistent writer slot" false
      (Sys.file_exists (Filename.concat dir (Worker.container_id replacement ^ ".json")));
    check bool "recovery retains named state" true (Sys.file_exists volume))

(* The LaneAddon entries kept for one installation, oldest first, once
   [count] of them are in the log ring. *)
let stderr_entries clock ~installation_id ~count =
  let entries () =
    Log.Ring.recent ~limit:Log.Ring.capacity ~module_filter:"LaneAddon" ~order:`Oldest_first ()
    |> List.filter (fun (entry : Log.Ring.entry) ->
      String.equal entry.module_name "LaneAddon"
      && Yojson.Safe.Util.(member "installation_id" entry.details) = `String installation_id) in
  Eio.Time.with_timeout_exn clock 10. (fun () ->
    let rec loop () =
      let found = entries () in
      if List.length found >= count then found else (Eio.Time.sleep clock 0.01; loop ()) in
    loop ())

let test_container_stderr_is_kept_per_installation () = with_fixture (fun env sw dir docker ->
  let worker = unwrap (start ~installation_id:"stderr-installation" ~instance_id:"stderr-instance"
    env sw dir docker "stderr") in
  let clock = Eio.Stdenv.clock env in
  let running = stderr_entries clock ~installation_id:"stderr-installation" ~count:7 in
  check int "a line still open while the worker runs is not logged yet" 7 (List.length running);
  unwrap (Worker.stop worker);
  ignore (Worker.await_exit worker : Eio.Process.exit_status);
  let logged = stderr_entries clock ~installation_id:"stderr-installation" ~count:8 in
  let detail name (entry : Log.Ring.entry) =
    Yojson.Safe.Util.(member name entry.details) in
  check (list string) "each stderr line is one entry, after its installation"
    ["stderr-installation: container stderr line";
     "stderr-installation: " ^ String.make Masc.Lane_addon_worker_output.max_line_bytes 'x';
     "stderr-installation: an error";
     "stderr-installation: a warning";
     "stderr-installation: information";
     "stderr-installation: <8>not a priority";
     "stderr-installation: ERROR in words only";
     "stderr-installation: last line without newline"]
    (List.map (fun (entry : Log.Ring.entry) -> entry.message) logged);
  check (list string) "a line's level is the priority it names, never its wording"
    ["INFO"; "INFO"; "ERROR"; "WARN"; "INFO"; "INFO"; "INFO"; "INFO"]
    (List.map (fun (entry : Log.Ring.entry) -> Log.level_to_string entry.level) logged);
  check (list int) "bytes past the line bound are counted, not kept"
    [0; 5000 - Masc.Lane_addon_worker_output.max_line_bytes; 0; 0; 0; 0; 0; 0]
    (List.map (fun entry -> Yojson.Safe.Util.to_int (detail "dropped_bytes" entry)) logged);
  check bool "every entry names the instance, the engine and the stream" true
    (List.for_all (fun entry ->
       detail "instance_id" entry = `String "stderr-instance"
       && detail "worker" entry = `String "docker"
       && detail "stream" entry = `String "stderr") logged))

let test_structured_observation_and_exact_removal () = with_fixture (fun env sw dir docker ->
  let first = unwrap (start env sw dir docker "good") in
  let second = unwrap (start env sw dir docker "good") in
  let output = unwrap (observe first "good") in
  check int "structured rows decoded despite non-JSON text" 0 (List.length output.rows);
  let config = Yojson.Safe.from_file (Filename.concat dir (Worker.container_id first ^ ".json")) in
  let args = config |> Yojson.Safe.Util.member "argv" |> Yojson.Safe.Util.to_list
    |> List.map Yojson.Safe.Util.to_string in
  check bool "read-only mount requested" true
    (List.mem ("type=bind,src=" ^ dir ^ ",dst=/addon,readonly") args);
  check bool "no host network" true (List.mem "none" args);
  unwrap (Worker.stop first);
  check bool "exact container removed" false
    (Sys.file_exists (Filename.concat dir (Worker.container_id first ^ ".json")));
  ignore (unwrap (observe second "good"));
  unwrap (Worker.stop first);
  unwrap (Worker.stop second))

let test_host_result_continuations_cross_the_real_worker_port () = with_fixture (fun env sw dir docker ->
  let module Delivery = Masc.Lane_addon_host_delivery in
  let module Host = Masc.Lane_addon_host_request in
  let module Store = Masc.Lane_addon_store in
  let decode = function
    | Ok value -> value
    | Error (Delivery.Refused detail | Storage_failed detail) -> fail detail in
  let host_package mode = {(package dir mode) with
    exact_outputs=[{Types.name="author"; schema=`Assoc ["type", `String "object"];
      request_schema=Types.Package_schema_only}]} in
  let start_host mode instance_id = Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id ~package:(host_package mode) ~docker_command:docker () in
  check bool "missing result control port refuses initialization" true
    (Result.is_error (start_host "host_missing" "missing-host-port"));
  let worker = unwrap (start_host "host" "host-owner") in
  let store = Store.create ~root:(Filename.concat dir "store") in
  let owner : Delivery.owner = {holder=Delivery.Instance "host-owner";
    authority=`Assoc ["grant", `String "original-operator-board-grant"]} in
  let member = Yojson.Safe.Util.member in
  let text key json = member key json |> Yojson.Safe.Util.to_string in
  let integer key json = member key json |> Yojson.Safe.Util.to_int in
  let request : Host.t = Read_records {request_id="page"; source_id="board"; start=Masc.Lane_addon_records.From_beginning} in
  let listing request =
    write (Filename.concat dir "host-listing.json")
      (Yojson.Safe.to_string (`Assoc ["requests", `List [Host.to_json request]]));
    match unwrap (Worker.host_requests worker ~after:None) |> Host.listing_of_json with
    | Ok [request] -> request
    | Ok _ | Error _ -> fail "worker did not return the exact host request" in
  let request = listing request in
  let result = `Assoc ["status", `String "records"; "source_id", `String "board";
    "records", `List [`Assoc ["body", `String (String.make 12000 'x')]];
    "next_cursor", `String "after-giant-record"; "complete", `Bool false] in
  let send request result =
    let arguments = decode (Delivery.arguments ~store ~owner ~request ~max_bytes:4096 ~result) in
    check bool "full worker result arguments fit the frame" true
      (String.length (Yojson.Safe.to_string arguments) <= 4096);
    check bool "worker accepted the result" true
      (Host.accepted_of_json (unwrap (Worker.host_result worker ~arguments)) = Ok true);
    member "result" arguments in
  let retained = send request result in
  check string "cursor survives oversized replacement" "after-giant-record" (text "next_cursor" retained);
  check bool "reference is not complete delivery" true (member "complete" retained = `Bool false);
  let sha256 = text "retained_sha256" retained in
  let bytes = Yojson.Safe.to_string result in
  check string "advertised digest names exactly the retained JSON" (Store.digest bytes) sha256;
  check bool "that JSON was actually persisted" true
    (Store.read_blob store (Store.blob_reference bytes) = Ok bytes);
  let captured = Buffer.create (String.length bytes) in
  let rec read offset =
    let id = "part-" ^ string_of_int offset in
    let request = listing (Host.Read_result {request_id=id; original_request_id="page";
      source_id=Some "board"; sha256; offset}) in
    let chunk = decode (Delivery.read ~store ~owner ~request_id:id ~original_request_id:"page"
      ~source_id:(Some "board") ~sha256 ~offset ~max_bytes:4096) |> send request in
    Buffer.add_string captured (Base64.decode_exn (text "content" chunk));
    let next = integer "next_offset" chunk in
    if member "eof" chunk <> `Bool true then (
      check bool "each nonterminal read progresses" true (next>offset); read next) in
  read 0;
  check string "worker path reassembles the whole original result" bytes (Buffer.contents captured);
  let other_owner = {owner with holder=Delivery.Instance "same-content-owner"} in
  ignore (decode (Delivery.arguments ~store ~owner:other_owner ~request ~max_bytes:4096 ~result));
  Buffer.clear captured;
  read 0;
  check string "another instance publishing identical bytes preserves the first continuation"
    bytes (Buffer.contents captured);
  let refused value = match value with Error (Delivery.Refused _) -> true | Ok _ | Error (Storage_failed _) -> false in
  let continuation ?(owner=owner) ?(source_id=Some "board") ?(digest=sha256) ?(original_request_id="page") () =
    Delivery.read ~store ~owner ~request_id:"refused" ~original_request_id ~source_id
      ~sha256:digest ~offset:0 ~max_bytes:4096 in
  check bool "another instance cannot use the digest" true
    (refused (continuation ~owner:{owner with holder=Delivery.Instance "another-instance"} ()));
  check bool "changed grant authority cannot use the original result" true
    (refused (continuation ~owner:{owner with authority=`Assoc []} ()));
  check bool "another source cannot borrow the original request" true
    (refused (continuation ~source_id:(Some "private-board") ()));
  check bool "another digest cannot borrow the original request" true
    (refused (continuation ~digest:(String.make 64 '0') ()));
  check bool "an unretained request grants no hash access" true
    (refused (continuation ~original_request_id:"unknown" ()));
  let kept grant : Delivery.owner = {holder=Delivery.Installation "kept"; authority=`String grant} in
  let deliver_kept grant = Delivery.arguments ~store ~owner:(kept grant) ~request ~max_bytes:4096 ~result in
  ignore (decode (deliver_kept "first"));
  check bool "an installation reads its own result" false (refused (continuation ~owner:(kept "first") ()));
  check bool "changed grants of one installation cannot use its earlier result" true
    (refused (continuation ~owner:(kept "second") ()));
  check bool "the same request is answered again under the changed grants" true
    (Result.is_ok (deliver_kept "second"));
  let changed : Host.t = Read_records {request_id="page"; source_id="private-board"; start=Masc.Lane_addon_records.From_beginning} in
  check bool "request-id reuse cannot replace its original source" true
    (refused (Delivery.arguments ~store ~owner ~request:changed ~max_bytes:4096 ~result));
  let replay = send request (`Assoc ["changed", `Bool true]) in
  check string "a relisted original request retains its first result" sha256 (text "retained_sha256" replay);
  List.iter (fun directory ->
    let root = Filename.concat dir directory in
    Unix.mkdir root 0o700;
    let failed_store = Store.create ~root:(Filename.concat root "store") in
    Unix.mkdir (Store.root failed_store) 0o700;
    write (Filename.concat (Store.root failed_store) directory) "not-a-directory";
    match Delivery.arguments ~store:failed_store ~owner ~request ~max_bytes:4096 ~result with
    | Error (Delivery.Storage_failed _) -> ()
    | Ok _ | Error (Refused _) -> fail "retention failure must not advertise a result") ["evidence"; "host-results"];
  unwrap (Worker.stop worker))

let test_hanging_observation_is_optional_and_detachable () = with_fixture (fun env sw dir docker ->
  let worker = unwrap (start env sw dir docker "good") in
  let other = unwrap (start env sw dir docker "good") in
  let blocked = Eio.Fiber.fork_promise ~sw (fun () -> observe worker "hang") in
  await_marker (Eio.Stdenv.clock env)
    (Filename.concat dir (Worker.container_id worker ^ ".blocked"));
  (* This independent owner completes before the deliberately blocked call is
     released. No elapsed-time guess is counted as forward progress. *)
  ignore (unwrap (observe other "good"));
  unwrap (Worker.stop worker);
  check bool "blocked observation ends as failure" true
    (Result.is_error (Eio.Promise.await_exn blocked));
  ignore (unwrap (observe other "good"));
  unwrap (Worker.stop other))

let test_initialize_can_be_detached () = with_fixture (fun env sw dir docker ->
  let created, resolver = Eio.Promise.create () in
  let starting = Eio.Fiber.fork_promise ~sw (fun () ->
    Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"starting-test"
      ~package:(package dir "hang_initialize") ~docker_command:docker
      ~on_created:(Eio.Promise.resolve resolver) ()) in
  let worker = Eio.Promise.await created in
  await_marker (Eio.Stdenv.clock env)
    (Filename.concat dir (Worker.container_id worker ^ ".blocked"));
  unwrap (Worker.stop worker);
  check bool "unresponsive initialize stops" true
    (Result.is_error (Eio.Promise.await_exn starting)))

let test_resource_refusal_and_bounded_reply () = with_fixture (fun env sw dir docker ->
  check bool "unapplied resource limit refuses attach" true
    (Result.is_error (start env sw dir docker "unlimited"));
  let worker = unwrap (start env sw dir docker "good") in
  check bool "isError is not a successful observation" true
    (Result.is_error (observe worker "error"));
  check bool "oversized MCP reply rejected" true
    (Result.is_error (observe worker "oversize"));
  unwrap (Worker.stop worker);
  check bool "all owned containers removed" false
    (Array.exists (fun name -> Filename.check_suffix name ".json") (Sys.readdir dir)))

let test_cleanup_failure_can_be_retried () = with_fixture (fun env sw dir docker ->
  let worker = unwrap (start env sw dir docker "good") in
  let marker = Filename.concat dir (Worker.container_id worker ^ ".refuse-remove") in
  write marker "blocked";
  check bool "failed cleanup is reported" true (Result.is_error (Worker.stop worker));
  check bool "scope remains usable" true (Eio.Switch.get_error sw = None);
  Sys.remove marker;
  unwrap (Worker.stop worker))

let test_restart_cleanup_requires_exact_owner () = with_fixture (fun env sw dir docker ->
  let worker = unwrap (start ~instance_id:"worker-test" env sw dir docker "good") in
  let recover instance_id = Worker.recover_stop ~engine:docker_engine_a ~clock:(Eio.Stdenv.clock env)
      ~control_timeout_sec ~mgr:(Eio.Stdenv.process_mgr env)
      ~instance_id ~container_id:(Some (Worker.container_id worker))
      ~docker_command:docker () in
  check bool "another binding cannot remove this container" true
    (Result.is_error (recover "different-owner"));
  ignore (unwrap (observe worker "good"));
  unwrap (recover "worker-test");
  unwrap (recover "worker-test");
  unwrap (Worker.stop worker))

let test_restart_without_create_receipt () = with_fixture (fun env sw dir docker ->
  let instance_id = "lost-create-receipt" in
  let worker = unwrap (start ~instance_id env sw dir docker "good") in
  let other = unwrap (start env sw dir docker "good") in
  let recover () = Worker.recover_stop ~engine:docker_engine_a ~clock:(Eio.Stdenv.clock env)
      ~control_timeout_sec ~mgr:(Eio.Stdenv.process_mgr env)
      ~instance_id ~container_id:None ~docker_command:docker () in
  unwrap (recover ());
  check bool "container is found without a retained create response" false
    (Sys.file_exists (Filename.concat dir (Worker.container_id worker ^ ".json")));
  ignore (unwrap (observe other "good"));
  unwrap (recover ());
  unwrap (Worker.stop worker);
  unwrap (Worker.stop other))

let test_name_collision_preserves_foreign_owner () = with_fixture (fun env sw dir docker ->
  let instance_id = "unpersisted-receipt" in
  let worker = unwrap (start ~instance_id env sw dir docker "good") in
  let path = Filename.concat dir (Worker.container_id worker ^ ".json") in
  let original = Yojson.Safe.from_file path in
  let changed = match original with
    | `Assoc fields -> `Assoc (("Config", `Assoc ["Labels",
        `Assoc ["masc.lane.instance", `String "foreign-owner"]])
        :: List.remove_assoc "Config" fields)
    | _ -> fail "expected fixture container object" in
  write path (Yojson.Safe.to_string changed);
  let recover () = Worker.recover_stop ~engine:docker_engine_a ~clock:(Eio.Stdenv.clock env)
      ~control_timeout_sec ~mgr:(Eio.Stdenv.process_mgr env)
      ~instance_id ~container_id:None ~docker_command:docker () in
  (* A name held by another owner means this binding's create never landed, so
     recovery has nothing to remove and owes nothing; it must not touch the
     foreign container. *)
  unwrap (recover ());
  check bool "foreign owner survives recovery" true (Sys.file_exists path);
  (match start ~instance_id env sw dir docker "good" with
   | Error (Worker.Lifecycle (Masc.Lane_addon_lifecycle.Slot_foreign {instance = Some "foreign-owner"; _})) -> ()
   | Ok _ | Error _ -> fail "a foreign holder of the name must be refused as Slot_foreign");
  check bool "foreign container remains after failed start cleanup" true (Sys.file_exists path);
  ignore (unwrap (observe worker "good"));
  write path (Yojson.Safe.to_string original);
  unwrap (Worker.stop worker))

let test_absence_requires_available_daemon () = with_fixture (fun env _sw dir docker ->
  let recover container_id = Worker.recover_stop ~engine:docker_engine_a ~clock:(Eio.Stdenv.clock env)
      ~control_timeout_sec ~mgr:(Eio.Stdenv.process_mgr env)
      ~instance_id:"not-created" ~container_id ~docker_command:docker () in
  unwrap (recover None);
  let marker = Filename.concat dir "daemon-unavailable" in
  write marker "unavailable";
  check bool "lost receipt plus unavailable daemon is not absence" true
    (Result.is_error (recover None));
  check bool "known ID plus unavailable daemon is not absence" true
    (Result.is_error (recover (Some (String.make 64 'a'))));
  Sys.remove marker;
  unwrap (recover None))

let test_recovery_control_command_times_out () = with_fixture (fun env _sw dir docker ->
  let marker = Filename.concat dir "hang-control" in
  write marker "hang";
  let clock = Eio.Stdenv.clock env in
  let started_at = Eio.Time.now clock in
  let result = Worker.recover_stop ~engine:docker_engine_a ~clock ~control_timeout_sec:0.05
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"not-created"
      ~container_id:None ~docker_command:docker () in
  check bool "hung control command is reported" true (Result.is_error result);
  check bool "timeout names the failed control operation" true
    (match result with
     | Error error ->
         String.ends_with ~suffix:"timed out after 0.05 seconds"
           (Worker.error_to_string error)
     | Ok () -> false);
  check bool "control timeout returns promptly" true
    (Eio.Time.now clock -. started_at < 1.);
  Sys.remove marker;
  (* The post-cleanup recover_stop spawns a fresh fixture python under
     runner load. Cold spawns measured 0-1 ms on an idle 5-core box, but the
     two observed CI failures (run 35991632408, run 36211317914) both landed
     in busy windows, so the second call keeps the suite's own
     control_timeout_sec ceiling instead of inheriting the deliberately
     starved 0.05 one. The hung-command assertions above stay unchanged. *)
  unwrap (Worker.recover_stop ~engine:docker_engine_a ~clock ~control_timeout_sec:1.
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"not-created"
    ~container_id:None ~docker_command:docker ()))

let test_failed_create_receipt_cleans_only_owned_container () = with_fixture (fun env sw dir docker ->
  let other = unwrap (start env sw dir docker "good") in
  let notified = ref false in
  let result = Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"receipt-lost"
      ~package:(package dir "lost_create_response") ~docker_command:docker
      ~on_created:(fun _ -> notified := true) () in
  check bool "invalid create receipt is reported" true (Result.is_error result);
  check bool "identity callback has not run" false !notified;
  check int "only unrelated container remains" 1
    (Array.fold_left (fun count name ->
      if Filename.check_suffix name ".json" then count + 1 else count) 0 (Sys.readdir dir));
  ignore (unwrap (observe other "good"));
  unwrap (Worker.stop other))


let test_a_create_that_lands_late_is_removed_when_the_switch_is_released () = with_fixture (fun env _sw dir docker ->
  let containers () = Array.to_list (Sys.readdir dir)
    |> List.filter (fun name -> Filename.check_suffix name ".json") in
  Eio.Switch.run (fun sw ->
    check bool "a create that timed out is reported" true
      (Result.is_error (start env sw dir docker "late_create"));
    (* The failed start already looked for the container by name and found
       nothing; the daemon creates it only after that look. *)
    check int "the container landed after the first absence check" 1 (List.length (containers ())));
  check int "releasing the switch looks again and removes it" 0 (List.length (containers ())))

let test_engine_identity_comes_from_the_info_command () = with_fixture (fun env _sw dir docker ->
  let read () = Worker.read_engine ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
    ~mgr:(Eio.Stdenv.process_mgr env) ~runtime:Types.Docker ~docker_command:docker () in
  check bool "default fixture engine is read" true (read () = Ok docker_engine_a);
  write (Filename.concat dir "engine-id") "fixture-engine-b\n";
  check bool "a different engine answers with its own identity" true
    (read () = Ok (Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine-b"));
  let marker = Filename.concat dir "daemon-unavailable" in
  write marker "down";
  (match read () with
   | Error (Worker.Engine_fault {runtime = Types.Docker; fault = Masc.Lane_addon_lifecycle.Unreachable _}) -> ()
   | Ok _ | Error _ -> fail "a daemon that exits non-zero must be Unreachable, not an identity");
  Sys.remove marker)

let test_apple_engine_identity_is_the_service_app_root () = with_apple_fixture (fun env _sw dir command ->
  let read () = Worker.read_engine ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
    ~mgr:(Eio.Stdenv.process_mgr env) ~runtime:Types.Apple_container ~container_command:command () in
  check bool "service root identifies the Apple engine" true
    (read () = Ok (Masc.Lane_addon_lifecycle.Apple_app_root "/fixture/app-root-a"));
  write (Filename.concat dir "info-unavailable") "down";
  (match read () with
   | Error (Worker.Engine_fault {runtime = Types.Apple_container; fault = Masc.Lane_addon_lifecycle.Unreachable _}) -> ()
   | Ok _ | Error _ -> fail "an Apple service that exits non-zero must be Unreachable"))

(* Apple container takes the name the host gives as the container ID and
   refuses one longer than 63 characters; Docker prints a 64-digit ID. *)
let test_apple_container_names_fit_the_engine () =
  let module Engine = Masc.Lane_addon_engine in
  let module Worker_state = Masc.Lane_addon_worker_state in
  let apple = Engine.owned_name Types.Apple_container "instance-a" in
  check int "Apple instance name fits a DNS label" 63 (String.length apple);
  check bool "Apple instance name is an Apple container ID" true (Engine.valid_id Types.Apple_container apple);
  check bool "Apple instance name is not a Docker container ID" false (Engine.valid_id Types.Docker apple);
  check bool "two instances get two Apple names" false
    (String.equal apple (Engine.owned_name Types.Apple_container "instance-b"));
  (match Worker_state.container_name_of_identity ~runtime:Types.Apple_container
           {|["/workspace","installation","package"]|} with
   | Ok writer ->
       check int "Apple writer name fits a DNS label" 63 (String.length writer);
       check bool "Apple writer name is an Apple container ID" true (Engine.valid_id Types.Apple_container writer)
   | Error detail -> fail detail);
  let docker = Engine.owned_name Types.Docker "instance-a" in
  check bool "Docker instance name keeps its prefix and full digest" true
    (String.starts_with ~prefix:"masc-lane-" docker && String.length docker = 74);
  let docker_id = String.make 64 'a' in
  check bool "a 64-digit ID is a Docker container ID" true (Engine.valid_id Types.Docker docker_id);
  check bool "a 64-digit name is not an Apple container ID" false (Engine.valid_id Types.Apple_container docker_id)

let test_engine_identity_parsing_has_no_default () =
  let module Engine = Masc.Lane_addon_engine in
  let module Lifecycle = Masc.Lane_addon_lifecycle in
  let unreadable = function Error (Lifecycle.Identity_unreadable _) -> true | Ok _ | Error (Lifecycle.Unreachable _) -> false in
  let unreachable = function Error (Lifecycle.Unreachable _) -> true | Ok _ | Error (Lifecycle.Identity_unreadable _) -> false in
  check bool "blank Docker ID is unreadable" true (unreadable (Engine.engine_of_info Types.Docker "  \n"));
  check bool "Docker ID with embedded whitespace is unreadable" true
    (unreadable (Engine.engine_of_info Types.Docker "two words"));
  check bool "oversized Docker ID is unreadable" true
    (unreadable (Engine.engine_of_info Types.Docker (String.make 300 'a')));
  check bool "Docker ID is trimmed" true
    (Engine.engine_of_info Types.Docker "abc-123\n" = Ok (Lifecycle.Docker_engine "abc-123"));
  check bool "Apple malformed status is unreadable" true
    (unreadable (Engine.engine_of_info Types.Apple_container "not json"));
  check bool "Apple status without a root is unreadable" true
    (unreadable (Engine.engine_of_info Types.Apple_container {|{"status":"running"}|}));
  check bool "Apple relative root is unreadable" true
    (unreadable (Engine.engine_of_info Types.Apple_container {|{"status":"running","paths":{"appRoot":"relative"}}|}));
  check bool "Apple root printed at the top level by a CLI before 1.4.1 is unreadable" true
    (unreadable (Engine.engine_of_info Types.Apple_container {|{"status":"running","appRoot":"/root"}|}));
  check bool "Apple stopped service is unreachable" true
    (unreachable (Engine.engine_of_info Types.Apple_container {|{"status":"stopped","paths":{"appRoot":"/root"}}|}));
  check bool "Apple running service is its root" true
    (Engine.engine_of_info Types.Apple_container {|{"status":"running","paths":{"appRoot":"/root"}}|}
     = Ok (Lifecycle.Apple_app_root "/root"));
  (* The output of container 1.6.1, with the other fields kept and values shortened. *)
  check bool "Apple 1.6.1 status is its root" true
    (Engine.engine_of_info Types.Apple_container
       {|{"client":{"appName":"container","version":"1.6.1"},"host":{"architecture":"arm64","cpus":16},"paths":{"appRoot":"/Users/u/Library/Application Support/com.apple.container/","installRoot":"/opt/homebrew/Cellar/container/1.6.1/"},"resources":{"containersRunning":0,"images":1},"server":{"appName":"container-apiserver","version":"1.6.1"},"status":"running"}|}
     = Ok (Lifecycle.Apple_app_root "/Users/u/Library/Application Support/com.apple.container/"))

(* A container with a blank label would otherwise reach the Slot_foreign record
   as [Some ""], which the record's own decoder refuses: the failure could be
   written and then not read back. *)
let test_a_blank_label_reads_as_no_label () =
  let module Engine = Masc.Lane_addon_engine in
  let module Lifecycle = Masc.Lane_addon_lifecycle in
  let module Slot = Masc.Lane_addon_slot in
  let id = String.make 64 'a' in
  let docker labels = Printf.sprintf
    {|[{"Id":"%s","Name":"/slot","State":{"Status":"exited"},"Config":{"Labels":%s}}]|} id labels in
  let apple labels = Printf.sprintf
    {|[{"id":"slot","status":"stopped","configuration":{"id":"slot","labels":%s}}]|} labels in
  let held runtime raw = match Engine.held_of_inspect runtime raw with
    | Ok held -> held
    | Error detail -> failf "inspection did not read: %s" detail in
  let blank = {|{"masc.lane.instance":"","masc.lane.state.owner":"  "}|} in
  let named = {|{"masc.lane.instance":"incarnation","masc.lane.state.owner":"owner"}|} in
  List.iter (fun (label, held) ->
    check bool (label ^ ": blank labels read as absent") true
      (held.Engine.instance = None && held.Engine.state_owner = None))
    [ "docker", held Types.Docker (docker blank); "apple", held Types.Apple_container (apple blank) ];
  List.iter (fun (label, held) ->
    check bool (label ^ ": real labels are kept") true
      (held.Engine.instance = Some "incarnation" && held.Engine.state_owner = Some "owner"))
    [ "docker", held Types.Docker (docker named); "apple", held Types.Apple_container (apple named) ];
  check bool "a label that is not text is still refused" true
    (Result.is_error (Engine.held_of_inspect Types.Docker (docker {|{"masc.lane.instance":7}|})));
  (match Slot.classify ~instance_id:"new" ~mine:(Some "owner") ~is_live_instance:(fun _ -> false)
           (held Types.Docker (docker blank)) with
   | Slot.Foreign holder ->
       check bool "the holder's record reads back" true
         (Lifecycle.failure_of_json (Lifecycle.failure_to_json (Lifecycle.Slot_foreign holder))
          = Ok (Lifecycle.Slot_foreign holder))
   | Slot.Mine | Slot.Predecessor _ -> fail "a container with blank labels belongs to nobody")

let test_start_is_refused_before_create_when_the_engine_is_unreachable () =
  with_fixture (fun env sw dir docker ->
    (* Only the identity command fails. Every other control command would
       succeed, so a create that is attempted anyway would leave a container. *)
    write (Filename.concat dir "info-unavailable") "down";
    (match start env sw dir docker "good" with
     | Error (Worker.Engine_fault {fault = Masc.Lane_addon_lifecycle.Unreachable _; _}) -> ()
     | Ok _ | Error _ -> fail "start must report the typed engine fault");
    check int "no container was created" 0
      (Array.fold_left (fun count name ->
        if Filename.check_suffix name ".json" then count + 1 else count) 0 (Sys.readdir dir)))


let docker_engine_b = Masc.Lane_addon_lifecycle.Docker_engine "fixture-engine-b"
let container_files dir =
  Array.fold_left (fun count name ->
    if Filename.check_suffix name ".json" then count + 1 else count) 0 (Sys.readdir dir)
let switch_engine dir id = write (Filename.concat dir "engine-id") id

let recover_on env dir docker ~engine ~instance_id container_id =
  Worker.recover_stop ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id ~container_id ~engine
    ~docker_command:docker ()

let is_mismatch ~recorded ~observed = function
  | Error (Worker.Lifecycle (Masc.Lane_addon_lifecycle.Engine_mismatch {recorded = r; observed = o})) ->
      r = recorded && o = Masc.Lane_addon_lifecycle.Other_engine observed
  | Ok _ | Error _ -> false

(* The incident: the CLI is pointed at another daemon, which has no such
   container and says so with exit 0 for a listing. That answer is not a
   release, and the container is still on the first daemon. *)
let test_a_different_engine_cannot_confirm_a_release () = with_fixture (fun env sw dir docker ->
  let worker = unwrap (start ~instance_id:"engine-test" env sw dir docker "good") in
  let id = Worker.container_id worker in
  let container = Filename.concat dir (id ^ ".json") in
  switch_engine dir "fixture-engine-b";
  check bool "recovery by exact ID is refused on another engine" true
    (is_mismatch ~recorded:docker_engine_a ~observed:docker_engine_b
       (recover_on env dir docker ~engine:docker_engine_a ~instance_id:"engine-test" (Some id)));
  check bool "recovery by name is refused on another engine" true
    (is_mismatch ~recorded:docker_engine_a ~observed:docker_engine_b
       (recover_on env dir docker ~engine:docker_engine_a ~instance_id:"engine-test" None));
  check bool "stopping the live worker is refused on another engine" true
    (is_mismatch ~recorded:docker_engine_a ~observed:docker_engine_b (Worker.stop worker));
  check bool "the container is still there after every refused release" true (Sys.file_exists container);
  switch_engine dir "fixture-engine-a";
  unwrap (Worker.stop worker);
  check bool "the recorded engine releases it" false (Sys.file_exists container))

let test_an_engine_that_changes_during_a_query_does_not_confirm_absence () =
  with_fixture (fun env _sw dir docker ->
    (* The listing answers "none" and the context changes while it does. *)
    write (Filename.concat dir "flip-on-ls") "flip";
    check bool "an absence read while the engine changed is refused" true
      (is_mismatch ~recorded:docker_engine_a ~observed:docker_engine_b
         (recover_on env dir docker ~engine:docker_engine_a ~instance_id:"nothing-created"
            (Some (String.make 64 'a')))))

let test_an_unreadable_engine_identity_is_not_the_recorded_one () =
  with_fixture (fun env _sw dir docker ->
    write (Filename.concat dir "engine-id") "two words";
    match recover_on env dir docker ~engine:docker_engine_a ~instance_id:"nothing-created" None with
    | Error (Worker.Lifecycle (Masc.Lane_addon_lifecycle.Engine_mismatch
        {observed = Masc.Lane_addon_lifecycle.Unreadable_engine _; _})) -> ()
    | Ok _ | Error _ -> fail "an engine that cannot name itself must not confirm absence")

let test_the_engine_is_recorded_before_the_first_create () = with_fixture (fun env sw dir docker ->
  let seen = ref None in
  let worker = unwrap (Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"record-first" ~package:(package dir "good")
    ~docker_command:docker
    ~on_engine:(fun engine -> seen := Some (engine, container_files dir); Ok ()) ()) in
  check bool "the recorded engine is the one that answered, with no container yet" true
    (!seen = Some (docker_engine_a, 0));
  unwrap (Worker.stop worker);
  check int "a start whose engine cannot be recorded creates nothing" 0
    (match Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
       ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"record-fails" ~package:(package dir "good")
       ~docker_command:docker ~on_engine:(fun _ -> Error "disk full") () with
     | Error (Worker.Lifecycle (Masc.Lane_addon_lifecycle.Persistence_failed _)) -> container_files dir
     | Ok _ | Error _ -> fail "an unrecorded engine must stop the start before create"))


module Lifecycle = Masc.Lane_addon_lifecycle
module Slot_state = Masc.Lane_addon_worker_state

let slot_owner dir =
  match Slot_state.create_owner ~workspace_root:dir ~installation_id:"slot-installation"
      ~package_id:(package dir "good").id with
  | Ok owner -> owner | Error message -> fail message

let container_path dir worker = Filename.concat dir (Worker.container_id worker ^ ".json")
let read_container path = match Yojson.Safe.from_file path with
  | `Assoc fields -> fields | _ -> fail "expected a fixture container"
let labels_of path = match List.assoc "Config" (read_container path) with
  | `Assoc config -> (match List.assoc "Labels" config with
      | `Assoc labels -> List.map (fun (key, value) -> key, Yojson.Safe.Util.to_string value) labels
      | _ -> fail "labels")
  | _ -> fail "config"
(* What a server that died abruptly leaves behind: its container, stopped. *)
let leave_exited path =
  write path (Yojson.Safe.to_string (`Assoc (("State", `Assoc ["Status", `String "exited"])
    :: List.remove_assoc "State" (read_container path))))
let relabel path labels =
  let config = match List.assoc "Config" (read_container path) with
    | `Assoc config -> config | _ -> fail "config" in
  write path (Yojson.Safe.to_string (`Assoc (("Config", `Assoc (("Labels",
    `Assoc (List.map (fun (key, value) -> key, `String value) labels)) :: List.remove_assoc "Labels" config))
    :: List.remove_assoc "Config" (read_container path))))

let start_writer ?is_live_instance env sw dir docker ~owner instance_id =
  Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id
    ~package:{ (package dir "good") with state_storage = Types.Persistent }
    ~state_owner:owner ~docker_command:docker ?is_live_instance ()

(* The incident: the server died and left an exited container holding the
   shared writer name. A new incarnation clears it by exact ID and starts. *)
let test_a_dead_predecessor_is_cleared_from_the_writer_slot () = with_fixture (fun env sw dir docker ->
  let owner = slot_owner dir in
  let dead = unwrap (start_writer env sw dir docker ~owner "dead-writer") in
  let dead_path = container_path dir dead in
  leave_exited dead_path;
  let fresh = unwrap (start_writer env sw dir docker ~owner
    ~is_live_instance:(fun id -> String.equal id "new-writer") "new-writer") in
  check bool "the dead predecessor was removed" false (Sys.file_exists dead_path);
  check bool "the new incarnation holds the slot" true (Sys.file_exists (container_path dir fresh));
  let labels = labels_of (container_path dir fresh) in
  check (option string) "the new container names its incarnation" (Some "new-writer")
    (List.assoc_opt "masc.lane.instance" labels);
  check (option string) "the new container names its state owner" (Some (Slot_state.identity owner))
    (List.assoc_opt "masc.lane.state.owner" labels);
  check bool "the persistent state volume was not touched" true
    (Sys.file_exists (Filename.concat dir (Slot_state.volume_name owner ^ ".volume")));
  ignore (unwrap (observe fresh "good"));
  unwrap (Worker.stop fresh))

let slot_foreign_instance = function
  | Error (Worker.Lifecycle (Lifecycle.Slot_foreign holder)) -> Some holder
  | Ok _ | Error _ -> None

let test_a_live_sibling_is_never_removed_from_the_writer_slot () = with_fixture (fun env sw dir docker ->
  let owner = slot_owner dir in
  let live = unwrap (start_writer env sw dir docker ~owner "live-writer") in
  let refused = start_writer env sw dir docker ~owner
    ~is_live_instance:(fun id -> List.mem id ["live-writer"; "new-writer"]) "new-writer" in
  check (option string) "the refusal names the live sibling" (Some "live-writer")
    (Option.bind (slot_foreign_instance refused) (fun (holder : Lifecycle.holder) -> holder.instance));
  check bool "the live sibling's container is untouched" true (Sys.file_exists (container_path dir live));
  ignore (unwrap (observe live "good"));
  unwrap (Worker.stop live))

let test_a_foreign_holder_of_the_writer_slot_is_refused_and_named () = with_fixture (fun env sw dir docker ->
  let owner = slot_owner dir in
  let first = unwrap (start_writer env sw dir docker ~owner "someone") in
  let path = container_path dir first in
  (* A container under the slot's name that does not carry this installation's
     state owner label is not a predecessor, however dead it looks. *)
  leave_exited path;
  relabel path ["masc.lane.instance", "someone"];
  let refused = start_writer env sw dir docker ~owner
    ~is_live_instance:(fun _ -> false) "new-writer" in
  (match slot_foreign_instance refused with
   | Some { Lifecycle.container_id; instance = Some "someone"; state_owner = None } ->
       check string "the refusal names the container" (Worker.container_id first) container_id
   | Some _ | None -> fail "the refusal must name the holder and its labels");
  check bool "the foreign container is untouched" true (Sys.file_exists path);
  (* Another installation's owner label, with a dead-looking incarnation, is just as foreign. *)
  relabel path ["masc.lane.instance", "someone"; "masc.lane.state.owner", "another installation"];
  (match slot_foreign_instance (start_writer env sw dir docker ~owner
     ~is_live_instance:(fun _ -> false) "new-writer") with
   | Some { Lifecycle.state_owner = Some "another installation"; _ } -> ()
   | Some _ | None -> fail "a container of another state owner must be refused");
  check bool "the other owner's container is untouched" true (Sys.file_exists path);
  relabel path ["masc.lane.instance", "someone"; "masc.lane.state.owner", Slot_state.identity owner];
  ignore (unwrap (observe first "good"));
  unwrap (Worker.stop first))

let test_an_unremovable_predecessor_is_reported_with_its_incarnation () = with_fixture (fun env sw dir docker ->
  let owner = slot_owner dir in
  let dead = unwrap (start_writer env sw dir docker ~owner "dead-writer") in
  let path = container_path dir dead in
  leave_exited path;
  let marker = Filename.concat dir (Worker.container_id dead ^ ".refuse-remove") in
  write marker "blocked";
  (match start_writer env sw dir docker ~owner ~is_live_instance:(fun _ -> false) "new-writer" with
   | Error (Worker.Lifecycle (Lifecycle.Slot_predecessor_unremovable {instance_id = "dead-writer"; _})) -> ()
   | Ok _ | Error _ -> fail "a predecessor whose removal is refused must be reported as unremovable");
  check bool "the predecessor survives the refused removal" true (Sys.file_exists path);
  Sys.remove marker;
  let fresh = unwrap (start_writer env sw dir docker ~owner ~is_live_instance:(fun _ -> false) "new-writer") in
  check bool "once removal works the next start clears it" false (Sys.file_exists path);
  unwrap (Worker.stop fresh))

let test_the_holder_condition_reads_the_container_it_was_refused_for () = with_fixture (fun env sw dir docker ->
  let owner = slot_owner dir in
  let live = unwrap (start_writer env sw dir docker ~owner "live-writer") in
  let holder = match slot_foreign_instance (start_writer env sw dir docker ~owner "new-writer") with
    | Some holder -> holder | None -> fail "the second start must be refused" in
  let changed () = Worker.holder_changed ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
    ~mgr:(Eio.Stdenv.process_mgr env) ~runtime:Types.Docker ~docker_command:docker holder in
  check bool "the same container with the same labels is not a change" false (changed ());
  relabel (container_path dir live) ["masc.lane.instance", "live-writer"];
  check bool "different labels are a change" true (changed ());
  unwrap (Worker.stop live);
  check bool "a removed container is a change" true (changed ()))

let test_an_apple_dead_predecessor_is_cleared_from_the_writer_slot () =
  with_apple_fixture (fun env sw dir command ->
    let owner = match Slot_state.create_owner ~workspace_root:dir ~installation_id:"apple-slot"
        ~package_id:"worker-test" with Ok value -> value | Error message -> fail message in
    let dead = unwrap (start_apple ~state_owner:owner ~instance_id:"dead-writer" env sw dir command "good") in
    let path = Filename.concat dir (Worker.container_id dead ^ ".json") in
    (* Apple reports a stopped container as stopped. *)
    let stopped = match Yojson.Safe.from_file path with
      | `Assoc fields -> `Assoc (("status", `String "stopped") :: List.remove_assoc "status" fields)
      | _ -> fail "expected a fixture container" in
    write path (Yojson.Safe.to_string stopped);
    let base = package dir "good" in
    let fresh = unwrap (Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"new-writer"
      ~package:{base with state_storage=Types.Persistent;
                execution=Types.Container {(container base) with runtime=Types.Apple_container;
                  resources=apple_resources base}}
      ~state_owner:owner ~is_live_instance:(fun id -> String.equal id "new-writer")
      ~container_command:command ()) in
    let labels = match List.assoc "configuration" (read_container path) with
      | `Assoc configuration -> (match List.assoc "labels" configuration with
          | `Assoc labels -> List.map (fun (key, value) -> key, Yojson.Safe.Util.to_string value) labels
          | _ -> fail "labels")
      | _ -> fail "configuration" in
    check (option string) "the Apple slot now belongs to the new incarnation" (Some "new-writer")
      (List.assoc_opt "masc.lane.instance" labels);
    check (option string) "and names its state owner" (Some (Slot_state.identity owner))
      (List.assoc_opt "masc.lane.state.owner" labels);
    ignore (unwrap (observe fresh "good"));
    unwrap (Worker.stop fresh))


let start_scoped ?state_owner env sw dir docker ?scope instance_id =
  Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id
    ~package:{ (package dir "good") with state_storage =
      (match state_owner with None -> Types.Ephemeral | Some _ -> Types.Persistent) }
    ?state_owner ?scope ~docker_command:docker ()

(* A server that died leaves containers no record names. The sweep finds them
   by the base-path scope label, removes the dead ones whose labels explain
   their names, and touches nothing of any other server. *)
let test_a_sweep_removes_only_the_dead_containers_of_its_own_base_path () = with_fixture (fun env sw dir docker ->
  let owner = slot_owner dir in
  let live = unwrap (start_scoped env sw dir docker ~scope:"scope-a" "live-one") in
  let dead_ephemeral = unwrap (start_scoped env sw dir docker ~scope:"scope-a" "dead-one") in
  let dead_writer = unwrap (start_scoped ~state_owner:owner env sw dir docker ~scope:"scope-a" "dead-writer") in
  let other_server = unwrap (start_scoped env sw dir docker ~scope:"scope-b" "dead-other") in
  let unscoped = unwrap (start_scoped env sw dir docker "dead-unscoped") in
  let tampered = unwrap (start_scoped env sw dir docker ~scope:"scope-a" "dead-tampered") in
  let stuck = unwrap (start_scoped env sw dir docker ~scope:"scope-a" "dead-stuck") in
  let path worker = container_path dir worker in
  (* A container whose name its labels do not explain was not named for them. *)
  write (path tampered) (Yojson.Safe.to_string (`Assoc (("Name", `String "/not-named-for-its-labels")
    :: List.remove_assoc "Name" (read_container (path tampered)))));
  write (Filename.concat dir (Worker.container_id stuck ^ ".refuse-remove")) "blocked";
  let swept = match Worker.sweep ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
      ~mgr:(Eio.Stdenv.process_mgr env) ~runtime:Types.Docker ~scope:"scope-a"
      ~is_live_instance:(fun id -> String.equal id "live-one") ~docker_command:docker () with
    | Ok items -> items
    | Error failure -> fail (Lifecycle.failure_to_string failure) in
  let verdict_of worker =
    match List.find_opt (fun (item : Masc.Lane_addon_slot.sweep_item) ->
      String.equal item.container_id (Worker.container_id worker)) swept with
    | Some item -> Some item.verdict
    | None -> None in
  let module Slot = Masc.Lane_addon_slot in
  check bool "a dead ephemeral container is removed" true (verdict_of dead_ephemeral = Some Slot.Removed);
  check bool "a dead writer is removed" true (verdict_of dead_writer = Some Slot.Removed);
  check bool "a live incarnation is left alone" true (verdict_of live = Some Slot.Live);
  check bool "a name the labels do not explain is refused and named" true
    (match verdict_of tampered with
     | Some (Slot.Refused (Lifecycle.Slot_foreign {instance = Some "dead-tampered"; _})) -> true
     | Some _ | None -> false);
  check bool "a removal the engine refuses is reported with its incarnation" true
    (match verdict_of stuck with
     | Some (Slot.Refused (Lifecycle.Slot_predecessor_unremovable {instance_id = "dead-stuck"; _})) -> true
     | Some _ | None -> false);
  check bool "another server's container is never listed" true
    (verdict_of other_server = None && verdict_of unscoped = None);
  List.iter (fun (label, worker, expected) ->
    check bool label expected (Sys.file_exists (path worker)))
    [ "dead ephemeral gone", dead_ephemeral, false; "dead writer gone", dead_writer, false;
      "live kept", live, true; "tampered kept", tampered, true; "stuck kept", stuck, true;
      "other base path kept", other_server, true; "unscoped kept", unscoped, true ];
  check bool "the state volume survives the sweep" true
    (Sys.file_exists (Filename.concat dir (Slot_state.volume_name owner ^ ".volume"))))

let test_a_sweep_touches_nothing_while_the_engine_does_not_answer () = with_fixture (fun env sw dir docker ->
  let dead = unwrap (start_scoped env sw dir docker ~scope:"scope-a" "dead-one") in
  write (Filename.concat dir "daemon-unavailable") "down";
  (match Worker.sweep ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
     ~mgr:(Eio.Stdenv.process_mgr env) ~runtime:Types.Docker ~scope:"scope-a"
     ~is_live_instance:(fun _ -> false) ~docker_command:docker () with
   | Error (Lifecycle.Engine_unreachable _) -> ()
   | Ok _ | Error _ -> fail "an engine that does not answer must stop the sweep as Engine_unreachable");
  Sys.remove (Filename.concat dir "daemon-unavailable");
  check bool "nothing was removed" true (Sys.file_exists (container_path dir dead)))

exception Owner_detached

let test_created_identity_precedes_blocked_inspection () = with_fixture (fun env sw dir docker ->
  let allocated, resolver = Eio.Promise.create () in
  let starting = Eio.Fiber.fork_promise ~sw (fun () ->
    try Eio.Switch.run (fun owner_sw ->
      Worker.start ~sw:owner_sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
        ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"inspect-test"
        ~package:(package dir "hang_inspect") ~docker_command:docker
        ~on_created:(fun worker -> Eio.Promise.resolve resolver (worker, owner_sw)) ())
    with Owner_detached -> Error Worker.Stopped) in
  let worker, owner_sw = Eio.Promise.await allocated in
  await_marker (Eio.Stdenv.clock env)
    (Filename.concat dir (Worker.container_id worker ^ ".blocked"));
  unwrap (Worker.stop worker);
  check bool "created container removed without waiting for inspect" false
    (Sys.file_exists (Filename.concat dir (Worker.container_id worker ^ ".json")));
  (* The binding owner retires its control CLI only after cleanup is proven. *)
  Eio.Switch.fail owner_sw Owner_detached;
  check bool "only binding startup is cancelled" true
    (Result.is_error (Eio.Promise.await_exn starting));
  check bool "primary switch remains active" true (Eio.Switch.get_error sw = None))

let test_world_action_artifact_ingress () = with_fixture (fun env sw dir docker ->
  let store = Masc.Lane_addon_store.create ~root:(Filename.concat dir "evidence-store") in
  let read_only = unwrap (Worker.start ~sw ~clock:(Eio.Stdenv.clock env)
    ~control_timeout_sec ~installation_id:"fixture-installation" ~mgr:(Eio.Stdenv.process_mgr env)
    ~instance_id:"artifact-observer" ~package:(package dir "artifacts")
    ~artifact_store:store ~docker_command:docker ()) in
  check bool "observation artifacts do not require an action port" false (Option.is_some (Worker.action_schema read_only));
  check int "read-only observer retains artifact evidence" 1
    (List.length (unwrap (observe read_only "good")).rows);
  let invocation = Yojson.Safe.from_file (Filename.concat dir (Worker.container_id read_only ^ ".arguments")) in
  check bool "read-only observation arguments retain their existing shape" true
    (Yojson.Safe.Util.member "context" invocation = `Null);
  unwrap (Worker.stop read_only);
  let no_store = unwrap (start env sw dir docker "artifacts") in
  check bool "artifact bytes without a host store are refused explicitly" true
    (Result.is_error (observe no_store "good"));
  unwrap (Worker.stop no_store);
  let instance_id = "artifact-instance" in
  let package = { (package dir "artifacts") with action_tool = Some "lane_act";
    contributions = [Types.Observe; Types.Act] } in
  let worker = unwrap (Worker.start ~sw ~clock:(Eio.Stdenv.clock env)
    ~control_timeout_sec ~installation_id:"fixture-installation" ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id
    ~package ~artifact_store:store ~docker_command:docker ()) in
  check bool "actual MCP action schema is discoverable" true (Option.is_some (Worker.action_schema worker));
  let output = unwrap (observe worker "good") in
  let reference = match output.rows with
    | [{Types.evidence=[reference];_}] -> reference | _ -> fail "expected one retained artifact reference" in
  let bytes = "\000\255\nframe-state" in
  let expected = Masc.Lane_addon_store.digest bytes in
  check (option string) "host hashes the decoded bytes" (Some expected) reference.sha256;
  check string "host assigns content-addressed URI" ("lane-evidence:" ^ expected) reference.uri;
  let retained = match Masc.Lane_addon_store.read_blob store reference with
    | Ok bytes -> bytes | Error message -> fail message in
  check string "original binary artifact is retained exactly" bytes retained;
  let invocation = Yojson.Safe.from_file (Filename.concat dir (Worker.container_id worker ^ ".arguments")) in
  check string "opt-in observe receives host incarnation" instance_id
    (invocation |> Yojson.Safe.Util.member "context" |> Yojson.Safe.Util.member "incarnation" |> Yojson.Safe.Util.to_string);
  check bool "dangling artifact evidence rejects observation" true (Result.is_error (observe worker "missing"));
  let args kind = Masc.Lane_addon_action.arguments ~instance_id ~request_id:"request-1"
    ~action:(`Assoc ["kind", `String kind]) in
  check bool "advertised enum is enforced before dispatch" true (Result.is_error (Worker.act worker ~arguments:(args "different")));
  let result = unwrap (Worker.act worker ~arguments:(args "increment")) in
  check bool "package confirmation remains explicit" true
    (result.status = Masc.Lane_addon_action.Package_confirmed);
  (match result.output with
   | Some packet -> check int "action result retains its artifact row" 1 (List.length packet.rows)
   | None -> fail "confirmed action has no observation");
  unwrap (Worker.stop worker);
  check bool "detach preserves retained artifact bytes" true
    (Masc.Lane_addon_store.read_blob store reference = Ok bytes))

let test_docker_resolved_image_is_the_executed_image () = with_fixture (fun env sw dir docker ->
  write (Filename.concat dir "retag-after-inspect") "retag";
  let worker = unwrap (start env sw dir docker "good") in
  let expected = "sha256:" ^ String.make 64 'a' in
  let created = Yojson.Safe.from_file (Filename.concat dir (Worker.container_id worker ^ ".json")) in
  check string "tag changed after inspection" ("sha256:" ^ String.make 64 'b')
    (Fs_compat.load_file (Filename.concat dir "tag-image"));
  check string "create used the observed immutable image" expected
    Yojson.Safe.Util.(created |> member "Image" |> to_string);
  check string "worker retains the verified image identity" expected
    (Masc.Lane_addon_engine.image_digest (Worker.image_identity worker));
  ignore (unwrap (Worker.stop worker)))

let test_docker_wrong_image_never_starts () = with_fixture (fun env sw dir docker ->
  check bool "mismatched image refuses the generation" true
    (Result.is_error (start env sw dir docker "wrong_image"));
  check bool "no package process was started" false
    (Array.exists (fun file -> Filename.check_suffix file ".started") (Sys.readdir dir));
  check bool "created container was cleaned up" false
    (Array.exists (fun file -> Filename.check_suffix file ".json") (Sys.readdir dir)))

let test_docker_malformed_image_never_creates () = with_fixture (fun env sw dir docker ->
  write (Filename.concat dir "malformed-image") "invalid";
  check bool "malformed image identity refuses the generation" true
    (Result.is_error (start env sw dir docker "good"));
  check bool "invalid image did not issue create" false
    (Sys.file_exists (Filename.concat dir "create-attempted"));
  check bool "invalid image did not create any container" false
    (Array.exists (fun file -> Filename.check_suffix file ".json") (Sys.readdir dir)))

let test_native_package_never_reaches_container_control () = with_fixture (fun env sw dir docker ->
  let native = {(package dir "good") with execution=Types.Host_process {max_reply_bytes=4096; command_lookup=Types.As_written}} in
  let recorded = ref false in
  let is_refused = function Error (Worker.Invalid_package _) -> true | Ok _ | Error _ -> false in
  check bool "native image inspection is refused before engine control" true
    (is_refused (Worker.inspect_image ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
      ~mgr:(Eio.Stdenv.process_mgr env) ~package:native ~docker_command:docker ()));
  check bool "native execution is never coerced into a container" true
    (is_refused (Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"native-container-boundary"
      ~package:native ~docker_command:docker
      ~on_engine:(fun _ -> recorded := true;Ok ()) ()));
  check bool "no engine ownership was recorded" false !recorded;
  check bool "no container was created" false
    (Array.exists (fun path -> Filename.check_suffix path ".json") (Sys.readdir dir)))

let test_image_preview_does_not_create_worker () = with_fixture (fun env _sw dir docker ->
  let inspect () = Worker.inspect_image ~clock:(Eio.Stdenv.clock env)
      ~control_timeout_sec ~mgr:(Eio.Stdenv.process_mgr env)
      ~package:(package dir "good") ~docker_command:docker () in
  check string "image identity is the engine reply" ("sha256:" ^ String.make 64 'a')
    (Masc.Lane_addon_engine.image_digest (unwrap (inspect ())));
  check bool "preview creates no container" false
    (Array.exists (fun path -> Filename.check_suffix path ".json") (Sys.readdir dir));
  write (Filename.concat dir "daemon-unavailable") "offline";
  check bool "daemon failure stays an error rather than absence" true (Result.is_error (inspect ())))

let test_inspect_image_control_timeout_is_typed () = with_fixture (fun env _sw dir docker ->
  let marker = Filename.concat dir "hang-image-inspect" in
  write marker "hang";
  (match Worker.inspect_image ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec:0.05
           ~mgr:(Eio.Stdenv.process_mgr env) ~package:(package dir "good")
           ~docker_command:docker () with
   | Error (Worker.Control_timed_out { runtime = Types.Docker; operation = "image inspect"; timeout_sec }) ->
       check (float 0.001) "timeout_sec is carried on Control_timed_out" 0.05 timeout_sec
   | Error other ->
       fail ("expected Control_timed_out, got: " ^ Worker.error_to_string other)
   | Ok _ -> fail "hung image inspect must time out");
  Sys.remove marker;
  let unavailable = Filename.concat dir "daemon-unavailable" in
  write unavailable "offline";
  (match Worker.inspect_image ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
           ~mgr:(Eio.Stdenv.process_mgr env) ~package:(package dir "good")
           ~docker_command:docker () with
   | Error (Worker.Docker_failed { operation = "image inspect"; _ }) -> ()
   | Error other ->
       fail ("expected Docker_failed for non-timeout exit, got: " ^ Worker.error_to_string other)
   | Ok _ -> fail "unavailable daemon must fail"))

(* The Docker CLI answers the host, not the package, so a small manifest reply
   bound must not decide whether an image can be inspected. *)
let test_docker_control_ignores_the_package_reply_bound () = with_fixture (fun env _sw dir docker ->
  let small = package dir "good" in
  let small = {small with execution=execution_with_reply_bytes small (16)} in
  let identity = "sha256:" ^ String.make 64 'a' in
  check bool "the engine reply is longer than the declared reply bound" true
    (String.length identity > (Types.max_reply_bytes small));
  check string "image identity is returned" identity
    (Masc.Lane_addon_engine.image_digest (unwrap (Worker.inspect_image ~clock:(Eio.Stdenv.clock env)
      ~control_timeout_sec ~mgr:(Eio.Stdenv.process_mgr env)
      ~package:small ~docker_command:docker ()))))

(* A package that requires an image label starts only from an image that
   carries it. The labels are read from the identity the start creates from:
   the fixture answers them for that immutable ID only. *)
let test_required_image_label_is_read_from_the_resolved_image () = with_fixture (fun env sw dir docker ->
  let required : Types.image_label = { label_key = "masc.lane.carried.digest"; label_value = "this-server" } in
  let labeled =
    let base = package dir "good" in
    match base.execution with
    | Types.Container container -> { base with execution = Types.Container { container with image_label = Some required } }
    | Types.Host_process _ -> fail "the fixture package runs in a container" in
  let inspect package = Worker.inspect_image ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec
      ~mgr:(Eio.Stdenv.process_mgr env) ~package ~docker_command:docker () in
  let start_labeled () = Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:(Random_id.uuid_v7 ())
      ~package:labeled ~docker_command:docker () in
  let created () = Array.exists (fun file -> Filename.check_suffix file ".json") (Sys.readdir dir) in
  let labels = Filename.concat dir "image-labels" in
  let reads = Filename.concat dir "label-reads" in
  check bool "an image without labels is refused" true (Result.is_error (inspect labeled));
  write labels {|{"masc.lane.carried.digest":"another-server"}|};
  check bool "an image with another value is refused" true (Result.is_error (inspect labeled));
  check bool "a start from it is refused" true (Result.is_error (start_labeled ()));
  check bool "the refused start created no container" false (created ());
  write labels {|{"org.opencontainers.image.title":"x","masc.lane.carried.digest":"this-server"}|};
  check string "the image that carries the label is accepted" ("sha256:" ^ String.make 64 'a')
    (Masc.Lane_addon_engine.image_digest (unwrap (inspect labeled)));
  ignore (unwrap (Worker.stop (unwrap (start_labeled ()))));
  check (list string) "every read named the immutable ID"
    [("sha256:" ^ String.make 64 'a')]
    (List.sort_uniq String.compare (String.split_on_char '\n' (String.trim (Fs_compat.load_file reads))));
  Sys.remove reads;
  ignore (unwrap (inspect (package dir "good")));
  check bool "a package without the requirement reads no labels" false (Sys.file_exists reads))

(* Lists every request of one instance and reads each through the production
   loader, which prefers the terminal outcome over the pending index row. *)
let sampling_requests store ~instance_id =
  let module Store = Masc.Lane_addon_store in
  let digest = Agent_core_sha256.(to_hex (digest_string instance_id)) in
  let request_ids directory =
    let path = Filename.concat (Store.root store) (Filename.concat directory digest) in
    try Array.to_list (Sys.readdir path) |> List.filter_map (fun name ->
      match Yojson.Safe.from_file (Filename.concat path name) with
      | `Assoc fields -> (match List.assoc_opt "request_id" fields with
          | Some (`String id) -> Some id | _ -> None)
      | _ -> None)
    with Sys_error _ -> [] in
  let ids = List.sort_uniq compare (request_ids "sampling" @ request_ids "sampling-outcomes") in
  List.fold_left (fun rows id -> match rows with
    | Error _ -> rows
    | Ok rows ->
        (match Store.load_sampling_request_bounded
          ~budget:(Store.read_budget ~max_bytes:65536) store ~instance_id ~request_id:id with
         | Ok (Some row) -> Ok (row :: rows)
         | Ok None -> Ok rows
         | Error _ -> Error ("unreadable sampling request " ^ id))) (Ok []) ids
  |> Result.map List.rev

let test_declared_sampling_requires_exact_host_callback () = with_fixture (fun env sw dir docker ->
  let calls = ref 0 in
  let rejected = ref false in
  let oversized = ref false in
  let raises = ref false and blank_model = ref false and malformed = ref false in
  let fail_index = ref false and fail_journal = ref false in
  let store = Masc.Lane_addon_store.create ~root:(Filename.concat dir "model-evidence") in
  let index_directory = Filename.concat (Masc.Lane_addon_store.root store)
    (Filename.concat "sampling" Agent_core_sha256.(to_hex (digest_string "sampling-worker"))) in
  let saved_index = index_directory ^ ".saved" in
  let outcome_directory = Filename.concat (Masc.Lane_addon_store.root store)
    (Filename.concat "sampling-outcomes" Agent_core_sha256.(to_hex (digest_string "sampling-worker"))) in
  let saved_outcomes = outcome_directory ^ ".saved" in
  let invoke ~route ~request (_ : Mcp_protocol.Sampling.create_message_params) =
    incr calls;
    check string "host owns the selected logical route" "fixture-route" route;
    let bytes = match Masc.Lane_addon_store.read_blob store request with
      | Ok bytes -> bytes | Error detail -> fail detail in
    check string "request is durable before any model invocation" "model_request"
      (Yojson.Safe.from_string bytes |> Yojson.Safe.Util.member "kind" |> Yojson.Safe.Util.to_string);
    let pending = match sampling_requests store ~instance_id:"sampling-worker" with
      | Ok rows -> rows | Error detail -> fail detail in
    check bool "request is discoverable before host invocation" true
      (List.exists (fun row -> Yojson.Safe.Util.member "state" row = `String "pending"
        && Yojson.Safe.Util.member "request" row = Types.evidence_to_json request) pending);
    if !fail_index then (
      Unix.rename index_directory saved_index;
      write index_directory "fixture blocks terminal index replacement");
    if !fail_journal then (
      Unix.rename outcome_directory saved_outcomes;
      write outcome_directory "fixture blocks terminal journal");
    if !raises then failwith "fixture invocation outcome uncertain"
    else if !rejected then Error "fixture model refusal"
    else Ok {Mcp_protocol.Sampling.role=Assistant;content=Text {type_=(if !malformed then "image" else "text");
      text=(if !oversized then String.make 4096 'x' else "host answer")};
      model=(if !blank_model then "" else "host-fixture");stop_reason=Some "endTurn";
      _meta=Some (`Assoc ["masc.lane_sampling",`String "forged-first";
        "provider_note",`String "fixture";
        "masc.lane_provider",`String "private-provider";
        "masc.lane_host",`String "private-host";
        "masc.lane_sampling",`String "forged-last"])} in
  let sampling_handler = match Masc.Lane_addon_sampling.create ~store
      ~package:{(package dir "sampling") with model_access=Types.Host_sampling}
      ~instance_id:"sampling-worker" ~route:"fixture-route" ~invoke () with
    | Ok handler -> handler | Error detail -> fail detail in
  let start_model model_access sampling_handler =
    Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"sampling-worker"
      ~package:{(package dir "sampling") with model_access} ~docker_command:docker ?sampling_handler () in
  check bool "required model handler cannot be omitted" true
    (Result.is_error (start_model Types.Host_sampling None));
  check bool "ordinary observer cannot be given model access" true
    (Result.is_error (start_model Types.Model_disabled (Some sampling_handler)));
  check bool "broker for another worker is rejected before container creation" true
    (Result.is_error (Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
      ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:"different-worker"
      ~package:{(package dir "sampling") with model_access=Types.Host_sampling}
      ~docker_command:docker ~sampling_handler ()));
  check bool "mismatched access starts no container" false
    (Array.exists (fun path -> Filename.check_suffix path ".json") (Sys.readdir dir));
  let worker = unwrap (start_model Types.Host_sampling (Some sampling_handler)) in
  let cid = Worker.container_id worker in
  check bool "configured model access is advertised to the exact worker" true
    (Yojson.Safe.from_file (Filename.concat dir (cid ^ ".sampling-capability"))=`Bool true);
  List.iter (fun phase ->
    let reply = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".outside-" ^ phase)) in
    check bool (phase ^ " sampling is refused before observation") true
      (Yojson.Safe.Util.member "error" reply <> `Null)) ["initialize";"tools-list"];
  check int "initialization and discovery cannot invoke the provider" 0 !calls;
  check bool "initialization and discovery retain no model requests" true
    (sampling_requests store ~instance_id:"sampling-worker" = Ok []);
  ignore (unwrap (observe worker "good"));
  check int "one package model request calls host once" 1 !calls;
  let reply = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".sampling-reply")) in
  check string "host-selected model response crosses worker transport" "host-fixture"
    (reply |> Yojson.Safe.Util.member "result" |> Yojson.Safe.Util.member "model" |> Yojson.Safe.Util.to_string);
  let metadata = reply |> Yojson.Safe.Util.member "result" |> Yojson.Safe.Util.member "_meta" in
  check bool "callback metadata never crosses package boundary" true
    (metadata |> Yojson.Safe.Util.to_assoc |> List.map fst = ["masc.lane_sampling"]);
  let read_reference reference =
    let reference = match Types.evidence_of_json reference with Ok ref -> ref | Error error -> fail error in
    match Masc.Lane_addon_store.read_blob store reference with
    | Ok bytes -> Yojson.Safe.from_string bytes | Error error -> fail error in
  let fields = Yojson.Safe.Util.to_assoc metadata in
  check int "worker reply exposes exactly one host-owned sampling reference" 1
    (List.length (List.filter (fun (key, _) -> key="masc.lane_sampling") fields));
  let references = Yojson.Safe.Util.member "masc.lane_sampling" metadata in
  let retained_metadata = references |> Yojson.Safe.Util.member "outcome" |> read_reference
    |> Yojson.Safe.Util.member "response" |> Yojson.Safe.Util.member "_meta" in
  check string "host identity remains in private retained evidence" "private-host"
    Yojson.Safe.Util.(retained_metadata |> member "masc.lane_host" |> to_string);
  check string "provider identity remains in private retained evidence" "private-provider"
    Yojson.Safe.Util.(retained_metadata |> member "masc.lane_provider" |> to_string);
  let selected evidence : Types.output = {rows=[{
    id="sample";lane_id="fusion/computation";kind=Types.Value;title="sample";
    observed_at=1.;subject_id="sample";clock=None;actor=None;fields=[];
    evidence;related_ids=[]}];coverage=[]} in
  let reference key = match Types.evidence_of_json (Yojson.Safe.Util.member key references) with
    | Ok value -> value | Error detail -> fail detail in
  let project instance_id output = match Masc.Lane_addon_sampling.retained_receipts
      ~store ~instance_id ~max_bytes:1048576 output with Ok values -> values | Error detail -> fail detail in
  let output = selected [reference "request";reference "outcome"] in
  check int "exact host model request projects one attested receipt" 1
    (List.length (project "sampling-worker" output));
  check bool "projected receipt does not expose callback metadata" true
    (Yojson.Safe.Util.(List.hd (project "sampling-worker" output)
      |> member "terminal" |> member "response_attestation" |> member "_meta") = `Null);
  check int "another worker cannot claim the host model receipt" 0
    (List.length (project "other-worker" output));
  let replay_path = Filename.concat dir (cid ^ ".replay-output") in
  write replay_path (Yojson.Safe.to_string (Types.output_to_json output));
  let calls_before_replay = !calls in
  check bool "worker can reuse a model answer for identical host inputs" true
    (Result.is_ok (observe worker "good"));
  check bool "worker cannot replay old model evidence for changed sources" true
    (match observe worker "new-source" with Error (Worker.Invalid_observation _) -> true | _ -> false);
  check bool "worker cannot replay old model evidence for a changed binding" true
    (match Worker.observe worker ~binding:(`Assoc ["task",`String "new-task"])
       ~sources:(sources "good") with Error (Worker.Invalid_observation _) -> true | _ -> false);
  check bool "a rejected replay clears its scope for the next observation" true
    (Result.is_ok (observe worker "good"));
  check int "replay validation does not call the model" calls_before_replay !calls;
  let blob content = match Masc.Lane_addon_store.write_blob store content with
    | Ok value -> value | Error detail -> fail detail in
  let large_a = blob (String.make 2200 'a') and large_b = blob (String.make 2200 'b') in
  let amplified = selected [large_a;large_b] in
  write replay_path (Yojson.Safe.to_string (Types.output_to_json amplified));
  check bool "observation rejects aggregate arbitrary evidence amplification" true
    (match observe worker "good" with Error (Worker.Invalid_observation _) -> true | _ -> false);
  check bool "receipt projection bounds arbitrary non-model evidence reads in aggregate" true
    (Result.is_error (Masc.Lane_addon_sampling.retained_receipts ~store
      ~instance_id:"sampling-worker" ~max_bytes:4096 amplified));
  check bool "duplicate evidence references consume the read envelope once" true
    (Result.is_ok (Masc.Lane_addon_sampling.retained_receipts ~store
      ~instance_id:"sampling-worker" ~max_bytes:4096 (selected [large_a;large_a])));
  let corrupt_budget = Masc.Lane_addon_store.read_budget ~max_bytes:4096 in
  let hash = match large_a.sha256 with Some hash -> hash | None -> fail "missing blob digest" in
  write (Filename.concat (Masc.Lane_addon_store.root store)
    ("evidence/" ^ String.sub hash 0 2 ^ "/" ^ hash ^ ".json"))
    (String.make 2200 'c');
  check bool "corrupt evidence is still charged before digest validation" true
    (match Masc.Lane_addon_store.read_blob_bounded ~budget:corrupt_budget store large_a with
     | Error (Masc.Lane_addon_store.Read_failed _) -> true | _ -> false);
  check bool "corrupt reads cannot replenish the aggregate allowance" true
    (match Masc.Lane_addon_store.read_blob_bounded ~budget:corrupt_budget store large_b with
     | Error Masc.Lane_addon_store.Read_limit_exceeded -> true | _ -> false);
  Sys.remove replay_path;
  let fabricated_request = read_reference (Yojson.Safe.Util.member "request" references) in
  let fabricated_request = match fabricated_request with
    | `Assoc fields -> `Assoc (("params",`Assoc []) :: List.remove_assoc "params" fields)
    | _ -> fail "request must be structured" in
  let artifact = match Masc.Lane_addon_store.write_blob store (Yojson.Safe.to_string fabricated_request) with
    | Ok value -> value | Error detail -> fail detail in
  check int "retained artifact with copied request identity is not host sampling" 0
    (List.length (project "sampling-worker" (selected [artifact;reference "outcome"])));
  let retained = read_reference (Yojson.Safe.Util.member "outcome" references) in
  check string "actual model response is retained separately" "host-fixture"
    (retained |> Yojson.Safe.Util.member "response" |> Yojson.Safe.Util.member "model" |> Yojson.Safe.Util.to_string);
  let raw_metadata = retained |> Yojson.Safe.Util.member "response"
    |> Yojson.Safe.Util.member "_meta" |> Yojson.Safe.Util.to_assoc in
  check (list string) "retained actual provider response preserves both untrusted entries"
    ["forged-first";"forged-last"]
    (List.filter_map (fun (key,value) ->
      if key="masc.lane_sampling" then Some (Yojson.Safe.Util.to_string value) else None) raw_metadata);
  check bool "outcome links the original exact request" true
    (Yojson.Safe.Util.member "request" retained=Yojson.Safe.Util.member "request" references);
  let recovered = Masc.Lane_addon_store.create ~root:(Masc.Lane_addon_store.root store) in
  let indexed = match sampling_requests recovered ~instance_id:"sampling-worker" with
    | Ok rows -> rows | Error detail -> fail detail in
  check bool "reopened store discovers terminal request evidence" true
    (List.exists (fun row -> Yojson.Safe.Util.member "state" row = `String "finished"
      && Yojson.Safe.Util.member "outcome" row = Yojson.Safe.Util.member "outcome" references) indexed);
  fail_index := true;
  Fun.protect ~finally:(fun () ->
    fail_index := false;
    if Sys.file_exists saved_index then (
      Unix.unlink index_directory;
      Unix.rename saved_index index_directory)) (fun () ->
    check bool "durable terminal answer survives unavailable primary index" true
      (Result.is_ok (observe worker "good")));
  let successful_reply = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".sampling-reply"))
    |> Yojson.Safe.Util.member "result" in
  check string "primary index loss does not relabel the actual answer" "host-fixture"
    (Yojson.Safe.Util.member "model" successful_reply |> Yojson.Safe.Util.to_string);
  let recovered_references = successful_reply |> Yojson.Safe.Util.member "_meta"
    |> Yojson.Safe.Util.member "masc.lane_sampling" in
  let recovered_outcome = Yojson.Safe.Util.member "outcome" recovered_references |> read_reference in
  check string "index failure keeps the retained actual answer" "host answer"
    (recovered_outcome |> Yojson.Safe.Util.member "response"
      |> Yojson.Safe.Util.member "content" |> Yojson.Safe.Util.member "text"
      |> Yojson.Safe.Util.to_string);
  let interrupted = match sampling_requests recovered ~instance_id:"sampling-worker" with
    | Ok rows -> rows | Error detail -> fail detail in
  check bool "the loader resolves the authoritative terminal journal" true
    (List.exists (fun row -> Yojson.Safe.Util.member "state" row = `String "finished"
      && Yojson.Safe.Util.member "request" row = Yojson.Safe.Util.member "request" recovered_references) interrupted);
  let projected_refs = ["request";"outcome"] |> List.map (fun key ->
    match Types.evidence_of_json (Yojson.Safe.Util.member key recovered_references) with
    | Ok value -> value | Error detail -> fail detail) in
  check string "receipt agrees with the returned durable answer" "answered"
    Yojson.Safe.Util.(project "sampling-worker" (selected projected_refs) |> List.hd
      |> member "terminal" |> member "status" |> to_string);
  fail_journal := true;
  Fun.protect ~finally:(fun () ->
    fail_journal := false;
    Unix.unlink outcome_directory;
    Unix.rename saved_outcomes outcome_directory) (fun () ->
    check bool "primary terminal index survives failed outcome journal" true
      (Result.is_ok (observe worker "good")));
  let journal_failure = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".sampling-reply"))
    |> Yojson.Safe.Util.member "result" |> Yojson.Safe.Util.member "_meta"
    |> Yojson.Safe.Util.member "masc.lane_sampling" in
  let request = match Types.evidence_of_json (Yojson.Safe.Util.member "request" journal_failure) with
    | Ok value -> value | Error detail -> fail detail in
  let receipt = project "sampling-worker" (selected [request]) |> List.hd in
  check string "journal failure projects the primary terminal answer" "answered"
    Yojson.Safe.Util.(receipt |> member "terminal" |> member "status" |> to_string);
  rejected := true;
  check bool "model refusal is not a synthetic successful observation" true
    (Result.is_error (observe worker "good"));
  let failure = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".sampling-reply"))
    |> Yojson.Safe.Util.member "error" |> Yojson.Safe.Util.member "message" |> Yojson.Safe.Util.to_string
    |> Yojson.Safe.from_string in
  let failure_record = failure |> Yojson.Safe.Util.member "evidence"
    |> Yojson.Safe.Util.member "outcome" |> read_reference in
  check string "host errors retain neutral evidence without assuming policy rejection" "host_error"
    (failure_record |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  check string "package sees the host-error state without reading host files" "host_error"
    (failure |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  rejected := false; oversized := true;
  check bool "response retention failure does not report success" true
    (Result.is_error (observe worker "good"));
  let uncertain = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".sampling-reply"))
    |> Yojson.Safe.Util.member "error" |> Yojson.Safe.Util.member "message" |> Yojson.Safe.Util.to_string
    |> Yojson.Safe.from_string in
  check string "oversized response is rejected before transmission" "invalid_response"
    (uncertain |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  let oversized_record = uncertain |> Yojson.Safe.Util.member "evidence"
    |> Yojson.Safe.Util.member "outcome" |> read_reference in
  check string "bounded terminal preserves callback failure status" "invalid_response"
    Yojson.Safe.Util.(oversized_record |> member "status" |> to_string);
  check string "bounded terminal preserves installation identity" "sampling-worker"
    Yojson.Safe.Util.(oversized_record |> member "instance_id" |> to_string);
  let oversized_request = match Types.evidence_of_json
      Yojson.Safe.Util.(uncertain |> member "evidence" |> member "request") with
    | Ok reference -> reference | Error detail -> fail detail in
  let oversized_receipt = project "sampling-worker" (selected [oversized_request]) |> List.hd in
  check string "oversized failure projects a usable host receipt" "invalid_response"
    Yojson.Safe.Util.(oversized_receipt |> member "terminal" |> member "status" |> to_string);
  let terminal_after_failure = match sampling_requests recovered ~instance_id:"sampling-worker" with
    | Ok rows -> rows | Error detail -> fail detail in
  check bool "retention failure still has terminal recovery evidence" true
    (List.exists (fun row -> Yojson.Safe.Util.member "state" row = `String "finished"
      && Yojson.Safe.Util.member "outcome" row = Yojson.Safe.Util.(uncertain |> member "evidence" |> member "outcome")) terminal_after_failure);
  oversized := false; raises := true;
  check bool "invocation exception reaches the package as an error" true (Result.is_error (observe worker "good"));
  let inline_error () = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".sampling-reply"))
    |> Yojson.Safe.Util.member "error" |> Yojson.Safe.Util.member "message" |> Yojson.Safe.Util.to_string
    |> Yojson.Safe.from_string in
  check string "package can distinguish uncertain invocation from host error" "outcome_unknown"
    (inline_error () |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  raises := false; blank_model := true;
  check bool "missing model identity is not accepted as an answer" true (Result.is_error (observe worker "good"));
  let invalid = inline_error () in
  check string "invalid response is explicit to the package" "invalid_response"
    (invalid |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  let invalid_record = invalid |> Yojson.Safe.Util.member "evidence"
    |> Yojson.Safe.Util.member "outcome" |> read_reference in
  let retained_answer = match Mcp_protocol.Sampling.create_message_result_of_yojson
      (Yojson.Safe.Util.member "response" invalid_record) with
    | Ok answer -> answer | Error detail -> fail detail in
  check (list string) "inline failure carries only status and evidence"
    ["evidence"; "status"]
    (Yojson.Safe.Util.to_assoc invalid |> List.map fst |> List.sort String.compare);
  let invalid_request = match Types.evidence_of_json
      Yojson.Safe.Util.(invalid |> member "evidence" |> member "request") with
    | Ok reference -> reference | Error detail -> fail detail in
  let invalid_receipt = project "sampling-worker" (selected [invalid_request]) |> List.hd in
  let attested = Yojson.Safe.Util.(invalid_receipt |> member "terminal" |> member "response_attestation") in
  check string "invalid-response attestation preserves the retained model" retained_answer.model
    Yojson.Safe.Util.(attested |> member "model" |> to_string);
  let retained_text = match retained_answer.content with
    | Mcp_protocol.Sampling.Text {text;_} -> text
    | Image _ -> fail "expected retained text response" in
  check string "invalid-response attestation binds the retained text bytes"
    (Masc.Lane_addon_store.digest retained_text)
    Yojson.Safe.Util.(attested |> member "content" |> member "text_sha256" |> to_string);
  check string "retained invalid response preserves the missing model identity" ""
    retained_answer.model;
  check bool "invalid-response raw host evidence keeps callback metadata" true
    (Yojson.Safe.Util.member "_meta" (Yojson.Safe.Util.member "response" invalid_record) <> `Null);
  check string "malformed actual answer remains in retained evidence" "host answer"
    (invalid_record |> Yojson.Safe.Util.member "response" |> Yojson.Safe.Util.member "content"
      |> Yojson.Safe.Util.member "text" |> Yojson.Safe.Util.to_string);
  blank_model := false; malformed := true;
  check bool "mismatched content discriminator is rejected" true (Result.is_error (observe worker "good"));
  check string "wire-invalid response is classified before transmission" "invalid_response"
    (inline_error () |> Yojson.Safe.Util.member "status" |> Yojson.Safe.Util.to_string);
  malformed := false;
  let original_request = references |> Yojson.Safe.Util.member "request" |> read_reference in
  let params = match Mcp_protocol.Sampling.create_message_params_of_yojson
      (Yojson.Safe.Util.member "params" original_request) with
    | Ok params -> params | Error detail -> fail detail in
  let direct_handler = match Masc.Lane_addon_sampling.for_worker sampling_handler
      ~package:{(package dir "sampling") with model_access=Types.Host_sampling;
        ui_category=Some Masc.Lane_addon_category.Analysis}
      ~instance_id:"sampling-worker" with Ok handler -> handler | Error detail -> fail detail in
  check bool "category never grants sampling to different worker inputs" true
    (Result.is_error (Masc.Lane_addon_sampling.for_worker sampling_handler
      ~package:{(package dir "sampling") with model_access=Types.Host_sampling;
        ui_category=Some Masc.Lane_addon_category.Analysis;command=["another-worker"]}
      ~instance_id:"sampling-worker"));
  let before_outside = !calls in
  let before_records = sampling_requests store ~instance_id:"sampling-worker" in
  check bool "out-of-observation callback is refused" true (Result.is_error (direct_handler params));
  check int "out-of-observation callback never invokes provider" before_outside !calls;
  check bool "out-of-observation callback creates no durable request" true
    (before_records = sampling_requests store ~instance_id:"sampling-worker");
  (* A file where the evidence directory belongs makes every blob write fail,
     whoever runs the test. *)
  let unretainable = Masc.Lane_addon_store.create ~root:(Filename.concat dir "unretainable-model-evidence") in
  Unix.mkdir (Masc.Lane_addon_store.root unretainable) 0o700;
  write (Filename.concat (Masc.Lane_addon_store.root unretainable) "evidence") "not a directory";
  let sampling_package = {(package dir "sampling") with model_access=Types.Host_sampling} in
  let bounded = match Masc.Lane_addon_sampling.create ~store:unretainable ~package:sampling_package
      ~instance_id:"bounded-model" ~route:"fixture-route" ~invoke () with
    | Ok handler -> handler | Error detail -> fail detail in
  let before = !calls in
  check bool "unretained request is refused before invocation" true
    (Result.is_error (Masc.Lane_addon_sampling.with_observation bounded
      ~binding:(`Assoc []) ~sources:(`List []) ~on_error:Fun.id (fun () ->
      Result.map (fun _ -> {Types.rows=[];coverage=[]}) ((match Masc.Lane_addon_sampling.for_worker bounded
        ~package:sampling_package ~instance_id:"bounded-model" with
        | Ok handler -> handler | Error detail -> fail detail) params))));
  check int "retention is required before the model is called" before !calls;
  let argv = Yojson.Safe.from_file (Filename.concat dir (cid ^ ".json"))
    |> Yojson.Safe.Util.member "argv" |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string in
  check bool "sampling preserves requested network isolation" true (List.mem "none" argv);
  check bool "model callback adds no container environment injection" false (List.mem "--env" argv);
  unwrap (Worker.stop worker))

exception Cancel_after_model
let test_known_sampling_outcome_survives_cancellation () = with_fixture (fun _env _sw dir _docker ->
  let module Sampling = Masc.Lane_addon_sampling in
  let module Store = Masc.Lane_addon_store in
  let module S = Mcp_protocol.Sampling in
  let store = Store.create ~root:(Filename.concat dir "cancelled-model-evidence") in
  let package = {(package dir "sampling") with model_access=Types.Host_sampling} in
  let params = match S.create_message_params_of_yojson (`Assoc [
    "messages",`List [`Assoc ["role",`String "user";"content",`Assoc [
      "type",`String "text";"text",`String "retained input"]]];
    "maxTokens",`Int 8]) with Ok value -> value | Error detail -> fail detail in
  List.iter (fun (instance_id,answer,fail_index) ->
    let index_directory = Filename.concat (Store.root store)
      (Filename.concat "sampling" (Store.digest instance_id)) in
    let saved_index = index_directory ^ ".saved" in
    let cancelled = ref false in
    let observed_broker = ref None in
    (try Eio.Cancel.sub (fun cc ->
      let invoke ~route:_ ~request:_ _ =
        if fail_index then (
          Unix.rename index_directory saved_index;
          write index_directory "terminal index unavailable");
        Eio.Cancel.cancel cc Cancel_after_model;
        answer in
      let broker = match Sampling.create ~store ~package ~instance_id ~route:"fixture-route" ~invoke () with
        | Ok value -> value | Error detail -> fail detail in
      observed_broker := Some broker;
      let handler = match Sampling.for_worker broker ~package ~instance_id with
        | Ok value -> value | Error detail -> fail detail in
      ignore (Sampling.with_observation broker ~binding:(`Assoc []) ~sources:(`List [])
        ~on_error:Fun.id (fun () ->
          match handler params with
          | Ok _ -> Ok {Types.rows=[];coverage=[]} | Error detail -> Error detail));
      fail "known sampling completion swallowed cancellation")
     with Eio.Cancel.Cancelled Cancel_after_model -> cancelled := true);
    check bool "original cancellation is re-raised after retention" true !cancelled;
    let broker = match !observed_broker with Some broker -> broker | None -> fail "missing broker" in
    check bool "cancellation clears the host observation scope" true
      (Result.is_ok (Sampling.with_observation broker ~binding:(`Assoc []) ~sources:(`List [])
        ~on_error:Fun.id (fun () -> Ok {Types.rows=[];coverage=[]})));
    if fail_index then (
      Unix.unlink index_directory;
      Unix.rename saved_index index_directory);
    let request_record = match sampling_requests store ~instance_id with
      | Ok [value] -> value | Ok _ -> fail "missing exact sampling request" | Error detail -> fail detail in
    check string "cancelled call still has a finished recovery index" "finished"
      Yojson.Safe.Util.(request_record |> member "state" |> to_string);
    let bounded_index = Store.load_sampling_request_bounded
      ~budget:(Store.read_budget ~max_bytes:65536) store ~instance_id
      ~request_id:Yojson.Safe.Util.(request_record |> member "request_id" |> to_string) in
    check bool "bounded projection resolves the same durable terminal as recovery" true
      (bounded_index = Ok (Some request_record));
    let reference = match Types.evidence_of_json (Yojson.Safe.Util.member "outcome" request_record) with
      | Ok value -> value | Error detail -> fail detail in
    let outcome = match Store.read_blob store reference with
      | Ok bytes -> Yojson.Safe.from_string bytes | Error detail -> fail detail in
    check bool "retained outcome links the exact original request" true
      (Yojson.Safe.Util.member "request" outcome = Yojson.Safe.Util.member "request" request_record);
    match answer with
    | Ok expected -> check bool "exact returned answer remains readable" true
        (Yojson.Safe.Util.member "response" outcome = S.create_message_result_to_yojson expected)
    | Error detail -> check string "known host refusal remains readable" detail
        Yojson.Safe.Util.(outcome |> member "error" |> to_string))
    ["answered",Ok {S.role=Assistant;content=Text {type_="text";text="exact answer"};
       model="actual-model";stop_reason=Some "endTurn";_meta=None},false;
     "host-error",Error "actual host refusal",false;
     "cancelled-index-failure",Ok {S.role=Assistant;content=Text {type_="text";text="exact answer"};
       model="actual-model";stop_reason=Some "endTurn";_meta=None},true])

let run_sampling_observation broker handler params =
  let reply = ref None in
  let result = Masc.Lane_addon_sampling.with_observation broker
    ~binding:(`Assoc []) ~sources:(`List []) ~on_error:Fun.id (fun () ->
      reply := Some (handler params);
      Ok {Types.rows=[];coverage=[]}) in
  match result, !reply with
  | Error detail, _ -> Error detail
  | Ok _, Some reply -> reply
  | Ok _, None -> fail "sampling observation did not execute callback"

let test_sampling_response_bound_and_directory_durability () = with_fixture (fun _env _sw dir _docker ->
  let module Store = Masc.Lane_addon_store in
  let module Sampling = Masc.Lane_addon_sampling in
  let module S = Mcp_protocol.Sampling in
  let first_root = Filename.concat dir "root-sync-retry" in
  let first_store = Store.create ~root:first_root in
  let syncs = ref [] in
  let write_root fail_sync = Store.For_testing.write first_store "evidence/root.json" "{}"
    ~sync_parent:(fun path -> syncs := path :: !syncs;
      if fail_sync && path = dir then raise (Unix.Unix_error (Unix.EIO,"fsync",path))) in
  check bool "new root parent sync failure refuses receipt" true (Result.is_error (write_root true));
  check bool "root sync failure does not publish child evidence" false
    (Sys.file_exists (Filename.concat first_root "evidence/root.json"));
  syncs := [];
  (match write_root false with Ok () -> () | Error detail -> fail detail);
  check bool "retry preserves root parent sync obligation" true (List.mem dir !syncs);
  let store = Store.create ~root:(Filename.concat dir "first-use") in
  List.iter (fun relative ->
    let fail_parent = Store.root store in
    let syncs = ref [] in
    let write fail_sync = Store.For_testing.write store relative "{}" ~sync_parent:(fun path ->
      syncs := path :: !syncs;
      if fail_sync && path = fail_parent then raise (Unix.Unix_error (Unix.EIO,"fsync",path))) in
    check bool "first-use ancestor failure refuses persistence" true (Result.is_error (write true));
    check bool "no receipt published before ancestor sync" false
      (Sys.file_exists (Filename.concat (Store.root store) relative));
    syncs := [];
    (match write false with Ok () -> () | Error detail -> fail detail);
    check bool "retry syncs the existing newly-created ancestor" true (List.mem fail_parent !syncs))
    ["evidence/fixture.json";"sampling/worker/fixture.json";"sampling-outcomes/worker/fixture.json"];
  let store = Store.create ~root:(Filename.concat dir "response-limit") in
  let answer : S.create_message_result = {role=Assistant;content=Text {type_="text";text="answer"};
    model="model";stop_reason=Some "endTurn";_meta=None} in
  let p = {(package dir "sampling") with model_access=Types.Host_sampling;
    execution=execution_with_reply_bytes (package dir "sampling") 65536} in
  let params = match S.create_message_params_of_yojson (`Assoc ["messages",`List [];"maxTokens",`Int 1]) with
    | Ok value -> value | Error detail -> fail detail in
  let run p =
    let broker = match Sampling.create ~store ~package:p ~instance_id:"w" ~route:"r"
      ~invoke:(fun ~route:_ ~request:_ _ -> Ok answer) () with Ok value -> value | Error detail -> fail detail in
    let handler = match Sampling.for_worker broker ~package:p ~instance_id:"w" with
      | Ok value -> value | Error detail -> fail detail in
    run_sampling_observation broker handler params in
  let first = match run p with Ok value -> value | Error detail -> fail detail in
  let size = String.length (Yojson.Safe.to_string (S.create_message_result_to_yojson first)) in
  let bounded = {p with execution=execution_with_reply_bytes p (size-1)} in
  let result = run bounded in
  check bool "host reply including receipt metadata obeys package envelope" true (Result.is_error result);
  (match result with
   | Error detail ->
       check bool "overflow refusal also fits without echoing receipt metadata" true
         (String.length (Yojson.Safe.to_string (`String detail)) <= (Types.max_reply_bytes bounded));
       let terminal = Yojson.Safe.from_string detail in
       check string "metadata overflow returns an indexed invalid response" "invalid_response"
         Yojson.Safe.Util.(terminal |> member "status" |> to_string);
       let reference = match Types.evidence_of_json
           Yojson.Safe.Util.(terminal |> member "evidence" |> member "outcome") with
         | Ok value -> value | Error message -> fail message in
       let bytes = match Store.read_blob_bounded
           ~budget:(Store.read_budget ~max_bytes:(Types.max_reply_bytes bounded)) store reference with
         | Ok bytes -> bytes | Error _ -> fail "metadata overflow outcome unavailable" in
       check string "metadata overflow callback matches retained status" "invalid_response"
         Yojson.Safe.Util.(Yojson.Safe.from_string bytes |> member "status" |> to_string);
       check bool "metadata overflow preserves the original answer when it fits" true
         (Yojson.Safe.Util.member "response" (Yojson.Safe.from_string bytes) =
          S.create_message_result_to_yojson answer)
   | Ok _ -> fail "oversized answer accepted");
  let indexes = match sampling_requests store ~instance_id:"w" with Ok xs -> xs | Error detail -> fail detail in
  check int "both actual outcomes remain durably indexed" 2 (List.length indexes);
  check bool "response-bound refusal preserves known finished result" true
    (List.for_all (fun row -> Yojson.Safe.Util.member "state" row = `String "finished") indexes))

let test_sampling_refuses_nonfinite_evidence () = with_fixture (fun _env _sw dir _docker ->
  let module S = Mcp_protocol.Sampling in
  let module Sampling = Masc.Lane_addon_sampling in
  let store = Masc.Lane_addon_store.create ~root:(Filename.concat dir "finite-evidence") in
  let package = {(package dir "sampling") with model_access=Types.Host_sampling} in
  let calls = ref 0 and response_meta = ref None in
  let broker = match Sampling.create ~store ~package ~instance_id:"finite" ~route:"r"
    ~invoke:(fun ~route:_ ~request:_ _ -> incr calls; Ok {
      S.role=S.Assistant;content=S.Text {type_="text";text="answer"};model="fixture";
      stop_reason=Some "endTurn";_meta= !response_meta}) () with
    | Ok value -> value | Error detail -> fail detail in
  let handler = match Sampling.for_worker broker ~package ~instance_id:"finite" with
    | Ok value -> value | Error detail -> fail detail in
  let params = match S.create_message_params_of_yojson (`Assoc ["messages",`List [];"maxTokens",`Int 1]) with
    | Ok value -> value | Error detail -> fail detail in
  let result = Sampling.with_observation broker ~binding:(`Assoc []) ~sources:(`List [])
    ~on_error:Fun.id (fun () ->
  List.iter (fun number ->
    let metadata = `Assoc ["extension",`List [`Assoc ["number",`Float number]]] in
    check bool "nonfinite request refused before invocation" true
      (Result.is_error (handler {params with _meta=Some metadata}));
    check int "invalid request invokes no model" 0 !calls) [Float.nan;Float.infinity;Float.neg_infinity];
  List.iter (fun number ->
    response_meta := Some (`Assoc ["nested",`List [`Float number]]);
    check bool "nonfinite response is not accepted" true (Result.is_error (handler params)))
    [Float.nan;Float.infinity;Float.neg_infinity];
  response_meta := Some (`Assoc ["nested",`List [`Float 0.5]]);
  check bool "finite response remains accepted" true (Result.is_ok (handler params));
  check int "only three rejected responses and finite control invoke" 4 !calls;
  Ok {Types.rows=[];coverage=[]}) in
  check bool "finite evidence fixture completes an active observation" true (Result.is_ok result))

let test_receipt_projection_reads_shared_outcome_once () = with_fixture (fun _env _sw dir _docker ->
  let module Sampling = Masc.Lane_addon_sampling in
  let module Store = Masc.Lane_addon_store in
  let module S = Mcp_protocol.Sampling in
  let require = function Ok value -> value | Error detail -> fail detail in
  let store = Store.create ~root:(Filename.concat dir "large-model-evidence") in
  let max_bytes = 4 * 1024 * 1024 in
  let package = {(package dir "sampling") with model_access=Types.Host_sampling;
    execution=execution_with_reply_bytes (package dir "sampling") max_bytes} in
  let answer : S.create_message_result = {role=Assistant;
    content=Text {type_="text";text=String.make (3 * 1024 * 1024) 'x'};
    model="large-model";stop_reason=None;_meta=None} in
  let broker = require (Sampling.create ~store ~package ~instance_id:"large-worker"
    ~route:"fixture" ~invoke:(fun ~route:_ ~request:_ _ -> Ok answer) ()) in
  let handler = require (Sampling.for_worker broker ~package ~instance_id:"large-worker") in
  let params = require (S.create_message_params_of_yojson (`Assoc [
    "messages",`List [`Assoc ["role",`String "user";"content",`Assoc [
      "type",`String "text";"text",`String "large answer fixture"]]];"maxTokens",`Int 1])) in
  let output = require (Sampling.with_observation broker ~binding:(`Assoc [])
    ~sources:(`List []) ~on_error:Fun.id (fun () ->
      Result.map (fun returned ->
        let refs = Option.get returned.S._meta |> Yojson.Safe.Util.member "masc.lane_sampling" in
        let evidence = List.map (fun key -> require (Types.evidence_of_json
          (Yojson.Safe.Util.member key refs))) ["request";"outcome"] in
        {Types.rows=[{id="answer";lane_id="fusion/computation";kind=Types.Value;
          title="large";observed_at=1.;subject_id="analysis";clock=None;actor=None;
          fields=[];evidence;related_ids=[]}];coverage=[]}) (handler params))) in
  let receipts = require (Sampling.retained_receipts ~store ~instance_id:"large-worker"
    ~max_bytes output) in
  check int "request and row share one terminal read within the 4 MiB envelope" 1 (List.length receipts);
  check string "projection attests the complete 3 MiB answer without repeating it"
    (Store.digest (String.make (3 * 1024 * 1024) 'x'))
    Yojson.Safe.Util.(member "terminal" (List.hd receipts) |> member "response_attestation"
      |> member "content" |> member "text_sha256" |> to_string);
  let outcome = List.nth (List.hd output.rows).evidence 1 in
  check bool "raw immutable outcome still contains the complete answer" true
    (Yojson.Safe.Util.(Store.read_blob store outcome |> require |> Yojson.Safe.from_string |> member "response")
      = S.create_message_result_to_yojson answer))

let test_sampling_attestation_binds_exact_utf8_and_image_data () = with_fixture (fun _env _sw dir _docker ->
  let module Sampling = Masc.Lane_addon_sampling in
  let module Store = Masc.Lane_addon_store in
  let module S = Mcp_protocol.Sampling in
  let require = function Ok value -> value | Error detail -> fail detail in
  let store = Store.create ~root:(Filename.concat dir "sampling-content-attestation") in
  let package = {(package dir "sampling") with model_access=Types.Host_sampling} in
  List.iter (fun (content, digest_key, expected) ->
    let answer : S.create_message_result = {role=Assistant;content;model="exact-model";
      stop_reason=Some "endTurn";_meta=Some (`Assoc ["masc.lane_host",`String "private"])} in
    let broker = require (Sampling.create ~store ~package ~instance_id:"content-worker"
      ~route:"fixture" ~invoke:(fun ~route:_ ~request:_ _ -> Ok answer) ()) in
    let handler = require (Sampling.for_worker broker ~package ~instance_id:"content-worker") in
    let params = require (S.create_message_params_of_yojson
      (`Assoc ["messages",`List [];"maxTokens",`Int 1])) in
    let output = require (Sampling.with_observation broker ~binding:(`Assoc []) ~sources:(`List [])
      ~on_error:Fun.id (fun () -> Result.map (fun response ->
        let refs = Option.get response.S._meta |> Yojson.Safe.Util.member "masc.lane_sampling" in
        let evidence = List.map (fun key -> require (Types.evidence_of_json
          (Yojson.Safe.Util.member key refs))) ["request";"outcome"] in
        {Types.rows=[{id="answer";lane_id="response";kind=Types.Value;title="answer";
          observed_at=1.;subject_id="subject";clock=None;actor=None;fields=[];evidence;related_ids=[]}];coverage=[]})
        (handler params))) in
    let receipt = require (Sampling.retained_receipts ~store ~instance_id:"content-worker"
      ~max_bytes:(Types.max_reply_bytes package) output) |> List.hd in
    let attested = Yojson.Safe.Util.(receipt |> member "terminal" |> member "response_attestation") in
    check string "attestation hashes exact UTF-8 content bytes" expected
      Yojson.Safe.Util.(attested |> member "content" |> member digest_key |> to_string);
    check string "model is still compared exactly" "exact-model"
      Yojson.Safe.Util.(attested |> member "model" |> to_string);
    check string "stop metadata is still compared exactly" "endTurn"
      Yojson.Safe.Util.(attested |> member "stopReason" |> to_string);
    check bool "private metadata is not projected" true
      (Yojson.Safe.Util.member "_meta" attested = `Null);
    let outcome = List.nth (List.hd output.rows).evidence 1 in
    check bool "immutable response remains byte-complete including private metadata" true
      (Yojson.Safe.Util.(Store.read_blob store outcome |> require |> Yojson.Safe.from_string |> member "response")
        = S.create_message_result_to_yojson answer))
    [S.Text {type_="text";text="안녕\n\000\127🙂"}, "text_sha256",
      "80871beb7387500657c79cbbe134d4071ffaea1621910e0ef9cfa536f1ab763f";
     S.Image {type_="image";data="YQ==";mime_type="image/png"}, "data_sha256",
      "ff6c0e5a7b16bb6159c1a6a4e86c55fb088a5b00f8fe9c54defd72e3027786f8"])

let test_large_sampling_sources_fit_without_duplicate_response_bodies () = with_fixture (fun _env _sw dir _docker ->
  let module Sampling = Masc.Lane_addon_sampling in
  let module Store = Masc.Lane_addon_store in
  let module Sources = Masc.Lane_addon_sources in
  let module S = Mcp_protocol.Sampling in
  let require = function Ok value -> value | Error detail -> fail detail in
  let store = Store.create ~root:(Filename.concat dir "sampling-source-envelope") in
  let max_bytes = 4 * 1024 * 1024 in
  let package = {(package dir "sampling") with model_access=Types.Host_sampling;
    execution=execution_with_reply_bytes (package dir "sampling") max_bytes} in
  let params = require (S.create_message_params_of_yojson
    (`Assoc ["messages",`List [];"maxTokens",`Int 1])) in
  let make index =
    let instance_id = "panel-" ^ string_of_int index in
    let text = String.make 750000 (if index=1 then 'a' else 'b') in
    let answer : S.create_message_result = {role=Assistant;content=Text {type_="text";text};
      model="actual-panel";stop_reason=Some "endTurn";_meta=None} in
    let broker = require (Sampling.create ~store ~package ~instance_id ~route:"fixture"
      ~invoke:(fun ~route:_ ~request:_ _ -> Ok answer) ()) in
    let handler = require (Sampling.for_worker broker ~package ~instance_id) in
    let status : Types.coverage = {source_id=instance_id;incarnation=instance_id;
      cursor=Some "1";complete=true;detail=None} in
    let output = require (Sampling.with_observation broker ~binding:(`Assoc [])
      ~sources:(`List []) ~on_error:Fun.id (fun () -> Result.map (fun response ->
        let refs = Option.get response.S._meta |> Yojson.Safe.Util.member "masc.lane_sampling" in
        let evidence = List.map (fun key -> require (Types.evidence_of_json
          (Yojson.Safe.Util.member key refs))) ["request";"outcome"] in
        {Types.rows=[{id="answer";lane_id=instance_id ^ "/fusion/computation";kind=Types.Value;
          title="large panel";observed_at=1.;subject_id="analysis";clock=None;actor=None;
          fields=["computation",`Assoc ["text",`String text];"model_evidence",refs;
            "sampling_response",S.create_message_result_to_yojson response;"input_evidence",`List []];
          evidence;related_ids=[]}];coverage=[status]}) (handler params))) in
    let captured : Sources.lane_output = {installation_id=instance_id;instance_id;
      run_id="run";configuration_revision="config";package_revision="package";
      outputs=[];observation_seq=1;output;status} in
    instance_id, captured in
  let producers = List.map make [1;2] in
  let binding = `Assoc ["sources",`List (List.map (fun (id,_) -> `Assoc [
    "source_id",`String id;"kind",`String "lane_output";"installation_id",`String id;
    "selection",`String "latest_completed"]) producers)] in
  let acquired = require (Sources.acquire ~access:Sources.Operator_configuration ~store ~package
    ~read_browser_document:(fun ~installation_id:_ ~route:_ ~tab_id:_ -> Error "no browser owner in this fixture")
    ~resolve_machine_output:(fun _ -> Error "no attached machine fixture") ~resolve_lane_output:(fun ~installation_id -> match List.assoc_opt installation_id producers with
      | Some producer -> Ok producer | None -> Error "unknown producer") ~binding) in
  check bool "combined source array stays within the configured ingress envelope" true
    (String.length (Yojson.Safe.to_string acquired) <= max_bytes);
  List.iter (fun source ->
    check bool "both completed panels remain available" true
      Yojson.Safe.Util.(source |> member "complete" |> to_bool);
    let observation = Yojson.Safe.Util.(source |> member "observations" |> to_list |> List.hd) in
    let row = Yojson.Safe.Util.(observation |> member "output" |> member "rows" |> to_list |> List.hd) in
    check int "selected output still carries its exact response body" 750000
      (String.length Yojson.Safe.Util.(row |> member "fields" |> member "sampling_response"
        |> member "content" |> member "text" |> to_string));
    let receipt = Yojson.Safe.Util.(observation |> member "sampling_receipts" |> to_list |> List.hd) in
    check bool "receipt no longer repeats the full response" true
      (Yojson.Safe.Util.(receipt |> member "terminal" |> member "response") = `Null))
    Yojson.Safe.Util.(to_list acquired))

let test_current_sampling_receipt_keeps_same_instance_input_lineage () = with_fixture (fun _env _sw dir _docker ->
  let module Sampling = Masc.Lane_addon_sampling in
  let module Store = Masc.Lane_addon_store in
  let module S = Mcp_protocol.Sampling in
  let require = function Ok value -> value | Error detail -> fail detail in
  let store = Store.create ~root:(Filename.concat dir "sampling-input-lineage") in
  let package = {(package dir "sampling") with model_access=Types.Host_sampling} in
  let answer : S.create_message_result = {role=Assistant;
    content=Text {type_="text";text="new answer"};model="fixture";stop_reason=None;_meta=None} in
  let broker = require (Sampling.create ~store ~package ~instance_id:"same-worker"
    ~route:"fixture" ~invoke:(fun ~route:_ ~request:_ _ -> Ok answer) ()) in
  let handler = require (Sampling.for_worker broker ~package ~instance_id:"same-worker") in
  let params = require (S.create_message_params_of_yojson
    (`Assoc ["messages",`List [];"maxTokens",`Int 1])) in
  let observe ~sources ~inherited ~flatten =
    Sampling.with_observation broker ~binding:(`Assoc []) ~sources ~on_error:Fun.id (fun () ->
      Result.map (fun returned ->
        let refs = Option.get returned.S._meta |> Yojson.Safe.Util.member "masc.lane_sampling" in
        let current = List.map (fun key -> require (Types.evidence_of_json
          (Yojson.Safe.Util.member key refs))) ["request";"outcome"] in
        {Types.rows=[{id="answer";lane_id="fusion/computation";kind=Types.Value;
          title="answer";observed_at=1.;subject_id="analysis";clock=None;actor=None;
          fields=["model_evidence",refs;
            "input_evidence",`List (List.map Types.evidence_to_json inherited)];
          evidence=(if flatten then inherited @ current else current);related_ids=[]}];coverage=[]})
        (handler params)) in
  let previous = require (observe ~sources:(`List []) ~inherited:[] ~flatten:false) in
  let old_request = List.hd (List.hd previous.rows).evidence in
  let sources = `List [`Assoc ["source_id",`String "retained-input";
    "observations",`List [`Assoc ["evidence",`List [Types.evidence_to_json old_request]]]]] in
  let current = require (observe ~sources ~inherited:[old_request] ~flatten:false) in
  let row = List.hd current.rows in
  check bool "prior same-worker request remains explicit input lineage" true
    (List.assoc "input_evidence" row.fields = `List [Types.evidence_to_json old_request]);
  check bool "current row does not claim the prior request as its receipt" false
    (List.mem old_request row.evidence);
  check bool "old immutable request remains readable" true
    (Result.is_ok (Store.read_blob store old_request));
  check bool "flattening old input lineage still rejects the false current claim" true
    (Result.is_error (observe ~sources ~inherited:[old_request] ~flatten:true));
  check bool "replaying an old receipt for new inputs still fails" true
    (Result.is_error (Sampling.with_observation broker ~binding:(`Assoc []) ~sources
      ~on_error:Fun.id (fun () -> Ok previous))))

let test_sampling_receipt_requires_durable_journal () = with_fixture (fun _env _sw dir _docker ->
  let module Store = Masc.Lane_addon_store in
  let require = function Ok value -> value | Error detail -> fail detail in
  let store = Store.create ~root:(Filename.concat dir "receipt-store") in
  let instance_id = "receipt-worker" and request_id = "request-1" in
  let request = require (Store.write_blob store (Yojson.Safe.to_string (`Assoc [
    "kind",`String "model_request";"instance_id",`String instance_id;
    "request_id",`String request_id]))) in
  let outcome = require (Store.write_blob store (Yojson.Safe.to_string (`Assoc [
    "kind",`String "model_outcome";"instance_id",`String instance_id;
    "request",Types.evidence_to_json request;"status",`String "answered"]))) in
  let record state outcome = `Assoc ["instance_id",`String instance_id;
    "request_id",`String request_id;"request",Types.evidence_to_json request;
    "state",`String state;"outcome",outcome] in
  require (Store.save_sampling_request store ~instance_id ~request_id (record "pending" `Null));
  let terminal = record "finished" (Types.evidence_to_json outcome) in
  let directory = Filename.concat (Filename.concat (Store.root store) "sampling-outcomes")
    (Store.digest instance_id) in
  Unix.mkdir (Filename.dirname directory) 0o700;
  Unix.mkdir directory 0o700;
  let path = Filename.concat directory (Store.digest request_id ^ ".json") in
  let bytes = Yojson.Safe.to_string terminal in
  let fail_sync _ = raise (Unix.Unix_error (Unix.EIO,"fsync",path)) in
  let publication = Fs_compat.Atomic_replace_for_testing.save_file_atomic_strict_staged
    ~sync_parent:fail_sync path bytes in
  check bool "terminal was renamed but publication durability failed" true
    (match publication with Error {Fs_compat.stage=Fs_compat.After_rename;_} -> true | _ -> false);
  check bool "uncertain terminal bytes are visible" true (Sys.file_exists path);
  let load ~budget ~sync_file ~sync_parent = Store.For_testing.load_sampling_request_bounded
    ~budget ~sync_file ~sync_parent store ~instance_id ~request_id in
  let rejected label = function
    | Error (Store.Read_failed _) -> ()
    | Error (Store.Read_missing detail) -> fail (label ^ ": " ^ detail)
    | Error Store.Read_limit_exceeded -> fail (label ^ ": unexpected byte limit")
    | Ok _ -> fail (label ^ ": visible terminal authorized without durable verification") in
  let budget = Store.read_budget ~max_bytes:(String.length bytes) in
  rejected "file sync" (load ~budget ~sync_file:fail_sync
    ~sync_parent:(fun _ -> fail "failed file sync must not reach parent sync"));
  check bool "failed verification retains the aggregate read charge" true
    (match load ~budget ~sync_file:Unix.fsync ~sync_parent:Unix.fsync with
     | Error Store.Read_limit_exceeded -> true | _ -> false);
  rejected "parent sync" (load ~budget:(Store.read_budget ~max_bytes:(String.length bytes))
    ~sync_file:Unix.fsync ~sync_parent:fail_sync);
  let repaired = load ~budget:(Store.read_budget ~max_bytes:(String.length bytes))
    ~sync_file:Unix.fsync ~sync_parent:Unix.fsync in
  check bool "successful durable verification exposes the exact terminal" true
    (repaired = Ok (Some terminal));
  check bool "oversized journal fails with the typed limit before syncing" true
    (match load ~budget:(Store.read_budget ~max_bytes:(String.length bytes - 1))
      ~sync_file:(fun _ -> fail "oversized journal must not sync") ~sync_parent:Unix.fsync with
     | Error Store.Read_limit_exceeded -> true | _ -> false);
  let output : Types.output = {rows=[{id="answer";lane_id="analysis";kind=Types.Value;
    title="answer";observed_at=1.;subject_id="answer";clock=None;actor=None;
    fields=[];evidence=[request];related_ids=[]}];coverage=[]} in
  let receipts = require (Masc.Lane_addon_sampling.retained_receipts ~store ~instance_id
    ~max_bytes:1048576 output) in
  check int "durably repaired terminal can project its answer" 1 (List.length receipts);
  check string "projection carries the retained outcome" "answered"
    Yojson.Safe.Util.(List.hd receipts |> member "terminal" |> member "status" |> to_string))

(* The reply the worker receives is measured against its bound. The outcome the
   host stores for itself carries the same answer plus its identity fields, so
   it is larger, and that larger record must not turn a deliverable answer
   into a refusal. *)
let test_stored_outcome_is_not_measured_against_the_reply_bound () = with_fixture (fun _env _sw dir _docker ->
  let module Store = Masc.Lane_addon_store in
  let module Sampling = Masc.Lane_addon_sampling in
  let module S = Mcp_protocol.Sampling in
  let store = Store.create ~root:(Filename.concat dir "stored-outcome") in
  let params = match S.create_message_params_of_yojson (`Assoc ["messages",`List [];"maxTokens",`Int 1]) with
    | Ok value -> value | Error detail -> fail detail in
  let answer : S.create_message_result = {role=Assistant;
    content=Text {type_="text";text=String.make 700 'x'};model="model";stop_reason=None;_meta=None} in
  let placeholder = Types.evidence_to_json (Store.blob_reference "") in
  let reply = {answer with _meta=Some (`Assoc ["masc.lane_sampling",
    `Assoc ["request",placeholder;"outcome",placeholder]])} in
  let reply_size = String.length (Yojson.Safe.to_string (S.create_message_result_to_yojson reply)) in
  let p = {(package dir "sampling") with model_access=Types.Host_sampling;
    execution=execution_with_reply_bytes (package dir "sampling") reply_size} in
  (* The stored outcome also names its route, which the worker's reply does not. *)
  let long_route = String.make 400 'r' in
  let broker = match Sampling.create ~store ~package:p ~instance_id:"stored-outcome" ~route:long_route
    ~invoke:(fun ~route:_ ~request:_ _ -> Ok answer) () with
    | Ok value -> value | Error detail -> fail detail in
  let handler = match Sampling.for_worker broker ~package:p ~instance_id:"stored-outcome" with
    | Ok value -> value | Error detail -> fail detail in
  check bool "an answer whose reply fits the bound is delivered" true
    (Result.is_ok (run_sampling_observation broker handler params)))

let test_sampling_terminal_recovery_and_host_redaction () = with_fixture (fun _env _sw dir _docker ->
  let module Store = Masc.Lane_addon_store in
  let module Sampling = Masc.Lane_addon_sampling in
  let module S = Mcp_protocol.Sampling in
  let store = Store.create ~root:(Filename.concat dir "terminal-recovery") in
  let p = {(package dir "sampling") with model_access=Types.Host_sampling} in
  let params = match S.create_message_params_of_yojson (`Assoc ["messages",`List [];"maxTokens",`Int 1]) with
    | Ok value -> value | Error detail -> fail detail in
  let invoke instance_id answer =
    let broker = match Sampling.create ~store ~package:p ~instance_id ~route:"r"
      ~invoke:(fun ~route:_ ~request:_ _ -> answer) () with Ok value -> value | Error detail -> fail detail in
    let handler = match Sampling.for_worker broker ~package:p ~instance_id with
      | Ok value -> value | Error detail -> fail detail in
    run_sampling_observation broker handler params in
  let answer meta : S.create_message_result = {role=Assistant;content=Text {type_="text";text="answer"};
    model="model";stop_reason=None;_meta=Some meta} in
  (match invoke "unsafe-json" (Ok (answer (`Intlit "not-json"))) with
   | Ok _ -> fail "invalid serialized JSON accepted" | Error _ -> ());
  let rows = match sampling_requests store ~instance_id:"unsafe-json" with Ok rows -> rows | Error detail -> fail detail in
  check bool "invalid serialization is terminal and recoverable" true
    (List.for_all (fun row -> Yojson.Safe.Util.member "state" row = `String "finished") rows);
  let secret = "https://internal.example/token=host-secret" in
  let host_error_reply = match invoke "host-error" (Error secret) with
    | Ok _ -> fail "host failure accepted"
    | Error reply -> reply in
  let json = Yojson.Safe.from_string host_error_reply in
  check bool "host diagnostics stay out of package response" true
    (Yojson.Safe.Util.member "error" json = `Null);
  check string "error reply status is host_error" "host_error"
    (Yojson.Safe.Util.member "status" json |> Yojson.Safe.Util.to_string);
  let evidence_json = Yojson.Safe.Util.member "evidence" json in
  let outcome_ref = match Types.evidence_of_json (Yojson.Safe.Util.member "outcome" evidence_json) with
    | Ok value -> value | Error detail -> fail detail in
  let blob_content = match Store.read_blob store outcome_ref with
    | Ok bytes -> Yojson.Safe.from_string bytes | Error detail -> fail detail in
  check string "stored outcome preserves host_error status" "host_error"
    (Yojson.Safe.Util.member "status" blob_content |> Yojson.Safe.Util.to_string);
  check string "stored outcome recovers actual host error detail" secret
    (Yojson.Safe.Util.member "error" blob_content |> Yojson.Safe.Util.to_string);
  let host_error_rows = match sampling_requests store ~instance_id:"host-error" with
    | Ok rows -> rows | Error detail -> fail detail in
  check bool "host failure outcome is indexed as finished" true
    (List.for_all (fun row -> Yojson.Safe.Util.member "state" row = `String "finished") host_error_rows);
  let reply_size = String.length host_error_reply in
  let bounded_p = {p with execution=execution_with_reply_bytes p (reply_size-1)} in
  let invoke_bounded instance_id answer =
    let broker = match Sampling.create ~store ~package:bounded_p ~instance_id ~route:"r"
      ~invoke:(fun ~route:_ ~request:_ _ -> answer) () with Ok value -> value | Error detail -> fail detail in
    let handler = match Sampling.for_worker broker ~package:bounded_p ~instance_id with
      | Ok value -> value | Error detail -> fail detail in
    run_sampling_observation broker handler params in
  let overflow_result = invoke_bounded "overflow-error" (Error secret) in
  check bool "inline error response exceeding envelope is refused" true (Result.is_error overflow_result);
  (match overflow_result with
   | Error refusal ->
       check bool "overflow error refusal obeys package byte envelope" true
         (String.length (Yojson.Safe.to_string (`String refusal)) <= (Types.max_reply_bytes bounded_p));
       check string "overflow error returns compact bounded refusal"
         "sampling failed; outcome retained" refusal
   | Ok _ -> fail "oversized error reply accepted");
  let overflow_rows = match sampling_requests store ~instance_id:"overflow-error" with
    | Ok rows -> rows | Error detail -> fail detail in
  check int "overflow outcome remains indexed" 1 (List.length overflow_rows);
  check bool "overflow outcome remains indexed as finished" true
    (List.for_all (fun row -> Yojson.Safe.Util.member "state" row = `String "finished") overflow_rows);
  let overflow_row = match overflow_rows with [row] -> row | _ -> fail "missing overflow row" in
  let overflow_outcome_ref = match Types.evidence_of_json (Yojson.Safe.Util.member "outcome" overflow_row) with
    | Ok value -> value | Error detail -> fail detail in
  let overflow_blob = match Store.read_blob store overflow_outcome_ref with
    | Ok bytes -> Yojson.Safe.from_string bytes | Error detail -> fail detail in
  check string "overflow outcome recovers actual host error from storage" secret
    (Yojson.Safe.Util.member "error" overflow_blob |> Yojson.Safe.Util.to_string))

let test_sampling_blob_failure_keeps_request_evidence () = List.iter (fun block_recovery ->
  with_fixture (fun _env _sw dir _docker ->
  let module Store = Masc.Lane_addon_store in
  let module Sampling = Masc.Lane_addon_sampling in
  let module S = Mcp_protocol.Sampling in
  let store = Store.create ~root:(Filename.concat dir "blob-publication-failure") in
  let p = {(package dir "sampling") with model_access=Types.Host_sampling} in
  let params = match S.create_message_params_of_yojson
    (`Assoc ["messages",`List [];"maxTokens",`Int 1]) with
    | Ok value -> value | Error detail -> fail detail in
  let evidence_directory = Filename.concat (Store.root store) "evidence" in
  let recovery_directory = Filename.concat (Store.root store) "sampling-evidence" in
  let blocked_paths = ref [] in
  let invocations = ref 0 in
  let broker = match Sampling.create ~store ~package:p ~instance_id:"blob-failure" ~route:"r"
    ~invoke:(fun ~route:_ ~request _ ->
      incr invocations;
      let answer : S.create_message_result = {role=Assistant;
        content=Text {type_="text";text="known answer"};
        model="actual-model";stop_reason=None;_meta=None} in
      let bytes = Yojson.Safe.to_string ~std:true (`Assoc [
        "kind",`String "model_outcome";"instance_id",`String "blob-failure";
        "route",`String "r";"request",Types.evidence_to_json request;
        "status",`String "answered";"response",S.create_message_result_to_yojson answer]) in
      let hash = Store.digest bytes in
      let shard = String.sub hash 0 2 in
      let block directory ~sharded =
        let parent =
          if sharded then (
            let shard_dir = Filename.concat directory shard in
            if not (Sys.file_exists shard_dir) then Unix.mkdir shard_dir 0o700;
            shard_dir)
          else directory
        in
        let path = Filename.concat parent (hash ^ ".json") in
        Unix.mkdir path 0o700;
        blocked_paths := path :: !blocked_paths in
      (* A directory at the exact outcome filename refuses atomic publication
         under both ordinary and root users; the request stays readable. *)
      block evidence_directory ~sharded:true;
      if block_recovery then (Unix.mkdir recovery_directory 0o700; block recovery_directory ~sharded:false);
      Ok answer) () with
    | Ok value -> value | Error detail -> fail detail in
  let handler = match Sampling.for_worker broker ~package:p ~instance_id:"blob-failure" with
    | Ok value -> value | Error detail -> fail detail in
  let reply = run_sampling_observation broker handler params in
  (* Restore only the canonical destination. An unusable recovery entry must
     not prevent reconstruction from the durable terminal journal. *)
  List.iter (fun path ->
    if Filename.dirname (Filename.dirname path) = evidence_directory then Unix.rmdir path) !blocked_paths;
  check int "publication failure does not reinvoke the model" 1 !invocations;
  check bool "independent blob publication preserves the answer" (not block_recovery) (Result.is_ok reply);
  let refs = match reply with
    | Ok answer -> (match answer.S._meta with
        | Some json -> Yojson.Safe.Util.member "masc.lane_sampling" json
        | None -> fail "answer lost sampling evidence")
    | Error bytes ->
        let json = try Yojson.Safe.from_string bytes with Yojson.Json_error _ ->
          fail "publication failure lost structured request evidence" in
        check string "storage failure is not an invented model failure" "retention_error"
          Yojson.Safe.Util.(json |> member "status" |> to_string);
        check bool "storage error respects the package byte envelope" true
          (String.length (Yojson.Safe.to_string (`String bytes)) <= (Types.max_reply_bytes p));
        Yojson.Safe.Util.member "evidence" json in
  let request = match Types.evidence_of_json (Yojson.Safe.Util.member "request" refs) with
    | Ok value -> value | Error detail -> fail detail in
  check bool "request evidence remains readable" true (Result.is_ok (Store.read_blob store request));
  let rows = match sampling_requests store ~instance_id:"blob-failure" with
    | Ok rows -> rows | Error detail -> fail detail in
  let row = match rows with [row] -> row | _ -> fail "missing terminal record" in
  check string "known result remains finished" "finished"
    Yojson.Safe.Util.(row |> member "state" |> to_string);
  (* Reading the outcome back needs a readable canonical or recovery copy; the
     doubly blocked case has neither. *)
  if not block_recovery then (
    let outcome = match Types.evidence_of_json (Yojson.Safe.Util.member "outcome" row) with
      | Ok value -> value | Error detail -> fail detail in
    let terminal = match Store.read_blob store outcome with
      | Ok bytes -> Yojson.Safe.from_string bytes | Error detail -> fail detail in
    check string "recovery preserves known model result" "answered"
      Yojson.Safe.Util.(terminal |> member "status" |> to_string);
    let output : Types.output = {rows=[{id="answer";lane_id="fusion/computation";
      kind=Types.Value;title="answer";observed_at=1.;subject_id="analysis";clock=None;
      actor=None;fields=[];evidence=[request;outcome];related_ids=[]}];coverage=[]} in
    let receipts = match Sampling.retained_receipts ~store ~instance_id:"blob-failure"
      ~max_bytes:(Types.max_reply_bytes p) output with
      | Ok value -> value | Error detail -> fail detail in
    check int "downstream projection resolves the recovered outcome" 1 (List.length receipts);
    check string "receipt keeps actual model identity" "actual-model"
      Yojson.Safe.Util.(List.hd receipts |> member "terminal" |> member "response_attestation" |> member "model" |> to_string););
  let saved_recovery = recovery_directory ^ ".saved" in
  Unix.rename recovery_directory saved_recovery;
  write recovery_directory "unavailable recovery directory";
  Fun.protect ~finally:(fun () -> Unix.unlink recovery_directory; Unix.rename saved_recovery recovery_directory)
    (fun () ->
      check bool "broken recovery directory cannot hide a canonical request" true
        (Result.is_ok (Store.read_blob store request));
      check bool "bounded canonical read ignores broken recovery directory" true
        (Result.is_ok (Store.read_blob_bounded
          ~budget:(Store.read_budget ~max_bytes:(Types.max_reply_bytes p)) store request))))) [false;true]

let test_sampling_retention_error_carries_receipt () = with_fixture (fun _env _sw dir _docker ->
  let module Store = Masc.Lane_addon_store in
  let module Sampling = Masc.Lane_addon_sampling in
  let module S = Mcp_protocol.Sampling in
  let require = function Ok value -> value | Error detail -> fail detail in
  let store = Store.create ~root:(Filename.concat dir "encoded-retention-error") in
  let reference = Types.evidence_to_json (Store.blob_reference "") in
  let raw_receipt = Yojson.Safe.to_string (`Assoc ["status", `String "retention_error";
    "evidence", `Assoc ["request", reference; "outcome", reference]]) in
  let max_reply_bytes = String.length raw_receipt in
  let base = package dir "sampling" in
  let p = {base with model_access=Types.Host_sampling;
    execution=execution_with_reply_bytes base max_reply_bytes} in
  let params = require (S.create_message_params_of_yojson
    (`Assoc ["messages", `List []; "maxTokens", `Int 1])) in
  let calls = ref 0 in
  let broker = require (Sampling.create ~store ~package:p ~instance_id:"x" ~route:"r"
    ~invoke:(fun ~route:_ ~request _ ->
      incr calls;
      let bytes = Yojson.Safe.to_string ~std:true (`Assoc [
        "kind", `String "model_outcome"; "instance_id", `String "x";
        "route", `String "r"; "request", Types.evidence_to_json request;
        "status", `String "host_error"; "error", `String "failed"]) in
      check bool "terminal evidence fits independently of the wire error" true
        (String.length bytes <= max_reply_bytes);
      List.iter (fun (directory, sharded) ->
        let directory = Filename.concat (Store.root store) directory in
        if not (Sys.file_exists directory) then Unix.mkdir directory 0o700;
        let target_dir =
          if sharded then (
            let shard_dir = Filename.concat directory (String.sub (Store.digest bytes) 0 2) in
            if not (Sys.file_exists shard_dir) then Unix.mkdir shard_dir 0o700;
            shard_dir)
          else directory
        in
        Unix.mkdir (Filename.concat target_dir (Store.digest bytes ^ ".json")) 0o700)
        ["evidence", true; "sampling-evidence", false];
      Error "failed") ()) in
  let handler = require (Sampling.for_worker broker ~package:p ~instance_id:"x") in
  let reply = run_sampling_observation broker handler params in
  check int "storage failure does not reinvoke the model" 1 !calls;
  (match reply with
   | Ok _ -> fail "failed host call cannot report success"
   | Error message ->
       let receipt = Yojson.Safe.from_string message in
       let member key json = Yojson.Safe.Util.member key json in
       check bool "the retention error carries the host receipt" true
         (member "status" receipt = `String "retention_error"
          && member "request" (member "evidence" receipt) <> `Null
          && member "outcome" (member "evidence" receipt) <> `Null));
  let journal = Filename.concat (Store.root store)
    (Filename.concat "sampling-outcomes" (Store.digest "x")) in
  let paths = Sys.readdir journal in
  check int "terminal recovery journal retained" 1 (Array.length paths);
  let terminal = Yojson.Safe.from_string (Fs_compat.load_file (Filename.concat journal paths.(0))) in
  check string "bounded refusal leaves the completed result durable" "finished"
    Yojson.Safe.Util.(terminal |> member "state" |> to_string))

let test_sampling_blob_read_preserves_canonical_failure () = with_fixture (fun _env _sw dir _docker ->
  let module Store = Masc.Lane_addon_store in
  let require = function Ok value -> value | Error detail -> fail detail in
  let store = Store.create ~root:(Filename.concat dir "canonical-read") in
  let bytes = "retained sampling outcome" in
  let reference = require (Store.write_blob store bytes) in
  let hash = Store.digest bytes in
  let shard = String.sub hash 0 2 in
  let canonical = Filename.concat (Store.root store)
    (Filename.concat "evidence" (Filename.concat shard (hash ^ ".json"))) in
  Unix.unlink canonical;
  Unix.mkdir canonical 0o700;
  ignore (require (Store.write_sampling_blob store bytes));
  check string "directory obstruction permits recovery" bytes (require (Store.read_blob store reference));
  Unix.rmdir canonical;
  check string "missing canonical permits recovery" bytes (require (Store.read_blob store reference));
  write canonical (String.make (String.length bytes) 'x');
  check (result string string) "present corrupt canonical is not hidden" (Error "evidence digest mismatch")
    (Store.read_blob store reference);
  let budget = Store.read_budget ~max_bytes:(String.length bytes) in
  (match Store.read_blob_bounded ~budget store reference with
   | Error (Store.Read_failed "evidence digest mismatch") -> ()
   | _ -> fail "bounded read must report the canonical digest failure");
  Unix.unlink canonical;
  check bool "failed canonical bytes remain charged" true
    (Store.read_blob_bounded ~budget store reference = Error Store.Read_limit_exceeded);
  let recovery = Filename.concat (Store.root store)
    (Filename.concat "sampling-evidence" (Store.digest bytes ^ ".json")) in
  Unix.symlink recovery canonical;
  check bool "symlink cannot authorize recovery" true (Result.is_error (Store.read_blob store reference));
  Unix.unlink canonical;
  Unix.mkfifo canonical 0o600;
  check bool "FIFO cannot authorize recovery" true (Result.is_error (Store.read_blob store reference));
  Unix.unlink canonical;
  write canonical bytes;
  check string "valid canonical remains readable" bytes (require (Store.read_blob store reference));
  let directory = Filename.dirname canonical in
  let saved = directory ^ ".saved" in
  Unix.rename directory saved;
  Unix.symlink directory directory;
  Fun.protect ~finally:(fun () -> Unix.unlink directory; Unix.rename saved directory) (fun () ->
    check bool "unreadable canonical parent returns an error without recovery" true
      (Result.is_error (Store.read_blob store reference))))

let test_sampling_publication_requires_readable_address () = with_fixture (fun _ _ dir _ ->
  let module Store = Masc.Lane_addon_store in
  let store = Store.create ~root:(Filename.concat dir "publication-address") in
  let require = function Ok value -> value | Error detail -> fail detail in
  ignore (require (Store.write_blob store "retained request"));
  let canonical_directory = Filename.concat (Store.root store) "evidence" in
  let saved = canonical_directory ^ ".saved" in
  Unix.rename canonical_directory saved;
  write canonical_directory "not a directory";
  Fun.protect ~finally:(fun () -> Unix.unlink canonical_directory; Unix.rename saved canonical_directory)
    (fun () ->
      let result = Store.write_sampling_blob store "known model outcome" in
      check bool "publication refuses an address whose canonical boundary prevents recovery reads" true
        (Result.is_error result)))

let test_sampling_publication_rejects_symlink_parent boundary () =
  with_fixture (fun _ _ dir _ ->
    let module Store = Masc.Lane_addon_store in
    let root = Filename.concat dir "publication-owned-root" in
    let external_dir = Filename.concat dir "external-directory" in
    Unix.mkdir external_dir 0o700;
    let bytes = "known outcome stays inside the owned store" in
    let hash = Store.digest bytes in
    let shard = String.sub hash 0 2 in
    let digest_name = hash ^ ".json" in
    let link, external_blob = match boundary with
      | `Root -> root, Filename.concat external_dir ("evidence/" ^ shard ^ "/" ^ digest_name)
      | `Canonical ->
          Unix.mkdir root 0o700;
          Filename.concat root "evidence", Filename.concat external_dir (shard ^ "/" ^ digest_name)
      | `Recovery ->
          Unix.mkdir root 0o700;
          let evidence = Filename.concat root "evidence" in
          Unix.mkdir evidence 0o700;
          let shard_dir = Filename.concat evidence shard in
          Unix.mkdir shard_dir 0o700;
          Unix.mkdir (Filename.concat shard_dir digest_name) 0o700;
          Filename.concat root "sampling-evidence", Filename.concat external_dir digest_name in
    Unix.symlink external_dir link;
    Fun.protect ~finally:(fun () -> Unix.unlink link) (fun () ->
      let result = Store.write_sampling_blob (Store.create ~root) bytes in
      check bool "publication never writes through an external parent" false
        (Sys.file_exists external_blob);
      check bool "publication refuses a symlinked ownership boundary" true
        (Result.is_error result)))

let test_sampling_fallback_rejects_external_links name link () =
  List.iter (fun blocked -> with_fixture (fun _ _ dir _ ->
    let module Store = Masc.Lane_addon_store in
    let store = Store.create ~root:(Filename.concat dir (name ^ "-recovery")) in
    let bytes = "matching external outcome" in
    let require = function Ok value -> value | Error detail -> fail detail in
    let reference = require (Store.write_blob store bytes) in
    let hash = Store.digest bytes in
    let canonical = Filename.concat (Store.root store)
      ("evidence/" ^ String.sub hash 0 2 ^ "/" ^ hash ^ ".json") in
    Unix.unlink canonical;
    if blocked then Unix.mkdir canonical 0o700;
    let recovery = Filename.concat (Store.root store) "sampling-evidence" in
    Unix.mkdir recovery 0o700;
    let external_path = Filename.concat dir "external.json" in
    write external_path bytes;
    let recovery_path = Filename.concat recovery (Store.digest bytes ^ ".json") in
    link external_path recovery_path;
    Fun.protect ~finally:(fun () -> Unix.unlink recovery_path) (fun () ->
      check bool "ordinary read refuses external recovery inode" true
        (Result.is_error (Store.read_blob store reference));
      check bool "bounded read refuses external recovery inode" true
        (Result.is_error (Store.read_blob_bounded ~budget:(Store.read_budget ~max_bytes:4096) store reference)))))
    [false; true]

let test_canonical_parent_is_not_followed ~directory () =
  with_fixture (fun _ _ dir _ ->
    let module Store = Masc.Lane_addon_store in
    let require = function Ok value -> value | Error detail -> fail detail in
    let store = Store.create ~root:(Filename.concat dir "canonical-parent-store") in
    let bytes = "retained local outcome" in
    let reference = require (Store.write_blob store bytes) in
    let hash = Store.digest bytes in
    let name = hash ^ ".json" in
    let canonical_parent =
      Filename.concat (Filename.concat (Store.root store) "evidence") (String.sub hash 0 2) in
    let canonical = Filename.concat canonical_parent name in
    Unix.unlink canonical;
    Unix.mkdir canonical 0o700;
    ignore (require (Store.write_sampling_blob store bytes));
    check string "owned directory obstruction permits recovery" bytes
      (require (Store.read_blob store reference));
    let row = `Assoc ["instance_id", `String "parent-test";
      "request_id", `String "request"; "state", `String "finished";
      "outcome", Types.evidence_to_json reference; "outcome_bytes", `String bytes] in
    require (Store.save_sampling_request store ~instance_id:"parent-test" ~request_id:"request" row);
    let external_parent = Filename.concat dir "external-parent" in
    Unix.mkdir external_parent 0o700;
    if directory then Unix.mkdir (Filename.concat external_parent name) 0o700;
    let saved = canonical_parent ^ ".saved" in
    Unix.rename canonical_parent saved;
    Unix.symlink external_parent canonical_parent;
    Fun.protect ~finally:(fun () -> Unix.unlink canonical_parent; Unix.rename saved canonical_parent)
      (fun () ->
        (
          check bool "public read rejects a replaced canonical parent" true
            (Result.is_error (Store.read_blob store reference));
          check bool "bounded read rejects a replaced canonical parent" true
            (Result.is_error (Store.read_blob_bounded ~budget:(Store.read_budget ~max_bytes:4096) store reference)))))

let test_relative_store_root ~sequence () =
  let module Store = Masc.Lane_addon_store in
  let previous = Sys.getcwd () in
  let directory = Filename.temp_file "lane-relative-" ".fixture" in
  Sys.remove directory;
  Unix.mkdir directory 0o700;
  Fun.protect ~finally:(fun () -> Sys.chdir previous; remove_tree directory) (fun () ->
    Sys.chdir directory;
    let root = "retained" in
    let require = function Ok value -> value | Error detail -> fail detail in
    let store = Store.create ~root in
    if sequence then (
      let snapshot = require (Store.retain_jsonl store ~history:"relative" ~entry_count:2
        ~newest_first:["second\n"; "first\n"] ~encode:Fun.id) in
      check string "relative root retained sequence is readable after reopen" "first\nsecond\n"
        (require (Store.read_jsonl (Store.create ~root) snapshot.reference)))
    else (
      let reference = require (Store.write_blob store "relative blob") in
      check string "relative root published blob is readable after reopen" "relative blob"
        (require (Store.read_blob (Store.create ~root) reference))))

let test_exported_tools_follow_worker_lifetime () = with_fixture (fun env sw dir docker ->
  let start_export mode = Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:(Random_id.uuid_v7 ())
    ~package:{ (package dir mode) with exported_tools = ["machine_step"] }
    ~docker_command:docker () in
  let worker = unwrap (start_export "exports") in
  let tools = Worker.exported_tools worker in
  check (list string) "only explicit exports" ["machine_step"]
    (List.map (fun (tool : Mcp_protocol.Mcp_types.tool) -> tool.name) tools);
  (match tools with
   | [tool] -> check string "worker owns schema" "integer"
       Yojson.Safe.Util.(tool.input_schema |> member "properties" |> member "frames" |> member "type" |> to_string)
   | _ -> fail "one exported schema expected");
  check bool "declared tool is callable" true
    (Result.is_ok (Worker.call_exported_tool worker ~name:"machine_step" ~arguments:(`Assoc ["frames", `Int 1])));
  check bool "control tool is not callable as an export" true
    (Result.is_error (Worker.call_exported_tool worker ~name:"lane_observe" ~arguments:(`Assoc [])));
  unwrap (Worker.stop worker);
  check bool "stale worker call is refused after stop" true
    (match Worker.call_exported_tool worker ~name:"machine_step" ~arguments:(`Assoc []) with
     | Error Worker.Stopped -> true | _ -> false);
  check int "stopped worker withdraws its tools" 0 (List.length (Worker.exported_tools worker));
  check bool "missing declared export fails startup" true (Result.is_error (start_export "good"));
  check bool "ambiguous advertised export fails startup" true (Result.is_error (start_export "duplicate_exports")))

let test_selected_hooks_bound_actual_dispatch () = with_fixture (fun env sw dir docker ->
  let start mode hooks = Worker.start ~sw ~clock:(Eio.Stdenv.clock env) ~control_timeout_sec ~installation_id:"fixture-installation"
    ~mgr:(Eio.Stdenv.process_mgr env) ~instance_id:(Random_id.uuid_v7 ())
    ~package:{(package dir mode) with exported_tools=["machine_step"];tool_hooks=hooks}
    ~docker_command:docker () in
  let worker = unwrap (start "contract_exports" [Types.Validate_input;Types.Validate_output]) in
  let calls = Filename.concat dir (Worker.container_id worker ^ ".calls") in
  check bool "invalid input is refused before RPC" true
    (match Worker.call_exported_tool worker ~name:"machine_step" ~arguments:(`Assoc ["frames",`String "bad"]) with
     | Error (Worker.Host_refusal (Lane_addon_call_context.Rejected _)) -> true | _ -> false);
  check bool "no worker command was sent" false (Sys.file_exists calls);
  let result = unwrap (Worker.call_exported_tool worker ~name:"machine_step" ~arguments:(`Assoc ["frames",`Int 1])) in
  check bool "valid reply preserves metadata" true (result._meta = Some (`Assoc ["actual_reply",`Bool true]));
  let raw_replies = ref 0 in
  check bool "invalid success after dispatch is a protocol failure" true
    (match Worker.call_exported_tool ~on_result:(fun _ -> incr raw_replies) worker
      ~name:"machine_step" ~arguments:(`Assoc ["frames",`Int (-1)]) with
     | Error (Worker.Protocol_failed _) -> true | _ -> false);
  check int "raw failed-contract reply remains observable" 1 !raw_replies;
  check string "both commands ran exactly once" "2" (In_channel.with_open_bin calls In_channel.input_all);
  let error = unwrap (Worker.call_exported_tool worker ~name:"machine_step" ~arguments:(`Assoc ["frames",`Int (-2)])) in
  check bool "explicit error preserves effect metadata without inventing successful output" true
    (error.is_error = Some true && error._meta = Some (`Assoc ["effect",`String "unknown"]));
  unwrap (Worker.stop worker);
  check bool "selected output contract must exist before publication" true
    (Result.is_error (start "exports" [Types.Validate_output])))

let test_persistent_state_requires_exact_owner () =
  let module State = Masc.Lane_addon_worker_state in
  let owner installation_id =
    match State.create_owner ~workspace_root:(Sys.getcwd ()) ~installation_id ~package_id:"machine" with
    | Ok owner -> owner | Error message -> fail message in
  let first = owner "installation-a" in
  let second = owner "installation-b" in
  check bool "different logical installations do not share state" false
    (String.equal (State.volume_name first) (State.volume_name second));
  let labels = ref None in
  let creates = ref 0 in
  let run ~operation:_ args = match args with
    | ["volume"; "ls"; "--filter"; _; "--format"; _] ->
        Ok (match !labels with None -> "" | Some _ -> Yojson.Safe.to_string (`String (State.volume_name first)))
    | ["volume"; "create"; "--label"; label; name] ->
        incr creates;
        let at = String.index label '=' in
        labels := Some [String.sub label 0 at, `String (String.sub label (at+1) (String.length label-at-1))];
        Ok name
    | ["volume"; "inspect"; name] ->
        Ok (Yojson.Safe.to_string (`List [`Assoc ["Name", `String name;
          "Labels", `Assoc (Option.value ~default:[] !labels)]]))
    | _ -> fail "state allocation attempted an unexpected Docker operation" in
  let ensure () = match State.ensure ~run first with
    | Ok mount -> mount | Error message -> fail message in
  let mount = ensure () in
  check string "reconnect uses the same owned state" mount (ensure ());
  check int "owned state is created only once" 1 !creates;
  labels := Some ["masc.lane.state.owner", `String "foreign"];
  check bool "a same-name foreign volume never grants a mount" true
    (Result.is_error (State.ensure ~run first));
  check bool "daemon failure is not treated as absence" true
    (Result.is_error (State.ensure ~run:(fun ~operation:_ _ -> Error "daemon unavailable") first));
  check int "refusals never recreate or delete state" 1 !creates

(* A host_process worker keeps persistent state in a directory below the store
   root. The owner is recorded beside the directory the worker is handed, and a
   directory that this owner did not make is refused. *)
let test_native_state_directory_has_one_owner () =
  let module State = Masc.Lane_addon_worker_state in
  let root = Filename.temp_dir "native-state-" "" in
  Fun.protect ~finally:(fun () -> remove_tree root) (fun () ->
    let owner installation_id package_id =
      match State.create_owner ~workspace_root:root ~installation_id ~package_id with
      | Ok owner -> owner | Error message -> fail message in
    let first = owner "installation-a" "machine" in
    let ensure owner = State.ensure_native_directory ~root owner in
    let state = match ensure first with Ok state -> state | Error message -> fail message in
    check bool "the worker's directory is absolute and below the store root" true
      (not (Filename.is_relative state) && String.starts_with ~prefix:root state);
    check int "the worker's directory is private" 0o700 ((Unix.stat state).Unix.st_perm land 0o777);
    check (list string) "the owner is recorded beside the worker's directory, not inside it" []
      (Array.to_list (Sys.readdir state));
    Out_channel.with_open_bin (Filename.concat state "saved") (fun out -> output_string out "keep");
    check (result string string) "a second attach receives the same directory" (Ok state) (ensure first);
    check bool "what the worker wrote is still there" true (Sys.file_exists (Filename.concat state "saved"));
    let other = match ensure (owner "installation-b" "machine") with
      | Ok state -> state | Error message -> fail message in
    check bool "another installation does not share state" false (String.equal state other);
    let entry = Filename.dirname state in
    let owner_file = Filename.concat entry "owner" in
    Out_channel.with_open_bin owner_file (fun out -> output_string out "[\"someone-else\",\"machine\"]");
    Unix.chmod owner_file 0o600;
    check bool "a directory another owner recorded is refused, not reused" true
      (Result.is_error (ensure first));
    check bool "the refused directory keeps its contents" true
      (Sys.file_exists (Filename.concat state "saved"));
    Sys.remove owner_file;
    check bool "an entry with contents and no owner is not claimed" true (Result.is_error (ensure first));
    Sys.remove (Filename.concat state "saved");
    check (result string string) "an entry left empty by an interrupted attach is completed"
      (Ok state) (ensure first);
    (* The owner is published whole, so a crash leaves at most a staged file;
       it does not make the entry look used, and an empty owner record is a
       refusal, not a claim. *)
    Sys.remove owner_file;
    Out_channel.with_open_bin (Filename.concat entry "owner.leftover.new") (fun out -> output_string out "half");
    check (result string string) "a staged leftover does not hide an unclaimed entry" (Ok state) (ensure first);
    check string "the owner is written whole" "[\"installation-a\",\"machine\"]"
      (In_channel.with_open_bin owner_file In_channel.input_all);
    Sys.remove owner_file;
    Out_channel.with_open_bin owner_file (fun _ -> ());
    Unix.chmod owner_file 0o600;
    check bool "an empty owner record is refused, not reclaimed" true (Result.is_error (ensure first));
    Unix.chmod entry 0o750;
    check bool "an entry open to the group is refused" true (Result.is_error (ensure first));
    check bool "a relative store root is refused" true
      (Result.is_error (State.ensure_native_directory ~root:"relative" first)))

let test_caller_context_is_a_separate_envelope () =
  let module Context = Lane_addon_call_context in
  let arguments = `Assoc ["caller", `String "forged"] in
  let encoded = Context.to_json ~tool:"machine_step" ~arguments ~principal:(Context.Keeper "actual") in
  let decoded = match Context.of_json encoded with Ok value -> value | Error message -> fail message in
  check bool "inner caller is ordinary tool data" true (decoded.arguments = arguments);
  check bool "outer principal remains host-owned" true (decoded.principal = Context.Keeper "actual");
  let duplicated = match encoded with `Assoc fields -> `Assoc (("caller", `Assoc ["kind", `String "operator"])::fields) | _ -> assert false in
  check bool "duplicate caller authority is rejected" true (Result.is_error (Context.of_json duplicated));
  check bool "the private control tool is never exported" true
    (Result.is_error (Types.validate_exported_tools ~action_tool:None [Context.tool_name]))

let () = run "Lane Add-on worker" [ "lifecycle", [
  test_case "Apple state has one writer and survives detach" `Quick test_apple_state_has_one_writer_and_survives_detach;
  test_case "Apple recovery requires exact owner and known enumeration" `Quick test_apple_control_refuses_unknown_state_and_recovers_exact_owner;
  test_case "Apple stale handle preserves replacement incarnation" `Quick test_apple_stale_handle_preserves_replacement;
  test_case "Apple create receipt and resources are verified" `Quick test_apple_create_receipt_and_verified_resources;
  test_case "exported tools follow worker lifetime" `Quick test_exported_tools_follow_worker_lifetime;
  test_case "selected hooks bound actual dispatch and never replay" `Quick test_selected_hooks_bound_actual_dispatch;
  test_case "canonical missing under external parent refuses public read" `Quick
    (test_canonical_parent_is_not_followed ~directory:false);
  test_case "canonical directory under external parent refuses public read" `Quick
    (test_canonical_parent_is_not_followed ~directory:true);
  test_case "relative store root blob roundtrip" `Quick (test_relative_store_root ~sequence:false);
  test_case "relative store root sequence roundtrip" `Quick (test_relative_store_root ~sequence:true);
  test_case "sampling publication rejects canonical parent symlink" `Quick
    (test_sampling_publication_rejects_symlink_parent `Canonical);
  test_case "sampling publication rejects recovery parent symlink" `Quick
    (test_sampling_publication_rejects_symlink_parent `Recovery);
  test_case "sampling publication rejects root symlink" `Quick
    (test_sampling_publication_rejects_symlink_parent `Root);
  test_case "sampling publication requires readable address" `Quick test_sampling_publication_requires_readable_address;
  test_case "sampling fallback rejects external symlinks" `Quick
    (test_sampling_fallback_rejects_external_links "symlink" (fun target path -> Unix.symlink target path));
  test_case "caller context stays outside model arguments" `Quick test_caller_context_is_a_separate_envelope;
  test_case "persistent worker state verifies exact ownership" `Quick test_persistent_state_requires_exact_owner;
  test_case "native persistent state has one owner and survives attach" `Quick test_native_state_directory_has_one_owner;
  test_case "sampling fallback rejects external hardlinks" `Quick
    (test_sampling_fallback_rejects_external_links "hardlink" (fun target path -> Unix.link target path));
  test_case "sampling reads preserve canonical failures" `Quick test_sampling_blob_read_preserves_canonical_failure;
  test_case "sampling attestation binds exact UTF-8 and image bytes" `Quick
    test_sampling_attestation_binds_exact_utf8_and_image_data;
  test_case "large sampling sources omit repeated response bodies" `Quick
    test_large_sampling_sources_fit_without_duplicate_response_bodies;
  test_case "current receipt keeps same-worker input lineage separate" `Quick
    test_current_sampling_receipt_keeps_same_instance_input_lineage;
  test_case "sampling retention error carries the receipt" `Quick test_sampling_retention_error_carries_receipt;
  test_case "sampling blob failure keeps request evidence" `Quick test_sampling_blob_failure_keeps_request_evidence;
  test_case "sampling receipt requires durable journal" `Quick test_sampling_receipt_requires_durable_journal;
  test_case "receipt projection reads shared outcome once" `Quick test_receipt_projection_reads_shared_outcome_once;
  test_case "sampling terminal recovery and host redaction" `Quick test_sampling_terminal_recovery_and_host_redaction;
  test_case "stored outcome is not measured against the reply bound" `Quick test_stored_outcome_is_not_measured_against_the_reply_bound;
  test_case "sampling reply bound and ancestor durability" `Quick test_sampling_response_bound_and_directory_durability;
  test_case "sampling refuses nonfinite retained evidence" `Quick test_sampling_refuses_nonfinite_evidence;
  test_case "known sampling outcomes survive cancellation" `Quick test_known_sampling_outcome_survives_cancellation;
  test_case "declared sampling requires the exact host callback" `Quick test_declared_sampling_requires_exact_host_callback;
  test_case "Docker resolves an immutable image before tag changes" `Quick test_docker_resolved_image_is_the_executed_image;
  test_case "Docker refuses a mismatched image before package start" `Quick test_docker_wrong_image_never_starts;
  test_case "Docker refuses malformed image identities before create" `Quick test_docker_malformed_image_never_creates;
  test_case "native package never reaches container control" `Quick test_native_package_never_reaches_container_control;
  test_case "image preview is read only and preserves engine failures" `Quick test_image_preview_does_not_create_worker;
  test_case "image inspection timeout returns typed Control_timed_out" `Quick
    test_inspect_image_control_timeout_is_typed;
  test_case "required image label is read from the resolved image" `Quick
    test_required_image_label_is_read_from_the_resolved_image;
  test_case "docker control ignores the package reply bound" `Quick test_docker_control_ignores_the_package_reply_bound;
  test_case "world action and binary artifact ingress" `Quick test_world_action_artifact_ingress;
  test_case "persistent state has one writer and survives detach" `Quick
    test_persistent_state_has_one_writer_and_survives_detach;
  test_case "structured observation and exact removal" `Quick test_structured_observation_and_exact_removal;
  test_case "host result continuation crosses the real worker control ports" `Quick
    test_host_result_continuations_cross_the_real_worker_port;
  test_case "blocked observation preserves other owner" `Quick test_hanging_observation_is_optional_and_detachable;
  test_case "blocked initialization can detach" `Quick test_initialize_can_be_detached;
  test_case "resource refusal and bounded response" `Quick test_resource_refusal_and_bounded_reply;
  test_case "cleanup failure remains retryable" `Quick test_cleanup_failure_can_be_retried;
  test_case "restart cleanup verifies exact owner" `Quick test_restart_cleanup_requires_exact_owner;
  test_case "restart recovers without a create receipt" `Quick test_restart_without_create_receipt;
  test_case "deterministic name cannot authorize foreign cleanup" `Quick test_name_collision_preserves_foreign_owner;
  test_case "absence requires a successful Docker query" `Quick test_absence_requires_available_daemon;
  test_case "recovery bounds an unresponsive Docker control command" `Quick test_recovery_control_command_times_out;
  test_case "lost create response preserves unrelated containers" `Quick test_failed_create_receipt_cleans_only_owned_container;
  test_case "a create that lands late is removed when the switch is released" `Quick
    test_a_create_that_lands_late_is_removed_when_the_switch_is_released;
  test_case "created identity precedes blocked inspect" `Quick test_created_identity_precedes_blocked_inspection;
  test_case "engine identity comes from the info command" `Quick test_engine_identity_comes_from_the_info_command;
  test_case "Apple engine identity is the service root" `Quick test_apple_engine_identity_is_the_service_app_root;
  test_case "engine identity parsing has no default" `Quick test_engine_identity_parsing_has_no_default;
  test_case "container stderr is kept per installation" `Quick test_container_stderr_is_kept_per_installation;
  test_case "Apple container names fit the engine" `Quick test_apple_container_names_fit_the_engine;
  test_case "a blank label reads as no label" `Quick test_a_blank_label_reads_as_no_label;
  test_case "start is refused before create when the engine is unreachable" `Quick
    test_start_is_refused_before_create_when_the_engine_is_unreachable;
  test_case "a different engine cannot confirm a release" `Quick
    test_a_different_engine_cannot_confirm_a_release;
  test_case "an engine that changes during a query does not confirm absence" `Quick
    test_an_engine_that_changes_during_a_query_does_not_confirm_absence;
  test_case "an unreadable engine identity is not the recorded one" `Quick
    test_an_unreadable_engine_identity_is_not_the_recorded_one;
  test_case "the engine is recorded before the first create" `Quick
    test_the_engine_is_recorded_before_the_first_create;
  test_case "a dead predecessor is cleared from the writer slot" `Quick
    test_a_dead_predecessor_is_cleared_from_the_writer_slot;
  test_case "a live sibling is never removed from the writer slot" `Quick
    test_a_live_sibling_is_never_removed_from_the_writer_slot;
  test_case "a foreign holder of the writer slot is refused and named" `Quick
    test_a_foreign_holder_of_the_writer_slot_is_refused_and_named;
  test_case "an unremovable predecessor is reported with its incarnation" `Quick
    test_an_unremovable_predecessor_is_reported_with_its_incarnation;
  test_case "the holder condition reads the container it was refused for" `Quick
    test_the_holder_condition_reads_the_container_it_was_refused_for;
  test_case "an Apple dead predecessor is cleared from the writer slot" `Quick
    test_an_apple_dead_predecessor_is_cleared_from_the_writer_slot;
  test_case "a sweep removes only the dead containers of its own base path" `Quick
    test_a_sweep_removes_only_the_dead_containers_of_its_own_base_path;
  test_case "a sweep touches nothing while the engine does not answer" `Quick
    test_a_sweep_touches_nothing_while_the_engine_does_not_answer;
]]
