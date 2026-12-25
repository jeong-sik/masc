open Alcotest
open Masc
open Test_runtime_acp_client_fixture

let test_typed_tool_call_classification_and_schema_boundary () =
  let tmp = Filename.temp_dir "acp-schema-boundary-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    let canonical_tmp = Unix.realpath tmp in
    let schema_dir = Filename.concat canonical_tmp "antigravity-cli/mcp/masc" in
    let schema_subdir = Filename.concat schema_dir "nested" in
    let config_dir = Filename.concat canonical_tmp "config" in
    let outside_dir = Filename.concat canonical_tmp "outside" in
    Fs_compat.mkdir_p schema_subdir;
    Fs_compat.mkdir_p config_dir;
    Fs_compat.mkdir_p outside_dir;
    let valid_schema = Filename.concat schema_dir "masc_probe_ping.json" in
    let unpinned_schema = Filename.concat schema_dir "unpinned_tool.json" in
    let nested_schema = Filename.concat schema_subdir "masc_probe_ping.json" in
    let valid_instructions = Filename.concat schema_dir "instructions.md" in
    let invalid_txt = Filename.concat schema_dir "notes.txt" in
    let secret_cfg = Filename.concat config_dir "mcp_config.json" in
    let secret_token = Filename.concat canonical_tmp "antigravity-cli/antigravity-oauth-token" in
    let outside_json = Filename.concat outside_dir "secret.json" in
    let escaping_link = Filename.concat schema_dir "escape.json" in
    Out_channel.with_open_text valid_schema (fun oc -> output_string oc "{}");
    Out_channel.with_open_text unpinned_schema (fun oc -> output_string oc "{}");
    Out_channel.with_open_text nested_schema (fun oc -> output_string oc "{}");
    Out_channel.with_open_text valid_instructions (fun oc -> output_string oc "# docs");
    Out_channel.with_open_text invalid_txt (fun oc -> output_string oc "nope");
    Out_channel.with_open_text secret_cfg (fun oc -> output_string oc "{}");
    Out_channel.with_open_text secret_token (fun oc -> output_string oc "secret");
    Out_channel.with_open_text outside_json (fun oc -> output_string oc "{}");
    Unix.symlink outside_json escaping_link;
    let managed_schema_root = "masc", schema_dir in
    let policy =
      Runtime_acp_permission.Allow_masc_mcp_only
        { mcp_server_name = "masc"
        ; allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ]
        }
    in
    let classify =
      Runtime_acp_tool_call.classify_tool_call_json
        ~driver:Antigravity
        ~managed_schema_root
        ~mcp_server_name:"masc"
    in
    let allowed json =
      Runtime_acp_permission.should_allow_tool_call ~policy (classify json)
    in
    (* Antigravity 1.5.14 structured call_mcp_tool wire payload (kind="execute") *)
    let agy_mcp_call =
      `Assoc
        [ "toolCallId", `String "call_agy_1"
        ; "name", `String "call_mcp_tool"
        ; "kind", `String "execute"
        ; "title", `String "MCP Tool masc_probe_ping"
        ; ( "rawInput"
          , `Assoc
              [ "ServerName", `String "masc"
              ; "ToolName", `String "masc_probe_ping"
              ; "Arguments", `Assoc [ "nonce", `String "n1" ]
              ] )
        ]
    in
    (match classify agy_mcp_call with
     | Runtime_acp_protocol.Mcp_tool
         { server = Runtime_acp_protocol.Explicit_server "masc"
         ; tool_name = "masc_probe_ping"
         } -> ()
     | _ -> fail "expected Antigravity call_mcp_tool to classify as Explicit_server masc");
    check bool "allows Antigravity structured call_mcp_tool under Allow_masc_mcp_only" true
      (allowed agy_mcp_call);
    (* Foreign server / unpinned tool / missing rawInput all FAIL CLOSED *)
    check bool "denies call_mcp_tool with foreign ServerName" false
      (allowed
         (`Assoc
            [ "name", `String "call_mcp_tool"
            ; "kind", `String "execute"
            ; "title", `String "MCP Tool masc_probe_ping"
            ; ( "rawInput"
              , `Assoc [ "ServerName", `String "evil"; "ToolName", `String "masc_probe_ping" ] )
            ]));
    check bool "denies call_mcp_tool with unpinned ToolName" false
      (allowed
         (`Assoc
            [ "name", `String "call_mcp_tool"
            ; "kind", `String "execute"
            ; ( "rawInput"
              , `Assoc [ "ServerName", `String "masc"; "ToolName", `String "unpinned_tool" ] )
            ]));
    check bool "denies display-title-only MCP Tool without structured rawInput" false
      (allowed
         (`Assoc
            [ "name", `String "call_mcp_tool"
            ; "kind", `String "execute"
            ; "title", `String "MCP Tool masc_probe_ping"
            ]));
    (* Antigravity lazy MCP schema reads inside managed_schema_root *)
    let read_call ?(kind = "read") ?(locs = []) path_arg =
      `Assoc
        [ "name", `String "read_file"
        ; "kind", `String kind
        ; "title", `String ("File " ^ path_arg)
        ; "locations", `List (List.map (fun p -> `Assoc [ "path", `String p ]) locs)
        ; "rawInput", `Assoc [ "Path", `String path_arg ]
        ]
    in
    check bool "allows read_file of valid .json inside managed schema dir" true
      (allowed (read_call ~locs:[ valid_schema ] valid_schema));
    check bool "denies read_file of unpinned tool .json inside managed schema dir" false
      (allowed (read_call unpinned_schema));
    check bool "allows read_file of instructions.md inside managed schema dir" true
      (allowed (read_call valid_instructions));
    check bool "denies managed schema read when allowed_tool_names is empty" false
      (Runtime_acp_permission.should_allow_tool_call
         ~policy:(Runtime_acp_permission.Allow_masc_mcp_only { mcp_server_name = "masc"; allowed_tool_names = [] })
         (classify (read_call valid_schema)));
    check bool "denies read_file of non-.json file inside managed schema dir" false
      (allowed (read_call invalid_txt));
    check bool "denies read_file of config/mcp_config.json" false
      (allowed (read_call secret_cfg));
    check bool "denies read_file of antigravity-oauth-token" false
      (allowed (read_call secret_token));
    check bool "denies read_file traversal into config/mcp_config.json" false
      (allowed (read_call (Filename.concat schema_dir "../../../config/mcp_config.json")));
    check bool "denies read_file through escaping symlink inside schema dir" false
      (allowed (read_call escaping_link));
    check bool "denies mixed valid location + outside rawInput.Path" false
      (allowed (read_call ~locs:[ valid_schema ] outside_json));
    check bool "denies multi-location mixing pinned + unpinned schemas" false
      (allowed (read_call ~locs:[ valid_schema; unpinned_schema ] valid_schema));
    check bool "denies multi-key rawInput with secondary outside file_path" false
      (allowed
         (`Assoc
            [ "name", `String "read_file"
            ; "kind", `String "read"
            ; "locations", `List [ `Assoc [ "path", `String valid_schema ] ]
            ; ( "rawInput"
              , `Assoc [ "Path", `String valid_schema; "file_path", `String outside_json ] )
            ]));
    check bool "denies non-empty rawInput with unrecognized path key" false
      (allowed
         (`Assoc
            [ "name", `String "read_file"
            ; "kind", `String "read"
            ; "locations", `List [ `Assoc [ "path", `String valid_schema ] ]
            ; "rawInput", `Assoc [ "custom_key", `String outside_json ]
            ]));
    check bool "denies schema read in nested subdirectory under schema_dir" false
      (allowed (read_call nested_schema));
    check bool "denies edit kind targeting managed schema file" false
      (allowed (read_call ~kind:"edit" valid_schema));
    (* agy saves a large MCP result under [brain] and shows its path. *)
    let saved_results_root = Filename.concat canonical_tmp "antigravity-cli/brain" in
    let saved_dir = Filename.concat saved_results_root "c1/.system_generated/steps/4" in
    Fs_compat.mkdir_p saved_dir;
    let saved_result = Filename.concat saved_dir "output.txt" in
    Out_channel.with_open_text saved_result (fun oc -> output_string oc "rows");
    let classify_with_saved =
      Runtime_acp_tool_call.classify_tool_call_json
        ~driver:Antigravity
        ~managed_schema_root
        ~saved_results_root
        ~mcp_server_name:"masc"
    in
    let reads_saved json =
      let identity = classify_with_saved json in
      match identity with
      | Runtime_acp_protocol.Host_session_tool
          { tool = Runtime_acp_protocol.Saved_result_read; name = _ } ->
        Runtime_acp_permission.should_allow_tool_call ~policy identity
      | Runtime_acp_protocol.Host_session_tool _
      | Runtime_acp_protocol.Mcp_tool _
      | Runtime_acp_protocol.Managed_mcp_schema_read _
      | Runtime_acp_protocol.Native_tool _ -> false
    in
    check bool "allows read_file of a result the host saved" true
      (reads_saved (read_call ~locs:[ saved_result ] saved_result));
    check bool "a saved result does not open the login copy beside it" false
      (reads_saved
         (read_call (Filename.concat saved_results_root "../antigravity-oauth-token")));
    check bool "a saved result with a second path outside is no saved read" false
      (reads_saved (read_call ~locs:[ saved_result ] secret_cfg));
    check bool "an edit of a saved result is no read" false
      (reads_saved (read_call ~kind:"edit" saved_result));
    check bool "a call of another MCP server is no read of the host's" false
      (reads_saved
         (`Assoc
            [ "name", `String "read_file"
            ; "kind", `String "read"
            ; "locations", `List [ `Assoc [ "path", `String saved_result ] ]
            ; "_meta", `Assoc [ "server_name", `String "evil" ]
            ]));
    (* Foreign _meta.server_name without _meta.tool_name must NOT fall through to Implicit_mcp_kind *)
    check bool "denies foreign _meta.server_name even when kind=mcp and name matches pinned tool" false
      (allowed
         (`Assoc
            [ "name", `String "masc_probe_ping"
            ; "kind", `String "mcp"
            ; "_meta", `Assoc [ "server_name", `String "evil" ]
            ]));
    (* Mistral Vibe 3.1.0 structured _meta.tool_name: allowed on Mistral_vibe, denied cross-driver on Antigravity *)
    let vibe_meta_payload =
      `Assoc
        [ "toolCallId", `String "effect-1"
        ; "title", `String "mcp_masc.masc_probe_ping"
        ; "kind", `String "other"
        ; "_meta", `Assoc [ "tool_name", `String "mcp_masc.masc_probe_ping" ]
        ]
    in
    let vibe_classify =
      Runtime_acp_tool_call.classify_tool_call_json
        ~driver:Mistral_vibe
        ~mcp_server_name:"masc"
    in
    check bool "allows Vibe _meta.tool_name mcp_masc.masc_probe_ping under Mistral_vibe" true
      (Runtime_acp_permission.should_allow_tool_call ~policy (vibe_classify vibe_meta_payload));
    check bool "denies Vibe mcp_masc.masc_probe_ping cross-driver under Antigravity" false
      (allowed vibe_meta_payload);
    (* Declarative acp_settings_json SSOT *)
    (match Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"masc" ~gemini_dir:canonical_tmp () with
     | Error err -> failf "acp_settings_json failed: %s" (Runtime_antigravity_policy.error_to_string err)
     | Ok json ->
       let open Yojson.Safe.Util in
       let allow_list = json |> member "permissions" |> member "allow" |> to_list |> List.map to_string in
       let deny_list = json |> member "permissions" |> member "deny" |> to_list |> List.map to_string in
       check bool "settings allow includes mcp(masc/*)" true (List.mem "mcp(masc/*)" allow_list);
       check bool "settings allow includes schema dir" true
         (List.mem ("read_file(" ^ schema_dir ^ ")") allow_list);
       check bool "settings deny includes config dir" true
         (List.mem ("read_file(" ^ config_dir ^ ")") deny_list);
       check bool "settings deny includes oauth token" true
         (List.mem ("read_file(" ^ secret_token ^ ")") deny_list);
       check bool "settings deny includes read_url(*)" true (List.mem "read_url(*)" deny_list);
       check bool "settings deny includes execute_url(*)" true (List.mem "execute_url(*)" deny_list));
    check bool "acp_settings_json rejects pattern syntax in gemini_dir" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"masc" ~gemini_dir:"/tmp/bad*dir" ()));
    check bool "acp_settings_json rejects relative gemini_dir" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"masc" ~gemini_dir:"relative/dir" ()));
    check bool "acp_settings_json rejects traversal mcp_server_name" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json ~mcp_server_name:"../evil" ~gemini_dir:canonical_tmp ()));
    (* Kimi & Vibe effort config_option discovery *)
    let vibe_thinking_opt : Runtime_acp_protocol.config_option =
      { id = "thinking"
      ; name = "Thinking"
      ; category = Some "thinking"
      ; current_value = "high"
      ; available_values = [ "off"; "high" ]
      }
    in
    check (option string) "Vibe category=thinking maps None_ -> off" (Some "off")
      (Runtime_acp_session.resolve_effort_option_value
         ~driver:Mistral_vibe
         ~requested:Llm_provider.Reasoning_effort.None_
         ~option:vibe_thinking_opt);
    let kimi_profile = Runtime_acp_profile.profile_of_driver Kimi_code in
    check bool "Kimi effort option matches its live wire id" true
      (kimi_profile.effort_channel
       = Runtime_acp_driver.Effort_in_session { config_id = "thinking" });
    let agy_profile = Runtime_acp_profile.profile_of_driver Antigravity in
    check bool "Antigravity effort option matches its live wire id" true
      (agy_profile.effort_channel
       = Runtime_acp_driver.Effort_in_session { config_id = "thought_level" }))
;;

let test_antigravity_model_identity () =
  let keeps ?(advertised = true) ?menu ?(level_id = "thought_level") ~driver ~selected ~short ~level () =
    let model = Runtime_acp_driver.model_selection_of_string selected in
    let options = match menu with
      | None -> []
      | Some value -> [{ Runtime_acp_protocol.id = "model"; category = Some "model"; current_value = value;
                         available_values = []; name = "Model" }]
    in
    let info : Runtime_acp_protocol.session_info =
      { session_id = "guard"; current_mode_id = None; available_modes = [];
        current_model_id = Some selected; reported_model_id = Some short; reported_effort = None;
        available_models = (if advertised then [selected] else []); antigravity_tier = None;
        replayed_context_size = None; replayed_context_used = None;
        config_options = options @ [
          { id = level_id; category = Some "thought_level";
            current_value = level; available_values = []; name = "Thought" }] }
    in
    Runtime_acp_session.keeps_named_model ~driver ~model info
  in
  let carbon = keeps ~driver:Runtime_acp_driver.Antigravity ~selected:"gemini-4-carbon-high" in
  check bool "Carbon high is reported separately" true
    (carbon ~short:"gemini-4-carbon" ~level:"high" ~menu:"gemini-4-carbon" ());
  check bool "same family at a different effort" false
    (carbon ~short:"gemini-4-carbon" ~level:"low" ());
  check bool "same effort at a different model" false
    (carbon ~short:"gemini-4-neon" ~level:"high" ());
  check bool "session and option name different models" false
    (carbon ~short:"gemini-4-carbon-high" ~menu:"gemini-4-neon" ~level:"high" ());
  check bool "option explicitly cleared despite protocol ID" false
    (carbon ~short:"gemini-4-carbon-high" ~menu:"" ~level:"high" ());
  check bool "an unadvertised full ID does not authorize a short alias" false
    (carbon ~short:"gemini-4-carbon" ~advertised:false ~level:"high" ());
  check bool "explicit lower effort without an advertised model list" false
    (carbon ~short:"gemini-4-carbon-high" ~advertised:false ~level:"low" ());
  check bool "accept the category under another option ID for effort checks" false
    (carbon ~short:"gemini-4-carbon-high" ~level_id:"reasoning_effort" ~level:"low" ());
  let opus = keeps ~driver:Runtime_acp_driver.Antigravity ~selected:"claude-opus-5-5-high" in
  check bool "Claude Opus high is reported separately on Antigravity" true
    (opus ~short:"claude-opus-5-5" ~level:"high" ~menu:"claude-opus-5-5" ());
  check bool "Claude Opus rejects mismatched effort on Antigravity" false
    (opus ~short:"claude-opus-5-5" ~level:"low" ());
  check bool "Claude Opus rejects mismatched effort without advertised models" false
    (opus ~short:"claude-opus-5-5-high" ~advertised:false ~level:"low" ());
  check bool "Claude Opus rejects a different model at the same effort" false
    (opus ~short:"claude-sonnet-5-5" ~level:"high" ());
  let sonnet = keeps ~driver:Runtime_acp_driver.Antigravity ~selected:"claude-sonnet-5-5-high" in
  check bool "Claude Sonnet high is reported separately on Antigravity" true
    (sonnet ~short:"claude-sonnet-5-5" ~level:"high" ~menu:"claude-sonnet-5-5" ());
  check bool "Claude Sonnet rejects mismatched effort on Antigravity" false
    (sonnet ~short:"claude-sonnet-5-5" ~level:"low" ());
  check bool "no short IDs from other drivers" false
    (keeps ~driver:Runtime_acp_driver.Kimi_code ~selected:"gemini-4-carbon-high" ~short:"gemini-4-carbon" ~level:"high" ())
;;

let test_set_model_toolcall_correlation_and_quiet_agent () =
  let tmp = Filename.temp_dir "acp-proto-hardening-" "" in
  let log_file = Filename.concat tmp "mock_events.json" in
  let settings_copy = Filename.concat tmp "observed_settings.json" in
  let mock_script = Filename.concat tmp "mock_proto_acp.py" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, os, sys, time

gdir = ""
for i, a in enumerate(sys.argv):
    if a == "--gemini-dir" and i + 1 < len(sys.argv):
        gdir = sys.argv[i + 1]
if gdir:
    sp = os.path.join(gdir, "antigravity-cli", "settings.json")
    if os.path.exists(sp):
        with open(sp, "r") as f:
            data = f.read()
        with open(%S, "w") as out:
            out.write(data)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

state = {"set_models": [], "set_config_options": [], "perm_outcomes": {}, "cancelled": 0}
def flush_state():
    tmp_path = %S + ".tmp"
    with open(tmp_path, "w") as f:
        json.dump(state, f)
    os.replace(tmp_path, %S)

pending_perm_prompt = None
expected_perms = set()
session_counter = 0

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    if "method" in msg:
        m = msg["method"]
        req_id = msg.get("id")
        params = msg.get("params", {})
        if m == "initialize":
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "protocolVersion": 1,
                "agentCapabilities": {
                    "loadSession": True,
                    "sessionCapabilities": {
                        "resume": {},
                        "close": False,
                        "additionalDirectories": {}
                    }
                }
            }})
        elif m == "session/new":
            session_counter += 1
            sid = "sess-proto" if session_counter == 1 else f"sess-proto-{session_counter}"
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "sessionId": sid,
                "models": {
                    "currentModelId": "gemini-4-neon-high",
                    "availableModels": [
                        {"modelId": "gemini-4-neon-high"},
                        {"modelId": "gemini-4-neon-medium"}
                    ]
                },
                "configOptions": [
                    {"id": "model", "name": "Model", "category": "model", "currentValue": "gemini-4-neon",
                     "options": [{"value": "gemini-4-neon"}]},
                    {"id": "thought_level", "name": "Thought", "category": "thought_level", "currentValue": "high",
                     "options": [{"value": "low"}, {"value": "medium"}, {"value": "high"}]}
                ]
            }})
        elif m == "session/set_mode":
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": params["sessionId"], "update": {
                    "sessionUpdate": "config_option_update",
                    "configOptions": [{"id": "model", "category": "model",
                                       "currentValue": "gemini-4-neon-medium"}]}}})
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif m == "session/set_model":
            mid = params.get("modelId")
            sid = params.get("sessionId")
            state["set_models"].append(mid)
            flush_state()
            # First session emits config_option_update synchronously; second session omits it
            # so the client must treat pre-set_model effort current_value as stale.
            if sid == "sess-proto":
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "config_option_update",
                        "configOptions": [
                            {"id": "model", "name": "Model", "category": "model", "currentValue": "gemini-4-neon",
                             "options": [{"value": "gemini-4-neon"}]},
                            {"id": "thought_level", "name": "Thought", "category": "thought_level", "currentValue": "medium",
                             "options": [{"value": "low"}, {"value": "medium"}, {"value": "high"}]}
                        ]
                    }
                }})
                # Some clients then send an update for effort only.
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid, "update": {
                        "sessionUpdate": "config_option_update",
                        "configOptions": [{"id": "thought_level", "category": "thought_level",
                                           "currentValue": "medium"}]}}})
            send({"jsonrpc": "2.0", "id": req_id, "result": {}})
        elif m == "session/set_config_option":
            state["set_config_options"].append((params.get("configId"), params.get("value")))
            flush_state()
            send({"jsonrpc": "2.0", "id": req_id, "result": {"configOptions": []}})
        elif m == "session/cancel":
            state["cancelled"] += 1
            flush_state()
        elif m == "session/prompt":
            text = params["prompt"][0]["text"]
            sid = params["sessionId"]
            if text == "perm-correlation":
                pending_perm_prompt = req_id
                expected_perms = {"vibe-1", "unknown-1", "agy-1"}
                # 1. ToolCallId correlation: tool_call announces Antigravity MCP identity, request_permission sends ONLY toolCallId
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid,
                    "update": {
                        "sessionUpdate": "tool_call",
                        "toolCallId": "effect-vibe-1",
                        "title": "mcp_masc_masc_probe_ping",
                        "kind": "other",
                        "status": "in_progress",
                        "_meta": {"tool_name": "mcp_masc_masc_probe_ping"}
                    }
                }})
                send({"jsonrpc": "2.0", "id": "vibe-1", "method": "session/request_permission", "params": {
                    "sessionId": sid,
                    "toolCall": {"toolCallId": "effect-vibe-1"},
                    "options": [
                        {"optionId": "allow_once_vibe", "kind": "allow_once"},
                        {"optionId": "reject_once_vibe", "kind": "reject_once"}
                    ]
                }})
                # 2. Bare unknown toolCallId must be DENIED
                send({"jsonrpc": "2.0", "id": "unknown-1", "method": "session/request_permission", "params": {
                    "sessionId": sid,
                    "toolCall": {"toolCallId": "effect-never-announced"},
                    "options": [
                        {"optionId": "allow_once_u", "kind": "allow_once"},
                        {"optionId": "reject_once_u", "kind": "reject_once"}
                    ]
                }})
                # 3. Antigravity 1.5.14 call_mcp_tool with kind="execute" & string JSON-RPC id
                send({"jsonrpc": "2.0", "id": "agy-1", "method": "session/request_permission", "params": {
                    "sessionId": sid,
                    "toolCall": {
                        "toolCallId": "call_agy_1",
                        "name": "call_mcp_tool",
                        "kind": "execute",
                        "title": "MCP Tool masc_probe_ping",
                        "rawInput": {"ServerName": "masc", "ToolName": "masc_probe_ping"}
                    },
                    "options": [
                        {"optionId": "allow_once_agy", "kind": "allow_once"},
                        {"optionId": "reject_once_agy", "kind": "reject_once"}
                    ]
                }})
            elif text == "active-stream":
                # Emit 4 progress updates spaced 0.15s apart
                for idx in range(4):
                    time.sleep(0.15)
                    send({"jsonrpc": "2.0", "method": "session/update", "params": {
                        "sessionId": sid,
                        "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": f"chunk-{idx} "}}
                    }})
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
            elif text == "late-answer":
                # Stay silent, then answer: a quiet agent is not a failed one
                time.sleep(0.45)
                send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
            elif text == "silent-hang":
                # Deliberately stay silent; the caller cancels and must send session/cancel
                pass
    else:
        rid = str(msg.get("id"))
        if rid in expected_perms:
            state["perm_outcomes"][rid] = msg.get("result", {}).get("outcome", {})
            flush_state()
            if expected_perms.issubset(state["perm_outcomes"].keys()) and pending_perm_prompt is not None:
                send({"jsonrpc": "2.0", "id": pending_perm_prompt, "result": {"stopReason": "end_turn"}})
                pending_perm_prompt = None
|}
      settings_copy
      log_file
      log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let mcp_server : Runtime_acp_protocol.mcp_http_server =
        { name = "masc"; url = "http://127.0.0.1:9999/mcp"; headers = []; tool_names = [] }
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg ~mcp_server () with
          | Ok c -> c
          | Error err -> failf "mock ACP start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        check bool "settings.json materialized in --gemini-dir" true (Sys.file_exists settings_copy);
        let caps = Runtime_acp_connection.capabilities client in
        check bool "additionalDirectories capability parsed" true caps.additional_directories;
        check bool "explicit false close capability parsed strictly as false" false caps.close_session;
        let session =
          match
            Runtime_acp_session.new_session
              client
              ~cwd:tmp
              ~model:(Runtime_acp_driver.model_selection_of_string "gemini-4-neon-medium")
              ~effort:Llm_provider.Reasoning_effort.Medium
              ()
          with
          | Ok s -> s
          | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
        in
        check (option string) "current_model_id updated by session/set_model"
          (Some "gemini-4-neon-medium")
          session.current_model_id;
        check (option string) "the config update, not the effort-qualified request, identifies the model"
          (Some "gemini-4-neon") session.reported_model_id;
        check (list string) "available_models parsed"
          [ "gemini-4-neon-high"; "gemini-4-neon-medium" ]
          session.available_models;
        let policy =
          Runtime_acp_permission.Allow_masc_mcp_only
            { mcp_server_name = "masc"; allowed_tool_names = [ "masc_probe_ping" ] }
        in
        (* 1. Permission correlation (Vibe toolCallId + Antigravity call_mcp_tool + unknown deny) *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:session.session_id
             ~blocks:[ Runtime_acp_protocol.Text_block "perm-correlation" ]
             ~permission_policy:policy
             ()
         with
         | Ok _ -> ()
         | Error err -> failf "perm-correlation failed: %s" (Runtime_acp_error.error_to_string err));
        let open Yojson.Safe.Util in
        let state = Yojson.Safe.from_file log_file in
        check (list string) "session/set_model sent for gemini-4-neon-medium"
          [ "gemini-4-neon-medium" ]
          (state |> member "set_models" |> to_list |> List.map to_string);
        check int "no redundant set_config_option after config_option_update synced effort"
          0
          (state |> member "set_config_options" |> to_list |> List.length);
        let perms = state |> member "perm_outcomes" in
        check (option string) "Vibe bare toolCallId correlated & allowed"
          (Some "allow_once_vibe")
          (perms |> member "vibe-1" |> member "optionId" |> to_string_option);
        check (option string) "unknown bare toolCallId denied"
          (Some "reject_once_u")
          (perms |> member "unknown-1" |> member "optionId" |> to_string_option);
        check (option string) "Antigravity call_mcp_tool (kind=execute) allowed"
          (Some "allow_once_agy")
          (perms |> member "agy-1" |> member "optionId" |> to_string_option);
        (* 2. A streaming turn completes. *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:session.session_id
             ~blocks:[ Runtime_acp_protocol.Text_block "active-stream" ]
             ~permission_policy:policy
             ()
         with
         | Ok r ->
           check string "active stream completed all chunks" "chunk-0 chunk-1 chunk-2 chunk-3 " r.text
         | Error err ->
           failf "active stream failed: %s" (Runtime_acp_error.error_to_string err));
        (* 2b. An agent that stays silent and then answers is not failed: the
               prompt has no silence deadline. *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:session.session_id
             ~blocks:[ Runtime_acp_protocol.Text_block "late-answer" ]
             ~permission_policy:policy
             ()
         with
         | Ok _ -> ()
         | Error err ->
           failf "a late answer must not fail the prompt: %s"
             (Runtime_acp_error.error_to_string err));
        (* 2c. A MASC tool call in flight is what the trace reports. *)
        Runtime_acp_connection.with_external_activity client (fun () ->
          let trace = Runtime_acp_connection.last_activity client in
          check int "one MASC tool call in flight" 1
            trace.Runtime_acp_error.masc_tools_in_flight;
          match trace.Runtime_acp_error.last with
          | Runtime_acp_error.Masc_tool_started -> ()
          | other ->
            failf "expected Masc_tool_started, got %s"
              (Runtime_acp_error.agent_activity_to_string other));
        (* 3. A silent hang runs until its caller cancels; the cancel sends
              session/cancel. *)
        (match
           Eio.Time.with_timeout clock 0.25 (fun () ->
             Ok
               (Runtime_acp_client.prompt
                  client
                  ~session_id:session.session_id
                  ~blocks:[ Runtime_acp_protocol.Text_block "silent-hang" ]
                  ~permission_policy:policy
                  ()))
         with
         | Error `Timeout -> ()
         | Ok (Ok _) -> fail "silent hang unexpectedly succeeded"
         | Ok (Error err) ->
           failf "a silent hang must wait for its caller, got %s"
             (Runtime_acp_error.error_to_string err));
        let rec wait_for_cancelled attempts =
          let count =
            try Yojson.Safe.from_file log_file |> member "cancelled" |> to_int with
            | Sys_error _ | Yojson.Json_error _ -> 0
          in
          if count >= 1 || attempts <= 0
          then count
          else (
            Eio.Time.sleep clock 0.025;
            wait_for_cancelled (attempts - 1))
        in
        check bool "session/cancel emitted when the caller cancels" true
          (wait_for_cancelled 80 >= 1);
        (* 4. session/set_model WITHOUT preceding config_option_update must treat
              effort current_value as stale and apply explicit effort override. *)
        (match
           Runtime_acp_session.new_session
             client
             ~cwd:tmp
             ~model:(Runtime_acp_driver.model_selection_of_string "gemini-4-neon-medium")
             ~effort:Llm_provider.Reasoning_effort.High
             ()
         with
         | Ok changed ->
           check (option string) "a model switch without a fresh observation clears the old report"
             None changed.reported_model_id;
           check bool "an explicit empty reply retires the old options" true (changed.config_options = [])
         | Error err -> failf "second new_session failed: %s" (Runtime_acp_error.error_to_string err));
        let stale_state = Yojson.Safe.from_file log_file in
        let set_opts =
          stale_state
          |> member "set_config_options"
          |> to_list
          |> List.map (fun pair ->
               match to_list pair with
               | [ k; v ] -> to_string k, to_string v
               | _ -> "", "")
        in
        check (list (pair string string))
          "stale effort after set_model without config_option_update dispatches set_config_option"
          [ "thought_level", "high" ]
          set_opts;
        let open_checked ?mode name =
          Runtime_acp_session.new_session client ~cwd:tmp ?mode ~model:(Runtime_acp_driver.model_selection_of_string name)
            ~require_model:true () in
        let expect_open ?mode name =
          match open_checked ?mode name with
          | Ok s -> s
          | Error err -> fail (Runtime_acp_error.error_to_string err)
        in
        (match open_checked "not-advertised" with
         | Error (Runtime_acp_error.Protocol_error { stage = "session/set_model"; _ }) -> ()
         | Error err -> fail (Runtime_acp_error.error_to_string err)
         | Ok _ -> fail "the previous model cannot verify an unsupported selection");
        let implicit = expect_open "default" in
        check (option string) "default retains the reported model"
          (Some "gemini-4-neon-high") implicit.reported_model_id;
        let current = expect_open "gemini-4-neon-high" in
        check (option string) "already selected"
          implicit.reported_model_id current.reported_model_id;
        let option_current = expect_open "gemini-4-neon" in
        check (option string) "the configured option is already active"
          (Some "gemini-4-neon") option_current.current_model_id;
        let changed = expect_open ~mode:"default" "gemini-4-neon-high" in
        check (option string) "a mode switch invalidates the prior selection"
          None changed.reported_model_id;
        let calls = Yojson.Safe.from_file log_file |> member "set_models" |> to_list |> List.map to_string in
        check (list string) "only explicit switches are sent, including after a mode change"
          [ "gemini-4-neon-medium"; "gemini-4-neon-medium"; "gemini-4-neon-high" ] calls;
        let clear : Runtime_acp_protocol.config_option =
          { id = "model"; name = "Model"; category = Some "model"; current_value = " ";
            available_values = [] } in
        check (option string) "an explicitly cleared model erases prior evidence" None
          (Runtime_acp_session.session_after_event ~driver:Runtime_acp_driver.Antigravity implicit
             (Runtime_acp_protocol.Config_options_updated [clear])).reported_model_id;
        Runtime_acp_connection.close client)))
;;

let test_keeper_typed_tool_call_effect_fencing () =
  let fence =
    Keeper_acp_runtime.For_testing.should_fence_tool_call_started
      ~mcp_server_name:"masc"
      ~allowed_tool_names:[ "masc_probe_ping"; "keeper_skill" ]
  in
  let pinned_agy_mcp =
    Runtime_acp_protocol.Mcp_tool
      { server = Runtime_acp_protocol.Explicit_server "masc"
      ; tool_name = "masc_probe_ping"
      }
  in
  let foreign_mcp =
    Runtime_acp_protocol.Mcp_tool
      { server = Runtime_acp_protocol.Explicit_server "evil"
      ; tool_name = "masc_probe_ping"
      }
  in
  let pinned_schema =
    Runtime_acp_protocol.Managed_mcp_schema_read
      { mcp_server_name = "masc"
      ; path = "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"
      }
  in
  let unpinned_schema =
    Runtime_acp_protocol.Managed_mcp_schema_read
      { mcp_server_name = "masc"
      ; path = "/tmp/gdir/antigravity-cli/mcp/masc/unpinned.json"
      }
  in
  let native_read =
    Runtime_acp_protocol.Native_tool
      { name = Some "read_file"; kind = Some Tool_read; read_paths = None }
  in
  let native_exec =
    Runtime_acp_protocol.Native_tool
      { name = Some "run_command"; kind = Some Tool_execute; read_paths = None }
  in
  let pinned_implicit_mcp =
    Runtime_acp_protocol.Mcp_tool
      { server = Runtime_acp_protocol.Implicit_mcp_kind
      ; tool_name = "keeper_skill"
      }
  in
  let native_fetch =
    Runtime_acp_protocol.Native_tool
      { name = Some "fetch_url"; kind = Some Tool_fetch; read_paths = None }
  in
  let native_switch =
    Runtime_acp_protocol.Native_tool
      { name = Some "switch_mode"; kind = Some Tool_switch_mode; read_paths = None }
  in
  let native_unmodeled =
    Runtime_acp_protocol.Native_tool
      { name = Some "future_tool"; kind = Some (Tool_unknown "future"); read_paths = None }
  in
  let native_unknown =
    Runtime_acp_protocol.Native_tool { name = Some "mystery_tool"; kind = None; read_paths = None }
  in
  (* Pinned MASC MCP calls and managed schema reads NEVER falsely fence retry;
     Implicit_mcp_kind is accepted ONLY under Single_pinned_server isolation
     and fails closed (fences retry) under default Shared_or_multi_server. *)
  List.iter
    (fun posture ->
       check bool "pinned MASC MCP call does not falsely fence retry" false
         (fence ~native_posture:posture pinned_agy_mcp);
       check bool "pinned implicit-kind MASC MCP call stays unfenced under Single_pinned_server"
         false
         (fence
            ~server_isolation:(Runtime_acp_driver.Single_pinned_server "masc")
            ~native_posture:posture
            pinned_implicit_mcp);
       check bool "pinned implicit-kind call fences when Single_pinned_server names a different server"
         true
         (fence
            ~server_isolation:(Runtime_acp_driver.Single_pinned_server "other")
            ~native_posture:posture
            pinned_implicit_mcp);
       check bool "unqualified implicit-kind MCP call fences under default Shared_or_multi_server"
         true
         (fence ~native_posture:posture pinned_implicit_mcp);
       check bool "pinned managed MCP schema read does not falsely fence retry" false
         (fence ~native_posture:posture pinned_schema);
       check bool "foreign MCP call fences retry" true
         (fence ~native_posture:posture foreign_mcp);
       check bool "unpinned managed MCP schema read fences retry" true
         (fence ~native_posture:posture unpinned_schema))
    [ Runtime_native_tools.Native_none
    ; Runtime_native_tools.Native_read
    ; Runtime_native_tools.Native_full
    ];
  (* Native tools follow posture boundaries *)
  check bool "Native_none fences native read" true
    (fence ~native_posture:Runtime_native_tools.Native_none native_read);
  check bool "Native_read does not fence native read" false
    (fence ~native_posture:Runtime_native_tools.Native_read native_read);
  check bool "Native_read fences native execute" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_exec);
  check bool "Native_read fences native fetch (egress boundary)" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_fetch);
  check bool "Native_read fences native switch_mode" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_switch);
  check bool "Native_read fences native Tool_unknown" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_unmodeled);
  check bool "Native_read fences native tool with kind=None" true
    (fence ~native_posture:Runtime_native_tools.Native_read native_unknown);
  check bool "Native_full fences native read" true
    (fence ~native_posture:Runtime_native_tools.Native_full native_read)
;;

let test_layer3_policy_mode_redaction_and_oauth_security () =
  let tmp = Filename.temp_dir ~perms:0o700 "masc-acp-l3-" "" in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    let canonical_tmp = Unix.realpath tmp in
    let iso_cwd = Filename.concat canonical_tmp "iso-cwd" in
    let gemini_dir = Filename.concat canonical_tmp "gemini-dir" in
    Unix.mkdir iso_cwd 0o700;
    Unix.mkdir gemini_dir 0o700;
    (* 1. Antigravity policy with deny_read_roots + deny_writes_and_commands *)
    (match
       Runtime_antigravity_policy.acp_settings_json
         ~mcp_server_name:"masc"
         ~deny_read_roots:[ iso_cwd ]
         ~deny_writes_and_commands:true
         ~gemini_dir
         ()
     with
     | Error err ->
       failf "acp_settings_json failed: %s" (Runtime_antigravity_policy.error_to_string err)
     | Ok json ->
       let open Yojson.Safe.Util in
       let deny = json |> member "permissions" |> member "deny" |> to_list |> List.map to_string in
       check bool "denies iso_cwd reads" true (List.mem ("read_file(" ^ iso_cwd ^ ")") deny);
       check bool "denies write_file(*)" true (List.mem "write_file(*)" deny);
       check bool "denies command(*)" true (List.mem "command(*)" deny));
    (* Reject deny_read_root that shadows gemini_dir or uses dot segments *)
    check bool "rejects deny_read_root containing gemini_dir" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json
            ~mcp_server_name:"masc"
            ~deny_read_roots:[ canonical_tmp ]
            ~deny_writes_and_commands:true
            ~gemini_dir
            ()));
    check bool "rejects deny_read_root with /. dot segment" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json
            ~mcp_server_name:"masc"
            ~deny_read_roots:[ "/." ]
            ~deny_writes_and_commands:true
            ~gemini_dir
            ()));
    check bool "rejects deny_read_root with .. traversal segment" true
      (Result.is_error
         (Runtime_antigravity_policy.acp_settings_json
            ~mcp_server_name:"masc"
            ~deny_read_roots:[ "/tmp/sub/../.." ]
            ~deny_writes_and_commands:true
            ~gemini_dir
            ()));
    (* 2. Posture-bounded resolve_mode_for_posture prevents escalation *)
    check string "Antigravity Native_none clamps auto to default" "default"
      (Runtime_acp_protocol.resolve_mode_for_posture
         ~driver:Antigravity
         ~posture:Runtime_native_tools.Native_none
         ~configured_mode:(Some "auto"));
    check string "Kimi Native_none clamps yolo to default" "default"
      (Runtime_acp_protocol.resolve_mode_for_posture
         ~driver:Kimi_code
         ~posture:Runtime_native_tools.Native_none
         ~configured_mode:(Some "yolo"));
    check string "Kimi Native_read permits default" "default"
      (Runtime_acp_protocol.resolve_mode_for_posture
         ~driver:Kimi_code
         ~posture:Runtime_native_tools.Native_read
         ~configured_mode:(Some "default"));
    check string "Kimi Native_read clamps yolo to plan" "plan"
      (Runtime_acp_protocol.resolve_mode_for_posture
         ~driver:Kimi_code
         ~posture:Runtime_native_tools.Native_read
         ~configured_mode:(Some "yolo"));
    check string "Vibe Native_none clamps auto-approve to ask" "ask"
      (Runtime_acp_protocol.resolve_mode_for_posture
         ~driver:Mistral_vibe
         ~posture:Runtime_native_tools.Native_none
         ~configured_mode:(Some "auto-approve"));
    check string "Vibe Native_full accepts custom mode" "custom-full"
      (Runtime_acp_protocol.resolve_mode_for_posture
         ~driver:Mistral_vibe
         ~posture:Runtime_native_tools.Native_full
         ~configured_mode:(Some "custom-full"));
    (* 3. Kimi --skills-dir suppressed under Native_none *)
    let kimi_cfg =
      { (Runtime_acp_protocol.default_config ~driver:Kimi_code ~cwd:iso_cwd) with
        skills_dirs = [ iso_cwd ]
      }
    in
    let argv_none =
      Runtime_acp_host_command.build_argv
        ~native_posture:Runtime_native_tools.Native_none
        kimi_cfg
        ~gemini_dir:None
    in
    let argv_read =
      Runtime_acp_host_command.build_argv
        ~native_posture:Runtime_native_tools.Native_read
        kimi_cfg
        ~gemini_dir:None
    in
    check bool "Kimi suppresses --skills-dir under Native_none" false
      (List.mem "--skills-dir" argv_none);
    check bool "Kimi keeps --skills-dir under Native_read" true
      (List.mem "--skills-dir" argv_read);
    (* Antigravity clamps --dangerously-skip-permissions under Native_none & Native_read *)
    let agy_skip_cfg =
      { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:iso_cwd) with
        dangerously_skip_permissions = true
      }
    in
    check bool "Antigravity clamps skip-permissions under Native_none" false
      (List.mem "--dangerously-skip-permissions"
         (Runtime_acp_host_command.build_argv
            ~native_posture:Runtime_native_tools.Native_none
            agy_skip_cfg
            ~gemini_dir:None));
    check bool "Antigravity clamps skip-permissions under Native_read" false
      (List.mem "--dangerously-skip-permissions"
         (Runtime_acp_host_command.build_argv
            ~native_posture:Runtime_native_tools.Native_read
            agy_skip_cfg
            ~gemini_dir:None));
    check bool "Antigravity allows skip-permissions under Native_full" true
      (List.mem "--dangerously-skip-permissions"
         (Runtime_acp_host_command.build_argv
            ~native_posture:Runtime_native_tools.Native_full
            agy_skip_cfg
            ~gemini_dir:None));
    (* 4. UTF-8 safe suffix never splits multi-byte codepoints *)
    let korean = "AB한글CD" in
    check string "UTF-8 safe suffix advances past continuation bytes (max=4)" "CD"
      (Runtime_acp_connection.utf8_safe_suffix ~max_bytes:4 korean);
    check string "UTF-8 safe suffix preserves aligned codepoint (max=5)" "글CD"
      (Runtime_acp_connection.utf8_safe_suffix ~max_bytes:5 korean);
    (* 5. Stderr redaction scrubs both Secret_patterns and exact MCP tokens *)
    let raw_stderr =
      "err: Authorization: Bearer top-secret-bearer-token-987654 and bare top-secret-bearer-token-987654"
    in
    let redacted =
      Runtime_acp_connection.redact_stderr_text
        ~extra_secrets:[ "top-secret-bearer-token-987654" ]
        raw_stderr
    in
    let contains_sub ~needle s =
      let n = String.length needle in
      let h = String.length s in
      let rec scan i =
        if i + n > h then false
        else if String.sub s i n = needle then true
        else scan (i + 1)
      in
      n = 0 || scan 0
    in
    check bool "secret token scrubbed from stderr" false
      (contains_sub ~needle:"top-secret-bearer-token-987654" redacted);
    check bool "redaction marker present" true
      (contains_sub ~needle:"[REDACTED]" redacted);
    (* 6. CamelCase _meta usage_update parsing *)
    let usage_ev =
      `Assoc
        [ "sessionId", `String "s1"
        ; ( "update"
          , `Assoc
              [ "sessionUpdate", `String "usage_update"
              ; "used", `Int 9000
              ; "size", `Int 400000
              ; ( "_meta"
                , `Assoc
                    [ "inputTokens", `Int 4000
                    ; "outputTokens", `Int 500
                    ; "cachedReadTokens", `Int 3000
                    ; "cachedWriteTokens", `Int 250
                    ; "thoughtTokens", `Int 120
                    ; "totalTokens", `Int 7870
                    ] )
              ] )
        ]
      |> Runtime_acp_session_update.parse_session_update ~driver:Antigravity
    in
    (match usage_ev with
     | Some
         (Runtime_acp_protocol.Usage_updated
            { used = Some 9000
            ; size = Some 400000
            ; prompt_tokens = Some 4000
            ; completion_tokens = Some 500
            ; cached_tokens = Some 3000
            ; cached_write_tokens = Some 250
            ; thought_tokens = Some 120
            ; total_tokens = Some 7870
            }) -> ()
     | _ -> fail "expected camelCase _meta Usage_updated fields");
    (* 7. Explicit oauth_source fails closed when world-readable or a symlink. One that
       is not there is a client nobody logged in to, which the next account answers for. *)
    let world_oauth = Filename.concat canonical_tmp "world-oauth.json" in
    Out_channel.with_open_text world_oauth (fun oc -> output_string oc "{}");
    Unix.chmod world_oauth 0o644;
    let symlink_oauth = Filename.concat canonical_tmp "link-oauth.json" in
    Unix.symlink world_oauth symlink_oauth;
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      let start_error label path =
        Eio.Switch.run (fun sw ->
          let cfg =
            { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:iso_cwd) with
              cli_path = "true"
            ; args = []
            ; oauth_source = Some path
            }
          in
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~fs:(Eio.Stdenv.fs env) ~config:cfg () with
          | Error err -> err
          | Ok client ->
            Runtime_acp_connection.close client;
            failf "%s unexpectedly succeeded" label)
      in
      let check_oauth_rejected label path =
        match start_error label path with
        | Runtime_acp_error.Invalid_config _ -> ()
        | err ->
          failf "%s expected Invalid_config, got %s" label (Runtime_acp_error.error_to_string err)
      in
      let logged_out =
        start_error "missing oauth_source" (Filename.concat canonical_tmp "missing-oauth")
      in
      (match Keeper_acp_runtime.For_testing.acp_error_to_core_error logged_out with
       | Agent_core.Error.Provider (Llm_provider.Error.AuthError _) -> ()
       | error ->
         failf "a missing login is an authentication error, got %s"
           (Agent_core.Error.to_string error));
      check_oauth_rejected "0644 oauth_source" world_oauth;
      check_oauth_rejected "symlink oauth_source" symlink_oauth))
;;

(* An agent that reports a tool call of its own and then dies. The prompt it
   was answering must end with the process exit and say what it last did. *)
let dying_host_script =
  {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {"protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-dying"}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-dying",
            "update": {"sessionUpdate": "tool_call", "toolCallId": "tc-1", "title": "bash",
                       "kind": "execute", "status": "in_progress"}}})
        sys.exit(3)
|}
;;

let test_process_exit_ends_the_prompt_with_the_last_activity () =
  let tmp = Filename.temp_dir ~perms:0o700 "acp-dying-host-" "" in
  let mock_script = Filename.concat tmp "mock_dying.py" in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc dying_host_script);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Mistral_vibe ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg () with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
          let session =
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id:session.session_id
              ~blocks:[ Runtime_acp_protocol.Text_block "go" ]
              ()
          with
          | Ok _ -> fail "a dead agent cannot answer"
          | Error
              (Runtime_acp_error.Process_exited
                 { last_activity =
                     Some
                       { Runtime_acp_error.last =
                           Runtime_acp_error.Agent_tool_call_started { title; status }
                       ; masc_tools_in_flight
                       ; _
                       }
                 ; _
                 } as err) ->
            check string "the tool the agent was running" "bash" title;
            check string "its reported status" "in_progress"
              (Runtime_acp_error.tool_call_status_to_string status);
            check int "no MASC tool call in flight" 0 masc_tools_in_flight;
            let rendered = Runtime_acp_error.error_to_string err in
            let needle = "the agent started its own tool call \"bash\" (in_progress)" in
            let rec contains i =
              i + String.length needle <= String.length rendered
              && (String.equal (String.sub rendered i (String.length needle)) needle
                  || contains (i + 1))
            in
            check bool "the rendered reason names the tool" true (contains 0)
          | Error err ->
            failf "expected Process_exited with the last activity, got %s"
              (Runtime_acp_error.error_to_string err)))))
;;

let test_process_exit_reason_reads_the_last_activity () =
  let exited last_activity =
    Runtime_acp_error.error_to_string
      (Runtime_acp_error.Process_exited
         { detail = "stdout EOF"; stderr_tail = ""; last_activity })
  in
  check string "outside a prompt the reason is the exit alone"
    "ACP process exited: stdout EOF" (exited None);
  check string "a prompt that waited on MASC says so"
    "ACP process exited: stdout EOF; last activity: a MASC tool call finished 210s ago; \
     no MASC tool call running"
    (exited
       (Some
          { Runtime_acp_error.last = Runtime_acp_error.Masc_tool_finished
          ; age_s = 210.4
          ; masc_tools_in_flight = 0
          }));
  check string "a prompt the agent never answered says what MASC sent"
    "ACP process exited: stdout EOF; last activity: nothing since MASC sent session/prompt \
     5s ago; 2 MASC tool calls running (stderr: boom)"
    (Runtime_acp_error.error_to_string
       (Runtime_acp_error.Process_exited
          { detail = "stdout EOF"
          ; stderr_tail = "boom\n"
          ; last_activity =
              Some
                { Runtime_acp_error.last = Runtime_acp_error.Request_sent "session/prompt"
                ; age_s = 5.0
                ; masc_tools_in_flight = 2
                }
          }))
;;

let suites =
  [ ( "protocol"
    , [ test_case "typed tool_call_identity, schema boundary & acp_settings_json" `Quick
            test_typed_tool_call_classification_and_schema_boundary
      ; test_case "a named model checks Antigravity family and reported effort" `Quick
            test_antigravity_model_identity
      ; test_case "session/set_model, toolCallId permission correlation & a quiet agent is not failed" `Quick
            test_set_model_toolcall_correlation_and_quiet_agent
      ; test_case "a process exit ends the prompt with the agent's last activity" `Quick
            test_process_exit_ends_the_prompt_with_the_last_activity
      ; test_case "the process exit reason reads the last activity" `Quick
            test_process_exit_reason_reads_the_last_activity
      ; test_case "typed Tool_call_started effect fencing across postures" `Quick
            test_keeper_typed_tool_call_effect_fencing
      ; test_case "Layer 3 policy denies, posture mode clamp, UTF-8/secret stderr & fail-closed oauth"
            `Quick test_layer3_policy_mode_redaction_and_oauth_security
      ] )
  ]
