open Alcotest
open Masc
open Test_keeper_official_client_host_fixture

module Host = Keeper_official_client_host
module Finish = Keeper_official_client_finish

let break_trace_path path =
  Sys.remove path;
  Unix.mkdir path 0o700
;;

let test_raw_start_failure_does_not_block_tool () =
  with_active_raw_trace (fun ~path ~active ->
    let executions = ref 0 in
    let tool, terminal_error =
      one_dynamic_tool ~active (fun _input ->
        incr executions;
        Ok { Agent_core.Types.content = "effect-complete"; content_blocks = None; _meta = None })
    in
    break_trace_path path;
    let result = tool.call ~call_id:"call-start-failure" (`Assoc []) in
    check int "effect executed once" 1 !executions;
    check bool "authoritative success preserved" true result.success;
    check string "authoritative content preserved" "effect-complete" result.content;
    check (option string) "trace failure is not terminal" None !terminal_error)
;;

let test_raw_observation_preserves_reserved_exceptions () =
  let raises_out_of_memory =
    try
      ignore
        (Host.observe_raw_trace
           ~keeper_name:"keeper-raw-authority"
           ~stage:Host.Run_start
           (fun () -> raise Out_of_memory));
      false
    with
    | Out_of_memory -> true
  in
  let raises_stack_overflow =
    try
      ignore
        (Host.observe_raw_trace
           ~keeper_name:"keeper-raw-authority"
           ~stage:Host.Run_start
           (fun () -> raise Stack_overflow));
      false
    with
    | Stack_overflow -> true
  in
  let raises_sys_break =
    try
      ignore
        (Host.observe_raw_trace
           ~keeper_name:"keeper-raw-authority"
           ~stage:Host.Run_start
           (fun () -> raise Sys.Break));
      false
    with
    | Sys.Break -> true
  in
  check bool "Out_of_memory propagates" true raises_out_of_memory;
  check bool "Stack_overflow propagates" true raises_stack_overflow;
  check bool "Sys.Break propagates" true raises_sys_break;
  List.iter (fun control ->
    let keeper_name = "raw-observer-driver-control" in
    let labels = ["keeper",keeper_name;"source","official_client_raw";"stage","run_start"] in
    let failures () = Otel_metric_store.metric_value_or_zero
      Keeper_metrics.(to_string TraceEmitFailures) ~labels () in
    let before = failures () in
    let propagated =
      try
        ignore (Host.observe_raw_trace ~keeper_name ~stage:Host.Run_start
          (fun () -> raise control));
        false
      with exn -> exn == control
    in
    check bool "driver control propagates unchanged through the real trace observer" true propagated;
    check bool "driver cancellation/deadline is not counted as a degraded trace sink" true
      (failures () = before))
    [Keeper_operator_interrupt.Operator_interrupt; Eio.Time.Timeout]
;;

let test_raw_finish_failure_does_not_reverse_tool_success () =
  with_active_raw_trace (fun ~path ~active ->
    let executions = ref 0 in
    let tool, terminal_error =
      one_dynamic_tool ~active (fun _input ->
        incr executions;
        break_trace_path path;
        Ok { Agent_core.Types.content = "effect-committed"; content_blocks = None; _meta = None })
    in
    let result = tool.call ~call_id:"call-finish-failure" (`Assoc []) in
    check int "effect executed once" 1 !executions;
    check bool "committed effect remains successful" true result.success;
    check string "committed result preserved" "effect-committed" result.content;
    check (option string) "trace failure is not terminal" None !terminal_error)
;;

let test_cancellation_records_terminal_raw_observation () =
  with_active_raw_trace (fun ~path ~active ->
    let tool, terminal_error =
      one_dynamic_tool ~active (fun _input ->
        raise (Eio.Cancel.Cancelled (Failure "cancel dynamic tool")))
    in
    let cancelled =
      try
        ignore (tool.call ~call_id:"call-cancelled" (`Assoc []));
        false
      with
      | Eio.Cancel.Cancelled _ -> true
    in
    check bool "cancellation preserved" true cancelled;
    check (option string) "cancellation is not replaced" None !terminal_error;
    let records =
      match Agent_core.Raw_trace.read_all ~path () with
      | Ok records -> records
      | Error error -> fail (Agent_core.Error.to_string error)
    in
    let count kind =
      List.fold_left
        (fun total record ->
           if record.Agent_core.Raw_trace.record_type = kind then total + 1 else total)
        0
        records
    in
    check int "one tool start" 1 (count Agent_core.Raw_trace.Tool_execution_started);
    check int "one tool finish" 1 (count Agent_core.Raw_trace.Tool_execution_finished))
;;

let test_refused_tools_close_the_trace () =
  with_active_raw_trace (fun ~path ~active ->
    let tool =
      Agent_core.Tool.create ~name:"effect" ~description:"test effect" ~parameters:[] (fun _ ->
        Ok { Agent_core.Types.content = ""; content_blocks = None; _meta = None })
    in
    (match
       Host.dynamic_tools ~continuation_channel:None ~result_scope:None
         ~arrived_stimuli:Host.Arrived_stimuli_disabled ~accepts_image_input:true
         ~content_transport:Runtime_official_client_tool.Mcp ~tool_approval:None
         ~runtime_label:"test" ~keeper_name:"keeper-raw-authority" ~turn_count:1 ~tools:[ tool ]
         ~loading_plan:Host.All_on_demand ~hooks:Agent_core.Hooks.empty ~event_bus:None
         ~context_injector:None ~context:None
         ~terminal_effect_state:(fun () -> Keeper_tools_agent_core.Terminal_effect_open)
         ~terminal_error:(ref None) ~pre_tool_rejects:(ref []) ~raw_trace_run:(Some active) ()
     with
     | Error _ -> ()
     | Ok _ -> fail "tools without a Keeper context were accepted");
    match Agent_core.Raw_trace.read_all ~path () with
    | Error error -> fail (Agent_core.Error.to_string error)
    | Ok records ->
      check bool "the run is over" true
        (List.exists
           (fun (record : Agent_core.Raw_trace.record) -> record.record_type = Run_finished)
           records))
;;

let test_scoped_boundary_spans_official_attempts () =
  List.iter (fun runtime_label ->
    with_active_raw_trace (fun ~path:_ ~active ->
      let module Scope = Masc.Keeper_repetition_scope in
      let execution, source, previous_target = prepare_direct_execution () in
      Scope.Execution.observe execution ~target:previous_target scoped_observation;
      Scope.Execution.observe execution ~target:previous_target scoped_observation;
      let target = Agent_core.Context.create_sync () in
      (match Scope.Execution.prepare execution ~source ~target with
       | Ok () -> () | Error _ -> fail "next attempt lost scope");
      let executions = ref 0 in
      let boundary_calls = ref 0 in
      let tool, terminal_error = one_dynamic_tool ~active ~runtime_label
        ~on_tool_boundary:(fun ~tool_name ->
          incr boundary_calls;
          Masc.Keeper_agent_run.For_testing.official_client_tool_boundary
            ~repetition_execution:(Some execution) ~tool_name)
        (fun _ -> incr executions;
          Scope.Execution.observe execution ~target scoped_observation;
          Ok { Agent_core.Types.content = "same-output"; content_blocks = None; _meta = None })
      in
      let result = tool.call ~call_id:"new-provider-first-call" (`Assoc []) in
      check int (runtime_label ^ " executes once") 1 !executions;
      check int "one boundary decision" 1 !boundary_calls;
      check bool "prior observations do not synthesize a host stop" true (Option.is_none result.abort_turn);
      check (option string) "observation is not failure" None !terminal_error))
    [ "Codex"; "Claude Code"; "Antigravity" ]
;;

(* A malformed scope observation remains a real boundary error. *)
let test_scoped_boundary_error_stops_immediately () =
  List.iter (fun runtime_label ->
    with_active_raw_trace (fun ~path:_ ~active ->
      let module Scope = Masc.Keeper_repetition_scope in
      let execution, _source, target = prepare_direct_execution () in
      let tool, terminal_error = one_dynamic_tool ~active ~runtime_label
        ~on_tool_boundary:(fun ~tool_name ->
          Masc.Keeper_agent_run.For_testing.official_client_tool_boundary
            ~repetition_execution:(Some execution) ~tool_name)
        (fun _ ->
          Scope.Execution.observe execution ~target
            { scoped_observation with tool_name = " " };
          Ok { Agent_core.Types.content = "effect returned"; content_blocks = None; _meta = None })
      in
      let result = tool.call ~call_id:"invalid-scope-observation" (`Assoc []) in
      check bool "boundary error is latched" true (Option.is_some !terminal_error);
      check bool "boundary failure is not reported as success" false result.success;
      (match result.abort_turn with
       | Some (Terminal_tool_boundary { tool_name = "effect";
           outcome = Terminal_failed { failure_class = Tool_result.Runtime_failure;
             effect_disposition = Tool_result.Effect_outcome_unknown;
             detail =
               Keeper_terminal_effect_detail.Boundary_observation_failed
                 { model_tool_name = "effect"; cause } as detail } } as stop) ->
         (* The latch keeps agent-core's rendering; the typed cause keeps the
            payload, because [category] already says "internal". Same failure
            text, one without the family prefix. *)
         check bool "exact failure retained" true
           (String.ends_with
              ~suffix:cause.Keeper_request_failure_core.message
              (Option.value ~default:"" !terminal_error));
         (match Finish.host_stop_result ~keeper_name:"keeper-terminal" ~provider_turn_ordinal:23
             ~runtime_id:runtime_label ~model:"fixture"
             ~session_id:"session" ~turn_id:"turn" ~turns_used:1
             ~latency_ms:None ~request_context:None stop with
          | Error error ->
            (match Keeper_internal_error.classify_masc_internal_error error with
             | Some (Terminal_effect_failed
                 { failure_class = Tool_result.Runtime_failure;
                   effect_disposition = Tool_result.Effect_outcome_unknown;
                   detail = projected }) ->
               check bool "typed outward detail" true (projected = detail)
             | _ -> fail "scope failure lost its typed effect disposition")
          | Ok _ -> fail "scope failure projected a completed result")
       | _ -> fail (runtime_label ^ " continued after scope observation failure"))))
    [ "Codex"; "Claude Code"; "Antigravity" ]
;;

(* [Keeper_request_failure_core.message] is a sentence for people. A boundary
   observation that hands back a carried MASC error renders as prefixed JSON,
   so the host keeps that error's one-line summary instead. *)
let test_a_carried_masc_boundary_error_keeps_no_json () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let carried =
      Keeper_internal_error.core_error_of_masc_internal_error
        (Keeper_internal_error.Terminal_effect_failed
           { failure_class = Tool_result.Runtime_failure
           ; effect_disposition = Tool_result.Effect_outcome_unknown
           ; detail =
               Keeper_terminal_effect_detail.Tool_failed
                 { internal_tool_name = "masc_msx_press"
                 ; message = "no MSX machine is loaded"
                 }
           })
    in
    let tool, _ = one_dynamic_tool ~active
      ~on_tool_boundary:(fun ~tool_name:_ -> Error carried)
      (fun _ -> Ok { Agent_core.Types.content = "effect returned"; content_blocks = None; _meta = None })
    in
    let result = tool.call ~call_id:"carried-masc-boundary" (`Assoc []) in
    match result.abort_turn with
    | Some (Terminal_tool_boundary
        { outcome = Terminal_failed
            { detail = Keeper_terminal_effect_detail.Boundary_observation_failed
                { cause; _ }
            ; _ }
        ; _ }) ->
      let message = cause.Keeper_request_failure_core.message in
      let contains needle =
        let n = String.length needle and t = String.length message in
        let rec loop i = i + n <= t && (String.sub message i n = needle || loop (i + 1)) in
        n = 0 || loop 0
      in
      check bool "no envelope prefix reached the message" false
        (contains "[masc_agent_core_error]");
      check bool "no escaped JSON document reached the message" false (contains "\\\"");
      check bool "the summary says what failed" true
        (contains "no MSX machine is loaded")
    | _ -> fail "a carried MASC boundary error did not stop the turn")
;;

let test_scoped_boundary_preserves_terminal_priority () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let checks = ref 0 in
    let tool, _ = one_dynamic_tool ~active
      ~terminal_effect_state:(fun () ->
        Masc.Keeper_tools_agent_core.Terminal_effect_failed
          { failure_class = Tool_result.Runtime_failure
          ; effect_disposition = Tool_result.Proven_post_effect
          ; detail =
              Keeper_terminal_effect_detail.Tool_failed
                { internal_tool_name = "effect"; message = "exact committed effect failure" } })
      ~on_tool_boundary:(fun ~tool_name:_ -> incr checks;
        Ok (Some (Host.Terminal_tool_boundary
          { tool_name = "effect"; outcome = Durable_stimulus_deferred })))
      (fun _ -> Ok { Agent_core.Types.content = "effect returned"; content_blocks = None; _meta = None })
    in
    let result = tool.call ~call_id:"terminal-priority" (`Assoc []) in
    check int "terminal boundary still observes scope" 1 !checks;
    match result.abort_turn with
    | Some (Terminal_tool_boundary { outcome = Terminal_failed
        { effect_disposition = Tool_result.Proven_post_effect;
          detail =
            Keeper_terminal_effect_detail.Tool_failed
              { message = "exact committed effect failure"; _ }; _ }; _ }) -> ()
    | _ -> fail "a deferral stop replaced stronger terminal evidence")
;;

let test_explicit_boundary_observes_each_settled_call () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let checks = ref 0 in
    let tool, _ = one_dynamic_tool ~active
      ~on_tool_boundary:(fun ~tool_name:_ -> incr checks; Ok None)
      (fun _ -> Ok { Agent_core.Types.content = "same"; content_blocks = None; _meta = None })
    in
    List.iter (fun index ->
      let result = tool.call ~call_id:(string_of_int index) (`Assoc []) in
      check bool "scope authority permits call" true (Option.is_none result.abort_turn))
      [ 1; 2; 3 ];
    check int "scope callback owns every decision" 3 !checks)
;;

let test_dynamic_tool_failures_do_not_invent_a_host_stop () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let executions = ref 0 in
    let tool, terminal_error =
      one_dynamic_tool ~active (fun _input ->
        incr executions;
        (* Tool failures remain visible results for the provider. *)
        Error
          { Agent_core.Types.message =
              Printf.sprintf "changing failure %d" !executions
          ; recoverable = false
          ; error_class = Some Agent_core.Types.Deterministic
          })
    in
    for index = 1 to 10 do
      let result =
        tool.call
          ~call_id:(Printf.sprintf "progress-%d" index)
          (`Assoc [ "same", `String "input" ])
      in
      check bool "changing result continues" true (Option.is_none result.abort_turn)
    done;
    check int "all calls execute" 10 !executions;
    check (option string) "tool result does not synthesize a terminal stop" None !terminal_error)
;;

let test_boundary_preserves_explicit_terminal_outcomes () =
  let module Tools = Keeper_tools_agent_core in
  List.iter (fun terminal -> with_active_raw_trace (fun ~path:_ ~active ->
    let tool, _ = one_dynamic_tool ~active
      ~descriptor:(Agent_core.Tool.terminal_descriptor Agent_core.Tool_contract.Effect_outcome_unknown)
      ~terminal_effect_state:(fun () -> terminal)
      ~on_tool_boundary:(fun ~tool_name ->
        Keeper_agent_run.For_testing.official_client_tool_boundary
          ~repetition_execution:None ~tool_name)
      (fun _ -> Ok {Agent_core.Types.content = "settled"; content_blocks = None; _meta = None}) in
    let result = tool.call ~call_id:"terminal-effect" (`Assoc []) in
    match terminal, result.abort_turn with
    | Tools.Terminal_effect_completed _, Some (Terminal_tool_boundary {outcome = Terminal_completed; _})
    | Tools.Deferred_tool_result, Some (Terminal_tool_boundary {outcome = Durable_stimulus_deferred; _}) -> ()
    | Tools.External_effect_deferred, None -> ()
    | Tools.Terminal_effect_failed _, Some (Terminal_tool_boundary {outcome = Terminal_failed _; _}) -> ()
    | _ -> fail "the boundary replaced an explicit terminal outcome"))
    [ Tools.Terminal_effect_completed
        (Keeper_tool_execution.Surface_post_completed
          (Keeper_surface_post.To_discord {channel_id = "fixture-destination"}))
    ; Tools.Deferred_tool_result
    ; Tools.External_effect_deferred
    ; Tools.Terminal_effect_failed {failure_class = Tool_result.Runtime_failure;
        effect_disposition = Tool_result.Proven_post_effect;
        detail = Keeper_terminal_effect_detail.Tool_failed
          {internal_tool_name = "effect"; message = "committed effect failed"}}
    ]
;;

let test_settled_official_tool_keeps_turn_running () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let settled = ref false in
    let boundary_calls = ref 0 in
    let tool, terminal_error =
      one_dynamic_tool ~active
        ~on_tool_boundary:(fun ~tool_name ->
          incr boundary_calls;
          check bool "tool settled before boundary decision" true !settled;
          Keeper_agent_run.For_testing.official_client_tool_boundary
            ~repetition_execution:None ~tool_name)
        (fun _ ->
          settled := true;
          Ok { Agent_core.Types.content = "settled result"; content_blocks = None; _meta = None })
    in
    let result = tool.call ~call_id:"queued-after-tool" (`Assoc []) in
    check bool "tool succeeded" true result.success;
    check string "settled content remains intact" "settled result" result.content;
    check int "one boundary decision" 1 !boundary_calls;
    check (option string) "no terminal failure" None !terminal_error;
    match result.abort_turn with
    | None -> ()
    | Some (Terminal_tool_boundary _) ->
      fail "the official-client turn stopped after its tool result")
;;

let test_terminal_post_effect_failure_aborts_the_official_client_turn () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let state = ref Masc.Keeper_tools_agent_core.Terminal_effect_open in
    let tool, _terminal_error =
      one_dynamic_tool
        ~descriptor:
          (Agent_core.Tool.terminal_descriptor
             Agent_core.Tool_contract.Effect_outcome_unknown)
        ~terminal_effect_state:(fun () -> !state)
        ~active
        (fun _input ->
           state :=
             Masc.Keeper_tools_agent_core.Terminal_effect_failed
               { failure_class = Tool_result.Runtime_failure
               ; effect_disposition = Tool_result.Proven_post_effect
               ; detail =
                   Keeper_terminal_effect_detail.Tool_failed
                     { internal_tool_name = "effect"
                     ; message = "prior composition action committed"
                     }
               };
           Error
             { Agent_core.Types.message = "terminal node rejected"
             ; recoverable = false
             ; error_class = Some Agent_core.Types.Deterministic
             })
    in
    let result = tool.call ~call_id:"terminal-post-effect" (`Assoc []) in
    match result.abort_turn with
    | Some
        (Terminal_tool_boundary
          { tool_name
          ; outcome = Terminal_failed { effect_disposition; _ }
          }) ->
      check string
        "typed failure effect"
        "proven_post_effect"
        (Tool_result.failure_effect_disposition_to_string effect_disposition);
      check string "terminal tool" "effect" tool_name
    | Some
        (Terminal_tool_boundary
          { outcome =
              (Terminal_completed | Durable_stimulus_deferred)
          ; _
          })
    | None ->
      fail "post-effect terminal failure did not close the official-client loop")
;;

let test_terminal_media_delivery_failure_keeps_applied_effect () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let state = ref Masc.Keeper_tools_agent_core.Terminal_effect_open in
    let tool, _terminal_error = one_dynamic_tool
      ~descriptor:(Agent_core.Tool.terminal_descriptor Agent_core.Tool_contract.Effect_outcome_unknown)
      ~terminal_effect_state:(fun () -> !state)
      ~active (fun _ ->
        state := Masc.Keeper_tools_agent_core.Terminal_effect_completed
          (Masc.Keeper_tool_execution.Surface_post_completed
            (Masc.Keeper_surface_post.To_discord {channel_id="fixture-destination"}));
        Ok { Agent_core.Types.content="already-applied receipt"
           ; content_blocks=Some [Llm_provider.Types.Document
               {media_type="application/pdf";source=Base64 "Zml4dHVyZQ=="}]
           ; _meta=None }) in
    let result = tool.call ~call_id:"terminal-media" (`Assoc []) in
    check bool "failed delivery is settled as failure" false result.success;
    check string "the result keeps the delivery error and the original receipt"
      "official-client tool result cannot deliver document content\nalready-applied receipt"
      result.content;
    match result.abort_turn with
    | Some (Terminal_tool_boundary
        {outcome=Terminal_failed
           {effect_disposition=Tool_result.Proven_post_effect
           ; detail=Keeper_terminal_effect_detail.Result_delivery_failed
               {message="official-client tool result cannot deliver document content"; _}
           ; _}; _} as stop) ->
      (match Finish.host_stop_result ~keeper_name:"keeper-terminal" ~provider_turn_ordinal:23
        ~runtime_id:"official-fixture" ~model:"fixture"
        ~session_id:"session-media" ~turn_id:"turn-media" ~turns_used:1
        ~latency_ms:None ~request_context:None stop with
       | Error _ -> () | Ok _ -> fail "failed media delivery completed the runtime")
    | _ -> fail "completed producer effect hid failed media delivery")
;;

let test_ordinary_post_effect_failure_aborts_the_official_client_turn () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let state = ref Masc.Keeper_tools_agent_core.Terminal_effect_open in
    let tool, _terminal_error =
      one_dynamic_tool
        ~descriptor:
          (Agent_core.Tool.ordinary_descriptor Agent_core.Tool_contract.Serial)
        ~terminal_effect_state:(fun () -> !state)
        ~active
        (fun _input ->
           state :=
             Masc.Keeper_tools_agent_core.Terminal_effect_failed
               { failure_class = Tool_result.Runtime_failure
               ; effect_disposition = Tool_result.Effect_outcome_unknown
               ; detail =
                   Keeper_terminal_effect_detail.Tool_failed
                     { internal_tool_name = "effect"
                     ; message = "ordinary composition effect is indeterminate"
                     }
               };
           Error
             { Agent_core.Types.message = "ordinary composition failed"
             ; recoverable = false
             ; error_class = Some Agent_core.Types.Deterministic
             })
    in
    let result = tool.call ~call_id:"ordinary-post-effect" (`Assoc []) in
    match result.abort_turn with
    | Some
        (Terminal_tool_boundary
          { tool_name = "effect"
          ; outcome =
              Terminal_failed
                { effect_disposition = Tool_result.Effect_outcome_unknown; _ }
          }) ->
      ()
    | Some (Terminal_tool_boundary _)
    | None ->
      fail "ordinary post-effect failure remained provider-retryable")
;;

let test_terminal_pre_effect_failure_remains_correction_capable () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let tool, _terminal_error =
      one_dynamic_tool
        ~descriptor:
          (Agent_core.Tool.terminal_descriptor
             Agent_core.Tool_contract.Effect_outcome_unknown)
        ~active
        (fun _input ->
           Error
             { Agent_core.Types.message = "validation rejected before effect"
             ; recoverable = false
             ; error_class = Some Agent_core.Types.Deterministic
             })
    in
    let result = tool.call ~call_id:"terminal-pre-effect" (`Assoc []) in
    check bool
      "pre-effect failure allows provider correction"
      true
      (Option.is_none result.abort_turn))
;;

(* A Gate deferral parks the call and nothing has run yet, so the turn keeps
   going even for a terminal tool. The host replays the parked call once the
   approval resolves. *)
let test_terminal_external_deferral_keeps_the_turn_going () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let state = ref Masc.Keeper_tools_agent_core.Terminal_effect_open in
    let tool, _terminal_error =
      one_dynamic_tool
        ~descriptor:
          (Agent_core.Tool.terminal_descriptor
             Agent_core.Tool_contract.Effect_outcome_unknown)
        ~terminal_effect_state:(fun () -> !state)
        ~active
        (fun _input ->
           state := Masc.Keeper_tools_agent_core.External_effect_deferred;
           Error
             { Agent_core.Types.message = "waiting for durable approval"
             ; recoverable = true
             ; error_class = Some Agent_core.Types.Transient
             })
    in
    let result = tool.call ~call_id:"terminal-deferred" (`Assoc []) in
    match result.abort_turn with
    | None -> ()
    | Some (Terminal_tool_boundary _) ->
      fail "a parked external effect ended the turn")
;;

let test_terminal_generic_deferral_keeps_durable_stimulus_stop () =
  with_active_raw_trace (fun ~path:_ ~active ->
    let state = ref Masc.Keeper_tools_agent_core.Terminal_effect_open in
    let tool, _terminal_error =
      one_dynamic_tool
        ~descriptor:
          (Agent_core.Tool.terminal_descriptor
             Agent_core.Tool_contract.Effect_outcome_unknown)
        ~terminal_effect_state:(fun () -> !state)
        ~active
        (fun _input ->
           state := Masc.Keeper_tools_agent_core.Deferred_tool_result;
           Error
             { Agent_core.Types.message = "waiting for durable stimulus"
             ; recoverable = true
             ; error_class = Some Agent_core.Types.Transient
             })
    in
    let result = tool.call ~call_id:"terminal-generic-deferred" (`Assoc []) in
    match result.abort_turn with
    | Some
        (Terminal_tool_boundary
          { outcome = Durable_stimulus_deferred; tool_name = "effect" }) ->
      ()
    | Some (Terminal_tool_boundary _)
    | None ->
      fail "generic deferral did not retain its durable-stimulus terminal stop")
;;

(* A host stop ends the turn before Claude Code's result frame, so the turn's
   spend is not observed. The newest assistant frame's output count is a
   streaming snapshot (2.1.280: 3 and 2 where the result frame said 270), so
   it must not stand in for the spend; only the input side that request
   occupied travels, apart from the response usage. *)
let test_host_stop_carries_request_context_not_spend () =
  let context : Runtime_observation.request_context =
    { input_tokens = 305
    ; cache = Some { cache_creation_input_tokens = Some 0; cache_read_input_tokens = Some 5 }
    ; output_tokens = None
    ; provenance = Turn_input_provenance.Measured_request }
  in
  let project request_context =
    match
      Finish.host_stop_result ~keeper_name:"keeper-terminal" ~provider_turn_ordinal:23
        ~runtime_id:"claude-code"
        ~model:"claude-fixture"
        ~session_id:"session-usage"
        ~turn_id:"turn-usage"
        ~turns_used:1
        ~latency_ms:(Some 900)
        ~request_context
        (Terminal_tool_boundary { tool_name = "terminal"; outcome = Terminal_completed })
    with
    | Ok result -> result
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  let measured = project (Some context) in
  check bool "spend is not observed after a host stop" true
    (Option.is_none measured.response.usage);
  (match measured.runtime_observation with
   | None -> fail "host stop carried no runtime observation"
   | Some observation ->
     check bool "spend scope stays unavailable" true
       (observation.Runtime_observation.usage_scope
        = Runtime_usage_scope.Usage_scope_unavailable);
     check bool "request context reaches the observation" true
       (observation.Runtime_observation.request_context = Some context));
  let unmeasured = project None in
  (match unmeasured.runtime_observation with
   | None -> fail "host stop carried no runtime observation"
   | Some observation ->
     check bool "no request context stays absent" true
       (Option.is_none observation.Runtime_observation.request_context))
;;

let test_terminal_host_stop_preserves_completed_deferred_and_failed () =
  let project outcome =
    Finish.host_stop_result ~keeper_name:"keeper-terminal" ~provider_turn_ordinal:23
      ~runtime_id:"official-client-runtime"
      ~model:"official-client-model"
      ~session_id:"session-terminal"
      ~turn_id:"turn-terminal"
      ~turns_used:4
      ~latency_ms:(Some 250)
      ~request_context:None
      (Terminal_tool_boundary { tool_name = "terminal"; outcome })
  in
  (match project Terminal_completed with
   | Ok
       { Runtime_agent.stop_reason = Runtime_agent.Completed { provider_turn_ordinal = 23 }
       ; runtime_observation = Some _
       ; _
       } ->
     ()
   | Ok { Runtime_agent.runtime_observation = None; _ } ->
     fail "terminal completion lost its runtime observation (masc#31312)"
   | Ok _ | Error _ -> fail "terminal completion changed outcome");
  (match project Durable_stimulus_deferred with
   | Ok
       { Runtime_agent.stop_reason =
           Runtime_agent.Yielded_to_durable_stimulus { turns_used = 4; provider_turn_ordinal = 23 }
       ; _
       } ->
     ()
   | Ok _ | Error _ -> fail "generic deferral changed outcome");
  match
    project
      (Terminal_failed
         { failure_class = Tool_result.Runtime_failure
         ; effect_disposition = Tool_result.Effect_outcome_unknown
         ; detail =
             Keeper_terminal_effect_detail.Tool_failed
               { internal_tool_name = "effect"; message = "terminal uncertainty" }
         })
  with
  | Error _ -> ()
  | Ok _ -> fail "terminal failure became a completed host stop"
;;

let test_terminal_host_stop_runs_completion_hooks_in_order () =
  let observed = ref [] in
  let hooks =
    { Agent_core.Hooks.empty with
      after_turn =
        Some
          (function
            | Agent_core.Hooks.AfterTurn { turn; response; _ } ->
              observed := Printf.sprintf "after:%d:%s" turn response.id :: !observed;
              Continue
            | _ -> fail "after_turn received the wrong event")
    ; on_stop =
        Some
          (function
            | Agent_core.Hooks.OnStop { response; _ } ->
              observed := ("stop:" ^ response.id) :: !observed;
              Continue
            | _ -> fail "on_stop received the wrong event")
    }
  in
  let projected =
    Finish.host_stop_result ~keeper_name:"keeper-terminal" ~provider_turn_ordinal:23
      ~runtime_id:"official-client-runtime"
      ~model:"official-client-model"
      ~session_id:"session-terminal"
      ~turn_id:"turn-terminal"
      ~turns_used:4
      ~latency_ms:None
      ~request_context:None
      (Terminal_tool_boundary
         { tool_name = "terminal"; outcome = Terminal_completed })
  in
  let response =
    match projected with
    | Ok result -> result.response
    | Error error -> fail (Agent_core.Error.to_string error)
  in
  (match
     Host.invoke_turn_completion_hooks
       ~runtime_label:"Official client"
       ~keeper_name:"keeper-terminal"
       ~turn_count:4
       ~hooks
       response
   with
   | Ok () -> ()
   | Error error -> fail (Agent_core.Error.to_string error));
  check
    (list string)
    "after_turn precedes on_stop for the synthetic terminal"
    [ "after:4:turn-terminal"; "stop:turn-terminal" ]
    (List.rev !observed)
;;

let suites =
  [ ( "RAW observation"
    , [ test_case
            "RAW start failure does not block tool"
            `Quick
            test_raw_start_failure_does_not_block_tool
      ; test_case
            "RAW observation preserves reserved exceptions"
            `Quick
            test_raw_observation_preserves_reserved_exceptions
      ; test_case
            "RAW finish failure preserves tool success"
            `Quick
            test_raw_finish_failure_does_not_reverse_tool_success
      ; test_case
            "cancellation records terminal RAW observation"
            `Quick
            test_cancellation_records_terminal_raw_observation
      ; test_case "tools the host refuses close the RAW run" `Quick
            test_refused_tools_close_the_trace
      ] )
  ; ( "scope boundary"
    , [ test_case "scope observations survive a shared-host attempt replacement" `Quick
            test_scoped_boundary_spans_official_attempts
      ; test_case "scope observation failure stops official tool call" `Quick
            test_scoped_boundary_error_stops_immediately
      ; test_case "a carried MASC boundary error keeps no JSON in its message"
            `Quick test_a_carried_masc_boundary_error_keeps_no_json
      ; test_case "scope stop preserves exact terminal priority" `Quick
            test_scoped_boundary_preserves_terminal_priority
      ; test_case "explicit boundary observes every settled call" `Quick
            test_explicit_boundary_observes_each_settled_call
      ; test_case
            "dynamic tool failures do not invent a host stop"
            `Quick
            test_dynamic_tool_failures_do_not_invent_a_host_stop
      ; test_case "the boundary preserves explicit terminal outcomes" `Quick
            test_boundary_preserves_explicit_terminal_outcomes
      ] )
  ; ( "settled and failed tools"
    , [ test_case
            "settled official tool keeps turn running"
            `Quick
            test_settled_official_tool_keeps_turn_running
      ; test_case
            "host stop carries request context, not spend"
            `Quick
            test_host_stop_carries_request_context_not_spend
      ; test_case
            "terminal post-effect failure aborts official-client turn"
            `Quick
            test_terminal_post_effect_failure_aborts_the_official_client_turn
      ; test_case "terminal media delivery failure retains applied effect" `Quick
            test_terminal_media_delivery_failure_keeps_applied_effect
      ; test_case
            "ordinary post-effect failure aborts official-client turn"
            `Quick
            test_ordinary_post_effect_failure_aborts_the_official_client_turn
      ; test_case
            "terminal pre-effect failure stays correction-capable"
            `Quick
            test_terminal_pre_effect_failure_remains_correction_capable
      ; test_case
            "terminal external deferral keeps the turn going"
            `Quick
            test_terminal_external_deferral_keeps_the_turn_going
      ; test_case
            "terminal generic deferral keeps durable-stimulus stop"
            `Quick
            test_terminal_generic_deferral_keeps_durable_stimulus_stop
      ; test_case
            "terminal host stop preserves exact outcome"
            `Quick
            test_terminal_host_stop_preserves_completed_deferred_and_failed
      ; test_case
            "terminal host stop runs completion hooks in order"
            `Quick
            test_terminal_host_stop_runs_completion_hooks_in_order
      ] )
  ]
