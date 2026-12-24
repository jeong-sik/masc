module Names = Map.Make (String)

type use =
  | Declared_read
  | Undeclared

type t = use Names.t

let empty = Names.empty

let use_of (tool : Keeper_identity_tools.offered_tool) =
  if List.exists (String.equal tool.remote_name) tool.provider.read_tools
  then Declared_read
  else Undeclared
;;

let of_tools tools =
  List.fold_left
    (fun index (tool : Keeper_identity_tools.offered_tool) ->
      Names.add tool.schema.name (use_of tool) index)
    empty tools
;;

let find t ~tool_name = Names.find_opt tool_name t
