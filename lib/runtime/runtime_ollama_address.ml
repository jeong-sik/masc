let local_provider_id = "ollama"
let cloud_provider_id = "ollama_cloud"

let declared_endpoint config provider_id =
  match config with
  | None -> Error "no runtime configuration is loaded, so no Ollama address is known"
  | Some config ->
    (match Runtime_schema.provider_of_id config provider_id with
     | None ->
       Error
         (Printf.sprintf
            "runtime.toml declares no [providers.%s]; declare its endpoint"
            provider_id)
     | Some { Runtime_schema.transport = Runtime_schema.Http endpoint; _ } ->
       Ok (Host_address.trim_trailing_slashes endpoint)
     | Some { Runtime_schema.transport = Runtime_schema.Cli _; _ } ->
       Error
         (Printf.sprintf
            "[providers.%s] in runtime.toml names a command, not an HTTP endpoint"
            provider_id))
;;

let local ?getenv config =
  match Env_config_runtime.Ollama.resolve_server_url ?getenv () with
  | Error _ as error -> error
  | Ok (Some url) -> Ok url
  | Ok None -> declared_endpoint config local_provider_id
;;

let cloud config = declared_endpoint config cloud_provider_id
