let select_standalone () =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  match Llm_provider.Catalog_snapshot.models snapshot with
  | Some (_ : Llm_provider.Model_catalog.t) -> Ok snapshot
  | None -> Error "model_catalog: AGENT_CORE embedded model catalog is unavailable"

let after_catalog_selection read =
  match select_standalone () with
  | Error _ as error -> error
  | Ok (_ : Llm_provider.Catalog_snapshot.t) ->
    (try read () with Env_config_core.Config_error detail -> Error detail)

let init_standalone ~config_path =
  after_catalog_selection (fun () -> Runtime.init_default_degraded_report ~config_path)

let load_standalone_config_observation ~runtime_config_path =
  after_catalog_selection (fun () ->
    Runtime_config_file.load_config_observation ~runtime_config_path ())

let load_standalone_as_server ~config_path =
  after_catalog_selection (fun () ->
    Runtime_config_load.load_as_server ~config_path
    |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path))

let check_replacement ~config_path =
  if not (Sys.file_exists config_path) then Ok ()
  else
    after_catalog_selection (fun () ->
      match Runtime_config_load.load_as_server ~config_path with
      | Ok _ -> Ok ()
      | Error failure ->
        (match Runtime_config_error.startup_reason ~config_path failure with
         | No_model -> Ok ()
         | Config_missing | Config_unreadable _ | Config_invalid _ ->
           Error (Runtime_config_error.to_operator_text ~config_path failure)))
