open Agent_core

module Internal = Agent_core__

module Internal_pipeline = Agent_core__Pipeline
module Internal_runtime = Internal.Execution_runtime
module Internal_codec = Internal.Execution_codec_executor
module Internal_writer = Internal.Execution_lane_writer
module Internal_scope = Internal.Execution_agent_scope

(* A durable response whose every tool call was admitted under its registered
   name, in provider order. *)
let all_admitted_snapshot (response : Llm_provider.Types.api_response)
  : Agent_core__.Execution_provider_response_snapshot.t =
  let count =
    List.length
      (List.filter
         (function
           | Llm_provider.Types.ToolUse _ -> true
           | Llm_provider.Types.Text _ | Thinking _ | ReasoningDetails _ | RedactedThinking _
           | ToolReference _ | ToolResult _ | Image _ | Document _ | Audio _ -> false)
         response.content)
  in
  { Agent_core__.Execution_provider_response_snapshot.response
  ; admission =
      { Agent_core__.Execution_provider_response_snapshot.source_map =
          { Agent_core.Hooks.admitted_tool_sources =
              List.init count (fun index ->
                { Agent_core.Hooks.planned_index = index
                ; source_tool_use_ordinal = index
                ; name_resolution = Agent_core.Hooks.Registered_name
                })
          ; source_tool_use_count = count
          }
      ; unavailable_names = []
      ; unreadable = []
      }
  }
;;

module Internal_binding = Binding_identity

(* Direct pipeline fixtures enter the same boundary as Agent: resolve once
   inside the caller's execution/resume context, then dispatch that frontier.
   Keep resolution errors as results so malformed-resume tests observe them. *)
let run_pipeline_turn ~sw ~api_strategy ?raw_trace_run agent =
  match Internal_pipeline.resolve_turn_frontier agent with
  | Error error -> Error error
  | Ok frontier ->
    Internal_pipeline.run_turn
      ~sw
      ~api_strategy
      ?raw_trace_run
      ~on_reasoning_replay_exclusion:ignore
      ~frontier
      agent
;;

let invocation tool_use_id =
  let schedule : Tool_contract.schedule =
    { planned_index = 0
    ; batch_index = 0
    ; batch_size = 1
    ; execution_mode = Tool_contract.Serial
    }
  in
  Tool_contract.Invocation.create
    ~tool_use_id
    ~turn:0
    ~schedule
    ~completion:Tool_contract.Continue_after_success
;;

let terminal_outcome_name = function
  | Agent.Terminal_succeeded -> "succeeded"
  | Agent.Terminal_failed -> "failed"
  | Agent.Terminal_cancelled -> "cancelled"
;;

let recovery_action_name = function
  | Agent.Retire -> "retire"
  | Agent.Operator_repair_required Agent.Effect_outcome_unknown ->
    "operator_repair:effect_outcome_unknown"
;;

let check_terminal_disposition ~outcome ~recovery = function
  | None -> Alcotest.fail "terminal disposition callback was not invoked"
  | Some disposition ->
    Alcotest.(check string)
      "terminal outcome"
      outcome
      (terminal_outcome_name disposition.Agent.outcome);
    Alcotest.(check string)
      "terminal recovery action"
      recovery
      (recovery_action_name disposition.Agent.recovery)
;;

let transport_returning response =
  Llm_provider.Llm_transport.custom ({ Llm_provider.Llm_transport.complete_sync =
      (fun _req ->
        { Llm_provider.Llm_transport.response = Ok response; latency_ms = Some 0 })
  ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _req -> Ok response)
  })
;;

(* Every "turn completed" record agent core emitted, as
   (level, turn, stop) in emission order. A record missing either field is a
   contract break, not a filtered row. *)
let turn_completed_records (records : Log.record list) =
  List.filter_map
    (fun (record : Log.record) ->
       if
         String.equal record.module_name "agent"
         && String.equal record.message "turn completed"
       then (
         let turn =
           List.find_map
             (function
               | Log.I ("turn", turn) -> Some turn
               | _ -> None)
             record.fields
         in
         let stop =
           List.find_map
             (function
               | Log.S ("stop", stop) -> Some stop
               | _ -> None)
             record.fields
         in
         match turn, stop with
         | Some turn, Some stop -> Some (Log.level_to_string record.level, turn, stop)
         | None, _ | _, None ->
           Alcotest.fail "turn completed record without a turn or stop field")
       else None)
    records
;;

(* Run [f] with agent-core log records collected at DEBUG; the global level and
   sinks are restored afterwards. Returns [f]'s value and the records. *)
let with_debug_log_records f =
  let sink, get_records = Log.collector_sink () in
  Log.clear_sinks ();
  Log.set_global_level Log.Debug;
  Log.add_sink sink;
  Fun.protect
    ~finally:(fun () ->
      Log.clear_sinks ();
      Log.set_global_level Log.Info)
    (fun () ->
       let value = f () in
       value, get_records ())
;;

(* A tracer that records every span the run opens as (name, turn), in start
   order, so a test can read the ordinal the [agent_turn] span was opened under. *)
let recording_tracer () : Tracing.t * (unit -> (string * int) list) =
  let spans = ref [] in
  let module Recording : Tracing.TRACER with type span = unit = struct
    type span = unit

    let start_span (attrs : Tracing.span_attrs) =
      spans := (attrs.name, attrs.turn) :: !spans
    ;;

    let end_span () ~ok:_ = ()
    let add_event () _ = ()
    let add_attrs () _ = ()
    let add_link () ~trace_id:_ ~span_id:_ = ()
    let trace_id () = None
    let span_id () = None
    let trace_context_headers () = []

    let with_span attrs f =
      start_span attrs;
      f ()
    ;;
  end
  in
  (module Recording : Tracing.TRACER), fun () -> List.rev !spans
;;

let agent_turn_span_ordinals spans =
  List.filter_map
    (fun (name, turn) -> if String.equal name "agent_turn" then Some turn else None)
    spans
;;

let unwrap_raw_trace = function
  | Ok value -> value
  | Error error -> Alcotest.fail (Error.to_string error)
;;

(* Manually interrupted runs have the same prompt evidence as the
   locator published by a fresh public run. *)
let input_locator scope text =
  Internal_scope.bind_input (Internal_scope.scope_locator scope)
    ~index:0 (Types.user_msg text)
;;

let with_execution_test_dir prefix f =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let runtime =
    match
      Agent.create_execution_runtime
        ~sw
        ~domain_mgr:(Eio.Stdenv.domain_mgr env)
        ~domain_count:1
    with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let native_path = Filename.temp_file prefix ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
  Eio.Switch.on_release sw (fun () -> Eio.Path.rmtree ~missing_ok:true dir);
  f ~env ~sw ~runtime ~dir
;;

(* Deliberately broken observation fixture: even a body exception is replaced
   by an ordinary diagnostic exception. Agent.run must preserve its checkpoint
   authority and real Eio cancellation through this public tracer boundary. *)
let failing_scope_observer : Tracing.t =
  (module struct
    include Tracing.Null_tracer

    let with_span _attrs f =
      match f () with
      | _ -> raise (Failure "injected tracer finalization failure")
      | exception _ -> raise (Failure "injected tracer finalization failure")
  end)
;;

let durable_tool_response
      ?(id = "durable-provider-response")
      ?(model = "persisted-provider-model")
      ?(usage = None)
      tool_uses
  =
  { Types.id
  ; model
  ; unreadable_tool_uses = []
  ; stop_reason = Types.StopToolUse
  ; content =
      List.map (fun (id, name, input) -> Llm_provider.Types.ToolUse { id; name; input }) tool_uses
  ; usage
  ; telemetry = None
  }
;;

let record_durable_provider_response provider response =
  match Internal_scope.record_provider_response provider (all_admitted_snapshot response) with
  | Ok () -> ()
  | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
;;

let test_agent_run_resumes_tool_without_duplicate_effects
      ?(extra_restored_messages = [])
      ?(resume_prompt = "run the tool")
      ?(expect_reject = false)
      ?(writer_exited = false)
      ?(recorded = false)
      ~settled
      ()
  =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun runtime_sw ->
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let runtime =
    match Agent.create_execution_runtime ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let internal_runtime =
    match Internal_runtime.create ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
  in
  let codec = Internal_codec.of_runtime internal_runtime in
  let native_path = Filename.temp_file "agent_core-agent-resume-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       let config =
         { (Types.default_config ~model:"test-model") with
           name = "durable-agent-resume-test"
         }
       in
       let tool_input = `Assoc [ "value", `Int 7 ] in
       let tool_use_id = "restart-tool-use" in
       let schedule : Tool_contract.schedule =
         { planned_index = 0
         ; batch_index = 0
         ; batch_size = 1
         ; execution_mode = Tool_contract.Serial
         }
       in
       let locator_json = ref None in
       let exception Effect_interrupted_after_attempt in
       let provider_config =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~model_id:"test-model"
           ~base_url:"http://resume.invalid"
           ~api_key:""
           ~request_path:"/v1/chat/completions"
           ()
       in
       let binding =
         match
           Internal_binding.of_provider_config
             ~transport:Internal_binding.Injected
             provider_config
         with
         | Ok binding -> binding
         | Error detail -> Alcotest.fail detail
       in
       (match
          Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
            let scope =
              match
                Internal_scope.start ~writer ~agent_name:"durable-agent-resume-test"
              with
              | Ok scope -> scope
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            locator_json
            := Some
                 (Internal_scope.scope_locator_to_yojson
                    (input_locator scope "run the tool"));
            let turn =
              match Internal_scope.open_turn scope ~ordinal:0 with
              | Ok turn -> turn
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            let provider =
              match Internal_scope.open_provider_attempt turn ~ordinal:0 binding with
              | Ok provider -> provider
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            record_durable_provider_response
              provider
              (durable_tool_response [ tool_use_id, "durable_tool", tool_input ]);
            let invocation =
              Tool_contract.Invocation.create
                ~tool_use_id
                ~turn:0
                ~schedule
                ~completion:Tool_contract.Continue_after_success
            in
            let durable =
              match
                Internal_scope.open_invocation
                  provider
                  ~invocation
                  ~tool_name:"durable_tool"
                  ~input:tool_input
              with
              | Ok durable -> durable
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            match
              Internal_scope.execute
                durable
                ~invoke:(fun ~start_child:_ ~tool_name:_ ~input:_ ->
                  if settled
                  then "settled-before-restart", Types.Tool_succeeded
                  else raise Effect_interrupted_after_attempt)
            with
            | Ok (Internal_scope.Executed _) when settled -> ()
            | Ok (Internal_scope.Executed _) ->
              Alcotest.fail "unknown-effect fixture unexpectedly settled"
            | Ok (Internal_scope.Replayed _) ->
              Alcotest.fail "fixture unexpectedly replayed its first tool effect"
            | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            | exception Effect_interrupted_after_attempt when not settled -> ()
            | exception Effect_interrupted_after_attempt ->
              Alcotest.fail "settled fixture interrupted its tool effect")
        with
        | Ok () -> ()
        | Error failure -> Alcotest.fail (Internal_writer.scope_failure_to_string failure));
       let locator =
         match Option.get !locator_json |> Agent.execution_locator_of_yojson with
         | Ok locator -> locator
         | Error detail -> Alcotest.fail detail
       in
       let response = Provider_mock.text_response "done-after-restart" [] in
       let transport : Llm_provider.Llm_transport.t =
         Llm_provider.Llm_transport.custom ({ complete_sync =
             (fun _request ->
               { Llm_provider.Llm_transport.response = Ok response; latency_ms = Some 0 })
         ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> Ok response)
         })
       in
       let effect_count = ref 0 in
       let pre_hook_count = ref 0 in
       let post_hook_count = ref 0 in
       let terminal_disposition = ref None in
       let told_settled = ref 0 in
       let descriptor =
         if recorded
         then
           Some
             (Tool.recorded
                { settled = (fun (_ : Tool_contract.Invocation.t) -> incr told_settled) }
                (Tool.ordinary_descriptor Tool_contract.Serial))
         else None
       in
       let asked_again = recorded && not settled in
       let tool =
         Tool.create
           ?descriptor
           ~name:"durable_tool"
           ~description:"must not rerun after restart"
           ~parameters:[]
           (fun _input ->
              incr effect_count;
              Ok { Types.content = "duplicate"; content_blocks = None; _meta = None })
       in
       let hooks =
         { Hooks.empty with
           pre_tool_use =
             Some
               (fun _event ->
                 incr pre_hook_count;
                 Hooks.Continue)
         ; post_tool_use =
             Some
               (fun _event ->
                 incr post_hook_count;
                 Hooks.Continue)
         }
       in
       let options =
         { Agent.default_options with
           transport = Some transport
         ; provider_config = Some (Provider_mock.to_provider_config ())
         ; hooks
         }
       in
       let agent =
         Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env) ~config ~tools:[ tool ] ~options ()
       in
       Agent.set_state
         agent
         { provider_binding = None; config
         ; messages =
             [ { origin = Llm_provider.Types.Conversation;  Types.role = User
               ; content = [ Text "run the tool" ]
               ; name = None
               ; tool_call_id = None
               ; metadata = []
               }
             ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
               ; content =
                   [ ToolUse
                       { id = tool_use_id; name = "durable_tool"; input = tool_input }
                   ]
               ; name = None
               ; tool_call_id = None
               ; metadata = []
               }
             ]
             @ extra_restored_messages
         ; turn_count = 1
         ; usage = Types.empty_usage
         };
       let execution_store =
         Agent.execution_store
           ~runtime
           ~dir
           ~on_terminal_disposition:(fun disposition ->
             terminal_disposition := Some disposition;
             Ok ())
           ~resume:
             (if writer_exited
              then Agent.Resume_after_writer_exit locator
              else Agent.Resume_writer_exit_unproven locator)
           ()
       in
       let run_result = Agent.run ~sw:runtime_sw ~execution_store agent resume_prompt in
       if expect_reject
       then (
         (* Fail-closed: a resume prompt that does not match the run's original
            prompt is rejected before the durable scope reopens. The rejection
            short-circuits [Agent_input.prepare] ahead of any journal I/O, so the
            settled tool effect is never rerun. *)
         (match run_result with
          | Error
              (Error.Config (Error.InvalidConfig { field = "execution_store.resume"; _ }))
            -> ()
          | Error error ->
            Alcotest.failf
              "expected resume-input rejection, got: %s"
              (Error.to_string error)
          | Ok _ -> Alcotest.fail "expected resume-input rejection, but resume succeeded");
         Alcotest.(check int) "rejected resume does not run tool handler" 0 !effect_count)
       else (
         (match settled, writer_exited, run_result with
          | true, _, Ok response ->
            Alcotest.(check string)
              "terminal response"
              "done-after-restart"
              (Types.text_of_response response);
            (* The journal does not keep when the result settled, so the
               replayed Tool message carries no appended-at stamp (RFC
               replayed-tool-results-carry-their-time, D1). *)
            Alcotest.(check bool)
              "the journal-replayed Tool message is the only one and is unstamped"
              true
              ((Agent.state agent).messages
               |> List.filter (fun (message : Types.message) -> message.role = Types.Tool)
               |> List.map (fun (message : Types.message) ->
                 Types.Tool_results_appended_at.classify message.metadata)
               = [ Types.Tool_results_appended_at.Absent ])
          | false, true, Ok response ->
            Alcotest.(check string)
              "terminal response"
              "done-after-restart"
              (Types.text_of_response response);
            Alcotest.(check bool)
              "the cut Tool reaches the model as a writer-exited failure"
              (not asked_again)
              (List.exists
                 (fun (message : Types.message) ->
                    List.exists
                      (function
                        | Types.ToolResult
                            { tool_use_id = id
                            ; outcome =
                                Types.Tool_failed
                                  { failure_kind = Types.Writer_exited_tool_error; _ }
                            ; _
                            } -> String.equal id tool_use_id
                        | _ -> false)
                      message.content)
                 (Agent.state agent).messages)
          | true, _, Error error | false, true, Error error ->
            Alcotest.fail (Error.to_string error)
          | false, false, Error (Error.Internal _) -> ()
          | false, false, Error error ->
            Alcotest.failf
              "unknown effect changed error category: %s"
              (Error.to_string error)
          | false, false, Ok _ -> Alcotest.fail "unknown effect unexpectedly completed");
         Alcotest.(check int)
           "only the cut call of a recorded Tool runs its handler"
           (if asked_again then 1 else 0)
           !effect_count;
         Alcotest.(check int)
           "the recorder hears that the journal holds the result of the call it was asked"
           (if asked_again then 1 else 0)
           !told_settled;
         Alcotest.(check int) "settled pre-tool hook is not rerun" 0 !pre_hook_count;
         Alcotest.(check int)
           "settled post-tool hook is not rerun"
           (if asked_again then 1 else 0)
           !post_hook_count;
         if settled || writer_exited
         then
           check_terminal_disposition
             ~outcome:"succeeded"
             ~recovery:"retire"
             !terminal_disposition
         else
           check_terminal_disposition
             ~outcome:"failed"
             ~recovery:"operator_repair:effect_outcome_unknown"
             !terminal_disposition))
;;

(* Regression for #2683: a fully-settled turn interrupted between the provider
   close, the turn close, and the root finish must resume through the public
   [Agent.run ~resume] surface instead of aborting the root as Failed.
   [close_success] commits the provider close and turn close as two journal
   transactions and the root [finish] is a third, so a crash leaves either
   [Window_provider_closed] (provider Closed Succeeded, turn Open) or
   [Window_turn_closed] (turn Closed Succeeded). Both are idempotent completed
   boundaries: the tool effect is durably settled and must be replayed, not
   re-run, and the run must complete Succeeded. [Window_turn_failed] pins the
   fail-closed contract: a Closed [Failed] turn stays an error, never a bogus
   success. *)
type settled_window =
  | Window_provider_closed
  | Window_turn_closed
  | Window_turn_failed

let test_agent_run_resumes_settled_closed_turn
      ?(persisted_completion = Tool_contract.Continue_after_success)
      ?(resume_tool_present = true)
      ?(expect_terminal = false)
      ~window
      ()
  =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun runtime_sw ->
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let runtime =
    match Agent.create_execution_runtime ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let internal_runtime =
    match Internal_runtime.create ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
  in
  let codec = Internal_codec.of_runtime internal_runtime in
  let native_path = Filename.temp_file "agent_core-agent-settled-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       let config =
         { (Types.default_config ~model:"test-model") with
           name = "durable-agent-settled-test"
         }
       in
       let tool_input = `Assoc [ "value", `Int 7 ] in
       let tool_use_id = "settled-tool-use" in
       let persisted_response =
         durable_tool_response
           ~id:"persisted-terminal-response-id"
           ~model:"persisted-provider-model"
           ~usage:
             (Some
                { Types.input_tokens = 17
                ; output_tokens = 23
                ; cache_creation_input_tokens = 5
                ; cache_read_input_tokens = 7
                ; cost_usd = Some 0.125
                })
           [ tool_use_id, "durable_tool", tool_input ]
       in
       let schedule : Tool_contract.schedule =
         { planned_index = 0
         ; batch_index = 0
         ; batch_size = 1
         ; execution_mode = Tool_contract.Serial
         }
       in
       let locator_json = ref None in
       let provider_config =
         Llm_provider.Provider_config.make
           ~kind:Llm_provider.Provider_config.OpenAI_compat
           ~model_id:"test-model"
           ~base_url:"http://resume.invalid"
           ~api_key:""
           ~request_path:"/v1/chat/completions"
           ()
       in
       let binding =
         match
           Internal_binding.of_provider_config
             ~transport:Internal_binding.Injected
             provider_config
         with
         | Ok binding -> binding
         | Error detail -> Alcotest.fail detail
       in
       (* Build the durable journal to the exact crash-window topology: a settled
          tool invocation whose provider (and, for [Window_turn_closed], turn) is
          Closed Succeeded, with the run root deliberately left Running (no
          [finish]). *)
       (match
          Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
            let scope =
              match
                Internal_scope.start ~writer ~agent_name:"durable-agent-settled-test"
              with
              | Ok scope -> scope
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            locator_json
            := Some
                 (Internal_scope.scope_locator_to_yojson
                    (input_locator scope "run the tool"));
            let turn =
              match Internal_scope.open_turn scope ~ordinal:0 with
              | Ok turn -> turn
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            let provider =
              match Internal_scope.open_provider_attempt turn ~ordinal:0 binding with
              | Ok provider -> provider
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            record_durable_provider_response provider persisted_response;
            let invocation =
              Tool_contract.Invocation.create
                ~tool_use_id
                ~turn:0
                ~schedule
                ~completion:persisted_completion
            in
            let durable =
              match
                Internal_scope.open_invocation
                  provider
                  ~invocation
                  ~tool_name:"durable_tool"
                  ~input:tool_input
              with
              | Ok durable -> durable
              | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
            in
            (match
               Internal_scope.execute
                 durable
                 ~invoke:(fun ~start_child:_ ~tool_name:_ ~input:_ ->
                   "settled-before-restart", Types.Tool_succeeded)
             with
             | Ok (Internal_scope.Executed _) -> ()
             | Ok (Internal_scope.Replayed _) ->
               Alcotest.fail "fixture unexpectedly replayed its first tool effect"
             | Error error -> Alcotest.fail (Internal_scope.error_to_string error));
            (match
               Internal_scope.close_provider_attempt
                 provider
                 Internal.Execution_event.Succeeded
             with
             | Ok () -> ()
             | Error error -> Alcotest.fail (Internal_scope.error_to_string error));
            match window with
            | Window_provider_closed -> ()
            | Window_turn_closed ->
              (match
                 Internal_scope.close_turn turn Internal.Execution_event.Succeeded
               with
               | Ok () -> ()
               | Error error -> Alcotest.fail (Internal_scope.error_to_string error))
            | Window_turn_failed ->
              (match
                 Internal_scope.close_turn
                   turn
                   (Internal.Execution_event.Failed
                      { kind = Internal.Execution_event.Internal_failure
                      ; detail = "injected settled-turn failure"
                      ; data = None
                      })
               with
               | Ok () -> ()
               | Error error -> Alcotest.fail (Internal_scope.error_to_string error)))
        with
        | Ok () -> ()
        | Error failure -> Alcotest.fail (Internal_writer.scope_failure_to_string failure));
       let locator =
         match Option.get !locator_json |> Agent.execution_locator_of_yojson with
         | Ok locator -> locator
         | Error detail -> Alcotest.fail detail
       in
       let response = Provider_mock.text_response "done-after-restart" [] in
       let provider_call_count = ref 0 in
       let transport : Llm_provider.Llm_transport.t =
         Llm_provider.Llm_transport.custom ({ complete_sync =
             (fun _request ->
               incr provider_call_count;
               { Llm_provider.Llm_transport.response = Ok response; latency_ms = Some 0 })
         ; complete_stream =
             (fun ?on_telemetry:_ ~on_event:_ _request ->
               incr provider_call_count;
               Ok response)
         })
       in
       let effect_count = ref 0 in
       let terminal_disposition = ref None in
       let tool =
         Tool.create
           ~name:"durable_tool"
           ~description:"must not rerun after restart"
           ~parameters:[]
           (fun _input ->
              incr effect_count;
              Ok { Types.content = "duplicate"; content_blocks = None; _meta = None })
       in
       let bus = Event_bus.create () in
       let subscription = Event_bus.subscribe bus
           ~config:(Result.get_ok (Event_bus.subscription_config ~capacity:32 ~overflow:Drop_newest)) in
       let options =
         { Agent.default_options with
           transport = Some transport
         ; provider_config = Some (Provider_mock.to_provider_config ())
         ; event_bus = Some bus
         }
       in
       let agent =
         Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
           ~net:(Eio.Stdenv.net env)
           ~config
           ~tools:(if resume_tool_present then [ tool ] else [])
           ~options
           ()
       in
       (* The settled tool turn's checkpoint (After_tool_results_appended) is
          restored: the ToolUse and its recovered ToolResult are already present,
          so resume replays the settled result without re-running the effect. *)
       Agent.set_state
         agent
         { provider_binding = None; config
         ; messages =
             [ { origin = Llm_provider.Types.Conversation;  Types.role = User
               ; content = [ Text "run the tool" ]
               ; name = None
               ; tool_call_id = None
               ; metadata = []
               }
             ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
               ; content =
                   [ ToolUse
                       { id = tool_use_id; name = "durable_tool"; input = tool_input }
                   ]
               ; name = None
               ; tool_call_id = None
               ; metadata = []
               }
             ; { origin = Llm_provider.Types.Conversation;  Types.role = Tool
               ; content =
                   [ ToolResult
                       { tool_use_id
                       ; content = "settled-before-restart"
                       ; outcome = Types.Tool_succeeded
                       ; json = None
                       ; content_blocks = None
                       }
                   ]
               ; name = None
               ; tool_call_id = None
               ; metadata = []
               }
             ]
         ; turn_count = 1
         ; usage = Types.empty_usage
         };
       let execution_store =
         Agent.execution_store
           ~runtime
           ~dir
           ~on_terminal_disposition:(fun disposition ->
             terminal_disposition := Some disposition;
             Ok ())
           ~resume:(Agent.Resume_writer_exit_unproven locator)
           ()
       in
       (match window, Agent.run ~sw:runtime_sw ~execution_store agent "run the tool" with
        | (Window_provider_closed | Window_turn_closed), Ok response when expect_terminal
          ->
          Alcotest.(check bool)
            "persisted terminal response provenance is exact"
            true
            (response = persisted_response)
        | (Window_provider_closed | Window_turn_closed), Ok response ->
          Alcotest.(check string)
            "settled turn resumes and completes"
            "done-after-restart"
            (Types.text_of_response response)
        | (Window_provider_closed | Window_turn_closed), Error error ->
          Alcotest.failf
            "settled turn resume aborted instead of completing: %s"
            (Error.to_string error)
        | Window_turn_failed, Error _ -> ()
        | Window_turn_failed, Ok _ ->
          Alcotest.fail "closed-Failed turn must not resume as a bogus success");
       Alcotest.(check int) "settled tool handler is not rerun" 0 !effect_count;
       Alcotest.(check int)
         "provider count follows persisted completion"
         (match window with
          | Window_turn_failed -> 0
          | Window_provider_closed | Window_turn_closed ->
            if expect_terminal then 0 else 1)
         !provider_call_count;
       let projection = match Agent.open_execution_projection ~runtime ~dir locator with
         | Ok projection -> projection
         | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
       let observations = match Agent.Execution_projection.read_bus_observations projection
           ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
         | Ok page -> page.observations
         | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
       let completed_zero event = match event.Event_bus.payload with
         | TurnCompleted {turn=0;_} -> true | _ -> false in
       let durable = List.filter (fun (o:Agent.Execution_projection.bus_observation)->completed_zero o.event)
           observations in
       Alcotest.(check int) "resumed completed turn has one canonical close observation"
         (match window with Window_turn_failed -> 0 | Window_provider_closed | Window_turn_closed -> 1)
         (List.length durable);
       let live = List.filter completed_zero (Event_bus.drain subscription) in
       Alcotest.(check int) "live subscription emits only newly committed resume close"
         (match window with Window_provider_closed -> 1 | Window_turn_closed | Window_turn_failed -> 0)
         (List.length live);
       List.iter (fun event -> Alcotest.(check bool) "resume completion keeps canonical source identity" true
         (List.exists (fun (o:Agent.Execution_projection.bus_observation) -> o.event=event) durable)) live;
       match window with
       | Window_provider_closed | Window_turn_closed ->
         check_terminal_disposition
           ~outcome:"succeeded"
           ~recovery:"retire"
           !terminal_disposition
       | Window_turn_failed -> ())
;;

(* The same durable crash window as the tool fixture above, with no ToolUse
   turn: the provider answer and turn are closed, but the root is Running.
   Replay must retain the persisted frontier, not depend on a new AfterTurn. *)
let check_recovered_terminal agent success =
  match Agent.lifecycle_snapshot agent with
  | None -> Alcotest.fail "a resumed run did not publish a lifecycle"
  | Some snapshot ->
    let expected = if success then Agent_lifecycle.Completed else Failed in
    Alcotest.(check string) "lifecycle agrees with the returned result"
      (Agent_lifecycle.show_lifecycle_status expected)
      (Agent_lifecycle.show_lifecycle_status snapshot.status);
    Alcotest.(check bool) "recovery recorded its own completion" true
      (Option.is_some snapshot.finished_at);
    Alcotest.(check bool) "no fresh provider progress was observed" true
      (snapshot.first_progress_at = None && snapshot.last_progress_at = None)
;;
