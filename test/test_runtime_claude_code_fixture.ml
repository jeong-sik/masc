open Alcotest

let shell_quote value =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' value) ^ "'"
;;

let auth_subscription =
  {|{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"team","apiProvider":"firstParty"}|}
;;

let assistant =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-fixture-1","message":{"role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"MASC_CLAUDE_OK"}]}}|}
;;

let empty_assistant =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-empty-1","message":{"role":"assistant","model":"claude-fixture","content":[]}}|}
;;

let native_tool_assistant =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-native-1","message":{"role":"assistant","model":"claude-fixture","content":[{"type":"tool_use","id":"native-call-1","name":"Read","input":{"file_path":"/tmp/fixture"}}]}}|}
;;

let native_tool_result =
  {|{"type":"user","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"user-native-1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"native-call-1","content":"fixture"}]}}|}
;;

(* Claude 2.1.292 forwards child tool envelopes with their own model/usage,
   even with forwardSubagentText disabled. No child text is needed here. *)
let parent_tool_assistant =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"parent-assistant","message":{"id":"parent-message","role":"assistant","model":"claude-fixture","content":[{"type":"tool_use","id":"parent-agent","name":"Agent","input":{}}],"usage":{"input_tokens":200,"output_tokens":1,"cache_read_input_tokens":5}}}|}
;;

let child_tool_assistant =
  {|{"type":"assistant","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"child-assistant","message":{"id":"child-message","role":"assistant","model":"child-model","content":[{"type":"tool_use","id":"child-read","name":"Read","input":{}}],"usage":{"input_tokens":900,"output_tokens":1,"cache_read_input_tokens":90}}}|}
;;

let child_tool_result =
  {|{"type":"user","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"child-result","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"child-read","is_error":false,"content":"child tool output"}]}}|}
;;

(* A valid complete Child_response carries provider-exposed body separately
   from root content. This is an accepted-frame authority fixture, not proof
   that the CLI's default forwardSubagentText setting emits child body. *)
let child_body_assistant =
  {|{"type":"assistant","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"child-body","message":{"id":"child-body-message","role":"assistant","model":"child-model","content":[{"type":"redacted_thinking","data":"DO_NOT_EXPOSE_CHILD_REDACTION"},{"type":"text","text":"CHILD_ONLY"},{"type":"thinking","thinking":"CHILD_REASONING"},{"type":"tool_use","id":"child-read","name":"Read","input":{}},{"type":"text","text":""}],"usage":{"input_tokens":900,"output_tokens":1,"cache_read_input_tokens":90}}}|}
;;

let tool_progress =
  {|{"type":"tool_progress","session_id":"__SESSION__","uuid":"tool-progress-1","parent_tool_use_id":"native-call-1","tool_use_id":"opaque-progress-id","tool_name":"Bash","elapsed_time_seconds":240}|}
;;

let result =
  {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-fixture-1","result":"MASC_CLAUDE_OK","api_error_status":null}|}
;;

let result_with_usage =
  {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"turn-usage-1","result":"MASC_CLAUDE_OK","api_error_status":null,"usage":{"input_tokens":123456,"output_tokens":789,"cache_read_input_tokens":42}}|}
;;

(* Three assistant frames of one turn. The first two share a message id,
   the shape parallel tool calls produce, so their usage must count once. *)
let assistant_with_usage_a =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-usage-a1","message":{"id":"msg-usage-a","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"first"}],"usage":{"input_tokens":100,"output_tokens":10}}}|}
;;

let assistant_with_usage_b =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-usage-b1","message":{"id":"msg-usage-b","role":"assistant","model":"claude-fixture","content":[{"type":"text","text":"second"}],"usage":{"input_tokens":200,"output_tokens":20,"cache_read_input_tokens":5}}}|}
;;

type fixture_step =
  | Emit of string
  | Emit_and_read of string
  | Emit_and_expect_request_id of string * string
  | Expect_answer_to of string
    (* Read one line of stdin: the control response to that request id. *)
  | Emit_after_closing_input of string
  | Exit
  | Bind_input_uuid
  | Expect_user_message_contains of string
    (* Assert against the user message the CLI actually received on stdin. The
       fixture exits 97 when the needle is absent, so a turn that loses a block
       between the caller and the wire fails the test instead of passing on a
       reply the fixture would have emitted anyway. *)
  | Pause of float
  | Leave_pipe_holder of float

    (* Start a background child that inherits stdout and stderr and outlives
       the CLI, the shape an orphaned MCP server leaves behind. *)

let fixture_script
      ?(auth_json = auth_subscription)
      ?(before_initialize_response = [])
      ?(close_before_user = false)
      steps
  =
  let path = Filename.temp_file "masc-claude-code-" ".sh" in
  let output = open_out_bin path in
  let write_step = function
    | Emit line -> output_string output ("emit " ^ shell_quote line ^ "\n")
    | Emit_and_read line ->
      output_string output ("emit " ^ shell_quote line ^ "\n");
      output_string output "IFS= read -r ignored_response\n"
    | Emit_and_expect_request_id (line, request_id) ->
      output_string output ("emit " ^ shell_quote line ^ "\n");
      output_string output "IFS= read -r control_response\n";
      output_string output
        (Printf.sprintf
           "printf '%%s' \"$control_response\" | grep -F '\"request_id\":\"%s\"' >/dev/null || exit 96\n"
           request_id)
    | Expect_answer_to request_id ->
      output_string output "IFS= read -r control_response\n";
      output_string output
        (Printf.sprintf
           "printf '%%s' \"$control_response\" | grep -F '\"request_id\":\"%s\"' >/dev/null || exit 96\n"
           request_id)
    | Exit -> output_string output "exit 0\n"
    | Emit_after_closing_input line ->
      output_string output "exec 0<&-\n";
      output_string output ("emit " ^ shell_quote line ^ "\n")
    | Bind_input_uuid ->
      (* Parse the actual serialized outer envelope. No prompt echo or
         fixture-generated replacement UUID can satisfy this assertion. *)
      let validate =
        "import json,sys,uuid; x=json.load(sys.stdin); u=x['uuid']; "
        ^ "assert isinstance(u,str) and str(uuid.UUID(u))==u and uuid.UUID(u).version==7; "
        ^ "assert x['type']=='user' and x['parent_tool_use_id'] is None; "
        ^ "assert x['message']['role']=='user' and isinstance(x['message']['content'],list); print(u)" in
      output_string output
        ("input_uuid=$(printf '%s' \"$user_message\" | python3 -c " ^ shell_quote validate ^ ")\n")
    | Expect_user_message_contains needle ->
      output_string output
        (Printf.sprintf
           "printf '%%s' \"$user_message\" | grep -F %s >/dev/null || exit 97\n"
           (shell_quote needle))
    | Pause seconds ->
      output_string output (Printf.sprintf "sleep %.3f\n" seconds)
    | Leave_pipe_holder seconds ->
      output_string output (Printf.sprintf "sleep %.3f &\n" seconds)
  in
  output_string output "#!/bin/sh\n";
  output_string output "set -eu\n";
  List.iter
    (fun name ->
       output_string output
         (Printf.sprintf "[ \"${%s+x}\" != x ] || exit 90\n" name))
    [ "ANTHROPIC_API_URL"; "MASC_CLAUDE_SECRET_CANARY" ];
  output_string output "[ -n \"${HOME-}\" ] || exit 91\n";
  output_string output "[ -n \"${USER-}\" ] || exit 97\n";
  output_string output
    "[ \"${CLAUDE_CODE_ENTRYPOINT-}\" = masc ] || exit 92\n";
  output_string output
    "[ \"${CLAUDE_AGENT_SDK_VERSION-}\" = masc-ocaml ] || exit 93\n";
  (* A Keeper session must not load the auto-memory index of the directory
     it runs in (the operator's). *)
  output_string output
    "[ \"${CLAUDE_CODE_DISABLE_AUTO_MEMORY-}\" = 1 ] || exit 98\n";
  output_string output "if [ \"${2-}\" = auth ]; then\n";
  output_string output
    ("  printf '%s\\n' " ^ shell_quote auth_json ^ "\n");
  output_string output (if (try Yojson.Safe.Util.member "loggedIn" (Yojson.Safe.from_string auth_json) = `Bool false with _ -> false) then "  exit 1\n" else "  exit 0\n");
  output_string output "fi\n";
  output_string output "session=''\n";
  output_string output "for arg in \"$@\"; do\n";
  output_string output "  case \"$arg\" in\n";
  output_string output "    --session-id=*) session=${arg#--session-id=} ;;\n";
  output_string output "    --resume=*) session=${arg#--resume=} ;;\n";
  output_string output "  esac\n";
  output_string output "done\n";
  output_string output "[ -n \"$session\" ] || exit 94\n";
  output_string output "emit() { printf '%s\\n' \"$1\" | sed \"s/__SESSION__/$session/g; s/__INPUT_UUID__/${input_uuid-}/g\"; }\n";
  output_string output "IFS= read -r initialize\n";
  output_string output
    "request_id=$(printf '%s' \"$initialize\" | sed -n 's/.*\"request_id\":\"\\([^\"]*\\)\".*/\\1/p')\n";
  output_string output "[ -n \"$request_id\" ] || exit 95\n";
  List.iter write_step before_initialize_response;
  if close_before_user then output_string output "exec 0<&-\n";
  output_string output
    "printf '{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"%s\",\"response\":{}}}\\n' \"$request_id\"\n";
  if close_before_user then output_string output "exit 62\n";
  output_string output "IFS= read -r user_message\n";
  List.iter write_step steps;
  output_string output "while IFS= read -r ignored; do :; done\n";
  close_out output;
  Unix.chmod path 0o700;
  path
;;

let with_fixture ?auth_json ?before_initialize_response ?close_before_user steps f =
  let path = fixture_script ?auth_json ?before_initialize_response ?close_before_user steps in
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () -> f path)
;;

(* Two kinds of deadline live in this suite and they want opposite things.

   A deadline a test asserts *fires* wants to be short: the fixture pauses
   past it on purpose and the timeout is the result. 0.05 s is right there.

   A deadline a test needs to *not* fire has to cover starting the fixture as
   well as the pause it is compared against. Spawning the shell alone measured
   p50 12 ms with a 409 ms tail under load on this repo's machine, so 0.05 s
   expired before the script reached its first [read] and the case failed
   about half the time -- which is not what any of these are asserting.

   Growing the pauses alongside was tried and made it worse: the suite got
   slower, which lengthened the very spawn tail being worked around, and the
   failure moved to whichever neighbour happened to be unlucky. So the pauses
   stay as they are and only the windows that must survive a process start
   carry this name.

   The default stays 2 s. Raising it was tried and inverted the suite: the
   default also feeds the cases that assert a deadline *does* fire, and a
   5 s default swallowed the 0.2 s pause those wait through, so
   [test_initialize_is_bounded_by_admission] failed 12 times out of 12. The
   two kinds cannot share one number. *)
let window_outlasting_process_start_s = 5.0

(* The account a fixture CLI starts on: the declared home, or the home of the
   process environment when none is declared, authorized for an operator
   call. *)
let fixture_account ?account_home () =
  match
    Runtime_official_account.capture ~client:Runtime_official_account.Claude_code
      ~declaration:account_home
  with
  | Ok captured -> Masc_test_deps.authorized_account (Runtime_account_access.seal captured)
  | Error detail -> failwith detail
;;

let run_fixture ?(dynamic_tools = []) ?session_mode
    ?(native = Runtime_native_tools.claude_code_default)
    ?account_home ?(git_author_environment = [])
    ?(admission_timeout_s = 2.0) ?on_session_ready_delay_s
    ?on_turn_started_delay_s ?on_stream_event ?on_input_observation ?on_prompt_sent ?on_spawned
    ?authorize_input ?on_terminal_received
    ?(worker_pool = false)
    ?(prompt = "Return the fixture marker") ?(images = []) path =
  Eio_main.run (fun env ->
    Eio.Switch.run @@ fun sw ->
    if worker_pool
    then
      Domain_pool_ref.set
        (Domain_pool.create ~sw ~domain_count:1 (Eio.Stdenv.domain_mgr env));
    Fun.protect ~finally:Domain_pool_ref.clear_for_tests @@ fun () ->
    let clock = Eio.Stdenv.clock env in
    let config =
      { (Runtime_claude_command.default_config ~cwd:"/tmp") with
        cli_path = path
      ; native
      ; admission_timeout_s
      ; git_author_environment
      }
    in
    let on_session_ready =
      Option.map
        (fun delay_s ~session_id:_ ->
           Eio.Time.sleep clock delay_s;
           Ok ())
        on_session_ready_delay_s
    in
    let on_turn_started =
      Option.map
        (fun delay_s ~session_id:_ ~turn_id:_ ->
           Eio.Time.sleep clock delay_s;
           Ok ())
        on_turn_started_delay_s
    in
    Runtime_claude_code.run_turn
      ~mgr:(Eio.Stdenv.process_mgr env)
      ~clock
      ~cwd:Eio.Path.(Eio.Stdenv.fs env / "/tmp")
      ~dynamic_tools
      ?session_mode
      ?on_session_ready
      ?authorize_input
      ?on_turn_started
      ?on_terminal_received
      ?on_stream_event
      ?on_input_observation
      ?on_prompt_sent
      ?on_spawned
      ~account:(fixture_account ?account_home ())
      config
      ~prompt
      ~images)
;;

let prompt_too_long_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-400-1","result":"Prompt is too long · the request is ~250000 tokens (limit 200000)","api_error_status":400,"terminal_reason":"prompt_too_long"}|}
;;

let mcp_initialize =
  {|{"type":"control_request","request_id":"mcp-init-1","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"claude-code-fixture","version":"1"}}}}}|}
;;

let mcp_list =
  {|{"type":"control_request","request_id":"mcp-list-1","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}}}|}
;;

(* MASC answers this control request like any other. A script that leaves the
   answer unread reads one answer behind from then on, and ends its turn
   without waiting for the tool result. *)
let mcp_initialized_notification =
  {|{"type":"control_request","request_id":"mcp-notify-1","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}}}|}
;;

let mcp_call =
  {|{"type":"control_request","request_id":"mcp-call-1","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":"call-1","method":"tools/call","params":{"name":"masc_probe","arguments":{"marker":"from-claude"}}}}}|}
;;

let probe_tool call_count : Runtime_claude_turn.dynamic_tool =
  { name = "masc_probe"
  ; description = "Return a fixture marker"
  ; input_schema = `Assoc [ "type", `String "object" ]
  ; loading = Runtime_official_client_tool.On_demand
  ; result_bound = Runtime_official_client_tool.Unbounded
  ; execution_mode = (fun _ -> Agent_core.Tool_contract.Serial)
  ; call_effect = Agent_core.Tool.(Always Effect_possible)
    ; call =
      (fun ~call_id:_ _ ->
        incr call_count;
        { success = true; content = "MASC_TOOL_RESULT"; content_blocks = None; abort_turn = None; on_response_sent = None })
  }
;;

(* Claude Code 2.1.318 withdraws a control request it stopped waiting for with
   a top-level `control_cancel_request` naming that request's id. The fixture
   reads each answer before it emits the withdrawal, the order MASC sees when
   the client gives up while a tool call is still running. The turn must end
   with its own result frame in both phases, and the withdrawn call must not
   run again. *)
let control_cancel_request request_id =
  Printf.sprintf {|{"type":"control_cancel_request","request_id":"%s"}|} request_id
;;

let task_wire ?(task_id="task-one") ?(run_id=Some "alpha")
    ?(call_id=Some "parent-agent") ?(session="__SESSION__") ~uuid subtype payload =
  Yojson.Safe.to_string (`Assoc (["type",`String "system";"subtype",`String subtype;
    "session_id",`String session;"uuid",`String uuid;"task_id",`String task_id]
    @ Option.to_list (Option.map (fun id -> "run_id",`String id) run_id)
    @ (if subtype="task_updated" then [] else
        Option.to_list (Option.map (fun id -> "tool_use_id",`String id) call_id))
    @ payload))
;;

let task_start_payload = ["description",`String "not root speech";
  "task_type",`String "local_agent";"spawn_depth",`Int 1;
  "subagent_type",`String "Explore";"is_backgrounded",`Bool true;
  "prompt",`String "private child prompt"]
;;

let task_progress_payload count = ["description",`String "child activity";
  "usage",`Assoc ["total_tokens",count;"tool_uses",`Float 2.;"duration_ms",`Int 17];
  "last_tool_name",`String "Read";"summary",`String "not root Thinking"]
;;

let task_terminal_payload status = ["status",`String status;
  "summary",`String "not root answer";"output_file",`String "/private/child-output"]
;;

let replace_wire_field key value frame = match Yojson.Safe.from_string frame with
  | `Assoc fields -> Yojson.Safe.to_string (`Assoc ((key,value)::List.remove_assoc key fields))
  | _ -> fail "object fixture expected"
;;

let agent_launch_result call_id = replace_wire_field "message"
  (`Assoc ["role",`String "user";"content",`List [`Assoc ["type",`String "tool_result";
    "tool_use_id",`String call_id;"content",`String "background launch";"is_error",`Bool false]]])
  native_tool_result
;;

let task_observations events = List.filter_map (function
  | Runtime_claude_stream_event.Native_task_observed observation -> Some observation | _ -> None) events
;;
