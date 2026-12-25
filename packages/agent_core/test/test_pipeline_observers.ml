open Agent_core
open Test_pipeline_fixture

module Internal = Agent_core__

module Internal_runtime = Internal.Execution_runtime
module Internal_codec = Internal.Execution_codec_executor
module Internal_writer = Internal.Execution_lane_writer
module Internal_scope = Internal.Execution_agent_scope

type trace_diagnostic_fault =
  | Diagnostic_ok
  | Diagnostic_failed
  | Diagnostic_reserved
  | Callback_diagnostic_failed

let test_trace_finalization_preserves_committed_success diagnostic_fault () =
  with_execution_test_dir "agent_core-trace-postcommit-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let trace_path = Filename.temp_file "agent_core-terminal-observer-" ".jsonl" in
  Eio.Switch.on_release sw (fun () ->
    if Sys.is_directory trace_path then Unix.rmdir trace_path else Sys.remove trace_path);
  let trace = unwrap_raw_trace (Raw_trace.create ~path:trace_path ()) in
  let tool_calls = ref 0 in
  let responses = ref
    [ Ok (Provider_mock.tool_use_response ~tool_name:"durable_tool" ~tool_input:(`Assoc []) () [])
    ; Ok (Provider_mock.text_response "committed answer" []) ] in
  let next_response () = match !responses with
    | response :: rest -> responses := rest; response
    | [] -> Alcotest.fail "unexpected provider retry after committed execution" in
  let transport = Llm_provider.Llm_transport.custom
    { complete_sync = (fun _request ->
        { Llm_provider.Llm_transport.response=next_response ();latency_ms=Some 0 })
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> next_response ()) } in
  let tool = Tool.create ~name:"durable_tool" ~description:"committed external effect"
      ~parameters:[] (fun _ -> incr tool_calls;
        Ok {Types.content="settled";content_blocks=None;_meta=None}) in
  let completion = ref None and locator = ref None and before = ref None in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env)
      ~config:{(Types.default_config ~model:"test-model") with name="trace-postcommit"}
      ~tools:[tool]
      ~options:{Agent.default_options with transport=Some transport;
        provider_config=Some (Provider_mock.to_provider_config ());raw_trace=Some trace;
        on_run_complete=Some (fun ok ->
          completion:=Some ok;
          match diagnostic_fault with
          | Callback_diagnostic_failed -> raise (Failure "injected completion observer failure")
          | Diagnostic_ok | Diagnostic_failed | Diagnostic_reserved -> ())} () in
  let open_projection () = match !locator with
    | None -> Alcotest.fail "scope locator missing"
    | Some locator -> match Agent.open_execution_projection ~runtime ~dir locator with
      | Ok projection -> projection
      | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let terminal projection = match Agent.read_execution_terminal projection with
    | Ok (Some terminal) -> terminal
    | Ok None -> Alcotest.fail "canonical terminal missing"
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let read_page projection after = match Agent.Execution_projection.read_page projection
      ~after ~limit:512 () with
    | Ok page -> page
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let execution_store = Agent.execution_store ~runtime ~dir
      ~on_scope_ready:(fun value -> locator:=Some value;Ok ())
      ~on_terminal_disposition:(fun disposition ->
        Alcotest.(check bool) "canonical success committed before trace fault" true
          (disposition.Agent.outcome=Agent.Terminal_succeeded);
        let projection=open_projection () in
        let page=read_page projection (Agent.Execution_projection.beginning_cursor projection) in
        before:=Some (terminal projection,page);
        Sys.remove trace_path;
        Unix.mkdir trace_path 0o700;
        Ok ()) () in
  let diagnostics=ref 0 and callback_diagnostics=ref 0 in
  Log.clear_sinks ();
  Log.set_global_level Log.Warn;
  Log.add_sink (fun (record : Log.record) ->
    if record.module_name="agent_trace"
       && record.message="raw trace finalization failed after run result" then (
      incr diagnostics;
      match diagnostic_fault with
      | Diagnostic_ok | Callback_diagnostic_failed -> ()
      | Diagnostic_failed -> raise (Failure "injected diagnostic sink failure")
      | Diagnostic_reserved -> raise Sys.Break)
    else if record.module_name="agent_trace" && record.message="on_run_complete callback raised" then (
      incr callback_diagnostics;
      raise (Failure "injected callback diagnostic sink failure")));
  let result=Fun.protect
      ~finally:(fun () -> Log.clear_sinks ();Log.set_global_level Log.Info)
      (fun () -> match Agent.run ~sw ~execution_store agent "settle the effect" with
        | result -> Some result
        | exception Sys.Break -> None) in
  Alcotest.(check int) "external effect executed once" 1 !tool_calls;
  Alcotest.(check bool) "fault occurs after canonical terminal observation" true
    (Option.is_some !before);
  (match diagnostic_fault,result with
   | Diagnostic_reserved,None ->
     Alcotest.(check (option bool)) "reserved diagnostic preempts completion callback" None !completion
   | (Diagnostic_ok | Diagnostic_failed | Callback_diagnostic_failed),Some (Ok response) ->
     Alcotest.(check string) "committed answer survives observer failure"
       "committed answer" (Types.text_of_response response);
     Alcotest.(check (option bool)) "completion callback observes execution success" (Some true) !completion
   | (Diagnostic_ok | Diagnostic_failed | Diagnostic_reserved | Callback_diagnostic_failed),Some (Error error) ->
     Alcotest.failf "observer relabeled committed success: %s" (Error.to_string error)
   | Diagnostic_reserved,Some (Ok _)
   | (Diagnostic_ok | Diagnostic_failed | Callback_diagnostic_failed),None -> Alcotest.fail "diagnostic fault propagation mismatch");
  Alcotest.(check int) "trace failure diagnostic attempted once" 1 !diagnostics;
  Alcotest.(check int) "callback diagnostic only follows a callback failure"
    (match diagnostic_fault with Callback_diagnostic_failed -> 1
     | Diagnostic_ok | Diagnostic_failed | Diagnostic_reserved -> 0) !callback_diagnostics;
  (match Agent.lifecycle_snapshot agent with
   | Some snapshot -> Alcotest.(check bool) "lifecycle retains committed success" true
       (snapshot.status=Agent.Completed)
   | None -> Alcotest.fail "lifecycle missing");
  let projection=open_projection () in
  match !before with
  | None -> Alcotest.fail "committed prefix missing"
  | Some (expected,page) ->
    Alcotest.(check bool) "fresh reader sees same canonical terminal" true
      (terminal projection=expected);
    let reread=read_page projection (Agent.Execution_projection.beginning_cursor projection) in
    Alcotest.(check bool) "same occurrence identities and sequence after observer failure" true
      (reread.events=page.events && reread.next_cursor=page.next_cursor);
    let tail=read_page projection page.next_cursor in
    Alcotest.(check int) "observer failure appends no compensating execution failure" 0
      (List.length tail.events)
;;

(* Where the optional raw trace stops accepting writes while the run is still
   doing real work.  Each site makes the trace path a directory from inside the
   very callback whose fact the trace records next. *)
type trace_write_fault =
  | Trace_fails_before_dispatch
  | Trace_fails_under_provider_response
  | Trace_fails_under_tool_effect
  | Trace_fails_under_allowing_hook
  | Trace_fails_under_blocking_hook

let test_trace_write_failure_keeps_execution fault () =
  with_execution_test_dir "agent_core-trace-midrun-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let trace_path = Filename.temp_file "agent_core-midrun-observer-" ".jsonl" in
  Eio.Switch.on_release sw (fun () ->
    if Sys.is_directory trace_path then Unix.rmdir trace_path else Sys.remove trace_path);
  let trace = unwrap_raw_trace (Raw_trace.create ~path:trace_path ()) in
  let trace_broken = ref false in
  let break_trace () =
    if not !trace_broken
    then (
      trace_broken := true;
      Sys.remove trace_path;
      Unix.mkdir trace_path 0o700)
  in
  let final_text = "answer after the trace stopped" in
  let responses =
    ref
      (match fault with
       | Trace_fails_under_provider_response ->
         [ Provider_mock.text_response ~input_tokens:7 ~output_tokens:3 final_text [] ]
       | Trace_fails_before_dispatch
       | Trace_fails_under_tool_effect
       | Trace_fails_under_allowing_hook
       | Trace_fails_under_blocking_hook ->
         [ Provider_mock.tool_use_response
             ~tool_name:"effect_tool"
             ~tool_input:(`Assoc [])
             ()
             []
         ; Provider_mock.text_response ~input_tokens:7 ~output_tokens:3 final_text []
         ])
  in
  (match fault with
   | Trace_fails_before_dispatch ->
     responses := Provider_mock.text_response "warmup trace" [] :: !responses
   | Trace_fails_under_provider_response | Trace_fails_under_tool_effect
   | Trace_fails_under_allowing_hook | Trace_fails_under_blocking_hook -> ());
  let provider_calls = ref 0 in
  let next_response () =
    incr provider_calls;
    (match fault with
     | Trace_fails_under_provider_response -> break_trace ()
     | Trace_fails_before_dispatch
     | Trace_fails_under_tool_effect
     | Trace_fails_under_allowing_hook
     | Trace_fails_under_blocking_hook -> ());
    match !responses with
    | response :: rest ->
      responses := rest;
      Ok response
    | [] -> Alcotest.fail "provider was asked again after the final answer"
  in
  let transport =
    Llm_provider.Llm_transport.custom
      { complete_sync =
          (fun _request ->
            { Llm_provider.Llm_transport.response = next_response ()
            ; latency_ms = Some 0
            })
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> next_response ())
      }
  in
  let tool_calls = ref 0 in
  let tool =
    Tool.create
      ~name:"effect_tool"
      ~description:"external effect that must happen at most once"
      ~parameters:[]
      (fun _ ->
         incr tool_calls;
         (match fault with
          | Trace_fails_under_tool_effect -> break_trace ()
          | Trace_fails_before_dispatch
          | Trace_fails_under_provider_response
          | Trace_fails_under_allowing_hook
          | Trace_fails_under_blocking_hook -> ());
         Ok { Types.content = "effect settled"; content_blocks = None; _meta = None })
  in
  let hooks =
    match fault with
    | Trace_fails_before_dispatch
    | Trace_fails_under_provider_response | Trace_fails_under_tool_effect -> Hooks.empty
    | Trace_fails_under_allowing_hook ->
      { Hooks.empty with
        pre_tool_use =
          Some
            (fun _event ->
              break_trace ();
              Hooks.Continue)
      }
    | Trace_fails_under_blocking_hook ->
      { Hooks.empty with
        pre_tool_use =
          Some
            (fun _event ->
              break_trace ();
              Hooks.Block "refused by the hook")
      }
  in
  let completion = ref None in
  let agent =
    Agent.create
      ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env)
      ~config:{ (Types.default_config ~model:"test-model") with name = "trace-midrun" }
      ~tools:[ tool ]
      ~options:
        { Agent.default_options with
          transport = Some transport
        ; provider_config = Some (Provider_mock.to_provider_config ())
        ; raw_trace = Some trace
        ; hooks
        ; on_run_complete = Some (fun ok -> completion := Some ok)
        }
      ()
  in
  let terminal_outcome = ref None in
  let execution_store =
    Agent.execution_store
      ~runtime
      ~dir
      ~on_scope_ready:(fun _locator -> Ok ())
      ~on_terminal_disposition:(fun disposition ->
        terminal_outcome := Some disposition.Agent.outcome;
        Ok ())
      ()
  in
  let missing_boundaries = ref [] in
  Log.clear_sinks ();
  Log.set_global_level Log.Warn;
  Log.add_sink (fun (record : Log.record) ->
    if record.module_name = "agent_trace"
       && record.message = "raw trace record not written"
    then
      List.iter
        (function
          | Log.S ("trace_boundary", boundary) ->
            missing_boundaries := boundary :: !missing_boundaries
          | Log.S _ | Log.I _ | Log.F _ | Log.B _ | Log.J _ | Log.Secret _ -> ())
        record.fields);
  (match fault with
   | Trace_fails_before_dispatch ->
     (match Agent.run ~sw agent "warm up the reused sink" with
      | Ok _ -> ()
      | Error error -> Alcotest.fail (Error.to_string error));
     Alcotest.(check bool) "the reused sink already has completed evidence" true
       (Option.is_some (Agent.last_raw_trace_run agent));
     break_trace ()
   | Trace_fails_under_provider_response | Trace_fails_under_tool_effect
   | Trace_fails_under_allowing_hook | Trace_fails_under_blocking_hook -> ());
  let result =
    Fun.protect
      ~finally:(fun () ->
        Log.clear_sinks ();
        Log.set_global_level Log.Info)
      (fun () -> Agent.run ~sw ~execution_store agent "do the work")
  in
  Alcotest.(check bool) "the trace was broken at the selected boundary" true !trace_broken;
  (match result with
   | Ok response ->
     Alcotest.(check string)
       "accepted provider answer survives the trace failure"
       final_text
       (Types.text_of_response response)
   | Error error ->
     Alcotest.failf "trace write failure became a run failure: %s" (Error.to_string error));
  let expected_provider_calls, expected_tool_calls, expected_boundary =
    match fault with
    | Trace_fails_before_dispatch -> 3, 1, "run_start"
    | Trace_fails_under_provider_response -> 1, 0, "assistant_block"
    | Trace_fails_under_tool_effect -> 2, 1, "tool_execution_finished"
    | Trace_fails_under_allowing_hook -> 2, 1, "hook_invocation"
    | Trace_fails_under_blocking_hook -> 2, 0, "hook_invocation"
  in
  Alcotest.(check int) "provider is asked exactly as often" expected_provider_calls !provider_calls;
  Alcotest.(check int) "tool effect count follows the hook decision" expected_tool_calls !tool_calls;
  Alcotest.(check bool)
    "the missing record is reported under its own boundary"
    true
    (List.mem expected_boundary !missing_boundaries);
  let state = Agent.state agent in
  Alcotest.(check int) "usage of every accepted response is kept" expected_provider_calls
    state.usage.api_calls;
  Alcotest.(check int) "input tokens are kept" 7 state.usage.total_input_tokens;
  let tool_result_contents =
    List.concat_map
      (fun (message : Types.message) ->
         List.filter_map
           (function
             | Types.ToolResult { content; _ } -> Some content
             | _ -> None)
           message.content)
      state.messages
  in
  (match fault with
   | Trace_fails_under_provider_response ->
     Alcotest.(check (list string)) "no tool ran" [] tool_result_contents
   | Trace_fails_before_dispatch
   | Trace_fails_under_tool_effect | Trace_fails_under_allowing_hook ->
     Alcotest.(check (list string))
       "the completed tool result stays in the transcript once"
       [ "effect settled" ]
       tool_result_contents
   | Trace_fails_under_blocking_hook ->
     Alcotest.(check int) "the block is answered once" 1 (List.length tool_result_contents);
     Alcotest.(check bool)
       "the blocked call did not get the tool's own result"
       false
       (List.mem "effect settled" tool_result_contents));
  Alcotest.(check bool)
    "canonical terminal is success"
    true
    (!terminal_outcome = Some Agent.Terminal_succeeded);
  Alcotest.(check (option bool)) "completion callback observes success" (Some true) !completion;
  (match fault with
   | Trace_fails_before_dispatch ->
     Alcotest.(check bool) "the sink retains historical completed evidence" true
       (Option.is_some (Raw_trace.last_run trace));
     Alcotest.(check bool) "a refused trace start cannot borrow the previous run" true
       (Option.is_none (Agent.last_raw_trace_run agent))
   | Trace_fails_under_provider_response | Trace_fails_under_tool_effect
   | Trace_fails_under_allowing_hook | Trace_fails_under_blocking_hook -> ());
  match Agent.lifecycle_snapshot agent with
  | Some snapshot ->
    Alcotest.(check bool) "lifecycle is completed" true (snapshot.status = Agent.Completed)
  | None -> Alcotest.fail "lifecycle missing"
;;

(* Exercise the built-in tracer's real channel errors without closing the
   process stderr descriptor. Only execute and collect observations here:
   Alcotest reports assertions through the shared formatter too, so all
   assertions belong after this helper restores it, including on exceptions. *)
let with_private_fmt_channel f =
  Format.pp_print_flush Format.err_formatter ();
  let output = Format.pp_get_formatter_out_functions Format.err_formatter () in
  let channel = Unix.out_channel_of_descr (Unix.dup Unix.stderr) in
  let closed = ref false in
  let close_trace () =
    if not !closed then (
      closed := true;
      close_out channel)
  in
  Fun.protect
    ~finally:(fun () ->
      Format.pp_set_formatter_out_functions Format.err_formatter output;
      close_out_noerr channel;
      Format.pp_print_flush Format.err_formatter ())
    (fun () ->
      Format.pp_set_formatter_out_channel Format.err_formatter channel;
      f close_trace)
;;

type fmt_channel_fault =
  | Fmt_start_closed
  | Fmt_provider_finished_closed
  | Fmt_tool_finished_closed

let test_fmt_failure_keeps_durable_run fault () =
  with_execution_test_dir "agent_core-fmt-observation-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let provider_calls = ref 0 and tool_calls = ref 0 in
  let injected = ref false in
  let completions = ref [] and locator = ref None in
  let result, state, lifecycle = with_private_fmt_channel (fun close_trace ->
    let break_trace () = injected := true; close_trace () in
    let responses = ref
      [ Provider_mock.tool_use_response
          ~tool_name:"fmt_effect" ~tool_input:(`Assoc []) () []
      ; Provider_mock.text_response ~input_tokens:7 ~output_tokens:3 "durable answer" []
      ]
    in
    let next_response () =
      incr provider_calls;
      (match fault with
       | Fmt_provider_finished_closed -> break_trace ()
       | Fmt_start_closed | Fmt_tool_finished_closed -> ());
      match !responses with
      | response :: rest -> responses := rest; Ok response
      (* Keep reporting outside the failed formatter. A replay still fails
         the result and the exact provider-call assertion below. *)
      | [] ->
        Error (Llm_provider.Http_error.AcceptRejected
          { reason = "tracer failure repeated a provider request" })
    in
    let transport = Llm_provider.Llm_transport.custom
      { complete_sync = (fun _request ->
          { Llm_provider.Llm_transport.response = next_response (); latency_ms = Some 0 })
      ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _request -> next_response ())
      }
    in
    let tool = Tool.create ~name:"fmt_effect" ~description:"effect under a failed tracer"
        ~parameters:[] (fun _ ->
          incr tool_calls;
          (match fault with
           | Fmt_tool_finished_closed -> break_trace ()
           | Fmt_start_closed | Fmt_provider_finished_closed -> ());
          Ok { Types.content = "settled once"; content_blocks = None; _meta = None })
    in
    let agent = Agent.create ~media_store:(History.Memory_store.create ())
        ~net:(Eio.Stdenv.net env)
        ~config:{ (Types.default_config ~model:"test-model") with name = "fmt-observation" }
        ~tools:[tool]
        ~options:{ Agent.default_options with
          transport = Some transport
        ; provider_config = Some (Provider_mock.to_provider_config ())
        ; tracer = Tracing.fmt
        ; on_run_complete = Some (fun ok -> completions := ok :: !completions)
        } ()
    in
    let store = Agent.execution_store ~runtime ~dir
        ~on_scope_ready:(fun value -> locator := Some value; Ok ()) ()
    in
    (match fault with
     | Fmt_start_closed -> break_trace ()
     | Fmt_provider_finished_closed | Fmt_tool_finished_closed -> ());
    let result = Agent.run ~sw ~execution_store:store agent "settle the effect" in
    result, Agent.state agent, Agent.lifecycle_snapshot agent)
  in
  (match result with
   | Ok response ->
     Alcotest.(check string) "provider answer survives Fmt failure"
       "durable answer" (Types.text_of_response response)
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check bool) "the selected channel fault occurred" true !injected;
  Alcotest.(check int) "each provider turn executes once" 2 !provider_calls;
  Alcotest.(check int) "external effect executes once" 1 !tool_calls;
  Alcotest.(check (list bool)) "completion callback observes success once" [true] !completions;
  Alcotest.(check int) "both accepted provider turns retain usage" 2 state.usage.api_calls;
  Alcotest.(check int) "accepted input tokens survive" 7 state.usage.total_input_tokens;
  Alcotest.(check int) "accepted output tokens survive" 3 state.usage.total_output_tokens;
  (match lifecycle with
   | Some snapshot ->
     Alcotest.(check bool) "lifecycle completes" true (snapshot.status = Agent.Completed)
   | None -> Alcotest.fail "lifecycle missing after Fmt fault");
  let locator = match !locator with
    | Some locator -> locator
    | None -> Alcotest.fail "canonical locator missing after Fmt fault"
  in
  let projection = match Agent.open_execution_projection ~runtime ~dir locator with
    | Ok projection -> projection
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
  in
  let terminal = match Agent.read_execution_terminal projection with
    | Ok (Some terminal) -> terminal
    | Ok None -> Alcotest.fail "Fmt failure left the canonical run open"
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
  in
  check_terminal_disposition ~outcome:"succeeded" ~recovery:"retire" (Some terminal.disposition);
  Alcotest.(check int) "canonical journal settles the effect once" 1
    (List.length terminal.settled_tool_results);
  let latest = match Agent.Execution_projection.latest_checkpoint projection with
    | Ok (Some latest) -> latest
    | Ok None -> Alcotest.fail "canonical checkpoint missing after Fmt fault"
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error)
  in
  let checkpoint = match Checkpoint_snapshot.checkpoint latest.snapshot with
    | Ok checkpoint -> checkpoint
    | Error error -> Alcotest.fail (Checkpoint_snapshot.error_to_string error)
  in
  Alcotest.(check int) "canonical checkpoint retains both provider turns" 2
    checkpoint.usage.api_calls;
  let tool_results = List.concat_map (fun (message : Types.message) ->
      List.filter_map (function
        | Types.ToolResult {content; _} -> Some content
        | _ -> None) message.content) checkpoint.messages
  in
  Alcotest.(check (list string)) "canonical checkpoint retains one tool result"
    ["settled once"] tool_results
;;

exception Checkpoint_authority_refused

let test_durable_turn_bus_uses_canonical_facts
    ?(delivery_fault=false) ?(refuse_checkpoint=false) ~caller_checkpoint () =
  with_execution_test_dir "agent_core-turn-observation-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let bus = Event_bus.create () in
  let subscription = Event_bus.subscribe bus
      ~config:(Result.get_ok (Event_bus.subscription_config
        ~capacity:16 ~overflow:Event_bus.Drop_newest)) in
  let provider_calls = ref 0 and locator = ref None and during_dispatch = ref [] in
  let response =
    { (Provider_mock.text_response "done" []) with
      telemetry = Some {Types.default_inference_telemetry with
        provider_kind = Some Llm_provider.Provider_kind.OpenAI_compat} } in
  let next () =
    during_dispatch := Event_bus.drain subscription;
    incr provider_calls; Ok response in
  let transport = Llm_provider.Llm_transport.custom
    { complete_sync = (fun _ -> {Llm_provider.Llm_transport.response = next (); latency_ms = None})
    ; complete_stream = (fun ?on_telemetry:_ ~on_event:_ _ -> next ()) } in
  let checkpoint_sink = if caller_checkpoint then Some (fun (snapshot:Agent.checkpoint_snapshot) ->
    if refuse_checkpoint && snapshot.stage=After_assistant_collected
    then Error "assistant collection checkpoint refused" else Ok ()) else None in
  let agent = Agent.create ~media_store:(Agent_core.History.Memory_store.create ())
      ~net:(Eio.Stdenv.net env) ?checkpoint_sink
      ~config:{(Types.default_config ~model:"test-model") with name="canonical-turn-bus"}
      ~options:{Agent.default_options with transport=Some transport; event_bus=Some bus;
        provider_config=Some (Provider_mock.to_provider_config ())} () in
  let store = Agent.execution_store ~runtime ~dir
      ~on_scope_ready:(fun value -> locator := Some value; Ok ()) () in
  let outcome = if not delivery_fault then
      Agent.run ~sw ~execution_store:store agent "observe the provider turn"
    else
      let internal_runtime = match Internal_runtime.create ~sw
          ~domain_mgr:env#domain_mgr ~domain_count:1 with
        | Ok runtime -> runtime
        | Error error -> Alcotest.fail (Internal_runtime.create_error_to_string error) in
      match Internal_writer.run ~codec:(Internal_codec.of_runtime internal_runtime) ~dir
        (fun ~sw:_ writer ->
          let scope = match Internal_scope.start ~writer ~agent_name:"canonical-turn-bus" with
            | Ok scope -> scope | Error error -> Alcotest.fail (Internal_scope.error_to_string error) in
          locator := Some (match Agent.execution_locator_of_yojson
              (Internal_scope.scope_locator_to_yojson (Internal_scope.scope_locator scope)) with
            | Ok locator -> locator | Error detail -> Alcotest.fail detail);
          let first = ref true in
          let observer = Internal.Agent_bus_observer.create ~publish:(fun bus event ->
            Event_bus.publish bus event;
            match event.Event_bus.payload with
            | TurnReady _ when !first -> first := false; failwith "accepted ready without acknowledgement"
            | TurnStarted _ | TurnReady _ | TurnCompleted _ | InferenceTelemetry _
            | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
            | ToolCalled _ | ToolCompleted _
            | ElicitationCompleted _ | ToolApprovalCompleted _ | Custom _ -> ()) scope in
          observer.register ~run_id:(Internal_scope.scope_locator_run_id
            (Internal_scope.scope_locator scope)) ~event_bus:(Some bus);
          let result = Internal.Execution_context.with_bus_observer observer (fun () ->
            Internal.Execution_context.with_agent_scope scope (fun () ->
              Agent.run ~sw agent "observe the provider turn")) in
          (match Internal_scope.finish scope Internal.Execution_event.Succeeded with
           | Ok () -> () | Error error -> Alcotest.fail (Internal_scope.error_to_string error));
          result) with
      | Ok result -> result
      | Error error -> Alcotest.fail (Internal_writer.scope_failure_to_string error) in
  (match outcome with
   | Error _ when refuse_checkpoint -> ()
   | Ok _ when not refuse_checkpoint -> ()
   | Ok _ -> Alcotest.fail "required checkpoint refusal did not stop continuation"
   | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check int) "provider dispatch once" 1 !provider_calls;
  let deliveries = (!during_dispatch @ Event_bus.drain subscription) |> List.filter (fun (event:Event_bus.event) ->
    match event.payload with
    | TurnStarted _ | TurnReady _ | TurnCompleted _ | InferenceTelemetry _ -> true
    | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
    | ToolCalled _ | ToolCompleted _
    | ElicitationCompleted _ | ToolApprovalCompleted _ | Custom _ -> false) in
  Alcotest.(check int) "only unacknowledged source delivery repeats"
    ((if refuse_checkpoint then 3 else 4) + if delivery_fault then 1 else 0) (List.length deliveries);
  let observations = List.fold_left (fun events (event:Event_bus.event) ->
    if List.exists (fun (seen:Event_bus.event) -> seen.meta.event_id=event.meta.event_id) events
    then events else events @ [event]) [] deliveries in
  Alcotest.(check bool) "ready observation precedes provider dispatch" true
    (List.exists (fun (event:Event_bus.event) -> match event.payload with
      | TurnReady {tool_names=[];turn=0;agent_name="canonical-turn-bus"} -> true
      | _ -> false) !during_dispatch);
  let projection = match Agent.open_execution_projection ~runtime ~dir (Option.get !locator) with
    | Ok projection -> projection
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let page = match Agent.Execution_projection.read_page projection
      ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
    | Ok page -> page
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  List.iter (fun (observation:Event_bus.event) ->
    let source = List.find_opt (fun (source:Agent.Execution_projection.event) ->
      String.equal observation.meta.event_id
        (Agent.Execution_projection.Event_id.to_string source.event_id)) page.events in
    match source with
    | None -> Alcotest.fail "durable turn observation has no committed source event"
    | Some source ->
      Alcotest.(check (option int)) "turn observation keeps committed sequence"
        (Some source.seq) observation.meta.seq;
      Alcotest.(check string) "turn observation keeps committed run"
        (Agent.Execution_projection.Run_id.to_string source.run_id) observation.meta.run_id;
      Alcotest.(check string) "turn observation keeps committed correlation"
        (Agent.Execution_projection.Correlation_id.to_string source.correlation_id)
        observation.meta.correlation_id;
      Alcotest.(check (option string)) "turn observation keeps committed parent"
        (Option.map Agent.Execution_projection.Event_id.to_string source.parent_event_id)
        observation.meta.parent_event_id;
      Alcotest.(check bool) "payload derives from its exact committed boundary" true
        (match observation.payload, source.payload with
         | TurnStarted _, Node_opened {kind=Agent_turn {ordinal=0};_} -> true
         | TurnReady {tool_names;_}, Node_updated {update=Turn_ready names;_} -> tool_names=names
         | TurnCompleted _, Node_closed {terminal=Succeeded;_} -> true
         | InferenceTelemetry {model;prompt_ms;decode_ms;decode_tok_s;_},
             Node_updated {update=Provider_response_snapshot response;_} ->
           model=response.model && prompt_ms=None && decode_ms=None && decode_tok_s=None
         | _ -> false)) observations;
  let read projection after limit = match Agent.Execution_projection.read_bus_observations projection
      ~after ~through:page.high_watermark ~limit () with
    | Ok page -> page | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let rec catch_up after acc =
    let next = read projection after 1 in
    let acc = List.rev_append next.observations acc in
    if next.has_more then catch_up next.next_cursor acc else List.rev acc in
  let replay = catch_up (Agent.Execution_projection.beginning_cursor projection) [] in
  Alcotest.(check bool) "cursor catch-up matches deduplicated live observations" true
    (List.map (fun (o:Agent.Execution_projection.bus_observation)->o.event) replay=observations);
  let first = List.hd replay in
  let reopened = match Agent.open_execution_projection ~runtime ~dir (Option.get !locator) with
    | Ok projection -> projection
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let retry = read reopened first.through 1024 in
  Alcotest.(check bool) "reopened acknowledgement skips only accepted observation" true
    (List.map (fun (o:Agent.Execution_projection.bus_observation)->o.event) retry.observations
     = List.tl observations);
  Alcotest.(check int) "acknowledged catch-up has no repeat" 0
    (List.length (read reopened retry.next_cursor 1024).observations)
;;

let test_nested_execution_stores_use_their_own_bus_observers () =
  with_execution_test_dir "agent_core-independent-observers-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let root_bus = Event_bus.create () and child_bus = Event_bus.create () in
  let subscribe bus = Event_bus.subscribe bus
      ~config:(Result.get_ok (Event_bus.subscription_config ~capacity:16 ~overflow:Drop_newest)) in
  let root_subscription = subscribe root_bus and child_subscription = subscribe child_bus in
  let root_locator = ref None and child_locator = ref None in
  let root_calls = ref 0 and child_calls = ref 0 in
  let child_dir = Eio.Path.(dir / "independent-child") in
  Eio.Path.mkdirs ~exists_ok:false ~perm:0o700 child_dir;
  let child_store = Agent.execution_store ~runtime ~dir:child_dir
      ~on_scope_ready:(fun value -> child_locator:=Some value; Ok ()) () in
  let make_agent name bus calls hooks =
    let response = {(Provider_mock.text_response "done" []) with
      telemetry=Some {Types.default_inference_telemetry with
        provider_kind=Some Llm_provider.Provider_kind.OpenAI_compat}} in
    let next () = incr calls; Ok response in
    let transport = Llm_provider.Llm_transport.custom
      { complete_sync=(fun _ -> {Llm_provider.Llm_transport.response=next ();latency_ms=None})
      ; complete_stream=(fun ?on_telemetry:_ ~on_event:_ _ -> next ()) } in
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:env#net
      ~config:{(Types.default_config ~model:"test-model") with name}
      ~options:{Agent.default_options with event_bus=Some bus;transport=Some transport;hooks;
        provider_config=Some (Provider_mock.to_provider_config ())} () in
  let child = make_agent "independent-child" child_bus child_calls Hooks.empty in
  let hooks = {Hooks.empty with after_turn=Some (fun _ ->
    Alcotest.(check bool) "hook child has no shared-journal factory" true
      (Option.is_none (Internal.Execution_context.child_scope_factory ()));
    match Agent.run ~sw ~execution_store:child_store child "child" with
    | Ok _ -> Hooks.Continue
    | Error error -> Alcotest.fail (Error.to_string error))} in
  let root = make_agent "independent-root" root_bus root_calls hooks in
  let root_store = Agent.execution_store ~runtime ~dir
      ~on_scope_ready:(fun value -> root_locator:=Some value; Ok ()) () in
  (match Agent.run ~sw ~execution_store:root_store root "root" with
   | Ok _ -> () | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check int) "parent provider once" 1 !root_calls;
  Alcotest.(check int) "separate child provider once" 1 !child_calls;
  let turn_observations events = List.filter (fun event -> match event.Event_bus.payload with
    | TurnStarted _ | TurnReady _ | TurnCompleted _ | InferenceTelemetry _ -> true
    | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
    | ToolCalled _ | ToolCompleted _
    | ElicitationCompleted _ | ToolApprovalCompleted _ | Custom _ -> false) events in
  List.iter (fun (dir, locator, subscription) ->
    let projection = match Agent.open_execution_projection ~runtime ~dir (Option.get !locator) with
      | Ok projection -> projection
      | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
    let page = match Agent.Execution_projection.read_bus_observations projection
        ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
      | Ok page -> page | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
    let source = List.map (fun (o:Agent.Execution_projection.bus_observation)->o.event) page.observations in
    Alcotest.(check int) "each journal retains its four turn observations" 4 (List.length source);
    let delivered = turn_observations (Event_bus.drain subscription) in
    Alcotest.(check int) "separate journal has its own live cursor" 4 (List.length delivered);
    Alcotest.(check bool) "each audience observes only its exact journal source" true (delivered=source))
    [dir,root_locator,root_subscription; child_dir,child_locator,child_subscription]
;;

let test_durable_tool_bus_uses_canonical_facts
    ?(delivery_fault=false) ?(tracer=Tracing.null) ?checkpoint_failure () =
  with_execution_test_dir "agent_core-tool-observation-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let bus=Event_bus.create () in
  let config=match Event_bus.subscription_config ~capacity:16 ~overflow:Event_bus.Drop_newest with
    | Ok config -> config | Error _ -> Alcotest.fail "invalid fixture subscription" in
  let sub=Event_bus.subscribe ~config ~filter:Event_bus.filter_tools_only bus in
  let during=ref [] and tool_calls=ref 0 and locator=ref None in
  let tool=Tool.create ~name:"canonical_tool" ~description:"observe exact commit identity"
      ~parameters:[] (fun _ ->
        during:=Event_bus.drain sub;incr tool_calls;
        Ok {Types.content="settled";content_blocks=None;_meta=None}) in
  let responses=ref
    [Provider_mock.tool_use_response ~tool_name:"canonical_tool" ~tool_input:(`Assoc []) () [];
     Provider_mock.text_response "done" []] in
  let next ()=match !responses with
    | response::rest -> responses:=rest;Ok response
    | [] -> Alcotest.fail "unexpected provider retry" in
  let transport=Llm_provider.Llm_transport.custom
    {complete_sync=(fun _ -> {Llm_provider.Llm_transport.response=next ();latency_ms=None});
     complete_stream=(fun ?on_telemetry:_ ~on_event:_ _ -> next ())} in
  let checkpoint_exception = ref None in
  let checkpoint_sink=Option.map (fun fail (snapshot:Agent.checkpoint_snapshot) ->
    match snapshot.stage with
    | Agent.After_tool_results_appended ->
      let locator=match !locator with Some locator->locator
        | None->Alcotest.fail "checkpoint observer has no canonical locator" in
      let projection=match Agent.open_execution_projection ~runtime ~dir locator with
        | Ok projection->projection
        | Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
      let settled=match Agent.Execution_projection.settled_tool_invocations projection with
        | Ok settled->settled
        | Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
      Alcotest.(check int) "effect committed before checkpoint observer failure" 1 (List.length settled);
      (match fail () with
       | result -> result
       | exception exn ->
         let backtrace = Printexc.get_raw_backtrace () in
         checkpoint_exception := Some exn;
         Printexc.raise_with_backtrace exn backtrace)
    | Agent.After_assistant_collected | Agent.After_context_injection
    | Agent.After_input_wait_changed | Agent.After_rejected_response_dropped -> Ok ()) checkpoint_failure in
  let agent=Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env) ~tools:[tool] ?checkpoint_sink
      ~config:{(Types.default_config ~model:"test-model") with name="canonical-bus"}
      ~options:{Agent.default_options with transport=Some transport;event_bus=Some bus;tracer;
        provider_config=Some (Provider_mock.to_provider_config ())} () in
  let store=Agent.execution_store ~runtime ~dir
      ~on_scope_ready:(fun value ->locator:=Some value;Ok ()) () in
  let run () =
    if not delivery_fault then Agent.run ~sw ~execution_store:store agent "observe the effect"
    else
      let internal_runtime=match Internal_runtime.create ~sw
          ~domain_mgr:(Eio.Stdenv.domain_mgr env) ~domain_count:1 with
        | Ok runtime->runtime |Error error->Alcotest.fail (Internal_runtime.create_error_to_string error) in
      match Internal_writer.run ~codec:(Internal_codec.of_runtime internal_runtime) ~dir
        (fun ~sw:_ writer ->
          let scope=match Internal_scope.start ~writer ~agent_name:"canonical-bus" with
            | Ok scope->scope |Error error->Alcotest.fail (Internal_scope.error_to_string error) in
          locator:=Some (match Agent.execution_locator_of_yojson
              (Internal_scope.scope_locator_to_yojson (Internal_scope.scope_locator scope)) with
            | Ok locator->locator |Error detail->Alcotest.fail detail);
          let first=ref true in
          let observer=Internal.Agent_bus_observer.create ~publish:(fun bus event ->
            Event_bus.publish bus event;
            match event.Event_bus.payload with
            | ToolCalled _ when !first ->
              first:=false;raise (Failure "accepted delivery without acknowledgement")
            | ToolCalled _ | ToolCompleted _
            | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
            | TurnStarted _ | TurnReady _ | TurnCompleted _ | InferenceTelemetry _
            | ElicitationCompleted _
            | ToolApprovalCompleted _ | Custom _ -> ()) scope in
          observer.register ~run_id:(Internal_scope.scope_locator_run_id (Internal_scope.scope_locator scope))
            ~event_bus:(Some bus);
          let result=Internal.Execution_context.with_bus_observer observer (fun () ->
            Internal.Execution_context.with_agent_scope scope (fun () -> Agent.run ~sw agent "observe the effect")) in
          (match Internal_scope.finish scope Internal.Execution_event.Succeeded with
           | Ok ()->() |Error error->Alcotest.fail (Internal_scope.error_to_string error));
          result) with
      | Ok result->result |Error error->Alcotest.fail (Internal_writer.scope_failure_to_string error) in
  let observed_checkpoint_exception = ref None in
  let outcome=try run () with
    | Checkpoint_authority_refused as exn ->
      observed_checkpoint_exception := Some exn;
      Error (Error.Internal "required checkpoint authority raised") in
  (match !checkpoint_exception with
   | None -> ()
   | Some expected ->
     Alcotest.(check bool) "the original checkpoint exception reaches the caller" true
       (match !observed_checkpoint_exception with
        | Some actual -> actual == expected
        | None -> false));
  match checkpoint_failure with
  | Some _ ->
    Alcotest.(check bool) "required checkpoint authority refusal rejects continuation" true
      (match outcome with Error _->true |Ok _->false);
    Alcotest.(check int) "required checkpoint refusal never repeats committed effect" 1 !tool_calls;
    Alcotest.(check int) "required checkpoint refusal prevents next provider call" 1 (List.length !responses);
    let locator=match !locator with Some locator->locator |None->Alcotest.fail "missing locator" in
    let projection=match Agent.open_execution_projection ~runtime ~dir locator with
      | Ok projection->projection |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
    Alcotest.(check bool) "caller-owned checkpoints are not dual-written into journal" true
      (match Agent.Execution_projection.latest_checkpoint projection with
       | Ok None->true |Ok (Some _) |Error _->false)
  | None ->
  (match outcome with Ok _ -> () | Error error -> Alcotest.fail (Error.to_string error));
  Alcotest.(check int) "tool effect once" 1 !tool_calls;
  Alcotest.(check int) "called observation arrives before effect" 1 (List.length !during);
  let deliveries= !during @ Event_bus.drain sub in
  Alcotest.(check int) "partial delivery retries only the unacknowledged occurrence"
    (if delivery_fault then 3 else 2) (List.length deliveries);
  let observations=List.fold_left (fun acc (event:Event_bus.event) ->
    if List.exists (fun (existing:Event_bus.event)->existing.meta.event_id=event.meta.event_id) acc
    then acc else acc@[event]) [] deliveries in
  Alcotest.(check int) "one canonical called and completed identity" 2 (List.length observations);
  let locator=match !locator with Some locator->locator |None->Alcotest.fail "missing locator" in
  let projection=match Agent.open_execution_projection ~runtime ~dir locator with
    | Ok projection->projection |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let page=match Agent.Execution_projection.read_page projection
      ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
    | Ok page->page |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let fact is_called=List.find (fun (event:Agent.Execution_projection.event)->
      match event.payload with
      | Node_opened {kind=Tool_attempt;_}->is_called
      | Node_updated {update=Tool_result _;_}->not is_called
      | Node_opened _ | Node_updated _ | Node_closed _->false) page.events in
  List.iter (fun (observation:Event_bus.event)->
    let is_called=match observation.payload with
      | ToolCalled _->true |ToolCompleted _->false
      | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
      | TurnStarted _ | TurnReady _ | TurnCompleted _
      | ElicitationCompleted _ | ToolApprovalCompleted _ | InferenceTelemetry _ | Custom _ ->
        Alcotest.fail "non-tool observation escaped filter" in
    let source=fact is_called in
    Alcotest.(check (option int)) "bus occurrence uses canonical sequence" (Some source.seq) observation.meta.seq;
    Alcotest.(check string) "bus occurrence uses canonical event id"
      (Agent.Execution_projection.Event_id.to_string source.event_id) observation.meta.event_id;
    Alcotest.(check string) "bus occurrence uses canonical run id"
      (Agent.Execution_projection.Run_id.to_string source.run_id) observation.meta.run_id;
    Alcotest.(check string) "bus occurrence uses canonical correlation id"
      (Agent.Execution_projection.Correlation_id.to_string source.correlation_id) observation.meta.correlation_id;
    Alcotest.(check (option string)) "canonical parent event is preserved"
      (Option.map Agent.Execution_projection.Event_id.to_string source.parent_event_id) observation.meta.parent_event_id;
    Alcotest.(check (option string)) "no synthetic lifecycle causation replaces source facts" None observation.meta.caused_by)
    observations;
  let checkpoint_facts=List.filter_map (fun (event:Agent.Execution_projection.event)->
    match event.payload with
    | Node_updated {update=Checkpoint_snapshot snapshot;_}->Some (event,snapshot)
    | Node_opened _ | Node_updated _ | Node_closed _->None) page.events in
  Alcotest.(check bool) "journal checkpoints exist without a caller sink" true
    (List.exists (fun (_,snapshot)->Checkpoint_snapshot.stage snapshot=After_tool_results_appended) checkpoint_facts);
  let latest=match Agent.Execution_projection.latest_checkpoint projection with
    | Ok (Some latest)->latest |Ok None->Alcotest.fail "latest canonical checkpoint absent"
    | Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  Alcotest.(check bool) "latest checkpoint cites exact committed event and cursor" true
    (List.exists (fun ((event:Agent.Execution_projection.event),snapshot)->
      Agent.Execution_projection.Event_id.equal event.event_id latest.event_id &&
      Agent.Execution_projection.cursor_seq latest.through=event.seq &&
      Checkpoint_snapshot.equal snapshot latest.snapshot) checkpoint_facts);
  let restore ()=match Checkpoint_snapshot.checkpoint latest.snapshot with
    | Ok checkpoint->checkpoint |Error error->Alcotest.fail (Checkpoint_snapshot.error_to_string error) in
  let first_copy=restore () in
  Context.set first_copy.context "reader-mutation" (`Bool true);
  Alcotest.(check bool) "each checkpoint reader receives an independent context" true
    (Context.get (restore ()).context "reader-mutation"=None);
  let reopened=match Agent.open_execution_projection ~runtime ~dir locator with
    | Ok projection->projection |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  Alcotest.(check bool) "reopened reader retains checkpoint identity and cursor" true
    (match Agent.Execution_projection.latest_checkpoint reopened with
     | Ok (Some restored)->Checkpoint_snapshot.equal restored.snapshot latest.snapshot &&
       Agent.Execution_projection.Event_id.equal restored.event_id latest.event_id &&
       restored.through=latest.through
     | Ok None | Error _ ->false);
  let read_tools projection after limit = match Agent.Execution_projection.read_tool_observations projection
      ~after ~through:page.high_watermark ~limit () with
    | Ok page->page |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let empty_pages=ref 0 in
  let rec catch_up after acc =
    let next=read_tools projection after 1 in
    if next.observations=[] then incr empty_pages;
    let acc=List.rev_append next.observations acc in
    if next.has_more then catch_up next.next_cursor acc else List.rev acc in
  let catch_up=catch_up (Agent.Execution_projection.beginning_cursor projection) [] in
  Alcotest.(check bool) "filtered empty pages still advance source cursor" true (!empty_pages>0);
  Alcotest.(check bool) "public cursor catch-up matches live canonical observations" true
    (List.map (fun (o:Agent.Execution_projection.tool_observation)->o.event) catch_up=observations);
  match catch_up with
  | [first;second] ->
    (* The receiver accepted the first occurrence and failed before accepting
       the second. Persisted source acknowledgement must not skip the second. *)
    let acknowledgement=first.Agent.Execution_projection.through in
    let reopened=match Agent.open_execution_projection ~runtime ~dir locator with
      | Ok projection->projection |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
    let settled=match Agent.Execution_projection.settled_tool_invocations reopened with
      | Ok records->records
      | Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
    Alcotest.(check bool) "reconstructed settlement retains live canonical occurrence" true
      (match settled,second.event.payload with
       | [record],ToolCompleted {invocation;_}->
         (match Tool_contract.Invocation.occurrence record.invocation,
                Tool_contract.Invocation.occurrence invocation with
          | Some restored,Some live->Tool_contract.Occurrence.equal restored live
          | None,_ | _,None->false)
       | _->false);
    let retry=read_tools reopened acknowledgement 1024 in
    Alcotest.(check bool) "reopened cursor retries the identical undelivered event" true
      (match retry.observations with [observation]->observation.event=second.event
       | [] | _::_::_ ->false);
    let drained=read_tools reopened retry.next_cursor 1024 in
    Alcotest.(check int) "acknowledged catch-up has no repeat" 0 (List.length drained.observations)
  | [] | [_] | _::_::_::_ ->Alcotest.fail "expected two canonical tool observations"
;;

type nested_tool_audience = Shared_tool_bus | Distinct_tool_bus | No_child_tool_bus

let test_nested_tool_observation_audiences audience ~concurrent () =
  with_execution_test_dir "agent_core-tool-audiences-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let root_bus=Event_bus.create () and child_bus=Event_bus.create () in
  let subscribe bus=let config=match Event_bus.subscription_config ~capacity:32 ~overflow:Event_bus.Drop_newest with
    | Ok config->config |Error _->Alcotest.fail "invalid audience fixture" in
    Event_bus.subscribe ~config ~filter:Event_bus.filter_tools_only bus in
  let root_sub=subscribe root_bus and child_sub=subscribe child_bus in
  let subscribe_all bus = Event_bus.subscribe bus
      ~config:(Result.get_ok (Event_bus.subscription_config ~capacity:128 ~overflow:Drop_newest)) in
  let root_all = subscribe_all root_bus and child_all = subscribe_all child_bus in
  let child_target=match audience with Shared_tool_bus->Some root_bus
    | Distinct_tool_bus->Some child_bus |No_child_tool_bus->None in
  let parent_calls=ref 0 and child_calls=ref 0 in
  let both_started,release_both=Eio.Promise.create () in
  let local_agent name bus tools responses =
    let responses=ref responses in
    let next ()=match !responses with response::rest->responses:=rest;Ok response
      | []->Alcotest.fail "nested provider retried completed work" in
    let transport=Llm_provider.Llm_transport.custom
      {complete_sync=(fun _->{Llm_provider.Llm_transport.response=next ();latency_ms=None});
       complete_stream=(fun ?on_telemetry:_ ~on_event:_ _->next ())} in
    Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env) ~tools
      ~config:{(Types.default_config ~model:"test-model") with name}
      ~options:{Agent.default_options with transport=Some transport;event_bus=bus;
        provider_config=Some (Provider_mock.to_provider_config ())} () in
  let parent_tool=Tool.create
      ~descriptor:(Tool.ordinary_descriptor (if concurrent then Concurrent else Serial))
      ~name:"same_tool" ~description:"recursively invoke child with its own audience" ~parameters:[]
      (fun _ ->
        incr parent_calls;
        let child_tool=Tool.create ~name:"same_tool" ~description:"child effect" ~parameters:[]
            (fun _ ->
              incr child_calls;
              if concurrent then (
                if !child_calls=2 then Eio.Promise.resolve release_both ();
                Eio.Promise.await both_started);
              Ok {Types.content="child settled";content_blocks=None;_meta=None}) in
        (* Provider tool-use IDs, names and schedules deliberately overlap
           across recursive Agent runs. Only canonical run/node authority joins. *)
        let child=local_agent "child-audience" child_target [child_tool]
            [durable_tool_response ["same-provider-id","same_tool",`Assoc []];
             Provider_mock.text_response "child done" []] in
        match Agent.run ~sw child "child" with
        | Ok _->Ok {Types.content="parent settled";content_blocks=None;_meta=None}
        | Error error->Alcotest.fail (Error.to_string error)) in
  let roots=if concurrent then ["same-provider-id";"second-parent-id"] else ["same-provider-id"] in
  let root=local_agent "root-audience" (Some root_bus) [parent_tool]
      [durable_tool_response (List.map (fun id->id,"same_tool",`Assoc []) roots);
       Provider_mock.text_response "root done" []] in
  let locator=ref None in
  let store=Agent.execution_store ~runtime ~dir
      ~on_scope_ready:(fun value->locator:=Some value;Ok ()) () in
  (match Agent.run ~sw ~execution_store:store root "root" with
   | Ok _->() |Error error->Alcotest.fail (Error.to_string error));
  let count=List.length roots in
  Alcotest.(check int) "each parent effect runs once" count !parent_calls;
  Alcotest.(check int) "each recursive child effect runs once" count !child_calls;
  let root_events=Event_bus.drain root_sub and child_events=Event_bus.drain child_sub in
  let agent_name (event:Event_bus.event)=match event.payload with
    | ToolCalled {agent_name;_} | ToolCompleted {agent_name;_}->agent_name
    | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
    | TurnStarted _ | TurnReady _ | TurnCompleted _
    | ElicitationCompleted _ | ToolApprovalCompleted _ | InferenceTelemetry _ | Custom _ ->
      Alcotest.fail "non-tool event escaped audience filter" in
  let expected_root=match audience with Shared_tool_bus->4*count
    | Distinct_tool_bus | No_child_tool_bus->2*count in
  let expected_child=match audience with Distinct_tool_bus->2*count
    | Shared_tool_bus | No_child_tool_bus->0 in
  Alcotest.(check int) "root bus keeps explicit audience" expected_root (List.length root_events);
  Alcotest.(check int) "child bus keeps explicit audience" expected_child (List.length child_events);
  (match audience with
   | Shared_tool_bus->()
   | Distinct_tool_bus | No_child_tool_bus->
     Alcotest.(check bool) "child observations never leak to root audience" true
       (List.for_all (fun event->agent_name event="root-audience") root_events));
  let ordered events =
    let rec loop previous = function
      | []->true
      | (event:Event_bus.event)::rest->match event.meta.seq with
        | Some seq when seq>previous->loop seq rest
        | None | Some _->false in loop 0 events in
  Alcotest.(check bool) "shared audience preserves global canonical order" true (ordered root_events);
  Alcotest.(check bool) "distinct audience preserves canonical order" true (ordered child_events);
  let locator=match !locator with Some locator->locator |None->Alcotest.fail "nested locator missing" in
  let projection=match Agent.open_execution_projection ~runtime ~dir locator with
    | Ok projection->projection |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let page=match Agent.Execution_projection.read_tool_observations projection
      ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
    | Ok page->page |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  Alcotest.(check int) "canonical source retains every child regardless of audience" (4*count)
    (List.length page.observations);
  let delivered=root_events@child_events in
  List.iter (fun (event:Event_bus.event)->
    Alcotest.(check bool) "audience event is the exact committed source observation" true
      (List.exists (fun (source:Agent.Execution_projection.tool_observation)->source.event=event) page.observations)) delivered;
  let canonical event = match event.Event_bus.payload with
    | TurnStarted _ | TurnReady _ | TurnCompleted _ | InferenceTelemetry _ | ToolCalled _ | ToolCompleted _ -> true
    | AgentStarted _ | AgentCompleted _ | AgentYielded _ | AgentInputRequired _ | AgentFailed _ | AgentCancelled _
    | ElicitationCompleted _ | ToolApprovalCompleted _ | Custom _ -> false in
  let name event = match event.Event_bus.payload with
    | TurnStarted {agent_name;_} | TurnReady {agent_name;_} | TurnCompleted {agent_name;_}
    | InferenceTelemetry {agent_name;_} | ToolCalled {agent_name;_} | ToolCompleted {agent_name;_} -> agent_name
    | _ -> Alcotest.fail "expected canonical bus projection" in
  let all = match Agent.Execution_projection.read_bus_observations projection
      ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
    | Ok page -> List.map (fun (source:Agent.Execution_projection.bus_observation) -> source.event) page.observations
    | Error error -> Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  let root_all = List.filter canonical (Event_bus.drain root_all)
  and child_all = List.filter canonical (Event_bus.drain child_all) in
  let expected_root = match audience with
    | Shared_tool_bus -> all
    | Distinct_tool_bus | No_child_tool_bus -> List.filter (fun event -> name event="root-audience") all in
  let expected_child = match audience with
    | Distinct_tool_bus -> List.filter (fun event -> name event="child-audience") all
    | Shared_tool_bus | No_child_tool_bus -> [] in
  Alcotest.(check bool) "turn and tool observations share ordered root audience" true
    (root_all=expected_root && ordered root_all);
  Alcotest.(check bool) "turn and tool observations preserve explicit child audience" true
    (child_all=expected_child && ordered child_all)
;;

let test_unattempted_tool_has_no_bus_execution_observation () =
  with_execution_test_dir "agent_core-tool-blocked-observation-"
  @@ fun ~env ~sw ~runtime ~dir ->
  let bus=Event_bus.create () in
  let subscription=Event_bus.subscribe ~filter:Event_bus.filter_tools_only
      ~config:(Result.get_ok (Event_bus.subscription_config ~capacity:16 ~overflow:Drop_newest)) bus in
  let effects=ref 0 and locator=ref None in
  let tool=Tool.create ~name:"blocked_tool" ~description:"must not run" ~parameters:[]
      (fun _->incr effects;Ok {Types.content="wrong";content_blocks=None;_meta=None}) in
  let responses=ref [durable_tool_response ["blocked","blocked_tool",`Assoc []];Provider_mock.text_response "blocked" []] in
  let next ()=match !responses with response::rest->responses:=rest;Ok response
    | []->Alcotest.fail "blocked provider fixture exhausted" in
  let transport=Llm_provider.Llm_transport.custom
    {complete_sync=(fun _->{Llm_provider.Llm_transport.response=next ();latency_ms=None});
     complete_stream=(fun ?on_telemetry:_ ~on_event:_ _->next ())} in
  let agent=Agent.create ~media_store:(Agent_core.History.Memory_store.create ()) ~net:(Eio.Stdenv.net env) ~tools:[tool]
      ~config:{(Types.default_config ~model:"test-model") with name="blocked-observation"}
      ~options:{Agent.default_options with transport=Some transport;event_bus=Some bus;
        provider_config=Some (Provider_mock.to_provider_config ());
        hooks={Hooks.empty with pre_tool_use=Some (fun _->Block "not admitted")}} () in
  let store=Agent.execution_store ~runtime ~dir ~on_scope_ready:(fun value->locator:=Some value;Ok ()) () in
  (match Agent.run ~sw ~execution_store:store agent "blocked" with
   | Ok _->() |Error error->Alcotest.fail (Error.to_string error));
  Alcotest.(check int) "blocked effect is never invoked" 0 !effects;
  Alcotest.(check int) "blocked effect invents no execution bus event" 0 (List.length (Event_bus.drain subscription));
  let projection=match Agent.open_execution_projection ~runtime ~dir (Option.get !locator) with
    | Ok projection->projection |Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error) in
  match Agent.Execution_projection.read_tool_observations projection
      ~after:(Agent.Execution_projection.beginning_cursor projection) ~limit:1024 () with
  | Ok page->Alcotest.(check int) "public reader invents no unattempted execution" 0 (List.length page.observations)
  | Error error->Alcotest.fail (Agent.Execution_projection.error_to_string error)
;;

let suites =
  [ ( "traces and observers"
    , [ Alcotest.test_case
            "trace failure preserves committed execution success"
            `Quick
            (test_trace_finalization_preserves_committed_success Diagnostic_ok)
      ; Alcotest.test_case
            "throwing trace diagnostic preserves committed success"
            `Quick
            (test_trace_finalization_preserves_committed_success Diagnostic_failed)
      ; Alcotest.test_case
            "reserved trace diagnostic finalizes committed lifecycle"
            `Quick
            (test_trace_finalization_preserves_committed_success Diagnostic_reserved)
      ; Alcotest.test_case
            "completion callback diagnostic preserves committed success"
            `Quick
            (test_trace_finalization_preserves_committed_success Callback_diagnostic_failed)
      ; Alcotest.test_case
            "trace start failure still dispatches and commits the tool once"
            `Quick
            (test_trace_write_failure_keeps_execution Trace_fails_before_dispatch)
      ; Alcotest.test_case
            "trace write failure keeps an accepted provider response"
            `Quick
            (test_trace_write_failure_keeps_execution Trace_fails_under_provider_response)
      ; Alcotest.test_case
            "trace write failure keeps a completed tool result"
            `Quick
            (test_trace_write_failure_keeps_execution Trace_fails_under_tool_effect)
      ; Alcotest.test_case
            "trace write failure keeps an allowing hook decision"
            `Quick
            (test_trace_write_failure_keeps_execution Trace_fails_under_allowing_hook)
      ; Alcotest.test_case
            "trace write failure keeps a blocking hook decision"
            `Quick
            (test_trace_write_failure_keeps_execution Trace_fails_under_blocking_hook)
      ; Alcotest.test_case
            "Fmt start failure preserves the durable run"
            `Quick
            (test_fmt_failure_keeps_durable_run Fmt_start_closed)
      ; Alcotest.test_case
            "Fmt provider finish failure preserves the durable run"
            `Quick
            (test_fmt_failure_keeps_durable_run Fmt_provider_finished_closed)
      ; Alcotest.test_case
            "Fmt tool finish failure preserves the durable run"
            `Quick
            (test_fmt_failure_keeps_durable_run Fmt_tool_finished_closed)
      ; Alcotest.test_case "durable turn observations keep committed identity" `Quick
            (test_durable_turn_bus_uses_canonical_facts ~caller_checkpoint:false)
      ; Alcotest.test_case "caller-owned checkpoint preserves canonical turn observations" `Quick
            (test_durable_turn_bus_uses_canonical_facts ~caller_checkpoint:true)
      ; Alcotest.test_case "turn publication failure retries source without provider redispatch" `Quick
            (test_durable_turn_bus_uses_canonical_facts ~delivery_fault:true ~caller_checkpoint:false)
      ; Alcotest.test_case "checkpoint refusal does not publish assistant collection" `Quick
            (test_durable_turn_bus_uses_canonical_facts ~refuse_checkpoint:true ~caller_checkpoint:true)
      ; Alcotest.test_case "nested independent stores own separate live observers" `Quick
            test_nested_execution_stores_use_their_own_bus_observers
      ; Alcotest.test_case
            "durable tool bus uses canonical committed facts"
            `Quick
            (test_durable_tool_bus_uses_canonical_facts ~delivery_fault:false)
      ; Alcotest.test_case "required checkpoint sink Error refuses continuation" `Quick
            (test_durable_tool_bus_uses_canonical_facts
              ~checkpoint_failure:(fun () -> Error "checkpoint delivery refused"))
      ; Alcotest.test_case "required checkpoint sink exception refuses continuation" `Quick
            (test_durable_tool_bus_uses_canonical_facts
              ~checkpoint_failure:(fun () -> raise Checkpoint_authority_refused))
      ; Alcotest.test_case "tracer failure preserves checkpoint authority refusal" `Quick
            (test_durable_tool_bus_uses_canonical_facts
              ~tracer:failing_scope_observer
              ~checkpoint_failure:(fun () -> raise Checkpoint_authority_refused))
      ; Alcotest.test_case
            "durable tool partial delivery retains source cursor"
            `Quick
            (test_durable_tool_bus_uses_canonical_facts ~delivery_fault:true)
      ; Alcotest.test_case "nested tool observations use shared audience" `Quick
            (test_nested_tool_observation_audiences Shared_tool_bus ~concurrent:false)
      ; Alcotest.test_case "nested tool observations use distinct audiences" `Quick
            (test_nested_tool_observation_audiences Distinct_tool_bus ~concurrent:false)
      ; Alcotest.test_case "nested tool observations preserve absent audience" `Quick
            (test_nested_tool_observation_audiences No_child_tool_bus ~concurrent:false)
      ; Alcotest.test_case "concurrent recursive tool observations keep journal order" `Quick
            (test_nested_tool_observation_audiences Shared_tool_bus ~concurrent:true)
      ; Alcotest.test_case "unattempted tools have no bus execution observation" `Quick
            test_unattempted_tool_has_no_bus_execution_observation
      ] )
  ]
