open Keeper_meta_contract

type external_gate_block =
  { payload : string
  ; failure_class : Tool_result.tool_failure_class
  }

type external_gate_non_allow =
  | Gate_deferred of Keeper_gate_deferred_payload.t
  | Gate_blocked of external_gate_block

let gate_unavailable reason =
  { payload =
      Yojson.Safe.to_string
        (`Assoc
           [ "error", `String "gate_unavailable"
           ; "message"
           , `String
               "External effect was not executed because the Gate could not durably record its decision state. This Keeper remains active and may continue other work."
           ; "gate_reason"
           , `String (Keeper_gate.unavailable_reason_to_string reason)
           ])
  ; failure_class = Tool_result.Dependency_unavailable
  }
;;

let execution_of_gate_block blocked =
  Keeper_tool_execution.failure
    ~class_:blocked.failure_class
    ~effect_disposition:Tool_result.Proven_pre_effect
    blocked.payload
;;

(* [intent] is required here, so no caller reaches the Gate by leaving it
   out: [Auto] lets the Gate sort an observation before it pays the judge,
   [Request_effect] sends the call to the judge (or the operator) as an
   effect. *)
let gate_decision
      ~intent
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind
      ~destination
      ~input
      ~call_summary
      ()
  =
  match
    Keeper_gate.decide
      ~intent
      ?cycle_grant:gate_grant
      ~destination
      ~keeper_always_allow:(Option.value ~default:false meta.always_allow)
      { keeper_name = meta.name
      ; operation
      ; effect_kind
      ; input
      ; call_summary
      ; sandbox_profile = None
      ; base_path = config.Workspace.base_path
      ; causal_context = Option.map (fun current -> current ()) gate_context
      ; task_id = Option.map Keeper_id.Task_id.to_string meta.current_task_id
      ; continuation_channel
      }
  with
  | Keeper_gate.Deferred { approval_id; reason; audit_receipts } ->
    Error
      (Gate_deferred
         (Keeper_gate_deferred_payload.create
            ~operation
            ~approval_id
            ~reason
            ~audit_receipts
            ()))
  | Keeper_gate.Refused refusal ->
    Error
      (Gate_blocked
         { payload = Keeper_gate_refusal.payload refusal
         ; failure_class = Keeper_gate_refusal.failure_class refusal
         })
  | Keeper_gate.Unavailable reason -> Error (Gate_blocked (gate_unavailable reason))
  | Keeper_gate.Allow authorization ->
    Log.Keeper.info
      ~keeper_name:meta.name
      "external effect authorized operation=%s source=%s"
      operation
      (Keeper_gate.authorization_source_to_string authorization.source);
    Ok authorization
;;

let external_gate_decision = gate_decision ~intent:Keeper_tool_execute_typed_input.Auto

(* Same split as [Keeper_tool_execution.with_gate_authorization]: a failed
   result's metadata becomes model-visible failure text, so the audit stays in
   the log. *)
let attach_gate_authorization_to_tool_result authorization result =
  match result with
  | Tool_result.Completed _ | Tool_result.Deferred _ ->
    Tool_result.with_metadata
      (Keeper_gate.authorization_metadata
         ?producer_metadata:(Tool_result.metadata result)
         authorization)
      result
  | Tool_result.Failed _ ->
    Keeper_gate.observe_authorization_of_failed_result authorization;
    result
;;

let with_external_gate_tool_result_option
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind
      ~destination
      ~input
      ~call_summary
      continue
  =
  match
    external_gate_decision
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind
      ~destination
      ~input
      ~call_summary
      ()
  with
  | Ok authorization ->
    Option.map
      (attach_gate_authorization_to_tool_result authorization)
      (continue ())
  | Error (Gate_deferred deferred) ->
    Some
      (Keeper_gate_deferred_payload.to_tool_result
         ~tool_name:operation
         ~start_time:(Tool_timing.start ())
         deferred)
  | Error (Gate_blocked blocked) ->
    Some
      (Tool_result.make_err
         ~tool_name:operation
         ~class_:blocked.failure_class
         ~start_time:(Tool_timing.start ())
         ~data:(`String blocked.payload)
         ~effect_disposition:Tool_result.Proven_pre_effect
         blocked.payload)
;;

let with_gate_execution
      ~intent
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind
      ~destination
      ~input
      ~call_summary
      continue
  =
  match
    gate_decision
      ~intent
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind
      ~destination
      ~input
      ~call_summary
      ()
  with
  | Ok authorization ->
    continue authorization.source |> Keeper_tool_execution.with_gate_authorization authorization
  | Error (Gate_deferred deferred) ->
    Keeper_gate_deferred_payload.to_execution deferred
  | Error (Gate_blocked blocked) -> execution_of_gate_block blocked
;;

let with_external_gate_execution = with_gate_execution ~intent:Keeper_tool_execute_typed_input.Auto

let with_exempt_execution ~config ?gate_grant continue =
  match
    Keeper_gate.start_exempt
      ?cycle_grant:gate_grant
      ~base_path:config.Workspace.base_path
      ()
  with
  | Ok () -> continue ()
  | Error reason -> execution_of_gate_block (gate_unavailable reason)
;;

(* An approval that was spent without a recorded outcome reads as an effect
   that may have happened. So a call that brings its approval does its long work
   first and spends the approval right before the effect: a stop or a restart
   during that work leaves the approval for the next wake. Every other call asks
   the Gate first, so one that has to wait for a person prepares nothing. *)
let with_prepared_gate_execution
      ~config
      ~(meta : keeper_meta)
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind
      ~destination
      ~input
      ~call_summary
      prepare
  =
  let gated =
    with_external_gate_execution
      ~config
      ~meta
      ?continuation_channel
      ?gate_context
      ?gate_grant
      ~operation
      ~effect_kind
      ~destination
      ~input
      ~call_summary
  in
  let approved =
    Option.fold
      ~none:false
      ~some:
        (Keeper_gate.cycle_grant_covers
           ~base_path:config.Workspace.base_path
           ~keeper_name:meta.name
           ~operation
           ~input)
      gate_grant
  in
  if approved
  then Result.fold ~ok:gated ~error:Fun.id (prepare ())
  else gated (fun source -> Result.fold ~ok:(fun send -> send source) ~error:Fun.id (prepare ()))
;;
