module FC = Patchbay_first_class
module Walk = Patch_walk_laws
module Tool = Tool_cable_laws

let connector_source ~keeper ~review port =
  match FC.path_source_of_port port with
  | Some FC.Connector_message_source -> Walk.From_connector_message keeper
  | Some (FC.Connector_answer_source name) ->
      Walk.From_connector_answer (keeper, Option.map review name)
  | Some (FC.Tool_input_source _) | None -> Walk.From_other

let connector_target ~keeper ~host_inbox = function
  | FC.In_connector_turn -> Walk.To_connector_turn keeper
  | FC.In_connector_reply -> Walk.To_connector_reply keeper
  | FC.In_keeper_inbox -> if host_inbox then Walk.To_host_inbox else Walk.To_other
  | FC.In_group_dispatch_one | FC.In_group_route_owner | FC.In_group_broadcast
  | FC.In_group_quorum _ | FC.In_fusion_deliberate | FC.In_addon_refresh
  | FC.In_addon_act _ | FC.In_utility_trigger | FC.In_walk_run | FC.In_tool_run ->
      Walk.To_other

let tool_cable ~keeper ~judge (src : FC.out_jack) (dst : FC.in_jack) =
  let keeper_of = function
    | FC.Mod_keeper name -> Some (keeper name)
    | FC.Mod_group _ | FC.Mod_goal _ | FC.Mod_tasks | FC.Mod_verifier
    | FC.Mod_fusion _ | FC.Mod_board _ | FC.Mod_schedule _ | FC.Mod_addon _
    | FC.Mod_tool _ | FC.Mod_utility _ | FC.Mod_walk _ -> None
  in
  let cable_from =
    match FC.path_source_of_port src.port, keeper_of src.owner with
    | Some (FC.Tool_input_source name), Some k ->
        Tool.From_tool_input (k, Option.map judge name)
    | Some (FC.Tool_input_source _), None
    | (Some (FC.Connector_message_source | FC.Connector_answer_source _) | None), _ ->
        Tool.From_elsewhere
  in
  let cable_to =
    if FC.equal_in_port dst.port FC.In_tool_run then
      Option.fold ~none:Tool.To_elsewhere ~some:(fun k -> Tool.To_tool_run k)
        (keeper_of dst.target)
    else Tool.To_elsewhere
  in
  { Tool.cable_from; cable_to }

(* A partial drawing has no obligation to contain the other cable yet.
   These extracted rules decide just the direction, ports and Keeper of
   this edge. The jack grammar already checks the kind of each module. *)
let compatible (src : FC.out_jack) (dst : FC.in_jack) =
  let cable =
    { Walk.cable_from = connector_source ~keeper:src.owner ~review:Fun.id src.port
    ; cable_to = connector_target ~keeper:dst.target ~host_inbox:false dst.port }
  in
  let passes rule = List.is_empty (rule FC.equal_module_addr cable) in
  passes Walk.connector_message_target_rule
  && passes Walk.connector_turn_input_rule
  && passes Walk.connector_answer_target_rule
  && passes Walk.connector_reply_input_rule
  && List.is_empty (Tool.jack_refusals String.equal
       (tool_cable ~keeper:Fun.id ~judge:Fun.id src dst))
