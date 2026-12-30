open Masc
module B = Browser_lane
module W = Browser_addon_wire
type t = {stop:unit -> unit}
type worker = { serves : B.Backend.t; clients : B.client_info list; exports : bool }
type snapshot_state = Snapshot_clients of B.client_info list | Snapshot_unavailable
  | Snapshot_ego_refused of { space : string; ids : int list }
type attached = {
  serves : B.Backend.t;
  instance_id : string;
  polled : unit -> string list;
  commands : unit -> (B.route * B.verb) list;
  set_snapshot : snapshot_state -> unit;
  close_space : string -> unit;
  drop_space : string -> unit;
  end_space : string -> unit;
  hold_space : string -> unit;
  release_space : string -> unit;
  fail_observation : string -> unit;
  lose_reply : string -> unit;
  declare_space : name:string -> profile:string -> string;
}
type opened_space = { name : string; profile : string; client : B.client_info }
let detach t=t.stop ()
let require = function Ok value -> value | Error detail -> failwith detail
let write path data =
  let temp=path ^ ".tmp" in
  Out_channel.with_open_bin temp (fun out -> output_string out data);
  Unix.rename temp path
let server={|import argparse,json,os,socket,sys,threading,time
p=argparse.ArgumentParser()
p.add_argument("root");p.add_argument("--socket");p.add_argument("--incarnation");p.add_argument("--max-message-bytes")
p.add_argument("--backend",required=True)
p.add_argument("--live-ego-command")
p.add_argument("--live-ego-space")
a=p.parse_args()
# A worker told to serve a Space by name lists that Space's one connection.
# A name the fixture does not know, or one that lives in another Profile, does
# not open: the worker ends before it answers, as an ego worker that could not
# open its Space does.
space=json.loads(a.live_ego_space) if a.live_ego_space else {}
opened=None
if "name" in space:
    with open(os.path.join(a.root,"spaces.json")) as src: spaces=json.load(src)
    known=spaces.get(space["name"])
    if known is None or known["profile"]!=space["profile"]: sys.exit("the scripted ego does not open that Space")
    opened=known["client"]
    # A worker that starts makes the Space again: a name a test closed is
    # listed by this worker and by none that served it before.
    closed=os.path.join(a.root,"closed",space["name"])
    if os.path.exists(closed): os.unlink(closed)
    # A name a test dropped is gone from ego, and the worker lists it until it
    # is asked about its Space, as an ego worker that stood idle does.
    dropped=os.path.join(a.root,"dropped",space["name"])
    if os.path.exists(dropped): os.unlink(dropped)
    # A worker a test ends leaves on its own, as an ego worker whose process
    # died does. A worker started for the name afterwards serves it again.
    ended=os.path.join(a.root,"ended",space["name"])
    if os.path.exists(ended): os.unlink(ended)
    def leave():
        while not os.path.exists(ended): time.sleep(0.001)
        os._exit(1)
    threading.Thread(target=leave,daemon=True).start()
    # A worker a test holds does not answer its start until it is released.
    held=os.path.join(a.root,"held",space["name"])
    # A worker whose observation a test fails answers no snapshot. The
    # runtime observes a browser worker by its snapshot, so each observation
    # fails while the worker keeps running. A worker started for the name
    # afterwards observes again.
    unobservable=os.path.join(a.root,"unobservable",space["name"])
    if os.path.exists(unobservable): os.unlink(unobservable)
    # The reply to the one next command is lost: the transport fails and the
    # worker keeps serving.
    lost=os.path.join(a.root,"lost",space["name"])
    if os.path.exists(lost): os.unlink(lost)
s=socket.socket(socket.AF_UNIX,socket.SOCK_STREAM);s.bind(a.socket);s.listen()
def control(conn):
    with conn:
        req=json.loads(conn.makefile("rb").readline())
        if req["incarnation"]!=a.incarnation: raise RuntimeError("wrong incarnation")
        op=req["operation"]
        if op=="retire":
            conn.sendall((json.dumps({"reply":"receipt"})+"\n").encode())
            return
        if op in ("download_claim","download_commit","download_release"):
            with open(os.path.join(a.root,"downloads.json")) as src: downloads=json.load(src)
            if req["id"] not in downloads: raise RuntimeError("unknown download grant")
            if op=="download_claim": result={"reply":"download","value":{"kind":"published","receipt":downloads[req["id"]]}}
            else: result={"reply":"receipt"}
            conn.sendall((json.dumps(result)+"\n").encode())
            return
        if op=="poll":
            with open(os.path.join(a.root,"polls"),"a") as out: out.write(req["client"]["clientId"]+"\n")
            conn.sendall((json.dumps({"reply":"poll","command":None,"state_id":"fixture"})+"\n").encode())
            return
        # The host asks a Space's worker about the Space before it gives the
        # connection to a caller that finds it open.
        if op=="issue" and opened is not None and req["only_if_idle"] and req["command"]["args"]=={"action":"space_status"}:
            missing=os.path.exists(dropped)
            if missing: os.replace(dropped,closed)
            payload={"ok":False,"error":"the Space is missing"} if missing else {"ok":True,"data":{}}
            conn.sendall((json.dumps({"reply":"issue","answer":{"status":"answered","payload":payload}})+"\n").encode())
            return
        if op!="snapshot": raise RuntimeError("fixture exposes snapshot, idle Space status, poll, retirement and download grants only")
        # The fixture's own worker stops answering its snapshot for every
        # reader; a worker opened for a Space does so by its own marker.
        if (opened is None and os.path.exists(os.path.join(a.root,"snapshot-unavailable"))) or \
           (opened is not None and os.path.exists(unobservable)):
            conn.sendall((json.dumps({"reply":"receipt"})+"\n").encode())
            return
        with open(os.path.join(a.root,"clients.json")) as src: clients=json.load(src)
        ego_refused=[]
        if opened is not None:
            clients=[opened]
            # As the ego worker does, the connection of a Space that is gone is
            # no longer listed, and the snapshot says why.
            if os.path.exists(closed):
                clients=[]
                ego_refused=[{"backend":"ego","reason":"space_missing","space":space["name"],
                    "spaceId":opened["space"]["id"],"observedAt":1.0,"recheck":"take_over"}]
        elif os.path.exists(os.path.join(a.root,"unavailable.json")):
            with open(os.path.join(a.root,"unavailable.json")) as src: ego_refused=json.load(src)
        result={"reply":"snapshot","snapshot":{"state":"serving","clients":clients,"unavailable":ego_refused}}
        conn.sendall((json.dumps(result)+"\n").encode())
def serve():
    while True:
        conn,_=s.accept();threading.Thread(target=control,args=(conn,),daemon=True).start()
threading.Thread(target=serve,daemon=True).start()
for line in sys.stdin:
    req=json.loads(line)
    if "id" not in req: continue
    method=req["method"]
    if method=="initialize":
        while opened is not None and os.path.exists(held): time.sleep(0.001)
        result={"protocolVersion":"2025-11-25","capabilities":{"tools":{}},"serverInfo":{"name":"scripted-browser-adapter","version":"1"}}
    elif method=="tools/list":
        with open(os.path.join(a.root,"tool.json")) as src: tool=json.load(src)
        result={"tools":[{"name":"lane_observe","inputSchema":{"type":"object"}},{"name":"lane_call","inputSchema":{"type":"object"}},tool]}
    elif method=="tools/call":
        if req["params"]["name"]=="lane_call":
            if req["params"]["arguments"]["tool"]!="browser_command": raise RuntimeError("wrong exported tool")
            if opened is not None and os.path.exists(lost):
                os.unlink(lost)
                print(json.dumps({"jsonrpc":"2.0","id":req["id"],"error":{"code":-32000,"message":"scripted lost reply"}}),flush=True)
                continue
            # Installations of one package share this root, and each numbers
            # its requests from its own first one.
            name="".join(c if c.isalnum() else "_" for c in a.incarnation)+"-"+str(req["id"])
            path=os.path.join(a.root,"requests",name+".json")
            # Which worker received it: the Space this one serves by name, or
            # none for a worker the fixture attached.
            received=dict(req["params"]["arguments"]);received["fixtureSpace"]=space.get("name")
            with open(path+".tmp","w") as out: json.dump(received,out)
            os.replace(path+".tmp",path)
            answer=os.path.join(a.root,"answers",name+".json")
            while not os.path.exists(answer): time.sleep(0.001)
            with open(answer) as src: result=json.load(src)
            os.unlink(answer)
        else: result={"content":[],"structuredContent":{"rows":[],"coverage":[]}}
    else: raise RuntimeError(method)
    print(json.dumps({"jsonrpc":"2.0","id":req["id"],"result":result}),flush=True)
|}
(* The failure class and effect phase the scripted adapter reports for a
   lane answer, read from the answer as the browser host wrote it. *)
let answer_result ~lane ~tool_name ~start_time answer =
  (* The class and effect come from the worker tool's own reading of the
     reply; only the message is the fixture's. A success without data is a
     reply the host cannot read. *)
  let failed ?data message = match Browser_addon_tool.failure_of_reply (W.Issue_result (Ok answer)) with
    | Some (class_, effect_disposition) ->
      Tool_result.make_err ~tool_name ~start_time ~class_ ?data ~effect_disposition message
    | None -> Tool_result.make_err ~tool_name ~start_time ~class_:Tool_result.Runtime_failure message in
  match answer with
  | B.Answered (`Assoc fields) ->
    (match List.assoc_opt "ok" fields, List.assoc_opt "data" fields with
     | Some (`Bool true), Some data -> Tool_result.make_ok ~tool_name ~start_time ~data ()
     | Some (`Bool false), data ->
       failed ?data (match List.assoc_opt "error" fields with
         | Some (`String message) -> message
         | _ -> "browser backend failed without an error message")
     | _ -> failed "invalid browser backend response")
  | B.Answered _ -> failed "invalid browser backend response"
  | B.Lane_absent -> failed (Printf.sprintf "the %s browser lane is absent" (B.Lane_name.to_wire lane))
  | B.Timed_out -> failed "the browser lane did not answer in time; the dispatched outcome is unknown"
  | B.Rejected_before_effect reason | B.Refused reason -> failed reason
(* A worker states no browser identity; the host adds the one it chose. A
   workflow's pictures leave it as image blocks after the receipt. *)
let response ~route verb answer =
  let data,images=Browser_workflow_pictures.send ~room:max_int (W.reply_to_json (W.Issue_result (Ok answer))) in
  let typed=answer_result ~lane:(B.route_lane_name route)
    ~tool_name:(B.verb_to_string verb) ~start_time:(Tool_timing.start ()) answer in
  Mcp_protocol.Mcp_types.tool_result_to_yojson {
    content=Mcp_protocol.Mcp_types.TextContent {type_="text";text=Yojson.Safe.to_string data;annotations=None}::images;
    is_error=Some (Tool_result.is_failed typed);structured_content=Some data;
    _meta=Lane_addon_tool_result.metadata typed}
(* The PATH that finds the native launcher, the Eio test context and the
   workspace for every worker of one run. [root] is removed only once every
   worker has settled. *)
let with_env ~env ~config run =
  let root=Filename.temp_dir "browser-addon-fixture-" "" in
  (* A worker listens on a socket below the temporary folder. A socket's path
     holds at most 103 bytes on macOS, and the temporary folder a test is given
     takes most of them there. *)
  let given_temp_dir=Filename.get_temp_dir_name () in
  let sockets=Filename.temp_dir ~temp_dir:"/tmp" "masc-bf-" "" in
  Filename.set_temp_dir_name sockets;
  let previous=Sys.getenv_opt "PATH" in
  let launcher=Filename.concat (Filename.dirname Sys.executable_name) "../bin/masc_native_addon_launcher.exe"
    |> Unix.realpath in
  let bin=Filename.concat root "bin" in Unix.mkdir bin 0o700;
  Unix.symlink launcher (Filename.concat bin "masc-native-addon-launcher");
  (* The scripted adapter never starts a browser child. A guardian lookup
     nevertheless belongs to canonical launch preparation; accidental use of
     this fixture-only stand-in must fail instead of opening a browser. *)
  Unix.symlink "/bin/false" (Filename.concat bin "masc-browser-process-owner");
  Unix.putenv "PATH" (bin ^ ":" ^ Option.value ~default:"" previous);
  let settled=ref false in
  Fun.protect ~finally:(fun () ->
    (match previous with None -> Unix.unsetenv "PATH" | Some value -> Unix.putenv "PATH" value);
    Filename.set_temp_dir_name given_temp_dir;
    if !settled then (Fs_compat.remove_tree root;Fs_compat.remove_tree sockets)) (fun () ->
    Eio.Switch.run (fun sw ->
      Fs_compat.set_fs (Eio.Stdenv.fs env);
      Eio_context.with_test_env ~sw ~clock:(Eio.Stdenv.clock env)
        ~mono_clock:(Eio.Stdenv.mono_clock env) ~net:(Eio.Stdenv.net env) (fun () ->
        Eio_context.set_env env;
        Lane_addon_runtime.For_testing.reset ();
        (* A served workspace has its .masc directory before any Lane Add-on
           attaches, and the Lane Add-on store creates only its own root under
           it. Tests that start from a bare temp directory get the same. *)
        Fs_compat.mkdir_p (Workspace.masc_dir config);
        let saved=Runtime_config_commit.For_testing.snapshot () in
        Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore saved) (fun () ->
          let path=Filename.concat root "runtime.toml" in
          write path {|[providers.codex]
protocol = "codex-app-server"
command = "/bin/false"
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "codex" }]
[runtime.services.codex.models.codex]
max-context = 400000
[browser.live.ego]
command = "/bin/false"
[browser.live.ego.space]
agent_space_id = 0
[browser.live.masc]
command = "/bin/false"
[browser.live.masc.space]
agent_space_id = 0
|};
          require (Runtime.init_default ~config_path:path);
          run ~sw ~root ~settle:(fun () -> settled:=true)))))
let dispatch ~config operation fields=Lane_addon_runtime.dispatch ~keeper_caller:Keeper_access.Operator_keeper_turn
  ~caller:"browser-fixture"
  ~access:Lane_addon_sources.Operator_configuration ~config ~operation (`Assoc fields)
  |> Result.map_error Lane_addon_operation.error_to_string |> require
let phase ~config id =
  let instances=dispatch ~config Lane_addon_operation.Inspect ["instance_id",`String id]
    |> Yojson.Safe.Util.member "instances" |> Yojson.Safe.Util.to_list in
  match instances with
  | [instance] -> Yojson.Safe.Util.member "phase" instance
      |> Lane_addon_types.phase_of_json |> require
  | []|_::_::_ -> failwith "scripted browser worker inspection lost its exact instance"
let wait ~env predicate = let rec loop ()=if predicate () then () else
  (Eio.Time.sleep (Eio.Stdenv.clock env) 0.001;loop ()) in loop ()
(* One scripted worker under [root]/[name], attached with its own package.
   [backend] is the one source its package names, or none for the package
   that serves every source. Answers [stop] once its worker detached. *)
let start ~sw ~env ~config ~root ~name ~backend ~exports ~clients ~opened ~downloads ~received ~respond =
  let root=Filename.concat root name in Unix.mkdir root 0o700;
  let requests=Filename.concat root "requests" and answers=Filename.concat root "answers" in
  Unix.mkdir requests 0o700;Unix.mkdir answers 0o700;
  let tool=Browser_addon_tool.definition in
  let current_clients=ref clients and commands=ref [] in
  let row client=match W.client_to_json client with
    | `Assoc fields -> `Assoc (("interactions",`List [])::("lastActivities",`List [])::("spaceObservation",`Null)::("spacePresence",(match client.Browser_lane.space with
        | None -> `Null | Some space -> Browser_ego_space_observation.presence_to_json
          {space_id=space.id;observed_at=1.;state=Present}))::fields)
    | value -> value in
  let write_clients clients=write (Filename.concat root "clients.json")
    (Yojson.Safe.to_string (`List (List.map row clients))) in
  write_clients clients;
  write (Filename.concat root "spaces.json") (Yojson.Safe.to_string (`Assoc (List.map (fun (space:opened_space) ->
    space.name,`Assoc ["profile",`String space.profile;"client",row space.client]) opened)));
  let closed=Filename.concat root "closed" in Unix.mkdir closed 0o700;
  let dropped=Filename.concat root "dropped" in Unix.mkdir dropped 0o700;
  let ended=Filename.concat root "ended" in Unix.mkdir ended 0o700;
  let held=Filename.concat root "held" in Unix.mkdir held 0o700;
  let unobservable=Filename.concat root "unobservable" in Unix.mkdir unobservable 0o700;
  let lost=Filename.concat root "lost" in Unix.mkdir lost 0o700;
  let unavailable=Filename.concat root "snapshot-unavailable" in
  let ego_refused=Filename.concat root "unavailable.json" in
  let set_snapshot = function
    | Snapshot_unavailable -> write unavailable "unavailable"
    | Snapshot_clients clients ->
        write_clients clients;current_clients:=clients;
        if Sys.file_exists unavailable then Sys.remove unavailable;
        if Sys.file_exists ego_refused then Sys.remove ego_refused
    | Snapshot_ego_refused {space;ids} ->
        write_clients [];current_clients:=[];
        write ego_refused (Yojson.Safe.to_string (`List [`Assoc ["backend",`String "ego";
          "reason",`String "user_owned_name";"space",`String space;
          "ids",`List (List.map (fun id -> `Int id) ids);
          "observedAt",`Float 1.;"recheck",`String "take_over"]]));
        if Sys.file_exists unavailable then Sys.remove unavailable in
  write (Filename.concat root "downloads.json")
    (Yojson.Safe.to_string (`Assoc downloads));
  write (Filename.concat root "tool.json") (Yojson.Safe.to_string (`Assoc [
    "name",`String tool.name;"inputSchema",tool.input_schema;
    "outputSchema",Option.get tool.output_schema]));
  let script=Filename.concat root "browser.py" in write script server;
  let manifest=Filename.concat root "lane.toml" in
  write manifest (Printf.sprintf {|id = "scripted-browser-%s"
revision = "fixture-1"
title = "Scripted browser adapter"
runtime = "host_process"
service = "browser"
%scommand = ["python3", %S, %S]
contributions = ["observe"]
[resources]
max_reply_bytes = 2097152
%s|} name (Printf.sprintf "browser_backend = %S\n" (B.Backend.to_wire backend)) script root
    (if exports then "[world.tools]\nexport = [\"browser_command\"]\ninvocation = \"host_context\"\nhooks = [\"validate_input\", \"validate_output\"]\n" else ""));
  let id=dispatch ~config Lane_addon_operation.Attach ["manifest_path",`String manifest;"run_id",`String ("fixture-" ^ name);
    "binding",`Assoc ["sources",`List []]] |> Yojson.Safe.Util.member "instance_id"
    |> Yojson.Safe.Util.to_string in
  let respond_file name=
    let path=Filename.concat requests name in
    let request=Yojson.Safe.from_file path in Unix.unlink path;
    let arguments=Yojson.Safe.Util.member "arguments" request in
    let route=match Yojson.Safe.Util.member "lane" arguments,Yojson.Safe.Util.member "clientId" arguments with
      | `String "live",`String raw -> B.Live_route (Some (require (B.client_id_of_string raw)))
      | `String "live",`Null -> B.Live_route None
      | _ -> failwith "invalid fixture browser connection" in
    let verb=require (W.verb_of_json ~route (Yojson.Safe.Util.member "command" arguments)) in
    let opened_for=Yojson.Safe.Util.member "fixtureSpace" request in
    (* The ledger is this worker's own; one opened for a Space shares its root. *)
    if opened_for=`Null then commands:=(route,verb) :: !commands;
    received ~route;
    (* A command is answered only by the worker that lists its connection:
       one sent to a Space's connection and received by another worker is
       refused as disconnected. *)
    let known=match route,opened_for with
      | B.Live_route (Some id),`String name -> List.exists (fun (space:opened_space) ->
          space.name=name && space.client.client_id=id) opened
      | B.Live_route (Some id),_ -> List.exists (fun (client:B.client_info) -> client.client_id=id) !current_clients
      | Live_route None,_ -> true in
    let result=if known then response ~route verb (respond ~route verb)
      else
        let typed=Tool_result.make_err ~tool_name:"browser_command" ~start_time:(Tool_timing.start ())
          ~class_:Tool_result.Dependency_unavailable ~effect_disposition:Tool_result.Proven_pre_effect
          "selected fixture browser is disconnected" in
        Mcp_protocol.Mcp_types.tool_result_to_yojson {content=[];is_error=Some true;
          structured_content=Some (W.reply_to_json (W.Service_refusal {
            message="selected fixture browser is disconnected";disposition=W.Not_started}));
          _meta=Lane_addon_tool_result.metadata typed} in
    write (Filename.concat answers name) (Yojson.Safe.to_string result) in
  let running=ref true and settled=ref false in
  Eio.Switch.check sw;
  Eio.Fiber.fork ~sw (fun () ->
    while !running do
      Array.iter (fun name -> if Filename.extension name=".json" then respond_file name) (Sys.readdir requests);
      Eio.Time.sleep (Eio.Stdenv.clock env) 0.001
    done);
  let stop ()=if not !settled then Eio.Cancel.protect (fun () ->
    ignore (dispatch ~config Lane_addon_operation.Detach ["instance_id",`String id]);
    (* Detach already awaits settlement. Never-created workers may leave no
       retained record, so another Inspect cannot confirm this cleanup. *)
    running:=false;settled:=true) in
  let polls=Filename.concat root "polls" in
  {serves=backend;instance_id=id;commands=(fun () -> List.rev !commands);set_snapshot;
    close_space=(fun name -> write (Filename.concat closed name) "closed");
    drop_space=(fun name -> write (Filename.concat dropped name) "dropped");
    end_space=(fun name -> write (Filename.concat ended name) "ended");
    hold_space=(fun name -> write (Filename.concat held name) "held");
    release_space=(fun name -> Sys.remove (Filename.concat held name));
    fail_observation=(fun name -> write (Filename.concat unobservable name) "unobservable");
    lose_reply=(fun name -> write (Filename.concat lost name) "lost");
    declare_space=(fun ~name:space ~profile ->
      dispatch ~config Lane_addon_operation.Attach ["manifest_path",`String manifest;"run_id",`String ("fixture-" ^ name);
        (* The binding as an operator writes it: space = { name, profile }. *)
        "binding",`Assoc ["sources",`List [];"space",`Assoc ["name",`String space;"profile",`String profile]]]
      |> Yojson.Safe.Util.member "instance_id" |> Yojson.Safe.Util.to_string);
    polled=(fun () -> if Sys.file_exists polls
      then List.filter (fun line -> line<>"") (String.split_on_char '\n' (In_channel.with_open_bin polls In_channel.input_all))
      else [])},stop
let serving ~config id = match phase ~config id with
  | Lane_addon_types.Failed detail -> failwith ("scripted browser worker failed before readiness: " ^ detail)
  | Detaching | Detached -> failwith "scripted browser worker stopped before readiness"
  | Attached | Observing ->
    List.exists (fun (service:Lane_addon_browser_service.browser_service) -> service.instance_id=id)
      (Lane_addon_browser_service.browser_services ~config ~access:Lane_addon_sources.Operator_configuration)
(* Starts one scripted worker per entry, each of its own one-source package,
   and runs [run] once every one serves. Every worker that attached is
   detached, each on its own, and the root is removed only when all of them
   settled. *)
let run_workers ~env ~config ~opened ~downloads ~received ~respond workers run =
  with_env ~env ~config (fun ~sw ~root ~settle ->
    let started=ref [] in
    let stop ()=
      let failures=List.filter_map (fun (_,stop) -> match stop () with
        | () -> None
        | exception exn -> Some exn) (List.rev !started) in
      match failures with [] -> settle () | first :: _ -> raise first in
    Fun.protect ~finally:stop (fun () ->
      List.iteri (fun index (worker:worker) ->
        let name=Printf.sprintf "worker-%d" index in
        let attached,stop=start ~sw ~env ~config ~root ~name ~backend:worker.serves ~exports:worker.exports
          ~clients:worker.clients ~opened ~downloads
          ~received:(received ~serves:worker.serves) ~respond:(respond ~serves:worker.serves) in
        started:=(attached,stop) :: !started) workers;
      let attached=List.rev_map fst !started in
      List.iter (fun (worker:attached) -> wait ~env (fun () -> serving ~config worker.instance_id)) attached;
      run ~stop attached))
(* One ego worker that lists [clients], answered by [respond]. *)
let with_worker ?(clients=[]) ?(downloads=[]) ~env ~config ~respond run =
  run_workers ~env ~config ~opened:[] ~downloads ~received:(fun ~serves:_ ~route:_ -> ())
    ~respond:(fun ~serves:_ -> respond)
    [{serves=B.Backend.Ego;clients;exports=true}]
    (fun ~stop _ -> run {stop})
let with_workers ?(received=fun ~serves:_ ~route:_ -> ()) ?(opened=[]) ~env ~config ~workers ~respond run =
  run_workers ~env ~config ~opened ~downloads:[] ~received ~respond workers (fun ~stop:_ attached -> run attached)
