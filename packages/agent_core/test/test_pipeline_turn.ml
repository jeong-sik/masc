open Agent_core
open Test_pipeline_fixture

module Internal_agent = Agent_core__Agent_types
module Internal_pipeline = Agent_core__Pipeline

(* ── Agent state: verify pipeline modifies state correctly ─── *)

let test_agent_initial_state () =
  Eio_main.run
  @@ fun env ->
  let net = Eio.Stdenv.net env in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~config:{ (Types.default_config ~model:"test-model") with name = "state-test" }
      ()
  in
  let state = Agent.state agent in
  Alcotest.(check int) "initial turn_count" 0 state.turn_count;
  Alcotest.(check int) "initial api_calls" 0 state.usage.api_calls;
  Alcotest.(check (list string))
    "initial messages"
    []
    (List.map
       (fun (m : Types.message) ->
          match m.content with
          | [ Types.Text s ] -> s
          | _ -> "<complex>")
       state.messages)
;;

let test_agent_tools_registered () =
  Eio_main.run
  @@ fun env ->
  let net = Eio.Stdenv.net env in
  let tool =
    Tool.create ~name:"my_tool" ~description:"test" ~parameters:[] (fun _ ->
      Ok { Types.content = "ok"; content_blocks = None; _meta = None })
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~config:(Types.default_config ~model:"test-model")
      ~net
      ~tools:[ tool ]
      ()
  in
  let tools = Agent.tools agent in
  Alcotest.(check int) "tool count" 1 (Tool_set.size tools);
  Alcotest.(check string)
    "tool name"
    "my_tool"
    (List.hd (Tool_set.to_list tools)).schema.name
;;

(* ── Pipeline type contracts ─────────────────────────────── *)

let test_agent_turn_preparation () =
  (* Verify Agent_turn.prepare_turn produces valid preparation *)
  let tools =
    Tool_set.of_list
      [ Tool.create ~name:"a" ~description:"tool a" ~parameters:[] (fun _ ->
          Ok { Types.content = "a"; content_blocks = None; _meta = None })
      ; Tool.create ~name:"b" ~description:"tool b" ~parameters:[] (fun _ ->
          Ok { Types.content = "b"; content_blocks = None; _meta = None })
      ]
  in
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = User
      ; content = [ Text "hello" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let prep =
    Agent_turn.prepare_turn ~media_store:(Agent_core.History.Memory_store.create ()) ~tools ~messages ~turn_params:Hooks.default_turn_params ()
    |> Result.get_ok
  in
  (* tools_json should be Some with 2 tools *)
  (match prep.tools_json with
   | Some tools_json -> Alcotest.(check int) "2 tools in json" 2 (List.length tools_json)
   | None -> Alcotest.fail "expected tools_json");
  (* effective_messages should contain our user message *)
  Alcotest.(check int) "1 message" 1 (List.length prep.request.effective_messages);
  (* visible_tool_names mirrors tools_json — exact list LLM sees *)
  Alcotest.(check (list string))
    "visible_tool_names matches"
    [ "a"; "b" ]
    prep.visible_tool_names
;;

let pipeline_response ?telemetry stop_reason : Types.api_response =
  { id = "pipeline-reset-test"
  ; model = "mock-model"
  ; unreadable_tool_uses = []
  ; stop_reason
  ; content = [ Text "done" ]
  ; usage = None
  ; telemetry
  }
;;

let test_provider_context_retention () =
  List.iter (fun (kind, next_kind, signed, retained, duplicate_context) ->
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let captured = ref [] in
  let response = pipeline_response Types.EndTurn in
  let capture (request : Llm_provider.Llm_transport.completion_request) =
    captured := request.messages :: !captured;
    if signed then (
      let source = Llm_provider.Reasoning_dialect.reasoning_source_for_provider_config
          request.config |> Result.get_ok in
      Ok { response with
        content = [Llm_provider.Types.Thinking {signature = Some "fixture-signature"; content = "fixture"};
                   Llm_provider.Types.Text "done"];
        telemetry = Some {Types.default_inference_telemetry with reasoning_source = Some source} })
    else Ok response
  in
  let transport =
    Llm_provider.Llm_transport.custom ({ Llm_provider.Llm_transport.complete_sync = (fun request ->
        { Llm_provider.Llm_transport.response = capture request; latency_ms = Some 0 });
      complete_stream = (fun ?on_telemetry:_ ~on_event:_ request -> capture request) })
  in
  let hooks =
    { Hooks.empty with before_turn_params = Some (function
        | Hooks.BeforeTurnParams { turn = 0; current_params; _ } ->
          Hooks.AdjustParams
            { current_params with extra_system_context = Some "first request context" }
        | _ -> Hooks.Continue) }
  in
  let options =
    { Internal_agent.default_options with transport = Some transport; hooks;
      provider_config = Some
        { (Provider_mock.to_provider_config ()) with kind } }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let projection (messages : Types.message list) =
    let messages =
      match duplicate_context, List.rev messages with
      | true, last :: _ when
          last.origin = Types.System_context ->
        messages @ [last]
      | _ -> messages
    in
    Agent_core.History.to_wire_messages media_store messages
    |> Result.map Agent_core.Agent.one_request
    |> Result.map_error (fun error -> Error.Media error)
  in
  let agent = Internal_agent.create ~media_store ~net:env#net ~model_input_projection:projection
      ~config:{ (Types.default_config ~model:"test-model") with max_tokens = Some 64 } ~options () in
  Internal_agent.set_state agent
    { (Internal_agent.state agent) with messages = [Types.user_msg "first"] };
  let run agent api_strategy =
    match run_pipeline_turn ~sw ~api_strategy agent with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  run agent Internal_pipeline.Sync;
  let saved = (Internal_agent.state agent).messages in
  let saved = List.map (fun message ->
      Checkpoint.message_to_json message |> Checkpoint.message_of_json |> Result.get_ok) saved in
  let has_historical = List.exists (fun (m : Types.message) ->
    m.origin = Types.Historical_system_context) saved in
  Alcotest.(check bool) "retention follows the producing provider" retained has_historical;
  Alcotest.(check int) "only Anthropic adds durable context"
    (if retained then 3 else 2) (List.length saved);
  let next_options = { options with provider_config = Some
    { (Provider_mock.to_provider_config ()) with kind = next_kind;
      model_capabilities_override = (if signed && kind<>next_kind then
        Some Llm_provider.Capabilities.{openai_compat_chat_capabilities with
          reasoning_replay_override=Force_no_replay}
        else None) } } in
  let resumed = Internal_agent.create ~media_store ~net:env#net
      ~config:{ (Types.default_config ~model:"test-model") with max_tokens = Some 64 }
      ~options:next_options () in
  Internal_agent.set_state resumed
    { (Internal_agent.state agent) with
      config = { (Internal_agent.state agent).config with
        preserve_thinking = (if signed && kind<>next_kind then Some false
          else (Internal_agent.state agent).config.preserve_thinking) };
      messages = saved @ [Types.user_msg "next"] };
  run resumed (Internal_pipeline.Stream { on_event = ignore; on_telemetry = None });
  match !captured with
  | second :: first :: [] ->
    let content messages = List.map (fun (m : Llm_provider.Types.message) -> m.role, m.content) messages in
    if retained then
      Alcotest.(check bool) "Anthropic previous request stays an unchanged prefix" true
        (List.take (List.length first) (content second) = content first)
    else
      Alcotest.(check bool) "other-provider continuation keeps its existing transcript" true
        (Ok second
         = Agent_core.History.to_wire_messages media_store (saved @ [Types.user_msg "next"]))
  | _ -> Alcotest.fail "expected exactly two provider requests")
    Llm_provider.Provider_config.[
      Anthropic, Anthropic, true, true, false;
      Anthropic, Anthropic, false, false, false;
      Anthropic, Anthropic, false, false, true;
      Kimi, Kimi, false, false, true;
      OpenAI_compat, OpenAI_compat, false, false, true;
      Ollama, Ollama, false, false, true;
      Gemini, Gemini, false, false, true;
      Glm, Glm, false, false, true;
      Anthropic, Kimi, true, true, false;
      Anthropic, OpenAI_compat, true, true, false;
      Anthropic, Ollama, true, true, false;
      Anthropic, Gemini, true, true, false;
      Anthropic, Glm, true, true, false]
;;

(* A Keeper hands Agent Core its request view: the carried history after
   [Complete_common.transmitted_history], which on a turn-scoped Anthropic lane
   also runs the context lowering. The carrier collection retains from that
   view becomes history, so it keeps the User role it was created with. The
   next request still opens with the bytes the signed thinking was bound to,
   and that thinking is replayed. *)
let test_turn_scoped_lane_retains_the_canonical_carrier () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let model = "claude-sonnet-5-5" in
  let config =
    Llm_provider.Provider_config.make ~kind:Anthropic ~model_id:model
      ~base_url:"https://api.anthropic.com" ~max_tokens:4096 ~system_prompt:"keeper system"
      ~model_capabilities_override:
        { (Llm_provider.Capabilities.capabilities_of_kind Llm_provider.Provider_config.Anthropic)
          with
          Llm_provider.Capabilities.reasoning_replay_override =
            Llm_provider.Capabilities.Force_turn_scoped_system_context_preserve_always }
      ()
  in
  let captured = ref [] in
  let signed_response (request : Llm_provider.Llm_transport.completion_request) =
    captured := request :: !captured;
    let content =
      [ Llm_provider.Types.Thinking { signature = Some "fixture-signature"; content = "plan" }
      ; Llm_provider.Types.Text "done" ]
    in
    let source =
      Llm_provider.Reasoning_dialect.reasoning_source_for_provider_config request.config
      |> Result.get_ok
    in
    let reasoning_prefix =
      Llm_provider.Backend_anthropic.transmitted_reasoning_prefix ~config:request.config
        ~messages:request.messages ~tools:request.tools ~response_content:content ()
    in
    Ok { (pipeline_response Types.EndTurn) with
         content
       ; telemetry = Some { Types.default_inference_telemetry with
                            reasoning_source = Some source; reasoning_prefix } }
  in
  let transport =
    Llm_provider.Llm_transport.custom
      { Llm_provider.Llm_transport.complete_sync = (fun request ->
          { Llm_provider.Llm_transport.response = signed_response request; latency_ms = Some 0 })
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ request -> signed_response request) }
  in
  let hooks =
    { Hooks.empty with before_turn_params = Some (function
        | Hooks.BeforeTurnParams { turn; current_params; _ } ->
          Hooks.AdjustParams
            { current_params with
              extra_system_context = Some (Printf.sprintf "world state %d" turn) }
        | Hooks.BeforeTurn _ | Hooks.AfterTurn _ | Hooks.AfterRestoredTurn _ | Hooks.PreToolUse _ | Hooks.PostToolUse _
        | Hooks.PostToolUseFailure _ | Hooks.OnStop _ | Hooks.OnError _ | Hooks.OnToolError _ ->
          Hooks.Continue) }
  in
  let media_store = Agent_core.History.Memory_store.create () in
  let request_view (messages : Types.message list) =
    match Llm_provider.Complete_common.transmitted_history ~config messages with
    | Error error ->
      Error (Error.Internal (Llm_provider.Reasoning_history_projection.error_to_string error))
    | Ok transmitted ->
      Agent_core.History.to_wire_messages media_store transmitted
      |> Result.map Agent_core.Agent.one_request
      |> Result.map_error (fun error -> Error.Media error)
  in
  let agent =
    Internal_agent.create ~media_store ~net:env#net ~model_input_projection:request_view
      ~config:{ (Types.default_config ~model) with max_tokens = Some 64 }
      ~options:{ Internal_agent.default_options with
                 transport = Some transport; hooks; provider_config = Some config }
      ()
  in
  let run () =
    match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
    | Ok _ -> ()
    | Error error -> Alcotest.fail (Error.to_string error)
  in
  Internal_agent.set_state agent
    { (Internal_agent.state agent) with messages = [ Types.user_msg "first" ] };
  run ();
  (match
     List.filter (fun (message : Types.message) ->
       message.origin = Types.Historical_system_context)
       (Internal_agent.state agent).messages
   with
   | [ carrier ] ->
     Alcotest.(check bool) "the retained carrier keeps its canonical User role" true
       (carrier.role = Types.User);
     Alcotest.(check string) "the retained carrier holds the transmitted text"
       "[system context] world state 0" (Types.text_of_content carrier.content)
   | carriers ->
     Alcotest.failf "expected one retained carrier, found %d" (List.length carriers));
  Internal_agent.set_state agent
    { (Internal_agent.state agent) with
      messages = (Internal_agent.state agent).messages @ [ Types.user_msg "next" ] };
  run ();
  match !captured with
  | [ second; first ] ->
    let wire (request : Llm_provider.Llm_transport.completion_request) =
      Llm_provider.Backend_anthropic.build_request ~config:request.config
        ~messages:request.messages ~tools:request.tools ()
      |> Yojson.Safe.from_string |> Yojson.Safe.Util.member "messages"
      |> Yojson.Safe.Util.to_list |> List.map Yojson.Safe.to_string
    in
    Alcotest.(check (list string)) "the next request opens with the first request's bytes"
      (wire first) (List.take (List.length first.messages) (wire second));
    (match
       Llm_provider.Backend_anthropic.retained_prefix_reasoning_indices ~config:second.config
         ~tools:second.tools second.messages
     with
     | Ok (Some retained) ->
       Alcotest.(check (list int)) "the first turn's signed thinking is replayed" [ 2 ] retained
     | Ok None -> Alcotest.fail "the Anthropic lane binds reasoning to its request"
     | Error error ->
       Alcotest.fail (Llm_provider.Reasoning_history_projection.error_to_string error))
  | requests -> Alcotest.failf "expected two provider requests, found %d" (List.length requests)
;;

let make_pipeline_test_agent ~net ~response =
  let transport = transport_returning response in
  let options =
    { Internal_agent.default_options with
      transport = Some transport
    ; provider_config = Some (Provider_mock.to_provider_config ())
    }
  in
  let agent =
    Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~config:
        { (Types.default_config ~model:"test-model") with
          name = "pipeline-idle-reset-test"
        }
      ~options
      ()
  in
  Internal_agent.set_state
    agent
    { (Internal_agent.state agent) with messages = [ Types.user_msg "hello" ] };
  agent
;;

let test_pipeline_sends_exact_supplied_tools () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let make_tool name description =
    Tool.create ~name ~description ~parameters:[] (fun _ ->
      Ok { Types.content = name; content_blocks = None; _meta = None })
  in
  let tools = [ make_tool "first" "first schema"; make_tool "second" "second schema" ] in
  let expected = List.map Tool.schema_to_json tools in
  let captured = ref None in
  let response = pipeline_response EndTurn in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun request ->
          captured := Some request.tools;
          { response = Ok response; latency_ms = Some 0 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> Ok response)
    })
  in
  let options =
    { Internal_agent.default_options with
      transport = Some transport
    ; provider_config = Some (Provider_mock.to_provider_config ())
    }
  in
  let agent =
    Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:
        { (Types.default_config ~model:"test-model") with name = "exact-tools-test" }
      ~tools
      ~options
      ()
  in
  Internal_agent.set_state
    agent
    { (Internal_agent.state agent) with messages = [ Types.user_msg "hello" ] };
  (match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
   | Ok (Internal_pipeline.Complete _) -> ()
   | Ok (Internal_pipeline.ToolsExecuted _) -> Alcotest.fail "expected terminal response"
   | Ok (Internal_pipeline.TerminalToolCompleted _) ->
     Alcotest.fail "unexpected terminal tool completion"
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check bool)
    "provider receives exact caller tool schemas"
    true
    (Option.equal (List.equal Yojson.Safe.equal) (Some expected) !captured)
;;

let test_effective_provider_config_drives_lifecycle_without_inferred_cost () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let effective_model = "claude-sonnet-5" in
  let captured_model = ref None in
  let response : Types.api_response =
    { id = "effective-provider-config"
    ; model = ""
    ; unreadable_tool_uses = []
    ; stop_reason = EndTurn
    ; content = [ Text "done" ]
    ; usage =
        Some
          { input_tokens = 100
          ; output_tokens = 50
          ; cache_creation_input_tokens = 0
          ; cache_read_input_tokens = 0
          ; cost_usd = None
          }
    ; telemetry = None
    }
  in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun request ->
          captured_model := Some request.config.model_id;
          { response = Ok response; latency_ms = Some 0 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> Ok response)
    })
  in
  let carrier =
    (* An explicit [provider_id] selects provider-scoped catalog rows. This
       fixture exercises the native Anthropic wire kind and its bare model
       catalog row, so it must remain an anonymous native config. *)
    Llm_provider.Provider_config.make
      ~kind:Anthropic
      ~model_id:"carrier-model-without-pricing"
      ~base_url:"https://api.anthropic.com"
      ~request_path:"/v1/messages"
      ()
  in
  let options =
    { Agent.default_options with
      provider_config = Some carrier
    ; transport = Some transport
    }
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:
        { (Types.default_config ~model:effective_model) with
          name = "effective-provider-config-test"
        }
      ~options
      ()
  in
  (match Agent.run ~sw agent "hello" with
   | Ok _ -> ()
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check (option string)) "wire model" (Some effective_model) !captured_model;
  (match Agent.lifecycle_snapshot agent with
   | Some snapshot ->
     Alcotest.(check (option string))
       "lifecycle resolved model"
       (Some effective_model)
       snapshot.resolved_model
   | None -> Alcotest.fail "completed agent has no lifecycle snapshot");
  let usage = (Agent.state agent).usage in
  Alcotest.(check bool)
    "display-model fallback does not invent a charge"
    true
    (usage.estimated_cost_usd = 0.0);
  Alcotest.(check bool) "missing reported model preserves the pricing gap" true
    (usage.pricing_gap = Some (Types.Pricing_unavailable effective_model))
;;

let test_provider_turn_identity_is_shared_across_multiturn_tool_loop () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let before_turns = ref [] in
  let after_turns = ref [] in
  let pre_tool_turns = ref [] in
  let handler_turns = ref [] in
  let hooks =
    { Hooks.empty with
      before_turn =
        Some
          (function
            | Hooks.BeforeTurn { turn; _ } ->
              before_turns := turn :: !before_turns;
              Hooks.Continue
            | _ -> Alcotest.fail "expected BeforeTurn")
    ; after_turn =
        Some
          (function
            | Hooks.AfterTurn { turn; _ } ->
              after_turns := turn :: !after_turns;
              Hooks.Continue
            | _ -> Alcotest.fail "expected AfterTurn")
    ; pre_tool_use =
        Some
          (function
            | Hooks.PreToolUse { invocation; _ } ->
              pre_tool_turns
              := Tool_contract.Invocation.turn invocation :: !pre_tool_turns;
              Hooks.Continue
            | _ -> Alcotest.fail "expected PreToolUse")
    }
  in
  let tool =
    Tool.of_schema
      (Types.tool_schema_of_params
         ~name:"identity_tool"
         ~description:"observe the canonical provider turn"
         ~parameters:[]
         ())
      (fun execution_env _input ->
         (match Tool.Execution_env.invocation execution_env with
          | None -> Alcotest.fail "tool handler received no invocation"
          | Some invocation ->
            handler_turns := Tool_contract.Invocation.turn invocation :: !handler_turns);
         Ok { Types.content = "observed"; content_blocks = None; _meta = None })
  in
  let responses =
    ref
      [ { (pipeline_response StopToolUse) with
          id = "provider-turn-0"
        ; content =
            [ ToolUse
                { id = "provider-tool-0"; name = "identity_tool"; input = `Assoc [] }
            ]
        }
      ; { (pipeline_response EndTurn) with id = "provider-turn-1" }
      ]
  in
  let next_response () =
    match !responses with
    | response :: rest ->
      responses := rest;
      Ok response
    | [] ->
      Error
        (Llm_provider.Http_error.AcceptRejected
           { reason = "provider-turn identity fixture exhausted responses" })
  in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun _request ->
          { Llm_provider.Llm_transport.response = next_response (); latency_ms = Some 0 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> next_response ())
    })
  in
  let event_bus = Event_bus.create () in
  let event_config =
    Event_bus.subscription_config ~capacity:32 ~overflow:Event_bus.Drop_newest
    |> Result.get_ok
  in
  let subscription = Event_bus.subscribe ~config:event_config event_bus in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:
        { (Types.default_config ~model:"test-model") with
          name = "provider-turn-identity-test"
        }
      ~tools:[ tool ]
      ~options:
        { Agent.default_options with
          transport = Some transport
        ; provider_config = Some (Provider_mock.to_provider_config ())
        ; hooks
        ; event_bus = Some event_bus
        }
      ()
  in
  (match Agent.run ~sw agent "run identity_tool" with
   | Ok response ->
     Alcotest.(check string) "terminal response" "done" (Types.text_of_response response)
   | Error error -> Alcotest.fail (Error.to_string error));
  let turn_started, turn_ready, turn_completed, tool_events =
    Event_bus.drain subscription
    |> List.fold_left
         (fun (started, ready, completed, tools) (event : Event_bus.event) ->
            match event.payload with
            | TurnStarted { turn; _ } -> turn :: started, ready, completed, tools
            | TurnReady { turn; _ } -> started, turn :: ready, completed, tools
            | TurnCompleted { turn; _ } -> started, ready, turn :: completed, tools
            | ToolCalled { invocation; _ } | ToolCompleted { invocation; _ } ->
              started, ready, completed, Tool_contract.Invocation.turn invocation :: tools
            | AgentStarted _
            | AgentCompleted _
            | AgentYielded _
            | AgentInputRequired _
            | AgentFailed _
            | AgentCancelled _
            | ElicitationCompleted _
            | ToolApprovalCompleted _
            | InferenceTelemetry _
            | Custom _ -> started, ready, completed, tools)
         ([], [], [], [])
  in
  let check_turns label expected actual =
    Alcotest.(check (list int)) label expected (List.rev actual)
  in
  check_turns "BeforeTurn identity" [ 0; 1 ] !before_turns;
  check_turns "AfterTurn identity" [ 0; 1 ] !after_turns;
  check_turns "TurnStarted identity" [ 0; 1 ] turn_started;
  check_turns "TurnReady identity" [ 0; 1 ] turn_ready;
  check_turns "TurnCompleted identity" [ 0; 1 ] turn_completed;
  check_turns "PreToolUse identity" [ 0 ] !pre_tool_turns;
  check_turns "tool handler identity" [ 0 ] !handler_turns;
  check_turns "public tool event identity" [ 0; 0 ] tool_events;
  Alcotest.(check int)
    "state advances after two provider turns"
    2
    (Agent.state agent).turn_count
;;

let test_turn_completed_log_carries_the_hook_turn_ordinal () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let hook_turns = ref [] in
  let hooks =
    { Hooks.empty with
      after_turn =
        Some
          (function
            | Hooks.AfterTurn { turn; _ } ->
              hook_turns := turn :: !hook_turns;
              Hooks.Continue
            | _ -> Alcotest.fail "expected AfterTurn")
    }
  in
  let tracer, spans = recording_tracer () in
  let (), records =
    with_debug_log_records (fun () ->
      let agent =
        Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
          ~net:(Eio.Stdenv.net env)
          ~config:
            { (Types.default_config ~model:"test-model") with
              name = "turn-ordinal-log-test"
            }
          ~options:
            { Agent.default_options with
              transport = Some (transport_returning (pipeline_response EndTurn))
            ; provider_config = Some (Provider_mock.to_provider_config ())
            ; hooks
            ; tracer
            }
          ()
      in
      match Agent.run ~sw agent "hello" with
      | Ok _ -> ()
      | Error error -> Alcotest.fail (Error.to_string error))
  in
  let turn_records = turn_completed_records records in
  (* One provider turn: the hook saw the zero-based identity. The host's
     AfterTurn hook owns the INFO record of that turn, so agent core emits no
     INFO turn record of its own, and its single DEBUG line names the hook's turn. *)
  Alcotest.(check (list int)) "AfterTurn ordinal" [ 0 ] (List.rev !hook_turns);
  Alcotest.(check (list (triple string int string)))
    "agent core emits exactly one turn record, at DEBUG, on the hook's turn"
    [ "debug", 0, "end_turn" ]
    turn_records;
  Alcotest.(check (list int))
    "agent_turn span opens under the hook's turn"
    (List.rev !hook_turns)
    (agent_turn_span_ordinals (spans ()))
;;

let test_stream_route_uses_declared_support ~declared_streaming () =
  let trace_path = Filename.temp_file "agent_core-pipeline-capture-id" ".jsonl" in
  Fun.protect
    ~finally:(fun () -> Sys.remove trace_path)
    (fun () ->
       Eio_main.run
       @@ fun env ->
       Eio.Switch.run
       @@ fun sw ->
       let captured_id = ref None in
       let sync_calls = ref 0 in
       let stream_calls = ref 0 in
       let response = pipeline_response EndTurn in
       let transport : Llm_provider.Llm_transport.t =
         Llm_provider.Llm_transport.custom ({ complete_sync =
             (fun _req ->
               incr sync_calls;
               { Llm_provider.Llm_transport.response = Ok response; latency_ms = Some 0 })
         ; complete_stream =
             (fun ?on_telemetry:_ ~on_event:_ request ->
               incr stream_calls;
               captured_id := request.Llm_provider.Llm_transport.capture_id;
               Ok response)
         })
       in
       let provider_config = Provider_mock.to_provider_config () in
       let provider_config = if declared_streaming then
         {provider_config with model_capabilities_override=Some
           {Llm_provider.Capabilities.default_capabilities with supports_native_streaming=true}}
         else provider_config in
       let options =
         { Internal_agent.default_options with
           transport = Some transport
         ; provider_config = Some provider_config
         }
       in
       let agent =
         Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
           ~net:(Eio.Stdenv.net env)
           ~config:
             { (Types.default_config ~model:"test-model") with
               name = "pipeline-capture-id-test"
             }
           ~options
           ()
       in
       Internal_agent.set_state
         agent
         { (Internal_agent.state agent) with messages = [ Types.user_msg "hello" ] };
       let trace = unwrap_raw_trace (Raw_trace.create ~path:trace_path ()) in
       let active =
         unwrap_raw_trace
           (Raw_trace.start_run
              trace
              ~agent_name:"pipeline-capture-id-test"
              ~prompt:"hello"
              ())
       in
       let expected = Raw_trace.active_run_id active in
       (match
          run_pipeline_turn
            ~sw
            ~api_strategy:
              (Internal_pipeline.Stream { on_event = ignore; on_telemetry = None })
            ~raw_trace_run:active
            agent
        with
        | Ok (Internal_pipeline.Complete _) -> ()
        | Ok (Internal_pipeline.ToolsExecuted _) ->
          Alcotest.fail "expected a completed turn"
        | Ok (Internal_pipeline.TerminalToolCompleted _) ->
          Alcotest.fail "unexpected terminal tool completion"
        | Error error -> Alcotest.fail (Error.to_string error));
       Alcotest.(check (option string))
         "transport capture identity"
         (if declared_streaming then Some expected else None)
         !captured_id;
       Alcotest.(check int) "native stream follows declared support"
         (if declared_streaming then 1 else 0) !stream_calls;
       Alcotest.(check int) "undeclared transport uses synchronous fallback"
         (if declared_streaming then 0 else 1) !sync_calls;
       ignore
         (unwrap_raw_trace
            (Raw_trace.finish_run
               active
               ~final_text:(Some "done")
               ~stop_reason:(Some "EndTurn")
               ~error:None)))
;;

let text_tool_intent_response () =
  { (pipeline_response EndTurn) with
    id = "pipeline-tool-recovery-test"
  ; content = [ Text "{\"name\":\"my_tool\",\"input\":{\"x\":1}}" ]
  }
;;

let make_text_tool_intent_test_agent
      ~net
      ~(provider_config : Llm_provider.Provider_config.t)
  =
  let tool =
    Tool.create ~name:"my_tool" ~description:"test" ~parameters:[] (fun _ ->
      Ok { Types.content = "ok"; content_blocks = None; _meta = None })
  in
  let response = text_tool_intent_response () in
  let transport = transport_returning response in
  let options =
    { Internal_agent.default_options with
      transport = Some transport
    ; provider_config = Some provider_config
    }
  in
  let agent =
    Internal_agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~tools:[ tool ]
      ~config:
        { (Types.default_config ~model:"test-model") with
          name = "pipeline-tool-recovery-test"
        }
      ~options
      ()
  in
  Internal_agent.set_state
    agent
    { (Internal_agent.state agent) with messages = [ Types.user_msg "hello" ] };
  agent
;;

let test_pipeline_output_completes_on_end_turn () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let agent = make_pipeline_test_agent ~net ~response:(pipeline_response EndTurn) in
  match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
  | Ok (Internal_pipeline.Complete response) ->
    Alcotest.(check bool) "completed" true (response.stop_reason = EndTurn)
  | Ok (Internal_pipeline.ToolsExecuted _) ->
    Alcotest.fail "expected Complete, got ToolsExecuted"
  | Ok (Internal_pipeline.TerminalToolCompleted _) ->
    Alcotest.fail "expected Complete, got TerminalToolCompleted"
  | Error err -> Alcotest.failf "unexpected run error: %s" (Error.to_string err)
;;

let test_pipeline_output_rejects_unknown_terminal () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let agent =
    make_pipeline_test_agent ~net ~response:(pipeline_response (Unknown "mystery-stop"))
  in
  match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
  | Error (Error.Agent (UnrecognizedStopReason { reason })) ->
    Alcotest.(check string) "unknown reason" "mystery-stop" reason
  | Error err -> Alcotest.failf "unexpected run error: %s" (Error.to_string err)
  | Ok _ -> Alcotest.fail "expected unknown stop reason rejection"
;;

let test_pipeline_output_completes_repetition_truncation () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let agent =
    make_pipeline_test_agent ~net ~response:(pipeline_response RepetitionTruncation)
  in
  match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
  | Ok (Internal_pipeline.Complete response) ->
    Alcotest.(check bool)
      "documented provider terminal reason is preserved"
      true
      (response.stop_reason = RepetitionTruncation)
  | Ok (Internal_pipeline.ToolsExecuted _) ->
    Alcotest.fail "expected Complete, got ToolsExecuted"
  | Ok (Internal_pipeline.TerminalToolCompleted _) ->
    Alcotest.fail "expected Complete, got TerminalToolCompleted"
  | Error err -> Alcotest.failf "unexpected run error: %s" (Error.to_string err)
;;

let test_pipeline_output_rejects_tool_stop_without_block () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let reject stop_reason expected =
    let agent = make_pipeline_test_agent ~net ~response:(pipeline_response stop_reason) in
    match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
    | Error (Error.Agent (UnrecognizedStopReason { reason })) ->
      Alcotest.(check string) "tool stop rejection" expected reason
    | Error err -> Alcotest.failf "unexpected run error: %s" (Error.to_string err)
    | Ok _ -> Alcotest.fail "expected malformed tool-stop rejection"
  in
  reject UnmatchedToolCalls "unmatched_tool_calls";
  reject StopToolUse "StopToolUse turn carried no tool block"
;;

let test_pipeline_text_tool_intent_remains_text () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let provider = Provider_mock.to_provider_config () in
  let agent = make_text_tool_intent_test_agent ~net ~provider_config:provider in
  match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
  | Ok (Internal_pipeline.Complete response) ->
    (match response.content with
     | [ Text _ ] -> ()
     | _ -> Alcotest.fail "expected text to remain unpromoted")
  | Ok (Internal_pipeline.ToolsExecuted _) ->
    Alcotest.fail "text content must not be promoted into a tool call"
  | Ok (Internal_pipeline.TerminalToolCompleted _) ->
    Alcotest.fail "text content must not produce terminal completion"
  | Error err -> Alcotest.failf "unexpected run error: %s" (Error.to_string err)
;;

let repeated_invalid_tool_response id : Types.api_response =
  { id
  ; model = "mock-model"
  ; unreadable_tool_uses = []
  ; stop_reason = StopToolUse
  ; content = [ ToolUse { id; name = "my_tool"; input = `Assoc [] } ]
  ; usage = None
  ; telemetry = None
  }
;;

let test_repeated_validation_error_without_judge_continues_to_provider () =
  Eio_main.run
  @@ fun env ->
  Eio.Switch.run
  @@ fun sw ->
  let net = Eio.Stdenv.net env in
  let provider_calls = ref 0 in
  let next_response (_req : Llm_provider.Llm_transport.completion_request) =
    incr provider_calls;
    match !provider_calls with
    | 1 | 2 ->
      repeated_invalid_tool_response (Printf.sprintf "invalid-%d" !provider_calls)
    | 3 ->
      { Types.id = "validation-replanned"
      ; model = "mock-model"
      ; unreadable_tool_uses = []
      ; stop_reason = EndTurn
      ; content = [ Text "provider replanned" ]
      ; usage = None
      ; telemetry = None
      }
    | _ -> Alcotest.fail "unexpected fourth provider call"
  in
  let transport : Llm_provider.Llm_transport.t =
    Llm_provider.Llm_transport.custom ({ complete_sync =
        (fun req ->
          { Llm_provider.Llm_transport.response = Ok (next_response req)
          ; latency_ms = None
          })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ req -> Ok (next_response req))
    })
  in
  let executed = ref 0 in
  let tool =
    Tool.create
      ~name:"my_tool"
      ~description:"requires x"
      ~parameters:
        [ { Types.name = "x"
          ; description = "required input"
          ; param_type = Types.String
          ; required = true
          }
        ]
      (fun _ ->
         incr executed;
         Ok { Types.content = "should not execute"; content_blocks = None; _meta = None })
  in
  let options =
    { Agent.default_options with
      transport = Some transport
    ; provider_config = Some (Provider_mock.to_provider_config ())
    }
  in
  let agent =
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net
      ~tools:[ tool ]
      ~config:
        { (Types.default_config ~model:"test-model") with
          name = "validation-loop-block-test"
        }
      ~options
      ()
  in
  match Agent.run ~sw agent "call my_tool" with
  | Ok response ->
    Alcotest.(check int) "provider calls" 3 !provider_calls;
    Alcotest.(check int) "tool handler not executed" 0 !executed;
    Alcotest.(check string)
      "provider controls terminal response"
      "validation-replanned"
      response.id;
    Alcotest.(check string)
      "provider final text"
      "provider replanned"
      (Types.text_of_response response)
  | Error err -> Alcotest.failf "unexpected run error: %s" (Error.to_string err)
;;

(* ── Agent_turn: prepare_turn edge cases ──────────────── *)

let test_prepare_turn_no_tools () =
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = User
      ; content = [ Text "hi" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let prep =
    Agent_turn.prepare_turn ~media_store:(Agent_core.History.Memory_store.create ())
      ~tools:Tool_set.empty
      ~messages
      ~turn_params:Hooks.default_turn_params
      ()
    |> Result.get_ok
  in
  (match prep.tools_json with
   | None -> ()
   | Some _ -> Alcotest.fail "expected no tools_json for empty tool set");
  Alcotest.(check int) "1 message" 1 (List.length prep.request.effective_messages);
  (* visible_tool_names is empty when the caller supplies no tools. *)
  Alcotest.(check (list string)) "empty visible_tool_names" [] prep.visible_tool_names
;;

let test_prepare_turn_preserves_messages () =
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = User
      ; content = [ Text "hello" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  Types.role = Assistant
      ; content = [ Text "hi there" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ; { origin = Llm_provider.Types.Conversation;  Types.role = User
      ; content = [ Text "how are you" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let prep =
    Agent_turn.prepare_turn ~media_store:(Agent_core.History.Memory_store.create ())
      ~tools:Tool_set.empty
      ~messages
      ~turn_params:Hooks.default_turn_params
      ()
    |> Result.get_ok
  in
  Alcotest.(check int) "3 messages" 3 (List.length prep.request.effective_messages)
;;

(* ── Agent_turn.make_tool_results ───────────────────── *)

let test_make_tool_results_ok () =
  let results =
    [ { Agent_tools.invocation = invocation "tu1"
      ; tool_name = "tool-1"
      ; input = `Null
      ; content = "result1"
      ; content_blocks = None
      ; outcome = Tool_succeeded
      }
    ; { invocation = invocation "tu2"
      ; tool_name = "tool-2"
      ; input = `Null
      ; content = "result2"
      ; content_blocks = None
      ; outcome = Tool_succeeded
      }
    ]
  in
  let tool_results = Agent_turn.make_tool_results ~media_store:(Agent_core.History.Memory_store.create ()) results |> Result.get_ok in
  Alcotest.(check int) "2 tool results" 2 (List.length tool_results);
  List.iter
    (fun block ->
       match block with
       | Types.ToolResult { outcome; _ } ->
         Alcotest.(check bool)
           "not error"
           false
           (Types.tool_result_outcome_is_error outcome)
       | _ -> Alcotest.fail "expected ToolResult")
    tool_results
;;

let test_make_tool_results_error () =
  let results =
    [ { Agent_tools.invocation = invocation "tu1"
      ; tool_name = "tool-1"
      ; input = `Null
      ; content = "failed"
      ; content_blocks = None
      ; outcome =
          Tool_failed
            { failure_kind = Agent_tools.Recoverable_tool_error; error_class = None }
      }
    ]
  in
  let tool_results = Agent_turn.make_tool_results ~media_store:(Agent_core.History.Memory_store.create ()) results |> Result.get_ok in
  Alcotest.(check int) "1 tool result" 1 (List.length tool_results);
  match List.hd tool_results with
  | Types.ToolResult { outcome = Tool_failed _; content; _ } ->
    Alcotest.(check bool) "error content" true (String.length content > 0)
  | _ -> Alcotest.fail "expected error ToolResult"
;;

(* ── accumulate_usage ────────────────────────────────────── *)

let test_accumulate_usage_with_response () =
  let current = Types.empty_usage in
  let resp_usage =
    Some
      { Types.input_tokens = 100
      ; output_tokens = 50
      ; cache_creation_input_tokens = 20
      ; cache_read_input_tokens = 10
      ; cost_usd = None
      }
  in
  let result =
    Agent_turn.accumulate_usage
      ~current_usage:current
      ~response_model:None
      ~response_usage:resp_usage
  in
  Alcotest.(check int) "input tokens" 100 result.total_input_tokens;
  Alcotest.(check int) "output tokens" 50 result.total_output_tokens;
  Alcotest.(check int) "api_calls" 1 result.api_calls
;;

let test_accumulate_usage_no_response () =
  let current =
    { Types.empty_usage with
      api_calls = 2
    ; total_input_tokens = 500
    ; total_output_tokens = 200
    }
  in
  let result =
    Agent_turn.accumulate_usage
      ~current_usage:current
      ~response_model:None
      ~response_usage:None
  in
  Alcotest.(check int) "api_calls incremented" 3 result.api_calls;
  Alcotest.(check int) "input tokens preserved" 500 result.total_input_tokens;
  Alcotest.(check int) "output tokens preserved" 200 result.total_output_tokens
;;

let test_accumulate_usage_cumulative () =
  let u1 =
    Some
      { Types.input_tokens = 50
      ; output_tokens = 20
      ; cache_creation_input_tokens = 0
      ; cache_read_input_tokens = 0
      ; cost_usd = None
      }
  in
  let u2 =
    Some
      { Types.input_tokens = 30
      ; output_tokens = 10
      ; cache_creation_input_tokens = 0
      ; cache_read_input_tokens = 0
      ; cost_usd = None
      }
  in
  let after1 =
    Agent_turn.accumulate_usage
      ~current_usage:Types.empty_usage
      ~response_model:None
      ~response_usage:u1
  in
  let after2 =
    Agent_turn.accumulate_usage
      ~current_usage:after1
      ~response_model:None
      ~response_usage:u2
  in
  Alcotest.(check int) "cumulative input" 80 after2.total_input_tokens;
  Alcotest.(check int) "cumulative output" 30 after2.total_output_tokens;
  Alcotest.(check int) "cumulative calls" 2 after2.api_calls
;;

(* ── prepare_turn: extra_system_context ──────────────────── *)

let test_prepare_turn_extra_context () =
  let messages =
    [ { origin = Llm_provider.Types.Conversation;  Types.role = User
      ; content = [ Text "hi" ]
      ; name = None
      ; tool_call_id = None
      ; metadata = []
      }
    ]
  in
  let turn_params =
    { Hooks.default_turn_params with
      extra_system_context = Some "You are in debug mode."
    }
  in
  let prep =
    Agent_turn.prepare_turn ~media_store:(Agent_core.History.Memory_store.create ()) ~tools:Tool_set.empty ~messages ~turn_params ()
    |> Result.get_ok
  in
  (* Extra context is appended at the end to preserve prefix for KV cache *)
  Alcotest.(check int)
    "2 messages (original + context)"
    2
    (List.length prep.request.effective_messages);
  let last = List.nth prep.request.effective_messages 1 in
  match last.content with
  | [ Llm_provider.Types.Text s ] ->
    Alcotest.(check string)
      "injected context at tail"
      "[system context] You are in debug mode."
      s
  | _ -> Alcotest.fail "expected Text block"
;;

(* ── Runner ──────────────────────────────────────────────── *)

let test_text_response_persists_actual_provider_binding () =
  Eio_main.run @@ fun env ->
  Eio.Switch.run @@ fun sw ->
  let snapshots = ref [] in
  let agent = make_pipeline_test_agent ~net:(Eio.Stdenv.net env)
    ~response:(pipeline_response EndTurn) in
  let agent = {agent with Internal_agent.checkpoint_sink=Some(fun snapshot ->
    snapshots := snapshot::!snapshots; Ok ())} in
  Alcotest.(check bool) "unexecuted agent has no invented source" true
    (agent.state.provider_binding=None);
  match run_pipeline_turn ~sw ~api_strategy:Internal_pipeline.Sync agent with
  | Error error -> Alcotest.fail (Error.to_string error)
  | Ok (Internal_pipeline.ToolsExecuted _ | Internal_pipeline.TerminalToolCompleted _) ->
    Alcotest.fail "expected plain completed response"
  | Ok (Internal_pipeline.Complete response) ->
    let module Source = Llm_provider.Types.Reasoning_source in
    let source = match Option.bind response.telemetry (fun t -> t.Types.reasoning_source) with
      | Some source -> source | None -> Alcotest.fail "actual response source missing" in
    let same = function Some actual -> Source.equal source actual | None -> false in
    Alcotest.(check bool) "text-only state records actual collected source" true (same agent.state.provider_binding);
    let checkpoint = Agent_checkpoint.build_checkpoint ~pending_input:agent.pending_input
      ~state:agent.state ~tools:agent.tools ~context:agent.context
      () in
    let restored = Checkpoint.of_json (Checkpoint.to_json checkpoint) |> Result.get_ok in
    Alcotest.(check bool) "checkpoint retains actual source" true (same restored.provider_binding);
    let clone = Internal_agent.clone agent in
    Alcotest.(check bool) "clone retains producer" true (same clone.state.provider_binding);
    Alcotest.(check bool) "turn sink sees producer" true
      (List.exists(fun snapshot -> same (snapshot : Agent.checkpoint_snapshot).checkpoint.provider_binding) !snapshots)
;;

let prepare_deferred_agent_turn agent =
  let options = Agent.options agent in
  let defer_loading =
    match options.provider_config with
    | Some config -> Llm_provider.Provider_config.supports_deferred_tool_loading config
    | None -> false
  in
  Agent_turn.prepare_turn
    ~media_store:(Agent.media_store agent)
    ~tools:(Agent.tools agent)
    ~eager_tools:(Agent.eager_tools agent)
    ~deferred_tools:options.deferred_tools
    ~defer_loading
    ~messages:(Agent.state agent).messages
    ~turn_params:Hooks.default_turn_params
    ()
;;

let test_agent_turn_uses_resolved_deferred_capability () =
  Eio_main.run
  @@ fun env ->
  let loader =
    Tool.create ~name:"keeper_tool_search" ~description:"Find tools" ~parameters:[] (fun _ ->
      Ok { Types.content = "loaded"; content_blocks = None; _meta = None })
  in
  let deferred =
    Tool.create ~name:"deferred" ~description:"Deferred" ~parameters:[] (fun _ ->
      Ok { Types.content = "loaded"; content_blocks = None; _meta = None })
  in
  let agent_with_capability supported =
    let provider_config =
      Llm_provider.Provider_config.make
        ~kind:Llm_provider.Provider_config.Anthropic
        ~provider_id:"claude"
        ~model_id:"m"
        ~base_url:""
        ~model_capabilities_override:
          { Llm_provider.Capabilities.anthropic_capabilities with
            supports_deferred_tool_loading = supported }
        ()
    in
    let options =
      { Agent.default_options with
        provider_config = Some provider_config
      ; deferred_tools = [ deferred ]
      }
    in
    Agent.create
      ~media_store:(History.Memory_store.create ())
      ~config:(Types.default_config ~model:"m")
      ~net:env#net
      ~tools:[ loader ]
      ~options
      ()
  in
  (match prepare_deferred_agent_turn (agent_with_capability false) with
   | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
   | Ok prep ->
     (match prep.tools_json with
      | Some [ _ ] -> ()
      | Some _ -> Alcotest.fail "unsupported model received a deferred catalog"
      | None -> Alcotest.fail "unsupported model lost its callable tool"));
  match prepare_deferred_agent_turn (agent_with_capability true) with
  | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
  | Ok prep ->
    (match prep.tools_json with
     | Some [ _; deferred_json ] ->
       Alcotest.(check bool)
         "supported model receives the deferred schema"
         true
         (deferred_json |> Yojson.Safe.Util.member "defer_loading" |> Yojson.Safe.Util.to_bool)
     | Some _ -> Alcotest.fail "supported model received the wrong catalog"
     | None -> Alcotest.fail "supported model lost its deferred catalog")
;;

let test_create_and_resume_separate_eager_from_deferred () =
  Eio_main.run
  @@ fun env ->
  let loader =
    Tool.create ~name:"keeper_tool_search" ~description:"Find tools" ~parameters:[] (fun _ ->
      Ok { Types.content = "loaded"; content_blocks = None; _meta = None })
  in
  let deferred =
    Tool.create ~name:"deferred" ~description:"Deferred" ~parameters:[] (fun _ ->
      Ok { Types.content = "loaded"; content_blocks = None; _meta = None })
  in
  let provider_config =
    Llm_provider.Provider_config.make
      ~kind:Llm_provider.Provider_config.Anthropic
      ~provider_id:"claude"
      ~model_id:"m"
      ~base_url:""
      ~model_capabilities_override:
        { Llm_provider.Capabilities.anthropic_capabilities with
          supports_deferred_tool_loading = true }
      ()
  in
  let options =
    { Agent.default_options with
      provider_config = Some provider_config
    ; deferred_tools = [ deferred ]
    }
  in
  let agent =
    Agent.create
      ~media_store:(History.Memory_store.create ())
      ~config:(Types.default_config ~model:"m")
      ~net:env#net
      ~tools:[ loader; deferred ]
      ~options
      ()
  in
  let check label agent =
    match prepare_deferred_agent_turn agent with
    | Error error -> Alcotest.fail (Agent_core.Error.to_string error)
    | Ok prep ->
      Alcotest.(check (list string))
        (label ^ ": deferred overlap is not eager")
        [ "keeper_tool_search" ]
        prep.visible_tool_names;
      Alcotest.(check int)
        (label ^ ": the wire still contains the deferred schema")
        2
        (List.length (Option.value prep.tools_json ~default:[]))
  in
  check "create" agent;
  let checkpoint = Agent.checkpoint ~session_id:"deferred-overlap" agent in
  match
    Agent.resume
      ~media_store:(History.Memory_store.create ())
      ~net:env#net
      ~checkpoint
      ~tools:[ loader; deferred ]
      ~options
      ()
  with
  | Error error -> Alcotest.fail (Agent_checkpoint.resume_error_to_string error)
  | Ok resumed -> check "resume" resumed
;;

let suites =
  [ ( "agent_state"
    , [ Alcotest.test_case "text-only actual provider binding" `Quick test_text_response_persists_actual_provider_binding
      ; Alcotest.test_case "initial state" `Quick test_agent_initial_state
      ; Alcotest.test_case "tools registered" `Quick test_agent_tools_registered
      ] )
  ; ( "turn_mechanics"
    , [ Alcotest.test_case "turn preparation" `Quick test_agent_turn_preparation
      ; Alcotest.test_case "no tools prep" `Quick test_prepare_turn_no_tools
      ; Alcotest.test_case
            "preserves messages"
            `Quick
            test_prepare_turn_preserves_messages
      ; Alcotest.test_case
            "output completes on end turn"
            `Quick
            test_pipeline_output_completes_on_end_turn
      ; Alcotest.test_case
            "provider receives exact supplied tools"
            `Quick
            test_pipeline_sends_exact_supplied_tools
      ; Alcotest.test_case
            "provider context retention survives sync, checkpoint and stream"
            `Quick
            test_provider_context_retention
      ; Alcotest.test_case
            "turn-scoped lane retains the canonical carrier"
            `Quick
            test_turn_scoped_lane_retains_the_canonical_carrier
      ; Alcotest.test_case
            "effective provider config drives lifecycle without inferred cost"
            `Quick
            test_effective_provider_config_drives_lifecycle_without_inferred_cost
      ; Alcotest.test_case
            "provider turn identity spans multiturn tool loop"
            `Quick
            test_provider_turn_identity_is_shared_across_multiturn_tool_loop
      ; Alcotest.test_case
            "one turn: no INFO turn record from agent core, DEBUG line and span carry the \
             AfterTurn ordinal (audit R1)"
            `Quick
            test_turn_completed_log_carries_the_hook_turn_ordinal
      ; Alcotest.test_case
            "output rejects unknown terminal"
            `Quick
            test_pipeline_output_rejects_unknown_terminal
      ; Alcotest.test_case
            "output completes repetition truncation"
            `Quick
            test_pipeline_output_completes_repetition_truncation
      ; Alcotest.test_case
            "output rejects tool stop without block"
            `Quick
            test_pipeline_output_rejects_tool_stop_without_block
      ; Alcotest.test_case
            "text tool intent remains text"
            `Quick
            test_pipeline_text_tool_intent_remains_text
      ; Alcotest.test_case
            "repeated validation error without judge continues"
            `Quick
            test_repeated_validation_error_without_judge_continues_to_provider
      ; Alcotest.test_case
            "undeclared native stream uses synchronous fallback"
            `Quick
            (test_stream_route_uses_declared_support ~declared_streaming:false)
      ; Alcotest.test_case
            "declared native stream carries exact raw trace run id"
            `Quick
            (test_stream_route_uses_declared_support ~declared_streaming:true)
      ; Alcotest.test_case "extra system context" `Quick test_prepare_turn_extra_context
      ] )
  ; ( "tool_results"
    , [ Alcotest.test_case "make ok" `Quick test_make_tool_results_ok
      ; Alcotest.test_case "make error" `Quick test_make_tool_results_error
      ] )
  ; ( "accumulate_usage"
    , [ Alcotest.test_case "with response" `Quick test_accumulate_usage_with_response
      ; Alcotest.test_case "no response" `Quick test_accumulate_usage_no_response
      ; Alcotest.test_case "cumulative" `Quick test_accumulate_usage_cumulative
      ] )
  ; ( "deferred_tool_loading"
    , [ Alcotest.test_case "agent turn uses resolved capability" `Quick
            test_agent_turn_uses_resolved_deferred_capability
      ; Alcotest.test_case "create and resume separate eager from deferred" `Quick
            test_create_and_resume_separate_eager_from_deferred
      ] )
  ]
