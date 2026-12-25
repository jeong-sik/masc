module Names = Map.Make (String)

type use =
  | Declared_read
  | Undeclared

type offered =
  | Service_tool of use
  | Addon_export of Lane_addon_tool_export.t

type t = offered Names.t

let empty = Names.empty

let use_of (tool : Keeper_identity_tools.offered_tool) =
  if List.exists (String.equal tool.remote_name) tool.provider.read_tools
  then Declared_read
  else Undeclared
;;

let of_tools ~descriptors tools =
  let services =
    List.fold_left
      (fun index (tool : Keeper_identity_tools.offered_tool) ->
        Names.add tool.schema.name (Service_tool (use_of tool)) index)
      empty tools
  in
  List.fold_left
    (fun index (descriptor : Keeper_tool_descriptor.t) ->
      match Keeper_tool_descriptor.lane_addon_export descriptor.runtime_handler with
      | Some export -> Names.add export.tool.name (Addon_export export) index
      | None -> index)
    services descriptors
;;

let find t ~tool_name = Names.find_opt tool_name t
