open Alcotest
open Masc
open Test_runtime_codex_app_server_fixture

let last_http = "projection", "projection-last-fixture"

let runtime_of_step (service, model) = service ^ "." ^ model

let internal_history =
  Keeper_types_support.World_state_prompt, Keeper_types_support.Internal_assistant
;;

(* The turn's result and the settlement it came out in, whose readings the
   Keeper resolves the turn's spend from. *)
let run_production_keeper_turn_settled ~base_path ~trace_id ~user_message ~cli_path ~model
    ~turn_instructions =
  let settled = ref None in
  let result =
    run_production_keeper_turn_with_projection
      ~after_turn:(fun settlement -> settled := Some settlement)
      ~dynamic_context_for_tools:None ~http_requests:None ~base_path ~trace_id ~user_message
      ~cli_path ~model ~turn_instructions
  in
  match !settled with
  | Some settlement -> result, settlement
  | None -> fail "the production turn settled nothing"
;;

(* The same turn with its number and its history files chosen. *)
let run_production_keeper_turn_numbered ~keeper_turn_id ~history ~base_path ~trace_id
    ~user_message ~cli_path =
  run_production_keeper_turn_as ~keeper_turn_id ~history
    ~after_turn:ignore
    ~dynamic_context_for_tools:None ~http_fixture:None ~base_path ~trace_id ~user_message
    ~cli_path ~model:"gpt-fixture" ~turn_instructions:None ()
;;

let with_projection_models names use =
  let model name = Printf.sprintf {|
[[models]]
model_id = %S
provider_name = "projection"
base = "openai_chat"
max_context_tokens = 400000
max_output_tokens = 128
supports_tools = true
supports_native_streaming = false
|} name in
  let saved = Llm_provider.Catalog_snapshot.current () in
  let source = String.concat "\n" (List.map model names) in
  match Llm_provider.Model_catalog.of_toml_string ~source:"production HTTP fixture" source with
  | Error detail -> fail detail
  | Ok models ->
    Fun.protect ~finally:(fun () -> Llm_provider.Catalog_snapshot.publish saved) (fun () ->
      Llm_provider.Catalog_snapshot.publish (Masc_test_deps.admit_catalogs ~models:(Some models));
      use ())
;;

let test_production_tool_result_durable_at_handoff () =
  let base_path = temp_workspace "masc-checkpoint-handoff-" in
  let trace_id = "checkpoint-handoff" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) @@ fun () ->
  let with_interval run =
    Masc_test_deps.with_saved_value
      File_setting.checkpoint_save_min_interval_sec.store_name
      "600."
      run
  in
  with_projection_models ["projection-http-fixture"] @@ fun () ->
  let requests = ref 0 in
  let call id name args =
    `OK, Printf.sprintf
      {|{"id":"handoff","model":"projection-http-fixture","choices":[{"index":0,"message":{"role":"assistant","content":null,"tool_calls":[{"id":%S,"type":"function","function":{"name":%S,"arguments":%S}}]},"finish_reason":"tool_calls"}]}|}
      id name args
  in
  let respond _ =
    incr requests;
    match !requests with
    | 1 -> call "load" "keeper_tool_search" {|{"names":["keeper_surface_post"]}|}
    | 2 -> call "post" "keeper_surface_post" {|{"surface":"dashboard","content":"Handoff received."}|}
    | _ -> `Bad_request, {|{"error":{"message":"unexpected request after dashboard delivery"}}|}
  in
  let successful_results (checkpoint : Agent_core.Checkpoint.t) =
    List.concat_map (fun (message : Agent_core.Types.message) ->
      List.filter_map (function
        | Agent_core.Types.ToolResult { tool_use_id; outcome = Tool_succeeded; _ } -> Some tool_use_id
        | _ -> None) message.content) checkpoint.messages
  in
  let handoff = ref None in
  let on_produced_checkpoint ~runtime_id:_ ~attempt:_ produced =
    let session_dir = Filename.concat (production_fixture_session_base ~base_path) trace_id in
    match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id with
    | Error e -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string e)
    | Ok stored ->
      handoff := Some (successful_results (Keeper_turn_history.checkpoint produced), successful_results stored)
  in
  with_fixture ~close_before_turn:true [init_result; account_chatgpt; thread_result] @@ fun cli_path ->
  let result = run_production_keeper_turn_as ~on_produced_checkpoint ~with_turn:with_interval ~keeper_turn_id:1
    ~history:direct_history ~after_turn:ignore
    ~dynamic_context_for_tools:None ~http_fixture:(Some { candidates = [first_http]; respond })
    ~base_path ~trace_id ~user_message:"Post the result to the dashboard."
    ~cli_path ~model:"gpt-fixture" ~turn_instructions:None () in
  (match result with
   | Error e -> fail (Agent_core.Error.to_string e)
   | Ok turn -> check bool "the local dashboard delivery ended the turn" true
       (turn.terminal_effect_receipt = Some (Surface_post_completed To_dashboard)));
  check int "the loader and the post each ran one model round" 2 !requests;
  let results = ["load"; "post"] in
  check (option (pair (list string) (list string)))
    "the produced and canonical checkpoints both contain the two results before finalization"
    (Some (results, results)) !handoff
;;

(* RFC keeper-checkpoint-cost-follows-what-a-turn-touches, S3f: a turn that
   reads only the end of its saved history sends the messages it sends when it
   reads the whole, and its save keeps the ones it did not read. The Keeper's
   three turns closed after messages 100, 240 and 260, and its last request
   opened at message 250. With [cut_off] the server stopped while the last
   turn's tool ran, so the turn also closes that call. *)
let test_a_production_turn_reads_the_end_of_its_history ~cut_off () =
  let module Types = Agent_core.Types in
  let module Window = Runtime_model_input_tail_window in
  let module Ledger = Keeper_model_input_ledger in
  let trace_id = "production-history-tail" in
  let keeper_name = "codex-production-fixture" in
  let turn_ends = [ 100; 240; 260 ] in
  let history =
    let cut_call : Types.message =
      { origin = Types.Conversation; role = Types.Assistant; name = None; tool_call_id = None
      ; content =
          [ Types.ToolUse { id = "cut-off"; name = "keeper_tool_search"; input = `Assoc [] } ]
      ; metadata = [] }
    in
    let exchanges = Closed_turns_fixture.exchanges ~session_id:trace_id 130 in
    if cut_off then List.take 259 exchanges @ [ cut_call ] else exchanges
  in
  let last_request_from ~runtime_id front =
    let openings = Window.openings history in
    let atom_count = Window.openings_atom_count openings in
    let first_atom = Window.atom_opened_by openings ~message:front |> Option.get in
    let digest_at atom = Window.opening_digest openings atom |> Option.get in
    let request : Ledger.request =
      { prefix_digest = "production-history-tail-prefix"; first_atom; atom_count
      ; ends =
          Ledger.Carried_atoms
            { front_digest = digest_at first_atom; end_digest = digest_at (atom_count - 1) }
      ; tail_bytes = 100; turn_context = false; turn_boundary = None
      ; finished_turn = Ledger.Carried_whole; demote_before = 0; working_state = None }
    in
    ignore
      (Ledger.Table.observe ~keeper_name ~runtime_id ~session_id:trace_id ~openings ~request
         ~usage:(Some { Ledger.input_tokens = 1_000; cache_read_input_tokens = None })
       : Ledger.observation)
  in
  let outline (message : Types.message) =
    let block = function
      | Types.Text text when String.starts_with ~prefix:"saved " text -> text
      | Types.Text _ -> "text"
      | Types.ToolUse { id; _ } -> "calls " ^ id
      | Types.ToolResult { tool_use_id; _ } -> "answers " ^ tool_use_id
      | _ -> "another block"
    in
    String.concat ", " (Types.role_to_string message.role :: List.map block message.content)
  in
  let rec saved_texts = function
    | `String text when String.starts_with ~prefix:"saved " text -> [ text ]
    | `Assoc fields -> List.concat_map (fun (_, value) -> saved_texts value) fields
    | `List values -> List.concat_map saved_texts values
    | _ -> []
  in
  (* The history the turn read from, the saved texts it sent and what it left
     in the store. *)
  let run ~reads_whole =
    let base_path = temp_workspace "masc-production-history-tail-" in
    Fun.protect ~finally:(fun () -> cleanup_tree base_path)
    @@ fun () ->
    with_projection_models [ "projection-http-fixture" ]
    @@ fun () ->
    let session_dir = Filename.concat (production_fixture_session_base ~base_path) trace_id in
    let sent = ref [] in
    let stored = ref [] in
    let respond request =
      sent := !sent @ [ saved_texts request ];
      ( `OK
      , {|{"id":"tail","model":"projection-http-fixture","choices":[{"index":0,"message":{"role":"assistant","content":"Read."},"finish_reason":"stop"}],"usage":{"prompt_tokens":1,"completion_tokens":1,"total_tokens":2}}|} )
    in
    let with_turn run =
      Fun.protect ~finally:Ledger.Table.For_testing.reset
      @@ fun () ->
      Closed_turns_fixture.save ~keeper_name ~session_dir ~session_id:trace_id history turn_ends;
      ignore
        (Masc_test_deps.write_closed_turn_log
           ~keepers_dir:(Workspace.keepers_runtime_dir (Workspace.default_config base_path))
           ~keeper_name ~trace_id turn_ends
         : Masc_test_deps.turn_log_closing list);
      last_request_from ~runtime_id:(runtime_of_step first_http) 250;
      if reads_whole then last_request_from ~runtime_id:"projection.another-model" 0;
      run ()
    in
    let after_turn _settlement =
      match Keeper_checkpoint_store.load_agent_core ~session_dir ~session_id:trace_id with
      | Ok checkpoint -> stored := List.map outline checkpoint.messages
      | Error error -> fail (Keeper_checkpoint_store.checkpoint_load_error_to_string error)
    in
    with_fixture ~close_before_turn:true [ init_result; account_chatgpt; thread_result ]
    @@ fun cli_path ->
    match
      run_production_keeper_turn_as ~with_turn ~keeper_turn_id:4 ~history:direct_history
        ~after_turn
        ~dynamic_context_for_tools:None
        ~http_fixture:(Some { candidates = [ first_http ]; respond })
        ~base_path ~trace_id ~user_message:"Read the history." ~cli_path ~model:"gpt-fixture"
        ~turn_instructions:None ()
    with
    | Error error -> fail (Agent_core.Error.to_string error)
    | Ok turn -> Option.map Keeper_turn_history.first_message turn.history, !sent, !stored
  in
  let tail_read, tail_sent, tail_stored = run ~reads_whole:false in
  let whole_read, whole_sent, whole_stored = run ~reads_whole:true in
  check (option int) "the turn read back to the grid line before its last request" (Some 240) tail_read;
  check (option int) "another runtime's request at message 0 has the whole read" (Some 0) whole_read;
  let carried =
    List.concat_map (fun (message : Types.message) -> List.filter_map (function
      | Types.Text text -> Some text
      | _ -> None) message.content) (List.drop 250 history)
  in
  check (list (list string)) "the request goes on from the last one" [ carried ] tail_sent;
  check (list (list string)) "as it does over the whole history" whole_sent tail_sent;
  check (list string) "the save keeps every message before this turn's" (List.map outline history)
    (List.take (List.length history) tail_stored);
  check bool "and adds this turn's" true (List.length tail_stored > List.length history);
  check (list string) "as a save of the whole history does" whole_stored tail_stored
;;

(* #37963: enter the actual production collector/finalizer and read its
   receipt. HTTP prose is diagnostic data even when a later candidate fails. *)
let test_production_runtime_walk_receipt ~recover () =
  let module Evidence=Keeper_runtime_walk_evidence in
  let module Receipt=Keeper_execution_receipt in
  let module Fault=Llm_provider.Candidate_fault in
  let base_path=temp_workspace "masc-production-runtime-walk-" in
  let trace_id="production-runtime-walk" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    with_projection_models ["projection-http-fixture"; "projection-last-fixture"] @@ fun () ->
    let requests=ref [] in
    let receipt_seen=ref false in
    let http_fixture=
      { candidates=[first_http;(if recover then codex_step else last_http)]
      ; respond=(fun request ->
          let requested_model=Yojson.Safe.Util.(request |> member "model" |> to_string) in
          requests:=requested_model::!requests;
          match requested_model with
          | "projection-http-fixture" ->
            `Bad_request,{|{"error":{"message":"Prompt exceeds max length"}}|}
          | "projection-last-fixture" ->
            `Too_many_requests,{|{"error":{"message":"fixture quota","retry_after":0}}|}
          | _ -> fail ("unexpected model request: " ^ requested_model)) } in
    with_fixture
      [init_result;account_chatgpt;thread_result;turn_result;item_completed;turn_completed]
      (fun cli_path ->
        let after_turn settlement =
          let config=Workspace.default_config base_path in
          let meta=production_keeper_meta ~trace_id in
          let raw=match Receipt.latest_json config meta.name with
            | Some receipt -> receipt
            | None -> fail "actual AgentRun did not append a receipt" in
          receipt_seen:=true;
          let evidence=match Receipt.runtime_lane_observation_of_receipt_json raw with
            | Receipt.Runtime_lane_observed {turn;evidence} ->
              check string "receipt belongs to the actual production turn"
                trace_id turn.receipt_trace_id;
              evidence
            | Receipt.Runtime_lane_not_observed _ | Receipt.Runtime_lane_unreadable _ ->
              fail "actual candidate callbacks did not reach the stored receipt" in
          let expected_ids=if recover then [0,runtime_of_step first_http]
            else [0,runtime_of_step first_http;1,runtime_of_step last_http] in
          check (list (pair int string)) "candidate order and ordinals reach the actual receipt"
            expected_ids (List.map (fun (failure:Evidence.failure) ->
              failure.attempt,failure.runtime_id) evidence.failures);
          check bool "both failures describe actual candidate invocation" true
            (List.for_all (fun (failure:Evidence.failure) ->
              failure.dispatch=Runtime_attempt_dispatch.Dispatched) evidence.failures);
          (match evidence.failures with
           | first::rest ->
             check bool "HTTP400 prose stays unattributed" true
               (first.api_candidate_fault=Some Fault.Unattributed);
             check bool "prose never becomes typed overflow" false
               (match first.failure.cause with
                | Keeper_request_failure.Context_overflow _ -> true
                | _ -> false);
             List.iter (fun (failure:Evidence.failure) ->
               check bool "later quota has its separate typed API fact" true
                 (failure.api_candidate_fault=Some (Fault.Binding Fault.Rate_limit))) rest
           | [] -> fail "earlier candidate refusal disappeared");
          (match evidence.terminal with
           | Evidence.Terminal_not_observed -> check bool "successful fallback has no terminal callback" true recover
           | Evidence.Candidate_terminal {runtime_id;attempt;failure;held=_} ->
             check bool "only failed lane has a terminal origin" false recover;
             check string "terminal keeps its actual candidate" (runtime_of_step last_http) runtime_id;
             check int "terminal has the last candidate ordinal" 1 attempt;
             check string "actual terminal error survives"
               (Keeper_request_failure.summary
                  (Keeper_request_failure.of_core_error (Agent_core.Error.Api
                    (Llm_provider.Retry.RateLimited {message="fixture quota";retry_after=Some 0.}))))
               (Keeper_request_failure.summary failure));
          check bool "settlement outcome agrees with the recorded walk" recover
            (Result.is_ok settlement.Keeper_agent_run.result);
          let view=Receipt.runtime_lane_observation_to_yojson
            (Receipt.runtime_lane_observation_of_receipt_json raw) in
          let trust=Keeper_runtime_trust_snapshot.For_testing.snapshot_json_inner_with_pending_reader
            ~read_pending:(fun ~base_path:_ -> Ok []) ~config ~meta in
          check string "actual stored walk reaches trust execution projection"
            (Yojson.Safe.to_string view)
            (Yojson.Safe.to_string Yojson.Safe.Util.(trust |> member "execution" |> member "runtime_lane_observation"));
          Printf.printf "RUNTIME_WALK_PRODUCER_RECEIPT %s\n%!" (Yojson.Safe.to_string raw)
        in
        let turn_ctx_cell=Keeper_tool_call_log.create_turn_ctx_cell () in
        let result=run_production_keeper_turn_as ~turn_ctx_cell ~keeper_turn_id:1 ~history:direct_history
          ~after_turn
          ~dynamic_context_for_tools:None ~http_fixture:(Some http_fixture)
          ~base_path ~trace_id ~user_message:"Reply without tools."
          ~cli_path ~model:"gpt-fixture" ~turn_instructions:None () in
        check bool "production result matches scenario" recover (Result.is_ok result);
        check (option string) "the turn's tools are told the model that took over"
          (Some (snd (if recover then codex_step else last_http)))
          (Keeper_tool_call_log_context.get_turn_context_record ~cell:turn_ctx_cell ()).model;
        check bool "the actual stored receipt was inspected" true !receipt_seen;
        match List.rev !requests with
        | "projection-http-fixture"::rest ->
          if recover then check (list string) "successful client followed the HTTP refusal" [] rest
          else check bool "the next HTTP candidate actually received a request" true
            (List.mem "projection-last-fixture" rest)
        | _ -> fail "first candidate did not reach the HTTP fixture"))
;;

(* #38174. A production Keeper turn names its Keeper as the
   recorder of a failed attempt, so that Keeper's next cycle dispatches the
   candidate again. The client closes before the turn starts; the route calls
   that a server error, which a fleet walk records. *)
let test_production_turn_records_its_keeper_as_the_failure_recorder () =
  let base_path = temp_workspace "masc-codex-production-recorder-" in
  Fun.protect ~finally:(fun () -> cleanup_tree base_path) (fun () ->
    let recorded_by = ref None in
    let read_mark () =
      let runtime = match Runtime.get_runtime_by_id "codex.gpt-fixture" with
        | Some runtime -> runtime | None -> fail "the Codex runtime resolves" in
      recorded_by :=
        (match Runtime_candidate_backpressure.candidate_backpressure
                 ~now:(Unix.gettimeofday ()) ~candidate:runtime.Runtime_instance.candidate_backpressure with
         | Some
             { Runtime_candidate_backpressure.failed_attempt =
                 Some (Runtime_candidate_backpressure.Failed_attempt { recorded_by; _ })
             ; rate_limit = _
             } -> Some recorded_by
         | Some { Runtime_candidate_backpressure.failed_attempt = None; rate_limit = _ }
         | None -> None)
    in
    with_fixture ~close_before_turn:true
      [ init_result; account_chatgpt; thread_result; turn_result; item_completed; turn_completed ]
      (fun cli_path ->
        let trace_id = "recorder-trace" in
        let result =
          run_production_keeper_turn_with_projection
            ~after_turn:(fun _settlement -> read_mark ())
            ~dynamic_context_for_tools:None ~http_requests:None ~base_path ~trace_id
            ~user_message:"Start the turn." ~cli_path ~model:"gpt-fixture"
            ~turn_instructions:None
        in
        check bool "the closed client fails the turn" true (Result.is_error result);
        let keeper_name = (production_keeper_meta ~trace_id).name in
        match !recorded_by with
        | Some recorder ->
          check bool "the Keeper that ran the turn is the recorder" true
            (Runtime_candidate_backpressure.same_recorder recorder
               (Runtime_candidate_backpressure.keeper_recorder ~keeper_name))
        | None -> fail "the failed attempt left no mark"))
;;

let test_keeper_dynamic_context_stays_on_codex_instruction_wire () =
  let base_path = temp_workspace "masc-codex-context-wire-" in
  let start_capture = Filename.temp_file "masc-codex-context-start-" ".jsonl" in
  let resume_capture = Filename.temp_file "masc-codex-context-resume-" ".jsonl" in
  let dynamic_context = "DYNAMIC_CONTEXT_RAW\nsecond line" in
  let effect_count = ref 0 in
  let tool = Agent_core.Tool.create ~name:"masc_probe"
    ~description:"Record an effect before configuration refresh" ~parameters:[]
    (fun _ -> incr effect_count;
      Ok { Agent_core.Types.content = "effect retained"; content_blocks = None; _meta = None }) in
  (* Confirm the exact call and response before the vendor turn completes.
     Without this the result remains in the durable outbox and is correctly
     injected on Resume, which is a different case from the one tested here. *)
  let confirmed_tool_result =
    {|{"method":"item/completed","params":{"threadId":"thread-1","turnId":"turn-1","item":{"type":"dynamicToolCall","id":"call-1","tool":"masc_probe","arguments":{"marker":"from-codex"},"status":"completed","success":true,"contentItems":[{"type":"inputText","text":"effect retained"}]}}}|}
  in
  let native_history =
    [ Agent_core.Types.user_msg "Native correction: use the saved result."
    ; Agent_core.Types.make_message ~role:Assistant
        [Agent_core.Types.ToolUse {id="native-effect"; name="masc_probe"; input=`Assoc []}]
    ; Agent_core.Types.make_message ~role:Tool
        [Agent_core.Types.ToolResult {tool_use_id="native-effect"; content="already completed";
         outcome=Tool_succeeded; json=Some (`Assoc ["receipt", `String "durable-native-receipt"]);
         content_blocks=None}]
    ; Agent_core.Types.make_message ~role:Assistant [Agent_core.Types.Text "Native work completed."] ] in
  let goal = "WIRE_GOAL_EXACT\nsecond line" in
  (* Named here rather than taken from [run_keeper_turn]'s default, because
     the expectation below is built from it. *)
  let system_prompt = "CONTEXT_WIRE_SYSTEM_PROMPT" in
  let hooks dynamic_context : Agent_core.Hooks.hooks =
    { Agent_core.Hooks.empty with
      before_turn_params =
        Some
          (function
            | BeforeTurnParams { current_params; _ } ->
              AdjustParams
                { current_params with
                  extra_system_context = Some dynamic_context
                }
            | _ -> Continue)
    }
  in
  let request capture_path method_ =
    In_channel.with_open_bin capture_path (fun input ->
      In_channel.input_lines input
      |> List.map Yojson.Safe.from_string
      |> List.find (fun json ->
        Yojson.Safe.Util.member "method" json = `String method_))
  in
  let request_param_string name request =
    request
    |> Yojson.Safe.Util.member "params"
    |> Yojson.Safe.Util.member name
    |> Yojson.Safe.Util.to_string
  in
  let turn_prompt capture_path =
    request capture_path "turn/start"
    |> Yojson.Safe.Util.member "params"
    |> Yojson.Safe.Util.member "input"
    |> Yojson.Safe.Util.to_list
    (* Not [List.hd]: images precede the text in the input list, so a head that
       happens to be the text today would read an image url on an image turn. *)
    |> List.find (fun item -> Yojson.Safe.Util.member "type" item = `String "text")
    |> Yojson.Safe.Util.member "text"
    |> Yojson.Safe.Util.to_string
  in
  Fun.protect
    ~finally:(fun () ->
      cleanup_tree base_path;
      Sys.remove start_capture;
      Sys.remove resume_capture)
    (fun () ->
       with_fixture
         ~capture_path:start_capture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; tool_call_request
         ; confirmed_tool_result
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~tools:[tool]
                ~base_path
                ~hooks:(hooks dynamic_context)
                ~goal
                ~system_prompt
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result -> check int "initial context turn" 1 result.turns);
       check int "the first turn ran the effect once" 1 !effect_count;
       let pending =
         match Keeper_client_tool_outbox.load ~base_path ~keeper_name:"codex-fixture" ~viewer:Keeper_client_tool_outbox.Every_receipt with
         | Ok snapshot -> Keeper_client_tool_outbox.receipt_ids snapshot
         | Error detail -> fail detail
       in
       check (list string) "the confirmed tool result was settled before Resume" [] pending;
       with_fixture
         ~capture_path:resume_capture
         ~inject_items:true
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; {|{"id":4,"result":{}}|}
         ; {|{"id":5,"result":{"turn":{"id":"turn-2"}}}|}
         ; resumed_item_completed
         ; resumed_turn_completed
         ]
         (fun cli_path ->
            match
              run_keeper_turn
                ~tools:[tool]
                ~base_path
                ~initial_messages:native_history
                ~session_id:fixture_trace_with_no_completed_turn
                ~hooks:(hooks "UPDATED_CONTEXT")
                ~goal
                ~system_prompt:"UPDATED_SYSTEM_PROMPT"
                ~cli_path
                ~model:"gpt-fixture"
                ()
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result -> check int "resumed context turn" 2 result.turns);
       check int "refresh does not repeat completed tool effect" 1 !effect_count;
       let start_instructions =
         request start_capture "thread/start"
         |> request_param_string "developerInstructions"
       in
       let resume_instructions =
         request resume_capture "thread/resume"
         |> request_param_string "developerInstructions"
       in
       let posture_note =
         Keeper_codex_runtime.For_testing.native_posture_note
           Runtime_native_tools.Native_read
         |> (function Ok notes -> notes | Error detail -> fail detail)
         |> String.concat "\n\n"
       in
       let envelope context =
         { (Agent_core.Types.system_msg context) with origin = Llm_provider.Types.System_context;
           metadata = []
         }
         |> Keeper_official_client_host.encode_history_message
       in
       check string "start config includes current context"
         (String.concat "\n\n"
            [ system_prompt; posture_note; envelope dynamic_context ])
         start_instructions;
       (* Resume config is also used by a later native compaction. The
          changed standing prompt must separately enter model-visible history
          through an acknowledged Developer injection before this turn. *)
       check string "resume sends the current instructions and no conversation"
         ("UPDATED_SYSTEM_PROMPT\n\n" ^ posture_note)
         resume_instructions;
       (match Keeper_official_client_session_store.load ~base_path ~keeper_name:"codex-fixture" |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
        | Ok (Some {context_frontier=Some frontier; _}) ->
          check int "frontier records all canonical messages" 4 frontier.message_count;
          check bool "frontier records that the thread holds the conversation" true
            (frontier.delivery = Keeper_official_client_session_store.Held_by_vendor_session);
          check bool "only settled vendor turn acknowledges context" true
            (frontier.acknowledged_turn = Some {session_id="thread-1";turn_id="turn-2"});
          let receipt = List.find
            (fun (held : Keeper_official_client_session_store.held_context) ->
               held.context = Codex_system_prompt) frontier.held_context in
          check string "settled receipt names the exact current standing prompt"
            (Agent_core_sha256.hex resume_instructions) receipt.sha256
        | Ok _ -> fail "missing durable context frontier"
        | Error detail -> fail detail);
       check string "resume retains vendor thread"
         "thread-1" (request resume_capture "thread/resume" |> request_param_string "threadId");
       let requests capture = In_channel.with_open_bin capture In_channel.input_lines
         |> List.map Yojson.Safe.from_string in
       let injections capture = requests capture |> List.filter (fun json ->
         Yojson.Safe.Util.member "method" json = `String "thread/inject_items") in
       check int "Start does not duplicate its standing prompt" 0
         (List.length (injections start_capture));
       let open Yojson.Safe.Util in
       let injection = request resume_capture "thread/inject_items" |> member "params" in
       check string "refresh targets the original vendor thread" "thread-1"
         (injection |> member "threadId" |> to_string);
       let injected = injection |> member "items" |> to_list in
       check int "refresh does not replay the conversation" 1 (List.length injected);
       let current = List.hd injected in
       check string "standing prompt keeps Developer authority" "developer"
         (current |> member "role" |> to_string);
       check string "exact new standing prompt is model-visible before turn/start"
         resume_instructions
         (current |> member "content" |> index 0 |> member "text" |> to_string);
       let stable_capture = Filename.concat base_path "stable-resume.jsonl" in
       let rec third_turn = function
         | `String "turn-2" -> `String "turn-3"
         | `Assoc fields -> `Assoc (List.map (fun (key,value) -> key,third_turn value) fields)
         | `List values -> `List (List.map third_turn values)
         | value -> value in
       let stable_frames = [init_result;account_chatgpt;thread_result;resumed_turn_result;
         resumed_item_completed;resumed_turn_completed]
         |> List.map (fun row -> Yojson.Safe.from_string row |> third_turn |> Yojson.Safe.to_string) in
       with_fixture ~capture_path:stable_capture stable_frames (fun cli_path ->
         match run_keeper_turn ~tools:[tool] ~base_path ~initial_messages:native_history
           ~session_id:fixture_trace_with_no_completed_turn ~hooks:(hooks "UPDATED_CONTEXT")
           ~goal ~system_prompt:"UPDATED_SYSTEM_PROMPT" ~cli_path ~model:"gpt-fixture" () with
         | Error error -> fail (Agent_core.Error.to_string error)
         | Ok result -> check int "unchanged standing prompt continues the same session" 3 result.turns);
       check int "acknowledged unchanged standing prompt is not appended again" 0
         (List.length (injections stable_capture));
       check int "standing refresh never repeats the completed effect" 1 !effect_count;
       let refused_capture = Filename.concat base_path "refused-refresh.jsonl" in
       with_fixture ~capture_path:refused_capture ~inject_items:true
         [init_result;account_chatgpt;thread_result;
          {|{"id":4,"error":{"code":-32000,"message":"injection refused"}}|}]
         (fun cli_path ->
           check bool "refused Developer refresh fails before model dispatch" true
             (Result.is_error (run_keeper_turn ~tools:[tool] ~base_path
               ~initial_messages:native_history
               ~session_id:fixture_trace_with_no_completed_turn ~hooks:(hooks "UPDATED_CONTEXT")
               ~goal ~system_prompt:"REFUSED_SYSTEM_PROMPT" ~cli_path ~model:"gpt-fixture" ())));
       check bool "refused injection never starts a model turn" false
         (List.exists (fun json -> member "method" json = `String "turn/start")
            (requests refused_capture));
       (match Keeper_official_client_session_store.load ~base_path ~keeper_name:"codex-fixture"
          |> Result.map_error Keeper_official_client_session_store.read_error_to_string with
        | Ok (Some {context_frontier=Some frontier;_}) ->
          check bool "failed refresh has no completed-turn acknowledgement" true
            (Option.is_none frontier.acknowledged_turn)
        | Ok _ -> fail "failed refresh must retain its session provenance"
        | Error detail -> fail detail);
       let context_envelope_text = envelope dynamic_context in
       let context_envelope = Yojson.Safe.from_string context_envelope_text in
       let open Yojson.Safe.Util in
       check string
         "dynamic context envelope schema"
         Keeper_official_client_context_codec.schema
         (context_envelope |> member "schema" |> to_string);
       let context_message = context_envelope |> member "message" in
       check string
         "dynamic context keeps System role"
         "system"
         (context_message |> member "role" |> to_string);
       check string
         "dynamic context stays exact in the instruction envelope"
         dynamic_context
         (context_message
          |> member "content_blocks"
          |> index 0
          |> member "text"
          |> to_string);
       (check string "dynamic context lost its typed provenance" "system_context" (context_message |> member "origin" |> to_string));
       check string "start prompt stays exact" goal (turn_prompt start_capture);
       check string "resume prompt carries the current context in front of the goal"
         (String.concat "\n\n"
            [ "SYSTEM:\n" ^ envelope "UPDATED_CONTEXT"
            ; goal
            ])
         (turn_prompt resume_capture))
;;

(* The same turn in the turn log, written beside the boundary line: the log's
   start, the turn's admission, and an end that says how the turn ended. *)
let turn_log_lines ~keepers_dir =
  let path =
    Keeper_turn_log_store.path_for_keepers_dir ~keepers_dir ~keeper_id:"codex-production-fixture"
  in
  String.split_on_char '\n' (Fs_compat.load_file path)
  |> List.filter (fun row -> not (String.equal row ""))
  |> List.map (fun row ->
    match Keeper_turn_log_codec.of_json (Yojson.Safe.from_string row) with
    | Ok line -> line
    | Error error -> fail (Keeper_memory_os_types.wire_error_to_string error))
;;

(* The units the turns of a log ended, in the order they were written: the
   turn, the mark its unit starts at and the mark it ends at. A unit starts
   where the unit before it ended, or where the log started
   ({!Keeper_turn_log.boundary}). *)
let turn_units lines =
  let (_ : Keeper_turn_log.mark option), (_ : Ids.Turn_ref.t option), units =
    List.fold_left
      (fun (point, opened, units) (line : Keeper_turn_log.line) ->
         match Keeper_turn_log.boundary line, line with
         | Starts_at mark, (Log_started _ | Opened _ | Closed _ | Reset _) ->
           Some mark, opened, units
         | Moves_nothing, Opened { turn_ref; _ } -> point, Some turn_ref, units
         | Moves_nothing, (Log_started _ | Closed _ | Reset _) -> point, opened, units
         | Ends_unit { through; next }, Closed _ ->
           (match point, opened with
            | Some from, Some turn_ref -> Some next, None, (turn_ref, from, through) :: units
            | None, (Some _ | None) | Some _, None ->
              fail "a turn's end with no start of the log or no admission before it")
         | Ends_unit { next; through = (_ : Keeper_turn_log.mark) }, (Log_started _ | Opened _ | Reset _)
           -> Some next, opened, units)
      (None, None, [])
      lines
  in
  List.rev units
;;

(* One official-client file against the units of the turn log. The bytes of a
   unit hold the lines that name its turn, every one of them and no other
   line, and the last unit ends where the file ends. Returns how many lines
   each unit holds. *)
let official_client_lines_in_units ~session_dir file ~bytes units =
  let path = Keeper_turn_fragments.path ~session_dir file in
  let length = Option.value (Fs_compat.file_size path) ~default:0 in
  let lines =
    match Keeper_turn_fragments.read ~session_dir ~from:0 file with
    | Ok lines -> lines
    | Error detail -> fail detail
  in
  let by_turn = Keeper_turn_fragments.group_by_turn lines in
  (match List.rev units with
   | (_, _, last) :: _ ->
     check int "the last unit ends where the file ends" length (bytes last)
   | [] -> fail "the turn log ends no unit");
  List.map
    (fun (turn_ref, from, through) ->
       let named = Ids.Turn_ref.to_string turn_ref in
       let in_unit =
         List.filter
           (fun (start, (_ : (Keeper_turn_fragments.line, Keeper_turn_fragments.read_error) result)) ->
              start >= bytes from && start < bytes through)
           lines
       in
       List.iter
         (fun (start, line) ->
            match line with
            | Ok (Keeper_turn_fragments.Fragment fragment) ->
              check string
                (Printf.sprintf "the line at %d lies in the unit of the turn it names" start)
                named
                (Ids.Turn_ref.to_string (Keeper_turn_fragments.fragment_turn_ref fragment))
            | Ok Keeper_turn_fragments.Untagged ->
              fail (Printf.sprintf "the line at %d of the unit of %s names no turn" start named)
            | Error error -> fail (Keeper_turn_fragments.read_error_to_string error))
         in_unit;
       check int
         (Printf.sprintf "the unit of %s holds every line that names it" named)
         (List.length (Keeper_turn_fragments.fragments_of_turn by_turn turn_ref))
         (List.length in_unit);
       List.length in_unit)
    units
;;

(* Both official-client files of [trace_id] against the turn log: for each
   unit, the lines it holds in the main file and in the internal one. *)
let official_client_units ~base_path ~trace_id =
  let keepers_dir =
    Filename.concat (Workspace.backend_config_for base_path).base_path
      Common.keepers_runtime_dirname
  in
  let session_dir = Filename.concat (production_fixture_session_base ~base_path) trace_id in
  let units = turn_units (turn_log_lines ~keepers_dir) in
  let main =
    official_client_lines_in_units ~session_dir Keeper_turn_fragments.Main
      ~bytes:(fun (mark : Keeper_turn_log.mark) -> mark.history_bytes)
      units
  in
  let internal =
    official_client_lines_in_units ~session_dir Keeper_turn_fragments.Internal
      ~bytes:(fun (mark : Keeper_turn_log.mark) -> mark.internal_bytes)
      units
  in
  List.map2
    (fun (turn_ref, (_ : Keeper_turn_log.mark), (_ : Keeper_turn_log.mark)) lines ->
       Ids.Turn_ref.to_string turn_ref, lines)
    units
    (List.combine main internal)
;;

(* A turn the Keeper started itself writes its answer to the internal file
   and its wake cue to neither file. Its unit holds that one line there, and
   nothing in the main file. *)
let test_production_keeper_unit_of_an_internal_turn () =
  let base_path = temp_workspace "masc-codex-production-internal-" in
  let trace_id = "codex-production-internal-1" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result; account_chatgpt; thread_result; turn_result; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn_numbered ~keeper_turn_id:1 ~history:internal_history
                ~base_path ~trace_id
                ~user_message:"Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
                ~cli_path
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ ->
              check
                (list (pair string (pair int int)))
                "the unit holds the turn's answer in the internal file"
                [ trace_id ^ "#1", (0, 1) ]
                (official_client_units ~base_path ~trace_id)))
;;

(* Two turns of one trace. The second unit starts where the first ended, so
   each holds the lines of its own turn and none of the other's. *)
let test_production_keeper_units_of_two_turns () =
  let base_path = temp_workspace "masc-codex-production-two-turns-" in
  let trace_id = "codex-production-two-turns-1" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result; account_chatgpt; thread_result; turn_result; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn_numbered ~keeper_turn_id:1 ~history:direct_history
                ~base_path ~trace_id ~user_message:"Start the production fixture thread."
                ~cli_path
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> ());
       with_fixture
         [ init_result; account_chatgpt; thread_result; resumed_turn_result
         ; resumed_item_completed; resumed_turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn_numbered ~keeper_turn_id:2 ~history:direct_history
                ~base_path ~trace_id ~user_message:"Resume the production fixture thread."
                ~cli_path
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> ());
       check
         (list (pair string (pair int int)))
         "each unit holds its own turn's input and answer"
         [ trace_id ^ "#1", (2, 0); trace_id ^ "#2", (2, 0) ]
         (official_client_units ~base_path ~trace_id))
;;

(* The host resolves a Codex turn's spend from the thread's running count
   ([total]), conversation-cumulative and keyed by the thread and whether this
   turn resumed it; a repeated frame then adds nothing. The newest request's
   [last] rides apart as the context it occupied. *)
let test_production_keeper_reports_codex_token_usage () =
  let base_path = temp_workspace "masc-codex-production-usage-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; thread_only_cache_write_token_usage_updated
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn_settled
                ~base_path
                ~trace_id:"codex-production-usage-1"
                ~user_message:
                  "Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
                ~cli_path
                ~model:"gpt-fixture"
                ~turn_instructions:None
            with
            | Error error, _ -> fail (Agent_core.Error.to_string error)
            | Ok result, settlement ->
              check bool "usage reported" true result.Keeper_agent_run.usage_reported;
              check int "thread input" 9000 result.usage.input_tokens;
              check int "thread output" 700 result.usage.output_tokens;
              check int "thread cache read" 8000 result.usage.cache_read_input_tokens;
              check int "thread cache write" 600 result.usage.cache_creation_input_tokens;
              check string "conversation-cumulative scope" "conversation_cumulative"
                (Runtime_usage_scope.to_string result.usage_scope);
              (match
                 (Keeper_turn_spend.resolve_turn
                    ~cursor:Keeper_usage_resolution.empty_cursors
                    ~observed_at:0.0
                    settlement.Keeper_agent_run.spend)
                   .turn_reading
               with
               | Some
                   { reading =
                       { basis =
                           Keeper_usage_resolution.Conversation_counter
                             { conversation_id = "thread-1"
                             ; position = Keeper_usage_resolution.Fresh
                             ; _
                             }
                       ; _
                       }
                   ; _
                   } -> ()
               | Some _ | None -> fail "a Codex spend is not keyed by its thread and position");
              (match result.runtime_observation with
               | Some observation ->
                 check string "observation scope" "conversation_cumulative"
                   (Runtime_usage_scope.to_string
                      observation.Runtime_observation.usage_scope);
                 (match observation.Runtime_observation.request_context with
                  | Some context ->
                    check int "the newest request's occupancy" 1200 context.input_tokens;
                    check (option int) "its cache read" (Some 1000)
                      (Option.bind context.cache (fun cache -> cache.cache_read_input_tokens));
                    check (option int) "its final output" (Some 80) context.output_tokens
                  | None -> fail "the newest request's occupancy was dropped");
                 check (option int) "the client's model window" (Some 272000)
                   observation.Runtime_observation.reported_context_window
               | None -> fail "production turn recorded no runtime observation");
              let rows =
                Keeper_types_support.keeper_turn_record_store
                  (Workspace.default_config base_path) "codex-production-fixture"
                |> fun store -> Dated_jsonl.read_recent store 1
              in
              (match rows with
               | [json] ->
                 (match Turn_record.of_json json with
                  | Ok record ->
                    check (option int) "record keeps MASC's shaping ceiling"
                      (Some result.max_context) record.context_window;
                    check (option int) "recorded provider model window"
                      (Some 272000) record.provider_context_window;
                    (* The window's occupancy is the newest request's count
                       (1200 in + 80 out), never the thread total (9000). *)
                    check (option int) "the record's input is the request's" (Some 1200)
                      record.usage.input_tokens;
                    check (option int) "keep the request read without a request write" (Some 1000)
                      record.usage.cache_read_input_tokens;
                    check (option int) "never borrow the thread write" None
                      record.usage.cache_creation_input_tokens;
                    check (option int) "and its output" (Some 80) record.usage.output_tokens
                  | Error detail -> fail detail)
               | _ -> fail "production turn did not persist one record")))
;;

(* One Codex turn that makes two model requests (a response, then the
   response after it) reads two thread/tokenUsage/updated frames. The request
   context is the second request's [last]: 2000 input with 1500 cached, not
   the first request's 1200/1000 and not the thread's running [total] of
   11000/9500. The TurnRecord takes that same request's input side, and the
   output (40) is that request's too, since the scope is per request.

   Without the Codex request context the observation carries none and the
   TurnRecord falls back to the thread's running total, so these checks pin
   that the request-context branch keeps the newest request's counts and
   its output rather than the running total. *)
let test_production_keeper_records_newest_codex_request_context () =
  let replayed_usage =
    {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-1","tokenUsage":{"total":{"inputTokens":7800,"cachedInputTokens":7000,"cacheWriteInputTokens":0,"outputTokens":620,"reasoningOutputTokens":270,"totalTokens":8420},"last":{"inputTokens":800,"cachedInputTokens":600,"cacheWriteInputTokens":0,"outputTokens":40,"reasoningOutputTokens":10,"totalTokens":840},"modelContextWindow":272000}}}|}
  in
  let base_path = temp_workspace "masc-codex-production-two-requests-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; replayed_usage
         ; item_completed
         ; replayed_usage
         ; token_usage_updated
         ; second_token_usage_updated
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn
                ~base_path
                ~trace_id:"codex-production-two-requests-1"
                ~user_message:
                  "Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
                ~cli_path
                ~model:"gpt-fixture"
                ~turn_instructions:None
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result ->
              (match result.Keeper_agent_run.runtime_observation with
               | Some { Runtime_observation.request_context = Some context; opening_request; _ } ->
                 (match opening_request with
                  | Some (Runtime_observation.Counter_request
                      {first = {request; at_input; at_read; _}; next_distinct; conversation_id; response_id;
                       previous_checkpoint}) ->
                    check bool "a first turn has no earlier settlement" true
                      (Option.is_none previous_checkpoint);
                    check (pair string string) "the opening names the conversation and response"
                      ("thread-1", "turn-1") (conversation_id, response_id);
                    check int "first candidate stays available for cursor comparison" 800 request.input_tokens;
                    check (option int) "repeated candidate read" (Some 600)
                      (Option.bind request.cache (fun cache -> cache.cache_read_input_tokens));
                    check (pair int int) "the opening carries its own simultaneous counter"
                      (7800, 7000) (at_input, at_read);
                    let next = Option.get next_distinct in
                    check (triple int int int) "model output cannot make a repeated counter a new request"
                      (1200, 9000, 8000) (next.request.input_tokens, next.at_input, next.at_read)
                  | Some (Client_request _) | None -> fail "missing initial thread report");
                 check int "second request input, not the first or the thread total"
                   2000 context.input_tokens;
                 check (option int) "second request cache read" (Some 1500)
                   (Option.bind context.cache (fun cache -> cache.cache_read_input_tokens));
                 check (option int) "second request cache write" (Some 0)
                   (Option.bind context.cache (fun cache -> cache.cache_creation_input_tokens))
               | Some { Runtime_observation.request_context = None; _ } ->
                 fail "a two-request Codex turn recorded no request context"
               | None -> fail "production turn recorded no runtime observation");
              let records =
                Keeper_types_support.keeper_turn_record_store
                  (Workspace.default_config base_path) "codex-production-fixture"
                |> fun store -> Dated_jsonl.read_recent store 1
              in
              (match records with
               | [ row ] ->
                 (match Turn_record.of_json row with
                  | Ok record ->
                    check (option int) "TurnRecord second request input" (Some 2000)
                      record.usage.input_tokens;
                    check (option int) "TurnRecord second request cache read"
                      (Some 1500) record.usage.cache_read_input_tokens;
                    check (option int) "TurnRecord second request output" (Some 40)
                      record.usage.output_tokens;
                    check (option int) "no separate turn total output" None
                      record.turn_output_tokens;
                    check bool "TurnRecord per-request scope" true
                      (record.usage.scope = Runtime_usage_scope.Per_request)
                  | Error detail -> fail detail)
               | _ -> fail "Codex production turn has no TurnRecord")))
;;

(* The raw rows the cost ledger holds under [base_path], as (scope, input)
   pairs in ascending order; a row that says its usage is missing has no
   input. *)
let raw_cost_rows ~base_path =
  let store =
    Cost_ledger.store_of_masc_root
      (Workspace.masc_dir (Workspace.default_config base_path))
  in
  Dated_jsonl.read_recent store 100
  |> List.filter_map (fun json ->
    match Cost_ledger.of_json json with
    | Ok { Cost_ledger.usage_projection = Cost_ledger.Raw_observation scope; usage; _ } ->
      let input =
        match usage with
        | Cost_ledger.Usage_reported { input_tokens; _ } -> Some input_tokens
        | Cost_ledger.Usage_partial { input; _ } -> input
        | Cost_ledger.Usage_missing -> None
      in
      Some (Runtime_usage_scope.to_string scope, input)
    | Ok
        { Cost_ledger.usage_projection =
            Cost_ledger.Resolved_delta | Cost_ledger.Resolved_attempt_delta _
        ; _
        } -> None
    | Error error -> failf "cost row: %s" (Cost_ledger.decode_error_to_string error))
  |> List.sort compare
;;

let run_cost_ledger_turn ?(after_turn = ignore) ~base_path ~trace_id ~cli_path () =
  run_production_keeper_turn_with_projection
    ~after_turn
    ~dynamic_context_for_tools:None
    ~http_requests:None
    ~base_path
    ~trace_id
    ~user_message:"Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
    ~cli_path
    ~model:"gpt-fixture"
    ~turn_instructions:None
;;

(* The turn ended on a compaction estimate (8 of 2,709 completed Codex
   turns, 2026-09-23..25). Its occupancy is the estimate with no cache split
   and no output, not a request of zero input; the spend is still the
   thread count. *)
let test_production_keeper_takes_a_compaction_estimate_as_occupancy () =
  let base_path = temp_workspace "masc-codex-production-estimate-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; token_usage_updated
         ; compaction_estimate_token_usage_updated
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn
                ~base_path
                ~trace_id:"codex-production-estimate-1"
                ~user_message:
                  "Reply with exactly MASC_SUBSCRIPTION_OK and do not use tools."
                ~cli_path
                ~model:"gpt-fixture"
                ~turn_instructions:None
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result ->
              check int "the spend is still the thread count" 9000 result.Keeper_agent_run.usage.input_tokens;
              (match result.runtime_observation with
               | Some { Runtime_observation.request_context = Some context; _ } ->
                 check int "the occupancy is the estimate" 45000 context.input_tokens;
                 check bool "an estimate has no cache split" true (Option.is_none context.cache);
                 check (option int) "nor a response's output" None context.output_tokens
               | Some { Runtime_observation.request_context = None; _ } | None ->
                 fail "the estimate's occupancy was dropped")))
;;

(* The usage limit fails the turn after the thread already counted two
   responses. What it spent still travels out of the turn: its attempt, with
   one reading for its thread holding the newest count, not one per frame. *)
let test_production_keeper_carries_a_failed_turns_spend_out () =
  let base_path = temp_workspace "masc-codex-production-failed-spend-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result; account_chatgpt; thread_result; turn_result
         ; token_usage_updated; second_token_usage_updated; second_token_usage_updated
         ; usage_limit_terminal
         ]
         (fun cli_path ->
            let spend = ref [] in
            (match
               run_cost_ledger_turn
                 ~after_turn:(fun settlement -> spend := settlement.Keeper_agent_run.spend)
                 ~base_path
                 ~trace_id:"codex-failed-spend-1"
                 ~cli_path
                 ()
             with
             | Error _ -> ()
             | Ok _ -> fail "usage limit did not fail the production turn");
            match !spend with
            | [ { Keeper_turn_spend.readings = [ reading ]; runtime_id; _ } ] ->
              check string "the attempt's runtime" "codex.gpt-fixture" runtime_id;
              check (option int) "the thread's newest count" (Some 11000)
                (Option.map
                   (fun (sample : Keeper_usage_resolution.sample) -> sample.input_tokens)
                   reading.observation);
              (match reading.basis with
               | Keeper_usage_resolution.Conversation_counter
                   { conversation_id = "thread-1"; runtime_id = "codex.gpt-fixture"; _ } -> ()
               | Keeper_usage_resolution.Conversation_counter _
               | Keeper_usage_resolution.Per_request
               | Keeper_usage_resolution.Turn_total
               | Keeper_usage_resolution.Unavailable ->
                 fail "the reading is not keyed by its thread")
            | attempts ->
              failf "expected one attempt with one reading, got %d attempts" (List.length attempts)))
;;

let test_production_keeper_ledgers_codex_spend_of_a_failed_turn () =
  let base_path = temp_workspace "masc-codex-production-failed-cost-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result; account_chatgpt; thread_result; turn_result
         ; token_usage_updated; second_token_usage_updated; second_token_usage_updated
         ; usage_limit_terminal
         ]
         (fun cli_path ->
            (match run_cost_ledger_turn ~base_path ~trace_id:"codex-failed-cost-1" ~cli_path () with
             | Error _ -> ()
             | Ok _ -> fail "usage limit did not fail the production turn");
            check (list (pair string (option int))) "every frame's thread count, as reported"
              [ "conversation_cumulative", Some 9000
              ; "conversation_cumulative", Some 11000
              ; "conversation_cumulative", Some 11000
              ]
              (raw_cost_rows ~base_path);
            (* Each row names the thread it counts and the app-server's own
               total, which a cumulative count is read against. *)
            let store =
              Cost_ledger.store_of_masc_root
                (Workspace.masc_dir (Workspace.default_config base_path))
            in
            let conversation_of json =
              let open Yojson.Safe.Util in
              match json |> member "usage_projection", json |> member "conversation_id" with
              | `String "raw_observation", `String conversation_id ->
                Some
                  ( conversation_id
                  , json |> member "conversation_position" |> to_string
                  , json |> member "vendor_total_tokens" |> to_int )
              | _ -> None
            in
            check (list (triple string string int)) "thread, position and vendor total"
              [ "thread-1", "fresh", 9700
              ; "thread-1", "fresh", 11740
              ; "thread-1", "fresh", 11740
              ]
              (Dated_jsonl.read_recent store 100
               |> List.filter_map conversation_of
               |> List.sort compare)))
;;

(* A successful Codex turn's frame is written once. The completion hook sees
   the turn after the stream already reported it and writes no row of its
   own. *)
let test_production_keeper_ledgers_each_codex_response_once () =
  let base_path = temp_workspace "masc-codex-production-once-cost-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result; account_chatgpt; thread_result; turn_result
         ; item_completed; token_usage_updated; turn_completed
         ]
         (fun cli_path ->
            (match run_cost_ledger_turn ~base_path ~trace_id:"codex-once-cost-1" ~cli_path () with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok _ -> ());
            check (list (pair string (option int))) "the one frame, written once"
              [ "conversation_cumulative", Some 9000 ]
              (raw_cost_rows ~base_path)))
;;

(* A Codex turn that completes without a usage frame reported nothing on the
   stream. The completion hook's row is then what records that the turn's
   usage is missing, under no scope, rather than the turn leaving no row. *)
let test_production_keeper_marks_a_codex_turn_that_reported_no_usage () =
  let base_path = temp_workspace "masc-codex-production-unreported-cost-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result; account_chatgpt; thread_result; turn_result
         ; item_completed; turn_completed
         ]
         (fun cli_path ->
            (match run_cost_ledger_turn ~base_path ~trace_id:"codex-unreported-cost-1" ~cli_path () with
             | Error error -> fail (Agent_core.Error.to_string error)
             | Ok _ -> ());
            check (list (pair string (option int))) "one row saying the usage is missing"
              [ "unavailable", None ]
              (raw_cost_rows ~base_path)))
;;

let test_production_keeper_resumes_across_trace_rotation () =
  let base_path = temp_workspace "masc-codex-production-resume-" in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; turn_result
         ; item_completed
         ; turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn
                ~base_path
                ~trace_id:"codex-production-trace-1"
                ~user_message:"Start the production fixture thread."
                ~cli_path
                ~model:"gpt-fixture"
                ~turn_instructions:None
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok _ -> ());
       with_fixture
         [ init_result
         ; account_chatgpt
         ; thread_result
         ; resumed_turn_result
         ; resumed_item_completed
         ; resumed_turn_completed
         ]
         (fun cli_path ->
            match
              run_production_keeper_turn
                ~base_path
                ~trace_id:"codex-production-trace-2"
                ~user_message:"Resume the production fixture thread."
                ~cli_path
                ~model:"gpt-fixture"
                ~turn_instructions:None
            with
            | Error error -> fail (Agent_core.Error.to_string error)
            | Ok result ->
              check string
                "production resumed response"
                "MASC_RESUMED_OK"
                result.Keeper_agent_run.response_text);
       match
         Keeper_official_client_session_store.load
           ~base_path
           ~keeper_name:"codex-production-fixture"
       |> Result.map_error Keeper_official_client_session_store.read_error_to_string
       with
       | Error detail -> fail detail
       | Ok None -> fail "production Codex current-owner state disappeared"
       | Ok (Some state) ->
         check int "production cumulative turns" 2 state.turn_count;
         (match state.phase with
          | Settled { session_id; _ } ->
            check string "production thread" "thread-1" session_id
          | Ready | Start _ | Active _ | Turn_inflight _ | Recovery_required _ ->
            fail "production Codex state did not settle"))
;;

(* The second turn resumes the thread the first turn started. Its spend is
   the thread's count now minus the count the first turn left: the resolver
   subtracts the same thread's cursor, so the first turn is not charged
   again. *)
let test_production_keeper_resolves_a_resumed_codex_turn_against_its_thread () =
  let base_path = temp_workspace "masc-codex-production-resumed-spend-" in
  let resumed_token_usage_updated =
    {|{"method":"thread/tokenUsage/updated","params":{"threadId":"thread-1","turnId":"turn-2","tokenUsage":{"total":{"inputTokens":11000,"cachedInputTokens":9500,"cacheWriteInputTokens":0,"outputTokens":740,"reasoningOutputTokens":310,"totalTokens":11740},"last":{"inputTokens":2000,"cachedInputTokens":1500,"cacheWriteInputTokens":0,"outputTokens":40,"reasoningOutputTokens":10,"totalTokens":2040},"modelContextWindow":272000}}}|}
  in
  let run_turn ~trace_id ~user_message lines =
    with_fixture lines (fun cli_path ->
      match
        run_production_keeper_turn_settled
          ~base_path ~trace_id ~user_message ~cli_path ~model:"gpt-fixture"
          ~turn_instructions:None
      with
      | Error error, _ -> fail (Agent_core.Error.to_string error)
      | Ok _, settlement -> settlement.Keeper_agent_run.spend)
  in
  Fun.protect
    ~finally:(fun () -> cleanup_tree base_path)
    (fun () ->
       let first =
         run_turn ~trace_id:"codex-resumed-spend-1" ~user_message:"Start the thread."
           [ init_result; account_chatgpt; thread_result; turn_result
           ; item_completed; token_usage_updated; turn_completed ]
       in
       let second =
         run_turn ~trace_id:"codex-resumed-spend-2" ~user_message:"Resume the thread."
           [ init_result; account_chatgpt; thread_result; resumed_turn_result
           ; resumed_item_completed; resumed_token_usage_updated; resumed_turn_completed ]
       in
       let first_turn =
         Keeper_turn_spend.resolve_turn ~cursor:Keeper_usage_resolution.empty_cursors
           ~observed_at:0.0 first
       in
       let second_turn =
         Keeper_turn_spend.resolve_turn ~cursor:first_turn.cursor ~observed_at:0.0 second
       in
       match second_turn.turn_reading with
       | Some
           { reading =
               { basis =
                   Keeper_usage_resolution.Conversation_counter
                     { conversation_id = "thread-1"
                     ; position = Keeper_usage_resolution.Resumed
                     ; _
                     }
               ; _
               }
           ; resolution = { delta = Some delta; _ }
           ; _
           } ->
         check int "input the second turn added" 2000 delta.input_tokens;
         check int "output the second turn added" 40 delta.output_tokens
       | Some _ | None -> fail "the resumed turn is not resolved against its thread")
;;

let suites =
  [ ( "production Keeper"
    , [ test_case
            "production Keeper unit of an internal turn"
            `Quick
            test_production_keeper_unit_of_an_internal_turn
      ; test_case
            "production Keeper units of two turns"
            `Quick
            test_production_keeper_units_of_two_turns
      ; test_case
            "production Keeper reports Codex token usage"
            `Quick
            test_production_keeper_reports_codex_token_usage
      ; test_case
            "production Keeper records the newest Codex request context"
            `Quick
            test_production_keeper_records_newest_codex_request_context
      ; test_case
            "production Keeper takes a compaction estimate as occupancy"
            `Quick
            test_production_keeper_takes_a_compaction_estimate_as_occupancy
      ; test_case
            "production Keeper carries a failed turn's spend out"
            `Quick
            test_production_keeper_carries_a_failed_turns_spend_out
      ; test_case
            "production Keeper ledgers Codex spend of a failed turn"
            `Quick
            test_production_keeper_ledgers_codex_spend_of_a_failed_turn
      ; test_case
            "production Keeper ledgers each Codex response once"
            `Quick
            test_production_keeper_ledgers_each_codex_response_once
      ; test_case
            "production Keeper marks a Codex turn that reported no usage"
            `Quick
            test_production_keeper_marks_a_codex_turn_that_reported_no_usage
      ; test_case
            "production Keeper resolves a resumed Codex turn against its thread"
            `Quick
            test_production_keeper_resolves_a_resumed_codex_turn_against_its_thread
      ; test_case
            "production Keeper resumes across trace rotation"
            `Quick
            test_production_keeper_resumes_across_trace_rotation
      ; test_case
            "production Keeper turn records its Keeper as the failure recorder"
            `Quick
            test_production_turn_records_its_keeper_as_the_failure_recorder
      ] )
  ; ( "standing instructions"
    , [ test_case "Keeper refreshes the current System on its existing Codex thread"
           `Quick test_keeper_dynamic_context_stays_on_codex_instruction_wire
      ] )
  ; ( "production runtime walk receipt"
    , [ test_case "Unknown400 then429 keeps both candidate failures" `Quick
            (test_production_runtime_walk_receipt ~recover:false)
      ; test_case "successful fallback retains the earlier Unknown400" `Quick
            (test_production_runtime_walk_receipt ~recover:true)
      ; test_case "terminal tool result is durable at the produced-checkpoint handoff" `Quick
            test_production_tool_result_durable_at_handoff
      ] )
  ; ( "production turn over the end of its history"
    , [ test_case "it sends and saves what the whole history does" `Quick
            (test_a_production_turn_reads_the_end_of_its_history ~cut_off:false)
      ; test_case "and closes the call the last turn was cut off in" `Quick
            (test_a_production_turn_reads_the_end_of_its_history ~cut_off:true)
      ] )
  ]
