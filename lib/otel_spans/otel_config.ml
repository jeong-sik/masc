type t =
  { endpoint : string option
  ; service_name : string
  }

let default_service_name = "masc"

(* [None] until [load]. These were values computed when the module loaded,
   which is before the server applies runtime.toml, so they read the process
   environment alone and an [otel] key in the workspace's runtime.toml did
   not reach them. *)
let current : t option Atomic.t = Atomic.make None

let load () =
  let endpoint = Env_config_runtime.Otel.endpoint () in
  let service_name =
    Env_config_core.raw_value_opt "OTEL_SERVICE_NAME"
    |> Option.value ~default:default_service_name
  in
  Atomic.set current (Some { endpoint; service_name })
;;

let endpoint () = Option.bind (Atomic.get current) (fun settings -> settings.endpoint)
let enabled () = Option.is_some (endpoint ())

let service_name () =
  match Atomic.get current with
  | Some settings -> settings.service_name
  | None -> default_service_name
;;
