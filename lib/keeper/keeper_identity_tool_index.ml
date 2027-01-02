module Names = Map.Make (String)

type use =
  | Declared_read
  | Undeclared

type offered =
  | Service_tool of use
  | Addon_export of Lane_addon_tool_export.t
  | Machine_tool of Machine_tools.served

type t = offered Names.t

let empty = Names.empty

let declared_use (provider : Keeper_oauth_provider.t) ~remote_name =
  if List.exists (String.equal remote_name) provider.read_tools
  then Declared_read
  else Undeclared
;;

let use_of (tool : Keeper_identity_tools.offered_tool) =
  declared_use tool.provider ~remote_name:tool.remote_name
;;

(* As [Tool_identity_resource]: a query the model chose goes to the service. *)
let effect_kind = function
  | Declared_read -> Outside_text_laws.Sends_to_network
  | Undeclared -> Outside_text_laws.Writes_outside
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
      match descriptor.runtime_handler with
      | Keeper_tool_descriptor.Tool_machine served ->
        Names.add (Machine_tools.served_name served) (Machine_tool served) index
      | handler ->
        (match Keeper_tool_descriptor.lane_addon_export handler with
         | Some export -> Names.add export.tool.name (Addon_export export) index
         | None -> index))
    services descriptors
;;

let find t ~tool_name = Names.find_opt tool_name t
