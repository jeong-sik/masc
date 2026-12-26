open Result.Syntax
module Wire = Keeper_process_wire
module Tool = Keeper_server_tool
module Channel = Keeper_continuation_channel

let call_to_wire (call : Tool.call) tool ~args : Wire.server_call =
  let gate_context =
    match call.gate_context with
    | Some context when Tool.passes_a_gate tool ->
      let ({ turn_id; origin; snapshot } : Keeper_gate.causal_context) = context () in
      Some
        ({ turn_id; origin = Keeper_approval_origin.to_yojson origin; snapshot }
         : Wire.gate_context)
    | Some _ | None -> None
  in
  Keeper_tool
    { descriptor_id = Tool.id tool
    ; args
    ; turn_ref = Option.map Ids.Turn_ref.to_string call.turn_ref
    ; continuation_channel = Option.map Channel.to_yojson call.continuation_channel
    ; result_projection =
        (match call.result_projection with
         | Store_above { threshold_bytes } -> Store_above threshold_bytes
         | Inline_up_to { maximum_bytes } -> Inline_up_to maximum_bytes)
    ; gate_context
    ; gate_grant =
        Option.bind call.gate_grant Keeper_gate.approval_of_cycle_grant
        |> Option.map (fun (approval_id, channel) : Wire.gate_grant ->
          { approval_id; channel = Channel.to_yojson channel })
    }
;;

let optional decode = function
  | None -> Ok None
  | Some value -> Result.map Option.some (decode value)
;;

let turn_ref_of_wire text =
  Ids.Turn_ref.of_string text
  |> Option.to_result ~none:(Printf.sprintf "%S names no turn" text)
;;

let gate_context_of_wire ({ turn_id; origin; snapshot } : Wire.gate_context) =
  let+ origin = Keeper_approval_origin.of_yojson origin in
  fun () : Keeper_gate.causal_context -> { turn_id; origin; snapshot }
;;

let gate_grant_of_wire ({ approval_id; channel } : Wire.gate_grant) =
  let+ channel = Channel.of_yojson channel in
  Keeper_gate.cycle_grant_of_approval ~approval_id ~channel
;;

let run resources ~config ~keeper_name : Wire.server_call -> Wire.call_answer = function
  | Keeper_tool
      { descriptor_id
      ; args
      ; turn_ref
      ; continuation_channel
      ; result_projection
      ; gate_context
      ; gate_grant
      } ->
    let asked =
      let* tool =
        Tool.find descriptor_id
        |> Option.to_result ~none:(Printf.sprintf "the server runs no tool %S" descriptor_id)
      in
      let* turn_ref = optional turn_ref_of_wire turn_ref in
      let* continuation_channel = optional Channel.of_yojson continuation_channel in
      let* gate_context = optional gate_context_of_wire gate_context in
      let* gate_grant = optional gate_grant_of_wire gate_grant in
      let+ meta =
        Keeper_meta_store.read_effective_meta config keeper_name
        |> Fun.flip Result.bind (Option.to_result ~none:"the Keeper has no meta")
      in
      let result_projection : Tool_output.model_projection =
        match result_projection with
        | Store_above threshold_bytes -> Store_above { threshold_bytes }
        | Inline_up_to maximum_bytes -> Inline_up_to { maximum_bytes }
      in
      ( tool
      , meta
      , ({ continuation_channel; turn_ref; result_projection; gate_context; gate_grant }
         : Tool.call) )
    in
    (match asked with
     | Error detail -> Call_refused detail
     | Ok (tool, meta, call) ->
       (match Keeper_tool_execution.to_yojson (Tool.run resources ~config ~meta call tool ~args) with
        | Ok execution -> Answered execution
        | Error detail ->
          Log.Server.error "keeper process %s: %s answered with %s" keeper_name (Tool.name tool)
            detail;
          Outcome_unknown))
;;

let execution_of_answer : Wire.call_answer -> Keeper_tool_execution.t =
  let failed effect_disposition detail =
    Keeper_tool_execution.failure ~class_:Tool_result.Runtime_failure ~effect_disposition detail
  in
  function
  | Answered execution ->
    (match Keeper_tool_execution.of_yojson execution with
     | Ok execution -> execution
     | Error detail ->
       failed Tool_result.Effect_outcome_unknown
         ("The server ran the tool, and its result did not decode: " ^ detail))
  | Call_refused detail -> failed Tool_result.Proven_pre_effect detail
  | Outcome_unknown ->
    failed Tool_result.Effect_outcome_unknown
      "The server restarted while it ran this tool. Read the current state before asking again."
;;
