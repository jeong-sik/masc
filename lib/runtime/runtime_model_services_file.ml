let services_key = "services"
let variable_key = "key-variable"
let install_key = "install"
let install_keys = [ "script"; "shell"; "guide" ]

type shell =
  | Sh
  | Bash

type install =
  { script : string
  ; shell : shell
  ; guide : string
  }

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

let shells = [ "sh", Sh; "bash", Bash ]

let install_of_service service =
  let open Result.Syntax in
  let refused key expected = Error (Printf.sprintf "%s is %s" key expected) in
  let text key =
    match Otoml.find_opt service Otoml.get_string [ install_key; key ] with
    | Some value -> Ok value
    | None -> refused key "missing"
    | exception Otoml.Type_error detail -> Error detail
  in
  let address key =
    let* value = text key in
    let uri = Uri.of_string value in
    match Uri.scheme uri, Uri.host uri with
    | Some "https", Some host when not (String.equal host "") -> Ok value
    | (Some _ | None), (Some _ | None) -> refused key "not an https address"
  in
  let* script = address "script" in
  let* shell = text "shell" in
  let* shell =
    match List.assoc_opt shell shells with
    | Some shell -> Ok shell
    | None -> refused "shell" ("not " ^ String.concat " or " (List.map fst shells))
  in
  let+ guide = address "guide" in
  { script; shell; guide }
;;

let install ~command =
  let starts_command (_, service) =
    Otoml.find_opt service Otoml.get_string [ "account"; "command" ]
    |> Option.equal String.equal (Some command)
  in
  match
    Otoml.find_opt (read ()) Otoml.get_table [ services_key ]
    |> Option.value ~default:[]
    |> List.find_opt starts_command
  with
  | exception Otoml.Type_error detail -> refuse detail
  | None -> refuse (Printf.sprintf "no service starts the command %S" command)
  | Some (name, service) ->
    (match install_of_service service with
     | Ok install -> install
     | Error detail -> refuse (Printf.sprintf "%s.%s.%s: %s" services_key name install_key detail))
;;
