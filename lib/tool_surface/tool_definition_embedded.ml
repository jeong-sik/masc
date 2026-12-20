(** See [tool_definition_embedded.mli]. *)

let path name = "tools/" ^ name ^ ".toml"

let tree =
  match Tool_definition_toml.load_tree
          ~read:Embedded_config.read ~files:Embedded_config.file_list with
  | Ok tree -> tree
  | Error message -> failwith ("embedded tool definition: " ^ message)
;;

let lookup = Tool_definition_toml.lookup tree

let find name =
  match lookup name with
  | None -> Error (Printf.sprintf "embedded tool definition missing: %s" (path name))
  | Some definition -> Ok definition
;;

let load name =
  match find name with
  | Ok loaded -> loaded
  | Error message -> failwith message
;;

let schema name = (load name).Tool_definition_toml.schema

let path_params name =
  match lookup name with
  | Some definition -> definition.path_params
  | None -> []
;;
