open Alcotest

type client = Claude | Codex

let client_name = function
  | Claude -> "Claude" | Codex -> "Codex"

let client_mode = function
  | Claude -> "claude" | Codex -> "codex"

let client_protocol = function
  | Claude -> "claude-code" | Codex -> "codex-app-server"

let client_service = function
  | Claude -> "claude-code" | Codex -> "codex"

let write_file ~path ~perm contents =
  let channel = open_out_gen [Open_creat; Open_trunc; Open_wronly] perm path in
  Fun.protect ~finally:(fun () -> close_out channel)
    (fun () -> output_string channel contents)
;;

let shell_quote text =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' text) ^ "'"
;;

(* Each controlled host completes admission, receives the model input and
   pauses for the seconds its wrapper names before it answers. A preset
   deadline shorter than the call cancels it; without one the call waits for
   the answer. *)
let host_script = {|import json, sys, time
MODE = sys.argv[1]
PAUSE_S = float(sys.argv[2])
ARGS = sys.argv[3:]
ANSWER = "PANEL_SELECTED_TIMEOUT"

def send(frame):
    print(json.dumps(frame), flush=True)

def read():
    line = sys.stdin.readline()
    assert line, "missing client frame"
    return json.loads(line)

def pause_after_input():
    time.sleep(PAUSE_S)

if MODE == "claude":
    if "auth" in ARGS and "status" in ARGS:
        send({"loggedIn": True, "authMethod": "claude.ai", "apiProvider": "firstParty", "subscriptionType": "max"})
        sys.exit(0)
    session = next(arg.split("=", 1)[1] for arg in ARGS if arg.startswith("--session-id="))
    model = ARGS[ARGS.index("--model") + 1]
    request = read()
    assert request["type"] == "control_request" and request["request"]["subtype"] == "initialize"
    send({"type": "control_response", "response": {"subtype": "success", "request_id": request["request_id"], "response": {}}})
    assert read()["type"] == "user"
    send({"type": "system", "subtype": "init", "session_id": session})
    pause_after_input()
    send({"type": "assistant", "parent_tool_use_id": None, "session_id": session, "uuid": "timeout-assistant", "message": {
        "role": "assistant", "model": model, "content": [{"type": "text", "text": ANSWER}]}})
    send({"type": "result", "subtype": "success", "is_error": False, "session_id": session,
        "uuid": "timeout-result", "result": ANSWER, "api_error_status": None})
elif MODE == "codex":
    for line in sys.stdin:
        request = json.loads(line)
        if "id" not in request:
            continue
        method = request["method"]
        if method == "initialize":
            result = {"userAgent": "timeout-fixture"}
        elif method == "account/read":
            result = {"account": {"type": "chatgpt", "planType": "pro"}, "requiresOpenaiAuth": True}
        elif method == "model/list":
            result = {"data": [{"id": "timeout-fixture", "model": "timeout-fixture", "displayName": "Timeout fixture",
                "isDefault": True, "supportedReasoningEfforts": [{"reasoningEffort": "low", "description": "Low"}],
                "defaultReasoningEffort": "low"}], "nextCursor": None}
        elif method == "thread/start":
            result = {"thread": {"id": "thread-1"}, "model": "timeout-fixture"}
        elif method == "turn/start":
            result = {"turn": {"id": "turn-1"}}
        else:
            raise AssertionError(method)
        send({"id": request["id"], "result": result})
        if method == "turn/start":
            pause_after_input()
            item = {"type": "agentMessage", "id": "message-1", "text": ANSWER, "phase": "final_answer"}
            send({"method": "item/completed", "params": {"threadId": "thread-1", "turnId": "turn-1", "item": item}})
            send({"method": "turn/completed", "params": {"threadId": "thread-1", "turn": {
                "id": "turn-1", "items": [item], "status": "completed"}}})
            break
else:
    raise AssertionError(MODE)
for line in sys.stdin:
    pass
|}
;;

let runtime_fixture ~client ~cli_path ~account_home =
  let credential = match client with
    | Claude | Codex -> Printf.sprintf "account-home = %S" account_home in
  let service = client_service client in
  Printf.sprintf {|
[runtime]
default = "main"
[providers.native]
protocol = %S
command = %S
%s
[runtime.orders.main]
steps = [{ service = %S, model = "timeout-fixture" }]
[runtime.services.%s.models.timeout-fixture]
max-context = 200000
|} (client_protocol client) cli_path credential service service
;;

let in_eio_context f =
  Eio_main.run (fun env ->
    Eio_context.set_env env;
    Eio.Switch.run (fun sw -> Eio_context.with_test_env
      ~net:(Eio.Stdenv.net env) ~clock:(Eio.Stdenv.clock env)
      ~mono_clock:(Eio.Stdenv.mono_clock env) ~sw f))
;;

(* A deadline that fires after the host took the input is a failure of the
   turn, not of admission: Claude reports [Claude_failure], and Codex sets the
   [turn/start] dispatch fence. *)
let check_cancelled_after_input ~client failure =
  match client, failure with
  | Claude, Masc.Official_client_oneshot.Claude_failure (Runtime_claude_error.Timeout _) -> ()
  | Codex, Masc.Official_client_oneshot.Codex_failure
      (Runtime_codex_error.Timeout
         { Runtime_timeout_payload.turn_accepted = Some true; _ }) -> ()
  | (Claude | Codex), _ ->
    fail ("the deadline must cancel the call after the input: "
          ^ Masc.Official_client_oneshot.failure_detail ~runtime_id:"native.timeout-fixture" failure)
;;

let test_preset_deadline ~client ~pause_s ~override_s ~expect_timeout () =
  let root = Filename.temp_dir "panel-preset-deadline-" "" |> Unix.realpath in
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  let eio_snapshot = Eio_context.snapshot_state () in
  Masc_test_deps.with_workspace root @@ fun () ->
  Fun.protect ~finally:(fun () ->
    Runtime_config_commit.For_testing.restore runtime_snapshot;
    Eio_context.restore_state eio_snapshot;
    Fs_compat.remove_tree root) @@ fun () ->
  let host = Filename.concat root "host.py" in
  let cli_path = Filename.concat root "native-fixture" in
  let account_home = Filename.concat root "selected-account" in
  let config_path = Filename.concat root "runtime.toml" in
  Fs_compat.mkdir_p account_home;
  write_file ~path:host ~perm:0o600 host_script;
  write_file ~path:cli_path ~perm:0o700 (Printf.sprintf
    "#!/bin/sh\nexec python3 %s %s %s \"$@\"\n" (shell_quote host)
    (shell_quote (client_mode client)) (shell_quote (Printf.sprintf "%.1f" pause_s)));
  write_file ~path:config_path ~perm:0o600 (runtime_fixture ~client ~cli_path ~account_home);
  (match Runtime.init_default ~config_path with
   | Ok () -> () | Error detail -> failf "native fixture must initialize: %s" detail);
  let selected : Runtime_instance.t = match Runtime.get_runtime_by_id "native.timeout-fixture" with
    | Some runtime -> runtime | None -> fail "selected native runtime must exist" in
  let result = in_eio_context (fun () -> Masc.Official_client_oneshot.run_with_images
    ~caller:Masc.Official_client_oneshot.Unnamed ~images:[] ~base_dir:root ~runtime:selected ~system_prompt:""
    ?timeout_s:override_s ~prompt:"Return the fixture marker." ()) in
  (match result with
   | Error failure when expect_timeout ->
     (match Masc.Official_client_oneshot.panel_failure ~runtime_id:"native.timeout-fixture" failure with
      | Panel_types.Timeout -> check_cancelled_after_input ~client failure
      | _ -> fail (Masc.Official_client_oneshot.failure_detail ~runtime_id:"native.timeout-fixture" failure))
   | Ok response when not expect_timeout ->
     check string "native terminal marker" "PANEL_SELECTED_TIMEOUT" response.text
   | Ok _ -> fail "a preset deadline shorter than the call did not cancel it"
   | Error failure -> fail (Masc.Official_client_oneshot.failure_detail ~runtime_id:"native.timeout-fixture" failure))
;;

(* The short deadline sits above two child starts and below the host's
   pause after the input, so it fires while the turn runs. The long deadline
   sits far above the whole call, so only a missing answer could end it. *)
let cases client =
  List.map (fun (name, pause_s, override_s, expect_timeout) ->
    test_case (client_name client ^ " " ^ name) `Quick
      (test_preset_deadline ~client ~pause_s ~override_s ~expect_timeout))
    ["a short preset deadline cancels the running turn", 6.0, Some 3.0, true;
     "a long preset deadline lets the answer through", 0.4, Some 30.0, false;
     "no preset deadline waits for the answer", 0.4, None, false]
;;

let () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  Masc.Prompt_defaults.init ();
  run "Panel preset deadline"
    ["preset deadline", List.concat_map cases [Claude; Codex]]
;;
