open Alcotest

(* The panel split in Panel_fanout keys entirely on [is_official_client]: a true
   sends the panelist to the spawn path, a false sends it to build_agent. Before
   this existed, official-client panelists reached build_agent, failed provider
   resolution, and never answered — a panel made only of them ended in
   Panels_unavailable, and a mixed panel completed on quorum with those seats
   silently empty.

   Pinning the predicate alone would not notice the split being dropped from
   panel_fanout.ml, so the last test drives Panel_fanout.run for real and judges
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

[runtime.orders.panel-judge]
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
let judge_lane = "panel-judge"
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
  let path = Filename.temp_file "panel-official-client" ".toml" in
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
      (Masc.Official_client_oneshot.is_official_client ~runtime_id:official_client_runtime))
;;

let test_agent_core_runtime_stays_on_the_async_agent_path () =
  with_classification_runtime (fun () ->
    check
      bool
      "an HTTP binding is not an official-client panelist"
      false
      (Masc.Official_client_oneshot.is_official_client ~runtime_id:agent_core_runtime))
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
      (Masc.Official_client_oneshot.is_official_client ~runtime_id:"nope.not-configured");
    match Masc.Official_client_oneshot.run_panelist ~base_dir:"." ~runtime_id:"nope.not-configured"
        ~system_prompt:"" ~prompt:"cannot dispatch" () with
    | Error (_, usage) ->
      check bool "setup refusal did not consume an attempt" true
        (Panel_types.equal_usage usage Panel_types.not_invoked)
    | Ok _ -> fail "unknown runtime answered")
;;

let panel_group models : Panel_policy.panel_group =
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
   Delete the official branch in panel_fanout.ml and the marker stops
   appearing. *)
let test_official_client_panelist_reaches_its_client () =
  let base_dir = Filename.temp_dir "panel-official-client-run" "" in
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
               Masc.Panel_fanout.run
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
        { Panel_types.observed_actors = []
        ; events = []
        ; dropped_events = 0
        ; gaps =
            [ { actor = Panel_types.Panel_actor actor
              ; reason = Panel_types.Official_client_uninstrumented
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
   Remove the official branch from panel_judge.ml and the marker stops
   appearing while the failure turns into [Build_error]. *)
let test_official_client_judge_reaches_its_client () =
  let base_dir = Filename.temp_dir "panel-official-client-judge" "" in
  let marker = Filename.concat base_dir "spawned" in
  let claude_cli = Filename.concat base_dir "stub-claude" in
  let observed_trace = ref None in
  let actor =
    Panel_types.Judge_actor
      { role = Panel_types.Single; identity = official_client_order }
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
               Masc.Panel_judge.run
                 ~base_dir
                 ~sw
                 ~net:(Eio.Stdenv.net env)
                 ~judge_system_prompt:"Judge the panel."
                 ~judge_model:official_client_order
                 ~question:"ping"
                 ~panel:
                   [ Panel_types.Answered
                       { model = agent_core_runtime
                       ; answer = "pong"
                       ; usage = Panel_types.unreported_usage
                       }
                   ]
                 ~web_tools:false
                 ~tool_trace:(actor, fun trace -> observed_trace := Some trace)
                 ())))
    in
    check bool "the official client was executed" true (Sys.file_exists marker);
    (match result with
     | Ok _ -> fail "the stub client emits no result, so no synthesis can come back"
     | Error (Panel_types.Build_error detail, _) ->
       failf "an official-client judge must not reach build_agent: %s" detail
     | Error (_, usage) ->
       check (option int) "a silent client reports no input" None usage.input_tokens;
       check (option int) "no measured attempt" (Some 0) usage.observed_attempts);
    match !observed_trace with
    | Some
        { Panel_types.observed_actors = []
        ; events = []
        ; dropped_events = 0
        ; gaps = [ { actor = gap_actor; reason = Panel_types.Official_client_uninstrumented } ]
        } ->
      check bool "the trace gap names the judge actor" true
        (Panel_types.equal_tool_trace_actor actor gap_actor)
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

let agy_fixture ?effort ~agy_cli ~oauth_source () =
  let step =
    Printf.sprintf
      "{ service = \"antigravity\", model = \"gemini-fixture\"%s }"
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

[runtime.services.antigravity.models.gemini-fixture]
max-context = 128000
|}
    step
    step
    agy_cli
    oauth_source
;;

let judge_synthesis_json ~answer =
  `Assoc
    [ Panel_judge_parse.wire_field_consensus, `List []
    ; Panel_judge_parse.wire_field_contradictions, `List []
    ; Panel_judge_parse.wire_field_partial_coverage, `List []
    ; Panel_judge_parse.wire_field_unique_insights, `List []
    ; Panel_judge_parse.wire_field_blind_spots, `List []
    ; Panel_judge_parse.wire_field_resolved_answer, `String answer
    ; ( Panel_judge_parse.wire_field_decision
      , `Assoc
          [ Panel_judge_parse.wire_field_decision_kind
          , `String Panel_judge_parse.wire_decision_answer
          ; Panel_judge_parse.wire_field_answer, `String answer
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
            "sessionId": "panel-agy", "configOptions": []}})
    elif method == "session/prompt":
        blocks = msg.get("params", {}).get("prompt", [])
        with open(INPUT_PATH, "w") as out:
            out.write("".join(b.get("text", "") for b in blocks if b.get("type") == "text"))
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "panel-agy",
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

let frame_label = function
  | Ok label -> String.trim label
  | Error detail -> failf "the Antigravity frame label must load: %s" detail
;;

let test_antigravity_judge_receives_its_system_prompt () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let base_dir = Filename.temp_dir "panel-agy-judge" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      Fs_compat.remove_tree base_dir)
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
    (agy_fixture ~agy_cli ~oauth_source ());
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
             Masc.Panel_judge.run
               ~base_dir
               ~sw
               ~net:(Eio.Stdenv.net env)
               ~judge_system_prompt:lens
               ~judge_model:agy_order
               ~question
               ~panel:
                 [ Panel_types.Answered
                     { model = agent_core_runtime
                     ; answer = "B keeps restart evidence"
                     ; usage = Panel_types.unreported_usage
                     }
                 ]
               ~web_tools:false
               ())))
  in
  (match result with
   | Ok (synthesis, usage) ->
     check (option int) "Antigravity judge input" (Some 150) usage.Panel_types.input_tokens;
     check (option int) "Antigravity judge output" (Some 7) usage.output_tokens;
     check string "the client's synthesis is parsed" "ship B"
       synthesis.Panel_attribution.synthesis.resolved_answer
   | Error (failure, _usage) ->
     failf "the Antigravity judge should synthesize, got %s"
       (Panel_types.judge_failure_text failure));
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

let review_image : Masc.Official_client_oneshot.image_input =
  { media_type = "image/png"
  ; base64_data =
      "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAIAAACQd1PeAAAADElEQVR4nGP4z8AAAAMBAQDJ/pLvAAAAAElFTkSuQmCC"
  }
;;

let test_claude_turns_save_no_session () =
  let module F = Masc.Official_client_oneshot in
  let base_dir = Filename.temp_dir "claude-picture-review-" "" |> Unix.realpath in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_state = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore snapshot;
    Eio_context.restore_state eio_state;
    Fs_compat.remove_tree base_dir) @@ fun () ->
  let claude_cli = Filename.concat base_dir "review" in
  write_file ~path:claude_cli ~perm:0o700 claude_effort_panel_fixture;
  with_initialized_runtime ~claude_cli (fun () ->
    let runtime = match Runtime.get_runtime_by_id official_client_runtime with
      | Some runtime -> runtime
      | None -> fail "Claude review fixture must resolve" in
    let unsaved images =
      match in_eio_context (fun () ->
        F.run_with_images ~caller:F.Operator ~images ~base_dir ~runtime
          ~system_prompt:"" ~prompt:"Read" ()) with
      | Error failure -> fail (F.failure_detail ~runtime_id:official_client_runtime failure)
      | Ok _ ->
        Yojson.Safe.from_file (claude_cli ^ ".argv.json")
        |> Yojson.Safe.Util.to_list |> List.mem (`String "--no-session-persistence")
    in
    check bool "a turn with a picture" true (unsaved [review_image]);
    check bool "a turn without a picture" true (unsaved []))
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
    (match Llm_provider.Model_catalog.of_toml_string ~source:"Claude panel effort collision" source with
     | Error detail -> fail detail
     | Ok catalog -> (Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some (catalog)))));
    (match Llm_provider.Capabilities.for_model_id "claude-sonnet-5" with
     | Some caps -> check bool "the conflicting HTTP ladder is loaded" true
         (caps.accepted_reasoning_efforts=Some [Llm_provider.Reasoning_effort.Low])
     | None -> fail "colliding HTTP model row missing");
    (match in_eio_context (fun () -> Masc.Official_client_oneshot.run_with_images
       ~caller:Masc.Official_client_oneshot.Unnamed ~images:[] ~base_dir ~runtime:selected ~system_prompt:"Reply with the fixture marker."
       ~prompt:"Return the fixture marker." ()) with
     | Ok response -> check string "the actual native panel turn completed"
         "CLAUDE_PANEL_AUTHORITY" response.text
     | Error failure -> fail (Masc.Official_client_oneshot.failure_detail
         ~runtime_id:official_client_runtime failure));
    let argv = Yojson.Safe.from_file (cli_path ^ ".argv.json")
      |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.Util.to_string in
    let rec flag key = function
      | name :: value :: _ when String.equal name key -> Some value
      | _ :: rest -> flag key rest
      | [] -> None in
    check (option string) "Panel carries the selected effort through native admission"
      expected_effort (flag "--effort" argv);
    check (option string) "Panel distinguishes explicit disabled thinking from omission"
      expected_thinking (flag "--thinking" argv))
;;

(* Each client's own timeout reaches the panel as [Timeout], and every other
   client failure stays [Provider_error]. The detail line keeps what the
   projection folds away. *)
let test_client_timeouts_project_to_timeout () =
  let project failure =
    Masc.Official_client_oneshot.panel_failure ~runtime_id:official_client_runtime failure
  in
  let is_timeout failure =
    Panel_types.equal_panel_failure (project failure) Panel_types.Timeout
  in
  check bool "Claude turn timeout" true
    (is_timeout
       (Masc.Official_client_oneshot.Claude_failure
          (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds 3.0))));
  check bool "Claude admission timeout" true
    (is_timeout
       (Masc.Official_client_oneshot.Claude_admission_failure
          (Runtime_claude_error.Timeout (Runtime_timeout_payload.of_seconds 3.0))));
  check bool "Codex timeout" true
    (is_timeout
       (Masc.Official_client_oneshot.Codex_failure
          (Runtime_codex_error.Timeout
             (Runtime_timeout_payload.of_codex ~seconds:3.0 ~turn_accepted:false))));
  let turn_failed =
    Masc.Official_client_oneshot.Claude_failure (Runtime_claude_error.Turn_failed "boom")
  in
  (match project turn_failed with
   | Panel_types.Provider_error _ -> ()
   | other ->
     failf "a non-timeout client failure must stay Provider_error, got %s"
       (Panel_types.show_panel_failure other));
  let detail =
    Masc.Official_client_oneshot.failure_detail ~runtime_id:official_client_runtime
      (Masc.Official_client_oneshot.Claude_failure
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
  let failure = Masc.Official_client_oneshot.Setup_failure "quota" in
  check string "the setup detail names the runtime once" attributed
    (Masc.Official_client_oneshot.failure_detail ~runtime_id failure);
  match Masc.Official_client_oneshot.panel_failure ~runtime_id failure with
  | Panel_types.Provider_error detail ->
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
  [ Panel_types.Answered
      { model = agent_core_runtime; answer = "pong"; usage = Panel_types.unreported_usage }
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
    success = os.path.exists(os.path.join(os.path.dirname(__file__), "success"))
    text = '{"ok":true}' if success else "paid partial"
    send({"type":"assistant","parent_tool_use_id":None, "session_id":sid, "uuid":"assistant-1", "message":{
        "role":"assistant", "model":"paid-fixture", "content":[{"type":"text", "text":text}]}})
    result = {"type":"result", "session_id":sid, "uuid":"turn-1",
        "usage":{"input_tokens":11,"output_tokens":7,"cache_creation_input_tokens":2,"cache_read_input_tokens":3}}
    if success:
        result.update(subtype="success", is_error=False, result=text, structured_output={"ok":True})
    else:
        result.update(subtype="error_during_execution", is_error=True, errors=["paid failure"], result="paid failure")
    send(result)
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

(* This is the same official host as the panel cases. Exercise the point
   where a text-only CLI result used to lose the spend before validation. *)
let check_memory_cli ~root ~runtime_id ~accept ~complete =
  let module Capture = Masc.Exact_lane_slot_capture in
  let module Memory = Masc.Memory_lane_usage in
  let module Exact = Agent_core.Exact_output in
  let runtime =
    match Runtime.get_runtime_by_id runtime_id with
    | Some value -> value
    | None -> fail "no client for the memory fixture"
  in
  let operation = "read_range" and outcome = if accept then "accepted" else "failed" in
  let rows group =
    let open Yojson.Safe.Util in
    Memory.health_json () |> member group |> to_list
    |> List.filter (fun row ->
      member "lane" row = `String "librarian_memory" && member "operation" row = `String operation)
  in
  let http_refusals () =
    let open Yojson.Safe.Util in
    rows "http_refusals" |> List.fold_left (fun sum row -> sum +. (member "count" row |> to_number)) 0.
  in
  let read group field name =
    let open Yojson.Safe.Util in
    let wants k value row = member k row = `String value in
    rows group
    |> List.find_opt (fun row ->
      wants "transport" "cli" row && wants "outcome" outcome row && wants field name row)
    |> Option.map (fun row -> member "count" row |> to_number |> int_of_float)
  in
  let visits key = Option.value ~default:0 (read "visits" "coverage" key) in
  let tokens key = read "tokens" "field" key in
  let snapshot () = visits "reported", visits "unreported", tokens "input", tokens "output" in
  let reported, missing, input, output = snapshot () in
  let refused = http_refusals () in
  let schema = `Assoc [ "type", `String "object" ] in
  let requirement = Exact.make_output_requirement ~schema ~minimum_guarantee:Json_syntax in
  in_eio_context (fun () ->
    Memory.observe Read_range (fun () ->
      match Capture.run_selected_cli ~base_dir:root ~runtime ~system_prompt:"" ~requirement
              ~prompt:"Return a decision" () with
      | Ok (`Assoc [ "ok", `Bool true ]) when accept ->
        Capture.cli_outcome ~slot_id:runtime_id Accepted
      | Ok _ -> fail "unexpected client answer"
      | Error _ when not accept -> ()
      | Error _ -> fail "the fixture client failed to answer"));
  let reported', missing', input', output' = snapshot () in
  check (float 0.) "client usage cannot identify a provider HTTP refusal" refused (http_refusals ());
  check int "one CLI invocation" 1 (reported' - reported + missing' - missing);
  check int "only a complete client report counts" (Bool.to_int complete) (reported' - reported);
  let expect field before after spend =
    let value = if complete then Some (Option.value ~default:0 before + spend) else before in
    check (option int) field value after
  in
  expect "prompt includes the measured Claude cache" input input' 16;
  expect "terminal output is counted once" output output' 7;
  check (option int) "no cache attribution invented" None (tokens "cache_read")
;;

let test_all_official_client_failed_usage () =
  let claude = "claude-code", "claude-code" and codex = "codex-app-server", "codex" in
  List.iter (fun (mode, (protocol, service), input_tokens) ->
    let effort = if mode="codex-effort" then Some "ultra" else None in
    let runtime_id = String.concat "-" ("paid.paid-fixture" :: Option.to_list effort) in
    let root = Filename.temp_dir "panel-paid-failure" "" in
    let snapshot = Runtime_config_commit.For_testing.snapshot () in
    Fun.protect ~finally:(fun () -> Runtime_config_commit.For_testing.restore snapshot; Fs_compat.remove_tree root) (fun () ->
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
      let check_usage (usage : Panel_types.usage) =
        check (option int) (mode ^ " a single submitted call") (Some 1) usage.total_attempts;
        check (option int) (mode ^ " failed input") (Some input_tokens) usage.Panel_types.input_tokens;
        check (option int) (mode ^ " failed output") (Some 7) usage.output_tokens in
      (match in_eio_context (fun () -> Masc.Official_client_oneshot.run_panelist
         ~base_dir:root ~runtime_id ~system_prompt:"" ~prompt:"paid attempt" ()) with
       | Error (_, usage) -> check_usage usage
       | Ok _ -> fail "paid failure unexpectedly succeeded");
      (match with_eio (fun ~sw ~net -> Masc.Panel_judge.run ~base_dir:root ~sw ~net
         ~judge_model:"main" ~judge_system_prompt:"Return synthesis" ~question:"Choose"
         ~panel:sample_panel ~web_tools:false ()) with
       | Error (_, usage) -> check_usage usage
       | Ok _ -> fail "paid judge failure unexpectedly succeeded");
      if mode = "claude" then (
        check_memory_cli ~root ~runtime_id ~accept:false ~complete:true;
        write_file ~path:(Filename.concat root "success") ~perm:0o600 "";
        check_memory_cli ~root ~runtime_id ~accept:true ~complete:true);
      if mode = "codex-fill" then
        check_memory_cli ~root ~runtime_id ~accept:false ~complete:false;
      (* This client starts ordinary threads but never confirms isolation.
         An excerpt-only turn must stop before it submits the prompt. *)
      if mode = "codex" then (
        let runtime =
          match Runtime.get_runtime_by_id runtime_id with
          | Some value -> value
          | None -> fail "no Codex fixture"
        in
        match in_eio_context (fun () ->
          Masc.Keeper_lane_cli_oneshot.official_runner ~codex_tools:`None ~images:[] ~base_dir:root ~runtime
            ~system_prompt:"Summarize" ~output_schema:(`Assoc [ "type", `String "object" ])
            ~prompt:"Read these excerpts")
        with
        | Error (Masc.Official_client_oneshot.Codex_failure Runtime_codex_error.Thread_not_isolated) -> ()
        | Error failure -> fail (Masc.Official_client_oneshot.failure_detail ~runtime_id failure)
        | Ok _ -> fail "an ordinary thread accepted an isolated question");
      if mode="codex-effort" then (
        let efforts = Fs_compat.load_file (Filename.concat root "effort-wire.jsonl")
          |> String.split_on_char '\n' |> List.filter (fun row -> row <> "")
          |> List.map (fun row -> Yojson.Safe.Util.to_string (Yojson.Safe.from_string row)) in
        check (list string) "panel and judge carry configured effort through live admission"
          ["high"; "high"] efforts)))
    ["claude", claude, 16; "codex", codex, 11; "codex-fill", codex, 11; "codex-effort", codex, 11]
;;

let run_single_judge ~base_dir ~route ~on_route =
  with_eio (fun ~sw ~net ->
    Masc.Panel_judge.run
      ~base_dir
      ~sw
      ~net
      ~judge_system_prompt:"Judge the panel."
      ~judge_model:route
      ~question:"ping"
      ~panel:sample_panel
      ~web_tools:false
      ~seat_route:(Panel_types.Single, on_route)
      ())
;;

(* A judge seat naming a lane tries every candidate, in the lane's order, when
   each one fails. The spawn count is compared with a baseline measured on a
   one-candidate seat in the same test rather than with an assumed number of
   processes per candidate. *)
let test_judge_lane_walks_candidates_in_order () =
  let base_dir = Filename.temp_dir "panel-judge-lane" "" in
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
        { Panel_types.seat = Panel_types.Judge_seat Panel_types.Single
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
           (fun (attempt : Panel_types.seat_attempt) -> attempt.attempt_runtime)
           failed_attempts)
    | Some other -> failf "unexpected seat route %s" (Panel_types.show_seat_route other)
    | None -> fail "the judge seat did not report its route")
;;

(* The same walk on a panel seat. Without it a panel that tried only the first
   candidate would pass every other test. *)
let test_panel_lane_walks_candidates_in_order () =
  let base_dir = Filename.temp_dir "panel-panel-lane" "" in
  let log = Filename.concat base_dir "spawns" in
  let claude_cli = Filename.concat base_dir "stub-claude" in
  write_file ~path:claude_cli ~perm:0o700 (appending_cli_script ~log);
  with_initialized_runtime ~claude_cli (fun () ->
    let run_panel route on_routes =
      with_eio (fun ~sw ~net ->
        Masc.Panel_fanout.run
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
     | [ Panel_types.Failed { failed_model; _ } ] ->
       check string "the seat identity is the lane name" judge_lane failed_model
     | other ->
       failf "expected one failed seat, got [%s]"
         (String.concat "; " (List.map Panel_types.show_panel_outcome other)));
    match !routes with
    | [ { Panel_types.seat = Panel_types.Panel_seat seat; answered_by = None; failed_attempts; _ } ]
      ->
      check string "the route names the seat" judge_lane seat;
      check
        (list string)
        "candidates are tried in lane order"
        [ judge_lane_first; official_client_runtime ]
        (List.map
           (fun (attempt : Panel_types.seat_attempt) -> attempt.attempt_runtime)
           failed_attempts)
    | other ->
      failf "expected one seat route, got [%s]"
        (String.concat "; " (List.map Panel_types.show_seat_route other)))
;;

(* A seat on a name no order has fails without an
   attempt, and says so in the typed reason rather than as a build error. *)
let test_unknown_route_fails_without_an_attempt () =
  with_classification_runtime (fun () ->
    let routes = ref [] in
    let outcomes =
      with_eio (fun ~sw ~net ->
        Masc.Panel_fanout.run
          ~base_dir:(Filename.get_temp_dir_name ())
          ~sw
          ~net
          ~groups:[ panel_group [ "nope.not-configured" ] ]
          ~prompt:"ping"
          ~on_seat_routes:(fun seat_routes -> routes := seat_routes)
          ())
    in
    (match outcomes with
     | [ Panel_types.Failed
            { reason = Panel_types.Unknown_route "nope.not-configured"
            ; usage
            ; _
            } ] ->
       check bool "an unattempted seat burnt nothing"
         true
         (Panel_types.equal_usage usage Panel_types.not_invoked)
     | other ->
       failf "expected one Unknown_route failure, got [%s]"
         (String.concat "; " (List.map Panel_types.show_panel_outcome other)));
    match !routes with
    | [ { Panel_types.route = "nope.not-configured"; answered_by = None; failed_attempts = []; _ } ]
      -> ()
    | other ->
      failf "expected one unattempted seat route, got [%s]"
        (String.concat "; " (List.map Panel_types.show_seat_route other)))
;;

(* The walk stops at the first answer and never calls a later candidate. *)
let test_walk_stops_at_the_first_answer () =
  let tried = ref [] in
  let attempt runtime =
    tried := runtime :: !tried;
    if String.equal runtime "b" then Ok "answer" else Error ("failed " ^ runtime)
  in
  (match Masc.Panel_seat.walk { Masc.Panel_seat.first = "a"; rest = [ "b"; "c" ] } ~attempt with
   | Masc.Panel_seat.Answered { answer; runtime; failed } ->
     check string "the answer is the answering candidate's" "answer" answer;
     check string "the answering candidate is named" "b" runtime;
     check (list (pair string string)) "earlier failures are kept" [ "a", "failed a" ] failed
   | Masc.Panel_seat.Exhausted _ -> fail "candidate b answers");
  check (list string) "a later candidate is never tried" [ "a"; "b" ] (List.rev !tried);
  match
    Masc.Panel_seat.walk
      { Masc.Panel_seat.first = "a"; rest = [ "b" ] }
      ~attempt:(fun runtime -> Error runtime)
  with
  | Masc.Panel_seat.Exhausted { last; failed } ->
    check string "the last failure is the last candidate's" "b" last;
    check (list (pair string string)) "every attempt is kept in order" [ "a", "a"; "b", "b" ] failed
  | Masc.Panel_seat.Answered _ -> fail "no candidate answers"
;;

let test_both_handles_present_has_no_complaint () =
  check
    (option string)
    "a resolvable context produces no failure detail"
    None
    (Masc.Official_client_oneshot.For_testing.missing_handle_detail
       ~env_present:true
       ~clock_present:true)
;;

(* A spent Claude Code window holds the account until the reset it states. A
   throttle holds only the candidate and states no wait. *)
let test_a_claude_throttle_is_not_a_spent_quota () =
  let standing = Masc.Official_client_oneshot.For_testing.claude_quota_standing in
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
    (match in_eio_context (fun () -> Masc.Official_client_oneshot.run_with_images
       ~caller:Masc.Official_client_oneshot.Unnamed ~images:[] ~base_dir ~runtime:selected ~system_prompt:"" ~prompt:"ping" ()) with
     | Error (Masc.Official_client_oneshot.Claude_failure
         (Runtime_claude_error.Quota_blocked { block = Runtime_claude_turn.Rate_throttled; _ })) -> ()
     | Error failure -> fail (Masc.Official_client_oneshot.failure_detail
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
      (match in_eio_context (fun () -> Masc.Official_client_oneshot.run_with_images
         ~caller:Masc.Official_client_oneshot.Unnamed ~images:[] ~base_dir ~runtime:selected
         ~system_prompt:"" ~prompt:"ping" ()) with
       | Error (Masc.Official_client_oneshot.Claude_failure
           (Runtime_claude_error.Turn_failed_with_observation
              { api_error_status; api_error_cause; _ })) ->
         check (option int) (label ^ " status") (Some expected_status) api_error_status;
         check bool (label ^ " cause") true (api_error_cause = Some expected_cause)
       | Error failure ->
         failf "%s: %s" label (Masc.Official_client_oneshot.failure_detail ~runtime_id:official_client_runtime failure)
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
  let module F = Masc.Official_client_oneshot in
  let module Refusal = Runtime_credential_refusal in
  let base_dir = Filename.temp_dir "signed-out-client-" "" |> Unix.realpath in
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_state = Eio_context.snapshot_state () in
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore snapshot;
    Eio_context.restore_state eio_state;
    Fs_compat.remove_tree base_dir) @@ fun () ->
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
    (agy_fixture ~agy_cli:"/usr/bin/true" ~oauth_source:(in_base "no-login.json") ());
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "the signed-out ACP fixture must initialize: %s" detail);
  check_noted ~runtime_id:agy_runtime ~signed_out:(function
    | F.Acp_failure Runtime_acp_error.Login_missing -> true
    | _ -> false)
;;

let test_official_client_usage_preserves_vendor_cache_conventions () =
  let module Usage = Masc.Official_client_oneshot.For_testing in
  let acp fields =
    Runtime_acp_usage.decode_payload ~channel:Runtime_acp_driver.Usage_over_acp
      ~span:Counts_per_prompt (`Assoc fields)
    |> Usage.acp_usage ~driver:Runtime_acp_driver.Antigravity in
  let absent = acp [] and zero = acp ["inputTokens",`Int 0; "outputTokens",`Int 0] in
  check (option int) "ACP no report" None absent.input_tokens;
  check (option int) "ACP observed zero" (Some 0) zero.input_tokens;
  check (option int) "both counts observed" (Some 1) zero.observed_attempts;
  let partial = acp ["inputTokens",`Int 12] in
  check (option int) "one axis is incomplete" (Some 0) partial.observed_attempts;
  check (option int) "reported axis is preserved" (Some 12) partial.input_tokens;
  check (option int) "unreported axis is absent" None partial.output_tokens;
  let claude = Usage.claude_usage
      { Runtime_claude_turn.input_tokens = 100; output_tokens = 7;
        cache_creation_input_tokens = 20; cache_read_input_tokens = 50;
        reported_cache_creation_input_tokens = Some 20;
        reported_cache_read_input_tokens = Some 50 } in
  check (option int) "Claude exclusive input adds both cache components" (Some 170) claude.Panel_types.input_tokens;
  check (option int) "Claude reported output unchanged" (Some 7) claude.output_tokens;
  let tokens = { Runtime_codex_turn.input_tokens = 100; cached_input_tokens = 50;
    cache_write_input_tokens = Some 20; output_tokens = 7; reasoning_output_tokens = 3; total_tokens = 107 } in
  let codex = Usage.codex_usage (Runtime_codex_turn.Thread_count
      {last = Request_usage tokens; thread_total = tokens; opening = None}) in
  check (option int) "Codex inclusive input does not double count cache" (Some 100) codex.Panel_types.input_tokens;
  check (option int) "Codex inclusive output does not double count reasoning" (Some 7) codex.output_tokens;
  check bool "replaced counter is not charged as an observed total" true
    (Panel_types.equal_usage Panel_types.unreported_usage
      (Usage.codex_usage Runtime_codex_turn.Thread_count_replaced))
;;

(* A stand-in ACP host that opens a session and runs [on_prompt] when its
   prompt arrives. It exits when the client closes its input. *)
let agy_script ~on_prompt = {|#!/usr/bin/env python3
import json
import sys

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
            "sessionId": "fixture-agy", "configOptions": []}})
    elif method == "session/prompt":
|} ^ on_prompt ^ {|
    else:
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
|}

(* One turn on the stand-in host, and how long it took. *)
let run_on_agy_host ~on_prompt ~timeout_s =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let base_dir = Filename.temp_dir "panel-agy-deadline" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      Fs_compat.remove_tree base_dir)
  @@ fun () ->
  let agy_cli = Filename.concat base_dir "agy" in
  let oauth_source = Filename.concat base_dir "oauth.json" in
  let config_path = Filename.concat base_dir "runtime.toml" in
  write_file ~path:oauth_source ~perm:0o600 (Masc_test_deps.antigravity_oauth_fixture "fixture");
  write_file ~path:agy_cli ~perm:0o700 (agy_script ~on_prompt);
  write_file ~path:config_path ~perm:0o600 (agy_fixture ~agy_cli ~oauth_source ());
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "bounded ACP fixture must initialize: %s" detail);
  let runtime =
    match Runtime.get_runtime_by_id agy_runtime with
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
             Masc.Official_client_oneshot.run_with_images
               ~caller:Masc.Official_client_oneshot.Unnamed
               ~images:[]
               ~base_dir
               ~runtime
               ~system_prompt:""
               ~timeout_s
               ~prompt:"Answer the fixture."
               ())))
  in
  result, Unix.gettimeofday () -. started
;;

(* A preset deadline bounds the whole ACP run, so a host that never answers
   ends in a timeout when it passes. *)
let test_silent_acp_host_ends_on_the_preset_deadline () =
  let result, elapsed = run_on_agy_host ~on_prompt:"        continue" ~timeout_s:0.2 in
  (match result with
   | Error failure ->
     (match
        Masc.Official_client_oneshot.panel_failure ~runtime_id:agy_runtime failure
      with
      | Panel_types.Timeout -> ()
      | _ ->
        failf "a silent ACP host must time out, got %s"
          (Masc.Official_client_oneshot.failure_detail ~runtime_id:agy_runtime failure))
   | Ok _ -> fail "a silent ACP host cannot answer");
  check bool "the preset deadline ended the run" true (elapsed < 30.0)
;;

(* Another account may take the turn over only while the refused host has begun
   nothing: a tool it started may already have drawn a paid picture. *)
let test_acp_refusal_tells_whether_the_host_had_begun () =
  let module F = Masc.Official_client_oneshot in
  let refuse =
    {|        send({"jsonrpc": "2.0", "id": req_id, "error": {"code": 429, "message": "fixture limit"}})|}
  in
  let draw =
    {|        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "fixture-agy", "update": {
                "sessionUpdate": "tool_call", "toolCallId": "draw", "title": "image_gen",
                "status": "in_progress"}}})
|}
  in
  List.iter
    (fun (label, on_prompt, nothing_done) ->
       match fst (run_on_agy_host ~on_prompt ~timeout_s:20.0) with
       | Error (F.Acp_failure (Runtime_acp_error.Rpc_error _) as failure) ->
         check bool label nothing_done
           (F.failure_effect failure = Tool_result.Proven_pre_effect)
       | Error failure ->
         failf "%s: %s" label (F.failure_detail ~runtime_id:agy_runtime failure)
       | Ok _ -> failf "%s: a refused prompt answered" label)
    [ "refused before anything", refuse, true; "refused while drawing", draw ^ refuse, false ]
;;

let effort_agy_script = {|#!/usr/bin/env python3
from pathlib import Path
import json
import sys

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
            "sessionId": "effort-agy",
            "models": {"currentModelId": "gemini-fixture",
                       "availableModels": [{"modelId": "gemini-fixture"}]},
            "configOptions": [{"id": "thought_level", "category": "thought_level",
                               "currentValue": "low",
                               "options": [{"value": "low"}, {"value": "medium"}]}]}})
    elif method == "session/set_config_option":
        Path(__file__).with_name("selected").write_text(msg["params"]["value"])
        send({"jsonrpc": "2.0", "id": req_id, "result": {"configOptions": []}})
    elif method == "session/prompt":
        send({"jsonrpc": "2.0", "method": "session/update", "params": {
            "sessionId": "effort-agy",
            "update": {"sessionUpdate": "agent_message_chunk",
                       "content": {"type": "text", "text": "answer"}}}})
        send({"jsonrpc": "2.0", "id": req_id, "result": {"stopReason": "end_turn"}})
    else:
        send({"jsonrpc": "2.0", "id": req_id, "result": {}})
|}

let test_acp_session_passes_nearest_supported_effort () =
  let snapshot = Runtime_config_commit.For_testing.snapshot () in
  let base_dir = Filename.temp_dir "panel-agy-effort" "" |> Unix.realpath in
  Fun.protect
    ~finally:(fun () ->
      Runtime_config_commit.For_testing.restore snapshot;
      Fs_compat.remove_tree base_dir)
  @@ fun () ->
  let agy_cli = Filename.concat base_dir "agy" in
  let oauth_source = Filename.concat base_dir "oauth.json" in
  let config_path = Filename.concat base_dir "runtime.toml" in
  write_file ~path:oauth_source ~perm:0o600 (Masc_test_deps.antigravity_oauth_fixture "fixture");
  write_file ~path:agy_cli ~perm:0o700 effort_agy_script;
  write_file ~path:config_path ~perm:0o600 (agy_fixture ~effort:"high" ~agy_cli ~oauth_source ());
  (match Runtime.init_default ~config_path with
   | Ok () -> ()
   | Error detail -> failf "effort ACP fixture must initialize: %s" detail);
  let runtime_id = agy_runtime ^ "-high" in
  let runtime =
    match Runtime.get_runtime_by_id runtime_id with
    | Some runtime -> runtime
    | None -> fail "the effort ACP runtime must resolve"
  in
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
             Masc.Official_client_oneshot.run_with_images
               ~caller:Masc.Official_client_oneshot.Operator
               ~images:[]
               ~base_dir
               ~runtime
               ~system_prompt:""
               ~timeout_s:20.0
               ~prompt:"Answer the fixture."
               ())))
  in
  (match result with
   | Ok _ -> ()
   | Error failure ->
     failf "ordinary ACP session with effort must succeed, got %s"
       (Masc.Official_client_oneshot.failure_detail ~runtime_id failure));
  check string "Panel forwards nearest supported effort to the ACP host" "medium"
    (In_channel.with_open_bin (Filename.concat base_dir "selected") In_channel.input_all)
;;

(* Panel takes an ACP host's tool list and its permission policy from one
   function. The image test in test_runtime_acp_client starts its host with
   [Image_generation] given directly, so only this pins what the panel picks. It
   does not pin that run_with_images passes both values on: that needs a
   panel run against a stand-in Grok host. *)
let test_acp_host_by_grant_and_driver () =
  let module F = Masc.Official_client_oneshot in
  let use_name = function
    | Runtime_grok_home.Keeper_turn _ -> "keeper turn"
    | Runtime_grok_home.Image_generation -> "image generation"
    | Runtime_grok_home.Answer_only -> "answer only"
  in
  let policy_name = function
    | Runtime_acp_permission.Allow_all -> "allow all"
    | Runtime_acp_permission.Allow_masc_mcp_only _ -> "masc mcp only"
    | Runtime_acp_permission.Allow_read_and_masc_mcp _ -> "read and masc mcp"
    | Runtime_acp_permission.Allow_host_image_generation -> "host image generation"
    | Runtime_acp_permission.Deny_all -> "deny all"
  in
  let seen ~driver grant =
    let host = F.acp_host ~driver grant in
    use_name host.F.grok_host_use, policy_name host.F.permission_policy
  in
  List.iter
    (fun driver ->
       let label = Runtime_acp_driver.driver_to_string driver in
       check (pair string string)
         (label ^ ": no host tool refuses every call")
         ("answer only", "deny all")
         (seen ~driver F.No_host_tool);
       check (pair string string)
         (label ^ ": an image run gets the image tool only on Grok Build")
         (match driver with
          | Runtime_acp_driver.Grok_build -> "image generation", "host image generation"
          | Runtime_acp_driver.(Antigravity | Kimi_code | Mistral_vibe | Muse_code) ->
            "answer only", "deny all")
         (seen ~driver F.Host_image_generation))
    Runtime_acp_driver.all_drivers;
  let host = F.acp_host ~driver:Runtime_acp_driver.Grok_build F.Host_image_generation in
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
         (Runtime_acp_permission.should_allow_tool_call
            ~policy:host.F.permission_policy
            (Runtime_acp_protocol.Native_tool
               { name = Some name; kind = Some Runtime_acp_protocol.Tool_other; read_paths = None })))
    offered
;;

let () =
  run
    "official-client one-shot"
    [ ( "Claude native effort authority",
        List.map (fun (name, requested, expected_effort, expected_thinking) ->
          test_case name `Quick
            (test_claude_panel_effort_ignores_http_catalog requested expected_effort expected_thinking))
          ["panel omission keeps native defaults", None, None, None;
           "panel explicit none disables native thinking", Some Llm_provider.Reasoning_effort.None_, None, Some "disabled";
           "panel low ignores a colliding HTTP ladder", Some Low, Some "low", None;
           "panel medium ignores a colliding HTTP ladder", Some Medium, Some "medium", None;
           "panel high ignores a colliding HTTP ladder", Some High, Some "high", None;
           "panel xhigh ignores a colliding HTTP ladder", Some XHigh, Some "xhigh", None;
           "panel max ignores a colliding HTTP ladder", Some Max, Some "max", None])
    ; ( "panelist routing"
      , [ test_case "vendor token usage conventions" `Quick
            test_official_client_usage_preserves_vendor_cache_conventions
        ; test_case "a Claude turn saves no resumable session" `Quick
            test_claude_turns_save_no_session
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
            "ordinary sessions keep the host's nearest supported effort"
            `Quick
            test_acp_session_passes_nearest_supported_effort
        ; test_case
            "silent ACP host ends on the preset deadline"
            `Quick
            test_silent_acp_host_ends_on_the_preset_deadline
        ; test_case
            "a refusal tells whether the host had begun"
            `Quick
            test_acp_refusal_tells_whether_the_host_had_begun
        ] )
    ]
;;
