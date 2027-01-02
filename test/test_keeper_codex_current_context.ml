(* Drive the production Keeper adapter through fresh and resumed native
   requests. The fixture observes transport input, not model understanding. *)
open Alcotest
open Masc

let write path value = Out_channel.with_open_bin path (fun out -> output_string out value)
let member = Yojson.Safe.Util.member
let text = Yojson.Safe.Util.to_string
let items = Yojson.Safe.Util.to_list
let require = function Ok value -> value | Error detail -> fail detail

(* The usage frame the fixture sends before each turn completes: none, one
   whose breakdowns have no [cacheWriteInputTokens], or one whose [last] and
   thread [total] breakdowns count these cache writes. [last] and [total]
   carry different counts, so a reader that takes one for the other fails. *)
type usage_frame =
  | No_usage_frame
  | Usage_without_cache_write
  | Usage_with_cache_write of { last : int; thread_total : int }

let fixture root ~reject_context ~overflow_resume ~overflow_over_injected_bytes ~hold_first_resume ~compact_resume ~compact_item ~checkpoint_tool ~accepted_efforts ~usage_frame =
  let capture = Filename.concat root "requests.jsonl" in
  write capture "";
  let command = Filename.concat root "codex-fixture" in
  (* A bytecode cache in HOME would be attributed to the Keeper. *)
  write command (Printf.sprintf {|#!/usr/bin/env -S python3 -B
import json, sys, os
if '--masc-warmup' in sys.argv:
    sys.exit(0)
capture = %S
with open(capture+'.argv', 'a') as out:
    out.write(json.dumps(sys.argv[1:])+'\n')
with open(capture+'.cwd', 'a') as out:
    out.write(os.getcwd()+'\n')
home = os.environ.get('HOME', '')
with open(capture+'.home', 'a') as out:
    out.write(json.dumps({'home': home, 'codex_home': os.environ.get('CODEX_HOME', ''),
        'agents_skills': os.path.exists(os.path.join(home, '.agents', 'skills'))})+'\n')
reject_context = %s
overflow_resume = %s
hold_first_resume = %s
compact_resume = %s
compact_item = %s
checkpoint_tool = %s
accepted_efforts = %s
overflow_over_injected_bytes = %s
usage_frame = %s
injected_bytes = 0
turn_id = 'fresh-turn'
def emit(value):
    print(json.dumps(value), flush=True)
def call_tool(call):
    emit({'id':call,'method':'item/tool/call','params':{'threadId':'context-thread','turnId':turn_id,'callId':call,'tool':'ResultFixture','namespace':None,'arguments':{}}})
def close_call(answer):
    emit({'method':'item/completed','params':{'threadId':'context-thread','turnId':turn_id,'completedAtMs':1,
         'item':{'type':'dynamicToolCall','id':answer['id'],'tool':'ResultFixture','arguments':{},
                 'status':'completed','success':True,'contentItems':answer['result']['contentItems']}}})
def write_text(delta):
    emit({'method':'item/agentMessage/delta','params':{'threadId':'context-thread','turnId':turn_id,'itemId':'partial','delta':delta}})
for line in sys.stdin:
    request = json.loads(line)
    with open(capture, 'a') as out:
        out.write(json.dumps(request)+'\n')
    method, ident = request.get('method'), request.get('id')
    if method is None and ident == 'result-call':
        close_call(request)
        counts = {'inputTokens':100,'cachedInputTokens':0,'cacheWriteInputTokens':0,'outputTokens':10,'reasoningOutputTokens':0,'totalTokens':110}
        emit({'method':'thread/tokenUsage/updated','params':{'threadId':'context-thread','turnId':turn_id,
             'tokenUsage':{'last':counts,'total':counts,'modelContextWindow':400000}}})
        write_text('The script goes on')
    elif method == 'initialize':
        emit({'id':ident,'result':{'userAgent':'fixture/0.147.0','codexHome':'/tmp/codex','platformFamily':'unix','platformOs':'linux'}})
    elif method == 'account/read':
        emit({'id':ident,'result':{'account':{'type':'chatgpt','email':'fixture@example.test','planType':'pro'},'requiresOpenaiAuth':True}})
    elif method == 'model/list':
        assert request['params']['includeHidden'] is True
        emit({'id':ident,'result':{'data':[{'id':'context-fixture','model':'context-fixture',
            'displayName':'Context fixture','isDefault':True,'defaultReasoningEffort':accepted_efforts[0],
            'supportedReasoningEfforts':[{'reasoningEffort':effort,'description':effort}
                for effort in accepted_efforts],
            'serviceTiers':[{'id':'priority','name':'Fast','description':'Fast'}]}],'nextCursor':None}})
    elif method in ('thread/start', 'thread/resume'):
        injected_bytes = 0
        if method == 'thread/resume':
            turn_id = 'resumed-turn'
        emit({'id':ident,'result':{'thread':{'id':'context-thread'},'model':'context-fixture'}})
    elif method == 'thread/inject_items':
        if reject_context or os.path.exists(capture+'.reject-context'):
            emit({'id':ident,'error':{'code':-32602,'message':'fixture rejected current context'}})
        else:
            injected_bytes += len(json.dumps(request['params']['items']))
            emit({'id':ident,'result':{}})
    elif method == 'turn/start':
        hold_this_turn = hold_first_resume and turn_id == 'resumed-turn' and not os.path.exists(capture+'.held')
        if hold_this_turn:
            with open(capture+'.held', 'w') as out:
                out.write('turn accepted; terminal withheld')
        emit({'id':ident,'result':{'turn':{'id':turn_id}}})
        if hold_this_turn:
            continue
        if os.path.exists(capture+'.answer-then-hold'):
            os.remove(capture+'.answer-then-hold')
            write_text('The answer begins')
            continue
        if os.path.exists(capture+'.call-then-hold'):
            os.remove(capture+'.call-then-hold')
            call_tool('result-call')
            continue
        if checkpoint_tool and not os.path.exists(capture+'.checkpointed'):
            with open(capture+'.checkpointed', 'w') as out:
                out.write('original tool boundary reached')
            emit({'id':'checkpoint-call','method':'item/tool/call','params':{'threadId':'context-thread','turnId':turn_id,'callId':'checkpoint-call','tool':'CheckpointFixture','namespace':None,'arguments':{}}})
            continue
        if overflow_resume and turn_id == 'resumed-turn' and not os.path.exists(capture+'.overflowed'):
            with open(capture+'.overflowed', 'w') as out:
                out.write('rejected before effects')
            if os.path.exists(capture+'.text-first'):
                emit({'method':'item/agentMessage/delta','params':{'threadId':'context-thread','turnId':turn_id,'itemId':'partial','delta':'The answer begins'}})
            emit({'method':'turn/completed','params':{'threadId':'context-thread','turn':{'id':turn_id,'items':[],'status':'failed','error':{'message':'context is full','codexErrorInfo':'contextWindowExceeded'}}}})
            continue
        if overflow_over_injected_bytes is not None and injected_bytes > overflow_over_injected_bytes:
            emit({'method':'turn/completed','params':{'threadId':'context-thread','turn':{'id':turn_id,'items':[],'status':'failed','error':{'message':'context is full','codexErrorInfo':'contextWindowExceeded'}}}})
            continue
        if compact_resume and turn_id == 'resumed-turn' and not os.path.exists(capture+'.compacted'):
            with open(capture+'.compacted', 'w') as out:
                out.write('compaction followed by another model response')
            request_usage = {'inputTokens':100,'cachedInputTokens':0,'cacheWriteInputTokens':0,'outputTokens':10,'reasoningOutputTokens':0,'totalTokens':110}
            estimate = {'inputTokens':0,'cachedInputTokens':0,'cacheWriteInputTokens':0,'outputTokens':0,'reasoningOutputTokens':0,'totalTokens':50}
            if compact_item:
                emit({'method':'item/completed','params':{'threadId':'context-thread','turnId':turn_id,
                     'item':{'type':'contextCompaction','id':'compact-1'}}})
            for last in ((request_usage,) if compact_item else (estimate, request_usage)):
                emit({'method':'thread/tokenUsage/updated','params':{'threadId':'context-thread','turnId':turn_id,
                     'tokenUsage':{'last':last,'total':request_usage,'modelContextWindow':400000}}})
        if usage_frame is not None:
            last = {'inputTokens':100,'cachedInputTokens':40,'outputTokens':10,'reasoningOutputTokens':0,'totalTokens':110}
            total = {'inputTokens':300,'cachedInputTokens':120,'outputTokens':30,'reasoningOutputTokens':0,'totalTokens':330}
            if usage_frame != 'absent':
                last['cacheWriteInputTokens'], total['cacheWriteInputTokens'] = usage_frame
            emit({'method':'thread/tokenUsage/updated','params':{'threadId':'context-thread','turnId':turn_id,
                 'tokenUsage':{'last':last,'total':total,'modelContextWindow':400000}}})
        item = {'type':'agentMessage','id':'answer','text':'CONTEXT_RECEIVED','phase':'final_answer'}
        emit({'method':'item/completed','params':{'threadId':'context-thread','turnId':turn_id,'completedAtMs':1,'item':item}})
        emit({'method':'turn/completed','params':{'threadId':'context-thread','turn':{'id':turn_id,'items':[item],'status':'completed'}}})
|} capture (if reject_context then "True" else "False")
    (if overflow_resume then "True" else "False")
    (if hold_first_resume then "True" else "False")
    (if compact_resume then "True" else "False")
    (if compact_item then "True" else "False")
    (if checkpoint_tool then "True" else "False")
    (Yojson.Safe.to_string (`List (List.map (fun effort -> `String effort) accepted_efforts)))
    (match overflow_over_injected_bytes with None -> "None" | Some bytes -> string_of_int bytes)
    (match usage_frame with
     | No_usage_frame -> "None"
     | Usage_without_cache_write -> "'absent'"
     | Usage_with_cache_write { last; thread_total } ->
       Printf.sprintf "(%d, %d)" last thread_total));
  Unix.chmod command 0o700;
  command, capture

(* The fixture's runtime: a step's effort and its speed are part of its id. *)
let codex_runtime_id ?(model = "context-fixture") ?speed reasoning_effort =
  "codex." ^ model
  ^ (match reasoning_effort with
     | None -> ""
     | Some effort -> "-" ^ Llm_provider.Reasoning_effort.to_string effort)
  ^ (match speed with
     | None -> ""
     | Some speed -> "-speed-" ^ Runtime_speed.to_string speed)

let codex_toml ?(model = "context-fixture") ?speed ~command ~max_context reasoning_effort =
  Printf.sprintf {|
[providers.codex]
protocol = "codex-app-server"
command = %S
[runtime]
default = "main"
[runtime.orders.main]
steps = [{ service = "codex", model = %S%s%s }]
[runtime.services.codex.models.%s]
max-context = %d
|} command model
    (match reasoning_effort with
     | None -> ""
     | Some effort ->
       Printf.sprintf ", effort = %S" (Llm_provider.Reasoning_effort.to_string effort))
    (match speed with
     | None -> ""
     | Some speed -> Printf.sprintf ", speed = %S" (Runtime_speed.to_string speed))
    model max_context

let with_fixture ?(worker_pool = false) ?(reject_context = false) ?(overflow_resume = false) ?overflow_over_injected_bytes ?(hold_first_resume = false) ?(compact_resume = false) ?(compact_item = false) ?(checkpoint_tool = false) ?catalog_context_window
    ?(reasoning_effort = None) ?speed ?catalog_inference
    ?(remove_runtime = false) ?(usage_frame = No_usage_frame)
    ?(accepted_efforts = ["none"; "minimal"; "low"; "medium"; "high"; "xhigh"; "max"; "ultra"])
    test =
  (* The Keeper's Codex folder is made in the user config directory. *)
  Masc_test_deps.with_user_config_dir @@ fun _ ->
  Eio_main.run @@ fun env -> Eio.Switch.run @@ fun sw ->
  let previous_pool = Domain_pool_ref.get () in
  Eio.Switch.on_release sw (fun () ->
    match previous_pool with
    | None -> Domain_pool_ref.clear_for_tests ()
    | Some pool -> Domain_pool_ref.set pool);
  if worker_pool then
    Domain_pool_ref.set (Domain_pool.create ~sw ~domain_count:1 env#domain_mgr)
  else Domain_pool_ref.clear_for_tests ();
  Eio_context.set_env env;
  Eio_context.with_test_env ~net:env#net ~clock:env#clock ~mono_clock:env#mono_clock ~sw @@ fun () ->
  Masc_test_deps.init_eio_clock ~sw env;
  Fs_compat.set_fs env#fs;
  let root = Filename.temp_file "masc-codex-current-context-" "" in
  Unix.unlink root;
  Unix.mkdir root 0o700;
  (* #36066: the posture resolve reads the keeper's declaration before the
     client is spawned, so the fixture keeper is declared. *)
  Masc_test_deps.declare_fixture_keeper
    ~base_path:root ~sandbox_profile:None "context-fixture";
  let saved = Runtime_config_commit.For_testing.snapshot () in
  Eio.Switch.on_release sw (fun () -> Runtime_config_commit.For_testing.restore saved; Fs_compat.remove_tree root);
  let command, capture = fixture root ~reject_context ~overflow_resume ~overflow_over_injected_bytes ~hold_first_resume ~compact_resume ~compact_item ~checkpoint_tool ~accepted_efforts ~usage_frame in
  let config_path = Filename.concat root "runtime.toml" in
  write config_path (codex_toml ?speed ~command ~max_context:400000 reasoning_effort);
  Runtime.init_default ~config_path |> require;
  let runtime = Runtime.get_runtime_by_id (codex_runtime_id ?speed reasoning_effort) |> Option.get in
  let config = match runtime.execution with
    | Runtime_execution.Codex_app_server config -> config
    | _ -> fail "fixture runtime missing" in
  if Option.is_some catalog_context_window || Option.is_some catalog_inference || remove_runtime then (
    let effort = Option.value catalog_inference ~default:reasoning_effort in
    write config_path
      (codex_toml ?model:(if remove_runtime then Some "replacement" else None) ~command
         ~max_context:(Option.value catalog_context_window ~default:400000) effort);
    Runtime.init_default ~config_path |> require);
  let reports = ref [] in
  let run ?argument_source ?official_task_reference ?model_input_projection ?prompt_blocks ?memory_block
      ?system_observations
      ?(tools=[]) ?tool_choice ?hook_reasoning_effort
      ?(input_source = Keeper_request_source.Keeper_history {trace_id="context-fixture"})
      ?carried_front_seed ?librarian_front ?on_model_input_window_observation
      ?(turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 })
      ?(initial_messages=[Agent_core.Types.user_msg "Previous completed work"])
      ?official_client_continuation ?on_event ?on_official_client_tool_boundary
      ?on_transmitted_model_input ?on_after_turn ?on_usage_report
      ?(goal="Continue from current World State.") ~instructions ~world () =
    let composed_context = ref None in
    let hooks = { Agent_core.Hooks.empty with before_turn_params = Some (function
      | Agent_core.Hooks.BeforeTurnParams {current_params;_} ->
        (* Production records the block witness in this hook. Reading it before
           preparation would observe None and silently resend the carrier. *)
        let assembly = match prompt_blocks, system_observations with
          | None, None -> None
          | Some blocks, _ -> Some (Keeper_context_assembly.assemble
              ~dynamic_context_partition:None ~existing_extra_system_context:None ~blocks)
          | None, Some _ -> Some (Keeper_context_assembly.assemble
              ~dynamic_context_partition:None ~existing_extra_system_context:None ~blocks:[]) in
        composed_context := Option.map (fun assembly ->
          let assembly = Keeper_context_assembly.with_memory_block memory_block assembly in
          match system_observations with
          | None -> assembly
          | Some observations -> Keeper_context_assembly.with_system_observations
              ~base_text:instructions ~observations assembly) assembly;
        let system_prompt_override = match !composed_context with
          | None -> current_params.system_prompt_override
          | Some assembly -> Keeper_context_assembly.system_prompt_override
              ~previous:current_params.system_prompt_override assembly in
        let reasoning_effort = Option.value hook_reasoning_effort
            ~default:current_params.reasoning_effort in
        Agent_core.Hooks.AdjustParams {current_params with extra_system_context=Some world;
          system_prompt_override;tool_choice;reasoning_effort}
      | _ -> Agent_core.Hooks.Continue)
      ; after_turn = Option.map (fun observe -> function
          | Agent_core.Hooks.AfterTurn { response; _ } -> observe response; Agent_core.Hooks.Continue
          | _ -> Agent_core.Hooks.Continue) on_after_turn } in
    Keeper_codex_runtime.run ~read_retained_media:None ~outbox_viewer:Keeper_client_tool_outbox.Unowned_only ~input_source
      ?argument_source
      ~context_window:(Some (Runtime_instance.max_context_of_runtime runtime))
      ~configured_reasoning_effort:runtime.model.reasoning_effort
      ~composed_context:(fun () -> !composed_context)
        ~accepts_image_input:(Runtime_agent.runtime_accepts_image_input
          ~runtime) ~runtime_id:runtime.id ~keeper_name:"context-fixture"
      ~turn_start ~history_front:Keeper_turn_history.starts_whole
      ?carried_front_seed ?librarian_front
      ?on_model_input_window_observation
      ~pre_tool_rejects:(ref []) ~base_path:root ~media_store:(Tool_blob_media_store.of_base_path ~base_path:root) ~goal ?official_task_reference ?official_client_continuation
      ?on_official_client_tool_boundary
      ~goal_blocks:None ~system_prompt:instructions ~tools
      ~initial_messages
      ~model_input_projection
      ~on_transmitted_model_input:
        (Option.value
           on_transmitted_model_input
           ~default:(fun report -> reports := report :: !reports))
      ~hooks:(Some hooks) ~context_injector:None ~context:(Some (Agent_core.Context.create ()))
      ?on_usage_report ~event_bus:None ~raw_trace:None ~on_event
      ~effect_cell:(Keeper_official_client_attempt.Effect_cell.create ())
      ~account:(Masc_test_deps.authorized_account config.account_home) ~config ()
  in
  test ~run ~capture ~reports

let read_requests path = In_channel.with_open_bin path In_channel.input_lines
  |> List.map Yojson.Safe.from_string

let successful attempt = match attempt.Keeper_codex_runtime.outcome.result with
  | Ok result ->
    (match attempt.outcome.pending_result_receipts with
     | None -> ()
     | Some pending -> Keeper_client_tool_outbox.settle_consumption pending
         ~stop_reason:result.Runtime_agent.stop_reason |> require)
  | Error error -> fail (Agent_core.Error.to_string error)

let test_captured_context_window_survives_catalog_reload () =
  with_fixture ~catalog_context_window:800000 @@ fun ~run ~capture ~reports:_ ->
  check (option int) "catalog was reloaded" (Some 800000)
    (Runtime.get_runtime_by_id "codex.context-fixture"
     |> Option.map Runtime_instance.max_context_of_runtime);
  successful (run ~instructions:"Follow the current context." ~world:"First turn" ());
  successful (run ~instructions:"Follow the current context." ~world:"Next turn" ());
  let invocations = In_channel.with_open_bin (capture ^ ".argv") In_channel.input_lines in
  check int "fresh and resumed processes" 2 (List.length invocations);
  List.iter (fun line ->
    let argv = Yojson.Safe.from_string line |> items |> List.map text in
    check bool "selected snapshot window reaches the process" true
      (List.mem "model_context_window=400000" argv);
    check bool "reloaded window does not reach the selected process" false
      (List.mem "model_context_window=800000" argv)) invocations;
  let methods = read_requests capture |> List.map (fun request -> request |> member "method" |> text) in
  check bool "fresh thread started" true (List.mem "thread/start" methods);
  check bool "existing thread resumed" true (List.mem "thread/resume" methods)

(* #39444: Codex reads AGENTS.md and repo skills from its cwd, and the base
   path is the operator's checkout. Codex also runs git in its cwd by itself, on
   this host, and a Docker Keeper's container writes that Keeper's tree under
   the base path. Whatever its sandbox, a Keeper's client runs in a private
   directory, as the process and as the thread. The directory is in the user
   config directory, outside the base path, so walking up from it never enters
   [<base_path>/.masc/auth] (#39314). *)
let test_codex_runs_in_the_keepers_private_directory ~sandbox_profile () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  Masc_test_deps.declare_fixture_keeper ~base_path:(Filename.dirname capture)
    ~sandbox_profile "context-fixture";
  successful (run ~instructions:"Follow the current context." ~world:"First turn" ());
  let root = Unix.realpath (Filename.dirname capture) in
  let config_dir = match Env_config_core.masc_config_dir_opt () with
    | Some dir -> dir
    | None -> fail "the fixture names no user config directory" in
  let sha256 text = Agent_core_sha256.hex text in
  let expected =
    List.fold_left Filename.concat config_dir
      [ "official-clients"; sha256 root; "codex-workspaces"; sha256 "context-fixture" ] in
  check bool "the private directory lies outside the base path" false
    (String.starts_with ~prefix:(root ^ "/") expected);
  let process_cwds = In_channel.with_open_bin (capture ^ ".cwd") In_channel.input_lines in
  check (list string) "the client process starts in the private directory" [expected] process_cwds;
  let start = List.find (fun row -> member "method" row = `String "thread/start")
      (read_requests capture) in
  check string "the thread names the private directory as its cwd" expected
    (start |> member "params" |> member "cwd" |> text);
  let argv = In_channel.with_open_bin (capture ^ ".argv") In_channel.input_lines
    |> List.concat_map (fun line -> Yojson.Safe.from_string line |> items |> List.map text) in
  check bool "the AGENTS.md walk stops at that directory" true
    (List.mem "project_root_markers=[]" argv)

let user_config_dir () =
  match Env_config_core.masc_config_dir_opt () with
  | Some dir -> dir
  | None -> fail "the fixture names no user config directory"

(* The folder of the fixture's Keeper under [folder] in the user config
   directory. *)
let keeper_folder ~capture folder =
  let base_path = Unix.realpath (Filename.dirname capture) in
  List.fold_left Filename.concat (user_config_dir ())
    [ "official-clients"; Agent_core_sha256.hex base_path; folder
    ; Agent_core_sha256.hex "context-fixture" ]

(* The HOME, CODEX_HOME and skills each started client reports. *)
let client_starts capture =
  In_channel.with_open_bin (capture ^ ".home") In_channel.input_lines
  |> List.map Yojson.Safe.from_string

(* #55195: Codex reads [$HOME/.agents/skills] as a user skill root, so with
   the server's HOME every Keeper session listed a skill the operator
   installed for their own use. The app-server starts with a HOME of the
   Keeper's own, beside its workspace folder and outside the base path. The
   login stays where it was: CODEX_HOME is still the account home. *)
let test_codex_starts_with_the_keepers_own_home () =
  let operator_home = Filename.temp_dir "masc-operator-home-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree operator_home) @@ fun () ->
  let skill =
    List.fold_left Filename.concat operator_home [ ".agents"; "skills"; "operator-skill" ] in
  Fs_compat.mkdir_p skill;
  write (Filename.concat skill "SKILL.md") "---\nname: operator-skill\n---\n";
  Masc_test_deps.with_process_env "HOME" (Some operator_home) @@ fun () ->
  (* The account home is the one HOME selects, [<HOME>/.codex]. *)
  Masc_test_deps.with_process_env "CODEX_HOME" None @@ fun () ->
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  successful (run ~instructions:"Follow the current context." ~world:"First turn" ());
  let root = Unix.realpath (Filename.dirname capture) in
  let expected = keeper_folder ~capture "codex-client-homes" in
  check bool "the Keeper's HOME lies outside the base path" false
    (String.starts_with ~prefix:(root ^ "/") expected);
  check bool "the Keeper's HOME is not its workspace folder" false
    (String.equal expected (keeper_folder ~capture "codex-workspaces"));
  let starts = client_starts capture in
  check bool "the client was started" true (starts <> []);
  List.iter (fun start ->
    check string "the client starts with the Keeper's own HOME" expected
      (start |> member "home" |> text);
    check string "CODEX_HOME, where the login is, is still the account home"
      (Filename.concat operator_home ".codex") (start |> member "codex_home" |> text);
    check bool "the client finds no .agents/skills under its HOME" false
      (start |> member "agents_skills" |> Yojson.Safe.Util.to_bool)) starts;
  check (list string) "MASC writes nothing in the Keeper's HOME" []
    (Sys.readdir expected |> Array.to_list)

(* Codex runs the user's shell and git by itself, outside the sandbox that
   holds the commands of a turn, and both start programs that files in HOME
   name. So the commands of a full posture have a HOME of their own, and the
   client's is not among the folders they may write. *)
let test_a_full_postures_commands_have_another_home () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let base_path = Filename.dirname capture in
  let keeper_name = "context-fixture" in
  write (Config_dir_resolver.keeper_toml_path_for_base_path ~base_path keeper_name)
    "[keeper]\ninstructions = \"fixture\"\n[keeper.tools]\nnative = \"full\"\n";
  let modes = Keeper_tool_approval_mode.shared () in
  let set mode =
    match Keeper_tool_approval_mode.set modes ~base_path ~actor:"fixture" ~keeper_name mode with
    | Ok (_ : Keeper_tool_approval_mode.set_outcome) -> ()
    | Error detail -> fail detail in
  let previous = Keeper_tool_approval_mode.resolve modes ~keeper_name in
  Fun.protect ~finally:(fun () -> set previous) @@ fun () ->
  set Keeper_tool_approval_mode.Yolo;
  successful (run ~instructions:"Follow the current context." ~world:"First turn" ());
  let client_home = keeper_folder ~capture "codex-client-homes" in
  let shell_home = keeper_folder ~capture "codex-homes" in
  check (list string) "the client's own HOME" [ client_home ]
    (client_starts capture |> List.map (fun start -> start |> member "home" |> text));
  let argv = In_channel.with_open_bin (capture ^ ".argv") In_channel.input_lines
    |> List.concat_map (fun line -> Yojson.Safe.from_string line |> items |> List.map text) in
  check bool "the commands have the other one" true
    (List.mem (Printf.sprintf "shell_environment_policy.set.HOME=%S" shell_home) argv);
  let folders =
    match List.find_opt
            (String.starts_with ~prefix:"permissions.masc-keeper-full.filesystem=") argv with
    | Some folders -> folders
    | None -> fail "the full posture names no folders" in
  let states access folder =
    String_util.contains_substring folders (Printf.sprintf "%S=%S" folder access) in
  check bool "and may write it" true (states "write" shell_home);
  check bool "the folder that holds both is refused" true (states "deny" (user_config_dir ()));
  check bool "the client's stays refused" false
    (String_util.contains_substring folders client_home);
  (* The commands may write in the temporary folder, and clients read the
     folders that masc makes for them there before they do anything. *)
  (match Runtime_process_folder.private_dir () with
   | Ok dir ->
     check bool "so is the temporary folder of masc's own programs" true (states "deny" dir)
   | Error detail -> fail detail);
  (* The server may have a TMPDIR where a masc that cron starts has none. *)
  check bool "and that of a masc program without TMPDIR" true
    (states "deny" (Runtime_process_folder.private_dir_in (Unix.realpath "/tmp")))

let test_selected_reasoning_survives_catalog_reload
    ?(remove_runtime = false) ?hook_reasoning_effort
    ?(accepted_efforts = ["none"; "minimal"; "low"; "medium"; "high"; "xhigh"; "max"; "ultra"])
    ~selected ~replacement ~expected () =
  with_fixture ~reasoning_effort:selected ~catalog_inference:replacement
    ~remove_runtime ~accepted_efforts @@ fun ~run ~capture ~reports:_ ->
  let wire = Option.map Llm_provider.Reasoning_effort.to_string in
  let selected_id = codex_runtime_id selected in
  let replacement_id =
    codex_runtime_id ?model:(if remove_runtime then Some "replacement" else None) replacement in
  check bool "the live catalog has the replacement" true
    (Option.is_some (Runtime.get_runtime_by_id replacement_id));
  check (option string) "the live catalog really changed" (wire replacement)
    (wire (Runtime.reasoning_effort_of_runtime_id replacement_id));
  (* An effort is part of the runtime's id, so another effort is another runtime. *)
  check bool "selected runtime is absent from the new catalog"
    (not (String.equal selected_id replacement_id))
    (Option.is_none (Runtime.get_runtime_by_id selected_id));
  let turn_requests () = read_requests capture |> List.filter_map (fun request ->
    if member "method" request = `String "turn/start" then Some (member "params" request)
    else None) in
  let check_effort params =
    let fields = Yojson.Safe.Util.to_assoc params in
    check (option string) "selected intent reaches the native turn writer" expected
      (match List.assoc_opt "effort" fields with
       | None -> None
       | Some (`String value) -> Some value
       | Some _ -> fail "effort must be omitted or a native string") in
  successful (run ?hook_reasoning_effort ~instructions:"Keep the selected inference intent."
    ~world:"Fresh selected turn" ());
  (match turn_requests () with
   | [params] -> check_effort params
   | _ -> fail "expected one fresh turn/start");
  successful (run ?hook_reasoning_effort ~instructions:"Keep the selected inference intent."
    ~world:"Resumed selected turn" ());
  let requests = read_requests capture in
  let count_method method_ = List.length (List.filter (fun request ->
    member "method" request = `String method_) requests) in
  check int "one new native thread" 1 (count_method "thread/start");
  check int "one native resume" 1 (count_method "thread/resume");
  check int "two complete native turns" 2 (List.length (turn_requests ()));
  List.iter check_effort (turn_requests ());
  check int "explicit effort uses native model admission on each process"
    (if Option.is_some expected then 2 else 0) (count_method "model/list")

let test_the_speed_of_the_step_reaches_the_turn () =
  with_fixture ~reasoning_effort:(Some Medium) ~speed:Runtime_speed.Fast
  @@ fun ~run ~capture ~reports:_ ->
  successful (run ~instructions:"Follow the current context." ~world:"First turn" ());
  let turn = List.find (fun row -> member "method" row = `String "turn/start")
      (read_requests capture) in
  check string "Codex is asked for the speed the step says" "priority"
    (turn |> member "params" |> member "serviceTierForTurn" |> text)

let test_routed_codex_uses_the_selected_model_after_attempt_callback () =
  with_fixture ~reasoning_effort:(Some High) @@ fun ~run:_ ~capture ~reports:_ ->
  let base_path = Filename.dirname capture in
  let replacement_path = Filename.concat base_path "replacement.toml" in
  write replacement_path
    (codex_toml ~command:(Filename.concat base_path "codex-fixture") ~max_context:400000
       (Some Low));
  let selected_id = codex_runtime_id (Some High) in
  let attempts = ref 0 in
  let on_runtime_attempt (attempt : Keeper_turn_driver.runtime_attempt) =
    incr attempts;
    check string "the callback follows selection of this runtime"
      selected_id attempt.runtime_id;
    Runtime.init_default ~config_path:replacement_path |> require;
    check bool "the callback installed a conflicting live declaration" true
      (Runtime.reasoning_effort_of_runtime_id (codex_runtime_id (Some Low)) = Some Low
       && Option.is_none (Runtime.get_runtime_by_id selected_id))
  in
  let env = match Eio_context.get_env_opt () with
    | Some env -> env | None -> fail "fixture Eio environment is missing" in
  let result = Eio.Switch.run (fun sw ->
    Keeper_turn_driver.run_named
      ~input_source:(Keeper_request_source.Keeper_history {trace_id="context-fixture"})
      ~raw_trace:None ~walk_owner:Keeper_walk_owner.One_shot_walk
      ~runtime_id:"main" ~keeper_name:"context-fixture" ~base_path
      ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal:"Return the fixture marker." ~system_prompt:"Keep the selected Codex intent."
      ~tools:[] ~agent_core_tools:[]
      ~initial_messages:[Agent_core.Types.user_msg "Continue the selected turn."]
      ~context:(Agent_core.Context.create ()) ~on_runtime_attempt ~sw ~net:env#net ()) in
  (match result with Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
  check int "the public driver dispatched one selected candidate" 1 !attempts;
  let turns = read_requests capture |> List.filter_map (fun request ->
    if member "method" request = `String "turn/start" then Some (member "params" request)
    else None) in
  match turns with
  | [params] -> check string "public driver preserves the selected high on the wire"
      "high" (params |> member "effort" |> text)
  | _ -> fail "expected one routed native turn/start"

let test_operator_interrupt_preserves_previous_native_settlement () =
  with_fixture ~hold_first_resume:true @@ fun ~run ~capture ~reports:_ ->
  let base_path = Filename.dirname capture in
  let load_state () =
    match Keeper_official_client_session_store.load
            ~base_path ~keeper_name:"context-fixture"
          |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
    | Ok (Some state) -> state
    | Ok None -> fail "Codex native session state disappeared"
    | Error detail -> fail detail
  in
  let original_task = "FIRST_SENTINEL_INPUT" in
  successful (run ~goal:original_task ~instructions:"Keeper instructions"
    ~world:"Original context" ());
  let original = load_state () in
  let operation_id =
    Keeper_chat_operation.Operation_id.of_string "codex-interrupted-original"
    |> require in
  let seed =
    match Keeper_semantic_execution.create
      ~id:(Keeper_execution_scope_id.direct_operation operation_id)
      ~input:(`String original_task) ~sources:[] ~now:1. with
    | Ok value -> value
    | Error error -> fail (Keeper_semantic_execution.error_to_string error)
  in
  let observed : Keeper_semantic_execution.official_client_checkpoint =
    match original.phase with
    | Keeper_official_client_session_store.Settled { session_id; turn_id } ->
      { client_kind = original.client_kind; runtime_id = original.runtime_id;
        session_id; turn_id; tool_surface_sha256 = original.tool_surface_sha256;
        frame = seed.frame }
    | _ -> fail "original Codex turn did not settle"
  in
  let admitted, resolve_admitted = Eio.Promise.create () in
  let interrupt_newer () = Eio.Switch.run @@ fun turn_sw ->
     Eio.Fiber.fork ~sw:turn_sw (fun () ->
       Eio_context.with_turn_switch turn_sw (fun () ->
         let attempt =
           run ~goal:"NEWER" ~instructions:"Keeper instructions"
             ~world:"Newer context"
             ~on_event:(function
               | Agent_core.Types.MessageStart _ ->
                 Eio.Promise.resolve resolve_admitted ()
               | _ -> ()) ()
         in
         successful attempt;
         fail "newer Codex turn completed despite withheld terminal"));
     Eio.Promise.await admitted;
     (match (load_state ()).phase with
      | Keeper_official_client_session_store.Turn_inflight _ -> ()
      | _ -> fail "newer Codex turn was not durably admitted");
     Eio.Switch.fail turn_sw Keeper_registry_types.Operator_interrupt
  in
  let env = Option.get (Eio_context.get_env_opt ()) in
  (match Eio.Time.with_timeout_exn env#clock 30. interrupt_newer with
   | exception exn when Keeper_registry_types.is_operator_interrupt exn -> ()
   | exception exn -> fail (Printexc.to_string exn)
   | () -> fail "operator stop did not cancel the admitted Codex turn");
  let restored = load_state () in
  check bool "operator interruption restores prior Codex settlement" true
    (restored.phase = original.phase);
  (match restored.last_transient_release with
   | Some release ->
     check bool "typed owner stop was recorded" true
       (release.failure = Keeper_official_client_session_store.Owner_stopped_turn)
   | None -> fail "Codex owner stop release evidence was not persisted");
  let checkpoint =
    Keeper_direct_checkpoint_continuation.For_testing.prepare_official_resume
      ~observed ~expected:(Some restored) |> require in
  check string "previous Codex checkpoint remains resumable"
    observed.turn_id checkpoint.turn_id;
  let official_task_reference =
    Keeper_official_task_reference.create
      ~operation_id ~message:original_task ~original_turn:observed in
  let before = List.length (read_requests capture) in
  let continuation_goal =
    Keeper_direct_checkpoint_continuation.official_resume_message
      ~operation_id |> require in
  successful
    (run ~official_task_reference ~official_client_continuation:checkpoint
       ~goal:continuation_goal
       ~instructions:"Keeper instructions" ~world:"Resumed original context" ());
  let resumed_wire =
    read_requests capture
    |> List.filteri (fun index _ -> index >= before)
  in
  let requests method_ =
    List.filter (fun row -> member "method" row = `String method_) resumed_wire
  in
  check int "original continuation resumed its native thread" 1
    (List.length (requests "thread/resume"));
  check int "original continuation submitted one new turn" 1
    (List.length (requests "turn/start"));
  check int "continuation did not create a new native thread" 0
    (List.length (requests "thread/start"));
  (* The continuation refreshes the standing System over the acknowledged
     Developer injection path (#47580). The conversation itself is never
     replayed: the injected items carry no user or assistant message. *)
  let continuation_injections = requests "thread/inject_items" in
  check int "continuation refreshes the standing system over one injection" 1
    (List.length continuation_injections);
  let injected_items =
    List.hd continuation_injections
    |> member "params" |> member "items" |> items in
  check bool "continuation replays no conversation history" true
    (List.for_all (fun item ->
         let role = member "role" item |> text in
         role <> "user" && role <> "assistant")
       injected_items);
  let resumed_thread =
    List.hd (requests "thread/resume")
    |> member "params" |> member "threadId" |> text in
  check string "original Codex session identity" observed.session_id resumed_thread;
  let resumed_input =
    List.hd (requests "turn/start")
    |> member "params" |> member "input" |> items
    |> List.hd |> member "text" |> text in
  check bool "original task is carried as a historical reference" true
    (String_util.contains_substring resumed_input
       "masc.official-client-historical-task.v1");
  check bool "continuation ends with the remaining-work instruction" true
    (String.ends_with ~suffix:("\n\n" ^ continuation_goal) resumed_input)

(* Runs [turn] and stops it, as an operator does, once the model has written
   [marker]. *)
let stop_once_written marker turn =
  let written, resolve_written = Eio.Promise.create () in
  let stop_the_turn () = Eio.Switch.run @@ fun turn_sw ->
    Eio.Fiber.fork ~sw:turn_sw (fun () ->
      Eio_context.with_turn_switch turn_sw (fun () ->
        successful
          (turn ~on_event:(function
             | Agent_core.Types.ContentBlockDelta { delta = TextDelta text; _ }
               when String_util.contains_substring text marker ->
               Eio.Promise.resolve resolve_written ()
             | _ -> ()));
        fail "the turn completed despite its withheld terminal"));
    Eio.Promise.await written;
    Eio.Switch.fail turn_sw Keeper_registry_types.Operator_interrupt
  in
  let env = Option.get (Eio_context.get_env_opt ()) in
  match Eio.Time.with_timeout_exn env#clock 30. stop_the_turn with
  | exception exn when Keeper_registry_types.is_operator_interrupt exn -> ()
  | exception exn -> fail (Printexc.to_string exn)
  | () -> fail "the operator stop did not cancel the turn"

let test_a_stopped_first_turn_keeps_its_thread () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let base_path = Filename.dirname capture in
  write (capture ^ ".answer-then-hold") "";
  stop_once_written "The answer begins" (fun ~on_event ->
    run ~goal:"FIRST" ~instructions:"Keeper instructions" ~world:"First context" ~on_event ());
  (match
     Keeper_official_client_session_store.load ~base_path ~keeper_name:"context-fixture"
     |> Result.map_error Keeper_official_client_session_store.read_error_to_string
     |> require
   with
   | Some { phase = Settled { session_id; turn_id = _ }; _ } ->
     check string "the thread is left to the next turn" "context-thread" session_id
   | Some _ | None -> fail "the stopped turn did not leave its thread");
  let before = List.length (read_requests capture) in
  successful (run ~goal:"SECOND" ~instructions:"Keeper instructions" ~world:"Second context" ());
  let asked method_ =
    read_requests capture
    |> List.filteri (fun index _ -> index >= before)
    |> List.exists (fun row -> member "method" row = `String method_) in
  check bool "the next turn resumes the thread" true (asked "thread/resume");
  check bool "it starts no other" false (asked "thread/start")

(* What a stopped turn's own tools returned may be with a script the thread
   never heard from, so it goes out once more. The turn that carries it can be
   stopped too: its request is in the thread, so the turn after it does not
   send the result again. *)
let test_a_stopped_turns_result_is_sent_until_a_request_carried_it () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let calls = ref 0 in
  let tool = Agent_core.Tool.create ~name:"ResultFixture" ~description:"Return one result"
    ~parameters:[]
    (fun _ ->
      incr calls;
      Ok { Agent_core.Types.content = "FIXTURE_RESULT"; content_blocks = None; _meta = None }) in
  let turn ?on_event goal =
    run ~tools:[tool] ~goal ~instructions:"Keeper instructions" ~world:"Context" ?on_event () in
  let sends_the_result act =
    let before = List.length (read_requests capture) in
    act ();
    let sent = read_requests capture |> List.filteri (fun index _ -> index >= before) in
    check bool "the turn resumes the thread" true
      (List.exists (fun row -> member "method" row = `String "thread/resume") sent);
    String_util.contains_substring (Yojson.Safe.to_string (`List sent)) "FIXTURE_RESULT" in
  write (capture ^ ".call-then-hold") "";
  stop_once_written "The script goes on" (fun ~on_event -> turn ~on_event "FIRST");
  check int "the tool ran" 1 !calls;
  check bool "the turn after the stop carries its result" true
    (sends_the_result (fun () ->
       write (capture ^ ".answer-then-hold") "";
       stop_once_written "The answer begins" (fun ~on_event -> turn ~on_event "SECOND")));
  check bool "the turn after that does not" false
    (sends_the_result (fun () -> successful (turn "THIRD")))

let turn_text rows =
  List.find (fun row -> member "method" row = `String "turn/start") rows
  |> member "params" |> member "input" |> items |> List.hd |> member "text" |> text

let test_resume_carries_per_turn_context_in_front_of_the_goal ?(worker_pool = false) () =
  (* The thread holds the conversation, so a Resume never replays it. The
     per-turn context goes in front of the goal, as the Claude Code lane sends
     it, and stays out of [developerInstructions], which Codex applies only
     when it compacts the thread. A resumed thread refreshes its standing
     System through the acknowledged Developer injection path when the exact
     bytes change (#47580), so the wire carries one [thread/inject_items]
     before the turn. *)
  with_fixture ~worker_pool @@ fun ~run ~capture ~reports ->
  successful (run ~instructions:"Keeper revision 1: publish the first artifact."
    ~world:"World State: task-001 done; goal awaiting confirmation." ());
  let first_requests = read_requests capture in
  successful (run ~instructions:"Keeper revision 2: continue remaining assigned work."
    ~world:"World State: task-003 todo; autonomous-collaboration-continuation executing." ());
  let requests = read_requests capture in
  let resumed = List.filteri (fun index _ -> index >= List.length first_requests) requests in
  let methods rows = List.filter_map (fun row -> match member "method" row with
      | `String method_ -> Some method_ | _ -> None) rows in
  check (list string) "a resume submits its turn and refreshes the standing system"
    ["initialize";"initialized";"account/read";"thread/resume";"thread/inject_items";"turn/start"]
    (methods resumed);
  let params method_ rows = List.find (fun row -> member "method" row = `String method_) rows |> member "params" in
  check string "same vendor session retained" "context-thread"
    (params "thread/resume" resumed |> member "threadId" |> text);
  let sent = turn_text resumed in
  check bool "the autonomous cue ends the turn input" true
    (String.ends_with ~suffix:"\n\nContinue from current World State." sent);
  check bool "the current world frame rides in front of the goal" true
    (String_util.contains_substring sent "task-003 todo");
  check bool "the old world frame is not sent again" false
    (String_util.contains_substring sent "task-001 done");
  check bool "the turn input carries no earlier conversation" false
    (String_util.contains_substring sent "Previous completed work");
  let instructions rows method_ = params method_ rows |> member "developerInstructions" |> text in
  let resumed_instructions = instructions resumed "thread/resume" in
  check bool "resume names the current instructions" true
    (String.starts_with ~prefix:"Keeper revision 2:" resumed_instructions);
  check bool "the per-turn context stays out of the instructions" false
    (String_util.contains_substring resumed_instructions "task-003 todo");
  check bool "the instructions carry no conversation" false
    (String_util.contains_substring resumed_instructions "Previous completed work");
  let initial = params "thread/inject_items" first_requests |> member "items" |> items in
  check (list string) "persistent seed contains conversation only"
    ["user"] (List.map (fun item -> member "role" item |> text) initial);
  let started_instructions = instructions first_requests "thread/start" in
  check bool "start carries original instructions" true
    (String.starts_with ~prefix:"Keeper revision 1:" started_instructions);
  check bool "start context is configuration" true
    (String_util.contains_substring started_instructions "task-001 done");
  (match List.rev !reports with
   | [Keeper_official_client_host.Whole_input_transmitted _;
      Keeper_official_client_host.Held_by_client_session] -> ()
   | _ -> fail "a Start transmits its prepared context; a Resume leaves the conversation to the thread")

let test_resume_deduplicates_context_blocks () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let instructions = "Keeper instructions" in
  let send ~memory ~world ~clock =
    let prompt_blocks =
      [ Prompt_block_id.Memory_os_recall, memory
      ; Prompt_block_id.Dynamic_context, world
      ; Prompt_block_id.Temporal_summary, clock
      ; Prompt_block_id.Operator_note, "OPERATOR_NOTE"
      ] in
    let before = List.length (read_requests capture) in
    successful (run ~instructions ~prompt_blocks
      ~world:(String.concat "\n\n" (List.map snd prompt_blocks)) ());
    read_requests capture |> List.filteri (fun i _ -> i >= before)
  in
  let first = send ~memory:"RECALL_A" ~world:"WORLD_1" ~clock:"CLOCK_1" in
  check bool "fresh thread receives recall" true
    (String_util.contains_substring (Yojson.Safe.to_string (`List first)) "RECALL_A");
  let check_resume rows expected =
    check int "same session resumes" 1
      (List.length (List.filter (fun row -> member "method" row = `String "thread/resume") rows));
    let sent = turn_text rows in
    List.iter (fun (marker, present) ->
      check bool marker present (String_util.contains_substring sent marker)) expected;
    check bool "operator note is delivered even unchanged" true
      (String_util.contains_substring sent "OPERATOR_NOTE")
  in
  let second = send ~memory:"RECALL_A" ~world:"WORLD_2" ~clock:"CLOCK_2" in
  check_resume second [ "RECALL_A", false; "WORLD_2", true; "CLOCK_2", true ];
  let third = send ~memory:"RECALL_B" ~world:"WORLD_2" ~clock:"CLOCK_3" in
  check_resume third [ "RECALL_A", false; "RECALL_B", true; "WORLD_2", false; "CLOCK_3", true ];
  let fourth = send ~memory:"RECALL_B" ~world:"WORLD_3" ~clock:"CLOCK_4" in
  check_resume fourth [ "RECALL_B", false; "WORLD_3", true; "CLOCK_4", true ]

let injected_developer_text rows =
  rows
  |> List.filter (fun row -> member "method" row = `String "thread/inject_items")
  |> List.concat_map (fun row -> row |> member "params" |> member "items" |> items)
  |> List.filter (fun item -> member "role" item = `String "developer")
  |> List.concat_map (fun item -> item |> member "content" |> items)
  |> List.map (fun part -> part |> member "text" |> text)
  |> String.concat "\n\n"

let test_issued_system_updates_do_not_reinject_standing_base () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let instructions = "STANDING_KEEPER_BASE: preserve the host authority." in
  let send ?(instructions = instructions) ?refresh ?(user_blocks = []) observations =
    let before = List.length (read_requests capture) in
    let attempt = run ~instructions ~system_observations:observations
        ~world:"Current independent world context" () in
    successful attempt;
    let result = Result.get_ok attempt.outcome.result in
    let actual = match (Option.get result.runtime_observation).client_session with
      | Some (Codex_resume delivery) ->
        check bool "only blocks considered for User delivery are recorded" true
          (delivery.blocks = user_blocks);
        Some delivery.system_refresh
      | Some (Codex_start _) -> None
      | Some (Claude_code_session _ | Acp_session _) | None -> fail "completed Codex turn lost its session decision"
    in
    check bool "the decision matches the recorded Developer packet" true (actual = refresh);
    read_requests capture |> List.filteri (fun i _ -> i >= before) in
  ignore (send Keeper_context_assembly.[Active_goals "GOAL_FIRST"; Direct_input_source "SOURCE_FIRST"]);
  let changed = send ~refresh:Observations_only
    Keeper_context_assembly.[Active_goals "GOAL_NEXT"; Direct_input_source "SOURCE_NEXT"] in
  let injected = injected_developer_text changed in
  check bool "new Goal reaches acknowledged Developer injection" true
    (String_util.contains_substring injected "GOAL_NEXT");
  check bool "new operation source reaches Developer injection" true
    (String_util.contains_substring injected "SOURCE_NEXT");
  check bool "standing base is not another Developer history copy" false
    (String_util.contains_substring injected "STANDING_KEEPER_BASE");
  List.iter (fun marker -> check bool "updated observation has no duplicate User copy" false
    (String_util.contains_substring (turn_text changed) marker)) ["GOAL_NEXT"; "SOURCE_NEXT"];
  let removed = send ~refresh:Observations_only [] in
  let clear = injected_developer_text removed in
  check bool "removal sends an explicit System snapshot" true (String.length clear > 0);
  check bool "removed Goal is absent from its replacement" false
    (String_util.contains_substring clear "GOAL_NEXT");
  check bool "removed source is absent from its replacement" false
    (String_util.contains_substring clear "SOURCE_NEXT");
  let returned = send ~refresh:Observations_only Keeper_context_assembly.[Active_goals "GOAL_NEXT"] in
  check bool "removed then returned Goal is delivered again" true
    (String_util.contains_substring (injected_developer_text returned) "GOAL_NEXT");
  let unchanged = send ~refresh:No_refresh
      ~user_blocks:[Prompt_block_id.Active_goals, Runtime_prompt_delivery.Held]
      Keeper_context_assembly.[Active_goals "GOAL_NEXT"] in
  check string "settled unchanged observations need no injection" ""
    (injected_developer_text unchanged);
  let changed_base = send ~instructions:"REPLACEMENT_STANDING_BASE" ~refresh:Full_system [] in
  let replaced = injected_developer_text changed_base in
  check bool "base refresh carries the complete new base" true
    (String_util.contains_substring replaced "REPLACEMENT_STANDING_BASE");
  List.iter (fun block -> check bool "base refresh explicitly names every replaced standing kind" true
    (String_util.contains_substring replaced (Prompt_block_id.to_string block)))
    Prompt_block_id.[Constitution_amendments; Active_goals; Direct_input_source];
  check bool "removed Goal is not part of the new snapshot" false
    (String_util.contains_substring replaced "GOAL_NEXT");
  let fallback = send ~refresh:Full_system
      ~user_blocks:[Prompt_block_id.Goals_awaiting_proof, Runtime_prompt_delivery.Whole]
      Keeper_context_assembly.[Goals_awaiting_proof "PENDING_PROOF"] in
  check bool "a non-standing observation also reaches the current User prompt" true
    (String_util.contains_substring (turn_text fallback) "PENDING_PROOF")

let test_native_compaction_keeps_issued_system_components () =
  with_fixture ~compact_resume:true ~compact_item:true @@ fun ~run ~capture ~reports:_ ->
  let observations = Keeper_context_assembly.[Active_goals "COMPACTED_GOAL";
    Direct_input_source "COMPACTED_SOURCE"] in
  let send tick =
    let before = List.length (read_requests capture) in
    successful (run ~instructions:"COMPACTION_STANDING_BASE"
      ~system_observations:observations ~world:tick ());
    read_requests capture |> List.filteri (fun i _ -> i >= before) in
  ignore (send "before compaction");
  ignore (send "native compaction");
  let after = send "after compaction" in
  check string "native rebuild retains the System components" "" (injected_developer_text after);
  check bool "Goal in rebuilt native System has no duplicate User copy" false
    (String_util.contains_substring (turn_text after) "COMPACTED_GOAL")

let test_rejected_system_snapshot_is_not_settled () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let instructions = "ACK_FAILURE_STANDING_BASE" in
  successful (run ~instructions
    ~system_observations:Keeper_context_assembly.[Direct_input_source "ACKED_SOURCE"]
    ~world:"First world" ());
  let before = List.length (read_requests capture) in
  write (capture ^ ".reject-context") "refuse the next injection";
  let attempt = run ~instructions
    ~system_observations:Keeper_context_assembly.[Direct_input_source "UNACKED_SOURCE"]
    ~world:"Next world" () in
  check bool "injection rejection fails the attempt" true
    (Result.is_error attempt.Keeper_codex_runtime.outcome.result);
  let rows = read_requests capture |> List.filteri (fun i _ -> i >= before) in
  check bool "no model turn after rejected System snapshot" false
    (List.exists (fun row -> member "method" row = `String "turn/start") rows);
  let module Store = Keeper_official_client_session_store in
  let expected = match Store.load ~base_path:(Filename.dirname capture)
      ~keeper_name:"context-fixture" with
    | Ok expected -> expected
    | Error error -> fail (Store.read_error_to_string error) in
  let plan = match Store.plan_claim ~expected ~client_kind:Store.Codex
      ~runtime_id:"codex.context-fixture" with
    | Ok plan -> plan
    | Error error -> fail (Agent_core.Error.to_string (Store.core_error_of_claim_error error)) in
  let held = Store.held_context_for_resume plan ~expected in
  let unacked = Agent_core_sha256.hex "UNACKED_SOURCE" in
  check bool "unacknowledged source never becomes resume evidence" false
    (List.exists (fun (receipt : Store.held_context) ->
      receipt.context = Store.Context_block Prompt_block_id.Direct_input_source
      && receipt.sha256 = unacked) held)

let test_context_blocks_survive_fresh_retry () =
  with_fixture ~overflow_resume:true @@ fun ~run ~capture ~reports:_ ->
  let send world =
    let prompt_blocks =
      [ Prompt_block_id.Memory_os_recall, "RECALL_RETRY"
      ; Prompt_block_id.Dynamic_context, world ] in
    let before = List.length (read_requests capture) in
    successful (run ~instructions:"Keeper instructions" ~prompt_blocks
      ~world:(String.concat "\n\n" (List.map snd prompt_blocks)) ());
    read_requests capture |> List.filteri (fun i _ -> i >= before)
  in
  ignore (send "WORLD_1");
  let retried = send "WORLD_2" in
  check bool "overflowing resume omits held recall" false
    (String_util.contains_substring (turn_text retried) "RECALL_RETRY");
  let fresh = List.find (fun row -> member "method" row = `String "thread/start") retried in
  check bool "replacement thread receives recall" true
    (String_util.contains_substring
       (fresh |> member "params" |> member "developerInstructions" |> text) "RECALL_RETRY");
  check bool "settled replacement remembers the recall" false
    (String_util.contains_substring (turn_text (send "WORLD_3")) "RECALL_RETRY")

let recall_fact claim : Keeper_memory_os_types.fact =
  { claim; category = Constraint; first_seen = 1.; last_seen = 1.
  ; origin = { kind = Authored; trace_id = "recall-cycle" }
  ; basis = Observed Transcript }

let check_compaction_receipt_survives_later_request_usage ~compact_item () =
  with_fixture ~compact_resume:true ~compact_item @@ fun ~run ~capture ~reports:_ ->
  let module Memory = Keeper_memory_os_types in
  let unchanged = recall_fact "RECALL_AFTER_COMPACTION" in
  let old = recall_fact "BEFORE_CORRECTION" in
  let revised = recall_fact "AFTER_CORRECTION" in
  let named sent ~prior ~current fact =
    let known = List.map Memory.memory_id (prior @ current) in
    let _, labels = Memory.held_memory_id_prefixes ~known [Memory.memory_id fact] in
    List.exists (String_util.contains_substring sent) labels
  in
  (* Keep the estimate-only run on the undivided path. For the explicit
     compaction event, the next revision has one survivor and one correction.
     Remembering individual rows across the event would lose the survivor,
     even if the whole-block receipt was correctly cleared. *)
  let recall index =
    if not compact_item then unchanged.claim, None
    else
      let revision, facts =
        match index with
        | 0 | 1 -> 1, [unchanged; old]
        | 2 -> 2, [unchanged; revised]
        | _ -> 3, [unchanged]
      in
      let digest, parts, _ =
        Keeper_memory_digest.load_or_compile_with_emitted_facts_if_current
          ~should_cache:(fun () -> false) ~keepers_dir:(Filename.dirname capture)
          ~keeper_id:"context-fixture" ~revision ~facts
      in
      digest.rendered,
      Some { Keeper_context_assembly.memory_head = parts.inline_head
           ; memory_rows = parts.inline_rows
           ; memory_tail = parts.inline_foot }
  in
  List.iteri (fun index recall_expected ->
    let memory, memory_block = recall index in
    let prompt_blocks =
      [ Prompt_block_id.Memory_os_recall, memory
      ; Prompt_block_id.Temporal_summary, Printf.sprintf "COMPACTION_TICK_%d" index ] in
    let before = List.length (read_requests capture) in
    successful (run ~instructions:"Keeper instructions" ~prompt_blocks ?memory_block
      ~world:(String.concat "\n\n" (List.map snd prompt_blocks)) ());
    let rows = read_requests capture |> List.filteri (fun i _ -> i >= before) in
    let sent = if index = 0 then
        List.find (fun row -> member "method" row = `String "thread/start") rows
        |> member "params" |> member "developerInstructions" |> text
      else turn_text rows in
    check bool "compacted session receives recall again despite later request usage"
      recall_expected (String_util.contains_substring sent unchanged.claim);
    if compact_item then (
      check bool "the old claim only reached the initial thread" (index = 0)
        (String_util.contains_substring sent old.claim);
      check bool "the corrected claim reaches the first resume after compaction" (index = 2)
        (String_util.contains_substring sent revised.claim);
      if index = 2 then
        check bool "the correction does not name its predecessor as current" false
          (named sent ~prior:[unchanged; old] ~current:[unchanged; revised] old);
      if index = 3 then (
        let listed = named sent ~prior:[unchanged; revised] ~current:[unchanged] in
        check bool "the newly settled row is referenced after a revision" true (listed unchanged);
        check bool "a withdrawn row is never named as current" false (listed revised)));
    (* The same compaction that forgets recall preserves the standing
       developer instructions. Exercise the actual adapter wire, not just
       the held-receipt filter: #48737 must not resend the whole System on
       the following turn, or on the turn after its recall is settled. *)
    if index >= 2 then (
      let developer_messages =
        rows
        |> List.filter (fun row -> member "method" row = `String "thread/inject_items")
        |> List.concat_map (fun row -> row |> member "params" |> member "items" |> items)
        |> List.filter (fun item -> member "role" item = `String "developer")
      in
      check int "compaction preserves standing System without a new injection"
        0 (List.length developer_messages));
    if index > 0 then
      check int "compaction does not require a new thread" 1
        (List.length (List.filter (fun row -> member "method" row = `String "thread/resume") rows)))
    [true; false; true; false]

let test_compaction_receipt_survives_later_request_usage () =
  check_compaction_receipt_survives_later_request_usage ~compact_item:false ()

let test_compaction_item_invalidates_recall_without_usage_estimate () =
  check_compaction_receipt_survives_later_request_usage ~compact_item:true ()

let test_recall_lifecycle_across_native_ticks () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let module Current = Keeper_memory_os_current in
  let module Memory = Keeper_memory_os_types in
  let keepers_dir = Filename.concat (Filename.dirname capture) "recall-store" in
  Unix.mkdir keepers_dir 0o700;
  let keeper_id = "context-fixture" in
  let path = Current.path_for_keepers_dir ~keepers_dir ~keeper_id in
  let fact = recall_fact in
  let replace ?(now = 1.) expected_revision facts =
    let previous =
      match Current.read_for_keepers_dir ~keepers_dir ~keeper_id with
      | Ok p -> p
      | Error _ -> fail "fixture could not read current memory"
    in
    let revision =
      match expected_revision with
      | None -> 1
      | Some r -> r + 1
    in
    let prev_facts = match previous with None -> [] | Some s -> s.Current.facts in
    let prev_ids = List.map Memory.memory_id prev_facts in
    let next_ids = List.map Memory.memory_id facts in
    let added = List.filter (fun f -> not (List.mem (Memory.memory_id f) prev_ids)) facts in
    let removed = List.filter (fun f -> not (List.mem (Memory.memory_id f) next_ids)) prev_facts in
    let retained = List.length facts - List.length added in
    let snap : Current.t =
      { revision
      ; updated_at = now
      ; source = { kind = Librarian; trace_id = "recall-cycle" }
      ; facts
      ; change = { added; removed; retained; invalidated = [] }
      }
    in
    match Fs_compat.save_file_atomic_strict path
        (Yojson.Safe.pretty_to_string (Current.to_json snap) ^ "\n") with
    | Ok () -> ()
    | Error _ -> fail "fixture could not replace the committed memory"
  in
  let tick = ref 0 in
  let send ~changed =
    incr tick;
    let recall = Keeper_memory_os_recall.render_context ~keepers_dir ~keeper_id () in
    check bool "current memory availability is explicit" true (recall <> "");
    let clock = Printf.sprintf "CYCLE_TICK_%d" !tick in
    let prompt_blocks =
      [ Prompt_block_id.Memory_os_recall, recall
      ; Prompt_block_id.Temporal_summary, clock ] in
    let before = List.length (read_requests capture) in
    successful (run ~instructions:"Keeper instructions" ~prompt_blocks
      ~world:(String.concat "\n\n" (List.map snd prompt_blocks)) ());
    let rows = read_requests capture |> List.filteri (fun i _ -> i >= before) in
    let sent = if !tick = 1 then
        List.find (fun row -> member "method" row = `String "thread/start") rows
        |> member "params" |> member "developerInstructions" |> text
      else (
        check int "subsequent tick resumes the same session" 1
          (List.length (List.filter (fun row -> member "method" row = `String "thread/resume") rows));
        turn_text rows)
    in
    (* The model receives the encoded context envelope. Compare its text
       against the actual rendered snapshot rather than estimating tokens. *)
    let encoded = Yojson.Safe.to_string (`String recall) in
    let body = String.sub encoded 1 (String.length encoded - 2) in
    check bool (Printf.sprintf "tick %d delivers exactly when state changes" !tick)
      changed (String_util.contains_substring sent body);
    check bool "the current tick still reaches the model" true
      (String_util.contains_substring sent clock);
    recall
  in
  replace None [fact "CURRENT_FACT_A"];
  let original_file = Fs_compat.load_file path in
  let present = send ~changed:true in
  ignore (send ~changed:false);
  replace (Some 1) [fact "CURRENT_FACT_B"];
  let revised = send ~changed:true in
  check bool "revised memory changes the delivered state" true (present <> revised);
  replace (Some 2) [];
  let empty_file = Fs_compat.load_file path in
  let cleared = send ~changed:true in
  check bool "cleared snapshot carries no previous claim" false
    (String_util.contains_substring cleared "CURRENT_FACT_");
  ignore (send ~changed:false);
  write path "{broken snapshot";
  let unavailable = send ~changed:true in
  check bool "read failure is distinct from authoritative empty memory" true
    (unavailable <> cleared);
  ignore (send ~changed:false);
  write path empty_file;
  check string "recovery re-delivers the same empty snapshot" cleared (send ~changed:true);
  Unix.unlink path;
  let absent = send ~changed:true in
  check bool "missing snapshot is distinct from a failed read" true (absent <> unavailable);
  ignore (send ~changed:false);
  write path original_file;
  check string "returning to an earlier snapshot re-delivers it" present (send ~changed:true);
  (* Each Librarian pass can commit unchanged facts with a new revision/time.
     That bookkeeping and the changing clock must not append another Recall.
     This is a test horizon, not a runtime deduplication gate. *)
  for revision = 1 to 16 do
    replace ~now:(float_of_int (100 + revision)) (Some revision) [fact "CURRENT_FACT_A"];
    ignore (send ~changed:false)
  done;
  (match Keeper_official_client_session_store.load
      ~base_path:(Filename.dirname capture) ~keeper_name:keeper_id with
   | Ok (Some {context_frontier = Some frontier; _}) ->
     let contexts = List.map
       (fun (held : Keeper_official_client_session_store.held_context) -> held.context)
       frontier.held_context in
     let module Store = Keeper_official_client_session_store in
     (* The first resume refreshes the standing System (#47580) and its
        receipt is retained once across the following ticks. *)
     check int "repeated ticks retain one receipt per context identity" 3
       (List.length frontier.held_context);
     check bool
       "delivery receipts contain the standing system and the two blocks"
       true
       (List.sort_uniq Stdlib.compare contexts =
        List.sort Stdlib.compare
          [Store.Codex_system_prompt;
           Store.Context_block Prompt_block_id.Memory_os_recall;
           Store.Context_block Prompt_block_id.Temporal_summary])
   | Ok _ | Error _ -> fail "settled native session lost its context frontier")

let test_rejected_context_never_submits_turn () =
  with_fixture ~reject_context:true @@ fun ~run ~capture ~reports ->
  let attempt = run ~instructions:"Keeper current instructions" ~world:"World State: task-003 todo" () in
  check bool "context rejection is a failed turn" true (Result.is_error attempt.Keeper_codex_runtime.outcome.result);
  check bool "no model turn after rejected context" false
    (List.exists (fun row -> member "method" row = `String "turn/start") (read_requests capture));
  check int "rejected context never reports transmitted turn input" 0 (List.length !reports)

let test_cooperative_resume_sends_only_remaining_work_instruction () =
  let key = Prompt_names.keeper_official_client_resume in
  let previous = (Prompt_registry.resolve_prompt key).override_value in
  Prompt_registry.set_override key "MANAGED_RESUME {{operation_id}}" |> require;
  Fun.protect
    ~finally:(fun () -> match previous with
      | Some value -> Prompt_registry.set_override key value |> require
      | None -> Prompt_registry.clear_prompt_override key) @@ fun () ->
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let original_task = "Create the requested artifact and report its path." in
  let initial = run ~goal:original_task ~instructions:"Keeper instructions" ~world:"Original work" () in
  successful initial;
  let settled = Option.get initial.Keeper_codex_runtime.outcome.settled_session in
  let session_id, turn_id = match settled.Keeper_official_client_session_store.phase with
    | Settled settlement -> settlement.session_id, settlement.turn_id
    | _ -> fail "fixture did not settle a native thread" in
  let operation_id = Keeper_chat_operation.Operation_id.of_string "cooperative-original" |> require in
  let seed = match Keeper_semantic_execution.create
      ~id:(Keeper_execution_scope_id.direct_operation operation_id)
      ~input:(`String original_task) ~sources:[] ~now:1. with
    | Ok value -> value | Error error -> fail (Keeper_semantic_execution.error_to_string error) in
  let observed : Keeper_semantic_execution.official_client_checkpoint =
    { client_kind=settled.client_kind;runtime_id=settled.runtime_id;session_id;turn_id;
      tool_surface_sha256=settled.tool_surface_sha256;frame=seed.frame } in
  let steering = run ~instructions:"Keeper instructions" ~world:"Newer steering" () in
  successful steering;
  let checkpoint = Keeper_direct_checkpoint_continuation.For_testing.prepare_official_resume
    ~observed ~expected:steering.Keeper_codex_runtime.outcome.settled_session |> require in
  check bool "steering advances admission turn" true (not (String.equal observed.turn_id checkpoint.turn_id));
  let official_task_reference = Keeper_official_task_reference.create
    ~operation_id ~message:original_task ~original_turn:observed in
  let before = List.length (read_requests capture) in
  let goal = Keeper_direct_checkpoint_continuation.official_resume_message ~operation_id |> require in
  check string "the managed template renders the admitted operation"
    "MANAGED_RESUME cooperative-original" goal;
  let rejected = run ~official_task_reference ~official_client_continuation:checkpoint ~goal
    ~model_input_projection:(fun messages -> Ok (List.filter
      (fun (message : Agent_core.Types.message) -> message.role <> System) messages))
    ~instructions:"Keeper instructions" ~world:"Newer steering" () in
  (match rejected.Keeper_codex_runtime.outcome.result with
   | Error (Agent_core.Error.Internal detail) ->
     check string "required task mapping cannot be projected away"
       "required historical task reference was removed by model-input projection" detail
   | Error error -> fail (Agent_core.Error.to_string error)
   | Ok _ -> fail "a continuation with no historical task mapping was admitted");
  check int "rejected mapping never submits a model request" before
    (List.length (read_requests capture));
  successful (run ~official_task_reference ~official_client_continuation:checkpoint ~goal
    ~instructions:"Keeper instructions" ~world:"Newer steering" ());
  let rows = read_requests capture |> List.filteri (fun index _ -> index >= before) in
  check bool "cooperative continuation resumes the original vendor thread" true
    (List.exists (fun row -> member "method" row = `String "thread/resume") rows);
  check bool "cooperative continuation never injects old input/history again" false
    (List.exists (fun row -> let method_ = member "method" row in
      method_ = `String "thread/start" || method_ = `String "thread/inject_items") rows);
  let resume = List.find (fun row -> member "method" row = `String "thread/resume") rows |> member "params" in
  check bool "the instructions carry no task mapping" false
    (String_util.contains_substring (resume |> member "developerInstructions" |> text)
       "masc.official-client-historical-task.v1");
  let sent = turn_text rows in
  (* [Host.resume_prompt ~turn_observation:None] writes each carried message as one encoded line
     behind its role label. *)
  let historical_task = sent |> String.split_on_char '\n'
    |> List.find_map (fun line ->
      match Yojson.Safe.from_string line with
      | exception Yojson.Json_error _ -> None
      | `Assoc _ as envelope ->
        (match envelope |> member "message" |> member "content_blocks" with
         | `List ((`Assoc fields) :: _) -> (match List.assoc_opt "text" fields with
             | Some (`String encoded) -> (match Yojson.Safe.from_string encoded with
                 | `Assoc task_fields as task when List.assoc_opt "schema" task_fields =
                     Some (`String "masc.official-client-historical-task.v1") -> Some task
                 | _ -> None | exception Yojson.Json_error _ -> None)
             | Some _ | None -> None)
         | _ -> None)
      | _ -> None)
    |> function Some task -> task | None -> fail "original task text has no model-visible mapping" in
  check string "original admitted text mapped after newer steering" original_task
    (historical_task |> member "admitted_message" |> text);
  check string "historical task mapped to original operation" "cooperative-original"
    (historical_task |> member "operation_id" |> text);
  check bool "original operation identity accompanies saved turn" true
    (historical_task |> member "execution_scope"
      = Keeper_execution_scope_id.to_json (Keeper_execution_scope_id.direct_operation operation_id));
  check string "task reference retains saved vendor turn" observed.turn_id
    (historical_task |> member "original_vendor_turn" |> member "turn_id" |> text);
  check bool "the turn input ends with the continuation intent" true
    (String.ends_with ~suffix:("\n\n" ^ goal) sent);
  check bool "the turn input carries no earlier conversation" false
    (String_util.contains_substring sent "Previous completed work")

let test_continuation_resume_overflow_ends_on_a_full_thread () =
  (* A Resume's input is the same at every capacity, and a continuation may
     not move to a fresh thread, so its overflow is not retried: the thread is
     recorded full and the turn ends on the typed overflow. *)
  with_fixture ~overflow_resume:true @@ fun ~run ~capture ~reports:_ ->
  let first = run ~instructions:"Keeper instructions" ~world:"world" () in
  successful first;
  let settled = Option.get first.Keeper_codex_runtime.outcome.settled_session in
  let session_id, turn_id = match settled.Keeper_official_client_session_store.phase with
    | Settled turn -> turn.session_id, turn.turn_id | _ -> fail "initial turn not settled" in
  let operation_id = Keeper_chat_operation.Operation_id.of_string "context-shrink-original" |> require in
  let seed = match Keeper_semantic_execution.create
      ~id:(Keeper_execution_scope_id.direct_operation operation_id)
      ~input:(`String "original operation") ~sources:[] ~now:1. with
    | Ok value -> value | Error error -> fail (Keeper_semantic_execution.error_to_string error) in
  let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
    {client_kind=settled.client_kind;runtime_id=settled.runtime_id;session_id;turn_id;
     tool_surface_sha256=settled.tool_surface_sha256;frame=seed.frame} in
  let attempt = run ~official_client_continuation:checkpoint
    ~instructions:"Keeper instructions" ~world:"world" () in
  check bool "the overflow ends the turn" true
    (Result.is_error attempt.Keeper_codex_runtime.outcome.result);
  let resumes = read_requests capture |> List.filter (fun row -> member "method" row = `String "thread/resume") in
  (match resumes with
   | [resume] ->
     check string "the continuation resumed the original thread" session_id
       (resume |> member "params" |> member "threadId" |> text)
   | rows -> fail (Printf.sprintf "expected one resume and no retry, saw %d" (List.length rows)));
  match Keeper_official_client_session_store.load ~base_path:(Filename.dirname capture)
          ~keeper_name:"context-fixture"
        |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
  | Ok (Some { phase = Recovery_required { failure; _ }; _ }) ->
    check bool "the thread is recorded full, with no activity observed" true
      (failure = Keeper_official_client_session_store.(Vendor_session_full No_activity_observed))
  | Ok _ -> fail "the overflow left no recovery record"
  | Error detail -> fail detail

(* 64 messages of about 4 KiB: roughly 262 KiB of history, well inside the
   Codex request limit. *)
let large_history = List.init 64 (fun index -> Agent_core.Types.user_msg
  (Printf.sprintf "%d:%s" index (String.make 4096 'x')))

(* One settled native thread, then a Resume carrying [large_history]. Returns
   the Resume attempt and the requests it wrote. [start] and [resume] are the
   fixture's [run] already applied, so its optional arguments stay known. *)
let resume_large_history ~capture ~start ~resume =
  let first = start () in
  successful first;
  let settled = Option.get first.Keeper_codex_runtime.outcome.settled_session in
  let session_id, turn_id = match settled.Keeper_official_client_session_store.phase with
    | Settled turn -> turn.session_id, turn.turn_id | _ -> fail "initial turn not settled" in
  let operation_id = Keeper_chat_operation.Operation_id.of_string "prompt-limit-original" |> require in
  let seed = match Keeper_semantic_execution.create
      ~id:(Keeper_execution_scope_id.direct_operation operation_id)
      ~input:(`String "original operation") ~sources:[] ~now:1. with
    | Ok value -> value | Error error -> fail (Keeper_semantic_execution.error_to_string error) in
  let checkpoint : Keeper_semantic_execution.official_client_checkpoint =
    {client_kind=settled.client_kind;runtime_id=settled.runtime_id;session_id;turn_id;
     tool_surface_sha256=settled.tool_surface_sha256;frame=seed.frame} in
  let before = List.length (read_requests capture) in
  let attempt = resume checkpoint in
  attempt, read_requests capture |> List.filteri (fun index _ -> index >= before)

let params_of method_ rows =
  List.filter (fun row -> member "method" row = `String method_) rows
  |> List.map (member "params")

let turn_input params = params |> member "input" |> items |> List.hd |> member "text" |> text

(* Two fixtures live under different temporary roots; anything that names the
   root is compared with the root taken out. *)
let without_root ~capture value =
  let root = Filename.dirname capture in
  let root_length = String.length root in
  let buffer = Buffer.create (String.length value) in
  let rec copy index =
    if index >= String.length value then ()
    else if index + root_length <= String.length value
         && String.equal (String.sub value index root_length) root
    then (Buffer.add_string buffer "<root>"; copy (index + root_length))
    else (Buffer.add_char buffer value.[index]; copy (index + 1))
  in
  copy 0;
  Buffer.contents buffer

let test_start_carries_the_range_not_the_whole_history () =
  (* A fresh thread is seeded with the carried range the other official
     clients send, not with every message the keeper holds. The history is
     inside the request limit, so no byte window cuts anything and only the
     range can bound the seed. The last completed turn ended at atom 60, so the range
     is atoms 60..63. *)
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  successful
    (run ~initial_messages:large_history
       ~turn_start:(Keeper_carried_front.Turn_boundary { end_atom = 60 })
       ~instructions:"Keeper instructions" ~world:"world" ());
  match params_of "thread/inject_items" (read_requests capture) with
  | [injected] ->
    let seeded =
      injected |> member "items" |> items |> List.map Yojson.Safe.to_string
    in
    let carries index =
      List.exists
        (fun item -> String_util.contains_substring item (Printf.sprintf "\"%d:xxxx" index))
        seeded
    in
    check (list bool) "atoms 60..63 are seeded" [ true; true; true; true ]
      (List.map carries [ 60; 61; 62; 63 ]);
    check bool "nothing before the range is seeded" false (carries 59 || carries 0);
    check int "only the range goes" 4 (List.length seeded)
  | rows -> fail (Printf.sprintf "expected one inject_items request, saw %d" (List.length rows))

let resume_wire () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let attempt, rows = resume_large_history ~capture
    ~start:(fun () -> run ~instructions:"Keeper instructions" ~world:"world" ())
    ~resume:(fun checkpoint -> run ~initial_messages:large_history
      ~official_client_continuation:checkpoint
      ~instructions:"Keeper instructions" ~world:"world" ()) in
  successful attempt;
  match params_of "thread/resume" rows, params_of "turn/start" rows with
  | [resume], [turn] ->
    let instructions = resume |> member "developerInstructions" |> text in
    instructions,
    [ without_root ~capture instructions; without_root ~capture (turn_input turn) ]
  | resumes, turns ->
    fail (Printf.sprintf "expected one Resume, saw %d resumes and %d turns"
      (List.length resumes) (List.length turns))

let snapshot_carries kept index =
  List.exists
    (fun item ->
       String_util.contains_substring (Yojson.Safe.to_string item)
         (Printf.sprintf "\"%d:xxxx" index))
    kept

(* The composition both modes share, driven directly. *)
let carried_indices messages =
  List.filter_map
    (fun (message : Agent_core.Types.message) ->
       match message.content with
       | [ Agent_core.Types.Text text ] ->
         (match String.index_opt text ':' with
          | Some colon -> int_of_string_opt (String.sub text 0 colon)
          | None -> None)
       | _ -> None)
    messages

let carried ?carried_front_seed ?librarian_front
    ?(capacity_bytes = Keeper_codex_runtime.For_testing.unbounded_capacity_bytes) turn_start =
  match
    Keeper_codex_runtime.For_testing.carried_projection ~input_source:(Masc.Keeper_request_source.Keeper_history { trace_id = "context-fixture" })
      ~capacity_bytes ?carried_front_seed ?librarian_front ~turn_start
      ~keeper_name:"context-fixture" ~runtime_id:"codex.context-fixture" large_history
  with
  | Ok messages -> carried_indices messages
  | Error error -> fail (Agent_core.Error.to_string error)

let test_a_resume_overflow_retries_with_the_whole_range () =
  (* A Resume sends no history, so its overflow says the thread is full, not
     that the range is too large. The fresh thread that retries it carries
     the whole range, atoms 60..63, not half of it. *)
  with_fixture ~overflow_resume:true @@ fun ~run ~capture ~reports:_ ->
  let turn_start = Keeper_carried_front.Turn_boundary { end_atom = 60 } in
  successful (run ~initial_messages:large_history ~turn_start
    ~instructions:"Keeper instructions" ~world:"world" ());
  let before = List.length (read_requests capture) in
  successful (run ~initial_messages:large_history ~turn_start
    ~instructions:"Keeper instructions" ~world:"world" ());
  let rows = read_requests capture |> List.filteri (fun index _ -> index >= before) in
  (match params_of "thread/resume" rows, params_of "thread/start" rows with
   | [_], [_] -> ()
   | resumes, starts ->
     fail (Printf.sprintf "expected a Resume then a fresh Start, saw %d resumes and %d starts"
       (List.length resumes) (List.length starts)));
  match params_of "thread/inject_items" rows with
  | [injected] ->
    let seeded = injected |> member "items" |> items in
    check (list bool) "the retry carries atoms 60..63" [ true; true; true; true ]
      (List.map (snapshot_carries seeded) [ 60; 61; 62; 63 ])
  | injected ->
    fail (Printf.sprintf "expected one retry injection, saw %d" (List.length injected))

(* The reader has the beginning of an answer when the overflow arrives. A
   smaller retry would answer that reader a second time. *)
let test_an_overflow_after_shown_text_is_not_sent_again () =
  with_fixture ~overflow_resume:true @@ fun ~run:_ ~capture ~reports:_ ->
  let base_path = Filename.dirname capture in
  let env = match Eio_context.get_env_opt () with
    | Some env -> env | None -> fail "fixture Eio environment is missing" in
  let shown = Buffer.create 32 in
  let turn () = Eio.Switch.run (fun sw ->
    Keeper_turn_driver.run_named
      ~input_source:(Keeper_request_source.Keeper_history {trace_id="context-fixture"})
      ~raw_trace:None ~walk_owner:Keeper_walk_owner.One_shot_walk
      ~runtime_id:"main" ~keeper_name:"context-fixture" ~base_path
      ~media_store:(Tool_blob_media_store.of_base_path ~base_path)
      ~goal:"Return the fixture marker." ~system_prompt:"Keeper instructions"
      ~tools:[] ~agent_core_tools:[]
      ~initial_messages:[Agent_core.Types.user_msg "Previous completed work"]
      ~context:(Agent_core.Context.create ())
      ~on_event:(function
        | Agent_core.Types.ContentBlockDelta { delta = TextDelta text; _ } ->
          Buffer.add_string shown text
        | _ -> ())
      ~sw ~net:env#net ()) in
  (match turn () with Ok _ -> () | Error error -> fail (Agent_core.Error.to_string error));
  write (capture ^ ".text-first") "";
  Buffer.clear shown;
  let before = List.length (read_requests capture) in
  let result = turn () in
  let rows = read_requests capture |> List.filteri (fun index _ -> index >= before) in
  check string "the reader was shown one beginning" "The answer begins" (Buffer.contents shown);
  check int "the turn went out once" 1 (List.length (params_of "turn/start" rows));
  (match result with
   | Ok _ -> fail "a second answer followed the shown text"
   | Error error ->
     (match Keeper_internal_error.classify_masc_internal_error error with
      | Some (Keeper_internal_error.Provider_attempt_effect_fenced { effect_disposition; _ }) ->
        check string "nobody can say that nothing happened" "observation_unavailable"
          (Keeper_provider_attempt_effect.to_string effect_disposition)
      | Some _ | None -> fail (Agent_core.Error.to_string error)));
  match Keeper_official_client_session_store.load ~base_path ~keeper_name:"context-fixture"
        |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
  | Ok (Some { phase = Recovery_required { failure; _ }; _ }) ->
    check bool "the next turn is not cut to the least input" true
      (failure = Keeper_official_client_session_store.(Input_rejected Effect_fenced))
  | Ok _ -> fail "the overflow left no recovery record"
  | Error detail -> fail detail

let test_a_ceiling_cuts_inside_the_range () =
  (* Room for the omission preamble and two of the ~4 KiB messages: the
     ceiling cuts deeper than the range's own front at atom 60, and
     the later front wins. *)
  let measure message = String.length (Keeper_official_client_host.encode_history_message message) in
  let framing =
    match Runtime_model_input_tail_window.minimum_capacity_bytes
      (Runtime_model_input_tail_window.measure_history
         ~measure_message_bytes:measure large_history) with
    | Some bytes -> bytes
    | None -> fail "a history this long has a framed floor"
  in
  let capacity_bytes =
    framing + measure (List.nth large_history 62) + measure (List.nth large_history 63)
  in
  check (list int) "the ceiling keeps the newest two" [ 62; 63 ]
    (carried ~capacity_bytes
       (Keeper_carried_front.Turn_boundary { end_atom = 60 }))

let test_the_overflow_floor_does_not_restore_the_newest_atom () =
  (* A typed overflow can narrow past the last atom. Reapplying the carried
     start after this cut would resend exactly the atom the client refused. *)
  let measure message =
    String.length (Keeper_official_client_host.encode_history_message message)
  in
  let floor =
    match
      Runtime_model_input_tail_window.minimum_capacity_bytes
        (Runtime_model_input_tail_window.measure_history
           ~measure_message_bytes:measure large_history)
    with
    | Some bytes -> bytes
    | None -> fail "the rejected history must have a smaller floor"
  in
  check (list int) "the floor carries no conversation atom" []
    (carried ~capacity_bytes:floor
       (Keeper_carried_front.Turn_boundary { end_atom = 60 }))

let test_an_unknown_turn_start_carries_the_newest_atom () =
  check (list int) "the newest atom alone" [ 63 ]
    (carried (Keeper_carried_front.Turn_boundary_unknown { reason = "fixture" }))

let test_completion_projection_failure_prevents_native_request () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let refusal = Agent_core.Error.Internal "explicit completion projection refusal" in
  let attempt = run ~input_source:Keeper_request_source.(Sessionless Completion_review)
      ~model_input_projection:(fun _ -> Error refusal)
      ~instructions:"Review the supplied evidence." ~world:"" () in
  (match attempt.Keeper_codex_runtime.outcome.result with
   | Error error -> check bool "the exact typed projection failure propagates" true (error=refusal)
   | Ok _ -> fail "a refused completion projection reached execution");
  check int "no provider request follows a refused projection" 0
    (List.length (read_requests capture))

let test_resume_sends_no_history () =
  (* The thread already holds the conversation. Neither the instructions nor
     the turn input carry any of it. *)
  let _, wire = resume_wire () in
  List.iter (fun sent ->
    check bool "no history message is sent" false
      (String_util.contains_substring sent "xxxx")) wire

let argument_exchange id input =
  let open Agent_core.Types in
  [make_message ~role:Assistant [ToolUse {id;name="record";input}];
   make_message ~role:Tool ~tool_call_id:id
     [ToolResult {tool_use_id=id;content="done";outcome=Tool_succeeded;json=None;content_blocks=None}]]

let argument_reader base_path =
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

let argument_input id rows =
  let blocks = params_of "thread/inject_items" rows
    |> List.concat_map (fun params -> params |> member "items" |> items)
    |> List.concat_map (fun item -> item |> member "content" |> items)
    |> List.concat_map (fun block -> block |> member "text" |> text
      |> Yojson.Safe.from_string |> member "message" |> member "content_blocks" |> items) in
  match List.find_opt (fun block -> member "type" block=`String "tool_use"
    && member "id" block=`String id) blocks with
  | Some block -> member "input" block
  | None -> fail ("missing actual injected tool call " ^ id)

let argument_fixture capture =
  (* Derive payload size from [Tool_blob_store.preview_max] so a normalized
     reference strictly shrinks the serialized argument on the wire (#54361
     raised [preview_max] from 200 bytes to 4 KiB). *)
  let payload_bytes = Tool_blob_store.preview_max * 2 in
  let old = `Assoc ["command",`String (String.make payload_bytes 'a')] in
  let current = `Assoc ["command",`String (String.make payload_bytes 'c')] in
  let seed = Agent_core.Types.user_msg "Earlier decision" :: argument_exchange "old" old in
  let history = seed @ [Agent_core.Types.user_msg "Current decision"] @ argument_exchange "current" current in
  let boundary = Keeper_carried_front.Turn_boundary
    {end_atom=snd (Runtime_model_input_tail_window.annotate seed)} in
  (* Official clients send this projected current goal separately. Requiring
     it after the history prefix would disable otherwise valid arguments. *)
  let replay_prefix = Keeper_replay_prefix.media_degraded_with_current_input
    ~canonical_prefix:seed ~dispatch_prefix:seed
    ~canonical_input:(Agent_core.Types.user_msg "Original media goal")
    ~dispatch_input:(Agent_core.Types.user_msg "Projected media goal") in
  check bool "full checkpoint authority still requires the current input" true
    (Result.is_error (Keeper_replay_prefix.restore_messages replay_prefix history));
  let base_path = Filename.dirname capture in
  let source () = Keeper_official_client_host.create_argument_source
    ~base_path ~keeper_name:"context-fixture"
    ~seed:(Some seed) ~replay_prefix ~turn_start:boundary in
  let librarian_front = Keeper_turn_continuity.Covered { Keeper_turn_continuity.end_atom = 1; working_state = None } in
  old,current,history,boundary,source,librarian_front,argument_reader base_path

let test_completed_arguments_cross_start_resume_and_reseed ~overflow_resume () =
  with_fixture ~overflow_resume @@ fun ~run ~capture ~reports ->
  let old,current,history,turn_start,source,librarian_front,reader = argument_fixture capture in
  let raw = List.map Agent_core.Checkpoint.message_to_json history in
  let send () = run ?argument_source:(source ()) ~tools:[reader]
    ~initial_messages:history ~turn_start ~librarian_front
    ~instructions:"Keeper instructions" ~world:"world" () in
  successful (send ());
  let input = argument_input "old" (read_requests capture) in
  let reference = match Tool_output.normalized_artifact_ref_of_json input with
    | Tool_output.Decoded_normalized_artifact_ref reference -> reference
    | Tool_output.Not_normalized_artifact_ref | Invalid_normalized_artifact_ref _ ->
      fail "actual Codex Start did not inject a normalized argument reference" in
  check bool "current arguments remain exact on the actual writer" true
    (argument_input "current" (read_requests capture)=current);
  let recovered = Buffer.create reference.bytes in
  let rec read offset =
    let output = match Agent_core.Tool.execute reader
      (`Assoc ["sha256",`String (Agent_core_sha256.to_hex reference.sha256);"offset",`Int offset]) with
      | Ok output -> output | Error error -> fail error.message in
    let page = Yojson.Safe.from_string output.content in
    let contents = page |> member "content" |> text in
    let contents = match page |> member "encoding" |> text with
      | "utf-8" -> contents | "base64" -> Base64.decode_exn contents
      | other -> fail ("unknown reader encoding " ^ other) in
    Buffer.add_string recovered contents;
    if not (Yojson.Safe.Util.to_bool (member "eof" page)) then
      read (Yojson.Safe.Util.to_int (member "next_offset" page)) in
  read 0;
  check string "actual canonical reader restores original JSON"
    (Yojson.Safe.to_string old) (Buffer.contents recovered);
  let store = Tool_blob_store.create ~base_path:(Filename.dirname capture) in
  (match Tool_blob_store.delete_unused store ~sha256:reference.sha256 ~unused_since:Float.infinity with
   | Ok (Tool_blob_store.Deleted _) -> () | Ok Tool_blob_store.Kept -> fail "Start blob was absent"
   | Error _ -> fail "cannot remove fixture blob before Resume");
  write capture "";
  successful (send ());
  let rows = read_requests capture in
  check int "the next request really resumed" 1 (List.length (params_of "thread/resume" rows));
  if overflow_resume then (
    check bool "fresh overflow retry re-materializes the old input" true
      (argument_input "old" rows=input);
    match Tool_blob_store.fetch store ~sha256:reference.sha256 with
    | Ok (Some bytes) -> check string "fresh retry restored the exact blob" (Yojson.Safe.to_string old) bytes
    | Ok None | Error _ -> fail "fresh retry did not store its transmitted argument")
  else (
    check int "Resume injects no history" 0 (List.length (params_of "thread/inject_items" rows));
    (match Tool_blob_store.fetch store ~sha256:reference.sha256 with
     | Ok None -> () | Ok (Some _) | Error _ -> fail "Resume touched an unmaterialized argument");
    check bool "history remains held by the client" true
      (match !reports with Keeper_official_client_host.Held_by_client_session::_ -> true | _ -> false));
  check bool "the canonical source stays unchanged" true
    (List.map Agent_core.Checkpoint.message_to_json history=raw)

let test_argument_projection_requires_the_prepared_reader ~disabled () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let old,_,history,turn_start,source,librarian_front,reader = argument_fixture capture in
  successful (run ?argument_source:(source ()) ~tools:(if disabled then [reader] else [])
    ?tool_choice:(if disabled then Some Agent_core.Types.None_ else None)
    ~initial_messages:history ~turn_start ~librarian_front
    ~instructions:"Keeper instructions" ~world:"world" ());
  check bool "actual tool surface keeps the original input" true
    (argument_input "old" (read_requests capture)=old);
  check bool "ineligible arguments create no blob directory" false
    (Sys.file_exists (Tool_blob_store.root_dir
      (Tool_blob_store.create ~base_path:(Filename.dirname capture))))

let test_argument_projection_keeps_exact_history_prefix_guards () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let old,_,history,turn_start,source,librarian_front,reader = argument_fixture capture in
  let changed = Agent_core.Types.user_msg "Unrelated source" :: List.tl history in
  successful (run ?argument_source:(source ()) ~tools:[reader]
    ~initial_messages:changed ~turn_start ~librarian_front
    ~instructions:"Keeper instructions" ~world:"world" ());
  check bool "a mismatched history cannot borrow raw argument authority" true
    (argument_input "old" (read_requests capture)=old)

let test_checkpoint_preserves_receipt_across_session_replacement () =
  with_fixture ~checkpoint_tool:true @@ fun ~run ~capture ~reports:_ ->
  let base_path = Filename.dirname capture and keeper_name = "context-fixture" in
  let config = Workspace.default_config base_path in
  Masc_test_deps.declare_fixture_keeper ~base_path ~sandbox_image:"base"
    ~sandbox_profile:(Some Keeper_types_profile.Docker) keeper_name;
  let meta = Masc_test_deps.meta_of_json_fixture (`Assoc ["name", `String keeper_name])
    |> require |> Keeper_meta_contract.effective_meta_result ~base_path |> require in
  ignore (Keeper_meta_store.replace_snapshot config meta |> require);
  ignore (Keeper_registry.register_offline ~base_path keeper_name meta);
  Fun.protect ~finally:(fun () -> Keeper_registry.For_testing.unregister ~base_path keeper_name)
    (fun () ->
      let original : Keeper_client_tool_outbox.receipt =
        {thread_id="previous-session";turn_id="original-turn";call_id="original-call";
         tool_name="Execute";arguments=Keeper_client_tool_outbox.Known (`Assoc ["command",`String "original-effect-no-replay"]);
         response=`String "original-private-result-after-session-replacement"} in
      Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name original |> require;
      let load () = Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt |> require in
      let original_id = match Keeper_client_tool_outbox.receipt_ids (load ()) with
        | [id] -> id | _ -> fail "expected the original committed receipt" in
      Keeper_client_tool_outbox_wake.notify ~base_path ~keeper_name
      |> Result.map_error Keeper_client_tool_outbox_wake.notify_error_to_string |> require;
      let intake () =
        let env = Option.get (Eio_context.get_env_opt ()) in
        Eio.Switch.run (fun sw ->
          let ctx : _ Keeper_types_profile.context =
            {config;agent_name="receipt-checkpoint-fixture";sw;clock=env#clock;
             proc_mgr=None;net=None;
             publication_recovery_provider=Masc_test_deps.non_runtime_publication_recovery_provider} in
          Keeper_heartbeat_stimulus_intake.heartbeat_event_intake
            ~ctx ~meta_after_triage:meta) in
      let admitted = (intake ()).source_batch |> Keeper_heartbeat_source_batch.selections in
      check int "real intake admits the original receipt" 1 (List.length admitted);
      let calls = ref 0 in
      let tool = Agent_core.Tool.create ~name:"CheckpointFixture"
        ~description:"Settle independent work before yielding" ~parameters:[]
        (fun _ -> incr calls; Ok {Agent_core.Types.content="independent-result";
                                 content_blocks=None;_meta=None}) in
      let stop : Keeper_official_client_host.host_stop =
        Terminal_tool_boundary {tool_name="CheckpointFixture";outcome=Durable_stimulus_deferred} in
      let attempt = run ~tools:[tool]
        ~on_official_client_tool_boundary:(fun ~tool_name:_ -> Ok (Some stop))
        ~instructions:"Read the original result without replaying its effect." ~world:"before checkpoint" () in
      let result = match attempt.Keeper_codex_runtime.outcome.result with
        | Ok result -> result | Error error -> fail (Agent_core.Error.to_string error) in
      (match result.stop_reason with
       | Yielded_to_durable_stimulus _ -> ()
       | Completed _ | Rolled_over _ | InputRequired _ ->
         fail "the production adapter must project the checkpoint");
      check int "the independent tool ran once" 1 !calls;
      Keeper_heartbeat_loop.For_testing.retain_checkpoint_continuations
        ~base_path ~keeper_name admitted |> require;
      Keeper_event_queue_persistence.For_testing.reset_snapshot_cache_for_testing ();
      check bool "host checkpoint retains original result bytes" true
        (Keeper_client_tool_outbox.contains_receipt (load ()) ~receipt_id:original_id);
      Keeper_official_client_session_store.clear_then ~base_path ~keeper_name (fun () -> ()) |> require;
      let replacement = intake () in
      check bool "session replacement does not withdraw original input" true
        (List.exists (fun (s : Keeper_event_queue_state.pending_selection) ->
           match s.source.payload with
           | Keeper_event_queue.Tool_result_ready ready -> String.equal ready.tr_receipt_id original_id
           | _ -> false)
           (Keeper_heartbeat_source_batch.selections replacement.source_batch));
      let before = List.length (read_requests capture) in
      successful (run ~tools:[tool] ~instructions:"Continue from the retained original result."
        ~world:"replacement session" ());
      let sent = read_requests capture |> List.filteri (fun i _ -> i >= before) in
      check bool "replacement starts a fresh vendor session" true
        (List.exists (fun row -> member "method" row=`String "thread/start") sent);
      let encoded = Yojson.Safe.to_string (`List sent) in
      List.iter (fun value -> check bool "fresh consumer receives exact original data" true
        (String_util.contains_substring encoded value))
        ["original-effect-no-replay";"original-private-result-after-session-replacement"];
      check int "completed replacement acknowledges loaded receipts" 0
        (List.length (Keeper_client_tool_outbox.receipt_ids (load ())));
      let original_hint = Keeper_registry_event_queue.pending_selections_result ~base_path keeper_name
        |> require |> List.find (fun (s : Keeper_event_queue_state.pending_selection) ->
             match s.source.payload with
             | Keeper_event_queue.Tool_result_ready ready -> String.equal ready.tr_receipt_id original_id
             | _ -> false) in
      (match Keeper_heartbeat_stimulus_intake.reconcile_spent_selection
         ~config ~keeper_name original_hint |> require with
       | Tool_result_hint_retired -> ()
       | Selection_actionable | Spent_grant_replay_acknowledged | Absent_grant_retired _ ->
         fail "completed receipt consumption must retire its exact hint");
      check int "replacement never re-executes the original or independent effect" 1 !calls)

(* RFC retained-results-carrier-shrinks-to-an-address §12: the fixture refuses
   a turn whose thread took in more than this many bytes of injected items
   since it started, as a model window would. Six retained receipts of about
   4 KB exceed it inline; their address form does not. *)
let carrier_window_bytes = 16_000

let retained_label index = Printf.sprintf "RETAINED-%d-" index

let retained_indices = List.init 6 Fun.id

let retain_overflow_receipts ~base_path ~keeper_name =
  List.iter (fun index ->
    Keeper_client_tool_outbox.retain ~origin:(Keeper_continuation_channel.unrouted "test receipt") ~base_path ~keeper_name
      {thread_id="overflow-thread";turn_id="overflow-turn";
       call_id=Printf.sprintf "overflow-call-%d" index;tool_name="Read";
       arguments=Keeper_client_tool_outbox.Known (`String "no-effect-replay");
       response=`String (retained_label index ^ String.make 4096 'r')} |> require)
    retained_indices

let pending_receipts ~base_path ~keeper_name =
  Keeper_client_tool_outbox.load ~base_path ~keeper_name ~viewer:Keeper_client_tool_outbox.Every_receipt |> require

(* The text an Inline request carries, and the address the switch names. *)
let inline_carrier ~base_path ~keeper_name =
  String.concat "\n\n"
    (Keeper_client_tool_outbox.developer_context (pending_receipts ~base_path ~keeper_name))

let held_blob ~base_path sha256 =
  match Tool_blob_store.fetch (Tool_blob_store.create ~base_path) ~sha256 with
  | Ok held -> held
  | Error error -> fail (Tool_blob_store.fetch_error_to_string error)

let carries_each_receipt text = List.for_all (fun index ->
  String_util.contains_substring text (retained_label index)) retained_indices

let carries_no_receipt text = not (List.exists (fun index ->
  String_util.contains_substring text (retained_label index)) retained_indices)

(* #49634 on the Codex lane: the first typed overflow switches the run's
   carrier to the address form and the run starts again at the same
   capacity; the Completed turn acknowledges every receipt the run loaded. *)
let test_retained_receipts_go_by_address_after_a_codex_overflow () =
  with_fixture ~overflow_over_injected_bytes:carrier_window_bytes @@ fun ~run ~capture ~reports:_ ->
  let base_path = Filename.dirname capture and keeper_name = "context-fixture" in
  retain_overflow_receipts ~base_path ~keeper_name;
  let inline = inline_carrier ~base_path ~keeper_name in
  let sha256 = Agent_core_sha256.digest_string inline in
  successful (run ~instructions:"Keeper instructions" ~world:"world" ());
  let rows = read_requests capture in
  check int "the refused Start and its retry each start a thread" 2
    (List.length (params_of "thread/start" rows));
  match List.map Yojson.Safe.to_string (params_of "thread/inject_items" rows) with
  | [refused; retried] ->
    check bool "the refused Start carried every receipt inline" true
      (carries_each_receipt refused);
    check bool "the retry carries no receipt inline" true (carries_no_receipt retried);
    check bool "the retry's injected items are strictly smaller" true
      (String.length retried < String.length refused);
    check bool "the retry names the blob of the inline text" true
      (String_util.contains_substring retried (Agent_core_sha256.to_hex sha256));
    check (option string) "the blob holds the inline text" (Some inline)
      (held_blob ~base_path sha256);
    check bool "a run offered no reader says it cannot read the receipts" true
      (String_util.contains_substring retried "cannot read the receipts");
    check int "the completed retry acknowledges every loaded receipt" 0
      (List.length (Keeper_client_tool_outbox.receipt_ids
         (pending_receipts ~base_path ~keeper_name)))
  | injected ->
    fail (Printf.sprintf "expected the refused and the retried injection, saw %d"
      (List.length injected))

(* A Resume refused on the retained receipts goes again as a fresh Start
   (the vendor thread holds the refused items), and that Start carries the
   address form. *)
let test_codex_resume_overflow_restarts_with_the_address_form () =
  with_fixture ~overflow_over_injected_bytes:carrier_window_bytes @@ fun ~run ~capture ~reports:_ ->
  let base_path = Filename.dirname capture and keeper_name = "context-fixture" in
  successful (run ~instructions:"Keeper instructions" ~world:"world" ());
  retain_overflow_receipts ~base_path ~keeper_name;
  let inline = inline_carrier ~base_path ~keeper_name in
  let sha256 = Agent_core_sha256.digest_string inline in
  let before = List.length (read_requests capture) in
  successful (run ~instructions:"Keeper instructions" ~world:"world" ());
  let rows = read_requests capture |> List.filteri (fun index _ -> index >= before) in
  (match params_of "thread/resume" rows, params_of "thread/start" rows with
   | [_], [_] -> ()
   | resumes, starts ->
     fail (Printf.sprintf "expected a Resume then a fresh Start, saw %d resumes and %d starts"
       (List.length resumes) (List.length starts)));
  match List.map Yojson.Safe.to_string (params_of "thread/inject_items" rows) with
  | [refused; restarted] ->
    check bool "the refused Resume carried every receipt inline" true
      (carries_each_receipt refused);
    check bool "the fresh Start carries no receipt inline" true
      (carries_no_receipt restarted);
    check bool "the fresh Start names the blob of the inline text" true
      (String_util.contains_substring restarted (Agent_core_sha256.to_hex sha256));
    check (option string) "the blob holds the inline text" (Some inline)
      (held_blob ~base_path sha256);
    check int "the completed Start acknowledges every loaded receipt" 0
      (List.length (Keeper_client_tool_outbox.receipt_ids
         (pending_receipts ~base_path ~keeper_name)))
  | injected ->
    fail (Printf.sprintf "expected the refused and the restarted injection, saw %d"
      (List.length injected))

(* A Start that takes the place of a session refused for its size carries the
   address form in its first request: the fixture refuses the inline form, so
   one thread and one injection show the switch came before any refusal (RFC
   retained-results-carrier-shrinks-to-an-address 5.5). The record is the one
   a Gate continuation's refused resume leaves ([session_failure_of_attempt]),
   which the retained receipts that resume injected can cause. *)
let test_a_codex_start_superseding_a_size_refusal_carries_the_address_form () =
  with_fixture ~overflow_over_injected_bytes:carrier_window_bytes @@ fun ~run ~capture ~reports:_ ->
  let module Store = Keeper_official_client_session_store in
  let base_path = Filename.dirname capture and keeper_name = "context-fixture" in
  let now = Time_compat.now () in
  let claimed =
    Store.claim ~base_path ~keeper_name ~expected:None ~client_kind:Store.Codex
      ~owner_epoch:(Store.process_epoch ()) ~runtime_id:"codex.context-fixture"
      ~tool_surface_sha256:(Agent_core_sha256.digest_string "fenced-surface")
      ~updated_at:now
    |> require in
  let (_ : Store.t) =
    Store.require_recovery ~base_path ~keeper_name ~expected:claimed
      ~failure:(Store.Vendor_session_full Store.Activity_observed)
      ~detail:"the continuation's resume overflowed after a tool effect" ~required_at:now
    |> require in
  retain_overflow_receipts ~base_path ~keeper_name;
  let inline = inline_carrier ~base_path ~keeper_name in
  let sha256 = Agent_core_sha256.digest_string inline in
  successful (run ~instructions:"Keeper instructions" ~world:"world" ());
  let rows = read_requests capture in
  check int "the superseding Start is not refused" 1
    (List.length (params_of "thread/start" rows));
  match List.map Yojson.Safe.to_string (params_of "thread/inject_items" rows) with
  | [started] ->
    check bool "the superseding Start carries no receipt inline" true
      (carries_no_receipt started);
    check bool "the superseding Start names the blob of the inline text" true
      (String_util.contains_substring started (Agent_core_sha256.to_hex sha256));
    check (option string) "the blob holds the inline text" (Some inline)
      (held_blob ~base_path sha256);
    check int "the completed Start acknowledges every loaded receipt" 0
      (List.length (Keeper_client_tool_outbox.receipt_ids
         (pending_receipts ~base_path ~keeper_name)))
  | injected ->
    fail (Printf.sprintf "expected the one injection of the superseding Start, saw %d"
      (List.length injected))

(* #210 #2: Codex must NOT commit a compaction anchor when Resume overflows and
   the fresh Start keeps 100% of offered history (dropped_atoms = 0), and MUST
   commit strictly over the evicted prefix when Start actually drops atoms. *)
let test_codex_overflow_anchor_commits_only_on_actual_eviction () =
  let small_history =
    [ { Agent_core.Types.origin = Llm_provider.Types.Conversation
      ; role = User
      ; content = [ Text "small-0:hello" ]
      ; name = None; tool_call_id = None; metadata = []
      }
    ; { Agent_core.Types.origin = Llm_provider.Types.Conversation
      ; role = Assistant
      ; content = [ Text "small-1:world" ]
      ; name = None; tool_call_id = None; metadata = []
      }
    ]
  in
  (* Case 1: Resume overflows -> fresh Start keeps all 2 atoms (dropped_atoms = 0) -> NO anchor. *)
  (with_fixture ~overflow_resume:true @@ fun ~run ~capture ~reports:_ ->
   let base_path = Filename.dirname capture and keeper_name = "context-fixture" in
   let turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 } in
   successful (run ~initial_messages:small_history ~turn_start
     ~instructions:"Keeper instructions" ~world:"world" ());
   successful (run ~initial_messages:small_history ~turn_start
     ~instructions:"Keeper instructions" ~world:"world" ());
   let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
   match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
   | Ok None -> ()
   | Ok (Some anchor) ->
     failf "unexpected compaction anchor committed with 0 dropped atoms: covers=%s"
       (Keeper_compaction_atom.coverage_to_string anchor.coverage)
   | Error err -> fail (Keeper_compaction.store_error_to_string err));
  (* Case 2: Start overflows when injected bytes exceed threshold -> shrinks and drops oldest
     prefix -> anchor committed strictly over the evicted prefix (never kept tail turns). *)
  let eight_msgs =
    List.init 8 (fun idx ->
      { Agent_core.Types.origin = Llm_provider.Types.Conversation
      ; role = if idx mod 2 = 0 then User else Assistant
      ; content = [ Text (Printf.sprintf "%d:%s" idx (String.make 2048 'x')) ]
      ; name = None; tool_call_id = None; metadata = []
      })
  in
  (* 8 messages * ~2 KiB ~= 16 KiB; cap at 12 KiB so Attempt 1 overflows and Attempt 2 keeps
     a strict suffix (dropping older atoms). *)
  with_fixture ~overflow_over_injected_bytes:12_000 @@ fun ~run ~capture ~reports ->
  let base_path = Filename.dirname capture and keeper_name = "context-fixture" in
  let turn_start = Keeper_carried_front.Turn_boundary { end_atom = 0 } in
  successful (run ~initial_messages:eight_msgs ~turn_start
    ~instructions:"Keeper instructions" ~world:"world" ());
  let kept_atoms =
    match !reports with
    | Keeper_official_client_host.Whole_input_transmitted msgs :: _ ->
      let non_preamble =
        List.filter
          (fun m -> not (Runtime_model_input_tail_window.is_synthetic_preamble m))
          msgs
      in
      check bool "shrunk Codex Start carries compaction anchor" true
        (List.exists Runtime_model_input_tail_window.is_compaction_anchor msgs);
      snd (Runtime_model_input_tail_window.annotate non_preamble)
    | _ -> fail "expected Whole_input_transmitted for shrunk Codex Start"
  in
  let dropped_atoms = 8 - kept_atoms in
  check bool "Codex real eviction dropped strictly between 1 and 7 atoms" true
    (dropped_atoms > 0 && dropped_atoms < 8);
  let keepers_dir = Config_dir_resolver.keepers_dir_for_base_path ~base_path in
  match Keeper_compaction.latest_anchor ~keepers_dir ~keeper_id:keeper_name with
  | Ok (Some anchor) ->
    check bool
      (Printf.sprintf "Codex coverage (%s) ends at the last evicted atom (leading/%d)"
         (Keeper_compaction_atom.coverage_to_string anchor.coverage)
         (dropped_atoms - 1))
      true
      (anchor.coverage.through
       = Some (Keeper_compaction_atom.Through_leading (dropped_atoms - 1)));
    let anchor_text =
      Agent_core.Types.text_of_message (Keeper_compaction.anchor_to_message anchor)
    in
    check bool "Codex evicted anchor summary excludes kept tail turn 7" false
      (String_util.contains_substring anchor_text "7:xxxx")
  | Ok None -> fail "expected compaction anchor on Codex real Start eviction"
  | Error err -> fail (Keeper_compaction.store_error_to_string err)
;;

(* P0-7: Non-cancellation exception raised after Session_store.claim must still
   settle session.json to Recovery_required rather than leaving Start/Active
   stuck on Claim_held_by_current_epoch. *)
let test_p0_7_codex_post_claim_exception_settles_session () =
  with_fixture @@ fun ~run ~capture ~reports:_ ->
  let base_path = Filename.dirname capture and keeper_name = "context-fixture" in
  let raised = ref false in
  (try
     ignore
       (run
          ~on_transmitted_model_input:(fun _ -> raise Eio.Time.Timeout)
          ~instructions:"Keeper instructions"
          ~world:"world"
          ())
   with
   | Eio.Time.Timeout -> raised := true);
  check bool "post-claim Eio.Time.Timeout propagated" true !raised;
  (match
     Keeper_official_client_session_store.load_for_runtime
       ~base_path ~keeper_name ~client_kind:Codex ~runtime_id:"codex.context-fixture"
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
  successful (run ~instructions:"Keeper instructions" ~world:"world" ())
;;

let test_p1_7_private_directory_rejects_symlinks_without_chmod () =
  let make_temp_dir prefix =
    let dir = Filename.temp_file prefix "" in
    Sys.remove dir;
    Unix.mkdir dir 0o755;
    dir
  in
  let rec rm_rf path =
    if Sys.file_exists path || (try ignore (Unix.lstat path); true with Unix.Unix_error _ -> false)
    then
      match (Unix.lstat path).Unix.st_kind with
      | Unix.S_DIR ->
        Sys.readdir path |> Array.iter (fun name -> rm_rf (Filename.concat path name));
        Unix.rmdir path
      | Unix.S_REG | Unix.S_LNK | Unix.S_CHR | Unix.S_BLK | Unix.S_FIFO | Unix.S_SOCK ->
        Unix.unlink path
  in
  let outside = make_temp_dir "codex-symlink-outside-" in
  Unix.chmod outside 0o755;
  let base_leaf = make_temp_dir "codex-symlink-leaf-" in
  let base_parent = make_temp_dir "codex-symlink-parent-" in
  let base_clean = make_temp_dir "codex-clean-owned-" in
  let config_home = make_temp_dir "codex-symlink-config-" |> Unix.realpath in
  let config_dir = Filename.concat config_home "masc" in
  Fun.protect
    ~finally:(fun () ->
      rm_rf outside;
      rm_rf base_leaf;
      rm_rf base_parent;
      rm_rf base_clean;
      rm_rf config_home)
    (fun () ->
       let keeper_name = "codex-symlink-keeper" in
       let sha256 text = Agent_core_sha256.hex text in
       let identity = sha256 keeper_name in
       let workspaces_of base_path =
         List.fold_left Filename.concat config_dir
           [ "official-clients"; sha256 (Unix.realpath base_path); "codex-workspaces" ]
       in
       (* 1. Leaf symlink at codex-workspaces/<identity> must be refused BEFORE chmod. *)
       let workspaces_leaf = workspaces_of base_leaf in
       Fs_compat.mkdir_p workspaces_leaf;
       Unix.symlink outside (Filename.concat workspaces_leaf identity);
       (match
          Keeper_native_cwd.resolve
            ~config_dir:(Some config_dir) ~base_path:base_leaf ~keeper_name
            Keeper_native_cwd.Codex_app_server
        with
        | Ok path -> fail ("leaf symlink was accepted as Codex cwd: " ^ path)
        | Error _ -> ());
       check int "leaf symlink refusal never chmods outside target" 0o755
         ((Unix.stat outside).Unix.st_perm land 0o777);
       (* 2. Intermediate symlink at codex-workspaces must be refused BEFORE mkdir_p/chmod. *)
       let workspaces_parent = workspaces_of base_parent in
       Fs_compat.mkdir_p (Filename.dirname workspaces_parent);
       Unix.symlink outside workspaces_parent;
       (match
          Keeper_native_cwd.resolve
            ~config_dir:(Some config_dir)
            ~base_path:base_parent
            ~keeper_name
            Keeper_native_cwd.Codex_app_server
        with
        | Ok path -> fail ("intermediate symlink was accepted as Codex cwd: " ^ path)
        | Error _ -> ());
       check bool "intermediate symlink refusal does not create dir inside target" false
         (Sys.file_exists (Filename.concat outside identity));
       check int "intermediate symlink refusal preserves outside permissions" 0o755
         ((Unix.stat outside).Unix.st_perm land 0o777);
       (* 3. A clean directory succeeds with 0o700 permissions. *)
       match
         Keeper_native_cwd.resolve
           ~config_dir:(Some config_dir)
           ~base_path:base_clean
           ~keeper_name
           Keeper_native_cwd.Codex_app_server
       with
       | Error detail -> fail ("clean workspace failed: " ^ detail)
       | Ok cwd ->
         let expected = Filename.concat (workspaces_of base_clean) identity in
         check string "clean workspace returns canonical private dir" expected cwd;
         check int "clean workspace sets 0o700 permissions" 0o700
           ((Unix.lstat cwd).Unix.st_perm land 0o777))
;;

(* #39314: the private directory is outside the base path, so the base path
   is not a folder above it and [<base_path>/.masc/auth] is not reached by
   walking up. With no config directory to put it in, or one inside the base
   path (a base path of $HOME holds $HOME/.config/masc), the Keeper gets no
   directory and nothing is made. *)
let test_private_workspace_needs_a_config_dir_outside_the_base_path () =
  let base_path = Filename.temp_dir "codex-config-inside-base-" "" |> Unix.realpath in
  Fun.protect ~finally:(fun () -> Fs_compat.remove_tree base_path) (fun () ->
    let resolve config_dir =
      Keeper_native_cwd.resolve ~config_dir ~base_path ~keeper_name:"codex-outside-keeper"
        Keeper_native_cwd.Codex_app_server
    in
    let refused label config_dir =
      match resolve config_dir with
      | Ok cwd -> fail (label ^ " gave a Codex cwd: " ^ cwd)
      | Error _ -> ()
    in
    refused "no user config directory" None;
    refused "a relative user config directory" (Some ".config/masc");
    let inside = List.fold_left Filename.concat base_path [ ".config"; "masc" ] in
    refused "a user config directory inside the base path" (Some inside);
    check bool "nothing was made under the base path" false
      (Sys.file_exists (Filename.concat base_path ".config"));
    check bool "no private directory was made under the runtime root" false
      (Sys.file_exists
         (Filename.concat (Common.masc_dir_from_base_path ~base_path) "official-clients")))
;;

(* #47538: the response the completion hook receives carries the thread
   total's cache split twice: as spend ([usage]) and as what the app-server
   reported ([telemetry.reported_cache_usage]). The turn's resolved cost row
   and its turn record read the reported split from this response. The raw
   row of a Codex turn is written from the stream's usage report instead,
   so the report carries the same reported split. A breakdown without
   [cacheWriteInputTokens] reported no cache write, so the reported write
   stays [None] while the spend counts it as none; a breakdown that sends the
   field keeps its count in both. *)
let test_the_completion_hook_keeps_an_unreported_cache_write_unreported () =
  List.iter
    (fun (label, usage_frame, expected_reported, expected_spend) ->
       with_fixture ~usage_frame @@ fun ~run ~capture:_ ~reports:_ ->
       let responses = ref [] in
       let usage_reports = ref [] in
       successful
         (run ~on_after_turn:(fun response -> responses := response :: !responses)
            ~on_usage_report:(fun report -> usage_reports := report :: !usage_reports)
            ~instructions:"Keeper instructions" ~world:"Usage turn" ());
       (match !usage_reports with
        | [ { Keeper_client_usage_report.count = Keeper_client_usage_report.Running_count counts; _ } ] ->
          check (option (pair (option int) (option int))) (label ^ ": stream report cache split")
            expected_reported
            (Some (counts.cache_creation_input_tokens, counts.cache_read_input_tokens))
        | [ { Keeper_client_usage_report.count = Keeper_client_usage_report.Count_replaced; _ } ] ->
          fail (label ^ ": the stream report replaced its count")
        | reports ->
          failf "%s: expected one stream report, got %d" label (List.length reports));
       match !responses with
       | [ { Agent_core.Types.telemetry = Some telemetry; usage = Some spend; _ } ] ->
         check (option (pair (option int) (option int))) (label ^ ": reported cache split")
           expected_reported
           (Option.map
              (fun (reported : Agent_core.Types.reported_cache_usage) ->
                 reported.cache_creation_input_tokens, reported.cache_read_input_tokens)
              telemetry.reported_cache_usage);
         check (pair int int) (label ^ ": spend cache split") expected_spend
           (spend.cache_creation_input_tokens, spend.cache_read_input_tokens)
       | _ -> fail (label ^ ": one completed response with telemetry and spend"))
    [ ( "no cacheWriteInputTokens", Usage_without_cache_write
      , Some (None, Some 120), (0, 120) )
    ; ( "counted cacheWriteInputTokens"
      , Usage_with_cache_write { last = 50; thread_total = 150 }
      , Some (Some 150, Some 120), (150, 120) )
    ]

let () =
  Prompt_registry.set_markdown_dir (Masc_test_deps.source_path "config/prompts");
  run "Keeper current Codex context" ["native requests",[
  test_case "P1-7 the private directory rejects symlinks before chmod and secures clean dir" `Quick
    test_p1_7_private_directory_rejects_symlinks_without_chmod;
  test_case "#39314 private Codex directory needs a config directory outside the base path" `Quick
    test_private_workspace_needs_a_config_dir_outside_the_base_path;
  test_case "#55195 Codex starts with the Keeper's own HOME" `Quick
    test_codex_starts_with_the_keepers_own_home;
  test_case "the commands of a full posture have another HOME" `Quick
    test_a_full_postures_commands_have_another_home;
  test_case "overflow compaction anchor commits strictly on actual eviction" `Quick
    test_codex_overflow_anchor_commits_only_on_actual_eviction;
  test_case "P0-7 post-claim exception settles session instead of bricking" `Quick
    test_p0_7_codex_post_claim_exception_settles_session;
  test_case "a Keeper's Codex client runs in its private directory" `Quick
    (test_codex_runs_in_the_keepers_private_directory ~sandbox_profile:None);
  test_case "a Docker Keeper's Codex client runs there too, not in its tree" `Quick
    (test_codex_runs_in_the_keepers_private_directory
       ~sandbox_profile:(Some Keeper_types_profile.Docker));
  test_case "selected high survives a replacement low on start and resume" `Quick
    (test_selected_reasoning_survives_catalog_reload
       ~selected:(Some High) ~replacement:(Some Low) ~expected:(Some "high"));
  test_case "selected high survives removal of the effort declaration" `Quick
    (test_selected_reasoning_survives_catalog_reload
       ~selected:(Some High) ~replacement:None ~expected:(Some "high"));
  test_case "selected absent effort survives a replacement low" `Quick
    (test_selected_reasoning_survives_catalog_reload
       ~selected:None ~replacement:(Some Low) ~expected:None);
  test_case "selected explicit none survives a replacement low" `Quick
    (test_selected_reasoning_survives_catalog_reload
       ~selected:(Some None_) ~replacement:(Some Low) ~expected:(Some "none"));
  test_case "selected high survives removal of its runtime" `Quick
    (test_selected_reasoning_survives_catalog_reload ~remove_runtime:true
       ~selected:(Some High) ~replacement:(Some Low) ~expected:(Some "high"));
  test_case "a turn hook can override the selected effort" `Quick
    (test_selected_reasoning_survives_catalog_reload ~hook_reasoning_effort:(Some Ultra)
       ~selected:(Some High) ~replacement:(Some Low) ~expected:(Some "ultra"));
  test_case "a turn hook can clear the selected effort" `Quick
    (test_selected_reasoning_survives_catalog_reload ~hook_reasoning_effort:None
       ~selected:(Some High) ~replacement:(Some Low) ~expected:None);
  test_case "native account metadata still admits the selected effort" `Quick
    (test_selected_reasoning_survives_catalog_reload ~accepted_efforts:["low"]
       ~selected:(Some High) ~replacement:(Some High) ~expected:(Some "low"));
  test_case "public driver preserves selected effort across its attempt callback" `Quick
    test_routed_codex_uses_the_selected_model_after_attempt_callback;
  test_case "completed arguments cross Start and held Resume" `Quick
    (test_completed_arguments_cross_start_resume_and_reseed ~overflow_resume:false);
  test_case "fresh overflow retry materializes its own Start" `Quick
    (test_completed_arguments_cross_start_resume_and_reseed ~overflow_resume:true);
  test_case "no canonical reader keeps original arguments" `Quick
    (test_argument_projection_requires_the_prepared_reader ~disabled:false);
  test_case "hook-disabled tools keep original arguments" `Quick
    (test_argument_projection_requires_the_prepared_reader ~disabled:true);
  test_case "history-only authority retains exact prefix guards" `Quick
    test_argument_projection_keeps_exact_history_prefix_guards;
  test_case "the speed of the step reaches the turn" `Quick test_the_speed_of_the_step_reaches_the_turn;
  test_case "selected context window survives catalog reload on start and resume" `Quick test_captured_context_window_survives_catalog_reload;
  test_case "compaction item invalidates recall without usage estimate" `Quick test_compaction_item_invalidates_recall_without_usage_estimate;
  test_case "compaction invalidates recall despite later request usage" `Quick test_compaction_receipt_survives_later_request_usage;
  test_case "resume delivers only changed blocks and pending operator note" `Quick test_resume_deduplicates_context_blocks;
  test_case "issued System updates retain the base and replace observations once" `Quick
    test_issued_system_updates_do_not_reinject_standing_base;
  test_case "native compaction keeps issued System components" `Quick
    test_native_compaction_keeps_issued_system_components;
  test_case "rejected System snapshot is not settled or dispatched" `Quick
    test_rejected_system_snapshot_is_not_settled;
  test_case "fresh overflow retry receives and remembers recall" `Quick test_context_blocks_survive_fresh_retry;
  test_case "memory changes, clears, fails and recovers across native ticks" `Quick test_recall_lifecycle_across_native_ticks;
  test_case "operator interruption preserves previous Codex settlement" `Quick test_operator_interrupt_preserves_previous_native_settlement;
  test_case "a stopped first turn keeps its thread" `Quick test_a_stopped_first_turn_keeps_its_thread;
  test_case "a stopped turn's result is sent until a request carried it" `Quick test_a_stopped_turns_result_is_sent_until_a_request_carried_it;
  test_case "a Start carries the range, not the whole history" `Quick test_start_carries_the_range_not_the_whole_history;
  test_case "a Resume overflow retries with the whole range" `Quick test_a_resume_overflow_retries_with_the_whole_range;
  test_case "an overflow after shown text is not sent again" `Quick test_an_overflow_after_shown_text_is_not_sent_again;
  test_case "a ceiling cuts inside the range" `Quick test_a_ceiling_cuts_inside_the_range;
  test_case "an overflow floor never restores the last atom" `Quick test_the_overflow_floor_does_not_restore_the_newest_atom;
  test_case "an unknown turn start carries the newest atom" `Quick test_an_unknown_turn_start_carries_the_newest_atom;
  test_case "a Resume sends none of the history" `Quick test_resume_sends_no_history;
  test_case "a continuation's resume overflow ends on a full thread" `Quick test_continuation_resume_overflow_ends_on_a_full_thread;
  test_case "cooperative native resume does not replay original input" `Quick test_cooperative_resume_sends_only_remaining_work_instruction;
  test_case "a resume carries per-turn context in front of the goal" `Quick (test_resume_carries_per_turn_context_in_front_of_the_goal ~worker_pool:false);
  test_case "pooled context projection preserves fresh and resumed requests" `Quick (test_resume_carries_per_turn_context_in_front_of_the_goal ~worker_pool:true);
  test_case "context injection must be acknowledged before model turn" `Quick test_rejected_context_never_submits_turn];
  "cache usage report",[
    test_case "the completion hook keeps an unreported cache write unreported" `Quick
      test_the_completion_hook_keeps_an_unreported_cache_write_unreported];
  "completion evidence",[
    test_case "projection refusal prevents every native request" `Quick
      test_completion_projection_failure_prevents_native_request];
  "async receipt continuation",[
    test_case "host checkpoint preserves result through fresh-session intake" `Quick
      test_checkpoint_preserves_receipt_across_session_replacement;
    test_case "retained receipts go by address after an overflow" `Quick
      test_retained_receipts_go_by_address_after_a_codex_overflow;
    test_case "a resume overflow restarts with the address form" `Quick
      test_codex_resume_overflow_restarts_with_the_address_form;
    test_case "a Start superseding a size refusal carries the address form" `Quick
      test_a_codex_start_superseding_a_size_refusal_carries_the_address_form]]
