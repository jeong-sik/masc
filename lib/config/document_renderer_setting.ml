type runtime =
  | Docker
  | Apple_container

let toml_key = "sandbox.document_renderer_runtime"
let store_name = "MASC_SANDBOX_DOCUMENT_RENDERER_RUNTIME"

let to_string = function
  | Docker -> "docker"
  | Apple_container -> "apple_container"
;;

let parse text =
  match String.trim text with
  | "docker" -> Ok Docker
  | "apple_container" -> Ok Apple_container
  | other -> Error (Printf.sprintf "%S is neither docker nor apple_container" other)
;;

let runtime () =
  Env_config_core.get_string ~default:(Shipped_runtime_toml.string toml_key) store_name
  |> parse
  |> Result.map_error (fun detail -> Printf.sprintf "%s in runtime.toml: %s" toml_key detail)
;;
