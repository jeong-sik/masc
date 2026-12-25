open Alcotest
open Masc

let require_ok to_string = function
  | Ok value -> value
  | Error error -> fail (to_string error)

let shell_quote value =
  "'" ^ String.concat "'\"'\"'" (String.split_on_char '\'' value) ^ "'"
;;

let auth_subscription =
  {|{"loggedIn":true,"authMethod":"claude.ai","subscriptionType":"team","apiProvider":"firstParty"}|}
;;

let assistant ~turn_id text =
  Printf.sprintf
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-%s","message":{"role":"assistant","model":"claude-fixture","content":[{"type":"text","text":%S}]}}|}
    turn_id
    text
;;

let result ~turn_id text =
  Printf.sprintf
    {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":%S,"result":%S,"api_error_status":null}|}
    turn_id
    text
;;

let rate_limit_rejected =
  {|{"type":"rate_limit_event","session_id":"__SESSION__","uuid":"limit-1","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","resetsAt":1786356000,"overageStatus":"rejected","overageDisabledReason":"org_level_disabled_until"}}|}
;;

let quota_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-quota-1","result":"not inspected","api_error_status":429,"terminal_reason":"api_error"}|}
;;

(* CLI 2.1.278 refuses to send when its count reaches the window minus 3000:
   it emits a synthetic API-error assistant message and ends the loop with
   [terminal_reason = "blocking_limit"] and no API status. Seen live on
   2026-09-19 as "terminal subtype=success api_status=unknown
   reason=blocking_limit: Prompt is too long". *)
let blocking_limit_diagnostic =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-blocking-limit-1","is_api_error_message":true,"message":{"role":"assistant","model":"<synthetic>","content":[{"type":"text","text":"Prompt is too long"}]}}|}
;;

let blocking_limit_result =
  {|{"type":"result","subtype":"success","is_error":true,"session_id":"__SESSION__","uuid":"turn-blocking-limit-1","result":"Prompt is too long","terminal_reason":"blocking_limit"}|}
;;

let mcp_initialize =
  {|{"type":"control_request","request_id":"mcp-init-1","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":"2025-11-25","capabilities":{},"clientInfo":{"name":"claude-code-fixture","version":"1"}}}}}|}
;;

(* MASC answers this control request like any other. A script that leaves the
   answer unread reads one answer behind from then on, and ends its turn
   without waiting for the tool result. *)
let mcp_initialized_notification =
  {|{"type":"control_request","request_id":"mcp-notify-1","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","method":"notifications/initialized","params":{}}}}|}
;;

let mcp_list =
  {|{"type":"control_request","request_id":"mcp-list-1","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":2,"method":"tools/list","params":{}}}}|}
;;

let mcp_call_with_id id =
  Printf.sprintf
    {|{"type":"control_request","request_id":"mcp-call-%s","request":{"subtype":"mcp_message","server_name":"masc","message":{"jsonrpc":"2.0","id":"call-%s","method":"tools/call","params":{"name":"masc_probe","arguments":{"marker":"from-claude"}}}}}|}
    id
    id
;;

let mcp_call = mcp_call_with_id "1"

let native_tool_call_block ~turn_id ~call_id ~tool_name =
  Printf.sprintf
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-%s","message":{"role":"assistant","model":"claude-fixture","content":[{"type":"tool_use","id":"%s","name":"%s"}]}}|}
    turn_id
    call_id
    tool_name
;;

let native_tool_result ~call_id ~content =
  Printf.sprintf
    {|{"type":"user","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"user-native-result-1","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"%s","content":%S}]}}|}
    call_id
    content
;;

let parent_tool_assistant =
  {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"parent-assistant","message":{"id":"parent-message","role":"assistant","model":"claude-fixture","content":[{"type":"tool_use","id":"parent-agent","name":"Agent","input":{}}],"usage":{"input_tokens":200,"output_tokens":1,"cache_read_input_tokens":5}}}|}
;;

let child_tool_assistant =
  {|{"type":"assistant","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"child-assistant","message":{"id":"child-message","role":"assistant","model":"child-model","content":[{"type":"tool_use","id":"child-read","name":"Read","input":{}}],"usage":{"input_tokens":900,"output_tokens":1,"cache_read_input_tokens":90}}}|}
;;

let child_tool_result =
  {|{"type":"user","parent_tool_use_id":"parent-agent","session_id":"__SESSION__","uuid":"child-result","message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"child-read","is_error":false,"content":"child tool output"}]}}|}
;;

type fixture_step =
  | Emit of string
  | Emit_with_input of string
  | Emit_and_read of string
  | Close_transport
  | Pause of float

let fixture_script ?system_marker ?prompt_marker ?argv_marker ?cwd_marker ?(remove_after_auth = false)
    ?(exit_before_turn_admitted = false) ?(block_user_write = false)
    ?(before_initialize_response = [])
    ?(auth_body = auth_subscription) ?(auth_exit = 0) ?auth_stderr ?auth_first_body
    lines =
  let path = Filename.temp_file "masc-keeper-claude-code-" ".sh" in
  let output = open_out_bin path in
  output_string output "#!/bin/sh\n";
  output_string output "set -eu\n";
  (* The client puts its flags ahead of the subcommand, so the probe arrives
     as `--setting-sources=<layers> auth status --json`. Matching the
     subcommand pair anywhere in argv keeps this fixture answering the probe
     when a flag is added or moved; pinning a position sends the probe into
     the turn body instead, which answers it with turn output and reports
     nothing. *)
  output_string output "case \" $* \" in *\" auth status \"*)\n";
  Option.iter (fun first ->
    output_string output
      ("  marker=\"$0.auth-first\"\n  if [ ! -e \"$marker\" ]; then\n    : > \"$marker\"\n    printf '%s\\n' "
       ^ shell_quote first ^ "\n    exit 0\n  fi\n")) auth_first_body;
  output_string output ("  printf '%s\\n' " ^ shell_quote auth_body ^ "\n");
  Option.iter (fun text ->
    output_string output ("  printf '%s\\n' " ^ shell_quote text ^ " >&2\n")) auth_stderr;
  if remove_after_auth
  then output_string output "  rm -- \"$0\"\n";
  output_string output (Printf.sprintf "  exit %d\n" auth_exit);
  output_string output "  ;;\nesac\n";
  Option.iter (fun marker ->
    output_string output ("previous_arg=''\nfor arg in \"$@\"; do\n" ^
      "  if [ \"$previous_arg\" = '--system-prompt-file' ]; then cat -- \"$arg\" > " ^
      shell_quote marker ^ "; printf '%s' \"$arg\" > " ^ shell_quote (marker ^ ".path") ^
      "; fi\n  previous_arg=$arg\ndone\n")) system_marker;
  output_string output "session=''\n";
  output_string output "for arg in \"$@\"; do\n";
  output_string output "  case \"$arg\" in\n";
  output_string output "    --session-id=*) session=${arg#--session-id=} ;;\n";
  output_string output "    --resume=*) session=${arg#--resume=} ;;\n";
  output_string output "  esac\n";
  output_string output "done\n";
  output_string output "[ -n \"$session\" ] || exit 94\n";
  Option.iter (fun marker ->
    let stamp = "import json,sys; out=open(sys.argv[1],'a'); out.write(json.dumps(sys.argv[2:])+'\\n'); out.close()" in
    output_string output ("python3 -c " ^ shell_quote stamp ^ " " ^ shell_quote marker ^ " \"$@\"\n"))
    argv_marker;
  Option.iter (fun marker ->
    output_string output ("pwd -P > " ^ shell_quote marker ^ "\n"))
    cwd_marker;
  output_string output
    "emit() { printf '%s\\n' \"$1\" | sed \"s/__SESSION__/$session/g\"; }\n";
  output_string output "IFS= read -r initialize\n";
  List.iter
    (function
      | Emit line -> output_string output ("emit " ^ shell_quote line ^ "\n")
      | Emit_with_input _ ->
        invalid_arg "Emit_with_input is unavailable before user_message"
      | Emit_and_read line ->
        output_string output ("emit " ^ shell_quote line ^ "\n");
        output_string output "IFS= read -r ignored_response\n"
      | Close_transport -> output_string output "exit 0\n"
      | Pause seconds -> output_string output (Printf.sprintf "sleep %.17g\n" seconds))
    before_initialize_response;
  if exit_before_turn_admitted
  then (
    output_string output "printf 'client died before turn admission\\n' >&2\n";
    output_string output "exit 1\n");
  output_string output
    "request_id=$(printf '%s' \"$initialize\" | sed -n 's/.*\"request_id\":\"\\([^\"]*\\)\".*/\\1/p')\n";
  output_string output "[ -n \"$request_id\" ] || exit 95\n";
  output_string output
    "printf '{\"type\":\"control_response\",\"response\":{\"subtype\":\"success\",\"request_id\":\"%s\",\"response\":{}}}\\n' \"$request_id\"\n";
  if block_user_write then
    (* Consume a real byte, then stop reading before the complete user line.
       The host's write deadline, rather than a provider response, ends it. *)
    output_string output "dd bs=1 count=1 >/dev/null 2>/dev/null\nexec sleep 30\n";
  output_string output "IFS= read -r user_message\n";
  Option.iter
    (fun marker ->
      output_string output
        ("printf '%s\\n' \"$user_message\" > " ^ shell_quote marker ^ "\n"))
    prompt_marker;
  List.iter
    (function
      | Emit line -> output_string output ("emit " ^ shell_quote line ^ "\n")
      | Emit_with_input line ->
        let stamp = "import json,sys; frame=json.loads(sys.argv[1]); " ^
          "frame['user_message_uuid']=json.loads(sys.argv[2])['uuid']; print(json.dumps(frame))" in
        output_string output ("emit \"$(python3 -c " ^ shell_quote stamp ^ " " ^
          shell_quote line ^ " \"$user_message\")\"\n")
      | Emit_and_read line ->
        output_string output ("emit " ^ shell_quote line ^ "\n");
        output_string output "IFS= read -r ignored_response\n"
      | Close_transport -> output_string output "exit 0\n"
      | Pause seconds -> output_string output (Printf.sprintf "sleep %.17g\n" seconds))
    lines;
  output_string output "while IFS= read -r ignored; do :; done\n";
  close_out output;
  Unix.chmod path 0o700;
  path
;;

let with_fixture ?system_marker ?prompt_marker ?argv_marker ?cwd_marker ?remove_after_auth ?exit_before_turn_admitted ?block_user_write ?before_initialize_response ?auth_body ?auth_exit
    ?auth_stderr ?auth_first_body lines f =
  let path =
    fixture_script ?system_marker ?prompt_marker ?argv_marker ?cwd_marker ?remove_after_auth ?exit_before_turn_admitted ?block_user_write ?before_initialize_response ?auth_body ?auth_exit
      ?auth_stderr ?auth_first_body lines
  in
  Fun.protect
    ~finally:(fun () ->
      let marker = path ^ ".auth-first" in
      if Sys.file_exists marker then Sys.remove marker;
      if Sys.file_exists path then Sys.remove path)
    (fun () -> f path)
;;

let with_fixture_sequence
    ?first_system_marker
    ?second_system_marker
    ?first_prompt_marker
    ?second_prompt_marker
    ?second_before_initialize_response
    ?third_prompt_marker
    ?third_argv_marker
    ?(later_lines = [])
    first_lines
    second_lines
    f =
  let first_path = fixture_script ?system_marker:first_system_marker ?prompt_marker:first_prompt_marker first_lines in
  let second_path =
    fixture_script
      ?system_marker:second_system_marker
      ?prompt_marker:second_prompt_marker
      ?before_initialize_response:second_before_initialize_response
      second_lines
  in
  (* The third invocation is the first of [later_lines]. *)
  let later_paths = match later_lines with
    | [] -> []
    | third :: rest ->
      fixture_script ?prompt_marker:third_prompt_marker ?argv_marker:third_argv_marker third
      :: List.map (fun lines -> fixture_script lines) rest in
  let paths = first_path :: second_path :: later_paths in
  let counter_path = Filename.temp_file "masc-keeper-claude-sequence-" ".txt" in
  Sys.remove counter_path;
  let path = Filename.temp_file "masc-keeper-claude-sequence-" ".sh" in
  let output = open_out_bin path in
  output_string output "#!/bin/sh\n";
  output_string output "set -eu\n";
  output_string output "case \" $* \" in *\" auth status \"*)\n";
  output_string output ("  printf '%s\\n' " ^ shell_quote auth_subscription ^ "\n");
  output_string output "  exit 0\n";
  output_string output "  ;;\nesac\n";
  output_string output "count=0\n";
  output_string output
    ("if [ -f " ^ shell_quote counter_path ^ " ]; then\n"
     ^ "  IFS= read -r count < " ^ shell_quote counter_path ^ "\n"
     ^ "fi\n");
  output_string output "count=$((count + 1))\n";
  output_string output
    ("printf '%s\\n' \"$count\" > " ^ shell_quote counter_path ^ "\n");
  output_string output "case \"$count\" in\n";
  List.iteri (fun index target ->
    output_string output (Printf.sprintf "  %d) exec %s \"$@\" ;;\n"
      (index + 1) (shell_quote target))) paths;
  let last_path = List.hd (List.rev paths) in
  output_string output ("  *) exec " ^ shell_quote last_path ^ " \"$@\" ;;\nesac\n");
  close_out output;
  Unix.chmod path 0o700;
  Fun.protect
    ~finally:(fun () ->
      List.iter
        (fun candidate ->
           if Sys.file_exists candidate then Sys.remove candidate)
        (path :: counter_path :: paths))
    (fun () -> f path)
;;

let order_toml ~reasoning_effort ~model =
  Printf.sprintf
    {|[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "claude-code", model = %S%s }]
[runtime.services.claude-code.models.%s]
max-context = 200000
%s|}
    model
    (match reasoning_effort with
     | None -> ""
     | Some effort ->
       Printf.sprintf ", effort = %S" (Llm_provider.Reasoning_effort.to_string effort))
    model
    (match reasoning_effort with
     | Some Llm_provider.Reasoning_effort.None_ ->
       (* A step turns thinking off only for a model that says it takes that. *)
       Printf.sprintf
         {|[runtime.services.claude-code.models.%s.capabilities]
accepted-reasoning-efforts = ["none", "low", "medium", "high", "xhigh", "max"]
|}
         model
     | None | Some (Minimal | Low | Medium | High | XHigh | Max | Ultra) -> "")
;;

let runtime_toml ?(reasoning_effort : Llm_provider.Reasoning_effort.t option = None)
    ?(model = "claude-fixture") cli_path =
  Printf.sprintf "[providers.claude]\nprotocol = \"claude-code\"\ncommand = %S\n" cli_path
  ^ order_toml ~reasoning_effort ~model
;;

let with_runtime_config ?reasoning_effort cli_path f =
  let path = Filename.temp_file "masc-keeper-claude-runtime-" ".toml" in
  let output = open_out_bin path in
  output_string output (runtime_toml ?reasoning_effort cli_path);
  close_out output;
  Fun.protect ~finally:(fun () -> Sys.remove path) (fun () -> f path)
;;

let temp_workspace () =
  let path = Filename.temp_file "masc-keeper-claude-" "" in
  Unix.unlink path;
  Unix.mkdir path 0o755;
  path
;;

let cleanup_tree root =
  let rec remove path =
    if Sys.file_exists path
    then if Sys.is_directory path
      then (
        Sys.readdir path |> Array.iter (fun name -> remove (Filename.concat path name));
        Unix.rmdir path)
      else Unix.unlink path
  in
  try remove root with
  | _ -> ()
;;

let keeper_response_text (result : Runtime_agent.run_result) =
  result.response.content
  |> List.filter_map (function Llm_provider.Types.Text text -> Some text | _ -> None)
  |> String.concat ""
;;

let message role text : Agent_core.Types.message =
  { origin = Llm_provider.Types.Conversation;  role; content = [ Text text ]; name = None; tool_call_id = None; metadata = [] }
;;

(* [Runtime_claude_code.user_message] always sends a content-block array —
   "never the bare-string form", as its own comment puts it — so the text a
   turn carries is the text block inside that array, not the member itself.
   Reading the member as a string was right until #30567 gave the array an
   image block to hold in front of the text. Images are dropped here on
   purpose: every caller of this helper asks what prompt text went out. *)
let content_of_wire_message raw =
  Yojson.Safe.from_string raw
  |> Yojson.Safe.Util.member "message"
  |> Yojson.Safe.Util.member "content"
  |> Yojson.Safe.Util.to_list
  |> List.filter_map (fun block ->
       match Yojson.Safe.Util.member "type" block with
       | `String "text" -> Some (Yojson.Safe.Util.to_string (Yojson.Safe.Util.member "text" block))
       | _ -> None)
  |> String.concat ""
;;

(* A session trace whose boundary store holds no completed turn: the
   official-client lanes read the turn boundary as atom 0, so the whole
   offered history is the carried range. This Keeper fixture always declares
   that history owner, including calls without an explicit test trace. *)
let fixture_trace_with_no_completed_turn = "fixture-trace-no-completed-turn"

let run_keeper_turn ?(tools = []) ?(initial_messages = []) ?event_bus
    ?(reasoning_effort = None) ?hooks
    ?required_native_posture
    ?event_capture ?on_client_event ?on_event ?agent_core_checkpoint ?runtime_manifest_context
    ?runtime_manifest_append ?raw_trace
    ?on_official_client_usage_report ?on_runtime_attempt ?on_runtime_observation
    ?on_refused_model_input
    ?(system_prompt = "pre-dispatch fixture system prompt")
    ?keeper_toml_tail
    ?on_request_attribution ?official_client_continuation ?session_id ?input_source ?accept
    ?(after_settings = fun () -> ()) ~base_path ~cli_path ~goal () =
  let input_source = match input_source with
    | Some input_source -> input_source
    | None -> Masc.Keeper_request_source.Keeper_history
        { trace_id = Option.value session_id ~default:fixture_trace_with_no_completed_turn } in
  Masc_test_deps.declare_fixture_keeper
    ~base_path ~sandbox_profile:None "claude-fixture";
  Option.iter
    (fun tail ->
       let path =
         Config_dir_resolver.keeper_toml_path_for_base_path ~base_path "claude-fixture"
       in
       Fs_compat.save_file path (Fs_compat.load_file path ^ tail))
    keeper_toml_tail;
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
       with_runtime_config ~reasoning_effort cli_path (fun runtime_path ->
         Eio_main.run (fun env ->
           Eio.Switch.run (fun sw ->
             Eio_context.set_env env;
             Eio_context.with_test_env
               ~net:(Eio.Stdenv.net env)
               ~clock:(Eio.Stdenv.clock env)
               ~mono_clock:(Eio.Stdenv.mono_clock env)
               ~sw
               (fun () ->
                  match Runtime.init_default ~config_path:runtime_path with
                  | Error error -> fail error
                  | Ok () ->
                    after_settings ();
                    let context =
                      match tools with
                      | [] -> None
                      | _ :: _ -> Some (Agent_core.Context.create ())
                    in
                    let run () =
                      Result.map
                        (fun selected -> selected.Keeper_turn_driver.run_result)
                        (Keeper_turn_driver.run_named ~input_source ~walk_owner:Masc.Keeper_walk_owner.One_shot_walk
                           ~runtime_id:(Runtime.get_default_route ())
                           ~keeper_name:"claude-fixture"
                           ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                           ~goal
                           ~system_prompt
                           ?hooks
                           ~tools
                           ~agent_core_tools:tools
                           ?required_native_posture
                           ~initial_messages
                           ?context
                           ?event_bus
                           ?on_client_event ?on_event
                           ?agent_core_checkpoint
                           ?runtime_manifest_context
                           ?runtime_manifest_append
                           ~raw_trace
                           ?on_official_client_usage_report ?on_runtime_attempt ?on_runtime_observation
                           ?on_refused_model_input
                           ?on_request_attribution
                           ?official_client_continuation
                           ?accept
                           ~sw
                           ~net:(Eio.Stdenv.net env)
                           ())
                    in
                    (match event_bus, event_capture with
                     | Some bus, Some capture ->
                       let subscription =
                         Runtime_event_bus.subscribe
                           ~capacity:16
                           ~overflow:Agent_core.Event_bus.Drop_oldest
                           ~purpose:"claude-code-lifecycle-test"
                           bus
                       in
                       Fun.protect
                         ~finally:(fun () ->
                           Runtime_event_bus.unsubscribe bus subscription)
                         (fun () ->
                            let result = run () in
                            capture := Runtime_event_bus.drain subscription;
                            result)
                     | _, None -> run ()
                     | None, Some _ ->
                       invalid_arg "event_capture requires event_bus"))))))
;;

let takes_nothing_up ~config:(_ : Workspace.config) ~meta:(_ : Keeper_meta_contract.keeper_meta) =
  [], Keeper_hitl_resolution_batch.empty
;;

(* One registered autonomous Keeper on the fixture CLI, inside the real Owner
   child: [f] receives [run], which runs one unified cycle on a meta.
   [takes_up] gives the waiting rows and settled approvals of each cycle. *)
let with_unified_autonomous_cycle ?(last_turn_id = 0) ?(takes_up = takes_nothing_up)
      ~base_path ~cli_path f =
  let keeper_name = "claude-fixture" in
  let meta =
    match
      Masc_test_deps.meta_of_json_fixture
        (`Assoc
          [ "name", `String keeper_name
          ; "activation_mode", `String "autonomous"
          ])
    with
    | Ok (meta : Keeper_meta_contract.keeper_meta) ->
      { meta with runtime = { meta.runtime with last_turn_id } }
    | Error detail -> fail ("keeper meta fixture failed: " ^ detail)
  in
  let shared_context = ref (Agent_core.Context.create ()) in
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
       with_runtime_config cli_path (fun runtime_path ->
         Eio_main.run (fun env ->
           Eio.Switch.run (fun sw ->
             Eio_context.set_env env;
             Eio_context.with_test_env
               ~net:(Eio.Stdenv.net env)
               ~clock:(Eio.Stdenv.clock env)
               ~mono_clock:(Eio.Stdenv.mono_clock env)
               ~sw
               (fun () ->
                  Masc_test_deps.init_eio_clock ~sw env;
                  Fs_compat.set_fs (Eio.Stdenv.fs env);
                  let config = Workspace.default_config base_path in
                  ignore (Workspace.init config ~agent_name:None);
                  (* The real call ledger is initialized only by the server
                     bootstrap (server_bootstrap_maintenance.ml), which no unit
                     fixture runs; without this every turn-level log_call here
                     degrades to Commit_required_but_store_unavailable and the
                     cross-cycle ledger assertions below would have no rows to
                     read. The fixture crosses the real Owner child boundary
                     before requesting a canonical input writer. *)
                  Keeper_tool_call_log.init ~base_path:config.base_path ();
                  Masc_test_deps.declare_fixture_keeper
                    ~base_path
                    ~sandbox_profile:(Some Masc.Keeper_types_profile.Docker)
                    keeper_name;
                  let keeper_config_path =
                    Config_dir_resolver.keeper_toml_path_for_base_path
                      ~base_path
                      keeper_name
                  in
                  let keeper_config = Fs_compat.load_file keeper_config_path in
                  Fs_compat.save_file keeper_config_path
                    (keeper_config
                     ^ "sandbox_image = \"base\"\n");
                  Masc_test_deps.init_unified_tool_registry ();
                  (* The unified cycle resolves turn resources from the
                     in-memory Keeper_registry, not the TOML file, so the
                     fixture keeper must be registered before the cycle. *)
                  ignore
                    (Masc.Keeper_registry.For_testing.register
                       ~base_path:config.base_path
                       meta.name
                       meta
                      : Masc.Keeper_registry.registry_entry);
                  (match
                     Masc.Keeper_meta_store.replace_snapshot config meta
                   with
                   | Ok () -> ()
                   | Error detail -> fail detail);
                  match Runtime.init_default ~config_path:runtime_path with
                  | Error error -> fail error
                  | Ok () ->
                    (match
                       Masc.Keeper_owner_registry.install_from_store
                         ~sw
                         ~operation_runner:None
                         config
                     with
                     | Ok _count -> ()
                     | Error error ->
                       fail
                         (Masc.Keeper_owner_registry.install_error_to_string
                            error));
                    let trace_id =
                      Keeper_id.Trace_id.to_string meta.runtime.trace_id
                    in
                    let checkpoint_path =
                      Keeper_checkpoint_store.agent_core_checkpoint_path
                        ~session_dir:
                          (Keeper_types_support.keeper_session_dir config trace_id)
                        ~session_id:trace_id
                    in
                    check bool
                      "fresh fixture has no AGENT_CORE checkpoint"
                      false
                      (Sys.file_exists checkpoint_path);
                    let run meta =
                      let waiting, hitl_resolutions = takes_up ~config ~meta in
                      let observation =
                        Keeper_world_observation.observe
                          ~pending_board_events:waiting
                          ~config
                          ~meta
                      in
                      let turn_decision =
                        Keeper_world_observation.keeper_cycle_decision
                          ~wake:Keeper_world_observation.Periodic_tick
                          ~meta
                          observation
                      in
                      check bool
                        "the periodic autonomous cycle is admitted"
                        true
                        turn_decision.should_run;
                      let turn_input =
                        Keeper_heartbeat_source_batch.for_turn
                          ~channel:turn_decision.channel
                          Keeper_heartbeat_source_batch.empty
                      in
                      match Keeper_owner_registry.run_autonomous_turn
                          ~base_path:config.base_path ~keeper_name (fun () ->
                            Keeper_unified_turn.run_keeper_cycle
                              ~before_dispatch_authority:(fun () -> Ok ())
                              ~execution_path:Keeper_unified_metrics_decision.Autonomous_cycle
                              ~config ~meta
                              ~publication_recovery_provider:
                                Keeper_publication_recovery_availability.non_runtime_provider
                              ~observation ~turn_input ~turn_decision
                              ~hitl_resolutions
                              ~shared_context:!shared_context ()) with
                      | Ok (`Ran result) -> result
                      | Ok (`Busy reason) -> fail (Keeper_turn_slot.autonomous_block_to_string reason)
                      | Ok `Interrupted -> fail "fixture autonomous child was interrupted"
                      | Error error -> fail (Keeper_owner_registry.command_error_to_string error)
                    in
                    f ~config ~keeper_name ~meta ~trace_id ~checkpoint_path
                      ~shared_context ~run)))))
;;

(* Claude Code writes each content block of a model response as its own
   assistant frame, and the blocks of one response share [message.id]
   (measured 2026-09-25, Claude Code 2.1.282: text and tool_use under one
   id, the text after the tool result under the next id, and a result
   carrying that last text). The text goes through Yojson so a Korean
   answer stays JSON; [%S] would write OCaml byte escapes. *)
let response_frame ~uuid ~message_id block =
  Printf.sprintf
    {|{"type":"assistant","parent_tool_use_id":null,"session_id":"__SESSION__","uuid":"assistant-%s","message":{"id":"%s","role":"assistant","model":"claude-fixture","content":[%s]}}|}
    uuid
    message_id
    (Yojson.Safe.to_string block)
;;

let response_text ~turn_id ~message_id text =
  response_frame ~uuid:(turn_id ^ "-" ^ message_id) ~message_id
    (`Assoc [ "type", `String "text"; "text", `String text ])
;;

let response_native_tool ~turn_id ~message_id ~call_id ~tool_name =
  response_frame ~uuid:(turn_id ^ "-" ^ message_id ^ "-" ^ call_id) ~message_id
    (`Assoc
        [ "type", `String "tool_use"; "id", `String call_id; "name", `String tool_name ])
;;

let result_text ~turn_id text =
  Printf.sprintf
    {|{"type":"result","subtype":"success","is_error":false,"session_id":"__SESSION__","uuid":"%s","result":%s,"api_error_status":null}|}
    turn_id
    (Yojson.Safe.to_string (`String text))
;;

(* The suite drives two runners under different keeper names, and the session
   store is keyed by that name: the main runner uses [claude-fixture] and
   [run_direct_attempt] uses [claude-pre-dispatch]. Loading under a fixed name
   reads an empty store for the other runner's tests and reports it as state
   that disappeared. *)
let load_state ?(keeper_name = "claude-fixture") base_path =
  match Keeper_official_client_session_store.load ~base_path ~keeper_name |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
  | Error detail -> fail detail
  | Ok None -> fail "Claude Code current-owner state disappeared"
  | Ok (Some state) -> state
;;

(* The CLI's rate-limit event with [status] and a reset at [resets_at] (Unix
   seconds). [rate_limit_rejected] dates its reset in 2026-08, already past, so
   it states no wait. *)
let rate_limit_event ~status resets_at =
  Printf.sprintf
    {|{"type":"rate_limit_event","session_id":"__SESSION__","uuid":"limit-1","rate_limit_info":{"status":%S,"rateLimitType":"seven_day","resetsAt":%d,"overageStatus":"rejected","overageDisabledReason":"org_level_disabled_until"}}|}
    status
    resets_at
;;

(* One autonomous cycle whose CLI answers [frames] after the MCP handshake.
   [seed] runs first, with the Keeper registered, so a test can leave a
   streak or a failure cause the cycle has to keep. [takes_up] is as in
   {!with_unified_autonomous_cycle}. [check_cycle] reads the
   cycle's result; the Keeper's registry entry is still there, so it can read
   the turn-failure streak and the failure cause. *)
let run_refused_autonomous_cycle
      ?(seed = fun ~base_path:_ ~keeper_name:_ -> ())
      ?takes_up
      frames
      check_cycle
  =
  let base_path = temp_workspace () in
  Runtime_quota_window.reset_for_testing ();
  Masc_test_deps.with_process_env
    "MASC_KEEPER_AUTONOMOUS_ENABLED"
    (Some "true")
    (fun () ->
       Fun.protect
         ~finally:(fun () ->
           Runtime_quota_window.reset_for_testing ();
           cleanup_tree base_path)
         (fun () ->
            with_fixture
              ([ Emit_and_read mcp_initialize
               ; Emit_and_read mcp_initialized_notification
               ; Emit_and_read mcp_list
               ]
               @ frames)
              (fun cli_path ->
                 with_unified_autonomous_cycle ?takes_up ~base_path ~cli_path
                   (fun ~config ~keeper_name ~meta ~trace_id:_ ~checkpoint_path:_
                        ~shared_context:_ ~run ->
                      let base_path = config.Workspace.base_path in
                      seed ~base_path ~keeper_name;
                      check_cycle ~base_path ~keeper_name (run meta)))))
;;

let an_hour_from_now () = int_of_float (Unix.gettimeofday ()) + 3600

let run_direct_attempt
      ?admission_timeout_s
      ?goal_blocks
      ?on_memory_capacity_refusal
      ?required_native_posture ?on_client_event ?on_event
      ?hooks
      ?terminal_effect_state
      ?composed_context
      ?argument_source ?librarian_front
      ?(initial_messages = [])
      ?(turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 })
      ?model_input_projection
      ?(on_transmitted_model_input = fun _ -> ())
      ?(system_prompt = "pre-dispatch fixture system prompt")
      ~base_path
      ~cli_path
      ~goal
      ~tools
      ()
  =
  Masc_test_deps.declare_fixture_keeper
    ~base_path ~sandbox_profile:None "claude-pre-dispatch";
  let runtime_snapshot = Runtime_config_commit.For_testing.snapshot () in
  Fun.protect
    ~finally:(fun () ->
      Keeper_tool_call_log.reset_for_testing ();
      Runtime_config_commit.For_testing.restore runtime_snapshot)
    (fun () ->
       with_runtime_config cli_path (fun runtime_path ->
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
                  let runtime = Runtime.get_runtime_by_id "claude.claude-fixture" |> Option.get in
                  let config =
                    match runtime.Runtime_instance.execution with
                    | Runtime_execution.Claude_code config -> config
                    | Agent_core _ | Codex_app_server _ | Acp _ ->
                      fail "Claude runtime fixture did not resolve"
                  in
                  let config = match admission_timeout_s with
                    | None -> config
                    | Some timeout_s -> { config with Runtime_execution.timeout_s }
                  in
                  Keeper_claude_code_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "claude-pre-dispatch" })
                    ~autocompact_window:None
                    ~configured_reasoning_effort:runtime.model.reasoning_effort
                    ?terminal_effect_state
                    ?composed_context
                    ?argument_source ?librarian_front
                    ?on_memory_capacity_refusal
                    ?required_native_posture ?on_client_event
                    ~turn_start ~history_front:Keeper_turn_history.starts_whole
                    ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input
                      ~runtime)
                    ~pre_tool_rejects:(ref [])
                    ~runtime_id:"claude.claude-fixture"
                    ~keeper_name:"claude-pre-dispatch"
                    ~base_path ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
                    ~goal
                    ~goal_blocks
                    (* Defaults to non-empty text. The keeper mainline refuses a
                       composed system prompt that comes out blank rather than
                       omitting [--system-prompt] and running the turn under
                       the client's built-in prompt, so [""] would make every
                       attempt below fail on config instead of reaching the
                       behaviour each one asserts. The text is a don't-care;
                       only its non-emptiness is load-bearing. *)
                    ~system_prompt
                    ~tools
                    ~initial_messages
                    ~model_input_projection
                    ~on_transmitted_model_input
                    ~hooks
                    ~context_injector:None
                      (* Dynamic tools require the Keeper shared context
                         ([Keeper_official_client_host.dynamic_tools] rejects
                         [tools <> []] with [context = None]). Supply one
                         unconditionally: with [~tools:[]] the gate returns
                         [Ok []] either way, so the no-tools attempts are
                         unaffected. *)
                    ~context:(Some (Agent_core.Context.create ()))
                    ~event_bus:None
                    ~raw_trace:None
                    ~on_event
                    ~effect_cell:(Keeper_official_client_attempt.Effect_cell.create ())
                    ~account:(Masc_test_deps.authorized_account config.account_home)
                    ~config
                    ())))))
;;

let with_fixture_yolo ~base_path ~keeper_name f =
  let modes = Keeper_tool_approval_mode.shared () in
  let previous = Keeper_tool_approval_mode.resolve modes ~keeper_name in
  Fun.protect
    ~finally:(fun () ->
      ignore
        (Keeper_tool_approval_mode.set modes ~base_path ~actor:"test" ~keeper_name
           previous))
    (fun () ->
      ignore
        (Keeper_tool_approval_mode.set modes ~base_path ~actor:"test" ~keeper_name
           Keeper_tool_approval_mode.Yolo);
      f ())
;;

let repeated_read_frames =
  [ Emit_and_read mcp_initialize
  ; Emit_and_read mcp_initialized_notification
  ; Emit_and_read mcp_list
  ; Emit_and_read (mcp_call_with_id "repeat-1")
  ; Emit_and_read (mcp_call_with_id "repeat-2")
  ; Emit_and_read (mcp_call_with_id "repeat-3")
  ]
;;

let repeated_tool ?(on_call = fun () -> ()) () =
  Agent_core.Tool.create
    ~name:"masc_probe"
    ~description:"Return the same deterministic result"
    ~parameters:
      [ { Agent_core.Types.name = "marker"
        ; description = "Fixture marker"
        ; param_type = String
        ; required = true
        }
      ]
    (fun _ ->
      on_call ();
      Ok { Agent_core.Types.content = "MASC_TOOL_RESULT"; content_blocks = None; _meta = None })
;;

(* Under [full] the client's own built-ins may act once the prompt
   is on its way, so a partial user-message write that times out keeps the
   turn fenced. Under [none] the only effects are MASC handlers, none of which
   ran, so the same timeout leaves the attempt free to rotate. *)
(* Process_eio requests a 1 MiB send buffer, which Linux can double.
   The fixture reads one byte before stalling, so exceed that buffer. *)
let blocked_user_write_goal = String.make (4 * 1024 * 1024) 'x'

(* Exercise the actual adapter writer, then recover its serialized argument
   through the same canonical reader tool that the prepared surface advertises. *)
module Argument_start_fixture = struct
  module T = Agent_core.Types
  module Host = Keeper_official_client_host
  (* Derive payload size from [Tool_blob_store.preview_max] so a normalized
     reference strictly shrinks the serialized argument on the wire (#54361
     raised [preview_max] from 200 bytes to 4 KiB). *)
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
  let librarian_front = Keeper_turn_continuity.Covered { Keeper_turn_continuity.end_atom = 1; working_state = None }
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
    let sha256=Agent_core_sha256.hex (Yojson.Safe.to_string current_input) in
    match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256 with
    | Ok None -> ()
    | Ok (Some _) -> fail "Resume materialized the newly eligible argument"
    | Error error -> fail (Tool_blob_store.fetch_error_to_string error)
end
