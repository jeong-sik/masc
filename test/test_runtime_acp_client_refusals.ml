open Alcotest
open Masc
open Test_runtime_acp_client_fixture

let http_post ~sw ~net ~endpoint ~authorization ?protocol_version body =
  let uri = Uri.of_string endpoint in
  let port = Uri.port uri |> Option.get in
  let path = Uri.path uri in
  let flow = Eio.Net.connect ~sw net (`Tcp (Eio.Net.Ipaddr.V4.loopback, port)) in
  let proto_hdr =
    match protocol_version with
    | None -> []
    | Some v -> [ "MCP-Protocol-Version: " ^ v ]
  in
  let req =
    String.concat "\r\n"
      ([ Printf.sprintf "POST %s HTTP/1.1" path
       ; Printf.sprintf "Host: 127.0.0.1:%d" port
       ; "Authorization: " ^ authorization
       ; "Accept: application/json, text/event-stream"
       ; "Content-Type: application/json"
       ]
       @ proto_hdr
       @ [ Printf.sprintf "Content-Length: %d" (String.length body)
         ; "Connection: close"
         ; ""
         ; body
         ])
  in
  Eio.Flow.copy_string req flow;
  let reader = Eio.Buf_read.of_flow ~max_size:(1024 * 1024) flow in
  let status_line = Eio.Buf_read.line reader in
  let status =
    match String.split_on_char ' ' status_line with
    | _ :: code :: _ -> int_of_string code
    | _ -> failf "invalid HTTP status line: %S" status_line
  in
  let rec read_len acc =
    let line = Eio.Buf_read.line reader in
    if line = "" || line = "\r"
    then acc
    else (
      match String.index_opt line ':' with
      | Some idx ->
        let k = String.sub line 0 idx |> String.trim |> String.lowercase_ascii in
        if String.equal k "content-length"
        then
          read_len
            (String.sub line (idx + 1) (String.length line - idx - 1)
             |> String.trim
             |> int_of_string)
        else read_len acc
      | None -> read_len acc)
  in
  let len = read_len 0 in
  status, Eio.Buf_read.take len reader
;;

let listed_tools ~sw ~env bridge =
  let { Runtime_official_client_mcp_http.url; headers } =
    Runtime_official_client_mcp_http.endpoint bridge
  in
  let authorization = List.assoc "Authorization" headers in
  let pv = "2025-11-25" in
  let init_status, _ =
    http_post
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~endpoint:url
      ~authorization
      {|{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test","version":"1"},"capabilities":{}}}|}
  in
  check int "initialize status" 200 init_status;
  let notif_status, _ =
    http_post
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~endpoint:url
      ~authorization
      ~protocol_version:pv
      {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
  in
  check int "notifications/initialized status" 202 notif_status;
  let list_status, list_body =
    http_post
      ~sw
      ~net:(Eio.Stdenv.net env)
      ~endpoint:url
      ~authorization
      ~protocol_version:pv
      {|{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}|}
  in
  check int "tools/list status" 200 list_status;
  let open Yojson.Safe.Util in
  Yojson.Safe.from_string list_body
  |> member "result"
  |> member "tools"
  |> to_list
  |> List.map (fun t -> t |> member "name" |> to_string)
;;

(* Regression for P0: Keeper_acp_runtime's MCP bridge must serve the full pinned
   MASC tool catalog during Acp.start / session/new BEFORE turn_slot is bound. *)
let test_mcp_bridge_advertises_pinned_tools_before_turn_slot () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let pinned_tool_specs =
        [ `Assoc
            [ "name", `String "masc_probe_ping"
            ; "description", `String "Ping"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ; `Assoc
            [ "name", `String "keeper_skill"
            ; "description", `String "Skill catalog"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ]
      in
      let bridge =
        Keeper_acp_runtime.For_testing.start_mcp_bridge_for_specs
          ~driver:Runtime_acp_driver.Muse_code ~keeper_name:"keeper-a" ~sw ~env
          ~pinned_tool_specs
      in
      let names = listed_tools ~sw ~env bridge in
      check (list string) "pinned MASC tools advertised before turn_slot is bound"
        [ "masc_probe_ping"; "keeper_skill" ]
        names))
;;

let test_mcp_bridge_inactive_turn_slot_returns_turn_closed_for_pinned_tools () =
  Eio_main.run (fun env ->
    Eio.Switch.run (fun sw ->
      let pinned_tool_specs =
        [ `Assoc
            [ "name", `String "masc_probe_ping"
            ; "description", `String "Ping"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ; `Assoc
            [ "name", `String "keeper_skill"
            ; "description", `String "Skill catalog"
            ; "inputSchema", `Assoc [ "type", `String "object" ]
            ]
        ]
      in
      let bridge =
        Keeper_acp_runtime.For_testing.start_mcp_bridge_for_specs
          ~driver:Runtime_acp_driver.Muse_code ~keeper_name:"keeper-inactive" ~sw ~env
          ~pinned_tool_specs
      in
      let { Runtime_official_client_mcp_http.url; headers } =
        Runtime_official_client_mcp_http.endpoint bridge
      in
      let authorization = List.assoc "Authorization" headers in
      let pv = "2025-11-25" in
      let init_status, _ =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization
          {|{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","clientInfo":{"name":"test","version":"1"},"capabilities":{}}}|}
      in
      check int "initialize status" 200 init_status;
      let notif_status, _ =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization ~protocol_version:pv
          {|{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}|}
      in
      check int "notifications/initialized status" 202 notif_status;
      let call_status, call_body =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization ~protocol_version:pv
          {|{"jsonrpc":"2.0","id":2,"method":"tools/call","params":{"name":"masc_probe_ping","arguments":{}}}|}
      in
      check int "pinned tool while turn_slot=None returns HTTP 200" 200 call_status;
      let open Yojson.Safe.Util in
      let call_json = Yojson.Safe.from_string call_body in
      check bool "inactive pinned tool sets isError" true
        (call_json |> member "result" |> member "isError" |> to_bool);
      let text =
        call_json |> member "result" |> member "content" |> to_list |> List.hd
        |> member "text" |> to_string
      in
      let payload = Yojson.Safe.from_string text in
      check string "execution is not_started" "not_started"
        (payload |> member "execution" |> to_string);
      check string "reason is turn_closed" "turn_closed"
        (payload |> member "reason" |> to_string);
      let unknown_status, unknown_body =
        http_post
          ~sw ~net:(Eio.Stdenv.net env) ~endpoint:url ~authorization ~protocol_version:pv
          {|{"jsonrpc":"2.0","id":3,"method":"tools/call","params":{"name":"unlisted_tool","arguments":{}}}|}
      in
      check int "unlisted tool returns HTTP 200 JSON-RPC error" 200 unknown_status;
      check int "unlisted tool returns -32602" (-32602)
        (Yojson.Safe.from_string unknown_body |> member "error" |> member "code" |> to_int)))
;;

let test_hook_selected_surface_pins_the_session_and_bridge () =
  let module Acp = Keeper_acp_runtime.For_testing in
  let module Store = Keeper_official_client_session_store in
  let tool = Agent_core.Tool.create ~name:"status" ~description:"Read status" ~parameters:[]
      (fun _ -> fail "the listing fixture must never call a tool") in
  let declared = [tool] in
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let pool = Keeper_acp_pool.create () in
  let cwd = Keeper_acp_pool.Keeper_folder "fixed" in
  let turn previous ~choice ~names ~reuse =
    let previous_settlement, turn_count, required_tool_surface_sha256 =
      match previous with
      | None -> None, 1, None
      | Some (digest, count) -> Some {Store.session_id = "session"; turn_id = "turn"}, count + 1, Some digest in
    let claim_plan : Store.claim_plan = { previous_settlement; turn_count; required_tool_surface_sha256 } in
    let prepared = prepare_tool_choice ~tools:declared ~turn_count choice in
    let plan, digest = match Acp.reconcile_prepared_tools ~driver:Runtime_acp_driver.Muse_code
        ~native_posture:Runtime_native_tools.Native_none ~cwd ~claim_plan prepared with
      | Ok surface -> surface
      | Error error -> fail (Agent_core.Error.to_string error) in
    check bool "durable resume eligibility" reuse (Option.is_some plan.previous_settlement);
    check int "reconciled vendor turn ordinal" (if reuse then turn_count else 1) plan.turn_count;
    Option.iter (fun (old_digest, _) ->
      let continuation : Keeper_semantic_execution.official_client_checkpoint =
        {client_kind=Acp; runtime_id="muse.fixture"; session_id="session"; turn_id="turn";
         tool_surface_sha256=old_digest; frame=Keeper_repetition_snapshot.empty} in
      check bool "a current Gate accepts exactly the matching prepared catalog" reuse
        (Result.is_ok (Acp.reconcile_prepared_tools ~continuation ~driver:Runtime_acp_driver.Muse_code
          ~native_posture:Runtime_native_tools.Native_none ~cwd ~claim_plan prepared))) previous;
    let key : Keeper_acp_pool.key =
      { keeper_name = "surface"; runtime_id = "muse.fixture"; tool_surface_sha256 = digest;
        process_config_sha256 = Agent_core_sha256.digest_string "fixed"; cwd;
        dangerously_skip_permissions = false } in
    let cached = Keeper_acp_pool.find_opt pool key in
    check bool "reuses the child with the same pinned catalog" reuse (Option.is_some cached);
    let bridge = match cached with
      | Some bridge -> bridge
      | None ->
          let pinned_tool_specs = List.map (fun (t : Agent_core.Tool.t) ->
              `Assoc ["name", `String t.schema.name; "description", `String t.schema.description;
                      "inputSchema", Yojson.Safe.Util.member "input_schema" (Agent_core.Tool.schema_to_json t)])
              prepared.tools in
          let fresh =
            Acp.start_mcp_bridge_for_specs
              ~driver:Runtime_acp_driver.Muse_code ~keeper_name:key.keeper_name ~sw ~env
              ~pinned_tool_specs in
          Keeper_acp_pool.install_for_keeper pool ~key ~fresh ~is_alive:(fun _ -> true) ~close:ignore in
    check (list string) "HTTP tools/list from the selected child" names (listed_tools ~sw ~env bridge);
    Some (digest, plan.turn_count)
  in
  let empty = turn None ~choice:(Some Agent_core.Types.None_) ~names:[] ~reuse:false in
  let enabled = turn empty ~choice:None ~names:["status"] ~reuse:false in
  let same = turn enabled ~choice:(Some Agent_core.Types.Auto) ~names:["status"] ~reuse:true in
  let disabled = turn same ~choice:(Some Agent_core.Types.None_) ~names:[] ~reuse:false in
  ignore (turn disabled ~choice:(Some Agent_core.Types.None_) ~names:[] ~reuse:true)
;;

let test_previous_acp_tool_surface () =
  let module Store = Keeper_official_client_session_store in
  let native_posture = Runtime_native_tools.Native_none in
  let tool = Agent_core.Tool.create ~name:"status" ~description:"Read status" ~parameters:[]
      (fun _ -> fail "the session fixture must never execute a tool") in
  let base_path = Filename.temp_dir "masc-acp-surface-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) @@ fun () ->
  let old_settlement keeper_name ~tools ~resumable =
    let runtime_id = "muse.fixture" and session_id = "old-session" and turn_id = "old-turn" in
    let old_digest = Store.tool_surface_sha256 ~native_posture tools in
    let require = function Ok value -> value | Error detail -> fail detail in
    let claimed = Store.claim ~base_path ~keeper_name ~expected:None ~client_kind:Acp
        ~owner_epoch:(Store.process_epoch ()) ~runtime_id ~tool_surface_sha256:old_digest ~updated_at:1. |> require in
    let active = Store.mark_active ~base_path ~keeper_name ~expected:claimed ~session_id ~updated_at:2. |> require in
    let starting = Store.mark_turn_starting ~base_path ~keeper_name ~expected:active ~session_id ~updated_at:3. |> require in
    let inflight = Store.mark_turn_started ~base_path ~keeper_name ~expected:starting ~session_id ~turn_id
        ~turn_count:starting.turn_count ~updated_at:4. |> require in
    ignore (Store.settle ~base_path ~keeper_name ~expected:inflight ~session_id ~turn_id ~updated_at:5. |> require);
    let expected = Store.load ~base_path ~keeper_name |> Result.map_error Store.read_error_to_string |> require in
    let plan = Store.plan_claim ~expected ~client_kind:Acp ~runtime_id
        |> Result.map_error Store.claim_error_to_string |> require in
    let prepared = prepare_tool_choice ~tools ~turn_count:plan.turn_count None in
    (* A host with a folder made for it alone: no session names that one. *)
    let reconcile ?continuation () = Keeper_acp_runtime.For_testing.reconcile_prepared_tools
        ?continuation ~driver:Runtime_acp_driver.Mistral_vibe ~native_posture
        ~cwd:Keeper_acp_pool.Isolated_per_spawn ~claim_plan:plan prepared in
    let ordinary, digest = reconcile () |> Result.map_error Agent_core.Error.to_string |> require in
    check bool "the old digest proves this effective catalog" resumable
      (Agent_core_sha256.equal old_digest digest);
    check bool "ordinary cold resume uses a proven catalog" resumable (Option.is_some ordinary.previous_settlement);
    check int "ordinary turn resets only for the ambiguous surface" (if resumable then 2 else 1) ordinary.turn_count;
    let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
      {client_kind=Acp; runtime_id; session_id; turn_id; tool_surface_sha256=old_digest; frame=Keeper_repetition_snapshot.empty} in
    check bool "the historical Gate still names the exact stored turn" true
      (Result.is_ok (Store.validate_continuation ~checkpoint ~expected ~client_kind:Acp
                       ~runtime_id ~tool_surface_sha256:old_digest));
    (match reconcile ~continuation:checkpoint () with
    | Ok _ -> check bool "the matching empty Gate continues" true resumable
    | Error error ->
        check bool "only an ambiguous historical Gate is refused" false resumable;
        check bool "the Gate retains its unresumable-session refusal" true
          (Keeper_official_client_session_refusal.of_core_error error = Some Gate_continuation_unresumable));
    let next = Store.claim ~base_path ~keeper_name ~expected ~client_kind:Acp
        ~owner_epoch:(Store.process_epoch ()) ~runtime_id ~tool_surface_sha256:digest ~updated_at:6. |> require in
    match next.phase with
    | Store.Start {previous_settlement; _} ->
        check bool "the claimed vendor session matches the prepared plan" resumable (Option.is_some previous_settlement);
        check int "the persisted claim uses the reconciled ordinal" ordinary.turn_count next.turn_count
    | _ -> fail "expected a new ACP claim"
  in
  old_settlement "legacy-empty" ~tools:[] ~resumable:true;
  old_settlement "legacy-nonempty" ~tools:[tool] ~resumable:false
;;

(* A host may go on in the folder a session was made in, whatever folder the
   load request names, and that folder may be one a sandbox writes. It reads
   the settings there also when it has no tools of its own. *)
let test_a_session_made_in_another_folder_is_not_resumed () =
  let module Acp = Keeper_acp_runtime.For_testing in
  let module Store = Keeper_official_client_session_store in
  let settled : Store.settlement = { session_id = "session"; turn_id = "turn" } in
  let prepared = prepare_tool_choice ~tools:[] ~turn_count:2 None in
  let reconcile ?continuation ~native_posture ~cwd required_tool_surface_sha256 =
    let claim_plan : Store.claim_plan =
      { previous_settlement = Some settled; turn_count = 2; required_tool_surface_sha256 } in
    Acp.reconcile_prepared_tools ?continuation ~driver:Runtime_acp_driver.Muse_code
      ~native_posture ~cwd ~claim_plan prepared
  in
  let here = Keeper_acp_pool.Keeper_folder "/config/acp-workspaces/keeper" in
  let sandbox_tree = Keeper_acp_pool.Keeper_folder "/base/.masc/playground/docker/keeper" in
  let resumed ~native_posture ~made_in =
    let ok = function Ok value -> value | Error error -> fail (Agent_core.Error.to_string error) in
    let _, stored = reconcile ~native_posture ~cwd:made_in None |> ok in
    let plan, _ = reconcile ~native_posture ~cwd:here (Some stored) |> ok in
    let gate : Keeper_semantic_execution.official_client_checkpoint =
      { client_kind = Acp; runtime_id = "muse.fixture"; session_id = settled.session_id
      ; turn_id = settled.turn_id; tool_surface_sha256 = stored
      ; frame = Keeper_repetition_snapshot.empty } in
    let resumed = Option.is_some plan.previous_settlement in
    check bool "a turn that waited at the Gate goes the same way" resumed
      (Result.is_ok (reconcile ~continuation:gate ~native_posture ~cwd:here (Some stored)));
    resumed
  in
  List.iter
    (fun native_posture ->
       check bool "a session made in this folder is resumed" true
         (resumed ~native_posture ~made_in:here);
       check bool "one made in a sandbox's tree is not" false
         (resumed ~native_posture ~made_in:sandbox_tree);
       check bool "nor is one stored without its folder" false
         (resumed ~native_posture ~made_in:Keeper_acp_pool.Isolated_per_spawn))
    [ Runtime_native_tools.Native_none; Runtime_native_tools.Native_read
    ; Runtime_native_tools.Native_full
    ]
;;

(* [kimi acp] answers a prompt it could not run with [end_turn]; the client
   reads the failure from the host's record as [Host_turn_failed]. The Keeper
   treats it as it treats a provider-reported RPC error with the same refusal. *)
let test_host_recorded_failure_is_a_provider_error () =
  let module Rt = Keeper_acp_runtime.For_testing in
  let module Store = Keeper_official_client_session_store in
  let failed refusal =
    Runtime_acp_error.Host_turn_failed
      { code = "provider.api_error"
      ; message = "You've reached your weekly (7-day) usage limit."
      ; refusal
      ; answer_or_tool_began = false
      }
  in
  let rate_limited =
    failed
      (Some
         (Llm_provider.Retry.Signal_rate_limited
            { message = "You've reached your weekly (7-day) usage limit."; retry_after = None }))
  in
  let unclassified = failed None in
  (match Rt.acp_error_to_core_error rate_limited with
   | Agent_core.Error.Provider (Llm_provider.Error.RateLimit _) -> ()
   | other ->
     failf "a rate-limited host failure must be a rate limit, got %s"
       (Agent_core.Error.to_string other));
  (match Rt.acp_error_to_core_error unclassified with
   | Agent_core.Error.Provider
       (Llm_provider.Error.ProviderReportedError { error_type = Some "provider.api_error"; _ }) -> ()
   | other ->
     failf "an unclassified host failure must carry the host's code, got %s"
       (Agent_core.Error.to_string other));
  check bool "a rate-limited host failure keeps the persistent child" false
    (Rt.should_evict_persistent_child_on_error rate_limited);
  check bool "an unclassified host failure evicts the persistent child" true
    (Rt.should_evict_persistent_child_on_error unclassified);
  check bool "a host failure is a provider rejection" true
    (Rt.session_failure_of_acp_error rate_limited = Store.(Recovery Provider_rejected));
  let body = failed (Some (Llm_provider.Retry.Signal_request_body_too_large
                             {message="too large"})) in
  List.iter (fun activity_observed ->
    let failure, core = Rt.classify_prompt_error ~is_gate_continuation:false
      ~activity_observed body in
    check bool "body refusal is retryable only before activity" (not activity_observed)
      (Keeper_context_overflow.is_size_refusal core);
    check bool "activity fences the recorded failure" true
      (failure = Store.Recovery (if activity_observed then Store.Input_rejected Store.Effect_fenced
                                 else Store.Provider_rejected))) [false;true];
  let overflow =
    failed
      (Some
         (Llm_provider.Retry.Signal_context_overflow { message = "too long"; limit = None }))
  in
  (match Rt.classify_prompt_error ~is_gate_continuation:false ~activity_observed:true overflow with
   | Store.Recovery (Store.Input_rejected Store.Effect_fenced), _ -> ()
   | failure, _ ->
     failf "an overflow after activity must fence effects, got %s"
       (session_failure_name failure));
  match Rt.classify_prompt_error ~is_gate_continuation:false ~activity_observed:false overflow with
  | Store.Recovery (Store.Input_rejected Store.Bootstrap_floor_exceeded), Agent_core.Error.Api _
    -> ()
  | failure, err ->
    failf "an overflow before activity must reject the bootstrap floor, got %s / %s"
      (session_failure_name failure)
      (Agent_core.Error.to_string err)
;;

(* This host reads a line the way Muse Code 1.5.1 does: it decodes the line as
   UTF-8 first and refuses the whole line, with no request id, when that fails.
   Without an id nobody could tell whose refusal it was, and the call waited
   for good. The time limit turns such a wait into a failure of this test. *)
let test_a_line_the_host_cannot_read_ends_the_call () =
  let cwd = Filename.temp_dir "acp-unreadable-line-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, sys
def answer(request_id, **body):
    print(json.dumps({"jsonrpc": "2.0", "id": request_id, **body}), flush=True)
unreadable = {"code": -32700, "message": "Parse error: the line is not UTF-8"}
for line in sys.stdin.buffer:
    try:
        request = json.loads(line.decode("utf-8"))
    except UnicodeDecodeError:
        answer(None, error=unreadable)
        continue
    if "id" not in request:
        continue
    if request["method"] == "session/prompt":
        begun = {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "begun"}}
        print(json.dumps({"jsonrpc": "2.0", "method": "session/update",
                          "params": {"sessionId": "s-1", "update": begun}}), flush=True)
        answer(None, error=unreadable)
        continue
    mode = (request.get("params") or {}).get("modeId")
    if mode == "never answered":
        continue
    if mode == "refused without an id":
        answer(None, error=unreadable)
    elif mode is not None and mode.startswith("hidden") and "\ufffd" not in mode:
        answer(request["id"], error={"code": -32602, "message": "the broken bytes are gone"})
    else:
        answer(request["id"], result={"protocolVersion": 1, "agentCapabilities": {"loadSession": True}})
|});
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    Eio.Switch.run @@ fun sw ->
    let config = { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd) with
                   cli_path = "python3"; args = [ script ] } in
    let mcp_server =
      { Runtime_acp_protocol.name = "masc"
      ; url = "http://127.0.0.1:9/mcp"
      ; headers = []
      ; tool_names = [ "masc_status" ]
      }
    in
    match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
            ~mcp_server ~native_posture:Runtime_native_tools.Native_none () with
    | Error err -> fail (Runtime_acp_error.error_to_string err)
    | Ok client ->
      let answer mode_id =
        Eio.Time.with_timeout clock 30. (fun () ->
          Ok (Runtime_acp_session.set_mode client ~session_id:"s-1" ~mode_id))
      in
      let waiting, refused =
        Eio.Fiber.pair
          (fun () -> answer "never answered")
          (fun () -> answer "refused without an id")
      in
      let broken = answer "hidden \x80\xa6" in
      let events = ref [] in
      let prompt =
        Eio.Time.with_timeout clock 30. (fun () ->
          Ok (Runtime_acp_client.prompt client ~session_id:"s-1"
                ~blocks:[ Runtime_acp_protocol.Text_block "go" ]
                ~on_event:(fun event -> events := event :: !events)
                ()))
      in
      Runtime_acp_connection.close client;
      let ended_by_the_refusal ?(call = "session/set_mode") label = function
        | Ok (Error (Runtime_acp_error.Rpc_error { method_name; code = -32700; _ }))
          when String.equal method_name call -> ()
        | Ok (Error err) ->
          failf "%s: expected the host's parse error, got %s" label
            (Runtime_acp_error.error_to_string err)
        | Ok (Ok _) -> failf "%s: the host refused the line, yet the call passed" label
        | Error `Timeout ->
          failf "%s: it still waits for a refusal that names no request" label
      in
      ended_by_the_refusal "the call the host could not read" refused;
      ended_by_the_refusal "a call that waited beside it" waiting;
      check bool "the prompt had begun to answer" true (!events <> []);
      ended_by_the_refusal ~call:"session/prompt" "a prompt that runs" prompt;
      match broken with
      | Ok (Ok ()) -> ()
      | Ok (Error err) ->
        fail ("the host could not read the line: " ^ Runtime_acp_error.error_to_string err)
      | Error `Timeout -> fail "the call still waits")
;;

(* A host relays whatever its upstream answered, here an HTML error page that
   names the caller's address. The server log keeps the page whole. The Keeper
   row copies the core error's text, which keeps the code and the page's
   length (#57370). *)
let test_an_acp_error_message_stays_in_the_server_log () =
  let module Rt = Keeper_acp_runtime.For_testing in
  let caller_address = "203.0.113.7" in
  let page =
    Printf.sprintf
      "<!DOCTYPE html><html><head><title>520</title></head><body><p>Your IP: %s</p></body></html>"
      caller_address
  in
  let page_length = Printf.sprintf "message of %d bytes" (String.length page) in
  let contains = String_util.contains_substring in
  let row_keeps_code_and_length label ~code core =
    let row = Agent_core.Error.to_string core in
    check bool (label ^ ": no caller address in " ^ row) false (contains row caller_address);
    check bool (label ^ ": no markup in " ^ row) false (contains row "<");
    check bool (label ^ ": the code in " ^ row) true (contains row code);
    check bool (label ^ ": the page's length in " ^ row) true (contains row page_length)
  in
  let cwd = Filename.temp_dir "acp-error-page-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree cwd) (fun () ->
    let script = Filename.concat cwd "host.py" in
    Out_channel.with_open_text script (fun oc -> output_string oc
      {|import json, sys
for line in sys.stdin:
    request = json.loads(line)
    if "id" not in request:
        continue
    if request["method"] == "session/set_mode":
        error = {"code": -32603, "message": sys.argv[1]}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "error": error}), flush=True)
    else:
        result = {"protocolVersion": 1, "agentCapabilities": {"loadSession": True}}
        print(json.dumps({"jsonrpc": "2.0", "id": request["id"], "result": result}), flush=True)
|});
    Eio_main.run @@ fun env ->
    let clock = Eio.Stdenv.clock env in
    let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock () in
    Eio.Switch.run @@ fun sw ->
    let config = { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd) with
                   cli_path = "python3"; args = [ script; page ] } in
    let mcp_server =
      { Runtime_acp_protocol.name = "masc"
      ; url = "http://127.0.0.1:9/mcp"
      ; headers = []
      ; tool_names = [ "masc_status" ]
      }
    in
    match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config
            ~mcp_server ~native_posture:Runtime_native_tools.Native_none () with
    | Error err -> fail (Runtime_acp_error.error_to_string err)
    | Ok client ->
      let before = (Log.Ring.bounds ()).total - 1 in
      let answer = Runtime_acp_session.set_mode client ~session_id:"s-1" ~mode_id:"default" in
      Runtime_acp_connection.close client;
      let logged =
        Log.Ring.recent ~limit:Log.Ring.capacity ~since_seq:before ()
        |> List.exists (fun (entry : Log.Ring.entry) ->
          contains entry.message caller_address && contains entry.message "<!DOCTYPE html>")
      in
      check bool "the server log keeps the page whole" true logged;
      (match answer with
       | Error (Runtime_acp_error.Rpc_error { code = -32603; _ } as err) ->
         row_keeps_code_and_length "an RPC error" ~code:"-32603" (Rt.acp_error_to_core_error err)
       | Error err -> fail ("expected an RPC error, got " ^ Runtime_acp_error.error_to_string err)
       | Ok () -> fail "the host refused set_mode, yet it passed"));
  let overflow_data = Some (`Assoc [ "code", `String "context_length_exceeded" ]) in
  let rpc_overflow =
    Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code:(-32000) ~message:page
      ~data:overflow_data
  in
  let host_failed refusal =
    Runtime_acp_error.Host_turn_failed
      { code = "provider.api_error"; message = page; refusal; answer_or_tool_began = false }
  in
  let host_overflow =
    host_failed
      (Some (Llm_provider.Retry.Signal_context_overflow { message = page; limit = None }))
  in
  row_keeps_code_and_length "a host-recorded failure" ~code:"provider.api_error"
    (Rt.acp_error_to_core_error (host_failed None));
  List.iter
    (fun (label, code, err) ->
       List.iter
         (fun (is_gate_continuation, activity_observed) ->
            let _, core =
              Rt.classify_prompt_error ~is_gate_continuation ~activity_observed err
            in
            row_keeps_code_and_length
              (Printf.sprintf "%s (Gate %b, activity %b)" label is_gate_continuation
                 activity_observed)
              ~code core)
         [ true, false; true, true; false, true; false, false ])
    [ "an RPC overflow", "-32000", rpc_overflow
    ; "a host-recorded overflow", "provider.api_error", host_overflow
    ]
;;

let test_acp_rpc_error_classification_pool_preservation_and_scopes () =
  let module Retry = Llm_provider.Retry in
  let rpc ?(code = -32000) ?data message =
    Runtime_acp_error.rpc_error ~method_name:"session/prompt" ~code ~message ~data
  in
  let refusal = function
    | Runtime_acp_error.Rpc_error { refusal; _ } -> refusal
    | _ -> fail "expected an RPC error"
  in
  let check_core label err pred =
    let core = Keeper_acp_runtime.For_testing.acp_error_to_core_error err in
    check bool (label ^ ": " ^ Agent_core.Error.to_string core) true (pred core)
  in
  let data_code value = `Assoc [ "code", `String value ] in
  let quota_err = rpc ~data:(data_code "exceeded_current_quota_error") "billing credits exhausted" in
  let quota_402_err = rpc ~code:402 "insufficient credits" in
  let resource_exhausted_quota_err =
    rpc
      ~data:
        (Yojson.Safe.from_string
           {|{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"reason":"QUOTA_EXCEEDED"}],"retry_after":300}}|})
      "RESOURCE_EXHAUSTED"
  in
  let resource_exhausted_transient_err = rpc ~data:(`Assoc [ "status", `String "RESOURCE_EXHAUSTED" ]) "temporary RPM cap" in
  let rate_err = rpc ~code:429 "rate limit exceeded" in
  let auth_err = rpc ~code:401 "invalid API key" in
  let authz_err = rpc ~code:403 "access denied" in
  let unavail_err = rpc ~code:503 "upstream overloaded" in
  let overflow_err = rpc ~data:(data_code "context_length_exceeded") "prompt exceeds model window" in
  let other_err = rpc "internal schema parse failure" in
  check_core "exceeded_current_quota_error -> a spent limit" quota_err (function
    | Agent_core.Error.Provider
        (Agent_core.Llm_provider.Error.HardQuota { refusal = Retry.Limit_spent; _ }) -> true
    | _ -> false);
  check_core "402 -> an unpaid account" quota_402_err (function
    | Agent_core.Error.Provider
        (Agent_core.Llm_provider.Error.HardQuota { refusal = Retry.Unpaid; _ }) -> true
    | _ -> false);
  check_core "RESOURCE_EXHAUSTED + QUOTA_EXCEEDED data -> HardQuota with retry_after"
    resource_exhausted_quota_err (function
    | Agent_core.Error.Provider
        (Agent_core.Llm_provider.Error.HardQuota { retry_after = Some 300.0; _ }) -> true
    | _ -> false);
  check_core "bare RESOURCE_EXHAUSTED -> RateLimit (Gemini SSOT parity)"
    resource_exhausted_transient_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.RateLimit _) -> true | _ -> false);
  check_core "429 -> RateLimit" rate_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.RateLimit _) -> true | _ -> false);
  check_core "401 -> AuthError" auth_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.AuthError _) -> true | _ -> false);
  check_core "403 -> AuthorizationError" authz_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.AuthorizationError _) -> true | _ -> false);
  check_core "503 -> ProviderUnavailable" unavail_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.ProviderUnavailable _) -> true | _ -> false);
  check_core "context_length_exceeded -> ContextOverflow" overflow_err (function
    | Agent_core.Error.Api (Agent_core.Retry.ContextOverflow _) -> true | _ -> false);
  check_core "other -> ProviderReportedError" other_err (function
    | Agent_core.Error.Provider (Agent_core.Llm_provider.Error.ProviderReportedError _) -> true | _ -> false);
  List.iter
    (fun prose ->
       let error = rpc ~code:(-32602) prose in
       check_core "invalid params stays a provider-reported error" error (function
         | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) -> true
         | _ -> false);
       check bool "description does not change provider standing" true
         (Official_client_oneshot.For_testing.acp_standing_of_error ~now:100.0 error
          |> Option.is_none);
       check bool "description does not change session recovery" true
         (Keeper_acp_runtime.For_testing.session_failure_of_acp_error error
          = Keeper_official_client_session_store.(Recovery Provider_rejected)))
    [ "invalid filter; the previous call returned context_length_exceeded"
    ; "HTTP 402 was a prior response; this request has an invalid filter"
    ; "reason=QUOTA_EXHAUSTED is an invalid filter value"
    ; {|invalid filter {"error":{"code":"context_length_exceeded"}}|}
    ];
  List.iter
    (fun vendor_code ->
       let error = rpc ~code:(-32602) ~data:(data_code vendor_code) "invalid parameter" in
       check_core ("an unscoped numeric code keeps the RPC refusal: " ^ vendor_code) error
         (function
           | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) -> true
           | _ -> false))
    [ "1308"; "1261" ];
  (match refusal (rpc ~code:429 ~data:(data_code "1308") "request throttled") with
   | Some (Retry.Signal_rate_limited _) -> ()
   | _ -> fail "RPC status 429 remains a rate limit without scoped quota evidence");
  (* Closed jsonrpc_code_of_int partitioning: negative JSON-RPC codes never overlap HTTP 400..599 *)
  check bool "-32700 -> Jsonrpc_parse_error" true
    (Runtime_acp_error.jsonrpc_code_of_int (-32700) = Runtime_acp_error.Jsonrpc_parse_error);
  check bool "-32602 -> Jsonrpc_invalid_params" true
    (Runtime_acp_error.jsonrpc_code_of_int (-32602) = Runtime_acp_error.Jsonrpc_invalid_params);
  check bool "-32000 -> Jsonrpc_server_error" true
    (Runtime_acp_error.jsonrpc_code_of_int (-32000) = Runtime_acp_error.Jsonrpc_server_error (-32000));
  check bool "429 -> Jsonrpc_http_status 429" true
    (Runtime_acp_error.jsonrpc_code_of_int 429 = Runtime_acp_error.Jsonrpc_http_status 429);
  check bool "1113 -> Jsonrpc_other_code 1113" true
    (Runtime_acp_error.jsonrpc_code_of_int 1113 = Runtime_acp_error.Jsonrpc_other_code 1113);
  (* Secret redaction & UTF-8-safe bounded truncation of error.data in error_to_string *)
  let secret_data =
    `Assoc
      [ "authorization", `String "Bearer secret-jwt-value-xyz"
      ; "api_key", `String "opaque-vendor-secret-999"
      ; "note", `String (String.concat "" (List.init 200 (fun _ -> "한")))
      ]
  in
  let rendered = Runtime_acp_error.error_to_string (rpc ~data:secret_data "failed") in
  let has_sub ~needle s =
    let n_len = String.length needle in
    let s_len = String.length s in
    let rec loop i =
      if i + n_len > s_len
      then false
      else if String.sub s i n_len = needle
      then true
      else loop (i + 1)
    in
    loop 0
  in
  check bool "error_to_string redacts JSON authorization key" false
    (has_sub ~needle:"secret-jwt-value-xyz" rendered);
  check bool "error_to_string redacts JSON api_key key" false
    (has_sub ~needle:"opaque-vendor-secret-999" rendered);
  check bool "error_to_string bounds long multi-byte data summary" true
    (String.length rendered <= 600);
  let stringified_secret_rendered =
    Runtime_acp_error.error_to_string
      (rpc ~data:(`String {|{"api_key":"opaque-stringified-secret-111","code":429}|}) "failed")
  in
  check bool "stringified JSON error.data redacts api_key" false
    (has_sub ~needle:"opaque-stringified-secret-111" stringified_secret_rendered);
  let malformed_json_secret_rendered =
    Runtime_acp_error.error_to_string
      (rpc ~data:(`String {|{"api_key":"sk-ant-truncated-secret-222"|}) "failed")
  in
  check bool "malformed JSON error.data does not leak raw secret" false
    (has_sub ~needle:"sk-ant-truncated-secret-222" malformed_json_secret_rendered);
  let tpm_429_code = rpc ~code:429 ~data:(data_code "request_too_large") "TPM exceeded" in
  (match refusal tpm_429_code with
   | Some (Retry.Signal_rate_limited _) -> ()
   | _ -> fail "RPC status 429 takes precedence over an overflow code in data");
  check bool "429 TPM preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error tpm_429_code);
  (match refusal (rpc ~code:413 ~data:(data_code "context_length_exceeded") "too large") with
   | Some (Retry.Signal_request_body_too_large _) -> ()
   | _ -> fail "RPC status 413 denotes a request-body refusal");
  let retry_info_payload =
    {|{"error":{"code":429,"status":"RESOURCE_EXHAUSTED","details":[{"@type":"type.googleapis.com/google.rpc.RetryInfo","retryDelay":"39s"}]}}|}
  in
  (match refusal (rpc ~data:(`String retry_info_payload) "failed") with
   | Some (Retry.Signal_rate_limited { retry_after = Some 39.0; _ }) -> ()
   | _ -> fail "complete JSON in string-valued data carries the provider's retry delay");
  check bool "a diagnostic prefix makes string-valued data plain text" true
    (refusal (rpc ~data:(`String ("prior response: " ^ retry_info_payload)) "failed")
     |> Option.is_none);
  let status = `Assoc [ "code", `Int 429 ] in
  let quota = `Assoc [ "error", data_code "insufficient_quota" ] in
  let retry_after = `Assoc [ "retryAfter", `Int 45 ] in
  List.iter (fun code ->
    List.iter (fun entries ->
      match refusal (rpc ~code ~data:(`List entries) "failed") with
      | Some (Retry.Signal_hard_quota { retry_after = Some 45.; _ }) -> ()
      | _ -> fail "structured quota and a separate delay must survive status-only array entries")
      [ [status; quota; retry_after]; [retry_after; quota; status] ])
    [429; -32603];
  let retry_info = `Assoc [ "@type", `String "type.googleapis.com/google.rpc.RetryInfo";
                             "retryDelay", `String "39s" ] in
  let resource_exhausted = `Assoc [ "error", `Assoc [ "code", `Int 429;
                                                      "status", `String "RESOURCE_EXHAUSTED" ] ] in
  List.iter (fun entries ->
    match refusal (rpc ~data:(`List entries) "failed") with
    | Some (Retry.Signal_rate_limited { retry_after = Some 39.; _ }) -> ()
    | _ -> fail "a separate Google RetryInfo record supplies the delay")
    [[resource_exhausted; retry_info]; [retry_info; resource_exhausted]];
  (match refusal (rpc ~code:401 ~data:(`List [status; quota; retry_after]) "failed") with
   | Some (Retry.Signal_auth_error _) -> ()
   | _ -> fail "the RPC HTTP status still owns authentication classification");
  check bool "a retry detail or diagnostic alone cannot establish a refusal" true
    (Option.is_none (refusal (rpc ~data:(`List [retry_info;
       `Assoc [ "message", `String "previous HTTP 429 insufficient_quota" ]]) "failed")));
  (* Pool preservation: quota / rate-limit RPC refusals must NOT evict healthy persistent child *)
  check bool "quota refusal preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error quota_err);
  check bool "rate-limit refusal preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error rate_err);
  check bool "auth failure evicts persistent ACP child" true
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error auth_err);
  check bool "timeout evicts persistent ACP child" true
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error
       (Runtime_acp_error.Timeout
          (Runtime_timeout_payload.of_acp ~stage:"session/prompt" ~timeout_s:120.0)));
  (* Panel official client standing classification for ACP & Antigravity *)
  let check_standing label obs pred =
    check bool label true (pred obs)
  in
  check_standing "ACP quota standing -> Hard_quota with resets_at from retry_after"
    (Official_client_oneshot.For_testing.acp_standing_of_error ~now:100.0 resource_exhausted_quota_err)
    (function
      | Some (Runtime_candidate_standing.Hard_quota { resets_at = Some 400.0; _ }) -> true
      | _ -> false);
  let quota_until_ms ms =
    rpc ~code:(-32603)
      ~data:
        (Yojson.Safe.from_string
           (Printf.sprintf
              {|{"error":{"kind":"modelError","message":"spent","retryable":false,"quota":{"limitKind":"tierLimit","resetsAtMs":%d}}}|}
              ms))
      "spent"
  in
  let dated_quota_err = quota_until_ms 1_798_416_000_000 in
  check_standing "ACP quota that states its reset -> Hard_quota until that moment"
    (Official_client_oneshot.For_testing.acp_standing_of_error ~now:100.0 dated_quota_err)
    (function
      | Some (Runtime_candidate_standing.Hard_quota { resets_at = Some 1798416000.; _ }) -> true
      | _ -> false);
  List.iter
    (fun (label, ms) ->
       check_standing (label ^ " -> Hard_quota without a date")
         (Official_client_oneshot.For_testing.acp_standing_of_error ~now:1_798_000_000.0
            (quota_until_ms ms))
         (function
           | Some (Runtime_candidate_standing.Hard_quota { resets_at = None; _ }) -> true
           | _ -> false))
    [ "ACP quota with microseconds as its reset", 1_798_416_000_000_000
    ; "ACP quota whose reset has passed", 1_797_000_000_000
    ];
  check bool "a dated quota refusal preserves persistent ACP child" false
    (Keeper_acp_runtime.For_testing.should_evict_persistent_child_on_error dated_quota_err);
  check_standing "ACP rate standing -> Rate_limited"
    (Official_client_oneshot.For_testing.acp_standing_of_error ~now:100.0 rate_err)
    (function Some (Runtime_candidate_standing.Rate_limited _) -> true | _ -> false);
  check_standing "ACP 401 standing -> Credential_refused"
    (Official_client_oneshot.For_testing.acp_standing_of_error ~now:100.0 auth_err)
    (function Some (Runtime_candidate_standing.Credential_refused _) -> true | _ -> false);
  check_standing "ACP other standing -> None"
    (Official_client_oneshot.For_testing.acp_standing_of_error ~now:100.0 other_err)
    Option.is_none;
  (* Per-driver ACP quota scopes via Runtime_quota_window.scope_of_acp_client *)
  let source =
    {|
[providers.agy_scope]
protocol = "acp"
driver = "antigravity"
command = "agy"
args = ["acp"]

[providers.kimi_scope]
protocol = "acp"
driver = "kimi_code"
command = "kimi"
args = ["acp"]

[providers.vibe_scope]
protocol = "acp"
driver = "mistral_vibe"
command = "vibe-acp"

[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "antigravity", model = "m" },
  { service = "kimi_code", model = "m" },
  { service = "mistral_vibe", model = "m" },
]

[runtime.services.antigravity.models.m]
max-context = 100000

[runtime.services.kimi_code.models.m]
max-context = 100000

[runtime.services.mistral_vibe.models.m]
max-context = 100000
|}
  in
  let cfg = Result.get_ok (Runtime_toml.parse_string source) in
  let runtimes, _ = Runtime_instance.partition_bindings cfg cfg.bindings in
  let scope_of id =
    let rt = List.find (fun (r : Runtime_instance.t) -> String.equal r.id id) runtimes in
    Runtime_instance.quota_scope_of_runtime rt
  in
  check bool "agy uses acp_driver scope" true
    (Runtime_quota_window.scope_equal
       (scope_of "agy_scope.m")
       (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_driver.Antigravity ~strip_env:[]));
  check bool "kimi uses acp_driver scope" true
    (Runtime_quota_window.scope_equal
       (scope_of "kimi_scope.m")
       (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_driver.Kimi_code ~strip_env:[]));
  check bool "vibe uses acp_driver scope" true
    (Runtime_quota_window.scope_equal
       (scope_of "vibe_scope.m")
       (Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_driver.Mistral_vibe ~strip_env:[]));
  (* The scope names the folder Kimi's host reads its sign-in from. *)
  let folder = "/fixture/kimi-folder" in
  let kimi_folder ~strip_env =
    Runtime_quota_window.scope_of_acp_client ~driver:Runtime_acp_driver.Kimi_code ~strip_env
    |> Runtime_quota_window.official_client_home
  in
  Masc_test_deps.with_process_env "HOME" (Some "/fixture/home") (fun () ->
    Masc_test_deps.with_process_env "KIMI_CODE_HOME" (Some folder) (fun () ->
      check (option string) "kimi's scope names the operator's Kimi folder" (Some folder)
        (kimi_folder ~strip_env:[]);
      check (option string) "a host started without the variable signs in under HOME"
        (Some "/fixture/home/.kimi-code")
        (kimi_folder ~strip_env:[ "KIMI_CODE_HOME" ])));
  (* Muse and Grok hosts find the operator's sign-in from the server's own
     environment, so their scopes name that folder too. *)
  let scope driver = Runtime_quota_window.scope_of_acp_client ~driver ~strip_env:[] in
  let place driver = Runtime_quota_window.official_client_home (scope driver) in
  let with_env changes f =
    List.fold_right
      (fun (name, value) next () -> Masc_test_deps.with_process_env name value next)
      changes f ()
  in
  with_env
    [ "HOME", Some "/fixture/home"
    ; "XDG_CONFIG_HOME", None
    ; "GROK_HOME", None
    ; "GROK_AUTH_PATH", None
    ]
    (fun () ->
       check (option string) "Muse signs in from its settings folder"
         (Some "/fixture/home/.config/muse") (place Runtime_acp_driver.Muse_code);
       check (option string) "Grok signs in from its own home"
         (Some "/fixture/home/.grok") (place Runtime_acp_driver.Grok_build);
       with_env
         [ "XDG_CONFIG_HOME", Some "/fixture/config"; "GROK_HOME", Some "/fixture/grok" ]
         (fun () ->
            check (option string) "Muse follows XDG_CONFIG_HOME"
              (Some "/fixture/config/muse") (place Runtime_acp_driver.Muse_code);
            check (option string) "Grok follows GROK_HOME"
              (Some "/fixture/grok") (place Runtime_acp_driver.Grok_build));
       check bool "Muse's token is in the Mac's keychain" true
         (Runtime_quota_window.sign_in_in_mac_keychain (scope Runtime_acp_driver.Muse_code));
       check bool "Grok's sign-in is a file" false
         (Runtime_quota_window.sign_in_in_mac_keychain (scope Runtime_acp_driver.Grok_build)));
  check bool "kimi and vibe ACP scopes are distinct" false
    (Runtime_quota_window.scope_equal (scope_of "kimi_scope.m") (scope_of "vibe_scope.m"))
;;

let test_acp_v1_image_negotiation_and_validation () =
  let valid_png_b64 =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="
  in
  let image_blocks =
    [ Runtime_acp_protocol.Text_block "inspect"
    ; Runtime_acp_protocol.Image_block { mime_type = "image/png"; base64_data = valid_png_b64 }
    ]
  in
  let no_image_caps : Runtime_acp_protocol.agent_capabilities =
    { load_session = false
    ; resume_session = false
    ; close_session = false
    ; additional_directories = false
    ; image_prompt = false
    ; embedded_context = false
    ; mcp_http = false
    ; antigravity_system_prompt_append = false
    ; antigravity_tier = None
    }
  in
  let with_image_caps = { no_image_caps with image_prompt = true } in
  (* When server advertises image_prompt = false, Image_block is refused before RPC *)
  (match
     Runtime_acp_client.validate_prompt_blocks
       ~driver:Mistral_vibe ~capabilities:no_image_caps image_blocks
   with
   | Error (Runtime_acp_error.Invalid_config detail) ->
     check string "detail names exact image_input_unsupported reason"
       (Runtime_acp_client.image_input_unsupported_detail Mistral_vibe)
       detail
   | Ok () -> fail "image_prompt=false must reject Image_block"
   | Error err -> failf "unexpected error: %s" (Runtime_acp_error.error_to_string err));
  (* Text-only blocks still pass when image_prompt = false *)
  check bool "text-only passes when image_prompt=false" true
    (Result.is_ok
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Mistral_vibe ~capabilities:no_image_caps
          [ Runtime_acp_protocol.Text_block "hello" ]));
  (* Valid PNG passes when image_prompt = true *)
  check bool "valid PNG passes when image_prompt=true" true
    (Result.is_ok
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Kimi_code ~capabilities:with_image_caps image_blocks));
  (* Unsupported MIME and corrupt base64 fail closed before stdio JSON-RPC *)
  check bool "unsupported MIME rejected before RPC" true
    (Result.is_error
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Kimi_code ~capabilities:with_image_caps
          [ Runtime_acp_protocol.Image_block { mime_type = "image/svg+xml"; base64_data = valid_png_b64 } ]));
  check bool "invalid base64 rejected before RPC" true
    (Result.is_error
       (Runtime_acp_client.validate_prompt_blocks
          ~driver:Kimi_code ~capabilities:with_image_caps
          [ Runtime_acp_protocol.Image_block { mime_type = "image/png"; base64_data = "!!!not-base64!!!" } ]))
;;

(* #41906: agy keeps the first 192,000 bytes of the step it builds around one
   message and drops the rest without refusing. The Antigravity driver refuses
   such a message before [session/prompt]; the drivers whose cut nobody
   measured send it. The Keeper turn reads the refusal as this binding's
   admission: the lane moves to the next candidate, nothing was dispatched,
   no account rests, and the claim is released before dispatch. *)
let test_a_message_agy_would_cut_is_refused_before_prompt () =
  let max_bytes = Runtime_acp_driver.antigravity_message_max_bytes in
  let caps : Runtime_acp_protocol.agent_capabilities =
    { load_session = false
    ; resume_session = false
    ; close_session = false
    ; additional_directories = false
    ; image_prompt = true
    ; embedded_context = false
    ; mcp_http = false
    ; antigravity_system_prompt_append = true
    ; antigravity_tier = None
    }
  in
  let validate driver blocks =
    Runtime_acp_client.validate_prompt_blocks ~driver ~capabilities:caps blocks
  in
  let text n = Runtime_acp_protocol.Text_block (String.make n 'x') in
  (match (Runtime_acp_profile.profile_of_driver Runtime_acp_driver.Antigravity).message_limit with
   | Runtime_acp_driver.Keeps_messages_through { max_bytes = limit } ->
     check int "Antigravity keeps the measured limit" max_bytes limit
   | Runtime_acp_driver.Message_limit_not_measured ->
     fail "Antigravity must declare its measured message limit");
  List.iter
    (fun driver ->
       check bool
         (Runtime_acp_driver.driver_to_string driver ^ " declares no measured limit")
         true
         ((Runtime_acp_profile.profile_of_driver driver).message_limit
          = Runtime_acp_driver.Message_limit_not_measured))
    [ Runtime_acp_driver.Kimi_code; Runtime_acp_driver.Mistral_vibe; Runtime_acp_driver.Muse_code ];
  check bool "a message at the limit is sent" true
    (Result.is_ok (validate Runtime_acp_driver.Antigravity [ text max_bytes ]));
  (match validate Runtime_acp_driver.Antigravity [ text (max_bytes + 1) ] with
   | Error (Runtime_acp_error.Message_over_client_limit { message_bytes; max_bytes = limit }) ->
     check int "the message's bytes" (max_bytes + 1) message_bytes;
     check int "the limit" max_bytes limit
   | Error err -> failf "expected Message_over_client_limit, got %s" (Runtime_acp_error.error_to_string err)
   | Ok () -> fail "a message agy would cut passed");
  check bool "text blocks of one prompt count together" true
    (match validate Runtime_acp_driver.Antigravity [ text max_bytes; text 1 ] with
     | Error (Runtime_acp_error.Message_over_client_limit _) -> true
     | Error _ | Ok () -> false);
  check bool "a driver with no measured cut sends the same message" true
    (Result.is_ok (validate Runtime_acp_driver.Kimi_code [ text (max_bytes + 1) ]));
  let over : Runtime_acp_driver.message_over_limit =
    { message_bytes = max_bytes + 1; max_bytes }
  in
  let err = Runtime_acp_error.Message_over_client_limit over in
  let core = Keeper_acp_runtime.For_testing.acp_error_to_core_error err in
  (match core with
   | Agent_core.Error.Api
       (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; _ }) -> ()
   | other -> fail ("expected Attempt_rejected, got " ^ Agent_core.Error.to_string other));
  check bool "the lane walk moves to the next candidate" true
    (Keeper_lane_walk.another_may_serve
       ~dispatch:Masc.Keeper_attempt_dispatch.Rejected_before_dispatch core);
  let attempt = Keeper_official_client_attempt.refused_before_dispatch core in
  check bool "local rejection has no write" true
    (attempt.dispatch = Keeper_attempt_dispatch.Rejected_before_dispatch);
  check bool "the route rotates for this binding's admission" true
    (Keeper_runtime_failure_route.route_of_error
       ~boundary:Keeper_runtime_failure_route.Agent_core_execution core
     = Keeper_runtime_failure_route.Rotate_now
         { rotate = Keeper_runtime_failure_route.Admission });
  check bool "no hard quota" false (Keeper_runtime_failure_route.core_error_is_hard_quota core);
  check bool "the claim is released before dispatch" true
    (Keeper_acp_runtime.For_testing.session_failure_of_acp_error err
     = Keeper_official_client_session_store.(Transient Pre_dispatch_failed))
;;

(* A fresh session's opening message under the host's message limit
   (Keeper_acp_start_fit). The simulated start carries a head (start context,
   goal, outbox), messages no cut removes, and history atoms oldest first;
   every message carried adds [framing] bytes around it, as the role labels
   and start encoding do. A budget keeps the newest atoms that fit. *)
module Start_fit = Keeper_acp_start_fit

type simulated_start =
  { head : int
  ; pinned : int
  ; framing : int
  ; atoms : int list
  }

let compose_start start ~kept =
  let carried = start.pinned + List.fold_left ( + ) 0 kept in
  ( kept
  , { Start_fit.message_bytes =
        start.head + carried + (start.framing * (1 + List.length kept))
    ; history_bytes = carried
    } )

(* The newest atoms up to the first that does not fit: the range a cut keeps
   is a suffix. *)
let newest_within start budget =
  let rec keep kept used = function
    | atom :: older when used + atom <= budget -> keep (atom :: kept) (used + atom) older
    | _ :: _ | [] -> kept
  in
  keep [] 0 (List.rev start.atoms)

let fit_start ?(within_calls = ref 0) ~max_bytes start =
  Start_fit.fit ~max_bytes
    ~compose_whole:(fun () -> Ok (compose_start start ~kept:start.atoms))
    ~compose_within:(fun ~history_budget ->
      incr within_calls;
      if start.pinned > history_budget
      then Error Start_fit.Budget_refused
      else
        Ok (compose_start start ~kept:(newest_within start (history_budget - start.pinned))))

let test_a_fresh_start_drops_the_oldest_history_until_its_message_fits () =
  let start = { head = 300; pinned = 100; framing = 20; atoms = List.init 40 (fun i -> 50 + i) } in
  let whole_bytes = (snd (compose_start start ~kept:start.atoms)).message_bytes in
  let within_calls = ref 0 in
  (match fit_start ~within_calls ~max_bytes:(whole_bytes + 1) start with
   | Ok kept -> check int "a message under the limit keeps every atom" 40 (List.length kept)
   | Error _ -> fail "a message under the limit was refused");
  check int "a message under the limit is composed once" 0 !within_calls;
  let max_bytes = whole_bytes / 2 in
  (match fit_start ~max_bytes start with
   | Ok kept ->
     let message_bytes = (snd (compose_start start ~kept)).message_bytes in
     check bool "the message fits the limit" true (message_bytes <= max_bytes);
     check bool "some history still rides" true (kept <> []);
     let dropped = List.length start.atoms - List.length kept in
     check (list int) "the atoms kept are the newest" kept
       (List.filteri (fun index _ -> index >= dropped) start.atoms)
   | Error _ -> fail "a start whose history can be dropped was refused");
  (* Only the head and what no cut removes: over the limit at every budget. *)
  let fixed_over = { start with head = 1_000 } in
  (match fit_start ~max_bytes:900 fixed_over with
   | Error (Start_fit.Over { message_bytes; max_bytes }) ->
     check int "the refusal names the limit" 900 max_bytes;
     check bool "and a message it composed over it" true (message_bytes > 900)
   | Error (Start_fit.Failed ()) -> fail "a message over the limit is not a compose failure"
   | Ok _ -> fail "a message over the limit without its history was sent")

let test_a_fresh_start_fit_ends_and_keeps_compose_failures () =
  (* A budget that drops nothing still falls each step, so the walk ends. *)
  let stuck = ref 0 in
  (match
     Start_fit.fit ~max_bytes:100
       ~compose_whole:(fun () -> Ok ((), { Start_fit.message_bytes = 150; history_bytes = 40 }))
       ~compose_within:(fun ~history_budget:_ ->
         incr stuck;
         Ok ((), { Start_fit.message_bytes = 150; history_bytes = 40 }))
   with
   | Error (Start_fit.Over { message_bytes; _ }) -> check int "the last message" 150 message_bytes
   | Error (Start_fit.Failed ()) | Ok () -> fail "a message that never shrinks must be refused");
  check bool "the walk ended" true (!stuck >= 1);
  (match
     Start_fit.fit ~max_bytes:100
       ~compose_whole:(fun () -> Error "whole")
       ~compose_within:(fun ~history_budget:_ -> fail "no budget after a failed compose")
   with
   | Error (Start_fit.Failed detail) -> check string "the compose failure" "whole" detail
   | Error (Start_fit.Over _) | Ok () -> fail "a compose failure must stay one");
  match
    Start_fit.fit ~max_bytes:100
      ~compose_whole:(fun () -> Ok ((), { Start_fit.message_bytes = 150; history_bytes = 80 }))
      ~compose_within:(fun ~history_budget:_ -> Error (Start_fit.Compose_failed "within"))
  with
  | Error (Start_fit.Failed detail) -> check string "a failure under a budget" "within" detail
  | Error (Start_fit.Over _) | Ok () -> fail "a compose failure under a budget must stay one"

let test_a_fresh_start_fits_when_framing_overshoot_exceeds_history () =
  let max_bytes = Runtime_acp_driver.antigravity_message_max_bytes in
  let atoms = List.init 25 (fun _ -> 4_000) in
  (* Framing overshoot makes message_bytes - max_bytes > history_bytes, so a
     single linear step jumps to 0 and would hit Budget_refused against the
     pinned compaction anchor instead of probing intermediate budgets. *)
  let start_pinned = { head = 50_000; pinned = 20_000; framing = 6_000; atoms } in
  let whole_pinned = snd (compose_start start_pinned ~kept:atoms) in
  check bool "framing overshoot exceeds carried history" true
    (whole_pinned.message_bytes - max_bytes > whole_pinned.history_bytes);
  (match fit_start ~max_bytes start_pinned with
   | Ok kept ->
     let message_bytes = (snd (compose_start start_pinned ~kept)).message_bytes in
     check bool "pinned start fits under limit" true (message_bytes <= max_bytes);
     check bool "pinned start preserves newest history" true (kept <> [])
   | Error _ -> fail "pinned start with intermediate fitting budget was refused");
  (* Initial midpoint falls below pinned (87_499 < 95_000), raising [low] on
     Budget_refused and bisecting upward to find a fitting range. *)
  let atoms_high_pin = List.init 20 (fun _ -> 4_000) in
  let start_high_pin =
    { head = 20_000; pinned = 95_000; framing = 9_000; atoms = atoms_high_pin }
  in
  let whole_high_pin = snd (compose_start start_high_pin ~kept:atoms_high_pin) in
  check bool "high-pin overshoot exceeds carried history" true
    (whole_high_pin.message_bytes - max_bytes > whole_high_pin.history_bytes);
  (match fit_start ~max_bytes start_high_pin with
   | Ok kept ->
     let message_bytes = (snd (compose_start start_high_pin ~kept)).message_bytes in
     check bool "high-pin start fits after Budget_refused" true (message_bytes <= max_bytes);
     check bool "high-pin start keeps newest atoms" true (kept <> [])
   | Error _ -> fail "high-pin start that fits above pinned floor was refused");
  (* Unpinned framing overshoot keeps newest history instead of dropping to 0. *)
  let start_unpinned = { head = 50_000; pinned = 0; framing = 6_000; atoms } in
  let whole_unpinned = snd (compose_start start_unpinned ~kept:atoms) in
  check bool "unpinned overshoot exceeds carried history" true
    (whole_unpinned.message_bytes - max_bytes > whole_unpinned.history_bytes);
  (match fit_start ~max_bytes start_unpinned with
   | Ok kept ->
     let message_bytes = (snd (compose_start start_unpinned ~kept)).message_bytes in
     check bool "unpinned start fits under limit" true (message_bytes <= max_bytes);
     check bool "unpinned start does not discard all history" true (kept <> [])
   | Error _ -> fail "unpinned start with fitting history was refused");
  (* Even the pinned anchor alone exceeds max_bytes: bracket search terminates with Over. *)
  let pinned_impossible =
    { head = 100_000; pinned = 95_000; framing = 9_000; atoms = atoms_high_pin }
  in
  match fit_start ~max_bytes pinned_impossible with
  | Error (Start_fit.Over { message_bytes; max_bytes = limit }) ->
    check int "over limit echoed" max_bytes limit;
    check bool "over message exceeds limit" true (message_bytes > max_bytes)
  | Error (Start_fit.Failed ()) -> fail "over-limit pinned start is not a compose failure"
  | Ok _ -> fail "start whose pinned anchor exceeds limit must be refused"

let test_antigravity_native_none_uses_managed_posture_guidance () =
  let require = function Ok value -> value | Error detail -> fail detail in
  let key = Prompt_names.keeper_antigravity_native_none in
  let default_notes =
    Keeper_acp_runtime.For_testing.native_posture_note
      ~driver:Runtime_acp_driver.Antigravity Runtime_native_tools.Native_none
    |> require
  in
  check bool "default managed prompt resolves non-empty" true
    (match default_notes with [ note ] -> String.trim note <> "" | [] | _ :: _ :: _ -> false);
  let previous = (Prompt_registry.resolve_prompt key).override_value in
  let note = "OPERATOR_ANTIGRAVITY_NATIVE_NONE" in
  Prompt_registry.set_override key note |> require;
  Fun.protect
    ~finally:(fun () ->
      match previous with
      | Some value -> Prompt_registry.set_override key value |> require
      | None -> Prompt_registry.clear_prompt_override key)
    (fun () ->
      check (list string) "Antigravity Native_none carries managed override" [ note ]
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_driver.Antigravity Runtime_native_tools.Native_none
         |> require);
      check (list string) "Antigravity Native_read carries none" []
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_driver.Antigravity Runtime_native_tools.Native_read
         |> require);
      check (list string) "Antigravity Native_full carries none" []
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_driver.Antigravity Runtime_native_tools.Native_full
         |> require);
      check (list string) "non-Antigravity Native_none carries none" []
        (Keeper_acp_runtime.For_testing.native_posture_note
           ~driver:Runtime_acp_driver.Kimi_code Runtime_native_tools.Native_none
         |> require))

let suites =
  [ ( "quota_and_vision"
    , [ test_case "ACP RPC quota/429/401/403/5xx classification, pool preservation & scopes" `Quick
            test_acp_rpc_error_classification_pool_preservation_and_scopes
      ; test_case "a host-recorded prompt failure is a provider error" `Quick
            test_host_recorded_failure_is_a_provider_error
      ; test_case "a line the host cannot read ends the call" `Quick
            test_a_line_the_host_cannot_read_ends_the_call
      ; test_case "an ACP error message stays in the server log, the row keeps its length" `Quick
            test_an_acp_error_message_stays_in_the_server_log
      ; test_case "ACP v1 image negotiation & pre-RPC validation" `Quick
            test_acp_v1_image_negotiation_and_validation
      ; test_case "a message agy would cut is refused before session/prompt" `Quick
            test_a_message_agy_would_cut_is_refused_before_prompt
      ; test_case "a fresh start drops the oldest history until its message fits" `Quick
            test_a_fresh_start_drops_the_oldest_history_until_its_message_fits
      ; test_case "a fresh start fit ends and keeps compose failures" `Quick
            test_a_fresh_start_fit_ends_and_keeps_compose_failures
      ; test_case "a fresh start fits when framing overshoot exceeds history" `Quick
            test_a_fresh_start_fits_when_framing_overshoot_exceeds_history
      ; test_case "Antigravity Native_none uses managed posture guidance" `Quick
            test_antigravity_native_none_uses_managed_posture_guidance
      ] )
  ; ( "mcp_bridge"
    , [ test_case "pinned tools advertised before turn_slot is bound" `Quick
            test_mcp_bridge_advertises_pinned_tools_before_turn_slot
      ; test_case "inactive turn_slot returns turn_closed for pinned tools" `Quick
            test_mcp_bridge_inactive_turn_slot_returns_turn_closed_for_pinned_tools
      ; test_case "hook-selected tools pin the session and bridge" `Quick
            test_hook_selected_surface_pins_the_session_and_bridge
      ; test_case "previous ACP tool surfaces on a cold resume" `Quick test_previous_acp_tool_surface
      ; test_case "a session made in another folder is not resumed" `Quick
            test_a_session_made_in_another_folder_is_not_resumed
      ] )
  ]
