type t =
  { enabled : bool
  ; endpoint : string
  ; service_name : string
  }

let default_service_name = "masc"

(* [None] until [load]. These were values computed when the module loaded,
   which is before the server applies runtime.toml, so they read the process
   environment alone and an [otel] key in the workspace's runtime.toml did
   not reach them. *)
let current : t option Atomic.t = Atomic.make None

let load () =
  let enabled = Env_config_runtime.Otel.enabled () in
  let endpoint = Env_config_runtime.Otel.endpoint () in
  let service_name =
    Env_config_core.raw_value_opt "OTEL_SERVICE_NAME"
    |> Option.value ~default:default_service_name
  in
  Atomic.set current (Some { enabled; endpoint; service_name })
;;

let enabled () =
  match Atomic.get current with
  | Some settings -> settings.enabled
  | None -> false
;;

let endpoint () = Option.map (fun settings -> settings.endpoint) (Atomic.get current)

let service_name () =
  match Atomic.get current with
  | Some settings -> settings.service_name
  | None -> default_service_name
;;
