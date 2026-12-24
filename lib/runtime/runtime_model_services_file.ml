let services_key = "services"
let variable_key = "key-variable"

let refuse detail =
  raise
    (Env_config_core.Config_error
       (Printf.sprintf
          "config/%s of this masc build cannot be read: %s"
          Common.model_services_file
          detail))
;;

let read () =
  match Embedded_config.read Common.model_services_file with
  | None -> refuse "it is not in the binary"
  | Some content ->
    (match Otoml.Parser.from_string_result content with
     | Ok toml -> toml
     | Error detail -> refuse detail)
;;

let key_variables () =
  match
    Otoml.find_opt (read ()) Otoml.get_table [ services_key ]
    |> Option.value ~default:[]
    |> List.filter_map (fun (_, service) ->
      Otoml.find_opt service Otoml.get_string [ variable_key ])
  with
  | [] -> refuse "no service names a key variable"
  | variables -> variables
  | exception Otoml.Type_error detail -> refuse detail
;;
