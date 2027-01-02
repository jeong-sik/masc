open Alcotest
open Masc
module Protocol = Lane_addon_worker_protocol

let server = {|import json,sys,os,time
schema = {"type":"object","properties":{"value":{"type":"integer"}},
    "required":["value"],"additionalProperties":False}
def obj(properties):
    return {"type":"object","properties":properties,"required":list(properties),"additionalProperties":False}
action = obj({"context":obj({"instance_id":{"type":"string"},"incarnation":{"type":"string"}}),
    "request_id":{"type":"string"},"action":obj({"kind":{"type":"string"}})})
mode = sys.argv[2] if len(sys.argv)>2 else ""
# Calls that go on by their tickets, and those of them that may end now.
goes_on, may_end = {}, set()
def unfinished(ticket, result):
    goes_on[ticket] = result
    return {"content":[],"_meta":{"io.github.jeong-sik/masc.unfinished-call":ticket}}
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request: continue
    method = request["method"]
    if method == "initialize":
        result = {"protocolVersion":"2025-11-25","capabilities":{"tools":{}},
            "serverInfo":{"name":"standalone-protocol","version":"1"}}
    elif method == "tools/list":
        if len(sys.argv) > 2 and sys.argv[2] == "block":
            open(sys.argv[1]+".waiting","w").close()
            while not os.path.exists(sys.argv[1]+".release"): time.sleep(0.005)
        result = {"tools":[{"name":"lane_observe","inputSchema":{"type":"object"}},
            {"name":"increment","inputSchema":schema,"outputSchema":schema},
            {"name":"lane_act","inputSchema":action}]}
        if len(sys.argv) > 2 and sys.argv[2] in ["host", "duplicate"]:
            result["tools"] += [{"name":name,"inputSchema":{"type":"object"}} for name in ["lane_host_requests","lane_host_result"]]
        if len(sys.argv) > 2 and sys.argv[2] == "duplicate":
            result["tools"].append({"name":"lane_host_requests","inputSchema":{"type":"object"}})
        if mode == "recipient":
            result["tools"][1]["inputSchema"] = {**schema, "x-io.github.jeong-sik/masc.webhook-recipient":True,
                "properties":{**schema["properties"],"webhook_event_id":{"type":"string"}}}
        if mode in ("context","recipient") or mode.startswith("caller-model"):
            call_schema = {"type":"object"}
            if mode.startswith("caller-model"):
                call_schema["x-io.github.jeong-sik/masc.caller-model"] = {"version":2 if mode=="caller-model-later" else 1}
            result["tools"].append({"name":"lane_call","inputSchema":call_schema})
        if mode.startswith("effects"):
            effect_schema = {"type":"object"}
            if mode != "effects-legacy":
                effect_schema["x-io.github.jeong-sik/masc.observation-effects"] = {"version":2 if mode=="effects-unsupported" else 1}
            effect_tool = {"name":"lane_tool_effects","inputSchema":effect_schema}
            result["tools"].append(effect_tool)
            if mode == "effects-ambiguous": result["tools"].append(effect_tool)
        if mode.startswith("legacy-action") or mode.startswith("legacy-export"):
            legacy_schema = dict(action if mode.startswith("legacy-action") else schema)
            if mode.endswith("-marked"):
                legacy_schema["x-io.github.jeong-sik/masc.observation-effects"] = {"version":1}
            result["tools"].append({"name":"lane_tool_effects","inputSchema":legacy_schema,"outputSchema":schema})
        if mode == "hinted":
            result["tools"][1]["annotations"] = {"readOnlyHint":True}
        if mode.startswith("explains"):
            explain_schema = {"type":"object"}
            if mode != "explains-unmarked":
                explain_schema["x-io.github.jeong-sik/masc.explained-calls"] = {"version":1}
            result["tools"].append({"name":"lane_explain","inputSchema":explain_schema})
        if mode == "output-off":
            action["x-io.github.jeong-sik/masc.requires-exact-output"] = "sample"
        if mode.startswith("tickets"):
            wait_schema = obj({"ticket":{"type":"integer"}})
            if mode != "tickets-unmarked": wait_schema["x-io.github.jeong-sik/masc.unfinished-calls"] = {"version":1}
            result["tools"].append({"name":"lane_wait","inputSchema":wait_schema})
        if mode in ["operator", "operator-duplicate", "output-off", "tickets"]:
            tool = {"name":"lane_operator","inputSchema":{"type":"object","additionalProperties":False,
                "properties":{"value":{"type":"string"},"fail":{"type":"boolean"}},"required":["value","fail"]}}
            result["tools"] += [tool] * (2 if sys.argv[2] == "operator-duplicate" else 1)
    elif method == "tools/call":
        params = request["params"]
        if len(sys.argv) > 1:
            with open(sys.argv[1],"a") as output: output.write(params["name"]+"\n")
        if params["name"] == "lane_tool_effects" and mode.startswith("effects"):
            assert params["arguments"] == {}
            declared = {"effects":{"increment":"reads_only"},"effects-may-change":{"increment":"may_change"},
                "effects-unknown":{"increment":"maybe"},"effects-unlisted":{"PRIVATE_EFFECT_SENTINEL":"reads_only"}}[mode]
            print(json.dumps({"jsonrpc":"2.0","id":request["id"],
                "result":{"content":[],"structuredContent":{"tools":declared}}}),flush=True)
            continue
        if params["name"] == "lane_tool_effects" and mode.startswith("legacy-action"):
            result = {"content":[],"structuredContent":{"status":"confirmed","result":{"applied":1},
                "output":{"rows":[],"coverage":[]}}}
            print(json.dumps({"jsonrpc":"2.0","id":request["id"],"result":result}),flush=True)
            continue
        if params["name"] == "lane_explain":
            asked = params["arguments"]
            assert asked["tool"] == "increment" and asked["caller"] == {"kind":"keeper","name":"ada"}
            result = {"content":[{"type":"text","text":"there is no seven"}],"isError":True}
            if asked["arguments"]["value"] != 7:
                words = {"arguments":{"value":"four"},"window":{"app":"Notes","title":"Bread"}}
                result = {"content":[],"structuredContent":words}
            print(json.dumps({"jsonrpc":"2.0","id":request["id"],"result":result}),flush=True)
            continue
        if params["name"] == "lane_wait":
            if mode == "tickets-worker-exits": sys.exit(0)
            ticket = params["arguments"]["ticket"]
            result = goes_on.pop(ticket) if ticket in may_end else unfinished(ticket, goes_on[ticket])
            print(json.dumps({"jsonrpc":"2.0","id":request["id"],"result":result}),flush=True)
            continue
        if params["name"] == "lane_operator":
            private = params["arguments"]["value"]
            result = {"content":[{"type":"text","text":private}],"structuredContent":{"private":private},
                "_meta":{"private":private},"isError":params["arguments"]["fail"]}
            if mode == "tickets":
                may_end = {1, 2}
                result = unfinished(2, result)
            print(json.dumps({"jsonrpc":"2.0","id":request["id"],"result":result}),flush=True)
            continue
        told = {}
        if params["name"] == "lane_observe": value = {"rows":[],"coverage":[]}
        elif params["name"] == "lane_host_requests": value = {"requests":[]}
        elif params["name"] == "lane_host_result": value = {"accepted":True}
        else:
            arguments = params["arguments"]
            if params["name"] == "lane_call":
                assert arguments["tool"] == "increment"
                assert arguments["caller"] == {"kind":"keeper","name":"receipt-finalizer"}
                if mode == "recipient":
                    assert arguments["webhook_event_id"] == arguments["arguments"]["webhook_event_id"]
                if "model" in arguments: told = {"_meta":{"model":arguments["model"]}}
                arguments = arguments["arguments"]
            value = {"value":arguments["value"]+1}
        result = {"content":[],"structuredContent":value,**told}
        if mode.startswith("tickets"): result = unfinished(1, result)
    else: raise RuntimeError(method)
    print(json.dumps({"jsonrpc":"2.0","id":request["id"],"result":result}),flush=True)
|}
let require = function Ok value -> value | Error _ -> fail "protocol operation failed"
(* Only an opted-in private effect declaration makes an export Reads_only:
   an MCP readOnlyHint alone does not, and a malformed reply refuses Ready. *)
let negotiated_effects mode expected () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  let calls=Filename.temp_file "effects-protocol-" ".calls" in
  Fun.protect ~finally:(fun () -> Sys.remove calls) (fun () ->
    let contract=require (Protocol.contract ~host_requests:false ~action_tool:None
      ~tool_invocation:Lane_addon_types.Direct ~exported_tools:["increment"] ~tool_hooks:[] ~max_reply_bytes:4096) in
    let protocol=Protocol.create ~instance_id:"effects-protocol" ~contract () in
    let client=require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server;calls;mode] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
      let initialized=Protocol.initialize protocol client in
      match expected with
      | None ->
          check bool "an unreadable declaration cannot publish Ready" true (Result.is_error initialized);
          if mode = "effects-unlisted" then
            check bool "private effect names cannot enter initialization errors" true
              (initialized = Error (Protocol.Protocol_failed "an observation effect declaration names an unlisted tool"));
          check bool "nothing is taken as read-only" true
            (Protocol.observation_effect protocol "increment" = Lane_addon_call_context.May_change)
      | Some declared ->
          require initialized;
          check bool "the export carries the declared effect" true
            (Protocol.observation_effect protocol "increment" = declared);
          check bool "the effect port is never exported" true
            (List.for_all (fun (tool:Mcp_protocol.Mcp_types.tool) ->
              tool.name<>Lane_addon_call_context.effects_tool) (Protocol.exported_tools protocol));
          if List.mem mode ["effects-legacy";"effects-unsupported";"effects-ambiguous"] then
            check string "unrecognized or ambiguous ports are never called" ""
              (In_channel.with_open_bin calls In_channel.input_all)))))

let effect_marker_contract () =
  let module C = Lane_addon_call_context in
  let marker = "x-io.github.jeong-sik/masc.observation-effects" in
  check bool "the current input schema opts in" true (C.supports_effects_tool C.effects_input_schema);
  check bool "duplicate markers do not opt in" false
    (C.supports_effects_tool (`Assoc [marker, `Assoc ["version", `Int 1]; marker, `Assoc ["version", `Int 1]]));
  check bool "extra marker fields do not opt in" false
    (C.supports_effects_tool (`Assoc [marker, `Assoc ["version", `Int 1; "extra", `Bool true]]))

(* A worker opts in by the marker, and says why a call cannot be made without
   the connection ending over it. *)
let explained_calls mode () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  let module C = Lane_addon_call_context in
  let calls = Filename.temp_file "explained-calls-" ".calls" in
  Fun.protect ~finally:(fun () -> Sys.remove calls) (fun () ->
    let contract = require (Protocol.contract ~host_requests:false ~action_tool:None
      ~tool_invocation:Lane_addon_types.Direct ~exported_tools:["increment"] ~tool_hooks:[] ~max_reply_bytes:4096) in
    let protocol = Protocol.create ~instance_id:"explained-calls" ~contract () in
    let client = require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server;calls;mode] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
      require (Protocol.initialize protocol client);
      let explain value = Protocol.explain protocol ~principal:(C.Keeper "ada") ~name:"increment"
        ~arguments:(`Assoc ["value", `Int value]) in
      check bool "a model never gets the port" true
        (List.for_all (fun (tool:Mcp_protocol.Mcp_types.tool) -> tool.name <> C.explain_tool)
          (Protocol.exported_tools protocol));
      if mode = "explains-unmarked" then (
        check bool "without the marker nothing is said" true (explain 4 = Ok None);
        check string "and nothing is asked" "" (In_channel.with_open_bin calls In_channel.input_all))
      else (
        check bool "it says what the call stands for" true
          (explain 4 = Ok (Some { C.in_words = `Assoc ["value", `String "four"];
            window = Some { app = "Notes"; title = "Bread" } }));
        check bool "or why it cannot be made" true
          (explain 7 = Error (Protocol.Host_refusal (C.Rejected "there is no seven")));
        check bool "and goes on after that" true (Result.is_ok (explain 4));
        check string "the call itself is never made" "lane_explain\nlane_explain\nlane_explain\n"
          (In_channel.with_open_bin calls In_channel.input_all))))))

let wide_effect_declaration () =
  let module C = Lane_addon_call_context in
  let names = List.init 30000 (fun n -> "tool-" ^ string_of_int n) in
  let declarations = List.map (fun name -> name, C.Reads_only) names in
  let decoded = require (C.effects_of_json ~listed:names (C.effects_to_json declarations)) in
  check int "all declared tools survive in order" (List.length declarations) (List.length decoded);
  check bool "declaration order and effects are preserved" true (decoded = declarations);
  check bool "duplicate names remain invalid" true
    (Result.is_error (C.effects_of_json ~listed:["tool"] (`Assoc ["tools", `Assoc [
      "tool", `String "reads_only"; "tool", `String "may_change"]])))

let legacy_effect_name mode () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  let calls = Filename.temp_file "legacy-effect-name-" ".calls" in
  Fun.protect ~finally:(fun () -> Sys.remove calls) (fun () ->
    let action = mode = "legacy-action" in
    let action_tool = if action then Some Lane_addon_call_context.effects_tool else None in
    let exported_tools = if action then ["increment"] else [Lane_addon_call_context.effects_tool;"increment"] in
    let contract = require (Protocol.contract ~host_requests:false ~action_tool
      ~tool_invocation:Lane_addon_types.Direct ~exported_tools ~tool_hooks:[] ~max_reply_bytes:4096) in
    let protocol = Protocol.create ~instance_id:"legacy-effect-name" ~contract
      ~artifact_store:(Lane_addon_store.create ~root:(calls ^ ".store")) () in
    let client = require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server;calls;mode] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
      require (Protocol.initialize protocol client);
      check string "initialization does not call the legacy handler" "" (In_channel.with_open_bin calls In_channel.input_all);
      check bool "other exports retain conservative effects" true
        (Protocol.observation_effect protocol "increment" = Lane_addon_call_context.May_change);
      if action then (
        check bool "the configured action remains available" true (Option.is_some (Protocol.action_schema protocol));
        let result = require (Protocol.act protocol ~arguments:(Lane_addon_action.arguments
          ~instance_id:"legacy-effect-name" ~request_id:"action-1" ~action:(`Assoc ["kind", `String "increment"]))) in
        check bool "the explicit action still executes" true (result.status = Lane_addon_action.Package_confirmed))
      else (
        check bool "the explicitly exported tool remains available" true
          (List.exists (fun (tool:Mcp_protocol.Mcp_types.tool) -> tool.name = Lane_addon_call_context.effects_tool)
            (Protocol.exported_tools protocol));
        let result = require (Protocol.call_exported_tool protocol ~name:Lane_addon_call_context.effects_tool
          ~arguments:(`Assoc ["value", `Int 7])) in
        check bool "the explicit export still executes" true (result.structured_content = Some (`Assoc ["value", `Int 8])));
      check string "only the explicitly requested handler runs" "lane_tool_effects\n"
        (In_channel.with_open_bin calls In_channel.input_all)))))

let standalone_protocol () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  let contract = require (Protocol.contract ~host_requests:false ~action_tool:None ~tool_invocation:Lane_addon_types.Direct
    ~exported_tools:["increment"] ~tool_hooks:[Lane_addon_types.Validate_input;Validate_output]
    ~max_reply_bytes:4096) in
  let protocol = Protocol.create ~instance_id:"standalone-test" ~contract () in
  let client = require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
    ~command:"python3" ~args:["-c";server] ~max_response_bytes:4096 ()) in
  Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
    check bool "pending protocol cannot observe" true
      (Result.is_error (Protocol.observe protocol ~binding:(`Assoc []) ~sources:(`Assoc [])));
    require (Protocol.initialize protocol client);
    check int "engine-free connection advertises its export" 1 (List.length (Protocol.exported_tools protocol));
    check bool "another initialization cannot replace the connection" true
      (match Protocol.initialize protocol client with Error (Protocol.Invalid_contract _) -> true | _ -> false);
    let other = require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Agent_core.Mcp.close other)) (fun () ->
      require (Agent_core.Mcp.initialize other ~client_version:"test");
      check bool "a distinct connection is also refused" true
        (Result.is_error (Protocol.initialize protocol other));
      check bool "refusal leaves the new connection owned by its caller" true
        (Result.is_ok (Agent_core.Mcp.call_tool_full other ~name:"increment" ~arguments:(`Assoc ["value",`Int 1]))));
    let answer = require (Protocol.call_exported_tool protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 4])) in
    check bool "the original exact connection still serves calls" true
      (answer.structured_content = Some (`Assoc ["value",`Int 5]));
    check bool "input hook refuses malformed input before worker code" true
      (match Protocol.call_exported_tool protocol ~name:"increment" ~arguments:(`Assoc ["value",`String "bad"]) with
       | Error (Protocol.Host_refusal _) -> true | _ -> false);
    ignore (require (Protocol.observe protocol ~binding:(`Assoc []) ~sources:(`Assoc [])));
    Protocol.revoke protocol;
    check int "revocation withdraws all exports" 0 (List.length (Protocol.exported_tools protocol));
    check bool "stale call has no admission" true
      (match Protocol.call_exported_tool protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 4]) with
       | Error Protocol.Stopped -> true | _ -> false))))

let invalid_contract () =
  check bool "ambiguous exports are rejected before a connection exists" true
    (match Protocol.contract ~host_requests:false ~action_tool:None ~tool_invocation:Lane_addon_types.Direct
      ~exported_tools:["increment";"increment"] ~tool_hooks:[] ~max_reply_bytes:4096 with
     | Error (Protocol.Invalid_contract _) -> true | _ -> false)

let private_operator ~output_off () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  List.iter (fun action_tool ->
    check bool "operator port cannot escape through export or action" true
      (Result.is_error (Protocol.contract ~host_requests:false ~action_tool
        ~tool_invocation:Lane_addon_types.Direct ~exported_tools:(if action_tool=None then ["lane_operator"] else [])
        ~tool_hooks:[] ~max_reply_bytes:4096))) [None;Some "lane_operator"];
  let calls=Filename.temp_file "addon-private-operator-" ".calls" in
  Fun.protect ~finally:(fun () -> Sys.remove calls) (fun () ->
    let action_tool = if output_off then Some "lane_act" else None in
    let contract=require (Protocol.contract ~host_requests:false ~action_tool
      ~tool_invocation:Lane_addon_types.Direct ~exported_tools:["increment"] ~tool_hooks:[] ~max_reply_bytes:4096) in
    let instance_id = "private-operator" in
    let artifact_store = Lane_addon_store.create ~root:(calls ^ ".store") in
    let protocol=Protocol.create ~instance_id ~contract ~artifact_store () in
    let mode = if output_off then "output-off" else "operator" in
    let client=require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server;calls;mode] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
      require (Protocol.initialize protocol client);
      check bool "private discovery is separate from model exports" true
        (Option.is_some (Protocol.operator_schema protocol) && List.for_all
          (fun (tool:Mcp_protocol.Mcp_types.tool) -> tool.name<>"lane_operator") (Protocol.exported_tools protocol));
      if output_off then (
        check bool "no runnable schema without the named output" true (Protocol.action_schema protocol = None);
        let arguments = Lane_addon_action.arguments ~instance_id ~request_id:"occurrence"
            ~action:(`Assoc ["kind", `String "compose"]) in
        check bool "refuse before any effect" true (Result.is_error (Protocol.act protocol ~arguments)));
      let arguments=`Assoc ["value",`String "PRIVATE_MARKER";"fail",`Bool false] in
      check bool "public exported path cannot call private port" true
        (Result.is_error (Protocol.call_exported_tool protocol ~name:"lane_operator" ~arguments));
      check bool "private input validation emits no request or parser detail" true
        (Protocol.call_operator protocol ~admit:(fun () -> Ok ()) ~arguments:(`Assoc []) = Error Protocol.Operator_rejected);
      check bool "host authority is rechecked before dispatch" true
        (Protocol.call_operator protocol ~admit:(fun () -> Error Protocol.Operator_unavailable) ~arguments
          = Error Protocol.Operator_unavailable);
      check string "refused calls reached no worker" "" (In_channel.with_open_bin calls In_channel.input_all);
      let answer=require (Protocol.call_operator protocol ~admit:(fun () -> Ok ()) ~arguments) in
      check bool "only private structured result reaches operator caller" true (answer=`Assoc ["private",`String "PRIVATE_MARKER"]);
      let failed=Protocol.call_operator protocol ~admit:(fun () -> Ok ())
        ~arguments:(`Assoc ["value",`String "PRIVATE_FAILURE_MARKER";"fail",`Bool true]) in
      check bool "post-dispatch errors erase all content/meta/detail" true (failed=Error Protocol.Operator_outcome_unknown);
      check bool "unknown private outcome fences the original protocol" true (Protocol.revoked protocol);
      check bool "unknown call cannot be replayed" true
        (Protocol.call_operator protocol ~admit:(fun () -> Ok ()) ~arguments = Error Protocol.Operator_unavailable);
      check string "exact two explicit private dispatches" "lane_operator\nlane_operator\n"
        (In_channel.with_open_bin calls In_channel.input_all)))))

let host_port_admission ~selected ~advertised () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  let calls = Filename.temp_file "addon-host-port-" ".calls" in
  Fun.protect ~finally:(fun () -> Sys.remove calls) (fun () ->
    let contract = require (Protocol.contract ~host_requests:selected ~action_tool:None
      ~tool_invocation:Lane_addon_types.Direct ~exported_tools:[] ~tool_hooks:[] ~max_reply_bytes:4096) in
    let protocol = Protocol.create ~instance_id:"host-port-admission" ~contract () in
    let client = require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server;calls;advertised] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
      let initialized = Protocol.initialize protocol client in
      if selected && advertised<>"host" then (
        check bool "missing or duplicate private ports refuse Ready" true (Result.is_error initialized);
        check bool "failed discovery retires admission" true (Protocol.revoked protocol))
      else (
        require initialized;
        if selected then (
          check bool "private listing reaches the actual worker" true
            (require (Protocol.host_requests protocol ~after:None) = `Assoc ["requests",`List []]);
          check bool "private result reaches the actual worker" true
            (require (Protocol.host_result protocol ~arguments:(`Assoc [])) = `Assoc ["accepted",`Bool true]);
          check int "private ports are not public exports" 0 (List.length (Protocol.exported_tools protocol));
          Protocol.revoke protocol;
          check bool "retirement refuses private listing" true (Result.is_error (Protocol.host_requests protocol ~after:None)))
        else (
          check bool "unselected listing never dispatches" true (Result.is_error (Protocol.host_requests protocol ~after:None));
          check bool "unselected delivery never dispatches" true
            (Result.is_error (Protocol.host_result protocol ~arguments:(`Assoc [])));
          check string "no tools/call reached the actual worker" "" (In_channel.with_open_bin calls In_channel.input_all)))))))

let failed_discovery_retires_admission () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  let calls = Filename.temp_file "addon-admission-" ".calls" in
  Fun.protect ~finally:(fun () -> Sys.remove calls) (fun () ->
    let contract = require (Protocol.contract ~host_requests:false ~action_tool:(Some "lane_act")
      ~tool_invocation:Lane_addon_types.Direct ~exported_tools:["increment";"missing"]
      ~tool_hooks:[] ~max_reply_bytes:4096) in
    let protocol = Protocol.create ~instance_id:"late-discovery-failure" ~contract
      ~artifact_store:(Lane_addon_store.create ~root:(calls ^ ".store")) () in
    let client = require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server;calls] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
      check bool "valid action followed by a missing export fails initialization" true
        (Result.is_error (Protocol.initialize protocol client));
      check bool "failed discovery is permanently retired" true (Protocol.revoked protocol);
      check bool "partial action schema is never published" true (Protocol.action_schema protocol = None);
      check int "no partial exports are published" 0 (List.length (Protocol.exported_tools protocol));
      check bool "failed discovery cannot observe" true
        (match Protocol.observe protocol ~binding:(`Assoc []) ~sources:(`Assoc []) with
         | Error Protocol.Stopped -> true | _ -> false);
      check bool "failed discovery cannot act" true
        (match Protocol.act protocol ~arguments:(Lane_addon_action.arguments ~instance_id:"late-discovery-failure"
          ~request_id:"never-sent" ~action:(`Assoc ["kind",`String "increment"])) with
         | Error Protocol.Stopped -> true | _ -> false);
      check bool "failed discovery cannot be initialized again" true
        (Result.is_error (Protocol.initialize protocol client));
      check string "no tools/call reached the actual process" "" (In_channel.with_open_bin calls In_channel.input_all)))))

let discovery_race ~cancel () = Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () ->
  let calls = Filename.temp_file "addon-discovery-" ".calls" in
  let waiting = calls ^ ".waiting" and release = calls ^ ".release" in
  Fun.protect ~finally:(fun () -> List.iter (fun path -> if Sys.file_exists path then Sys.remove path)
    [calls;waiting;release]) (fun () ->
    let contract = require (Protocol.contract ~host_requests:false ~action_tool:None
      ~tool_invocation:Lane_addon_types.Direct ~exported_tools:["increment"]
      ~tool_hooks:[] ~max_reply_bytes:4096) in
    let protocol = Protocol.create ~instance_id:"discovery-race" ~contract () in
    let client = require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
      ~command:"python3" ~args:["-c";server;calls;"block"] ~max_response_bytes:4096 ()) in
    Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
      let rec await_discovery () = if Sys.file_exists waiting then () else
        (Eio.Time.sleep (Eio.Stdenv.clock env) 0.005; await_discovery ()) in
      let inspect () =
        await_discovery ();
        check int "initializing protocol publishes no exports" 0 (List.length (Protocol.exported_tools protocol));
        check bool "initializing protocol publishes no action schema" true (Protocol.action_schema protocol = None);
        check bool "initializing observer cannot dispatch" true
          (Result.is_error (Protocol.observe protocol ~binding:(`Assoc []) ~sources:(`Assoc [])));
        check bool "initializing action cannot dispatch" true
          (Result.is_error (Protocol.act protocol ~arguments:(`Assoc [])));
        check bool "initializing exported tool cannot dispatch" true
          (Result.is_error (Protocol.call_exported_tool protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 1])));
        check string "no tools/call crossed the discovery barrier" "" (In_channel.with_open_bin calls In_channel.input_all) in
      if cancel then (
        (match Eio.Fiber.first
          (fun () -> `Initialized (Protocol.initialize protocol client))
          (fun () -> inspect (); `Waiting) with
         | `Waiting -> () | `Initialized _ -> fail "initialization unexpectedly crossed the barrier");
        check bool "cancelled discovery stays retired" true (Protocol.revoked protocol))
      else (
        let result, resolved = Eio.Promise.create () in
        Eio.Fiber.fork ~sw (fun () -> Eio.Promise.resolve resolved (Protocol.initialize protocol client));
        inspect ();
        Protocol.revoke protocol;
        Out_channel.with_open_bin release (fun _ -> ());
        check bool "late tools/list reply cannot publish Ready" true
          (match Eio.Promise.await result with Error Protocol.Stopped -> true | _ -> false));
      check int "retired discovery keeps exports unavailable" 0 (List.length (Protocol.exported_tools protocol));
      check bool "retired discovery cannot be revived" true (Result.is_error (Protocol.initialize protocol client)))))))

let with_finalizer_fixture ?(mode="context") ~hooks ~invocation run = Eio_main.run (fun env ->
  Eio.Time.with_timeout_exn (Eio.Stdenv.clock env) 15. (fun () -> Eio.Switch.run (fun sw ->
    let calls=Filename.temp_file "addon-finalizer-" ".calls" in
    Fun.protect ~finally:(fun () -> Sys.remove calls) (fun () ->
      let contract=require (Protocol.contract ~host_requests:false ~action_tool:None
        ~tool_invocation:invocation ~exported_tools:["increment"] ~tool_hooks:hooks ~max_reply_bytes:4096) in
      let protocol=Protocol.create ~instance_id:"finalizer-test" ~contract () in
      let client=require (Agent_core.Mcp.connect ~sw ~mgr:(Eio.Stdenv.process_mgr env)
        ~command:"python3" ~args:["-c";server;calls;mode] ~max_response_bytes:4096 ()) in
      Fun.protect ~finally:(fun () -> Eio.Cancel.protect (fun () -> Protocol.close protocol)) (fun () ->
        require (Protocol.initialize protocol client);
        run protocol (fun () -> In_channel.with_open_bin calls In_channel.input_all))))))

(* The worker answers with the model that its envelope named. *)
let caller_model ~mode ~asks () =
  with_finalizer_fixture ~mode ~hooks:[] ~invocation:Lane_addon_types.Host_context (fun protocol _ ->
    let told model =
      (require (Protocol.call_exported_tool ?model ~principal:(Lane_addon_call_context.Keeper "receipt-finalizer")
        protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 1])))._meta in
    let named model = if asks then Some (`Assoc ["model",`String model]) else None in
    check bool "a worker that asks is told which model calls" true (told (Some "model-a") = named "model-a");
    check bool "and the next call names its own" true (told (Some "model-b") = named "model-b");
    check bool "an unknown one is not named" true (told None = None))

let envelope_reader_takes_the_model () =
  let read model =
    Lane_addon_call_context.to_json_with_admission ~admission:None ~files:Lane_addon_call_context.no_files ~model
      ~tool:"draw" ~arguments:(`Assoc []) ~principal:(Lane_addon_call_context.Keeper "designer")
    |> Lane_addon_call_context.of_json |> Result.map (fun (call : Lane_addon_call_context.t) -> call.model) in
  check (result (option string) string) "a worker in this repository reads it" (Ok (Some "model-a")) (read (Some "model-a"));
  check (result (option string) string) "and reads an envelope without it" (Ok None) (read None)

(* Nothing but the second call lets the first one end. *)
let long_calls_let_others_in () =
  with_finalizer_fixture ~mode:"tickets" ~hooks:[] ~invocation:Lane_addon_types.Direct (fun protocol _ ->
    Eio.Switch.run (fun sw ->
      let seen = ref [] in
      let first = Eio.Fiber.fork_promise ~sw (fun () ->
        Protocol.call_exported_tool ~on_result:(fun result -> seen := result :: !seen)
          protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 1])) in
      let second = require (Protocol.call_operator protocol ~admit:(fun () -> Ok ())
        ~arguments:(`Assoc ["value",`String "from the board";"fail",`Bool false])) in
      check bool "a call beside a long one is answered" true (second = `Assoc ["private",`String "from the board"]);
      let result = require (Eio.Promise.await_exn first) in
      check bool "the long call has its own answer" true (result.structured_content = Some (`Assoc ["value",`Int 2]));
      check bool "a ticket is no reply of the tool" true (!seen = [result])))

let worker_exits_with_a_ticket_pending () =
  with_finalizer_fixture ~mode:"tickets-worker-exits" ~hooks:[] ~invocation:Lane_addon_types.Direct
    (fun protocol calls ->
      let answered = ref false in
      let result = Protocol.call_exported_tool ~on_result:(fun _ -> answered := true)
          protocol ~name:"increment" ~arguments:(`Assoc ["value", `Int 1]) in
      (match result with
       | Error (Protocol.Protocol_failed _) -> ()
       | Ok _ | Error _ -> fail "expected a transport failure for the unfinished call");
      check bool "a ticket is not delivered as the result" false !answered;
      check string "the call was sent once and the ticket was polled" "increment\nlane_wait\n" (calls ()))

let unannounced_tickets () =
  with_finalizer_fixture ~mode:"tickets-unmarked" ~hooks:[] ~invocation:Lane_addon_types.Direct (fun protocol calls ->
    ignore (require (Protocol.call_exported_tool protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 1])));
    check string "a worker that announces no tickets is not asked after one" "increment\n" (calls ()))

let private_recipient_context () =
  with_finalizer_fixture ~mode:"recipient" ~hooks:[Lane_addon_types.Validate_input]
    ~invocation:Lane_addon_types.Host_context (fun protocol calls ->
      let event_id = "webhook:" ^ String.make 64 'a' in
      let authorize : Lane_addon_call_context.mediation =
        fun ~release_controller:_ ~snapshot:_ ~invoke ->
          invoke (Some (Lane_addon_call_context.Webhook_recipient event_id)) in
      let run v = Protocol.call_exported_tool ~authorize
        ~principal:(Lane_addon_call_context.Keeper "receipt-finalizer") protocol
        ~name:"increment" ~arguments:(`Assoc ["value",v; "webhook_event_id",`String event_id]) in
      check bool "the annotated input is still checked" true (Result.is_error (run (`String "bad")));
      ignore (require (run (`Int 1)));
      check string "only the validated call reaches the private envelope" "lane_call\n" (calls ()))

let conflicting_names () =
  let module Export = Lane_addon_tool_export in
  let export instance_id name =
    Export.create ~owner:(Export.create_owner ~installation_id:instance_id ~package_id:"fixture" ~instance_id)
      ~tool:(Mcp_protocol.Mcp_types.make_tool ~name ()) in
  let exports =
    [ export "radio" "play"; export "studio" "stop"; export "radio" "host_read"
    ; export "dos" "keys"; export "radio" "stop"; export "dos" "host_read" ] in
  let snapshot = Export.isolate ~reserved:["host_read"; "unused"; "host_read"] exports in
  check (list string) "the exports left keep their order" ["play"; "keys"]
    (List.map (fun (export : Export.t) -> export.tool.name) snapshot.exports);
  let shown (conflict : Export.conflict) =
    conflict.name, conflict.instances,
    (match conflict.reason with
     | Export.Reserved_host_name -> "reserved"
     | Export.Multiple_installations -> "several") in
  check (list (triple string (list string) string))
    "a conflict names its instances in order, and a reserved name says so first"
    [ "host_read", ["radio"; "dos"], "reserved"; "stop", ["studio"; "radio"], "several" ]
    (List.map shown snapshot.conflicts);
  List.iter (fun name ->
    check bool ("asked for one name, the answer is the same: " ^ name) true
      (List.equal ( == )
         (Export.isolate_name ~reserved:["host_read"; "unused"] ~name exports)
         (List.filter (fun (export : Export.t) -> String.equal export.tool.name name) snapshot.exports)))
    ("unused" :: "absent"
     :: List.map (fun (export : Export.t) -> export.tool.Mcp_protocol.Mcp_types.name) exports);
  check bool "nothing exported, nothing refused" true
    (Export.isolate ~reserved:["host_read"] [] = {Export.exports=[]; conflicts=[]})

let overlapping_webhooks () =
  let module T = Lane_addon_types in
  let module Export = Lane_addon_tool_export in
  with_finalizer_fixture ~mode:"recipient" ~hooks:[T.Validate_input] ~invocation:T.Host_context
    (fun protocol _ ->
      let tool = List.find (fun (t : Mcp_protocol.Mcp_types.tool) -> t.name = "increment")
          (Protocol.exported_tools protocol) in
      let package : T.package =
        { id="studio";revision="1";title="Studio";ui_category=None;contributions=[T.Observe]
        ; command=["unused"];directory="/nonexistent";skills_directory=None;action_tool=None
        ; state_storage=T.Ephemeral;tool_invocation=T.Host_context;tool_callers=T.Any_caller;tool_hooks=[T.Validate_input]
        ; replacement_check=Some {read_tool="read";scope_field="channel";
                                   revision_field="revision";checked_tools=[tool.name]}
        ; worker_service=T.Mcp_tools;exported_tools=["read";tool.name];read_tools=[];outputs=[]
        ; refresh_policy=T.Every_hint;model_access=T.Model_disabled;exact_outputs=[]
        ; operator_asks=false;web_search=false;shared_storage=false;host_request_listing=T.One_answer
        ; binding_schema=None;presentation=Lane_addon_presentation.empty
        ; execution=T.Container {runtime=T.Docker;image="unused";
            resources={cpus=0.5;memory_bytes=134217728L;pids=Some 16;max_reply_bytes=65536}} } in
      let station ?(run_id = "current") installation_id =
        let owner = Export.configured_owner
            ~owner:(Export.create_owner ~installation_id ~package_id:package.id ~instance_id:installation_id)
            ~observation_effect:(fun _ -> Lane_addon_call_context.Reads_only)
            ~installation_id ~run_id ~source_path:"local" ~package ~binding:(`Assoc []) in
        Export.create ~owner ~tool in
      let one = station "one" and two = station "two" in
      let route : Export.webhook_route =
        {webhook_run="current";webhook_installation="two";webhook_package=package.id} in
      let visible ?(reserved=[]) route entries = (Export.for_webhook route ~reserved entries).exports in
      check bool "the shared name remains unavailable to ordinary calls" true
        ((Export.isolate ~reserved:[] [one;two]).exports = []);
      check bool "delivery selects the original worker" true
        (match visible route [one;two] with [selected] -> selected == two | _ -> false);
      check bool "reserved name still refused" true (visible ~reserved:[tool.name] route [two] = []);
      check bool "duplicate within origin still refused" true (visible route [two;station "two"] = []);
      check bool "different run" true (visible {route with webhook_run="old"} [two] = []);
      check bool "different package" true (visible {route with webhook_package="other"} [two] = []);
      let availability route entries = Export.webhook_availability route ~reserved:[] entries in
      let old = {route with webhook_run="old"} in
      check bool "same installation and package can replace an absent run" true
        (availability old [two] = Export.Replaced);
      check bool "another installation leaves the original run pending" true
        (availability old [one] = Export.Unavailable);
      check bool "an empty inventory leaves the original run pending" true
        (availability old [] = Export.Unavailable);
      check bool "another package leaves the original run pending" true
        (availability {old with webhook_package="other"} [two] = Export.Unavailable);
      let returned = station ~run_id:"old" "two" in
      check bool "a returning original run takes precedence" true
        (match availability old [two;returned] with
         | Export.Serving {exports=[selected];conflicts=[]} -> selected == returned
         | Export.Serving _ | Export.Unavailable | Export.Replaced -> false))

let queued_webhook_revocation () =
  with_finalizer_fixture ~mode:"recipient" ~hooks:[Lane_addon_types.Validate_input]
    ~invocation:Lane_addon_types.Host_context (fun protocol calls ->
      let module C = Lane_addon_call_context in
      let event_id = "webhook:" ^ String.make 64 'a' in
      let holding,hold = Eio.Promise.create () and released,release = Eio.Promise.create () in
      let waiting,wait = Eio.Promise.create () in
      let live = ref true and dispatched = ref 0 and checks = ref 0 in
      let arguments = `Assoc ["value",`Int 1; "webhook_event_id",`String event_id] in
      let principal = C.Keeper "receipt-finalizer" in
      let on_dispatch () = incr dispatched; Ok () in
      let recheck () =
        incr checks;
        if !live then Ok () else Error (C.Rejected "the original Keeper left") in
      let checked : C.mediation = fun ~release_controller:_ ~snapshot:_ ~invoke ->
        ignore (Eio.Promise.try_resolve wait () : bool);
        invoke (Some (C.Checked_webhook_recipient {event_id;recheck})) in
      let run ?on_result () =
        Protocol.call_exported_tool ~authorize:checked ?on_result ~on_dispatch
          ~principal protocol ~name:"increment" ~arguments in
      Eio.Switch.run (fun sw ->
        let first = Eio.Fiber.fork_promise ~sw (fun () ->
          let authorize : C.mediation = fun ~release_controller:_ ~snapshot:_ ~invoke ->
            invoke (Some (C.Webhook_recipient event_id)) in
          Protocol.call_exported_tool ~authorize ~principal ~on_dispatch
            ~on_result:(fun _ -> Eio.Promise.resolve hold (); Eio.Promise.await released)
            protocol ~name:"increment" ~arguments) in
        Eio.Promise.await holding;
        let second = Eio.Fiber.fork_promise ~sw (fun () -> run ()) in
        Eio.Promise.await waiting;
        check int "admission waits until the RPC can write" 0 !checks;
        live := false;
        Eio.Promise.resolve release ();
        ignore (require (Eio.Promise.await_exn first));
        (match Eio.Promise.await_exn second with
         | Error (Protocol.Host_refusal (C.Rejected _)) -> ()
         | Ok _ | Error _ -> fail "revoked call was not refused before dispatch");
        check int "no dispatch receipt on rejection" 1 !dispatched;
        check int "checked exactly once" 1 !checks;
        check string "only the first call reached the worker" "lane_call\n" (calls ());
        check bool "guard refusal kept worker available" false (Protocol.revoked protocol);
        live := true;
        ignore (require (run ()));
        check int "fresh dispatch" 2 !dispatched;
        check string "freshly authorized call can proceed" "lane_call\nlane_call\n" (calls ())))
;;

let direct_recipient_refusal () =
  with_finalizer_fixture ~hooks:[] ~invocation:Lane_addon_types.Direct (fun protocol calls ->
    let authorize : Lane_addon_call_context.mediation =
      fun ~release_controller:_ ~snapshot:_ ~invoke ->
        invoke (Some (Lane_addon_call_context.Webhook_recipient "test-event")) in
    let arguments = `Assoc ["value", `Int 1] in
    let result = Protocol.call_exported_tool ~authorize protocol ~name:"increment" ~arguments in
    (match result with
     | Error (Protocol.Host_refusal (Lane_addon_call_context.Rejected _)) -> ()
     | Error (Host_refusal (Unavailable _ | Activity_disabled _ | Activity_unobserved _)
              | Invalid_contract _ | Protocol_failed _ | Invalid_observation _ | Stopped)
     | Ok _ -> fail "a direct worker must refuse the private admission before transport");
    check string "no private admission reached a direct worker" "" (calls ());
    ignore (require (Protocol.call_exported_tool protocol ~name:"increment" ~arguments));
    check string "normal direct calls remain available" "increment\n" (calls ()))

let finalized_receipt () = with_finalizer_fixture
  ~hooks:[Lane_addon_types.Validate_input;Validate_output] ~invocation:Lane_addon_types.Host_context
  (fun protocol calls ->
    let raw=ref [] and finalized=ref 0 in
    let arguments=`Assoc ["value",`Int 4] and principal=Lane_addon_call_context.Keeper "receipt-finalizer" in
    let finalize_result ~name ~arguments:observed_arguments ~principal:observed_principal
        ~(result:Mcp_protocol.Mcp_types.tool_result) =
      incr finalized;
      check string "finalizer sees public tool, not lane_call" "increment" name;
      check bool "finalizer keeps original arguments" true (observed_arguments=arguments);
      check bool "finalizer keeps verified original caller" true (observed_principal=principal);
      check int "raw observer runs before finalizer exactly once" 1 (List.length !raw);
      check bool "original raw result remains available" true
        (result.structured_content=Some (`Assoc ["value",`Int 5]) && !raw=[result]);
      ignore (require (Protocol.observe protocol ~binding:(`Assoc []) ~sources:(`Assoc [])));
      Ok {result with structured_content=Some (`Assoc ["value",`Int 9]);
        _meta=Some (`Assoc ["hostReceipt",`String "retained"])} in
    let answer=require (Protocol.call_exported_tool ~on_result:(fun result -> raw:=result :: !raw)
      ~finalize_result ~principal protocol ~name:"increment" ~arguments) in
    check int "finalizer runs once after invocation" 1 !finalized;
    check bool "caller gets the finalized receipt" true
      (answer.structured_content=Some (`Assoc ["value",`Int 9])
       && answer._meta=Some (`Assoc ["hostReceipt",`String "retained"]));
    check string "finalizer can reenter this protocol outside the RPC mutex"
      "lane_call\nlane_observe\n" (calls ()))

let finalized_output ~hooks ~accepted () = with_finalizer_fixture ~hooks
  ~invocation:Lane_addon_types.Direct (fun protocol calls ->
    let finalized=ref 0 and raw=ref None in
    let result=Protocol.call_exported_tool ~on_result:(fun result -> raw:=Some result)
      ~finalize_result:(fun ~name:_ ~arguments:_ ~principal:_ ~result ->
        incr finalized;Ok {result with structured_content=Some (`Assoc ["value",`String "host-invalid"])})
      protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 4]) in
    check int "finalizer is mandatory even with hooks disabled" 1 !finalized;
    check bool "raw receipt was observed before host transformation" true
      (Option.map (fun (result:Mcp_protocol.Mcp_types.tool_result) -> result.structured_content) !raw
        =Some (Some (`Assoc ["value",`Int 5])));
    check bool "output hook validates the final receipt" accepted
      (match result with Ok reply -> reply.structured_content=Some (`Assoc ["value",`String "host-invalid"])
       | Error (Protocol.Protocol_failed _) -> false
       | Error (Invalid_contract _|Host_refusal _|Invalid_observation _|Stopped) -> fail "unexpected refusal boundary");
    check string "validation never replays the effect" "increment\n" (calls ()))

exception Finalization_failed
let finalizer_refusal () = with_finalizer_fixture ~hooks:[] ~invocation:Lane_addon_types.Direct
  (fun protocol calls ->
    let raw=ref 0 and finalized=ref 0 in
    let refused=Protocol.call_exported_tool ~on_result:(fun _ -> incr raw)
      ~finalize_result:(fun ~name:_ ~arguments:_ ~principal:_ ~result:_ ->
        incr finalized;Error "artifact persistence refused")
      protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 4]) in
    check bool "host refusal is a post-dispatch protocol error" true
      (match refused with Error (Protocol.Protocol_failed _) -> true
       | Ok _|Error (Invalid_contract _|Host_refusal _|Invalid_observation _|Stopped) -> false);
    check int "raw effect receipt is still observed" 1 !raw;
    check int "refused finalizer runs only once" 1 !finalized;
    check string "host failure never repeats the worker call" "increment\n" (calls ());
    let raised=Protocol.call_exported_tool
      ~finalize_result:(fun ~name:_ ~arguments:_ ~principal:_ ~result:_ -> raise Finalization_failed)
      protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 8]) in
    check bool "unexpected host finalization exception stays a post-dispatch failure" true
      (match raised with Error (Protocol.Protocol_failed _) -> true
       | Ok _|Error (Invalid_contract _|Host_refusal _|Invalid_observation _|Stopped) -> false);
    check string "a second explicit call dispatches once without replay"
      "increment\nincrement\n" (calls ()))

let cancelled_finalizer () = with_finalizer_fixture ~hooks:[] ~invocation:Lane_addon_types.Direct
  (fun protocol calls ->
    let entered,enter=Eio.Promise.create () in
    let raw=ref 0 and cancelled=ref false in
    ignore (Eio.Fiber.first
      (fun () -> try
        ignore (Protocol.call_exported_tool ~on_result:(fun _ -> incr raw)
          ~finalize_result:(fun ~name:_ ~arguments:_ ~principal:_ ~result:_ ->
            Eio.Promise.resolve enter ();Eio.Fiber.await_cancel ())
          protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 4]));
        fail "blocked finalizer unexpectedly returned"
       with Eio.Cancel.Cancelled _ as exn -> cancelled:=true;raise exn)
      (fun () -> Eio.Promise.await entered) : unit);
    check bool "finalizer cancellation propagates" true !cancelled;
    check bool "cancelled finalization revokes original protocol" true (Protocol.revoked protocol);
    check bool "stale input cannot dispatch after cancellation" true
      (match Protocol.call_exported_tool protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 4]) with
       | Error Protocol.Stopped -> true
       | Ok _|Error (Invalid_contract _|Protocol_failed _|Host_refusal _|Invalid_observation _) -> false);
    check int "cancelled finalization keeps the one raw reply" 1 !raw;
    check string "cancelled effect is never replayed" "increment\n" (calls ()))

(* A call cancelled while it waits behind another call for the RPC mutex
   wrote nothing: the protocol keeps serving and the next call dispatches on
   the same session. *)
let queued_cancellation () = with_finalizer_fixture ~hooks:[] ~invocation:Lane_addon_types.Direct
  (fun protocol calls ->
    let holding,hold=Eio.Promise.create () and released,release=Eio.Promise.create () in
    let queued_dispatched=ref false and queued_returned=ref false in
    Eio.Switch.run (fun sw ->
      let first=Eio.Fiber.fork_promise ~sw (fun () ->
        Protocol.call_exported_tool ~on_result:(fun _ -> Eio.Promise.resolve hold (); Eio.Promise.await released)
          protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 1])) in
      Eio.Promise.await holding;
      Eio.Fiber.first
        (fun () -> ignore (Protocol.call_exported_tool ~on_dispatch:(fun () -> queued_dispatched:=true; Ok ())
          protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 2]));
          queued_returned:=true)
        (fun () -> Eio.Fiber.yield (); Eio.Fiber.yield ());
      check bool "the queued call was cancelled, not answered" false !queued_returned;
      check bool "the queued call wrote nothing" false !queued_dispatched;
      check bool "its cancellation leaves the protocol serving" false (Protocol.revoked protocol);
      Eio.Promise.resolve release ();
      check bool "the held call completes" true
        (match Eio.Promise.await_exn first with Ok _ -> true | Error _ -> false));
    check bool "the next call dispatches on the same session" true
      (match Protocol.call_exported_tool protocol ~name:"increment" ~arguments:(`Assoc ["value",`Int 3]) with
       | Ok _ -> true
       | Error (Protocol.Invalid_contract _|Protocol_failed _|Host_refusal _|Invalid_observation _|Stopped) -> false);
    check string "only the held and the next call reached the worker" "increment\nincrement\n" (calls ()))

let () = run "Addon engine-independent MCP admission"
  ["protocol",[test_case "a call cancelled while queued for the RPC mutex leaves the session serving" `Quick queued_cancellation;
    test_case "actual standalone stdio server preserves admission and hook contracts" `Quick standalone_protocol;
    test_case "a declared read comes from the private effect port" `Quick
      (negotiated_effects "effects" (Some Lane_addon_call_context.Reads_only));
    test_case "an explicit may_change is kept" `Quick
      (negotiated_effects "effects-may-change" (Some Lane_addon_call_context.May_change));
    test_case "an MCP readOnlyHint alone declares nothing" `Quick
      (negotiated_effects "hinted" (Some Lane_addon_call_context.May_change));
    test_case "an unknown observation effect refuses Ready" `Quick (negotiated_effects "effects-unknown" None);
    test_case "an effect for an unlisted tool refuses Ready" `Quick (negotiated_effects "effects-unlisted" None);
    test_case "an unmarked legacy private tool is not called" `Quick
      (negotiated_effects "effects-legacy" (Some Lane_addon_call_context.May_change));
    test_case "an unsupported marker is not called" `Quick
      (negotiated_effects "effects-unsupported" (Some Lane_addon_call_context.May_change));
    test_case "an ambiguous port is not called" `Quick
      (negotiated_effects "effects-ambiguous" (Some Lane_addon_call_context.May_change));
    test_case "effect marker requires a single supported version" `Quick effect_marker_contract;
    test_case "a worker says what a call stands for" `Quick (explained_calls "explains");
    test_case "an unmarked port for that is not called" `Quick (explained_calls "explains-unmarked");
    test_case "wide effect declarations retain all names" `Quick wide_effect_declaration;
    test_case "a legacy action takes precedence over the effect port" `Quick (legacy_effect_name "legacy-action");
    test_case "a legacy export takes precedence over the effect port" `Quick (legacy_effect_name "legacy-export");
    test_case "an export role takes precedence over an effect marker" `Quick (legacy_effect_name "legacy-export-marked");
    test_case "private operator port never enters model exports or error detail" `Quick (private_operator ~output_off:false);
    test_case "an output disabled at installation blocks sends and keeps private reads" `Quick (private_operator ~output_off:true);
    test_case "a worker that asks is told the model of the caller" `Quick (caller_model ~mode:"caller-model" ~asks:true);
    test_case "one that does not ask gets the envelope it knows" `Quick (caller_model ~mode:"context" ~asks:false);
    test_case "one that asks in a later version is not told" `Quick (caller_model ~mode:"caller-model-later" ~asks:false);
    test_case "the envelope's own reader takes the model" `Quick envelope_reader_takes_the_model;
    test_case "a long call of a worker that gives tickets lets others in" `Quick long_calls_let_others_in;
    test_case "a worker exits with a ticket pending" `Quick worker_exits_with_a_ticket_pending;
    test_case "a reply that looks like a ticket is a reply without the marker" `Quick unannounced_tickets;
    test_case "conflicting export names" `Quick conflicting_names;
    test_case "host-directed webhook shares a tool name" `Quick overlapping_webhooks;
    test_case "webhook revoked while waiting to dispatch" `Quick queued_webhook_revocation;
    test_case "verified webhook context preserves the input hook" `Quick private_recipient_context;
    test_case "private receipt on a direct port refuses before dispatch" `Quick direct_recipient_refusal;
    test_case "host finalization retains original context and allows another RPC" `Quick finalized_receipt;
    test_case "selected output hook validates finalized receipt" `Quick
      (finalized_output ~hooks:[Lane_addon_types.Validate_output] ~accepted:false);
    test_case "finalization remains mandatory with all hooks disabled" `Quick
      (finalized_output ~hooks:[] ~accepted:true);
    test_case "host finalization refusal preserves raw receipt without replay" `Quick finalizer_refusal;
    test_case "host finalization cancellation revokes admission" `Quick cancelled_finalizer;
    test_case "late discovery failure retires action and observation admission" `Quick failed_discovery_retires_admission;
    test_case "discovery cancellation permanently retires admission" `Quick (discovery_race ~cancel:true);
    test_case "revoke during discovery prevents late publication" `Quick (discovery_race ~cancel:false);
    test_case "invalid contract never needs an execution engine" `Quick invalid_contract;
    test_case "selected private host ports use the retained connection" `Quick (host_port_admission ~selected:true ~advertised:"host");
    test_case "missing private host ports refuse Ready" `Quick (host_port_admission ~selected:true ~advertised:"missing");
    test_case "duplicate private host ports refuse Ready" `Quick (host_port_admission ~selected:true ~advertised:"duplicate");
    test_case "selection off refuses even advertised host ports" `Quick (host_port_admission ~selected:false ~advertised:"host")]]
