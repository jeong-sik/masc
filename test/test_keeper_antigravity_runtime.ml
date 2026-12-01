(* A start of Antigravity, by the access the suite publishes first. *)
let antigravity_host () =
  Masc_test_deps.host_account Runtime_account_access.Antigravity

open Alcotest
open Masc

let carried_digest = function
  | Model_input_front.At_atom digest -> digest
  | Model_input_front.After_history _ | Model_input_front.Empty_history ->
    Alcotest.fail "expected a nonempty carried window"
;;

let shell_quote value =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' value) ^ "'"
;;

let temp_workspace () =
  let path = Filename.temp_file "masc-keeper-antigravity-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let cleanup_tree root =
  try Fs_compat.remove_tree root with
  | _ -> ()
;;

let write_file ~mode path contents =
  let output = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out_noerr output)
    (fun () -> output_string output contents);
  Unix.chmod path mode
;;

let account_owner ~base_path =
  Runtime_antigravity_home.keeper_owner_leaf ~keeper_name:"antigravity-fixture"
    ~oauth_source:(Filename.concat base_path "operator-oauth-token")
;;

let account_store ~base_path =
  Filename.concat (Common.masc_dir_from_base_path ~base_path) "official-clients/antigravity"
  |> fun root -> Filename.concat root (account_owner ~base_path)
;;

let prepared_account_home ~base_path =
  match Runtime_antigravity_home.prepare ~host:(antigravity_host ())
      ~runtime_root:(Common.masc_dir_from_base_path ~base_path)
      ~owner_leaf:(account_owner ~base_path)
      ~oauth_source:(Filename.concat base_path "operator-oauth-token") with
  | Ok home -> home
  | Error error -> fail (Runtime_antigravity_home.error_to_string error)
;;

let fixture_script_with_tools ~result_status ~argument_reader ~base_path =
  let path = Filename.concat base_path "agy-fixture.sh" in
  let prompt_path = Filename.concat base_path "antigravity-prompt.txt" in
  let script =
    Printf.sprintf
      {|#!/bin/sh
set -eu
test "$(dirname "$HOME")" = %s
printf '%%s\n' "$HOME" > %s
test -f "$HOME/.gemini/antigravity-cli/antigravity-oauth-token"
test -f "$HOME/.gemini/config/mcp_config.json"
python3 - <<'POLICY'
import json, os
with open(os.path.join(os.environ["HOME"], ".gemini/antigravity-cli/settings.json")) as f:
    permissions = json.load(f)["permissions"]
cwd = os.getcwd()
home = os.environ["HOME"]
assert permissions["allow"] == ["mcp(masc/*)", "read_file(" + home + "/.gemini/antigravity-cli/mcp/masc)", "read_file(" + cwd + ")"]
assert "read_file(*)" not in permissions["deny"]
assert "read_file(" + home + "/.gemini/config)" in permissions["deny"]
assert "read_file(" + home + "/.gemini/antigravity-cli/antigravity-oauth-token)" in permissions["deny"]
assert "write_file(*)" in permissions["deny"]
assert "command(*)" in permissions["deny"]
assert "unsandboxed(*)" not in permissions["deny"]
POLICY
conversation=conversation-antigravity-fixture
turns=1
resuming=0
turn_counter="$HOME/fixture-vendor-turn-count"
mode=
sandbox=0
slash_commands_disabled=0
new_project=0
expect_mode=0
for arg in "$@"; do
  if [ "$expect_mode" -eq 1 ]; then
    mode="$arg"
    expect_mode=0
    continue
  fi
  case "$arg" in
    --mode) expect_mode=1 ;;
    --sandbox) sandbox=1 ;;
    --disable-slash-commands) slash_commands_disabled=1 ;;
    --new-project) new_project=1 ;;
    --conversation) expect_conversation=1 ;;
    conversation-antigravity-fixture) resuming=1 ;;
  esac
done
test "$expect_mode" -eq 0
test "$mode" = plan
test "$sandbox" -eq 1
test "$slash_commands_disabled" -eq 1
if [ "$resuming" -eq 1 ]; then
  previous_turns=$(cat "$turn_counter")
  if [ "$previous_turns" -eq 1 ]; then turns=73; else turns=$((previous_turns + 1)); fi
fi
if [ "$turns" -eq 1 ]; then test "$new_project" -eq 1; else test "$new_project" -eq 0; fi
cat > %s
printf '{"event":"init","conversation_id":"%%s","init":{"model":"gemini-fixture","cwd":%s,"tools":["call_mcp_tool"],"permission_mode":"always-proceed"}}\n' "$conversation"
python3 - <<'PY'
import json
import os
import urllib.request

with open(os.path.join(os.environ["HOME"], ".gemini", "config", "mcp_config.json"), encoding="utf-8") as handle:
    server = json.load(handle)["mcpServers"]["masc"]

headers = dict(server["headers"])
headers["Content-Type"] = "application/json"
headers["Accept"] = "application/json, text/event-stream"

def post(message, protocol=None):
    current = dict(headers)
    if protocol is not None:
        current["MCP-Protocol-Version"] = protocol
    request = urllib.request.Request(
        server["url"],
        data=json.dumps(message).encode(),
        headers=current,
        method="POST",
    )
    with urllib.request.urlopen(request, timeout=10) as response:
        body = response.read()
        return None if not body else json.loads(body)

version = "2025-11-25"
post({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":version,"capabilities":{},"clientInfo":{"name":"agy-fixture","version":"1"}}})
post({"jsonrpc":"2.0","method":"notifications/initialized","params":{}}, version)
tools = post({"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}, version)
assert sorted(tool["name"] for tool in tools["result"]["tools"]) == %s
# RFC-0490 L4: masc leaves tools lazy so agy exposes every schema on demand instead of dropping large eager tools past ~62 KB.
assert "tools" not in server, server.get("tools")
called = post({"jsonrpc":"2.0","id":"call-1","method":"tools/call","params":{"name":"masc_probe","arguments":{"marker":"from-antigravity"}}}, version)
assert called["result"]["content"][0]["text"] == "MASC_TOOL_RESULT"
PY
printf '{"event":"step_update","step_update":{"conversation_id":"%%s","step_index":0,"state":"DONE","step_type":"system_message"}}\n' "$conversation"
printf '{"event":"step_update","step_update":{"conversation_id":"%%s","step_index":1,"state":"ACTIVE","step_type":"tool","tool_name":"call_mcp_tool"}}\n' "$conversation"
printf '{"event":"step_update","step_update":{"conversation_id":"%%s","step_index":1,"state":"DONE","step_type":"tool","tool_name":"call_mcp_tool"}}\n' "$conversation"
printf '%%s\n' "$turns" > "$turn_counter"
printf '{"event":"result","result":{"conversation_id":"%%s","status":%s,"response":"MASC_ANTIGRAVITY_KEEPER_OK","error":null,"num_turns":%%d,"usage":{"input_tokens":12,"output_tokens":4,"thinking_tokens":1,"cache_read_tokens":40,"total_tokens":16}}}\n' "$conversation" "$turns"
|}
      (shell_quote
         (account_store ~base_path))
      (shell_quote (Filename.concat base_path "antigravity-selected-home"))
      (shell_quote prompt_path)
      (Yojson.Safe.to_string (`String (Env_config_core.strip_trailing_slashes
         (Filename.concat base_path
           (Keeper_sandbox.host_root_rel_of_profile Keeper_types_profile_sandbox.Docker
             "antigravity-fixture")))))
      (Yojson.Safe.to_string (`List (List.map (fun name -> `String name)
         (if argument_reader then ["keeper_artifact_read";"masc_probe"] else ["masc_probe"]))))
      (Yojson.Safe.to_string (`String result_status))
  in
  write_file ~mode:0o700 path script;
  path
;;

let fixture_script ~base_path =
  fixture_script_with_tools ~result_status:"SUCCESS" ~argument_reader:false ~base_path
;;

let blank_then_success_fixture_script ~base_path =
  let path = Filename.concat base_path "agy-blank-then-success.sh" in
  let invocation_path = Filename.concat base_path "antigravity-invocation" in
  let script =
    Printf.sprintf
      {|#!/bin/sh
set -eu
test "$(dirname "$HOME")" = %s
case " $* " in *" --new-project "*) ;; *) exit 96 ;; esac
case " $* " in *" --conversation "*) exit 97 ;; esac
cat >/dev/null
if [ -e %s ]; then
  conversation=conversation-recovered
  response=MASC_ANTIGRAVITY_RECOVERED
else
  : > %s
  conversation=conversation-blank
  response='   '
fi
printf '{"event":"init","conversation_id":"%%s","init":{"model":"gemini-fixture","cwd":%s,"tools":[],"permission_mode":"always-proceed"}}\n' "$conversation"
printf '{"event":"result","result":{"conversation_id":"%%s","status":"SUCCESS","response":"%%s","error":null,"num_turns":1,"usage":{"input_tokens":12,"output_tokens":4,"thinking_tokens":1,"cache_read_tokens":40,"total_tokens":16}}}\n' "$conversation" "$response"
|}
      (shell_quote
         (account_store ~base_path))
      (shell_quote invocation_path)
      (shell_quote invocation_path)
      (Yojson.Safe.to_string (`String (Env_config_core.strip_trailing_slashes
         (Filename.concat base_path
           (Keeper_sandbox.host_root_rel_of_profile Keeper_types_profile_sandbox.Docker
             "antigravity-fixture")))))
  in
  write_file ~mode:0o700 path script;
  path
;;

let runtime_toml_with_turn_timeout ~turn_timeout_s ~cli_path ~oauth_source =
  Printf.sprintf
    {|[providers.antigravity]
protocol = "antigravity-cli"
command = %S
is-non-interactive = true
timeout-s = 30.0

[providers.antigravity.credentials]
type = "file"
path = %S

[models.gemini]
api-name = "gemini-fixture"
max-context = 524288
%s

[antigravity.gemini]

[runtime]
default = "antigravity.gemini"
|}
    cli_path
    oauth_source
    (match turn_timeout_s with
     | None -> ""
     | Some seconds -> Printf.sprintf "turn-timeout-s = %g" seconds)
;;

let runtime_toml ~cli_path ~oauth_source =
  runtime_toml_with_turn_timeout ~turn_timeout_s:None ~cli_path ~oauth_source
;;

let keeper_response_text (result : Runtime_agent.run_result) =
  result.response.content
  |> List.filter_map (function Llm_provider.Types.Text text -> Some text | _ -> None)
  |> String.concat ""
;;

let seed_ambiguous_resumed_session ~base_path ~tool =
  let module Store = Keeper_official_client_session_store in
  let owner_epoch = "11111111-1111-4111-8111-111111111111" in
  let runtime_id = "antigravity.gemini" in
  let tool_surface_sha256 =
    Store.tool_surface_sha256
      ~account_home:(Runtime_antigravity_home.home_dir (prepared_account_home ~base_path))
      ~native_posture:Runtime_native_tools.antigravity_default
      [ tool ]
  in
  let claimed =
    Store.claim
      ~base_path
      ~keeper_name:"antigravity-fixture"
      ~expected:None
      ~client_kind:Antigravity
      ~owner_epoch
      ~runtime_id
      ~tool_surface_sha256
      ~updated_at:1.0
    |> Result.get_ok
  in
  let active =
    Store.mark_active
      ~base_path
      ~keeper_name:"antigravity-fixture"
      ~expected:claimed
      ~session_id:"conversation-stale"
      ~updated_at:2.0
    |> Result.get_ok
  in
  let starting =
    Store.mark_turn_starting
      ~base_path
      ~keeper_name:"antigravity-fixture"
      ~expected:active
      ~session_id:"conversation-stale"
      ~updated_at:3.0
    |> Result.get_ok
  in
  let inflight =
    Store.mark_turn_started
      ~base_path
      ~keeper_name:"antigravity-fixture"
      ~expected:starting
      ~session_id:"conversation-stale"
      ~turn_id:"conversation-stale:ordinal:1"
      ~turn_count:1
      ~updated_at:4.0
    |> Result.get_ok
  in
  let settled =
    Store.settle
      ~base_path
      ~keeper_name:"antigravity-fixture"
      ~expected:inflight
      ~session_id:"conversation-stale"
      ~turn_id:"conversation-stale:ordinal:1"
      ~updated_at:5.0
    |> Result.get_ok
  in
  let resumed =
    Store.claim
      ~base_path
      ~keeper_name:"antigravity-fixture"
      ~expected:(Some settled)
      ~client_kind:Antigravity
      ~owner_epoch
      ~runtime_id
      ~tool_surface_sha256
      ~updated_at:6.0
    |> Result.get_ok
  in
  Store.require_recovery
    ~base_path
    ~keeper_name:"antigravity-fixture"
    ~expected:resumed
    ~failure:Protocol_failed
    ~detail:"provider conversation advanced without a local settlement"
    ~required_at:7.0
  |> Result.get_ok
  |> ignore
;;

let test_keeper_projects_mcp_tool_and_settles () =
  let base_path = temp_workspace () |> Unix.realpath in
  let workspace_key = Prompt_names.keeper_antigravity_workspace_shared in
  let workspace_template = "MANAGED_SHARED_WORKSPACE {{host_workspace}} / {{keeper_workspace}}" in
  let directory_label_key = Prompt_names.keeper_antigravity_additional_directories_label in
  let install_workspace_guidance () =
    List.iter (fun (key, text) -> match Prompt_registry.set_override key text with
      | Ok () -> () | Error detail -> fail detail)
      [workspace_key, workspace_template; directory_label_key, "MANAGED_EXTRA_DIRS"] in
  install_workspace_guidance ();
  Fun.protect
    ~finally:(fun () ->
      List.iter Prompt_registry.clear_prompt_override [workspace_key; directory_label_key];
      cleanup_tree base_path)
    (fun () ->
      let mascot_root = Filename.concat base_path ".masc" in
      Unix.mkdir mascot_root 0o700;
      (* #36066: the runtime resolves the keeper's native posture from its
         declaration before any turn, so the fixture keeper is declared. *)
      Masc_test_deps.declare_fixture_keeper
        ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) "antigravity-fixture";
      let oauth_source = Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "operator-oauth-fixture");
      let raw_trace_path = Filename.concat base_path "antigravity-raw-trace.jsonl" in
      let raw_trace =
        Agent_core.Raw_trace.create ~path:raw_trace_path ()
        |> Result.map_error (fun error -> fail (Agent_core.Error.to_string error))
        |> Result.get_ok
      in
      let observed_trace_ref = ref None in
      let transmitted_inputs = ref [] in
      let response_observed_model_inputs = ref [] in
      let input_window_observations = ref [] in
      let record_transmitted ~runtime_id:_ ~tools:_ ~transmitted =
        transmitted_inputs := transmitted :: !transmitted_inputs
      in
      let observed_initial_prompt = ref None in
      let observed_resumed_prompt = ref None in
      let stream_events = ref [] in
      let native_actions = ref [] in
      let cli_path = fixture_script ~base_path in
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
      let observed = ref `Null in
      let marker_param : Agent_core.Types.tool_param =
        { name = "marker"
        ; description = "Fixture marker"
        ; param_type = String
        ; required = true
        }
      in
      let tool =
        Agent_core.Tool.create
          ~name:"masc_probe"
          ~description:"Return a deterministic fixture marker"
          ~parameters:[ marker_param ]
          (fun input ->
            observed := input;
            Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
      in
      let dynamic_context = "ANTIGRAVITY_DYNAMIC_SYSTEM\nsecond line" in
      let hooks =
        { Agent_core.Hooks.empty with
          before_turn_params =
            Some
              (fun event ->
                 match event with
                 | Agent_core.Hooks.BeforeTurnParams { current_params; _ } ->
                   Agent_core.Hooks.AdjustParams
                     { current_params with
                       extra_system_context = Some dynamic_context
                     }
                 | _ -> Agent_core.Hooks.Continue)
        }
      in
      seed_ambiguous_resumed_session ~base_path ~tool;
      let tool_history : Agent_core.Types.message =
        { origin = Llm_provider.Types.Conversation;  role = Tool
        ; content =
            [ ToolResult
                { tool_use_id = "prior-call"
                ; content = "prior tool output"
                ; outcome = Tool_succeeded
                ; json = None
                ; content_blocks = None
                }
            ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      in
      (* Seventy messages, the whole range a trace with no completed turn
         carries. Each is 2 KiB so the framed prompt (about 160 KB) stays under
         [Runtime_acp_client.antigravity_message_max_bytes]: a larger one is
         refused before the CLI starts (#41906). *)
      let large_history =
        List.init 70 (fun index ->
          let marker = Printf.sprintf "history-%02d" index in
          { origin = Llm_provider.Types.Conversation;  Agent_core.Types.role = User
          ; content = [ Text (marker ^ ":" ^ String.make 2048 'x') ]
          ; name = None
          ; tool_call_id = None
          ; metadata = []
          })
        @ [ tool_history ]
      in
      let runtime_snapshot = Runtime.For_testing.snapshot () in
      Fun.protect
        ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
        (fun () ->
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Eio_context.set_env env;
              Eio_context.with_test_env
                ~net:(Eio.Stdenv.net env)
                ~clock:(Eio.Stdenv.clock env)
                ~mono_clock:(Eio.Stdenv.mono_clock env)
                ~sw
                (fun () ->
                  Runtime.init_default ~config_path:runtime_path
                  |> Result.map_error (fun error -> fail error)
                  |> Result.get_ok;
                  match
                    Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "fixture-trace-no-completed-turn" }) ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
                      ~runtime_id:"antigravity.gemini"
                      ~keeper_name:"antigravity-fixture"
                      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                      (* A trace with no completed turn: the range is the whole
                         history, which the prompt checks below read. *)

                      ~goal:"Call masc_probe once"
                      ~system_prompt:"pre-dispatch fixture system prompt"
                      ~tools:[ tool ]
                      ~agent_core_tools:[ tool ]
                      ~initial_messages:large_history
                      ~on_request_attribution:record_transmitted
                      ~on_response_observed_model_input:(fun observed ->
                        response_observed_model_inputs :=
                          observed :: !response_observed_model_inputs)
                      ~on_model_input_window_observation:
                        (fun ~measurement:_ reading ->
                           input_window_observations :=
                             reading :: !input_window_observations)
                      ~hooks
                      ~context:(Agent_core.Context.create ())
                      ~raw_trace:(Some raw_trace)
                      ~on_event:(fun event -> stream_events := event :: !stream_events)
                      ~on_official_client_native_action:
                        (fun ~runtime_id ~official_turn ~identity ~tool_name ->
                           native_actions :=
                             (runtime_id, official_turn, identity, tool_name)
                             :: !native_actions)
                      ~sw
                      ~net:(Eio.Stdenv.net env)
                      ()
                  with
                  | Error error -> fail (Agent_core.Error.to_string error)
                  | Ok selected ->
                    let turn = selected.Keeper_turn_driver.run_result in
                    observed_trace_ref := turn.trace_ref;
                    check string
                      "response"
                      "MASC_ANTIGRAVITY_KEEPER_OK"
                      (keeper_response_text turn);
                    check int "turn count" 1 turn.turns;
                    (match turn.runtime_observation with
                     | Some observation ->
                       check bool
                         "Antigravity usage is conversation cumulative"
                         true
                         (observation.usage_scope
                          = Runtime_usage_scope.Conversation_cumulative)
                     | None -> fail "Antigravity runtime observation is missing");
                    (* The MCP tool_use block comes from the fixture's own HTTP
                       call to this process's MCP server (synchronous, inside
                       the python heredoc). The CLI's step_update stdout lines
                       report the same call as a [call_mcp_tool] step, which
                       opens no block of its own (#39360). Typed counts, not a
                       byte-exact transcript, are checked: native 0, MASC/MCP 1,
                       unknown-origin 0. *)
                    (match List.rev !stream_events with
                     | Agent_core.Types.MessageStart
                         { id = "conversation-antigravity-fixture:ordinal:1"
                         ; model = "gemini-fixture"
                         ; usage = None
                         }
                       :: rest ->
                       (match List.rev rest with
                        | Agent_core.Types.MessageStop
                          :: MessageDelta
                               { stop_reason = Some EndTurn; usage = None }
                          :: _ ->
                          let starts =
                            List.filter_map
                              (function
                                | Agent_core.Types.ContentBlockStart
                                    { content_type; _ } -> Some content_type
                                | _ -> None)
                              rest
                          in
                          let count_of value =
                            List.length (List.filter (String.equal value) starts)
                          in
                          let native_count =
                            count_of Runtime_native_tools.stream_content_type
                          in
                          let mcp_count = count_of "tool_use" in
                          check int "the MASC call opens no native block" 0 native_count;
                          check
                            bool
                            "MCP wrapper is not a second Skill action"
                            true
                            (List.is_empty !native_actions);
                          check int "MASC tool count" 1 mcp_count;
                          check
                            int
                            "unknown-origin tool count"
                            0
                            (List.length starts - native_count - mcp_count);
                          let arguments =
                            List.find_map
                              (function
                                | Agent_core.Types.ContentBlockDelta
                                    { delta =
                                        Agent_core.Types.InputJsonSnapshot
                                          arguments
                                    ; _
                                    } -> Some arguments
                                | _ -> None)
                              rest
                          in
                          (match arguments with
                           | Some arguments ->
                             check string
                               "streamed tool arguments"
                               {|{"marker":"from-antigravity"}|}
                               arguments
                           | None ->
                             fail "no tool_use input snapshot in Antigravity stream")
                        | _ ->
                          fail
                            "Antigravity stream did not end with EndTurn then MessageStop")
                     | _ ->
                       fail "Antigravity stream did not open with the expected MessageStart");
                    observed_initial_prompt :=
                      Some
                        (In_channel.with_open_bin
                           (Filename.concat base_path "antigravity-prompt.txt")
                           In_channel.input_all);
                    match
                      Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-fixture" }) ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
                        ~runtime_id:"antigravity.gemini"
                        ~keeper_name:"antigravity-fixture"
                        ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                        ~goal:"Call masc_probe once"
                        ~system_prompt:"pre-dispatch fixture system prompt"
                        ~tools:[ tool ]
                        ~agent_core_tools:[ tool ]
                        ~initial_messages:large_history
                        ~on_request_attribution:record_transmitted
                        ~on_response_observed_model_input:(fun observed ->
                          response_observed_model_inputs :=
                            observed :: !response_observed_model_inputs)
                        ~on_model_input_window_observation:
                          (fun ~measurement:_ reading ->
                             input_window_observations :=
                               reading :: !input_window_observations)
                        ~hooks
                        ~context:(Agent_core.Context.create ())
                        ~raw_trace:(Some raw_trace)
                        ~sw
                        ~net:(Eio.Stdenv.net env)
                        ()
                    with
                    | Error error -> fail (Agent_core.Error.to_string error)
                    | Ok resumed ->
                      let resumed = resumed.Keeper_turn_driver.run_result in
                      observed_trace_ref := resumed.trace_ref;
                      observed_resumed_prompt :=
                        Some
                          (In_channel.with_open_bin
                             (Filename.concat base_path "antigravity-prompt.txt")
                             In_channel.input_all);
                      check int
                        "provider cumulative turn count"
                        73
                        resumed.turns;
                      (* A Gate continuation is bound to the vendor session
                         that opened it; a fresh session would run the effects
                         and then fail completion. A changed prompt keeps the
                         refusal there, before anything reaches the CLI. *)
                      let gate_checkpoint =
                        match Keeper_official_client_session_store.load ~base_path
                                ~keeper_name:"antigravity-fixture" with
                        | Ok (Some {phase=Settled {session_id; turn_id}; tool_surface_sha256; _}) ->
                          { Keeper_semantic_execution.client_kind = Antigravity
                          ; runtime_id = "antigravity.gemini"; session_id; turn_id
                          ; tool_surface_sha256; frame = Keeper_repetition_snapshot.empty }
                        | Ok _ | Error _ -> fail "resumed session did not settle" in
                      let prompt_before_gate = In_channel.with_open_bin
                        (Filename.concat base_path "antigravity-prompt.txt") In_channel.input_all in
                      (match Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-fixture" }) ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
                          ~runtime_id:"antigravity.gemini" ~keeper_name:"antigravity-fixture"
                          ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path) ~goal:"Resume the approved call"
                          ~official_client_continuation:gate_checkpoint
                          ~system_prompt:"changed core instructions" ~tools:[tool] ~agent_core_tools:[tool]
                          ~initial_messages:large_history ~hooks ~context:(Agent_core.Context.create ())
                          ~sw ~net:(Eio.Stdenv.net env) () with
                       | Error error ->
                         (match Keeper_official_client_session_refusal.of_core_error error with
                          | Some Keeper_official_client_session_refusal.Gate_canonical_context_changed -> ()
                          | Some _ | None -> fail (Agent_core.Error.to_string error))
                       | Ok _ -> fail "a Gate continuation ran in a fresh vendor session");
                      check string "the refused Gate continuation never reaches the CLI"
                        prompt_before_gate (In_channel.with_open_bin
                          (Filename.concat base_path "antigravity-prompt.txt") In_channel.input_all);
                      (* The fixture jumps to 73 on the first resume to prove
                         provider counts differ from the local ordinal, then
                         increments on later resumes. Fresh starts reset to 1.
                         The final control is a first resume, settled at 73. *)
                      let run_context_result ?official_client_composed_context ?(hooks = hooks) ~goal (system_prompt, initial_messages) =
                        Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-fixture" }) ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
                          ~runtime_id:"antigravity.gemini" ~keeper_name:"antigravity-fixture"
                          ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path) ~goal ?official_client_composed_context
                          ~system_prompt ~tools:[tool] ~agent_core_tools:[tool]
                          ~initial_messages ~hooks ~context:(Agent_core.Context.create ())
                          ~sw ~net:(Eio.Stdenv.net env) ()
                      in
                      let run_context ?official_client_composed_context ?hooks ~goal source =
                        match run_context_result ?official_client_composed_context ?hooks ~goal source with
                        | Error error -> fail (Agent_core.Error.to_string error)
                        | Ok run -> run.Keeper_turn_driver.run_result.turns
                      in
                      List.iter (fun changed ->
                        check int "changed context starts a fresh vendor session" 1
                          (run_context ~goal:"New goal must not run with stale context" changed))
                        ["changed core instructions", large_history;
                         "pre-dispatch fixture system prompt", large_history @ [Agent_core.Types.user_msg "new native correction"]];
                      let unchanged_context =
                        ("pre-dispatch fixture system prompt",
                         large_history @ [Agent_core.Types.user_msg "new native correction"]) in
                      let old_home = prepared_account_home ~base_path in
                      write_file ~mode:0o600 (Runtime_antigravity_home.oauth_path old_home)
                        (Masc_test_deps.antigravity_oauth_fixture ~revision:"native-refresh" "operator-oauth-fixture");
                      check int "native refresh keeps the existing session" 73
                        (run_context ~goal:"Unchanged source, native-refreshed token" unchanged_context);
                      check string "native refresh is not overwritten" (Masc_test_deps.antigravity_oauth_fixture ~revision:"native-refresh" "operator-oauth-fixture")
                        (Fs_compat.load_file (Runtime_antigravity_home.oauth_path old_home));
                      write_file ~mode:0o600 oauth_source
                        (Masc_test_deps.antigravity_oauth_fixture ~revision:"source-refresh" "operator-oauth-fixture");
                      check int "ordinary source OAuth refresh resumes the existing session" 74
                        (run_context ~goal:"Keep this account after OAuth refresh" unchanged_context);
                      check string "source refresh retains native credential rotation"
                        (Masc_test_deps.antigravity_oauth_fixture ~revision:"native-refresh" "operator-oauth-fixture")
                        (Fs_compat.load_file (Runtime_antigravity_home.oauth_path old_home));
                      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "external-relogin-account");
                      check int "same-path external login starts a fresh session" 1
                        (run_context ~goal:"Use externally re-logged account" unchanged_context);
                      let selected_home = String.trim (Fs_compat.load_file
                        (Filename.concat base_path "antigravity-selected-home")) in
                      check bool "actual spawned HOME is a new generation" true
                        (selected_home <> Runtime_antigravity_home.home_dir old_home);
                      check string "actual child used externally selected account" (Masc_test_deps.antigravity_oauth_fixture "external-relogin-account")
                        (Fs_compat.load_file (Filename.concat selected_home
                           ".gemini/antigravity-cli/antigravity-oauth-token"));
                      check string "old in-flight generation is preserved" (Masc_test_deps.antigravity_oauth_fixture ~revision:"native-refresh" "operator-oauth-fixture")
                        (Fs_compat.load_file (Runtime_antigravity_home.oauth_path old_home));
                      let unchanged = ("pre-dispatch fixture system prompt",
                        large_history @ [Agent_core.Types.user_msg "new native correction"]) in
                      let hook_ordinals = ref [] in
                      let observe_hook name turn = hook_ordinals := (name, turn) :: !hook_ordinals in
                      let composed_hooks ?nudge ?(world = dynamic_context) instruction =
                        { Agent_core.Hooks.empty with
                          before_turn = Some (fun event ->
                            (match event with Agent_core.Hooks.BeforeTurn {turn; _} ->
                              observe_hook "before" turn | _ -> fail "unexpected before hook event");
                            match nudge with None -> Agent_core.Hooks.Continue
                            | Some text -> Agent_core.Hooks.Nudge text);
                          before_turn_params = Some (fun event ->
                            (match event with Agent_core.Hooks.BeforeTurnParams {turn; _} ->
                              observe_hook "params" turn | _ -> fail "unexpected params hook event");
                            Agent_core.Hooks.AdjustParams
                              { Agent_core.Hooks.default_turn_params with
                                system_prompt_override = Some instruction;
                                extra_system_context = Some world });
                          pre_tool_use = Some (fun event ->
                            (match event with Agent_core.Hooks.PreToolUse {invocation; _} ->
                              observe_hook "tool" (Agent_core.Tool_contract.Invocation.turn invocation)
                             | _ -> fail "unexpected tool hook event"); Agent_core.Hooks.Continue);
                          after_turn = Some (fun event ->
                            (match event with Agent_core.Hooks.AfterTurn {turn; _} ->
                              observe_hook "after" turn | _ -> fail "unexpected completion hook event");
                            Agent_core.Hooks.Continue) } in
                      let effective instruction ?nudge ?world ?hook_turn expected =
                        hook_ordinals := [];
                        let hooks = composed_hooks ?nudge ?world instruction in
                        check int "hook composition controls fresh versus resume" expected
                          (run_context ~hooks ~goal:"Call masc_probe once" unchanged);
                        let observations = List.rev !hook_ordinals in
                        check (list string) "hooks run once per attempt"
                          ["before"; "params"; "tool"; "after"] (List.map fst observations);
                        let ordinal = snd (List.hd observations) in
                        List.iter (fun (_, turn) -> check int "one host hook ordinal" ordinal turn) observations;
                        Option.iter (fun expected -> check int "host ordinal survives vendor reset" expected ordinal) hook_turn in
                      let supplied_hooks = composed_hooks "SUPPLIED_EFFECTIVE_INSTRUCTION" in
                      check int "a hook can supply the final system for a blank raw input" 1
                        (run_context ~hooks:supplied_hooks ~goal:"Call masc_probe once"
                          ("", snd unchanged));
                      let before_blank = In_channel.with_open_bin
                        (Filename.concat base_path "antigravity-prompt.txt") In_channel.input_all in
                      let blank_hooks = composed_hooks "   " in
                      (match Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-fixture" }) ~raw_trace:None
                          ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
                          ~runtime_id:"antigravity.gemini" ~keeper_name:"antigravity-fixture"
                          ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path) ~goal:"A blank effective prompt must not run"
                          ~system_prompt:"nonblank raw system" ~tools:[tool] ~agent_core_tools:[tool]
                          ~initial_messages:(snd unchanged) ~hooks:blank_hooks
                          ~context:(Agent_core.Context.create ()) ~sw ~net:(Eio.Stdenv.net env) () with
                       | Error (Agent_core.Error.Config (InvalidConfig {field; _})) ->
                         check string "blank final system is refused by the shared host"
                           "system_prompt" field
                       | Error error -> fail (Agent_core.Error.to_string error)
                       | Ok _ -> fail "mandatory workspace note concealed a blank effective system");
                      check string "blank effective system never reaches the CLI" before_blank
                        (In_channel.with_open_bin
                          (Filename.concat base_path "antigravity-prompt.txt") In_channel.input_all);
                      effective "FIRST_EFFECTIVE_INSTRUCTION" 1;
                      let final_prompt = In_channel.with_open_bin
                        (Filename.concat base_path "antigravity-prompt.txt") In_channel.input_all in
                      check bool "hook override reaches the native client" true
                        (String_util.contains_substring final_prompt "FIRST_EFFECTIVE_INSTRUCTION");
                      check bool "managed workspace guidance survives hook override" true
                        (String_util.contains_substring final_prompt "MANAGED_SHARED_WORKSPACE");
                      let shared_path = Filename.concat base_path
                          (Keeper_sandbox.host_root_rel_of_profile
                             Keeper_types_profile_sandbox.Docker "antigravity-fixture") in
                      check bool "shared workspace guidance receives the typed host path" true
                        (String_util.contains_substring final_prompt shared_path);
                      check bool "shared workspace guidance receives the Keeper mount path" true
                        (String_util.contains_substring final_prompt
                           (Keeper_sandbox.container_root "antigravity-fixture"));
                      check bool "editable label retains the explicit additional-directory JSON" true
                        (String_util.contains_substring final_prompt "MANAGED_EXTRA_DIRS []");
                      let module Store = Keeper_official_client_session_store in
                      let session_before = match Store.load ~base_path ~keeper_name:"antigravity-fixture" with
                        | Ok (Some {phase=Store.Settled _; _}) as observed -> observed
                        | Ok _ -> fail "fixture has no settled native session"
                        | Error detail -> fail (Store.read_error_to_string detail) in
                      let empty_prompts = Filename.concat base_path "empty-prompts" in
                      Unix.mkdir empty_prompts 0o700;
                      let preparation_calls = ref 0 in
                      let missing_policy_hooks = {Agent_core.Hooks.empty with
                        before_turn_params=Some (fun _ -> incr preparation_calls; Agent_core.Hooks.Continue)} in
                      Prompt_registry.clear ();
                      Prompt_registry.set_markdown_dir empty_prompts;
                      Fun.protect ~finally:(fun () ->
                        Prompt_registry.clear ();
                        Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
                        install_workspace_guidance ()) (fun () ->
                        (match run_context_result ~hooks:missing_policy_hooks
                            ~goal:"Missing workspace guidance" unchanged with
                         | Error error ->
                           check bool "managed render returns a positive preparation failure" true
                             (Option.is_some (Keeper_internal_error.guidance_preparation_failure error));
                           (match Keeper_internal_error.without_guidance_preparation_authority error with
                            | Agent_core.Error.Config (InvalidConfig {field;_}) ->
                              check string "original configuration field is retained"
                                "antigravity.native_workspace_guidance" field
                            | cause -> fail (Agent_core.Error.to_string cause))
                         | Ok _ -> fail "missing workspace guidance launched a native turn");
                        check int "policy resolves before hooks and session claim" 0 !preparation_calls;
                        check bool "missing policy preserves the settled native session" true
                          (Store.load ~base_path ~keeper_name:"antigravity-fixture" = session_before);
                        check string "missing policy never launches the native CLI" final_prompt
                          (Fs_compat.load_file (Filename.concat base_path "antigravity-prompt.txt")));
                      effective "SECOND_EFFECTIVE_INSTRUCTION" 1;
                      effective "SECOND_EFFECTIVE_INSTRUCTION" 73;
                      effective "SECOND_EFFECTIVE_INSTRUCTION" ~nudge:"first correction" ~hook_turn:74 1;
                      effective "SECOND_EFFECTIVE_INSTRUCTION" ~nudge:"changed correction" 1;
                      effective "SECOND_EFFECTIVE_INSTRUCTION" ~nudge:"changed correction" 73;
                      effective "SECOND_EFFECTIVE_INSTRUCTION" 1;
                      effective "SECOND_EFFECTIVE_INSTRUCTION" ~world:"changed live world" 73;
                      List.iteri (fun index recall ->
                        let composed = ref None in
                        let clock = Printf.sprintf "ANTIGRAVITY_CLOCK_%d" index in
                        let blocks =
                          [ Prompt_block_id.Memory_os_recall, recall
                          ; Prompt_block_id.Temporal_summary, clock
                          ; Prompt_block_id.Operator_note, "REPEATED_OPERATOR_NOTE" ] in
                        let carrier = String.concat "\n\n" (List.map snd blocks) in
                        let hooks = { Agent_core.Hooks.empty with before_turn_params = Some (fun _ ->
                          composed := Some (Keeper_context_assembly.assemble ~dynamic_context_partition:None ~existing_extra_system_context:None ~blocks);
                          Agent_core.Hooks.AdjustParams { Agent_core.Hooks.default_turn_params with
                            extra_system_context = Some carrier }) } in
                        ignore (run_context ~hooks
                          ~official_client_composed_context:(fun () -> !composed)
                          ~goal:"Observe recall delivery" ("recall fixture system", snd unchanged));
                        let prompt = Fs_compat.load_file
                          (Filename.concat base_path "antigravity-prompt.txt") in
                        let expect_recall = index = 0 || index = 2 in
                        check bool
                          (if expect_recall
                           then "new or changed recall is delivered"
                           else "unchanged recall is omitted on cached resume")
                          expect_recall
                          (String_util.contains_substring prompt recall);
                        check bool "changing clock survives" true
                          (String_util.contains_substring prompt clock);
                        check bool "operator note deliberately repeats" true
                          (String_util.contains_substring prompt "REPEATED_OPERATOR_NOTE"))
                        ["RECALL_REVISION_ONE"; "RECALL_REVISION_ONE";
                         "RECALL_REVISION_TWO"; "RECALL_REVISION_TWO"];
                      check int "restoring the ordinary system starts fresh" 1
                        (run_context ~goal:"Call masc_probe once" unchanged);
                      check int "control: unchanged context resumes the fresh session" 73
                        (run_context ~goal:"Call masc_probe once"
                           ("pre-dispatch fixture system prompt",
                            large_history @ [Agent_core.Types.user_msg "new native correction"]))))));
      (match List.rev !transmitted_inputs with
       | [ Keeper_official_client_host.Whole_input_transmitted messages;
           Keeper_official_client_host.Held_by_client_session ] ->
         check bool "fresh transmission contains prepared history" true
           (List.length messages > 0)
       | _ -> fail "successful start/resume did not each report their exact input mode");
      check int "only the fresh transmission certifies its offered range" 1
        (List.length !response_observed_model_inputs);
      List.iter
        (fun (observed : Turn_record.response_observed_model_input) ->
           check string "the response names the official runtime"
             "antigravity.gemini"
             observed.runtime_profile;
           check bool "the official-client range has durable shape" true
             (observed.window.measurement = Turn_record.Durable_shape))
        !response_observed_model_inputs;
      check int
        "only the fresh input reports a history window"
        1
        (List.length !input_window_observations);
      check string
        "tool arguments"
        {|{"marker":"from-antigravity"}|}
        (Yojson.Safe.to_string !observed);
      let prompt =
        match !observed_initial_prompt with
        | Some prompt -> prompt
        | None -> fail "initial Antigravity prompt was not captured"
      in
      check bool
        "fresh prompt preserves oldest atom"
        true
        (String_util.contains_substring prompt "history-00");
      check bool
        "fresh prompt keeps newest atom"
        true
        (String_util.contains_substring prompt "history-69");
      check bool
        "prompt preserves prior tool role"
        true
        (String_util.contains_substring prompt {|"role":"tool"|});
      check bool
        "prompt preserves prior tool output"
        true
        (String_util.contains_substring prompt "prior tool output");
      check bool
        "fresh prompt carries dynamic System context"
        true
        (String_util.contains_substring
           prompt
           (Keeper_official_client_host.encode_history_message
              { origin = Llm_provider.Types.System_context;  Agent_core.Types.role = System
              ; content = [ Text dynamic_context ]
              ; name = None
              ; tool_call_id = None
              ; metadata = []
              }));
      let resumed_prompt =
        match !observed_resumed_prompt with
        | Some prompt -> prompt
        | None -> fail "resumed Antigravity prompt was not captured"
      in
      check bool
        "resume omits unchanged dynamic System context held by session"
        false
        (String_util.contains_substring
           resumed_prompt
           (Keeper_official_client_host.encode_history_message
              { origin = Llm_provider.Types.System_context;  Agent_core.Types.role = System
              ; content = [ Text dynamic_context ]
              ; name = None
              ; tool_call_id = None
              ; metadata = []
              }));
      check bool
        "resume keeps the goal"
        true
        (String.ends_with ~suffix:"Call masc_probe once" resumed_prompt);
      check bool
        "resume does not replay seeded history"
        false
        (String_util.contains_substring resumed_prompt "history-00");
      check bool
        "resume does not replay prior tool output"
        false
        (String_util.contains_substring resumed_prompt "prior tool output");
      let trace_ref =
        match !observed_trace_ref with
        | Some trace_ref -> trace_ref
        | None -> fail "Antigravity turn did not expose its RAW trace reference"
      in
      check string "RAW trace path" raw_trace_path trace_ref.path;
      let input = open_in_bin raw_trace_path in
      let raw =
        Fun.protect
          ~finally:(fun () -> close_in input)
          (fun () -> really_input_string input (in_channel_length input))
      in
      check bool
        "RAW trace contains tool input"
        true
        (String_util.contains_substring raw "from-antigravity");
      check bool
        "RAW trace contains tool output"
        true
        (String_util.contains_substring raw "MASC_TOOL_RESULT");
      let native_starts =
        Agent_core.Raw_trace.read_all ~path:raw_trace_path ()
        |> Result.map_error (fun error -> fail (Agent_core.Error.to_string error))
        |> Result.get_ok
        |> List.filter (fun (record : Agent_core.Raw_trace.record) ->
          record.record_type = Agent_core.Raw_trace.Native_tool_started)
      in
      check int "RAW trace keeps both provider wrapper steps" 2
        (List.length native_starts);
      check bool "RAW trace keeps exact provider step and typed wrapper origin" true
        (List.for_all
           (fun (record : Agent_core.Raw_trace.record) ->
              record.native_tool_identity
              = Some
                  (Agent_core.Raw_trace.Provider_step
                     { conversation_id = "conversation-antigravity-fixture"
                     ; step_index = 1
                     })
              && record.native_tool_origin = Some Agent_core.Raw_trace.Mcp_wrapper
              && record.tool_name = Some "call_mcp_tool")
           native_starts);
      let session =
        Keeper_official_client_session_store.load
          ~base_path
          ~keeper_name:"antigravity-fixture"
        |> Result.get_ok
        |> Option.get
      in
      (match session.phase with
       | Settled
           { session_id = "conversation-antigravity-fixture"
           ; turn_id = "conversation-antigravity-fixture:ordinal:73"
           } -> ()
       | _ -> fail "Antigravity Keeper turn did not settle");
      check int "durable provider turn count" 73 session.turn_count;
      let next_plan =
        Keeper_official_client_session_store.plan_claim
          ~expected:(Some session)
          ~client_kind:Keeper_official_client_session_store.Antigravity
          ~runtime_id:"antigravity.gemini"
        |> Result.get_ok
      in
      check int "next durable turn count" 74 next_plan.turn_count;
      let mcp_path =
        Filename.concat
          (Runtime_antigravity_home.home_dir (prepared_account_home ~base_path))
          ".gemini/config/mcp_config.json"
      in
      check bool "turn capability cleared" false (Sys.file_exists mcp_path))
;;

let test_blank_success_requires_fresh_conversation () =
  let base_path = temp_workspace () |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
      Unix.mkdir (Filename.concat base_path ".masc") 0o700;
      Masc_test_deps.declare_fixture_keeper
        ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) "antigravity-fixture";
      let oauth_source = Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "operator-oauth-fixture");
      let cli_path = blank_then_success_fixture_script ~base_path in
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
      let runtime_snapshot = Runtime.For_testing.snapshot () in
      Fun.protect
        ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
        (fun () ->
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Eio_context.set_env env;
              Eio_context.with_test_env
                ~net:(Eio.Stdenv.net env)
                ~clock:(Eio.Stdenv.clock env)
                ~mono_clock:(Eio.Stdenv.mono_clock env)
                ~sw
                (fun () ->
                  Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                  let run () =
                    Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-fixture" }) ~raw_trace:None ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
                      ~runtime_id:"antigravity.gemini"
                      ~keeper_name:"antigravity-fixture"
                      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                      ~goal:"Return a non-empty completion"
                      ~system_prompt:"pre-dispatch fixture system prompt"
                      ~agent_core_tools:[]
                      ~context:(Agent_core.Context.create ())
                      ~sw
                      ~net:(Eio.Stdenv.net env)
                      ()
                  in
                  (match run () with
                   | Error error ->
                     (match Keeper_turn_driver.classify_masc_internal_error error with
                      | None ->
                        check bool
                          "blank success remains a provider failure before any tool effect"
                          true
                          (String_util.contains_substring
                             (Agent_core.Error.to_string error)
                             "successful result response has no deliverable content");
                        check bool
                          "diagnostic fields ride in the provider error"
                          true
                          (let rendered = Agent_core.Error.to_string error in
                           String_util.contains_substring rendered "model="
                           && String_util.contains_substring rendered "tool_steps=")
                      | Some other ->
                        fail
                          (Keeper_turn_driver.kind_of_masc_internal_error other)
                      )
                   | Ok _ -> fail "blank Antigravity result settled as success");
                  let failed_session =
                    Keeper_official_client_session_store.load
                      ~base_path
                      ~keeper_name:"antigravity-fixture"
                    |> Result.get_ok
                    |> Option.get
                  in
                  (match failed_session.phase with
                   | Recovery_required { failure = Provider_rejected; _ } -> ()
                   | _ -> fail "blank Antigravity result did not require a fresh session");
                  match run () with
                  | Error error -> fail (Agent_core.Error.to_string error)
                  | Ok selected ->
                    let result = selected.Keeper_turn_driver.run_result in
                    check string
                      "recovered response"
                      "MASC_ANTIGRAVITY_RECOVERED"
                      (keeper_response_text result);
                    check string
                      "fresh conversation"
                      "conversation-recovered"
                      result.session_id))));
      let session =
        Keeper_official_client_session_store.load
          ~base_path
          ~keeper_name:"antigravity-fixture"
        |> Result.get_ok
        |> Option.get
      in
      match session.phase with
      | Settled
          { session_id = "conversation-recovered"
          ; turn_id = "conversation-recovered:ordinal:1"
          } ->
        ()
      | _ -> fail "fresh Antigravity conversation did not settle")
;;

let test_noncompletion_preserves_durable_identity_and_effect_fence () =
  List.iter (fun (result_status, before_init) ->
    let base_path = temp_workspace () |> Unix.realpath in
    let runtime_snapshot = Runtime.For_testing.snapshot () in
    Fun.protect
      ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot; cleanup_tree base_path)
      (fun () ->
        Unix.mkdir (Filename.concat base_path ".masc") 0o700;
        Masc_test_deps.declare_fixture_keeper ~base_path
          ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) "antigravity-fixture";
        let oauth_source = Filename.concat base_path "operator-oauth-token" in
        write_file ~mode:0o600 oauth_source
          (Masc_test_deps.antigravity_oauth_fixture "operator-oauth-fixture");
        let partial_response = if before_init then "unbound partial\n  retained  "
          else "MASC_ANTIGRAVITY_KEEPER_OK" in
        let cli_path = if before_init then begin
            let path = Filename.concat base_path "agy-pre-init-result.sh" in
            let frame = Printf.sprintf
                {|{"event":"result","result":{"conversation_id":"unbound-conversation","status":%S,"response":%S,"error":null,"num_turns":7,"usage":{"input_tokens":12,"output_tokens":4,"thinking_tokens":1,"cache_read_tokens":40,"total_tokens":16}}}|}
                result_status partial_response in
            write_file ~mode:0o700 path ("#!/bin/sh\ncat >/dev/null\nprintf '%s\\n' " ^ shell_quote frame ^ "\n");
            path
          end else fixture_script_with_tools ~result_status ~argument_reader:false ~base_path in
        let runtime_path = Filename.concat base_path "runtime.toml" in
        write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
        let called = ref 0 in
        let marker_param : Agent_core.Types.tool_param =
          { name = "marker"; description = "Fixture marker"; param_type = String; required = true }
        in
        let tool = Agent_core.Tool.create ~name:"masc_probe"
            ~description:"Return a deterministic fixture marker" ~parameters:[ marker_param ]
            (fun _ ->
              incr called;
              Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
        in
        Eio_main.run (fun env ->
          Eio.Switch.run (fun sw ->
            Eio_context.set_env env;
            Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
              ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
              (fun () ->
                Runtime.init_default ~config_path:runtime_path
                |> Result.map_error (fun detail -> fail detail)
                |> Result.get_ok;
                let runtime = Runtime.get_runtime_by_id "antigravity.gemini" |> Option.get in
                let config = match runtime.Runtime_instance.execution with
                  | Runtime_execution.Antigravity_cli config -> config
                  | _ -> fail "Antigravity runtime fixture did not resolve"
                in
                let events = ref [] in
                let failure_detail = ref None in
                let usage_reports = ref [] in
                let attempt = Keeper_antigravity_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~host:(antigravity_host ())
                    ~configured_reasoning_effort:None ~turn_timeout_s:None
                    ~input_source:(Keeper_request_source.Keeper_history { trace_id = "antigravity-incomplete" })
                    ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                    ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input ~runtime)
                    ~pre_tool_rejects:(ref []) ~runtime_id:"antigravity.gemini"
                    ~keeper_name:"antigravity-fixture" ~base_path
                    ~goal:"Call masc_probe once" ~goal_blocks:None
                    ~system_prompt:"noncompletion fixture system prompt" ~tools:[ tool ]
                    ~initial_messages:[] ~model_input_projection:None
                    ~on_transmitted_model_input:(fun _ -> ()) ~hooks:None ~context_injector:None
                    ~context:(Some (Agent_core.Context.create ())) ~event_bus:None ~raw_trace:None
                    ~on_usage_report:(fun report -> usage_reports := report :: !usage_reports)
                    ~on_event:(Some (fun event -> events := event :: !events)) ~config ()
                in
                (match attempt.result with
                 | Error (Agent_core.Error.Provider
                     (Llm_provider.Error.ProviderTerminal
                        { provider; kind = Llm_provider.Http_client.Other status; detail }) as error) ->
                   check string "provider" "antigravity_cli" provider;
                   check string "exact status projection" result_status status;
                   failure_detail := Some (Agent_core.Error.to_string error);
                   let evidence = Yojson.Safe.from_string detail in
                   let open Yojson.Safe.Util in
                   check bool "diagnostic explicitly refuses completion" false
                     (evidence |> member "completed" |> to_bool);
                   check string "partial reply survives Keeper projection"
                     partial_response
                     (evidence |> member "partial_response" |> to_string);
                   check string "diagnostic keeps its bound or unbound identity"
                     (if before_init then "unbound-conversation" else "conversation-antigravity-fixture")
                     (evidence |> member "conversation_id" |> to_string);
                   check string "diagnostic keeps status" result_status
                     (evidence |> member "status" |> to_string);
                   check int "reported turn count remains diagnostic" (if before_init then 7 else 1)
                     (evidence |> member "reported_num_turns" |> to_int);
                   let usage = evidence |> member "reported_usage" in
                   check (list int) "raw usage survives projection" [12; 4; 1; 40; 16]
                     (List.map (fun key -> usage |> member key |> to_int)
                       ["input_tokens"; "output_tokens"; "thinking_tokens";
                        "cache_read_tokens"; "total_tokens"]);
                   check bool "core retry policy remains nonretryable" false (Agent_core.Error.is_retryable error)
                 | Error error -> fail (Agent_core.Error.to_string error)
                 | Ok _ -> failf "%s settled as a completed turn" result_status);
                check int "only the admitted fixture executes its MCP effect" (if before_init then 0 else 1) !called;
                check bool "effect disposition follows the actual MCP call" true
                  (attempt.effect_disposition =
                    (if before_init then Keeper_provider_attempt_effect.No_effect_observed else Effect_attempted));
                check int "only matching init permits attributed usage" (if before_init then 0 else 1)
                  (List.length !usage_reports);
                check bool "only the observed MCP effect closes the effect boundary" before_init
                  (Keeper_provider_attempt_effect.allows_same_turn_retry attempt.effect_disposition);
                check bool "no completed session ACK" true (Option.is_none attempt.settled_session);
                check bool "no successful receipt consumption" true (Option.is_none attempt.pending_result_receipts);
                check bool "no EndTurn stream ACK" false
                  (List.exists (function Agent_core.Types.MessageDelta { stop_reason = Some EndTurn; _ } -> true
                    | _ -> false) !events);
                let session = Keeper_official_client_session_store.load
                    ~base_path ~keeper_name:"antigravity-fixture" |> Result.get_ok |> Option.get in
                match session.phase with
                | Keeper_official_client_session_store.Recovery_required recovery ->
                  check (option string) "durable failure retains projected evidence"
                    !failure_detail (Some recovery.detail);
                  check (option string) "durable admitted identity retained"
                    (if before_init then None else Some "conversation-antigravity-fixture") recovery.observed_session_id;
                  check bool "failure remains ambiguous" true
                    (recovery.failure = Transport_interrupted
                     && Keeper_official_client_session_store.failure_disposition recovery.failure = Ambiguous)
                | _ -> fail "non-completed result did not retain recovery evidence")))))
    (List.concat_map (fun status -> [status, false; status, true])
      [ "CANCELED"; "INTERRUPTED"; "INVALID"; "WAITING"; "RUNNING" ])
;;

let run_native_effect_without_mcp_fixture ?(step_delivery = `Active_done)
    ?(posture = `Full) ?(admitted = true) ending =
    let native_posture, tool_name, permission_check, operation, marker =
      match posture with
      | `Full -> Runtime_native_tools.Native_full, "write_file",
        {|assert "write_file(" + cwd + ")" in settings["permissions"]["allow"]|},
        {|pathlib.Path("native-effect.txt").write_text("native effect")|}, "effect\n"
      | `Read | `Declared_none -> Runtime_native_tools.Native_read, "read_file",
        {|assert "read_file(" + cwd + ")" in settings["permissions"]["allow"]
assert "write_file(*)" in settings["permissions"]["deny"]
assert "command(*)" in settings["permissions"]["deny"]|},
        {|list(pathlib.Path(cwd).iterdir())
assert not pathlib.Path("native-effect.txt").exists()|}, "read\n"
    in
    let required_native_posture = match posture with
      | `Full | `Read -> Some native_posture
      | `Declared_none -> None in
    let step state = Printf.sprintf
        {|emit("step_update", {"conversation_id": "builtin-conversation", "step_index": 1, "state": %s, "step_type": "tool", "tool_name": %s})
|} (Yojson.Safe.to_string (`String state)) (Yojson.Safe.to_string (`String tool_name)) in
    let started, finished =
      match step_delivery with
      | `Active_done -> step "ACTIVE", step "DONE"
      | `Done_only -> "", step "DONE"
      | `Error_only -> "", step "ERROR"
      | `Unreported -> "", ""
    in
    let turn_timeout_s, terminal, expected_error =
      match ending with
      | `Result status ->
        None,
        Printf.sprintf {|emit("result", {"conversation_id": "builtin-conversation", "status": %s, "response": "partial reply", "error": None, "num_turns": 1,
    "usage": {"input_tokens": 1, "output_tokens": 1, "thinking_tokens": 0, "cache_read_tokens": 0, "total_tokens": 2}})
|} (Yojson.Safe.to_string (`String status)),
        None
      | `Process_exit ->
        None, "raise SystemExit(17)\n", Some (Runtime_antigravity.Process_exited "exit code 17")
      | `Idle_timeout ->
        Some 1.0, "import threading\nthreading.Event().wait()\n", Some (Runtime_antigravity.Timeout (Runtime_timeout_payload.of_seconds 1.0))
      | `Fd_abort count ->
        None, "import threading\nthreading.Event().wait()\n",
        Some (Runtime_antigravity.Child_fd_ceiling_exceeded
          { count; ceiling = Runtime_cli_spawn_gate.child_fd_ceiling })
    in
    let base_path = temp_workspace () |> Unix.realpath in
    let runtime_snapshot = Runtime.For_testing.snapshot () in
    let modes = Keeper_tool_approval_mode.shared () in
    let previous_mode = Keeper_tool_approval_mode.resolve modes ~keeper_name:"antigravity-fixture" in
    Fun.protect
      ~finally:(fun () ->
        ignore (Keeper_tool_approval_mode.set modes ~base_path ~actor:"test"
          ~keeper_name:"antigravity-fixture" previous_mode);
        Runtime.For_testing.restore runtime_snapshot;
        cleanup_tree base_path)
      (fun () ->
        Unix.mkdir (Filename.concat base_path ".masc") 0o700;
        Masc_test_deps.declare_fixture_keeper ~base_path
          ~sandbox_profile:(if posture = `Declared_none then Some Keeper_types_profile_sandbox.Docker else None)
          "antigravity-fixture";
        if posture = `Declared_none then (
          (* Antigravity cannot honor none: the real declared-profile path
             resolves it to the supported read floor, checked by the CLI. *)
          let path = Config_dir_resolver.keeper_toml_path_for_base_path
              ~base_path "antigravity-fixture" in
          write_file ~mode:0o600 path
            (Fs_compat.load_file path ^ "\n[keeper.tools]\nnative = \"none\"\n"));
        Keeper_tool_approval_mode.set modes ~base_path ~actor:"test"
          ~keeper_name:"antigravity-fixture" Keeper_tool_approval_mode.Yolo |> Result.get_ok |> ignore;
        let oauth_source = Filename.concat base_path "operator-oauth-token" in
        write_file ~mode:0o600 oauth_source
          (Masc_test_deps.antigravity_oauth_fixture "operator-oauth-fixture");
        let native_effect_path = Filename.concat base_path "native-effect-count" in
        let fallback_path = Filename.concat base_path "fallback-dispatched" in
        let first_launch_path = Filename.concat base_path "first-dispatched" in
        let fixture name ~admitted terminal marker_path =
          let path = Filename.concat base_path name in
          let script = Printf.sprintf {|#!/usr/bin/env python3
import json, os, pathlib, sys
sys.stdin.read()
assert "--new-project" in sys.argv and "--conversation" not in sys.argv
cwd = os.getcwd()
settings = json.loads((pathlib.Path(os.environ["HOME"]) / ".gemini/antigravity-cli/settings.json").read_text())
%s
def emit(event, value):
    print(json.dumps({"event": event, event: value}) if event != "init" else json.dumps({"event": "init", "conversation_id": "builtin-conversation", "init": value}), flush=True)
%s
emit("init", {"model": "gemini-fixture", "cwd": cwd, "tools": [%s], "permission_mode": "always-proceed"})
%s%s%s
# External fixture bookkeeping records the operation once; it is not a native tool.
with open(%s, "a") as output:
    output.write(%s)
%s%s|} permission_check
    (if admitted then "" else match ending with
      | `Result _ -> terminal ^ "raise SystemExit(0)"
      | `Process_exit | `Idle_timeout -> "raise SystemExit(17)"
      | `Fd_abort _ -> Printf.sprintf
          "with open(%s, 'a') as output:\n    output.write('launched\\n')\n"
          (Yojson.Safe.to_string (`String first_launch_path)))
    (Yojson.Safe.to_string (`String tool_name))
    (if not admitted then match ending with `Fd_abort _ -> terminal | _ -> "" else "")
    started operation
    (Yojson.Safe.to_string (`String marker_path)) (Yojson.Safe.to_string (`String marker))
    finished terminal in
          write_file ~mode:0o700 path script;
          path
        in
        let first_cli = fixture "first-agy" ~admitted terminal native_effect_path in
        let second_cli = fixture "fallback-agy" ~admitted:true
          {|emit("result", {"conversation_id": "builtin-conversation", "status": "SUCCESS", "response": "fallback reply", "error": None, "num_turns": 1,
    "usage": {"input_tokens": 1, "output_tokens": 1, "thinking_tokens": 0, "cache_read_tokens": 0, "total_tokens": 2}})
|} fallback_path in
        let runtime_path = Filename.concat base_path "runtime.toml" in
        let lane = Printf.sprintf {|
[providers.antigravity_fallback]
protocol = "antigravity-cli"
command = %S
is-non-interactive = true
timeout-s = 30.0
credentials = { type = "file", path = %S }
[antigravity_fallback.gemini]
[runtime.lanes.antigravity_incomplete]
candidates = ["antigravity.gemini", "antigravity_fallback.gemini"]
|} second_cli oauth_source in
        write_file ~mode:0o600 runtime_path
          (runtime_toml_with_turn_timeout ~turn_timeout_s ~cli_path:first_cli ~oauth_source ^ lane);
        Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
          Eio_context.set_env env;
          Eio_context.with_test_env ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env) ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw
            (fun () ->
              Runtime.init_default ~config_path:runtime_path
              |> Result.map_error (fun detail -> fail detail)
              |> Result.get_ok;
              check (option (float 0.0)) "declared model idle timeout"
                turn_timeout_s (Runtime.turn_timeout_s_of_runtime_id "antigravity.gemini");
              let attempted = ref [] in
              let unfenced_noncompletion = match ending with
                | `Result _ -> posture <> `Full || not admitted
                | `Process_exit | `Idle_timeout | `Fd_abort _ -> false in
              let events = ref [] in
              let fd_samples = ref 0 in
              let run () = Keeper_turn_driver.run_named
                  ~input_source:(Keeper_request_source.Keeper_history { trace_id = "antigravity-native-incomplete" })
                  ~walk_owner:Keeper_turn_driver.One_shot_walk ~runtime_id:"antigravity_incomplete"
                  ~keeper_name:"antigravity-fixture" ~base_path
                  ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                  ~goal:"Run a native tool once" ~system_prompt:"native interruption fixture"
                  ?required_native_posture
                  ~tools:[] ~agent_core_tools:[] ~raw_trace:None
                  ~on_event:(fun event -> events := event :: !events)
                  ~attempt_continuation:(fun ~dispatch:_ _ -> Runtime_attempt_dispatch.Next_may_dispatch)
                  ~on_runtime_attempt:(fun (attempt : Keeper_turn_driver.runtime_attempt) ->
                    attempted := attempt.runtime_id :: !attempted)
                  ~sw ~net:(Eio.Stdenv.net env) () in
              let outcome = (match ending with
                | `Fd_abort count ->
                  Runtime_antigravity.For_testing.with_child_fd_sampler
                    (fun () ->
                      incr fd_samples;
                      if !fd_samples <> 1 then Runtime_cli_spawn_gate.Fd_count 0
                      else match count with
                        | Some count -> Runtime_cli_spawn_gate.Fd_count count
                        | None -> Runtime_cli_spawn_gate.Fds_pressured)
                    run
                | `Result _ | `Process_exit | `Idle_timeout -> run ())
                |> Result.map (fun selected -> selected.Keeper_turn_driver.run_result) in
              let retries = match ending with
                | `Result _ | `Fd_abort _ -> false
                | `Process_exit | `Idle_timeout -> posture <> `Full || not admitted in
              let walk_label = match ending with
                | `Fd_abort _ -> Printf.sprintf "FD abort walk (fallback marker=%b; completed=%b)"
                    (Sys.file_exists fallback_path)
                    (match outcome with Ok result -> keeper_response_text result = "fallback reply" | Error _ -> false)
                | `Result _ | `Process_exit | `Idle_timeout -> "candidate walk follows native effect eligibility" in
              check (list string) walk_label
                (if retries then
                   ["antigravity_fallback.gemini"; "antigravity.gemini"] else ["antigravity.gemini"]) !attempted;
              check bool "only an admitted first client runs its native operation" admitted
                (Sys.file_exists native_effect_path);
              if admitted then check string "first native operation ran exactly once"
                  marker (Fs_compat.load_file native_effect_path);
              check bool "only a safe transport failure dispatches the fallback" retries
                (Sys.file_exists fallback_path);
              if retries then (
                check string "fallback ran once" marker (Fs_compat.load_file fallback_path);
                match outcome with
                | Ok result -> check string "fallback completes the request" "fallback reply" (keeper_response_text result)
                | Error error -> fail (Agent_core.Error.to_string error)
              ) else if unfenced_noncompletion then (
                match outcome, ending with
                | Error (Agent_core.Error.Provider (Llm_provider.Error.ProviderTerminal
                    {kind = Llm_provider.Http_client.Other actual; detail; _}) as error), `Result status ->
                  check string "provider terminal status remains exact" status actual;
                  check bool "provider terminal policy remains nonretryable" false (Agent_core.Error.is_retryable error);
                  let evidence = Yojson.Safe.from_string detail in
                  let open Yojson.Safe.Util in
                  check string "walk preserves the reported status" status (evidence |> member "status" |> to_string);
                  check string "walk preserves the partial response" "partial reply"
                    (evidence |> member "partial_response" |> to_string);
                  check string "walk preserves the reported identity" "builtin-conversation"
                    (evidence |> member "conversation_id" |> to_string);
                  check bool "walk retains noncompletion evidence" false
                    (evidence |> member "completed" |> to_bool);
                  check int "walk preserves the reported turn count" 1
                    (evidence |> member "reported_num_turns" |> to_int);
                  let usage = evidence |> member "reported_usage" in
                  check (list int) "walk preserves raw usage" [1; 1; 0; 0; 2]
                    (List.map (fun key -> usage |> member key |> to_int)
                      ["input_tokens"; "output_tokens"; "thinking_tokens";
                       "cache_read_tokens"; "total_tokens"]);
                  check bool "noncompletion cannot emit EndTurn" false
                    (List.exists (function
                      | Agent_core.Types.MessageDelta { stop_reason = Some EndTurn; _ } -> true
                      | _ -> false) !events);
                  let session = Keeper_official_client_session_store.load
                      ~base_path ~keeper_name:"antigravity-fixture"
                    |> Result.get_ok |> Option.get in
                  (match session.phase with
                   | Keeper_official_client_session_store.Recovery_required recovery ->
                     check (option string) "only init admits a durable identity"
                       (if admitted then Some "builtin-conversation" else None)
                       recovery.observed_session_id
                   | _ -> fail "a noncompleted candidate settled its session")
                | Error error, (`Result _ | `Process_exit | `Idle_timeout | `Fd_abort _) -> fail (Agent_core.Error.to_string error)
                | Ok _, (`Result _ | `Process_exit | `Idle_timeout | `Fd_abort _) ->
                  fail "read noncompletion lost its typed terminal"
              ) else if (match ending with `Fd_abort _ -> true | _ -> false) then (
                check int "only the first candidate is sampled" 1 !fd_samples;
                check string "first client launches exactly once" "launched\n"
                  (Fs_compat.load_file first_launch_path);
                check bool "FD abort precedes session and completion callbacks" false
                  (List.exists (function
                    | Agent_core.Types.MessageStart _
                    | MessageDelta {stop_reason = Some EndTurn; _} -> true
                    | _ -> false) !events);
                match outcome with
                | Error (Agent_core.Error.Provider (Llm_provider.Error.ProviderTerminal
                    {provider; kind = Llm_provider.Http_client.Other kind; detail}) as error) ->
                  check string "FD provider" "antigravity_cli" provider;
                  check string "FD terminal kind" "child_fd_ceiling_exceeded" kind;
                  check bool "FD abort is nonretryable" false (Agent_core.Error.is_retryable error);
                  let expected = Option.get expected_error
                    |> Keeper_antigravity_runtime.For_testing.runtime_error_to_core_error in
                  check string "walk preserves the FD diagnostic"
                    (Agent_core.Error.to_string expected) (Agent_core.Error.to_string error);
                  check bool "FD diagnostic is present" true (detail <> "");
                  let session = Keeper_official_client_session_store.load
                      ~base_path ~keeper_name:"antigravity-fixture" |> Result.get_ok |> Option.get in
                  (match session.phase with
                   | Keeper_official_client_session_store.Recovery_required recovery ->
                     check (option string) "FD abort cannot admit init identity" None recovery.observed_session_id;
                     check string "durable FD diagnostic survives" (Agent_core.Error.to_string error) recovery.detail;
                     check bool "FD abort recovery remains ambiguous" true
                       (recovery.failure = Transport_interrupted
                        && Keeper_official_client_session_store.failure_disposition recovery.failure = Ambiguous)
                   | _ -> fail "FD abort lost its recovery fence")
                | Error error -> fail (Agent_core.Error.to_string error)
                | Ok _ -> fail "FD abort was replayed on the fallback"
              ) else match outcome with
              | Error error ->
                (match Keeper_internal_error.classify_masc_internal_error error with
                 | Some (Keeper_internal_error.Provider_attempt_effect_fenced
                     { runtime_id = "antigravity.gemini"
                     ; effect_disposition = Keeper_provider_attempt_effect.Observation_unavailable
                     ; cause }) ->
                   (match expected_error, cause with
                    | None, (Keeper_internal_error.Fenced_core _ | Fenced_masc _) -> ()
                    | Some expected, Keeper_internal_error.Fenced_core actual ->
                      let expected =
                        Keeper_antigravity_runtime.For_testing.runtime_error_to_core_error expected
                        |> Keeper_request_failure_core.of_core_error
                      in
                      check string "original failure category is retained"
                        (Keeper_request_failure_core.category_to_string expected.category)
                        (Keeper_request_failure_core.category_to_string actual.category);
                      check string "original failure is retained" expected.message actual.message
                    | Some _, Keeper_internal_error.Fenced_masc _ ->
                      fail "native process failure was replaced by a MASC error")
                 | _ -> fail (Agent_core.Error.to_string error))
              | Ok _ -> fail "a failed native turn was replayed on the fallback"))))
;;

let test_fd_count_abort_stops_candidate_walk () =
  run_native_effect_without_mcp_fixture ~admitted:false ~step_delivery:`Unreported
    (`Fd_abort (Some (Runtime_cli_spawn_gate.child_fd_ceiling + 1)))
;;

let test_fd_pressure_abort_stops_candidate_walk () =
  run_native_effect_without_mcp_fixture ~admitted:false ~step_delivery:`Unreported
    (`Fd_abort None)
;;

let test_noncompletion_without_mcp_cannot_rotate_candidates () =
  List.iter (fun status -> run_native_effect_without_mcp_fixture (`Result status))
    [ "CANCELED"; "INTERRUPTED"; "INVALID"; "WAITING"; "RUNNING" ]
;;

let test_native_effect_then_process_exit_cannot_rotate_candidates () =
  run_native_effect_without_mcp_fixture `Process_exit
;;

let test_native_effect_then_idle_timeout_cannot_rotate_candidates () =
  run_native_effect_without_mcp_fixture `Idle_timeout
;;

let test_finished_only_native_effect_cannot_rotate_candidates () =
  List.iter (fun step_delivery ->
    List.iter (run_native_effect_without_mcp_fixture ~step_delivery)
      [`Process_exit; `Idle_timeout]) [`Done_only; `Error_only]
;;

let test_unreported_native_effect_cannot_rotate_candidates () =
  List.iter (run_native_effect_without_mcp_fixture ~step_delivery:`Unreported)
    [`Process_exit; `Idle_timeout]
;;

let test_read_only_native_transport_failure_rotates_candidates () =
  List.iter (fun posture -> List.iter (fun step_delivery ->
    List.iter (run_native_effect_without_mcp_fixture ~posture ~step_delivery)
      [`Process_exit; `Idle_timeout]) [`Active_done; `Done_only; `Error_only; `Unreported])
    [`Read; `Declared_none]
;;

let test_effect_free_noncompletion_stops_candidate_walk () =
  List.iter (fun posture -> List.iter (fun admitted -> List.iter (fun status ->
    run_native_effect_without_mcp_fixture ~posture ~admitted (`Result status))
    ["CANCELED"; "INTERRUPTED"; "INVALID"; "WAITING"; "RUNNING"])
    [true; false]) [`Read; `Declared_none]
;;

let test_unadmitted_full_native_failure_rotates_candidates () =
  run_native_effect_without_mcp_fixture ~admitted:false ~step_delivery:`Unreported `Process_exit
;;

let test_unadmitted_full_native_noncompletion_has_no_effect_uncertainty () =
  List.iter (fun status -> run_native_effect_without_mcp_fixture
    ~admitted:false ~step_delivery:`Unreported (`Result status))
    ["CANCELED"; "INTERRUPTED"; "INVALID"; "WAITING"; "RUNNING"]
;;

let test_spawn_failure_is_pre_dispatch () =
  let base_path = temp_workspace () |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
      Unix.mkdir (Filename.concat base_path ".masc") 0o700;
      Masc_test_deps.declare_fixture_keeper
        ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) "antigravity-pre-dispatch";
      let oauth_source = Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "operator-oauth-fixture");
      let missing_cli = Filename.concat base_path "missing-antigravity" in
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file
        ~mode:0o600
        runtime_path
        (runtime_toml ~cli_path:missing_cli ~oauth_source);
      let runtime_snapshot = Runtime.For_testing.snapshot () in
      Fun.protect
        ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
        (fun () ->
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Eio_context.set_env env;
              Eio_context.with_test_env
                ~net:(Eio.Stdenv.net env)
                ~clock:(Eio.Stdenv.clock env)
                ~mono_clock:(Eio.Stdenv.mono_clock env)
                ~sw
                (fun () ->
                  Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                  let config =
                    match Runtime.get_runtime_by_id "antigravity.gemini" with
                    | Some
                        { Runtime_instance.execution =
                            Runtime_execution.Antigravity_cli config
                        ; _
                        } ->
                      config
                    | Some _ | None -> fail "Antigravity runtime fixture did not resolve"
                  in
                  let reports = ref [] in
                  let attempt =
                    Keeper_antigravity_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~host:(antigravity_host ()) ~configured_reasoning_effort:None ~turn_timeout_s:None ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-pre-dispatch" })
                    ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                    ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input
                      ~runtime:(Runtime.get_runtime_by_id "antigravity.gemini" |> Option.get))
                      ~pre_tool_rejects:(ref [])
                      ~runtime_id:"antigravity.gemini"
                      ~keeper_name:"antigravity-pre-dispatch"
                      ~base_path
                      ~goal:"spawn should fail"
                      ~goal_blocks:None
                      (* Non-empty on purpose. The keeper mainline refuses a
                         composed system prompt that comes out blank before
                         it spawns, so [""] would fail on config here instead
                         of reaching the spawn failure this case asserts. The
                         text is a don't-care; only its non-emptiness is
                         load-bearing. *)
                      ~system_prompt:"pre-dispatch fixture system prompt"
                      ~tools:[]
                      ~initial_messages:[]
                      ~model_input_projection:None
                      ~on_transmitted_model_input:
                        (fun report -> reports := report :: !reports)
                      ~hooks:None
                      ~context_injector:None
                      ~context:None
                      ~event_bus:None
                      ~raw_trace:None
                      ~on_event:None
                      ~config
                      ()
                  in
                  (match attempt.result with
                   | Error
                       (Agent_core.Error.Provider
                          (Llm_provider.Error.ProviderUnavailable _)) ->
                     ()
                   | Error error -> fail (Agent_core.Error.to_string error)
                   | Ok _ -> fail "missing Antigravity CLI unexpectedly ran");
                  check string
                    "spawn is proven pre-dispatch"
                    "no_effect_observed"
                    (Keeper_provider_attempt_effect.to_string
                       attempt.effect_disposition);
                  (* Preparation succeeded, but the CLI never spawned. A
                     prepared prompt is not evidence of transmitted input. *)
                  check int
                    "a turn that never spawned reports no transmitted input"
                    0
                    (List.length !reports))))))
;;

(* A blank composed system prompt must be refused before the CLI is spawned.
   [Keeper_official_client_host.framed_prompt_for_turn] renders the
   system-instructions section only when the prompt trims non-empty, so a
   blank one would open the conversation with the
   goal alone under the CLI's own harness prompt while masc's tool surface
   stayed projected. The refusal is checked on the typed [InvalidConfig] field
   rather than a substring of the detail, and against the working CLI fixture:
   the refusal has to land before spawn, so reaching the fixture here would
   mean the check ran too late. The transmitted-input reporter must stay
   silent too -- a refused turn transmits nothing (masc#32995). Same case as
   the Codex and Claude Code lanes (#33086). *)
let test_blank_system_prompt_is_refused_not_defaulted () =
  let base_path = temp_workspace () |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
      Unix.mkdir (Filename.concat base_path ".masc") 0o700;
      Masc_test_deps.declare_fixture_keeper
        ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) "antigravity-blank-prompt";
      let oauth_source = Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "operator-oauth-fixture");
      let cli_path = fixture_script ~base_path in
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
      let runtime_snapshot = Runtime.For_testing.snapshot () in
      Fun.protect
        ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
        (fun () ->
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Eio_context.set_env env;
              Eio_context.with_test_env
                ~net:(Eio.Stdenv.net env)
                ~clock:(Eio.Stdenv.clock env)
                ~mono_clock:(Eio.Stdenv.mono_clock env)
                ~sw
                (fun () ->
                  Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                  let config =
                    match Runtime.get_runtime_by_id "antigravity.gemini" with
                    | Some
                        { Runtime_instance.execution =
                            Runtime_execution.Antigravity_cli config
                        ; _
                        } ->
                      config
                    | Some _ | None -> fail "Antigravity runtime fixture did not resolve"
                  in
                  let reports = ref [] in
                  let attempt =
                    Keeper_antigravity_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~host:(antigravity_host ()) ~configured_reasoning_effort:None ~turn_timeout_s:None ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-blank-prompt" })
                    ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                    ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input
                      ~runtime:(Runtime.get_runtime_by_id "antigravity.gemini" |> Option.get))
                      ~pre_tool_rejects:(ref [])
                      ~runtime_id:"antigravity.gemini"
                      ~keeper_name:"antigravity-blank-prompt"
                      ~base_path
                      ~goal:"the prompt is blank"
                      ~goal_blocks:None
                      ~system_prompt:"   "
                      ~tools:[]
                      ~initial_messages:[]
                      ~model_input_projection:None
                      ~on_transmitted_model_input:
                        (fun report -> reports := report :: !reports)
                      ~hooks:None
                      ~context_injector:None
                      ~context:None
                      ~event_bus:None
                      ~raw_trace:None
                      ~on_event:None
                      ~config
                      ()
                  in
                  (match attempt.result with
                   | Error
                       (Agent_core.Error.Config
                          (Agent_core.Error.InvalidConfig { field; _ })) ->
                     check string "refused field" "system_prompt" field
                   | Error error ->
                     fail
                       ("blank system prompt produced the wrong error: "
                        ^ Agent_core.Error.to_string error)
                   | Ok _ -> fail "blank system prompt ran under the client default");
                  check string
                    "the refusal is pre-dispatch"
                    "no_effect_observed"
                    (Keeper_provider_attempt_effect.to_string
                       attempt.effect_disposition);
                  check int
                    "a refused turn reports no transmitted input"
                    0
                    (List.length !reports))))))
;;

let plain_user_message text : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation;  role = User
  ; content = [ Text text ]
  ; name = None
  ; tool_call_id = None
  ; metadata = []
  }
;;

let unregistered_base_path = Keeper_registry.For_testing.unregistered_base_path

(* The Start range the lane composes, finished by the source projection, as
   [Keeper_antigravity_runtime] runs them. Capacity is unbounded so a test
   sees only where the range starts. *)
let carried_projection ?on_model_input_window_observation ?carried_front_seed ?librarian_front
    ?on_carried_front ?(turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 })
    source : Keeper_history_projection.t =
  fun messages ->
  Keeper_official_client_host.start_range_projection
    ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "alpha" })
    ~capacity_bytes:max_int
    ~unbounded_capacity_bytes:max_int
    ~reserved_bytes:0
    ?on_model_input_window_observation
    ?carried_front_seed
    ?librarian_front
    ?on_carried_front
    ~turn_start
    ~base_path:unregistered_base_path
    ~keeper_name:"alpha"
    ~runtime_id:"antigravity_subscription.gemini"
    ~finish:(Keeper_official_client_host.project_source source)
    messages
;;

(* The Gate replay reference the source projection appends goes out after the
   carried range, and the reading counts only the durable history: the
   reference is no atom a later seed could reopen. *)
let test_appended_gate_reference_is_no_durable_atom () =
  let observed = ref None in
  let history =
    List.init 10 (fun index ->
      plain_user_message
        (Printf.sprintf "history-%02d:%s" index (String.make 1024 'x')))
  in
  let marker = plain_user_message "gate replay reference" in
  let source = Some (fun messages -> Ok (messages @ [ marker ])) in
  let seed_first_atom = 2 in
  let seed_front_digest =
    Runtime_model_input_tail_window.atom_opening_digest history seed_first_atom
    |> Option.get
  in
  let seed_read : Keeper_carried_front.seed_read =
    { seed =
        Some
          { first_atom = seed_first_atom
          ; front = Model_input_front.At_atom seed_front_digest
          ; source = Keeper_carried_front.Turn_record { turn = 40 }
          }
    ; refused_start = None
    ; unreadable = None
    ; boundary_error = None
    }
  in
  let project =
    carried_projection
      ~on_model_input_window_observation:(fun reading -> observed := Some reading)
      ~carried_front_seed:(fun ~runtime_id:_ -> seed_read)
      source
  in
  match project history with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok projected ->
    (match List.rev projected with
     | last :: _ ->
       check bool "the appended Gate reference goes last" true
         (last.Agent_core.Types.content = marker.content)
     | [] -> fail "the projection removed the appended Gate reference");
    (match !observed with
     | None -> fail "the projection reported no durable-history window"
     | Some reading ->
       check int "the Gate reference is not a durable-history atom" 10
         reading.total_atoms;
       check int "the seeded range is carried whole" (10 - seed_first_atom)
         reading.transmitted_atoms;
       check int "the final list adds only the Gate atom to the durable suffix"
         (reading.transmitted_atoms + 1)
         (snd (Runtime_model_input_tail_window.annotate projected));
       let expected_front = reading.total_atoms - reading.transmitted_atoms in
       check (option string) "the front digest uses the original history coordinate"
         (Runtime_model_input_tail_window.atom_opening_digest history expected_front)
         (Some (carried_digest reading.model_input_front));
       let next_seed : Keeper_carried_front.seed =
         { first_atom = expected_front
         ; front = reading.model_input_front
         ; source = Keeper_carried_front.Turn_record { turn = 41 }
         }
       in
       (match
          Keeper_carried_front.for_history
            ~digest_at:(Runtime_model_input_tail_window.atom_opening_digest history)
            next_seed
        with
        | Ok admitted ->
          check int "the next seed reopens the same durable front" expected_front
            admitted.first_atom
        | Error _ -> fail "the projected observation did not seed the same history"))
;;

let carried_front_history () =
  List.init 60 (fun index -> plain_user_message (Printf.sprintf "history-%02d" index))
;;

let seed_read_at ~messages first_atom =
  let front_digest =
    match Runtime_model_input_tail_window.atom_opening_digest messages first_atom with
    | Some digest -> digest
    | None -> fail "the fixture front must name an atom in its history"
  in
  { Keeper_carried_front.seed =
      Some
        { Keeper_carried_front.first_atom
        ; front = Model_input_front.At_atom front_digest
        ; source = Keeper_carried_front.Turn_record { turn = 41 }
        }
  ; refused_start = None
  ; unreadable = None
  ; boundary_error = None
  }
;;

let encoded_history messages =
  List.map Keeper_official_client_host.encode_history_message messages
;;

let agent_core_range ?(turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 }) ~front messages =
  (Keeper_turn_driver_try_provider.For_testing.compose_carried_model_input
     ~measure_message_bytes:(Keeper_context_core.message_measurer ())
     ~measure_wire_bytes:(fun _ -> None)
     ~accepted:None ~front
     ~history_digest_at:(Runtime_model_input_tail_window.atom_opening_digest messages)
     ~current_turn_results:Keeper_turn_driver_try_provider.Current_turn_verbatim
     ~base_path:""
     ~turn_boundary:turn_start
     messages)
    .Keeper_turn_driver_try_provider.projection
    .Runtime_model_input_tail_window.messages
;;

let project_range ?on_model_input_window_observation ?carried_front_seed ?librarian_front
    ?on_carried_front ?turn_start messages =
  let project =
    carried_projection
      ?on_model_input_window_observation
      ?carried_front_seed
      ?librarian_front
      ?on_carried_front
      ?turn_start
      None
  in
  match project messages with
  | Error error -> fail (Agent_core.Error.to_string error)
  | Ok projected -> projected
;;

let test_seeded_start_matches_the_agent_core_range () =
  let observed = ref None in
  let messages = carried_front_history () in
  let seed_read = seed_read_at ~messages 53 in
  let projected =
    project_range
      ~on_model_input_window_observation:(fun reading -> observed := Some reading)
      ~carried_front_seed:(fun ~runtime_id:_ -> seed_read)
      messages
  in
  check (list string) "the same durable range is carried"
    (encoded_history (agent_core_range ~front:seed_read.seed messages))
    (encoded_history projected);
  match !observed with
  | None -> fail "the seeded projection reported no window"
  | Some reading ->
    check int "the reading keeps the full durable denominator" 60 reading.total_atoms;
    check int "the reading reports the seven seeded atoms" 7 reading.transmitted_atoms
;;

let test_cold_start_with_no_completed_turn_carries_everything () =
  let messages = carried_front_history () in
  let projected = project_range messages in
  check (list string) "without a seed and with no completed turn, everything is carried"
    (encoded_history messages)
    (encoded_history projected)
;;

(* Without a seed on a history with completed turns, the range starts where
   the last of them ended: the same range the Agent Core path composes for
   that turn start (RFC keeper-context-window-in-tokens §13.4). *)
let test_cold_start_begins_at_the_turn_start () =
  let messages = carried_front_history () in
  let projected = project_range ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 53 }) messages in
  check (list string) "without a seed the range starts at the turn start"
    (encoded_history (agent_core_range ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 53 }) ~front:None messages))
    (encoded_history projected);
  check int "seven atoms of sixty went" 7 (List.length projected)
;;

(* The writer's read end reaches the list this lane renders, as the start. *)
let test_the_librarian_front_reaches_the_list () =
  let messages = carried_front_history () in
  let seen_front = ref None in
  let projected =
    project_range
      ~librarian_front:(Keeper_turn_driver_try_provider.Covered { Keeper_turn_driver_try_provider.end_atom = 53; working_state = None })
      ~on_carried_front:(fun front ~transmitted_bytes ~sends_from ->
        seen_front := Some (front, transmitted_bytes, sends_from))
      messages
  in
  check (list string) "the range starts at the read end"
    (encoded_history (List.filteri (fun index _ -> index >= 53) messages))
    (encoded_history projected);
  match !seen_front with
  | Some (Keeper_official_client_host.Covered { end_atom = 53 }, bytes, sends_from) ->
    check bool "the front is reported with the range's bytes" true (bytes > 0);
    check int "the request sends from the message the writer read up to" 53 sends_from
  | Some _ -> fail "the reported front is not the read end"
  | None -> fail "the composition reported no front"
;;

let working_state_not_carried ~reason =
  Otel_metric_store.metric_value_or_zero
    Keeper_metrics.(to_string WorkingStateNotCarried)
    ~labels:
      [ "keeper", "alpha"; "runtime", "antigravity_subscription.gemini"; "reason", reason ]
    ()
;;

(* A read end with a working state sends it and the whole range it leads:
   the summary in front, then every atom from where the writer read. *)
let test_a_read_end_leads_with_its_working_state () =
  let messages = carried_front_history () in
  let state = "Fifty asks answered so far." in
  let working_state = Keeper_turn_driver_try_provider.working_state_text state in
  let before = working_state_not_carried ~reason:"displaces_atoms" in
  let seen_front = ref None in
  let projected =
    project_range
      ~librarian_front:(Keeper_turn_driver_try_provider.Covered { Keeper_turn_driver_try_provider.end_atom = 53; working_state = Some state })
      ~on_carried_front:(fun front ~transmitted_bytes:_ ~sends_from:_ -> seen_front := Some front)
      messages
  in
  (match projected with
   | ({ role = System; content = [ Text text ]; _ } : Agent_core.Types.message) :: rest ->
     check string "the working state leads the list" working_state text;
     check (list string) "and every atom from the read end follows"
       (encoded_history (List.filteri (fun index _ -> index >= 53) messages))
       (encoded_history rest)
   | _ -> fail "the working state did not lead the list");
  (match !seen_front with
   | Some (Keeper_official_client_host.Covered_with_working_state { end_atom = 53 }) -> ()
   | Some _ -> fail "the reported front is not the working state"
   | None -> fail "the composition reported no front");
  check (float 0.) "and nothing is counted as left out" before
    (working_state_not_carried ~reason:"displaces_atoms")
;;

(* A range that opens on an assistant turn is composed with the omission
   preamble in front, and the preamble is no durable atom. The reading must
   count only the history's atoms that went out, or its front names the atom
   after the one sent and the next request's seed starts one atom late. *)
let test_a_preamble_is_not_a_durable_atom () =
  let history =
    List.init 40 (fun index ->
      if index mod 2 = 0
      then plain_user_message (Printf.sprintf "turn-%02d" index)
      else
        ({ origin = Llm_provider.Types.Conversation;  role = Assistant
         ; content = [ Text (Printf.sprintf "reply-%02d" index) ]
         ; name = None
         ; tool_call_id = None
         ; metadata = []
         }
         : Agent_core.Types.message))
  in
  let observed = ref None in
  (* The range opens at 21, an assistant turn, so it goes with a preamble. *)
  let sent =
    project_range
      ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 21 })
      ~on_model_input_window_observation:(fun reading -> observed := Some reading)
      history
  in
  check bool "the range opens on the preamble" true
    (match sent with
     | first :: _ -> Runtime_model_input_tail_window.is_synthetic_preamble first
     | [] -> false);
  let durable =
    List.filter
      (fun message -> not (Runtime_model_input_tail_window.is_synthetic_preamble message))
      sent
  in
  check (list string) "the atoms from 21 go"
    (encoded_history (List.filteri (fun index _ -> index >= 21) history))
    (encoded_history durable);
  match !observed with
  | None -> fail "the projection reported no window"
  | Some reading ->
    check int "the reading counts the atoms that went, not the preamble"
      (List.length durable) reading.transmitted_atoms;
    check (option string) "so its front is the first atom sent"
      (Runtime_model_input_tail_window.atom_opening_digest history 21)
      (Some (carried_digest reading.model_input_front))
;;

let test_a_front_from_another_history_is_dropped () =
  let messages = carried_front_history () in
  let other =
    List.init 60 (fun index -> plain_user_message (Printf.sprintf "other-%02d" index))
  in
  let seed_read = seed_read_at ~messages:other 53 in
  let projected =
    project_range
      ~carried_front_seed:(fun ~runtime_id:_ -> seed_read)
      messages
  in
  check (list string) "a mismatched seed restarts from the whole history"
    (encoded_history messages)
    (encoded_history projected)
;;

(* The projection keys an Antigravity usage report as the completion hook
   keys the turn: the CLI's own turn count, the identity built from it, the
   conversation-cumulative scope, and the inclusive input (100 exclusive +
   50 cache read). The Keeper's claim counter (turn_count) is not the key.
   The report names the conversation, whether this turn resumed it, and the
   CLI's own total. The CLI reports no cache write, so the count leaves it
   unreported (#47538). *)
let test_stream_usage_is_keyed_by_the_clis_turn () =
  let reports = ref [] in
  let report (report : Keeper_client_usage_report.t) =
    let counts =
      match report.count with
      | Keeper_client_usage_report.Running_count counts -> counts
      | Keeper_client_usage_report.Count_replaced ->
        Alcotest.fail "an Antigravity count was reported as replaced"
    in
    reports :=
      ( ( report.official_turn
        , report.response_id
        , report.model
        , Runtime_usage_scope.to_string report.usage_scope )
      , ( report.conversation_id
        , Keeper_usage_resolution.position_to_string report.position
        , report.vendor_total_tokens )
      , ( counts.input_tokens
        , counts.output_tokens
        , counts.cache_read_input_tokens
        , counts.cache_creation_input_tokens ) )
      :: !reports
  in
  Keeper_antigravity_runtime.For_testing.report_stream_usage
    ~turn_count:2
    ~position:Keeper_usage_resolution.Resumed
    ~report
    (Runtime_antigravity.Usage_reported
       { conversation_id = "conversation-1"
       ; model = "gemini-fixture"
       ; num_turns = 73
       ; usage =
           { input_tokens = 100
           ; output_tokens = 7
           ; thinking_tokens = 3
           ; cache_read_tokens = 50
           ; total_tokens = 107
           }
       });
  match !reports with
  | [ ( (73, "conversation-1:ordinal:73", "gemini-fixture", "conversation_cumulative")
      , ("conversation-1", "resumed", Some 107)
      , (150, 7, Some 50, None) ) ]
    -> ()
  | reports ->
    failf "expected one report keyed by the CLI turn, got %d" (List.length reports)
;;

let test_losing_claim_cannot_publish_native_policy () =
  let base_path = temp_workspace () |> Unix.realpath in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path) (fun () ->
    let runtime_root = Common.masc_dir_from_base_path ~base_path in
    Unix.mkdir runtime_root 0o700;
    let keeper_name = "antigravity-policy-race" in
    Masc_test_deps.declare_fixture_keeper ~base_path
      ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
    let oauth_source = Filename.concat base_path "operator-oauth-token" in
    write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "synthetic-policy-account");
    let marker = Filename.concat base_path "unexpected-spawn" in
    let cli_path = Filename.concat base_path "agy-never-spawn" in
    write_file ~mode:0o700 cli_path ("#!/bin/sh\ntouch " ^ shell_quote marker ^ "\nexit 0\n");
    let runtime_path = Filename.concat base_path "runtime.toml" in
    write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw (fun () ->
        Eio_context.set_env env;
        Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
        let config = match Runtime.get_runtime_by_id "antigravity.gemini" with
          | Some {Runtime_instance.execution=Runtime_execution.Antigravity_cli config; _} -> config
          | _ -> fail "Antigravity binding missing" in
        let owner_leaf = Runtime_antigravity_home.keeper_owner_leaf ~keeper_name ~oauth_source in
        let home, _ = Runtime_antigravity_home.prepare_native ~host:(antigravity_host ()) ~runtime_root ~owner_leaf ~oauth_source
            ~posture:Runtime_native_tools.Native_full
            ~workspace:Runtime_antigravity_home.Private_workspace ~additional_workspaces:[]
          |> Result.get_ok in
        let settings = (Runtime_antigravity_home.For_testing.paths home).settings_path in
        let winner_policy = Fs_compat.load_file settings in
        let won = ref false in
        let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (fun _ ->
          let module Store = Keeper_official_client_session_store in
          let surface = Store.tool_surface_sha256
              ~account_home:(Runtime_antigravity_home.home_dir home)
              ~native_posture:Runtime_native_tools.Native_full [] in
          (match Store.claim ~base_path ~keeper_name ~expected:None ~client_kind:Store.Antigravity
              ~owner_epoch:(Store.process_epoch ()) ~runtime_id:"antigravity.gemini"
              ~tool_surface_sha256:surface ~updated_at:0. with
           | Ok _ -> won := true
           | Error detail -> fail detail);
          Agent_core.Hooks.Continue)} in
        let attempt = Keeper_antigravity_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~host:(antigravity_host ()) ~configured_reasoning_effort:None ~turn_timeout_s:None ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
          ~turn_start:(Keeper_carried_front.Turn_boundary {end_atom=0})
          ~accepts_image_input:false ~required_native_posture:Runtime_native_tools.Native_read
          ~runtime_id:"antigravity.gemini" ~keeper_name ~pre_tool_rejects:(ref []) ~base_path
          ~goal:"Losing candidate" ~goal_blocks:None ~system_prompt:"Policy race fixture."
          ~tools:[] ~initial_messages:[] ~model_input_projection:None
          ~on_transmitted_model_input:(fun _ -> ()) ~hooks:(Some hooks)
          ~context_injector:None ~context:None ~event_bus:None ~raw_trace:None ~on_event:None
          ~config () in
        check bool "competing owner claimed after the candidate snapshot" true !won;
        (match attempt.result with
         | Error (Agent_core.Error.Internal detail) ->
           check bool "stale candidate specifically loses the session claim" true
             (String.starts_with ~prefix:"Antigravity session claim failed:" detail)
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok _ -> fail "stale candidate unexpectedly won its session claim");
        check bool "loser never launches its CLI" false (Sys.file_exists marker);
        check string "loser cannot replace the winner's Full policy with Read"
          winner_policy (Fs_compat.load_file settings)))))
;;

let test_native_policy_failure_releases_claim () =
  let base_path = temp_workspace () |> Unix.realpath in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path) (fun () ->
    let runtime_root = Common.masc_dir_from_base_path ~base_path in
    Unix.mkdir runtime_root 0o700;
    let keeper_name = "antigravity-policy-failure" in
    Masc_test_deps.declare_fixture_keeper ~base_path
      ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
    let oauth_source = Filename.concat base_path "operator-oauth-token" in
    write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "synthetic-policy-account");
    let marker = Filename.concat base_path "unexpected-spawn" in
    let cli_path = Filename.concat base_path "agy-never-spawn" in
    write_file ~mode:0o700 cli_path ("#!/bin/sh\ntouch " ^ shell_quote marker ^ "\nexit 0\n");
    let runtime_path = Filename.concat base_path "runtime.toml" in
    write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
    Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
      Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw (fun () ->
        Eio_context.set_env env;
        Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
        let config = match Runtime.get_runtime_by_id "antigravity.gemini" with
          | Some {Runtime_instance.execution=Runtime_execution.Antigravity_cli config; _} -> config
          | _ -> fail "Antigravity binding missing" in
        let owner_leaf = Runtime_antigravity_home.keeper_owner_leaf ~keeper_name ~oauth_source in
        let home = Runtime_antigravity_home.prepare ~host:(antigravity_host ()) ~runtime_root ~owner_leaf ~oauth_source
          |> Result.get_ok in
        let _ = Runtime_antigravity_home.prepare_native_tools home
            ~posture:Runtime_native_tools.Native_full
            ~workspace:Runtime_antigravity_home.Private_workspace ~additional_workspaces:[]
          |> Result.get_ok in
        let settings = (Runtime_antigravity_home.For_testing.paths home).settings_path in
        let hooks = {Agent_core.Hooks.empty with before_turn_params=Some (fun _ ->
          Unix.unlink settings;
          Unix.mkdir settings 0o700;
          Agent_core.Hooks.Continue)} in
        let attempt = Keeper_antigravity_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~host:(antigravity_host ()) ~configured_reasoning_effort:None ~turn_timeout_s:None ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
          ~turn_start:(Keeper_carried_front.Turn_boundary {end_atom=0})
          ~accepts_image_input:false ~required_native_posture:Runtime_native_tools.Native_read
          ~runtime_id:"antigravity.gemini" ~keeper_name ~pre_tool_rejects:(ref []) ~base_path
          ~goal:"Losing candidate" ~goal_blocks:None ~system_prompt:"Policy race fixture."
          ~tools:[] ~initial_messages:[] ~model_input_projection:None
          ~on_transmitted_model_input:(fun _ -> ()) ~hooks:(Some hooks)
          ~context_injector:None ~context:None ~event_bus:None ~raw_trace:None ~on_event:None
          ~config () in
        (match attempt.result with
         | Error (Agent_core.Error.Config (InvalidConfig {field; _})) ->
           check string "native policy publication failure" "antigravity_home" field
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok _ -> fail "invalid policy destination unexpectedly launched a turn");
        check bool "policy refusal precedes CLI launch" false (Sys.file_exists marker);
        let module Store = Keeper_official_client_session_store in
        (match Store.load ~base_path ~keeper_name |> Result.map_error Store.read_error_to_string with
         | Ok (Some {phase=Ready; last_transient_release=Some {failure=Pre_dispatch_failed; _}; _}) -> ()
         | Ok _ -> fail "pre-dispatch failure retained a recovery fence"
         | Error detail -> fail detail)))))
;;

(* #53702: the fence the official clients share records an effect only for an
   input its producer declares [Effect_possible], and records it before the
   handler runs. Antigravity recorded every MASC call before, so a turn that
   only read could neither retry nor move to the next runtime. *)
let test_only_an_effect_capable_call_closes_the_retry_boundary () =
  let module Cell = Keeper_official_client_attempt.Effect_cell in
  let module Effect = Keeper_provider_attempt_effect in
  let entered = ref 0 in
  let tool : Keeper_official_client_host.dynamic_tool =
    { name = "masc_probe"
    ; description = "masc_probe"
    ; input_schema = `Assoc [ "type", `String "object" ]
    ; loading = Runtime_official_client_tool.Upfront
    ; result_bound = Runtime_official_client_tool.Unbounded
    ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
    ; call_effect =
        (function
          | `Assoc [ "write", `Bool true ] -> Agent_core.Tool.Effect_possible
          | _ -> Agent_core.Tool.Read_only)
    ; call =
        (fun ~call_id:_ input ->
           incr entered;
           match input with
           | `Assoc [ "write", `Bool true ] -> failwith "committed, then raised"
           | _ ->
             { success = true
             ; content = "read"
             ; content_blocks = None
             ; abort_turn = None
             ; on_response_sent = None
             })
    }
  in
  let cell = Cell.create () in
  let fenced =
    Keeper_official_client_attempt.fence_effect_capable_call
      ~observe_effect_attempted:(fun () -> Cell.attempted cell)
      tool
  in
  let (_ : Keeper_official_client_host.dynamic_tool_result) =
    fenced.call ~call_id:"read-1" (`Assoc [])
  in
  check int "the read-only handler ran" 1 !entered;
  check bool "a read-only call leaves the retry boundary open" true
    (Effect.allows_same_turn_retry (Cell.read cell));
  (match fenced.call ~call_id:"write-1" (`Assoc [ "write", `Bool true ]) with
   | (_ : Keeper_official_client_host.dynamic_tool_result) ->
     fail "the effect-capable handler returned instead of raising"
   | exception Failure _ -> ());
  check int "the effect-capable handler ran" 2 !entered;
  check bool "an effect-capable call is recorded before its handler raised" true
    (Cell.read cell = Effect.Effect_attempted)
;;

(* #39768: the Antigravity runtime boundary catches unexpected exceptions the
   same way as Claude Code's, and they are masc internal failures, not parse
   errors of the CLI's reply. *)
let test_an_unhandled_runtime_exception_is_internal () =
  let exn_repr = "Unix.Unix_error(Unix.EPERM, \"kill\", \"\")" in
  let core =
    Keeper_antigravity_runtime.For_testing.runtime_error_to_core_error
      (Runtime_antigravity.Unhandled_exception exn_repr)
  in
  match Keeper_internal_error.classify_masc_internal_error core with
  | Some
      (Keeper_internal_error.Internal_unhandled_exception
         { site; exn_repr = recorded; transport_error_kind }) ->
    check string "site" "antigravity.runtime_boundary" site;
    check string "exception" exn_repr recorded;
    check bool "not a transport failure" true (Option.is_none transport_error_kind)
  | Some _ | None ->
    fail
      ("an unhandled runtime exception must be a masc internal error, got "
       ^ Agent_core.Error.to_string core)
;;

(* No recovery kind names a host exception. It takes the one whose disposition
   is Ambiguous -- what the CLI did is unknown -- so the next claim starts a
   fresh conversation rather than resuming one of unknown state. *)
let test_an_unhandled_runtime_exception_recovers_as_protocol_failed () =
  check bool "the recovery kind"
    (Keeper_antigravity_runtime.For_testing.recovery_failure_of_runtime_error
       (Runtime_antigravity.Unhandled_exception "Failure(\"boom\")")
    = Keeper_official_client_session_store.Protocol_failed)
    true
;;

(* #43259: a file-table safety kill is the provider's terminal failure, not
   an unavailable provider — refiring the same turn re-kills it, so the
   mapping must not invite blind retries. Recovery is Ambiguous
   (Transport_interrupted), never Transient. *)
let test_child_fd_ceiling_reports_and_recovers () =
  let open Keeper_antigravity_runtime.For_testing in
  let counted =
    Runtime_antigravity.Child_fd_ceiling_exceeded { count = Some 45000; ceiling = 16000 }
  in
  let pressured =
    Runtime_antigravity.Child_fd_ceiling_exceeded { count = None; ceiling = 16000 }
  in
  let check_terminal error expected_detail =
    match runtime_error_to_core_error error with
    | Agent_core.Error.Provider
        (Llm_provider.Error.ProviderTerminal
          { provider; kind = Llm_provider.Http_client.Other kind; detail }) ->
      check string "provider" "antigravity_cli" provider;
      check string "terminal kind" "child_fd_ceiling_exceeded" kind;
      check string "exact FD diagnostic" expected_detail detail
    | core -> fail ("expected ProviderTerminal, got " ^ Agent_core.Error.to_string core)
  in
  check_terminal counted
    "CLI held 45000 open files past the 16000 ceiling; clean the workspace and retry (#43259)";
  check_terminal pressured
    "CLI file usage unobservable under fd pressure at the 16000-file ceiling; retry after pressure passes (#43259)";
  check bool "counted recovery"
    (recovery_failure_of_runtime_error counted
    = Keeper_official_client_session_store.Transport_interrupted)
    true;
  check bool "pressured recovery"
    (recovery_failure_of_runtime_error pressured
    = Keeper_official_client_session_store.Transport_interrupted)
    true
;;

(* #41906: agy keeps the first 192,000 bytes of the step it builds around one
   message and drops the rest without refusing. [Runtime_antigravity] refuses
   such a prompt before the CLI starts ([test_runtime_antigravity]). The Keeper
   turn reads the refusal as this binding's admission: the lane moves to the
   next candidate, nothing was dispatched, no account rests, and no shorter
   retry goes to the same candidate. *)
let test_a_message_agy_would_cut_rotates_the_lane_without_rest () =
  let module Route = Keeper_runtime_failure_route in
  let max_bytes = Runtime_acp_client.antigravity_message_max_bytes in
  let over : Runtime_acp_client.message_over_limit =
    { message_bytes = max_bytes + 1; max_bytes }
  in
  let error = Runtime_antigravity.Message_over_client_limit over in
  let core = Keeper_antigravity_runtime.For_testing.runtime_error_to_core_error error in
  (match core with
   | Agent_core.Error.Api
       (Llm_provider.Retry.InvalidRequest { reason = Llm_provider.Retry.Attempt_rejected; message }) ->
     check string "the message names the refusal" (Runtime_antigravity.error_to_string error) message
   | other -> fail ("expected Attempt_rejected, got " ^ Agent_core.Error.to_string other));
  check bool "the lane walk moves to the next candidate" true
    (Keeper_turn_driver.For_testing.lane_should_retry
       ~is_last:false ~allow_retry:true ~allow_accept_no_progress_retry:true core);
  check string "the walk records no dispatch" "rejected_before_dispatch"
    (Keeper_attempt_dispatch.to_string
       (Masc.Keeper_official_client_attempt.dispatch_of_client_result
          ~provider_config_transform:None (Error core)));
  check bool "the route rotates for this binding's admission" true
    (Route.route_of_error ~boundary:Route.Agent_core_execution core
     = Route.Rotate_now { rotate = Route.Admission });
  check bool "no hard quota" false (Route.core_error_is_hard_quota core);
  check bool "not a size refusal: no shorter retry on the same candidate" false
    (Keeper_turn_driver_try_provider.is_size_refusal core);
  check bool "the claim is released before dispatch" true
    (Keeper_antigravity_runtime.For_testing.recovery_failure_of_runtime_error error
     = Keeper_official_client_session_store.Pre_dispatch_failed)
;;

(* A run that ended on a refusal is the provider's reported failure with its
   own name, and it recovers like the empty SUCCESS it sits beside. *)
let test_actions_denied_reports_and_recovers () =
  let open Keeper_antigravity_runtime.For_testing in
  let usage : Runtime_antigravity.usage =
    { input_tokens = 1; output_tokens = 1; thinking_tokens = 0; cache_read_tokens = 0; total_tokens = 2 }
  in
  let error =
    Runtime_antigravity.Actions_denied
      { conversation_id = "conversation-1"; model = "gemini-fixture"
      ; denied = { first = "read_file"; rest = [] }; response = "Starting the check now."
      ; num_turns = 1; usage; tool_steps = 0; stderr_tail = "" }
  in
  (match runtime_error_to_core_error error with
   | Agent_core.Error.Provider
       (Llm_provider.Error.ProviderReportedError { provider; error_type; detail }) ->
     check string "provider" "antigravity_cli" provider;
     check (option string) "error type" (Some "actions_denied") error_type;
     check string "detail" (Runtime_antigravity.error_to_string error) detail
   | core -> fail ("expected ProviderReportedError, got " ^ Agent_core.Error.to_string core));
  check bool "recovery"
    (recovery_failure_of_runtime_error error
    = Keeper_official_client_session_store.Provider_rejected)
    true
;;

(* Exercise the actual adapter writer, then recover its serialized argument
   through the same canonical reader tool that the prepared surface advertises. *)
module Argument_start_fixture = struct
  module T = Agent_core.Types
  module Host = Keeper_official_client_host
  (* Derive the payload from [Tool_blob_store.preview_max] so the historical
     argument stays above the normalization threshold when that limit moves.
     Same derivation as test_keeper_claude_code_runtime.ml (#54374). *)
  let payload_bytes = Tool_blob_store.preview_max * 2
  let old_input = `Assoc ["command", `String (String.make payload_bytes 'a')]
  let current_input = `Assoc ["command", `String (String.make payload_bytes 'c')]
  let exchange id input =
    [ T.make_message ~role:T.Assistant [T.ToolUse {id;name="record";input}]
    ; T.tool_result_msg ~tool_use_id:id ~content:"done" () ]
  let seed = T.make_message ~role:T.User [T.Text "Earlier completed work"]
             :: exchange "historical-argument" old_input
  let history = seed @ [T.make_message ~role:T.User [T.Text "Current work"]]
                @ exchange "current-argument" current_input
  let boundary messages = Keeper_carried_front.Turn_boundary
      {end_atom=snd (Runtime_model_input_tail_window.annotate messages)}
  let source ~base_path ~keeper_name seed =
    Host.create_argument_source ~base_path ~keeper_name
      ~seed:(Some seed) ~replay_prefix:Keeper_replay_prefix.unchanged ~turn_start:(boundary seed)
  let librarian_front = Keeper_turn_driver_try_provider.Covered { Keeper_turn_driver_try_provider.end_atom = 1; working_state = None }
  let snapshot () = List.map Agent_core.Checkpoint.message_to_json history
  let reader base_path =
    let schema = Keeper_runtime_schemas_toml.artifact_read in
    Tool_bridge.agent_core_tool_of_masc_with_execution_env ~base_path
      ~descriptor:(Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Concurrent)
      ~model_projection:(fun () -> Tool_output.bounded_inline_model_projection)
      ~name:schema.name ~description:schema.description ~input_schema:schema.input_schema
      (fun _ args ->
        let execution = Keeper_artifact_read.handle ~base_path ~args in
        match execution.disposition with
        | Tool_result.Completed () -> Tool_result.make_ok ~tool_name:schema.name
            ~start_time:(Tool_timing.start ()) ?data:execution.data ()
        | Tool_result.Failed class_ -> Tool_result.make_err ~tool_name:schema.name ~class_
            ~start_time:(Tool_timing.start ()) execution.raw_output
        | Tool_result.Deferred () -> fail "canonical reader cannot defer")
    |> Result.get_ok
  let envelopes prompt =
    String.split_on_char '\n' prompt |> List.filter_map (fun line ->
      try match Yojson.Safe.from_string line with
        | `Assoc fields as envelope when List.assoc_opt "schema" fields =
            Some (`String Keeper_official_client_context_codec.schema) -> Some envelope
        | _ -> None
      with Yojson.Json_error _ -> None)

  let check_resume prompt =
    let open Yojson.Safe.Util in
    let messages = List.map (member "message") (envelopes prompt) in
    check int "Resume carries exactly one recognized envelope" 1 (List.length messages);
    let historical = List.filter (fun message ->
      member "origin" message = `String "conversation") messages in
    check int "Resume omits canonical conversation history" 0 (List.length historical);
    List.iter (fun marker ->
      check bool "Resume does not replay fixture history" false
        (String_util.contains_substring prompt marker))
      ["historical-argument"; "current-argument"; "Earlier completed work"; "Current work"];
    let receipts = List.filter (fun message ->
      member "role" message = `String "system"
      && member "origin" message = `String "agent_instruction"
      && member "masc_retained_tool_results" (member "metadata" message) = `Bool true)
      messages in
    let receipt_text = match receipts with
      | [message] ->
        (match member "content_blocks" message with
         | `List [block] ->
           check string "retained result carrier uses a text block" "text"
             (member "type" block |> to_string);
           member "text" block |> to_string
         | _ -> fail "retained result carrier has unexpected content")
      | _ -> fail "Resume must carry the retained tool result once" in
    let receipt_json = match String.index_opt receipt_text '\n' with
      | None -> fail "retained result has no receipt payload"
      | Some at -> String.sub receipt_text (at + 1) (String.length receipt_text - at - 1)
        |> Yojson.Safe.from_string in
    let receipt = match receipt_json with
      | `List [receipt] -> receipt
      | _ -> fail "expected one retained tool receipt" in
    check string "retained tool name" "masc_probe" (receipt |> member "tool_name" |> to_string);
    check bool "retained tool arguments" true
      (member "arguments" receipt
       = `Assoc ["known", `Assoc ["marker", `String "from-antigravity"]]);
    check bool "retained tool succeeded" true
      (receipt |> member "response" |> member "success" = `Bool true);
    check string "retained original tool result" "MASC_TOOL_RESULT"
      (receipt |> member "response" |> member "content" |> to_string)

  let wire_input id envelopes =
    let open Yojson.Safe.Util in
    let blocks = List.concat_map (fun envelope ->
      envelope |> member "message" |> member "content_blocks" |> to_list) envelopes in
    match List.find_opt (fun block -> member "type" block=`String "tool_use"
      && member "id" block=`String id) blocks with
    | Some block -> member "input" block
    | None -> fail ("actual wire omitted tool occurrence " ^ id)
  let check_start ~enabled ~reader envelopes =
    check bool "current-turn argument is exact on the actual wire" true
      (wire_input "current-argument" envelopes=current_input);
    let historical = wire_input "historical-argument" envelopes in
    if not enabled then
      check bool "without the actual reader the historical argument stays raw" true
        (historical=old_input)
    else match Tool_output.normalized_artifact_ref_of_json historical with
      | Tool_output.Not_normalized_artifact_ref | Invalid_normalized_artifact_ref _ ->
        fail "actual Start did not serialize a normalized argument reference"
      | Tool_output.Decoded_normalized_artifact_ref reference ->
        check string "argument MIME" "application/json" reference.mime;
        let bytes = Buffer.create reference.bytes in
        let rec read offset =
          let result = match Agent_core.Tool.execute reader
              (`Assoc ["sha256",`String reference.sha256;"offset",`Int offset]) with
            | Ok result -> result | Error error -> fail error.message in
          let page = Yojson.Safe.from_string result.content in
          let open Yojson.Safe.Util in
          let content = page |> member "content" |> to_string in
          Buffer.add_string bytes (match page |> member "encoding" |> to_string with
            | "utf-8" -> content | "base64" -> Base64.decode_exn content
            | other -> fail ("unexpected page encoding " ^ other));
          if not (page |> member "eof" |> to_bool) then
            read (page |> member "next_offset" |> to_int) in
        read 0;
        check string "canonical tool reconstructs exact original JSON"
          (Yojson.Safe.to_string old_input) (Buffer.contents bytes)
  let check_resume_did_not_store base_path =
    let sha256=Agent_core_sha256.(to_hex (digest_string (Yojson.Safe.to_string current_input))) in
    match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256 with
    | Ok None -> ()
    | Ok (Some _) -> fail "Resume materialized the newly eligible argument"
    | Error error -> fail (Tool_blob_store.fetch_error_to_string error)
end

(* The window and the start are published only for an input the lane
   finished. A refused [finish] returns its error and leaves neither behind;
   a finished input publishes each once. *)
let test_projection_refusal_emits_no_carried_observations () =
  let module F = Argument_start_fixture in
  let run finish =
    let finished = ref 0 and windows = ref 0 and fronts = ref 0 in
    let result =
      Keeper_official_client_host.start_range_projection
        ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "refusal-fixture" })
        ~capacity_bytes:max_int ~unbounded_capacity_bytes:max_int ~reserved_bytes:0
        ~on_model_input_window_observation:(fun _ -> incr windows)
        ~on_carried_front:(fun _ ~transmitted_bytes:_ ~sends_from:_ -> incr fronts)
        ~librarian_front:F.librarian_front
        ~turn_start:(F.boundary F.seed)
        ~base_path:unregistered_base_path
        ~keeper_name:"refusal-fixture" ~runtime_id:"antigravity.gemini"
        ~finish:(fun messages -> incr finished; finish messages)
        F.history
    in
    result, !finished, !windows, !fronts
  in
  let refused, finished, windows, fronts =
    run (fun _ -> Error (Agent_core.Error.Internal "projection refused"))
  in
  (match refused with
   | Error (Agent_core.Error.Internal "projection refused") -> ()
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "the refused input came back as sent");
  check int "finish runs once" 1 finished;
  check int "a refused input publishes no window" 0 windows;
  check int "a refused input publishes no start" 0 fronts;
  let accepted, _, windows, fronts = run Result.ok in
  (match accepted with
   | Ok _ -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check int "a finished input publishes its window once" 1 windows;
  check int "a finished input publishes its start once" 1 fronts
;;

let test_actual_start_demotes_arguments_but_resume_keeps_them_held () =
  let module F = Argument_start_fixture in
  List.iter (fun enabled ->
    let base_path = temp_workspace () |> Unix.realpath in
    let snapshot = Runtime.For_testing.snapshot () in
    Fun.protect ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path) (fun () ->
      Unix.mkdir (Filename.concat base_path ".masc") 0o700;
      let keeper_name="antigravity-fixture" in
      Masc_test_deps.declare_fixture_keeper ~base_path
        ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
      let oauth_source=Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "argument-account");
      let cli_path=fixture_script_with_tools ~result_status:"SUCCESS" ~argument_reader:enabled ~base_path in
      let runtime_path=Filename.concat base_path "runtime.toml" in
      write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        Eio_context.set_env env;
        Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw (fun () ->
          Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
          let config=match Runtime.get_runtime_by_id "antigravity.gemini" with
            | Some {Runtime_instance.execution=Runtime_execution.Antigravity_cli config;_} -> config
            | Some _ | None -> fail "Antigravity binding missing" in
          let reader=F.reader base_path in
          let marker : Agent_core.Types.tool_param =
            {name="marker";description="Fixture marker";param_type=String;required=true} in
          let probe=Agent_core.Tool.create ~name:"masc_probe" ~description:"Return fixture marker"
            ~parameters:[marker] (fun _ -> Ok
              {Agent_core.Types.content="MASC_TOOL_RESULT";content_blocks=None;_meta=None}) in
          let tools=if enabled then [probe;reader] else [probe] in
          let before=F.snapshot () in
          let transmissions=ref [] in
          let run seed =
            let attempt=Keeper_antigravity_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~host:(antigravity_host ()) ~configured_reasoning_effort:None ~turn_timeout_s:None ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
              ?argument_source:(F.source ~base_path ~keeper_name seed)
              ~accepts_image_input:false ~runtime_id:"antigravity.gemini" ~keeper_name
              ~pre_tool_rejects:(ref []) ~base_path ~goal:"Continue the work" ~goal_blocks:None
              ~system_prompt:"Argument writer fixture" ~tools ~initial_messages:F.history
              ~turn_start:(F.boundary seed) ~librarian_front:F.librarian_front
              ~model_input_projection:None
              ~on_transmitted_model_input:(fun input -> transmissions:=input :: !transmissions)
              ~hooks:None ~context_injector:None ~context:(Some (Agent_core.Context.create ()))
              ~event_bus:None ~raw_trace:None ~on_event:None ~config () in
            match attempt.result with
            | Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error) in
          run F.seed;
          let prompt_path=Filename.concat base_path "antigravity-prompt.txt" in
          let envelopes=In_channel.with_open_bin prompt_path In_channel.input_all |> F.envelopes in
          F.check_start ~enabled ~reader envelopes;
          F.check_resume_did_not_store base_path;
          (* A fresh completed seed covers more of the same raw history;
             Resume must neither bind nor materialize its newly eligible SHA. *)
          run F.history;
          (match List.rev !transmissions with
           | [Keeper_official_client_host.Whole_input_transmitted _;
              Keeper_official_client_host.Held_by_client_session] -> ()
           | _ -> fail "expected one Start and one client-held Resume");
          let resumed=In_channel.with_open_bin prompt_path In_channel.input_all in
          (* This fixture does not ACK the first tool result. Its System
             carrier uses the same envelope schema as conversation history. *)
          F.check_resume resumed;
          F.check_resume_did_not_store base_path;
          check bool "raw checkpoint source remains unchanged" true (F.snapshot ()=before))))))
    [true;false]
;;

let test_operator_interrupt_preserves_previous_native_settlement () =
  let base_path = temp_workspace () |> Unix.realpath in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
      Unix.mkdir (Filename.concat base_path ".masc") 0o700;
      Masc_test_deps.declare_fixture_keeper
        ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) "antigravity-fixture";
      let oauth_source = Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "operator-oauth-fixture");
      let cli_path = Filename.concat base_path "agy-interrupt-fixture.sh" in
      let cwd_json =
        Yojson.Safe.to_string
          (`String
             (Env_config_core.strip_trailing_slashes
                (Filename.concat base_path
                   (Keeper_sandbox.host_root_rel_of_profile
                      Keeper_types_profile_sandbox.Docker
                      "antigravity-fixture"))))
      in
      write_file ~mode:0o700 cli_path
        (Printf.sprintf
           "#!/bin/sh\nset -eu\ntest \"$(dirname \"$HOME\")\" = %s\nconversation=conversation-antigravity-fixture\nturns=1\nfor arg in \"$@\"; do\n  case \"$arg\" in\n    conversation-antigravity-fixture) turns=2 ;;\n  esac\ndone\ncat >/dev/null\nprintf '{\"event\":\"init\",\"conversation_id\":\"%%s\",\"init\":{\"model\":\"gemini-fixture\",\"cwd\":%s,\"tools\":[],\"permission_mode\":\"always-proceed\"}}\\n' \"$conversation\"\nprintf '{\"event\":\"result\",\"result\":{\"conversation_id\":\"%%s\",\"status\":\"SUCCESS\",\"response\":\"MASC_ANTIGRAVITY_OK\",\"error\":null,\"num_turns\":%%d,\"usage\":{\"input_tokens\":12,\"output_tokens\":4,\"thinking_tokens\":1,\"cache_read_tokens\":40,\"total_tokens\":16}}}\\n' \"$conversation\" \"$turns\"\n"
           (shell_quote (account_store ~base_path))
           cwd_json);
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
      let runtime_snapshot = Runtime.For_testing.snapshot () in
      Fun.protect
        ~finally:(fun () -> Runtime.For_testing.restore runtime_snapshot)
        (fun () ->
          Eio_main.run (fun env ->
            Eio.Switch.run (fun sw ->
              Eio_context.set_env env;
              Eio_context.with_test_env
                ~net:(Eio.Stdenv.net env)
                ~clock:(Eio.Stdenv.clock env)
                ~mono_clock:(Eio.Stdenv.mono_clock env)
                ~sw
                (fun () ->
                  Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                  let run ?on_event goal =
                    Keeper_turn_driver.run_named ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "antigravity-fixture" }) ~raw_trace:None
                      ~walk_owner:Masc.Keeper_turn_driver.One_shot_walk
                      ~runtime_id:"antigravity.gemini"
                      ~keeper_name:"antigravity-fixture"
                      ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                      ~goal
                      ~system_prompt:"pre-dispatch fixture system prompt"
                      ~agent_core_tools:[]
                      ?on_event
                      ~context:(Agent_core.Context.create ())
                      ~sw
                      ~net:(Eio.Stdenv.net env)
                      ()
                  in
                  (match run "ORIGINAL" with
                   | Ok _ -> ()
                   | Error error -> fail (Agent_core.Error.to_string error));
                  let original =
                    Keeper_official_client_session_store.load
                      ~base_path ~keeper_name:"antigravity-fixture"
                    |> Result.get_ok |> Option.get
                  in
                  let observed : Keeper_semantic_execution.official_client_checkpoint =
                    match original.phase with
                    | Settled { session_id; turn_id } ->
                      { client_kind = original.client_kind
                      ; runtime_id = original.runtime_id
                      ; session_id
                      ; turn_id
                      ; tool_surface_sha256 = original.tool_surface_sha256
                      ; frame = Keeper_repetition_snapshot.empty
                      }
                    | Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
                      fail "original native turn did not settle"
                  in
                  let observed_terminal_event = ref false in
                  (match
                     run
                       ~on_event:(function
                         | Agent_core.Types.MessageStop ->
                           observed_terminal_event := true;
                           raise Keeper_registry_types.Operator_interrupt
                         | _ -> ())
                       "NEWER"
                   with
                   | exception exn when Keeper_registry_types.is_operator_interrupt exn -> ()
                   | exception exn -> fail (Printexc.to_string exn)
                   | Ok _ | Error _ ->
                     fail "operator interrupt was converted to a provider result");
                  check bool "native terminal callback was reached" true !observed_terminal_event;
                  let restored =
                    Keeper_official_client_session_store.load
                      ~base_path ~keeper_name:"antigravity-fixture"
                    |> Result.get_ok |> Option.get
                  in
                  check bool "operator interruption restores prior settlement" true
                    (restored.phase = original.phase);
                  (match restored.last_transient_release with
                   | Some release ->
                     check bool "typed owner stop was recorded" true
                       (release.failure = Owner_stopped_turn)
                   | None -> fail "owner stop release evidence was not persisted");
                  let resumed =
                    Keeper_direct_checkpoint_continuation.For_testing.prepare_official_resume
                      ~observed ~expected:(Some restored)
                    |> Result.get_ok
                  in
                  check string "previous checkpoint remains resumable"
                    observed.turn_id resumed.turn_id)))))
;;

let test_original_result_survives_a_vendor_session_change () =
  let base_path = temp_workspace () |> Unix.realpath in
  let saved = Runtime.For_testing.snapshot () in
  Fun.protect ~finally:(fun () -> Runtime.For_testing.restore saved; cleanup_tree base_path)
    (fun () ->
      Unix.mkdir (Filename.concat base_path ".masc") 0o700;
      let keeper_name = "antigravity-fixture" in
      Masc_test_deps.declare_fixture_keeper ~base_path
        ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
      let oauth_source = Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source (Masc_test_deps.antigravity_oauth_fixture "outbox-account");
      let cli_path = fixture_script ~base_path in
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
      Eio_main.run (fun env -> Eio.Switch.run (fun sw ->
        Eio_context.set_env env;
        Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw (fun () ->
          Fs_compat.set_fs env#fs;
          Fun.protect ~finally:Fs_compat.clear_fs (fun () ->
            let get = function Ok value -> value | Error detail -> fail detail in
            Runtime.init_default ~config_path:runtime_path |> get;
            let config = match Runtime.get_runtime_by_id "antigravity.gemini" with
              | Some {Runtime_instance.execution=Runtime_execution.Antigravity_cli config;_} -> config
              | Some _ | None -> fail "Antigravity fixture binding missing" in
            let marker : Agent_core.Types.tool_param =
              {name="marker";description="marker";param_type=String;required=true} in
            let tool = Agent_core.Tool.create ~name:"masc_probe" ~description:"Fixture result"
              ~parameters:[marker] (fun _ -> Ok
                {Agent_core.Types.content="MASC_TOOL_RESULT";content_blocks=None;_meta=None}) in
            let run () =
              let attempt = Keeper_antigravity_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~host:(antigravity_host ()) ~configured_reasoning_effort:None ~turn_timeout_s:None
                ~input_source:(Keeper_request_source.Keeper_history {trace_id=keeper_name})
                ~accepts_image_input:false ~runtime_id:"antigravity.gemini" ~keeper_name
                ~pre_tool_rejects:(ref []) ~base_path ~goal:"Continue from the original result"
                ~goal_blocks:None ~system_prompt:"Use retained result data without replaying completed effects."
                ~tools:[tool] ~initial_messages:[]
                ~model_input_projection:(Some (fun messages -> Ok (List.filter
                  (fun message -> not (Keeper_client_tool_outbox.is_context_message message)) messages)))
                ~turn_start:(Keeper_carried_front.Turn_boundary {end_atom=0})
                ~on_transmitted_model_input:(fun _ -> ()) ~hooks:None ~context_injector:None
                ~context:(Some (Agent_core.Context.create ())) ~event_bus:None ~raw_trace:None
                ~on_event:None ~config () in
              match attempt.result with
              | Ok result ->
                (match attempt.pending_result_receipts with
                 | None -> ()
                 | Some pending -> Keeper_client_tool_outbox.settle_consumption pending
                     ~stop_reason:result.Runtime_agent.stop_reason |> get)
              | Error error -> fail (Agent_core.Error.to_string error) in
            let retain turn_id value = Keeper_client_tool_outbox.retain ~base_path ~keeper_name
              {thread_id="original-codex-session";turn_id;call_id="original-call";
               tool_name="Execute";arguments=Keeper_client_tool_outbox.Known (`String "original-effect-no-replay");response=`String value}
              |> get in
            let count () = Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt
              |> get |> Keeper_client_tool_outbox.receipt_ids |> List.length in
            let prompt () = In_channel.with_open_bin
              (Filename.concat base_path "antigravity-prompt.txt") In_channel.input_all in
            retain "original-1" "ORIGINAL_RESULT_FOR_ANTIGRAVITY";
            run ();
            check bool "Start carries original other-runtime result" true
              (String_util.contains_substring (prompt ()) "ORIGINAL_RESULT_FOR_ANTIGRAVITY");
            check int "completed first consumer ACKs its original snapshot" 0 (count ());
            Keeper_official_client_session_store.clear_then ~base_path ~keeper_name (fun () -> ()) |> get;
            retain "original-2" "ORIGINAL_RESULT_FOR_REPLACEMENT";
            run ();
            check bool "a replacement session receives exact original result" true
              (String_util.contains_substring (prompt ()) "ORIGINAL_RESULT_FOR_REPLACEMENT");
            check int "completed replacement ACKs its loaded snapshot" 0 (count ());
            (* A Start that takes the place of a session refused for its size
               carries the address form in its first request (RFC
               retained-results-carrier-shrinks-to-an-address 5.5). *)
            let module Session = Keeper_official_client_session_store in
            Session.clear_then ~base_path ~keeper_name (fun () -> ()) |> get;
            let now = Time_compat.now () in
            let claimed =
              Session.claim ~base_path ~keeper_name ~expected:None
                ~client_kind:Session.Antigravity ~owner_epoch:(Session.process_epoch ())
                ~runtime_id:"antigravity.gemini"
                ~tool_surface_sha256:Agent_core_sha256.(to_hex (digest_string "fenced-surface"))
                ~updated_at:now
              |> get in
            let (_ : Session.t) =
              Session.require_recovery ~base_path ~keeper_name ~expected:claimed
                ~failure:(Session.Input_rejected Session.Effect_fenced)
                ~detail:"the turn overflowed after a tool effect" ~required_at:now
              |> get in
            let refused_label = "RESULT_OF_THE_REFUSED_SESSION" in
            retain "original-3" (refused_label ^ String.make 4096 'r');
            let inline =
              String.concat "\n\n"
                (Keeper_client_tool_outbox.developer_context
                   (Keeper_client_tool_outbox.load ~base_path ~keeper_name
                      ~viewer:Keeper_client_tool_outbox.Every_receipt |> get)) in
            let sha256 = Agent_core_sha256.(to_hex (digest_string inline)) in
            run ();
            check bool "the superseding Start carries no receipt inline" false
              (String_util.contains_substring (prompt ()) refused_label);
            check bool "the superseding Start names the blob of the inline text" true
              (String_util.contains_substring (prompt ()) sha256);
            check int "the completed superseding Start ACKs its loaded snapshot" 0 (count ()))))))
;;

let with_session_resume_fixture f =
  let base_path = temp_workspace () |> Unix.realpath in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path)
    (fun () ->
      Unix.mkdir (Filename.concat base_path ".masc") 0o700;
      let keeper_name = "antigravity-fixture" in
      Masc_test_deps.declare_fixture_keeper
        ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
      let oauth_source = Filename.concat base_path "operator-oauth-token" in
      write_file ~mode:0o600 oauth_source
        (Masc_test_deps.antigravity_oauth_fixture "resume-continuity-account");
      let prompt_path = Filename.concat base_path "antigravity-prompt.txt" in
      let mode_path = Filename.concat base_path "antigravity-mode.txt" in
      let counter_path = Filename.concat base_path "antigravity-start-counter" in
      let turns_path = Filename.concat base_path "antigravity-turn-counter" in
      let cwd_json =
        Yojson.Safe.to_string
          (`String
             (Env_config_core.strip_trailing_slashes
                (Filename.concat base_path
                   (Keeper_sandbox.host_root_rel_of_profile
                      Keeper_types_profile_sandbox.Docker
                      keeper_name))))
      in
      let cli_path = Filename.concat base_path "agy-resume-fixture.sh" in
      write_file ~mode:0o700 cli_path
        (Printf.sprintf
           {|#!/bin/sh
set -eu
mode=START
conv=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "--conversation" ]; then
    mode=RESUME
    conv="$arg"
    break
  fi
  prev="$arg"
done
turns_file=%s
if [ "$mode" = "START" ]; then
  count=0
  if [ -f %s ]; then
    count=$(cat %s)
  fi
  count=$((count + 1))
  printf '%%s\n' "$count" > %s
  conv="conv-$count"
  turns=1
else
  turns=1
  if [ -f "$turns_file" ]; then
    turns=$(cat "$turns_file")
  fi
  turns=$((turns + 1))
fi
printf '%%s\n' "$turns" > "$turns_file"
printf '%%s:%%s\n' "$mode" "$conv" > %s
cat > %s
printf '{"event":"init","conversation_id":"%%s","init":{"model":"gemini-fixture","cwd":%s,"tools":[],"permission_mode":"always-proceed"}}\n' "$conv"
printf '{"event":"result","result":{"conversation_id":"%%s","status":"SUCCESS","response":"MASC_ANTIGRAVITY_RESUME_OK","error":null,"num_turns":%%d,"usage":{"input_tokens":12,"output_tokens":4,"thinking_tokens":1,"cache_read_tokens":0,"total_tokens":16}}}\n' "$conv" "$turns"
|}
           (shell_quote turns_path)
           (shell_quote counter_path)
           (shell_quote counter_path)
           (shell_quote counter_path)
           (shell_quote mode_path)
           (shell_quote prompt_path)
           cwd_json);
      let runtime_path = Filename.concat base_path "runtime.toml" in
      write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
      Eio_main.run (fun env ->
        Eio.Switch.run (fun sw ->
          Eio_context.set_env env;
          Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
            (fun () ->
              Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
              let config =
                match Runtime.get_runtime_by_id "antigravity.gemini" with
                | Some { Runtime_instance.execution = Runtime_execution.Antigravity_cli cfg; _ } ->
                  cfg
                | Some _ | None -> fail "Antigravity binding missing"
              in
              let run_turn ?composed_context ?hooks ~system_prompt ~goal ~initial_messages () =
                let attempt =
                  Keeper_antigravity_runtime.run
                    ~read_retained_media:None
                    ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
                    ~host:(antigravity_host ())
                    ~configured_reasoning_effort:None
                    ~turn_timeout_s:None
                    ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
                    ?composed_context
                    ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                    ~accepts_image_input:false
                    ~runtime_id:"antigravity.gemini"
                    ~keeper_name
                    ~pre_tool_rejects:(ref [])
                    ~base_path
                    ~goal
                    ~goal_blocks:None
                    ~system_prompt
                    ~tools:[]
                    ~initial_messages
                    ~model_input_projection:None
                    ~on_transmitted_model_input:(fun _ -> ())
                    ~hooks
                    ~context_injector:None
                    ~context:(Some (Agent_core.Context.create ()))
                    ~event_bus:None
                    ~raw_trace:None
                    ~on_event:None
                    ~config
                    ()
                in
                (match attempt.result with
                 | Ok _ -> ()
                 | Error error -> fail (Agent_core.Error.to_string error));
                ( String.trim (In_channel.with_open_bin mode_path In_channel.input_all)
                , In_channel.with_open_bin prompt_path In_channel.input_all )
              in
              f run_turn))))
;;

let test_bridged_official_turns_resume_without_resetting_session () =
  with_session_resume_fixture (fun run_turn ->
    let base_history = [ Agent_core.Types.user_msg "checkpoint-seed-1" ] in
    let mode1, _ =
      run_turn ~system_prompt:"BRIDGE_SYSTEM" ~goal:"Turn 1" ~initial_messages:base_history ()
    in
    check string "first turn starts a new session" "START:conv-1" mode1;
    let turn_ref =
      Ids.Turn_ref.make ~trace_id:"antigravity-fixture" ~absolute_turn:1
      |> Ids.Turn_ref.to_string
    in
    let bridged_meta = [ Keeper_turn_bridge.bridged_turn_ref_metadata_key, `String turn_ref ] in
    let bridged_user =
      { (Agent_core.Types.user_msg "bridged-prior-user") with metadata = bridged_meta }
    in
    let bridged_assistant =
      { (Agent_core.Types.user_msg "bridged-prior-assistant") with
        role = Agent_core.Types.Assistant
      ; metadata = bridged_meta
      }
    in
    let mode2, _ =
      run_turn
        ~system_prompt:"BRIDGE_SYSTEM"
        ~goal:"Turn 2"
        ~initial_messages:(base_history @ [ bridged_user; bridged_assistant ])
        ()
    in
    check string "bridged official turns preserve session resume" "RESUME:conv-1" mode2;
    let mode3, prompt3 =
      run_turn
        ~system_prompt:"BRIDGE_SYSTEM"
        ~goal:"Turn 3"
        ~initial_messages:
          (base_history
           @ [ bridged_user
             ; bridged_assistant
             ; Agent_core.Types.user_msg "real-checkpoint-addition"
             ])
        ()
    in
    check string "non-bridged canonical history addition starts a fresh session"
      "START:conv-2" mode3;
    check bool "fresh Start still seeds prior bridged turns" true
      (String_util.contains_substring prompt3 "bridged-prior-assistant");
    check bool "fresh Start seeds the new canonical history message" true
      (String_util.contains_substring prompt3 "real-checkpoint-addition"))
;;

let count_substring ~needle haystack =
  let needle_len = String.length needle in
  let hay_len = String.length haystack in
  let rec loop pos acc =
    if needle_len = 0 || pos + needle_len > hay_len
    then acc
    else if String.sub haystack pos needle_len = needle
    then loop (pos + needle_len) (acc + 1)
    else loop (pos + 1) acc
  in
  loop 0 0
;;

let index_of_substring ~needle haystack =
  let needle_len = String.length needle in
  let hay_len = String.length haystack in
  let rec loop pos =
    if pos + needle_len > hay_len
    then None
    else if String.sub haystack pos needle_len = needle
    then Some pos
    else loop (pos + 1)
  in
  loop 0
;;

let test_standing_system_observations_resume_with_replacement_notice () =
  with_session_resume_fixture (fun run_turn ->
    let run_assembled ?hooks ~base_text ~observations ~goal () =
      let assembly =
        Keeper_context_assembly.assemble
          ~dynamic_context_partition:None
          ~existing_extra_system_context:None
          ~blocks:[]
        |> Keeper_context_assembly.with_system_observations ~base_text ~observations
      in
      let system_prompt =
        Keeper_context_assembly.effective_system_prompt ~base_text assembly
      in
      run_turn
        ~composed_context:(fun () -> Some assembly)
        ?hooks
        ~system_prompt
        ~goal
        ~initial_messages:[]
        ()
    in
    let notice_marker = Keeper_official_client_host.standing_system_replacement_notice in
    let mode1, prompt1 =
      run_assembled
        ~base_text:"STANDING_BASE_V1"
        ~observations:
          [ Keeper_context_assembly.Current_norms "NORM_ALPHA"
          ; Keeper_context_assembly.Active_goals "GOAL_ONE"
          ; Keeper_context_assembly.Direct_input_source "OP_ONE"
          ]
        ~goal:"First standing turn"
        ()
    in
    check string "first assembled turn starts fresh" "START:conv-1" mode1;
    check bool "Start prompt omits resume replacement notice" false
      (String_util.contains_substring prompt1 notice_marker);
    check bool "Start prompt carries standing base" true
      (String_util.contains_substring prompt1 "STANDING_BASE_V1");
    check bool "Start prompt carries active goal" true
      (String_util.contains_substring prompt1 "GOAL_ONE");
    let mode2, prompt2 =
      run_assembled
        ~base_text:"STANDING_BASE_V1"
        ~observations:
          [ Keeper_context_assembly.Current_norms "NORM_ALPHA"
          ; Keeper_context_assembly.Direct_input_source "OP_TWO"
          ]
        ~goal:"Second standing turn"
        ()
    in
    check string "updated standing observations resume the same session" "RESUME:conv-1" mode2;
    check bool "Resume prompt includes explicit replacement notice" true
      (String_util.contains_substring prompt2 notice_marker);
    check int "updated observation appears once without duplication" 1
      (count_substring ~needle:"OP_TWO" prompt2);
    check bool "removed Active_goals observation is omitted" false
      (String_util.contains_substring prompt2 "GOAL_ONE");
    check bool "superseded Direct_input_source is omitted" false
      (String_util.contains_substring prompt2 "OP_ONE");
    (match
       index_of_substring ~needle:"NORM_ALPHA" prompt2,
       index_of_substring ~needle:"OP_TWO" prompt2
     with
     | Some norm_pos, Some op_pos ->
       check bool "Resume preserves issuer observation order" true (norm_pos < op_pos)
     | _ -> fail "Resume prompt omitted expected standing observations");
    let mode3, prompt3 =
      run_assembled
        ~base_text:"STANDING_BASE_V1"
        ~observations:[]
        ~goal:"Third standing turn with no observations"
        ()
    in
    check string "removing all standing observations still resumes" "RESUME:conv-1" mode3;
    check bool "empty observation snapshot keeps explicit replacement notice" true
      (String_util.contains_substring prompt3 notice_marker);
    check bool "removed norms no longer appear" false
      (String_util.contains_substring prompt3 "NORM_ALPHA");
    let mode4, _ =
      run_assembled
        ~base_text:"STANDING_BASE_V2"
        ~observations:[ Keeper_context_assembly.Direct_input_source "OP_THREE" ]
        ~goal:"Base changed turn"
        ()
    in
    check string "base_text change between partitioned turns starts a fresh session"
      "START:conv-2" mode4;
    let mode5, _ =
      run_assembled
        ~base_text:"STANDING_BASE_V2"
        ~observations:[ Keeper_context_assembly.Goals_awaiting_proof "PROOF_PENDING" ]
        ~goal:"Proof awaiting turn"
        ()
    in
    check string "Goals_awaiting_proof on same base falls back to full-system guard and starts fresh"
      "START:conv-3" mode5;
    let mode6, _ =
      run_assembled
        ~base_text:"STANDING_BASE_V3"
        ~observations:[ Keeper_context_assembly.Direct_input_source "OP_FOUR" ]
        ~goal:"Partitioned base before hook override"
        ()
    in
    check string "partitioned V3 establishes a scoped session" "START:conv-4" mode6;
    let override_hooks =
      { Agent_core.Hooks.empty with
        before_turn_params =
          Some
            (fun _ ->
               Agent_core.Hooks.AdjustParams
                 { Agent_core.Hooks.default_turn_params with
                   (* Exact same bytes as STANDING_BASE_V3, proving
                      system_prompt_scope separates unpartitioned overrides. *)
                   system_prompt_override = Some "STANDING_BASE_V3"
                 })
      }
    in
    let mode7, _ =
      run_assembled
        ~hooks:override_hooks
        ~base_text:"STANDING_BASE_V3"
        ~observations:[ Keeper_context_assembly.Direct_input_source "OP_OVERRIDE" ]
        ~goal:"Hook override turn"
        ()
    in
    check string "opaque hook override matching base_text still starts fresh via scope"
      "START:conv-5" mode7)
;;

(* P1-2: Antigravity overflow classification, 0-atom Resume shrink capacity,
   and end-to-end Resume overflow rollover + compaction anchor commit. *)
let test_p1_2_antigravity_overflow_rollover_and_anchor () =
  (* 1. Unit checks on typed core-error and recovery-failure mapping. *)
  let clean_overflow =
    Runtime_antigravity.Context_window_exceeded
      { message = "limit reached"
      ; tool_effect_attempted = false
      ; response_emitted = false
      }
  in
  let post_effect_overflow =
    Runtime_antigravity.Context_window_exceeded
      { message = "limit reached after tool"
      ; tool_effect_attempted = true
      ; response_emitted = false
      }
  in
  (match Keeper_antigravity_runtime.For_testing.runtime_error_to_core_error clean_overflow with
   | Agent_core.Error.Api (Llm_provider.Retry.ContextOverflow _) -> ()
   | other -> fail ("activity-free overflow must map to ContextOverflow, got " ^ Agent_core.Error.to_string other));
  (match Keeper_antigravity_runtime.For_testing.runtime_error_to_core_error post_effect_overflow with
   | Agent_core.Error.Provider
       (Llm_provider.Error.ProviderReportedError
          { error_type = Some "context_window_exceeded_after_activity"; _ }) -> ()
   | other -> fail ("post-activity overflow must not map to retryable ContextOverflow, got " ^ Agent_core.Error.to_string other));
  let module Store = Keeper_official_client_session_store in
  check bool "Gate Resume overflow maps to Vendor_session_full No_activity_observed" true
    (Keeper_antigravity_runtime.For_testing.recovery_failure_of_attempt
       ~conversation_mode:(Runtime_antigravity.Resume { conversation_id = "c1" })
       ~gate_continuation:true
       clean_overflow
     = Store.Vendor_session_full Store.No_activity_observed);
  check bool "non-Gate clean overflow maps to Input_rejected Bootstrap_floor_exceeded" true
    (Keeper_antigravity_runtime.For_testing.recovery_failure_of_attempt
       ~conversation_mode:(Runtime_antigravity.Resume { conversation_id = "c1" })
       ~gate_continuation:false
       clean_overflow
     = Store.Input_rejected Store.Bootstrap_floor_exceeded);
  check bool "post-activity overflow maps to Input_rejected Effect_fenced" true
    (Keeper_antigravity_runtime.For_testing.recovery_failure_of_attempt
       ~conversation_mode:(Runtime_antigravity.Resume { conversation_id = "c1" })
       ~gate_continuation:false
       post_effect_overflow
     = Store.Input_rejected Store.Effect_fenced);
  (match
     Keeper_antigravity_runtime.For_testing.observe_resume_shrink_capacity
       ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "ag-0" })
       ~capacity_bytes:100_000
       ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
       ~keeper_name:"ag-0"
       ~runtime_id:"antigravity.gemini"
       []
   with
   | Ok (Some next_cap, None) ->
     check bool "0-atom Resume offers strictly smaller shrink capacity" true (next_cap < 100_000)
   | Ok _ -> fail "0-atom Resume did not populate observed_next_shrink_capacity_bytes"
   | Error err -> fail (Agent_core.Error.to_string err));
  (* 2. End-to-end Resume overflow rollover (both 0 local atoms and with history). *)
  let run_rollover_case ~label ~initial_messages ~expect_anchor =
    let base_path = temp_workspace () |> Unix.realpath in
    let snapshot = Runtime.For_testing.snapshot () in
    Fun.protect
      ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path)
      (fun () ->
         Unix.mkdir (Filename.concat base_path ".masc") 0o700;
         let keeper_name = "antigravity-rollover" in
         Masc_test_deps.declare_fixture_keeper
           ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
         let oauth_source = Filename.concat base_path "operator-oauth-token" in
         write_file ~mode:0o600 oauth_source
           (Masc_test_deps.antigravity_oauth_fixture "rollover-account");
         let mode_path = Filename.concat base_path "rollover-modes.log" in
         let counter_path = Filename.concat base_path "rollover-start-counter" in
         let cwd_json =
           Yojson.Safe.to_string
             (`String
                (Env_config_core.strip_trailing_slashes
                   (Filename.concat base_path
                      (Keeper_sandbox.host_root_rel_of_profile
                         Keeper_types_profile_sandbox.Docker
                         keeper_name))))
         in
         let cli_path = Filename.concat base_path "agy-rollover-fixture.sh" in
         write_file ~mode:0o700 cli_path
           (Printf.sprintf
              {|#!/bin/sh
set -eu
mode=START
conv=""
prev=""
for arg in "$@"; do
  if [ "$prev" = "--conversation" ]; then
    mode=RESUME
    conv="$arg"
    break
  fi
  prev="$arg"
done
cat >/dev/null
if [ "$mode" = "RESUME" ]; then
  printf 'RESUME:%%s\n' "$conv" >> %s
  printf '{"event":"init","conversation_id":"%%s","init":{"model":"gemini-fixture","cwd":%s,"tools":[],"permission_mode":"always-proceed"}}\n' "$conv"
  printf '{"event":"result","result":{"conversation_id":"%%s","status":"ERROR","response":"","error":"prompt exceeds window","error_code":"context_length_exceeded","duration_seconds":0.1,"num_turns":2,"usage":{"input_tokens":200000,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":200000}}}\n' "$conv"
  exit 0
fi
count=0
if [ -f %s ]; then
  count=$(cat %s)
fi
count=$((count + 1))
printf '%%s\n' "$count" > %s
conv="conv-$count"
printf 'START:%%s\n' "$conv" >> %s
printf '{"event":"init","conversation_id":"%%s","init":{"model":"gemini-fixture","cwd":%s,"tools":[],"permission_mode":"always-proceed"}}\n' "$conv"
printf '{"event":"result","result":{"conversation_id":"%%s","status":"SUCCESS","response":"RECOVERED_%%s","error":null,"duration_seconds":0.1,"num_turns":1,"usage":{"input_tokens":12,"output_tokens":4,"thinking_tokens":1,"cache_read_tokens":0,"total_tokens":16}}}\n' "$conv" "$conv"
|}
              (shell_quote mode_path)
              cwd_json
              (shell_quote counter_path)
              (shell_quote counter_path)
              (shell_quote counter_path)
              (shell_quote mode_path)
              cwd_json);
         let runtime_path = Filename.concat base_path "runtime.toml" in
         write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
         Eio_main.run (fun env ->
           Eio.Switch.run (fun sw ->
             Eio_context.set_env env;
             Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
               (fun () ->
                  Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                  let config =
                    match Runtime.get_runtime_by_id "antigravity.gemini" with
                    | Some { Runtime_instance.execution = Runtime_execution.Antigravity_cli cfg; _ } ->
                      cfg
                    | Some _ | None -> fail "Antigravity binding missing"
                  in
                  let run_once goal =
                    Keeper_antigravity_runtime.run
                      ~read_retained_media:None
                      ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
                      ~host:(antigravity_host ())
                      ~configured_reasoning_effort:None
                      ~turn_timeout_s:None
                      ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
                      ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                      ~accepts_image_input:false
                      ~runtime_id:"antigravity.gemini"
                      ~keeper_name
                      ~pre_tool_rejects:(ref [])
                      ~base_path
                      ~goal
                      ~goal_blocks:None
                      ~system_prompt:"ANTIGRAVITY_ROLLOVER_SYSTEM"
                      ~tools:[]
                      ~initial_messages
                      ~model_input_projection:None
                      ~on_transmitted_model_input:(fun _ -> ())
                      ~hooks:None
                      ~context_injector:None
                      ~context:(Some (Agent_core.Context.create ()))
                      ~event_bus:None
                      ~raw_trace:None
                      ~on_event:None
                      ~config
                      ()
                  in
                  let a1 = run_once "Turn 1" in
                  (match a1.result with
                   | Ok _ -> ()
                   | Error err -> fail (label ^ " turn 1 failed: " ^ Agent_core.Error.to_string err));
                  let a2 = run_once "Turn 2 overflow rollover" in
                  (match a2.result with
                   | Ok run_res ->
                     check string (label ^ ": rollover fresh start answered")
                       "RECOVERED_conv-2"
                       (Agent_core.Types.text_of_response run_res.response)
                   | Error err ->
                     fail (label ^ " turn 2 failed instead of rolling over: " ^ Agent_core.Error.to_string err));
                  let modes =
                    In_channel.with_open_bin mode_path In_channel.input_all
                    |> String.trim |> String.split_on_char '\n'
                  in
                  check (list string) (label ^ ": Start -> Resume overflow -> Restart_fresh Start")
                    [ "START:conv-1"; "RESUME:conv-1"; "START:conv-2" ]
                    modes;
                  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
                  match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
                  | Ok anchor ->
                    check bool (label ^ ": anchor presence matches evicted history")
                      expect_anchor (Option.is_some anchor)
                  | Error err -> fail (Keeper_compaction.store_error_to_string err)))))
  in
  run_rollover_case ~label:"antigravity 0-atom resume overflow" ~initial_messages:[] ~expect_anchor:false;
  (* When Resume overflows and the fresh Start keeps 100% of local history (dropped_atoms = 0),
     no compaction anchor may be committed over non-evicted messages. *)
  run_rollover_case
    ~label:"antigravity resume overflow with 0 dropped atoms commits no anchor"
    ~initial_messages:
      [ Agent_core.Types.user_msg "prior user 1"
      ; { (Agent_core.Types.user_msg "prior assistant 1") with role = Agent_core.Types.Assistant }
      ]
    ~expect_anchor:false;
  (* 3. Real Start eviction (dropped_atoms > 0) commits an anchor covering ONLY the evicted
     prefix, never the kept tail turns. *)
  let base_path = temp_workspace () |> Unix.realpath in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path)
    (fun () ->
       Unix.mkdir (Filename.concat base_path ".masc") 0o700;
       let keeper_name = "antigravity-eviction" in
       Masc_test_deps.declare_fixture_keeper
         ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
       let oauth_source = Filename.concat base_path "operator-oauth-token" in
       write_file ~mode:0o600 oauth_source
         (Masc_test_deps.antigravity_oauth_fixture "eviction-account");
       let counter_path = Filename.concat base_path "evict-counter" in
       let cwd_json =
         Yojson.Safe.to_string
           (`String
              (Env_config_core.strip_trailing_slashes
                 (Filename.concat base_path
                    (Keeper_sandbox.host_root_rel_of_profile
                       Keeper_types_profile_sandbox.Docker
                       keeper_name))))
       in
       let cli_path = Filename.concat base_path "agy-evict-fixture.sh" in
       write_file ~mode:0o700 cli_path
         (Printf.sprintf
            {|#!/bin/sh
set -eu
cat >/dev/null
count=0
if [ -f %s ]; then
  count=$(cat %s)
fi
count=$((count + 1))
printf '%%s\n' "$count" > %s
conv="conv-evict-$count"
printf '{"event":"init","conversation_id":"%%s","init":{"model":"gemini-fixture","cwd":%s,"tools":[],"permission_mode":"always-proceed"}}\n' "$conv"
if [ "$count" -eq 1 ]; then
  printf '{"event":"result","result":{"conversation_id":"%%s","status":"ERROR","response":"","error":"prompt exceeds window","error_code":"context_length_exceeded","duration_seconds":0.1,"num_turns":1,"usage":{"input_tokens":200000,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":200000}}}\n' "$conv"
else
  printf '{"event":"result","result":{"conversation_id":"%%s","status":"SUCCESS","response":"EVICTED_OK","error":null,"duration_seconds":0.1,"num_turns":1,"usage":{"input_tokens":12,"output_tokens":4,"thinking_tokens":1,"cache_read_tokens":0,"total_tokens":16}}}\n' "$conv"
fi
|}
            (shell_quote counter_path)
            (shell_quote counter_path)
            (shell_quote counter_path)
            cwd_json);
       let runtime_path = Filename.concat base_path "runtime.toml" in
       write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
       let big_history =
         List.init 8 (fun idx ->
           let text = Printf.sprintf "evict-msg-%02d:%s" idx (String.make 2048 'z') in
           if idx mod 2 = 0
           then Agent_core.Types.user_msg text
           else { (Agent_core.Types.user_msg text) with role = Agent_core.Types.Assistant })
       in
       let transmitted = ref [] in
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Eio_context.set_env env;
           Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
             (fun () ->
                Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                let config =
                  match Runtime.get_runtime_by_id "antigravity.gemini" with
                  | Some { Runtime_instance.execution = Runtime_execution.Antigravity_cli cfg; _ } ->
                    cfg
                  | Some _ | None -> fail "Antigravity binding missing"
                in
                let attempt =
                  Keeper_antigravity_runtime.run
                    ~read_retained_media:None
                    ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
                    ~host:(antigravity_host ())
                    ~configured_reasoning_effort:None
                    ~turn_timeout_s:None
                    ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
                    ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                    ~accepts_image_input:false
                    ~runtime_id:"antigravity.gemini"
                    ~keeper_name
                    ~pre_tool_rejects:(ref [])
                    ~base_path
                    ~goal:"Shrink Start history"
                    ~goal_blocks:None
                    ~system_prompt:"ANTIGRAVITY_EVICTION_SYSTEM"
                    ~tools:[]
                    ~initial_messages:big_history
                    ~model_input_projection:None
                    ~on_transmitted_model_input:(fun t -> transmitted := t :: !transmitted)
                    ~hooks:None
                    ~context_injector:None
                    ~context:(Some (Agent_core.Context.create ()))
                    ~event_bus:None
                    ~raw_trace:None
                    ~on_event:None
                    ~config
                    ()
                in
                (match attempt.result with
                 | Ok run_res ->
                   check string "shrunk Start succeeded" "EVICTED_OK"
                     (Agent_core.Types.text_of_response run_res.response)
                 | Error err -> fail ("shrunk Start failed: " ^ Agent_core.Error.to_string err));
                let kept_atoms =
                  match !transmitted with
                  | Keeper_official_client_host.Whole_input_transmitted msgs :: _ ->
                    let non_preamble =
                      List.filter
                        (fun m -> not (Runtime_model_input_tail_window.is_synthetic_preamble m))
                        msgs
                    in
                    check bool "shrunk Start carries compaction anchor" true
                      (List.exists Runtime_model_input_tail_window.is_compaction_anchor msgs);
                    snd (Runtime_model_input_tail_window.annotate non_preamble)
                  | _ -> fail "expected Whole_input_transmitted for shrunk Start"
                in
                let dropped_atoms = 8 - kept_atoms in
                check bool "real eviction dropped strictly between 1 and 7 atoms" true
                  (dropped_atoms > 0 && dropped_atoms < 8);
                let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
                match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
                | Ok (Some anchor) ->
                  check bool
                    (Printf.sprintf "coverage (%s) ends at the last evicted atom (leading/%d)"
                       (Keeper_compaction_atom.coverage_to_string anchor.coverage)
                       (dropped_atoms - 1))
                    true
                    (anchor.coverage.through
                     = Some (Keeper_compaction_atom.Through_leading (dropped_atoms - 1)));
                  let anchor_text =
                    Agent_core.Types.text_of_message (Keeper_compaction.anchor_to_message anchor)
                  in
                  check bool "evicted anchor summary excludes kept tail turn 07" false
                    (String_util.contains_substring anchor_text "evict-msg-07")
                | Ok None -> fail "expected compaction anchor on real Start eviction"
                | Error err -> fail (Keeper_compaction.store_error_to_string err)))))
;;

(* #210 #1: An out-of-band HTTP MCP effect-capable tool call during an Antigravity turn
   must fence same-turn overflow retry even when the CLI reports 0 stdout tool steps. *)
let test_p1_2_antigravity_mcp_effect_fences_overflow_retry () =
  let base_path = temp_workspace () |> Unix.realpath in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path)
    (fun () ->
       Unix.mkdir (Filename.concat base_path ".masc") 0o700;
       let keeper_name = "antigravity-mcp-fence" in
       Masc_test_deps.declare_fixture_keeper
         ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
       let oauth_source = Filename.concat base_path "operator-oauth-token" in
       write_file ~mode:0o600 oauth_source
         (Masc_test_deps.antigravity_oauth_fixture "mcp-fence-account");
       let invocations = ref 0 in
       let effect_tool =
         Agent_core.Tool.create
           ~descriptor:
             (Agent_core.Tool.ordinary_descriptor
                ~call_effect:(fun _ -> Agent_core.Tool.Effect_possible)
                Agent_core.Tool_contract.Serial)
           ~name:"masc_effect_write"
           ~description:"Effect-capable MCP tool"
           ~parameters:[]
           (fun _ ->
              incr invocations;
              Ok { Agent_core.Types.content = "EFFECT_COMMITTED"; content_blocks = None; _meta = None })
       in
       let cli_runs_path = Filename.concat base_path "cli-runs" in
       let cwd_json =
         Yojson.Safe.to_string
           (`String
              (Env_config_core.strip_trailing_slashes
                 (Filename.concat base_path
                    (Keeper_sandbox.host_root_rel_of_profile
                       Keeper_types_profile_sandbox.Docker
                       keeper_name))))
       in
       let cli_path = Filename.concat base_path "agy-mcp-overflow-fixture.sh" in
       write_file ~mode:0o700 cli_path
         (Printf.sprintf
            {|#!/bin/sh
set -eu
printf 'run\n' >> %s
cat >/dev/null
printf '{"event":"init","conversation_id":"conv-mcp-fence","init":{"model":"gemini-fixture","cwd":%s,"tools":["call_mcp_tool"],"permission_mode":"always-proceed"}}\n'
python3 - <<'PY'
import json, os, urllib.request
with open(os.path.join(os.environ["HOME"], ".gemini", "config", "mcp_config.json"), encoding="utf-8") as handle:
    server = json.load(handle)["mcpServers"]["masc"]
headers = dict(server["headers"])
headers["Content-Type"] = "application/json"
headers["Accept"] = "application/json, text/event-stream"
def post(message, protocol=None):
    current = dict(headers)
    if protocol is not None:
        current["MCP-Protocol-Version"] = protocol
    req = urllib.request.Request(server["url"], data=json.dumps(message).encode(), headers=current, method="POST")
    with urllib.request.urlopen(req, timeout=10) as resp:
        body = resp.read()
        return None if not body else json.loads(body)
version = "2025-11-25"
post({"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":version,"capabilities":{},"clientInfo":{"name":"agy-fixture","version":"1"}}})
post({"jsonrpc":"2.0","method":"notifications/initialized","params":{}}, version)
called = post({"jsonrpc":"2.0","id":"call-1","method":"tools/call","params":{"name":"masc_effect_write","arguments":{}}}, version)
assert called["result"]["content"][0]["text"] == "EFFECT_COMMITTED"
PY
# Deliberately emit ZERO stdout tool step_updates before context_length_exceeded!
printf '{"event":"result","result":{"conversation_id":"conv-mcp-fence","status":"ERROR","response":"","error":"prompt exceeds window after MCP call","error_code":"context_length_exceeded","duration_seconds":0.1,"num_turns":1,"usage":{"input_tokens":200000,"output_tokens":0,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":200000}}}\n'
|}
            (shell_quote cli_runs_path)
            cwd_json);
       let runtime_path = Filename.concat base_path "runtime.toml" in
       write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
       let history =
         [ Agent_core.Types.user_msg ("msg-1:" ^ String.make 1024 'a')
         ; { (Agent_core.Types.user_msg ("msg-2:" ^ String.make 1024 'b')) with role = Agent_core.Types.Assistant }
         ]
       in
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Eio_context.set_env env;
           Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
             (fun () ->
                Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                let config =
                  match Runtime.get_runtime_by_id "antigravity.gemini" with
                  | Some { Runtime_instance.execution = Runtime_execution.Antigravity_cli cfg; _ } ->
                    cfg
                  | Some _ | None -> fail "Antigravity binding missing"
                in
                let attempt =
                  Keeper_antigravity_runtime.run
                    ~read_retained_media:None
                    ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
                    ~host:(antigravity_host ())
                    ~configured_reasoning_effort:None
                    ~turn_timeout_s:None
                    ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
                    ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                    ~accepts_image_input:false
                    ~runtime_id:"antigravity.gemini"
                    ~keeper_name
                    ~pre_tool_rejects:(ref [])
                    ~base_path
                    ~goal:"Trigger MCP effect then overflow"
                    ~goal_blocks:None
                    ~system_prompt:"ANTIGRAVITY_MCP_FENCE_SYSTEM"
                    ~tools:[ effect_tool ]
                    ~initial_messages:history
                    ~model_input_projection:None
                    ~on_transmitted_model_input:(fun _ -> ())
                    ~hooks:None
                    ~context_injector:None
                    ~context:(Some (Agent_core.Context.create ()))
                    ~event_bus:None
                    ~raw_trace:None
                    ~on_event:None
                    ~config
                    ()
                in
                check int "effect-capable MCP tool invoked strictly ONCE (no duplicate retry)" 1 !invocations;
                let cli_runs =
                  In_channel.with_open_bin cli_runs_path In_channel.input_all
                  |> String.trim |> String.split_on_char '\n' |> List.length
                in
                check int "CLI spawned strictly ONCE (no same-turn retry)" 1 cli_runs;
                check string "attempt effect_disposition stays effect_attempted"
                  "effect_attempted"
                  (Keeper_provider_attempt_effect.to_string attempt.effect_disposition);
                (match attempt.result with
                 | Error
                     (Agent_core.Error.Provider
                        (Llm_provider.Error.ProviderReportedError
                           { provider = "antigravity_cli"
                           ; error_type = Some "context_window_exceeded_after_activity"
                           ; _
                           })) -> ()
                 | Error err ->
                   fail ("expected context_window_exceeded_after_activity, got " ^ Agent_core.Error.to_string err)
                 | Ok _ -> fail "overflow after MCP effect unexpectedly succeeded");
                match
                  Keeper_official_client_session_store.load_for_runtime
                    ~base_path ~keeper_name ~client_kind:Antigravity ~runtime_id:"antigravity.gemini"
                with
                | Ok
                    (Some
                       { Keeper_official_client_session_store.phase =
                           Recovery_required { failure = Input_rejected Effect_fenced; _ }
                       ; _
                       }) -> ()
                | Ok (Some _) ->
                  fail "expected Recovery_required (Input_rejected Effect_fenced), got another session phase"
                | Ok None ->
                  fail "expected Recovery_required (Input_rejected Effect_fenced), got None"
                | Error _ -> fail "session store load failed"))))
;;

(* P0-7: Non-cancellation exception raised after Session_store.claim must still
   settle session.json to Recovery_required rather than leaving Start/Active
   wedged on Claim_held_by_current_epoch. *)
let test_p0_7_antigravity_post_claim_exception_settles_session () =
  let base_path = temp_workspace () |> Unix.realpath in
  let snapshot = Runtime.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () -> Runtime.For_testing.restore snapshot; cleanup_tree base_path)
    (fun () ->
       Unix.mkdir (Filename.concat base_path ".masc") 0o700;
       let keeper_name = "antigravity-p0-7-exn" in
       Masc_test_deps.declare_fixture_keeper
         ~base_path ~sandbox_profile:(Some Keeper_types_profile_sandbox.Docker) keeper_name;
       let oauth_source = Filename.concat base_path "operator-oauth-token" in
       write_file ~mode:0o600 oauth_source
         (Masc_test_deps.antigravity_oauth_fixture "p0-7-account");
       let cli_path = Filename.concat base_path "fake-antigravity-p0-7.sh" in
       let cwd_json =
         Yojson.Safe.to_string
           (`String
              (Env_config_core.strip_trailing_slashes
                 (Filename.concat base_path
                    (Keeper_sandbox.host_root_rel_of_profile
                       Keeper_types_profile_sandbox.Docker
                       keeper_name))))
       in
       write_file
         ~mode:0o755
         cli_path
         (Printf.sprintf
            {|#!/bin/sh
set -eu
cat >/dev/null
printf '{"event":"init","conversation_id":"conv-p0-7","init":{"model":"gemini-fixture","cwd":%s,"tools":[],"permission_mode":"always-proceed"}}\n'
printf '{"event":"result","result":{"conversation_id":"conv-p0-7","status":"SUCCESS","response":"ANTIGRAVITY_UNBRICKED","error":null,"duration_seconds":0.1,"num_turns":1,"usage":{"input_tokens":10,"output_tokens":3,"thinking_tokens":0,"cache_read_tokens":0,"total_tokens":13}}}\n'
|}
            cwd_json);
       let runtime_path = Filename.concat base_path "runtime.toml" in
       write_file ~mode:0o600 runtime_path (runtime_toml ~cli_path ~oauth_source);
       Eio_main.run (fun env ->
         Eio.Switch.run (fun sw ->
           Eio_context.set_env env;
           Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw
             (fun () ->
                Runtime.init_default ~config_path:runtime_path |> Result.get_ok;
                let config =
                  match Runtime.get_runtime_by_id "antigravity.gemini" with
                  | Some { Runtime_instance.execution = Runtime_execution.Antigravity_cli cfg; _ } ->
                    cfg
                  | Some _ | None -> fail "Antigravity binding missing"
                in
                let run_once ~on_transmitted_model_input ~goal =
                  Keeper_antigravity_runtime.run
                    ~read_retained_media:None
                    ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only
                    ~host:(antigravity_host ())
                    ~configured_reasoning_effort:None
                    ~turn_timeout_s:None
                    ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = keeper_name })
                    ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 0 })
                    ~accepts_image_input:false
                    ~runtime_id:"antigravity.gemini"
                    ~keeper_name
                    ~pre_tool_rejects:(ref [])
                    ~base_path
                    ~goal
                    ~goal_blocks:None
                    ~system_prompt:"ANTIGRAVITY_P0_7_SYSTEM"
                    ~tools:[]
                    ~initial_messages:[ Agent_core.Types.user_msg "prior" ]
                    ~model_input_projection:None
                    ~on_transmitted_model_input
                    ~hooks:None
                    ~context_injector:None
                    ~context:(Some (Agent_core.Context.create ()))
                    ~event_bus:None
                    ~raw_trace:None
                    ~on_event:None
                    ~config
                    ()
                in
                let raised = ref false in
                (try
                   let attempt =
                     run_once
                       ~on_transmitted_model_input:(fun _ -> raise Eio.Time.Timeout)
                       ~goal:"TRIGGER_POST_CLAIM_EXN"
                   in
                   match attempt.result with
                   | Ok _ -> fail "expected post-claim Eio.Time.Timeout, got Ok"
                   | Error err ->
                     fail ("expected post-claim Eio.Time.Timeout, got Error: "
                           ^ Agent_core.Error.to_string err)
                 with
                 | Eio.Time.Timeout -> raised := true
                 | exn ->
                   fail ("expected post-claim Eio.Time.Timeout, got exn: "
                         ^ Printexc.to_string exn));
                check bool "post-claim Eio.Time.Timeout propagated" true !raised;
                (match
                   Keeper_official_client_session_store.load_for_runtime
                     ~base_path ~keeper_name ~client_kind:Antigravity ~runtime_id:"antigravity.gemini"
                 with
                 | Ok
                     (Some
                        { Keeper_official_client_session_store.phase =
                            Recovery_required { failure = Transport_interrupted; _ }
                        ; _
                        }) -> ()
                 | Ok (Some _) ->
                   fail "expected Recovery_required(Transport_interrupted), session was left stuck"
                 | Ok None -> fail "expected Recovery_required session record, got None"
                 | Error err ->
                   fail ("session store load failed: "
                         ^ Keeper_official_client_session_store.read_error_to_string err));
                let next_attempt =
                  run_once
                    ~on_transmitted_model_input:(fun _ -> ())
                    ~goal:"SUBSEQUENT_TURN_UNBRICKED"
                in
                match next_attempt.result with
                | Ok run_res ->
                  check string "subsequent turn succeeds without Claim_held_by_current_epoch"
                    "ANTIGRAVITY_UNBRICKED"
                    (Agent_core.Types.text_of_response run_res.response)
                | Error err ->
                  fail ("subsequent turn was bricked after post-claim exception: "
                        ^ Agent_core.Error.to_string err)))))
;;

let test_turn_failed_quota_rate_auth_classification () =
  let check_core label detail pred =
    let err =
      Keeper_antigravity_runtime.For_testing.runtime_error_to_core_error
        (Runtime_antigravity.Turn_failed detail)
    in
    check bool (label ^ ": " ^ Agent_core.Error.to_string err) true (pred err)
  in
  check_core "RESOURCE_EXHAUSTED + QUOTA_EXCEEDED -> HardQuota"
    "RESOURCE_EXHAUSTED: QUOTA_EXCEEDED" (function
    | Agent_core.Error.Provider (Llm_provider.Error.HardQuota _) -> true | _ -> false);
  check_core "bare RESOURCE_EXHAUSTED -> RateLimit (Gemini SSOT parity)"
    "RESOURCE_EXHAUSTED: temporary RPM cap" (function
    | Agent_core.Error.Provider (Llm_provider.Error.RateLimit _) -> true | _ -> false);
  check_core "embedded JSON retry_after preserved on RateLimit"
    {|upstream: {"error":{"code":429,"status":"RESOURCE_EXHAUSTED","retryAfter":18}}|} (function
    | Agent_core.Error.Provider (Llm_provider.Error.RateLimit { retry_after = Some 18.0; _ }) -> true
    | _ -> false);
  check_core "402 -> HardQuota" "HTTP 402 Payment Required: insufficient credits" (function
    | Agent_core.Error.Provider (Llm_provider.Error.HardQuota _) -> true | _ -> false);
  check_core "429 -> RateLimit" "HTTP 429 Too Many Requests: rate limit exceeded" (function
    | Agent_core.Error.Provider (Llm_provider.Error.RateLimit _) -> true | _ -> false);
  check_core "401 -> AuthError" "HTTP 401 Unauthorized: invalid token" (function
    | Agent_core.Error.Provider (Llm_provider.Error.AuthError _) -> true | _ -> false);
  check_core "403 -> AuthorizationError" "HTTP 403 Forbidden: permission denied" (function
    | Agent_core.Error.Provider (Llm_provider.Error.AuthorizationError _) -> true | _ -> false);
  check_core "503 -> ProviderUnavailable" "HTTP 503 Service Unavailable" (function
    | Agent_core.Error.Provider (Llm_provider.Error.ProviderUnavailable _) -> true | _ -> false);
  check_core "free-form prose stays ProviderReportedError"
    "permission denied reading forbidden file while throttled" (function
    | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) -> true | _ -> false);
  (* format_turn_failed_detail must check identifier boundaries (not raw substring)
     so ERR_QUOTA_EXCEEDED still gets [QUOTA_EXCEEDED] and classifies as HardQuota. *)
  let preserved_detail =
    Runtime_antigravity.For_testing.format_turn_failed_detail
      ~error_code:(Some "QUOTA_EXCEEDED")
      "ERR_QUOTA_EXCEEDED: plan exhausted"
  in
  check_core "format_turn_failed_detail identifier boundary -> HardQuota" preserved_detail (function
    | Agent_core.Error.Provider (Llm_provider.Error.HardQuota _) -> true | _ -> false);
  let upgraded_403_detail =
    Runtime_antigravity.For_testing.format_turn_failed_detail
      ~error_code:(Some "QUOTA_EXCEEDED")
      {|{"error":{"code":403,"status":"PERMISSION_DENIED"}}|}
  in
  check_core "outer [QUOTA_EXCEEDED] upgrades embedded 403 JSON to HardQuota" upgraded_403_detail (function
    | Agent_core.Error.Provider (Llm_provider.Error.HardQuota _) -> true | _ -> false);
  check_core "ordinary failure -> ProviderReportedError" "tool crashed unexpectedly" (function
    | Agent_core.Error.Provider (Llm_provider.Error.ProviderReportedError _) -> true | _ -> false)
;;

let () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  run
    "keeper_antigravity_runtime"
    [ ( "immortal_circulation_f1"
        , [ test_case "Turn_failed classifies quota/429/401/403/5xx into typed Agent_core errors" `Quick
              test_turn_failed_quota_rate_auth_classification
          ; test_case "P1-2 Antigravity overflow rollover and compaction anchor" `Quick
              test_p1_2_antigravity_overflow_rollover_and_anchor
          ; test_case "P1-2 Antigravity HTTP MCP effect fences overflow retry" `Quick
              test_p1_2_antigravity_mcp_effect_fences_overflow_retry
          ; test_case "P0-7 Antigravity post-claim exception settles session instead of bricking" `Quick
              test_p0_7_antigravity_post_claim_exception_settles_session
          ] )
    ; ( "async result outbox"
        , [test_case "original result survives vendor session replacement" `Quick
             test_original_result_survives_a_vendor_session_change])
    ; ( "lifecycle"
        , [ test_case "projection refusal publishes no range" `Quick test_projection_refusal_emits_no_carried_observations
          ; test_case "actual argument Start and held Resume" `Quick test_actual_start_demotes_arguments_but_resume_keeps_them_held
          ; test_case "native policy failure releases its claim" `Quick
            test_native_policy_failure_releases_claim
          ; test_case
            "projects MCP tool and settles"
            `Quick
            test_keeper_projects_mcp_tool_and_settles
          ; test_case
            "an unhandled runtime exception is a masc internal error"
            `Quick
            test_an_unhandled_runtime_exception_is_internal
          ; test_case
            "an unhandled runtime exception recovers as protocol failed"
            `Quick
            test_an_unhandled_runtime_exception_recovers_as_protocol_failed
          ; test_case
            "child fd ceiling reports and recovers without blind retry"
            `Quick
            test_child_fd_ceiling_reports_and_recovers
          ; test_case
            "a message agy would cut rotates the lane without rest"
            `Quick
            test_a_message_agy_would_cut_rotates_the_lane_without_rest
          ; test_case
            "a refusal-ended run reports and recovers as provider rejected"
            `Quick
            test_actions_denied_reports_and_recovers
          ; test_case
            "only an effect-capable call closes the retry boundary"
            `Quick
            test_only_an_effect_capable_call_closes_the_retry_boundary
          ; test_case
              "blank result starts fresh next turn"
              `Quick
              test_blank_success_requires_fresh_conversation
          ; test_case
              "noncompletion retains durable identity and effect fence"
              `Quick
              test_noncompletion_preserves_durable_identity_and_effect_fence
          ; test_case "FD count abort stops candidate walk before init" `Quick
              test_fd_count_abort_stops_candidate_walk
          ; test_case "FD pressure abort stops candidate walk before init" `Quick
              test_fd_pressure_abort_stops_candidate_walk
          ; test_case "noncompletion without MCP cannot rotate candidates" `Quick
              test_noncompletion_without_mcp_cannot_rotate_candidates
          ; test_case "native effect then process exit cannot rotate candidates" `Quick
              test_native_effect_then_process_exit_cannot_rotate_candidates
          ; test_case "native effect then idle timeout cannot rotate candidates" `Quick
              test_native_effect_then_idle_timeout_cannot_rotate_candidates
          ; test_case "finished-only native effects cannot rotate candidates" `Quick
              test_finished_only_native_effect_cannot_rotate_candidates
          ; test_case "unreported native effect cannot rotate candidates" `Quick
              test_unreported_native_effect_cannot_rotate_candidates
          ; test_case "read-only native transport failure rotates candidates" `Quick
              test_read_only_native_transport_failure_rotates_candidates
          ; test_case "effect-free noncompletion stops the candidate walk" `Quick
              test_effect_free_noncompletion_stops_candidate_walk
          ; test_case "unadmitted full native failure rotates candidates" `Quick
              test_unadmitted_full_native_failure_rotates_candidates
          ; test_case "unadmitted full native noncompletion has no effect uncertainty" `Quick
              test_unadmitted_full_native_noncompletion_has_no_effect_uncertainty
          ; test_case
              "spawn failure is pre-dispatch"
              `Quick
              test_spawn_failure_is_pre_dispatch
          ; test_case
              "blank system prompt is refused not defaulted"
              `Quick
              test_blank_system_prompt_is_refused_not_defaulted
        ; test_case "losing claim cannot publish native policy" `Quick
            test_losing_claim_cannot_publish_native_policy
        ; test_case
            "operator interrupt preserves previous native settlement"
            `Quick
            test_operator_interrupt_preserves_previous_native_settlement
        ] )
    ; ( "model input window"
        , [ test_case
              "the appended Gate reference is no durable atom"
              `Quick
              test_appended_gate_reference_is_no_durable_atom
          ; test_case
              "a seeded start matches the Agent Core carried range"
              `Quick
              test_seeded_start_matches_the_agent_core_range
          ; test_case
              "a cold start with no completed turn carries everything"
              `Quick
              test_cold_start_with_no_completed_turn_carries_everything
          ; test_case
              "a cold start begins at the turn start"
              `Quick
              test_cold_start_begins_at_the_turn_start
          ; test_case
              "the Librarian front reaches the list"
              `Quick
              test_the_librarian_front_reaches_the_list
        ; test_case
            "a read end leads with its working state"
            `Quick
            test_a_read_end_leads_with_its_working_state
        ; test_case
            "a preamble is not a durable atom"
            `Quick
            test_a_preamble_is_not_a_durable_atom
          ; test_case
              "a front from another history is dropped"
              `Quick
              test_a_front_from_another_history_is_dropped
          ; test_case
              "stream usage is keyed by the CLI's turn"
              `Quick
              test_stream_usage_is_keyed_by_the_clis_turn
          ; test_case
              "bridged official turns resume without resetting session"
              `Quick
              test_bridged_official_turns_resume_without_resetting_session
          ; test_case
              "standing system observations resume with explicit replacement notice"
              `Quick
              test_standing_system_observations_resume_with_replacement_notice
        ] )
    ]
;;
