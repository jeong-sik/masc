open Lane_addon_types
open Result.Syntax
let run ~invocation ~authorize ~principal ~model ~files ~name ~arguments ~call =
  let invoke admission =
    match invocation, admission with
    | Direct, Some _ -> Error (Lane_addon_call_context.Host_refusal
        (Rejected "private admission requires host-context invocation"))
    | Direct, None -> call ~check:None ~name ~arguments
    | Host_context, admission ->
        let check = match admission with
          | Some (Lane_addon_call_context.Checked_webhook_recipient {recheck;_}) -> Some recheck
          | None | Some (Webhook_recipient _ | Controller _) -> None in
        call ~check ~name:Lane_addon_call_context.tool_name
          ~arguments:(Lane_addon_call_context.to_json_with_admission ~admission ~files ~model
            ~tool:name ~arguments ~principal) in
  let release_controller ~holder ~reason =
    match invocation with
    | Direct -> Error (Lane_addon_call_context.Host_refusal
        (Rejected "controller release requires host-context invocation"))
    | Host_context ->
        let controller = Some {Machine_controller_contract.observed_holder=Some holder;
          release=Some reason;handoff_target=None} in
        call ~check:None ~name:Machine_controller_contract.release_tool
          ~arguments:(Lane_addon_call_context.to_json_with_controller ~controller
            ~tool:Machine_controller_contract.release_tool ~arguments:(`Assoc []) ~principal)
  in
  let snapshot () =
    let* result = call ~check:None ~name:Machine_controller_contract.snapshot_tool ~arguments:(`Assoc [])
      |> Result.map_error (function
           | Lane_addon_call_context.Transport_error detail -> detail
           | Host_refusal _ -> "the host did not admit a controller snapshot") in
    if result.Mcp_protocol.Mcp_types.is_error = Some true then
      Error (Agent_core.Mcp.text_of_tool_result result)
    else match result.structured_content with
      | Some (`Assoc [("holder", `Null)]) -> Ok None
      | Some (`Assoc [("holder", `String holder)]) when holder <> "" -> Ok (Some holder)
      | _ -> Error "invalid worker controller snapshot" in
  match authorize with None -> invoke None | Some authorize -> authorize ~release_controller ~snapshot ~invoke
