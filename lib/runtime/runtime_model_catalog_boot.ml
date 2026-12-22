let select_standalone () =
  let snapshot = Llm_provider.Catalog_snapshot.current () in
  match Llm_provider.Catalog_snapshot.models snapshot with
  | Some (_ : Llm_provider.Model_catalog.t) -> Ok snapshot
  | None -> Error "model_catalog: AGENT_CORE embedded model catalog is unavailable"

type standalone_gate =
  | Routing_only
  | Catalog_required

let after_catalog_selection read =
  match select_standalone () with
  | Error _ as error -> error
  | Ok (_ : Llm_provider.Catalog_snapshot.t) ->
    (try read () with Env_config_core.Config_error detail -> Error detail)

let init_standalone ~gate ~config_path =
  after_catalog_selection (fun () ->
    match gate with
    | Routing_only -> Runtime.init_default ~config_path
    | Catalog_required -> Runtime.init_default_strict ~config_path)

let load_standalone_config_observation ~runtime_config_path =
  after_catalog_selection (fun () ->
    Runtime.load_config_observation ~runtime_config_path ())

let load_standalone_list ~config_path =
  after_catalog_selection (fun () ->
    Runtime.load_list ~config_path
    |> Result.map_error (Runtime_config_error.to_diagnostic_text ~config_path))
