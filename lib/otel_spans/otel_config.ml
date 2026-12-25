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

(* The open span belongs to a fiber. Many fibers share one thread, and the
   OpenTelemetry library's own storage keeps one open span per thread: a span
   one Keeper opened became the parent of the next Keeper's, and an attribute
   or an error went to whichever span the thread opened last. A caller outside
   Eio has its thread to itself and keeps the library's storage. *)
let open_span_storage =
  let storage () =
    match Eio_guard.execution_context () with
    | Eio_fiber -> Ambient_context_eio.storage
    | Non_eio -> Ambient_context.default_storage
  in
  { Ambient_context.Storage.name = "fiber"
  ; get_context = (fun () -> Ambient_context.Storage.get_context (storage ()))
  ; with_context =
      (fun context f -> Ambient_context.Storage.with_context (storage ()) context f)
  }
;;

let load () =
  Ambient_context.set_current_storage open_span_storage;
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
