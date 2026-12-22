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
  ; supports_image_output : bool
  ; supports_streaming : bool
  ; thinking_control_format : Capabilities.thinking_control_format
  }

let choice_of_catalog_kind :
    Llm_provider.Provider_config.provider_kind -> Runtime_setup_spec.choice = function
  | Llm_provider.Provider_config.Anthropic | Kimi -> Runtime_setup_spec.Messages
  | OpenAI_compat | Glm -> Runtime_setup_spec.Openai_compatible
  | Ollama -> Runtime_setup_spec.Ollama
  | Gemini -> Runtime_setup_spec.Gemini
;;

let catalog_entry_task (entry : Catalog_binding.t) =
  match entry.default_model with
  | None ->
    Option.bind entry.capabilities (fun capabilities ->
      capabilities.Llm_provider.Capabilities.task)
  | Some model_id ->
    (match
       Llm_provider.Capabilities.resolve_snapshot_request_policy
         ~snapshot:entry.declarations
         ~wire:entry.kind
         ~provider_id:entry.id
         ~model_id
       |> Llm_provider.Capabilities.request_policy_capabilities
     with
     | None ->
       Option.bind entry.capabilities (fun capabilities ->
         capabilities.Llm_provider.Capabilities.task)
     | Some capabilities -> capabilities.task)
;;

let supports_chat entry = Option.is_none (catalog_entry_task entry)

let accepts_api_key (entry : Catalog_binding.t) =
  entry.requires_api_key && supports_chat entry
;;

let matches_http (provider : Runtime_schema.provider)
    (binding : Catalog_binding.t) =
  if (not provider.enabled) || not (Runtime_setup_credentials.accepts_api_key provider)
  then false
  else (
    match Runtime_adapter.http_protocol_metadata ~declarations:binding.declarations provider with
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
    Ok (Catalog_binding.all_from_declarations snapshot))
;;

let defaults_by_provider config =
  Runtime_setup_bindings.filter_map config
    (fun binding provider model ~context:_ ~choice:_ ->
      match provider.transport with
      | Cli _ -> None
      | Http endpoint ->
        let effort = Runtime_binding_effort.for_setup binding model in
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
    Some effort
  | [], _ | _ :: _, _ -> None
;;

let project ?defaults (provider : Catalog_binding.t) =
  let snapshot = provider.declarations in
  let reference = Catalog.Declared_provider provider.id in
  let* catalog =
    match Snapshot.model_catalog_for_provider snapshot reference with
    | Some catalog -> Ok catalog
    | None -> Error (Printf.sprintf "No model catalog was admitted for %S." provider.id)
  in
  let* defaults = match defaults with
    | None -> Lazy.Mutexed.force installed_defaults
    | Some config -> Ok (defaults_by_provider config)
  in
  let declarations = defaults_for provider defaults in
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
           ; supports_image_output = Capabilities.supports_image_output caps
           ; supports_streaming = caps.supports_native_streaming
           ; thinking_control_format = caps.thinking_control_format })
  in
  Ok (List.filter_map project (Catalog.model_entries_for_provider catalog ~provider:reference))
;;

let rows_for provider = project provider

let rows ?defaults ?declarations provider_id =
  let* providers = match declarations with
    | None -> Lazy.Mutexed.force embedded
    | Some snapshot -> Ok (Catalog_binding.all_from_declarations snapshot)
  in
  match List.find_opt (fun (p : Catalog_binding.t) -> String.equal p.id provider_id) providers with
  | None ->
    let ids = List.map (fun (p : Catalog_binding.t) -> p.id) providers |> List.sort_uniq String.compare in
    Error (Printf.sprintf "unknown provider %S; available catalog providers: %s"
             provider_id (String.concat ", " ids))
  | Some provider -> project ?defaults provider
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
