open Result.Syntax
module Catalog = Llm_provider.Model_catalog
module Snapshot = Llm_provider.Catalog_snapshot
module Capabilities = Llm_provider.Capabilities
module Catalog_binding = Agent_core.Provider_runtime_binding
module Effort = Llm_provider.Reasoning_effort
module Index = Runtime_declaration_index

type row =
  { id : string
  ; max_context : int
  ; accepted_efforts : string list option
  ; default_effort : Llm_provider.Reasoning_effort.t option
  ; supports_tools : bool
  ; supports_image_input : bool option
  ; supports_streaming : bool
  }

let matches_http (provider : Runtime_schema.provider)
    (binding : Catalog_binding.t) =
  if (not provider.enabled) || not (Runtime_setup_credentials.accepts_api_key provider)
  then false
  else (
    match Runtime_adapter.http_protocol_metadata provider with
    | Error _ -> false
    | Ok (configured_kind, configured_path) ->
      let endpoint =
        match provider.transport with
        | Runtime_schema.Http url -> url
        | Runtime_schema.Cli _ -> binding.base_url
      in
      let expected_path =
        Runtime_adapter.normalize_http_request_path
          ~kind:binding.kind
          ~base_url:endpoint
          ~request_path:binding.request_path
      in
      configured_kind = binding.kind && String.equal configured_path expected_path)
;;

(* Do not let a concurrent publication replace a catalog between listing
   its rows and reading their capabilities. Only immutable installation
   inputs are cached. *)
let embedded =
  Lazy.Mutexed.from_fun (fun () ->
    let* catalog = Catalog.load_default () in
    let* snapshot =
      Snapshot.of_catalogs ~models:(Some catalog) ~providers:None
      |> Result.map_error Snapshot.error_to_string
    in
    Ok (catalog, snapshot, Catalog_binding.all_from_declarations snapshot))
;;

let defaults_by_provider config =
  Runtime_setup_bindings.filter_map config
    (fun binding provider model ~context:_ ~choice:_ ->
      match provider.transport with
      | Cli _ -> None
      | Http endpoint ->
        let effort = Runtime_binding_effort.declared binding model in
        Some (provider, endpoint, model.api_name, effort))
  |> Index.make ~key:(fun ((provider : Runtime_schema.provider), _, _, _) -> provider.id)
;;

let installed_defaults =
  Lazy.Mutexed.from_fun (fun () ->
    Runtime_setup_bindings.installed () |> Result.map defaults_by_provider)
;;

let defaults_for (provider : Catalog_binding.t) declarations =
  Index.matching declarations provider.id
  |> List.filter_map (fun (declared, endpoint, name, effort) ->
       if String.equal (Runtime_schema.catalog_provider_id declared) provider.id
          && String.equal endpoint provider.base_url && matches_http declared provider
       then Some (name, effort) else None)
  |> Index.make ~key:fst
;;

let default_effort declarations id (entry : Catalog.model_entry) =
  match Index.matching declarations id, entry.accepted_reasoning_efforts with
  | (_, Some effort) :: rest, Some accepted
    when List.for_all (fun (_, value) -> Option.equal Effort.equal value (Some effort)) rest
         && List.mem (Effort.to_string effort) accepted ->
    if Effort.equal effort None_
       && entry.thinking_control_format = Some Llm_provider.Capability_vocab.Reasoning_effort_default_on
    then None else Some effort
  | [], _ | _ :: _, _ -> None
;;

let rows ?defaults provider_id =
  let* catalog, snapshot, providers = Lazy.Mutexed.force embedded in
  match List.find_opt (fun (p : Catalog_binding.t) -> String.equal p.id provider_id) providers with
  | None ->
    let ids = List.map (fun (p : Catalog_binding.t) -> p.id) providers |> List.sort_uniq String.compare in
    Error (Printf.sprintf "unknown provider %S; installed catalog providers: %s"
             provider_id (String.concat ", " ids))
  | Some provider ->
    let* defaults = match defaults with
      | None -> Lazy.Mutexed.force installed_defaults
      | Some config -> Ok (defaults_by_provider config)
    in
    let declarations = defaults_for provider defaults in
    let reference = Catalog.Declared_provider provider.id in
    let project (entry : Catalog.model_entry) =
      match entry.max_context_tokens with
      | None -> None
      | Some max_context when max_context <= 0 -> None
      | Some max_context ->
        let id = Llm_provider.Model_identifiers.Model_id.to_string entry.model_id in
        Capabilities.resolve_snapshot_request_policy
          ~snapshot ~wire:provider.kind ~provider_id:provider.id ~model_id:id
        |> Capabilities.request_policy_capabilities
        |> Option.map (fun (caps : Capabilities.capabilities) ->
             { id; max_context
             ; accepted_efforts = entry.accepted_reasoning_efforts
             ; default_effort = default_effort declarations id entry
             ; supports_tools = caps.supports_tools
             ; supports_image_input = Capabilities.declared_image_input_for_provider_model
                 ~catalog ~wire:(Some provider.kind) ~provider:reference ~model_id:entry.model_id
             ; supports_streaming = caps.supports_native_streaming })
    in
    Ok (List.filter_map project (Catalog.model_entries_for_provider catalog ~provider:reference))
;;

let to_json row =
  let optional f = function Some value -> f value | None -> `Null in
  `Assoc
    [ "id", `String row.id
    ; "model_key", `String (Runtime_setup_bindings.model_slug row.id)
    ; "label", `String row.id
    ; "max_context", `Int row.max_context
    ; "accepted_reasoning_efforts",
      optional (fun values -> `List (List.map (fun value -> `String value) values)) row.accepted_efforts
    ; "default_reasoning_effort", optional (fun e -> `String (Effort.to_string e)) row.default_effort
    ; "supports_tools", `Bool row.supports_tools
    ; "supports_image_input", optional (fun b -> `Bool b) row.supports_image_input
    ; "supports_streaming", `Bool row.supports_streaming
    ]
;;
