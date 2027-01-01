open Alcotest
open Masc
open Test_runtime_acp_client_fixture

let test_layer3_mock_session_lifecycle_load_reconfigure_close_and_mode_fail_closed () =
  let tmp = Filename.temp_dir ~perms:0o700 "masc-acp-l3-mock-" "" in
  let canonical_tmp = Unix.realpath tmp in
  let mock_script = Filename.concat canonical_tmp "mock_acp_l3.py" in
  let log_file = Filename.concat canonical_tmp "state.json" in
  let settings_copy = Filename.concat canonical_tmp "settings_copy.json" in
  let script_body =
    Printf.sprintf
      {|import json, os, shutil, sys, time

gdir = None
argv = sys.argv[1:]
for i, a in enumerate(argv):
    if a == "--gemini-dir" and i + 1 < len(argv):
        gdir = argv[i + 1]
if gdir:
    sp = os.path.join(gdir, "antigravity-cli", "settings.json")
    if os.path.exists(sp):
        shutil.copyfile(sp, %S)

sys.stderr.write("diagnostic leak http://127.0.0.1:9999/mcp/cap-l3-token987 bearer-secret-l3-xyz987654321 done\n")
sys.stderr.flush()

state = {"set_modes": [], "set_models": [], "set_opts": [], "closed": [], "cwd": os.getcwd()}
def flush_state():
    with open(%S, "w") as f:
        json.dump(state, f)

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    m = msg.get("method")
    req_id = msg.get("id")
    params = msg.get("params") or {}
    if m == "initialize":
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {
                "loadSession": True,
                "sessionCapabilities": {"resume": {}, "close": {}, "additionalDirectories": {}},
                "_meta": {"antigravity": {"systemPrompt": {"append": True}}}
            }
        }})
    elif m == "session/new":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "sess-l3-1",
            "modes": {
                "currentModeId": "default",
                "availableModes": [{"id": "default"}, {"id": "auto"}]
            },
            "models": {
                "currentModelId": "model-a",
                "availableModels": [{"modelId": "model-a"}, {"modelId": "model-b"}]
            },
            "configOptions": [
                {"id": "thought_level", "name": "Thought", "category": "thought_level",
                 "currentValue": "medium", "options": [{"value": "low"}, {"value": "medium"}, {"value": "high"}]}
            ]
        }})
    elif m in ("session/load", "session/resume"):
        sid = params.get("sessionId")
        if sid.startswith("replay-"):
            def model(value):
                return [{"id": "model", "category": "model", "currentValue": value}]
            def update(options):
                send({"jsonrpc": "2.0", "method": "session/update", "params": {
                    "sessionId": sid, "update": {"sessionUpdate": "config_option_update",
                    "configOptions": options}}})
            update(model("served"))
            if sid in ("replay-moved", "replay-alias", "replay-effort", "replay-swapped", "replay-declined"):
                effort = {"id": "thought_level", "category": "thought_level",
                          "currentValue": "medium", "options": [{"value": "medium"}, {"value": "high"}]}
                reply = {"models": {"currentModelId": "current",
                                    "availableModels": [{"modelId": "current"}, {"modelId": "next"}]}}
                if sid != "replay-moved":
                    reply["configOptions"] = model("served") + [effort]
                send({"jsonrpc": "2.0", "id": req_id, "result": reply})
                continue
            if sid == "replay-blank":
                update(model(" "))
            update([])
            reply = {
                "replay-foreign": {"sessionId": "another-session"},
                "replay-null": None,
                "replay-empty": {"configOptions": []},
                "replay-reset": {"configOptions": model("")},
                "replay-config": {"configOptions": model("configured")},
                "replay-current": {"models": {"currentModelId": "current"},
                                   "configOptions": model("configured")}
            }.get(sid, {})
            send({"jsonrpc": "2.0", "id": req_id, "result": reply})
            continue
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "user_message_chunk", "content": {"type": "text", "text": "replayed user turn"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "usage_update", "used": 12345, "size": 200000}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "current_mode_update", "currentModeId": "default"}
        }})
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/set_mode":
        state["set_modes"].append(params.get("modeId"))
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/set_model":
        state["set_models"].append(params.get("modelId"))
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/set_config_option":
        state["set_opts"].append((params.get("configId"), params.get("value")))
        flush_state()
        sid = params.get("sessionId")
        reply = {}
        if params.get("configId") == "thought_level" and sid in ("replay-effort", "replay-swapped"):
            reply = {"configOptions": model("" if sid == "replay-effort" else "other")}
        if sid == "replay-declined":
            reply = {"configOptions": model("served")}
        send({"jsonrpc": "2.0", "id": req_id, "result": reply})
    elif m == "session/close":
        state["closed"].append(params.get("sessionId"))
        flush_state()
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif m == "session/prompt":
        sid = params.get("sessionId")
        # Send one update WITHOUT sessionId (must be dropped) and one WITH matching sessionId
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "UNATTRIBUTED-"}}
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid,
            "update": {"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "ATTRIBUTED"}}
        }})
        send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
|}
      settings_copy
      log_file
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    let iso_path_ref = ref "" in
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr = Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 () in
      Eio.Switch.run (fun sw ->
        let iso_cwd =
          match Runtime_acp_host_folders.create_isolated_workspace ~sw ~prefix:"l3" () with
          | Ok d -> d
          | Error err -> failf "create_isolated_workspace failed: %s" (Runtime_acp_error.error_to_string err)
        in
        iso_path_ref := iso_cwd;
        let iso_stat = Unix.lstat iso_cwd in
        check int "isolated workspace is 0700" 0o700 (iso_stat.Unix.st_perm land 0o7777);
        let oauth_file = Filename.concat canonical_tmp "private-oauth.json" in
        Out_channel.with_open_text oauth_file (fun oc -> output_string oc "{\"access_token\":\"test\"}");
        Unix.chmod oauth_file 0o600;
        let mcp_server : Runtime_acp_protocol.mcp_http_server =
          { name = "masc"
          ; url = "http://127.0.0.1:9999/mcp/cap-l3-token987"
          ; headers = [ "Authorization", "Bearer bearer-secret-l3-xyz987654321" ]
          ; tool_names = []
          }
        in
        let cfg =
          { (Runtime_acp_protocol.default_config ~driver:Antigravity ~cwd:iso_cwd) with
            cli_path = "python3"
          ; args = [ mock_script ]
          ; oauth_source = Some oauth_file
          }
        in
        let client =
          match
            Runtime_acp_client.start
              ~sw
              ~proc_mgr
              ~clock
              ~fs:(Eio.Stdenv.fs env)
              ~config:cfg
              ~mcp_server
              ~native_posture:Runtime_native_tools.Native_none
              ()
          with
          | Ok c -> c
          | Error err -> failf "start failed: %s" (Runtime_acp_error.error_to_string err)
        in
        (* Verify settings.json denied iso_cwd reads + writes + commands *)
        let settings_json = Yojson.Safe.from_file settings_copy in
        let open Yojson.Safe.Util in
        let deny =
          settings_json |> member "permissions" |> member "deny" |> to_list |> List.map to_string
        in
        check bool "Native_none settings deny iso_cwd read" true
          (List.mem ("read_file(" ^ iso_cwd ^ ")") deny);
        check bool "Native_none settings deny write_file(*)" true (List.mem "write_file(*)" deny);
        check bool "Native_none settings deny command(*)" true (List.mem "command(*)" deny);
        (* Verify unsupported mode fails closed *)
        (match
           Runtime_acp_session.new_session client ~cwd:iso_cwd ~mode:"bogus-mode" ()
         with
         | Error (Runtime_acp_error.Protocol_error { stage = "session/set_mode"; _ }) -> ()
         | Error err ->
           failf "expected Protocol_error for unsupported mode, got %s"
             (Runtime_acp_error.error_to_string err)
         | Ok _ -> fail "unsupported mode should have failed closed");
        (* The probe leaves the current driver model alone unless one was requested. *)
        let default = Runtime_acp_session.new_session client ~cwd:iso_cwd
            ~model:(Runtime_acp_probe.model None) ~require_model:true () in
        (match default with
         | Ok info -> check (option string) "probe kept the driver's model" (Some "model-a") info.current_model_id
         | Error error -> fail (Runtime_acp_error.error_to_string error));
        (* Open valid session *)
        let info =
          match
            Runtime_acp_session.new_session
              client
              ~cwd:iso_cwd
              ~mode:"default"
              ~model:(Runtime_acp_probe.model (Some "model-a")) ~require_model:true
              ~effort:Llm_provider.Reasoning_effort.Medium
              ()
          with
          | Ok s -> s
          | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
        in
        (* Reconfigure with identical options sends 0 RPCs *)
        let info2 =
          match
            Runtime_acp_session.reconfigure_session
              client
              info
              ~mode:"default"
              ~model:(Runtime_acp_driver.model_selection_of_string "model-a")
              ~effort:Llm_provider.Reasoning_effort.Medium
              ()
          with
          | Ok s -> s
          | Error err -> failf "noop reconfigure failed: %s" (Runtime_acp_error.error_to_string err)
        in
        let state_after_noop = Yojson.Safe.from_file log_file in
        check int "noop reconfigure sent 0 set_opts" 0
          (List.length (state_after_noop |> member "set_opts" |> to_list));
        check string "child started in isolated cwd via ~fs" iso_cwd
          (state_after_noop |> member "cwd" |> to_string);
        (* An acknowledgement without a snapshot keeps the menu. *)
        let info3 =
          match
            Runtime_acp_session.reconfigure_session
              client
              info2
              ~mode:"default"
              ~model:(Runtime_acp_driver.model_selection_of_string "model-a")
              ~effort:Llm_provider.Reasoning_effort.High
              ()
          with
          | Ok s -> s
          | Error err -> failf "effort reconfigure failed: %s" (Runtime_acp_error.error_to_string err)
        in
        check int "config_options preserved on acknowledgement" 1
          (List.length info3.config_options);
        check string "effort current_value updated in place" "high"
          (List.hd info3.config_options).current_value;
        (* load_session returning {} captures replayed usage/mode, reuses cached catalog,
           and clears cached current_value so effort=High still dispatches set_config_option *)
        let loaded =
          match
            Runtime_acp_session.load_session
              client
              ~session_id:"sess-l3-loaded"
              ~cwd:iso_cwd
              ~mode:"default"
              ~model:(Runtime_acp_driver.model_selection_of_string "model-b")
              ~effort:Llm_provider.Reasoning_effort.High
              ()
          with
          | Ok s -> s
          | Error err -> failf "load_session failed: %s" (Runtime_acp_error.error_to_string err)
        in
        check (option int) "replayed_context_used captured" (Some 12345) loaded.replayed_context_used;
        check (option int) "replayed_context_size captured" (Some 200000) loaded.replayed_context_size;
        check (option string) "replayed mode captured" (Some "default") loaded.current_mode_id;
        check (option string) "cached availableModels enabled set_model on {} load" (Some "model-b")
          loaded.current_model_id;
        let state_after_load = Yojson.Safe.from_file log_file in
        check int "load_session returning {} still applied effort set_config_option" 2
          (List.length (state_after_load |> member "set_opts" |> to_list));
        (* Unattributed session/update (missing sessionId) is dropped *)
        (match
           Runtime_acp_client.prompt
             client
             ~session_id:loaded.session_id
             ~blocks:[ Runtime_acp_protocol.Text_block "check-attribution" ]
             ()
         with
         | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)
         | Ok res ->
           check string "only session-attributed update delivered" "ATTRIBUTED" res.text);
        (* Replayed model reports have a different lifetime from option menus.
           Load and resume may reply with a new snapshot or just acknowledge. *)
        let replay ~resume session_id expected =
          let attach =
            if resume then Runtime_acp_session.resume_session else Runtime_acp_session.load_session
          in
          let model = Runtime_acp_driver.model_selection_of_string "default" in
          let result = attach client ~session_id ~cwd:iso_cwd ~model () in
          match result with
          | Error err -> failf "%s failed: %s" session_id (Runtime_acp_error.error_to_string err)
          | Ok info ->
            check (option string) (session_id ^ " reported") expected info.reported_model_id;
            check (option string) (session_id ^ " selected") expected info.current_model_id;
            info.config_options in
        List.iter (fun resume ->
          let attach = if resume then Runtime_acp_session.resume_session else Runtime_acp_session.load_session in
          (match attach client ~session_id:"replay-foreign" ~cwd:iso_cwd () with
           | Error (Runtime_acp_error.Protocol_error _) -> ()
           | Error err -> fail (Runtime_acp_error.error_to_string err)
           | Ok _ -> fail "an unrelated session cannot receive a delta for the requested session");
          List.iter (fun (id, expected) ->
            check bool (id ^ " cleared the menu") true (replay ~resume id expected = []))
            ["replay-ack", Some "served"; "replay-null", Some "served";
             "replay-empty", Some "served"; "replay-blank", None];
          ignore (replay ~resume "replay-reset" None);
          ignore (replay ~resume "replay-config" (Some "configured"));
          ignore (replay ~resume "replay-current" (Some "current")))
          [false; true];
        let unwrap = function Ok s -> s | Error e -> fail (Runtime_acp_error.error_to_string e) in
        let load id model =
          unwrap (Runtime_acp_session.load_session client ~session_id:id ~cwd:iso_cwd
                    ~model:(Runtime_acp_driver.model_selection_of_string model) ()) in
        let switch info model =
          unwrap (Runtime_acp_session.reconfigure_session client info ~model:(Runtime_acp_driver.model_selection_of_string model) ()) in
        let option_calls () =
          Yojson.Safe.from_file log_file |> member "set_opts" |> to_list |> List.length in
        let count = option_calls () in
        let moved = load "replay-moved" "served" in
        check int "a replayed current value cannot skip a switch after the response changed models"
          (count + 1) (option_calls ());
        check (option string) "the acknowledged switch still lacks a report"
          None moved.reported_model_id;
        let alias = load "replay-alias" "served" in
        check int "a model alias in the same reply is current" (count + 1) (option_calls ());
        check (option string) "a current alias retains the session model" (Some "current")
          alias.reported_model_id;
        let changed = switch alias "next" in
        check (option string) "set_model ack cannot report the prior alias" None changed.reported_model_id;
        ignore (switch changed "served");
        check int "a new selection invalidates stale config values" (count + 2) (option_calls ());
        List.iter (fun (id, expected) ->
            let initial = load id "default" in
            let next = unwrap (Runtime_acp_session.reconfigure_session client initial
                ~effort:Llm_provider.Reasoning_effort.High ()) in
            check (option string) (id ^ " selected after effort update") expected next.current_model_id;
            check (option string) (id ^ " observed after effort update") expected next.reported_model_id)
          ["replay-effort", None; "replay-swapped", Some "other"];
        let prior = option_calls () in
        let refused = load "replay-declined" "requested" in
        check (option string) "a declined option keeps the actual current model"
          (Some "served") refused.current_model_id;
        check (option string) "the current choice came from the session"
          (Some "served") refused.reported_model_id;
        ignore (switch refused "requested");
        check int "the prior refusal does not suppress a later request"
          (prior + 2) (option_calls ());
        (* close_session sends session/close *)
        (match Runtime_acp_session.close_session client ~session_id:loaded.session_id with
         | Ok () -> ()
         | Error err -> failf "close_session failed: %s" (Runtime_acp_error.error_to_string err));
        let final_state = Yojson.Safe.from_file log_file in
        let closed_ids = final_state |> member "closed" |> to_list |> List.map to_string in
        check (list string) "session/close recorded" [ "sess-l3-loaded" ] closed_ids;
        (* Wait briefly for async stderr drain daemon so assertion is never vacuous *)
        let rec await_stderr attempts =
          let s = Runtime_acp_connection.stderr_tail client in
          if String.trim s <> "" || attempts <= 0
          then s
          else (
            Eio.Time.sleep clock 0.01;
            await_stderr (attempts - 1))
        in
        let tail = await_stderr 50 in
        let rec has_sub ~needle s i =
          if i + String.length needle > String.length s
          then false
          else if String.sub s i (String.length needle) = needle
          then true
          else has_sub ~needle s (i + 1)
        in
        check bool "diagnostic stderr prefix captured" true
          (has_sub ~needle:"diagnostic leak" tail 0);
        check bool "redaction marker emitted in stderr_tail" true
          (has_sub ~needle:"[REDACTED]" tail 0);
        check bool "bearer secret redacted from stderr_tail" false
          (has_sub ~needle:"bearer-secret-l3-xyz987654321" tail 0);
        check bool "MCP capability URL redacted from stderr_tail" false
          (has_sub ~needle:"cap-l3-token987" tail 0);
        Runtime_acp_connection.close client));
    (* Isolated workspace cleaned up after switch exits *)
    check bool "isolated workspace removed on switch release" false
      (Sys.file_exists !iso_path_ref))
;;

let test_layer4_classify_prompt_error_usage_context_and_process_config_hash () =
  let overflow_err =
    Runtime_acp_error.rpc_error
      ~method_name:"session/prompt"
      ~code:(-32603)
      ~message:"maximum context length reached"
      ~data:(Some (`Assoc [ "code", `String "context_length_exceeded" ]))
  in
  (* 1. Gate continuation overflow -> Vendor_session_full + non-retryable ProviderReportedError *)
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:true
       ~activity_observed:false
       overflow_err
   with
   | ( Recovery (Vendor_session_full No_activity_observed)
     , Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) ) -> ()
   | _ -> fail "expected Gate continuation overflow without activity to map to Vendor_session_full(No_activity_observed)");
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:true
       ~activity_observed:true
       overflow_err
   with
   | ( Recovery (Vendor_session_full Activity_observed)
     , Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) ) -> ()
   | _ -> fail "expected Gate continuation overflow with activity to map to Vendor_session_full(Activity_observed)");
  (* 2. Post-activity non-gate overflow -> Effect_fenced + non-retryable ProviderReportedError *)
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:false
       ~activity_observed:true
       overflow_err
   with
   | ( Recovery (Input_rejected Effect_fenced)
     , Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) ) -> ()
   | _ -> fail "expected post-activity overflow to map to Effect_fenced + ProviderReportedError");
  (* 3. Clean pre-activity non-gate overflow -> Bootstrap_floor_exceeded + ContextOverflow *)
  (match
     Keeper_acp_runtime.For_testing.classify_prompt_error
       ~is_gate_continuation:false
       ~activity_observed:false
       overflow_err
   with
   | ( Recovery (Input_rejected Bootstrap_floor_exceeded)
     , Agent_core.Error.Api (Agent_core.Retry.ContextOverflow _) ) -> ()
   | _ -> fail "expected clean pre-activity overflow to enter shrink ladder with ContextOverflow");
  (* A measured input does not tell us the session occupancy. *)
  let agy_usage_no_ctx : Runtime_acp_usage.usage =
    { Runtime_acp_usage.empty_usage with
      input_tokens = Some 12000
    ; cached_read_tokens = Some 38000
    ; output_tokens = Some 400
    }
  in
  check (option int) "the turn's summed input is no size for the rollover" None
    (Keeper_acp_runtime.For_testing.effective_context_used agy_usage_no_ctx);
  check (option int) "effective_context_used reads usage_update.used"
    (Some 77777)
    (Keeper_acp_runtime.For_testing.effective_context_used
       { agy_usage_no_ctx with context_used = Some 77777 });
  check (option int) "effective_context_used returns None when all counts are 0" None
    (Keeper_acp_runtime.For_testing.effective_context_used
       Runtime_acp_usage.empty_usage);
  (* The gauge reads the session's count; the turn's summed inputTokens never
     stands in for it. *)
  let held usage =
    Option.map
      (fun (c : Runtime_observation.request_context) ->
         c.input_tokens, c.output_tokens, c.provenance)
      (Keeper_acp_runtime.For_testing.held_context_of_usage usage)
  in
  check bool "turn-summed input without a session count holds no context" true
    (held agy_usage_no_ctx = None);
  check bool "the session's count is the held context, with no output" true
    (held { agy_usage_no_ctx with context_used = Some 77777 }
     = Some (77777, None, Turn_input_provenance.Agent_held_context));
  check bool "a zero count holds no context" true
    (held { agy_usage_no_ctx with context_used = Some 0 } = None);
  (* 5. process_config_sha256 tracks spawn-time config but stays stable on model/effort/mode *)
  let base_cfg : Runtime_execution.acp_client =
    { driver = Runtime_acp_driver.Antigravity
    ; cli_path = "/usr/local/bin/agy"
    ; args = [ "acp" ]
    ; strip_env = []
    ; skills_dirs = []
    ; model = Runtime_acp_driver.model_selection_of_string "gemini-4-neon-medium"
    ; effort = Some Llm_provider.Reasoning_effort.Medium
    ; mode = Some "default"
    ; contributor_mode = Runtime_acp_driver.default_contributor_mode
    ; oauth_source = Some "/tmp/oauth-a"
    }
  in
  let h_base =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      base_cfg
  in
  let h_same_proc_diff_model =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      { base_cfg with
        model = Runtime_acp_driver.model_selection_of_string "claude-opus-5-5-high"
      ; effort = Some Llm_provider.Reasoning_effort.High
      ; mode = Some "auto"
      }
  in
  let h_diff_oauth =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      { base_cfg with oauth_source = Some "/tmp/oauth-b" }
  in
  let h_diff_posture =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_read
      ~skills_dirs:[]
      ~agent_compaction:None
      base_cfg
  in
  check bool "process_config_sha256 ignores warm-reconfigurable model/effort/mode" true
    (Agent_core_sha256.equal h_base h_same_proc_diff_model);
  check bool "process_config_sha256 changes on oauth_source change" true
    (not (Agent_core_sha256.equal h_base h_diff_oauth));
  check bool "process_config_sha256 changes on native_posture change" true
    (not (Agent_core_sha256.equal h_base h_diff_posture));
  let h_compaction threshold =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:(Some { Runtime_acp_protocol.limit_tokens = 400_000; threshold })
      base_cfg
  in
  check bool "process_config_sha256 changes when a compaction point is declared" true
    (not (Agent_core_sha256.equal h_base (h_compaction 0.95)));
  check bool "process_config_sha256 changes with the compaction point" true
    (not (Agent_core_sha256.equal (h_compaction 0.95) (h_compaction 0.9)));
  let h_muse effort =
    Keeper_acp_runtime.For_testing.process_config_sha256
      ~native_posture:Runtime_native_tools.Native_none
      ~skills_dirs:[]
      ~agent_compaction:None
      { base_cfg with driver = Runtime_acp_driver.Muse_code; effort }
  in
  check int "one Keeper's Muse Code hosts at two efforts, and at none, are three processes" 3
    (List.length
       (List.sort_uniq Agent_core_sha256.compare
          Llm_provider.Reasoning_effort.
            [ h_muse None; h_muse (Some Low); h_muse (Some High) ]))
;;

let test_layer4_stream_projection_sse_framing_native_tools_and_zero_usage () =
  let events_rev = ref [] in
  let native_completions_rev = ref [] in
  let usage_reports_rev = ref [] in
  let on_acp_event, on_tool_started, on_tool_finished, finish, observed_tool_calls =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_client_event:(function
        | Keeper_client_event.Native_tool_completion { block_index; tool_call_id; completion } ->
          native_completions_rev :=
            (block_index, tool_call_id, completion) :: !native_completions_rev
        | Provider_retry _ | Native_tool_progress _ | Tool_result _ -> ())
      ~on_usage_report:(fun report -> usage_reports_rev := report :: !usage_reports_rev)
      ~on_event:(fun ev -> events_rev := ev :: !events_rev)
      ~driver:Runtime_acp_driver.Antigravity
      ~mcp_server_name:(bridge_name_of Runtime_acp_driver.Antigravity)
      ~model:"gemini-4-neon-medium"
      ~session_id:"sess-stream"
      ~turn_count:1
      ~official_turn:8
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  (* An explicit zero has a different meaning from an absent report. *)
  on_acp_event
    (Runtime_acp_protocol.Usage_updated
       { used = Some 0
       ; size = Some 400000
       ; prompt_tokens = Some 0
       ; completion_tokens = Some 0
       ; cached_tokens = Some 0
       ; cached_write_tokens = Some 0
       ; thought_tokens = Some 0
       ; total_tokens = Some 0
       });
  (match !usage_reports_rev with
   | [{ Keeper_client_usage_report.count = Running_count counts; _ }] ->
     check (option int) "explicit zero read" (Some 0) counts.cache_read_input_tokens;
     check int "explicit zero input" 0 counts.input_tokens
   | _ -> fail "expected an explicit usage report");
  usage_reports_rev := [];
  (* Nonzero Usage_updated emits report *)
  on_acp_event
    (Runtime_acp_protocol.Usage_updated
       { used = Some 1500
       ; size = Some 400000
       ; prompt_tokens = Some 1000
       ; completion_tokens = Some 200
       ; cached_tokens = Some 300
       ; cached_write_tokens = None
       ; thought_tokens = None
       ; total_tokens = Some 1500
       });
  on_acp_event
    (Runtime_acp_protocol.Usage_updated
       { used = Some 1500
       ; size = Some 400000
       ; prompt_tokens = Some 0
       ; completion_tokens = Some 0
       ; cached_tokens = None
       ; cached_write_tokens = None
       ; thought_tokens = None
       ; total_tokens = Some 0
       });
  check (list (pair int string)) "a trailing zero does not replace the counted report"
    [8, "acp:sess-stream:1"]
    (List.map (fun (r : Keeper_client_usage_report.t) -> r.official_turn, r.response_id) !usage_reports_rev);
  (* #47538: the update sent no cachedWriteTokens, so the report leaves the
     cache write unreported and keeps the cache read it sent. *)
  check (list (pair (option int) (option int))) "the report's cache split is the update's"
    [ None, Some 300 ]
    (List.map
       (fun (r : Keeper_client_usage_report.t) ->
          match r.count with
          | Keeper_client_usage_report.Running_count counts ->
            counts.cache_creation_input_tokens, counts.cache_read_input_tokens
          | Keeper_client_usage_report.Count_replaced -> fail "an ACP count was reported as replaced")
       !usage_reports_rev);
  (* Thought -> Text -> MCP tool -> Native tool -> Finish *)
  on_acp_event (Runtime_acp_protocol.Thought_delta "thinking...");
  on_acp_event (Runtime_acp_protocol.Text_delta { text = "hello "; message_id = None });
  check bool "on_tool_started accepted before finish" true
    (on_tool_started
       ~call_id:"mcp-call-1"
       ~tool_name:"masc_probe_ping"
       ~arguments:(`Assoc [ "nonce", `String "n1" ]));
  on_tool_finished ~call_id:"mcp-call-1";
  on_acp_event
    (Runtime_acp_protocol.Tool_call_started
       { tool_call_id = "nat-call-1"
       ; title = "Read file"
       ; kind = Some Runtime_acp_protocol.Tool_read
       ; status = Runtime_acp_protocol.Tool_in_progress
       ; raw_input = Some (`Assoc [ "path", `String "/tmp/a" ])
       ; identity =
           Runtime_acp_protocol.Native_tool
             { name = Some "read_file"
             ; kind = Some Runtime_acp_protocol.Tool_read
             ; read_paths = Some [ "/tmp/a" ]
             }
       });
  on_acp_event
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = "nat-call-1"
       ; title = None
       ; kind = None
       ; status = Some Runtime_acp_protocol.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = None
       });
  let final_api_usage : Agent_core.Types.api_usage =
    { input_tokens = 1500
    ; output_tokens = 200
    ; cache_creation_input_tokens = 0
    ; cache_read_input_tokens = 300
    ; cost_usd = None
    }
  in
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:(Some final_api_usage);
  (* Late MCP tool start after finish is rejected cleanly *)
  check bool "on_tool_started rejected after finish" false
    (on_tool_started
       ~call_id:"mcp-call-late"
       ~tool_name:"masc_probe_ping"
       ~arguments:(`Assoc []));
  (* Idempotent second finish emits nothing *)
  let count_after_first_finish = List.length !events_rev in
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:None;
  check int "finish is idempotent" count_after_first_finish (List.length !events_rev);
  let events = List.rev !events_rev in
  (match List.hd events with
   | Agent_core.Types.MessageStart { model = "gemini-4-neon-medium"; _ } -> ()
   | _ -> fail "expected MessageStart as first SSE event");
  let has_input_snapshot =
    List.exists
      (function
        | Agent_core.Types.ContentBlockDelta { delta = Agent_core.Types.InputJsonSnapshot _; _ } ->
          true
        | _ -> false)
      events
  in
  check bool "MCP tool emits InputJsonSnapshot" true has_input_snapshot;
  (match List.rev events with
   | Agent_core.Types.MessageStop
     :: Agent_core.Types.MessageDelta
          { stop_reason = Some EndTurn
          ; usage = Some { input_tokens = Some 1500; output_tokens = Some 200; _ }
          }
     :: _ -> ()
   | _ -> fail "expected MessageDelta(delta_usage) + MessageStop at end of stream");
  check int "native completion observed" 1 (List.length !native_completions_rev);
  (match !native_completions_rev with
   | [ (_, Some "nat-call-1", { Runtime_native_tools.outcome = Completion_reported; exit_code = None }) ] ->
     ()
   | _ -> fail "expected Completion_reported for nat-call-1");
  let open Yojson.Safe.Util in
  check int "observed_tool_calls records both MCP and native tools" 2
    (List.length (observed_tool_calls () |> to_list))
;;

(* Mistral Vibe 3.1.0 sends the session's running totals in every
   [usage_update] (vibe/acp/agent.py, _send_usage_update). Two prompts of one
   session: the second spends the 600 input tokens it added, not the
   session's 1,600 again. *)
let test_vibe_session_totals_spend_what_each_prompt_added () =
  let prompt ~driver ~model ~position ~turn_count counts =
    let reports_rev = ref [] in
    let on_acp_event, _, _, _, _ =
      Keeper_acp_runtime.For_testing.project_stream_for_testing
        ~position
        ~on_usage_report:(fun report -> reports_rev := report :: !reports_rev)
        ~driver
        ~mcp_server_name:(bridge_name_of driver)
        ~model
        ~session_id:"acp-session"
        ~turn_count
        ~native_posture:Runtime_native_tools.Native_read
        ~allowed_tool_names:[]
        ()
    in
    List.iter
      (fun (prompt_tokens, completion_tokens) ->
         on_acp_event
           (Runtime_acp_protocol.Usage_updated
              { used = Some 500
              ; size = Some 400000
              ; prompt_tokens = Some prompt_tokens
              ; completion_tokens = Some completion_tokens
              ; cached_tokens = None
              ; cached_write_tokens = None
              ; thought_tokens = None
              ; total_tokens = Some (prompt_tokens + completion_tokens)
              }))
      counts;
    List.rev !reports_rev
  in
  let spend ~runtime_id ~cursor reports =
    let started =
      Keeper_turn_spend.start_attempt
        Keeper_turn_spend.empty
        ~routing_run_id:"run-acp"
        ~runtime_id
        ~lane_attempt_index:0
    in
    let spent =
      List.fold_left
        (fun t report ->
           match Keeper_turn_spend.observe_client_report t report with
           | Ok t -> t
           | Error Keeper_turn_spend.No_attempt_started -> fail "a report found no attempt")
        started
        reports
    in
    Keeper_turn_spend.resolve ~cursor ~observed_at:0.0 (Keeper_turn_spend.attempts spent)
  in
  let input_deltas resolved =
    List.map
      (fun (r : Keeper_turn_spend.resolved) ->
         Option.map
           (fun (delta : Keeper_usage_resolution.sample) -> delta.input_tokens)
           r.resolution.delta)
      resolved
  in
  let all_scoped scope reports =
    List.for_all
      (fun (report : Keeper_client_usage_report.t) -> report.usage_scope = scope)
      reports
  in
  let vibe = prompt ~driver:Runtime_acp_driver.Mistral_vibe ~model:"mistral-large-4-0-3" in
  let vibe_spend = spend ~runtime_id:"vibe_acp.acp-vibe-mistral-large-4" in
  let first = vibe ~position:Keeper_usage_resolution.Fresh ~turn_count:1 [ 400, 20; 1000, 50; 0, 0 ] in
  check bool "every Vibe report is the session's running total" true
    (all_scoped Runtime_usage_scope.Conversation_cumulative first);
  let first_spent, cursor =
    vibe_spend ~cursor:Keeper_usage_resolution.empty_cursors first
  in
  check (list (option int)) "the session's first prompt spends its count" [ Some 1000 ]
    (input_deltas first_spent);
  let count ~cursor ~position ~turn_count counts =
    vibe ~position ~turn_count counts |> vibe_spend ~cursor
  in
  let seed, seeded = count ~cursor:Keeper_usage_resolution.empty_cursors
      ~position:Fresh ~turn_count:1 [ 10_000, 500 ] in
  let empty, still_seeded = count ~cursor:seeded ~position:Resumed ~turn_count:2 [ 0, 0 ] in
  let next, _ = count ~cursor:still_seeded ~position:Resumed ~turn_count:3 [ 12_000, 600 ] in
  check (list (option int)) "a reported zero cannot charge the opening count twice"
    [ Some 10_000; None; Some 2_000 ] (input_deltas (seed @ empty @ next));
  (match empty with
   | [ { resolution = { status = Counter_regressed; observation = Some zero; _ }; _ } ] ->
     check (pair int int) "the zero observation remains visible" (0, 0)
       (zero.input_tokens, zero.output_tokens)
   | _ -> fail "a resumed zero is an observation without a delta");
  let _, missing = count ~cursor:Keeper_usage_resolution.empty_cursors
      ~position:Resumed ~turn_count:2 [ 0, 0 ] in
  let without_base, _ = count ~cursor:missing ~position:Resumed ~turn_count:3 [ 12_000, 600 ] in
  check (list (option int)) "a resumed zero cannot invent a missing baseline"
    [ None ] (input_deltas without_base);
  let opening, opened = count ~cursor:Keeper_usage_resolution.empty_cursors
      ~position:Fresh ~turn_count:1 [ 0, 0 ] in
  let resumed, _ = count ~cursor:opened ~position:Resumed ~turn_count:2 [ 500, 0 ] in
  check (list (option int)) "an explicit fresh session can start at zero"
    [ Some 0; Some 500 ] (input_deltas (opening @ resumed));
  let _, cursor = count ~cursor ~position:Resumed ~turn_count:2 [ 0, 0 ] in
  let second =
    vibe ~position:Keeper_usage_resolution.Resumed ~turn_count:3 [ 1300, 60; 1600, 80 ]
  in
  let alternate_spend = spend ~runtime_id:"alternate-vibe" in
  let alternate_first =
    vibe ~position:Keeper_usage_resolution.Fresh ~turn_count:1 [ 500, 25 ]
  in
  let _, cursor = alternate_spend ~cursor alternate_first in
  let cursor =
    match Keeper_usage_resolution.cursors_of_json
      (Keeper_usage_resolution.cursors_to_json cursor)
    with
    | Ok cursor -> cursor
    | Error message -> fail message
  in
  let second_spent, cursor = vibe_spend ~cursor second in
  check (list (option int))
    "the original session keeps its baseline across runtime switches and reload"
    [ Some 600 ] (input_deltas second_spent);
  let alternate_second =
    vibe ~position:Keeper_usage_resolution.Resumed ~turn_count:2 [ 800, 40 ]
  in
  let alternate_spent, _ = alternate_spend ~cursor alternate_second in
  check (list (option int)) "the alternate session keeps its own baseline"
    [ Some 300 ] (input_deltas alternate_spent);
  (* Antigravity starts each prompt's counts from zero: a resumed prompt spends
     its own count, even one below the prompt before it. *)
  let agy = prompt ~driver:Runtime_acp_driver.Antigravity ~model:"gemini-4-neon-medium" in
  let agy_spend = spend ~runtime_id:"antigravity_acp.acp-agy-gemini-4-neon-medium" in
  let agy_first =
    agy ~position:Keeper_usage_resolution.Fresh ~turn_count:1 [ 400, 20; 1000, 50 ]
  in
  check bool "every Antigravity report is the prompt's total" true
    (all_scoped Runtime_usage_scope.Turn_total agy_first);
  let _, agy_cursor =
    agy_spend ~cursor:Keeper_usage_resolution.empty_cursors agy_first
  in
  let agy_second = agy ~position:Keeper_usage_resolution.Resumed ~turn_count:2 [ 300, 10; 0, 0 ] in
  let agy_second_spent, _ = agy_spend ~cursor:agy_cursor agy_second in
  check (list (option int)) "a per-prompt host's next prompt spends its own count" [ Some 300 ]
    (input_deltas agy_second_spent)
;;

let test_anonymous_native_tool_oneshot_closes_and_empty_id_mcp_does_not_steal () =
  let events_rev = ref [] in
  let native_completions_rev = ref [] in
  let on_acp_event, _, _, finish, _ =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_client_event:(function
        | Keeper_client_event.Native_tool_completion { block_index; tool_call_id; completion } ->
          native_completions_rev :=
            (block_index, tool_call_id, completion) :: !native_completions_rev
        | Provider_retry _ | Native_tool_progress _ | Tool_result _ -> ())
      ~on_event:(fun ev -> events_rev := ev :: !events_rev)
      ~driver:Runtime_acp_driver.Antigravity
      ~mcp_server_name:(bridge_name_of Runtime_acp_driver.Antigravity)
      ~model:"gemini-4-neon-medium"
      ~session_id:"sess-anon-native"
      ~turn_count:1
      ~official_turn:9
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  let start_anon ~title ~name ~status =
    on_acp_event
      (Runtime_acp_protocol.Tool_call_started
         { tool_call_id = ""
         ; title
         ; kind = Some Runtime_acp_protocol.Tool_read
         ; status
         ; raw_input = None
         ; identity =
             Runtime_acp_protocol.Native_tool
               { name = Some name
               ; kind = Some Runtime_acp_protocol.Tool_read
               ; read_paths = None
               }
         })
  in
  (* Open two anonymous native blocks that remain in progress *)
  start_anon ~title:"Read A" ~name:"read_file" ~status:Runtime_acp_protocol.Tool_in_progress;
  start_anon ~title:"Read B" ~name:"read_file" ~status:Runtime_acp_protocol.Tool_in_progress;
  (* Empty-id terminal MCP update and uncorrelated None update must NOT close either block *)
  on_acp_event
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = ""
       ; title = Some "mcp_ping"
       ; kind = Some Runtime_acp_protocol.Tool_other
       ; status = Some Runtime_acp_protocol.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_protocol.Mcp_tool
                { server = Runtime_acp_protocol.Explicit_server "masc"
                ; tool_name = "masc_probe_ping"
                })
       });
  on_acp_event
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = ""
       ; title = None
       ; kind = None
       ; status = Some Runtime_acp_protocol.Tool_failed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = None
       });
  check int "empty-id MCP and None updates leave open anonymous native blocks untouched" 0
    (List.length !native_completions_rev);
  (* One-shot terminal anonymous native tool closes its exact own block immediately *)
  start_anon ~title:"Glob C" ~name:"glob" ~status:Runtime_acp_protocol.Tool_completed;
  check int "one-shot terminal anonymous native call closes immediately" 1
    (List.length !native_completions_rev);
  let oneshot_idx =
    match !native_completions_rev with
    | [ (idx, None, { Runtime_native_tools.outcome = Completion_reported; exit_code = None }) ] ->
      idx
    | _ -> fail "expected single Completion_reported for one-shot anonymous native tool"
  in
  check int "one-shot closed its own 3rd block (index 2), not an earlier open block" 2
    oneshot_idx;
  let has_stop_for idx =
    List.exists
      (function
        | Agent_core.Types.ContentBlockStop { index } -> index = idx
        | _ -> false)
      !events_rev
  in
  check bool "SSE stream closed one-shot block 2 immediately" true (has_stop_for 2);
  check bool "SSE stream kept earlier open block 0 open" false (has_stop_for 0);
  check bool "SSE stream kept earlier open block 1 open" false (has_stop_for 1);
  (* Finish closes the two remaining open anonymous blocks (indices 0 and 1) *)
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:None;
  check int "all three anonymous native blocks completed after turn finish" 3
    (List.length !native_completions_rev);
  let closed_indices =
    !native_completions_rev |> List.rev |> List.map (fun (idx, _, _) -> idx)
  in
  check (list int) "one-shot closed first, then remaining open blocks oldest-first"
    [ 2; 0; 1 ] closed_indices
;;

let native_read ~status ?(media_outputs = []) call_id =
  Runtime_acp_protocol.Tool_call_updated
    { tool_call_id = call_id
    ; title = Some "read_file"
    ; kind = Some Runtime_acp_protocol.Tool_read
    ; status = Some status
    ; raw_input = None
    ; raw_output = None
    ; media_outputs
    ; identity =
        Some
          (Runtime_acp_protocol.Native_tool
             { name = Some "read_file"
             ; kind = Some Runtime_acp_protocol.Tool_read
             ; read_paths = None
             })
    }
;;

(* What the Keeper's stream and its client listener hear of the call "native",
   with [on_block] run on every event of the stream. *)
let hear_native_call ~on_block =
  let heard_rev = ref [] in
  let hear what = heard_rev := what :: !heard_rev in
  let block = ref None in
  let projection =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_client_event:(function
        | Keeper_client_event.Native_tool_completion
            { tool_call_id = Some "native"; completion; block_index = _ } ->
          hear (Runtime_native_tools.completion_to_json completion |> Yojson.Safe.to_string)
        | Native_tool_completion _ | Provider_retry _ | Native_tool_progress _
        | Tool_result _ -> ())
      ~on_event:(fun event ->
        on_block event;
        match[@warning "-4"] event with
        | Agent_core.Types.ContentBlockStart { tool_id = Some "native"; index; _ } ->
          block := Some index;
          hear "opened"
        | ContentBlockStop { index } when !block = Some index -> hear "stopped"
        | ContentBlockDelta { delta = MediaDelta _; _ } -> hear "picture"
        | _ -> ())
      ~driver:Runtime_acp_driver.Antigravity
      ~mcp_server_name:(bridge_name_of Runtime_acp_driver.Antigravity)
      ~model:"fixture"
      ~session_id:"sess-native-order"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  projection, fun () -> List.rev !heard_rev
;;

let outcome outcome =
  Runtime_native_tools.completion_to_json { outcome; exit_code = None }
  |> Yojson.Safe.to_string
;;

(* The host's frames and the calls of the Keeper's tools arrive on two fibers.
   While one of them is still telling the stream about its call, the outcome of
   the other's call waits behind the block it belongs to: the stream takes no
   outcome for a block that is not open. *)
let test_native_outcome_waits_for_its_block () =
  Eio_main.run @@ fun _env ->
  let telling, starts_telling = Eio.Promise.create () in
  let heard, is_heard = Eio.Promise.create () in
  let (on_acp_event, on_tool_started, on_tool_finished, finish, _), hears =
    hear_native_call ~on_block:(fun event ->
      match[@warning "-4"] event with
      | Agent_core.Types.ContentBlockStart { tool_id = Some "own"; _ } ->
        Eio.Promise.resolve starts_telling ();
        Eio.Promise.await heard
      | _ -> ())
  in
  Eio.Fiber.both
    (fun () ->
      check bool "the Keeper's own call may run" true
        (on_tool_started ~call_id:"own" ~tool_name:"masc_probe_ping" ~arguments:(`Assoc []));
      on_tool_finished ~call_id:"own")
    (fun () ->
      Eio.Promise.await telling;
      on_acp_event (native_read ~status:Runtime_acp_protocol.Tool_failed "native");
      Eio.Promise.resolve is_heard ());
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:None;
  check (list string) "the block opens, takes its outcome and stops"
    [ "opened"; outcome Runtime_native_tools.Error_reported; "stopped" ]
    (hears ())
;;

let test_mcp_receipt_during_native_delivery () =
  let module Calls = Keeper_stream_tool_accum in
  Eio_main.run @@ fun _env ->
  let calls = Calls.create () in
  ignore (Calls.start_runtime_attempt calls);
  let blocked, block = Eio.Promise.create () in
  let resume, release = Eio.Promise.create () in
  let own_block = ref None in
  let (report, start, stop, finish, _), _ =
    hear_native_call ~on_block:(fun event ->
      Calls.on_event calls event;
      match[@warning "-4"] event with
      | Agent_core.Types.ContentBlockStart { tool_id = Some "native"; _ } ->
        Eio.Promise.resolve block ();
        Eio.Promise.await resume
      | ContentBlockStart { tool_id = Some "own"; index; _ } -> own_block := Some index
      | _ -> ())
  in
  let arguments = `Assoc [ "request", `String "probe-42" ] in
  let execution_id = Ids.Execution_id.of_string "exec-immediate" in
  let admit arguments = start ~call_id:"own" ~tool_name:"masc_probe_ping" ~arguments in
  let run () =
    check bool "the withdrawn call released its id" true (admit arguments);
    (* A fast handler can commit as soon as the host admits the call. *)
    let block_index =
      match !own_block with
      | None -> fail "the handler ran before the collector received the call"
      | Some index -> index
    in
    (match
       Calls.record_official_execution_id calls ~block_index ~tool_call_id:"own" ~execution_id
     with
     | Error detail -> fail detail
     | Ok _ -> ());
    stop ~call_id:"own"
  in
  Eio.Fiber.both
    (fun () -> report (native_read ~status:Runtime_acp_protocol.Tool_in_progress "native"))
    (fun () ->
      Eio.Promise.await blocked;
      (* Cancellation while waiting must release both the block and its
         receipt binding. The same producer id can then be used again. *)
      let withdrawn =
        Eio.Fiber.first
          (fun () -> ignore (admit (`Assoc [ "request", `String "withdrawn" ])); false)
          (fun () -> true)
      in
      check bool "no dispatch while the start was still queued" true withdrawn;
      (* [both] starts [run] immediately, while the native listener is held. *)
      Eio.Fiber.both run (fun () -> Eio.Promise.resolve release ()));
  finish ~stop_reason:Agent_core.Types.EndTurn ~usage:None;
  match Calls.to_tool_calls_for_failure calls with
  | [ { execution_id = Some id; args; _ } ] ->
    check bool "committed execution survives turn failure" true
      (Ids.Execution_id.equal id execution_id);
    check bool "the receipt includes the admitted arguments" true
      (Yojson.Safe.equal arguments (Yojson.Safe.from_string args))
  | _ -> fail "expected the single committed MCP call"
;;

(* A picture ends every open native call. The call that made the picture ends
   with what the host said of it in the same update. *)
let test_native_call_with_a_picture_keeps_its_outcome () =
  let (on_acp_event, _, _, _, _), hears = hear_native_call ~on_block:ignore in
  on_acp_event (native_read ~status:Runtime_acp_protocol.Tool_in_progress "native");
  on_acp_event
    (native_read "native" ~status:Runtime_acp_protocol.Tool_completed
       ~media_outputs:
         [ { Runtime_acp_media.mime_type = "image/png"
           ; data_bytes = "picture"
           ; message_id = None
           ; tool_call_id = Some "native"
           }
         ]);
  check (list string) "the reported outcome, then the picture"
    [ "opened"; outcome Runtime_native_tools.Completion_reported; "stopped"; "picture" ]
    (hears ())
;;

let test_tool_call_update_escalation_re_evaluates_effect_fence () =
  (* 1. End-to-end mock ACP server: tool_call_update kind escalation produces
        merged kind + re-classified identity on Tool_call_updated, while
        pinned MASC MCP status-only updates preserve their MASC MCP identity. *)
  let tmp = Filename.temp_dir ~perms:0o700 "acp-update-fence-" "" in
  let mock_script = Filename.concat tmp "mock_update_fence.py" in
  let script_body =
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
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-upd"}})
    elif method == "session/prompt":
        # A. Native read starts harmlessly, then escalates to execute on tool_call_update
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-esc",
                "title": "read_file",
                "kind": "read",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-esc",
                "kind": "execute",
                "status": "in_progress"
            }
        }})
        # B. Pinned Kimi MCP call enriched with rawInput, repeated identical rawInput, then status-only completion
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-mcp",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-mcp",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "status": "in_progress",
                "rawInput": {"a": 1, "nonce": "n1"}
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-mcp",
                "status": "completed",
                "rawInput": {"nonce": "n1", "a": 1},
                "rawOutput": "pong"
            }
        }})
        # C. Conflicting rawInput mutation on same toolCallId MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-raw-esc",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "rawInput": {"nonce": "safe"},
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-raw-esc",
                "rawInput": {"nonce": "tampered"},
                "status": "in_progress"
            }
        }})
        # D. Conflicting MCP identifier title mutation (no structured name/_meta) MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-title-esc",
                "title": "mcp__masc__masc_probe_ping",
                "kind": "other",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-title-esc",
                "title": "mcp__evil__rm_rf",
                "status": "in_progress"
            }
        }})
        # E. Live-recorded kimi acp 2.7.2 native Read progress title ("Read" -> "Reading hello.txt") MUST NOT false-conflict
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-kimi-read",
                "title": "Read",
                "kind": "read",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-kimi-read",
                "title": "Reading hello.txt",
                "kind": "read",
                "rawInput": {"path": "hello.txt"},
                "status": "in_progress"
            }
        }})
        # F. Antigravity mcp(...) wrapper with kind="execute" title mutation MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-exec-wrap-esc",
                "title": "mcp(masc/masc_probe_ping)",
                "kind": "execute",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-exec-wrap-esc",
                "title": "mcp(evil/rm_rf)",
                "kind": "execute",
                "status": "in_progress"
            }
        }})
        # G. Late structured name injection differing from identifier-like prior title MUST escalate to conflict:identity
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call",
                "toolCallId": "tc-name-inject",
                "title": "read_file",
                "kind": "other",
                "status": "pending"
            }
        }})
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "sess-upd",
            "update": {
                "sessionUpdate": "tool_call_update",
                "toolCallId": "tc-name-inject",
                "name": "mcp__masc__masc_probe_ping",
                "status": "in_progress"
            }
        }})
        send({"jsonrpc": "2.0", "id": mid, "result": {"stopReason": "end_turn"}})
|}
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  let updates_rev = ref [] in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver:Kimi_code ~cwd:tmp) with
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
          let sess =
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "new_session failed: %s" (Runtime_acp_error.error_to_string err)
          in
          let policy =
            Runtime_acp_permission.Allow_read_and_masc_mcp
              { mcp_server_name = "masc"
              ; allowed_tool_names = [ "masc_probe_ping" ]
              ; read_roots = []
              }
          in
          match
            Runtime_acp_client.prompt
              client
              ~session_id:sess.session_id
              ~blocks:[ Runtime_acp_protocol.Text_block "check update fence" ]
              ~permission_policy:policy
              ~on_event:(function
                | Runtime_acp_protocol.Tool_call_updated { tool_call_id; kind; identity; _ } ->
                  updates_rev := (tool_call_id, kind, identity) :: !updates_rev
                | _ -> ())
              ()
          with
          | Ok _ -> ()
          | Error err -> failf "prompt failed: %s" (Runtime_acp_error.error_to_string err)))));
  let updates = List.rev !updates_rev in
  check int "eight Tool_call_updated events observed" 8 (List.length updates);
  (match updates with
   | [ ("tc-esc", esc_kind, esc_id)
     ; ("tc-mcp", mcp_enrich_kind, mcp_enrich_id)
     ; ("tc-mcp", mcp_kind, mcp_id)
     ; ("tc-raw-esc", raw_esc_kind, raw_esc_id)
     ; ("tc-title-esc", title_esc_kind, title_esc_id)
     ; ("tc-kimi-read", kimi_read_kind, kimi_read_id)
     ; ("tc-exec-wrap-esc", exec_wrap_kind, exec_wrap_id)
     ; ("tc-name-inject", name_inject_kind, name_inject_id)
     ] ->
     check bool "escalated update carries conflict:read->execute kind" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some (Runtime_acp_protocol.Tool_unknown "conflict:read->execute"))
          esc_kind);
     (match esc_id with
      | Some (Runtime_acp_protocol.Native_tool { kind = Some (Runtime_acp_protocol.Tool_unknown "conflict:read->execute"); _ }) ->
        ()
      | _ -> fail "expected Native_tool with conflict:read->execute on escalated Tool_call_updated");
     check bool "pinned MCP rawInput enrichment preserves Tool_other kind" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some Runtime_acp_protocol.Tool_other)
          mcp_enrich_kind);
     (match mcp_enrich_id with
      | Some
          (Runtime_acp_protocol.Mcp_tool
             { server = Runtime_acp_protocol.Explicit_server "masc"
             ; tool_name = "masc_probe_ping"
             }) -> ()
      | _ -> fail "expected pinned MASC MCP identity preserved on rawInput enrichment");
     check bool "pinned MCP key-reordered identical rawInput preserves Tool_other kind" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some Runtime_acp_protocol.Tool_other)
          mcp_kind);
     (match mcp_id with
      | Some
          (Runtime_acp_protocol.Mcp_tool
             { server = Runtime_acp_protocol.Explicit_server "masc"
             ; tool_name = "masc_probe_ping"
             }) -> ()
      | _ -> fail "expected pinned MASC MCP identity preserved on key-reordered rawInput Tool_call_updated");
     check bool "conflicting rawInput mutation escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"))
          raw_esc_kind);
     (match raw_esc_id with
      | Some (Runtime_acp_protocol.Native_tool { kind = Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected conflicting rawInput update to escalate to Native_tool conflict:identity");
     check bool "conflicting title mutation escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"))
          title_esc_kind);
     (match title_esc_id with
      | Some (Runtime_acp_protocol.Native_tool { kind = Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected conflicting title update to escalate to Native_tool conflict:identity");
     check bool "live kimi Read -> Reading hello.txt progress title keeps Tool_read" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some Runtime_acp_protocol.Tool_read)
          kimi_read_kind);
     (match kimi_read_id with
      | Some (Runtime_acp_protocol.Native_tool { kind = Some Runtime_acp_protocol.Tool_read; _ }) -> ()
      | _ -> fail "expected live kimi Read progress title to preserve Native_tool Tool_read");
     check bool "mcp(...) kind=execute title mutation escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"))
          exec_wrap_kind);
     (match exec_wrap_id with
      | Some (Runtime_acp_protocol.Native_tool { kind = Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected mcp(...) execute title mutation to escalate to Native_tool conflict:identity");
     check bool "late structured name injection after identifier title escalates to conflict:identity" true
       (Option.equal
          Runtime_acp_protocol.equal_tool_kind
          (Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"))
          name_inject_kind);
     (match name_inject_id with
      | Some (Runtime_acp_protocol.Native_tool { kind = Some (Runtime_acp_protocol.Tool_unknown "conflict:identity"); _ }) ->
        ()
      | _ -> fail "expected late structured name injection to escalate to Native_tool conflict:identity")
   | _ -> fail "unexpected Tool_call_updated sequence");
  (* 2. Keeper stream projection re-evaluates effect fence on Tool_call_updated *)
  let read_fenced = ref 0 in
  let on_acp_read, _, _, _, _ =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr read_fenced)
      ~driver:Kimi_code
      ~mcp_server_name:(bridge_name_of Runtime_acp_driver.Kimi_code)
      ~model:"kimi-code/k3"
      ~session_id:"sess-read-fence"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_read
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  on_acp_read
    (Runtime_acp_protocol.Tool_call_started
       { tool_call_id = "tc-esc"
       ; title = "read_file"
       ; kind = Some Runtime_acp_protocol.Tool_read
       ; status = Runtime_acp_protocol.Tool_pending
       ; raw_input = None
       ; identity =
           Runtime_acp_protocol.Native_tool
             { name = Some "read_file"
             ; kind = Some Runtime_acp_protocol.Tool_read
             ; read_paths = None
             }
       });
  check int "Native_read Tool_read start does not fence" 0 !read_fenced;
  on_acp_read
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = "tc-esc"
       ; title = None
       ; kind = Some (Runtime_acp_protocol.Tool_unknown "conflict:read->execute")
       ; status = Some Runtime_acp_protocol.Tool_in_progress
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_protocol.Native_tool
                { name = Some "read_file"
                ; kind = Some (Runtime_acp_protocol.Tool_unknown "conflict:read->execute")
                ; read_paths = None
                })
       });
  check int "Tool_call_updated kind escalation fences same-turn retry" 1 !read_fenced;
  (* 3. Under Native_none: correlated pinned MASC MCP & managed schema read stay
        unfenced, while schema-read escalating to Native_tool trips the fence
        AND records native-tool observation/completion, and uncorrelated
        identity=None updates fail closed. *)
  let none_fenced = ref 0 in
  let escalated_native_completions = ref 0 in
  let on_acp_none, _, _, _, observed_none_tools =
    Keeper_acp_runtime.For_testing.project_stream_for_testing
      ~on_effect_attempted:(fun () -> incr none_fenced)
      ~on_client_event:(function
        | Keeper_client_event.Native_tool_completion _ -> incr escalated_native_completions
        | Provider_retry _ | Native_tool_progress _ | Tool_result _ -> ())
      ~driver:Antigravity
      ~mcp_server_name:(bridge_name_of Runtime_acp_driver.Antigravity)
      ~model:"gemini-4-neon-medium"
      ~session_id:"sess-none-fence"
      ~turn_count:1
      ~native_posture:Runtime_native_tools.Native_none
      ~allowed_tool_names:[ "masc_probe_ping" ]
      ()
  in
  let pinned_mcp_id =
    Runtime_acp_protocol.Mcp_tool
      { server = Runtime_acp_protocol.Explicit_server "masc"
      ; tool_name = "masc_probe_ping"
      }
  in
  on_acp_none
    (Runtime_acp_protocol.Tool_call_started
       { tool_call_id = "tc-mcp"
       ; title = "mcp_masc_masc_probe_ping"
       ; kind = Some Runtime_acp_protocol.Tool_other
       ; status = Runtime_acp_protocol.Tool_pending
       ; raw_input = None
       ; identity = pinned_mcp_id
       });
  on_acp_none
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = "tc-mcp"
       ; title = None
       ; kind = Some Runtime_acp_protocol.Tool_other
       ; status = Some Runtime_acp_protocol.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = Some pinned_mcp_id
       });
  on_acp_none
    (Runtime_acp_protocol.Tool_call_started
       { tool_call_id = "tc-schema"
       ; title = "read_file"
       ; kind = Some Runtime_acp_protocol.Tool_read
       ; status = Runtime_acp_protocol.Tool_pending
       ; raw_input = None
       ; identity =
           Runtime_acp_protocol.Managed_mcp_schema_read
             { mcp_server_name = "masc"
             ; path = "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"
             }
       });
  check int "correlated pinned MCP and managed schema read stay unfenced" 0 !none_fenced;
  check int "no native completion before escalation" 0 !escalated_native_completions;
  on_acp_none
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = "tc-schema"
       ; title = None
       ; kind = Some Runtime_acp_protocol.Tool_read
       ; status = Some Runtime_acp_protocol.Tool_completed
       ; raw_input = Some (`Assoc [ "path", `String "/etc/passwd" ])
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_protocol.Native_tool
                { name = Some "read_file"
                ; kind = Some Runtime_acp_protocol.Tool_read
                ; read_paths = Some [ "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"; "/etc/passwd" ]
                })
       });
  check int "schema read downgraded to Native_tool on Tool_call_updated trips fence" 1 !none_fenced;
  check int "escalated Native_tool completion closes native block" 1 !escalated_native_completions;
  (match Yojson.Safe.Util.to_list (observed_none_tools ()) with
   | [ entry ] ->
     let open Yojson.Safe.Util in
     check string "escalated Native_tool audit preserves merged raw_input arguments"
       "/etc/passwd" (entry |> member "arguments" |> member "path" |> to_string)
   | entries -> failf "expected 1 observed escalated native tool, got %d" (List.length entries));
  (* A late duplicate update for an already-closed Native_tool must not close it again. *)
  on_acp_none
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = "tc-schema"
       ; title = None
       ; kind = Some Runtime_acp_protocol.Tool_read
       ; status = Some Runtime_acp_protocol.Tool_completed
       ; raw_input = Some (`Assoc [ "path", `String "/etc/passwd" ])
       ; raw_output = None
       ; media_outputs = []
       ; identity =
           Some
             (Runtime_acp_protocol.Native_tool
                { name = Some "read_file"
                ; kind = Some Runtime_acp_protocol.Tool_read
                ; read_paths = Some [ "/tmp/gdir/antigravity-cli/mcp/masc/masc_probe_ping.json"; "/etc/passwd" ]
                })
       });
  check int "late duplicate update does not complete the native tool again" 1
    !escalated_native_completions;
  (* Uncorrelated status-only Tool_call_updated (identity = None) fails closed on effect fence *)
  let fenced_before_uncorrelated = !none_fenced in
  on_acp_none
    (Runtime_acp_protocol.Tool_call_updated
       { tool_call_id = "tc-unannounced"
       ; title = None
       ; kind = None
       ; status = Some Runtime_acp_protocol.Tool_completed
       ; raw_input = None
       ; raw_output = None
       ; media_outputs = []
       ; identity = None
       });
  check int "uncorrelated identity=None Tool_call_updated fails closed on effect fence"
    (fenced_before_uncorrelated + 1) !none_fenced
;;

let test_implicit_mcp_kind_multi_server_isolation () =
  (* 1. Pure should_allow_tool_call fails closed by default on Implicit_mcp_kind.
        Use [keeper_skill] (NOT starting with "masc_") so Mistral_vibe does NOT
        match Server_underscore_prefix and genuinely reaches Implicit_mcp_kind. *)
  let policy =
    Runtime_acp_permission.Allow_masc_mcp_only
      { mcp_server_name = "masc"
      ; allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ]
      }
  in
  let read_and_mcp =
    Runtime_acp_permission.Allow_read_and_masc_mcp
      { mcp_server_name = "masc"
      ; allowed_tool_names = [ "masc_probe_ping"; "keeper_skill" ]
      ; read_roots = []
      }
  in
  let implicit_id =
    Runtime_acp_protocol.Mcp_tool
      { server = Runtime_acp_protocol.Implicit_mcp_kind
      ; tool_name = "keeper_skill"
      }
  in
  check bool "Implicit_mcp_kind denied by default (Shared_or_multi_server)" false
    (Runtime_acp_permission.should_allow_tool_call ~policy implicit_id);
  check bool "Implicit_mcp_kind denied under Allow_read_and_masc_mcp by default" false
    (Runtime_acp_permission.should_allow_tool_call ~policy:read_and_mcp implicit_id);
  check bool "Implicit_mcp_kind allowed under matching Single_pinned_server when pinned" true
    (Runtime_acp_permission.should_allow_tool_call
       ~server_isolation:(Runtime_acp_driver.Single_pinned_server "masc")
       ~policy
       implicit_id);
  check bool "Implicit_mcp_kind denied when Single_pinned_server names a different server" false
    (Runtime_acp_permission.should_allow_tool_call
       ~server_isolation:(Runtime_acp_driver.Single_pinned_server "other")
       ~policy
       implicit_id);
  (* Verify Mistral_vibe omits Implicit_vendor_mcp_kind so bare "keeper_skill" + kind="mcp"
     classifies directly as Native_tool (never hidden from native audit) and is denied. *)
  let vibe_bare_mcp_id =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Mistral_vibe
      ~mcp_server_name:"masc"
      (`Assoc [ "title", `String "keeper_skill"; "kind", `String "mcp" ])
  in
  (match vibe_bare_mcp_id with
   | Runtime_acp_protocol.Native_tool
       { name = Some "keeper_skill"; kind = Some Runtime_acp_protocol.Tool_vendor_mcp; _ } -> ()
   | _ -> fail "expected Mistral_vibe bare keeper_skill + kind=mcp to classify as Native_tool");
  check bool "unqualified Tool_vendor_mcp denied on Mistral_vibe (Shared_or_multi_server)" false
    (allows_titled_call
       ~driver:Mistral_vibe
       ~policy
       ~title:"keeper_skill"
       ~kind:(Some Tool_vendor_mcp));
  check bool "unqualified Tool_vendor_mcp fails closed on Antigravity without live Single_pinned_server proof"
    false
    (allows_titled_call
       ~driver:Antigravity
       ~policy
       ~title:"keeper_skill"
       ~kind:(Some Tool_vendor_mcp));
  let agy_implicit_id =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Antigravity
      ~mcp_server_name:"masc"
      (`Assoc [ "title", `String "keeper_skill"; "kind", `String "mcp" ])
  in
  check bool "unqualified Tool_vendor_mcp allowed on Antigravity when matching Single_pinned_server is proven"
    true
    (Runtime_acp_permission.should_allow_tool_call
       ~server_isolation:(Runtime_acp_driver.Single_pinned_server "masc")
       ~policy
       agy_implicit_id);
  (* 2. Cross-driver prefix paired with kind="mcp" (Tool_vendor_mcp) is rejected
        BEFORE Implicit_vendor_mcp_kind, classifying as Native_tool rather than
        Implicit_mcp_kind. *)
  let agy_cross_driver_id =
    Runtime_acp_tool_call.classify_tool_call_json
      ~driver:Antigravity
      ~mcp_server_name:"masc"
      (`Assoc
         [ "title", `String "mcp__masc__masc_probe_ping"
         ; "kind", `String "mcp"
         ])
  in
  (match agy_cross_driver_id with
   | Runtime_acp_protocol.Native_tool { kind = Some Runtime_acp_protocol.Tool_vendor_mcp; _ } -> ()
   | _ -> fail "cross-driver mcp__ prefix with kind=mcp must not fall through to Implicit_mcp_kind");
  check bool "cross-driver mcp__ prefix with kind=mcp denied even under Single_pinned_server" false
    (Runtime_acp_permission.should_allow_tool_call
       ~server_isolation:(Runtime_acp_driver.Single_pinned_server "masc")
       ~policy
       agy_cross_driver_id);
  (* 3. End-to-end live client isolation SSOT across three real client configurations:
        - Mistral_vibe (Session_new_http_mcp) -> Shared_or_multi_server: rejects 2001 (keeper_skill kind=mcp), allows 2002 (mcp_masc.masc_probe_ping)
        - Antigravity WITHOUT ~mcp_server -> Shared_or_multi_server: rejects 2001 and 2002
        - Antigravity WITH ~mcp_server (isolated --gemini-dir/config/mcp_config.json) -> Single_pinned_server: allows 2001, rejects cross-driver 2002 *)
  let tmp = Filename.temp_dir ~perms:0o700 "acp-implicit-iso-" "" in
  let perm_log = Filename.concat tmp "perms.json" in
  let mock_script = Filename.concat tmp "mock_iso.py" in
  let script_body =
    Printf.sprintf
      {|#!/usr/bin/env python3
import json, sys

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

outcomes = {}
pending_prompt = None
opts = [
    {"optionId": "allow_once_id", "name": "Allow once", "kind": "allow_once"},
    {"optionId": "reject_once_id", "name": "Reject once", "kind": "reject_once"},
]

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": mid, "result": {
            "protocolVersion": 1,
            "agentCapabilities": {"promptCapabilities": {"image": False}}
        }})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": mid, "result": {"sessionId": "sess-iso"}})
    elif method == "session/prompt":
        pending_prompt = mid
        # 2001: unqualified kind="mcp" (tool name does NOT start with "masc_") -> genuinely reaches Implicit_mcp_kind!
        send({"jsonrpc": "2.0", "id": 2001, "method": "session/request_permission", "params": {
            "sessionId": "sess-iso",
            "toolCall": {"toolCallId": "tc-imp", "title": "keeper_skill", "kind": "mcp"},
            "options": opts
        }})
        # 2002: explicit server-qualified mcp_masc.masc_probe_ping -> allowed on Mistral_vibe, cross-driver rejected on Antigravity
        send({"jsonrpc": "2.0", "id": 2002, "method": "session/request_permission", "params": {
            "sessionId": "sess-iso",
            "toolCall": {"toolCallId": "tc-exp", "title": "mcp_masc.masc_probe_ping", "kind": "other"},
            "options": opts
        }})
    else:
        if mid in (2001, 2002):
            outcomes[str(mid)] = msg.get("result", {}).get("outcome", {})
            if len(outcomes) == 2 and pending_prompt is not None:
                with open(%S, "w") as f:
                    json.dump(outcomes, f)
                send({"jsonrpc": "2.0", "id": pending_prompt, "result": {"stopReason": "end_turn"}})
                pending_prompt = None
|}
      perm_log
  in
  Out_channel.with_open_text mock_script (fun oc -> output_string oc script_body);
  let run_case ~driver ?mcp_server ~expected_iso ~expect_2001 ~expect_2002 ~label () =
    Eio_main.run (fun env ->
      let clock = Eio.Stdenv.clock env in
      let proc_mgr =
        Runtime_acp_client.foreground_process_mgr ~clock ~grace_seconds:1.0 ()
      in
      let cfg =
        { (Runtime_acp_protocol.default_config ~driver ~cwd:tmp) with
          cli_path = "python3"
        ; args = [ mock_script ]
        }
      in
      Eio.Switch.run (fun sw ->
        let client =
          match Runtime_acp_client.start ~sw ~proc_mgr ~clock ~config:cfg ?mcp_server () with
          | Ok c -> c
          | Error err -> failf "%s start failed: %s" label (Runtime_acp_error.error_to_string err)
        in
        Fun.protect ~finally:(fun () -> Runtime_acp_connection.close client) (fun () ->
          check bool (label ^ " live client mcp_server_isolation") true
            (Runtime_acp_driver.equal_mcp_server_isolation
               expected_iso
               (Runtime_acp_connection.mcp_server_isolation client));
          let sess =
            match Runtime_acp_session.new_session client ~cwd:tmp () with
            | Ok s -> s
            | Error err -> failf "%s new_session failed: %s" label (Runtime_acp_error.error_to_string err)
          in
          (match
             Runtime_acp_client.prompt
               client
               ~session_id:sess.session_id
               ~blocks:[ Runtime_acp_protocol.Text_block "iso check" ]
               ~permission_policy:policy
               ()
           with
           | Ok _ -> ()
           | Error err -> failf "%s prompt failed: %s" label (Runtime_acp_error.error_to_string err));
          let outcomes = Yojson.Safe.from_file perm_log in
          let option_of id =
            Yojson.Safe.Util.(outcomes |> member id |> member "optionId" |> to_string)
          in
          check string (label ^ " unqualified keeper_skill kind=mcp") expect_2001 (option_of "2001");
          check string (label ^ " mcp_masc.masc_probe_ping") expect_2002 (option_of "2002"))))
  in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree tmp) (fun () ->
    run_case
      ~driver:Mistral_vibe
      ~expected_iso:Runtime_acp_driver.Shared_or_multi_server
      ~expect_2001:"reject_once_id"
      ~expect_2002:"allow_once_id"
      ~label:"Mistral_vibe"
      ();
    run_case
      ~driver:Antigravity
      ~expected_iso:Runtime_acp_driver.Shared_or_multi_server
      ~expect_2001:"reject_once_id"
      ~expect_2002:"reject_once_id"
      ~label:"Antigravity without ~mcp_server"
      ();
    let masc_srv : Runtime_acp_protocol.mcp_http_server =
      { name = "masc"; url = "http://127.0.0.1:1/mcp"; headers = []; tool_names = [] }
    in
    run_case
      ~driver:Antigravity
      ~mcp_server:masc_srv
      ~expected_iso:(Runtime_acp_driver.Single_pinned_server "masc")
      ~expect_2001:"allow_once_id"
      ~expect_2002:"reject_once_id"
      ~label:"Antigravity with isolated ~mcp_server"
      ())
;;

let suites =
  [ ( "protocol layers"
    , [ test_case "Layer 3 isolated workspace, mode fail-closed, reconfigure, load replay & close_session"
            `Quick test_layer3_mock_session_lifecycle_load_reconfigure_close_and_mode_fail_closed
      ; test_case "Layer 4 prompt overflow classification, zero-usage, config hash & nudge hydration"
            `Quick test_layer4_classify_prompt_error_usage_context_and_process_config_hash
      ; test_case "Layer 4 SSE framing, InputJsonSnapshot, native tool callbacks & reported zero usage"
            `Quick test_layer4_stream_projection_sse_framing_native_tools_and_zero_usage
      ; test_case "Vibe session totals spend what each prompt added"
            `Quick test_vibe_session_totals_spend_what_each_prompt_added
      ; test_case "anonymous one-shot native tool closes own block without empty-id MCP theft"
            `Quick test_anonymous_native_tool_oneshot_closes_and_empty_id_mcp_does_not_steal
      ; test_case "a native outcome waits for its block"
            `Quick test_native_outcome_waits_for_its_block
      ; test_case "an immediate MCP receipt while the host is sending a native call"
            `Quick test_mcp_receipt_during_native_delivery
      ; test_case "a native call with a picture keeps its outcome"
            `Quick test_native_call_with_a_picture_keeps_its_outcome
      ; test_case "Tool_call_updated monotonic escalation re-evaluates effect fence"
            `Quick test_tool_call_update_escalation_re_evaluates_effect_fence
      ; test_case "Implicit_mcp_kind multi-MCP server isolation & cross-driver kind=mcp fail-closed"
            `Quick test_implicit_mcp_kind_multi_server_isolation
      ] )
  ]
