open Agent_core
open Test_pipeline_fixture

module Internal = Agent_core__

module Internal_runtime = Internal.Execution_runtime
module Internal_codec = Internal.Execution_codec_executor
module Internal_writer = Internal.Execution_lane_writer
module Internal_scope = Internal.Execution_agent_scope

module Internal_binding = Binding_identity

(* A run can hold only the end of its history, and a restart the whole one. The
   position of the message it started from is of the whole. *)
let test_an_input_is_found_by_its_place_in_the_whole_history () =
  with_execution_test_dir "agent_core-input-place-"
  @@ fun ~env ~sw ~runtime:_ ~dir ->
  let runtime =
    match Internal_runtime.create ~sw ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
  in
  let earlier = List.map Types.user_msg [ "first"; "second" ] in
  let input = Types.user_msg "third" in
  let locator =
    match
      Internal_writer.run ~codec:(Internal_codec.of_runtime runtime) ~dir (fun ~sw:_ writer ->
        match Internal_scope.start ~writer ~agent_name:"input-place" with
        | Ok scope ->
          Internal_scope.bind_input
            (Internal_scope.scope_locator scope)
            ~index:(List.length earlier)
            input
        | Error error -> Alcotest.fail (Internal_scope.error_to_string error))
    with
    | Ok locator -> locator
    | Error error -> Alcotest.fail (Internal_writer.scope_failure_to_string error)
  in
  let found ~first_message messages =
    Result.is_ok (Internal_scope.verify_input locator ~first_message ~messages ~supplied:None)
  in
  Alcotest.(check bool) "in the whole history" true (found ~first_message:0 (earlier @ [ input ]));
  Alcotest.(check bool) "in its end" true
    (found ~first_message:(List.length earlier) [ input ]);
  Alcotest.(check bool) "not in an end taken for the whole" false (found ~first_message:0 [ input ]);
  Alcotest.(check bool) "not in an end that starts after it" false
    (found ~first_message:(List.length earlier + 1) [ input ])
;;

let test_agent_run_uses_durable_tool_authority () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun runtime_sw ->
  let runtime =
    match
      Agent.create_execution_runtime
        ~sw:runtime_sw
        ~domain_mgr:(Eio.Stdenv.domain_mgr env)
        ~domain_count:1
    with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  let native_path = Filename.temp_file "agent_core-agent-execution-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       let locator_persisted = ref false in
       let effect_after_locator = ref false in
       let effect_count = ref 0 in
       let completion_cursor = ref None in
       let terminal_disposition = ref None in
       let committed_cursor () =
         let authority =
           Eio.Path.load Eio.Path.(dir / "events.v1.commit") |> Yojson.Safe.from_string
         in
         match authority with
         | `Assoc outer ->
           (match List.assoc_opt "authority" outer with
            | Some (`Assoc fields) ->
              (match List.assoc_opt "last_seq" fields with
               | Some (`Int value) -> value
               | _ -> Alcotest.fail "execution authority has no integer last_seq")
            | _ -> Alcotest.fail "execution commit has no authority object")
         | _ -> Alcotest.fail "execution commit authority is not an object"
       in
       let responses =
         ref
           (Provider_mock.tool_then_text
              ~tool_name:"durable_tool"
              ~tool_input:(`Assoc [ "value", `Int 7 ])
              ~final_text:"done"
              ()
            |> List.map (fun response -> response []))
       in
       let next_response () =
         match !responses with
         | response :: rest ->
           responses := rest;
           Ok response
         | [] ->
           Error
             (Llm_provider.Http_error.AcceptRejected
                { reason = "durable execution test exhausted responses" })
       in
       let transport : Llm_provider.Llm_transport.t =
         Llm_provider.Llm_transport.custom ({ complete_sync =
             (fun _request ->
               { Llm_provider.Llm_transport.response = next_response ()
               ; latency_ms = Some 0
               })
         ; complete_stream =
             (fun ?on_telemetry:_ ~on_event:_ _request -> next_response ())
         })
       in
       let event_bus = Event_bus.create () in
       let event_config =
         Event_bus.subscription_config ~capacity:32 ~overflow:Event_bus.Drop_newest
         |> Result.get_ok
       in
       let event_subscription = Event_bus.subscribe ~config:event_config event_bus in
       let tool =
         Tool.create
           ~name:"durable_tool"
           ~description:"durable execution test"
           ~parameters:[]
           (fun _input ->
              incr effect_count;
              effect_after_locator := !locator_persisted;
              Ok { Types.content = "tool-result"; content_blocks = None; _meta = None })
       in
       let options =
         { Agent.default_options with
           transport = Some transport
         ; provider_config = Some (Provider_mock.to_provider_config ())
         ; event_bus = Some event_bus
         ; on_run_complete =
             Some
               (fun succeeded ->
                 Alcotest.(check bool) "completion reports success" true succeeded;
                 completion_cursor := Some (committed_cursor ()))
         }
       in
       let agent =
         Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
           ~net:(Eio.Stdenv.net env)
           ~config:
             { (Types.default_config ~model:"test-model") with
               name = "durable-agent-run-test"
             }
           ~tools:[ tool ]
           ~options
           ()
       in
       let execution_store =
         Agent.execution_store
           ~runtime
           ~dir
           ~on_scope_ready:(fun locator ->
             (match Agent.execution_locator_to_yojson locator with
              | `Assoc fields ->
                Alcotest.(check bool)
                  "locator contains durable run identity"
                  true
                  (List.mem_assoc "run_id" fields)
              | _ -> Alcotest.fail "execution locator is not an object");
             locator_persisted := true;
             Ok ())
           ~on_terminal_disposition:(fun disposition ->
             ignore (committed_cursor ());
             terminal_disposition := Some disposition;
             Ok ())
           ()
       in
       (match Agent.run ~sw:runtime_sw ~execution_store agent "run the tool" with
        | Ok response ->
          Alcotest.(check string)
            "terminal response"
            "done"
            (Types.text_of_response response)
        | Error error -> Alcotest.fail (Error.to_string error));
       Alcotest.(check int) "tool effect executes once" 1 !effect_count;
       Alcotest.(check bool)
         "locator is durable before tool effect"
         true
         !effect_after_locator;
       check_terminal_disposition
         ~outcome:"succeeded"
         ~recovery:"retire"
         !terminal_disposition;
       Alcotest.(check (option int))
         "completion observes the final durable cursor"
         (Some (committed_cursor ()))
         !completion_cursor;
       let public_tool_events =
         Event_bus.drain event_subscription
         |> List.filter (fun (event : Event_bus.event) ->
           match event.payload with
           | ToolCalled _ | ToolCompleted _ -> true
           | AgentStarted _
           | AgentCompleted _
           | AgentYielded _
           | AgentInputRequired _
           | AgentFailed _
           | AgentCancelled _
           | TurnStarted _
           | TurnReady _
           | TurnCompleted _
           | ElicitationCompleted _
           | ToolApprovalCompleted _
           | InferenceTelemetry _
           | Custom _ -> false)
       in
       Alcotest.(check int)
         "durable authority preserves public ToolCalled and ToolCompleted"
         2
         (List.length public_tool_events))
;;

(* #30728, #32715: the provider asked for [missing_tool] and then
   [durable_tool]; admission refused the first and kept the second. The
   process ends after that response is durable. The resumed process must hand
   hosts the original source map -- the kept call was the provider's second
   call, not its first -- and answer the refused call after the kept call's
   result, exactly as the fresh turn would. [settled] places the crash after
   the kept call's result settled but before the checkpoint held it. *)
let test_resume_restores_tool_admission ~settled () =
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
  let native_path = Filename.temp_file "agent_core-admission-resume-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       let config =
         { (Types.default_config ~model:"test-model") with
           name = "admission-resume-test"
         }
       in
       let tool_input = `Assoc [ "value", `Int 7 ] in
       let tool_use_id = "kept-tool-use" in
       let source_map : Hooks.admitted_tool_source_map =
         { Hooks.admitted_tool_sources =
             [ { Hooks.planned_index = 0
               ; source_tool_use_ordinal = 1
               ; name_resolution = Hooks.Registered_name
               }
             ]
         ; source_tool_use_count = 2
         }
       in
       let snapshot : Internal.Execution_provider_response_snapshot.t =
         { Internal.Execution_provider_response_snapshot.response =
             durable_tool_response [ tool_use_id, "durable_tool", tool_input ]
         ; admission =
             { Internal.Execution_provider_response_snapshot.source_map
             ; unavailable_names = [ "missing_tool" ]
             ; unreadable = []
             }
         }
       in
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
       let scope_ok = function
         | Ok value -> value
         | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
       in
       let locator_json = ref None in
       (match
          Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
            let scope =
              scope_ok (Internal_scope.start ~writer ~agent_name:"admission-resume-test")
            in
            locator_json
            := Some
                 (Internal_scope.scope_locator_to_yojson
                    (input_locator scope "run the tool"));
            let turn = scope_ok (Internal_scope.open_turn scope ~ordinal:0) in
            let provider =
              scope_ok (Internal_scope.open_provider_attempt turn ~ordinal:0 binding)
            in
            scope_ok (Internal_scope.record_provider_response provider snapshot);
            if settled
            then (
              let invocation =
                Tool_contract.Invocation.create
                  ~tool_use_id
                  ~turn:0
                  ~schedule:
                    { Tool_contract.planned_index = 0
                    ; batch_index = 0
                    ; batch_size = 1
                    ; execution_mode = Tool_contract.Serial
                    }
                  ~completion:Tool_contract.Continue_after_success
              in
              let durable =
                scope_ok
                  (Internal_scope.open_invocation
                     provider
                     ~invocation
                     ~tool_name:"durable_tool"
                     ~input:tool_input)
              in
              match
                Internal_scope.execute
                  durable
                  ~invoke:(fun ~start_child:_ ~tool_name:_ ~input:_ ->
                    "settled-before-restart", Types.Tool_succeeded)
              with
              | Ok (Internal_scope.Executed _) -> ()
              | Ok (Internal_scope.Replayed _) ->
                Alcotest.fail "fixture replayed its first tool effect"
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
       let transport : Llm_provider.Llm_transport.t =
         Llm_provider.Llm_transport.custom
           { complete_sync =
               (fun _request ->
                 { Llm_provider.Llm_transport.response = Ok response; latency_ms = Some 0 })
           ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> Ok response)
           }
       in
       let effect_count = ref 0 in
       let restored_turns = ref [] in
       let collected_turns = ref [] in
       let tool =
         Tool.create
           ~name:"durable_tool"
           ~description:"the call admission kept"
           ~parameters:[]
           (fun _input ->
              incr effect_count;
              Ok { Types.content = "ran-after-restart"; content_blocks = None; _meta = None })
       in
       let hooks =
         { Hooks.empty with
           after_turn =
             Some
               (function
                 | Hooks.AfterRestoredTurn { turn; tool_source_map; response = _ } ->
                   restored_turns := (turn, tool_source_map) :: !restored_turns;
                   Hooks.Continue
                 | Hooks.AfterTurn { turn; _ } ->
                   collected_turns := turn :: !collected_turns;
                   Hooks.Continue
                 | Hooks.BeforeTurn _ | Hooks.BeforeTurnParams _ | Hooks.PreToolUse _
                 | Hooks.PostToolUse _ | Hooks.PostToolUseFailure _ | Hooks.OnStop _
                 | Hooks.OnError _ | Hooks.OnToolError _ -> Hooks.Continue)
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
         Agent.create
           ~media_store:(Agent_core.History.Memory_store.create ())
           ~net:(Eio.Stdenv.net env)
           ~config
           ~tools:[ tool ]
           ~options
           ()
       in
       Agent.set_state
         agent
         { provider_binding = None
         ; config
         ; messages =
             [ { origin = Llm_provider.Types.Conversation
               ; Types.role = User
               ; content = [ Text "run the tool" ]
               ; name = None
               ; tool_call_id = None
               ; metadata = []
               }
             ; { origin = Llm_provider.Types.Conversation
               ; Types.role = Assistant
               ; content =
                   [ ToolUse { id = tool_use_id; name = "durable_tool"; input = tool_input } ]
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
           ~resume:(Agent.Resume_writer_exit_unproven locator)
           ()
       in
       (match Agent.run ~sw:runtime_sw ~execution_store agent "run the tool" with
        | Ok response ->
          Alcotest.(check string)
            "terminal response"
            "done-after-restart"
            (Types.text_of_response response)
        | Error error -> Alcotest.fail (Error.to_string error));
       Alcotest.(check int)
         "the kept call runs once across the restart"
         (if settled then 0 else 1)
         !effect_count;
       Alcotest.(check bool)
         "hosts receive the recorded source map before the restored tools run"
         true
         (!restored_turns = if settled then [] else [ 0, source_map ]);
       Alcotest.(check (list int))
         "only the new provider response is collected"
         [ 1 ]
         (List.rev !collected_turns);
       let mentions_refused (message : Types.message) =
         message.role = Types.User
         && List.exists
              (function
                | Types.Text text ->
                  let needle = "missing_tool" in
                  let n = String.length needle and m = String.length text in
                  let rec scan i = i + n <= m && (String.sub text i n = needle || scan (i + 1)) in
                  scan 0
                | Types.Thinking _ | Types.ReasoningDetails _ | Types.RedactedThinking _
                | Types.ToolUse _ | Types.ToolResult _ | Types.ToolReference _ | Types.Image _ | Types.Document _
                | Types.Audio _ -> false)
              message.content
       in
       let rec refusal_follows_results = function
         | (results : Types.message) :: note :: rest ->
           (results.role = Types.Tool && mentions_refused note)
           || refusal_follows_results (note :: rest)
         | [ _ ] | [] -> false
       in
       Alcotest.(check bool)
         "the refused call is answered right after the kept call's result"
         true
         (refusal_follows_results (Agent.state agent).messages))
;;

let test_agent_run_resumes_settled_tool_without_duplicate_effects () =
  test_agent_run_resumes_tool_without_duplicate_effects ~settled:true ()
;;

(* The host says the writer exited: the open attempt is settled as cut off and
   the turn continues without running the handler. *)
let test_agent_run_settles_unreturned_tool_after_writer_exit () =
  test_agent_run_resumes_tool_without_duplicate_effects
    ~writer_exited:true
    ~settled:false
    ()
;;

let test_agent_run_replays_settled_tool_after_writer_exit () =
  test_agent_run_resumes_tool_without_duplicate_effects
    ~writer_exited:true
    ~settled:true
    ()
;;

(* Another party performs the Tool's effect and records it, so the resumed run
   asks for the cut call again. *)
let test_agent_run_asks_a_recorder_again_after_writer_exit () =
  List.iter
    (fun settled ->
       test_agent_run_resumes_tool_without_duplicate_effects
         ~writer_exited:true
         ~recorded:true
         ~settled
         ())
    [ false; true ]
;;

(* What the model got for a call: the output, or the refusal of a Tool that
   must be called alone. *)
type half_run_result =
  | Returned of string
  | Refused_alone

let half_run_result =
  Alcotest.testable
    (fun formatter -> function
       | Returned content -> Format.fprintf formatter "returned %S" content
       | Refused_alone -> Format.pp_print_string formatter "refused alone")
    ( = )
;;

(* The host stops the run after the first Tool of a response returned and
   before the second one was opened. The next process finishes the batch, with
   [second_descriptor] on its own second Tool. *)
let check_half_run_batch ?second_descriptor ~handled:expected_handled ~results () =
  with_execution_test_dir "agent_core-agent-half-run-batch-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let exception Host_stop in
  let net = Eio.Stdenv.net env in
  let media_store = Agent_core.History.Memory_store.create () in
  let config =
    { (Types.default_config ~model:"test-model") with name = "half-run-batch-test" }
  in
  let handled = ref [] in
  let tool ?descriptor name =
    Tool.create
      ?descriptor
      ~name
      ~description:"records that it ran"
      ~parameters:[]
      (fun _input ->
         handled := name :: !handled;
         Ok { Types.content = name ^ " result"; content_blocks = None; _meta = None })
  in
  let first_tool = tool "first_tool" in
  let options ~response ~hooks =
    { Agent.default_options with
      transport = Some (transport_returning response)
    ; provider_config = Some (Provider_mock.to_provider_config ())
    ; hooks
    }
  in
  let saved_checkpoint = ref None in
  let saved_locator = ref None in
  (match
     Eio.Switch.run (fun run_sw ->
       let hooks =
         { Hooks.empty with
           post_tool_use =
             Some
               (fun _event ->
                  Eio.Switch.fail run_sw Host_stop;
                  Hooks.Continue)
         }
       in
       let response =
         durable_tool_response
           [ "first-call", "first_tool", `Assoc []; "second-call", "second_tool", `Assoc [] ]
       in
       let agent =
         Agent.create
           ~media_store
           ~net
           ~config
           ~tools:[ first_tool; tool "second_tool" ]
           ~options:(options ~response ~hooks)
           ~checkpoint_sink:(fun (snapshot : Agent.checkpoint_snapshot) ->
             saved_checkpoint := Some snapshot.checkpoint;
             Ok ())
           ()
       in
       let execution_store =
         Agent.execution_store
           ~runtime
           ~dir
           ~on_scope_ready:(fun locator ->
             saved_locator := Some locator;
             Ok ())
           ~host_stop:(function
             | Host_stop -> true
             | _ -> false)
           ()
       in
       Agent.run ~sw:run_sw ~execution_store agent "run both tools")
   with
   | exception Host_stop -> ()
   | Ok _ -> Alcotest.fail "the stopped run returned a response"
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check (list string))
    "only the first Tool ran before the stop"
    [ "first_tool" ]
    !handled;
  let checkpoint, locator =
    match !saved_checkpoint, !saved_locator with
    | Some checkpoint, Some locator -> checkpoint, locator
    | None, _ | _, None -> Alcotest.fail "the stopped run left nothing to resume"
  in
  let resumed =
    Agent.resume
      ~media_store
      ~net
      ~checkpoint
      ~tools:[ first_tool; tool ?descriptor:second_descriptor "second_tool" ]
      ~options:
        (options
           ~response:(Provider_mock.text_response "done-after-restart" [])
           ~hooks:Hooks.empty)
      ~config
      ()
    |> Result.get_ok
  in
  let execution_store =
    Agent.execution_store ~runtime ~dir ~resume:(Agent.Resume_after_writer_exit locator) ()
  in
  (match Agent.run ~sw ~execution_store resumed "run both tools" with
   | Ok response ->
     Alcotest.(check string)
       "terminal response"
       "done-after-restart"
       (Types.text_of_response response)
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check (list string))
    "the handlers that ran in the two processes"
    expected_handled
    (List.rev !handled);
  Alcotest.(check bool)
    "the Tool message has a result from before the stop, so it is unstamped"
    true
    ((Agent.state resumed).messages
     |> List.filter (fun (message : Types.message) -> message.role = Types.Tool)
     |> List.map (fun (message : Types.message) ->
       Types.Tool_results_appended_at.classify message.metadata)
     = [ Types.Tool_results_appended_at.Absent ]);
  Alcotest.(check (list (pair string half_run_result)))
    "the model gets one result for each call, in the order of its calls"
    results
    (List.concat_map
       (fun (message : Types.message) ->
          List.filter_map
            (function
              | Types.ToolResult { tool_use_id; content; outcome = Types.Tool_succeeded; _ } ->
                Some (tool_use_id, Returned content)
              | Types.ToolResult
                  { tool_use_id
                  ; outcome = Types.Tool_failed { failure_kind = Types.Validation_error; _ }
                  ; _
                  } -> Some (tool_use_id, Refused_alone)
              | Types.ToolResult { tool_use_id; content; outcome = Types.Tool_failed _; _ } ->
                Alcotest.failf "call %s failed: %s" tool_use_id content
              | _ -> None)
            message.content)
       (Agent.state resumed).messages)
;;

(* The next process returns the first result from the journal and runs the
   second Tool. *)
let test_agent_run_finishes_a_batch_stopped_between_two_tools () =
  check_half_run_batch
    ~handled:[ "first_tool"; "second_tool" ]
    ~results:
      [ "first-call", Returned "first_tool result"
      ; "second-call", Returned "second_tool result"
      ]
    ()
;;

(* The second Tool must be called alone in the next process, and was an
   ordinary one before. The first result still reaches the model. Only the
   call that never ran is refused. *)
let test_agent_run_keeps_a_result_when_the_waiting_tool_must_be_alone () =
  check_half_run_batch
    ~second_descriptor:(Tool.terminal_descriptor Tool_contract.Effect_outcome_unknown)
    ~handled:[ "first_tool" ]
    ~results:
      [ "first-call", Returned "first_tool result"; "second-call", Refused_alone ]
    ()
;;

(* A legacy journal could contain an invocation opened after an untyped
   [Answer (`Bool false)] and crash before committing the effect attempt. The
   invocation node alone is not current typed approval authority: resume must
   run the current gate again, and a denial must keep the effect closed. *)
let test_unattempted_legacy_invocation_requires_typed_readmission () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun runtime_sw ->
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let runtime =
    match Internal_runtime.create ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok runtime -> runtime
    | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error)
  in
  let codec = Internal_codec.of_runtime runtime in
  let native_path = Filename.temp_file "agent_core-legacy-tool-approval-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       match
         Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
           let scope =
             match Internal_scope.start ~writer ~agent_name:"legacy-approval-test" with
             | Ok scope -> scope
             | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
           in
           let turn =
             match Internal_scope.open_turn scope ~ordinal:0 with
             | Ok turn -> turn
             | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
           in
           let binding =
             let provider_config =
               Llm_provider.Provider_config.make
                 ~kind:Llm_provider.Provider_config.OpenAI_compat
                 ~model_id:"test-model"
                 ~base_url:"http://legacy-approval.invalid"
                 ~api_key:""
                 ~request_path:"/v1/chat/completions"
                 ()
             in
             match
               Internal_binding.of_provider_config
                 ~transport:Internal_binding.Injected
                 provider_config
             with
             | Ok binding -> binding
             | Error detail -> Alcotest.fail detail
           in
           let provider =
             match Internal_scope.open_provider_attempt turn ~ordinal:0 binding with
             | Ok provider -> provider
             | Error error -> Alcotest.fail (Internal_scope.error_to_string error)
           in
           let tool_input = `Assoc [ "value", `Int 7 ] in
           let tool_use_id = "legacy-unattempted-tool-use" in
           record_durable_provider_response
             provider
             (durable_tool_response [ tool_use_id, "durable_tool", tool_input ]);
           let durable_invocation = invocation tool_use_id in
           (match
              Internal_scope.open_invocation
                provider
                ~invocation:durable_invocation
                ~tool_name:"durable_tool"
                ~input:tool_input
            with
            | Ok _ -> ()
            | Error error -> Alcotest.fail (Internal_scope.error_to_string error));
           let before_denial =
             match Internal_writer.current_cursor writer with
             | Ok cursor -> cursor
             | Error error -> Alcotest.fail (Internal_writer.read_error_to_string error)
           in
           let effect_count = ref 0 in
           let approval_count = ref 0 in
           let tool =
             Tool.create
               ~name:"durable_tool"
               ~description:"must remain closed after typed denial"
               ~parameters:[]
               (fun _ ->
                  incr effect_count;
                  Ok { Types.content = "unexpected-effect"; content_blocks = None; _meta = None })
           in
           let hooks =
             { Hooks.empty with
               pre_tool_use =
                 Some
                   (fun _ ->
                     Hooks.ElicitToolApproval
                       { Hooks.question = "Approve legacy durable call?"
                       ; Hooks.because = "policy: unknown tool surface"
                       })
             }
           in
           let agent =
             Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
               ~net:(Eio.Stdenv.net env)
               ~config:(Types.default_config ~model:"test-model")
               ~tools:[ tool ]
               ~options:
                 { Agent.default_options with
                   hooks
                 ; tool_approval =
                     Some
                       (fun _ ->
                         incr approval_count;
                         Hooks.Denied)
                 }
               ()
           in
           let options = Agent.options agent in
           let report =
             Internal.Execution_context.with_provider_attempt provider (fun () ->
               Agent_tools.execute_tools
                 ~context:(Agent.context agent)
                 ~tools:(Tool_set.to_list (Agent.tools agent))
                 ~hooks:options.hooks
                 ?tool_approval:options.tool_approval
                 ~event_bus:options.event_bus
                 ~tracer:options.tracer
                 ~agent_name:(Agent.state agent).config.name
                 ~turn_count:0
                 ~usage:Types.empty_usage
                 [ Llm_provider.Types.ToolUse
                     { id = tool_use_id; name = "durable_tool"; input = tool_input }
                 ])
           in
           Alcotest.(check int) "typed approval runs once" 1 !approval_count;
           Alcotest.(check int) "denied legacy effect stays closed" 0 !effect_count;
           (match report with
            | Ok
                { Agent_tools.completed_results = [ { outcome = Types.Tool_failed _; _ } ]
                ; _
                } -> ()
            | Ok _ -> Alcotest.fail "typed denial did not produce a blocked ToolResult"
            | Error _ -> Alcotest.fail "typed denial returned an execution error");
           (match Internal_scope.provider_invocations_settled provider with
            | Ok true -> ()
            | Ok false -> Alcotest.fail "denied legacy invocation stayed open"
            | Error error -> Alcotest.fail (Internal_scope.error_to_string error));
           let denial_events =
             match Internal_writer.read_page writer ~after:before_denial ~limit:8 () with
             | Ok page -> page.events
             | Error error -> Alcotest.fail (Internal_writer.read_error_to_string error)
           in
           Alcotest.(check int)
             "typed denial opens no durable effect attempt"
             0
             (List.fold_left
                (fun count event ->
                   match Internal.Execution_event.payload event with
                   | Internal.Execution_event.Node_opened node ->
                     (match Internal.Execution_event.node_kind node with
                      | Internal.Execution_event.Tool_attempt -> count + 1
                      | Internal.Execution_event.Agent_run _
                      | Internal.Execution_event.Agent_turn _
                      | Internal.Execution_event.Provider_attempt _
                      | Internal.Execution_event.Output_block _
                      | Internal.Execution_event.Tool_invocation _ -> count)
                   | Internal.Execution_event.Node_updated _
                   | Internal.Execution_event.Node_closed _ -> count)
                0
                denial_events);
           List.iter
             (fun close ->
                match close () with
                | Ok () -> ()
                | Error error -> Alcotest.fail (Internal_scope.error_to_string error))
             [ (fun () ->
                 Internal_scope.close_provider_attempt
                   provider
                   Internal.Execution_event.Succeeded)
             ; (fun () ->
                 Internal_scope.close_turn turn Internal.Execution_event.Succeeded)
             ; (fun () -> Internal_scope.finish scope Internal.Execution_event.Succeeded)
             ])
       with
       | Ok () -> ()
       | Error failure -> Alcotest.fail (Internal_writer.scope_failure_to_string failure))
;;

(* Context injection may append a different User message. The locator
   still names the exact original input. *)
let test_agent_run_resume_ignores_injected_user_context_message () =
  test_agent_run_resumes_tool_without_duplicate_effects
    ~settled:true
    ~extra_restored_messages:
      [ { origin = Llm_provider.Types.Conversation;  Types.role = User
        ; content = [ Text "[system] git status: clean" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      ]
    ()
;;

(* Fail-closed preserved: a genuinely different resume prompt is still
   rejected, even with an injected User message present. *)
let test_agent_run_resume_rejects_mismatched_prompt () =
  test_agent_run_resumes_tool_without_duplicate_effects
    ~settled:true
    ~extra_restored_messages:
      [ { origin = Llm_provider.Types.Conversation;  Types.role = User
        ; content = [ Text "[system] git status: clean" ]
        ; name = None
        ; tool_call_id = None
        ; metadata = []
        }
      ]
    ~resume_prompt:"a completely different prompt"
    ~expect_reject:true
    ()
;;

let test_agent_run_resumes_settled_provider_closed_turn =
  test_agent_run_resumes_settled_closed_turn ~window:Window_provider_closed
;;

let test_agent_run_resumes_settled_closed_turn_boundary =
  test_agent_run_resumes_settled_closed_turn ~window:Window_turn_closed
;;

type settled_terminal_expectation =
  | Exact_terminal_replay
  | Refused_terminal_content
  | Refused_terminal_base64
  | Refused_terminal_missing_media

let check_advanced_settled_terminal_replay
      ?(content = [Llm_provider.Types.Text "persisted terminal answer"])
      ?restored_content
      ?(forget_media = false)
      ?(expected = Exact_terminal_replay)
      ()
  =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun runtime_sw ->
  let domain_mgr = Eio.Stdenv.domain_mgr env in
  let runtime = match Agent.create_execution_runtime ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok value -> value | Error error -> Alcotest.fail (Error.to_string error) in
  let writer_runtime = match Internal_runtime.create ~sw:runtime_sw ~domain_mgr ~domain_count:1 with
    | Ok value -> value | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error) in
  let codec = Internal_codec.of_runtime writer_runtime in
  let native_path = Filename.temp_file "agent-core-settled-terminal-ordinal-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir) (fun () ->
    Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
    let config = {(Types.default_config ~model:"test-model") with name="settled-terminal-ordinal"} in
    let provider_config = Provider_mock.to_provider_config () in
    let binding = match Internal_binding.of_provider_config ~transport:Internal_binding.Injected provider_config with
      | Ok value -> value | Error detail -> Alcotest.fail detail in
    let persisted = {(Provider_mock.text_response "persisted terminal answer" []) with
      Types.id="persisted-turn-seven";
      content;
      usage=Some {Types.input_tokens=17;output_tokens=23;cache_creation_input_tokens=5;
        cache_read_input_tokens=7;cost_usd=Some 0.125}} in
    let locator_json = ref None in
    let scope_ok = function
      | Ok value -> value | Error error -> Alcotest.fail (Internal_scope.error_to_string error) in
    (match Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
       let scope = scope_ok (Internal_scope.start ~writer ~agent_name:config.name) in
       locator_json := Some (Internal_scope.scope_locator_to_yojson (input_locator scope "finish this request"));
       let turn = scope_ok (Internal_scope.open_turn scope ~ordinal:7) in
       let provider = scope_ok (Internal_scope.open_provider_attempt turn ~ordinal:0 binding) in
       record_durable_provider_response provider persisted;
       scope_ok (Internal_scope.close_provider_attempt provider Internal.Execution_event.Succeeded);
       scope_ok (Internal_scope.close_turn turn Internal.Execution_event.Succeeded)) with
     | Ok () -> () | Error failure -> Alcotest.fail (Internal_writer.scope_failure_to_string failure));
    let locator = match !locator_json with
      | None -> Alcotest.fail "fixture did not retain durable root"
      | Some json -> (match Agent.execution_locator_of_yojson json with
        | Ok value -> value | Error detail -> Alcotest.fail detail) in
    let provider_calls = ref 0 in
    let transport : Llm_provider.Llm_transport.t =
      Llm_provider.Llm_transport.custom ({complete_sync=(fun _ -> incr provider_calls;
         {Llm_provider.Llm_transport.response=Ok (Provider_mock.text_response "unexpected new answer" []);latency_ms=Some 0});
       complete_stream=(fun ?on_telemetry:_ ~on_event:_ _ -> incr provider_calls;
         Ok (Provider_mock.text_response "unexpected new answer" []))}) in
    let after_turns = ref 0 in
    let hooks = {Hooks.empty with after_turn=Some (fun _ -> incr after_turns; Hooks.Continue)} in
    let options = {Agent.default_options with transport=Some transport;
      provider_config=Some provider_config;hooks} in
    let retained_media_store = Agent_core.History.Memory_store.create () in
    let persisted_content =
      Agent_core.History.of_wire_blocks retained_media_store
        (Option.value restored_content ~default:content) |> Result.get_ok in
    let media_store = if forget_media then Agent_core.History.Memory_store.create ()
      else retained_media_store in
    let agent = Agent.create ~media_store ~net:(Eio.Stdenv.net env) ~config ~tools:[] ~options () in
    Agent.set_state agent { provider_binding = None;config;messages=[Types.user_msg "finish this request";
      Types.make_message ~role:Types.Assistant persisted_content];turn_count=8;usage=Types.empty_usage};
    let execution_store = Agent.execution_store ~runtime ~dir ~resume:(Agent.Resume_writer_exit_unproven locator) () in
    (match expected, Agent.Advanced.run_blocks ~sw:runtime_sw ~execution_store ~api_strategy:Agent.Sync
       ~on_tool_boundary:(fun _ -> Alcotest.fail "terminal replay reached a tool boundary")
       agent [Types.Text "finish this request"] with
     | Exact_terminal_replay, Ok (Agent.Advanced.Completed completed) ->
       Alcotest.(check int) "replay returns the original nonzero provider ordinal" 7 completed.provider_turn_ordinal;
       Alcotest.(check bool) "persisted response identity, content and usage remain exact" true
         (completed.response=persisted)
     | Refused_terminal_content, Error (Error.Internal _)
     | Refused_terminal_base64, Error (Error.Media (Agent_core.History.Invalid_base64 _))
     | Refused_terminal_missing_media, Error (Error.Media (Agent_core.History.Missing_bytes _)) -> ()
     | (Refused_terminal_content | Refused_terminal_base64 | Refused_terminal_missing_media),
       Ok (Agent.Advanced.Completed _) -> Alcotest.fail "inconsistent terminal replay succeeded"
     | _, Ok (Agent.Advanced.Yielded _ | Agent.Advanced.Terminal_tool_completed _) ->
       Alcotest.fail "terminal replay changed the terminal outcome kind"
     | _, Error error -> Alcotest.fail (Error.to_string error));
    check_recovered_terminal agent (expected = Exact_terminal_replay);
    Alcotest.(check int) "settled terminal replay makes no provider call" 0 !provider_calls;
    Alcotest.(check int) "settled terminal replay invokes no new AfterTurn" 0 !after_turns;
    Alcotest.(check int) "restored turn count stays distinct and is not advanced again" 8
      (Agent.state agent).turn_count)
;;

let test_advanced_replays_nonzero_settled_terminal_ordinal () =
  check_advanced_settled_terminal_replay ()
;;

let settled_terminal_media_content encoded =
  [ Llm_provider.Types.Text "persisted terminal answer"
  ; Llm_provider.Types.Image {media_type="image/png";source=Llm_provider.Types.Base64 encoded}
  ; Llm_provider.Types.Document {media_type="application/pdf";source=Llm_provider.Types.Base64 encoded}
  ; Llm_provider.Types.Audio {media_type="audio/wav";source=Llm_provider.Types.Base64 encoded}
  ]
;;

let test_settled_terminal_replay_compares_media_bytes () =
  List.iter (fun encoded ->
    check_advanced_settled_terminal_replay ~content:(settled_terminal_media_content encoded) ())
    ["AA==";"AB=="]
;;

let test_settled_terminal_replay_keeps_content_exact () =
  let content = settled_terminal_media_content "AB==" in
  List.iter (fun restored_content ->
    check_advanced_settled_terminal_replay ~content ~restored_content
      ~expected:Refused_terminal_content ())
    [ settled_terminal_media_content "AQ=="
    ; Llm_provider.Types.Text "different answer" :: List.tl content
    ; List.rev content
    ; [ Llm_provider.Types.Text "persisted terminal answer"
      ; Llm_provider.Types.Image {media_type="image/jpeg";source=Llm_provider.Types.Base64 "AA=="}
      ; Llm_provider.Types.Document {media_type="application/pdf";source=Llm_provider.Types.Base64 "AA=="}
      ; Llm_provider.Types.Audio {media_type="audio/wav";source=Llm_provider.Types.Base64 "AA=="}
      ]
    ]
;;

let test_settled_terminal_replay_refuses_invalid_or_missing_media () =
  check_advanced_settled_terminal_replay
    ~content:(settled_terminal_media_content "abc")
    ~restored_content:(settled_terminal_media_content "AA==")
    ~expected:Refused_terminal_base64 ();
  check_advanced_settled_terminal_replay ~content:(settled_terminal_media_content "AA==")
    ~forget_media:true ~expected:Refused_terminal_missing_media ()
;;

let test_agent_run_rejects_settled_failed_turn =
  test_agent_run_resumes_settled_closed_turn ~window:Window_turn_failed
;;

(* Regression for #2713 follow-up (Site 2, all-blocked vacuous-truth): a resumed
   turn whose ToolUses were all PreToolUse-blocked has its blocked ToolResults in
   the restored checkpoint but ZERO durable Tool_invocation nodes — a blocked call
   emits a model-visible ToolResult but never reaches [open_invocation] (that is
   Continue-only in agent_tools.ml). The journal turn and provider are still Open
   (the run crashed with results collected but the scope not yet closed), so
   resume takes the Active path, asserts result_ids == expected_ids, then checks
   journal settlement. An empty invocation set must count as fully-settled
   (vacuous truth), not "settlement incomplete"; otherwise the root is aborted
   Failed and the run becomes un-resumable. Reverting [provider_invocations_settled]'s
   empty arm to [Ok false] makes this go red (resume Error -> root Failed). *)
let test_agent_run_resumes_all_blocked_settled_turn () =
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
  let native_path = Filename.temp_file "agent_core-agent-all-blocked-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       let config =
         { (Types.default_config ~model:"test-model") with
           name = "durable-agent-all-blocked-test"
         }
       in
       let tool_input = `Assoc [ "value", `Int 7 ] in
       let tool_use_id = "all-blocked-tool-use" in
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
       (* Build the durable journal to the all-blocked crash topology: an Open turn
          with an Open provider attempt and NO invocation node, the run root left
          Running (no [finish]). *)
       (match
          Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
            let scope =
              match
                Internal_scope.start ~writer ~agent_name:"durable-agent-all-blocked-test"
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
            match Internal_scope.open_provider_attempt turn ~ordinal:0 binding with
            | Ok provider ->
              record_durable_provider_response
                provider
                (durable_tool_response [ tool_use_id, "durable_tool", tool_input ])
            | Error error -> Alcotest.fail (Internal_scope.error_to_string error))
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
       let options =
         { Agent.default_options with
           transport = Some transport
         ; provider_config = Some (Provider_mock.to_provider_config ())
         }
       in
       let agent =
         Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env) ~config ~tools:[ tool ] ~options ()
       in
       (* Restored checkpoint: the blocked ToolResult is present (a blocked call
          still emits a model-visible ToolResult) even though no Tool_invocation
          node exists. Only the tool_use_id drives the resume classification. *)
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
                       ; content = "blocked by pre_tool_use hook"
                       ; outcome =
                           Tool_failed
                             { failure_kind = Non_retryable_tool_error
                             ; error_class = Some Deterministic
                             }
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
       (match Agent.run ~sw:runtime_sw ~execution_store agent "run the tool" with
        | Ok response ->
          Alcotest.(check string)
            "all-blocked settled turn resumes and completes"
            "done-after-restart"
            (Types.text_of_response response)
        | Error error ->
          Alcotest.failf
            "all-blocked settled turn resume aborted instead of completing: %s"
            (Error.to_string error));
       Alcotest.(check int) "blocked turn runs no tool effect on resume" 0 !effect_count;
       check_terminal_disposition
         ~outcome:"succeeded"
         ~recovery:"retire"
         !terminal_disposition)
;;

(* Regression for #2713 follow-up (Site 1, on_yield parity): with [yield_on_tool]
   and a durable execution_store, a crash after the ToolUse was collected but
   before any ToolResults were produced leaves the turn/provider Open with no
   invocation node. Resume re-executes the tools through the resume [~execute]
   closure, which must thread [before_tool_execution] (the provider-lease
   [on_yield] release) exactly as the fresh path threads it into [run_new_turn].
   Otherwise [on_yield] never fires on the resume turn while the lease still
   advances Held->Released and re-acquires next turn, leaving an acquire with no
   matching release. Reverting the resume [~execute] closure to drop
   [?before_tool_execution] makes this go red ([yield_count] stays 0). *)
let test_agent_run_resume_fires_on_yield () =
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
  let native_path = Filename.temp_file "agent_core-agent-resume-yield-" ".dir" in
  Sys.remove native_path;
  let dir = Eio.Path.(Eio.Stdenv.fs env / native_path) in
  Fun.protect
    ~finally:(fun () -> Eio.Path.rmtree ~missing_ok:true dir)
    (fun () ->
       Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 dir;
       let config =
         { (Types.default_config ~model:"test-model") with
           name = "durable-agent-resume-yield-test"
         ; yield_on_tool = true
         }
       in
       let tool_input = `Assoc [ "value", `Int 7 ] in
       let tool_use_id = "resume-yield-tool-use" in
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
       (* Build the durable journal to the pre-execution crash topology: an Open
          turn with an Open provider attempt, no invocation node and no results,
          the run root left Running. *)
       (match
          Internal_writer.run ~codec ~dir (fun ~sw:_ writer ->
            let scope =
              match
                Internal_scope.start ~writer ~agent_name:"durable-agent-resume-yield-test"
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
            match Internal_scope.open_provider_attempt turn ~ordinal:0 binding with
            | Ok provider ->
              record_durable_provider_response
                provider
                (durable_tool_response [ tool_use_id, "durable_tool", tool_input ])
            | Error error -> Alcotest.fail (Internal_scope.error_to_string error))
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
       let yield_count = ref 0 in
       let resume_count = ref 0 in
       let tool =
         Tool.create
           ~name:"durable_tool"
           ~description:"executes once on resume"
           ~parameters:[]
           (fun _input ->
              incr effect_count;
              Ok { Types.content = "executed"; content_blocks = None; _meta = None })
       in
       let tracer, spans = recording_tracer () in
       let options =
         { Agent.default_options with
           transport = Some transport
         ; provider_config = Some (Provider_mock.to_provider_config ())
         ; tracer
         }
       in
       let agent =
         Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env) ~config ~tools:[ tool ] ~options ()
       in
       (* Restored checkpoint: the ToolUse is collected, but no ToolResults exist
          yet, so resume re-executes the tools and must fire [on_yield] before the
          first tool implementation runs. *)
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
         ; turn_count = 1
         ; usage = Types.empty_usage
         };
       let execution_store = Agent.execution_store ~runtime ~dir ~resume:(Agent.Resume_writer_exit_unproven locator) () in
       let (), records =
         with_debug_log_records (fun () ->
           match
             Agent.run
               ~sw:runtime_sw
               ~on_yield:(fun () -> incr yield_count)
               ~on_resume:(fun () -> incr resume_count)
               ~execution_store
               agent
               "run the tool"
           with
           | Ok response ->
             Alcotest.(check string)
               "resume completes"
               "done-after-restart"
               (Types.text_of_response response)
           | Error error ->
             Alcotest.failf "resume run failed: %s" (Error.to_string error))
       in
       Alcotest.(check int) "tool executes once on resume" 1 !effect_count;
       Alcotest.(check int)
         "on_yield fires on the resume turn (fresh/resume parity)"
         1
         !yield_count;
       (* The restored counter is 1 while the journal replays durable turn 0.
          The replayed tool turn and the fresh turn that follows must be logged
          and traced as 0 then 1: the ordinal comes from the resolved frontier,
          not from [turn_count], which would name both as 1. *)
       Alcotest.(check (list (triple string int string)))
         "replayed turn 0 then fresh turn 1 in the turn log"
         [ "debug", 0, "tools_executed"; "debug", 1, "end_turn" ]
         (turn_completed_records records);
       Alcotest.(check (list int))
         "agent_turn spans open under the replayed then fresh ordinal"
         [ 0; 1 ]
         (agent_turn_span_ordinals (spans ())))
;;

let suites =
  [ ( "resume"
    , [ Alcotest.test_case
            "Agent.run uses durable tool authority"
            `Quick
            test_agent_run_uses_durable_tool_authority
      ; Alcotest.test_case
            "Agent.run resumes settled tool without duplicate effects"
            `Quick
            test_agent_run_resumes_settled_tool_without_duplicate_effects
      ; Alcotest.test_case
            "resume restores tool admission before running the kept call"
            `Quick
            (test_resume_restores_tool_admission ~settled:false)
      ; Alcotest.test_case
            "resume restores tool admission when results settled before the checkpoint"
            `Quick
            (test_resume_restores_tool_admission ~settled:true)
      ; Alcotest.test_case
            "unattempted legacy invocation requires typed readmission"
            `Quick
            test_unattempted_legacy_invocation_requires_typed_readmission
      ; Alcotest.test_case
            "Agent.run resume matches original prompt not injected User message"
            `Quick
            test_agent_run_resume_ignores_injected_user_context_message
      ; Alcotest.test_case
            "Agent.run resume rejects mismatched prompt (fail-closed)"
            `Quick
            test_agent_run_resume_rejects_mismatched_prompt
      ; Alcotest.test_case
            "Agent.run resumes settled turn after provider-close crash (#2683)"
            `Quick
            test_agent_run_resumes_settled_provider_closed_turn
      ; Alcotest.test_case
            "Agent.run resumes settled turn after turn-close crash (#2683)"
            `Quick
            test_agent_run_resumes_settled_closed_turn_boundary
      ; Alcotest.test_case
            "Advanced settled terminal replay retains nonzero ordinal without provider or AfterTurn"
            `Quick
            test_advanced_replays_nonzero_settled_terminal_ordinal
      ; Alcotest.test_case
            "settled terminal replay compares media bytes across base64 spellings"
            `Quick
            test_settled_terminal_replay_compares_media_bytes
      ; Alcotest.test_case
            "settled terminal replay keeps bytes text order and MIME exact"
            `Quick
            test_settled_terminal_replay_keeps_content_exact
      ; Alcotest.test_case
            "settled terminal replay refuses malformed and unavailable media"
            `Quick
            test_settled_terminal_replay_refuses_invalid_or_missing_media
      ; Alcotest.test_case
            "Agent.run rejects a closed-Failed turn on resume (#2683)"
            `Quick
            test_agent_run_rejects_settled_failed_turn
      ; Alcotest.test_case
            "Agent.run resumes an all-blocked settled turn (#2713 Site 2)"
            `Quick
            test_agent_run_resumes_all_blocked_settled_turn
      ; Alcotest.test_case
            "Agent.run fires on_yield on the resume turn (#2713 Site 1)"
            `Quick
            test_agent_run_resume_fires_on_yield
      ; Alcotest.test_case
            "resume after writer exit settles the cut Tool and continues"
            `Quick
            test_agent_run_settles_unreturned_tool_after_writer_exit
      ; Alcotest.test_case
            "resume after writer exit asks a recorder for the cut Tool again"
            `Quick
            test_agent_run_asks_a_recorder_again_after_writer_exit
      ; Alcotest.test_case
            "resume after writer exit replays a settled Tool"
            `Quick
            test_agent_run_replays_settled_tool_after_writer_exit
      ; Alcotest.test_case
            "resume finishes a batch that stopped between two Tools"
            `Quick
            test_agent_run_finishes_a_batch_stopped_between_two_tools
      ; Alcotest.test_case
            "resume keeps a result when the waiting Tool must be alone"
            `Quick
            test_agent_run_keeps_a_result_when_the_waiting_tool_must_be_alone
      ; Alcotest.test_case
            "an input is found by its place in the whole history"
            `Quick
            test_an_input_is_found_by_its_place_in_the_whole_history
      ] )
  ]
