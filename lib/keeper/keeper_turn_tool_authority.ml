let live_descriptors ~config ~keeper_name ~exports =
  let base_path = config.Workspace.base_path in
  (* What woke the turn is not asked. A list that moves with the wake can end
     an official client's conversation. *)
  let available = Option.is_some (Keeper_fork_workspace.find ~base_path) in
  (* Status and cancel stay with an operator Keeper whose model changed,
     so it can still reach forks it started before. *)
  let show (d : Keeper_tool_descriptor.t) =
    if d.runtime_handler = Keeper_tool_descriptor.Tool_memory_select then
      Result.is_ok
        (System_one_config.for_keeper (System_one_config.current ())
           Workspace_memory_selection ~keeper_id:keeper_name)
    else match Tool_schemas_fork.find_definition d.internal_name with
    | None -> true
    | Some {action=Start; _} -> available && Keeper_fork_access.can_fork ~keeper:keeper_name
    | Some {action=(Status | Cancel); _} -> available && Keeper_fork_access.operator keeper_name
  in
  List.filter show (Keeper_tool_descriptor.all_descriptors ())
  @ List.map Keeper_lane_addon_descriptor.create exports
;;

type t = { descriptors : Keeper_tool_descriptor.t list }

let capture_with_exports ~config ~keeper_name ~exports =
  { descriptors = live_descriptors ~config ~keeper_name ~exports }
;;

let capture ~config ~keeper_name =
  let exports = (Keeper_lane_addon_runtime.snapshot ~config ~keeper_name).exports in
  capture_with_exports ~config ~keeper_name ~exports
;;
