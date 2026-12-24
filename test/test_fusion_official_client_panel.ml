open Alcotest

(* The panel split in Fusion_panel keys entirely on [is_official_client]: a true
   sends the panelist to the spawn path, a false sends it to build_agent. Before
   this existed, official-client panelists reached build_agent, failed provider
   resolution, and never answered — a panel made only of them ended in
   Panels_unavailable, and a mixed panel completed on quorum with those seats
   silently empty.

   Pinning the predicate alone would not notice the split being dropped from
   fusion_panel.ml, so the last test drives Fusion_panel.run for real and judges
   by whether the client process was spawned, not by what the error said.

   The repo seed has its claude_code provider commented out, so the fixture
   declares its own rather than asserting against a config that happens not to
   have one today. *)

let fixture ~claude_cli =
  Printf.sprintf
    {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "stub-http", model = "gpt-5.4" },
  { service = "claude-code", model = "claude-sonnet-5" },
]

[runtime.orders.fusion-judge]
steps = [
  { service = "claude-code", model = "claude-opus-5-5" },
  { service = "claude-code", model = "claude-sonnet-5" },
]

[runtime.orders.sonnet]
steps = [{ service = "claude-code", model = "claude-sonnet-5" }]

[providers.stub-http]
display-name = "Stub HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[providers.claude_code]
display-name = "Claude Code Max Subscription"
protocol = "claude-code"
command = "%s"

[runtime.services.stub-http.models."gpt-5.4"]
max-context = 200000
tools-support = true

[runtime.services.claude-code.models.claude-sonnet-5]
max-context = 1000000

[runtime.services.claude-code.models.claude-opus-5-5]
max-context = 1000000
|}
    claude_cli
;;

(* The judge prompt is rendered from the registry, so resolution must point at
   the repo's own prompt files or the render raises inside the dune sandbox. *)
let () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  Masc.Prompt_defaults.init ()
;;

let official_client_runtime = "claude_code.claude-sonnet-5"
let official_client_order = "sonnet"
let agent_core_runtime = "stub-http.gpt-5.4"
let judge_lane = "fusion-judge"
let judge_lane_first = "claude_code.claude-opus-5-5"

let write_file ~path ~perm contents =
  let channel = open_out_gen [ Open_creat; Open_trunc; Open_wronly ] perm path in
  Fun.protect
    ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel contents)
;;

(* A stand-in for the Claude Code CLI that records the fact of its own execution
   and nothing else. The marker path is baked into the script because the claude
   adapter runs the client under a restricted environment allowlist, so a value
   passed through the environment would not survive to the child. *)
let stub_cli_script ~marker = Printf.sprintf "#!/bin/sh\n: > '%s'\nexit 0\n" marker

let with_initialized_runtime ~claude_cli f =
  let path = Filename.temp_file "fusion-official-client" ".toml" in
  Fun.protect
    ~finally:(fun () -> try Sys.remove path with Sys_error _ -> ())
    (fun () ->
       write_file ~path ~perm:0o600 (fixture ~claude_cli);
       match Runtime.init_default ~config_path:path with
       | Error detail -> failf "fixture runtime must initialize: %s" detail
       | Ok () -> f ())
;;

(* /usr/bin/true is enough for the tests that only read the runtime table: they
   classify a runtime without executing it. *)
let with_classification_runtime f = with_initialized_runtime ~claude_cli:"/usr/bin/true" f

let test_official_client_runtime_is_routed_to_the_spawn_path () =
  with_classification_runtime (fun () ->
    check
      bool
      "a claude-code binding is an official-client panelist"
      true
      (Masc.Fusion_official_client.is_official_client ~runtime_id:official_client_runtime))
;;

let test_agent_core_runtime_stays_on_the_async_agent_path () =
  with_classification_runtime (fun () ->
    check
      bool
      "an HTTP binding is not an official-client panelist"
      false
      (Masc.Fusion_official_client.is_official_client ~runtime_id:agent_core_runtime))
;;

(* An unknown id must not be claimed by this path. The Agent_core path already
   reports it precisely ("no provider config"); routing it here would replace
   that message with a spawn-side one that names the wrong subsystem. *)
let test_unknown_runtime_is_not_claimed_by_the_spawn_path () =
  with_classification_runtime (fun () ->
    check
      bool
      "an unconfigured id is left to the Agent_core path to report"
      false
      (Masc.Fusion_official_client.is_official_client ~runtime_id:"nope.not-configured"))
;;

let panel_group models : Fusion_policy.panel_group =
  { models
  ; label = ""
  ; system_prompt = "Answer in one word."
  ; web_tools = false
  ; max_output_tokens = None
        ; timeout_s = None
  }
;;

(* Judged by the marker, not by the error text. The stub CLI emits no result
   event, so this panelist fails either way — what separates "routed to the
   spawn path" from "routed to build_agent" is whether the client ran at all.
   Delete the official branch in fusion_panel.ml and the marker stops
   appearing. *)
let test_official_client_panelist_reaches_its_client () =
  let base_dir = Filename.temp_dir "fusion-official-client-run" "" in
  let marker = Filename.concat base_dir "spawned" in
  let claude_cli = Filename.concat base_dir "stub-claude" in
  let observed_trace = ref None in
  write_file ~path:claude_cli ~perm:0o700 (stub_cli_script ~marker);
  with_initialized_runtime ~claude_cli (fun () ->
    let outcomes =
      Eio_main.run (fun env ->
        Eio_context.set_env env;
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env
            ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env)
            ~mono_clock:(Eio.Stdenv.mono_clock env)
            ~sw
            (fun () ->
               Masc.Fusion_panel.run
                 ~base_dir
                 ~sw
                 ~net:(Eio.Stdenv.net env)
                 ~groups:[ panel_group [ official_client_order ] ]
                 ~prompt:"ping"
                 ~on_tool_trace:(fun trace -> observed_trace := Some trace)
                 ())))
    in
    check bool "the official client was executed" true (Sys.file_exists marker);
    (* One declared panelist stays one reported outcome. A panelist dropped
       rather than run is the failure mode that survives a quorum. *)
    check int "the panelist is accounted for in the outcomes" 1 (List.length outcomes);
    match !observed_trace with
    | Some
        { Fusion_types.observed_actors = []
        ; events = []
        ; dropped_events = 0
        ; gaps =
            [ { actor = Fusion_types.Panel_actor actor
              ; reason = Fusion_types.Official_client_uninstrumented
              }
            ]
        } ->
      check string "official-client trace gap names the actor"
        official_client_order actor
    | Some _ -> fail "official-client execution must publish one explicit trace gap"
    | None -> fail "official-client execution did not publish Tool trace coverage")
;;

(* A judge seat is routed by the same predicate as a panel seat. Judged by the
   marker, as above: the stub emits no result event, so the judge fails either
   way, and what separates the two routes is whether the client ran at all.
   Remove the official branch from fusion_judge.ml and the marker stops
   appearing while the failure turns into [Build_error]. *)
let test_official_client_judge_reaches_its_client () =
  let base_dir = Filename.temp_dir "fusion-official-client-judge" "" in
  let marker = Filename.concat base_dir "spawned" in
  let claude_cli = Filename.concat base_dir "stub-claude" in
  let observed_trace = ref None in
  let actor =
    Fusion_types.Judge_actor
      { role = Fusion_types.Single; identity = official_client_order }
  in
  write_file ~path:claude_cli ~perm:0o700 (stub_cli_script ~marker);
  with_initialized_runtime ~claude_cli (fun () ->
    let result =
      Eio_main.run (fun env ->
        Eio_context.set_env env;
        Eio.Switch.run (fun sw ->
          Eio_context.with_test_env
            ~net:(Eio.Stdenv.net env)
            ~clock:(Eio.Stdenv.clock env)
            ~mono_clock:(Eio.Stdenv.mono_clock env)
            ~sw
            (fun () ->
               Masc.Fusion_judge.run
                 ~base_dir
                 ~sw
                 ~net:(Eio.Stdenv.net env)
                 ~judge_system_prompt:"Judge the panel."
                 ~judge_model:official_client_order
                 ~question:"ping"
                 ~panel:
                   [ Fusion_types.Answered
                       { model = agent_core_runtime
                       ; answer = "pong"
                       ; usage = Fusion_types.zero_usage
                       }
                   ]
                 ~web_tools:false
                 ~tool_trace:(actor, fun trace -> observed_trace := Some trace)
                 ())))
    in
    check bool "the official client was executed" true (Sys.file_exists marker);
    (match result with
     | Ok _ -> fail "the stub client emits no result, so no synthesis can come back"
     | Error (Fusion_types.Build_error detail, _) ->
       failf "an official-client judge must not reach build_agent: %s" detail
     | Error (_, usage) ->
       check bool "an official client reports no token usage" true
         (Fusion_types.equal_usage usage Fusion_types.zero_usage));
    match !observed_trace with
    | Some
        { Fusion_types.observed_actors = []
        ; events = []
        ; dropped_events = 0
        ; gaps = [ { actor = gap_actor; reason = Fusion_types.Official_client_uninstrumented } ]
        } ->
      check bool "the trace gap names the judge actor" true
        (Fusion_types.equal_tool_trace_actor actor gap_actor)
    | Some _ -> fail "an official-client judge must publish one explicit trace gap"
    | None -> fail "an official-client judge did not publish Tool trace coverage")
;;

(* An ACP host that does not offer the Antigravity system-prompt append has
   no system-prompt channel, so the one-shot turn has to carry the
   instructions in its input. The stub records exactly what it received in
   session/prompt and answers with a valid judge synthesis, which also drives the
   official-client judge through a successful parse. *)
let agy_runtime = "agy.gemini-fixture"
let agy_order = "gemini"

let shell_quote text =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' text) ^ "'"
;;

let agy_fixture ?effort ~agy_cli ~oauth_source ~model () =
  let step =
    Printf.sprintf
      "{ service = \"antigravity\", model = %S%s }"
      model
      (Option.fold ~none:"" ~some:(Printf.sprintf ", effort = %S") effort)
  in
  Printf.sprintf
    {|
[runtime]
default = "main"

[runtime.orders.main]
steps = [
  { service = "stub-http", model = "gpt-5.4" },
  %s,
]

[runtime.orders.gemini]
steps = [%s]

[providers.stub-http]
display-name = "Stub HTTP"
protocol = "openai-compatible-http"
endpoint = "http://127.0.0.1:9/v1"

[providers.agy]
protocol = "acp"
driver = "antigravity"
command = %S
args = ["acp"]
credentials = { type = "file", path = %S }

[runtime.services.stub-http.models."gpt-5.4"]
max-context = 200000
tools-support = true

[runtime.services.antigravity.models.%S]
max-context = 128000
|}
    step
    step
    agy_cli
    oauth_source
    model
;;

let judge_synthesis_json ~answer =
  `Assoc
    [ Fusion_judge_parse.wire_field_consensus, `List []
    ; Fusion_judge_parse.wire_field_contradictions, `List []
    ; Fusion_judge_parse.wire_field_partial_coverage, `List []
    ; Fusion_judge_parse.wire_field_unique_insights, `List []
    ; Fusion_judge_parse.wire_field_blind_spots, `List []
    ; Fusion_judge_parse.wire_field_resolved_answer, `String answer
    ; ( Fusion_judge_parse.wire_field_decision
      , `Assoc
          [ Fusion_judge_parse.wire_field_decision_kind
          , `String Fusion_judge_parse.wire_decision_answer
          ; Fusion_judge_parse.wire_field_answer, `String answer
          ] )
    ]
;;

(* A stand-in for agy over ACP. It writes the text blocks of its one
   session/prompt to [input_path] and answers with [response]. *)
let recording_agy_script ~input_path ~response =
  Printf.sprintf {|#!/usr/bin/env python3
import json
import sys

INPUT_PATH = %s
RESPONSE = %s

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    req_id = msg.get("id")
    if method is None or req_id is None:
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "fusion-agy", "configOptions": []}})
    elif method == "session/prompt":
        blocks = msg.get("params", {}).get("prompt", [])
        with open(INPUT_PATH, "w") as out:
            out.write("".join(b.get("text", "") for b in blocks if b.get("type") == "text"))
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "fusion-agy",
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": RESPONSE}}}})
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "stopReason": "end_turn",
            "usage": {"inputTokens": 150, "outputTokens": 7, "totalTokens": 157}}})
    else:
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
|} (Yojson.Safe.to_string (`String input_path)) (Yojson.Safe.to_string (`String response))
;;

let index_of ~needle haystack =
  let n = String.length needle in
  let rec scan i =
    if i + n > String.length haystack
    then None
    else if String.equal (String.sub haystack i n) needle
    then Some i
    else scan (i + 1)
  in
  scan 0
;;

(* [lstat], not [Sys.is_directory]: a symlink the client leaves behind is
   removed as a link, never followed out of the temporary directory. *)
let rec remove_tree path =
  match (Unix.lstat path).Unix.st_kind with
  | Unix.S_DIR ->
    Array.iter (fun name -> remove_tree (Filename.concat path name)) (Sys.readdir path);
    Sys.rmdir path
  | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
    Sys.remove path
  | exception Unix.Unix_error (Unix.ENOENT, _, _) -> ()
;;

let frame_label = function
  | Ok label -> String.trim label
  | Error detail -> failf "the Antigravity frame label must load: %s" detail
;;

let test_antigravity_judge_receives_its_system_prompt () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let base_dir = Filename.temp_dir "fusion-agy-judge" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      remove_tree base_dir)
  @@ fun () ->
  let input_path = Filename.concat base_dir "agy-input" in
  let agy_cli = Filename.concat base_dir "agy" in
  let oauth_source = Filename.concat base_dir "oauth.json" in
  let config_path = Filename.concat base_dir "runtime.toml" in
  let lens = "LENS-MARKER judge through the lens of restart safety" in
  let question = "QUESTION-MARKER which candidate ships?" in
  write_file ~path:oauth_source ~perm:0o600 (Masc_test_deps.antigravity_oauth_fixture "fixture");
  write_file ~path:agy_cli ~perm:0o700
    (recording_agy_script ~input_path
       ~response:(Yojson.Safe.to_string (judge_synthesis_json ~answer:"ship B")));
  write_file ~path:config_path ~perm:0o600
    (agy_fixture ~agy_cli ~oauth_source ~model:"gemini-fixture" ());
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "antigravity fixture must initialize: %s" detail);
  let result =
    Eio_main.run (fun env ->
      Eio_context.set_env env;
      Eio.Switch.run (fun sw ->
        Eio_context.with_test_env
          ~net:(Eio.Stdenv.net env)
          ~clock:(Eio.Stdenv.clock env)
          ~mono_clock:(Eio.Stdenv.mono_clock env)
          ~sw
          (fun () ->
             Masc.Fusion_judge.run
               ~base_dir
               ~sw
               ~net:(Eio.Stdenv.net env)
               ~judge_system_prompt:lens
               ~judge_model:agy_order
               ~question
               ~panel:
                 [ Fusion_types.Answered
                     { model = agent_core_runtime
                     ; answer = "B keeps restart evidence"
                     ; usage = Fusion_types.zero_usage
                     }
                 ]
               ~web_tools:false
               ())))
  in
  (match result with
   | Ok (synthesis, usage) ->
     check int "Antigravity judge input" 150 usage.Fusion_types.input_tokens;
     check int "Antigravity judge output" 7 usage.output_tokens;
     check string "the client's synthesis is parsed" "ship B"
       synthesis.Fusion_types.resolved_answer
   | Error (failure, _usage) ->
     failf "the Antigravity judge should synthesize, got %s"
       (Fusion_types.judge_failure_text failure));
  let input =
    let channel = open_in_bin input_path in
    Fun.protect
      ~finally:(fun () -> close_in channel)
      (fun () -> really_input_string channel (in_channel_length channel))
  in
  let system_label = frame_label (Masc.Antigravity_input_frame.system_instructions_label ()) in
  let goal_label = frame_label (Masc.Antigravity_input_frame.current_goal_label ()) in
  let position label needle =
    match index_of ~needle input with
    | Some at -> at
    | None -> failf "%s never reached the Antigravity client" label
  in
  let order =
    [ position "the instructions label" system_label
    ; position "the judge system prompt" "LENS-MARKER"
    ; position "the goal label" goal_label
    ; position "the question" "QUESTION-MARKER"
    ]
  in
  check (list int) "instructions label, lens, goal label, question, in that order"
    (List.sort Int.compare order) order
;;

let in_eio_context f =
  Eio_main.run (fun env ->
    Eio_context.set_env env;
    Eio.Switch.run (fun sw ->
      Eio_context.with_test_env
        ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env)
        ~mono_clock:(Eio.Stdenv.mono_clock env)
        ~sw
        f))
;;

let claude_effort_panel_fixture = {|#!/usr/bin/env python3
import json, sys
from pathlib import Path
args = sys.argv[1:]
def emit(frame):
    print(json.dumps(frame), flush=True)
if "auth" in args and "status" in args:
    emit({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "max"})
    sys.exit(0)
Path(sys.argv[0]).with_suffix(".argv.json").write_text(json.dumps(args))
session = next(arg.split("=", 1)[1] for arg in args if arg.startswith("--session-id="))
model = args[args.index("--model") + 1]
request = json.loads(sys.stdin.readline())
assert request["type"] == "control_request" and request["request"]["subtype"] == "initialize"
emit({"type": "control_response", "response": {"subtype": "success", "request_id": request["request_id"], "response": {}}})
assert json.loads(sys.stdin.readline())["type"] == "user"
emit({"type": "system", "subtype": "init", "session_id": session})
emit({"type": "assistant", "parent_tool_use_id": None, "session_id": session, "uuid": "authority-assistant", "message": {
    "role": "assistant", "model": model, "content": [{"type": "text", "text": "CLAUDE_PANEL_AUTHORITY"}]}})
emit({"type": "result", "subtype": "success", "is_error": False, "session_id": session,
    "uuid": "authority-result", "result": "CLAUDE_PANEL_AUTHORITY", "api_error_status": None})
for line in sys.stdin:
    pass
|}
;;

let review_image : Masc.Fusion_official_client.image_input =
  { media_type = "image/png"
  ; base64_data =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
  }
;;

let test_claude_review_session () =
  let module F = Masc.Fusion_official_client in
  let base_dir = Filename.temp_dir "claude-picture-review-" "" |> Unix.realpath in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_state = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore snapshot;
    Eio_context.restore_state eio_state;
    remove_tree base_dir) @@ fun () ->
  let claude_cli = Filename.concat base_dir "review" in
  write_file ~path:claude_cli ~perm:0o700 claude_effort_panel_fixture;
  with_initialized_runtime ~claude_cli (fun () ->
    let runtime = match Runtime.get_runtime_by_id official_client_runtime with
      | Some runtime -> runtime
      | None -> fail "Claude review fixture must resolve" in
    let unsaved ?model_guard images =
      match in_eio_context (fun () ->
        F.run_with_images ?model_guard ~caller:F.Operator ~images ~base_dir ~runtime
          ~system_prompt:"" ~prompt:"Read" ()) with
      | Error failure -> fail (F.failure_detail ~runtime_id:official_client_runtime failure)
      | Ok _ ->
        Yojson.Safe.from_file (claude_cli ^ ".argv.json")
        |> Yojson.Safe.Util.to_list |> List.mem (`String "--no-session-persistence")
    in
    check bool "a guarded picture review saves no session" true
      (unsaved ~model_guard:ignore [review_image]);
    check bool "an operator's image turn saves no session" true (unsaved [review_image]);
    check bool "a text vote saves no session" true (unsaved ~model_guard:ignore []))
;;

let test_claude_panel_effort_ignores_http_catalog requested expected_effort expected_thinking () =
  let base_dir = Filename.temp_dir "claude-panel-effort-" "" |> Unix.realpath in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_state = Eio_context.snapshot_state () in
  let catalog = Llm_provider.Catalog_snapshot.current () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore snapshot;
    Eio_context.restore_state eio_state;
    (Llm_provider.Catalog_snapshot.publish catalog);
    Fs_compat.remove_tree base_dir) @@ fun () ->
  let cli_path = Filename.concat base_dir "claude-effort-fixture" in
  write_file ~path:cli_path ~perm:0o700 claude_effort_panel_fixture;
  with_initialized_runtime ~claude_cli:cli_path (fun () ->
    let selected = match Runtime.get_runtime_by_id official_client_runtime with
      | Some runtime -> {runtime with Runtime_instance.model =
          {runtime.model with reasoning_effort=requested}}
      | None -> fail "Claude panel fixture must resolve" in
    let source = {|[[models]]
model_id = "claude-sonnet-5"
supports_reasoning = true
accepted_reasoning_efforts = ["low"]
|} in
    (match Llm_provider.Model_catalog.of_toml_string ~source:"Claude Fusion effort collision" source with
     | Error detail -> fail detail
     | Ok catalog -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)) ~providers:(None))));
    (match Llm_provider.Capabilities.for_model_id "claude-sonnet-5" with
     | Some caps -> check bool "the conflicting HTTP ladder is loaded" true
         (caps.accepted_reasoning_efforts=Some [Llm_provider.Reasoning_effort.Low])
     | None -> fail "colliding HTTP model row missing");
    (match in_eio_context (fun () -> Masc.Fusion_official_client.run_with_images
       ~caller:Masc.Fusion_official_client.Unnamed ~images:[] ~base_dir ~runtime:selected ~system_prompt:"Reply with the fixture marker."
       ~prompt:"Return the fixture marker." ()) with
     | Ok response -> check string "the actual native panel turn completed"
         "CLAUDE_PANEL_AUTHORITY" response.text
     | Error failure -> fail (Masc.Fusion_official_client.failure_detail
         ~runtime_id:official_client_runtime failure));
    let argv = Yojson.Safe.from_file (cli_path ^ ".argv.json")
      |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string in
    let rec flag key = function
      | name :: value :: _ when String.equal name key -> Some value
      | _ :: rest -> flag key rest
      | [] -> None in
    check (option string) "Fusion carries the selected effort through native admission"
      expected_effort (flag "--effort" argv);
    check (option string) "Fusion distinguishes explicit disabled thinking from omission"
      expected_thinking (flag "--thinking" argv))
;;

(* Each client's own timeout reaches Fusion as [Timeout], and every other
   client failure stays [Provider_error]. The detail line keeps what the
   projection folds away. *)
let test_client_timeouts_project_to_timeout () =
  let project failure =
    Masc.Fusion_official_client.panel_failure ~runtime_id:official_client_runtime failure
  in
  let is_timeout failure =
    Fusion_types.equal_panel_failure (project failure) Fusion_types.Timeout
  in
  check bool "Claude turn timeout" true
    (is_timeout
       (Masc.Fusion_official_client.Claude_failure
          (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds 3.0))));
  check bool "Claude admission timeout" true
    (is_timeout
       (Masc.Fusion_official_client.Claude_admission_failure
          (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds 3.0))));
  check bool "Codex timeout" true
    (is_timeout
       (Masc.Fusion_official_client.Codex_failure
          (Runtime_codex_error.Timeout
             (Runtime_timeout_payload.of_codex ~seconds:3.0 ~turn_accepted:false))));
  let turn_failed =
    Masc.Fusion_official_client.Claude_failure (Runtime_claude_error.Turn_failed "boom")
  in
  (match project turn_failed with
   | Fusion_types.Provider_error _ -> ()
   | other ->
     failf "a non-timeout client failure must stay Provider_error, got %s"
       (Fusion_types.show_panel_failure other));
  let detail =
    Masc.Fusion_official_client.failure_detail ~runtime_id:official_client_runtime
      (Masc.Fusion_official_client.Claude_failure
         (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds 3.0)))
  in
  check bool "the detail line names the runtime" true
    (String.starts_with ~prefix:(official_client_runtime ^ ": ") detail);
  (* The adapter renders the idle seconds; the projection has no room for them. *)
  check bool "the detail line keeps the timeout's seconds" true
    (Option.is_some (index_of ~needle:"3.000s" detail))
;;

let test_setup_failure_attribution_is_single () =
  let runtime_id = official_client_runtime in
  let attributed = runtime_id ^ ": quota" in
  let failure = Masc.Fusion_official_client.Setup_failure "quota" in
  check string "the setup detail names the runtime once" attributed
    (Masc.Fusion_official_client.failure_detail ~runtime_id failure);
  match Masc.Fusion_official_client.panel_failure ~runtime_id failure with
  | Fusion_types.Provider_error detail ->
    check string "the panel failure names the runtime once" attributed detail
  | _ -> fail "a setup provider error changed its panel failure kind"
;;

(* A stand-in that appends one line per execution, so a test can count how
   many times the client ran across several candidates. *)
let appending_cli_script ~log = Printf.sprintf "#!/bin/sh\necho spawned >> '%s'\nexit 0\n" log

let count_lines path =
  if not (Sys.file_exists path)
  then 0
  else (
    let channel = open_in path in
    Fun.protect
      ~finally:(fun () -> close_in channel)
      (fun () ->
         let rec count n =
           match input_line channel with
           | _ -> count (n + 1)
           | exception End_of_file -> n
         in
         count 0))
;;

let with_eio f =
  Eio_main.run (fun env ->
    Eio_context.set_env env;
    Eio.Switch.run (fun sw ->
      Eio_context.with_test_env
        ~net:(Eio.Stdenv.net env)
        ~clock:(Eio.Stdenv.clock env)
        ~mono_clock:(Eio.Stdenv.mono_clock env)
        ~sw
        (fun () -> f ~sw ~net:(Eio.Stdenv.net env))))
;;

let sample_panel =
  [ Fusion_types.Answered
      { model = agent_core_runtime; answer = "pong"; usage = Fusion_types.zero_usage }
  ]
;;

let failed_usage_host_script =
  {|import json, os, sys
mode = os.path.basename(sys.argv[0])
def send(x): print(json.dumps(x), flush=True)
if mode == "claude":
    if "auth" in sys.argv:
        send({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty"})
        sys.exit(0)
    sid = next(arg.split("=", 1)[1] for arg in sys.argv if arg.startswith("--session-id="))
    initialize = json.loads(sys.stdin.readline())
    send({"type":"control_response", "response":{"subtype":"success",
        "request_id":initialize["request_id"], "response":{}}})
    sys.stdin.readline()
    send({"type":"assistant","parent_tool_use_id":None, "session_id":sid, "uuid":"assistant-1", "message":{
        "role":"assistant", "model":"paid-fixture", "content":[{"type":"text", "text":"paid partial"}]}})
    send({"type":"result", "subtype":"error_during_execution", "is_error":True,
        "session_id":sid, "uuid":"turn-1", "errors":["paid failure"], "result":"paid failure",
        "usage":{"input_tokens":11,"output_tokens":7,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}})
else:
    admitted_effort = False
    def counts(i,o): return {"inputTokens":i,"cachedInputTokens":0,"cacheWriteInputTokens":0,"outputTokens":o,"reasoningOutputTokens":0,"totalTokens":i+o}
    def usage(total,last):
        send({"method":"thread/tokenUsage/updated", "params":{"threadId":"thread-1","turnId":"turn-1",
            "tokenUsage":{"total":total,"last":last}}})
    for line in sys.stdin:
        req=json.loads(line)
        if "id" not in req: continue
        method=req["method"]
        if method=="initialize": result={"userAgent":"fixture"}
        elif method=="account/read": result={"account":{"type":"chatgpt","planType":"pro"},"requiresOpenaiAuth":True}
        elif method=="thread/start": result={"thread":{"id":"thread-1"},"model":"paid-fixture"}
        elif method=="model/list":
            assert mode=="codex-effort" and req["params"]["includeHidden"] is True
            admitted_effort = True
            result={"data":[{"id":"paid-ui","model":"paid-fixture","displayName":"Paid fixture","isDefault":True,
                "supportedReasoningEfforts":[{"reasoningEffort":"high","description":"High"}],
                "defaultReasoningEffort":"high"}],"nextCursor":None}
        elif method=="turn/start":
            if mode=="codex-effort":
                assert admitted_effort and req["params"]["effort"]=="high"
                with open(os.path.join(os.path.dirname(__file__),"effort-wire.jsonl"),"a") as captured:
                    captured.write(json.dumps(req["params"]["effort"])+"\n")
            result={"turn":{"id":"turn-1"}}
        else: raise AssertionError(method)
        send({"id":req["id"],"result":result})
        if method=="turn/start":
            usage(counts(11,7),counts(11,7))
            usage(counts(11,7),counts(11,7))
            if mode=="codex-fill":
                filled=counts(0,0);filled["totalTokens"]=4096
                usage(filled,filled)
                usage(counts(2,1),counts(2,1))
            send({"method":"turn/completed", "params":{"threadId":"thread-1",
                "turn":{"id":"turn-1","items":[],"status":"failed","error":{"message":"paid failure"}}}})
for line in sys.stdin: pass
|}
;;

let test_all_official_client_failed_usage () =
  let claude = "claude-code", "claude-code" and codex = "codex-app-server", "codex" in
  List.iter (fun (mode, (protocol, service), input_tokens) ->
    let effort = if mode="codex-effort" then Some "ultra" else None in
    let runtime_id = String.concat "-" ("paid.paid-fixture" :: Option.to_list effort) in
    let root = Filename.temp_dir "fusion-paid-failure" "" in
    let snapshot = Runtime_config_commit.For_testing.snapshot () in
    Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot; remove_tree root) (fun () ->
      let host = Filename.concat root "host.py" in
      let cli = Filename.concat root mode in
      write_file ~path:cli ~perm:0o700
        (Printf.sprintf "#!/bin/sh\nexec python3 %s \"$@\"\n" (shell_quote host));
      (* Explicit fixture mode; no inherited environment controls the child. *)
      write_file ~path:host ~perm:0o600
        ("import sys\nsys.argv[0]=" ^ Printf.sprintf "%S" mode ^ "\n" ^ failed_usage_host_script);
      let config_path = Filename.concat root "runtime.toml" in
      write_file ~path:config_path ~perm:0o600 (Printf.sprintf {|
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = %S, model = "paid-fixture"%s }]
[runtime.services.%s.models.paid-fixture]
max-context = 200000
[providers.paid]
protocol = %S
command = %S
|} service (Option.fold ~none:"" ~some:(Printf.sprintf ", effort = %S") effort) service protocol cli);
      (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
      let check_usage usage =
        check int (mode ^ " failed input") input_tokens usage.Fusion_types.input_tokens;
        check int (mode ^ " failed output") 7 usage.output_tokens in
      (match in_eio_context (fun () -> Masc.Fusion_official_client.run_panelist
         ~base_dir:root ~runtime_id ~system_prompt:"" ~prompt:"paid attempt" ()) with
       | Error (_, usage) -> check_usage usage
       | Ok _ -> fail "paid failure unexpectedly succeeded");
      (match with_eio (fun ~sw ~net -> Masc.Fusion_judge.run ~base_dir:root ~sw ~net
         ~judge_model:"main" ~judge_system_prompt:"Return synthesis" ~question:"Choose"
         ~panel:sample_panel ~web_tools:false ()) with
       | Error (_, usage) -> check_usage usage
       | Ok _ -> fail "paid judge failure unexpectedly succeeded");
      if mode="codex-effort" then (
        let efforts = Fs_compat.load_file (Filename.concat root "effort-wire.jsonl")
          |> String.split_on_char '\n' |> List.filter (fun row -> row <> "")
          |> List.map (fun row -> Yojson.Safe.Util.to_string (Yojson.Safe.from_string row)) in
        check (list string) "panel and judge carry configured effort through live admission"
          ["high"; "high"] efforts)))
    ["claude", claude, 16; "codex", codex, 11; "codex-fill", codex, 11; "codex-effort", codex, 11]
;;

let codex_selection_fixture = {|#!/usr/bin/env python3
from pathlib import Path
import json, sys
root = Path(__file__).parent
scenario = (root / "scenario").read_text()
def send(obj):
    print(json.dumps(obj), flush=True)
def reroute(thread="t", turn="a"):
    send({"method":"model/rerouted","params":{"threadId":thread,"turnId":turn,
          "fromModel":"review","toModel":"other","reason":"highRiskCyberActivity"}})
for line in sys.stdin:
    req = json.loads(line)
    if "id" not in req: continue
    method = req["method"]
    if method == "initialize": result = {"userAgent":"fixture"}
    elif method == "account/read":
        result = {"account":{"type":"chatgpt","planType":"pro"},"requiresOpenaiAuth":True}
    elif method == "model/list":
        row = {"id":"review", "model":"other" if scenario=="alias" else "review",
               "displayName":"Review", "isDefault":True,
               "supportedReasoningEfforts":[{"reasoningEffort":"high","description":"High"}],
               "defaultReasoningEffort":"high"}
        result = {"data":[] if scenario=="missing" else [row],"nextCursor":None}
    elif method == "thread/start":
        result = {"thread":{"id":"t"},"model":"other" if scenario=="changed" else "review"}
    elif method == "turn/start":
        with open(root / "turns","a") as f:
            f.write(json.dumps(req["params"]["input"])+"\n")
        if scenario in ("early", "repeated"): reroute()
        if scenario == "unrelated": reroute(turn="old")
        if scenario == "no_ack":
            reroute()
            send({"id":req["id"],"error":{"code":-32000,"message":"no turn id"}})
            continue
        if scenario == "unknown_turn": reroute(turn="")
        if scenario == "missing_params": send({"method":"model/rerouted"})
        result = {"turn":{"id":"a"}}
    else: raise AssertionError(method)
    send({"id":req["id"],"result":result})
    if method == "turn/start":
        if scenario in ("late", "repeated"): reroute()
        if scenario == "unrelated":
            reroute(thread="other")
            reroute(turn="old")
        answer = {"type":"agentMessage","id":"m","text":"Read","phase":"final_answer"}
        send({"method":"turn/completed","params":{"threadId":"t",
              "turn":{"id":"a","items":[answer],"status":"completed"}}})
|}
;;

let test_codex_guard_before_input () =
  let module F = Masc.Fusion_official_client in
  let base_dir = Filename.temp_dir "codex-picture-review-" "" |> Unix.realpath in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_state = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore snapshot;
    Eio_context.restore_state eio_state;
    remove_tree base_dir) @@ fun () ->
  let cli = Filename.concat base_dir "codex" in
  let turns = Filename.concat base_dir "turns" in
  let config_path = Filename.concat base_dir "runtime.toml" in
  write_file ~path:cli ~perm:0o700 codex_selection_fixture;
  write_file ~path:config_path ~perm:0o600 (Printf.sprintf {|
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = "review" }]
[runtime.services.codex.models.review]
max-context = 200000
[providers.pin]
protocol = "codex-app-server"
command = %S
|} cli);
  (match Runtime.init_default ~config_path with Ok () -> () | Error detail -> fail detail);
  let runtime_id = "pin.review" in
  let runtime = match Runtime.get_runtime_by_id runtime_id with
    | Some runtime -> runtime
    | None -> fail "Codex review fixture must resolve" in
  let unavailable = ref 0 in
  let rerouted = ref 0 in
  let notify = function
    | F.Selection_unavailable -> incr unavailable
    | F.Turn_rerouted -> incr rerouted in
  let run ?model_guard ?effort scenario =
    write_file ~path:(Filename.concat base_dir "scenario") ~perm:0o600 scenario;
    let selected = {runtime with Runtime_instance.model = {runtime.model with reasoning_effort=effort}} in
    in_eio_context (fun () ->
      F.run_with_images ?model_guard ~caller:F.Operator ~images:[review_image] ~base_dir
        ~runtime:selected ~system_prompt:"" ~prompt:"Read" ())
  in
  List.iter (fun (scenario, effort) ->
    unavailable := 0;
    check bool "selection refused" true (Result.is_error (run ~model_guard:notify ?effort scenario));
    check int "one unavailable slot" 1 !unavailable;
    check bool "no turn input left MASC" false (Sys.file_exists turns))
    ["changed", None; "changed", Some Llm_provider.Reasoning_effort.High;
     "alias", Some High; "missing", Some High];
  unavailable := 0;
  let accepted expected = function
    | Error failure -> fail (F.failure_detail ~runtime_id failure)
    | Ok (response : F.response) -> check string "reported model" expected response.model
  in
  accepted "review" (run ~model_guard:notify "same");
  accepted "other" (run "changed");
  check int "permitted choices" 0 !unavailable;
  let inputs = Fs_compat.load_file turns |> String.split_on_char '\n'
    |> List.filter (fun line -> line <> "") |> List.map Yojson.Safe.from_string in
  let image = "data:image/png;base64," ^ review_image.base64_data in
  let urls = List.map (fun parts -> Yojson.Safe.Util.(parts |> index 0 |> member "url" |> to_string)) inputs in
  check (list string) "only the two admitted requests carry the picture" [image; image] urls;
  accepted "review" (run ~model_guard:notify "unrelated");
  accepted "review" (run "late");
  check bool "unrelated callers still reject malformed notifications" true
    (Result.is_error (run "missing_params"));
  check int "other turns do not change this selection" 0 !unavailable;
  check int "no redirect for an unrelated turn" 0 !rerouted;
  List.iter (fun scenario ->
    rerouted := 0;
    check bool ("discard a redirected answer: " ^ scenario) true
      (Result.is_error (run ~model_guard:notify scenario));
    check int "one notification per dispatched turn" 1 !rerouted;
    check int "a dispatched turn cannot be retried as unavailable" 0 !unavailable)
    ["late"; "early"; "repeated"; "no_ack"; "unknown_turn"; "missing_params"]
;;

let run_single_judge ~base_dir ~route ~on_route =
  with_eio (fun ~sw ~net ->
    Masc.Fusion_judge.run
      ~base_dir
      ~sw
      ~net
      ~judge_system_prompt:"Judge the panel."
      ~judge_model:route
      ~question:"ping"
      ~panel:sample_panel
      ~web_tools:false
      ~seat_route:(Fusion_types.Single, on_route)
      ())
;;

(* A judge seat naming a lane tries every candidate, in the lane's order, when
   each one fails. The spawn count is compared with a baseline measured on a
   one-candidate seat in the same test rather than with an assumed number of
   processes per candidate. *)
let test_judge_lane_walks_candidates_in_order () =
  let base_dir = Filename.temp_dir "fusion-judge-lane" "" in
  let log = Filename.concat base_dir "spawns" in
  let claude_cli = Filename.concat base_dir "stub-claude" in
  write_file ~path:claude_cli ~perm:0o700 (appending_cli_script ~log);
  with_initialized_runtime ~claude_cli (fun () ->
    let _baseline = run_single_judge ~base_dir ~route:official_client_order ~on_route:ignore in
    let per_candidate = count_lines log in
    check bool "a one-candidate seat runs its client" true (per_candidate > 0);
    let recorded = ref None in
    let result =
      run_single_judge ~base_dir ~route:judge_lane ~on_route:(fun route -> recorded := Some route)
    in
    check int "both lane candidates ran their client" (3 * per_candidate) (count_lines log);
    (match result with
     | Ok _ -> fail "the stub clients emit no result, so no synthesis can come back"
     | Error _ -> ());
    match !recorded with
    | Some
        { Fusion_types.seat = Fusion_types.Judge_seat Fusion_types.Single
        ; route
        ; answered_by = None
        ; failed_attempts
        } ->
      check string "the seat route is the lane name" judge_lane route;
      check
        (list string)
        "candidates are tried in lane order"
        [ judge_lane_first; official_client_runtime ]
        (List.map
           (fun (attempt : Fusion_types.seat_attempt) -> attempt.attempt_runtime)
           failed_attempts)
    | Some other -> failf "unexpected seat route %s" (Fusion_types.show_seat_route other)
    | None -> fail "the judge seat did not report its route")
;;

(* The same walk on a panel seat. Without it a panel that tried only the first
   candidate would pass every other test. *)
let test_panel_lane_walks_candidates_in_order () =
  let base_dir = Filename.temp_dir "fusion-panel-lane" "" in
  let log = Filename.concat base_dir "spawns" in
  let claude_cli = Filename.concat base_dir "stub-claude" in
  write_file ~path:claude_cli ~perm:0o700 (appending_cli_script ~log);
  with_initialized_runtime ~claude_cli (fun () ->
    let run_panel route on_routes =
      with_eio (fun ~sw ~net ->
        Masc.Fusion_panel.run
          ~base_dir
          ~sw
          ~net
          ~groups:[ panel_group [ route ] ]
          ~prompt:"ping"
          ~on_seat_routes:on_routes
          ())
    in
    let _baseline = run_panel official_client_order ignore in
    let per_candidate = count_lines log in
    check bool "a one-candidate seat runs its client" true (per_candidate > 0);
    let routes = ref [] in
    let outcomes = run_panel judge_lane (fun seat_routes -> routes := seat_routes) in
    check int "both lane candidates ran their client" (3 * per_candidate) (count_lines log);
    (match outcomes with
     | [ Fusion_types.Failed { failed_model; _ } ] ->
       check string "the seat identity is the lane name" judge_lane failed_model
     | other ->
       failf "expected one failed seat, got [%s]"
         (String.concat "; " (List.map Fusion_types.show_panel_outcome other)));
    match !routes with
    | [ { Fusion_types.seat = Fusion_types.Panel_seat seat; answered_by = None; failed_attempts; _ } ]
      ->
      check string "the route names the seat" judge_lane seat;
      check
        (list string)
        "candidates are tried in lane order"
        [ judge_lane_first; official_client_runtime ]
        (List.map
           (fun (attempt : Fusion_types.seat_attempt) -> attempt.attempt_runtime)
           failed_attempts)
    | other ->
      failf "expected one seat route, got [%s]"
        (String.concat "; " (List.map Fusion_types.show_seat_route other)))
;;

(* A seat on a name no order has fails without an
   attempt, and says so in the typed reason rather than as a build error. *)
let test_unknown_route_fails_without_an_attempt () =
  with_classification_runtime (fun () ->
    let routes = ref [] in
    let outcomes =
      with_eio (fun ~sw ~net ->
        Masc.Fusion_panel.run
          ~base_dir:(Filename.get_temp_dir_name ())
          ~sw
          ~net
          ~groups:[ panel_group [ "nope.not-configured" ] ]
          ~prompt:"ping"
          ~on_seat_routes:(fun seat_routes -> routes := seat_routes)
          ())
    in
    (match outcomes with
     | [ Fusion_types.Failed
            { reason = Fusion_types.Unknown_route "nope.not-configured"
            ; usage
            ; _
            } ] ->
       check bool "an unattempted seat burnt nothing"
         true
         (Fusion_types.equal_usage usage Fusion_types.zero_usage)
     | other ->
       failf "expected one Unknown_route failure, got [%s]"
         (String.concat "; " (List.map Fusion_types.show_panel_outcome other)));
    match !routes with
    | [ { Fusion_types.route = "nope.not-configured"; answered_by = None; failed_attempts = []; _ } ]
      -> ()
    | other ->
      failf "expected one unattempted seat route, got [%s]"
        (String.concat "; " (List.map Fusion_types.show_seat_route other)))
;;

(* The walk stops at the first answer and never calls a later candidate. *)
let test_walk_stops_at_the_first_answer () =
  let tried = ref [] in
  let attempt runtime =
    tried := runtime :: !tried;
    if String.equal runtime "b" then Ok "answer" else Error ("failed " ^ runtime)
  in
  (match Masc.Fusion_seat.walk { Masc.Fusion_seat.first = "a"; rest = [ "b"; "c" ] } ~attempt with
   | Masc.Fusion_seat.Answered { answer; runtime; failed } ->
     check string "the answer is the answering candidate's" "answer" answer;
     check string "the answering candidate is named" "b" runtime;
     check (list (pair string string)) "earlier failures are kept" [ "a", "failed a" ] failed
   | Masc.Fusion_seat.Exhausted _ -> fail "candidate b answers");
  check (list string) "a later candidate is never tried" [ "a"; "b" ] (List.rev !tried);
  match
    Masc.Fusion_seat.walk
      { Masc.Fusion_seat.first = "a"; rest = [ "b" ] }
      ~attempt:(fun runtime -> Error runtime)
  with
  | Masc.Fusion_seat.Exhausted { last; failed } ->
    check string "the last failure is the last candidate's" "b" last;
    check (list (pair string string)) "every attempt is kept in order" [ "a", "a"; "b", "b" ] failed
  | Masc.Fusion_seat.Answered _ -> fail "no candidate answers"
;;

(* The message has to name which handle is absent. Each arm is asserted
   separately — a single "some message came back" check would pass with all
   three arms collapsed into one string. *)
let detail_for ~env ~clock =
  match
    Masc.Fusion_official_client.For_testing.missing_handle_detail
      ~env_present:env
      ~clock_present:clock
  with
  | Some detail -> detail
  | None -> "<none>"
;;

let test_both_handles_present_has_no_complaint () =
  check
    (option string)
    "a resolvable context produces no failure detail"
    None
    (Masc.Fusion_official_client.For_testing.missing_handle_detail
       ~env_present:true
       ~clock_present:true)
;;

let test_each_absent_handle_is_named () =
  let neither = detail_for ~env:false ~clock:false in
  let env_missing = detail_for ~env:false ~clock:true in
  let clock_missing = detail_for ~env:true ~clock:false in
  check bool "the three arms are distinct" true
    (neither <> env_missing && env_missing <> clock_missing && neither <> clock_missing);
  let mentions haystack needle =
    let n = String.length needle in
    let rec scan i =
      i + n <= String.length haystack
      && (String.sub haystack i n = needle || scan (i + 1))
    in
    scan 0
  in
  check bool "a missing env names env" true (mentions env_missing "env");
  check bool "a missing env does not blame the clock" false (mentions env_missing "clock");
  check bool "a missing clock names clock" true (mentions clock_missing "clock");
  check bool "both absent names both" true
    (mentions neither "env" && mentions neither "clock")
;;

(* A spent Claude Code window holds the account until the reset it states. A
   throttle holds only the candidate and states no wait. *)
let test_a_claude_throttle_is_not_a_spent_quota () =
  let standing = Masc.Fusion_official_client.For_testing.claude_quota_standing in
  check bool "a spent window is a hard quota until its reset" true
    (standing
       (Runtime_claude_turn.Quota_spent
          { resets_at = Some 1786356000; windows = [ Runtime_claude_turn.Named_window "seven_day" ] })
     = Runtime_candidate_standing.Hard_quota { source = Runtime_quota_window.Provider_quota_refused; resets_at = Some 1786356000. });
  check bool "a spent window with no reset is a hard quota with no time" true
    (standing
       (Runtime_claude_turn.Quota_spent
          { resets_at = None; windows = [ Runtime_claude_turn.Unnamed_window ] })
     = Runtime_candidate_standing.Hard_quota { source = Runtime_quota_window.Provider_quota_refused; resets_at = None });
  check bool "a throttle is a rate limit with no stated wait" true
    (standing Runtime_claude_turn.Rate_throttled
     = Runtime_candidate_standing.Rate_limited { retry_after = None })
;;

(* The client answers initialize and ends the turn with a 429 that no
   rate-limit event explains. *)
let claude_throttle_panel_fixture = {|#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
def emit(frame):
    print(json.dumps(frame), flush=True)
if "auth" in args and "status" in args:
    emit({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "max"})
    sys.exit(0)
session = next(arg.split("=", 1)[1] for arg in args if arg.startswith("--session-id="))
request = json.loads(sys.stdin.readline())
assert request["type"] == "control_request" and request["request"]["subtype"] == "initialize"
emit({"type": "control_response", "response": {"subtype": "success", "request_id": request["request_id"], "response": {}}})
assert json.loads(sys.stdin.readline())["type"] == "user"
emit({"type": "system", "subtype": "init", "session_id": session})
emit({"type": "result", "subtype": "success", "is_error": True, "session_id": session,
    "uuid": "throttle-result", "result": "rate limited", "api_error_status": 429,
    "terminal_reason": "api_error"})
for line in sys.stdin:
    pass
|}
;;

(* A 429 without a rate-limit event goes through the panel's own failure
   path as a throttle: the dispatched candidate is rate limited and the
   account's quota window stays open. *)
let test_a_claude_429_without_events_throttles_only_the_candidate () =
  let base_dir = Filename.temp_dir "claude-panel-throttle-" "" |> Unix.realpath in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_state = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore snapshot;
    Eio_context.restore_state eio_state;
    Runtime_quota_window.reset_for_testing ();
    Fs_compat.remove_tree base_dir) @@ fun () ->
  Runtime_quota_window.reset_for_testing ();
  let cli_path = Filename.concat base_dir "claude-throttle-fixture" in
  write_file ~path:cli_path ~perm:0o700 claude_throttle_panel_fixture;
  with_initialized_runtime ~claude_cli:cli_path (fun () ->
    let selected = match Runtime.get_runtime_by_id official_client_runtime with
      | Some runtime -> runtime
      | None -> fail "Claude panel fixture must resolve" in
    (match in_eio_context (fun () -> Masc.Fusion_official_client.run_with_images
       ~caller:Masc.Fusion_official_client.Unnamed ~images:[] ~base_dir ~runtime:selected ~system_prompt:"" ~prompt:"ping" ()) with
     | Error (Masc.Fusion_official_client.Claude_failure
         (Runtime_claude_error.Quota_blocked { block = Runtime_claude_turn.Rate_throttled; _ })) -> ()
     | Error failure -> fail (Masc.Fusion_official_client.failure_detail
         ~runtime_id:official_client_runtime failure)
     | Ok _ -> fail "a 429 completed the panel turn");
    let now = Unix.gettimeofday () in
    check bool "the account's quota window stays open" false
      (Runtime_quota_window.is_exhausted ~scope:selected.quota_scope ~now);
    match Runtime_candidate_backpressure.candidate_backpressure ~now
            ~candidate:selected.candidate_backpressure with
    | Some { Runtime_candidate_backpressure.rate_limit = Some _; _ } -> ()
    | Some { Runtime_candidate_backpressure.rate_limit = None; _ } | None ->
      fail "the dispatched candidate carries no rate limit")
;;

let claude_cause_panel_fixture = {|#!/usr/bin/env python3
import json, sys
args = sys.argv[1:]
def emit(frame):
    print(json.dumps(frame), flush=True)
if "auth" in args and "status" in args:
    emit({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "max"})
    sys.exit(0)
session = next(arg.split("=", 1)[1] for arg in args if arg.startswith("--session-id="))
request = json.loads(sys.stdin.readline())
assert request["type"] == "control_request" and request["request"]["subtype"] == "initialize"
emit({"type": "control_response", "response": {"subtype": "success", "request_id": request["request_id"], "response": {}}})
assert json.loads(sys.stdin.readline())["type"] == "user"
emit({"type": "system", "subtype": "init", "session_id": session})
for suffix in (".assistant.json", ".result.json"):
    with open(sys.argv[0] + suffix, "r", encoding="utf-8") as fh:
        frame = json.load(fh)
    frame["session_id"] = session
    emit(frame)
for line in sys.stdin:
    pass
|}
;;

let test_claude_cause_priority_standing () =
  let module Window = Runtime_quota_window in
  let module Refusal = Runtime_credential_refusal in
  let check_payment_refused label selected now =
    match Window.spent ~scope:selected.Runtime_instance.quota_scope ~now with
    | Some { Window.cause = Window.Refused Window.Payment_refused; rest = Window.Observed_until _ } -> ()
    | Some { Window.cause = Window.Refused Window.Provider_quota_refused | Window.Usage_read; _ }
    | Some { Window.cause = Window.Refused Window.Payment_refused; rest = Window.Reset_stated _ }
    | None ->
      fail (label ^ ": expected Hard_quota (Payment_refused)")
  in
  let run_case ~label ~assistant_json ~result_json ~expected_status ~expected_cause ~check_standing =
    let base_dir = Filename.temp_dir "claude-panel-cause-" "" |> Unix.realpath in
    let snapshot = Runtime_config_commit.For_testing.snapshot () in
    let eio_state = Eio_context.snapshot_state () in
    Fun.protect ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      Eio_context.restore_state eio_state;
      Window.reset_for_testing ();
      Fs_compat.remove_tree base_dir) @@ fun () ->
    Window.reset_for_testing ();
    let cli_path = Filename.concat base_dir "claude-cause-fixture" in
    write_file ~path:cli_path ~perm:0o700 claude_cause_panel_fixture;
    write_file ~path:(cli_path ^ ".assistant.json") ~perm:0o600 assistant_json;
    write_file ~path:(cli_path ^ ".result.json") ~perm:0o600 result_json;
    with_initialized_runtime ~claude_cli:cli_path (fun () ->
      let selected = match Runtime.get_runtime_by_id official_client_runtime with
        | Some runtime -> runtime
        | None -> fail (label ^ ": Claude panel fixture must resolve") in
      (match in_eio_context (fun () -> Masc.Fusion_official_client.run_with_images
         ~caller:Masc.Fusion_official_client.Unnamed ~images:[] ~base_dir ~runtime:selected
         ~system_prompt:"" ~prompt:"ping" ()) with
       | Error (Masc.Fusion_official_client.Claude_failure
           (Runtime_claude_error.Turn_failed_with_observation
              { api_error_status; api_error_cause; _ })) ->
         check (option int) (label ^ " status") (Some expected_status) api_error_status;
         check bool (label ^ " cause") true (api_error_cause = Some expected_cause)
       | Error failure ->
         failf "%s: %s" label (Masc.Fusion_official_client.failure_detail ~runtime_id:official_client_runtime failure)
       | Ok _ -> fail (label ^ ": refused turn completed"));
      check_standing selected (Unix.gettimeofday ()))
  in
  let billing_assistant =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"diag-billing","is_api_error_message":true,"error":"billing_error","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"billing refused"}]}}|}
  in
  let oauth_assistant =
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"diag-oauth","is_api_error_message":true,"error":"oauth_org_not_allowed","api_error_status":403,"api_error_code":"oauth_not_allowed_for_organization","message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"Claude Code can't use your Claude subscription, usually because your plan has ended or a payment is past due · Pay or renew at https://claude.ai/settings/billing (if you just paid, try again shortly)"}]}}|}
  in
  let result_with ?(api_error_code_field = "") ~status ~text () =
    Printf.sprintf
      {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"res-%d","result":"%s","api_error_status":%d%s,"terminal_reason":"api_error"}|}
      status text status api_error_code_field
  in
  run_case ~label:"Billing_error 400"
    ~assistant_json:billing_assistant
    ~result_json:(result_with ~status:400 ~text:"billing refused" ())
    ~expected_status:400
    ~expected_cause:Runtime_claude_turn.Billing_error
    ~check_standing:(check_payment_refused "Billing_error 400");
  run_case ~label:"Billing_error 429"
    ~assistant_json:billing_assistant
    ~result_json:(result_with ~status:429 ~text:"billing refused" ())
    ~expected_status:429
    ~expected_cause:Runtime_claude_turn.Billing_error
    ~check_standing:(fun selected now ->
      check_payment_refused "Billing_error 429" selected now;
      match Runtime_candidate_backpressure.candidate_backpressure ~now
              ~candidate:selected.Runtime_instance.candidate_backpressure with
      | Some { Runtime_candidate_backpressure.rate_limit = Some _; _ } ->
        fail "Billing_error 429 must not be downgraded to a candidate rate limit"
      | Some { Runtime_candidate_backpressure.rate_limit = None; _ } | None -> ());
  run_case ~label:"Billing_error 401"
    ~assistant_json:billing_assistant
    ~result_json:(result_with ~status:401 ~text:"unauthorized" ())
    ~expected_status:401
    ~expected_cause:Runtime_claude_turn.Billing_error
    ~check_standing:(fun selected now ->
      check bool "Billing_error 401 leaves quota window open" false
        (Window.is_exhausted ~scope:selected.Runtime_instance.quota_scope ~now);
      match Refusal.refused ~scope:selected.Runtime_instance.quota_scope with
      | Some (Refusal.Credential_rejected, _) -> ()
      | Some ((Refusal.Refused_without_reason | Refusal.Every_request_refused), _) | None ->
        fail "Billing_error 401 must record Credential_refused");
  run_case ~label:"Oauth_org_not_allowed 403"
    ~assistant_json:oauth_assistant
    ~result_json:(result_with
                    ~api_error_code_field:{|,"api_error_code":"oauth_not_allowed_for_organization"|}
                    ~status:403
                    ~text:"Claude Code can't use your Claude subscription" ())
    ~expected_status:403
    ~expected_cause:Runtime_claude_turn.Oauth_org_not_allowed
    ~check_standing:(check_payment_refused "Oauth_org_not_allowed 403")
;;

(* What Claude Code answers about its sign-in while nobody is signed in. *)
let signed_out_claude_fixture = {|#!/bin/sh
printf '%s\n' '{"loggedIn":false,"authMethod":"none","apiProvider":"firstParty"}'
exit 1
|}
;;

(* A signed-out client is found before any turn: Claude Code answers so, and
   an ACP host's login file is not there. The account's standing learns it
   from this call, as it does from a turn the provider refused. *)
let test_a_signed_out_client_is_noted_on_its_account () =
  let module F = Masc.Fusion_official_client in
  let module Refusal = Runtime_credential_refusal in
  let base_dir = Filename.temp_dir "signed-out-client-" "" |> Unix.realpath in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_state = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore snapshot;
    Eio_context.restore_state eio_state;
    remove_tree base_dir) @@ fun () ->
  let in_base name = Filename.concat base_dir name in
  let check_noted ~runtime_id ~signed_out =
    let runtime = match Runtime.get_runtime_by_id runtime_id with
      | Some runtime -> runtime
      | None -> failf "the signed-out fixture %s must resolve" runtime_id in
    let scope = Runtime_instance.quota_scope_of_runtime runtime in
    check bool (runtime_id ^ ": nothing was noted before the call") true
      (Option.is_none (Refusal.refused ~scope));
    (match in_eio_context (fun () ->
       F.run_with_images ~caller:F.Operator ~images:[] ~base_dir ~runtime
         ~system_prompt:"" ~prompt:"ping" ()) with
     | Error failure when signed_out failure -> ()
     | Error failure -> fail (F.failure_detail ~runtime_id failure)
     | Ok _ -> failf "%s: a signed-out client answered" runtime_id);
    match Refusal.refused ~scope with
    | Some (Refusal.Credential_rejected, (_ : float)) -> ()
    | Some ((Refusal.Refused_without_reason | Refusal.Every_request_refused), (_ : float))
    | None -> failf "%s: the account's standing did not learn of the sign-in" runtime_id
  in
  write_file ~path:(in_base "claude") ~perm:0o700 signed_out_claude_fixture;
  with_initialized_runtime ~claude_cli:(in_base "claude") (fun () ->
    check_noted ~runtime_id:official_client_runtime ~signed_out:(function
      | F.Claude_admission_failure (Runtime_claude_error.Subscription_required _) -> true
      | _ -> false));
  let config_path = in_base "runtime.toml" in
  write_file ~path:config_path ~perm:0o600
    (agy_fixture ~agy_cli:"/usr/bin/true" ~oauth_source:(in_base "no-login.json")
       ~model:"gemini-fixture" ());
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "the signed-out ACP fixture must initialize: %s" detail);
  check_noted ~runtime_id:agy_runtime ~signed_out:(function
    | F.Acp_failure Runtime_acp_client.Login_missing -> true
    | _ -> false)
;;

let test_official_client_usage_preserves_vendor_cache_conventions () =
  let module Usage = Masc.Fusion_official_client.For_testing in
  let claude = Usage.claude_usage
      { Runtime_claude_turn.input_tokens = 100; output_tokens = 7;
        cache_creation_input_tokens = 20; cache_read_input_tokens = 50;
        reported_cache_creation_input_tokens = Some 20;
        reported_cache_read_input_tokens = Some 50 } in
  check int "Claude exclusive input adds both cache components" 170 claude.Fusion_types.input_tokens;
  check int "Claude reported output unchanged" 7 claude.output_tokens;
  let tokens = { Runtime_codex_turn.input_tokens = 100; cached_input_tokens = 50;
    cache_write_input_tokens = Some 20; output_tokens = 7; reasoning_output_tokens = 3; total_tokens = 107 } in
  let codex = Usage.codex_usage (Runtime_codex_turn.Thread_count
      {last = Request_usage tokens; thread_total = tokens}) in
  check int "Codex inclusive input does not double count cache" 100 codex.Fusion_types.input_tokens;
  check int "Codex inclusive output does not double count reasoning" 7 codex.output_tokens;
  check bool "replaced counter is not charged as an observed total" true
    (Fusion_types.equal_usage Fusion_types.zero_usage
      (Usage.codex_usage Runtime_codex_turn.Thread_count_replaced))
;;

(* The ordinary host omits the model list and never answers its prompt.
   Guarded scenarios report a model before or during the response. *)
let selection_script scenario = Printf.sprintf {|#!/usr/bin/env python3
import json
import sys
from pathlib import Path
scenario = %s

def send(obj):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    msg = json.loads(line)
    method = msg.get("method")
    req_id = msg.get("id")
    if method is None or req_id is None:
        continue
    if method == "initialize":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "protocolVersion": 1, "agentCapabilities": {}}})
    elif method == "session/new" and scenario.startswith("burst-"):
        opened = {"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "silent-agy", "modes": {"currentModeId": "default"},
            "models": {"currentModelId": "gemini-fixture"}}}
        if scenario in ("burst-select", "burst-menu-select"):
            opened["result"]["models"] = {"currentModelId":"other",
                "availableModels":[{"modelId":"gemini-fixture"}]}
        if scenario == "burst-initial":
            del opened["result"]["models"]
        model = "gemini-fixture" if scenario in ("burst-same", "burst-initial") else "other"
        sid = "unrelated" if scenario == "burst-unrelated" else "silent-agy"
        changed = {"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": sid, "update": {"sessionUpdate": "config_option_update",
                "configOptions": [{"id": "model", "category": "model", "currentValue": model}]}}}
        messages = [opened, changed]
        if scenario.startswith("burst-menu-"):
            initial = "" if scenario == "burst-menu-cleared" else "other"
            opened["result"]["configOptions"] = [
                {"id": "model", "category": "model", "currentValue": initial}]
            if scenario == "burst-menu-corrected":
                changed["params"]["update"]["configOptions"][0]["currentValue"] = "gemini-fixture"
            else:
                messages = [opened]
            messages.append({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": sid, "update": {"sessionUpdate": "config_option_update",
                    "configOptions": [{"id": "thought_level", "category": "thought_level",
                                       "currentValue": "high"}]}}})
        # A host can write the response and refresh together, before the
        # awaiting caller has had any opportunity to install a subscriber.
        sys.stdout.write("".join(json.dumps(item) + "\n" for item in messages))
        sys.stdout.flush()
    elif method == "session/set_model" and scenario in ("burst-select", "burst-menu-select"):
        assert msg["params"]["modelId"] == "gemini-fixture"
        send({"jsonrpc":"2.0", "method":"session/update", "params":{
              "sessionId":"silent-agy", "update":{"sessionUpdate":"config_option_update",
              "configOptions":[{"id":"model","category":"model","currentValue":"gemini-fixture"}]}}})
        send({"jsonrpc":"2.0", "id":req_id, "result":{}})
    elif method == "session/new" and scenario.startswith("clamp-"):
        levels = ["low", "medium"] if scenario not in ("clamp-high", "clamp-refresh") else ["low", "medium", "high"]
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "silent-agy",
            "models": {"currentModelId": "gemini-4-carbon-high",
                       "availableModels": [{"modelId": "gemini-4-carbon-high"}]},
            "configOptions": [{"id": "thought_level", "category": "thought_level",
                               "currentValue": "low", "options": [{"value": l} for l in levels]}]}})
    elif method == "session/set_config_option" and scenario.startswith("clamp-"):
        Path(__file__).with_name("selected").write_text(msg["params"]["value"])
        echoed = [{"id": "model", "category": "model", "currentValue": "gemini-4-carbon-high"}]
        if scenario == "clamp-refresh":
            def choice(value):
                return {"id": "thought_level", "category": "thought_level", "currentValue": value}
            ack = {"jsonrpc": "2.0", "id": req_id, "result": {"configOptions": [choice("high")]}}
            changed = {"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "silent-agy", "update": {"sessionUpdate": "config_option_update",
                                                     "configOptions": [choice("low")]}}}
            sys.stdout.write(json.dumps(ack) + "\n" + json.dumps(changed) + "\n")
            sys.stdout.flush()
        else:
            send({"jsonrpc": "2.0", "id": req_id, "result": {
                "configOptions": echoed if scenario == "clamp-model-only" else []}})
    elif method == "session/new" and scenario.startswith("effort-"):
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "silent-agy",
            "models": {"currentModelId": "other",
                       "availableModels": [{"modelId": "gemini-4-carbon-high"}]},
            "configOptions": [{"id": "thought_level", "category": "thought_level",
                               "currentValue": "low"}]}})
    elif method == "session/set_model" and scenario.startswith("effort-"):
        assert msg["params"]["modelId"] == "gemini-4-carbon-high"
        model = {"id": "model", "category": "model", "currentValue": "gemini-4-carbon"}
        def snapshot(options):
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "silent-agy", "update": {
                    "sessionUpdate": "config_option_update", "configOptions": options}}})
        if scenario != "effort-new-selection":
            snapshot([model, {"id": "thought_level", "category": "thought_level", "currentValue": "low"}])
        if scenario == "effort-corrected":
            snapshot([{"id": "thought_level", "category": "thought_level", "currentValue": "high"}])
        snapshot([model])
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/new":
        send({"jsonrpc": "2.0", "id": req_id, "result": {
            "sessionId": "silent-agy",
            **({"models": {"currentModelId": "gemini-fixture"}} if scenario.startswith("conflict") else {}),
            "configOptions": [] if scenario == "silent" else [
                {"id": "model", "category": "model", "name": "Model",
                 "currentValue": "other" if scenario in ("changed-choice", "conflict", "conflict-refresh") else "gemini-fixture",
                 "options": [{"value": "gemini-fixture"}, {"value": "other"}]}]}})
    elif method == "session/set_mode" and scenario == "conflict-refresh":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "silent-agy", "update": {
                "sessionUpdate": "config_option_update", "configOptions": [
                    {"id": "thought_level", "category": "thought_level", "currentValue": "high"}]}}})
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
    elif method == "session/set_config_option":
        send({"jsonrpc": "2.0", "id": req_id, "result": {"configOptions": [
              {"id": "model", "category": "model", "currentValue": "other"}]}})
    elif method == "session/prompt":
        Path(__file__).with_name("prompted").touch()
        if scenario == "silent":
            continue
        def update(change):
            send({"jsonrpc": "2.0", "method": "session/update", "params": {
                "sessionId": "silent-agy", "update": change}})
        if scenario in ("cleared", "switched", "same"):
            value = {"cleared": "", "switched": "other", "same": "gemini-fixture"}[scenario]
            update({"sessionUpdate": "config_option_update", "configOptions": [
                {"id": "model", "category": "model", "currentValue": value}]})
        update({"sessionUpdate": "agent_message_chunk", "content": {"type": "text", "text": "answer"}})
        send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
    else:
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
|} (Yojson.Safe.to_string (`String scenario))

(* A preset deadline bounds the whole ACP run, so a host that never answers
   ends in a timeout when it passes. *)
let with_selection_host ?(scenario = "silent") ?(model = "gemini-fixture") ?verify
    ?model_guard ~caller ~timeout_s check_result =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let base_dir = Filename.temp_dir "fusion-agy-deadline" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      remove_tree base_dir)
  @@ fun () ->
  let agy_cli = Filename.concat base_dir "agy" in
  let oauth_source = Filename.concat base_dir "oauth.json" in
  let config_path = Filename.concat base_dir "runtime.toml" in
  write_file ~path:oauth_source ~perm:0o600 (Masc_test_deps.antigravity_oauth_fixture "fixture");
  write_file ~path:agy_cli ~perm:0o700 (selection_script scenario);
  let effort = if String.starts_with ~prefix:"clamp-" scenario then Some "high" else None in
  write_file ~path:config_path ~perm:0o600 (agy_fixture ?effort ~agy_cli ~oauth_source ~model ());
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "bounded ACP fixture must initialize: %s" detail);
  let runtime =
    match
      Runtime.get_runtime_by_id
        (String.concat "-" (("agy." ^ model) :: Option.to_list effort))
    with
    | Some runtime -> runtime
    | None -> fail "the bounded ACP runtime must resolve"
  in
  let started = Unix.gettimeofday () in
  let result =
    Eio_main.run (fun env ->
      Eio_context.set_env env;
      Eio.Switch.run (fun sw ->
        Eio_context.with_test_env
          ~net:(Eio.Stdenv.net env)
          ~clock:(Eio.Stdenv.clock env)
          ~mono_clock:(Eio.Stdenv.mono_clock env)
          ~sw
          (fun () ->
             Masc.Fusion_official_client.run_with_images
               ?model_guard
               ~caller
               ~images:[]
               ~base_dir
               ~runtime
               ~system_prompt:""
               ~timeout_s
               ~prompt:"Answer the fixture."
               ())))
  in
  Option.iter (fun inspect -> inspect base_dir) verify;
  check_result result (Unix.gettimeofday () -. started)
;;

let test_exact_slot_refuses_an_unselectable_model () =
  let unavailable = ref 0 in
  with_selection_host ~model_guard:(fun _ -> incr unavailable)
    ~caller:Masc.Fusion_official_client.Operator ~timeout_s:5.0
  @@ fun result _elapsed ->
  check int "a required model was missing" 1 !unavailable;
  match result with
  | Error
      (Masc.Fusion_official_client.Acp_failure
        (Runtime_acp_client.Protocol_error { stage = "session/set_model"; _ })) -> ()
  | Error failure ->
    failf "expected model selection refusal, got %s"
      (Masc.Fusion_official_client.failure_detail ~runtime_id:agy_runtime failure)
  | Ok _ -> fail "a default model cannot answer for the named exact slot"
;;

let check_guarded_acp_before_send scenario expected =
  let refused = ref 0 in
  let clamp = String.starts_with ~prefix:"clamp-" scenario in
  let model = if clamp then "gemini-4-carbon-high" else "gemini-fixture" in
  let verify root =
    let path = Filename.concat root in
    check bool (scenario ^ " prompt reached the host") expected (Sys.file_exists (path "prompted"));
    if clamp then
      check (option string) "never select a lower effort in a pinned session"
        (if expected || String.equal scenario "clamp-refresh" then Some "high" else None)
        (if Sys.file_exists (path "selected")
         then Some (In_channel.with_open_bin (path "selected") In_channel.input_all)
         else None)
  in
  with_selection_host ~scenario ~model ~verify ~model_guard:(fun _ -> incr refused)
    ~caller:Masc.Fusion_official_client.Operator ~timeout_s:20.0
  @@ fun result _elapsed ->
  check int (scenario ^ " model refusals") (if expected then 0 else 1) !refused;
  check bool (scenario ^ " answer") expected (Result.is_ok result)
;;

let test_guarded_acp_updates () =
  List.iter (fun (scenario, expected) ->
    let refused = ref 0 in
    let model = if String.starts_with ~prefix:"effort-" scenario
      then "gemini-4-carbon-high" else "gemini-fixture" in
    with_selection_host ~scenario ~model ~model_guard:(fun _ -> incr refused)
      ~caller:Masc.Fusion_official_client.Operator ~timeout_s:5.0
    @@ fun result _elapsed ->
    check int (scenario ^ " model refusals") (if expected then 0 else 1) !refused;
    match expected, result with
    | true, Ok { text = "answer"; model = observed; _ } when String.equal model observed -> ()
    | false, Error (Masc.Fusion_official_client.Acp_failure (Runtime_acp_client.Protocol_error _)) -> ()
    | _, Error failure ->
      failf "%s: %s" scenario (Masc.Fusion_official_client.failure_detail ~runtime_id:agy_runtime failure)
    | _, Ok _ -> failf "%s accepted the wrong model" scenario)
    [ "same", true; "conflict", false; "conflict-refresh", false
    ; "changed-choice", false; "switched", false; "cleared", false
    ; "effort-new-selection", true; "effort-corrected", true; "effort-wrong", false ]
;;

let silent_acp_deadline caller () =
  with_selection_host ~caller ~timeout_s:0.2
  @@ fun result elapsed ->
  (match result with
   | Error failure ->
     (match
        Masc.Fusion_official_client.panel_failure ~runtime_id:agy_runtime failure
      with
      | Fusion_types.Timeout -> ()
      | _ ->
        failf "a silent ACP host must time out, got %s"
          (Masc.Fusion_official_client.failure_detail ~runtime_id:agy_runtime failure))
   | Ok _ -> fail "a silent ACP host cannot answer");
  check bool "the preset deadline ended the run" true (elapsed < 30.0)
;;

(* Fusion takes an ACP host's tool list and its permission policy from one
   function. The image test in test_runtime_acp_client starts its host with
   [Image_generation] given directly, so only this pins what Fusion picks. It
   does not pin that run_with_images passes both values on: that needs a
   Fusion run against a stand-in Grok host. *)
let test_acp_host_by_grant_and_driver () =
  let module F = Masc.Fusion_official_client in
  let use_name = function
    | Runtime_grok_home.Keeper_turn _ -> "keeper turn"
    | Runtime_grok_home.Image_generation -> "image generation"
    | Runtime_grok_home.Answer_only -> "answer only"
  in
  let policy_name = function
    | Runtime_acp_client.Allow_all -> "allow all"
    | Runtime_acp_client.Allow_masc_mcp_only _ -> "masc mcp only"
    | Runtime_acp_client.Allow_read_and_masc_mcp _ -> "read and masc mcp"
    | Runtime_acp_client.Allow_host_image_generation -> "host image generation"
    | Runtime_acp_client.Deny_all -> "deny all"
  in
  let seen ~driver grant =
    let host = F.acp_host ~driver grant in
    use_name host.F.grok_host_use, policy_name host.F.permission_policy
  in
  List.iter
    (fun driver ->
       let label = Runtime_acp_client.show_driver driver in
       check (pair string string)
         (label ^ ": no host tool refuses every call")
         ("answer only", "deny all")
         (seen ~driver F.No_host_tool);
       check (pair string string)
         (label ^ ": an image run gets the image tool only on Grok Build")
         (match driver with
          | Runtime_acp_client.Grok_build -> "image generation", "host image generation"
          | Runtime_acp_client.(Antigravity | Kimi_code | Mistral_vibe | Muse_code) ->
            "answer only", "deny all")
         (seen ~driver F.Host_image_generation))
    Runtime_acp_client.all_drivers;
  let host = F.acp_host ~driver:Runtime_acp_client.Grok_build F.Host_image_generation in
  let offered =
    match Runtime_grok_home.allowed_tools host.F.grok_host_use with
    | None -> fail "an image run's Grok profile lists its tools"
    | Some tools -> List.map Runtime_grok_home.host_tool_name tools
  in
  check (list string) "an image run's Grok profile offers image_gen alone" [ "image_gen" ] offered;
  List.iter
    (fun name ->
       check bool
         (name ^ ", offered in an image run, is admitted by its policy")
         true
         (Runtime_acp_client.should_allow_tool_call
            ~policy:host.F.permission_policy
            (Runtime_acp_client.Native_tool
               { name = Some name; kind = Some Runtime_acp_client.Tool_other; read_paths = None })))
    offered
;;

let () =
  run
    "fusion official-client panel"
    [ ( "Claude native effort authority",
        List.map (fun (name, requested, expected_effort, expected_thinking) ->
          test_case name `Quick
            (test_claude_panel_effort_ignores_http_catalog requested expected_effort expected_thinking))
          ["panel omission keeps native defaults", None, None, None;
           "panel explicit none disables native thinking", Some Llm_provider.Reasoning_effort.None_, None, Some "disabled";
           "panel minimal keeps native low admission", Some Minimal, Some "low", None;
           "panel low ignores a colliding HTTP ladder", Some Low, Some "low", None;
           "panel medium ignores a colliding HTTP ladder", Some Medium, Some "medium", None;
           "panel high ignores a colliding HTTP ladder", Some High, Some "high", None;
           "panel xhigh ignores a colliding HTTP ladder", Some XHigh, Some "xhigh", None;
           "panel max ignores a colliding HTTP ladder", Some Max, Some "max", None;
           "panel ultra keeps native max admission", Some Ultra, Some "max", None])
    ; ( "panelist routing"
      , [ test_case "vendor token usage conventions" `Quick
            test_official_client_usage_preserves_vendor_cache_conventions
        ; test_case "Claude omits resumable sessions for guarded picture reviews" `Quick
            test_claude_review_session
        ; test_case "Codex guards the selected model before sending turn input" `Quick
            test_codex_guard_before_input
        ; test_case
            "official-client runtime is routed to the spawn path"
            `Quick
            test_official_client_runtime_is_routed_to_the_spawn_path
        ; test_case
            "Agent_core runtime stays on the Async_agent path"
            `Quick
            test_agent_core_runtime_stays_on_the_async_agent_path
        ; test_case
            "unknown runtime is not claimed by the spawn path"
            `Quick
            test_unknown_runtime_is_not_claimed_by_the_spawn_path
        ; test_case
            "client timeouts project to Timeout"
            `Quick
            test_client_timeouts_project_to_timeout
        ; test_case
            "setup failures attribute the runtime once"
            `Quick
            test_setup_failure_attribution_is_single
        ] )
    ; ( "claude quota standing"
      , [ test_case
            "a Claude throttle is not a spent quota"
            `Quick
            test_a_claude_throttle_is_not_a_spent_quota
        ; test_case
            "a Claude 429 without events throttles only the candidate"
            `Quick
            test_a_claude_429_without_events_throttles_only_the_candidate
        ; test_case
            "Claude cause priority records Payment_refused on non-401 billing/oauth_org and Credential_refused on 401"
            `Quick
            test_claude_cause_priority_standing
        ] )
    ; ( "sign-in standing"
      , [ test_case
            "a signed-out client is noted on its account"
            `Quick
            test_a_signed_out_client_is_noted_on_its_account
        ] )
    ; ( "eio context diagnostics"
      , [ test_case
            "both handles present produces no complaint"
            `Quick
            test_both_handles_present_has_no_complaint
        ; test_case
            "each absent handle is named"
            `Quick
            test_each_absent_handle_is_named
        ] )
    ; ( "panel execution"
      , [ test_case
            "official-client panelist reaches its client"
            `Quick
            test_official_client_panelist_reaches_its_client
        ; test_case
            "official-client judge reaches its client"
            `Quick
            test_official_client_judge_reaches_its_client
        ; test_case
            "Antigravity judge receives its system prompt"
            `Quick
            test_antigravity_judge_receives_its_system_prompt
        ; test_case "all official clients retain failed-turn spend" `Quick test_all_official_client_failed_usage
        ] )
    ; ( "seat routes"
      , [ test_case
            "judge lane walks candidates in order"
            `Quick
            test_judge_lane_walks_candidates_in_order
        ; test_case
            "panel lane walks candidates in order"
            `Quick
            test_panel_lane_walks_candidates_in_order
        ; test_case
            "unknown route fails without an attempt"
            `Quick
            test_unknown_route_fails_without_an_attempt
        ; test_case
            "walk stops at the first answer"
            `Quick
            test_walk_stops_at_the_first_answer
        ] )
    ; ( "acp host"
      , [ test_case
            "tool list and policy by grant and driver"
            `Quick
            test_acp_host_by_grant_and_driver
        ; test_case
            "an exact slot cannot vote through the wrong ACP model"
            `Quick
            test_exact_slot_refuses_an_unselectable_model
        ; test_case
            "a guarded vote follows the model reported during selection and generation"
            `Quick
            test_guarded_acp_updates
        ; test_case "selection updates sent with the session reply precede input" `Quick
            (fun () ->
               check_guarded_acp_before_send "burst-same" true;
               check_guarded_acp_before_send "burst-unrelated" true;
               check_guarded_acp_before_send "burst-other" false)
        ; test_case "a setup update can supply the first selection or precede a repair" `Quick
            (fun () ->
               check_guarded_acp_before_send "burst-select" true;
               check_guarded_acp_before_send "burst-initial" true)
        ; test_case "an effort refresh cannot erase a conflicting initial selection" `Quick
            (fun () ->
               check_guarded_acp_before_send "burst-menu-conflict" false;
               check_guarded_acp_before_send "burst-menu-cleared" false;
               check_guarded_acp_before_send "burst-menu-corrected" true;
               check_guarded_acp_before_send "burst-menu-select" true)
        ; test_case "a lowered effort cannot disappear in an empty selection receipt" `Quick
            (fun () ->
               check_guarded_acp_before_send "clamp-high" true;
               check_guarded_acp_before_send "clamp-refresh" false;
               check_guarded_acp_before_send "clamp-empty" false;
               check_guarded_acp_before_send "clamp-model-only" false)
        ; test_case "ordinary sessions keep the host's nearest supported effort" `Quick
            (fun () ->
               let verify root =
                 check string "unguarded selection" "medium"
                   (In_channel.with_open_bin (Filename.concat root "selected") In_channel.input_all)
               in
               with_selection_host ~scenario:"clamp-empty" ~model:"gemini-4-carbon-high" ~verify
                 ~caller:Masc.Fusion_official_client.Operator ~timeout_s:20.0
                 (fun response _ -> check bool "ordinary answer" true (Result.is_ok response)))
        ; test_case
            "silent ACP host ends on the preset deadline"
            `Quick
            (silent_acp_deadline Masc.Fusion_official_client.Unnamed)
        ; test_case
            "an unguarded operator keeps the ordinary ACP selection"
            `Quick
            (silent_acp_deadline Masc.Fusion_official_client.Operator)
        ] )
    ]
;;
